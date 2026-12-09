//! Tests of the `MVM_repr_*` functions of src/6model/reprconv.c on a booted
//! VM, for two entries of Task 5 of "the other known bugs" (traces
//! llm/bench/kb-spesh.md):
//!
//! - OB23 and OB117: the positional and associative functions that
//!   JIT-compiled code calls for an op whose operand is not known to be
//!   concrete refuse a type object with the interpreter's text for the op
//!   ("<op> requires a concrete object (got a <type> type object
//!   instead)"), before they call the REPR, whose function reads the body
//!   of the object it is given. `MVM_repr_at_pos_o` and `MVM_repr_at_key_o`
//!   hand a type object back as null, as the interpreter's ops do.
//! - D9: `MVM_repr_box_uint` gives the int cache's object for 0 to 14, the
//!   same object `MVM_repr_box_int` gives for the value, and tests the value
//!   as unsigned (2**64-1 is not the cached -1).
//! - OB182 (the last wave): `MVM_coerce_u_s` (src/core/coerce.c), which the
//!   interpreter's, the JIT's and the specialiser's `coerce_us` call, gives
//!   the unsigned decimal form (2**64-1 is not "-1"), cached or not.
//!
//! What throws runs in a forked child (`childRun` of p6int_test.zig).
//! reprconv.c is C in every `-Dzig-reprs` selection; the array type's REPR
//! is the Zig VMArray when the selection has it.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;

const childRun = int_test.childRun;

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

/// Each function OB23 (and OB117, `at_key_u`) puts the check into, by the
/// name of the interpreter's op that the message names.
const Checked = enum {
    atpos_i,
    atpos_n,
    atpos_s,
    atpos_u,
    bindpos_i,
    bindpos_n,
    bindpos_s,
    bindpos_o,
    bindpos_u,
    push_i,
    push_n,
    push_s,
    push_o,
    pop_i,
    pop_n,
    pop_s,
    pop_o,
    shift_i,
    shift_n,
    shift_s,
    shift_o,
    unshift_i,
    unshift_n,
    unshift_s,
    unshift_o,
    splice,
    setelemspos,
    existspos,
    elems,
    atkey_i,
    atkey_n,
    atkey_s,
    atkey_u,
    bindkey_i,
    bindkey_n,
    bindkey_s,
    bindkey_o,
    existskey,
    deletekey,

    /// The associative ones are given the BOOTHash type object, the others
    /// the BOOTIntArray one.
    fn isAssociative(checked: Checked) bool {
        return switch (checked) {
            .atkey_i, .atkey_n, .atkey_s, .atkey_u, .bindkey_i, .bindkey_n, .bindkey_s, .bindkey_o, .existskey, .deletekey => true,
            else => false,
        };
    }
};

/// In a child: the function of `checked` called on a type object.
fn callOnTypeObject(tc: *c.MVMThreadContext, checked: Checked) void {
    const boot_types = &tc.instance.*.boot_types;
    const type_object: *Object = if (checked.isAssociative()) boot_types.BOOTHash else boot_types.BOOTIntArray;
    const key = vmString(tc, "key");
    const value_string = vmString(tc, "value");
    const value_object = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 20);
    switch (checked) {
        .atpos_i => _ = c.MVM_repr_at_pos_i(tc, type_object, 0),
        .atpos_n => _ = c.MVM_repr_at_pos_n(tc, type_object, 0),
        .atpos_s => _ = c.MVM_repr_at_pos_s(tc, type_object, 0),
        .atpos_u => _ = c.MVM_repr_at_pos_u(tc, type_object, 0),
        .bindpos_i => c.MVM_repr_bind_pos_i(tc, type_object, 0, 1),
        .bindpos_n => c.MVM_repr_bind_pos_n(tc, type_object, 0, 1.5),
        .bindpos_s => c.MVM_repr_bind_pos_s(tc, type_object, 0, value_string),
        .bindpos_o => c.MVM_repr_bind_pos_o(tc, type_object, 0, value_object),
        .bindpos_u => c.MVM_repr_bind_pos_u(tc, type_object, 0, 1),
        .push_i => c.MVM_repr_push_i(tc, type_object, 1),
        .push_n => c.MVM_repr_push_n(tc, type_object, 1.5),
        .push_s => c.MVM_repr_push_s(tc, type_object, value_string),
        .push_o => c.MVM_repr_push_o(tc, type_object, value_object),
        .pop_i => _ = c.MVM_repr_pop_i(tc, type_object),
        .pop_n => _ = c.MVM_repr_pop_n(tc, type_object),
        .pop_s => _ = c.MVM_repr_pop_s(tc, type_object),
        .pop_o => _ = c.MVM_repr_pop_o(tc, type_object),
        .shift_i => _ = c.MVM_repr_shift_i(tc, type_object),
        .shift_n => _ = c.MVM_repr_shift_n(tc, type_object),
        .shift_s => _ = c.MVM_repr_shift_s(tc, type_object),
        .shift_o => _ = c.MVM_repr_shift_o(tc, type_object),
        .unshift_i => c.MVM_repr_unshift_i(tc, type_object, 1),
        .unshift_n => c.MVM_repr_unshift_n(tc, type_object, 1.5),
        .unshift_s => c.MVM_repr_unshift_s(tc, type_object, value_string),
        .unshift_o => c.MVM_repr_unshift_o(tc, type_object, value_object),
        .splice => c.MVM_repr_pos_splice(tc, type_object, c.MVM_repr_alloc_init(tc, boot_types.BOOTIntArray), 0, 0),
        .setelemspos => c.MVM_repr_pos_set_elems(tc, type_object, 4),
        .existspos => _ = c.MVM_repr_exists_pos(tc, type_object, 0),
        .elems => _ = c.MVM_repr_elems(tc, type_object),
        .atkey_i => _ = c.MVM_repr_at_key_i(tc, type_object, key),
        .atkey_n => _ = c.MVM_repr_at_key_n(tc, type_object, key),
        .atkey_s => _ = c.MVM_repr_at_key_s(tc, type_object, key),
        .atkey_u => _ = c.MVM_repr_at_key_u(tc, type_object, key),
        .bindkey_i => c.MVM_repr_bind_key_i(tc, type_object, key, 1),
        .bindkey_n => c.MVM_repr_bind_key_n(tc, type_object, key, 1.5),
        .bindkey_s => c.MVM_repr_bind_key_s(tc, type_object, key, value_string),
        .bindkey_o => c.MVM_repr_bind_key_o(tc, type_object, key, value_object),
        .existskey => _ = c.MVM_repr_exists_key(tc, type_object, key),
        .deletekey => c.MVM_repr_delete_key(tc, type_object, key),
    }
}

test "the positional and associative functions refuse a type object with the op's text" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var message_buffer: [256]u8 = undefined;
    for (std.enums.values(Checked)) |checked| {
        errdefer std.debug.print("function of {s}\n", .{@tagName(checked)});
        const type_name = if (checked.isAssociative()) "BOOTHash" else "BOOTIntArray";
        const message = std.fmt.bufPrint(&message_buffer, "{s} requires a concrete object (got a {s} type object instead)", .{ @tagName(checked), type_name }) catch unreachable;
        const result = try childRun(callOnTypeObject, .{ tc, checked });
        try result.expectThrew(message);
    }
}

test "at_pos_o and at_key_o hand a type object back as null" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boot_types = &tc.instance.*.boot_types;

    try expectEqual(tc.instance.*.VMNull, c.MVM_repr_at_pos_o(tc, boot_types.BOOTArray, 0));
    try expectEqual(tc.instance.*.VMNull, c.MVM_repr_at_key_o(tc, boot_types.BOOTHash, vmString(tc, "key")));
}

test "box_uint shares the int cache's object for 0 to 14, tested as unsigned" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const int_type: *Object = tc.instance.*.boot_types.BOOTInt;

    // 0 to 14: one object, the one box_int gives.
    for (0..15) |value| {
        errdefer std.debug.print("value {d}\n", .{value});
        const first = c.MVM_repr_box_uint(tc, int_type, value);
        const second = c.MVM_repr_box_uint(tc, int_type, value);
        try expectEqual(first, second);
        try expectEqual(c.MVM_repr_box_int(tc, int_type, @intCast(value)), first);
        try expectEqual(@as(u64, value), c.MVM_repr_get_uint(tc, first));
    }

    // 15: a new object each time.
    try expect(c.MVM_repr_box_uint(tc, int_type, 15) != c.MVM_repr_box_uint(tc, int_type, 15));

    // 2**64-1 is not the cached -1 (whose bits it has), and keeps its value.
    const all_ones: u64 = std.math.maxInt(u64);
    const boxed_all_ones = c.MVM_repr_box_uint(tc, int_type, all_ones);
    try expect(boxed_all_ones != c.MVM_repr_box_int(tc, int_type, -1));
    try expectEqual(all_ones, c.MVM_repr_get_uint(tc, boxed_all_ones));
}

test "coerce_u_s gives the unsigned decimal form" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Case = struct { value: u64, text: []const u8 };
    const cases = [_]Case{
        .{ .value = std.math.maxInt(u64), .text = "18446744073709551615" },
        .{ .value = @as(u64, 1) << 63, .text = "9223372036854775808" },
        .{ .value = (@as(u64, 1) << 63) - 1, .text = "9223372036854775807" },
        .{ .value = 0, .text = "0" },
        .{ .value = 5, .text = "5" },
        .{ .value = 12345678, .text = "12345678" },
        .{ .value = 123456789, .text = "123456789" },
    };
    // Twice: the second round of the small values reads the int cache.
    for (0..2) |round| {
        for (cases) |case| {
            errdefer std.debug.print("round {d}, value {d}\n", .{ round, case.value });
            const string = c.MVM_coerce_u_s(tc, case.value);
            const encoded = c.MVM_string_utf8_encode_C_string(tc, string);
            defer c.MVM_free(encoded);
            try std.testing.expectEqualStrings(case.text, std.mem.span(encoded));
        }
    }
}
