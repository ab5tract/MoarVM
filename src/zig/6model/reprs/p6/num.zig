//! The P6num REPR's functions: the native floating-point box (`MVMP6num`,
//! src/6model/reprs/P6num.h), as src/6model/reprs/P6num.c does them, and
//! the REPR's declaration and table over an allocator (`Repr`). The
//! allocator and the export are in ../P6num.zig; what P6num shares with
//! P6int and P6str is in shared.zig.
//!
//! A P6num type has a width, `bits` in its REPR data, and its boxes hold
//! one number in a union of two members (`value.n64`, `value.n32`). The C
//! repeats one two-armed `switch (repr_data->bits)` in `copy_to`, `set_num`
//! and `get_num`. Here:
//!
//! - `stored_widths` states the two stored widths once, each with its union
//!   member, and `storage` says which `bits` chooses which: 32 its own,
//!   every other value the 64-bit one;
//! - `storeArm`, `loadArm`, `copyArm` and `alignArm` are each one body,
//!   generic over the width, reached through `shared.byWidth`, which
//!   generates the switch on the stored width;
//! - the spesh hook's two rewrites are the shared ones
//!   (`shared.boxIntoNewObject`, `shared.lowerToDirectRead`); which types
//!   get them is P6num's own.
//!
//! What the C does is kept, including what looks like an accident; each
//! such place names its entry of traces/llm/bench/p6-differences.md (C1 to
//! C9, D1 to D15; D15 is at `compose`). P6num is not P6int with another
//! type: its `compose` leaves the width alone where P6int's resets it (C2),
//! its deserializer accepts the integer widths (C4), and its unbox rewrite
//! fires for a width of 0 (C8).
//!
//! Pointers. `data` is where the value lies: the body of a box, or a place
//! inside the body of another object (a P6opaque attribute, a CStruct
//! member) at whatever offset that object's layout gives. It is therefore
//! read and written as an unaligned union (`shared.valueAt`), and the bytes past
//! the width are not touched. The STable's REPR data is loaded as the C
//! loads it and read without a NULL test, except in `get_storage_spec`,
//! the one function whose C tests it: every P6num STable a program can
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

/// This file, for `Repr`'s declaration: there a slot has its vtable name,
/// and four of the functions below have that name too (`serialize`,
/// `deserialize`, `compose`, `spesh`), so the declaration names them through
/// this.
const functions = @This();

/// The object, its body, the union in the body and the REPR data, all
/// defined once, in P6num.h.
const Instance = c.MVMP6num;
const Body = c.MVMP6numBody;
const Value = @FieldType(Body, "value");
const ReprData = c.MVMP6numREPRData;

// ---- the layouts ---------------------------------------------------------------

// Generates nothing: what the code below and its C readers rely on. The
// value is the body's first and only field, an eight-byte union, 24 bytes
// into the object, and the REPR data is one 16-bit field, the storage
// spec (nativecall.c reads it: D12) and the byte that says the type is
// composed. `layout_probe.c` gives the C
// compiler's values for the same, which test/p6num_test.zig compares with
// translate-c's.
comptime {
    std.debug.assert(@sizeOf(Body) == 8);
    std.debug.assert(@offsetOf(Body, "value") == 0);
    std.debug.assert(@sizeOf(Value) == 8);
    std.debug.assert(@sizeOf(Instance) == 32);
    std.debug.assert(shared.valueOffset(Instance) == 24);
    std.debug.assert(@sizeOf(ReprData) == 16);
    std.debug.assert(@offsetOf(ReprData, "bits") == 0);
    std.debug.assert(@offsetOf(ReprData, "storage_spec") == 2);
    std.debug.assert(@offsetOf(ReprData, "composed") == 14);
    std.debug.assert(@FieldType(ReprData, "composed") == c.MVMuint8);
    std.debug.assert(@FieldType(ReprData, "bits") == c.MVMint16);
}

// ---- the stored widths -----------------------------------------------------------

/// One stored width: how many bits, and the name of the union member that
/// holds a number of that width.
pub const Width = struct {
    bits: comptime_int,
    member: []const u8,

    /// That member's type in the header: `MVMnum32` for the 32-bit row.
    pub fn Member(comptime width: Width) type {
        return @FieldType(Value, width.member);
    }
};

/// The two widths a box is stored in, in the order of the union's members.
pub const stored_widths = [_]Width{
    .{ .bits = 64, .member = "n64" },
    .{ .bits = 32, .member = "n32" },
};

/// Which `bits` is stored in which width, for `shared.byWidth`: 32 in its
/// own, and every other value in 64 bits, the C's `default:` arm. Since the
/// ported-bugs interlude the only other value a type can hold is 64: compose
/// and the deserializer check a width before they store it (until then the
/// arm also took what a failed compose left or the deserializer accepted:
/// 16, 8, 1, 0, 128, a negative number; C4, D1).
pub const storage = .{
    .exact = stored_widths[1..2],
    .otherwise = stored_widths[0],
};

// Generates nothing: the table against the header. Each row's member
// exists and is a float of the row's width, and the union has no member the
// table does not name, so a member added to P6num.h fails the build here.
comptime {
    for (stored_widths) |width| {
        if (@typeInfo(width.Member()).float.bits != width.bits)
            @compileError("num.zig: value." ++ width.member ++ " is not the float the width table says");
    }
    if (@typeInfo(Value).@"union".field_names.len != stored_widths.len)
        @compileError("num.zig: MVMP6numBody's union has a member the width table does not name");
}

// ---- the box functions and copy_to -----------------------------------------------

/// The store of `set_num` for one width: `value` converted to the width
/// (the C's `(MVMnum32)value`: rounded to the nearest num32, a magnitude
/// past the largest becoming an infinity; the 64-bit row stores it as it
/// is) into the member of that width. Only that member's bytes are written.
fn storeArm(comptime width: Width, data: ?*anyopaque, value: c.MVMnum64) void {
    @field(shared.valueAt(Value, data).*, width.member) = @floatCast(value);
}

/// The read of `get_num` for one width: the member of that width, widened
/// to a num64 (exact for a num32).
fn loadArm(comptime width: Width, data: ?*anyopaque) c.MVMnum64 {
    return @field(shared.valueAt(Value, data).*, width.member);
}

/// `copy_to` for one width: the member of that width from one body to the
/// other.
fn copyArm(comptime width: Width, source: ?*anyopaque, destination: ?*anyopaque) void {
    @field(shared.valueAt(Value, destination).*, width.member) = @field(shared.valueAt(Value, source).*, width.member);
}

/// The alignment `mk_storage_spec` writes for one width, the C's
/// `ALIGNOF(MVMnum32)`.
fn alignArm(comptime width: Width) c.MVMuint16 {
    return @alignOf(width.Member());
}

/// `set_num` (P6num.c 57-63): stores `value` in the width the type's `bits`
/// chooses (`storage`). It expands to
///
/// ```zig
/// const bits = shared.reprDataOf(ReprData, st).*.bits;
/// if (bits == 32) return storeArm(<32-bit row>, data, value); // value.n32 = @floatCast(value)
/// return storeArm(<64-bit row>, data, value);                 // value.n64 = value
/// ```
pub fn setNum(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: c.MVMnum64) callconv(.c) void {
    _ = tc;
    _ = root;
    shared.byWidth(void, storage, shared.reprDataOf(ReprData, st).*.bits, storeArm, .{ data, value });
}

/// `get_num` (P6num.c 65-71): reads the width the type's `bits` chooses, as
/// a num64. It expands as `setNum` does, with `loadArm` in the arms.
pub fn getNum(tc: Tc, st: St, root: Obj, data: ?*anyopaque) callconv(.c) c.MVMnum64 {
    _ = tc;
    _ = root;
    return shared.byWidth(c.MVMnum64, storage, shared.reprDataOf(ReprData, st).*.bits, loadArm, .{data});
}

/// `copy_to` (P6num.c 47-55): the value in the width the type's `bits`
/// chooses, from `source` to `destination`. The destination's bytes past
/// the width are left as they are.
pub fn copyTo(tc: Tc, st: St, source: ?*anyopaque, destination_root: Obj, destination: ?*anyopaque) callconv(.c) void {
    _ = tc;
    _ = destination_root;
    shared.byWidth(void, storage, shared.reprDataOf(ReprData, st).*.bits, copyArm, .{ source, destination });
}

// ---- the storage spec ------------------------------------------------------------

/// The spec of a type without REPR data (P6num.c `default_storage_spec`):
/// 64 bits.
pub const default_storage_spec: c.MVMStorageSpec = .{
    .inlineable = c.MVM_STORAGE_SPEC_INLINED,
    .bits = @bitSizeOf(c.MVMnum64),
    .@"align" = @alignOf(c.MVMnum64),
    .boxed_primitive = c.MVM_STORAGE_SPEC_BP_NUM,
    .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_NUM,
    .is_unsigned = 0,
};

/// `mk_storage_spec` (P6num.c 6-17): fills `spec` from the REPR data's
/// `bits`, which the C passes as `MVMuint16` and which is a width that was
/// checked (its callers store nothing else); the alignment is that of the
/// width `bits` is stored in (`storage`: a num32's for 32, a num64's
/// otherwise).
fn makeStorageSpec(bits: c.MVMint16, spec: *c.MVMStorageSpec) void {
    spec.bits = @bitCast(bits);
    spec.inlineable = c.MVM_STORAGE_SPEC_INLINED;
    spec.boxed_primitive = c.MVM_STORAGE_SPEC_BP_NUM;
    spec.can_box = c.MVM_STORAGE_SPEC_CAN_BOX_NUM;
    spec.is_unsigned = 0;
    spec.@"align" = shared.byWidth(c.MVMuint16, storage, bits, alignArm, .{});
}

/// `get_storage_spec` (P6num.c): the type's own spec, or
/// `default_storage_spec` without REPR data.
pub const getStorageSpec = shared.storageSpecGetter(ReprData, &default_storage_spec);

// ---- compose ---------------------------------------------------------------------

/// The C type codes `compose` accepts for `bits` (P6num.h, the `switch` in
/// P6num.c's `compose`) and the C type each stands for, for
/// `shared.bitsOfCTypeCode`: -1 `float`, -2 `double`, -3 `long double` (D6).
/// The width is that type's on the build's platform, so the long double
/// code is 128 bits on x86-64, which the check then refuses with that
/// width in its message (C5). Any other negative value is no code: it goes
/// to the width check as it is and is in the message with its sign (D6).
const c_type_codes = .{
    .{ c.MVM_P6NUM_C_TYPE_FLOAT, f32 },
    .{ c.MVM_P6NUM_C_TYPE_DOUBLE, f64 },
    .{ c.MVM_P6NUM_C_TYPE_LONGDOUBLE, c_longdouble },
};

/// The widths a P6num type can have (P6num.c `width_is_supported`):
/// `compose` and `deserialize_repr_data` accept these and no other. (Until
/// the ported-bugs interlude the deserializer accepted P6int's seven:
/// p6-differences.md C4.)
const supported_widths = [_]c.MVMint64{ 32, 64 };

/// The format of both width checks' throw; `compose` and
/// `deserialize_repr_data` pass the 64-bit integer they were given or read
/// (for a C type code, the width it stands for).
const unsupported_size_format = "MVMP6num: Unsupported num size (%" ++ c.PRId64 ++ "bit)";

/// The formats of `compose`'s refusal to change a type that is composed or
/// used; the argument is the type's debug name or `<anon>`. A type that is
/// composed (by a compose with the key, or by the deserializer) gets the
/// first, whether or not it has also been used; a type that was never
/// composed and has only been used gets the second.
const already_composed_format = "MVMP6num: Type %s is already composed with another width";
const already_in_use_format = "MVMP6num: Type %s is already in use and cannot be composed with another width";

/// `compose` (P6num.c `compose`): reads `{ float => { bits } }` and, when
/// the read and the check have passed, stores the width and makes the
/// storage spec from it. A compose that throws leaves the type exactly as
/// it was (until the ported-bugs interlude the width was stored before it
/// was checked: p6-differences.md C1, D13, D15).
///
/// - `bits` is read as a 64-bit integer, a C type code is replaced by its
///   width, and that 64-bit value is checked against 32 and 64: 65536 + 32
///   is refused, 65535 is no code. The message prints the value;
/// - `float` without `bits` (or with a null under it) leaves the width as
///   it is, where P6int takes 64 for its own (C2);
/// - without the `float` key nothing is read and nothing changes (the spec
///   is always the one of the width the type has), and the compose does not
///   count as the type's;
/// - once the type is composed or used (`shared.isSettled`), the other
///   width is refused, after the read and the width check: boxes,
///   attribute slots and specialised code were made with the width the
///   type has (C8, D5). The text is `already_composed_format` for a
///   composed type, whether or not it has also been used, and
///   `already_in_use_format` for one that was never composed and is in
///   use. The width the type has is accepted, and so is `float` without
///   `bits`.
pub fn compose(tc: Tc, st: St, info_hash: Obj) callconv(.c) void {
    const repr_data = shared.reprDataOf(ReprData, st);
    // The C copies the string constants; they do not change.
    const str_consts = &tc.*.instance.*.str_consts;

    const info = c.MVM_repr_at_key_o(tc, info_hash, str_consts.float_str);
    if (c.MVM_is_null(tc, info) != 0) return;
    const bits_object = c.MVM_repr_at_key_o(tc, info, str_consts.bits);

    var new_bits: c.MVMint64 = repr_data.*.bits;
    if (c.MVM_is_null(tc, bits_object) == 0) {
        new_bits = shared.bitsOfCTypeCode(c_type_codes, c.MVM_repr_get_int(tc, bits_object));
        if (!shared.isOneOf(&supported_widths, new_bits))
            c.MVM_exception_throw_adhoc(tc, unsupported_size_format, new_bits);
    }

    if (shared.isSettled(st, repr_data.*.composed) and new_bits != repr_data.*.bits) {
        const refusal_format: [*:0]const u8 = if (repr_data.*.composed != 0) already_composed_format else already_in_use_format;
        c.MVM_exception_throw_adhoc(tc, refusal_format, shared.nameForRefusal(tc, st));
    }

    repr_data.*.bits = @intCast(new_bits);
    makeStorageSpec(repr_data.*.bits, &repr_data.*.storage_spec);
    repr_data.*.composed = 1;
}

// ---- serialization ---------------------------------------------------------------

// `deserialize_stable_size` is `TypeHooks.deserializeStableSize`, with the
// functions that allocate: it reads the REPR data of a stub.

/// `serialize_repr_data` (P6num.c 166-169): the width, as the 16-bit value
/// the REPR data holds.
pub fn serializeReprData(tc: Tc, st: St, writer: Writer) callconv(.c) void {
    c.MVM_serialization_write_int(tc, writer, shared.reprDataOf(ReprData, st).*.bits);
}

/// `deserialize` (P6num.c 220-223): the num64 read is stored by `set_num`,
/// so rounded to a num32 for a 32-bit type.
pub const deserialize = shared.boxDeserializer(c.MVM_serialization_read_num, setNum);

/// `serialize` (P6num.c 225-227): what `get_num` reads is written, as a
/// num64 whatever the type's width.
pub const serialize = shared.boxSerializer(c.MVM_serialization_write_num, getNum);

// ---- the functions that allocate -------------------------------------------------

/// The type-level hooks that allocate or free REPR data, over the REPR's
/// allocator: `Source` is a struct type with `pub fn get()
/// std.mem.Allocator` (../P6num.zig returns `moar.mvm_allocator`, the unit
/// tests `std.testing.allocator`). A namespace of three functions with
/// their vtable slots' types (`deserializeStableSize`,
/// `deserializeReprData`, `gcFreeReprData`), plus
/// `newReprData`, which `Repr`'s declaration hands to
/// `shared.typeObjectFor` to make its `type_object_for`. It has no state.
pub fn TypeHooks(comptime Source: type) type {
    return struct {
        const Data = shared.ReprDataStore(Source, ReprData);

        /// The REPR data of a new type (P6num.c 26-30): 64 bits, with the
        /// spec made.
        pub fn newReprData() *ReprData {
            const repr_data = Data.create();
            repr_data.bits = @bitSizeOf(c.MVMnum64);
            repr_data.composed = 0;
            makeStorageSpec(repr_data.bits, &repr_data.storage_spec);
            return repr_data;
        }

        /// `deserialize_repr_data` (P6num.c): the width is read as the
        /// 64-bit integer that was written and checked, and only then is
        /// the REPR data filled, with the spec made. An STable that was
        /// stubbed has REPR data already, read from these same bytes by
        /// `deserializeStableSize`, and it is filled in place: no second
        /// block. An STable without REPR data gets a new block; that is
        /// the second STable that serialization.c reads the row of a
        /// repossessed STable into (`deserialize_stable`), which gives the
        /// block to the repossessed STable when the whole row has been
        /// read. The read throws when the data ends
        /// early and the check throws for a width no type can have, with
        /// `compose`'s list and message; either leaves the STable as it
        /// was and no block behind (OB36: the block used to be allocated
        /// first). The type then counts as composed and as used, from the
        /// moment it is stubbed: the compose that settled the width is not
        /// in the data, and the data may hold objects of the type that
        /// have not been asked for yet.
        pub fn deserializeReprData(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            const read_bits = c.MVM_serialization_read_int(tc, reader);

            if (!shared.isOneOf(&supported_widths, read_bits))
                c.MVM_exception_throw_adhoc(tc, unsupported_size_format, read_bits);

            const held_repr_data: ?*ReprData = @ptrCast(@alignCast(st.*.REPR_data));
            const repr_data = held_repr_data orelse Data.create();
            repr_data.bits = @intCast(read_bits);
            makeStorageSpec(repr_data.bits, &repr_data.storage_spec);

            repr_data.composed = 1;
            shared.noteTypeUsed(st);

            st.*.REPR_data = repr_data;
        }

        /// `deserialize_stable_size` (P6num.c): sets the size of the STable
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
        /// holds its 32-bit attribute type had eight bytes for the
        /// attribute, and another layout than a mixin type composed from it
        /// later in the process (OB44). A throw of the read leaves the
        /// size set and the STable without REPR data.
        pub fn deserializeStableSize(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            st.*.size = @sizeOf(Instance);
            if (st.*.REPR_data == null) deserializeReprData(tc, st, reader);
        }

        /// `gc_free_repr_data` (P6num.c): frees the REPR data and clears
        /// the STable's pointer to it.
        pub const gcFreeReprData = Data.gcFreeReprData;
    };
}

// ---- the specializer ---------------------------------------------------------------

/// The REPR's `spesh` (P6num.c 229-287), each rewrite with P6num's own
/// condition (D8):
///
/// - `box_n` into a type of 64 bits without a finalizer becomes
///   `sp_fastcreate` then `sp_bind_n` (`shared.boxIntoNewObject`), and the
///   type is noted as used: the two allocate without calling `allocate`,
///   with the width baked in. (The note is here and not in
///   `boxIntoNewObject`, which P6str uses too.) A 32-bit type and a type
///   with a finalizer are left alone;
/// - `unbox_n` and `decont_n` of a type of 64 bits become `sp_get_n`
///   (`shared.lowerToDirectRead`) on an object known to be concrete
///   (OB183's sibling). A `decont_n` of a type with a container spec is
///   left alone: it is the container's fetch (OB225, open in the C). A
///   finalizer does not matter here. A 32-bit type is left alone. (The C
///   also took a width of 0 here, which a failed compose could leave; no
///   path stores one any more.)
/// - every other instruction is left as it is.
pub fn spesh(tc: Tc, st: St, graph: shared.Graph, basic_block: shared.BasicBlock, ins: shared.Ins) callconv(.c) void {
    const repr_data = shared.reprDataOf(ReprData, st);
    switch (moar.opcodeOf(ins.*.info)) {
        c.MVM_OP_box_n => if (repr_data.*.bits == 64 and (st.*.mode_flags & c.MVM_FINALIZE_TYPE) == 0) {
            shared.noteTypeUsed(st);
            shared.boxIntoNewObject(Instance, tc, st, graph, basic_block, ins, c.MVM_OP_sp_bind_n);
        },
        c.MVM_OP_unbox_n, c.MVM_OP_decont_n => if (repr_data.*.bits == 64)
            shared.lowerToDirectRead(Instance, tc, st, graph, ins, c.MVM_OP_sp_get_n),
        else => {},
    }
}

// ---- the declaration and the table -------------------------------------------------

/// The P6num REPR over an allocator: its declaration and the vtable
/// `repr.Ops` builds from it. `Source` is a struct type with `pub fn get()
/// std.mem.Allocator`, the allocator of the REPR data: ../P6num.zig passes
/// one that returns `moar.mvm_allocator`, and its `MVMP6num_initialize`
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
        /// `pos_funcs`, `ass_funcs`, `elems` and the int, uint, str and boxed-ref
        /// slots of `box_funcs`. That is P6num.c's table, slot for slot
        /// (test/p6num_vtable_c.tsv).
        pub const declaration = struct {
            pub const name = "P6num";
            pub const ID = c.MVM_REPR_ID_P6num;
            // `table` below is built from this struct, and this slot refers
            // to `table`: a cycle that compiles because the slot needs only
            // `&table`, the address of a container-level constant (see
            // ../VMArray.zig).
            pub const type_object_for = shared.typeObjectFor(&table, Instance, Hooks.newReprData);
            /// Notes that the type has an object, then the collector's
            /// function, as P6num.c's `allocate`.
            pub const allocate = shared.allocate;
            pub const copy_to = copyTo;
            pub const box_funcs = struct {
                pub const set_num = setNum;
                pub const get_num = getNum;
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

        /// P6num's vtable over `Source`'s allocator, with static storage
        /// as the C's `P6num_this_repr`. `declaration.type_object_for`
        /// holds its address (see there).
        pub const table: c.MVMREPROps = repr.Ops(declaration);
    };
}
