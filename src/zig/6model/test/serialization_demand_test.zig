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

// OB78 (traces llm/bench/cfix-open-bugs.md): a demand stubs the object or
// the STable in its slot before it reads it. When the read is refused, the
// stub stayed in the slot with no reader left, and a later lookup handed it
// back: a type object whose STable has no WHAT, which the interpreter used
// and the specialiser dereferenced. A refused read now empties the slots
// its run stubbed, and the later lookup is refused as for any empty slot.
//
// OB194: a demand of a closure puts the clone into the context's code list
// before it reads the rest of the closure's row (its name, its code object,
// its outer context). When that read was refused, the clone stayed in the
// list, and a lookup from another context's reader was handed it. The
// refused read now empties the code slots of the closures its run stored.

/// What a refused demand leaves in a context: the slots a child reports at
/// its exit.
var demanded_context: ?*c.MVMSerializationContext = null;
var stub_of_demand: enum { object, stable, code } = .object;

fn reportDemandedSlots() void {
    const sc = demanded_context orelse return;
    const body = sc.body;
    switch (stub_of_demand) {
        .object => childPrint("object slot 0: {s}; object slot 1: {s}\n", .{
            if (body.*.root_objects[0] == null) "empty" else "holds the stub",
            if (body.*.root_objects[1] != null) "kept" else "emptied",
        }),
        .stable => childPrint("STable slot 0: {s}; STable slot 1: {s}\n", .{
            if (body.*.root_stables[0] == null) "empty" else "holds the stub",
            if (body.*.root_stables[1] != null) "kept" else "emptied",
        }),
        .code => {
            const tc = watched_tc.?;
            const vm_null = tc.instance.*.VMNull;
            const closure_slot = c.MVM_repr_at_pos_o(tc, body.*.root_codes, 1);
            const static_slot = c.MVM_repr_at_pos_o(tc, body.*.root_codes, 0);
            childPrint("code slot 1: {s}; code slot 0: {s}\n", .{
                if (closure_slot == null or closure_slot == vm_null) "empty" else "holds the closure",
                if (static_slot != null and static_slot != vm_null) "kept" else "emptied",
            });
        },
    }
    childPrint("reader {s}; locks held {d}\n", .{ if (body.*.sr == null) "removed" else "kept", watched_tc.?.num_locks });
}

/// A little-endian 32-bit integer of a table row, as `read_int32` reads it.
fn putInt32(row: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, row[offset..][0..4], value, .little);
}

/// In a child: a context with a reader of its own whose one row of
/// `slot_kind` (slot 0) is refused once its stub is in the slot: an object
/// of the boot integer type whose body is past the end of the objects data,
/// or a P6int STable whose REPR data is past the end of the STables data.
/// Slot 1 holds what the program stored there. Slot 0 is demanded through a
/// lookup; the reader refuses it (`fail_deserialize`).
///
/// For `.code`: code slot 0 holds a static code object, and slot 1 is
/// closure 0, whose row names string 5 of a heap of one string. The demand
/// (a lookup of slot 1) clones the static code and puts the clone into slot
/// 1, then reads the closure's name, which is refused.
fn demandRefusedRowInChild(tc: *c.MVMThreadContext, slot_kind: SlotKind) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, context_handle))));
    c.MVM_sc_set_description(tc, sc, vmString(tc, context_description));
    const stored: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);

    // The tables: one row of each, and no data behind them.
    const objects_table = struct {
        var row: [8]u8 = @splat(0);
    };
    const stables_table = struct {
        var row: [12]u8 = @splat(0);
    };
    const no_data = struct {
        var bytes: [8]u8 = @splat(0);
    };
    const closures_table = struct {
        var row: [28]u8 = @splat(0);
    };
    const reader: *c.MVMSerializationReader = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMSerializationReader))));
    reader.root.sc = sc;
    reader.root.num_objects = 2;
    reader.root.num_stables = 1;
    // Object row 0: concrete, of STable 0 of this context (dependency 0),
    // its body at offset 0 of the objects data.
    putInt32(&objects_table.row, 0, 0x80000000);
    putInt32(&objects_table.row, 4, 0);
    reader.root.objects_table = &objects_table.row;
    reader.root.objects_data = &no_data.bytes;
    reader.objects_data_end = &no_data.bytes;
    // STable row 0: the REPR named by string 0 of the heap, its REPR data
    // at offset 0 of the STables data.
    putInt32(&stables_table.row, 0, 0);
    putInt32(&stables_table.row, 8, 0);
    reader.root.stables_table = &stables_table.row;
    reader.root.stables_data = &no_data.bytes;
    reader.stables_data_end = &no_data.bytes;
    reader.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    c.MVM_repr_push_s(tc, reader.root.string_heap, vmString(tc, "P6int"));

    watched_tc = tc;
    demanded_context = sc;
    int_test.child_exit_report = &reportDemandedSlots;
    switch (slot_kind) {
        .object => {
            stub_of_demand = .object;
            c.MVM_sc_set_object(tc, sc, 1, stored);
            c.MVM_sc_set_stable(tc, sc, 0, boot_types.BOOTInt.*.st);
            c.MVM_sc_set_stable(tc, sc, 1, stored.st);
            sc.body.*.sr = reader;
            _ = c.MVM_sc_get_object(tc, sc, 0);
        },
        .stable => {
            stub_of_demand = .stable;
            c.MVM_sc_set_object(tc, sc, 1, stored);
            c.MVM_sc_set_stable(tc, sc, 1, stored.st);
            sc.body.*.sr = reader;
            _ = c.MVM_sc_get_stable(tc, sc, 0);
        },
        .code => {
            stub_of_demand = .code;
            // Closure row 0: static code 0 of this context (dependency 0),
            // no outer context, no code object, its name string 5.
            putInt32(&closures_table.row, 24, 5);
            reader.root.closures_table = &closures_table.row;
            reader.root.num_closures = 1;
            const static_code: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTCode);
            c.MVM_repr_bind_pos_o(tc, sc.body.*.root_codes, 0, static_code);
            c.MVM_repr_pos_set_elems(tc, sc.body.*.root_codes, 2);
            reader.codes_list = sc.body.*.root_codes;
            reader.num_static_codes = 1;
            sc.body.*.sr = reader;
            _ = c.MVM_sc_get_code(tc, sc, 1);
        },
    }
}

test "a refused demand leaves no stub in its slot, nor its closure in the code list (OB78, OB194)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { slot_kind: SlotKind, message: []const u8, slots: []const u8 };
    const past_end = "Read past end of serialization data buffer";
    const rows = [_]Row{
        .{ .slot_kind = .object, .message = past_end, .slots = "object slot 0: empty; object slot 1: kept\n" },
        .{ .slot_kind = .stable, .message = past_end, .slots = "STable slot 0: empty; STable slot 1: kept\n" },
        // OB194: the closure the refused demand put into the code list. A
        // later lookup of slot 1 finds it empty, with no reader, and is
        // refused ("No code object at index 1 ...", the first test).
        .{ .slot_kind = .code, .message = "Attempt to read past end of string heap (index 5)", .slots = "code slot 1: empty; code slot 0: kept\n" },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(demandRefusedRowInChild, .{ tc, row.slot_kind });
        try result.expectThrew(row.message);
        try result.expectHas(row.slots);
        // The reader's own refusal removed the reader. The demand's mutex
        // is still held: with no handler the exception ends the child
        // before the unwinder runs (exceptions.c), which releases it.
        try result.expectHas("reader removed; locks held 1\n");
    }
}

// OB198 (traces llm/bench/cfix-open-bugs.md): `MVM_sc_disclaim` clears the
// context tag of each object, STable and code object of a context. It read
// the header of each object and STable slot without a check, so an empty
// slot (one never filled, or one a refused load emptied) crashed it; and it
// demanded each empty code slot, which a context without a reader refuses,
// so it threw partway through and left the context half disclaimed. An
// empty slot holds nothing to disclaim, and is now skipped.
//
// OB141: a disclaim drops the code list, and a second disclaim of the
// context read the NULL list and crashed (in `MVM_repr_elems`), as did a
// code lookup after a disclaim (OB199's code half). A disclaimed context
// is now disclaimed again without effect, and a code lookup is refused as
// one past the end of the list: the context has no codes left.

/// What a child does with the context after disclaiming it.
const AfterDisclaim = enum { nothing, disclaim_again, look_up_code };

/// In a child: a new context, without a reader, that holds something of
/// `slot_kind` in slot 2, its slots 0 and 1 empty, is disclaimed. The child
/// reports whether what slot 2 held is still tagged with the context, and
/// what the context is left with; then does `after_disclaim`.
fn disclaimEmptySlotsInChild(tc: *c.MVMThreadContext, slot_kind: SlotKind, after_disclaim: AfterDisclaim) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const opaque_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque);
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, context_handle))));
    c.MVM_sc_set_description(tc, sc, vmString(tc, context_description));
    const stored: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    const stored_type: *c.MVMObject = opaque_ops.*.type_object_for.?(tc, null);
    switch (slot_kind) {
        .object => {
            c.MVM_sc_set_object(tc, sc, 2, stored);
            c.MVM_sc_set_obj_sc(tc, stored, sc);
        },
        .stable => {
            c.MVM_sc_set_stable(tc, sc, 2, stored_type.st);
            c.MVM_sc_set_stable_sc(tc, stored_type.st, sc);
        },
        .code => {
            c.MVM_repr_bind_pos_o(tc, sc.body.*.root_codes, 2, stored);
            c.MVM_sc_set_obj_sc(tc, stored, sc);
        },
    }
    const tagged_before = switch (slot_kind) {
        .object, .code => c.MVM_sc_get_obj_sc(tc, stored) == sc,
        .stable => c.MVM_sc_get_stable_sc(tc, stored_type.st) == sc,
    };
    childPrint("slot 2 tagged: {s}\n", .{if (tagged_before) "yes" else "no"});
    c.MVM_sc_disclaim(tc, sc);
    const tagged_after = switch (slot_kind) {
        .object, .code => c.MVM_sc_get_obj_sc(tc, stored) != null,
        .stable => c.MVM_sc_get_stable_sc(tc, stored_type.st) != null,
    };
    childPrint("disclaimed: slot 2's tag {s}; objects {d}, STables {d}, code list {s}\n", .{
        if (tagged_after) "kept" else "cleared",
        sc.body.*.num_objects,
        sc.body.*.num_stables,
        if (sc.body.*.root_codes == null) "dropped" else "kept",
    });
    switch (after_disclaim) {
        .nothing => {},
        .disclaim_again => {
            c.MVM_sc_disclaim(tc, sc);
            childPrint("disclaimed again: objects {d}, STables {d}, code list {s}\n", .{
                sc.body.*.num_objects,
                sc.body.*.num_stables,
                if (sc.body.*.root_codes == null) "dropped" else "kept",
            });
        },
        .look_up_code => _ = c.MVM_sc_get_code(tc, sc, 2),
    }
}

test "a context without a reader is disclaimed past its empty slots (OB198)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { slot_kind: SlotKind, after_disclaim: AfterDisclaim };
    const rows = [_]Row{
        .{ .slot_kind = .object, .after_disclaim = .nothing },
        .{ .slot_kind = .stable, .after_disclaim = .nothing },
        .{ .slot_kind = .code, .after_disclaim = .nothing },
        // OB141: disclaimed twice.
        .{ .slot_kind = .code, .after_disclaim = .disclaim_again },
        // OB199's code half: a code lookup after the disclaim.
        .{ .slot_kind = .code, .after_disclaim = .look_up_code },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(disclaimEmptySlotsInChild, .{ tc, row.slot_kind, row.after_disclaim });
        try result.expectHas("slot 2 tagged: yes\n");
        try result.expectHas("disclaimed: slot 2's tag cleared; objects 0, STables 0, code list dropped\n");
        switch (row.after_disclaim) {
            .nothing => try result.expectReturned(),
            .disclaim_again => {
                try result.expectHas("disclaimed again: objects 0, STables 0, code list dropped\n");
                try result.expectReturned();
            },
            .look_up_code => try result.expectThrew("Probable version skew in pre-compiled '" ++ context_description ++ "' (cause: no code ref at index 2)"),
        }
    }
}

// OB81 (the author's rulings R6 and R23): a repossession gives an STable
// that has no REPR data the row's layout and, with it, the size of an
// object of that layout (exchange_with_read_aside_stable). An STable
// without REPR data can still have objects: a stub that the reader sized,
// and of which the reader stubbed objects (stub_object, which notes the
// type used). Those objects keep their size, and the row's layout of
// another size was installed over them. Such a row is now refused.

/// In a child: a P6opaque type `Held` of one reference attribute, in a
/// context of its own, is written into a second context as a repossession
/// of it, and an object of `Held` into a third context. `Held` is given
/// the size `held_size`, as a stub that the reader sized, and the third
/// context is read back: the reader stubs the object of `Held` with that
/// size (`held_size` is not below the row's size, so the object's read
/// stays inside it). `Held`'s REPR data is then taken away, as for a stub
/// whose REPR data is not read yet, and the second context is read back,
/// which repossesses `Held` with the row written. Prints the size of an
/// object of the row's layout, whether `Held` is noted used after its
/// object's read, and the size `Held` has after the repossession.
fn repossessOverUsedStubInChild(tc: *c.MVMThreadContext, held_size: u32) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const str_consts = &tc.instance.*.str_consts;

    // The writer boxes a string's heap index in the int box type of the
    // language of the running compilation unit; no interpreter runs here,
    // so the child gives a unit of its own.
    const comp_unit: *c.MVMCompUnit = @ptrCast(@alignCast(c.MVM_repr_alloc_init(tc, boot_types.BOOTCompUnit)));
    comp_unit.body.hll_config = c.MVM_hll_get_config_for(tc, vmString(tc, "ob81-test"));
    const current_comp_unit = struct {
        var unit: [*c]c.MVMCompUnit = null;
    };
    current_comp_unit.unit = comp_unit;
    tc.interp_cu = &current_comp_unit.unit;

    // Held: its own class key, one reference attribute.
    const held_type: *c.MVMObject = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque).*.type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, held_type, vmString(tc, "Held"));
    const held_st: *c.MVMSTable = held_type.st;
    held_st.HOW = tc.instance.*.KnowHOW;
    const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(vmString(tc, "$!a")));
    const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, attribute_list, attribute_info);
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, held_type);
    c.MVM_repr_push_o(tc, class_info, attribute_list);
    c.MVM_repr_push_o(tc, class_info, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_list, class_info);
    const compose_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, compose_info, str_consts.attribute, class_list);
    c.MVM_repr_compose(tc, held_type, compose_info);
    const row_size: u32 = held_st.size;

    // Held is STable 0 of its own context, and STable 0 of the second
    // context, which repossesses it.
    const held_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob81-test-held"))));
    c.MVM_sc_set_description(tc, held_sc, vmString(tc, "held"));
    c.MVM_sc_push_stable(tc, held_sc, held_st);
    c.MVM_sc_set_stable_sc(tc, held_st, held_sc);
    c.MVM_sc_set_idx_in_sc(&held_st.header, 0);

    // An object of Held is object 0 of the third context.
    const objects_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob81-test-objects"))));
    c.MVM_sc_set_description(tc, objects_sc, vmString(tc, "objects"));
    const held_object = c.MVM_repr_alloc_init(tc, held_type);
    c.MVM_sc_set_object(tc, objects_sc, 0, held_object);
    c.MVM_sc_set_obj_sc(tc, held_object, objects_sc);
    const objects_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    const objects_serialized: *c.MVMString = @ptrCast(c.MVM_serialization_serialize(tc, objects_sc, objects_heap, null));

    const written_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob81-test-written"))));
    c.MVM_sc_set_description(tc, written_sc, vmString(tc, "written"));
    c.MVM_sc_push_stable(tc, written_sc, held_st);
    c.MVM_sc_set_stable_sc(tc, held_st, written_sc);
    c.MVM_sc_set_idx_in_sc(&held_st.header, 0);
    c.MVM_repr_push_i(tc, written_sc.body.*.rep_indexes, (0 << 1) | 1);
    c.MVM_repr_push_o(tc, written_sc.body.*.rep_scs, @ptrCast(held_sc));
    const writer_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    const serialized: *c.MVMString = @ptrCast(c.MVM_serialization_serialize(tc, written_sc, writer_heap, null));

    // Held, owned by its own context again, becomes a stub sized
    // held_size, and the reader of the third context stubs its object
    // with that size.
    c.MVM_sc_set_stable_sc(tc, held_st, held_sc);
    c.MVM_sc_set_idx_in_sc(&held_st.header, 0);
    held_st.size = held_size;
    childPrint("row size {d}\n", .{row_size});
    const objects_read_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob81-test-objects-read"))));
    c.MVM_serialization_deserialize(tc, objects_read_sc, objects_heap, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), objects_serialized);
    const read_object = c.MVM_sc_get_object(tc, objects_read_sc, 0);
    childPrint("object of Held: {d} bytes; Held used: {s}\n", .{ read_object.*.header.size, if (held_st.type_has_been_used != 0) "yes" else "no" });

    // The stub's REPR data is not read yet.
    held_st.REPR_data = null;

    const read_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob81-test-read"))));
    c.MVM_serialization_deserialize(tc, read_sc, writer_heap, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), serialized);
    _ = c.MVM_sc_get_stable(tc, read_sc, 0);
    childPrint("held size {d}, REPR data {s}\n", .{ held_st.size, if (held_st.REPR_data == null) "none" else "the row's" });
}

test "a repossession of another size over a sized stub with objects is refused" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const refused = try childRun(repossessOverUsedStubInChild, .{ tc, 48 });
    try refused.expectHas("row size 40\n");
    try refused.expectHas("object of Held: 48 bytes; Held used: yes\n");
    try refused.expectThrew("Serialization error: the repossessed type Held already has objects of 48 bytes and the row needs 40.");
    // A stub of the row's size takes the row's layout, as before.
    const taken = try childRun(repossessOverUsedStubInChild, .{ tc, 40 });
    try taken.expectHas("object of Held: 40 bytes; Held used: yes\n");
    try taken.expectReturned();
    try taken.expectHas("held size 40, REPR data the row's\n");
}

// OB241 (traces llm/bench/cfix-open-bugs.md): an object repossession gives
// the object found in its slot the STable that the repossessing unit wrote
// for it, through the REPR's `change_type` when the two differ. Only
// P6opaque has that function, and `repossess` called the slot untested: an
// object of any other REPR was a call through a null pointer. No program
// changes the type of such an object (rebless tests the slot), so the two
// STables differ only when the row was written for another object than the
// one found: the owner was built again under the same handle and holds
// something else at the index. The row is now refused, before the object's
// body is cleared.
//
// OB243: `repossess` cleared whatever the slot held with the REPR's
// `gc_free`, which on a type object reads past it. The writer makes no row
// for a type object (the write barrier is hit for objects only), so a type
// object in the slot, or a type object's row over an object, is refused.

/// What the second context holds in its slot 0 when it is written.
const WrittenAtWrite = enum { an_array, a_type_object };

/// What the owner's slot holds when the repossessing context is read back.
const HeldAtRead = enum { what_was_written, an_array_of_the_type_written, an_array_of_another_type, a_boxed_integer, a_type_object };

/// The object a child reports when it exits, and the context whose read may
/// be refused.
var repossession_target: ?*c.MVMObject = null;
var repossession_target_is_boxed_integer = false;
var repossessing_context: ?*c.MVMSerializationContext = null;

fn reportRepossessionTarget() void {
    const tc = watched_tc orelse return;
    const target = repossession_target orelse return;
    const sc = repossessing_context orelse return;
    if (!moar.isConcrete(target))
        childPrint("target: a type object\n", .{})
    else if (repossession_target_is_boxed_integer)
        childPrint("target: the integer {d}\n", .{c.MVM_repr_get_int(tc, target)})
    else
        childPrint("target: {d} elements\n", .{c.MVM_repr_elems(tc, target)});
    childPrint("reader {s}\n", .{if (sc.body.*.sr == null) "removed" else "kept"});
}

/// The writer boxes a string's heap index in the int box type of the
/// language of the running compilation unit; no interpreter runs in a
/// child, so the child gives a unit of its own.
fn giveCompUnit(tc: *c.MVMThreadContext, language_name: [*:0]const u8) void {
    const comp_unit: *c.MVMCompUnit = @ptrCast(@alignCast(c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTCompUnit)));
    comp_unit.body.hll_config = c.MVM_hll_get_config_for(tc, vmString(tc, language_name));
    const current_comp_unit = struct {
        var unit: [*c]c.MVMCompUnit = null;
    };
    current_comp_unit.unit = comp_unit;
    tc.interp_cu = &current_comp_unit.unit;
}

/// A new context of `handle`, described as `description`.
fn newContext(tc: *c.MVMThreadContext, handle: [*:0]const u8, description: [*:0]const u8) *c.MVMSerializationContext {
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, handle))));
    c.MVM_sc_set_description(tc, sc, vmString(tc, description));
    return sc;
}

/// Makes `types` the STables 0, 1, ... of a context that is never written:
/// a row names an object's type by context and index.
fn ownTypes(tc: *c.MVMThreadContext, types_sc: *c.MVMSerializationContext, types: []const *c.MVMObject) void {
    for (types, 0..) |owned_type, stable_index| {
        c.MVM_sc_push_stable(tc, types_sc, owned_type.st);
        c.MVM_sc_set_stable_sc(tc, owned_type.st, types_sc);
        c.MVM_sc_set_idx_in_sc(&owned_type.st.*.header, @intCast(stable_index));
    }
}

/// Puts `object` at index 0 of `sc` and makes `sc` its context.
fn ownObject(tc: *c.MVMThreadContext, sc: *c.MVMSerializationContext, object: *c.MVMObject) void {
    c.MVM_sc_set_object(tc, sc, 0, object);
    c.MVM_sc_set_obj_sc(tc, object, sc);
    c.MVM_sc_set_idx_in_sc(&object.header, 0);
}

/// Makes `written_sc` repossess `object`, object 0 of `owner_sc`, as its own
/// object 0 (as the write barrier makes a repossession,
/// `MVM_sc_wb_hit_obj`), and writes `written_sc`.
fn writeRepossession(
    tc: *c.MVMThreadContext,
    owner_sc: *c.MVMSerializationContext,
    written_sc: *c.MVMSerializationContext,
    object: *c.MVMObject,
    writer_heap: *c.MVMObject,
) *c.MVMString {
    c.MVM_sc_set_object(tc, written_sc, 0, object);
    c.MVM_repr_push_i(tc, written_sc.body.*.rep_indexes, 0 << 1);
    c.MVM_repr_push_o(tc, written_sc.body.*.rep_scs, @ptrCast(owner_sc));
    c.MVM_sc_set_obj_sc(tc, object, written_sc);
    c.MVM_sc_set_idx_in_sc(&object.header, 0);
    return @ptrCast(c.MVM_serialization_serialize(tc, written_sc, writer_heap, null));
}

/// In a child: an array of the VMArray type `Original`, of two elements (or
/// the type's type object, for `.a_type_object`), is object 0 of an owner
/// context, and a second context is written as a repossession of it. Then
/// the owner's slot 0 is given what `held_at_read` says: what was written
/// (an array is given five elements first); another array of `Original`, of
/// three elements; an array of the VMArray type `Other`, of three elements;
/// a boxed integer 7 (P6int, a REPR without `gc_free`); or a type object of
/// `Original`. The second context is read back.
fn repossessObjectInChild(tc: *c.MVMThreadContext, written_at_write: WrittenAtWrite, held_at_read: HeldAtRead) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const array_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray);
    giveCompUnit(tc, "ob241-test");

    const original_type: *c.MVMObject = array_ops.*.type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, original_type, vmString(tc, "Original"));
    const other_type: *c.MVMObject = array_ops.*.type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, other_type, vmString(tc, "Other"));
    ownTypes(tc, newContext(tc, "ob241-test-types", "types"), &.{ original_type, other_type });

    // What is written is object 0 of the owner, and the second context
    // repossesses it.
    const owner_sc = newContext(tc, "ob241-test-owner", "owner");
    const written: *c.MVMObject = switch (written_at_write) {
        .an_array => c.MVM_repr_alloc_init(tc, original_type),
        .a_type_object => c.MVM_gc_allocate_type_object(tc, original_type.st),
    };
    if (written_at_write == .an_array) c.MVM_repr_pos_set_elems(tc, written, 2);
    ownObject(tc, owner_sc, written);
    const writer_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    const serialized = writeRepossession(tc, owner_sc, newContext(tc, "ob241-test-written", "written"), written, writer_heap);

    // What the owner holds at index 0 when the second context is read.
    const held: *c.MVMObject = switch (held_at_read) {
        .what_was_written => written,
        .an_array_of_the_type_written => c.MVM_repr_alloc_init(tc, original_type),
        .an_array_of_another_type => c.MVM_repr_alloc_init(tc, other_type),
        .a_boxed_integer => c.MVM_repr_box_int(tc, boot_types.BOOTInt, 7),
        .a_type_object => c.MVM_gc_allocate_type_object(tc, original_type.st),
    };
    switch (held_at_read) {
        .what_was_written => if (written_at_write == .an_array) c.MVM_repr_pos_set_elems(tc, held, 5),
        .an_array_of_the_type_written, .an_array_of_another_type => c.MVM_repr_pos_set_elems(tc, held, 3),
        .a_boxed_integer, .a_type_object => {},
    }
    ownObject(tc, owner_sc, held);

    const read_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob241-test-read"))));
    watched_tc = tc;
    repossession_target = held;
    repossession_target_is_boxed_integer = held_at_read == .a_boxed_integer;
    repossessing_context = read_sc;
    int_test.child_exit_report = &reportRepossessionTarget;
    c.MVM_serialization_deserialize(tc, read_sc, writer_heap, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), serialized);
    childPrint("read: slot 0 holds {s}, owned by {s}\n", .{
        if (c.MVM_sc_get_object(tc, read_sc, 0) == held) "the target" else "another object",
        if (c.MVM_sc_get_obj_sc(tc, held) == read_sc) "the context read" else "another context",
    });
}

const conflict_hint = "\n(Probable attempt to load a module that was compiled against another build of a module it depends on).";

test "an object repossession that needs another type from a REPR without change_type is refused (OB241)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    // The array written is repossessed in place: it takes the row's two
    // elements.
    const taken = try childRun(repossessObjectInChild, .{ tc, .an_array, .what_was_written });
    try taken.expectHas("read: slot 0 holds the target, owned by the context read\n");
    try taken.expectReturned();
    try taken.expectHas("target: 2 elements\n");

    // An object of another type whose REPR has no change_type: refused
    // (before: a call through the null slot). The object keeps what it
    // held; the refusal removed the reader.
    const other_array = try childRun(repossessObjectInChild, .{ tc, .an_array, .an_array_of_another_type });
    try other_array.expectThrew("Object type conflict detected during deserialization: repossession slot 0 gives an object of type Other (VMArray) the type Original, and that REPR cannot change type." ++ conflict_hint);
    try other_array.expectHas("target: 3 elements\n");
    try other_array.expectHas("reader removed\n");

    const boxed_integer = try childRun(repossessObjectInChild, .{ tc, .an_array, .a_boxed_integer });
    try boxed_integer.expectThrew("Object type conflict detected during deserialization: repossession slot 0 gives an object of type BOOTInt (P6int) the type Original, and that REPR cannot change type." ++ conflict_hint);
    try boxed_integer.expectHas("target: the integer 7\n");
    try boxed_integer.expectHas("reader removed\n");
}

test "an object repossession of or over a type object is refused (OB243)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const targets_type_object = "Object type conflict detected during deserialization: repossession slot 0 targets a type object (Original), and only an object can be repossessed." ++ conflict_hint;

    // An object's row over a type object of the row's own type (before:
    // gc_free of the type object, which reads past it).
    const over_type_object = try childRun(repossessObjectInChild, .{ tc, .an_array, .a_type_object });
    try over_type_object.expectThrew(targets_type_object);
    try over_type_object.expectHas("target: a type object\n");
    try over_type_object.expectHas("reader removed\n");

    // A type object's row over an object of the row's type (before: the
    // array was cleared and then read from the row's offset, where no data
    // of the row is). The array keeps its elements.
    const row_of_type_object = try childRun(repossessObjectInChild, .{ tc, .a_type_object, .an_array_of_the_type_written });
    try row_of_type_object.expectThrew("Object type conflict detected during deserialization: repossession slot 0 is the row of a type object and targets an object of type Original." ++ conflict_hint);
    try row_of_type_object.expectHas("target: 3 elements\n");
    try row_of_type_object.expectHas("reader removed\n");

    // A type object's row over the type object written: no type object is
    // repossessed.
    const type_object_written = try childRun(repossessObjectInChild, .{ tc, .a_type_object, .what_was_written });
    try type_object_written.expectThrew(targets_type_object);
    try type_object_written.expectHas("target: a type object\n");
    try type_object_written.expectHas("reader removed\n");
}

// OB242: `repossess` cleared the object in its slot and then called
// `change_type` for a row of another STable. P6opaque's `change_type`
// refuses a type the object cannot take, and the refused object was left
// with a zeroed body (for a flattened P6bigint, a big integer without its
// digits). `change_type` now runs before the clear, so a refused object
// keeps what it held.

/// The object whose attribute a child reports when it exits, the class and
/// name of the attribute, and what was bound to it.
var held_opaque: ?*c.MVMObject = null;
var held_opaque_type: ?*c.MVMObject = null;
var held_attribute_value: ?*c.MVMObject = null;

const opaque_attribute_name = "$!a";

fn reportHeldAttribute() void {
    const tc = watched_tc orelse return;
    const held = held_opaque orelse return;
    const attribute_value = c.MVM_repr_get_attr_o(tc, held, held_opaque_type.?, vmString(tc, opaque_attribute_name), c.MVM_NO_HINT);
    childPrint("attribute {s}: {s}\n", .{ opaque_attribute_name, if (attribute_value == held_attribute_value.?) "what was bound" else "something else" });
}

/// A composed P6opaque type named `debug_name`: its own class key, one
/// reference attribute `$!a`, no parents; not a mixin type.
fn composedOpaqueType(tc: *c.MVMThreadContext, debug_name: [*:0]const u8) *c.MVMObject {
    const boot_types = &tc.instance.*.boot_types;
    const str_consts = &tc.instance.*.str_consts;
    const opaque_type: *c.MVMObject = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque).*.type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, opaque_type, vmString(tc, debug_name));
    opaque_type.st.*.HOW = tc.instance.*.KnowHOW;
    const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(vmString(tc, opaque_attribute_name)));
    const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, attribute_list, attribute_info);
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, opaque_type);
    c.MVM_repr_push_o(tc, class_info, attribute_list);
    c.MVM_repr_push_o(tc, class_info, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_list, class_info);
    const compose_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, compose_info, str_consts.attribute, class_list);
    c.MVM_repr_compose(tc, opaque_type, compose_info);
    return opaque_type;
}

/// In a child: an object of the P6opaque type `Row` is object 0 of an owner
/// context, and a second context is written as a repossession of it. Then
/// the owner's slot 0 is given an object of the P6opaque type `Held` whose
/// attribute holds an object, and the second context is read back: the row
/// gives the object the type `Row`, which is not a mixin type, so
/// P6opaque's `change_type` refuses it.
fn repossessOpaqueOfAnotherTypeInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    giveCompUnit(tc, "ob242-test");

    const row_type = composedOpaqueType(tc, "Row");
    const held_type = composedOpaqueType(tc, "Held");
    ownTypes(tc, newContext(tc, "ob242-test-types", "types"), &.{ row_type, held_type });

    const owner_sc = newContext(tc, "ob242-test-owner", "owner");
    const written: *c.MVMObject = c.MVM_repr_alloc_init(tc, row_type);
    ownObject(tc, owner_sc, written);
    const writer_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    const serialized = writeRepossession(tc, owner_sc, newContext(tc, "ob242-test-written", "written"), written, writer_heap);

    const held: *c.MVMObject = c.MVM_repr_alloc_init(tc, held_type);
    const bound_value: *c.MVMObject = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    var bound_register: c.MVMRegister = undefined;
    bound_register.o = bound_value;
    c.MVM_repr_bind_attr_inso(tc, held, held_type, vmString(tc, opaque_attribute_name), c.MVM_NO_HINT, bound_register, c.MVM_reg_obj);
    ownObject(tc, owner_sc, held);

    watched_tc = tc;
    held_opaque = held;
    held_opaque_type = held_type;
    held_attribute_value = bound_value;
    int_test.child_exit_report = &reportHeldAttribute;
    const read_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "ob242-test-read"))));
    c.MVM_serialization_deserialize(tc, read_sc, writer_heap, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), serialized);
}

test "an object whose repossession change_type refuses keeps what it held (OB242)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    // Before: the refusal came after the body was cleared, and the
    // attribute read back as nothing.
    const refused = try childRun(repossessOpaqueOfAnotherTypeInChild, .{tc});
    try refused.expectThrew("New type Row for Held is not a mixin type");
    try refused.expectHas("attribute $!a: what was bound\n");
}
