//! Tests of P6bigint's box functions (src/6model/reprs/P6bigint.c) on a
//! booted VM, for three entries of the P6opaque campaign's gate (traces
//! llm/bench/po-evidence.md section 4):
//!
//! - OB237: `set_uint` keeps 2**31-1 as a small integer, as `set_int` and
//!   the fast box of an unsigned value do, and makes a big integer of 2**31.
//! - OB234: a write over a body that holds a big integer frees the held
//!   mp_int at once (the author's ruling): nothing is put on the list of
//!   what is freed at a safe point and the nursery's limit stays where it
//!   was. That the mp_int is freed, and once, is what the ASan row and the
//!   probe of the gate show; here it is that nothing waits.
//! - OB238: a body is written as one word and read as one. After each
//!   write the eight bytes are a whole small integer or a whole pointer
//!   (nothing of a pointer is left beside the flag), the one load of the
//!   Zig readers answers what the fields say, and the getters that a caller
//!   reaches after it found a big integer answer for a small one too.
//!   That the store is one store is not something a row here can show: a
//!   second thread that watched the word did not catch a writer made to
//!   store the flag and the value apart, in 600,000 writes (the two stores
//!   are adjacent), so no such row is kept.
//!
//! P6bigint.c is C in every `-Dzig-reprs` selection.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const layout = @import("../reprs/p6opaque/layout.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// A new object of a new P6bigint type, its STable's REPR and its body.
const Boxed = struct {
    ops: *const c.MVMREPROps,
    object: *c.MVMObject,
    body: *c.MVMP6bigintBody,

    fn make(tc: *c.MVMThreadContext) Boxed {
        const ops: *const c.MVMREPROps = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6bigint);
        const big_type: *c.MVMObject = ops.type_object_for.?(tc, null);
        const object: *c.MVMObject = c.MVM_repr_alloc_init(tc, big_type);
        return .{ .ops = ops, .object = object, .body = &@as(*c.MVMP6bigint, @ptrCast(@alignCast(object))).body };
    }
    fn setInt(boxed: Boxed, tc: *c.MVMThreadContext, value: i64) void {
        boxed.ops.box_funcs.set_int.?(tc, boxed.object.st, boxed.object, boxed.body, value);
    }
    fn setUint(boxed: Boxed, tc: *c.MVMThreadContext, value: u64) void {
        boxed.ops.box_funcs.set_uint.?(tc, boxed.object.st, boxed.object, boxed.body, value);
    }
    fn getInt(boxed: Boxed, tc: *c.MVMThreadContext) i64 {
        return boxed.ops.box_funcs.get_int.?(tc, boxed.object.st, boxed.object, boxed.body);
    }
    fn getUint(boxed: Boxed, tc: *c.MVMThreadContext) u64 {
        return boxed.ops.box_funcs.get_uint.?(tc, boxed.object.st, boxed.object, boxed.body);
    }
    fn copyFrom(boxed: Boxed, tc: *c.MVMThreadContext, source: Boxed) void {
        boxed.ops.copy_to.?(tc, source.object.st, source.body, boxed.object, boxed.body);
    }
    /// `!MVM_BIGINT_IS_BIG(body)` (P6bigint.h).
    fn isSmall(boxed: Boxed) bool {
        return boxed.body.u.smallint.flag == c.MVM_BIGINT_32_FLAG;
    }
    /// The body's eight bytes as they lie.
    fn bytes(boxed: Boxed) [8]u8 {
        return @as(*const [8]u8, @ptrCast(boxed.body)).*;
    }
};

/// The eight bytes of a body that holds the small integer `value`.
fn smallBytes(value: i32) [8]u8 {
    var body: c.MVMP6bigintBody = undefined;
    body.u.smallint.flag = c.MVM_BIGINT_32_FLAG;
    body.u.smallint.value = value;
    return @as(*const [8]u8, @ptrCast(&body)).*;
}

test "set_uint keeps 2**31-1 as a small integer, as set_int does (OB237)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boxed: Boxed = .make(tc);

    boxed.setUint(tc, 2147483647);
    try expect(boxed.isSmall());
    try expectEqual(@as(i32, 2147483647), boxed.body.u.smallint.value);
    try expectEqual(@as(u64, 2147483647), boxed.getUint(tc));

    boxed.setUint(tc, 2147483648);
    try expect(!boxed.isSmall());
    try expectEqual(@as(u64, 2147483648), boxed.getUint(tc));

    // set_int has the same bound.
    boxed.setInt(tc, 2147483647);
    try expect(boxed.isSmall());
    try expectEqual(@as(i64, 2147483647), boxed.getInt(tc));
    boxed.setInt(tc, 2147483648);
    try expect(!boxed.isSmall());
    try expectEqual(@as(i64, 2147483648), boxed.getInt(tc));
}

test "a write over a big integer leaves nothing to wait for a safe point (OB234)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boxed: Boxed = .make(tc);
    const source: Boxed = .make(tc);
    const first_value: i64 = 1 << 40;

    const list_at_start = instance.*.free_at_safepoint;
    const limit_at_start = @intFromPtr(tc.nursery_alloc_limit);

    // Big over small, big over big, small over big, by set_int.
    boxed.setInt(tc, first_value);
    try expect(!boxed.isSmall());
    boxed.setInt(tc, first_value + 1);
    try expect(!boxed.isSmall());
    try expectEqual(first_value + 1, boxed.getInt(tc));
    boxed.setInt(tc, -3);
    try expect(boxed.isSmall());
    try expectEqual(@as(i64, -3), boxed.getInt(tc));

    // The same by set_uint.
    boxed.setUint(tc, 1 << 50);
    boxed.setUint(tc, (1 << 50) + 1);
    try expectEqual(@as(u64, (1 << 50) + 1), boxed.getUint(tc));
    boxed.setUint(tc, 7);
    try expect(boxed.isSmall());

    // And by copy_to: a big integer over a big one is a copy of its own,
    // a small one over a big one is the small one.
    source.setInt(tc, first_value + 2);
    boxed.setInt(tc, first_value);
    boxed.copyFrom(tc, source);
    try expect(!boxed.isSmall());
    try expect(boxed.body.u.bigint != source.body.u.bigint);
    try expectEqual(first_value + 2, boxed.getInt(tc));
    source.setInt(tc, 11);
    boxed.copyFrom(tc, source);
    try expect(boxed.isSmall());
    try expectEqual(@as(i64, 11), boxed.getInt(tc));
    try expectEqual(@as(i64, 11), source.getInt(tc));

    // Nothing waits, and the nursery has the room it had.
    try expect(instance.*.free_at_safepoint == list_at_start);
    try expectEqual(limit_at_start, @intFromPtr(tc.nursery_alloc_limit));
}

test "a body is a whole small integer or a whole pointer after each write (OB238)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boxed: Boxed = .make(tc);
    const source: Boxed = .make(tc);

    // A new object's body is the small integer 0.
    try expectEqual(smallBytes(0), boxed.bytes());

    // Small over small, small over big (both halves are the new value's:
    // nothing of the pointer is left beside the flag), by each writer.
    boxed.setInt(tc, -2147483648);
    try expectEqual(smallBytes(-2147483648), boxed.bytes());
    boxed.setInt(tc, 1 << 40);
    boxed.setInt(tc, 0x1234_5678);
    try expectEqual(smallBytes(0x1234_5678), boxed.bytes());
    boxed.setUint(tc, 1 << 63);
    boxed.setUint(tc, 2147483647);
    try expectEqual(smallBytes(2147483647), boxed.bytes());
    source.setInt(tc, -1);
    boxed.setInt(tc, -(1 << 62));
    boxed.copyFrom(tc, source);
    try expectEqual(smallBytes(-1), boxed.bytes());

    // What the one load reads is what the fields say, small and big.
    const held_small = layout.loadBigIntegerBody(boxed.body);
    try expectEqual(@as(u32, c.MVM_BIGINT_32_FLAG), held_small.u.smallint.flag);
    try expectEqual(@as(i32, -1), held_small.u.smallint.value);
    boxed.setInt(tc, 1 << 40);
    const held_big = layout.loadBigIntegerBody(boxed.body);
    try expect(held_big.u.smallint.flag != c.MVM_BIGINT_32_FLAG);
    try expect(held_big.u.bigint == boxed.body.u.bigint);
    try expectEqual(@as(c_int, 41), c.mp_count_bits(held_big.u.bigint));

    // The getters that a caller reaches after it found a big integer answer
    // for a small one too: they read the body themselves, once.
    boxed.setInt(tc, -5);
    try expectEqual(@as(i64, -5), c.MVM_p6bigint_get_int64(tc, boxed.body));
    try expectEqual(@as(u64, @bitCast(@as(i64, -5))), c.MVM_p6bigint_get_uint64(tc, boxed.body));
    boxed.setUint(tc, 1 << 63);
    try expectEqual(@as(u64, 1 << 63), c.MVM_p6bigint_get_uint64(tc, boxed.body));
}
