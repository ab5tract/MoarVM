//! Tests of the demands of src/6model/serialization.c
//! (`MVM_serialization_demand_object`, `_stable`, `_code`) for a
//! serialization context that has no reader, on a booted VM. A lookup
//! (`MVM_sc_get_object`, `_get_stable`, `_get_code`) sends an empty slot to
//! the demand. Without a reader nothing can fill the slot: the demand
//! throws, with the context's mutex released. Before, it read through the
//! null reader (OB72, traces llm/bench/cfix-open-bugs.md).
//!
//! What throws runs in a forked child (`childRun` of p6int_test.zig). The
//! reproductions (traces llm/bench/ob-repro/KB2-repossession/run-part2.sh,
//! rows `fresh` and `..., then the context's slots`) show the same on
//! programs, for a context made by the program and for one whose load
//! failed.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");

const childRun = int_test.childRun;
const childPrint = int_test.childPrint;

const context_handle = "kbe-a-context-that-was-never-read";
const context_description = "a context of the test";

/// Which lookup a child makes.
const SlotKind = enum { object, stable, code };

/// The thread whose locks a child reports when it exits.
var watched_tc: ?*c.MVMThreadContext = null;

fn reportLocksHeld() void {
    const tc = watched_tc orelse return;
    childPrint("locks held {d}\n", .{tc.num_locks});
}

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

/// In a child: a new context, without a reader, that holds something of
/// `slot_kind` in slot 2 (and so has three slots). Slot 2 is looked up,
/// then slot 1, which is empty.
fn lookUpEmptySlotInChild(tc: *c.MVMThreadContext, slot_kind: SlotKind, with_description: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, context_handle))));
    if (with_description) c.MVM_sc_set_description(tc, sc, vmString(tc, context_description));
    const stored: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    watched_tc = tc;
    int_test.child_exit_report = &reportLocksHeld;
    switch (slot_kind) {
        .object => {
            c.MVM_sc_set_object(tc, sc, 2, stored);
            childPrint("slot 2: {s}\n", .{if (c.MVM_sc_get_object(tc, sc, 2) == stored) "the object stored" else "another"});
            _ = c.MVM_sc_get_object(tc, sc, 1);
        },
        .stable => {
            c.MVM_sc_set_stable(tc, sc, 2, stored.st);
            childPrint("slot 2: {s}\n", .{if (c.MVM_sc_get_stable(tc, sc, 2) == stored.st) "the object stored" else "another"});
            _ = c.MVM_sc_get_stable(tc, sc, 1);
        },
        .code => {
            c.MVM_repr_bind_pos_o(tc, sc.body.*.root_codes, 2, stored);
            childPrint("slot 2: {s}\n", .{if (c.MVM_sc_get_code(tc, sc, 2) == stored) "the object stored" else "another"});
            _ = c.MVM_sc_get_code(tc, sc, 1);
        },
    }
}

test "an empty slot of a context without a reader is refused, with the mutex released" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { slot_kind: SlotKind, with_description: bool, message: []const u8 };
    const rest = ": the slot is empty and the context has no reader (a load of it failed, or nothing was stored there)";
    const rows = [_]Row{
        .{ .slot_kind = .object, .with_description = true, .message = "No object at index 1 of serialization context '" ++ context_description ++ "'" ++ rest },
        .{ .slot_kind = .stable, .with_description = true, .message = "No STable at index 1 of serialization context '" ++ context_description ++ "'" ++ rest },
        .{ .slot_kind = .code, .with_description = true, .message = "No code object at index 1 of serialization context '" ++ context_description ++ "'" ++ rest },
        // A context the program made has no description: it is named
        // <unknown>, as resolve_dependencies names one (the owner's ruling
        // E5, 2026-12-09), not by its handle.
        .{ .slot_kind = .object, .with_description = false, .message = "No object at index 1 of serialization context '<unknown>'" ++ rest },
        .{ .slot_kind = .stable, .with_description = false, .message = "No STable at index 1 of serialization context '<unknown>'" ++ rest },
        .{ .slot_kind = .code, .with_description = false, .message = "No code object at index 1 of serialization context '<unknown>'" ++ rest },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(lookUpEmptySlotInChild, .{ tc, row.slot_kind, row.with_description });
        try result.expectHas("slot 2: the object stored\n");
        try result.expectThrew(row.message);
        try result.expectHas("locks held 0\n");
    }
}
