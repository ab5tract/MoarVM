//! Tests of `repr.zig` (the vtable builder `Ops`, its checker `declError`
//! and the table dump `dumpOps`): stub REPRs that declare a few functions,
//! and the array table of the linked library against the dump recorded from
//! the C table (`vmarray_vtable_c.tsv`, from a `-Dzig-reprs=false` build).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const support = @import("p6_support.zig");

// Stub functions of the four required slots' types. They are never called.
fn typeObjectFor(tc: [*c]c.MVMThreadContext, how: [*c]c.MVMObject) callconv(.c) [*c]c.MVMObject {
    _ = tc;
    _ = how;
    return null;
}
fn allocateStub(tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable) callconv(.c) [*c]c.MVMObject {
    _ = tc;
    _ = st;
    return null;
}
fn getStorageSpec(tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable) callconv(.c) [*c]const c.MVMStorageSpec {
    _ = tc;
    _ = st;
    return null;
}
fn composeStub(tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable, info: [*c]c.MVMObject) callconv(.c) void {
    _ = tc;
    _ = st;
    _ = info;
}
fn pushStub(tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable, root: [*c]c.MVMObject, data: ?*anyopaque, value: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    _ = tc;
    _ = st;
    _ = root;
    _ = data;
    _ = value;
    _ = kind;
}

/// Declares exactly the required slots.
const Minimal = struct {
    pub const name = "Minimal";
    pub const ID = 99;
    pub const type_object_for = typeObjectFor;
    pub const allocate = allocateStub;
    pub const get_storage_spec = getStorageSpec;
    pub const compose = composeStub;
    // Not pub: a helper, not part of the REPR's interface, so ignored.
    const helper = 1;
};

/// Minimal plus one positional function.
const WithPush = struct {
    pub const name = "Minimal";
    pub const ID = 99;
    pub const type_object_for = typeObjectFor;
    pub const allocate = allocateStub;
    pub const get_storage_spec = getStorageSpec;
    pub const compose = composeStub;
    pub const pos_funcs = struct {
        pub const push = pushStub;
    };
};

fn dump(ops: *const c.MVMREPROps) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer out.deinit();
    try repr.dumpOps(ops, &out.writer);
    return out.toOwnedSlice();
}

fn addr(p: anytype) usize {
    return @intFromPtr(p);
}

test "a REPR that declares only the required functions gets every default" {
    const ops = comptime repr.Ops(Minimal);
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_AT_POS), addr(ops.pos_funcs.at_pos.?));
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_GET_INT), addr(ops.box_funcs.get_int.?));
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_AT_KEY), addr(ops.ass_funcs.at_key.?));
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_GET_ATTRIBUTE), addr(ops.attr_funcs.get_attribute.?));
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_ELEMS), addr(ops.elems.?));
    try std.testing.expect(ops.initialize == null);
    try std.testing.expect(ops.gc_cleanup == null);
    try std.testing.expectEqualStrings("Minimal", std.mem.span(ops.name));
    try std.testing.expectEqual(@as(u32, 99), ops.ID);

    // Every other leaf: the four declared functions are `own`, `name` and
    // `ID` their values, and every remaining one `default` or `null`. The
    // five default groups of reprs.h hold 5 + 9 + 18 + 5 + 1 functions.
    const text = try dump(&ops);
    defer std.testing.allocator.free(text);
    var defaults: usize = 0;
    var nulls: usize = 0;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |line| {
        var cols = std.mem.splitScalar(u8, line, '\t');
        const path = cols.next().?;
        const class = cols.next().?;
        if (std.mem.eql(u8, path, "name")) {
            try std.testing.expectEqualStrings("Minimal", class);
        } else if (std.mem.eql(u8, path, "ID")) {
            try std.testing.expectEqualStrings("99", class);
        } else if (std.mem.eql(u8, class, "own")) {
            const declared = [_][]const u8{ "type_object_for", "allocate", "get_storage_spec", "compose" };
            for (declared) |d| {
                if (std.mem.eql(u8, d, path)) break;
            } else return error.UndeclaredOwnSlot;
        } else if (std.mem.eql(u8, class, "default")) {
            defaults += 1;
        } else {
            try std.testing.expectEqualStrings("null", class);
            nulls += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 38), defaults);
    // initialize, copy_to, change_type, serialize, deserialize, the three
    // repr-data/size (de)serializers, gc_mark, gc_free, gc_cleanup,
    // gc_mark_repr_data, gc_free_repr_data, spesh, unmanaged_size,
    // describe_refs.
    try std.testing.expectEqual(@as(usize, 16), nulls);
}

test "a declared function replaces its default and no other" {
    const minimal = comptime repr.Ops(Minimal);
    const with_push = comptime repr.Ops(WithPush);
    try std.testing.expectEqual(addr(&pushStub), addr(with_push.pos_funcs.push.?));
    const a = try dump(&minimal);
    defer std.testing.allocator.free(a);
    const b = try dump(&with_push);
    defer std.testing.allocator.free(b);
    var la = std.mem.splitScalar(u8, a, '\n');
    var lb = std.mem.splitScalar(u8, b, '\n');
    var differing: usize = 0;
    while (la.next()) |x| {
        const y = lb.next() orelse return error.DumpsDifferInLength;
        if (std.mem.eql(u8, x, y)) continue;
        differing += 1;
        try std.testing.expectEqualStrings("pos_funcs.push\tdefault", x);
        try std.testing.expectEqualStrings("pos_funcs.push\town", y);
    }
    try std.testing.expect(lb.next() == null);
    try std.testing.expectEqual(@as(usize, 1), differing);
}

test "declError names an unknown, a mistyped and a missing declaration" {
    const Unknown = struct {
        pub const name = "Unknown";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
        pub const pos_funcs = struct {
            pub const pussh = pushStub;
        };
    };
    const Mistyped = struct {
        pub const name = "Mistyped";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = typeObjectFor;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
    };
    const Missing = struct {
        pub const name = "Missing";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
    };
    const unknown = comptime repr.declError(Unknown).?;
    const mistyped = comptime repr.declError(Mistyped).?;
    const missing = comptime repr.declError(Missing).?;
    try std.testing.expectEqualStrings(@typeName(Unknown) ++ ": unknown REPR function 'pos_funcs.pussh'", unknown);
    try std.testing.expectEqualStrings(@typeName(Mistyped) ++ ": 'allocate' has the wrong type; the field is " ++
        @typeName(@FieldType(c.MVMREPROps, "allocate")), mistyped);
    try std.testing.expectEqualStrings(@typeName(Missing) ++ ": missing required 'compose'", missing);
    try std.testing.expect(comptime repr.declError(Minimal) == null);
    try std.testing.expect(comptime repr.declError(WithPush) == null);
}

test "a slot declared null is null although it has a default" {
    // As P6opaque.c writes NULL for `ass_funcs.get_value_storage_spec`
    // (MVMContinuation.c wrote it for `elems` until OB240 was fixed; no
    // core table does now, and `elems` stands here for a slot outside the
    // nested tables).
    const WithNulls = struct {
        pub const name = "WithNulls";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
        pub const elems = null;
        pub const ass_funcs = struct {
            pub const get_value_storage_spec = null;
        };
    };
    const ops = comptime repr.Ops(WithNulls);
    try std.testing.expect(ops.elems == null);
    try std.testing.expect(ops.ass_funcs.get_value_storage_spec == null);
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_AT_KEY), addr(ops.ass_funcs.at_key.?));
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_DELETE_KEY), addr(ops.ass_funcs.delete_key.?));

    // Exactly those two leaves differ from Minimal's table.
    const minimal = comptime repr.Ops(Minimal);
    const a = try dump(&minimal);
    defer std.testing.allocator.free(a);
    const b = try dump(&ops);
    defer std.testing.allocator.free(b);
    var la = std.mem.splitScalar(u8, a, '\n');
    var lb = std.mem.splitScalar(u8, b, '\n');
    var differing: usize = 0;
    while (la.next()) |x| {
        const y = lb.next() orelse return error.DumpsDifferInLength;
        if (std.mem.eql(u8, x, y) or std.mem.startsWith(u8, x, "name\t")) continue;
        differing += 1;
        if (std.mem.eql(u8, x, "elems\tdefault")) {
            try std.testing.expectEqualStrings("elems\tnull", y);
        } else {
            try std.testing.expectEqualStrings("ass_funcs.get_value_storage_spec\tdefault", x);
            try std.testing.expectEqualStrings("ass_funcs.get_value_storage_spec\tnull", y);
        }
    }
    // Both dumps are exhausted together: the loop was driven by `la` alone.
    try std.testing.expect(lb.next() == null);
    try std.testing.expectEqual(@as(usize, 2), differing);

    // A required slot cannot be null.
    const NullCompose = struct {
        pub const name = "NullCompose";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = null;
    };
    try std.testing.expectEqualStrings(@typeName(NullCompose) ++ ": required 'compose' cannot be null", comptime repr.declError(NullCompose).?);
}

test "declError names a mistyped nested slot, a non-struct nested table and a non-struct R" {
    const NestedMistyped = struct {
        pub const name = "NestedMistyped";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
        pub const pos_funcs = struct {
            pub const push = composeStub;
        };
    };
    const NotATable = struct {
        pub const name = "NotATable";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
        pub const pos_funcs = pushStub;
    };
    const NotAStruct = enum { a };
    const positional = @typeName(@FieldType(c.MVMREPROps, "pos_funcs"));
    try expectError(NestedMistyped, ": 'pos_funcs.push' has the wrong type; the field is " ++
        @typeName(@FieldType(c.MVMREPROps_Positional, "push")));
    try expectError(NotATable, ": 'pos_funcs' has the wrong type; the field is a struct of " ++
        positional ++ "'s functions");
    try expectError(NotAStruct, ": a REPR is declared as a struct type, not enum");
    try expectError(u8, ": a REPR is declared as a struct type, not int");
}

/// Expects `declError(R)` to be `@typeName(R) ++ rest`.
fn expectError(comptime R: type, comptime rest: []const u8) !void {
    try std.testing.expectEqualStrings(@typeName(R) ++ rest, comptime repr.declError(R).?);
}

test "a null name or ID is reported as the wrong type, not as a null required slot" {
    // `fits` refuses null for the string and the integer field, and the
    // wrong-type check runs before the required-slot check: only the four
    // required function slots can give "cannot be null".
    const NullName = struct {
        pub const name = null;
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
    };
    const NullId = struct {
        pub const name = "NullId";
        pub const ID = null;
        pub const type_object_for = typeObjectFor;
        pub const allocate = allocateStub;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
    };
    const NullAllocate = struct {
        pub const name = "NullAllocate";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = null;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
    };
    try expectError(NullName, ": 'name' has the wrong type; the field is [:0]const u8");
    try expectError(NullId, ": 'ID' has the wrong type; the field is " ++
        @typeName(@FieldType(c.MVMREPROps, "ID")));
    try expectError(NullAllocate, ": required 'allocate' cannot be null");
}

test "a C function can fill a slot" {
    const WithC = struct {
        pub const name = "WithC";
        pub const ID = 99;
        pub const type_object_for = typeObjectFor;
        pub const allocate = &c.MVM_gc_allocate_object;
        pub const get_storage_spec = getStorageSpec;
        pub const compose = composeStub;
    };
    const ops = comptime repr.Ops(WithC);
    try std.testing.expectEqual(addr(&c.MVM_gc_allocate_object), addr(ops.allocate.?));
}

test "a C REPR that uses the default macros dumps every such slot as default" {
    // P6bigint.c writes MVM_REPR_DEFAULT_ATTR_FUNCS, _POS_FUNCS, _ASS_FUNCS
    // and MVM_REPR_DEFAULT_ELEMS. `dumpOps` calls a slot `default` only when
    // it holds the function `default_functions` gives that very path, so two
    // same-typed defaults swapped there (push and unshift, pop and shift)
    // would show here as `own`. Its box_funcs mix its own functions with
    // defaults, as checked below. (P6int.c, which this test used until the
    // Zig P6int, has the same shape; with `-Dzig-reprs` its table is built
    // by `repr.Ops` from `default_functions` and would prove nothing here.)
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    const text = try dump(c.MVMP6bigint_initialize(tc));
    defer std.testing.allocator.free(text);
    const own_box = [_][]const u8{ "box_funcs.set_int", "box_funcs.get_int", "box_funcs.set_uint", "box_funcs.get_uint", "box_funcs.get_boxed_ref" };
    var checked: usize = 0;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |line| {
        var cols = std.mem.splitScalar(u8, line, '\t');
        const path = cols.next().?;
        const class = cols.next().?;
        const grouped = std.mem.startsWith(u8, path, "attr_funcs.") or std.mem.startsWith(u8, path, "pos_funcs.") or
            std.mem.startsWith(u8, path, "ass_funcs.") or std.mem.startsWith(u8, path, "box_funcs.") or
            std.mem.eql(u8, path, "elems");
        if (!grouped) continue;
        const want = for (own_box) |o| {
            if (std.mem.eql(u8, o, path)) break "own";
        } else "default";
        std.testing.expectEqualStrings(want, class) catch |e| {
            std.debug.print("P6bigint {s}\n", .{path});
            return e;
        };
        checked += 1;
    }
    // 5 attr + 9 box + 18 pos + 5 ass + elems.
    try std.testing.expectEqual(@as(usize, 38), checked);
}

test "no core REPR leaves a slot that has a default function null, P6opaque's get_value_storage_spec apart" {
    // What calls a REPR's `elems`, or one of its attribute, box, positional
    // or associative functions, does not test the slot first
    // (`MVM_repr_elems` and its siblings, P6opaque's delegation and its
    // compose), so a NULL there is a jump to address 0. MVMContinuation.c
    // had NULL for `elems` (OB240); it has MVM_REPR_DEFAULT_ELEMS now, as
    // the other tables that have no elements do. The one NULL left is
    // P6opaque's `ass_funcs.get_value_storage_spec`, in the C table and in
    // the Zig one alike: nothing in the VM calls that slot of any REPR.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    var checked: usize = 0;
    for (0..c.MVM_REPR_CORE_COUNT) |repr_id| {
        const ops: *const c.MVMREPROps = c.MVM_repr_get_by_id(tc, @intCast(repr_id));
        const text = try dump(ops);
        defer std.testing.allocator.free(text);
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
        while (lines.next()) |line| {
            var cols = std.mem.splitScalar(u8, line, '\t');
            const path = cols.next().?;
            const class = cols.next().?;
            const has_default = std.mem.startsWith(u8, path, "attr_funcs.") or std.mem.startsWith(u8, path, "pos_funcs.") or
                std.mem.startsWith(u8, path, "ass_funcs.") or std.mem.startsWith(u8, path, "box_funcs.") or
                std.mem.eql(u8, path, "elems");
            if (!has_default) continue;
            const is_the_null_left = repr_id == c.MVM_REPR_ID_P6opaque and std.mem.eql(u8, path, "ass_funcs.get_value_storage_spec");
            if (std.mem.eql(u8, class, "null") != is_the_null_left) {
                std.debug.print("REPR {d} ({s}) {s}: {s}\n", .{ repr_id, std.mem.span(ops.name), path, class });
                return error.TestUnexpectedResult;
            }
            checked += 1;
        }
    }
    // 5 attr + 9 box + 18 pos + 5 ass + elems, of every core REPR.
    try std.testing.expectEqual(@as(usize, 38 * c.MVM_REPR_CORE_COUNT), checked);

    const continuation_ops: *const c.MVMREPROps = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_MVMContinuation);
    try std.testing.expectEqual(addr(&c.MVM_REPR_DEFAULT_ELEMS), addr(continuation_ops.elems.?));
}

test "the linked library's array table has the C table's shape" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    const array_ops = c.MVMArray_initialize(tc);
    const text = try dump(array_ops);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(@embedFile("vmarray_vtable_c.tsv"), text);
    // The dump prints `own` for any function in the allocate slot. The
    // array's is its own since the ported-bugs interlude, not the
    // collector's MVM_gc_allocate_object: it marks the type as used (a byte
    // of its STable) before it allocates, so that a first compose to
    // another element kind is refused once an array exists. The
    // deserializer allocates arrays of three boot types with the
    // collector's function directly (serialization.c read_array_var,
    // read_array_int, read_array_str), which skips that mark and stays
    // right: BOOTArray is used from the VM's start (bootstrap.c makes
    // arrays of it through the slot), and BOOTIntArray and BOOTStrArray
    // have an element type from the VM's start, so no compose can change
    // their kind (vmarray_elements_test.zig checks the three).
    try std.testing.expect(addr(&c.MVM_gc_allocate_object) != addr(array_ops.*.allocate.?));
    try std.testing.expect(array_ops.*.initialize == null);
}

// The tables of the three native box REPRs, recorded while all three are C
// (traces/llm/bench/p6-differential.md, "The table dumps"). A Zig table that
// replaces one of them has to dump the same lines.
test "the linked library's P6int, P6num and P6str tables have the C tables' shape" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    const recorded_tables = [_]struct { name: []const u8, ops: *const c.MVMREPROps, recorded_dump: []const u8, allocates_with_the_collector: bool }{
        .{ .name = "P6int", .ops = c.MVMP6int_initialize(tc), .recorded_dump = @embedFile("p6int_vtable_c.tsv"), .allocates_with_the_collector = false },
        .{ .name = "P6num", .ops = c.MVMP6num_initialize(tc), .recorded_dump = @embedFile("p6num_vtable_c.tsv"), .allocates_with_the_collector = false },
        .{ .name = "P6str", .ops = c.MVMP6str_initialize(tc), .recorded_dump = @embedFile("p6str_vtable_c.tsv"), .allocates_with_the_collector = true },
    };
    for (recorded_tables) |recorded_table| {
        const text = try dump(recorded_table.ops);
        defer std.testing.allocator.free(text);
        std.testing.expectEqualStrings(recorded_table.recorded_dump, text) catch |err| {
            std.debug.print("{s}: the table does not dump as recorded; the dump:\nBEGIN {s}\n{s}END {s}\n", .{ recorded_table.name, recorded_table.name, text, recorded_table.name });
            return err;
        };
        // The dump prints `own` for any function in the allocate slot, so it
        // cannot tell the collector's MVM_gc_allocate_object from a function
        // of the REPR's own. P6str's has to be the collector's: the
        // deserializer allocates boot str boxes with it directly
        // (serialization.c, REFVAR_VM_STR), which is right only while the
        // REPR's allocate does nothing else. P6int's and P6num's are their
        // own since the ported-bugs interlude: they mark the type as used
        // (a byte of its STable) before they allocate, so that a compose to
        // another width is refused once an object exists. The deserializer's
        // direct allocation of boot int boxes (REFVAR_VM_INT) skips that
        // mark and stays right: it allocates BOOTInt only, which is used
        // from the VM's start (the int cache is filled through the slot,
        // bootstrap.c) and which nothing composes; boot num boxes go
        // through the slot (MVM_repr_alloc_init).
        const allocates_with_the_collector = addr(&c.MVM_gc_allocate_object) == addr(recorded_table.ops.allocate.?);
        std.testing.expectEqual(recorded_table.allocates_with_the_collector, allocates_with_the_collector) catch |err| {
            std.debug.print("{s}: the allocate slot is MVM_gc_allocate_object: {}\n", .{ recorded_table.name, allocates_with_the_collector });
            return err;
        };
    }
}

// The tables above dump alike whether they are the C's or the Zig ones, so
// the dumps do not show which the library linked. The library's marker
// does (`MVM_zig_repr_ops`, src/zig/root.zig): a twin test of one of these
// REPRs compares the Zig functions with the library's, and that is a
// comparison with the C only where the build did not select the REPR.
// P6opaque's table is held to it in p6opaque_test.zig.
test "the linked library's array, P6int, P6num and P6str tables are its Zig tables exactly where the build selected the REPR" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    try support.expectLinkedTableAsSelected("VMArray", c.MVMArray_initialize(tc));
    try support.expectLinkedTableAsSelected("P6int", c.MVMP6int_initialize(tc));
    try support.expectLinkedTableAsSelected("P6num", c.MVMP6num_initialize(tc));
    try support.expectLinkedTableAsSelected("P6str", c.MVMP6str_initialize(tc));
    // What `initialize` returns is the table the VM calls through.
    try std.testing.expect(c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray) == c.MVMArray_initialize(tc));
    try std.testing.expect(c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int) == c.MVMP6int_initialize(tc));
    try std.testing.expect(c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6num) == c.MVMP6num_initialize(tc));
    try std.testing.expect(c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6str) == c.MVMP6str_initialize(tc));
}

// ---- the paper check (traces/llm/bench/va-mechanism-check.md) -------------
//
// The declarations two other REPRs would give `repr.Ops`, with bodies that
// do nothing: P6int (a leaf with box functions and no storage) and MVMCode
// (reference fields in its body). Each table must dump as the C REPR's
// table does, slot for slot: `own` where the C has its own function,
// `default` where it has a `MVM_REPR_DEFAULT_*` one, `null` where NULL.
// MVMCode's C table is the linked library's; P6int's is its recorded dump
// (`p6int_vtable_c.tsv`), since the linked library's P6int can be the Zig
// one, whose table `repr.Ops` built.

const Tc = [*c]c.MVMThreadContext;
const St = [*c]c.MVMSTable;
const Obj = [*c]c.MVMObject;

fn tObjectFor(_: Tc, _: Obj) callconv(.c) Obj {
    return null;
}
fn tCopyTo(_: Tc, _: St, _: ?*anyopaque, _: Obj, _: ?*anyopaque) callconv(.c) void {}
fn tSetInt(_: Tc, _: St, _: Obj, _: ?*anyopaque, _: c.MVMint64) callconv(.c) void {}
fn tGetInt(_: Tc, _: St, _: Obj, _: ?*anyopaque) callconv(.c) c.MVMint64 {
    return 0;
}
fn tSetUint(_: Tc, _: St, _: Obj, _: ?*anyopaque, _: c.MVMuint64) callconv(.c) void {}
fn tGetUint(_: Tc, _: St, _: Obj, _: ?*anyopaque) callconv(.c) c.MVMuint64 {
    return 0;
}
fn tStorageSpec(_: Tc, _: St) callconv(.c) [*c]const c.MVMStorageSpec {
    return null;
}
fn tSerialize(_: Tc, _: St, _: ?*anyopaque, _: [*c]c.MVMSerializationWriter) callconv(.c) void {}
fn tDeserialize(_: Tc, _: St, _: Obj, _: ?*anyopaque, _: [*c]c.MVMSerializationReader) callconv(.c) void {}
fn tSerializeReprData(_: Tc, _: St, _: [*c]c.MVMSerializationWriter) callconv(.c) void {}
fn tAllocate(_: Tc, _: St) callconv(.c) Obj {
    return null;
}
fn tStReader(_: Tc, _: St, _: [*c]c.MVMSerializationReader) callconv(.c) void {}
fn tFreeReprData(_: Tc, _: St) callconv(.c) void {}
fn tCompose(_: Tc, _: St, _: Obj) callconv(.c) void {}
fn tSpesh(_: Tc, _: St, _: [*c]c.MVMSpeshGraph, _: [*c]c.MVMSpeshBB, _: [*c]c.MVMSpeshIns) callconv(.c) void {}
fn tGcMark(_: Tc, _: St, _: ?*anyopaque, _: [*c]c.MVMGCWorklist) callconv(.c) void {}
fn tGcFree(_: Tc, _: Obj) callconv(.c) void {}

/// P6int as `repr.Ops` would read it (P6int.c:405-447).
const P6int = struct {
    pub const name = "P6int";
    pub const ID = c.MVM_REPR_ID_P6int;
    pub const type_object_for = tObjectFor;
    pub const allocate = tAllocate;
    pub const copy_to = tCopyTo;
    pub const box_funcs = struct {
        pub const set_int = tSetInt;
        pub const get_int = tGetInt;
        pub const set_uint = tSetUint;
        pub const get_uint = tGetUint;
    };
    pub const get_storage_spec = tStorageSpec;
    pub const serialize = tSerialize;
    pub const deserialize = tDeserialize;
    pub const serialize_repr_data = tSerializeReprData;
    pub const deserialize_repr_data = tStReader;
    pub const deserialize_stable_size = tStReader;
    pub const gc_free_repr_data = tFreeReprData;
    pub const compose = tCompose;
    pub const spesh = tSpesh;
};

/// MVMCode as `repr.Ops` would read it (MVMCode.c:86-114).
const MVMCode = struct {
    pub const name = "MVMCode";
    pub const ID = c.MVM_REPR_ID_MVMCode;
    pub const type_object_for = tObjectFor;
    pub const allocate = &c.MVM_gc_allocate_object;
    pub const copy_to = tCopyTo;
    pub const get_storage_spec = tStorageSpec;
    pub const gc_mark = tGcMark;
    pub const gc_free = tGcFree;
    pub const compose = tCompose;
};

/// The two tables dump alike: per slot the same class (`own`, `default`,
/// `null`), and the same name and ID. The class is what a declaration
/// decides; which own function fills a slot is the REPR's code.
fn expectSameShape(c_ops: *const c.MVMREPROps, zig_ops: *const c.MVMREPROps) !void {
    const a = try dump(c_ops);
    defer std.testing.allocator.free(a);
    const b = try dump(zig_ops);
    defer std.testing.allocator.free(b);
    try std.testing.expectEqualStrings(a, b);
}

test "P6int and MVMCode, declared for repr.Ops, get their C tables' shape" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc = instance.*.main_thread;
    const p6int = comptime repr.Ops(P6int);
    const code = comptime repr.Ops(MVMCode);
    const p6int_dump = try dump(&p6int);
    defer std.testing.allocator.free(p6int_dump);
    try std.testing.expectEqualStrings(@embedFile("p6int_vtable_c.tsv"), p6int_dump);
    try expectSameShape(c.MVMCode_initialize(tc), &code);
    // The function in the allocate slot is the very one the declaration
    // names (P6int's own, which marks the type as used: P6int.c).
    try std.testing.expectEqual(addr(&tAllocate), addr(p6int.allocate.?));
}
