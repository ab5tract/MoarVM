//! Tests of the P6str REPR (`reprs/p6/str.zig` over `reprs/p6/shared.zig`)
//! on a booted VM.
//!
//! `str.table` is the table reprs/P6str.zig exports, built by `repr.Ops`
//! from `str.declaration`; P6str allocates nothing, so the tests check that
//! very table (P6int's and P6num's tests build theirs over the testing
//! allocator). A type made by `str.table`'s `type_object_for` has the Zig
//! functions in its table whatever `-Dzig-reprs` selected, so the VM's own
//! paths, the collector's mark among them, run the Zig code on its boxes.
//! Beside that the Zig functions are called directly on types of the linked
//! library (the C P6str, or the Zig one when selected) and compared with
//! the library's functions on a twin.
//!
//! The collector tests ("a string box across generations") are the ones
//! for the reference a box holds: a box of the old generation given a
//! string from the nursery (the write barriers of `set_str`, `copy_to` and
//! `deserialize`), and a collection that moves the string of a live box
//! (`gc_mark`). Each asserts that the slot holds another address after the
//! collection before it reads the string: without the barrier or the mark
//! the slot keeps pointing at the place the string was collected from.
//!
//! Of the specializer hook one thing is tested here, on an instruction
//! made by hand: that it lowers an unbox and leaves the decont of a
//! container type. The rest of it the differential programs' spesh census
//! holds, instruction for instruction. No function of the REPR throws.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const shared = @import("../reprs/p6/shared.zig");
const str = @import("../reprs/p6/str.zig");
const support = @import("p6_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

const Object = c.MVMObject;
const String = c.MVMString;

const marker = support.marker;
const window_offsets = support.window_offsets;
const OneBuffer = support.OneBuffer;
const GrowBuffer = support.GrowBuffer;

// ---- helpers ---------------------------------------------------------------

/// The linked library's P6str table.
fn libraryOps(tc: *c.MVMThreadContext) *const c.MVMREPROps {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6str);
}

/// A new P6str type from the linked library, as `nqp::newtype(nqp::null(),
/// 'P6str')` makes one.
fn newLibraryType(tc: *c.MVMThreadContext) *Object {
    return libraryOps(tc).type_object_for.?(tc, null);
}

/// A new P6str type whose table is `str.table`: the Zig functions in every
/// build. The STable and the type object are allocated in the old
/// generation, so they stay where they are, and an old box of the type is
/// not on the collector's list of old objects that refer to young ones for
/// its STable's sake (the allocator's own write barrier would put it
/// there, and the tests of the REPR's barriers would then pass without
/// them).
fn newZigType(tc: *c.MVMThreadContext) *Object {
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    return str.table.type_object_for.?(tc, null);
}

/// A new string with the text `text`: in the nursery, unless the caller has
/// set the gen2 default.
fn newString(tc: *c.MVMThreadContext, text: [*:0]const u8) *String {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

/// `string` holds the characters `text`.
fn expectText(tc: *c.MVMThreadContext, text: []const u8, string: [*c]String) !void {
    try expect(string != null);
    const encoded = c.MVM_string_utf8_encode_C_string(tc, string);
    defer c.MVM_free(encoded);
    try std.testing.expectEqualStrings(text, std.mem.span(encoded));
}

/// A new object of `type_object` in the old generation.
fn newOld(tc: *c.MVMThreadContext, type_object: *Object) *Object {
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    return c.MVM_repr_alloc_init(tc, type_object);
}

fn isOld(collectable: anytype) bool {
    const header: *const c.MVMCollectable = @ptrCast(collectable);
    return header.flags2 & c.MVM_CF_SECOND_GEN != 0;
}

/// Whether the write barrier has put `object` on the list of old objects
/// that refer to young ones, which the next collection marks from.
fn isRemembered(object: *const Object) bool {
    return object.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST != 0;
}

/// `address` lies in the half of the nursery that is allocated from now.
fn inNursery(tc: *c.MVMThreadContext, address: usize) bool {
    const nursery_start = @intFromPtr(tc.nursery_tospace);
    return address >= nursery_start and address < nursery_start + tc.nursery_tospace_size;
}

/// After a collection, the slot that held the string at `address_before`
/// holds another address: the collector was told of the slot (by the write
/// barrier's list for an old object, by `gc_mark` for any) and wrote the
/// string's new place into it. This is the assertion a REPR without the
/// barrier or the mark fails; it says so, because the test binary is built
/// without error traces.
fn expectMovedFrom(address_before: usize, string: [*c]String) !void {
    if (@intFromPtr(string) != address_before) return;
    std.debug.print("the slot still holds 0x{x}, the place the string was collected from: the collector was not told of the slot\n", .{address_before});
    return error.SlotNotUpdated;
}

/// Allocates strings until what the last collection left behind in the
/// nursery has been written over many times (the nursery is reused only
/// after two collections; the caller collects around this).
fn churn(tc: *c.MVMThreadContext) void {
    for (0..2000) |_| _ = newString(tc, "a string nobody keeps, allocated to write over what was there");
}

/// The body of a box, as the functions' `data`, and as its eight bytes.
fn bodyOf(box: *Object) *c.MVMP6strBody {
    return &@as(*c.MVMP6str, @ptrCast(@alignCast(box))).body;
}
fn bodyBytes(box: *Object) *[@sizeOf(c.MVMP6strBody)]u8 {
    return @ptrCast(bodyOf(box));
}

/// The eight bytes a slot holds for `string`: its address, zero for the
/// null string.
fn slotImage(string: [*c]String) [8]u8 {
    return std.mem.toBytes(@intFromPtr(string));
}

// ---- the table -------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(&str.table, &out.writer);
    try std.testing.expectEqualStrings(@embedFile("p6str_vtable_c.tsv"), out.written());
    // The dump says `own` for any function in the allocate slot; it has to
    // be the collector's (serialization.c allocates boot string boxes with
    // it).
    try expectEqual(@intFromPtr(&c.MVM_gc_allocate_object), @intFromPtr(str.table.allocate.?));
    // The dump says so too: the body holds a reference, so the table has a
    // mark for the collector and, since the ported-bugs interlude (area F;
    // p6-differences.md C9), a `describe_refs` for the heap snapshot.
    try expect(str.table.gc_mark != null);
    try expect(str.table.describe_refs != null);
}

// ---- the layouts -----------------------------------------------------------

extern fn moar_probe_sizeof_p6str_body() usize;
extern fn moar_probe_sizeof_p6str() usize;
extern fn moar_probe_offsetof_p6str_body_value() usize;
extern fn moar_probe_alignof_pointer() usize;

test "translate-c's P6str structs have the C compiler's layout" {
    try expectEqual(moar_probe_sizeof_p6str_body(), @sizeOf(c.MVMP6strBody));
    try expectEqual(moar_probe_sizeof_p6str(), @sizeOf(c.MVMP6str));
    try expectEqual(moar_probe_offsetof_p6str_body_value(), @as(usize, @intCast(shared.valueOffset(c.MVMP6str))));
    // The alignment the storage spec carries (the C's ALIGNOF(void *)).
    try expectEqual(moar_probe_alignof_pointer(), @as(usize, str.storage_spec.@"align"));
}

// ---- the box functions -------------------------------------------------------

test "set_str and get_str with a string and with the null string, on a box and inside another object's body" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    // Everything here is in the old generation: no barrier fires and
    // nothing moves.
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const str_type = newLibraryType(tc);
    const st = str_type.st;
    const library = &st.*.REPR.*.box_funcs;
    const text = newString(tc, "some text");
    // What a P6opaque object is to its `str` attribute: the object the
    // slot lies in, which the functions get as the root.
    const enclosing_object: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTArray);

    const values = [_][*c]String{ text, null, text, tc.instance.*.str_consts.empty, null };

    // On a box: the slot is the body's eight bytes. The values are stored
    // one after the other into the same box, so the null string replaces a
    // string and a string the null string.
    const zig_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
    const library_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
    // A new box holds the null string.
    try expect(str.getStr(tc, st, zig_box, bodyOf(zig_box)) == null);
    for (values, 0..) |value, value_index| {
        errdefer std.debug.print("value {d}\n", .{value_index});
        str.setStr(tc, st, zig_box, bodyOf(zig_box), value);
        library.set_str.?(tc, st, library_box, bodyOf(library_box), value);
        try expectEqualSlices(u8, &slotImage(value), bodyBytes(zig_box));
        try expectEqualSlices(u8, bodyBytes(library_box), bodyBytes(zig_box));
        try expect(str.getStr(tc, st, zig_box, bodyOf(zig_box)) == value);
        try expect(library.get_str.?(tc, st, zig_box, bodyOf(zig_box)) == value);
        // `get_str` does not use its root.
        try expect(str.getStr(tc, st, null, bodyOf(zig_box)) == value);
    }

    // Inside another body, at aligned and unaligned offsets, with
    // neighbours: only the slot's eight bytes change, at any offset, and a
    // read takes those bytes.
    for (window_offsets) |window_offset| {
        var zig_buffer: [24]u8 = @splat(marker);
        var library_buffer: [24]u8 = @splat(marker);
        var expected_buffer: [24]u8 = @splat(marker);
        const zig_window: *anyopaque = &zig_buffer[window_offset];
        const library_window: *anyopaque = &library_buffer[window_offset];
        for (values, 0..) |value, value_index| {
            errdefer std.debug.print("window at {d}, value {d}\n", .{ window_offset, value_index });
            expected_buffer[window_offset..][0..8].* = slotImage(value);
            str.setStr(tc, st, enclosing_object, zig_window, value);
            library.set_str.?(tc, st, enclosing_object, library_window, value);
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
            try expectEqualSlices(u8, &library_buffer, &zig_buffer);
            try expect(str.getStr(tc, st, enclosing_object, zig_window) == value);
            try expect(library.get_str.?(tc, st, enclosing_object, zig_window) == value);
            // The read wrote nothing.
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
        }
    }
}

test "the write barriers of set_str and copy_to are on the root, whose body the slot lies in" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const str_type = newLibraryType(tc);
    const st = str_type.st;
    const array_type = tc.instance.*.boot_types.BOOTArray;
    const old_string = old: {
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);
        break :old newString(tc, "old");
    };
    const young_string = newString(tc, "young");
    try expect(isOld(old_string));
    try expect(!isOld(young_string));
    // The slot is on the stack, as a P6opaque attribute is somewhere in
    // the body of the root.
    var slot: [*c]String = null;
    const slot_data: *anyopaque = @ptrCast(&slot);

    // An old root, an old string or the null string: nothing to remember.
    const quiet_root = newOld(tc, array_type);
    const remembered_before = tc.num_gen2roots;
    str.setStr(tc, st, quiet_root, slot_data, old_string);
    str.setStr(tc, st, quiet_root, slot_data, null);
    try expect(!isRemembered(quiet_root));
    // A young root, a young string: nothing to remember either.
    const young_root: *Object = c.MVM_repr_alloc_init(tc, array_type);
    str.setStr(tc, st, young_root, slot_data, young_string);
    try expect(!isRemembered(young_root));
    try expectEqual(remembered_before, tc.num_gen2roots);

    // An old root, a young string: the root is remembered, once.
    const old_root = newOld(tc, array_type);
    str.setStr(tc, st, old_root, slot_data, young_string);
    try expect(slot == young_string);
    try expect(isRemembered(old_root));
    try expectEqual(remembered_before + 1, tc.num_gen2roots);
    str.setStr(tc, st, old_root, slot_data, young_string);
    try expectEqual(remembered_before + 1, tc.num_gen2roots);

    // copy_to: the same, on the destination's root.
    var source_slot: [*c]String = young_string;
    const source_data: *anyopaque = @ptrCast(&source_slot);
    const copy_root = newOld(tc, array_type);
    slot = null;
    str.copyTo(tc, st, source_data, copy_root, slot_data);
    try expect(slot == young_string);
    try expect(source_slot == young_string);
    try expect(isRemembered(copy_root));
    try expectEqual(remembered_before + 2, tc.num_gen2roots);
    // The null string copied over it: stored, and nothing more remembered.
    source_slot = null;
    str.copyTo(tc, st, source_data, quiet_root, slot_data);
    try expect(slot == null);
    try expect(!isRemembered(quiet_root));
    try expectEqual(remembered_before + 2, tc.num_gen2roots);
}

// ---- a string box across generations: the write barriers and the mark ------------

test "an old box given a young string still reads it after collections (set_str's write barrier)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const str_type = newZigType(tc);
    const st = str_type.st;
    var old_box: ?*Object = newOld(tc, str_type);
    const box_root = moar.root(tc, &old_box);
    defer box_root.pop(tc);
    const box = old_box.?;
    try expect(isOld(box));
    // The collector has no reason yet to look into the box.
    try expect(!isRemembered(box));

    const text = "a string born in the nursery, held by an old box";
    const young_string = newString(tc, text);
    const young_address = @intFromPtr(young_string);
    try expect(!isOld(young_string));
    try expect(inNursery(tc, young_address));

    // Nothing but the box refers to the string. (The temporary root of an
    // old object does not make a nursery collection look into it; the
    // barrier's list does.)
    str.setStr(tc, st, box, bodyOf(box), young_string);

    // The collection moves the string out of the nursery (one that an old
    // object refers to is promoted at once) and writes its new address
    // into the box.
    c.MVM_gc_enter_from_allocator(tc);
    const promoted_string = str.getStr(tc, st, box, bodyOf(box));
    try expectMovedFrom(young_address, promoted_string);
    try expect(isOld(promoted_string));
    try expectText(tc, text, promoted_string);

    // The nursery is written over, twice, and the box still reads the same
    // characters.
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    try expect(str.getStr(tc, st, box, bodyOf(box)) == promoted_string);
    try expectText(tc, text, str.getStr(tc, st, box, bodyOf(box)));
    // And through the VM's own path, which calls the table's `get_str`.
    try expectText(tc, text, c.MVM_repr_get_str(tc, box));
}

test "a collection moves the string of a live box and the box reads it at its new place (gc_mark)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const str_type = newZigType(tc);
    const st = str_type.st;
    // Two young boxes, rooted: one holds a young string, one the null
    // string.
    var box: ?*Object = c.MVM_repr_alloc_init(tc, str_type);
    var null_box: ?*Object = c.MVM_repr_alloc_init(tc, str_type);
    const box_roots = moar.rootN(tc, .{ &box, &null_box });
    defer box_roots.pop(tc);
    const text = "a string the collector moves under a live box";
    const young_string = newString(tc, text);
    const young_address = @intFromPtr(young_string);
    const young_box_address = @intFromPtr(box.?);
    try expect(!isOld(box.?));
    try expect(!isOld(young_string));
    str.setStr(tc, st, box.?, bodyOf(box.?), young_string);

    // The first collection moves both within the nursery: the mark gave the
    // collector the slot, and the slot holds the string's new address.
    c.MVM_gc_enter_from_allocator(tc);
    try expect(@intFromPtr(box.?) != young_box_address);
    const moved_string = str.getStr(tc, st, box.?, bodyOf(box.?));
    try expectMovedFrom(young_address, moved_string);
    try expect(inNursery(tc, @intFromPtr(moved_string)));
    try expectText(tc, text, moved_string);
    try expect(str.getStr(tc, st, null_box.?, bodyOf(null_box.?)) == null);

    // The second promotes both; the nursery is written over; the same
    // characters.
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    try expect(isOld(box.?));
    const promoted_string = str.getStr(tc, st, box.?, bodyOf(box.?));
    try expect(@intFromPtr(promoted_string) != @intFromPtr(moved_string));
    try expect(isOld(promoted_string));
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    try expectText(tc, text, c.MVM_repr_get_str(tc, box.?));
    try expect(c.MVM_repr_get_str(tc, null_box.?) == null);
}

// ---- copy_to -----------------------------------------------------------------

test "copy_to copies the slot between two boxes and between two bodies" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const str_type = newLibraryType(tc);
    const st = str_type.st;
    const text = newString(tc, "copied");
    const other_text = newString(tc, "replaced by the copy");
    const enclosing_object: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTArray);

    for ([_][*c]String{ text, null }) |value| {
        // Between two boxes, as `nqp::clone` does; the destination held
        // another string.
        const source_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        const zig_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        const library_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        bodyOf(source_box).value = value;
        bodyOf(zig_box).value = other_text;
        bodyOf(library_box).value = other_text;
        str.copyTo(tc, st, bodyOf(source_box), zig_box, bodyOf(zig_box));
        st.*.REPR.*.copy_to.?(tc, st, bodyOf(source_box), library_box, bodyOf(library_box));
        try expect(bodyOf(zig_box).value == value);
        try expect(bodyOf(library_box).value == value);
        try expect(bodyOf(source_box).value == value);

        // Between two slots inside other bodies, at every pair of offsets.
        for (window_offsets) |source_offset| {
            for (window_offsets) |destination_offset| {
                errdefer std.debug.print("from {d} to {d}\n", .{ source_offset, destination_offset });
                var source_buffer: [24]u8 = @splat(0x3c);
                source_buffer[source_offset..][0..8].* = slotImage(value);
                const source_before = source_buffer;
                var zig_buffer: [24]u8 = @splat(marker);
                var library_buffer: [24]u8 = @splat(marker);
                var expected_buffer: [24]u8 = @splat(marker);
                expected_buffer[destination_offset..][0..8].* = slotImage(value);
                str.copyTo(tc, st, &source_buffer[source_offset], enclosing_object, &zig_buffer[destination_offset]);
                st.*.REPR.*.copy_to.?(tc, st, &source_buffer[source_offset], enclosing_object, &library_buffer[destination_offset]);
                try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
                try expectEqualSlices(u8, &library_buffer, &zig_buffer);
                try expectEqualSlices(u8, &source_before, &source_buffer);
            }
        }
    }
}

test "an old box that copy_to gives a young string still reads it after collections (copy_to's write barrier)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const str_type = newZigType(tc);
    const st = str_type.st;
    var old_box: ?*Object = newOld(tc, str_type);
    const box_root = moar.root(tc, &old_box);
    defer box_root.pop(tc);
    const destination_box = old_box.?;
    try expect(isOld(destination_box));
    try expect(!isRemembered(destination_box));

    // A young box with a young string, which nothing refers to after the
    // copy: the source is not rooted and dies in the collection.
    const text = "a young string copied into an old box";
    const young_string = newString(tc, text);
    const young_address = @intFromPtr(young_string);
    const source_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
    bodyOf(source_box).value = young_string;
    try expect(!isOld(source_box));
    try expect(!isOld(young_string));

    str.copyTo(tc, st, bodyOf(source_box), destination_box, bodyOf(destination_box));
    try expect(bodyOf(destination_box).value == young_string);

    c.MVM_gc_enter_from_allocator(tc);
    const promoted_string = bodyOf(destination_box).value;
    try expectMovedFrom(young_address, promoted_string);
    try expect(isOld(promoted_string));
    try expectText(tc, text, promoted_string);
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    try expect(bodyOf(destination_box).value == promoted_string);
    try expectText(tc, text, c.MVM_repr_get_str(tc, destination_box));
}

// ---- the heap snapshot -----------------------------------------------------------

/// What the heap snapshot holds while it describes the references of one
/// collectable (`process_object` in src/profiler/heapsnapshot.c): the
/// collection with its string heap, the snapshot with its collectables and
/// references, and the state that points at both. Zeroed as
/// `record_snapshot` zeroes its state, with one collectable in place, the
/// one whose references are being described (the state's `ref_from`).
const SnapshotProbe = struct {
    collection: c.MVMHeapSnapshotCollection,
    snapshot: c.MVMHeapSnapshot,
    state: c.MVMHeapSnapshotState,

    fn init(probe: *SnapshotProbe) void {
        probe.collection = std.mem.zeroes(c.MVMHeapSnapshotCollection);
        probe.snapshot = std.mem.zeroes(c.MVMHeapSnapshot);
        probe.state = std.mem.zeroes(c.MVMHeapSnapshotState);
        probe.state.col = &probe.collection;
        probe.state.hs = &probe.snapshot;
        probe.snapshot.collectables = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMHeapSnapshotCollectable))));
        probe.snapshot.num_collectables = 1;
        probe.snapshot.alloc_collectables = 1;
        probe.state.ref_from = 0;
    }

    /// The description strings are the functions' constants and are not
    /// freed (the collection's `strings_free` says so for each).
    fn deinit(probe: *SnapshotProbe, tc: *c.MVMThreadContext) void {
        c.MVM_free(probe.snapshot.collectables);
        c.MVM_free(probe.snapshot.references);
        c.MVM_free(probe.state.workitems);
        c.MVM_free(@ptrCast(probe.collection.strings));
        c.MVM_free(probe.collection.strings_free);
        c.MVM_ptr_hash_demolish(tc, &probe.state.seen);
    }
};

test "describe_refs gives a heap snapshot the box's string as one named reference, and nothing for the null string" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    // Everything here is in the old generation: nothing moves while the
    // snapshot's state holds addresses.
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const sides = [_]struct { name: []const u8, type_object: *Object }{
        .{ .name = "the linked library's table", .type_object = newLibraryType(tc) },
        .{ .name = "the Zig table", .type_object = newZigType(tc) },
    };
    for (sides) |side| {
        errdefer std.debug.print("describe_refs: {s}\n", .{side.name});
        const st = side.type_object.st;
        const describe_refs = st.*.REPR.*.describe_refs orelse return error.TableHasNoDescribeRefs;

        const first_string = newString(tc, "the first box's string");
        const first_box: *Object = c.MVM_repr_alloc_init(tc, side.type_object);
        const second_box: *Object = c.MVM_repr_alloc_init(tc, side.type_object);
        const null_box: *Object = c.MVM_repr_alloc_init(tc, side.type_object);
        bodyOf(first_box).value = first_string;
        bodyOf(second_box).value = first_string;

        var probe: SnapshotProbe = undefined;
        probe.init();
        defer probe.deinit(tc);
        const snapshot = &probe.snapshot;
        const state = &probe.state;

        // A box with a string: one reference, of the kind that has a name,
        // to a collectable the snapshot has not seen yet, which it puts on
        // its list of work as an object.
        describe_refs(tc, state, st, bodyOf(first_box));
        try expectEqual(@as(u64, 1), snapshot.num_references);
        try expectEqual(@as(u32, 1), snapshot.collectables[0].num_refs);
        const description = snapshot.references[0].description;
        try expectEqual(@as(u64, c.MVM_SNAPSHOT_REF_KIND_STRING), description & ((1 << c.MVM_SNAPSHOT_REF_KIND_BITS) - 1));
        const name_index = description >> c.MVM_SNAPSHOT_REF_KIND_BITS;
        try expect(name_index < probe.collection.num_strings);
        try std.testing.expectEqualStrings("Boxed string", std.mem.span(probe.collection.strings[name_index]));
        // The name is a constant of the function: the collection must not
        // free it.
        try expectEqual(@as(u8, 0), @as(u8, @intCast(probe.collection.strings_free[name_index])));
        try expectEqual(@as(u64, 1), snapshot.references[0].collectable_index);
        try expectEqual(@as(u64, 2), snapshot.num_collectables);
        try expectEqual(@as(u64, 1), state.num_workitems);
        try expectEqual(@intFromPtr(first_string), @intFromPtr(state.workitems[0].target));
        try expectEqual(@as(u64, 1), state.workitems[0].col_idx);
        try expectEqual(@as(u16, c.MVM_SNAPSHOT_COL_KIND_OBJECT), state.workitems[0].kind);

        // A box with the null string: nothing is added.
        describe_refs(tc, state, st, bodyOf(null_box));
        try expectEqual(@as(u64, 1), snapshot.num_references);
        try expectEqual(@as(u64, 2), snapshot.num_collectables);
        try expectEqual(@as(u64, 1), state.num_workitems);

        // A second box with the same string: a second reference with the
        // same name to the same collectable; the name is in the string
        // heap once.
        describe_refs(tc, state, st, bodyOf(second_box));
        try expectEqual(@as(u64, 2), snapshot.num_references);
        try expectEqual(description, snapshot.references[1].description);
        try expectEqual(@as(u64, 1), snapshot.references[1].collectable_index);
        try expectEqual(@as(u64, 2), snapshot.num_collectables);
        try expectEqual(@as(u64, 1), state.num_workitems);
        try expectEqual(@as(u64, 1), probe.collection.num_strings);
    }
}

// ---- the storage spec and compose ----------------------------------------------

test "get_storage_spec returns the one static spec, and compose changes nothing" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // The spec: a pointer's width and alignment, boxing a string.
    const spec = &str.storage_spec;
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), spec.inlineable);
    try expectEqual(@as(u16, 64), spec.bits);
    try expectEqual(@as(u16, 8), spec.@"align");
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_STR), spec.boxed_primitive);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_STR), spec.can_box);
    try expectEqual(@as(u8, 0), spec.is_unsigned);

    // The same address for every STable, one without anything in it
    // included, and the values the linked library's spec has.
    const library_type = newLibraryType(tc);
    const zig_type = newZigType(tc);
    var stub_st = std.mem.zeroes(c.MVMSTable);
    try expectEqual(@intFromPtr(spec), @intFromPtr(str.getStorageSpec(tc, library_type.st)));
    try expectEqual(@intFromPtr(spec), @intFromPtr(str.getStorageSpec(tc, &stub_st)));
    try expectEqual(@intFromPtr(spec), @intFromPtr(zig_type.st.*.REPR.*.get_storage_spec.?(tc, zig_type.st)));
    try support.expectSameSpec(library_type.st.*.REPR.*.get_storage_spec.?(tc, library_type.st), spec);
    try support.expectSameSpec(tc.instance.*.boot_types.BOOTStr.*.st.*.REPR.*.get_storage_spec.?(tc, tc.instance.*.boot_types.BOOTStr.*.st), spec);

    // compose, with a hash another REPR would read a width from, with an
    // empty hash and with a null: the STable is as it was.
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, integer_info, tc.instance.*.str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 3));
    c.MVM_repr_bind_key_o(tc, info, tc.instance.*.str_consts.integer, integer_info);
    const st_before = zig_type.st.*;
    str.compose(tc, zig_type.st, info);
    str.compose(tc, zig_type.st, c.MVM_repr_alloc_init(tc, boot_types.BOOTHash));
    str.compose(tc, zig_type.st, tc.instance.*.VMNull);
    str.compose(tc, zig_type.st, null);
    try expectEqualSlices(u8, std.mem.asBytes(&st_before), std.mem.asBytes(@as(*c.MVMSTable, zig_type.st)));
    try expect(zig_type.st.*.REPR_data == null);
    try expectEqual(@intFromPtr(spec), @intFromPtr(str.getStorageSpec(tc, zig_type.st)));
}

// ---- the specializer hook ------------------------------------------------------

test "the hook lowers unbox_s, and leaves the decont of a container type to the container's fetch" {
    // `decont_s` of a concrete object of a type with a container spec is
    // the spec's `fetch_s`: what the container holds, not the box's own
    // string. The C's hook lowers it into a read of the box all the same
    // (OB225 of traces llm/bench/cfix-open-bugs.md, registered and left
    // open in the C); the Zig hook does not. So this is a test of the Zig
    // hook: of `str.table`'s, on a type of its own and on one of the
    // library's, and of the library's when its P6str is the Zig one.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    // A hook writes its comment only into an open log.
    instance.*.spesh_log_fh = c.fopen("/dev/null", "w") orelse return error.NoLogToOpen;

    const pair: support.UnboxPair = .{ .decont_op = c.MVM_OP_decont_s, .unbox_op = c.MVM_OP_unbox_s, .direct_read_op = c.MVM_OP_sp_get_s };
    const value_offset = shared.valueOffset(c.MVMP6str);
    const zig_type = newZigType(tc);
    const library_type = newLibraryType(tc);
    try support.expectUnboxLoweredAndContainerDecontLeft(tc, zig_type.st.*.REPR.*.spesh.?, zig_type, pair, value_offset);
    try support.expectUnboxLoweredAndContainerDecontLeft(tc, str.table.spesh.?, library_type, pair, value_offset);
    if (comptime support.libraryHasZig("P6str"))
        try support.expectUnboxLoweredAndContainerDecontLeft(tc, libraryOps(tc).spesh.?, library_type, pair, value_offset);
}

// ---- type_object_for ---------------------------------------------------------

test "type_object_for makes a type without REPR data that the VM boxes, reads and clones through the table" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // With no meta-object, as the boot types are made.
    const zig_type = newZigType(tc);
    const st: *c.MVMSTable = zig_type.st;
    try expectEqual(@intFromPtr(&str.table), @intFromPtr(st.REPR));
    try expectEqual(@intFromPtr(zig_type), @intFromPtr(st.WHAT));
    try expect(st.HOW == null);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6str)), st.size);
    try expect(st.REPR_data == null);
    // A type object, not an instance.
    try expect(zig_type.header.flags1 & c.MVM_CF_TYPE_OBJECT != 0);
    // As the library's new type.
    const library_type = newLibraryType(tc);
    try expectEqual(library_type.st.*.size, st.size);
    try expect(library_type.st.*.REPR_data == null);

    // The VM's own paths reach the Zig functions through the table.
    const text = newString(tc, "boxed");
    const box = c.MVM_repr_box_str(tc, zig_type, text);
    try expectEqual(@intFromPtr(st), @intFromPtr(box.*.st));
    try expect(c.MVM_repr_get_str(tc, box) == text);
    const cloned_box = c.MVM_repr_clone(tc, box);
    try expect(cloned_box != box);
    try expect(c.MVM_repr_get_str(tc, cloned_box) == text);
    const null_box = c.MVM_repr_box_str(tc, zig_type, null);
    try expect(c.MVM_repr_get_str(tc, null_box) == null);
    try expect(c.MVM_repr_get_str(tc, c.MVM_repr_clone(tc, null_box)) == null);
    c.MVM_repr_compose(tc, zig_type, tc.instance.*.VMNull);
    try expect(st.REPR_data == null);

    // A meta-object is stored as given.
    const how = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    const type_with_how: *Object = str.table.type_object_for.?(tc, how);
    try expectEqual(@intFromPtr(how), @intFromPtr(type_with_how.st.*.HOW));
}

// ---- serialization -----------------------------------------------------------

/// A writer with what `MVM_serialization_write_str` needs beside the
/// buffer: a string heap whose entry 0 stands for the null string, and the
/// hash from each string already in the heap to its index (serialization.c
/// 1393-1400). `known_strings` are put in both here, at the indexes 1, 2,
/// ..., so a write only looks a string up: the serializer's path for a
/// string it has not seen boxes the index with the running compilation
/// unit's HLL, and a unit test runs none.
const StringWriter = struct {
    buffer: GrowBuffer,

    fn init(string_writer: *StringWriter, tc: *c.MVMThreadContext, known_strings: []const *String) void {
        const boot_types = &tc.instance.*.boot_types;
        string_writer.buffer.init();
        const string_heap: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
        const seen_strings: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_push_s(tc, string_heap, null);
        for (known_strings, 1..) |known_string, heap_index| {
            c.MVM_repr_push_s(tc, string_heap, known_string);
            c.MVM_repr_bind_key_o(tc, seen_strings, known_string, c.MVM_repr_box_int(tc, boot_types.BOOTInt, @intCast(heap_index)));
        }
        string_writer.buffer.writer.root.string_heap = string_heap;
        string_writer.buffer.writer.seen_strings = seen_strings;
    }
    fn deinit(string_writer: *StringWriter) void {
        string_writer.buffer.deinit();
    }
};

test "serialize writes what the library writes, and deserialize reads it back into the slot" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const str_type = newLibraryType(tc);
    const st = str_type.st;
    const first_text = newString(tc, "first");
    const second_text = newString(tc, "second");
    const enclosing_object: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTArray);

    // One writer a side, whose heap holds the two strings at the indexes 1
    // and 2. The heap index is what is written: 0 for the null string.
    var zig_writer: StringWriter = undefined;
    zig_writer.init(tc, &.{ first_text, second_text });
    defer zig_writer.deinit();
    var library_writer: StringWriter = undefined;
    library_writer.init(tc, &.{ first_text, second_text });
    defer library_writer.deinit();
    const values = [_][*c]String{ first_text, null, second_text, first_text };
    for (values) |value| {
        const source_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        bodyOf(source_box).value = value;
        str.serialize(tc, st, bodyOf(source_box), &zig_writer.buffer.writer);
        st.*.REPR.*.serialize.?(tc, st, bodyOf(source_box), &library_writer.buffer.writer);
    }
    try expectEqualSlices(u8, &.{ 1, 0, 0, 0, 2, 0, 1, 0 }, zig_writer.buffer.written());
    try expectEqualSlices(u8, library_writer.buffer.written(), zig_writer.buffer.written());
    const string_heap = zig_writer.buffer.writer.root.string_heap;
    try expectEqual(@as(c.MVMuint64, 3), c.MVM_repr_elems(tc, string_heap));
    try expectEqual(@as(c.MVMuint64, 3), c.MVM_repr_elems(tc, library_writer.buffer.writer.root.string_heap));

    // Read back from the writer's heap: into boxes, and into a slot inside
    // another body.
    var zig_buffer: OneBuffer = undefined;
    zig_buffer.init(zig_writer.buffer.written());
    zig_buffer.reader.root.string_heap = string_heap;
    var library_buffer: OneBuffer = undefined;
    library_buffer.init(zig_writer.buffer.written());
    library_buffer.reader.root.string_heap = string_heap;
    for (values, 0..) |value, value_index| {
        errdefer std.debug.print("value {d}\n", .{value_index});
        const zig_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        const library_box: *Object = c.MVM_repr_alloc_init(tc, str_type);
        // The null string has to arrive as a store, not as a slot left
        // alone.
        bodyOf(zig_box).value = second_text;
        bodyOf(library_box).value = second_text;
        str.deserialize(tc, st, zig_box, bodyOf(zig_box), &zig_buffer.reader);
        st.*.REPR.*.deserialize.?(tc, st, library_box, bodyOf(library_box), &library_buffer.reader);
        try expect(bodyOf(zig_box).value == value);
        try expect(bodyOf(library_box).value == value);
        try expectEqual(library_buffer.read_offset, zig_buffer.read_offset);
    }
    try expectEqual(@as(c.MVMint32, @intCast(zig_writer.buffer.written().len)), zig_buffer.read_offset);

    zig_buffer.init(zig_writer.buffer.written());
    zig_buffer.reader.root.string_heap = string_heap;
    var window_buffer: [24]u8 = @splat(marker);
    var expected_buffer: [24]u8 = @splat(marker);
    expected_buffer[7..][0..8].* = slotImage(first_text);
    str.deserialize(tc, st, enclosing_object, &window_buffer[7], &zig_buffer.reader);
    try expectEqualSlices(u8, &expected_buffer, &window_buffer);
}

test "an old box that deserialize gives a young string still reads it after collections (deserialize's write barrier)" {
    // The deserializer allocates its objects in the old generation, and a
    // string of the reader's heap can be young (p6-differences.md D10).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const str_type = newZigType(tc);
    const st = str_type.st;
    var old_box: ?*Object = newOld(tc, str_type);
    const box_root = moar.root(tc, &old_box);
    defer box_root.pop(tc);
    const box = old_box.?;
    try expect(isOld(box));
    try expect(!isRemembered(box));

    // A string heap whose entry 1 is young. The heap is an array of the
    // linked library, young too and not rooted: after the read nothing but
    // the box refers to the string.
    const text = "a young string read into an old box";
    const string_heap: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTStrArray);
    c.MVM_repr_push_s(tc, string_heap, null);
    c.MVM_repr_push_s(tc, string_heap, newString(tc, text));
    const young_string = c.MVM_repr_at_pos_s(tc, string_heap, 1);
    const young_address = @intFromPtr(young_string);
    try expect(!isOld(young_string));

    // Heap index 1, as `MVM_serialization_write_str` writes it.
    var index_bytes = [_]u8{ 1, 0 };
    var one_buffer: OneBuffer = undefined;
    one_buffer.init(&index_bytes);
    one_buffer.reader.root.string_heap = string_heap;
    str.deserialize(tc, st, box, bodyOf(box), &one_buffer.reader);
    try expectEqual(@as(c.MVMint32, 2), one_buffer.read_offset);
    try expect(bodyOf(box).value == young_string);

    c.MVM_gc_enter_from_allocator(tc);
    const promoted_string = bodyOf(box).value;
    try expectMovedFrom(young_address, promoted_string);
    try expect(isOld(promoted_string));
    try expectText(tc, text, promoted_string);
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    c.MVM_gc_enter_from_allocator(tc);
    churn(tc);
    try expect(bodyOf(box).value == promoted_string);
    try expectText(tc, text, c.MVM_repr_get_str(tc, box));
}

test "the table's deserialize_stable_size slot sets the size of an MVMP6str" {
    var st = std.mem.zeroes(c.MVMSTable);
    str.table.deserialize_stable_size.?(support.no_tc, &st, null);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6str)), st.size);
    try expect(st.REPR_data == null);
    // The two slots a type with REPR data would fill are empty.
    try expect(str.table.serialize_repr_data == null);
    try expect(str.table.deserialize_repr_data == null);
    try expect(str.table.gc_free_repr_data == null);
}
