//! What the three native box REPRs share: P6int (int.zig), P6num (num.zig)
//! and P6str (str.zig), the ports of src/6model/reprs/P6int.c, P6num.c and
//! P6str.c. A piece is here where the C text of two or three of them is the
//! same up to a type or a constant; where they differ
//! (traces/llm/bench/p6-differences.md) each keeps its own code in its own
//! file.
//!
//! Every piece is generic at compile time over the REPR's own types, takes
//! no runtime parameter the C does not have and adds no indirection: a
//! function here that returns a function (`typeObjectFor`,
//! `deserializeStableSize`, `storageSpecGetter`, `boxDeserializer`,
//! `boxSerializer`) generates one function per REPR, with that REPR's types
//! and constants written in, which is what the REPR puts in its table.
//!
//! | Piece | P6int passes | P6num passes | P6str passes |
//! |---|---|---|---|
//! | `typeObjectFor` | its table, `c.MVMP6int`, its `newReprData` | its table, `c.MVMP6num`, its `newReprData` | its table, `c.MVMP6str`, `null` (no REPR data) |
//! | `deserializeStableSize` | not used (its own, in its `TypeHooks`, also reads the type's REPR data) | as P6int | `c.MVMP6str` |
//! | `ReprDataStore` | its allocator, `c.MVMP6intREPRData` | its allocator, `c.MVMP6numREPRData` | not used |
//! | `storageSpecGetter` | `c.MVMP6intREPRData`, its default spec | `c.MVMP6numREPRData`, its default spec | not used (one static spec) |
//! | `byWidth` | its stored widths: 64, 32, 16, otherwise 8 bits | its stored widths: 32, otherwise 64 bits | not used |
//! | `bitsOfCTypeCode` | the eight integer C type codes | the three num C type codes | not used |
//! | `isOneOf` | with `integer_widths`, in `compose` and `deserialize_repr_data` | with its own two widths, in `compose` and `deserialize_repr_data` | not used |
//! | `boxDeserializer`, `boxSerializer` | the int reader and writer, its signed setter and getter | the num reader and writer, `set_num`, `get_num` | not used (it stores through the write barrier itself) |
//! | `allocate`, `noteTypeUsed` | its `allocate` slot; the note also in its box rewrite and its deserializer | the same | not used (its slot is the collector's function) |
//! | `valueAt` | its union | its union | its string pointer |
//! | `reprDataOf` | `c.MVMP6intREPRData` | `c.MVMP6numREPRData` | not used |
//! | `lowerToDirectRead` | `c.MVMP6int`, the `sp_get_*` of the width | `c.MVMP6num`, `sp_get_n` | `c.MVMP6str`, `sp_get_s` |
//! | `decontIsAFetch` | inside `lowerToDirectRead`, which leaves the `decont_*` of a container type (OB225) | as P6int | as P6int |
//! | `boxIntoNewObject` | not used (its box rewrite is one `sp_fastbox_*` instruction) | `c.MVMP6num`, `sp_bind_n` | `c.MVMP6str`, `sp_bind_s_nowb` |
//! | `valueOffset` | in its layout assert and in its box rewrite (`boxRewrite`); its unbox rewrite gets it inside `lowerToDirectRead` | in its layout assert; its spesh hook gets it only inside the shared rewrites (`lowerToDirectRead`, `boxIntoNewObject`) | as P6num |
//! | `exportSymbols` | the four symbols of P6int.h | the one of P6num.h | the three of P6str.h |
//!
//! P6opaque (reprs/p6opaque/) takes from here the pointer types,
//! `noteTypeUsed` and, for its own hook, `decontIsAFetch`: the one question
//! the four hooks ask before they lower a `decont_*`.
//!
//! Nothing here is exported (`exportSymbols` exports only where a REPR's
//! top file calls it, and the unit tests do not), so the unit tests link
//! this file beside libmoar.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

// The pointer types of the vtable slots, as translate-c gives them. The
// thread context and the STable are never NULL. A root object is NULL in
// the serializers' getter calls, and the meta-object given to
// `type_object_for` is NULL for the boot types: neither is dereferenced
// here.
pub const Tc = [*c]c.MVMThreadContext;
pub const St = [*c]c.MVMSTable;
pub const Obj = [*c]c.MVMObject;
pub const Reader = [*c]c.MVMSerializationReader;
pub const Writer = [*c]c.MVMSerializationWriter;
pub const Graph = [*c]c.MVMSpeshGraph;
pub const BasicBlock = [*c]c.MVMSpeshBB;
pub const Ins = [*c]c.MVMSpeshIns;

// ---- reading the pointers ------------------------------------------------------

/// The native value at `data`, the C's `((Body *)data)->value`, as a pointer
/// to `Value` (the type of the body's `value` field: P6int's and P6num's
/// union, P6str's string pointer) with no alignment assumed. `data` is the
/// body of a box or a place inside the body of another object (a P6opaque
/// attribute, a CStruct member) at whatever offset that object's layout
/// gives, so the value is read and written unaligned, and only the bytes of
/// the member used are touched.
pub inline fn valueAt(comptime Value: type, data: ?*anyopaque) [*c]align(1) Value {
    return @ptrCast(data);
}

/// The STable's REPR data as the C loads it, `(Data *)st->REPR_data`, for
/// the REPR data struct `Data` (P6int's, P6num's). It is not tested for
/// NULL: a caller that reads through it faults on an STable without REPR
/// data, as the C does.
pub inline fn reprDataOf(comptime Data: type, st: St) [*c]Data {
    return @ptrCast(@alignCast(st.*.REPR_data));
}

// ---- the object layout -------------------------------------------------------

/// `offsetof(Instance, body.value)` as the `MVMint16` literal the spesh
/// rewrites store: where the native value of a box of the REPR whose object
/// struct is `Instance` lies (24 for all three: the object header, then the
/// body, whose first and only field is `value`). The compiler checks that
/// it fits, where the C would truncate.
pub fn valueOffset(comptime Instance: type) c.MVMint16 {
    return @offsetOf(Instance, "body") + @offsetOf(@FieldType(Instance, "body"), "value");
}

// ---- type_object_for and deserialize_stable_size -------------------------------

/// The `type_object_for` function of the REPR whose table is `this_repr`
/// and whose object struct is `Instance` (P6int.c 27-45, P6num.c 21-37,
/// P6str.c 8-18). It generates one function per REPR, which does what the
/// three C functions do in the same order: a new STable for `this_repr` and
/// the meta-object, rooted while the type object is allocated and, where
/// the REPR has REPR data, `new_repr_data()` makes it; then `WHAT` set
/// through the write barrier, `size = sizeof(Instance)` and the REPR data
/// stored. The result is `st->WHAT`.
///
/// `new_repr_data` is a function without parameters that returns a pointer
/// to the REPR's initialised REPR data, or `null` for a REPR that has none,
/// whose `REPR_data` then stays as `MVM_gc_allocate_stable` left it (NULL).
/// So `typeObjectFor(&table, c.MVMP6int, newReprData)` is
///
/// ```zig
/// fn typeObjectFor(tc: Tc, how: Obj) callconv(.c) Obj {
///     var st = c.MVM_gc_allocate_stable(tc, &table, how);
///     // rooted from here to the return
///     const type_object = c.MVM_gc_allocate_type_object(tc, st);
///     const repr_data = newReprData();
///     moar.assignRef(tc, &st.*.header, &st.*.WHAT, type_object);
///     st.*.size = @sizeOf(c.MVMP6int);
///     st.*.REPR_data = repr_data;
///     return st.*.WHAT;
/// }
/// ```
///
/// and with `null` the two `repr_data` lines are absent. The table is a
/// parameter because it is built from this function (the C refers to its
/// static `P6int_this_repr`): a REPR passes the address of its own table,
/// `pub const type_object_for = shared.typeObjectFor(&table, Instance, Hooks.newReprData);`
/// in P6int's and P6num's declarations, and with `null` as the last
/// argument in P6str's.
pub fn typeObjectFor(
    comptime this_repr: *const c.MVMREPROps,
    comptime Instance: type,
    comptime new_repr_data: anytype,
) fn (Tc, Obj) callconv(.c) Obj {
    const has_repr_data = @TypeOf(new_repr_data) != @TypeOf(null);
    return struct {
        fn typeObjectFor(tc: Tc, how: Obj) callconv(.c) Obj {
            var st = c.MVM_gc_allocate_stable(tc, this_repr, how);
            const temp_root = moar.root(tc, &st);
            defer temp_root.pop(tc);
            const type_object = c.MVM_gc_allocate_type_object(tc, st);
            const repr_data = if (has_repr_data) new_repr_data() else {};
            moar.assignRef(tc, &st.*.header, &st.*.WHAT, type_object);
            st.*.size = @sizeOf(Instance);
            if (has_repr_data) st.*.REPR_data = repr_data;
            return st.*.WHAT;
        }
    }.typeObjectFor;
}

// ---- the type's "used" byte --------------------------------------------------------

// `MVMSTable` (6model.h) ends in three bytes, the last of them
// `type_has_been_used`, and five bytes of padding: the byte was put in the
// padding, so the struct is 168 bytes as before it and no STable grew.
comptime {
    std.debug.assert(@sizeOf(c.MVMSTable) == 168);
    std.debug.assert(@offsetOf(c.MVMSTable, "type_has_been_used") == 162);
    std.debug.assert(@FieldType(c.MVMSTable, "type_has_been_used") == c.MVMuint8);
}

/// Notes that the type of `st` has been used: an object of it is being
/// allocated, a fast allocation of it is being emitted into specialised
/// code, or its REPR data was read from serialized data (which may hold
/// objects of it). `compose` of P6int and of P6num then refuses to change
/// the type's width or signedness.
///
/// The byte has other setters than the callers of this function, and what
/// `compose` here reads may come from any of them. All of them (the list
/// of 6model.h's comment on `type_has_been_used`):
///
/// - P6int and P6num, for their own type: `allocate`, the box rewrites of
///   `spesh` and `deserializeReprData`, which runs for a stub too (this
///   function; P6int.c and P6num.c in a build that has them in C);
/// - the array, for the array type: its `allocate`, the `create` arm of its
///   `spesh` and its `deserializeReprData` (vmarray/serial.zig and
///   vmarray/spesh.zig, through `serial.noteTypeUsed`, which is this
///   function again; VMArray.c in a build that has the array in C);
/// - src/spesh/args.c, for the slurpy positional array's type, where its
///   fast allocation is emitted;
/// - the array, for its element type: `compose` and `deserializeReprData`,
///   when the array type takes its slot kind from the element type's
///   storage spec (not for an object element type). This is the mark that
///   makes `compose` here refuse an array's P6int or P6num element type
///   another width;
/// - P6opaque (C), for an attribute's type: `compose` and
///   `deserialize_repr_data`, when the attribute is stored inline;
/// - the deserializer's `stub_object` (src/6model/serialization.c), for
///   the type of a concrete object it allocates as a stub.
///
/// This is 6model.h's `MVM_6model_note_type_used` itself, a static inline
/// function that translate-c hands over, so the C REPRs and these make the
/// same store:
///
/// ```zig
/// if (st.*.type_has_been_used == 0) st.*.type_has_been_used = 1;
/// ```
///
/// The byte is tested first, so that an allocation of a type that already
/// has an object does not write to the STable. The store is not
/// synchronized (traces/llm/bench/cfix-open-bugs.md has the windows that
/// leaves between threads).
pub inline fn noteTypeUsed(st: St) void {
    c.MVM_6model_note_type_used(st);
}

/// Whether `compose` of P6int and of P6num may still change what the type
/// is: not once the type is composed (`composed`: the REPR data's byte, set
/// by a compose with the REPR's key that succeeded and by the
/// deserializer) or has been used (the STable's byte, `noteTypeUsed`).
pub inline fn isSettled(st: St, composed: c.MVMuint8) bool {
    return composed != 0 or st.*.type_has_been_used != 0;
}

/// The name a refused compose prints for the type of `st`: its debug name,
/// or `<anon>` when it has none (the C's `*debug_name ? debug_name :
/// "<anon>"`).
pub inline fn nameForRefusal(tc: Tc, st: St) [*c]const u8 {
    const debug_name: [*c]const u8 = c.MVM_6model_get_stable_debug_name(tc, st);
    return if (debug_name[0] != 0) debug_name else "<anon>";
}

/// The `allocate` slot of P6int and of P6num (the static `allocate` of
/// P6int.c and of P6num.c): notes that the type has an object, then
/// allocates with the collector's function. P6str's slot is the
/// collector's function itself: a P6str type has nothing a compose could
/// change.
pub fn allocate(tc: Tc, st: St) callconv(.c) Obj {
    noteTypeUsed(st);
    return c.MVM_gc_allocate_object(tc, st);
}

/// The `deserialize_stable_size` function of a REPR whose object struct is
/// `Instance` and whose types have nothing to read when they are stubbed
/// (P6str.c 59-61): one function per REPR that stores `sizeof(Instance)`
/// in `st->size`. P6int and P6num do not use it: a stub of theirs also
/// gets the type's REPR data, which needs the REPR's allocator, so each
/// has its own function in its `TypeHooks`.
pub fn deserializeStableSize(comptime Instance: type) fn (Tc, St, Reader) callconv(.c) void {
    return struct {
        fn deserializeStableSize(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            _ = tc;
            _ = reader;
            st.*.size = @sizeOf(Instance);
        }
    }.deserializeStableSize;
}

// ---- REPR data -----------------------------------------------------------------

/// The allocation of one REPR's REPR data over that REPR's allocator: a
/// namespace of three functions and no state. `Source` is a struct type with
/// `pub fn get() std.mem.Allocator` (the REPR's top file returns its one
/// allocator, a unit test `std.testing.allocator`); `Data` is the REPR
/// data struct (`c.MVMP6intREPRData`, `c.MVMP6numREPRData`). Every block of
/// that struct is allocated and freed through these and only through them
/// (nothing outside the REPRs does either: p6-differences.md section 3).
pub fn ReprDataStore(comptime Source: type, comptime Data: type) type {
    return struct {
        /// A new block, not initialised, as the C's `MVM_malloc(sizeof
        /// (Data))`: the caller writes every field. Out of memory ends the
        /// process as `MVM_malloc` does.
        pub fn create() *Data {
            return Source.get().create(Data) catch c.MVM_panic_allocation_failed(@sizeOf(Data));
        }

        /// Frees a block `create` made.
        pub fn destroy(repr_data: *Data) void {
            Source.get().destroy(repr_data);
        }

        /// `gc_free_repr_data` (P6int.c, P6num.c): frees the STable's REPR
        /// data and clears the pointer, the C's `MVM_free_null`. The
        /// collector calls this when it frees the STable
        /// (`MVM_6model_stable_gc_free`). A repossessed STable's REPR data
        /// is freed the same way: serialization.c moves it into a second
        /// STable (`deserialize_stable`) and leaves that one to the
        /// collector, so no STable that is in use goes on without its
        /// data. An STable that has no REPR data (a stub whose serialized
        /// REPR data was refused) is left alone.
        pub fn gcFreeReprData(tc: Tc, st: St) callconv(.c) void {
            _ = tc;
            const repr_data: ?*Data = @ptrCast(@alignCast(st.*.REPR_data));
            if (repr_data) |held_repr_data| {
                destroy(held_repr_data);
                st.*.REPR_data = null;
            }
        }
    };
}

/// The `get_storage_spec` function of a REPR whose REPR data struct `Data`
/// has the field `storage_spec` (P6int.c and P6num.c `get_storage_spec`):
/// one function per REPR that returns the spec inside the STable's REPR
/// data, or `default_spec` when the STable has no REPR data. An STable
/// stubbed from serialized data is not one: it has its REPR data, and so
/// its own width, from the moment it is stubbed (the REPR's
/// `TypeHooks.deserializeStableSize`). The one that is left is a stub
/// whose serialized REPR data was refused; a repossessed STable keeps its
/// data while the row is read (`deserialize_stable` in serialization.c).
/// `default_spec` is the address of the REPR's
/// own constant, the C's static `default_storage_spec`. REPR data always
/// holds a width that was checked (the new type's 64, or what `compose` or
/// the deserializer accepted) and the spec made from it, so there is no
/// test for a width of 0 (until the ported-bugs interlude a failed compose
/// could leave one: p6-differences.md C6).
pub fn storageSpecGetter(
    comptime Data: type,
    comptime default_spec: *const c.MVMStorageSpec,
) fn (Tc, St) callconv(.c) [*c]const c.MVMStorageSpec {
    return struct {
        fn getStorageSpec(tc: Tc, st: St) callconv(.c) [*c]const c.MVMStorageSpec {
            _ = tc;
            const repr_data: ?*const Data = @ptrCast(@alignCast(st.*.REPR_data));
            if (repr_data) |held_repr_data| return &held_repr_data.storage_spec;
            return default_spec;
        }
    }.getStorageSpec;
}

// ---- the width ---------------------------------------------------------------

/// The dispatch on a type's `bits` to the width a value is stored in, which
/// generates what the C writes as `switch (repr_data->bits)` in `copy_to`,
/// in each box function and in `mk_storage_spec`. It is not the only place
/// that looks at `bits`: int.zig's `directReadOpFor` is a second generated
/// chain, by exact width; the spesh hooks compare `bits` with 64; and
/// `compose` and the deserializers check the width they were given against
/// the accepted widths (`isOneOf`) before they store it.
///
/// `stored` is a REPR's table of stored widths: `stored.exact` lists the
/// rows chosen when `bits` is exactly the row's `bits`, and
/// `stored.otherwise` is the row for every other value, the C's `default:`
/// arm. `arm` is a function
/// whose first parameter is a comptime row; it is instantiated once per row
/// and called as `arm(row, args...)`, and `Result` is what it returns. With
/// P6int's table (int.zig) the call
/// `byWidth(void, storage, bits, storeArm, .{ signedness, data, value })`
/// expands to
///
/// ```zig
/// if (bits == 64) return storeArm(<the 64-bit row>, signedness, data, value);
/// if (bits == 32) return storeArm(<the 32-bit row>, signedness, data, value);
/// if (bits == 16) return storeArm(<the 16-bit row>, signedness, data, value);
/// return storeArm(<the 8-bit row>, signedness, data, value);
/// ```
///
/// with each `storeArm` inlined, which compiles to the C's four-armed
/// switch. P6num's table has one exact row (32 bits); its other row is for
/// 64 bits, the only other width a P6num type can have.
pub inline fn byWidth(
    comptime Result: type,
    comptime stored: anytype,
    bits: c.MVMint16,
    comptime arm: anytype,
    args: anytype,
) Result {
    inline for (stored.exact) |width| {
        if (bits == width.bits) return @call(.always_inline, arm, .{width} ++ args);
    }
    return @call(.always_inline, arm, .{stored.otherwise} ++ args);
}

/// The width in bits that `compose` puts in place of a C type code (the
/// `switch` in P6int.c's and P6num.c's `compose`): a negative `bits` that
/// names a C type stands for that type's size on the build's platform.
///
/// `c_type_codes` is the REPR's list of `.{ code, Type }` pairs. The result
/// is `8 * sizeof(Type)` of the pair whose code `bits` equals, or `bits`
/// itself when it is no code. With P6num's three pairs it expands to
///
/// ```zig
/// if (bits == c.MVM_P6NUM_C_TYPE_FLOAT) return 32;      // 8 * @sizeOf(f32)
/// if (bits == c.MVM_P6NUM_C_TYPE_DOUBLE) return 64;     // 8 * @sizeOf(f64)
/// if (bits == c.MVM_P6NUM_C_TYPE_LONGDOUBLE) return 128; // 8 * @sizeOf(c_longdouble)
/// return bits;
/// ```
///
/// `bits` is the 64-bit integer `compose` was given, as the C switches on
/// its 64-bit local: only the codes themselves are codes (65535 is not -1).
pub inline fn bitsOfCTypeCode(comptime c_type_codes: anytype, bits: c.MVMint64) c.MVMint64 {
    inline for (c_type_codes) |c_type_code| {
        if (bits == c_type_code[0]) return 8 * @sizeOf(c_type_code[1]);
    }
    return bits;
}

/// The widths P6int's `compose` and `deserialize_repr_data` accept (P6int.c
/// `width_is_supported`). P6num has its own two (num.zig).
pub const integer_widths = [_]c.MVMint64{ 1, 2, 4, 8, 16, 32, 64 };

/// Whether `bits` is one of `accepted`: the comparison chain the C writes
/// before its "Unsupported ... size" throw. `isOneOf(&integer_widths,
/// bits)` expands to `bits == 1 or bits == 2 or bits == 4 or bits == 8 or
/// bits == 16 or bits == 32 or bits == 64`. `bits` is the 64-bit integer
/// that was given or read, not yet narrowed to the REPR data's 16 bits, so
/// 65536 + 16 is not 16.
pub inline fn isOneOf(comptime accepted: []const c.MVMint64, bits: c.MVMint64) bool {
    inline for (accepted) |accepted_bits| {
        if (bits == accepted_bits) return true;
    }
    return false;
}

// ---- serialization of a box ------------------------------------------------------

/// The `deserialize` function of a REPR that reads its value with
/// `read_value` and stores it with its own box setter `set_value` (P6int.c
/// 280-282, P6num.c 220-223): one function per REPR,
/// `set_value(tc, st, root, data, read_value(tc, reader))`. P6int passes
/// `c.MVM_serialization_read_int` and its signed setter, P6num
/// `c.MVM_serialization_read_num` and `set_num`.
pub fn boxDeserializer(
    comptime read_value: anytype,
    comptime set_value: anytype,
) fn (Tc, St, Obj, ?*anyopaque, Reader) callconv(.c) void {
    return struct {
        fn deserialize(tc: Tc, st: St, root: Obj, data: ?*anyopaque, reader: Reader) callconv(.c) void {
            set_value(tc, st, root, data, read_value(tc, reader));
        }
    }.deserialize;
}

/// The `serialize` function of a REPR that writes with `write_value` what
/// its own box getter `get_value` reads (P6int.c 284-286, P6num.c 225-227):
/// one function per REPR, `write_value(tc, writer, get_value(tc, st, NULL,
/// data))`. The getter is called with a NULL root, as the C calls it
/// (p6-differences.md C7); no getter of the family uses its root.
pub fn boxSerializer(
    comptime write_value: anytype,
    comptime get_value: anytype,
) fn (Tc, St, ?*anyopaque, Writer) callconv(.c) void {
    return struct {
        fn serialize(tc: Tc, st: St, data: ?*anyopaque, writer: Writer) callconv(.c) void {
            write_value(tc, writer, get_value(tc, st, null, data));
        }
    }.serialize;
}

// ---- the specializer ---------------------------------------------------------

/// Whether `opcode` on an object of `st` is not an unbox but the fetch of
/// a container: a `decont_*` of a type with a container spec. Such an
/// instruction calls the container spec's `fetch_*` for a concrete object
/// (`MVM_6model_container_decont_*`, containers.c), which gives what the
/// container holds and not the type's own box value; an `unbox_*` reads
/// the box value whatever the type is.
///
/// The specialiser hands a REPR's hook every `decont_*` of a known type
/// (optimize.c `post_inline_visit_bb`). The C's hooks did not ask this
/// and rewrote the `decont_*` of a container type into a read of the box
/// value, so a program read another value once it was specialised: OB225
/// of traces llm/bench/cfix-open-bugs.md. They ask it now, at the same
/// place (`MVM_6model_container_decont_is_a_fetch`, 6model/containers.h),
/// and leave the instruction as the ports do: the three native box REPRs
/// through `lowerToDirectRead`, P6opaque in its own hook
/// (p6opaque/spesh.zig).
///
/// This is that C function itself, a static inline one of containers.h
/// that translate-c hands over, so the C hooks and these ask one question.
pub inline fn decontIsAFetch(st: St, opcode: c.MVMuint16) bool {
    return c.MVM_6model_container_decont_is_a_fetch(st, opcode) != 0;
}

/// The unbox rewrite of all three REPRs (P6int.c 348-371 and 373-396,
/// P6num.c 266-284, P6str.c 102-120): turns `unbox_*` or `decont_*` of an
/// object whose type is known, and which is known to be concrete (its
/// facts have `MVM_SPESH_FACT_CONCRETE`, read with
/// `MVM_spesh_get_and_use_facts` after the caller's own conditions), into a
/// direct read of the value,
///
///     <direct_read_op> target, object, offsetof(Instance, body.value)
///
/// with the comment "<the op's name> from a <the type's debug name>" (the
/// name is read before the instruction is changed). The caller decides
/// whether the type is rewritten and with which `sp_get_*` instruction;
/// `Instance` is the REPR's object struct, whose value offset is the
/// literal. An object not known to be concrete is left alone: a type
/// object has no value to read, and the interpreter refuses it (OB183's
/// sibling).
///
/// A `decont_*` of a type with a container spec is left alone too, before
/// its facts are read (so no guard is kept for it): it is the container's
/// fetch and not an unbox (`decontIsAFetch`). The C lowered it all the
/// same until OB225 was fixed in its hooks; it asks at the same place now.
pub inline fn lowerToDirectRead(
    comptime Instance: type,
    tc: Tc,
    st: St,
    graph: Graph,
    ins: Ins,
    direct_read_op: c.MVMuint16,
) void {
    if (decontIsAFetch(st, moar.opcodeOf(ins.*.info))) return;
    if ((c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[1]).*.flags & c.MVM_SPESH_FACT_CONCRETE) == 0) return;
    const orig_operands = ins.*.operands;

    c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s from a %s", moar.opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st));

    ins.*.info = c.MVM_op_get_op(direct_read_op);
    ins.*.operands = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, 3 * @sizeOf(c.MVMSpeshOperand))));
    ins.*.operands[0] = orig_operands[0];
    ins.*.operands[1] = orig_operands[1];
    ins.*.operands[2].lit_i16 = comptime valueOffset(Instance);
}

/// The box rewrite of P6num and P6str (P6num.c 234-262, P6str.c 76-98, the
/// same text but for the bind instruction and the object struct): turns
/// `box_n` or `box_s` into a type that is known into an allocation and a
/// store,
///
///     sp_fastcreate target, sizeof(Instance), <spesh slot of the STable>
///     <bind_op>     target, offsetof(Instance, body.value), value
///
/// The `sp_fastcreate` is a new instruction inserted before `ins`, with the
/// comment "<the op's name> into a <the type's debug name>" (the name is
/// read before `ins` is changed); it becomes the writer of the target, which
/// is from then on known to be a concrete object of the type. `ins` itself
/// becomes the bind: the type register's use by it is deleted, the value
/// moves from the second operand to the third, and the target, which the
/// bind reads, gains a use. The calls are in the C's order, so the spesh
/// slot gets the same number and the comment the same place.
///
/// The caller decides whether the type is rewritten (P6num: 64 bits and no
/// finalizer; P6str: no finalizer) and passes the bind instruction
/// (`sp_bind_n`; `sp_bind_s_nowb`, without a write barrier because the
/// object is new). `Instance` is the REPR's object struct, whose value
/// offset is the bind's literal; the size operand is `st->size` narrowed to
/// the 16-bit literal, as the C stores it. P6int does not use this: its box
/// rewrite is one `sp_fastbox_*` instruction (int.zig).
pub inline fn boxIntoNewObject(
    comptime Instance: type,
    tc: Tc,
    st: St,
    graph: Graph,
    basic_block: BasicBlock,
    ins: Ins,
    bind_op: c.MVMuint16,
) void {
    // Prepend a fastcreate instruction.
    const fastcreate: Ins = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, @sizeOf(c.MVMSpeshIns))));
    const target_facts = c.MVM_spesh_get_facts(tc, graph, ins.*.operands[0]);
    fastcreate.*.info = c.MVM_op_get_op(c.MVM_OP_sp_fastcreate);
    fastcreate.*.operands = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, 3 * @sizeOf(c.MVMSpeshOperand))));
    fastcreate.*.operands[0] = ins.*.operands[0];
    target_facts.*.writer = fastcreate;
    fastcreate.*.operands[1].lit_i16 = @bitCast(@as(c.MVMuint16, @truncate(st.*.size)));
    fastcreate.*.operands[2].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(st));
    c.MVM_spesh_manipulate_insert_ins(tc, basic_block, ins.*.prev, fastcreate);
    target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE;
    target_facts.*.type = st.*.WHAT;

    c.MVM_spesh_graph_add_comment(tc, graph, fastcreate, "%s into a %s", moar.opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st));

    // Change the instruction to a bind.
    c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[2], ins);
    ins.*.info = c.MVM_op_get_op(bind_op);
    ins.*.operands[2] = ins.*.operands[1];
    ins.*.operands[1].lit_i16 = comptime valueOffset(Instance);
    c.MVM_spesh_usages_add_by_reg(tc, graph, ins.*.operands[0], ins);
}

// ---- the exports -------------------------------------------------------------

/// Exports a REPR's C symbols; called at compile time by the REPR's top
/// file (../P6int.zig, ../P6num.zig, ../P6str.zig), and by nothing else, so
/// a file that only imports this one exports nothing.
///
/// `exports` is a tuple of `.{ name, function pointer }` pairs, `name` a
/// symbol the REPR's header declares. It generates one `@export` per pair,
/// after checking that the function has exactly the type of the header's
/// declaration of that name (translate-c's extern of it; only its type is
/// taken, so the extern is not referenced): a signature that drifts from
/// the header fails the build, with `file_name` in the message. With `lto`
/// (the build's -Dlto) the symbols are protected, as the other Zig exports
/// (gc/worklist.zig), so calls from inside libmoar bind to them. P6str's
/// call,
///
/// ```zig
/// comptime {
///     shared.exportSymbols("P6str.zig", .{
///         .{ "MVMP6str_initialize", &initialize },
///         .{ "MVMP6str_set_str", &str.setStr },
///         .{ "MVMP6str_get_str", &str.getStr },
///     }, lto);
/// }
/// ```
///
/// expands to three `@export(&function, .{ .name = "MVMP6str_...",
/// .visibility = ... })` lines.
pub fn exportSymbols(comptime file_name: []const u8, comptime exports: anytype, comptime lto: bool) void {
    // The pairs have different types, and a plain `for` goes over them all
    // the same: the block is evaluated at compile time, so the loop is
    // unrolled there and needs no `inline`.
    comptime {
        const visibility: std.lang.SymbolVisibility = if (lto) .protected else .default;
        for (exports) |exported| {
            if (@TypeOf(exported[1].*) != @TypeOf(@field(c, exported[0])))
                @compileError(file_name ++ ": " ++ exported[0] ++ " does not have the header's signature");
            @export(exported[1], .{ .name = exported[0], .visibility = visibility });
        }
    }
}
