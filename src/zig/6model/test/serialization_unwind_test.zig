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
//! deserialization has freed.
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
    // lists (A's once: the inner entry removed it, the outer found it gone).
    try expect(body_of_a.sr == null);
    try expect(body_of_b.sr == null);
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
