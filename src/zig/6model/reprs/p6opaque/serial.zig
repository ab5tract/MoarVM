//! P6opaque's serialization (P6opaque.c 1162-1642 and 1688-1733): the size
//! of a stubbed STable (`deserialize_stable_size`), the row of a type's
//! REPR data (`serialize_repr_data`, `deserialize_repr_data`) and the row of
//! an object (`serialize`, `deserialize`).
//!
//! A row of REPR data, number by number: the count of attributes; per
//! attribute a flag and, when it is set, the flattened STable; the
//! multiple-inheritance flag; a flag and, when it is set, one
//! auto-vivification value per attribute; the int, uint, num and str box
//! slots; a flag and, when it is set, one pair (REPR id, slot) per
//! attribute, the box targets by REPR first and pairs (0,0) as filling; the
//! count of classes; per class its key, its count of names and per name the
//! string and the slot; the positional and the associative delegate slot.
//! The offsets, the collector's lists and the storage spec are not written:
//! the reader derives them, as compose does. The uint box slot is in every
//! row: serialization.c reads no format older than 24, the one that added
//! it (MIN_VERSION).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");
const box = @import("box.zig");
const body_file = @import("body.zig");
const shared = @import("../p6/shared.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;
const NameMap = layout.NameMap;
const Cursor = layout.Cursor;
const Reader = shared.Reader;
const Writer = shared.Writer;

/// The storage spec of a flattened type: `st->REPR->get_storage_spec(tc, st)`.
inline fn storageSpecOf(tc: Tc, flattened_st: St) *const c.MVMStorageSpec {
    return flattened_st.*.REPR.*.get_storage_spec.?(tc, flattened_st);
}

// ---- the size of a stub ------------------------------------------------------------

/// `deserialize_stable_size` (P6opaque.c 1162-1201): the size of an object
/// of the type, from the start of the type's row: the number of attributes
/// and what is flattened in. A flattened type whose spec is not inlineable
/// takes a pointer here (the REPR-data reader refuses the row later).
pub fn deserializeStableSize(tc: Tc, st: St, reader: Reader) callconv(.c) void {
    const num_attributes = c.MVM_serialization_read_int(tc, reader);
    var cursor: Cursor = .at_instance_start;
    if (num_attributes < 0 or num_attributes > layout.max_attributes)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's number of attributes out of range (%" ++ c.PRId64 ++ ").", num_attributes);
    var attribute_index: c.MVMint64 = 0;
    while (attribute_index < num_attributes) : (attribute_index += 1) {
        if (c.MVM_serialization_read_int(tc, reader) != 0) {
            const flattened_st: St = c.MVM_serialization_read_stable_ref(tc, reader);
            const storage_spec = storageSpecOf(tc, flattened_st);
            if (storage_spec.inlineable != 0) {
                if (storage_spec.@"align" == 0)
                    c.MVM_exception_throw_adhoc(tc, "Serialization error: Storage Spec of P6opaque must not have align set to 0.");
                // A width below a byte takes one byte, here as in compose
                // and in the REPR-data reader.
                _ = cursor.place(storage_spec.@"align", storage_spec.bits);
                continue;
            }
        }
        _ = cursor.place(layout.pointer_alignment, layout.pointer_bits);
    }

    cursor.alignTo(layout.pointer_alignment);
    if (cursor.next > layout.max_object_size)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's object size out of range (%" ++ c.PRIu64 ++ " bytes).", cursor.next);
    st.*.size = @intCast(cursor.next);
    std.debug.assert(st.*.size % layout.pointer_alignment == 0);
}

// ---- the writer of the REPR data ---------------------------------------------------

/// `serialize_repr_data` (P6opaque.c 1203-1275).
pub fn serializeReprData(tc: Tc, st: St, writer: Writer) callconv(.c) void {
    const repr_data = layout.reprDataOf(st) orelse {
        // The serializer allocates in the old generation while it writes
        // (`MVM_gc_allocate_gen2_default_set`). A throw from here must
        // lower that first, as the C does: the code that catches it would
        // otherwise go on allocating there.
        c.MVM_gc_allocate_gen2_default_clear(tc);
        c.MVM_exception_throw_adhoc(tc, "Representation for %s must be composed before it can be serialized", c.MVM_6model_get_stable_debug_name(tc, st));
    };
    const attribute_count: usize = repr_data.num_attributes;

    c.MVM_serialization_write_int(tc, writer, repr_data.num_attributes);

    for (0..attribute_count) |slot| {
        c.MVM_serialization_write_int(tc, writer, @intFromBool(repr_data.flattened_stables[slot] != null));
        if (repr_data.flattened_stables[slot] != null)
            c.MVM_serialization_write_stable_ref(tc, writer, repr_data.flattened_stables[slot]);
    }

    c.MVM_serialization_write_int(tc, writer, repr_data.mi);

    if (repr_data.auto_viv_values != null) {
        c.MVM_serialization_write_int(tc, writer, 1);
        for (0..attribute_count) |slot| c.MVM_serialization_write_ref(tc, writer, repr_data.auto_viv_values[slot]);
    } else {
        c.MVM_serialization_write_int(tc, writer, 0);
    }

    c.MVM_serialization_write_int(tc, writer, repr_data.unbox_int_slot);
    c.MVM_serialization_write_int(tc, writer, repr_data.unbox_uint_slot);
    c.MVM_serialization_write_int(tc, writer, repr_data.unbox_num_slot);
    c.MVM_serialization_write_int(tc, writer, repr_data.unbox_str_slot);

    if (repr_data.unbox_slots != null) {
        var num_written: usize = 0;
        c.MVM_serialization_write_int(tc, writer, 1);
        for (0..c.MVM_REPR_MAX_COUNT) |repr_id| {
            if (repr_data.unbox_slots[repr_id] != layout.no_unbox_slot) {
                c.MVM_serialization_write_int(tc, writer, @intCast(repr_id));
                c.MVM_serialization_write_int(tc, writer, repr_data.unbox_slots[repr_id]);
                num_written += 1;
            }
        }
        // The list is filled up to one pair for each attribute.
        while (num_written < attribute_count) : (num_written += 1) {
            c.MVM_serialization_write_int(tc, writer, 0);
            c.MVM_serialization_write_int(tc, writer, 0);
        }
    } else {
        c.MVM_serialization_write_int(tc, writer, 0);
    }

    // The classes are counted in 16 bits, as the C counts them; compose and
    // the reader refuse a type with more.
    var num_classes: c.MVMuint16 = 0;
    while (repr_data.name_to_index_mapping[num_classes].class_key != null) num_classes +%= 1;
    c.MVM_serialization_write_int(tc, writer, num_classes);
    for (0..num_classes) |class_index| {
        const entry: *const NameMap = @ptrCast(&repr_data.name_to_index_mapping[class_index]);
        c.MVM_serialization_write_ref(tc, writer, entry.class_key);
        c.MVM_serialization_write_int(tc, writer, entry.num_attrs);
        for (0..entry.num_attrs) |name_index| {
            c.MVM_serialization_write_str(tc, writer, entry.names[name_index]);
            c.MVM_serialization_write_int(tc, writer, entry.slots[name_index]);
        }
    }

    c.MVM_serialization_write_int(tc, writer, repr_data.pos_del_slot);
    c.MVM_serialization_write_int(tc, writer, repr_data.ass_del_slot);
}

// ---- the reader of the REPR data ---------------------------------------------------

/// `read_slot_number` (P6opaque.c 1277-1288): reads a slot number of a row
/// and refuses one that is not a slot of the type: `lowest` is -1 where the
/// row may say "none" and 0 where it may not. For the reader's first pass,
/// which has nothing allocated.
fn readSlotNumber(tc: Tc, reader: Reader, slot_kind: [*:0]const u8, lowest: c.MVMint64, num_attributes: c.MVMint64) c.MVMint64 {
    const slot = c.MVM_serialization_read_int(tc, reader);
    if (slot < lowest or slot >= num_attributes)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's %s slot out of range (slot %" ++ c.PRId64 ++ ", %" ++ c.PRId64 ++ " attributes).", slot_kind, slot, num_attributes);
    return slot;
}

/// The first pass of the REPR-data reader (`deserialize_repr_data`,
/// P6opaque.c 1314-1417): reads the
/// row to its end with nothing allocated, and gives the size of an object
/// of the row's layout. It makes every call that can throw (the reads,
/// which may run past the row's end or meet a reference that cannot be
/// resolved, and the `get_storage_spec` of the flattened types) and every
/// check that needs no table. Every number is compared as the 64-bit value
/// that was read, before the second pass stores it into a narrower field.
fn checkRow(tc: Tc, st: St, reader: Reader) u32 {
    const row_num_attributes = c.MVM_serialization_read_int(tc, reader);
    if (row_num_attributes < 0 or row_num_attributes > layout.max_attributes)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's number of attributes out of range (%" ++ c.PRId64 ++ ").", row_num_attributes);
    var cursor: Cursor = .at_body_start;
    var row_index: c.MVMint64 = 0;
    while (row_index < row_num_attributes) : (row_index += 1) {
        if (c.MVM_serialization_read_int(tc, reader) != 0) {
            const flattened_st: St = c.MVM_serialization_read_stable_ref(tc, reader);
            const storage_spec = storageSpecOf(tc, flattened_st);
            // compose flattens only a type that is inlined. The layout
            // below would give one that is not its bits (0 for a P6opaque),
            // where deserialize_stable_size gives it a pointer, and an
            // STable without a size (a repossession's read-aside STable)
            // would take that layout.
            if (storage_spec.inlineable != c.MVM_STORAGE_SPEC_INLINED)
                c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's attribute %" ++ c.PRId64 ++ " is flattened as a type that is not inlineable (%s).", row_index, flattened_st.*.REPR.*.name);
            if (storage_spec.@"align" == 0)
                c.MVM_exception_throw_adhoc(tc, "Serialization error: Storage Spec of P6opaque must not have align set to 0.");
            _ = cursor.place(storage_spec.@"align", storage_spec.bits);
        } else {
            _ = cursor.place(layout.pointer_alignment, layout.pointer_bits);
        }
    }
    const object_size = cursor.objectSize();
    if (object_size > layout.max_object_size)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's object size out of range (%" ++ c.PRIu64 ++ " bytes).", object_size);
    // The STable has the size deserialize_stable_size computed from this
    // row, and the two functions must agree: a layout that needs more is
    // written past the end of every object, one that needs less says that
    // one of the two read the row wrongly. An STable without a size takes
    // the row's: that is the second STable the row of a repossessed STable
    // is read into, whose layout serialization.c compares with the one the
    // type has.
    if (st.*.size != 0 and object_size != st.*.size)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's layout needs an object of %" ++ c.PRIu64 ++ " bytes and the type's size is %u.", object_size, @as(c_uint, st.*.size));

    _ = c.MVM_serialization_read_int(tc, reader); // mi

    if (c.MVM_serialization_read_int(tc, reader) != 0) {
        row_index = 0;
        while (row_index < row_num_attributes) : (row_index += 1) _ = c.MVM_serialization_read_ref(tc, reader);
    }

    _ = readSlotNumber(tc, reader, "int box", -1, row_num_attributes);
    _ = readSlotNumber(tc, reader, "uint box", -1, row_num_attributes);
    _ = readSlotNumber(tc, reader, "num box", -1, row_num_attributes);
    _ = readSlotNumber(tc, reader, "str box", -1, row_num_attributes);

    if (c.MVM_serialization_read_int(tc, reader) != 0) {
        row_index = 0;
        while (row_index < row_num_attributes) : (row_index += 1) {
            const repr_id = c.MVM_serialization_read_int(tc, reader);
            const slot = readSlotNumber(tc, reader, "unbox", 0, row_num_attributes);
            if (repr_id >= c.MVM_REPR_MAX_COUNT)
                c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's unbox slot repr id out of range (repr id %" ++ c.PRId64 ++ " >= %d).", repr_id, @as(c_int, c.MVM_REPR_MAX_COUNT));
            // No attribute has a negative REPR id.
            if (repr_id < 0)
                c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's unbox slot %" ++ c.PRId64 ++ " holds no attribute of REPR id %" ++ c.PRId64 ++ ".", slot, repr_id);
        }
    }

    const row_num_classes = c.MVM_serialization_read_int(tc, reader);
    if (row_num_classes < 0 or row_num_classes > layout.max_classes)
        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's number of classes out of range (%" ++ c.PRId64 ++ ").", row_num_classes);
    row_index = 0;
    while (row_index < row_num_classes) : (row_index += 1) {
        // The name map ends at the first class without a key, for every
        // function that walks it: a null key in the row would hide the
        // classes after it, and leave their names unmarked and their
        // blocks unfreed.
        if (c.MVM_serialization_read_ref(tc, reader) == null)
            c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's class %" ++ c.PRId64 ++ " of the name map has no class key.", row_index);
        // A class has no more attributes than the type.
        const class_num_attributes = c.MVM_serialization_read_int(tc, reader);
        if (class_num_attributes < 0 or class_num_attributes > row_num_attributes)
            c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's number of attributes of a class out of range (%" ++ c.PRId64 ++ ").", class_num_attributes);
        var name_index: c.MVMint64 = 0;
        while (name_index < class_num_attributes) : (name_index += 1) {
            // A lookup compares every name it passes with the one it looks
            // for, and a null name throws there, the specialiser's lookup
            // on its own thread too.
            if (c.MVM_serialization_read_str(tc, reader) == null)
                c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's name %" ++ c.PRId64 ++ " of class %" ++ c.PRId64 ++ " of the name map is null.", name_index, row_index);
            _ = readSlotNumber(tc, reader, "attribute name", 0, row_num_attributes);
        }
    }

    _ = readSlotNumber(tc, reader, "positional delegate", -1, row_num_attributes);
    _ = readSlotNumber(tc, reader, "associative delegate", -1, row_num_attributes);
    return @intCast(object_size);
}

/// The two delegate slots, each with its name in a refusal. The reader's
/// loop over it is unrolled (`inline for`), so that each iteration reads
/// its own field of the REPR data.
const delegate_slot_kinds = [_]struct { field: []const u8, name: [*:0]const u8 }{
    .{ .field = "pos_del_slot", .name = "positional delegate" },
    .{ .field = "ass_del_slot", .name = "associative delegate" },
};

/// The REPR-data reader over an allocator: `ReprDataReader(Source)
/// .deserializeReprData` is the function of the vtable's
/// `deserialize_repr_data` slot. Its tables are blocks of
/// `layout.Blocks(Source)`. The REPR data block itself comes from
/// `layout.allocZeroed`, which is the VM's allocator whatever `Source` is.
/// The block and the tables are freed through `Source`
/// (`Blocks.freeReprData`, here on a refusal and later by
/// `gc_free_repr_data`), which is why `Source` must hand out the VM's
/// allocator. Generates that one function per `Source`.
pub fn ReprDataReader(comptime Source: type) type {
    return struct {
        const Blocks = layout.Blocks(Source);

        /// `deserialize_repr_data` (P6opaque.c 1290-1642).
        ///
        /// The row is read twice. The first pass (`checkRow`) allocates
        /// nothing. The second pass allocates the REPR data and reads the
        /// row into it. It makes the reads of the first pass again on the
        /// same bytes, so what the first resolved it finds resolved, and
        /// nothing that is called throws while the block belongs to nothing
        /// that would free it. The checks that need the tables (is the
        /// attribute in this slot flattened, and with which REPR) come
        /// after the last read, on the complete block, and free it before
        /// they throw. Then the flattened types are marked as used, and the
        /// REPR data is installed.
        pub fn deserializeReprData(tc: Tc, st: St, reader: Reader) callconv(.c) void {
            const row_start: c.MVMint32 = reader.*.cur_read_offset.*;
            const row_object_size = checkRow(tc, st, reader);

            // Second pass, from the row's start.
            reader.*.cur_read_offset.* = row_start;

            const repr_data: *ReprData = &layout.allocZeroed(ReprData, 1)[0];

            repr_data.num_attributes = @truncate(@as(c.MVMuint64, @bitCast(c.MVM_serialization_read_int(tc, reader))));
            const attribute_count: usize = repr_data.num_attributes;

            repr_data.flattened_stables = Blocks.alloc([*c]c.MVMSTable, @max(attribute_count, 1));
            for (0..attribute_count) |slot| {
                if (c.MVM_serialization_read_int(tc, reader) != 0) {
                    moar.assignRef(tc, &st.*.header, &repr_data.flattened_stables[slot], c.MVM_serialization_read_stable_ref(tc, reader));
                } else {
                    repr_data.flattened_stables[slot] = null;
                }
            }

            repr_data.mi = @intFromBool(c.MVM_serialization_read_int(tc, reader) != 0);

            var num_rooted_objects: c.MVMuint32 = 0;
            if (c.MVM_serialization_read_int(tc, reader) != 0) {
                repr_data.auto_viv_values = Blocks.alloc(Obj, @max(attribute_count, 1));
                for (0..attribute_count) |slot| {
                    moar.assignRef(tc, &st.*.header, &repr_data.auto_viv_values[slot], c.MVM_serialization_read_ref(tc, reader));
                    // A value that was written inline (the empty list or
                    // hash of an nqp @ or % attribute) is an object this
                    // read made. Until the REPR data is installed only this
                    // block refers to it, and the collector does not know
                    // the block. A later read of the row may block, on the
                    // mutex of a context that another thread is reading,
                    // and a collection that runs meanwhile must find the
                    // value.
                    if (repr_data.auto_viv_values[slot] != null) {
                        c.MVM_gc_root_temp_push(tc, @ptrCast(&repr_data.auto_viv_values[slot]));
                        num_rooted_objects += 1;
                    }
                }
            } else {
                repr_data.auto_viv_values = null;
            }

            // The first pass held each of these to the slots of the type,
            // which fit 16 bits.
            repr_data.unbox_int_slot = @truncate(c.MVM_serialization_read_int(tc, reader));
            repr_data.unbox_uint_slot = @truncate(c.MVM_serialization_read_int(tc, reader));
            repr_data.unbox_num_slot = @truncate(c.MVM_serialization_read_int(tc, reader));
            repr_data.unbox_str_slot = @truncate(c.MVM_serialization_read_int(tc, reader));

            // The list of box targets by REPR. compose enters a pair (REPR
            // id, slot) for a box target, which is a flattened attribute,
            // under the id of the REPR of the attribute's type. The writer
            // fills the list up to one pair for each attribute with pairs
            // (0,0). So a pair is taken when the attribute in its slot is
            // flattened with the REPR of its id; a pair (0,0) that is not
            // taken is the filling, and is skipped (it was stored, as "REPR
            // 0 unboxes from slot 0"); any other pair is refused, after the
            // last read. What is left is what compose made.
            var refused_unbox_repr_id: c.MVMint64 = -1;
            var refused_unbox_slot: c.MVMint64 = -1;
            if (c.MVM_serialization_read_int(tc, reader) != 0) {
                for (0..attribute_count) |_| {
                    const repr_id = c.MVM_serialization_read_int(tc, reader);
                    const slot = c.MVM_serialization_read_int(tc, reader);
                    // The first pass held the slot to the slots of the type
                    // and the id to the ids of REPRs.
                    const flattened_st: St = repr_data.flattened_stables[@intCast(slot)];
                    if (flattened_st != null and flattened_st.*.REPR.*.ID == repr_id) {
                        if (repr_data.unbox_slots == null) repr_data.unbox_slots = Blocks.unboxSlots();
                        repr_data.unbox_slots[@intCast(repr_id)] = @intCast(slot);
                    } else if ((repr_id != 0 or slot != 0) and refused_unbox_slot < 0) {
                        refused_unbox_repr_id = repr_id;
                        refused_unbox_slot = slot;
                    }
                }
            }

            const num_classes: usize = @as(c.MVMuint16, @truncate(@as(c.MVMuint64, @bitCast(c.MVM_serialization_read_int(tc, reader)))));
            repr_data.name_to_index_mapping = Blocks.alloc(NameMap, num_classes + 1);
            for (0..num_classes) |class_index| {
                const entry: *NameMap = @ptrCast(&repr_data.name_to_index_mapping[class_index]);
                moar.assignRef(tc, &st.*.header, &entry.class_key, c.MVM_serialization_read_ref(tc, reader));
                // A class key can be an object that was written inline too
                // (a list of the VM's that a protocol made by hand uses as
                // a key), and is rooted as the auto-viv values are.
                if (entry.class_key != null) {
                    c.MVM_gc_root_temp_push(tc, @ptrCast(&entry.class_key));
                    num_rooted_objects += 1;
                }

                const num_attrs: c.MVMuint32 = @truncate(@as(c.MVMuint64, @bitCast(c.MVM_serialization_read_int(tc, reader))));
                entry.names = Blocks.alloc([*c]c.MVMString, @max(num_attrs, 1));
                entry.slots = Blocks.alloc(c.MVMuint16, @max(num_attrs, 1));
                for (0..num_attrs) |name_index| {
                    moar.assignRef(tc, &st.*.header, &entry.names[name_index], c.MVM_serialization_read_str(tc, reader));
                    entry.slots[name_index] = @truncate(@as(c.MVMuint64, @bitCast(c.MVM_serialization_read_int(tc, reader))));
                }
                entry.num_attrs = num_attrs;
            }

            // The end mark: its class key, and nothing else of it.
            repr_data.name_to_index_mapping[num_classes].class_key = null;

            repr_data.pos_del_slot = @truncate(c.MVM_serialization_read_int(tc, reader));
            repr_data.ass_del_slot = @truncate(c.MVM_serialization_read_int(tc, reader));

            // That was the last read.
            c.MVM_gc_root_temp_pop_n(tc, num_rooted_objects);

            // The checks that need the tables. A box slot is the slot of a
            // flattened attribute, and a delegate slot the slot of one that
            // is not: the functions that use them read the attribute as the
            // one or the other without asking. A box slot holds what
            // compose makes the box target of that kind: an attribute whose
            // type's storage spec boxes the primitive of the kind (a
            // P6bigint boxes BP_INT), which the box functions and the
            // specialiser's box arms read as that primitive.
            if (refused_unbox_slot >= 0) {
                Blocks.freeReprData(repr_data);
                c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's unbox slot %" ++ c.PRId64 ++ " holds no attribute of REPR id %" ++ c.PRId64 ++ ".", refused_unbox_slot, refused_unbox_repr_id);
            }
            // Unrolled over the four kinds (`layout.box_slot_kinds`): each
            // iteration reads its own field of the REPR data and names its
            // kind in a refusal ("int box", ...).
            inline for (layout.box_slot_kinds) |box_slot_kind| {
                const box_slot_name: [*:0]const u8 = box_slot_kind.native_name ++ " box";
                const box_slot: c.MVMint16 = @field(repr_data, box_slot_kind.field);
                if (box_slot >= 0) {
                    const box_st: St = repr_data.flattened_stables[@intCast(box_slot)];
                    if (box_st == null) {
                        Blocks.freeReprData(repr_data);
                        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's %s slot %d is not a flattened attribute.", box_slot_name, @as(c_int, box_slot));
                    }
                    // The first pass asked the same storage spec, which did
                    // not throw.
                    if (storageSpecOf(tc, box_st).boxed_primitive != box_slot_kind.primitive) {
                        const box_repr_name = box_st.*.REPR.*.name;
                        Blocks.freeReprData(repr_data);
                        c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's %s slot %d is an attribute of REPR %s, which compose would not make the %s target.", box_slot_name, @as(c_int, box_slot), box_repr_name, box_slot_name);
                    }
                }
            }
            // Unrolled over the two delegates, as above.
            inline for (delegate_slot_kinds) |delegate_slot_kind| {
                const delegate_slot: c.MVMint16 = @field(repr_data, delegate_slot_kind.field);
                if (delegate_slot >= 0 and repr_data.flattened_stables[@intCast(delegate_slot)] != null) {
                    Blocks.freeReprData(repr_data);
                    c.MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's %s slot %d is a flattened attribute.", delegate_slot_kind.name, @as(c_int, delegate_slot));
                }
            }

            // Re-calculate the remaining info, which is platform specific
            // or derived information.
            repr_data.attribute_offsets = Blocks.alloc(c.MVMuint16, @max(attribute_count, 1));
            repr_data.gc_obj_mark_offsets = Blocks.alloc(c.MVMuint16, @max(attribute_count, 1));
            repr_data.initialize_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);
            repr_data.gc_mark_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);
            repr_data.gc_cleanup_slots = Blocks.alloc(c.MVMint16, attribute_count + 1);
            repr_data.gc_obj_mark_offsets_count = 0;
            var cursor: Cursor = .at_body_start;
            var cur_initialize_slot: usize = 0;
            var cur_gc_mark_slot: usize = 0;
            var cur_gc_cleanup_slot: usize = 0;
            for (0..attribute_count) |slot| {
                const cur_st: St = repr_data.flattened_stables[slot];
                if (cur_st == null) {
                    // Reference type. Needs marking.
                    const offset: c.MVMuint16 = @truncate(cursor.place(layout.pointer_alignment, layout.pointer_bits));
                    repr_data.attribute_offsets[slot] = offset;
                    repr_data.gc_obj_mark_offsets[repr_data.gc_obj_mark_offsets_count] = offset;
                    repr_data.gc_obj_mark_offsets_count += 1;
                } else {
                    const storage_spec = storageSpecOf(tc, cur_st);
                    // Set up flags for initialization and GC.
                    if (cur_st.*.REPR.*.initialize != null) {
                        repr_data.initialize_slots[cur_initialize_slot] = @intCast(slot);
                        cur_initialize_slot += 1;
                    }
                    if (cur_st.*.REPR.*.gc_mark != null) {
                        repr_data.gc_mark_slots[cur_gc_mark_slot] = @intCast(slot);
                        cur_gc_mark_slot += 1;
                    }
                    if (cur_st.*.REPR.*.gc_cleanup != null) {
                        repr_data.gc_cleanup_slots[cur_gc_cleanup_slot] = @intCast(slot);
                        cur_gc_cleanup_slot += 1;
                    }
                    // The first pass refused an alignment of 0. The offset
                    // is behind what the first pass laid out and bounded.
                    repr_data.attribute_offsets[slot] = @truncate(cursor.place(storage_spec.@"align", storage_spec.bits));
                }
            }
            repr_data.initialize_slots[cur_initialize_slot] = -1;
            repr_data.gc_mark_slots[cur_gc_mark_slot] = -1;
            repr_data.gc_cleanup_slots[cur_gc_cleanup_slot] = -1;

            box.makeStorageSpec(repr_data, &repr_data.storage_spec);

            // A slot of a flattened type was laid out from what that type
            // was, so each flattened type is marked used, as compose marks
            // it (`type_has_been_used`: `compose` of P6int and of P6num then
            // refuses the type another width or signedness). The marks come
            // after the last refusal, as in the struct readers, so that a
            // refused row leaves no type marked.
            for (0..attribute_count) |slot| {
                if (repr_data.flattened_stables[slot] != null) shared.noteTypeUsed(repr_data.flattened_stables[slot]);
            }

            if (st.*.size == 0) st.*.size = row_object_size;
            st.*.REPR_data = repr_data;
        }
    };
}

// ---- the row of an object ----------------------------------------------------------

/// `deserialize` (P6opaque.c 1688-1705): the attributes of an object, each
/// read by its flattened type's REPR or as a reference. An object that was
/// stubbed with another size than its type has now gets a replaced body of
/// the type's size first. The C reads the REPR data without a test.
pub fn deserialize(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque, reader: Reader) callconv(.c) void {
    const repr_data = layout.requireReprData(st, "deserialize");
    const instance: *layout.Instance = @ptrCast(@alignCast(root));
    if (root.*.header.size != st.*.size and instance.body.replaced == null)
        body_file.allocateReplacedBody(tc, root, st);
    const data = layout.realData(data_arg);
    for (0..repr_data.num_attributes) |slot| {
        const attribute_offset = repr_data.attribute_offsets[slot];
        const attribute_st: St = repr_data.flattened_stables[slot];
        if (attribute_st != null) {
            const deserialize_attribute = attribute_st.*.REPR.*.deserialize orelse moar.nullDeref(0);
            deserialize_attribute(tc, attribute_st, root, data + attribute_offset, reader);
        } else {
            layout.setObjectAt(tc, root, data, attribute_offset, c.MVM_serialization_read_ref(tc, reader));
        }
    }
}

/// `serialize` (P6opaque.c 1707-1733): the attributes of an object, each
/// written by its flattened type's REPR or as a reference. The two throws
/// leave the serializer's allocation in the old generation raised, as the
/// C's do: OB209 of traces llm/bench/cfix-open-bugs.md, open (no route
/// reaches either throw).
pub fn serialize(tc: Tc, st: St, data_arg: ?*anyopaque, writer: Writer) callconv(.c) void {
    const repr_data = layout.reprDataOf(st) orelse
        c.MVM_exception_throw_adhoc(tc, "Representation of %s must be composed before it can be serialized", c.MVM_6model_get_stable_debug_name(tc, st));
    const data = layout.realData(data_arg);
    for (0..repr_data.num_attributes) |slot| {
        const attribute_offset = repr_data.attribute_offsets[slot];
        const attribute_st: St = repr_data.flattened_stables[slot];
        if (attribute_st != null) {
            const serialize_attribute = attribute_st.*.REPR.*.serialize orelse
                c.MVM_exception_throw_adhoc(tc, "Missing serialize REPR function for REPR %s in type %s", attribute_st.*.REPR.*.name, c.MVM_6model_get_stable_debug_name(tc, attribute_st));
            serialize_attribute(tc, attribute_st, data + attribute_offset, writer);
        } else {
            c.MVM_serialization_write_ref(tc, writer, layout.objectAt(data, attribute_offset));
        }
    }
}
