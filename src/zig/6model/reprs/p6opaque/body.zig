//! The life of a P6opaque object and of a type's REPR data (P6opaque.c
//! 77-249, 1644-1686 and 1735-1856): `type_object_for`, `allocate`,
//! `initialize`, `copy_to`, the collector's hooks (`gc_mark`, `gc_free`,
//! `gc_mark_repr_data`, `gc_free_repr_data`), the replaced body and
//! `change_type`.
//!
//! An object's body is the pointer to a replaced body and then the
//! attributes. A mixin (`change_type`) that needs a larger body cannot
//! resize the object, so it allocates the new body outside the collector's
//! heap and stores its address in `replaced`; every function here and in
//! the other files reads the attributes through `layout.realData`.
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;
const NameMap = layout.NameMap;
const Body = layout.Body;

// ---- types and objects -------------------------------------------------------------

/// `type_object_for` (P6opaque.c 77-89) for the table `this_repr`: a new
/// STable of it and its type object. The type has no REPR data and a size
/// of 0 until it is composed. Generates one function per table, which
/// holds the table's address.
pub fn typeObjectFor(comptime this_repr: *const c.MVMREPROps) fn (Tc, Obj) callconv(.c) Obj {
    return struct {
        fn typeObjectFor(tc: Tc, how: Obj) callconv(.c) Obj {
            var st = c.MVM_gc_allocate_stable(tc, this_repr, how);
            const temp_root = moar.root(tc, &st);
            defer temp_root.pop(tc);
            const type_object = c.MVM_gc_allocate_type_object(tc, st);
            moar.assignRef(tc, &st.*.header, &st.*.WHAT, type_object);
            st.*.size = 0; // Is updated later.
            return st.*.WHAT;
        }
    }.typeObjectFor;
}

/// `allocate` (P6opaque.c 91-97): an object of a composed type.
pub fn allocate(tc: Tc, st: St) callconv(.c) Obj {
    if (st.*.size != 0) return c.MVM_gc_allocate_object(tc, st);
    c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before allocating", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `initialize` (P6opaque.c 99-114): the flattened attributes whose REPR
/// has an `initialize` get it.
pub fn initialize(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) void {
    const data = layout.realData(data_arg);
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using initialize", c.MVM_6model_get_stable_debug_name(tc, st));
    var slots: layout.SlotListWalker = .of(repr_data.initialize_slots);
    while (slots.next()) |slot| {
        const flattened_st: St = repr_data.flattened_stables[slot];
        const initialize_attribute = flattened_st.*.REPR.*.initialize orelse moar.nullDeref(0);
        initialize_attribute(tc, flattened_st, root, data + repr_data.attribute_offsets[slot]);
    }
}

/// `copy_to` (P6opaque.c 116-135): the body of one object into another,
/// which has its body in place: each flattened attribute by its REPR's
/// `copy_to`, each reference that is set with the write barrier of the
/// destination. The C reads the REPR data without a test.
pub fn copyTo(tc: Tc, st: St, source_arg: ?*anyopaque, destination_root: Obj, destination_arg: ?*anyopaque) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "copy_to");
    const source_body = layout.realData(source_arg);
    const destination_body: [*]u8 = @ptrCast(destination_arg);
    for (0..repr_data.num_attributes) |slot| {
        const flattened_st: St = repr_data.flattened_stables[slot];
        const offset = repr_data.attribute_offsets[slot];
        if (flattened_st != null) {
            // Flattened in REPRs need a chance to copy themselves.
            const copy_attribute = flattened_st.*.REPR.*.copy_to orelse moar.nullDeref(0);
            copy_attribute(tc, flattened_st, source_body + offset, destination_root, destination_body + offset);
        } else {
            const referenced = layout.objectAt(source_body, offset);
            if (referenced != null) layout.setObjectAt(tc, destination_root, destination_body, offset, referenced);
        }
    }
}

// ---- the collector's hooks ---------------------------------------------------------

/// `gc_mark` (P6opaque.c 137-161): the references of an object, and what
/// its flattened attributes hold. An STable the reader stubbed whose row
/// was refused before its REPR data was read has none, and the objects of
/// it the reader stubbed are zeroed: there is nothing to mark (OB193).
pub fn gcMark(tc: Tc, st: St, data_arg: ?*anyopaque, worklist: [*c]c.MVMGCWorklist) callconv(.c) void {
    const repr_data = layout.reprDataOf(st) orelse return;
    const data = layout.realData(data_arg);

    // Mark objects.
    for (0..repr_data.gc_obj_mark_offsets_count) |mark_index|
        moar.worklistAdd(tc, worklist, data + repr_data.gc_obj_mark_offsets[mark_index]);

    // Mark any nested reprs that need it.
    var slots: layout.SlotListWalker = .of(repr_data.gc_mark_slots);
    while (slots.next()) |slot| {
        const flattened_st: St = repr_data.flattened_stables[slot];
        const mark_attribute = flattened_st.*.REPR.*.gc_mark orelse moar.nullDeref(0);
        mark_attribute(tc, flattened_st, data + repr_data.attribute_offsets[slot], worklist);
    }
}

/// `gc_mark_repr_data` (P6opaque.c 185-218): what the REPR data of a type
/// refers to: the flattened STables, the auto-vivification values, and the
/// class keys and names of the name map. Each table is tested for NULL, as
/// in the C; a type that is not composed has no REPR data.
pub fn gcMarkReprData(tc: Tc, st: St, worklist: [*c]c.MVMGCWorklist) callconv(.c) void {
    const repr_data = layout.reprDataOf(st) orelse return;

    if (repr_data.flattened_stables != null) {
        for (0..repr_data.num_attributes) |slot| {
            if (repr_data.flattened_stables[slot] != null) moar.worklistAdd(tc, worklist, &repr_data.flattened_stables[slot]);
        }
    }

    if (repr_data.auto_viv_values != null) {
        for (0..repr_data.num_attributes) |slot| {
            if (repr_data.auto_viv_values[slot] != null) moar.worklistAdd(tc, worklist, &repr_data.auto_viv_values[slot]);
        }
    }

    var classes: layout.NameMapWalker = .of(repr_data);
    while (classes.next()) |entry| {
        for (0..entry.num_attrs) |name_index| moar.worklistAdd(tc, worklist, &entry.names[name_index]);
        moar.worklistAdd(tc, worklist, &entry.class_key);
    }
}

/// The two hooks that free, over an allocator: `Frees(Source).gcFree` and
/// `.gcFreeReprData` are the functions of the vtable's `gc_free` and
/// `gc_free_repr_data` slots, which free blocks of `layout.Blocks(Source)`.
/// Generates those two functions per `Source`.
pub fn Frees(comptime Source: type) type {
    return struct {
        const Blocks = layout.Blocks(Source);

        /// `gc_free` (P6opaque.c 163-183): the flattened attributes whose
        /// REPR has a `gc_cleanup` get it, and a replaced body is freed.
        /// An STable stubbed by a refused row has no REPR data, and so no
        /// nested reprs (OB193).
        pub fn gcFree(tc: Tc, object: Obj) callconv(.c) void {
            const data = layout.realData(layout.bodyOf(object));

            // Cleanup any nested reprs that need it.
            if (layout.reprDataOf(object.*.st)) |repr_data| {
                var slots: layout.SlotListWalker = .of(repr_data.gc_cleanup_slots);
                while (slots.next()) |slot| {
                    const flattened_st: St = repr_data.flattened_stables[slot];
                    const cleanup_attribute = flattened_st.*.REPR.*.gc_cleanup orelse moar.nullDeref(0);
                    cleanup_attribute(tc, flattened_st, data + repr_data.attribute_offsets[slot]);
                }
            }

            // If we replaced the object body, free the replacement.
            const instance: *layout.Instance = @ptrCast(@alignCast(object));
            Blocks.free(instance.body.replaced);
        }

        /// `gc_free_repr_data` (P6opaque.c 244-249): frees the REPR data
        /// of a type that has some (a type may not have survived to
        /// composition). The STable's pointer is left as it is, as in the
        /// C (the ruling R8).
        pub fn gcFreeReprData(tc: Tc, st: St) callconv(.c) void {
            _ = tc;
            if (layout.reprDataOf(st)) |repr_data| Blocks.freeReprData(repr_data);
        }
    };
}

// ---- the replaced body -------------------------------------------------------------

/// `allocate_replaced_body` (P6opaque.c 1644-1686): gives the object a
/// body of the size of `new_type`, outside the collector's heap, with what
/// the object holds copied into it.
///
/// The size of what the object holds now is the size it was allocated with
/// while its body is its own block, which a change of its STable does not
/// change; a replaced body has the size of the object's type.
///
/// The copy takes no more than the one holds and the other takes. The
/// pointers it copies need no write barrier. The barrier is not about
/// where a pointer is stored but about which object holds it: it puts the
/// object on the list of old objects that may refer to young ones, and a
/// collection finds the pointers of such an object through its REPR, which
/// follows `body->replaced`. The copy gives the object no pointer it did
/// not hold, so if it is old and holds a young one, it is on that list
/// already. What a body grows by is zeroes.
///
/// The copy moves what a flattened attribute owns outside the body (the
/// mp_int of a P6bigint, the strings and arrays of a NativeCall body),
/// where the REPR's `copy_to` would make a second one. That is why the old
/// block is freed as bytes, with no `gc_cleanup` of its attributes. It
/// needs the new body to be no shorter than what the old one holds: a copy
/// that is cut leaves what lay past the cut owned by nothing.
/// `change_type` refuses a type that lays a class of the object's type out
/// differently, so it does not come here with a shorter one, and
/// `deserialize` passes the object's own type.
///
/// An earlier replaced body is freed at the next safepoint: another thread
/// may be reading it.
pub fn allocateReplacedBody(tc: Tc, object: Obj, new_type: St) void {
    // Get current object body.
    const body: *Body = @ptrCast(@alignCast(layout.bodyOf(object)));
    const old_body_bytes: [*]const u8 = @ptrCast(body.replaced orelse @as(*anyopaque, body));

    // Allocate new memory.
    // The subtractions wrap, as the C's `size_t` ones do: a type without a
    // size asks for a block no allocator has, which is the VM's panic.
    const new_size: usize = @as(usize, new_type.*.size) -% @sizeOf(c.MVMObject);
    const old_size: usize = @as(usize, if (body.replaced != null) object.*.st.*.size else object.*.header.size) -% @sizeOf(c.MVMObject);
    const new_body = moar.allocZeroed(new_size);

    // Copy existing to new.
    const copied_size = @min(old_size, new_size);
    @memcpy(new_body[0..copied_size], old_body_bytes[0..copied_size]);

    // Pointer switch, taking care of existing body issues.
    const replaced_before = body.replaced;
    body.replaced = new_body;
    if (replaced_before) |old_replaced| moar.freeAtSafepoint(tc, old_replaced);
}

// ---- change_type -------------------------------------------------------------------

/// `check_shared_class_layout` (P6opaque.c 1735-1774): throws unless a
/// class that the type of an object and the type it is to change to both
/// have is laid out in the new type as it is in the object's: as many
/// attributes, and each with the same slot, name, offset in the body and
/// flattened type. The types that nqp's and Rakudo's meta-objects make for
/// a mixin are composed from the attributes of the type they are mixed
/// into, and pass. A type composed by hand need not, and the object's
/// bytes would then be read as something they are not.
fn checkSharedClassLayout(tc: Tc, object: Obj, new_type: Obj, cur_repr_data: *const ReprData, new_repr_data: *const ReprData, cur_map_entry: *const NameMap, new_map_entry: *const NameMap) void {
    if (cur_map_entry.num_attrs != new_map_entry.num_attrs)
        c.MVM_exception_throw_adhoc(tc, "Incompatible attribute layouts in P6opaque rebless for types %s and %s (class %s has %u and %u attributes)", c.MVM_6model_get_debug_name(tc, object), c.MVM_6model_get_debug_name(tc, new_type), c.MVM_6model_get_debug_name(tc, cur_map_entry.class_key), @as(c_uint, cur_map_entry.num_attrs), @as(c_uint, new_map_entry.num_attrs));

    for (0..cur_map_entry.num_attrs) |attr_index| {
        const cur_slot = cur_map_entry.slots[attr_index];
        const new_slot = new_map_entry.slots[attr_index];
        const cur_name = cur_map_entry.names[attr_index];
        const new_name = new_map_entry.names[attr_index];
        if (cur_slot != new_slot or
            (cur_name != new_name and c.MVM_string_equal(tc, cur_name, new_name) == 0) or
            cur_repr_data.attribute_offsets[cur_slot] != new_repr_data.attribute_offsets[new_slot] or
            cur_repr_data.flattened_stables[cur_slot] != new_repr_data.flattened_stables[new_slot])
        {
            const encoded_cur_name = c.MVM_string_utf8_encode_C_string(tc, cur_name);
            const encoded_new_name = c.MVM_string_utf8_encode_C_string(tc, new_name);
            // The NULL-ended list of C strings that the throw frees once
            // it has formatted the message.
            var strings_to_free = [_][*c]u8{ encoded_cur_name, encoded_new_name, null };
            c.MVM_exception_throw_adhoc_free(tc, &strings_to_free, "Incompatible attribute layouts in P6opaque rebless for types %s and %s (class %s, attribute %d: %s and %s)", c.MVM_6model_get_debug_name(tc, object), c.MVM_6model_get_debug_name(tc, new_type), c.MVM_6model_get_debug_name(tc, cur_map_entry.class_key), @as(c_int, @intCast(attr_index)), encoded_cur_name, encoded_new_name);
        }
    }
}

/// `change_type` (P6opaque.c 1776-1856): gives a concrete object the type
/// `new_type`, a composed mixin type of this REPR whose classes start with
/// the object's classes, each laid out as the object has it.
pub fn changeType(tc: Tc, object: Obj, new_type: Obj) callconv(.c) void {
    const new_st: St = new_type.*.st;

    // Ensure we don't have a type object.
    if (!layout.isConcrete(object))
        c.MVM_exception_throw_adhoc(tc, "Cannot change the type of a %s type object", c.MVM_6model_get_debug_name(tc, object));

    // If the type is already the same, nothing to do.
    if (object.*.st == new_st) return;

    // Ensure that the REPR of the new type is also P6opaque.
    if (new_st.*.REPR.*.ID != object.*.st.*.REPR.*.ID)
        c.MVM_exception_throw_adhoc(tc, "New type for %s must have a matching representation (P6opaque vs %s)", c.MVM_6model_get_debug_name(tc, object), new_st.*.REPR.*.name);

    // Ensure the target type is a mixin type.
    if (new_st.*.is_mixin_type == 0)
        c.MVM_exception_throw_adhoc(tc, "New type %s for %s is not a mixin type", c.MVM_6model_get_debug_name(tc, new_type), c.MVM_6model_get_debug_name(tc, object));

    // Ensure the target type has a layout.
    const new_repr_data = layout.reprDataOf(new_st) orelse
        c.MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using change_type", c.MVM_6model_get_debug_name(tc, new_type));
    // The object's own type: the C reads its REPR data without a test.
    const cur_repr_data = layout.requireReprData(object.*.st, "change_type");

    // Ensure the MRO prefixes match up, and that the classes the two types
    // share have one layout. The leading classes without attributes are
    // skipped on each side. The two name maps are read without a test for
    // NULL, as in the C: compose and the reader always make one.
    var cur_map_entry: [*]const NameMap = cur_repr_data.name_to_index_mapping;
    var new_map_entry: [*]const NameMap = new_repr_data.name_to_index_mapping;
    while (cur_map_entry[0].class_key != null and cur_map_entry[0].num_attrs == 0) cur_map_entry += 1;
    while (new_map_entry[0].class_key != null and new_map_entry[0].num_attrs == 0) new_map_entry += 1;
    while (cur_map_entry[0].class_key != null) {
        if (new_map_entry[0].class_key == null or new_map_entry[0].class_key != cur_map_entry[0].class_key)
            c.MVM_exception_throw_adhoc(tc, "Incompatible MROs in P6opaque rebless for types %s and %s", c.MVM_6model_get_debug_name(tc, object), c.MVM_6model_get_debug_name(tc, new_type));
        checkSharedClassLayout(tc, object, new_type, cur_repr_data, new_repr_data, &cur_map_entry[0], &new_map_entry[0]);
        cur_map_entry += 1;
        new_map_entry += 1;
    }

    // Resize if needed. The size of what the object holds is worked out as
    // in `allocateReplacedBody`.
    const body: *Body = @ptrCast(@alignCast(layout.bodyOf(object)));
    const held_body_size: usize = @as(usize, if (body.replaced != null) object.*.st.*.size else object.*.header.size) -% @sizeOf(c.MVMObject);
    var new_body_size = held_body_size;
    if (object.*.st.*.size != new_st.*.size) {
        allocateReplacedBody(tc, object, new_st);
        new_body_size = @as(usize, new_st.*.size) -% @sizeOf(c.MVMObject);
    }

    // The flattened attributes that the new type adds are zeroes now. Those
    // whose REPR has an initialize get it, as they do in an object that is
    // created of the new type: for a P6bigint, all zeroes is not the value
    // 0 but a big integer without its digits. The attributes of the classes
    // the two types share keep what they hold; they come first in both and
    // have the same slots.
    const data = layout.realData(body);
    var slots: layout.SlotListWalker = .of(new_repr_data.initialize_slots);
    while (slots.next()) |slot| {
        const offset: usize = new_repr_data.attribute_offsets[slot];
        if ((slot >= cur_repr_data.num_attributes or offset >= held_body_size) and offset < new_body_size) {
            const flattened_st: St = new_repr_data.flattened_stables[slot];
            const initialize_attribute = flattened_st.*.REPR.*.initialize orelse moar.nullDeref(0);
            initialize_attribute(tc, flattened_st, object, data + offset);
        }
    }

    // Finally, ready to switch over the STable.
    moar.assignRef(tc, &object.*.header, &object.*.st, new_st);
}
