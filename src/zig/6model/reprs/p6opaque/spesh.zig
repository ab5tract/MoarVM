//! P6opaque's specialiser hook (P6opaque.c 2067-2751): the REPR's `spesh`
//! function. The specialiser calls it with an instruction that works on an
//! object or a type whose type it knows to be of this REPR, and the hook
//! rewrites the instruction into one that goes straight to where the type's
//! layout has the value:
//!
//! - `create` becomes `sp_fastcreate`;
//! - the attribute instructions (`getattr_*`, `bindattr_*` and the forms
//!   with the name in a register, `getattrs_*`, `bindattrs_*`) become reads
//!   and writes at the attribute's offset;
//! - the box instructions become an allocation and a store into the box
//!   target (`box_n`, `box_s`), or the one instruction that does both for a
//!   big-integer box target (`box_i`, `box_u`);
//! - the unbox instructions (`unbox_*` and `decont_*`) become the constant
//!   they read, when the object is a known one, or a read of the box target.
//!   A `decont_*` on a type with a container spec is left as it is
//!   (`decontIsAFetch`): there the C's hook rewrites it all the same, which
//!   is a defect this port does not carry (OB225).
//!
//! Every other instruction it is asked about is left as it is, with a
//! comment. An arm that does not hold for the type or the operands leaves
//! the instruction as it is too: it is right whatever the operands hold.
//!
//! The specialiser's log prints the comments the hook writes, and the
//! census of tools/bench/repr compares them with the C's, line for line. So
//! every comment is the C's text, and the calls that number things (the
//! spesh slots, the comments' order) are made in the C's order.
//!
//! What the hook allocates is the graph's (`MVM_spesh_alloc`: operands, the
//! inserted instruction, and the comments, which
//! `MVM_spesh_graph_add_comment` copies). The one other block it meets is
//! the attribute name the VM encodes for a comment (`freeEncodedName`).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");
const shared = @import("../p6/shared.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;
const Graph = shared.Graph;
const BasicBlock = shared.BasicBlock;
const Ins = shared.Ins;
const Facts = [*c]c.MVMSpeshFacts;
const Signedness = std.builtin.Signedness;

// ---- what the arms share -----------------------------------------------------------

/// Whether `facts` have the flag `flag` (one of `MVM_SPESH_FACT_*`).
inline fn has(facts: Facts, flag: c.MVMint32) bool {
    return facts.*.flags & flag != 0;
}

/// `ins->info = MVM_op_get_op(opcode)`.
inline fn setOp(ins: Ins, opcode: c.MVMuint16) void {
    ins.*.info = c.MVM_op_get_op(opcode);
}

/// `MVM_spesh_alloc(tc, g, count * sizeof(MVMSpeshOperand))`: the operands
/// of a rewritten instruction, the graph's and zeroed.
inline fn newOperands(tc: Tc, graph: Graph, count: usize) [*c]c.MVMSpeshOperand {
    return @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, count * @sizeOf(c.MVMSpeshOperand))));
}

/// The offset of the attribute at `slot` within the body, as the 16-bit
/// literal of an instruction that finds the body itself (`sp_p6oget_*`,
/// `sp_p6obind_*`, which follow the pointer to a replaced body).
inline fn offsetInBody(repr_data: *const ReprData, slot: usize) c.MVMint16 {
    return @bitCast(repr_data.attribute_offsets[slot]);
}

/// The offset of the attribute at `slot` within the object
/// (`sizeof(MVMObject) + attribute_offsets[slot]`), as the 16-bit literal of
/// an instruction that reads or writes the object where it lies (`sp_get_o`,
/// `sp_bind_*`, `sp_fastbox_*`): right only for an object whose body was
/// not replaced, a new one or one of a type that is no mixin type.
inline fn offsetInObject(repr_data: *const ReprData, slot: usize) c.MVMint16 {
    return @bitCast(@as(c.MVMuint16, @truncate(@sizeOf(c.MVMObject) + @as(usize, repr_data.attribute_offsets[slot]))));
}

/// `st->size` narrowed to the 16-bit literal of `sp_fastcreate` and
/// `sp_fastbox_*`, as the C stores it.
inline fn sizeLiteral(st: St) c.MVMint16 {
    return @bitCast(@as(c.MVMuint16, @truncate(st.*.size)));
}

/// Frees the C string `MVM_string_utf8_encode_C_string` made: a block of
/// the VM's allocator, whatever allocator the REPR's own blocks have, so it
/// goes back through `moar.mvm_allocator` (the C calls `MVM_free`). The
/// length is not known and that allocator ignores it.
inline fn freeEncodedName(name_cstr: [*c]u8) void {
    const bytes: [*]u8 = name_cstr;
    moar.mvm_allocator.rawFree(bytes[0..0], .@"1", @returnAddress());
}

// ---- the attribute instructions ----------------------------------------------------

/// Whether an attribute instruction reads or binds, and with that where its
/// operands are: `getattr_* target, object, class handle, name, hint` and
/// `bindattr_* object, class handle, name, value, hint` (the forms with the
/// name in a register have no hint).
const Access = enum {
    get,
    bind,

    /// The operand that holds the object whose attribute is read or bound.
    /// Generates a constant per `access`: 1 for a get (operand 0 is the
    /// target), 0 for a bind.
    inline fn objectOperand(comptime access: Access) usize {
        return switch (access) {
            .get => 1,
            .bind => 0,
        };
    }

    /// The class handle's operand, which the rewrite replaces with the
    /// attribute's offset. Generates a constant per `access`: 2 for a get,
    /// 1 for a bind.
    inline fn handleOperand(comptime access: Access) usize {
        return switch (access) {
            .get => 2,
            .bind => 1,
        };
    }

    /// The operand that names the attribute: an index into the compilation
    /// unit's strings, or a register for the `getattrs_*` and `bindattrs_*`
    /// forms. Generates a constant per `access`: 3 for a get, 2 for a bind.
    inline fn nameOperand(comptime access: Access) usize {
        return switch (access) {
            .get => 3,
            .bind => 2,
        };
    }
};

/// `spesh_attr_name` (P6opaque.c 2088-2099): the attribute's name, from the
/// compilation unit's strings or, for a name in a register, from the
/// register's facts when its value is known (the facts are then relied on);
/// null for a name that is not known.
fn attributeName(tc: Tc, graph: Graph, name_operand: c.MVMSpeshOperand, name_in_register: bool) [*c]c.MVMString {
    if (!name_in_register) return c.MVM_spesh_get_string(tc, graph, name_operand);
    const name_facts = c.MVM_spesh_get_and_use_facts(tc, graph, name_operand);
    return if (has(name_facts, c.MVM_SPESH_FACT_KNOWN_VALUE)) name_facts.*.value.s else null;
}

/// `add_slot_name_comment` (P6opaque.c 2068-2087): "<op> of '<name>' in
/// <class>", and " of a <type>" after it when the class the attribute is
/// looked up in is not the object's own type. Written before the
/// instruction is changed, so the op is the one the program had. The name
/// is encoded only when the specialiser logs.
fn addSlotNameComment(tc: Tc, graph: Graph, ins: Ins, name: [*c]c.MVMString, handle_facts: Facts, st: St) void {
    if (c.MVM_spesh_debug_enabled(tc) == 0) return;
    const name_cstr = c.MVM_string_utf8_encode_C_string(tc, name);
    defer freeEncodedName(name_cstr);
    if (handle_facts.*.type != st.*.WHAT) {
        c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s of '%s' in %s of a %s", moar.opNameOf(ins.*.info), name_cstr, c.MVM_6model_get_debug_name(tc, handle_facts.*.type), c.MVM_6model_get_stable_debug_name(tc, st));
    } else {
        c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s of '%s' in %s", moar.opNameOf(ins.*.info), name_cstr, c.MVM_6model_get_debug_name(tc, handle_facts.*.type));
    }
}

/// The attribute an instruction names, when everything about it is known.
const KnownAttribute = struct {
    slot: usize,
    name: [*c]c.MVMString,
    /// The facts of the class handle, for the comment.
    handle_facts: Facts,
};

/// The head every attribute arm of the C starts with: the attribute's slot,
/// when the name is known, the class handle's type is known, the object is
/// known to be concrete (a type object has no attributes, and the
/// instruction refuses one) and the class has an attribute of that name.
/// The facts of the object and of the handle are relied on from here,
/// whether or not the instruction is then rewritten, as in the C. Generates
/// one function per `access`, with its operand numbers.
fn knownAttribute(comptime access: Access, tc: Tc, repr_data: *const ReprData, graph: Graph, ins: Ins, name_in_register: bool) ?KnownAttribute {
    const object_facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[access.objectOperand()]);
    const handle_facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[access.handleOperand()]);
    const name = attributeName(tc, graph, ins.*.operands[access.nameOperand()], name_in_register);
    if (name == null) return null;
    if (!has(handle_facts, c.MVM_SPESH_FACT_KNOWN_TYPE) or handle_facts.*.type == null) return null;
    if (!has(object_facts, c.MVM_SPESH_FACT_CONCRETE)) return null;
    const slot = layout.tryGetSlot(tc, repr_data, handle_facts.*.type, name);
    if (slot < 0) return null;
    return .{ .slot = @intCast(slot), .name = name, .handle_facts = handle_facts };
}

/// The rewritten instruction no longer reads the name's register (when the
/// name was in one) nor the class handle's. Generates one function per
/// `access`, with its operand numbers.
inline fn dropNameAndHandle(comptime access: Access, tc: Tc, graph: Graph, ins: Ins, name_in_register: bool) void {
    if (name_in_register) c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[access.nameOperand()], ins);
    c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[access.handleOperand()], ins);
}

/// `getattr_o`, `getattrs_o` (P6opaque.c 2129-2178) and `bindattr_o`,
/// `bindattrs_o` (2278-2304) of a reference attribute; a flattened one is
/// left to the instruction, which boxes or copies. Generates the arm of
/// `access`.
///
/// An object of a mixin type may have a replaced body, so its attribute is
/// reached through the body (`sp_p6oget_o`, `sp_p6obind_o`, with the offset
/// in the body); any other object has it at a fixed place (`sp_get_o`,
/// `sp_bind_o`, with the offset in the object). A read of an attribute the
/// type has an auto-vivification value for becomes the instruction that
/// vivifies with it, the value in a spesh slot: `sp_getvc_o` /
/// `sp_p6ogetvc_o` for a concrete value, which is cloned, and `sp_getvt_o` /
/// `sp_p6ogetvt_o` for a type object, which is bound as it is. A bind moves
/// the value's operand down to follow the offset.
fn referenceAttribute(comptime access: Access, tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins, name_in_register: bool) void {
    const attribute = knownAttribute(access, tc, repr_data, graph, ins, name_in_register) orelse return;
    if (repr_data.flattened_stables[attribute.slot] != null) return;
    const mixin = st.*.is_mixin_type != 0;
    addSlotNameComment(tc, graph, ins, attribute.name, attribute.handle_facts, st);
    const offset = if (mixin) offsetInBody(repr_data, attribute.slot) else offsetInObject(repr_data, attribute.slot);
    switch (access) {
        .get => {
            const auto_viv_value: Obj = if (repr_data.auto_viv_values != null) repr_data.auto_viv_values[attribute.slot] else null;
            if (auto_viv_value != null) {
                const vivifying_op: c.MVMuint16 = if (layout.isConcrete(auto_viv_value))
                    (if (mixin) c.MVM_OP_sp_p6ogetvc_o else c.MVM_OP_sp_getvc_o)
                else
                    (if (mixin) c.MVM_OP_sp_p6ogetvt_o else c.MVM_OP_sp_getvt_o);
                setOp(ins, vivifying_op);
                dropNameAndHandle(access, tc, graph, ins, name_in_register);
                ins.*.operands[2].lit_i16 = offset;
                ins.*.operands[3].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(auto_viv_value));
            } else {
                dropNameAndHandle(access, tc, graph, ins, name_in_register);
                setOp(ins, if (mixin) c.MVM_OP_sp_p6oget_o else c.MVM_OP_sp_get_o);
                ins.*.operands[2].lit_i16 = offset;
            }
        },
        .bind => {
            dropNameAndHandle(access, tc, graph, ins, name_in_register);
            setOp(ins, if (mixin) c.MVM_OP_sp_p6obind_o else c.MVM_OP_sp_bind_o);
            ins.*.operands[1].lit_i16 = offset;
            ins.*.operands[2] = ins.*.operands[3];
        },
    }
}

/// The native kinds an attribute instruction comes in.
const Native = enum { int, uint, num, str };

/// What the C's arm for a native attribute instruction goes by.
const NativeArm = struct {
    /// The REPR the flattened type must have.
    repr_id: c.MVMuint32,
    /// Whether the arm asks the type's storage spec for its width (a
    /// native string has none to ask for).
    asks_width: bool,
    /// The instruction for an attribute of 64 bits; for a string, whose
    /// width is not asked, the one instruction there is.
    op_64: c.MVMuint16,
    /// The instruction for an attribute of 32 bits, where there is one.
    op_32: ?c.MVMuint16,
    /// Whether the comment is written before the REPR and the width are
    /// looked at, so that an instruction the arm then leaves alone carries
    /// it too.
    comments_before_deciding: bool,
};

/// The arm of `access` and `native` (P6opaque.c 2179-2277 and 2305-2407,
/// ten arms that differ in what this returns):
///
/// ```text
///             REPR    64 bits          32 bits            comment before deciding
/// get  int    P6int   sp_p6oget_i      sp_p6oget_i32      yes
/// get  uint   P6int   sp_p6oget_u      sp_p6oget_u32      yes
/// get  num    P6num   sp_p6oget_n      none               no
/// get  str    P6str   sp_p6oget_s      (no width asked)   no
/// bind int    P6int   sp_p6obind_i     sp_p6obind_i32     no
/// bind uint   P6int   sp_p6obind_u     sp_p6obind_u32     no
/// bind num    P6num   sp_p6obind_n     none               no
/// bind str    P6str   sp_p6obind_s     (no width asked)   no
/// ```
///
/// The integer arms go by the instruction's signedness, not the type's. An
/// integer of 8 or 16 bits and a num of 32 have no instruction and are left
/// to the attribute instruction. The two integer reads write their comment
/// first, so the log shows a `getattr_i` or `getattr_u` of a narrow
/// attribute with the comment and unchanged; the integer binds do not.
fn nativeArm(comptime access: Access, comptime native: Native) NativeArm {
    const verb = switch (access) {
        .get => "get",
        .bind => "bind",
    };
    const letter = switch (native) {
        .int => "i",
        .uint => "u",
        .num => "n",
        .str => "s",
    };
    const op_name = "MVM_OP_sp_p6o" ++ verb ++ "_" ++ letter;
    const is_integer = native == .int or native == .uint;
    return .{
        .repr_id = switch (native) {
            .int, .uint => c.MVM_REPR_ID_P6int,
            .num => c.MVM_REPR_ID_P6num,
            .str => c.MVM_REPR_ID_P6str,
        },
        .asks_width = native != .str,
        .op_64 = @field(c, op_name),
        .op_32 = if (is_integer) @field(c, op_name ++ "32") else null,
        .comments_before_deciding = is_integer and access == .get,
    };
}

/// A native attribute instruction (`getattr_i` ... `bindattrs_s`) of a
/// flattened attribute: when `nativeArm(access, native)` has an instruction
/// for the attribute's type, the instruction becomes it, with the
/// attribute's offset in the body where the class handle was (these
/// instructions follow the pointer to a replaced body themselves, so a
/// mixin type needs no other form); a bind moves the value's operand down
/// to follow the offset. A reference attribute is left to the instruction,
/// which refuses it. Generates the arm of `access` and `native`.
fn nativeAttribute(comptime access: Access, comptime native: Native, tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins, name_in_register: bool) void {
    const arm = comptime nativeArm(access, native);
    const attribute = knownAttribute(access, tc, repr_data, graph, ins, name_in_register) orelse return;
    const flattened_st: St = repr_data.flattened_stables[attribute.slot];
    if (flattened_st == null) return;
    const asked_width: ?c.MVMuint16 = if (arm.asks_width) flattened_st.*.REPR.*.get_storage_spec.?(tc, flattened_st).*.bits else null;
    if (arm.comments_before_deciding) addSlotNameComment(tc, graph, ins, attribute.name, attribute.handle_facts, st);
    if (flattened_st.*.REPR.*.ID != arm.repr_id) return;
    const lowered_op: c.MVMuint16 = if (asked_width) |bits| switch (bits) {
        64 => arm.op_64,
        32 => arm.op_32 orelse return,
        else => return,
    } else arm.op_64;
    if (!arm.comments_before_deciding) addSlotNameComment(tc, graph, ins, attribute.name, attribute.handle_facts, st);
    dropNameAndHandle(access, tc, graph, ins, name_in_register);
    setOp(ins, lowered_op);
    ins.*.operands[access.handleOperand()].lit_i16 = offsetInBody(repr_data, attribute.slot);
    if (access == .bind) ins.*.operands[2] = ins.*.operands[3];
}

// ---- create ------------------------------------------------------------------------

/// `create` (P6opaque.c 2106-2128): a type without attributes to initialize
/// and without a finalizer needs nothing but zeroed memory, so the
/// instruction becomes `sp_fastcreate target, <size>, <spesh slot of the
/// STable>`, with the comment "sp_fastcreate of a <type>" (the op's name is
/// read after the change). The type register is no longer read, and the
/// target is known to be a concrete object of the type.
fn create(tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins) void {
    if (repr_data.initialize_slots[0] >= 0 or st.*.mode_flags & c.MVM_FINALIZE_TYPE != 0) return;
    const target = ins.*.operands[0];
    const type_register = ins.*.operands[1];
    const target_facts = c.MVM_spesh_get_facts(tc, graph, target);

    setOp(ins, c.MVM_OP_sp_fastcreate);
    ins.*.operands = newOperands(tc, graph, 3);
    ins.*.operands[0] = target;
    ins.*.operands[1].lit_i16 = sizeLiteral(st);
    ins.*.operands[2].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(st));
    c.MVM_spesh_usages_delete_by_reg(tc, graph, type_register, ins);

    c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s of a %s", moar.opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st));

    target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE;
    target_facts.*.type = st.*.WHAT;
}

// ---- the box instructions ----------------------------------------------------------

/// The slot of the box target a box arm fills, when the arm applies to the
/// type at all: the type has that one attribute and nothing else (the new
/// object needs no other initialization) and no finalizer (the collector
/// must be told of an object of such a type, which the lowered allocation
/// does not do). `slot_field` names the box target's field of the REPR
/// data. Generates one function per field.
inline fn soleBoxTarget(comptime slot_field: []const u8, st: St, repr_data: *const ReprData) ?usize {
    const box_slot: c.MVMint16 = @field(repr_data, slot_field);
    if (repr_data.num_attributes != 1 or box_slot < 0 or st.*.mode_flags & c.MVM_FINALIZE_TYPE != 0) return null;
    return @intCast(box_slot);
}

/// The target of a lowered box is, from here on, known to be a concrete
/// object of the type that a box made.
inline fn noteBoxed(target_facts: Facts, st: St) void {
    target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE | c.MVM_SPESH_FACT_KNOWN_BOX_SRC;
    target_facts.*.type = st.*.WHAT;
}

/// The instruction that boxes an integer into a type whose box target is a
/// big integer: `sp_fastbox_bi` for `box_i` and `sp_fastbox_bu` for `box_u`
/// (which stores the value as unsigned, OB116), or the `_ic` form of each
/// when the type is in the int cache (`int_cache_type_index` is its place
/// there, below 0 for a type outside it). Generates one function per
/// `signedness`, with its two opcodes.
pub fn bigIntegerBoxOp(comptime signedness: Signedness, int_cache_type_index: c.MVMint32) c.MVMuint16 {
    const letter = switch (signedness) {
        .signed => "i",
        .unsigned => "u",
    };
    return if (int_cache_type_index < 0)
        @field(c, "MVM_OP_sp_fastbox_b" ++ letter)
    else
        @field(c, "MVM_OP_sp_fastbox_b" ++ letter ++ "_ic");
}

/// `box_i` (P6opaque.c 2408-2442, `.signed`) and `box_u` (2443-2478,
/// `.unsigned`), the same text but for the box target, the letter and the
/// instruction. Generates the arm of `signedness`. Into a type whose sole
/// attribute is that box target, a big integer, the instruction becomes
///
///     sp_fastbox_bi target, <size>, <spesh slot of the STable>,
///                   <offset of the box target in the object>, value,
///                   <the type's place in the int cache>
///
/// (`bigIntegerBoxOp` has which of the four), with the comment "box_i into
/// a <type>" ("box_u into a ..."), and "could have made literal" after it
/// when the value is a known one. The sixth operand is written for both
/// forms, as the C writes it (-1 outside the cache, which the plain form
/// does not read). The type register is no longer read.
///
/// Compose makes a big integer the int box target only, and the reader
/// refuses one in the uint slot, so no program reaches the `.unsigned` arm;
/// it is the C's all the same.
fn boxBigInteger(comptime signedness: Signedness, tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins) void {
    const slot_field, const comment = switch (signedness) {
        .signed => .{ "unbox_int_slot", "box_i into a %s" },
        .unsigned => .{ "unbox_uint_slot", "box_u into a %s" },
    };
    const slot = soleBoxTarget(slot_field, st, repr_data) orelse return;
    const embedded_st: St = repr_data.flattened_stables[slot];
    if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6bigint) return;
    const value_facts = c.MVM_spesh_get_facts(tc, graph, ins.*.operands[1]);

    const int_cache_type_index = c.MVM_intcache_type_index(tc, st.*.WHAT);
    const target_facts = c.MVM_spesh_get_facts(tc, graph, ins.*.operands[0]);
    const orig_operands = ins.*.operands;
    setOp(ins, bigIntegerBoxOp(signedness, int_cache_type_index));
    ins.*.operands = newOperands(tc, graph, 6);
    ins.*.operands[0] = orig_operands[0];
    ins.*.operands[1].lit_i16 = sizeLiteral(st);
    ins.*.operands[2].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(st));
    ins.*.operands[3].lit_i16 = offsetInObject(repr_data, slot);
    ins.*.operands[4] = orig_operands[1];
    ins.*.operands[5].lit_i16 = @truncate(int_cache_type_index);
    c.MVM_spesh_usages_delete_by_reg(tc, graph, orig_operands[2], ins);
    noteBoxed(target_facts, st);

    c.MVM_spesh_graph_add_comment(tc, graph, ins, comment, c.MVM_6model_get_stable_debug_name(tc, st));

    if (has(value_facts, c.MVM_SPESH_FACT_KNOWN_VALUE)) c.MVM_spesh_graph_add_comment(tc, graph, ins, "could have made literal");
}

/// The two natives a box is lowered to an allocation and a store for.
const StoredNative = enum { num, str };

/// `box_n` (P6opaque.c 2479-2512, `.num`) and `box_s` (2513-2550, `.str`),
/// the same text but for the box target, its type and the store. Generates
/// the arm of `native`. Into a type whose sole attribute is that box
/// target, a P6num of 64 bits or a P6str, the instruction becomes two:
///
///     sp_fastcreate target, <size>, <spesh slot of the STable>
///     sp_bind_n     target, <offset of the box target in the object>, value
///
/// (`sp_bind_s_nowb` for a string: no write barrier, the object is new).
/// The `sp_fastcreate` is a new instruction before `ins`, with the comment
/// "box_n into a <type>" ("box_s into a ..."); it becomes the writer of the
/// target. `ins` becomes the store: the type register is no longer read,
/// the value moves from the second operand to the third, and the target,
/// which the store reads, gains a use. A string that is a known value gets
/// "would have known literal value" on the store.
///
/// `sp_bind_n` stores 64 bits, so a num32 box target is left to `box_n`
/// (X7).
fn boxNative(comptime native: StoredNative, tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, basic_block: BasicBlock, ins: Ins) void {
    const slot_field, const comment, const store_op = switch (native) {
        .num => .{ "unbox_num_slot", "box_n into a %s", c.MVM_OP_sp_bind_n },
        .str => .{ "unbox_str_slot", "box_s into a %s", c.MVM_OP_sp_bind_s_nowb },
    };
    const slot = soleBoxTarget(slot_field, st, repr_data) orelse return;
    const embedded_st: St = repr_data.flattened_stables[slot];
    switch (native) {
        .num => if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6num or
            embedded_st.*.REPR.*.get_storage_spec.?(tc, embedded_st).*.bits != 64) return,
        .str => if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6str) return,
    }
    // The value's facts, found while it is still the second operand; only
    // the string arm asks for them.
    const value_facts: Facts = if (native == .str) c.MVM_spesh_get_facts(tc, graph, ins.*.operands[1]) else null;

    // Prepend a fastcreate instruction.
    const fastcreate: Ins = @ptrCast(@alignCast(c.MVM_spesh_alloc(tc, graph, @sizeOf(c.MVMSpeshIns))));
    const target_facts = c.MVM_spesh_get_facts(tc, graph, ins.*.operands[0]);
    setOp(fastcreate, c.MVM_OP_sp_fastcreate);
    fastcreate.*.operands = newOperands(tc, graph, 3);
    fastcreate.*.operands[0] = ins.*.operands[0];
    target_facts.*.writer = fastcreate;
    fastcreate.*.operands[1].lit_i16 = sizeLiteral(st);
    fastcreate.*.operands[2].lit_i16 = c.MVM_spesh_add_spesh_slot(tc, graph, @ptrCast(st));
    c.MVM_spesh_manipulate_insert_ins(tc, basic_block, ins.*.prev, fastcreate);

    c.MVM_spesh_graph_add_comment(tc, graph, fastcreate, comment, c.MVM_6model_get_stable_debug_name(tc, st));

    noteBoxed(target_facts, st);

    // Change the instruction to a bind.
    c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[2], ins);
    setOp(ins, store_op);
    ins.*.operands[2] = ins.*.operands[1];
    ins.*.operands[1].lit_i16 = offsetInObject(repr_data, slot);
    c.MVM_spesh_usages_add_by_reg(tc, graph, ins.*.operands[0], ins);

    if (native == .str and has(value_facts, c.MVM_SPESH_FACT_KNOWN_VALUE)) c.MVM_spesh_graph_add_comment(tc, graph, ins, "would have known literal value");
}

// ---- the unbox instructions --------------------------------------------------------

/// The object a register is known to hold, when it is a concrete one: the
/// C's `(facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) &&
/// IS_CONCRETE(facts->value.o)`.
inline fn knownConcreteObject(facts: Facts) ?Obj {
    if (!has(facts, c.MVM_SPESH_FACT_KNOWN_VALUE)) return null;
    return if (layout.isConcrete(facts.*.value.o)) facts.*.value.o else null;
}

/// The tail the four unbox arms share when the object is known to be
/// concrete and the arm has no constant for it: an object that is not a
/// known one, and for the two big-integer arms also a known one whose
/// value is too big to fold. The instruction becomes `read_op target,
/// object, <offset of the box target in the body>` (the `sp_p6oget_*`
/// instructions follow the pointer to a replaced body), with the comment
/// "<op> a <type>", the op being the one the program had.
fn lowerToRead(tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins, slot: usize, read_op: c.MVMuint16) void {
    const orig_operands = ins.*.operands;
    c.MVM_spesh_graph_add_comment(tc, graph, ins, "%s a %s", moar.opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st));
    setOp(ins, read_op);
    ins.*.operands = newOperands(tc, graph, 3);
    ins.*.operands[0] = orig_operands[0];
    ins.*.operands[1] = orig_operands[1];
    ins.*.operands[2].lit_i16 = offsetInBody(repr_data, slot);
}

/// What an unbox arm does with its instruction.
pub const UnboxDecision = union(enum) {
    /// Left as it is.
    decline,
    /// Becomes `const_i64` of this value: the bits the unbox would put in
    /// the register.
    fold: c.MVMint64,
    /// Becomes the read of the box target (`sp_p6oget_bi`, `sp_p6oget_bu`).
    emit,
};

/// The comment of an integer unbox folded into a constant (P6opaque.c 2594
/// and 2663). The value is printed as a signed integer for `unbox_u` too:
/// 2**63 reads "-9223372036854775808" and 2**64 - 1 reads "-1".
pub const unboxed_integer_comment = "unboxed literal to value %ld";

/// `MVM_BIGINT_IS_BIG(body)` (P6bigint.h).
inline fn isBig(body: *const c.MVMP6bigintBody) bool {
    return body.u.smallint.flag != c.MVM_BIGINT_32_FLAG;
}

/// What `unbox_i` / `decont_i` (`.signed`, P6opaque.c 2556-2611) and
/// `unbox_u` / `decont_u` (`.unsigned`, 2621-2681) do, from the big-integer
/// body of the object when it is a known concrete one (`known_body`, else
/// null) and from whether the object is known to be concrete. Generates one
/// function per `signedness`:
///
/// - `.signed`: the known value when it fits an int64 (a small integer; a
///   big one of at most 63 bits, with its sign; -2**63) is folded. This is
///   P6bigint's `get_int` without its throw.
/// - `.unsigned`: as P6bigint's `get_uint` (R14). A known small integer is
///   folded as it is, so a negative one to its bits as an unsigned value
///   (-1 to 2**64 - 1). A known big negative one is declined: the
///   instruction stays and throws when it runs. A known big one of at most
///   64 bits is folded.
/// - Otherwise (no known value, or a known one too big to fold) the read is
///   emitted for an object known to be concrete, which throws for such a
///   value as the unbox does, and the instruction is declined for one that
///   is not.
pub fn bigIntegerUnboxDecision(comptime signedness: Signedness, known_body: ?*const c.MVMP6bigintBody, known_concrete: bool) UnboxDecision {
    if (known_body) |body| {
        if (!isBig(body)) return .{ .fold = body.u.smallint.value };
        const big: [*c]const c.mp_int = body.u.bigint;
        const bit_count = c.mp_count_bits(big);
        const negative = big.*.sign == c.MP_NEG;
        switch (signedness) {
            .signed => {
                if (bit_count <= 63) {
                    const magnitude = c.mp_get_mag_u64(big);
                    return .{ .fold = @bitCast(if (negative) 0 -% magnitude else magnitude) };
                }
                if (bit_count == 64 and negative and c.mp_get_mag_u64(big) == 1 << 63) return .{ .fold = std.math.minInt(c.MVMint64) };
            },
            .unsigned => {
                if (negative) return .decline;
                if (bit_count <= 64) return .{ .fold = @bitCast(c.mp_get_mag_u64(big)) };
            },
        }
    }
    return if (known_concrete) .emit else .decline;
}

/// `unbox_i`, `decont_i` (P6opaque.c 2551-2613, `.signed`) and `unbox_u`,
/// `decont_u` (2614-2683, `.unsigned`) from a type whose box target of that
/// signedness is a big integer. Generates the arm of `signedness`, which
/// does what `bigIntegerUnboxDecision` says:
///
/// - `fold`: `const_i64 target, <value>`, with `unboxed_integer_comment`;
///   the object's register is no longer read and the target's value is
///   known;
/// - `emit`: `sp_p6oget_bi` or `sp_p6oget_bu` (`lowerToRead`).
///
/// The two differ in when the object's facts count as relied on, which
/// keeps the guard that gave them: `.signed` marks them at once, whatever
/// it then does; `.unsigned` only where it rewrites, so a declined
/// instruction keeps no guard.
///
/// Compose makes a big integer the int box target only, and the reader
/// refuses one in the uint slot, so no program reaches the `.unsigned` arm;
/// it is the C's all the same.
fn unboxBigInteger(comptime signedness: Signedness, tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins) void {
    const slot_field, const read_op = switch (signedness) {
        .signed => .{ "unbox_int_slot", c.MVM_OP_sp_p6oget_bi },
        .unsigned => .{ "unbox_uint_slot", c.MVM_OP_sp_p6oget_bu },
    };
    const box_slot: c.MVMint16 = @field(repr_data, slot_field);
    if (box_slot < 0) return;
    const slot: usize = @intCast(box_slot);
    const embedded_st: St = repr_data.flattened_stables[slot];
    if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6bigint) return;
    const facts = switch (signedness) {
        .signed => c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[1]),
        .unsigned => c.MVM_spesh_get_facts(tc, graph, ins.*.operands[1]),
    };

    // The body is read here and not through the box functions, which throw
    // for a value out of range.
    const known_body: ?*const c.MVMP6bigintBody = if (knownConcreteObject(facts)) |known_object|
        @ptrCast(@alignCast(layout.realData(layout.bodyOf(known_object)) + repr_data.attribute_offsets[slot]))
    else
        null;

    switch (bigIntegerUnboxDecision(signedness, known_body, has(facts, c.MVM_SPESH_FACT_CONCRETE))) {
        .decline => {},
        .fold => |value| {
            const target_facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[0]);
            if (signedness == .unsigned) c.MVM_spesh_use_facts(tc, graph, facts);
            c.MVM_spesh_graph_add_comment(tc, graph, ins, unboxed_integer_comment, value);
            setOp(ins, c.MVM_OP_const_i64);
            c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[1], ins);
            ins.*.operands[1].lit_i64 = value;
            target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_VALUE;
            target_facts.*.value.i = value;
        },
        .emit => {
            if (signedness == .unsigned) c.MVM_spesh_use_facts(tc, graph, facts);
            lowerToRead(tc, st, repr_data, graph, ins, slot, read_op);
        },
    }
}

/// `unbox_n`, `decont_n` (P6opaque.c 2684-2716) from a type whose num box
/// target is a P6num. A known concrete object's value becomes `const_n64
/// target, <value>`, with the comment "unboxed literal to value <value>"
/// (`%f`); it is read through `MVM_repr_get_num`, at the target's width.
/// Else an object known to be concrete is read with `sp_p6oget_n`, when the
/// box target has 64 bits: that instruction reads 64, so a num32 box target
/// is left to the unbox (X7).
fn unboxNum(tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins) void {
    if (repr_data.unbox_num_slot < 0) return;
    const slot: usize = @intCast(repr_data.unbox_num_slot);
    const embedded_st: St = repr_data.flattened_stables[slot];
    if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6num) return;
    const facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[1]);
    if (knownConcreteObject(facts)) |known_object| {
        const result = c.MVM_repr_get_num(tc, known_object);
        const target_facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[0]);
        c.MVM_spesh_graph_add_comment(tc, graph, ins, "unboxed literal to value %f", result);
        setOp(ins, c.MVM_OP_const_n64);
        c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[1], ins);
        ins.*.operands[1].lit_n64 = result;
        target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_VALUE;
        target_facts.*.value.n = result;
    } else if (has(facts, c.MVM_SPESH_FACT_CONCRETE) and embedded_st.*.REPR.*.get_storage_spec.?(tc, embedded_st).*.bits == 64) {
        lowerToRead(tc, st, repr_data, graph, ins, slot, c.MVM_OP_sp_p6oget_n);
    }
}

/// `unbox_s`, `decont_s` (P6opaque.c 2717-2745) from a type whose str box
/// target is a P6str. A known concrete object's string becomes
/// `sp_getspeshslot target, <spesh slot of the string>` (a slot that holds
/// the string already is used again), with the comment "unboxed literal
/// string". Else an object known to be concrete is read with
/// `sp_p6oget_s`.
fn unboxStr(tc: Tc, st: St, repr_data: *const ReprData, graph: Graph, ins: Ins) void {
    if (repr_data.unbox_str_slot < 0) return;
    const slot: usize = @intCast(repr_data.unbox_str_slot);
    const embedded_st: St = repr_data.flattened_stables[slot];
    if (embedded_st.*.REPR.*.ID != c.MVM_REPR_ID_P6str) return;
    const facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[1]);
    if (knownConcreteObject(facts)) |known_object| {
        const result = c.MVM_repr_get_str(tc, known_object);
        const target_facts = c.MVM_spesh_get_and_use_facts(tc, graph, ins.*.operands[0]);
        c.MVM_spesh_graph_add_comment(tc, graph, ins, "unboxed literal string");
        setOp(ins, c.MVM_OP_sp_getspeshslot);
        c.MVM_spesh_usages_delete_by_reg(tc, graph, ins.*.operands[1], ins);
        ins.*.operands[1].lit_i16 = c.MVM_spesh_add_spesh_slot_try_reuse(tc, graph, @ptrCast(result));
        target_facts.*.flags |= c.MVM_SPESH_FACT_KNOWN_VALUE;
        target_facts.*.value.s = result;
    } else if (has(facts, c.MVM_SPESH_FACT_CONCRETE)) {
        lowerToRead(tc, st, repr_data, graph, ins, slot, c.MVM_OP_sp_p6oget_s);
    }
}

/// Whether `opcode` on an object of `st` is not an unbox but the fetch of
/// a container: a `decont_*` of a type with a container spec. Such an
/// instruction calls the container spec's `fetch_*` for a concrete object
/// (`MVM_6model_container_decont_*`, containers.c), which gives what the
/// container holds and not the type's own box target; an `unbox_*` reads
/// the box target whatever the type is.
///
/// The C's hook does not ask this (the specialiser hands it every
/// `decont_*` of a known type, optimize.c `post_inline_visit_bb`) and
/// rewrites the `decont_*` of a container type with a box target into a
/// read of that box target, so a program reads another value once it is
/// specialised: OB225 of traces llm/bench/cfix-open-bugs.md, open in the
/// C. The port leaves the instruction as it is. The table test of
/// test/p6opaque_test.zig tells the C's hook from this one by that.
inline fn decontIsAFetch(st: St, opcode: c.MVMuint16) bool {
    return switch (opcode) {
        c.MVM_OP_decont_i, c.MVM_OP_decont_u, c.MVM_OP_decont_n, c.MVM_OP_decont_s => st.*.container_spec != null,
        else => false,
    };
}

// ---- the hook ----------------------------------------------------------------------

/// The REPR's `spesh` (P6opaque.c 2100-2751): the arm of the instruction's
/// op, for a composed type; a type without REPR data is left alone, and so
/// is a `decont_*` that is a container's fetch (`decontIsAFetch`). An op
/// without an arm (the specialiser asks about the positional and
/// associative ones too, which a P6opaque type delegates) gets the comment
/// "reprop <op> unsupported in P6Opaque <type>" and stays.
pub fn spesh(tc: Tc, st: St, graph: Graph, basic_block: BasicBlock, ins: Ins) callconv(.c) void {
    const repr_data = layout.reprDataOf(st) orelse return;
    const opcode = moar.opcodeOf(ins.*.info);
    if (decontIsAFetch(st, opcode)) return;
    switch (opcode) {
        c.MVM_OP_create => create(tc, st, repr_data, graph, ins),
        c.MVM_OP_getattr_o, c.MVM_OP_getattrs_o => referenceAttribute(.get, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_getattrs_o),
        c.MVM_OP_getattr_i, c.MVM_OP_getattrs_i => nativeAttribute(.get, .int, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_getattrs_i),
        c.MVM_OP_getattr_u, c.MVM_OP_getattrs_u => nativeAttribute(.get, .uint, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_getattrs_u),
        c.MVM_OP_getattr_n, c.MVM_OP_getattrs_n => nativeAttribute(.get, .num, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_getattrs_n),
        c.MVM_OP_getattr_s, c.MVM_OP_getattrs_s => nativeAttribute(.get, .str, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_getattrs_s),
        c.MVM_OP_bindattr_o, c.MVM_OP_bindattrs_o => referenceAttribute(.bind, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_bindattrs_o),
        c.MVM_OP_bindattr_i, c.MVM_OP_bindattrs_i => nativeAttribute(.bind, .int, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_bindattrs_i),
        c.MVM_OP_bindattr_u, c.MVM_OP_bindattrs_u => nativeAttribute(.bind, .uint, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_bindattrs_u),
        c.MVM_OP_bindattr_n, c.MVM_OP_bindattrs_n => nativeAttribute(.bind, .num, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_bindattrs_n),
        c.MVM_OP_bindattr_s, c.MVM_OP_bindattrs_s => nativeAttribute(.bind, .str, tc, st, repr_data, graph, ins, opcode == c.MVM_OP_bindattrs_s),
        c.MVM_OP_box_i => boxBigInteger(.signed, tc, st, repr_data, graph, ins),
        c.MVM_OP_box_u => boxBigInteger(.unsigned, tc, st, repr_data, graph, ins),
        c.MVM_OP_box_n => boxNative(.num, tc, st, repr_data, graph, basic_block, ins),
        c.MVM_OP_box_s => boxNative(.str, tc, st, repr_data, graph, basic_block, ins),
        c.MVM_OP_unbox_i, c.MVM_OP_decont_i => unboxBigInteger(.signed, tc, st, repr_data, graph, ins),
        c.MVM_OP_unbox_u, c.MVM_OP_decont_u => unboxBigInteger(.unsigned, tc, st, repr_data, graph, ins),
        c.MVM_OP_unbox_n, c.MVM_OP_decont_n => unboxNum(tc, st, repr_data, graph, ins),
        c.MVM_OP_unbox_s, c.MVM_OP_decont_s => unboxStr(tc, st, repr_data, graph, ins),
        else => c.MVM_spesh_graph_add_comment(tc, graph, ins, "reprop %s unsupported in P6Opaque %s", moar.opNameOf(ins.*.info), c.MVM_6model_get_stable_debug_name(tc, st)),
    }
}
