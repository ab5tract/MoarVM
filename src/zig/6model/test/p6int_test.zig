//! Tests of the P6int REPR on a booted VM. The types are made and composed
//! by the linked library (`type_object_for`, `MVM_repr_compose`), whose
//! P6int is the C file or, when `-Dzig-reprs` selects it, the Zig one, so
//! what is asserted here holds for whichever is linked: the C's answers
//! were recorded first and the Zig REPR is held to the same lines.
//! In-process only paths that do not throw are tested (a throw longjmps out
//! of the test); the differential programs of tools/bench/repr cover the
//! throws.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;

/// A new P6int type from the linked library, as `nqp::newtype(nqp::null(),
/// 'P6int')` makes one: 64 bits, signed, until composed.
fn newIntType(tc: *c.MVMThreadContext) *Object {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null);
}

/// Composes `int_type` with `{ integer => { bits => B, unsigned => U } }`,
/// each of the two inner keys only when given, through the linked library's
/// `compose`. Only for values the REPR accepts: a refused width throws.
/// The caller has set the gen2 default, so nothing made here moves.
fn composeInteger(tc: *c.MVMThreadContext, int_type: *Object, bits: ?i64, unsigned: ?i64) void {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    if (bits) |bits_value|
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits_value));
    if (unsigned) |unsigned_value|
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.unsigned_str, c.MVM_repr_box_int(tc, boot_types.BOOTInt, unsigned_value));
    c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
    c.MVM_repr_compose(tc, int_type, info);
}

/// The linked library's storage spec of `int_type`.
fn storageSpecOf(tc: *c.MVMThreadContext, int_type: *Object) *const c.MVMStorageSpec {
    return int_type.st.*.REPR.*.get_storage_spec.?(tc, int_type.st);
}

test "MVMP6int_is_unsigned answers with the 16 bits the REPR data holds" {
    // The function's one caller is a native call with a P6int object in a
    // variadic position (nativecall.c, determine_type_from_arg), and its
    // answer changes nothing a program prints (OB34), so the differential
    // cannot hold it; this does. `unsigned` is narrowed to 16 bits in the
    // REPR data, which the function returns, and to 8 in the storage spec
    // (p6-differences.md C3), and it is sticky across composes (D3).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // Never composed, and composed without the key: signed.
    const fresh_type = newIntType(tc);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(fresh_type.st));
    const signed_type = newIntType(tc);
    composeInteger(tc, signed_type, 16, null);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(signed_type.st));
    try expectEqual(@as(u8, 0), storageSpecOf(tc, signed_type).is_unsigned);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_INT), storageSpecOf(tc, signed_type).boxed_primitive);

    // What compose was given, the answer, and what the storage spec says:
    // 256 is unsigned by the answer and by the boxed primitive while the
    // spec's 8-bit field reads 0; 65536 is 0 after the narrowing, a signed
    // type; -1 is -1 in 16 bits and 255 in 8.
    const Case = struct { given: i64, answer: i16, spec_is_unsigned: u8, boxed_primitive: u16 };
    const cases = [_]Case{
        .{ .given = 0, .answer = 0, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT },
        .{ .given = 1, .answer = 1, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 2, .answer = 2, .spec_is_unsigned = 2, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 255, .answer = 255, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 256, .answer = 256, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 257, .answer = 257, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 32767, .answer = 32767, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 32768, .answer = -32768, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = -1, .answer = -1, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 65536, .answer = 0, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT },
        .{ .given = 65537, .answer = 1, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
    };
    for (cases) |case| {
        for ([_]i64{ 8, 16, 32, 64 }) |bits| {
            const composed_type = newIntType(tc);
            composeInteger(tc, composed_type, bits, case.given);
            const spec = storageSpecOf(tc, composed_type);
            errdefer std.debug.print("unsigned => {d}, bits => {d}\n", .{ case.given, bits });
            try expectEqual(case.answer, c.MVMP6int_is_unsigned(composed_type.st));
            try expectEqual(case.spec_is_unsigned, spec.is_unsigned);
            try expectEqual(case.boxed_primitive, spec.boxed_primitive);
            try expectEqual(@as(u16, @intCast(bits)), spec.bits);
        }
    }

    // Sticky: a later compose without the key keeps the answer, one with
    // the key replaces it.
    const sticky_type = newIntType(tc);
    composeInteger(tc, sticky_type, 16, 256);
    composeInteger(tc, sticky_type, 32, null);
    try expectEqual(@as(i16, 256), c.MVMP6int_is_unsigned(sticky_type.st));
    composeInteger(tc, sticky_type, null, null);
    try expectEqual(@as(i16, 256), c.MVMP6int_is_unsigned(sticky_type.st));
    composeInteger(tc, sticky_type, 32, 0);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(sticky_type.st));
}
