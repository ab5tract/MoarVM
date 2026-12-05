//! What the three native box REPRs share: P6int (int.zig), P6num and P6str
//! (src/6model/reprs/P6int.c, P6num.c, P6str.c). A piece is here where the
//! C text of two or three of them is the same up to a type or a constant;
//! where they differ (traces/llm/bench/p6-differences.md) each keeps its
//! own code in its own file.
//!
//! Every piece is generic at compile time over the REPR's own types, takes
//! no runtime parameter the C does not have and adds no indirection: a
//! function here that returns a function (`typeObjectFor`,
//! `deserializeStableSize`, `storageSpecGetter`, `boxDeserializer`,
//! `boxSerializer`) generates one function per REPR, with that REPR's types
//! and constants written in, which is what the REPR puts in its table.
//!
//! | Piece | P6int passes | P6num will pass | P6str will pass |
//! |---|---|---|---|
//! | `typeObjectFor` | its table, `c.MVMP6int`, its `newReprData` | its table, `c.MVMP6num`, its `newReprData` | its table, `c.MVMP6str`, `null` (no REPR data) |
//! | `deserializeStableSize` | `c.MVMP6int` | `c.MVMP6num` | `c.MVMP6str` |
//! | `ReprDataStore` | its allocator, `c.MVMP6intREPRData` | its allocator, `c.MVMP6numREPRData` | not used |
//! | `storageSpecGetter` | `c.MVMP6intREPRData`, its default spec | `c.MVMP6numREPRData`, its default spec | not used (one static spec) |
//! | `byWidth` | its stored widths: 64, 32, 16, otherwise 8 bits | its stored widths: 32, otherwise 64 bits | not used |
//! | `bitsOfCTypeCode` | the eight integer C type codes | the three num C type codes | not used |
//! | `isOneOf`, `integer_widths` | in `compose` and `deserialize_repr_data` | in `deserialize_repr_data` (C4); `compose` with its own list | not used |
//! | `boxDeserializer`, `boxSerializer` | the int reader and writer, its signed setter and getter | the num reader and writer, `set_num`, `get_num` | not used (it stores through the write barrier itself) |
//! | `lowerToDirectRead` | `c.MVMP6int`, the `sp_get_*` of the width | `c.MVMP6num`, `sp_get_n` | `c.MVMP6str`, `sp_get_s` |
//! | `opcodeOf`, `opNameOf`, `valueOffset` | in its spesh hook | the same | the same |
//!
//! Nothing here is exported, so the unit tests link this file beside
//! libmoar.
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
/// and whose object struct is `Instance` (P6int.c 27-44, P6num.c 21-36,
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
/// `pub const type_object_for = Hooks.typeObjectFor(&table);`.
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

/// The `deserialize_stable_size` function of the REPR whose object struct
/// is `Instance` (P6int.c 170-172, P6num.c 115-117, P6str.c 59-61): one
/// function per REPR that stores `sizeof(Instance)` in `st->size`.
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

        /// `gc_free_repr_data` (P6int.c 104-106, P6num.c 66-68): frees the
        /// STable's REPR data. An STable that has none (a stub whose
        /// `deserialize_repr_data` threw or never ran) is left alone, as
        /// the C's `MVM_free(NULL)` does nothing.
        pub fn gcFreeReprData(tc: Tc, st: St) callconv(.c) void {
            _ = tc;
            const repr_data: ?*Data = @ptrCast(@alignCast(st.*.REPR_data));
            if (repr_data) |held_repr_data| destroy(held_repr_data);
        }
    };
}

/// The `get_storage_spec` function of a REPR whose REPR data struct `Data`
/// has the fields `bits` and `storage_spec` (P6int.c 119-124, P6num.c
/// 81-86): one function per REPR that returns the spec inside the STable's
/// REPR data, or `default_spec` when the STable has no REPR data or its
/// `bits` is 0, which a failed compose can leave (p6-differences.md C6).
/// `default_spec` is the address of the REPR's own constant, the C's static
/// `default_storage_spec`.
pub fn storageSpecGetter(
    comptime Data: type,
    comptime default_spec: *const c.MVMStorageSpec,
) fn (Tc, St) callconv(.c) [*c]const c.MVMStorageSpec {
    return struct {
        fn getStorageSpec(tc: Tc, st: St) callconv(.c) [*c]const c.MVMStorageSpec {
            _ = tc;
            const repr_data: ?*const Data = @ptrCast(@alignCast(st.*.REPR_data));
            if (repr_data) |held_repr_data| {
                if (held_repr_data.bits != 0) return &held_repr_data.storage_spec;
            }
            return default_spec;
        }
    }.getStorageSpec;
}

// ---- the width ---------------------------------------------------------------

/// The one runtime dispatch on a type's `bits`, which generates what the C
/// writes as `switch (repr_data->bits)` in each box function.
///
/// `stored` is a REPR's table of stored widths: `stored.exact` lists the
/// rows chosen when `bits` is exactly the row's `bits`, and
/// `stored.otherwise` is the row for every other value, the C's `default:`
/// arm (so also for a width a failed compose left). `arm` is a function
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
/// switch. P6num's table has one exact row (32 bits) and stores every
/// other width as 64 bits.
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

/// The width in bits that `compose` puts in place of a C type code
/// (P6int.c 139-152, P6num.c 100-104): a negative `bits` that names a C
/// type stands for that type's size on the build's platform.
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
/// `bits` is the value already narrowed to the REPR data's 16 bits, as the
/// C switches on the stored field: 65535 is the code -1 (C1).
pub inline fn bitsOfCTypeCode(comptime c_type_codes: anytype, bits: c.MVMint16) c.MVMint16 {
    inline for (c_type_codes) |c_type_code| {
        if (bits == c_type_code[0]) return 8 * @sizeOf(c_type_code[1]);
    }
    return bits;
}

/// The widths P6int's `compose` and the `deserialize_repr_data` of P6int
/// and of P6num accept (the C writes the list out three times; P6num's
/// deserializer has the integer list too, C4).
pub const integer_widths = [_]c.MVMint16{ 1, 2, 4, 8, 16, 32, 64 };

/// Whether `bits` is one of `accepted`: the comparison chain the C writes
/// as `bits != 1 && bits != 2 && ...` before its "Unsupported ... size"
/// throw, negated. `isOneOf(&integer_widths, bits)` expands to
/// `bits == 1 or bits == 2 or bits == 4 or bits == 8 or bits == 16 or
/// bits == 32 or bits == 64`.
pub inline fn isOneOf(comptime accepted: []const c.MVMint16, bits: c.MVMint16) bool {
    inline for (accepted) |accepted_bits| {
        if (bits == accepted_bits) return true;
    }
    return false;
}

// ---- serialization of a box ------------------------------------------------------

/// The `deserialize` function of a REPR that reads its value with
/// `read_value` and stores it with its own box setter `set_value` (P6int.c
/// 201-203, P6num.c 144-147): one function per REPR,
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
/// its own box getter `get_value` reads (P6int.c 205-207, P6num.c 149-151):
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

/// The two leading fields of `MVMOpInfo` (src/core/interp.h), which
/// translate-c leaves opaque because the struct has bit-fields:
/// `MVMuint16 opcode` at offset 0 and `const char *name` after it. Only
/// these are read. `test/p6int_test.zig` checks the offsets and sizes
/// against the C compiler (`layout_probe.c`). The array's spesh hook has
/// its own mirror of the first field (vmarray/spesh.zig).
pub const OpInfoHead = extern struct {
    opcode: c.MVMuint16,
    name: [*c]const u8,
};

/// The head of `ins->info`. The specializer never hands a hook an
/// instruction without op info; were it NULL, this faults where the C's
/// read does.
inline fn opInfoHead(info: ?*const c.MVMOpInfo) *const OpInfoHead {
    return @ptrCast(@alignCast(info orelse moar.nullDeref(@offsetOf(OpInfoHead, "opcode"))));
}

/// `ins->info->opcode`, what a spesh hook switches on.
pub inline fn opcodeOf(info: ?*const c.MVMOpInfo) c.MVMuint16 {
    return opInfoHead(info).opcode;
}

/// `ins->info->name`, the op's name as the rewrites print it in a comment.
pub inline fn opNameOf(info: ?*const c.MVMOpInfo) [*c]const u8 {
    return opInfoHead(info).name;
}

/// The unbox rewrite of all three REPRs (P6int.c 271-283 and 294-306,
/// P6num.c 187-198, P6str.c 104-114): turns `unbox_*` or `decont_*` of an
/// object whose type is known into a direct read of the value,
///
///     <direct_read_op> target, object, offsetof(Instance, body.value)
///
/// with the comment "<the op's name> from a <the type's debug name>" (the
/// name is read before the instruction is changed). The caller decides
/// whether the type is rewritten and with which `sp_get_*` instruction;
/// `Instance` is the REPR's object struct, whose value offset is the
/// literal.
pub inline fn lowerToDirectRead(
    comptime Instance: type,
    tc: Tc,
    st: St,
    graph: Graph,
    ins: Ins,
    direct_read_op: c.MVMuint16,
) void {
    const orig_operands = ins.*.operands;

    c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s from a %s", opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st));

    ins.*.info = c.MVM_op_get_op(direct_read_op);
    ins.*.operands = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, 3 * @sizeOf(c.MVMSpeshOperand))));
    ins.*.operands[0] = orig_operands[0];
    ins.*.operands[1] = orig_operands[1];
    ins.*.operands[2].lit_i16 = comptime valueOffset(Instance);
}
