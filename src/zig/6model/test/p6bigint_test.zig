//! Tests of P6bigint's box functions (src/6model/reprs/P6bigint.c) on a
//! booted VM, for two entries of the P6opaque campaign's gate (traces
//! llm/bench/po-evidence.md section 4):
//!
//! - OB237: `set_uint` keeps 2**31-1 as a small integer, as `set_int` and
//!   the fast box of an unsigned value do, and makes a big integer of 2**31.
//! - OB234: a write over a body that holds a big integer gives the held
//!   mp_int to the list of what is freed at the next safe point, with the
//!   function that frees it and its digits, and takes its bytes off the
//!   room left in the nursery; the mp_int is whole until the safe point. A
//!   write over a small integer queues nothing.
//!
//! P6bigint.c is C in every `-Dzig-reprs` selection.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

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
    /// `!MVM_BIGINT_IS_BIG(body)` (P6bigint.h).
    fn isSmall(boxed: Boxed) bool {
        return boxed.body.u.smallint.flag == c.MVM_BIGINT_32_FLAG;
    }
};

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

test "a write over a big integer queues it for the next safe point and counts its bytes (OB234)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boxed: Boxed = .make(tc);
    const first_value: i64 = 1 << 40;

    // A small value over a small one: nothing is held, nothing is queued.
    const list_at_start = instance.*.free_at_safepoint;
    boxed.setInt(tc, 5);
    try expect(boxed.isSmall());
    try expect(instance.*.free_at_safepoint == list_at_start);

    // The first big value over a small one: nothing is queued.
    boxed.setInt(tc, first_value);
    try expect(!boxed.isSmall());
    const first_big_integer = boxed.body.u.bigint;
    try expect(instance.*.free_at_safepoint == list_at_start);

    // A big value over it: the first mp_int is queued with a function,
    // whole, and the nursery has less room.
    const limit_before = @intFromPtr(tc.nursery_alloc_limit);
    boxed.setInt(tc, first_value + 1);
    const second_big_integer = boxed.body.u.bigint;
    try expect(second_big_integer != first_big_integer);
    try expectEqual(first_value + 1, boxed.getInt(tc));
    const first_entry = instance.*.free_at_safepoint;
    try expect(first_entry != list_at_start);
    try expectEqual(@as(?*anyopaque, @ptrCast(first_big_integer)), first_entry.*.to_free);
    try expect(first_entry.*.free_function != null);
    try expect(first_entry.*.next == list_at_start);
    try expectEqual(@as(c_int, 41), c.mp_count_bits(first_big_integer));
    try expect(first_big_integer.*.dp != null);
    try expect(@intFromPtr(tc.nursery_alloc_limit) < limit_before);

    // A small value over the big one queues that one too.
    boxed.setInt(tc, -3);
    try expect(boxed.isSmall());
    try expectEqual(@as(i64, -3), boxed.getInt(tc));
    const second_entry = instance.*.free_at_safepoint;
    try expectEqual(@as(?*anyopaque, @ptrCast(second_big_integer)), second_entry.*.to_free);
    try expect(second_entry.*.free_function != null);
    try expect(second_entry.*.next == first_entry);

    // set_uint over a big integer does the same.
    boxed.setUint(tc, 1 << 50);
    const third_big_integer = boxed.body.u.bigint;
    try expect(instance.*.free_at_safepoint == second_entry);
    boxed.setUint(tc, (1 << 50) + 1);
    try expectEqual(@as(u64, (1 << 50) + 1), boxed.getUint(tc));
    const third_entry = instance.*.free_at_safepoint;
    try expectEqual(@as(?*anyopaque, @ptrCast(third_big_integer)), third_entry.*.to_free);
    try expect(third_entry.*.next == second_entry);

    // The safe point frees the three, each with its digits.
    c.MVM_alloc_safepoint(tc);
    try expect(instance.*.free_at_safepoint == null);
    try expectEqual(@as(u64, (1 << 50) + 1), boxed.getUint(tc));
}
