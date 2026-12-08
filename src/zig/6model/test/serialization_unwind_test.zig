//! Tests of `MVM_serialization_unwind_reader_entries`
//! (src/6model/serialization.c), on a booted VM: what an exception puts
//! back for the entries into the serialization reader that it ends.
//!
//! The function that makes an entry's record (`enter_reader`) is static in
//! the C, so each test fills the records as that function does: what the
//! entry found, in the order of the calls. The reproductions
//! (traces llm/bench/ob-repro/KB2-repossession/run-part2.sh) show the
//! effect of one entry on a program. These tests hold what a program does
//! not show: two entries one inside the other, the lookup entry a demand
//! of an STable clears, and a reader that a failed deserialization has
//! freed.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// A read position as the reader holds one: a buffer, an offset into it
/// and its end, each behind a pointer.
const ReadPosition = struct {
    buffer: [*c]u8 = null,
    offset: c.MVMint32 = 0,
    end: [*c]u8 = null,

    fn pointReaderAt(read_position: *ReadPosition, reader: *c.MVMSerializationReader) void {
        reader.cur_read_buffer = &read_position.buffer;
        reader.cur_read_offset = &read_position.offset;
        reader.cur_read_end = &read_position.end;
    }
    fn isWhereReaderReads(read_position: *ReadPosition, reader: *const c.MVMSerializationReader) bool {
        return reader.cur_read_buffer == &read_position.buffer and
            reader.cur_read_offset == &read_position.offset and
            reader.cur_read_end == &read_position.end;
    }
};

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
    entry.saved_working = reader.working;
    entry.saved_cur_read_buffer = reader.cur_read_buffer;
    entry.saved_cur_read_offset = reader.cur_read_offset;
    entry.saved_cur_read_end = reader.cur_read_end;
    entry.cleared_param_intern_st_index = -1;
    entry.holds_sc_mutex = @intFromBool(holds_sc_mutex);
    entry.outer_entry = tc.serialization_reader_entries;
    tc.serialization_reader_entries = entry;
}

test "two entries, one inside the other: each gets back what it found, and the mutex is released" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var sc_mutex: [*c]c.MVMObject = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTReentrantMutex);
    const sc_mutex_root = moar.root(tc, &sc_mutex);
    defer sc_mutex_root.pop(tc);

    var lookup = [_]c.MVMuint32{ 11, 12, 13, 14 };
    var reader = std.mem.zeroes(c.MVMSerializationReader);
    var sc_body = std.mem.zeroes(c.MVMSerializationContextBody);
    sc_body.sr = &reader;
    sc_body.mutex = sc_mutex;
    sc_body.param_intern_st_lookup = &lookup;
    sc_body.num_param_intern_st_lookup = lookup.len;

    var position_before: ReadPosition = .{};
    var position_of_outer: ReadPosition = .{};
    var position_of_inner: ReadPosition = .{};
    position_before.pointReaderAt(&reader);
    const allocate_in_gen2_before = tc.allocate_in_gen2;
    const num_locks_before = tc.num_locks;

    // The outer entry, as MVM_serialization_deserialize: no mutex. It
    // raises both counts and reads somewhere.
    var outer_entry: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &outer_entry, &sc_body, &reader, false);
    tc.allocate_in_gen2 += 1;
    reader.working = 1;
    position_of_outer.pointReaderAt(&reader);

    // The inner entry, as a demand of an STable: with the mutex. It clears
    // a lookup entry, raises both counts and reads somewhere else.
    c.MVM_reentrantmutex_lock(tc, @ptrCast(sc_mutex));
    try expectEqual(num_locks_before + 1, tc.num_locks);
    var inner_entry: c.MVMSerializationReaderEntry = undefined;
    enterReader(tc, &inner_entry, &sc_body, &reader, true);
    inner_entry.cleared_param_intern_st_value = lookup[2];
    inner_entry.cleared_param_intern_st_index = 2;
    lookup[2] = 0;
    reader.working += 1;
    // By two: a function the reader calls raised the count as well and
    // threw before it lowered it.
    tc.allocate_in_gen2 += 2;
    position_of_inner.pointReaderAt(&reader);
    reader.current_object = sc_mutex;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expectEqual(allocate_in_gen2_before, tc.allocate_in_gen2);
    try expectEqual(@as(c.AO_t, 0), reader.working);
    try expect(position_before.isWhereReaderReads(&reader));
    try expect(reader.current_object == null);
    try expectEqual([_]c.MVMuint32{ 11, 12, 13, 14 }, lookup);
    try expectEqual(num_locks_before, tc.num_locks);
    // Released: the thread can take and release it once more, and holds
    // nothing afterwards.
    c.MVM_reentrantmutex_lock(tc, @ptrCast(sc_mutex));
    c.MVM_reentrantmutex_unlock(tc, @ptrCast(sc_mutex));
    try expectEqual(num_locks_before, tc.num_locks);
}

test "a reader that a failed deserialization took off its context is not written to" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var sc_mutex: [*c]c.MVMObject = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTReentrantMutex);
    const sc_mutex_root = moar.root(tc, &sc_mutex);
    defer sc_mutex_root.pop(tc);

    var lookup = [_]c.MVMuint32{ 21, 22 };
    var reader = std.mem.zeroes(c.MVMSerializationReader);
    var sc_body = std.mem.zeroes(c.MVMSerializationContextBody);
    sc_body.sr = &reader;
    sc_body.mutex = sc_mutex;
    sc_body.param_intern_st_lookup = &lookup;
    sc_body.num_param_intern_st_lookup = lookup.len;

    var position_before: ReadPosition = .{};
    var position_of_entry: ReadPosition = .{};
    position_before.pointReaderAt(&reader);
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
    position_of_entry.pointReaderAt(&reader);
    reader.current_object = sc_mutex;

    // fail_deserialize takes the reader off the context and frees it. The
    // block is kept here, so that a write to it shows.
    sc_body.sr = null;

    c.MVM_serialization_unwind_reader_entries(tc);

    try expect(tc.serialization_reader_entries == null);
    try expectEqual(allocate_in_gen2_before, tc.allocate_in_gen2);
    try expectEqual(num_locks_before, tc.num_locks);
    try expectEqual([_]c.MVMuint32{ 21, 22 }, lookup);
    // The reader as the entry left it.
    try expectEqual(@as(c.AO_t, 1), reader.working);
    try expect(position_of_entry.isWhereReaderReads(&reader));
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
