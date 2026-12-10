//! A test of MVMHash's `deserialize` (src/6model/reprs/MVMHash.c) on a
//! booted VM: the keys it reads are stored through the write barrier, as
//! the values are. The reader allocates in the old generation, so a hash it
//! reads is old. A key comes from the reader's string heap, and a caller of
//! `nqp::deserialize` can hand it a heap of strings it has just made, which
//! are young (nqp's t/serialization does). Stored without the barrier, the
//! old hash then points at a young string that no remembered set lists, and
//! the next nursery collection moves the string and leaves the hash's key
//! stale; a full collection follows the stale key and panics. OB197, traces
//! llm/bench/cfix-open-bugs.md; the record is traces
//! llm/bench/kb-final-fixes.md. MVMHash is C in every `-Dzig-reprs`
//! selection, so the test calls the linked library's table.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const support = @import("serialization_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;

/// The version of the serialization format (CURRENT_VERSION of
/// serialization.c).
const format_version = 24;

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

fn bodyOf(object: *Object) *anyopaque {
    return @ptrCast(@as([*]u8, @ptrCast(object)) + @sizeOf(c.MVMObject));
}

fn isOld(header: *const c.MVMCollectable) bool {
    return header.flags2 & c.MVM_CF_SECOND_GEN != 0;
}

test "a hash read with a young key is put on the remembered set (OB197)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boot_types = &tc.instance.*.boot_types;
    const hash_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_MVMHash);

    // The key: a string made outside the reader, in the nursery, as a
    // caller of nqp::deserialize makes the strings of its heap.
    const key: *c.MVMString = vmString(tc, "kb-ob197-key");
    try expect(!isOld(&key.common.header));

    // The hash's row: one entry, the key and a null value (so that the
    // value's barrier cannot remember the hash in the key's place).
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "kb-ob197-hash-key"))));
    var grow: support.GrowBuffer = undefined;
    grow.init();
    defer grow.deinit();
    grow.writer.root.version = format_version;
    grow.writer.root.sc = sc;
    grow.writer.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    c.MVM_repr_push_s(tc, grow.writer.root.string_heap, null);
    grow.writer.seen_strings = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    // The key is entry 1 of the heap already, as p6str_test.zig enters its
    // known strings: a new entry's index would be boxed with the current
    // HLL's integer type, and the test runs no frame.
    c.MVM_repr_push_s(tc, grow.writer.root.string_heap, key);
    c.MVM_repr_bind_key_o(tc, grow.writer.seen_strings, key, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1));
    c.MVM_serialization_write_int(tc, &grow.writer, 1);
    c.MVM_serialization_write_str(tc, &grow.writer, key);
    c.MVM_serialization_write_ref(tc, &grow.writer, null);

    // The hash, allocated in the old generation as the reader allocates
    // it, and its row read as the reader reads it, with the writer's heap.
    const hash: *Object = hash_ops.*.allocate.?(tc, boot_types.BOOTHash.*.st);
    try expect(isOld(&hash.header));
    try expect(hash.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST == 0);
    var one_buffer: support.OneBuffer = undefined;
    one_buffer.init(grow.written());
    one_buffer.reader.root.version = format_version;
    one_buffer.reader.root.sc = sc;
    one_buffer.reader.root.string_heap = grow.writer.root.string_heap;
    hash_ops.*.deserialize.?(tc, hash.st, hash, bodyOf(hash), &one_buffer.reader);

    try expectEqual(@as(u64, 1), c.MVM_repr_elems(tc, hash));
    try expectEqual(@as(c.MVMint64, 1), c.MVM_repr_exists_key(tc, hash, key));
    try expect(!isOld(&key.common.header));
    // The write barrier put the old hash on the remembered set.
    try expect(hash.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST != 0);
}
