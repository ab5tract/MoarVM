//! A test of NFA's `deserialize` (src/6model/reprs/NFA.c) on a booted VM:
//! the fates it reads are stored through the write barrier. The reader
//! allocates in the old generation, so an NFA it reads is old; the fates
//! are a reference, which can lead to an object a program put into a
//! context's slot itself (nqp::scsetobj) and which is still young. Stored
//! without the barrier, the old NFA then points at a young object that no
//! remembered set lists, and the next nursery collection moves the object
//! and leaves the NFA's pointer stale. OB122, traces
//! llm/bench/cfix-open-bugs.md; the record is traces llm/bench/kb-small.md.
//! NFA is C in every `-Dzig-reprs` selection, so the test calls the linked
//! library's table.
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

fn isOld(object: *Object) bool {
    return object.header.flags2 & c.MVM_CF_SECOND_GEN != 0;
}

test "an NFA read with young fates is put on the remembered set" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boot_types = &tc.instance.*.boot_types;
    const nfa_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_NFA);
    const opaque_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque);

    // The fates: an object made outside the reader, in the nursery, which
    // the writer puts into slot 0 of the context and the reader finds
    // there, as it finds an object a program put into a context.
    const fates: *Object = opaque_ops.*.type_object_for.?(tc, null);
    try expect(!isOld(fates));

    // The NFA's row: the fates, then no states.
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "kb6-nfa-fates"))));
    var grow: support.GrowBuffer = undefined;
    grow.init();
    defer grow.deinit();
    grow.writer.root.version = format_version;
    grow.writer.root.sc = sc;
    grow.writer.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    c.MVM_repr_push_s(tc, grow.writer.root.string_heap, null);
    grow.writer.seen_strings = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_serialization_write_ref(tc, &grow.writer, fates);
    c.MVM_serialization_write_int(tc, &grow.writer, 0);
    try expect(c.MVM_sc_get_object(tc, sc, 0) == fates);

    // The NFA, allocated in the old generation as the reader allocates it,
    // and its row read as the reader reads it.
    const nfa_type: *Object = nfa_ops.*.type_object_for.?(tc, null);
    const nfa: *Object = nfa_ops.*.allocate.?(tc, nfa_type.st);
    try expect(isOld(nfa));
    try expect(nfa.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST == 0);
    var one_buffer: support.OneBuffer = undefined;
    one_buffer.init(grow.written());
    one_buffer.reader.root.version = format_version;
    one_buffer.reader.root.sc = sc;
    nfa_ops.*.deserialize.?(tc, nfa_type.st, nfa, bodyOf(nfa), &one_buffer.reader);

    const body: *c.MVMNFABody = @ptrCast(@alignCast(bodyOf(nfa)));
    try expectEqual(fates, body.fates);
    try expect(!isOld(fates));
    // The write barrier put the old NFA on the remembered set.
    try expect(nfa.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST != 0);
}
