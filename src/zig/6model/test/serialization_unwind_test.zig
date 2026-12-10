//! Tests of `MVM_serialization_unwind_reader_entries`
//! (src/6model/serialization.c), on a booted VM: what an exception puts
//! back for the entries into the serialization reader that it ends, and
//! that it removes every reader it leaves, as the reader's own refusal
//! (`fail_deserialize`) does.
//!
//! The function that makes an entry's record (`enter_reader`) is static in
//! the C, so each test fills the records as that function does: what the
//! entry found, in the order of the calls. The reproductions
//! (traces llm/bench/ob-repro/KB2-repossession/run-part2.sh) show the
//! effect of one entry on a program. These tests hold what a program does
//! not show: entries one inside the other, two of them of one reader, the
//! lookup entry a demand of an STable clears, and a reader that a failed
//! deserialization has freed, and when the reader's own block is freed.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const opaque_test = @import("p6opaque_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// The record of an entry that begins now, as `enter_reader` fills it, put
/// at the head of the thread's list.
fn enterReader(
    tc: *c.MVMThreadContext,
    entry: *c.MVMSerializationReaderEntry,
    sc_body: *c.MVMSerializationContextBody,
    reader: *c.MVMSerializationReader,
    holds_sc_mutex: bool,
) void {
    entry.* = std.mem.zeroes(c.MVMSerializationReaderEntry);
    entry.sc_body = sc_body;
    entry.reader = reader;
    entry.saved_allocate_in_gen2 = tc.allocate_in_gen2;
    entry.cleared_param_intern_st_index = -1;
    entry.holds_sc_mutex = @intFromBool(holds_sc_mutex);
    entry.outer_entry = tc.serialization_reader_entries;
    tc.serialization_reader_entries = entry;
}

/// The bytes of a work list's index array as the reader allocates it at
/// its first index (`worklist_add_index`: 128 entries of 4 bytes).
const work_list_bytes = 128 * 4;

/// A reader as `MVM_serialization_deserialize` allocates one, with both
/// work lists begun: every block `fail_deserialize` frees is the VM
/// allocator's.
fn newReader() *c.MVMSerializationReader {
    const reader: *c.MVMSerializationReader = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMSerializationReader))));
    reader.wl_objects.indexes = @ptrCast(@alignCast(c.MVM_malloc(work_list_bytes)));
    reader.wl_objects.alloc_indexes = 128;
    reader.wl_stables.indexes = @ptrCast(@alignCast(c.MVM_malloc(work_list_bytes)));
    reader.wl_stables.alloc_indexes = 128;
    return reader;
}

/// How many times `block` is in the instance's list of blocks to free at
/// the next safe point (`MVM_free_at_safepoint`).
fn queuedForSafepoint(instance: *c.MVMInstance, block: *const anyopaque) usize {
    var count: usize = 0;
    var cur: ?*c.MVMAllocSafepointFreeListEntry = instance.free_at_safepoint;
    while (cur) |list_entry| : (cur = list_entry.next) {
        if (list_entry.to_free == block) count += 1;
    }
    return count;
}

test "entries one inside the other: the readers are removed once each, the rest is put back" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var mutex_of_a: [*c]c.MVMObject = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTReentrantMutex);
    const mutex_of_a_root = moar.root(tc, &mutex_of_a);
    defer mutex_of_a_root.pop(tc);
    var mutex_of_b: [*c]c.MVMObject = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTReentrantMutex);
    const mutex_of_b_root = moar.root(tc, &mutex_of_b);
    defer mutex_of_b_root.pop(tc);

    // Two contexts, A and B, each with a reader of its own.
    var lookup_of_a = [_]c.MVMuint32{ 11, 12, 13, 14 };
    var lookup_of_b = [_]c.MVMuint32{ 21, 22 };
    var body_of_a = std.mem.zeroes(c.MVMSerializationContextBody);
    var body_of_b = std.mem.zeroes(c.MVMSerializationContextBody);
    body_of_a.mutex = mutex_of_a;
    body_of_a.param_intern_st_lookup = &lookup_of_a;
    body_of_a.num_param_intern_st_lookup = lookup_of_a.len;
    body_of_b.mutex = mutex_of_b;
    body_of_b.param_intern_st_lookup = &lookup_of_b;
    body_of_b.num_param_intern_st_lookup = lookup_of_b.len;

    const allocate_in_gen2_before = tc.allocate_in_gen2;
    const num_locks_before = tc.num_locks;
    // What the boot queued for the next safe point is freed first, so that
    // the bytes below count only the readers.
    c.MVM_alloc_safepoint(tc);
    const live_bytes_before_readers = opaque_test.liveAllocatedBytes();
    const reader_of_a = newReader();
    const reader_of_b = newReader();
    body_of_a.sr = reader_of_a;
    body_of_b.sr = reader_of_b;

    // The outer entry, as MVM_serialization_deserialize of A: no mutex. It
    // raises the count.
    var load_of_a: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &load_of_a, &body_of_a, reader_of_a, false);
    tc.allocate_in_gen2 += 1;

    // Inside it, a demand of an STable of B (a row of A refers to it): with
    // B's mutex. It clears a lookup entry of B and raises the count.
    c.MVM_reentrantmutex_lock(tc, @ptrCast(mutex_of_b));
    var demand_of_b: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &demand_of_b, &body_of_b, reader_of_b, true);
    demand_of_b.cleared_param_intern_st_value = lookup_of_b[1];
    demand_of_b.cleared_param_intern_st_index = 1;
    lookup_of_b[1] = 0;
    tc.allocate_in_gen2 += 1;

    // Inside that, a demand of an STable of A (a row of B refers back):
    // A's reader a second time, with A's mutex. It clears a lookup entry
    // of A. By two: a function the reader calls raised the count as well
    // and threw before it lowered it.
    c.MVM_reentrantmutex_lock(tc, @ptrCast(mutex_of_a));
    try expectEqual(num_locks_before + 2, tc.num_locks);
    var demand_of_a: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &demand_of_a, &body_of_a, reader_of_a, true);
    demand_of_a.cleared_param_intern_st_value = lookup_of_a[2];
    demand_of_a.cleared_param_intern_st_index = 2;
    lookup_of_a[2] = 0;
    tc.allocate_in_gen2 += 2;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expectEqual(allocate_in_gen2_before, tc.allocate_in_gen2);
    try expectEqual([_]c.MVMuint32{ 11, 12, 13, 14 }, lookup_of_a);
    try expectEqual([_]c.MVMuint32{ 21, 22 }, lookup_of_b);
    // Both readers are off their contexts and freed, with their work
    // lists (A's once: the inner entry removed it and cleared it in the
    // outer entry, which then had none). The readers themselves wait for
    // the next safe point.
    try expect(body_of_a.sr == null);
    try expect(body_of_b.sr == null);
    try expect(load_of_a.reader == null);
    try expectEqual(@as(usize, 1), queuedForSafepoint(instance, reader_of_a));
    try expectEqual(@as(usize, 1), queuedForSafepoint(instance, reader_of_b));
    c.MVM_alloc_safepoint(tc);
    if (live_bytes_before_readers) |before| {
        try expectEqual(before, opaque_test.liveAllocatedBytes().?);
    }
    try expectEqual(num_locks_before, tc.num_locks);
    // Released: the thread can take and release each once more, and holds
    // nothing afterwards.
    for ([_][*c]c.MVMObject{ mutex_of_a, mutex_of_b }) |sc_mutex| {
        c.MVM_reentrantmutex_lock(tc, @ptrCast(sc_mutex));
        c.MVM_reentrantmutex_unlock(tc, @ptrCast(sc_mutex));
    }
    try expectEqual(num_locks_before, tc.num_locks);
}

test "a reader that a failed deserialization took off its context is not touched" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var sc_mutex: [*c]c.MVMObject = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTReentrantMutex);
    const sc_mutex_root = moar.root(tc, &sc_mutex);
    defer sc_mutex_root.pop(tc);

    var lookup = [_]c.MVMuint32{ 21, 22 };
    // On the stack: a write to it shows, and so would a free of it.
    var reader = std.mem.zeroes(c.MVMSerializationReader);
    var sc_body = std.mem.zeroes(c.MVMSerializationContextBody);
    sc_body.sr = &reader;
    sc_body.mutex = sc_mutex;
    sc_body.param_intern_st_lookup = &lookup;
    sc_body.num_param_intern_st_lookup = lookup.len;

    const allocate_in_gen2_before = tc.allocate_in_gen2;
    const num_locks_before = tc.num_locks;

    c.MVM_reentrantmutex_lock(tc, @ptrCast(sc_mutex));
    var entry: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &entry, &sc_body, &reader, true);
    // An index behind the lookup's end is left alone.
    entry.cleared_param_intern_st_value = 99;
    entry.cleared_param_intern_st_index = lookup.len;
    tc.allocate_in_gen2 += 1;
    reader.working = 1;
    reader.current_object = sc_mutex;

    // fail_deserialize takes the reader off the context and frees it. The
    // block is kept here, so that a write to it shows.
    sc_body.sr = null;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expect(sc_body.sr == null);
    try expectEqual(allocate_in_gen2_before, tc.allocate_in_gen2);
    try expectEqual(num_locks_before, tc.num_locks);
    try expectEqual([_]c.MVMuint32{ 21, 22 }, lookup);
    // The reader as the entry left it.
    try expectEqual(@as(c.AO_t, 1), reader.working);
    try expect(reader.current_object == sc_mutex);
}

// OB143 (traces llm/bench/cfix-open-bugs.md): another thread's lookup
// (`sc_working` in src/6model/sc.c) loads the context's reader and then its
// working count without the mutex. A reader removed between the two loads
// must still be a reader's block at the second; it is freed at the next
// collection, which that thread cannot be inside of between the loads.
test "a removed reader is freed at the next collection, the blocks it owns at once" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    // What the boot queued for a safe point is freed first.
    c.MVM_alloc_safepoint(tc);
    const live_bytes_before_reader = opaque_test.liveAllocatedBytes();

    var sc_body = std.mem.zeroes(c.MVMSerializationContextBody);
    const reader = newReader();
    sc_body.sr = reader;
    // The entries hold no mutex: the context has none here.
    var load: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &load, &sc_body, reader, false);
    reader.working = 1;
    var demand: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &demand, &sc_body, reader, false);
    reader.working = 2;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expect(sc_body.sr == null);
    // The outer entry no longer names the reader.
    try expect(load.reader == null);
    // The reader waits for the next safe point, once; its work lists do
    // not. What a lookup that loaded the reader before it was removed reads
    // is still the reader's.
    try expectEqual(@as(usize, 1), queuedForSafepoint(instance, reader));
    try expectEqual(@as(usize, 0), queuedForSafepoint(instance, reader.wl_objects.indexes));
    try expectEqual(@as(c.AO_t, 2), reader.working);
    if (live_bytes_before_reader) |before| {
        try expect(opaque_test.liveAllocatedBytes().? > before);
    }

    // The collection frees it. (Its bytes are not compared: a collection
    // allocates and frees blocks of its own; the test above compares them
    // across MVM_alloc_safepoint alone.)
    c.MVM_gc_enter_from_allocator(tc);
    try expectEqual(@as(usize, 0), queuedForSafepoint(instance, reader));
}

// OB78 (traces llm/bench/cfix-open-bugs.md): a throw that is not the
// reader's own (a REPR's, a lookup's in another context) reaches the
// unwinder, which removes the reader; the slots the reader's run stubbed are
// emptied with it, and the other slots of the context are left alone. OB194:
// so are the code slots of the closures the run stored.
test "a removed reader empties the slots its run stubbed and the code slots of its closures, and only those" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boot_types = &instance.*.boot_types;

    // Nothing in the slots is looked at: any objects and STables will do.
    const earlier_object: *c.MVMObject = boot_types.BOOTInt;
    const stubbed_object: *c.MVMObject = boot_types.BOOTNum;
    const repossessed_object: *c.MVMObject = boot_types.BOOTStr;
    var root_objects = [_][*c]c.MVMObject{ earlier_object, stubbed_object, repossessed_object, stubbed_object };
    var root_stables = [_][*c]c.MVMSTable{ earlier_object.st, stubbed_object.st };
    var sc_body = std.mem.zeroes(c.MVMSerializationContextBody);
    sc_body.root_objects = &root_objects;
    sc_body.num_objects = root_objects.len;
    sc_body.root_stables = &root_stables;
    sc_body.num_stables = root_stables.len;
    var sc = std.mem.zeroes(c.MVMSerializationContext);
    sc.body = &sc_body;

    // The run stubbed objects 1 and 3 and STable 1; object 0 and STable 0
    // are of a run that returned, object 2 is a repossession's. An index
    // behind the end of the slots is left alone.
    const reader = newReader();
    reader.root.sc = &sc;
    const stubbed_object_slots = [_]c.MVMuint32{ 1, 3, 9 };
    reader.run_stubbed_objects.indexes = @ptrCast(@alignCast(c.MVM_malloc(work_list_bytes)));
    reader.run_stubbed_objects.alloc_indexes = 128;
    for (stubbed_object_slots, 0..) |slot, i| reader.run_stubbed_objects.indexes[i] = slot;
    reader.run_stubbed_objects.num_indexes = stubbed_object_slots.len;
    reader.run_stubbed_stables.indexes = @ptrCast(@alignCast(c.MVM_malloc(work_list_bytes)));
    reader.run_stubbed_stables.alloc_indexes = 128;
    reader.run_stubbed_stables.indexes[0] = 1;
    reader.run_stubbed_stables.num_indexes = 1;
    // The code list: two static code objects, a closure of a run that
    // returned (slot 2) and one of this run (slot 3), and an index behind
    // the end, which is left alone.
    const codes_list: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    const code_slots = [_]*c.MVMObject{ boot_types.BOOTCode, boot_types.BOOTCode, earlier_object, stubbed_object };
    for (code_slots) |code_slot| c.MVM_repr_push_o(tc, codes_list, code_slot);
    sc_body.root_codes = codes_list;
    reader.codes_list = codes_list;
    reader.num_static_codes = 2;
    const stored_closure_slots = [_]c.MVMuint32{ 3, 7 };
    reader.run_stored_closures.indexes = @ptrCast(@alignCast(c.MVM_malloc(work_list_bytes)));
    reader.run_stored_closures.alloc_indexes = 128;
    for (stored_closure_slots, 0..) |slot, i| reader.run_stored_closures.indexes[i] = slot;
    reader.run_stored_closures.num_indexes = stored_closure_slots.len;
    sc_body.sr = reader;

    var demand: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &demand, &sc_body, reader, false);
    reader.working = 1;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expect(sc_body.sr == null);
    try expect(root_objects[0] == earlier_object);
    try expect(root_objects[1] == null);
    try expect(root_objects[2] == repossessed_object);
    try expect(root_objects[3] == null);
    try expect(root_stables[0] == earlier_object.st);
    try expect(root_stables[1] == null);
    try expectEqual(@as(u64, code_slots.len), c.MVM_repr_elems(tc, codes_list));
    try expect(c.MVM_repr_at_pos_o(tc, codes_list, 0) == boot_types.BOOTCode);
    try expect(c.MVM_repr_at_pos_o(tc, codes_list, 1) == boot_types.BOOTCode);
    try expect(c.MVM_repr_at_pos_o(tc, codes_list, 2) == earlier_object);
    const emptied = c.MVM_repr_at_pos_o(tc, codes_list, 3);
    try expect(emptied == null or emptied == instance.*.VMNull);
    c.MVM_alloc_safepoint(tc);
}

test "without an entry the unwinder changes nothing" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    try expect(tc.serialization_reader_entries == null);
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const allocate_in_gen2_before = tc.allocate_in_gen2;
    c.MVM_serialization_unwind_reader_entries(tc);
    try expectEqual(allocate_in_gen2_before, tc.allocate_in_gen2);
    try expect(tc.serialization_reader_entries == null);
}
