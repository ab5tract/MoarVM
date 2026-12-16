//! P6opaque's `compose` (P6opaque.c 755-1160): the attribute protocol of a
//! type, `{ attribute => [ [class key, [attribute hashes], [parents]], ... ] }`
//! with the most derived class first, made into the type's REPR data and
//! object size. Two passes: the first makes every call into the protocol's
//! objects and every check and allocates nothing, so that a refusal leaves
//! no block behind; the second allocates and fills the tables.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");
const box = @import("box.zig");
const shared = @import("../p6/shared.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;
const NameMap = layout.NameMap;
const Cursor = layout.Cursor;

/// The storage spec of the type an attribute is declared with:
/// `REPR(type)->get_storage_spec(tc, STABLE(type))`.
inline fn storageSpecOf(tc: Tc, attribute_type: Obj) *const c.MVMStorageSpec {
    const st: St = attribute_type.*.st;
    return st.*.REPR.*.get_storage_spec.?(tc, st);
}

/// `REPR(hash)->ass_funcs.exists_key(tc, STABLE(hash), hash,
/// OBJECT_BODY(hash), (MVMObject *)key)`, as compose asks for the box
/// target's key.
inline fn existsKey(tc: Tc, hash: Obj, key: [*c]c.MVMString) c.MVMint64 {
    const st: St = hash.*.st;
    return st.*.REPR.*.ass_funcs.exists_key.?(tc, st, hash, layout.bodyOf(hash), @ptrCast(key));
}

/// The message of the second pass when the protocol it reads is not the
/// one the first pass read; it ends the process (see `compose`).
fn protocolChanged(tc: Tc, st: St) noreturn {
    c.MVM_oops(tc, "P6opaque: the attribute protocol of %s changed while the type was composed", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `compose` over an allocator: `Compose(Source).compose` is the function
/// of the vtable's `compose` slot. The tables it allocates unzeroed
/// (`attribute_offsets`, `gc_obj_mark_offsets`, the three slot lists, a
/// class's names and slots, `unbox_slots`) are blocks of
/// `layout.Blocks(Source)`. The REPR data block and the tables the C
/// allocates zeroed (`flattened_stables`, `auto_viv_values`, the name map)
/// come from `layout.allocZeroed`, which is the VM's allocator whatever
/// `Source` is. All of them are freed through `Source`
/// (`Blocks.freeReprData`), which is why `Source` must hand out the VM's
/// allocator. Generates that one function per `Source`.
pub fn Compose(comptime Source: type) type {
    return struct {
        const Blocks = layout.Blocks(Source);

        /// `compose` (P6opaque.c 755-1160).
        pub fn compose(tc: Tc, st: St, info_hash: Obj) callconv(.c) void {
            const str_consts = &tc.*.instance.*.str_consts;
            const str_auto_viv_container = str_consts.auto_viv_container;
            const str_name = str_consts.name;
            const str_type = str_consts.type;
            const str_associative_delegate = str_consts.associative_delegate;
            const str_positional_delegate = str_consts.positional_delegate;
            const str_attribute = str_consts.attribute;
            const str_box_target = str_consts.box_target;

            // Check not already composed.
            if (st.*.REPR_data != null)
                c.MVM_exception_throw_adhoc(tc, "Type %s is already composed", c.MVM_6model_get_stable_debug_name(tc, st));

            // Find attribute information.
            const attribute_protocol: Obj = c.MVM_repr_at_key_o(tc, info_hash, str_attribute);
            if (c.MVM_is_null(tc, attribute_protocol) != 0)
                c.MVM_exception_throw_adhoc(tc, "P6opaque: missing attribute protocol in compose of %s", c.MVM_6model_get_stable_debug_name(tc, st));

            // The first pass checks, and allocates nothing: it makes every
            // call into the objects of the protocol that the second pass
            // makes, and every check. Not in the second pass's order: of a
            // class it reads the attributes and the parents before the key,
            // and it makes calls the second pass does not (the parents, the
            // delegates). So when a protocol has faults in two places, the
            // one that is reported is the first this pass meets. Anything
            // that throws, here or in what is called, throws before there
            // is REPR data that the throw would leave behind. On the way it
            // looks for multiple inheritance, counts the attributes and
            // finds the slots to box and to delegate to; -1 says that a
            // type has none. It also lays the object out, for its size.
            const mro_count: c.MVMint64 = @bitCast(layout.elemsOf(tc, attribute_protocol));
            if (mro_count > layout.max_classes)
                c.MVM_exception_throw_adhoc(tc, "While composing %s: Too many classes (%" ++ c.PRId64 ++ "); a type can have %d at most", c.MVM_6model_get_stable_debug_name(tc, st), mro_count, @as(c_int, layout.max_classes));
            var multiple_inheritance: c.MVMuint16 = 0;
            var cur_slot: c.MVMint64 = 0;
            var cursor: Cursor = .at_body_start;
            // The box target of each primitive, in the order of
            // `layout.box_slot_kinds`.
            var unbox_slots: [layout.box_slot_kinds.len]c.MVMint64 = @splat(-1);
            var pos_del_slot: c.MVMint64 = -1;
            var ass_del_slot: c.MVMint64 = -1;
            var mro_pos = mro_count;
            while (mro_pos != 0) {
                mro_pos -= 1;
                // Get info for the class at the current position.
                const class_info: Obj = c.MVM_repr_at_pos_o(tc, attribute_protocol, mro_pos);

                // Get its list of attributes and parents.
                const attr_list: Obj = c.MVM_repr_at_pos_o(tc, class_info, 1);
                const parent_list: Obj = c.MVM_repr_at_pos_o(tc, class_info, 2);

                // If there's more than one parent, set the multiple
                // inheritance flag (this means we have non-linear layout).
                const num_parents: c.MVMint64 = @bitCast(layout.elemsOf(tc, parent_list));
                if (num_parents > 1) multiple_inheritance = 1;

                const num_attrs: c.MVMint64 = @bitCast(layout.elemsOf(tc, attr_list));

                // The class key is stored by the second pass. It is read
                // here too, so that a throw from the read comes in this
                // pass, before anything is allocated.
                _ = c.MVM_repr_at_pos_o(tc, class_info, 0);

                // Go over the attributes.
                var attr_index: c.MVMint64 = 0;
                while (attr_index < num_attrs) : (attr_index += 1) {
                    const attr_info: Obj = c.MVM_repr_at_pos_o(tc, attr_list, attr_index);

                    // Extract name, type and if it's a box target.
                    const name_obj: Obj = c.MVM_repr_at_key_o(tc, attr_info, str_name);
                    const attribute_type: Obj = c.MVM_repr_at_key_o(tc, attr_info, str_type);
                    const is_box_target = existsKey(tc, attr_info, str_box_target) != 0;
                    var inlined = false;
                    var bits: u32 = layout.pointer_bits;
                    var alignment: u32 = layout.pointer_alignment;

                    // Ensure we have a name, and one that a string can be
                    // had of. A box that holds no string and a type object
                    // where a string should be are no name either: stored,
                    // they made every lookup of an attribute of the class
                    // throw, for the names beside them as well.
                    if (c.MVM_is_null(tc, name_obj) != 0)
                        c.MVM_exception_throw_adhoc(tc, "P6opaque: %s missing attribute name for attribute %" ++ c.PRId64, c.MVM_6model_get_stable_debug_name(tc, st), attr_index);
                    const name: [*c]c.MVMString = if (name_obj.*.st.*.REPR.*.ID == c.MVM_REPR_ID_MVMString)
                        @ptrCast(name_obj)
                    else
                        c.MVM_repr_get_str(tc, name_obj);
                    if (name == null or !layout.isConcrete(@ptrCast(name)))
                        c.MVM_exception_throw_adhoc(tc, "P6opaque: %s missing attribute name for attribute %" ++ c.PRId64, c.MVM_6model_get_stable_debug_name(tc, st), attr_index);

                    // Consider the type.
                    if (c.MVM_is_null(tc, attribute_type) == 0) {
                        const storage_spec = storageSpecOf(tc, attribute_type);
                        if (storage_spec.inlineable == c.MVM_STORAGE_SPEC_INLINED) {
                            bits = storage_spec.bits;
                            alignment = storage_spec.@"align";
                            inlined = true;

                            // Both passes align by it, as the readers do,
                            // which refuse 0 too.
                            if (alignment == 0)
                                c.MVM_exception_throw_adhoc(tc, "While composing %s: The type of attribute %" ++ c.PRId64 ++ " has a storage spec with an alignment of 0", c.MVM_6model_get_stable_debug_name(tc, st), cur_slot);

                            // A type has one target at most for each
                            // primitive it boxes. Unrolled over the four
                            // primitives (the C's switch): each iteration
                            // has the refusal with its primitive's name;
                            // a type that boxes none of them is no target
                            // of these.
                            if (is_box_target) {
                                inline for (layout.box_slot_kinds, 0..) |box_slot_kind, kind_index| {
                                    if (storage_spec.boxed_primitive == box_slot_kind.primitive) {
                                        if (unbox_slots[kind_index] >= 0)
                                            c.MVM_exception_throw_adhoc(tc, "While composing %s: Duplicate box_target for native " ++ box_slot_kind.native_name ++ ": attributes %" ++ c.PRId64 ++ " and %" ++ c.PRId64, c.MVM_6model_get_stable_debug_name(tc, st), unbox_slots[kind_index], cur_slot);
                                        unbox_slots[kind_index] = cur_slot;
                                    }
                                }
                            }
                        }
                    }

                    // The attribute's place in the object, as the second
                    // pass gives it.
                    _ = cursor.place(alignment, bits);

                    // An object attribute may have a value to auto-viv it with.
                    if (!inlined and c.MVM_repr_exists_key(tc, attr_info, str_auto_viv_container) != 0)
                        _ = c.MVM_repr_at_key_o(tc, attr_info, str_auto_viv_container);

                    // Is it a positional or associative delegate? A
                    // delegate is an object the attribute refers to. An
                    // attribute that is flattened has none, whether or not
                    // its type boxes a primitive.
                    if (c.MVM_repr_exists_key(tc, attr_info, str_positional_delegate) != 0) {
                        if (pos_del_slot != -1)
                            c.MVM_exception_throw_adhoc(tc, "While composing %s: Duplicate positional delegate attributes: %" ++ c.PRId64 ++ " and %" ++ c.PRId64, c.MVM_6model_get_stable_debug_name(tc, st), pos_del_slot, cur_slot);
                        if (inlined)
                            c.MVM_exception_throw_adhoc(tc, "While composing %s: Positional delegate attribute must be a reference type", c.MVM_6model_get_stable_debug_name(tc, st));
                        pos_del_slot = cur_slot;
                    }
                    if (c.MVM_repr_exists_key(tc, attr_info, str_associative_delegate) != 0) {
                        if (ass_del_slot != -1)
                            c.MVM_exception_throw_adhoc(tc, "While composing %s: Duplicate associative delegate attributes: %" ++ c.PRId64 ++ " and %" ++ c.PRId64, c.MVM_6model_get_stable_debug_name(tc, st), ass_del_slot, cur_slot);
                        if (inlined)
                            c.MVM_exception_throw_adhoc(tc, "While composing %s: Associative delegate attribute must be a reference type", c.MVM_6model_get_stable_debug_name(tc, st));
                        ass_del_slot = cur_slot;
                    }

                    // Increment slot count.
                    cur_slot += 1;
                }
            }
            const total_attrs = cur_slot;

            // A type beyond the limits is refused. Until this was checked,
            // a type of more than 65,528 bytes was composed with offsets
            // cut to 16 bits, and its objects were allocated with a size
            // cut to 16 bits.
            if (total_attrs > layout.max_attributes)
                c.MVM_exception_throw_adhoc(tc, "While composing %s: Too many attributes (%" ++ c.PRId64 ++ "); a type can have %d at most", c.MVM_6model_get_stable_debug_name(tc, st), total_attrs, @as(c_int, layout.max_attributes));
            const object_size = cursor.objectSize();
            if (object_size > layout.max_object_size)
                c.MVM_exception_throw_adhoc(tc, "While composing %s: Object too large (%" ++ c.PRIu64 ++ " bytes); an object can have %d at most", c.MVM_6model_get_stable_debug_name(tc, st), object_size, @as(c_int, layout.max_object_size));

            // Allocate the representation data and what the counts size.
            // The checks above bound every count below.
            const attribute_count: usize = @intCast(total_attrs);
            const class_count: usize = @intCast(mro_count);
            const repr_data: *ReprData = &layout.allocZeroed(ReprData, 1)[0];
            repr_data.num_attributes = @intCast(attribute_count);
            repr_data.mi = multiple_inheritance;
            if (attribute_count != 0) {
                repr_data.attribute_offsets = Blocks.alloc(c.MVMuint16, attribute_count);
                repr_data.flattened_stables = layout.allocZeroed([*c]c.MVMSTable, attribute_count);
                repr_data.auto_viv_values = layout.allocZeroed(Obj, attribute_count);
                repr_data.gc_obj_mark_offsets = Blocks.alloc(c.MVMuint16, attribute_count);
            }
            repr_data.name_to_index_mapping = layout.allocZeroed(NameMap, class_count + 1);
            repr_data.initialize_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);
            repr_data.gc_mark_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);
            repr_data.gc_cleanup_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);

            // Unrolled over the four box slots: each iteration stores
            // into its own field.
            inline for (layout.box_slot_kinds, 0..) |box_slot_kind, kind_index|
                @field(repr_data, box_slot_kind.field) = @intCast(unbox_slots[kind_index]);
            repr_data.pos_del_slot = @intCast(pos_del_slot);
            repr_data.ass_del_slot = @intCast(ass_del_slot);

            // Second pass populates the rest of the REPR data. It makes the
            // calls of the first pass again and nothing in it throws.
            //
            // From its first store to the installation at the end, the REPR
            // data holds references that the collector does not know of
            // (class keys, names, flattened STables, auto-viv values), as
            // the locals of this function do in both passes. All of them
            // are reachable from the protocol, which the caller holds, so
            // they stay alive; but a collection may move them, and would
            // update neither the block nor the locals. So nothing that is
            // called in here may allocate from the collector's heap or
            // block: the elems, at_pos, at_key and exists_key of the
            // protocol's lists and hashes, the get_str of a name, the
            // get_storage_spec of an attribute's type. That holds for
            // VMArray lists, MVMHash hashes and names that are strings or
            // P6str boxes, which is what the meta-objects of nqp and Rakudo
            // pass. It does not hold for a protocol made of objects whose
            // REPR allocates in these functions (a CArray of structures, a
            // context).
            //
            // The tables have room for what the first pass counted, and the
            // limits were checked on what it laid out. A protocol that
            // another thread changes between the passes can show this pass
            // more attributes, fewer, or others. More would be written
            // behind the tables, so that is looked for before every
            // attribute; fewer would leave entries of the tables unset
            // under a count that names them, and another size is one the
            // limits were not checked on, so the count and the size are
            // compared at the end. Each of the three ends the process: an
            // exception would say that the type can be composed again, and
            // a protocol that changes while it is read can also differ
            // where nothing here sees it (the type of an attribute of the
            // same size, a box target).
            mro_pos = mro_count;
            cur_slot = 0;
            cursor = .at_body_start;
            var class_index: usize = 0;
            var num_object_attributes: usize = 0;
            var cur_initialize_slot: usize = 0;
            var cur_gc_mark_slot: usize = 0;
            var cur_gc_cleanup_slot: usize = 0;
            while (mro_pos != 0) {
                mro_pos -= 1;
                // Get info for the class at the current position.
                const class_info: Obj = c.MVM_repr_at_pos_o(tc, attribute_protocol, mro_pos);
                const class_key: Obj = c.MVM_repr_at_pos_o(tc, class_info, 0);
                const attr_list: Obj = c.MVM_repr_at_pos_o(tc, class_info, 1);

                // Set up name map entry.
                const name_map: *NameMap = @ptrCast(&repr_data.name_to_index_mapping[class_index]);
                const num_attrs: c.MVMint64 = @bitCast(layout.elemsOf(tc, attr_list));
                moar.assignRef(tc, &st.*.header, &name_map.class_key, class_key);
                name_map.num_attrs = @truncate(@as(c.MVMuint64, @bitCast(num_attrs)));
                if (num_attrs != 0) {
                    name_map.names = Blocks.alloc([*c]c.MVMString, @intCast(num_attrs));
                    name_map.slots = Blocks.alloc(c.MVMuint16, @intCast(num_attrs));
                }

                // Go over the attributes.
                var attr_index: usize = 0;
                while (attr_index < num_attrs) : (attr_index += 1) {
                    const attr_info: Obj = c.MVM_repr_at_pos_o(tc, attr_list, @intCast(attr_index));

                    // Extract name, type and if it's a box target.
                    const name_obj: Obj = c.MVM_repr_at_key_o(tc, attr_info, str_name);
                    const attribute_type: Obj = c.MVM_repr_at_key_o(tc, attr_info, str_type);
                    const is_box_target = existsKey(tc, attr_info, str_box_target) != 0;
                    var inlined = false;

                    if (cur_slot >= total_attrs) protocolChanged(tc, st);
                    const slot: usize = @intCast(cur_slot);

                    const name: [*c]c.MVMString = if (name_obj.*.st.*.REPR.*.ID == c.MVM_REPR_ID_MVMString)
                        @ptrCast(name_obj)
                    else
                        c.MVM_repr_get_str(tc, name_obj);
                    moar.assignRef(tc, &st.*.header, &name_map.names[attr_index], name);
                    name_map.slots[attr_index] = @intCast(slot);

                    // Consider the type.
                    var bits: u32 = layout.pointer_bits;
                    var alignment: u32 = layout.pointer_alignment;
                    if (c.MVM_is_null(tc, attribute_type) == 0) {
                        // Get the storage spec of the type and see what it wants.
                        const storage_spec = storageSpecOf(tc, attribute_type);
                        if (storage_spec.inlineable == c.MVM_STORAGE_SPEC_INLINED) {
                            // Yes, it's something we'll flatten. The first
                            // pass refused an alignment of 0.
                            const flattened_st: St = attribute_type.*.st;
                            const flattened_repr = flattened_st.*.REPR;
                            bits = storage_spec.bits;
                            alignment = storage_spec.@"align";
                            moar.assignRef(tc, &st.*.header, &repr_data.flattened_stables[slot], flattened_st);
                            // The slot is laid out from what the type is
                            // now, so the type is marked used
                            // (`type_has_been_used` of its STable). The
                            // mark is read by `compose` of P6int and of
                            // P6num, which from then on refuse to give the
                            // type another width or signedness, and by the
                            // specialiser, which takes a used type's
                            // storage spec as final (`shared.noteTypeUsed`
                            // lists who else sets it).
                            shared.noteTypeUsed(flattened_st);
                            inlined = true;

                            // Does it need special initialization?
                            if (flattened_repr.*.initialize != null) {
                                repr_data.initialize_slots[cur_initialize_slot] = @intCast(slot);
                                cur_initialize_slot += 1;
                            }

                            // Does it have special GC needs?
                            if (flattened_repr.*.gc_mark != null) {
                                repr_data.gc_mark_slots[cur_gc_mark_slot] = @intCast(slot);
                                cur_gc_mark_slot += 1;
                            }
                            if (flattened_repr.*.gc_cleanup != null) {
                                repr_data.gc_cleanup_slots[cur_gc_cleanup_slot] = @intCast(slot);
                                cur_gc_cleanup_slot += 1;
                            }

                            // A target for box/unbox operations is also
                            // listed in the by-repr unbox list.
                            if (is_box_target) {
                                if (repr_data.unbox_slots == null) repr_data.unbox_slots = Blocks.unboxSlots();
                                repr_data.unbox_slots[flattened_repr.*.ID] = @intCast(slot);
                            }
                        }
                    }

                    // Attribute will live at the current position in the
                    // object: aligned as its type asks, and the cursor
                    // behind it. The offset fits 16 bits while the protocol
                    // is the one whose size the first pass checked; it is
                    // cut to them, as the C's store is, when it is not, and
                    // the comparison at the end ends the process.
                    const offset: c.MVMuint16 = @truncate(cursor.place(alignment, bits));
                    repr_data.attribute_offsets[slot] = offset;

                    // Handle object attributes, which need marking and may
                    // have auto-viv needs.
                    if (!inlined) {
                        repr_data.gc_obj_mark_offsets[num_object_attributes] = offset;
                        if (c.MVM_repr_exists_key(tc, attr_info, str_auto_viv_container) != 0)
                            moar.assignRef(tc, &st.*.header, &repr_data.auto_viv_values[slot], c.MVM_repr_at_key_o(tc, attr_info, str_auto_viv_container));
                        num_object_attributes += 1;
                    }

                    // Increment slot count.
                    cur_slot += 1;
                }

                // Increment name map type index.
                class_index += 1;
            }

            const final_size = cursor.objectSize();
            if (cur_slot != total_attrs or final_size != object_size) protocolChanged(tc, st);

            // Add allocated amount for body to have total object size.
            st.*.size = @intCast(final_size);
            std.debug.assert(st.*.size % layout.pointer_alignment == 0);

            // Add sentinels/counts.
            repr_data.gc_obj_mark_offsets_count = @intCast(num_object_attributes);
            repr_data.initialize_slots[cur_initialize_slot] = -1;
            repr_data.gc_mark_slots[cur_gc_mark_slot] = -1;
            repr_data.gc_cleanup_slots[cur_gc_cleanup_slot] = -1;

            // Add storage spec.
            box.makeStorageSpec(repr_data, &repr_data.storage_spec);

            // Install representation data.
            st.*.REPR_data = repr_data;
        }
    };
}
