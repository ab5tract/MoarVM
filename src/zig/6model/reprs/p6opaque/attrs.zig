//! P6opaque's attribute functions (P6opaque.c 251-564): `get_attribute`,
//! `bind_attribute`, `is_attribute_initialized`, `hint_for` and
//! `attribute_as_atomic`, the slots of the vtable's `attr_funcs`; and the
//! three functions of P6opaque.h that go from a type to the place of an
//! attribute (P6opaque.c 2836-2908, 2968-2976), which the root exports.
//!
//! An attribute is found by its slot: by the hint when the type is not one
//! of multiple inheritance and the hint is a slot of it, else by the class
//! key and the name (`layout.tryGetSlot`). A slot holds a reference, or the
//! body of a flattened type, whose REPR reads and writes it.
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;

// ---- the refusals ------------------------------------------------------------------

/// `no_such_attribute` (P6opaque.c 252-257). The name is encoded into a
/// block of the VM's allocator for the message. `strings_to_free` is the
/// NULL-ended list of such C strings that `MVM_exception_throw_adhoc_free`
/// frees once it has formatted the message, before it throws; nothing else
/// would free them. The other refusals with a name do the same.
pub fn noSuchAttribute(tc: Tc, action: [*:0]const u8, class_handle: Obj, name: [*c]c.MVMString, target_type: St) noreturn {
    const encoded_name = c.MVM_string_utf8_encode_C_string(tc, name);
    var strings_to_free = [_][*c]u8{ encoded_name, null };
    c.MVM_exception_throw_adhoc_free(tc, &strings_to_free, "P6opaque: no such attribute '%s' on type %s in a %s when trying to %s", encoded_name, c.MVM_6model_get_debug_name(tc, class_handle), c.MVM_6model_get_stable_debug_name(tc, target_type), action);
}

/// `invalid_access_kind` (P6opaque.c 259-264).
fn invalidAccessKind(tc: Tc, action: [*:0]const u8, class_handle: Obj, name: [*c]c.MVMString, kind_name: [*:0]const u8) noreturn {
    const encoded_name = c.MVM_string_utf8_encode_C_string(tc, name);
    var strings_to_free = [_][*c]u8{ encoded_name, null };
    c.MVM_exception_throw_adhoc_free(tc, &strings_to_free, "P6opaque: invalid %s attribute '%s' in type %s for kind %s", action, encoded_name, c.MVM_6model_get_debug_name(tc, class_handle), kind_name);
}

/// The name of a native register kind in a refusal, or null for a kind an
/// attribute is not read or bound with.
inline fn nativeKindName(kind: c.MVMuint16) ?[*:0]const u8 {
    return switch (kind) {
        c.MVM_reg_int64 => "int64",
        c.MVM_reg_uint64 => "uint64",
        c.MVM_reg_num64 => "num64",
        c.MVM_reg_str => "str",
        else => null,
    };
}

/// The slot the two accessors go by: the hint when it is a slot of the
/// type and the type has no multiple inheritance, else the lookup.
inline fn slotByHintOrName(tc: Tc, repr_data: *const ReprData, class_handle: Obj, name: [*c]c.MVMString, hint: c.MVMint64) c.MVMint64 {
    return if (hint >= 0 and hint < repr_data.num_attributes and repr_data.mi == 0)
        hint
    else
        layout.tryGetSlot(tc, repr_data, class_handle, name);
}

// ---- get_attribute -----------------------------------------------------------------

/// `get_attribute` (P6opaque.c 267-392). A flattened attribute read as an
/// object is boxed into a new object of its type; a reference attribute
/// that holds nothing is auto-vivified from the type's value for it (a
/// clone of a concrete value, or the value itself for a type object), and
/// is VMNull without one.
pub fn getAttribute(tc: Tc, st: St, root_arg: Obj, data_arg: ?*anyopaque, class_handle: Obj, name: [*c]c.MVMString, hint: c.MVMint64, result_register: [*c]c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var root = root_arg;
    const data = layout.realData(data_arg);
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using get_attribute", c.MVM_6model_get_stable_debug_name(tc, st));

    // Try the slot allocation first.
    const found_slot = slotByHintOrName(tc, repr_data, class_handle, name, hint);
    // Otherwise, complain that the attribute doesn't exist.
    if (found_slot < 0) noSuchAttribute(tc, "get a value", class_handle, name, st);
    const slot: usize = @intCast(found_slot);
    var attr_st: St = repr_data.flattened_stables[slot];
    if (attr_st != null) {
        switch (kind) {
            c.MVM_reg_obj => {
                const roots = moar.rootN(tc, .{ &root, &attr_st });
                defer roots.pop(tc);
                // Need to produce a boxed version of this attribute.
                const cloned: Obj = attr_st.*.REPR.*.allocate.?(tc, attr_st);

                // The object goes into the register before `copy_to` is
                // called: if `copy_to` allocates, the object may have moved
                // after it, and the collector updates the register.
                result_register.*.o = cloned;
                const copy_to = attr_st.*.REPR.*.copy_to orelse moar.nullDeref(0);
                copy_to(tc, attr_st, layout.realData(layout.bodyOf(root)) + repr_data.attribute_offsets[slot], cloned, layout.bodyOf(cloned));
            },
            c.MVM_reg_int64 => result_register.*.i64 = attr_st.*.REPR.*.box_funcs.get_int.?(tc, attr_st, root, data + repr_data.attribute_offsets[slot]),
            c.MVM_reg_uint64 => result_register.*.i64 = @bitCast(attr_st.*.REPR.*.box_funcs.get_uint.?(tc, attr_st, root, data + repr_data.attribute_offsets[slot])),
            c.MVM_reg_num64 => result_register.*.n64 = attr_st.*.REPR.*.box_funcs.get_num.?(tc, attr_st, root, data + repr_data.attribute_offsets[slot]),
            c.MVM_reg_str => result_register.*.s = attr_st.*.REPR.*.box_funcs.get_str.?(tc, attr_st, root, data + repr_data.attribute_offsets[slot]),
            else => c.MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute lookup in %s", c.MVM_6model_get_stable_debug_name(tc, st)),
        }
        return;
    }
    if (kind != c.MVM_reg_obj) {
        if (nativeKindName(kind)) |kind_name| invalidAccessKind(tc, "native access", class_handle, name, kind_name);
        c.MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute lookup in %s", c.MVM_6model_get_stable_debug_name(tc, st));
    }
    const result = layout.objectAt(data, repr_data.attribute_offsets[slot]);
    if (result != null) {
        result_register.*.o = result;
        return;
    }
    // Maybe we know how to auto-viv it to a container.
    result_register.*.o = autoVivify(tc, repr_data, root, data, slot, result_register);
}

/// What a reference attribute that holds nothing reads as, for
/// `get_attribute` (its auto-vivification, P6opaque.c 331-362): VMNull when
/// the type has no value to vivify the slot with; the value itself, bound
/// into the slot, when it is a type object; a clone of it, bound into the
/// slot, when it is concrete. `data` is the object's real body. The clone
/// goes into `clone_register`, the caller's result register, before
/// `copy_to` is called, and is read from there afterwards: if `copy_to`
/// allocates, the clone may have moved, and the collector updates the
/// register. The object and the value are rooted across the allocation.
/// (The delegate functions vivify with roots of their own, delegate.zig
/// `getDelegate`.)
fn autoVivify(tc: Tc, repr_data: *const ReprData, root_arg: Obj, data: [*]u8, slot: usize, clone_register: [*c]c.MVMRegister) Obj {
    var root = root_arg;
    if (repr_data.auto_viv_values == null) return tc.*.instance.*.VMNull;
    var value: Obj = repr_data.auto_viv_values[slot];
    if (value == null) return tc.*.instance.*.VMNull;
    if (!layout.isConcrete(value)) {
        layout.setObjectAt(tc, root, data, repr_data.attribute_offsets[slot], value);
        return value;
    }
    const roots = moar.rootN(tc, .{ &value, &root });
    defer roots.pop(tc);
    const cloned: Obj = value.*.st.*.REPR.*.allocate.?(tc, value.*.st);
    clone_register.*.o = cloned;
    const copy_to = value.*.st.*.REPR.*.copy_to orelse moar.nullDeref(0);
    copy_to(tc, value.*.st, layout.bodyOf(value), cloned, layout.bodyOf(cloned));
    layout.setObjectAt(tc, root, layout.realData(layout.bodyOf(root)), repr_data.attribute_offsets[slot], clone_register.*.o);
    return clone_register.*.o;
}

// ---- bind_attribute ----------------------------------------------------------------

/// `bind_attribute` (P6opaque.c 395-482). An object bound into a flattened
/// attribute is copied into it, and must be a concrete object of the
/// attribute's type.
pub fn bindAttribute(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, class_handle: Obj, name: [*c]c.MVMString, hint: c.MVMint64, value_register: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    const data = layout.realData(data_arg);
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using bind_attribute_boxed", c.MVM_6model_get_stable_debug_name(tc, st));

    // Try the slot allocation first.
    const found_slot = slotByHintOrName(tc, repr_data, class_handle, name, hint);
    // Otherwise, complain that the attribute doesn't exist.
    if (found_slot < 0) noSuchAttribute(tc, "bind a value", class_handle, name, st);
    const slot: usize = @intCast(found_slot);
    const attr_st: St = repr_data.flattened_stables[slot];
    const attribute: ?*anyopaque = data + repr_data.attribute_offsets[slot];
    switch (kind) {
        c.MVM_reg_obj => {
            const value: Obj = value_register.o;
            if (attr_st == null) return layout.setObjectAt(tc, root, data, repr_data.attribute_offsets[slot], value);
            const value_st: St = value.*.st;
            if (attr_st == value_st and !layout.isConcrete(value)) {
                // A type object has no body to copy from.
                const encoded_name = c.MVM_string_utf8_encode_C_string(tc, name);
                var strings_to_free = [_][*c]u8{ encoded_name, null };
                c.MVM_exception_throw_adhoc_free(tc, &strings_to_free, "P6opaque: cannot store a type object (of type %s) into the flattened attribute '%s' of type %s", c.MVM_6model_get_stable_debug_name(tc, value_st), encoded_name, c.MVM_6model_get_stable_debug_name(tc, attr_st));
            }
            if (attr_st != value_st)
                c.MVM_exception_throw_adhoc(tc, "P6opaque: representation mismatch when storing value (of type %s) to attribute (of type %s)", c.MVM_6model_get_stable_debug_name(tc, value_st), c.MVM_6model_get_stable_debug_name(tc, attr_st));
            const copy_to = value_st.*.REPR.*.copy_to orelse moar.nullDeref(0);
            copy_to(tc, attr_st, layout.bodyOf(value), root, attribute);
        },
        c.MVM_reg_int64 => {
            if (attr_st == null) invalidAccessKind(tc, "native bind to", class_handle, name, "int64");
            attr_st.*.REPR.*.box_funcs.set_int.?(tc, attr_st, root, attribute, value_register.i64);
        },
        c.MVM_reg_uint64 => {
            if (attr_st == null) invalidAccessKind(tc, "native bind to", class_handle, name, "uint64");
            attr_st.*.REPR.*.box_funcs.set_uint.?(tc, attr_st, root, attribute, @bitCast(value_register.i64));
        },
        c.MVM_reg_num64 => {
            if (attr_st == null) invalidAccessKind(tc, "native bind to", class_handle, name, "num64");
            attr_st.*.REPR.*.box_funcs.set_num.?(tc, attr_st, root, attribute, value_register.n64);
        },
        c.MVM_reg_str => {
            if (attr_st == null) invalidAccessKind(tc, "native bind to", class_handle, name, "str");
            attr_st.*.REPR.*.box_funcs.set_str.?(tc, attr_st, root, attribute, value_register.s);
        },
        else => c.MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute bind in %s", c.MVM_6model_get_stable_debug_name(tc, st)),
    }
}

// ---- is_attribute_initialized, hint_for, attribute_as_atomic -----------------------

/// `is_attribute_initialized` (P6opaque.c 484-512). A reference attribute
/// is initialized when it holds an object. A flattened attribute has no
/// state "not bound": it holds a value from the moment the object exists,
/// so the answer for it is 1, and its bytes, which are as many as its type
/// takes and not a pointer's, are not looked at. A native string is the
/// exception: its slot is the pointer to the string, null until one is
/// bound. The hint is not used (the C's lookup by it is commented out).
pub fn isAttributeInitialized(tc: Tc, st: St, data_arg: ?*anyopaque, class_handle: Obj, name: [*c]c.MVMString, hint: c.MVMint64) callconv(.c) c.MVMint64 {
    _ = hint;
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using is_attribute_initialized", c.MVM_6model_get_stable_debug_name(tc, st));
    const data = layout.realData(data_arg);
    const found_slot = layout.tryGetSlot(tc, repr_data, class_handle, name);
    if (found_slot < 0) noSuchAttribute(tc, "check if it's initialized", class_handle, name, st);
    const slot: usize = @intCast(found_slot);
    const flattened_st: St = repr_data.flattened_stables[slot];
    if (flattened_st != null and flattened_st.*.REPR.*.ID != c.MVM_REPR_ID_P6str) return 1;
    return @intFromBool(layout.objectAt(data, repr_data.attribute_offsets[slot]) != null);
}

/// `hint_for` (P6opaque.c 515-522): the attribute's slot, or `MVM_NO_HINT`
/// for a name the class does not have and for a type that is not composed.
pub fn hintFor(tc: Tc, st: St, class_key: Obj, name: [*c]c.MVMString) callconv(.c) c.MVMint64 {
    const repr_data = layout.reprDataOf(st) orelse return c.MVM_NO_HINT;
    const slot = layout.tryGetSlot(tc, repr_data, class_key, name);
    return if (slot >= 0) slot else c.MVM_NO_HINT;
}

/// `attribute_as_atomic` (P6opaque.c 524-564): the address of an attribute
/// for an atomic operation. An integer operation takes a native integer of
/// the size of `AO_t` (a P6bigint boxes an int in 64 bits too, but its body
/// is a small integer and a flag, or a pointer); an object operation stores
/// a pointer, so it takes a reference attribute and not a flattened one's
/// bytes.
pub fn attributeAsAtomic(tc: Tc, st: St, data_arg: ?*anyopaque, class_handle: Obj, name: [*c]c.MVMString, kind: c.MVMuint16) callconv(.c) [*c]c.AO_t {
    const data = layout.realData(data_arg);
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using get_attribute", c.MVM_6model_get_stable_debug_name(tc, st));
    const found_slot = layout.tryGetSlot(tc, repr_data, class_handle, name);
    if (found_slot < 0) noSuchAttribute(tc, "get atomic reference to", class_handle, name, st);
    const slot: usize = @intCast(found_slot);
    const attr_st: St = repr_data.flattened_stables[slot];
    if (kind == c.MVM_reg_int64) {
        if (attr_st != null) {
            const storage_spec: *const c.MVMStorageSpec = attr_st.*.REPR.*.get_storage_spec.?(tc, attr_st);
            if (attr_st.*.REPR.*.ID == c.MVM_REPR_ID_P6int and
                storage_spec.inlineable != 0 and storage_spec.boxed_primitive == c.MVM_STORAGE_SPEC_BP_INT and
                storage_spec.bits / 8 == @sizeOf(c.AO_t))
                return @ptrCast(@alignCast(data + repr_data.attribute_offsets[slot]));
        }
        c.MVM_exception_throw_adhoc(tc, "Can only do an atomic integer operation on an atomicint attribute");
    } else if (kind == c.MVM_reg_obj and attr_st == null) {
        return @ptrCast(@alignCast(data + repr_data.attribute_offsets[slot]));
    }
    c.MVM_exception_throw_adhoc(tc, "Can only perform atomic operations on object or atomicint attributes");
}

// ---- from a type to the place of an attribute (P6opaque.h) -------------------------

/// `repr_data_for_attr_offset` (P6opaque.c 2836-2851): the REPR data of a
/// type that is asked for the offset of an attribute. The type is whatever
/// the caller was given (the configurer of a container spec asks for the
/// type that setcontspec names), so it may be of another representation,
/// whose REPR data is not P6opaque's, or not composed yet.
fn reprDataForAttrOffset(tc: Tc, asked_type: Obj) *ReprData {
    const st: St = asked_type.*.st;
    if (st.*.REPR.*.ID != c.MVM_REPR_ID_P6opaque)
        c.MVM_exception_throw_adhoc(tc, "P6opaque: cannot get the offset of an attribute of %s, a type of the representation %s", c.MVM_6model_get_stable_debug_name(tc, st), st.*.REPR.*.name);
    return layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before asking for the offset of an attribute", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `MVM_p6opaque_attr_offset` (P6opaque.c 2853-2862): the offset of an
/// attribute in the body, for optimizing access to it on precisely known
/// types.
pub fn attrOffset(tc: Tc, asked_type: Obj, class_handle: Obj, name: [*c]c.MVMString) callconv(.c) usize {
    const repr_data = reprDataForAttrOffset(tc, asked_type);
    const slot = layout.tryGetSlot(tc, repr_data, class_handle, name);
    if (slot < 0) noSuchAttribute(tc, "get the offset of", class_handle, name, asked_type.*.st);
    return repr_data.attribute_offsets[@intCast(slot)];
}

/// `narrow_tracked_attribute` (P6opaque.c 2864-2875): a dispatcher reads a
/// tracked attribute as 64 bits (the dispatch program's attribute loads and
/// the specialiser's translation of them), so a native attribute narrower
/// than that is refused rather than read with the bytes after it.
fn narrowTrackedAttribute(tc: Tc, name: [*c]c.MVMString, bits: c.MVMint16) noreturn {
    const encoded_name = c.MVM_string_utf8_encode_C_string(tc, name);
    var strings_to_free = [_][*c]u8{ encoded_name, null };
    c.MVM_exception_throw_adhoc_free(tc, &strings_to_free, "Cannot use dispatcher-track-attr on a native attribute narrower than 64 bits (attribute %s is %d bits)", encoded_name, @as(c_int, bits));
}

/// `MVM_p6opaque_attr_offset_and_arg_type` (P6opaque.c 2877-2908): the
/// offset of an attribute and the kind of argument it is. Only valid on
/// attribute types that can be passed as arguments.
pub fn attrOffsetAndArgType(tc: Tc, asked_type: Obj, class_handle: Obj, name: [*c]c.MVMString, offset_out: [*c]usize, type_out: [*c]c.MVMCallsiteFlags) callconv(.c) void {
    const repr_data = reprDataForAttrOffset(tc, asked_type);
    const found_slot = layout.tryGetSlot(tc, repr_data, class_handle, name);
    if (found_slot < 0) noSuchAttribute(tc, "get a value", class_handle, name, asked_type.*.st);
    const slot: usize = @intCast(found_slot);
    offset_out.* = repr_data.attribute_offsets[slot];
    const flattened: St = repr_data.flattened_stables[slot];
    if (flattened == null) {
        type_out.* = c.MVM_CALLSITE_ARG_OBJ;
    } else if (flattened.*.REPR.*.ID == c.MVM_REPR_ID_P6int) {
        const int_repr_data: *const c.MVMP6intREPRData = @ptrCast(@alignCast(flattened.*.REPR_data));
        if (int_repr_data.bits != 64) narrowTrackedAttribute(tc, name, int_repr_data.bits);
        type_out.* = if (int_repr_data.storage_spec.boxed_primitive == c.MVM_STORAGE_SPEC_BP_INT) c.MVM_CALLSITE_ARG_INT else c.MVM_CALLSITE_ARG_UINT;
    } else if (flattened.*.REPR.*.ID == c.MVM_REPR_ID_P6num) {
        const num_repr_data: *const c.MVMP6numREPRData = @ptrCast(@alignCast(flattened.*.REPR_data));
        if (num_repr_data.bits != 64) narrowTrackedAttribute(tc, name, num_repr_data.bits);
        type_out.* = c.MVM_CALLSITE_ARG_NUM;
    } else if (flattened.*.REPR.*.ID == c.MVM_REPR_ID_P6str) {
        type_out.* = c.MVM_CALLSITE_ARG_STR;
    } else {
        c.MVM_exception_throw_adhoc(tc, "Cannot use this kind of attribute like an argument");
    }
}

/// `MVM_p6opaque_offset_to_attr_idx` (P6opaque.c 2968-2976): the slot of
/// the attribute at an offset. The C reads the REPR data without a test.
pub fn offsetToAttrIdx(tc: Tc, asked_type: Obj, offset: usize) callconv(.c) c.MVMuint32 {
    const repr_data = layout.requireReprData(asked_type.*.st, "MVM_p6opaque_offset_to_attr_idx");
    for (0..repr_data.num_attributes) |slot| {
        if (repr_data.attribute_offsets[slot] == offset) return @intCast(slot);
    }
    c.MVM_oops(tc, "P6opaque: slot offset not found");
}
