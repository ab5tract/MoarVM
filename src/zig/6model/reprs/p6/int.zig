//! The P6int REPR's functions: the native integer box (`MVMP6int`,
//! src/6model/reprs/P6int.h), as src/6model/reprs/P6int.c does them, and
//! the REPR's declaration and table over an allocator (`Repr`). The
//! allocator and the exports are in ../P6int.zig; what P6int shares with
//! P6num and P6str is in shared.zig.
//!
//! A P6int type has a width, `bits` in its REPR data, and its boxes hold
//! one integer in a union of eight members (`value.i64` to `value.u8`).
//! The C repeats one four-armed `switch (repr_data->bits)` in `copy_to` and
//! the four box functions, and writes its spesh rewrites once per
//! signedness. Here:
//!
//! - `stored_widths` states the four stored widths once, each with its
//!   signed and its unsigned union member, and `storage` says which `bits`
//!   chooses which: 64, 32 and 16 their own, every other value the 8-bit
//!   one;
//! - `storeArm`, `loadArm`, `copyArm` and `alignArm` are each one body,
//!   generic over the width (and the first two over the signedness),
//!   reached through `shared.byWidth`, which generates the switch on the
//!   stored width (the specializer's `directReadOpFor` is a second
//!   generated chain, by exact width);
//! - `boxRewrite` is one body for `box_i` and `box_u`, `unboxRewrite` one
//!   for `unbox_i`, `decont_i`, `unbox_u` and `decont_u`.
//!
//! What the C does is kept, including what looks like an accident; each
//! such place names its entry of traces/llm/bench/p6-differences.md (C1 to
//! C9, D1 to D15; D15 is at `compose`).
//!
//! Pointers. `data` is where the value lies: the body of a box, or a place
//! inside the body of another object (a P6opaque attribute, a CStruct
//! member) at whatever offset that object's layout gives. It is therefore
//! read and written as an unaligned union (`shared.valueAt`), and the bytes past
//! the width are not touched. The STable's REPR data is loaded as the C
//! loads it and read without a NULL test, except in `get_storage_spec`,
//! the one function whose C tests it: every P6int STable a program can
//! reach has REPR data (C6), and without it this faults at the first read
//! as the C does. `root` is not used by any function here and may be NULL.
//!
//! Nothing here is exported, so the unit tests link this file beside
//! libmoar.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../../repr.zig");
const shared = @import("shared.zig");

const Tc = shared.Tc;
const St = shared.St;
const Obj = shared.Obj;
const Reader = shared.Reader;
const Writer = shared.Writer;
const Signedness = std.builtin.Signedness;

/// This file, for `Repr`'s declaration: there a slot has its vtable name,
/// and four of the functions below have that name too (`serialize`,
/// `deserialize`, `compose`, `spesh`), so the declaration names them through
/// this.
const functions = @This();

/// The object, its body, the union in the body and the REPR data, all
/// defined once, in P6int.h.
const Instance = c.MVMP6int;
const Body = c.MVMP6intBody;
const Value = @FieldType(Body, "value");
const ReprData = c.MVMP6intREPRData;

// ---- the layouts ---------------------------------------------------------------

// Generates nothing: what the code below and its C readers rely on. The
// value is the body's first and only field, an eight-byte union, 24 bytes
// into the object, and the REPR data is two 16-bit fields, the storage
// spec (nativecall.c and P6opaque.c read it: D12) and the byte that says
// the type is composed. `layout_probe.c` gives
// the C compiler's values for the same, which test/p6int_test.zig compares
// with translate-c's.
comptime {
    std.debug.assert(@sizeOf(Body) == 8);
    std.debug.assert(@offsetOf(Body, "value") == 0);
    std.debug.assert(@sizeOf(Value) == 8);
    std.debug.assert(@sizeOf(Instance) == 32);
    std.debug.assert(shared.valueOffset(Instance) == 24);
    std.debug.assert(@sizeOf(ReprData) == 18);
    std.debug.assert(@offsetOf(ReprData, "bits") == 0);
    std.debug.assert(@offsetOf(ReprData, "is_unsigned") == 2);
    std.debug.assert(@offsetOf(ReprData, "storage_spec") == 4);
    std.debug.assert(@offsetOf(ReprData, "composed") == 16);
    std.debug.assert(@FieldType(ReprData, "composed") == c.MVMuint8);
    std.debug.assert(@FieldType(ReprData, "bits") == c.MVMint16);
    std.debug.assert(@FieldType(ReprData, "is_unsigned") == c.MVMint16);
}

// ---- the stored widths -----------------------------------------------------------

/// One stored width: how many bits, and the names of the union members
/// that hold a signed and an unsigned integer of that width. The names are
/// also the suffixes of the `sp_get_*` instructions that read them.
pub const Width = struct {
    bits: comptime_int,
    signed: []const u8,
    unsigned: []const u8,

    /// The name of the member for `signedness`: `"i32"` or `"u32"` for the
    /// 32-bit row.
    pub fn member(comptime width: Width, comptime signedness: Signedness) []const u8 {
        return switch (signedness) {
            .signed => width.signed,
            .unsigned => width.unsigned,
        };
    }

    /// That member's type in the header: `MVMint32` or `MVMuint32` for the
    /// 32-bit row.
    pub fn Member(comptime width: Width, comptime signedness: Signedness) type {
        return @FieldType(Value, width.member(signedness));
    }

    /// The instruction that reads that member of a box directly:
    /// `MVM_OP_sp_get_i32` or `MVM_OP_sp_get_u32` for the 32-bit row.
    pub fn directReadOp(comptime width: Width, comptime signedness: Signedness) c.MVMuint16 {
        return @field(c, "MVM_OP_sp_get_" ++ width.member(signedness));
    }
};

/// The four widths a box is stored in, widest first as the C's switches
/// list them.
pub const stored_widths = [_]Width{
    .{ .bits = 64, .signed = "i64", .unsigned = "u64" },
    .{ .bits = 32, .signed = "i32", .unsigned = "u32" },
    .{ .bits = 16, .signed = "i16", .unsigned = "u16" },
    .{ .bits = 8, .signed = "i8", .unsigned = "u8" },
};

/// Which `bits` is stored in which width, for `shared.byWidth`: 64, 32 and
/// 16 in their own, and every other value in 8 bits, the C's `default:`
/// arm. That is the legal 8, 4, 2 and 1 and nothing else: since the
/// ported-bugs interlude compose and the deserializer check a width before
/// they store it (until then the arm also took what a failed compose left:
/// 3, 128, 0, a negative number; D1, D4).
/// A type of 1, 2 or 4 bits is stored in the same way as one of 8 bits: the
/// value's low eight bits go into the byte and nothing masks them to the
/// type's width, so `set_int` of 3 on a 1-bit type keeps 3 and `get_int`
/// returns 3, as the C does (D1). What that byte does inside a P6opaque
/// object, which gives such an attribute no room, is OB28.
pub const storage = .{
    .exact = stored_widths[0..3],
    .otherwise = stored_widths[3],
};

// Generates nothing: the table against the header. Each row's two members
// exist, are integers of the row's width and of the signedness the row
// says, and the union has no member the table does not name, so a member
// added to P6int.h fails the build here.
comptime {
    for (stored_widths) |width| {
        for ([_]Signedness{ .signed, .unsigned }) |signedness| {
            const member_info = @typeInfo(width.Member(signedness)).int;
            if (member_info.bits != width.bits or member_info.signedness != signedness)
                @compileError("int.zig: value." ++ width.member(signedness) ++ " is not the integer the width table says");
        }
    }
    if (@typeInfo(Value).@"union".field_names.len != 2 * stored_widths.len)
        @compileError("int.zig: MVMP6intBody's union has a member the width table does not name");
}

/// The 64-bit integer a box function takes or returns for `signedness`:
/// `MVMint64` for `set_int` and `get_int`, `MVMuint64` for `set_uint` and
/// `get_uint`.
fn Wide(comptime signedness: Signedness) type {
    return switch (signedness) {
        .signed => c.MVMint64,
        .unsigned => c.MVMuint64,
    };
}

// ---- the box functions and copy_to -----------------------------------------------

/// The store of `set_int` and `set_uint` for one width: `value` narrowed
/// to the width (the C's `(MVMint32)value`: the low bits are kept) into the
/// member of that width and signedness. Only that member's bytes are
/// written.
fn storeArm(comptime width: Width, comptime signedness: Signedness, data: ?*anyopaque, value: Wide(signedness)) void {
    @field(shared.valueAt(Value, data).*, width.member(signedness)) = @truncate(value);
}

/// The read of `get_int` and `get_uint` for one width: the member of that
/// width and signedness, widened to 64 bits, so sign-extended by `get_int`
/// and zero-extended by `get_uint`.
fn loadArm(comptime width: Width, comptime signedness: Signedness, data: ?*anyopaque) Wide(signedness) {
    return @field(shared.valueAt(Value, data).*, width.member(signedness));
}

/// `copy_to` for one width: the signed member of that width from one body
/// to the other, as the C copies it.
fn copyArm(comptime width: Width, source: ?*anyopaque, destination: ?*anyopaque) void {
    @field(shared.valueAt(Value, destination).*, width.signed) = @field(shared.valueAt(Value, source).*, width.signed);
}

/// The alignment `mk_storage_spec` writes for one width, the C's
/// `ALIGNOF(MVMint32)`.
fn alignArm(comptime width: Width) c.MVMuint16 {
    return @alignOf(width.Member(.signed));
}

/// `set_int` (`.signed`, exported as `MVMP6int_set_int`, P6int.c 87-95) and
/// `set_uint` (`.unsigned`, P6int.c 67-75): one function per signedness
/// that stores `value` in the width the type's `bits` chooses (`storage`),
/// through the member of that signedness. The type's own signedness plays
/// no part: an unsigned type's value written by `set_int` has the same
/// bytes (D2). `setter(.unsigned)` is the function
///
/// ```zig
/// fn set(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: c.MVMuint64) callconv(.c) void {
///     const bits = shared.reprDataOf(ReprData, st).*.bits;
///     if (bits == 64) return storeArm(<64-bit row>, .unsigned, data, value); // value.u64 = value
///     if (bits == 32) return storeArm(<32-bit row>, .unsigned, data, value); // value.u32 = @truncate(value)
///     if (bits == 16) return storeArm(<16-bit row>, .unsigned, data, value); // value.u16 = @truncate(value)
///     return storeArm(<8-bit row>, .unsigned, data, value);                  // value.u8 = @truncate(value)
/// }
/// ```
///
/// and `setter(.signed)` the same with `MVMint64` and the `i` members.
/// Written twice with one argument, it names one function: the table's
/// slot and the export are the same address.
pub fn setter(comptime signedness: Signedness) fn (Tc, St, Obj, ?*anyopaque, Wide(signedness)) callconv(.c) void {
    return struct {
        fn set(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: Wide(signedness)) callconv(.c) void {
            _ = tc;
            _ = root;
            shared.byWidth(void, storage, shared.reprDataOf(ReprData, st).*.bits, storeArm, .{ signedness, data, value });
        }
    }.set;
}

/// `get_int` (`.signed`, exported as `MVMP6int_get_int`, P6int.c 97-105) and
/// `get_uint` (`.unsigned`, P6int.c 77-85): one function per signedness
/// that reads the width the type's `bits` chooses, sign-extended by
/// `get_int` and zero-extended by `get_uint` whatever the type's own
/// signedness (D2). It expands as `setter` does, with `loadArm` in the
/// arms: `getter(.signed)` returns `value.i64`, `value.i32`, `value.i16`
/// or `value.i8` as an `MVMint64`.
pub fn getter(comptime signedness: Signedness) fn (Tc, St, Obj, ?*anyopaque) callconv(.c) Wide(signedness) {
    return struct {
        fn get(tc: Tc, st: St, root: Obj, data: ?*anyopaque) callconv(.c) Wide(signedness) {
            _ = tc;
            _ = root;
            return shared.byWidth(Wide(signedness), storage, shared.reprDataOf(ReprData, st).*.bits, loadArm, .{ signedness, data });
        }
    }.get;
}

/// `copy_to` (P6int.c 55-65): the value in the width the type's `bits`
/// chooses, from `source` to `destination`. The destination's bytes past
/// the width are left as they are.
pub fn copyTo(tc: Tc, st: St, source: ?*anyopaque, destination_root: Obj, destination: ?*anyopaque) callconv(.c) void {
    _ = tc;
    _ = destination_root;
    shared.byWidth(void, storage, shared.reprDataOf(ReprData, st).*.bits, copyArm, .{ source, destination });
}

/// `MVMP6int_is_unsigned` (P6int.c): what the REPR data holds for
/// `unsigned`, which is 0 or 1 (`compose` and the deserializer store
/// nothing else). Its one caller is nativecall.c (D12).
pub fn isUnsigned(st: St) callconv(.c) c.MVMint16 {
    return shared.reprDataOf(ReprData, st).*.is_unsigned;
}

// ---- the storage spec ------------------------------------------------------------

/// The spec of a type without REPR data (P6int.c `default_storage_spec`):
/// 64 bits, signed.
pub const default_storage_spec: c.MVMStorageSpec = .{
    .inlineable = c.MVM_STORAGE_SPEC_INLINED,
    .bits = @bitSizeOf(c.MVMint64),
    .@"align" = @alignOf(c.MVMint64),
    .boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT,
    .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT,
    .is_unsigned = 0,
};

/// `mk_storage_spec` (P6int.c 9-23): fills `spec` from the REPR data's two
/// 16-bit fields, which the C passes as `MVMuint16`. `bits` is one of the
/// seven accepted widths and `is_unsigned` is 0 or 1 (its callers store
/// nothing else), so the spec's 8-bit `is_unsigned` holds the same value.
/// The alignment is that of the width `bits` is stored in (`storage`).
fn makeStorageSpec(bits: c.MVMint16, is_unsigned: c.MVMint16, spec: *c.MVMStorageSpec) void {
    spec.inlineable = c.MVM_STORAGE_SPEC_INLINED;
    spec.boxed_primitive = if (is_unsigned != 0) c.MVM_STORAGE_SPEC_BP_UINT64 else c.MVM_STORAGE_SPEC_BP_INT;
    spec.can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT;
    spec.bits = @bitCast(bits);
    spec.is_unsigned = @truncate(@as(c.MVMuint16, @bitCast(is_unsigned)));
    spec.@"align" = shared.byWidth(c.MVMuint16, storage, bits, alignArm, .{});
}

/// `get_storage_spec` (P6int.c): the type's own spec, or
/// `default_storage_spec` without REPR data.
pub const getStorageSpec = shared.storageSpecGetter(ReprData, &default_storage_spec);

// ---- compose ---------------------------------------------------------------------

/// The C type codes `compose` accepts for `bits` (P6int.h, P6int.c 179-192)
/// and the C type each stands for, for `shared.bitsOfCTypeCode`: the width
/// is that type's on the build's platform. The bool code is the size of
/// `MVM_BOOL` where the configuration defines it and of `char` where not.
/// On x86-64 Linux (this platform's values, not something the code fixes):
/// `MVM_BOOL` is `_Bool`, 8 bits; `AO_t`, the atomic code's type, is C11's
/// `atomic_uintptr_t`, 64 bits; `long`, `long long` and `size_t` are 64
/// bits, `int` 32, `short` 16, `char` 8.
const c_type_codes = .{
    .{ c.MVM_P6INT_C_TYPE_CHAR, c_char },
    .{ c.MVM_P6INT_C_TYPE_SHORT, c_short },
    .{ c.MVM_P6INT_C_TYPE_INT, c_int },
    .{ c.MVM_P6INT_C_TYPE_LONG, c_long },
    .{ c.MVM_P6INT_C_TYPE_LONGLONG, c_longlong },
    .{ c.MVM_P6INT_C_TYPE_SIZE_T, usize },
    .{ c.MVM_P6INT_C_TYPE_BOOL, if (@hasDecl(c, "MVM_BOOL")) c.MVM_BOOL else c_char },
    .{ c.MVM_P6INT_C_TYPE_ATOMIC, c.AO_t },
};

/// The format of both width checks' throw; `compose` and
/// `deserialize_repr_data` pass the 64-bit integer they were given or read
/// (for a C type code, the width it stands for).
const unsupported_size_format = "MVMP6int: Unsupported int size (%" ++ c.PRId64 ++ "bit)";

/// The formats of `compose`'s refusal to change a type that is composed or
/// used; the argument is the type's debug name or `<anon>`. A type that is
/// composed (by a compose with the key, or by the deserializer) gets the
/// first, whether or not it has also been used; a type that was never
/// composed and has only been used gets the second.
const already_composed_format = "MVMP6int: Type %s is already composed with another width or signedness";
const already_in_use_format = "MVMP6int: Type %s is already in use and cannot be composed with another width or signedness";

/// `compose` (P6int.c `compose`): reads `{ integer => { bits, unsigned } }`
/// and, when every read and check has passed, stores the width and the
/// signedness and makes the storage spec from them. A compose that throws
/// leaves the type exactly as it was (until the ported-bugs interlude the
/// width was stored before it was checked: p6-differences.md C1, D4, D13,
/// D15).
///
/// - `bits` is read as a 64-bit integer, a C type code is replaced by its
///   width, and that 64-bit value is checked against the seven widths:
///   65536 + 16 is refused, 65535 is no code. The message prints the value;
/// - `integer` without `bits` (or with a null under it) means 64 bits (C2);
/// - `unsigned` means unsigned for any value that is not 0, and is stored
///   as 0 or 1; without the key the type keeps the signedness it has (D3);
/// - without the `integer` key nothing is read and nothing changes (the
///   spec is always the one of the width the type has), and the compose
///   does not count as the type's;
/// - once the type is composed or used (`shared.isSettled`), a result that
///   differs from the width and the signedness the type has is refused,
///   after the reads and the width check: boxes, attribute slots and
///   specialised code were made with what the type is (C8, D5). The text
///   is `already_composed_format` for a composed type, whether or not it
///   has also been used, and `already_in_use_format` for one that was
///   never composed and is in use. The same result is accepted, so a
///   compose that names the type's width and leaves `unsigned` out is, and
///   `integer` without `bits` is refused on a type of another width than
///   64.
pub fn compose(tc: Tc, st: St, info_hash: Obj) callconv(.c) void {
    const repr_data = shared.reprDataOf(ReprData, st);
    // The C copies the string constants; they do not change.
    const str_consts = &tc.*.instance.*.str_consts;

    const info = c.MVM_repr_at_key_o(tc, info_hash, str_consts.integer);
    if (c.MVM_is_null(tc, info) != 0) return;
    const bits_object = c.MVM_repr_at_key_o(tc, info, str_consts.bits);
    const is_unsigned_object = c.MVM_repr_at_key_o(tc, info, str_consts.unsigned_str);

    var new_bits: c.MVMint64 = default_storage_spec.bits;
    var new_is_unsigned = repr_data.*.is_unsigned != 0;
    if (c.MVM_is_null(tc, bits_object) == 0) {
        new_bits = shared.bitsOfCTypeCode(c_type_codes, c.MVM_repr_get_int(tc, bits_object));
        if (!shared.isOneOf(&shared.integer_widths, new_bits))
            c.MVM_exception_throw_adhoc(tc, unsupported_size_format, new_bits);
    }
    if (c.MVM_is_null(tc, is_unsigned_object) == 0)
        new_is_unsigned = c.MVM_repr_get_int(tc, is_unsigned_object) != 0;

    if (shared.isSettled(st, repr_data.*.composed) and
        (new_bits != repr_data.*.bits or new_is_unsigned != (repr_data.*.is_unsigned != 0)))
    {
        const refusal_format: [*:0]const u8 = if (repr_data.*.composed != 0) already_composed_format else already_in_use_format;
        c.MVM_exception_throw_adhoc(tc, refusal_format, shared.nameForRefusal(tc, st));
    }

    repr_data.*.bits = @intCast(new_bits);
    repr_data.*.is_unsigned = @intFromBool(new_is_unsigned);
    makeStorageSpec(repr_data.*.bits, repr_data.*.is_unsigned, &repr_data.*.storage_spec);
    repr_data.*.composed = 1;
}

// ---- serialization ---------------------------------------------------------------

// `deserialize_stable_size` is `TypeHooks.deserializeStableSize`, with the
// functions that allocate: it reads the REPR data of a stub.

/// `serialize_repr_data` (P6int.c): the width, then the signedness (0 or
/// 1), as the REPR data holds them.
pub fn serializeReprData(tc: Tc, st: St, writer: Writer) callconv(.c) void {
    const repr_data = shared.reprDataOf(ReprData, st);
    c.MVM_serialization_write_int(tc, writer, repr_data.*.bits);
    c.MVM_serialization_write_int(tc, writer, repr_data.*.is_unsigned);
}

/// `deserialize` (P6int.c 280-282): the integer read is stored by
/// `set_int`, so narrowed to the type's width.
pub const deserialize = shared.boxDeserializer(c.MVM_serialization_read_int, setter(.signed));

/// `serialize` (P6int.c 284-286): what `get_int` reads is written, the
/// value sign-extended from the type's width, for an unsigned type too
/// (D2).
pub const serialize = shared.boxSerializer(c.MVM_serialization_write_int, getter(.signed));

// ---- the functions that allocate -------------------------------------------------

/// The type-level hooks that allocate or free REPR data, over the REPR's
/// allocator: `Source` is a struct type with `pub fn get()
/// std.mem.Allocator` (../P6int.zig returns `moar.mvm_allocator`, the unit
/// tests `std.testing.allocator`). A namespace of three functions with
/// their vtable slots' types (`deserializeStableSize`,
/// `deserializeReprData`, `gcFreeReprData`), plus
/// `newReprData`, which `Repr`'s declaration hands to
/// `shared.typeObjectFor` to make its `type_object_for`. It has no state.
pub fn TypeHooks(comptime Source: type) type {
    return struct {
        const Data = shared.ReprDataStore(Source, ReprData);

        /// The REPR data of a new type (P6int.c 32-37): 64 bits, signed,
        /// with the spec made.
        pub fn newReprData() *ReprData {
            const repr_data = Data.create();
            repr_data.bits = @bitSizeOf(c.MVMint64);
            repr_data.is_unsigned = 0;
            repr_data.composed = 0;
            makeStorageSpec(repr_data.bits, repr_data.is_unsigned, &repr_data.storage_spec);
            return repr_data;
        }

        /// `deserialize_repr_data` (P6int.c): the width and the signedness
        /// are read as the 64-bit integers that were written, the width is
        /// checked, and only then is the REPR data filled, with the spec
        /// made. An STable that was stubbed has REPR data already, read
        /// from these same bytes by `deserializeStableSize`, and it is
        /// filled in place: no second block. An STable without REPR data
        /// gets a new block; that is the second STable that
        /// serialization.c reads the row of a repossessed STable into
        /// (`deserialize_stable`), which gives the block to the
        /// repossessed STable when the whole row has been read. Both reads
        /// throw when the data ends early and the check throws for a width
        /// no type can have; either leaves the STable as it was and no
        /// block behind (OB36: the block used to be allocated first). Any
        /// `unsigned` that is not 0 is read as 1, as `compose` stores it.
        /// Unlike `compose` this accepts no C type code (D7). The type
        /// then counts as composed and as used, from the moment it is
        /// stubbed: the compose that settled the two is not in the data,
        /// and the data may hold objects of the type that have not been
        /// asked for yet.
        pub fn deserializeReprData(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            const read_bits = c.MVM_serialization_read_int(tc, reader);
            const read_is_unsigned = c.MVM_serialization_read_int(tc, reader);

            if (!shared.isOneOf(&shared.integer_widths, read_bits))
                c.MVM_exception_throw_adhoc(tc, unsupported_size_format, read_bits);

            const held_repr_data: ?*ReprData = @ptrCast(@alignCast(st.*.REPR_data));
            const repr_data = held_repr_data orelse Data.create();
            repr_data.bits = @intCast(read_bits);
            repr_data.is_unsigned = @intFromBool(read_is_unsigned != 0);
            makeStorageSpec(repr_data.bits, repr_data.is_unsigned, &repr_data.storage_spec);

            repr_data.composed = 1;
            shared.noteTypeUsed(st);

            st.*.REPR_data = repr_data;
        }

        /// `deserialize_stable_size` (P6int.c): sets the size of the STable
        /// and, for an STable that has no REPR data, reads its REPR data
        /// with `deserializeReprData`. serialization.c calls this when it
        /// stubs an STable (`stub_stable`), with the reader at the STable's
        /// serialized REPR data, and restores the reader afterwards; it
        /// reads the STable itself later, or never. In between, other types
        /// are laid out from what this one answers for its storage spec:
        /// P6opaque sizes a class and places its attributes that way, and
        /// the reader comes to a class before the attribute types it
        /// stubbed for it. So the stub must answer its own width. With the
        /// default instead, a class read from the serialized data that also
        /// holds its 8-bit attribute type had eight bytes for the
        /// attribute, and another layout than a mixin type composed from it
        /// later in the process (OB44). A throw of the read leaves the
        /// size set and the STable without REPR data.
        pub fn deserializeStableSize(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            st.*.size = @sizeOf(Instance);
            if (st.*.REPR_data == null) deserializeReprData(tc, st, reader);
        }

        /// `gc_free_repr_data` (P6int.c): frees the REPR data and clears
        /// the STable's pointer to it.
        pub const gcFreeReprData = Data.gcFreeReprData;
    };
}

// ---- the declaration and the table -------------------------------------------------

/// The P6int REPR over an allocator: its declaration and the vtable
/// `repr.Ops` builds from it. `Source` is a struct type with `pub fn get()
/// std.mem.Allocator`, the allocator of the REPR data: ../P6int.zig passes
/// one that returns `moar.mvm_allocator`, and its `MVMP6int_initialize`
/// returns the address of that `Repr(...).table` (the table itself is not
/// an exported symbol, as the C's is static); the unit tests pass one that
/// returns
/// `std.testing.allocator`, so the table they check is built from this same
/// declaration and differs from the shipped one only in the four slots
/// that allocate or free (`type_object_for`, `deserialize_repr_data`,
/// `deserialize_stable_size`, `gc_free_repr_data`). `Repr(Source)` is the
/// namespace
///
/// ```zig
/// struct {
///     pub const Hooks = TypeHooks(Source);  // the four hooks that allocate or free
///     pub const declaration = struct { ... }; // slot name => function, below
///     pub const table: c.MVMREPROps = repr.Ops(declaration);
/// }
/// ```
///
/// with no state; one `table` exists per `Source`.
pub fn Repr(comptime Source: type) type {
    return struct {
        /// The hooks that allocate or free REPR data, over `Source`'s
        /// allocator.
        pub const Hooks = TypeHooks(Source);

        /// The REPR as `repr.Ops` reads it: each public declaration fills
        /// the vtable slot of its name (the nested `box_funcs` the slots of
        /// `MVMREPROps_Boxing`), in the C table's order. Of the slots not
        /// declared, eight have no default function and are null:
        /// `initialize`, `change_type`, `gc_mark`, `gc_free`, `gc_cleanup`,
        /// `gc_mark_repr_data`, `unmanaged_size` and `describe_refs` (a
        /// box holds no reference and owns no memory; the type's REPR data
        /// is freed by `gc_free_repr_data`, which is declared). Every other
        /// one gets its `MVM_REPR_DEFAULT_*` function: `attr_funcs`,
        /// `pos_funcs`, `ass_funcs`, `elems` and the num, str and boxed-ref
        /// slots of `box_funcs`. That is P6int.c's table, slot for slot
        /// (test/p6int_vtable_c.tsv).
        pub const declaration = struct {
            pub const name = "P6int";
            pub const ID = c.MVM_REPR_ID_P6int;
            // `table` below is built from this struct, and this slot refers
            // to `table`: a cycle that compiles because the slot needs only
            // `&table`, the address of a container-level constant (see
            // ../VMArray.zig).
            pub const type_object_for = shared.typeObjectFor(&table, Instance, Hooks.newReprData);
            /// Notes that the type has an object, then the collector's
            /// function. serialization.c allocates boxes of BOOTInt with
            /// the collector's function directly and relies on
            /// `initialize` being null; it skips the note, which BOOTInt
            /// does not need (the int cache is filled through this slot
            /// when the VM starts).
            pub const allocate = shared.allocate;
            pub const copy_to = copyTo;
            pub const box_funcs = struct {
                pub const set_int = setter(.signed);
                pub const get_int = getter(.signed);
                pub const set_uint = setter(.unsigned);
                pub const get_uint = getter(.unsigned);
            };
            pub const get_storage_spec = getStorageSpec;
            pub const serialize = functions.serialize;
            pub const deserialize = functions.deserialize;
            pub const serialize_repr_data = serializeReprData;
            pub const deserialize_repr_data = Hooks.deserializeReprData;
            pub const deserialize_stable_size = Hooks.deserializeStableSize;
            pub const gc_free_repr_data = Hooks.gcFreeReprData;
            pub const compose = functions.compose;
            pub const spesh = functions.spesh;
        };

        /// P6int's vtable over `Source`'s allocator, with static storage
        /// as the C's `P6int_this_repr`. `declaration.type_object_for`
        /// holds its address (see there).
        pub const table: c.MVMREPROps = repr.Ops(declaration);
    };
}

// ---- the specializer ---------------------------------------------------------------

/// The box rewrite, one body for `box_i` (`.signed`) and `box_u`
/// (`.unsigned`) (P6int.c 291-318 and 320-346, the same text but for the
/// letter). For a 64-bit type without a finalizer the instruction becomes
///
///     sp_fastbox_i target, sizeof(MVMP6int), <spesh slot of the STable>,
///                  offsetof(MVMP6int, body.value), value
///
/// (`sp_fastbox_u` for `box_u`), or, when the type is in the int cache,
/// `sp_fastbox_i_ic` (`sp_fastbox_u_ic`) with a sixth operand, the type's
/// cache slot: 0 for BOOTInt, the next ones for the `int_box` types of
/// HLL configurations (D9). The comment is "box_i into a <the type's debug
/// name>" ("box_u into a ..."). The type register's use by the instruction
/// is deleted and the target is known to be a concrete object of the type.
/// The calls are in the C's order, so the spesh slot gets the same number.
/// Every other type is left alone: 32, 16 and 8 bits and below, and a
/// 64-bit type with a finalizer (D8).
///
/// The size operand is `st->size` narrowed to the 16-bit literal, as the C
/// stores it; the sixth operand is written for both forms, as the C writes
/// it (-1 for a type outside the cache, which `sp_fastbox_i` does not
/// read).
fn boxRewrite(comptime signedness: Signedness, tc: Tc, st: St, graph: shared.Graph, ins: shared.Ins) void {
    const letter = switch (signedness) {
        .signed => "i",
        .unsigned => "u",
    };
    const fastbox_op: c.MVMuint16 = @field(c, "MVM_OP_sp_fastbox_" ++ letter);
    const fastbox_int_cache_op: c.MVMuint16 = @field(c, "MVM_OP_sp_fastbox_" ++ letter ++ "_ic");

    if (shared.reprDataOf(ReprData, st).*.bits == 64 and (st.*.mode_flags & c.MVM_FINALIZE_TYPE) == 0) {
        const int_cache_type_index = c.MVM_intcache_type_index(tc, st.*.WHAT);
        const target_facts = c.MVM_spesh_get_facts(tc, graph, ins.*.operands[0]);
        const orig_operands = ins.*.operands;

        c.MVM_spesh_graph_add_comment(tc, graph, ins, "box_" ++ letter ++ " into a %s", c.MVM_6model_get_stable_debug_name(tc, st));

        // The instruction allocates without calling `allocate`, with the
        // width baked in: the type counts as used from here on.
        shared.noteTypeUsed(st);

        ins.*.info = c.MVM_op_get_op(if (int_cache_type_index < 0) fastbox_op else fastbox_int_cache_op);
        ins.*.operands = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, 6 * @sizeOf(c.MVMSpeshOperand))));
        ins.*.operands[0] = orig_operands[0];
        ins.*.operands[1].lit_i16 = @bitCast(@as(c.MVMuint16, @truncate(st.*.size)));
        ins.*.operands[2].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(st));
        ins.*.operands[3].lit_i16 = comptime shared.valueOffset(Instance);
        ins.*.operands[4] = orig_operands[1];
        ins.*.operands[5].lit_i16 = @truncate(int_cache_type_index);
        c.MVM_spesh_usages_delete_by_reg(tc, graph, orig_operands[2], ins);
        target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE;
        target_facts.*.type = st.*.WHAT;
    }
}

/// The `sp_get_*` instruction that reads a box of exactly `bits` bits for
/// `signedness`, or null when no stored width has that many (P6int.c
/// 351-354 and 376-379). Unlike the box functions this goes by the exact
/// width: 8 bits has its instruction, while 4, 2 and 1 bits have none,
/// although they are stored as one byte (D8). For `.signed` it expands to
///
/// ```zig
/// if (bits == 64) return c.MVM_OP_sp_get_i64;
/// if (bits == 32) return c.MVM_OP_sp_get_i32;
/// if (bits == 16) return c.MVM_OP_sp_get_i16;
/// if (bits == 8) return c.MVM_OP_sp_get_i8;
/// return null;
/// ```
inline fn directReadOpFor(comptime signedness: Signedness, bits: c.MVMint16) ?c.MVMuint16 {
    inline for (stored_widths) |width| {
        if (bits == width.bits) return comptime width.directReadOp(signedness);
    }
    return null;
}

/// The unbox rewrite, one body for `unbox_i` and `decont_i` (`.signed`)
/// and for `unbox_u` and `decont_u` (`.unsigned`) (P6int.c 348-371 and
/// 373-396): a type of exactly 64, 32, 16 or 8 bits gets
/// `shared.lowerToDirectRead` with the `sp_get_*` of its width and that
/// signedness (which rewrites only an object known to be concrete, OB183's
/// sibling, and leaves the `decont_*` of a type with a container spec,
/// which is the container's fetch: OB225, as the C does since its fix);
/// every other type is left alone. A finalizer does not matter here.
fn unboxRewrite(comptime signedness: Signedness, tc: Tc, st: St, graph: shared.Graph, ins: shared.Ins) void {
    if (directReadOpFor(signedness, shared.reprDataOf(ReprData, st).*.bits)) |direct_read_op|
        shared.lowerToDirectRead(Instance, tc, st, graph, ins, direct_read_op);
}

/// The REPR's `spesh` (P6int.c 288-399): `box_i` and `box_u` go to
/// `boxRewrite`, `unbox_i`, `decont_i`, `unbox_u` and `decont_u` to
/// `unboxRewrite`, each with the signedness of the instruction, not of the
/// type; every other instruction is left as it is.
pub fn spesh(tc: Tc, st: St, graph: shared.Graph, basic_block: shared.BasicBlock, ins: shared.Ins) callconv(.c) void {
    _ = basic_block;
    switch (moar.opcodeOf(ins.*.info)) {
        c.MVM_OP_box_i => boxRewrite(.signed, tc, st, graph, ins),
        c.MVM_OP_box_u => boxRewrite(.unsigned, tc, st, graph, ins),
        c.MVM_OP_unbox_i, c.MVM_OP_decont_i => unboxRewrite(.signed, tc, st, graph, ins),
        c.MVM_OP_unbox_u, c.MVM_OP_decont_u => unboxRewrite(.unsigned, tc, st, graph, ins),
        else => {},
    }
}
