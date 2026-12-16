//! P6opaque's box functions and storage spec (P6opaque.c 566-745): the
//! slots of the vtable's `box_funcs`, `get_storage_spec`, and the two
//! functions of P6opaque.h about a type's box targets (P6opaque.c
//! 2910-2966), which the root exports.
//!
//! A P6opaque type boxes a native value by handing it to the flattened
//! attribute that is its box target for that primitive (`unbox_int_slot`
//! and its three siblings; -1 for none), whose REPR stores and reads it.
//! An integer read falls back from the int target to the uint target, and
//! an unsigned read or write from the uint target to the int target.
//!
//! None of the box functions tests the REPR data in the C: a type that is
//! not composed has no object to box into. Each unwraps it here
//! (`layout.requireReprData`, the ruling R7).
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;

/// A box target: the flattened type of the slot and the slot's place in
/// the object's real body.
const Target = struct {
    st: St,
    address: ?*anyopaque,

    /// The target at `slot`, which the caller has seen is not negative.
    inline fn at(repr_data: *const ReprData, data: [*]u8, slot: c.MVMint16) Target {
        const slot_index: usize = @intCast(slot);
        return .{ .st = repr_data.flattened_stables[slot_index], .address = data + repr_data.attribute_offsets[slot_index] };
    }
};

/// `set_int` (P6opaque.c 566-579).
pub fn setInt(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, value: c.MVMint64) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "set_int");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_int_slot >= 0) {
        const target: Target = .at(repr_data, data, repr_data.unbox_int_slot);
        return target.st.*.REPR.*.box_funcs.set_int.?(tc, target.st, root, target.address, value);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot box a native integer: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_int` (P6opaque.c 581-598): from the int target, else from the uint
/// target, read as a signed integer.
pub fn getInt(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) c.MVMint64 {
    const repr_data = layout.requireReprData(st, "get_int");
    const data = layout.realData(data_arg);
    const slot = if (repr_data.unbox_int_slot >= 0) repr_data.unbox_int_slot else repr_data.unbox_uint_slot;
    if (slot >= 0) {
        const target: Target = .at(repr_data, data, slot);
        return target.st.*.REPR.*.box_funcs.get_int.?(tc, target.st, root, target.address);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot unbox to a native integer: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `set_num` (P6opaque.c 600-613).
pub fn setNum(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, value: c.MVMnum64) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "set_num");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_num_slot >= 0) {
        const target: Target = .at(repr_data, data, repr_data.unbox_num_slot);
        return target.st.*.REPR.*.box_funcs.set_num.?(tc, target.st, root, target.address, value);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot box a native number: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_num` (P6opaque.c 615-628).
pub fn getNum(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) c.MVMnum64 {
    const repr_data = layout.requireReprData(st, "get_num");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_num_slot >= 0) {
        const target: Target = .at(repr_data, data, repr_data.unbox_num_slot);
        return target.st.*.REPR.*.box_funcs.get_num.?(tc, target.st, root, target.address);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot unbox to a native number: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `set_str` (P6opaque.c 630-643).
pub fn setStr(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, value: [*c]c.MVMString) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "set_str");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_str_slot >= 0) {
        const target: Target = .at(repr_data, data, repr_data.unbox_str_slot);
        return target.st.*.REPR.*.box_funcs.set_str.?(tc, target.st, root, target.address, value);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot box a native string: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_str` (P6opaque.c 645-658).
pub fn getStr(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) [*c]c.MVMString {
    const repr_data = layout.requireReprData(st, "get_str");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_str_slot >= 0) {
        const target: Target = .at(repr_data, data, repr_data.unbox_str_slot);
        return target.st.*.REPR.*.box_funcs.get_str.?(tc, target.st, root, target.address);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot unbox to a native string: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `set_uint` (P6opaque.c 660-677): into the uint target, else into the
/// int target, as an unsigned integer.
pub fn setUint(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, value: c.MVMuint64) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "set_uint");
    const data = layout.realData(data_arg);
    const slot = if (repr_data.unbox_uint_slot >= 0) repr_data.unbox_uint_slot else repr_data.unbox_int_slot;
    if (slot >= 0) {
        const target: Target = .at(repr_data, data, slot);
        return target.st.*.REPR.*.box_funcs.set_uint.?(tc, target.st, root, target.address, value);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot box a native unsigned integer: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_uint` (P6opaque.c 679-696): from the uint target, else from the
/// int target, read as an unsigned integer.
pub fn getUint(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) c.MVMuint64 {
    const repr_data = layout.requireReprData(st, "get_uint");
    const data = layout.realData(data_arg);
    const slot = if (repr_data.unbox_uint_slot >= 0) repr_data.unbox_uint_slot else repr_data.unbox_int_slot;
    if (slot >= 0) {
        const target: Target = .at(repr_data, data, slot);
        return target.st.*.REPR.*.box_funcs.get_uint.?(tc, target.st, root, target.address);
    }
    c.MVM_exception_throw_adhoc(tc, "This type cannot unbox to a native unsigned integer: P6opaque, %s", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_boxed_ref` (P6opaque.c 698-709): the place in the object of the
/// box target whose type is of the REPR `repr_id`.
pub fn getBoxedRef(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, repr_id: c.MVMuint32) callconv(.c) ?*anyopaque {
    _ = root;
    const repr_data = layout.requireReprData(st, "get_boxed_ref");
    const data = layout.realData(data_arg);
    if (repr_data.unbox_slots != null) {
        const slot = repr_data.unbox_slots[repr_id];
        if (slot != layout.no_unbox_slot) return data + repr_data.attribute_offsets[slot];
    }
    c.MVM_exception_throw_adhoc(tc, "P6opaque: get_boxed_ref could not unbox for the representation '%s' of type %s", c.MVM_repr_get_by_id(tc, repr_id).*.name, c.MVM_6model_get_stable_debug_name(tc, st));
}

// ---- the storage spec --------------------------------------------------------------

/// `default_storage_spec` (P6opaque.c 711-718): the spec of a type that is
/// not composed, a reference that boxes nothing.
const default_storage_spec: c.MVMStorageSpec = .{
    .inlineable = c.MVM_STORAGE_SPEC_REFERENCE,
    .bits = 0,
    .@"align" = layout.pointer_alignment,
    .boxed_primitive = c.MVM_STORAGE_SPEC_BP_NONE,
    .can_box = 0,
    .is_unsigned = 0,
};

/// `get_storage_spec` (P6opaque.c 721-727): the spec in the type's REPR
/// data, handed out by its address, or the default one.
pub fn getStorageSpec(tc: Tc, st: St) callconv(.c) [*c]const c.MVMStorageSpec {
    _ = tc;
    const repr_data = layout.reprDataOf(st) orelse return &default_storage_spec;
    return &repr_data.storage_spec;
}

/// `mk_storage_spec` (P6opaque.c 729-745): the spec of a composed type,
/// from its box targets. `can_box` is a set of bits: an int and a uint box
/// target both say "boxes an int", once. The other three fields are left
/// as they are (zero, in a block that compose or the reader zeroed).
pub fn makeStorageSpec(repr_data: *const ReprData, storage_spec: *c.MVMStorageSpec) void {
    storage_spec.inlineable = c.MVM_STORAGE_SPEC_REFERENCE;
    storage_spec.boxed_primitive = c.MVM_STORAGE_SPEC_BP_NONE;
    storage_spec.can_box = 0;
    if (repr_data.unbox_int_slot >= 0) storage_spec.can_box |= c.MVM_STORAGE_SPEC_CAN_BOX_INT;
    if (repr_data.unbox_uint_slot >= 0) storage_spec.can_box |= c.MVM_STORAGE_SPEC_CAN_BOX_INT;
    if (repr_data.unbox_num_slot >= 0) storage_spec.can_box |= c.MVM_STORAGE_SPEC_CAN_BOX_NUM;
    if (repr_data.unbox_str_slot >= 0) storage_spec.can_box |= c.MVM_STORAGE_SPEC_CAN_BOX_STR;
}

// ---- a type's box targets (P6opaque.h) ---------------------------------------------

/// `MVM_p6opaque_box_keeps_value` (P6opaque.c 2910-2952): whether boxing a
/// native of the register kind into an object of this type and unboxing it
/// again gives back every value: the attribute the box goes into is a big
/// integer (for an int or a uint) or a native of 64 bits. The specialiser
/// removes a box/unbox pair only then (OB29). 0 for a type that is not
/// composed.
pub fn boxKeepsValue(tc: Tc, st: St, kind: c.MVMuint16) callconv(.c) c.MVMint32 {
    _ = tc;
    const repr_data = layout.reprDataOf(st) orelse return 0;
    const slot: c.MVMint16 = switch (kind) {
        c.MVM_reg_int64 => repr_data.unbox_int_slot,
        c.MVM_reg_uint64 => if (repr_data.unbox_uint_slot >= 0) repr_data.unbox_uint_slot else repr_data.unbox_int_slot,
        c.MVM_reg_num64 => repr_data.unbox_num_slot,
        else => return 0,
    };
    if (slot < 0) return 0;
    const flattened: St = repr_data.flattened_stables[@intCast(slot)];
    if (flattened == null) return 0;
    switch (flattened.*.REPR.*.ID) {
        c.MVM_REPR_ID_P6bigint => return @intFromBool(kind == c.MVM_reg_int64 or kind == c.MVM_reg_uint64),
        c.MVM_REPR_ID_P6int => {
            const int_repr_data: *const c.MVMP6intREPRData = @ptrCast(@alignCast(flattened.*.REPR_data));
            return @intFromBool(kind != c.MVM_reg_num64 and int_repr_data.bits == 64);
        },
        c.MVM_REPR_ID_P6num => {
            const num_repr_data: *const c.MVMP6numREPRData = @ptrCast(@alignCast(flattened.*.REPR_data));
            return @intFromBool(kind == c.MVM_reg_num64 and num_repr_data.bits == 64);
        },
        else => return 0,
    }
}

/// `MVM_p6opaque_get_bigint_offset` (P6opaque.c 2954-2966): the offset
/// into the object of its big-integer box target, or 0 when the type has
/// none or is not composed.
pub fn getBigintOffset(tc: Tc, st: St) callconv(.c) c.MVMuint16 {
    _ = tc;
    const repr_data = layout.reprDataOf(st) orelse return 0;
    if (repr_data.unbox_slots != null) {
        const slot = repr_data.unbox_slots[c.MVM_REPR_ID_P6bigint];
        if (slot != layout.no_unbox_slot) return @truncate(@sizeOf(c.MVMObject) + @as(usize, repr_data.attribute_offsets[slot]));
    }
    return 0;
}
