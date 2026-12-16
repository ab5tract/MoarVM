//! Tests of the P6opaque REPR on a booted VM: the Zig one
//! (`reprs/p6opaque/`, the port of src/6model/reprs/P6opaque.c) and the one
//! the library links, which is the C file or, when `-Dzig-reprs` selects
//! P6opaque, the Zig one over the VM's allocator.
//!
//! Every test runs on two sides (`both_sides`). On the Zig side the types
//! are made with `test_table`, the table `repr.Ops` builds from the
//! declaration reprs/P6opaque.zig ships (`table.Repr`), so the VM calls the
//! Zig functions for them: compose, allocation, the attribute, box and
//! delegate functions, serialization, the collector's hooks. On the library
//! side the types are made with the linked library's table. In a build
//! whose P6opaque is C that is the Zig against the C, case by case, before
//! a Zig P6opaque boots. The tests that were here before the port (what
//! compose and the reader refuse and with what words, the interlude's rows)
//! name no side: `opaqueOps` and the functions of `Side` answer for the
//! side under test, and each such test is a loop over the two. The twin
//! tests at the end hold the two sides to each other directly: the REPR
//! data that compose and the reader leave, field by field and NULL where
//! the other has NULL, the rows they write, byte for byte, and what the
//! functions return.
//!
//! The classes are made by hand, as `nqp::composetype` is given them: a
//! list of classes, most derived first, each a list of the class key, its
//! attributes (hashes) and its parents. What throws runs in a forked child
//! (`childRun` of p6int_test.zig), which prints the message and what the
//! throw left behind.
//!
//! The specialiser hook (`reprs/p6opaque/spesh.zig`) is held to the C's by
//! the census of tools/bench/repr on whole programs, for every arm a
//! program can reach. No program reaches its arms for a big integer as the
//! uint box target (compose never makes one, the reader refuses one), so
//! those are tested here: the decision of each as a function, and the
//! hook of each side on a made-up instruction of a made-up type. The
//! decont of a container type, which both hooks leave to the container's
//! fetch (the C's since OB225 was fixed in it), is tested on a made-up
//! instruction too.
//!
//! The dump (`reprs/p6opaque/dump.zig`, `MVM_dump_p6opaque`) is analysed
//! with `-Ddebug-helpers` only, and so are its tests (`dump_tests`): what
//! it prints for an object with an attribute of every kind is held to
//! what the C prints, and so are the three things the C printed wrongly,
//! or stopped at, before 1adadb866, d9ba7d382 and a04c326bb (OB229 to
//! OB231), which the port never did and the C now prints as the port.
//!
//! The programs of traces llm/bench/ob-repro/KB3-p6opaque show the same
//! defects on whole programs; the record is traces
//! llm/bench/kb-p6opaque.md.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const layout = @import("../reprs/p6opaque/layout.zig");
const attrs = @import("../reprs/p6opaque/attrs.zig");
const box = @import("../reprs/p6opaque/box.zig");
const delegate = @import("../reprs/p6opaque/delegate.zig");
const table = @import("../reprs/p6opaque/table.zig");
const spesh_hook = @import("../reprs/p6opaque/spesh.zig");
const zig_options = @import("zig_options");
const int_test = @import("p6int_test.zig");
const support = @import("p6_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;
const ReprData = c.MVMP6opaqueREPRData;

const GrowBuffer = @import("serialization_support.zig").GrowBuffer;

const childRun = int_test.childRun;
const childPrint = int_test.childPrint;

// ---- the two sides -----------------------------------------------------------------

/// The allocator source of the Zig side: the VM's allocator, as
/// reprs/P6opaque.zig passes it. Not `std.testing.allocator`: REPR data and
/// replaced bodies cross between the Zig functions and the library's (a
/// refused row's block is freed by `free_repr_data`, a replaced body at a
/// safepoint, by `MVM_free`), so they are blocks of the VM's allocator on
/// both sides. What a throw leaves allocated is measured on the VM's heap
/// (`liveAllocatedBytes`).
const VmSource = struct {
    pub fn get() std.mem.Allocator {
        return moar.mvm_allocator;
    }
};

/// The REPR as reprs/P6opaque.zig ships it: the same declaration over the
/// same allocator, in this binary.
const TestRepr = table.Repr(VmSource);
const test_table: *const c.MVMREPROps = &TestRepr.table;

/// One side of a test: a table, and the six functions of P6opaque.h that
/// are no slots of it.
const Side = struct {
    name: []const u8,
    /// The table types are made with; null for the linked library's, which
    /// needs a thread context to be asked for (`opaqueOpsOf`).
    table: ?*const c.MVMREPROps,
    attr_offset: *const @TypeOf(c.MVM_p6opaque_attr_offset),
    attr_offset_and_arg_type: *const @TypeOf(c.MVM_p6opaque_attr_offset_and_arg_type),
    box_keeps_value: *const @TypeOf(c.MVM_p6opaque_box_keeps_value),
    get_bigint_offset: *const @TypeOf(c.MVM_p6opaque_get_bigint_offset),
    offset_to_attr_idx: *const @TypeOf(c.MVM_p6opaque_offset_to_attr_idx),
    at_pos: *const @TypeOf(c.MVM_P6opaque_at_pos),
};

const zig_side: Side = .{
    .name = "the Zig table",
    .table = test_table,
    .attr_offset = &attrs.attrOffset,
    .attr_offset_and_arg_type = &attrs.attrOffsetAndArgType,
    .box_keeps_value = &box.boxKeepsValue,
    .get_bigint_offset = &box.getBigintOffset,
    .offset_to_attr_idx = &attrs.offsetToAttrIdx,
    .at_pos = &delegate.atPos,
};

const library_side: Side = .{
    .name = "the linked library",
    .table = null,
    .attr_offset = &c.MVM_p6opaque_attr_offset,
    .attr_offset_and_arg_type = &c.MVM_p6opaque_attr_offset_and_arg_type,
    .box_keeps_value = &c.MVM_p6opaque_box_keeps_value,
    .get_bigint_offset = &c.MVM_p6opaque_get_bigint_offset,
    .offset_to_attr_idx = &c.MVM_p6opaque_offset_to_attr_idx,
    .at_pos = &c.MVM_P6opaque_at_pos,
};

/// The Zig side first: a fault of the port shows before the library's run
/// of the same case.
const both_sides = [_]*const Side{ &zig_side, &library_side };

/// Whether the linked library has P6opaque in Zig
/// (`support.libraryHasZig`: whether `-Dzig-reprs` selected it). Evaluated
/// at compile time. The table test holds the library side to it.
const library_has_zig_p6opaque: bool = support.libraryHasZig("P6opaque");

/// The side the helpers below make their types on and ask. A test sets it
/// (each of the tests that name no side is a loop over `both_sides`); a
/// forked child has its parent's.
var side_under_test: *const Side = &library_side;

/// The table of `side`.
fn opaqueOpsOf(tc: *c.MVMThreadContext, side: *const Side) *const c.MVMREPROps {
    return side.table orelse c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque);
}

/// The table of the side under test.
fn opaqueOps(tc: *c.MVMThreadContext) *const c.MVMREPROps {
    return opaqueOpsOf(tc, side_under_test);
}

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

fn reprDataOf(st: *const c.MVMSTable) ?*const ReprData {
    return @ptrCast(@alignCast(st.REPR_data));
}

/// The body of an object, as the REPR functions are given it.
fn bodyOf(object: *Object) *anyopaque {
    return @ptrCast(@as([*]u8, @ptrCast(object)) + @sizeOf(c.MVMObject));
}

/// The bytes of the blocks that are allocated from the VM's allocator
/// and not freed, or null when the library was built without mimalloc
/// (`-Dmimalloc=false`), whose heap this walks. A test of a throwing path
/// takes it before the call and when the child exits: a block that the
/// throw left behind is in the difference.
pub fn liveAllocatedBytes() ?usize {
    if (!@hasDecl(c, "mi_heap_visit_blocks")) return null;
    var live_bytes: usize = 0;
    _ = c.mi_heap_visit_blocks(c.mi_heap_main(), false, &addAreaBytes, &live_bytes);
    return live_bytes;
}

/// Called once for each area of the heap; `used` is the area's count of
/// allocated blocks.
fn addAreaBytes(_: ?*const c.mi_heap_t, area: [*c]const c.mi_heap_area_t, _: ?*anyopaque, _: usize, live_bytes_pointer: ?*anyopaque) callconv(.c) bool {
    const live_bytes: *usize = @ptrCast(@alignCast(live_bytes_pointer));
    live_bytes.* += area.*.used * area.*.block_size;
    return true;
}

/// What `liveAllocatedBytes` answered before the call a child is about.
var live_bytes_before_call: ?usize = null;

/// `blocks left: about N KiB`, the growth since `live_bytes_before_call`
/// in whole units of 16 KiB (the exception itself and the collector's
/// pages are well below one), or `blocks left: not measured`.
fn reportLiveBytesGrowth() void {
    const before = live_bytes_before_call orelse return childPrint("blocks left: not measured\n", .{});
    const now = liveAllocatedBytes().?;
    const grown = if (now > before) now - before else 0;
    childPrint("blocks left: about {d} KiB ({d} bytes)\n", .{ (grown / (16 * 1024)) * 16, grown });
}

// ---- hand-made classes -----------------------------------------------------------

/// What an attribute of a hand-made class holds: a reference, or a value of
/// a type that P6opaque flattens into the object.
const Kind = enum {
    object,
    int8,
    int64,
    num64,
    str,
    bigint,
    native_call,
    uint64,
    int16,
    int32,
    uint8,
    uint16,
    uint32,
    num32,

    /// Whether an attribute of the kind is a native narrower than the 64
    /// bits a register has.
    fn isNarrow(kind: Kind) bool {
        return switch (kind) {
            .int8, .int16, .int32, .uint8, .uint16, .uint32, .num32 => true,
            .object, .int64, .num64, .str, .bigint, .native_call, .uint64 => false,
        };
    }
};

/// The types of the flattened kinds. One set per test, so that two classes
/// of a test flatten the same STables. They are types of the test's own
/// and not the VM's (BOOTInt, ...), which belong to the VM's serialization
/// context: a row that names one of these needs no other context than the
/// one it is written to.
const Types = struct {
    int8: *Object,
    int64: *Object,
    num64: *Object,
    str: *Object,
    bigint: *Object,
    native_call: *Object,
    /// An unsigned P6int of 64 bits, whose storage spec boxes a uint.
    uint64: *Object,
    /// The narrow natives: P6ints of 16 and 32 bits, unsigned ones of 8,
    /// 16 and 32 (which box a uint too), and a P6num of 32 bits.
    int16: *Object,
    int32: *Object,
    uint8: *Object,
    uint16: *Object,
    uint32: *Object,
    num32: *Object,

    /// A new P6int type composed with `bits` bits, unsigned or not: the
    /// protocol `{ integer => { bits => ..., unsigned => 1 } }`.
    fn makeInteger(tc: *c.MVMThreadContext, bits: i64, unsigned: bool) *Object {
        const str_consts = &tc.instance.*.str_consts;
        const boot_types = &tc.instance.*.boot_types;
        const integer_type: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null);
        const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits));
        if (unsigned) c.MVM_repr_bind_key_o(tc, integer_info, str_consts.unsigned_str, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1));
        const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
        c.MVM_repr_compose(tc, integer_type, info);
        return integer_type;
    }

    /// A new P6num type composed with `bits` bits: the protocol
    /// `{ float => { bits => ... } }`.
    fn makeFloat(tc: *c.MVMThreadContext, bits: i64) *Object {
        const str_consts = &tc.instance.*.str_consts;
        const boot_types = &tc.instance.*.boot_types;
        const float_type: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6num).*.type_object_for.?(tc, null);
        const float_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, float_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits));
        const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, info, str_consts.float_str, float_info);
        c.MVM_repr_compose(tc, float_type, info);
        return float_type;
    }

    fn make(tc: *c.MVMThreadContext) Types {
        return .{
            .int8 = makeInteger(tc, 8, false),
            .int64 = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null),
            .num64 = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6num).*.type_object_for.?(tc, null),
            .str = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6str).*.type_object_for.?(tc, null),
            .bigint = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6bigint).*.type_object_for.?(tc, null),
            .native_call = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_MVMNativeCall).*.type_object_for.?(tc, null),
            .uint64 = makeInteger(tc, 64, true),
            .int16 = makeInteger(tc, 16, false),
            .int32 = makeInteger(tc, 32, false),
            .uint8 = makeInteger(tc, 8, true),
            .uint16 = makeInteger(tc, 16, true),
            .uint32 = makeInteger(tc, 32, true),
            .num32 = makeFloat(tc, 32),
        };
    }

    /// The type an attribute of `kind` is declared with; none for a
    /// reference.
    fn of(types: *const Types, kind: Kind) ?*Object {
        return switch (kind) {
            .object => null,
            .int8 => types.int8,
            .int64 => types.int64,
            .num64 => types.num64,
            .str => types.str,
            .bigint => types.bigint,
            .native_call => types.native_call,
            .uint64 => types.uint64,
            .int16 => types.int16,
            .int32 => types.int32,
            .uint8 => types.uint8,
            .uint16 => types.uint16,
            .uint32 => types.uint32,
            .num32 => types.num32,
        };
    }
};

/// One attribute of a hand-made class.
const Attribute = struct {
    name: [*:0]const u8,
    kind: Kind = .object,
    box_target: bool = false,
    positional_delegate: bool = false,
    associative_delegate: bool = false,
    /// An auto-vivification value goes with it: a hash of the VM's for an
    /// associative delegate, a list of the VM's otherwise.
    auto_viv: bool = false,
};

/// One class of a compose protocol: its key, its own attributes and how
/// many parents it names (two or more make the type one of multiple
/// inheritance).
const Class = struct {
    key: *Object,
    attributes: []const Attribute,
    parent_count: usize = 0,
};

/// A new P6opaque type object, not composed, with a debug name. It serves
/// as a type to compose and as a class key.
fn newOpaqueType(tc: *c.MVMThreadContext, debug_name: [*:0]const u8) *Object {
    const opaque_type: *Object = opaqueOps(tc).type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, opaque_type, vmString(tc, debug_name));
    return opaque_type;
}

/// The hash of one attribute, as a class HOW passes it to the compose.
fn attributeInfo(tc: *c.MVMThreadContext, types: *const Types, attribute: Attribute) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(vmString(tc, attribute.name)));
    if (types.of(attribute.kind)) |attribute_type| c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.type, attribute_type);
    const flag = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1);
    if (attribute.box_target) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.box_target, flag);
    if (attribute.positional_delegate) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.positional_delegate, flag);
    if (attribute.associative_delegate) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.associative_delegate, flag);
    if (attribute.auto_viv) {
        const auto_viv_type = if (attribute.associative_delegate) boot_types.BOOTHash else boot_types.BOOTArray;
        c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.auto_viv_container, c.MVM_repr_alloc_init(tc, auto_viv_type));
    }
    return attribute_info;
}

/// The hash `{ attribute => [ [key, [attributes], [parents]], ... ] }` for
/// `classes`, most derived first. The caller has set the gen2 default.
fn composeProtocol(tc: *c.MVMThreadContext, types: *const Types, classes: []const Class) *Object {
    const boot_types = &tc.instance.*.boot_types;
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (classes) |class| {
        const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        for (class.attributes) |attribute| c.MVM_repr_push_o(tc, attribute_list, attributeInfo(tc, types, attribute));
        const parent_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        for (0..class.parent_count) |_| c.MVM_repr_push_o(tc, parent_list, class.key);
        const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        c.MVM_repr_push_o(tc, class_info, class.key);
        c.MVM_repr_push_o(tc, class_info, attribute_list);
        c.MVM_repr_push_o(tc, class_info, parent_list);
        c.MVM_repr_push_o(tc, class_list, class_info);
    }
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, tc.instance.*.str_consts.attribute, class_list);
    return info;
}

/// The STable a child reports when it exits.
var watched_st: ?*c.MVMSTable = null;

/// `state: no REPR data`, or `state: N attributes, size S`.
fn reportWatchedType() void {
    const st = watched_st orelse return;
    const repr_data = reprDataOf(st) orelse return childPrint("state: no REPR data\n", .{});
    childPrint("state: {d} attributes, size {d}\n", .{ repr_data.num_attributes, st.size });
}

/// In a child: a new type `Composed` composed from one class per element
/// of `attribute_lists`, most derived first, each with a key of its own.
/// The exit report prints what the type holds.
fn composeInChild(tc: *c.MVMThreadContext, attribute_lists: []const []const Attribute) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    var classes: [8]Class = undefined;
    for (attribute_lists, 0..) |attributes, class_index|
        classes[class_index] = .{ .key = newOpaqueType(tc, "Key"), .attributes = attributes };
    const composed_type = newOpaqueType(tc, "Composed");
    const info = composeProtocol(tc, &types, classes[0..attribute_lists.len]);
    watched_st = composed_type.st;
    int_test.child_exit_report = &reportWatchedType;
    c.MVM_repr_compose(tc, composed_type, info);
}

// ---- compose: what it refuses, and with what words --------------------------------

test "a second delegate of one kind is refused with the slots of the two" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB43 (traces llm/bench/cfix-open-bugs.md): for a second associative
        // delegate the message printed the positional delegate's slot (-1
        // when the class has none) in place of the first associative
        // delegate's.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const ordinary: Attribute = .{ .name = "$!ordinary" };
        const positional: Attribute = .{ .name = "$!positional", .positional_delegate = true };
        const associative: Attribute = .{ .name = "$!associative", .associative_delegate = true };
        const Row = struct { attributes: []const Attribute, message: ?[]const u8 };
        const rows = [_]Row{
            .{ .attributes = &.{ associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 0 and 1" },
            .{ .attributes = &.{ positional, associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 1 and 2" },
            .{ .attributes = &.{ ordinary, associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 1 and 2" },
            .{ .attributes = &.{ positional, positional }, .message = "While composing Composed: Duplicate positional delegate attributes: 0 and 1" },
            .{ .attributes = &.{ ordinary, positional, associative }, .message = null },
        };
        for (rows, 0..) |row, row_index| {
            errdefer std.debug.print("row {d}\n", .{row_index});
            const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{row.attributes}) });
            if (row.message) |message| {
                try result.expectThrew(message);
                try result.expectHas("state: no REPR data\n");
            } else {
                try result.expectReturned();
                try result.expectHas("state: 3 attributes, size 56\n");
            }
        }
    }
}

test "a second box target of one kind is refused with the slots of the two" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB66: the second number printed was the attribute's index within its
        // class where the first is a slot. The two are one number only for a
        // class whose parents have no attributes.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const inherited: Attribute = .{ .name = "$!inherited" };
        const Row = struct { kind: Kind, message: []const u8 };
        const rows = [_]Row{
            .{ .kind = .int64, .message = "While composing Composed: Duplicate box_target for native int: attributes 1 and 2" },
            .{ .kind = .num64, .message = "While composing Composed: Duplicate box_target for native num: attributes 1 and 2" },
            .{ .kind = .str, .message = "While composing Composed: Duplicate box_target for native str: attributes 1 and 2" },
        };
        for (rows, 0..) |row, row_index| {
            errdefer std.debug.print("row {d}\n", .{row_index});
            const first: Attribute = .{ .name = "$!first", .kind = row.kind, .box_target = true };
            const second: Attribute = .{ .name = "$!second", .kind = row.kind, .box_target = true };
            // The child class first, as a class HOW lists them: the parent's
            // attribute gets slot 0.
            const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{ &.{ first, second }, &.{inherited} }) });
            try result.expectThrew(row.message);
            try result.expectHas("state: no REPR data\n");
        }
    }
}

test "a flattened attribute is refused as a delegate, whatever its type boxes" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB71: the test was "the attribute's type boxes no primitive", which
        // a flattened type that is no box passes too (a NativeCall type here).
        // The delegated operations then used the attribute's bytes as an
        // object pointer.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const positional_refusal = "While composing Composed: Positional delegate attribute must be a reference type";
        const associative_refusal = "While composing Composed: Associative delegate attribute must be a reference type";
        const Row = struct { attribute: Attribute, message: ?[]const u8 };
        const rows = [_]Row{
            .{ .attribute = .{ .name = "$!delegate", .kind = .native_call, .positional_delegate = true }, .message = positional_refusal },
            .{ .attribute = .{ .name = "$!delegate", .kind = .native_call, .associative_delegate = true }, .message = associative_refusal },
            // A flattened box was refused before, and a reference is taken.
            .{ .attribute = .{ .name = "$!delegate", .kind = .int64, .positional_delegate = true }, .message = positional_refusal },
            .{ .attribute = .{ .name = "$!delegate", .kind = .str, .associative_delegate = true }, .message = associative_refusal },
            .{ .attribute = .{ .name = "$!delegate", .positional_delegate = true }, .message = null },
            .{ .attribute = .{ .name = "$!delegate", .associative_delegate = true }, .message = null },
        };
        for (rows, 0..) |row, row_index| {
            errdefer std.debug.print("row {d}\n", .{row_index});
            const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{&.{row.attribute}}) });
            if (row.message) |message| {
                try result.expectThrew(message);
                try result.expectHas("state: no REPR data\n");
            } else {
                try result.expectReturned();
                try result.expectHas("state: 1 attributes, size 40\n");
            }
        }
    }
}

// ---- positional delegation --------------------------------------------------------

/// In a child: an object of a class `Sliced` with one reference attribute,
/// a positional delegate when `with_delegate`, bound to a list of four;
/// then the REPR's slice of it into an object of the same type, which is
/// what the slice op passes.
fn sliceInChild(tc: *c.MVMThreadContext, with_delegate: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const sliced_type = newOpaqueType(tc, "Sliced");
    c.MVM_repr_compose(tc, sliced_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{.{ .name = "$!list", .positional_delegate = with_delegate }} }}));
    const st: *c.MVMSTable = sliced_type.st;
    const source: *Object = c.MVM_repr_alloc_init(tc, sliced_type);
    const list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (0..4) |element| c.MVM_repr_push_o(tc, list, c.MVM_repr_box_int(tc, boot_types.BOOTInt, @intCast(element)));
    st.REPR.*.attr_funcs.bind_attribute.?(tc, st, source, bodyOf(source), key, vmString(tc, "$!list"), c.MVM_NO_HINT, .{ .o = list }, c.MVM_reg_obj);
    if (with_delegate) childPrint("elems through the delegate: {d}\n", .{c.MVM_repr_elems(tc, source)});
    const dest: *Object = c.MVM_repr_alloc_init(tc, sliced_type);
    st.REPR.*.pos_funcs.slice.?(tc, st, source, bodyOf(source), dest, 0, 1);
}

test "a slice of an object with a positional delegate is refused" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB22: the slice was handed on to the delegate with the op's `dest`,
        // an object of the P6opaque type, which the array's slice then filled
        // in as an array (a size read from the object's attribute bytes, and
        // an allocation of that many).
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const delegating = try childRun(sliceInChild, .{ tc, true });
        try delegating.expectHas("elems through the delegate: 4\n");
        try delegating.expectThrew("This type (Sliced) does not support slice: its positional operations are delegated");
        const plain = try childRun(sliceInChild, .{ tc, false });
        try plain.expectThrew("This type (Sliced) does not support positional operations");
    }
}

// ---- elems of another REPR's object ------------------------------------------------

/// Where `continuationElemsInChild` puts its continuation: each is an
/// object whose REPR P6opaque asks for `elems`.
const ContinuationPlace = enum {
    positional_delegate,
    associative_delegate,
    /// The value of the protocol's `attribute` key, the list of classes.
    class_list,
    /// The attributes of a class.
    attribute_list,
    /// The parents of a class.
    parent_list,

    fn isDelegate(place: ContinuationPlace) bool {
        return place == .positional_delegate or place == .associative_delegate;
    }
};

/// In a child: a continuation (one that holds no stack yet, as
/// src/core/continuation.c allocates it) at `place`. For a delegate, a
/// class `Holder` with one reference attribute that delegates, bound to the
/// continuation, and then the REPR's elems of the object. For a list of the
/// protocol, the compose of `Holder` with the continuation as that list;
/// the exit report prints what the type holds.
fn continuationElemsInChild(tc: *c.MVMThreadContext, place: ContinuationPlace) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const holder_type = newOpaqueType(tc, "Holder");
    const st: *c.MVMSTable = holder_type.st;
    const continuation: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTContinuation);
    if (place.isDelegate()) {
        const delegate_attribute: Attribute = .{
            .name = "$!delegate",
            .positional_delegate = place == .positional_delegate,
            .associative_delegate = place == .associative_delegate,
        };
        c.MVM_repr_compose(tc, holder_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{delegate_attribute} }}));
        const holder: *Object = c.MVM_repr_alloc_init(tc, holder_type);
        st.REPR.*.attr_funcs.bind_attribute.?(tc, st, holder, bodyOf(holder), key, vmString(tc, "$!delegate"), c.MVM_NO_HINT, .{ .o = continuation }, c.MVM_reg_obj);
        childPrint("elems {d}\n", .{st.REPR.*.elems.?(tc, st, holder, bodyOf(holder))});
        return;
    }
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, key);
    c.MVM_repr_push_o(tc, class_info, if (place == .attribute_list) continuation else c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    c.MVM_repr_push_o(tc, class_info, if (place == .parent_list) continuation else c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_list, class_info);
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, tc.instance.*.str_consts.attribute, if (place == .class_list) continuation else class_list);
    watched_st = st;
    int_test.child_exit_report = &reportWatchedType;
    c.MVM_repr_compose(tc, holder_type, info);
}

test "a continuation as a delegate or as a list of the protocol is refused by elems' default function" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB240: MVMContinuation.c's table had NULL for `elems`, the one
        // core REPR's that did. P6opaque's elems (for its delegate) and its
        // compose (for the three lists) call the slot of whatever object
        // they are given, so the C jumped to address 0 and the Zig read it
        // (`moar.nullDeref`): SIGSEGV in all five places. The table has
        // MVM_REPR_DEFAULT_ELEMS now, and the five are its throw; compose
        // has allocated nothing by then.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        for (std.enums.values(ContinuationPlace)) |place| {
            errdefer std.debug.print("place: {s}\n", .{@tagName(place)});
            const result = try childRun(continuationElemsInChild, .{ tc, place });
            errdefer std.debug.print("signal {?}, exit {?}\n", .{ result.signal, result.exit_code });
            try result.expectThrew("This representation (MVMContinuation) does not support elems (for type BOOTContinuation)");
            if (!place.isDelegate()) try result.expectHas("state: no REPR data\n");
        }
    }
}

// ---- the offset of an attribute ----------------------------------------------------

/// What `attributeOffsetInChild` asks for an offset.
const OffsetQuestion = enum {
    /// An attribute the class has.
    known_name,
    /// A name the class does not have.
    missing_name,
    /// A P6opaque type that is not composed.
    not_composed,
    /// A type of another REPR (BOOTArray).
    not_p6opaque,
};

/// In a child: `MVM_p6opaque_attr_offset`, or its sibling that also gives
/// the argument kind, for `question` on a class `Holder` with one attribute
/// `$!value` of `attribute_kind`.
fn attributeOffsetInChild(tc: *c.MVMThreadContext, question: OffsetQuestion, with_arg_type: bool, attribute_kind: Kind) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const holder = newOpaqueType(tc, "Holder");
    c.MVM_repr_compose(tc, holder, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{.{ .name = "$!value", .kind = attribute_kind }} }}));
    const asked_type: *Object = switch (question) {
        .known_name, .missing_name => holder,
        .not_composed => newOpaqueType(tc, "NotComposed"),
        .not_p6opaque => tc.instance.*.boot_types.BOOTArray,
    };
    const name = vmString(tc, if (question == .missing_name) "$!no_such" else "$!value");
    var offset: usize = 0;
    if (with_arg_type) {
        var arg_type: c.MVMCallsiteFlags = 0;
        side_under_test.attr_offset_and_arg_type(tc, asked_type, key, name, &offset, &arg_type);
        childPrint("offset {d}, argument kind {d}\n", .{ offset, arg_type });
    } else {
        offset = side_under_test.attr_offset(tc, asked_type, key, name);
        childPrint("offset {d}\n", .{offset});
    }
}

test "the offset of an attribute is refused for what has none" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB62 and row 3 of the P6opaque table: `MVM_p6opaque_attr_offset`
        // read the REPR data of any type as a composed P6opaque's (a NULL for
        // a type not composed, another REPR's data for a type of another
        // REPR) and indexed the offsets with the -1 of a name the class does
        // not have. Its caller is the container spec `value_desc_cont`, with
        // the type and the names that `setcontspec` was given. The sibling
        // checked the name and not the type.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const not_composed = "P6opaque: must compose NotComposed before asking for the offset of an attribute";
        const not_p6opaque = "P6opaque: cannot get the offset of an attribute of BOOTArray, a type of the representation VMArray";
        const Row = struct { question: OffsetQuestion, with_arg_type: bool = false, attribute_kind: Kind = .int64, message: ?[]const u8, printed: []const u8 = "" };
        const rows = [_]Row{
            .{ .question = .known_name, .message = null, .printed = "offset 8\n" },
            .{ .question = .missing_name, .message = "P6opaque: no such attribute '$!no_such' on type Key in a Holder when trying to get the offset of" },
            .{ .question = .not_composed, .message = not_composed },
            .{ .question = .not_p6opaque, .message = not_p6opaque },
            // 2 is MVM_CALLSITE_ARG_INT.
            .{ .question = .known_name, .with_arg_type = true, .message = null, .printed = "offset 8, argument kind 2\n" },
            .{ .question = .missing_name, .with_arg_type = true, .message = "P6opaque: no such attribute '$!no_such' on type Key in a Holder when trying to get a value" },
            .{ .question = .not_composed, .with_arg_type = true, .message = not_composed },
            .{ .question = .not_p6opaque, .with_arg_type = true, .message = not_p6opaque },
            // OB31: a dispatcher reads a tracked attribute as 64 bits, so the
            // sibling (dispatcher-track-attr's only helper) refuses a narrower
            // native; the offset alone is given as before. A 64-bit num (4 is
            // MVM_CALLSITE_ARG_NUM) and a reference (1, MVM_CALLSITE_ARG_OBJ)
            // are given their kind.
            .{ .question = .known_name, .attribute_kind = .int8, .message = null, .printed = "offset 8\n" },
            .{ .question = .known_name, .with_arg_type = true, .attribute_kind = .int8, .message = "Cannot use dispatcher-track-attr on a native attribute narrower than 64 bits (attribute $!value is 8 bits)" },
            .{ .question = .known_name, .with_arg_type = true, .attribute_kind = .num64, .message = null, .printed = "offset 8, argument kind 4\n" },
            .{ .question = .known_name, .with_arg_type = true, .attribute_kind = .object, .message = null, .printed = "offset 8, argument kind 1\n" },
        };
        for (rows, 0..) |row, row_index| {
            errdefer std.debug.print("row {d}\n", .{row_index});
            const result = try childRun(attributeOffsetInChild, .{ tc, row.question, row.with_arg_type, row.attribute_kind });
            if (row.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(row.printed);
        }
    }
}

// ---- whether a box keeps every value ------------------------------------------------

test "box_keeps_value: a big integer or a 64-bit native box target keeps every value" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB29: the specialiser turned a box/unbox pair into a set whatever the
        // box type kept; it now asks MVM_p6opaque_box_keeps_value for a
        // P6opaque box type, which answers from the box target of the kind.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);
        const types = Types.make(tc);

        const Row = struct { target: ?Kind, int: bool, uint: bool, num: bool };
        const rows = [_]Row{
            .{ .target = .bigint, .int = true, .uint = true, .num = false },
            .{ .target = .int64, .int = true, .uint = true, .num = false },
            .{ .target = .int8, .int = false, .uint = false, .num = false },
            .{ .target = .num64, .int = false, .uint = false, .num = true },
            .{ .target = .str, .int = false, .uint = false, .num = false },
            // No box target at all.
            .{ .target = null, .int = false, .uint = false, .num = false },
        };
        for (rows, 0..) |row, row_index| {
            errdefer std.debug.print("row {d}\n", .{row_index});
            const key = newOpaqueType(tc, "Key");
            const boxer = newOpaqueType(tc, "Boxer");
            const attributes: []const Attribute = if (row.target) |kind|
                &.{.{ .name = "$!value", .kind = kind, .box_target = true }}
            else
                &.{.{ .name = "$!value" }};
            c.MVM_repr_compose(tc, boxer, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = attributes }}));
            try expectEqual(@as(c.MVMint32, @intFromBool(row.int)), side_under_test.box_keeps_value(tc, boxer.st, c.MVM_reg_int64));
            try expectEqual(@as(c.MVMint32, @intFromBool(row.uint)), side_under_test.box_keeps_value(tc, boxer.st, c.MVM_reg_uint64));
            try expectEqual(@as(c.MVMint32, @intFromBool(row.num)), side_under_test.box_keeps_value(tc, boxer.st, c.MVM_reg_num64));
        }
        // A type that is not composed has no REPR data: no.
        try expectEqual(@as(c.MVMint32, 0), side_under_test.box_keeps_value(tc, newOpaqueType(tc, "NotComposed").st, c.MVM_reg_int64));
    }
}

// ---- attrinited ---------------------------------------------------------------------

/// In a child: `is_attribute_initialized` on a type that is not composed.
fn attributeInitializedOfUncomposedInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const key = newOpaqueType(tc, "Key");
    const not_composed = newOpaqueType(tc, "NotComposed");
    var body = std.mem.zeroes(c.MVMP6opaqueBody);
    const answer = opaqueOps(tc).attr_funcs.is_attribute_initialized.?(tc, not_composed.st, &body, key, vmString(tc, "$!value"), c.MVM_NO_HINT);
    childPrint("answered {d}\n", .{answer});
}

test "is_attribute_initialized: 1 for a flattened attribute, the pointer for a reference and a native string" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 7 of the P6opaque table: the answer for every attribute was
        // "the eight bytes at its offset are not zero". For an integer or a
        // number that is "its value is not 0", for an attribute narrower than
        // a pointer it takes in the bytes of the attributes after it, and for
        // the last narrow attribute of a body it reads past the body.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const key = newOpaqueType(tc, "Key");
        const holder = newOpaqueType(tc, "Holder");
        c.MVM_repr_compose(tc, holder, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{
            .{ .name = "$!object" },
            .{ .name = "$!int", .kind = .int64 },
            .{ .name = "$!num", .kind = .num64 },
            .{ .name = "$!narrow", .kind = .int8 },
            .{ .name = "$!narrow_too", .kind = .int8 },
            .{ .name = "$!str", .kind = .str },
            .{ .name = "$!last_narrow", .kind = .int8 },
        } }}));
        const st: *c.MVMSTable = holder.st;
        const attr_funcs = &st.REPR.*.attr_funcs;
        const object: *Object = c.MVM_repr_alloc_init(tc, holder);
        const Asked = struct { name: [*:0]const u8, fresh: i64, bound: i64 };
        const asked = [_]Asked{
            .{ .name = "$!object", .fresh = 0, .bound = 1 },
            .{ .name = "$!int", .fresh = 1, .bound = 1 },
            .{ .name = "$!num", .fresh = 1, .bound = 1 },
            .{ .name = "$!narrow", .fresh = 1, .bound = 1 },
            .{ .name = "$!narrow_too", .fresh = 1, .bound = 1 },
            .{ .name = "$!str", .fresh = 0, .bound = 1 },
            .{ .name = "$!last_narrow", .fresh = 1, .bound = 1 },
        };
        for (asked) |attribute| {
            errdefer std.debug.print("{s}, fresh\n", .{attribute.name});
            try expectEqual(attribute.fresh, attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), key, vmString(tc, attribute.name), c.MVM_NO_HINT));
        }
        // Bound: the reference and the string to something, the integers and
        // the number to zero.
        attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!object"), c.MVM_NO_HINT, .{ .o = holder }, c.MVM_reg_obj);
        attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!str"), c.MVM_NO_HINT, .{ .s = vmString(tc, "text") }, c.MVM_reg_str);
        for ([_][*:0]const u8{ "$!int", "$!narrow", "$!narrow_too", "$!last_narrow" }) |name|
            attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, name), c.MVM_NO_HINT, .{ .i64 = 0 }, c.MVM_reg_int64);
        attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!num"), c.MVM_NO_HINT, .{ .n64 = 0.0 }, c.MVM_reg_num64);
        for (asked) |attribute| {
            errdefer std.debug.print("{s}, bound\n", .{attribute.name});
            try expectEqual(attribute.bound, attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), key, vmString(tc, attribute.name), c.MVM_NO_HINT));
        }

        // The refusal for a type that is not composed named another function.
        const uncomposed = try childRun(attributeInitializedOfUncomposedInChild, .{tc});
        try uncomposed.expectThrew("P6opaque: must compose NotComposed before using is_attribute_initialized");
    }
}

// ---- compose: checks first, then allocates -----------------------------------------

/// A type `Composed` of two classes, with every kind of attribute.
const EveryKind = struct { composed_type: *Object, parent_key: *Object, child_key: *Object };

fn composeEveryKind(tc: *c.MVMThreadContext, types: *const Types) EveryKind {
    const parent_key = newOpaqueType(tc, "ParentKey");
    const child_key = newOpaqueType(tc, "ChildKey");
    const composed_type = newOpaqueType(tc, "Composed");
    // Most derived first; the layout starts with the last class.
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, types, &.{
        .{ .key = child_key, .parent_count = 2, .attributes = &.{
            .{ .name = "$!big", .kind = .bigint, .box_target = true },
            .{ .name = "$!narrow", .kind = .int8 },
            .{ .name = "$!hash", .associative_delegate = true },
        } },
        .{ .key = parent_key, .attributes = &.{
            .{ .name = "$!list", .positional_delegate = true, .auto_viv = true },
            .{ .name = "$!text", .kind = .str, .box_target = true },
            .{ .name = "$!count", .kind = .int64 },
            .{ .name = "$!ratio", .kind = .num64, .box_target = true },
        } },
    }));
    return .{ .composed_type = composed_type, .parent_key = parent_key, .child_key = child_key };
}

test "compose fills the REPR data of a child class with every kind of attribute" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // What compose leaves for a type of two classes, table by table. It
        // holds before and after compose was made to check the whole protocol
        // before it allocates (rows 4 and 5 of the P6opaque table), and is
        // here to hold that rewrite to what the function did.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const every_kind = composeEveryKind(tc, &types);
        const parent_key = every_kind.parent_key;
        const child_key = every_kind.child_key;
        const composed_type = every_kind.composed_type;
        const st: *c.MVMSTable = composed_type.st;
        const repr_data = reprDataOf(st).?;

        try expectEqual(@as(u16, 7), repr_data.num_attributes);
        try expectEqual(@as(u16, 1), repr_data.mi);
        // The body starts with the pointer to a replaced body; then the
        // parent's list, str, int and num, then the child's big integer, its
        // byte and its hash.
        try std.testing.expectEqualSlices(u16, &.{ 8, 16, 24, 32, 40, 48, 56 }, repr_data.attribute_offsets[0..7]);
        try expectEqual(@as(u32, @sizeOf(c.MVMObject) + 64), st.size);
        const expected_flattened = [_]?*c.MVMSTable{ null, types.str.st, types.int64.st, types.num64.st, types.bigint.st, types.int8.st, null };
        for (expected_flattened, 0..) |expected_st, slot| try expectEqual(@intFromPtr(expected_st), @intFromPtr(repr_data.flattened_stables[slot]));
        try expectEqual(@as(u16, 2), repr_data.gc_obj_mark_offsets_count);
        try std.testing.expectEqualSlices(u16, &.{ 8, 56 }, repr_data.gc_obj_mark_offsets[0..2]);
        try expect(repr_data.auto_viv_values[0] != null);
        for (1..7) |slot| try expect(repr_data.auto_viv_values[slot] == null);

        // The big integer is the integer box: a type has one.
        try expectEqual(@as(i16, 4), repr_data.unbox_int_slot);
        try expectEqual(@as(i16, -1), repr_data.unbox_uint_slot);
        try expectEqual(@as(i16, 3), repr_data.unbox_num_slot);
        try expectEqual(@as(i16, 1), repr_data.unbox_str_slot);
        try expectEqual(@as(i16, 0), repr_data.pos_del_slot);
        try expectEqual(@as(i16, 6), repr_data.ass_del_slot);
        // By REPR: the three box targets and no other entry.
        for (0..c.MVM_REPR_MAX_COUNT) |repr_id| {
            const expected_slot: u16 = switch (repr_id) {
                c.MVM_REPR_ID_P6str => 1,
                c.MVM_REPR_ID_P6num => 3,
                c.MVM_REPR_ID_P6bigint => 4,
                else => 0xffff,
            };
            try expectEqual(expected_slot, repr_data.unbox_slots[repr_id]);
        }

        // The name map: the parent's entry, the child's, and the end mark.
        const name_map = repr_data.name_to_index_mapping;
        try expectEqual(@intFromPtr(parent_key), @intFromPtr(name_map[0].class_key));
        try expectEqual(@as(u32, 4), name_map[0].num_attrs);
        try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2, 3 }, name_map[0].slots[0..4]);
        try expectEqual(@intFromPtr(child_key), @intFromPtr(name_map[1].class_key));
        try expectEqual(@as(u32, 3), name_map[1].num_attrs);
        try std.testing.expectEqualSlices(u16, &.{ 4, 5, 6 }, name_map[1].slots[0..3]);
        try expect(name_map[2].class_key == null);
        try expect(c.MVM_string_equal(tc, name_map[0].names[1], vmString(tc, "$!text")) != 0);
        try expect(c.MVM_string_equal(tc, name_map[1].names[0], vmString(tc, "$!big")) != 0);

        // The slots another REPR initializes, marks and cleans, each list
        // ended by -1: the big integer is initialized and cleaned, the string
        // marked.
        try std.testing.expectEqualSlices(i16, &.{ 4, -1 }, repr_data.initialize_slots[0..2]);
        try std.testing.expectEqualSlices(i16, &.{ 1, -1 }, repr_data.gc_mark_slots[0..2]);
        try std.testing.expectEqualSlices(i16, &.{ 4, -1 }, repr_data.gc_cleanup_slots[0..2]);
        try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_INT | c.MVM_STORAGE_SPEC_CAN_BOX_NUM | c.MVM_STORAGE_SPEC_CAN_BOX_STR), repr_data.storage_spec.can_box);
    }
}

/// What stands where the name of an attribute should be.
const FaultyName = enum {
    /// A list of the VM's: its unbox to a string throws.
    list,
    /// A P6str box that holds no string: its unbox answers null.
    box_of_no_string,
    /// The type object of the VM's strings: not null, and not a string.
    string_type_object,
};

/// In a child: a type composed from one class of `attribute_count`
/// reference attributes, of which the last has `faulty_name` for its
/// name. The exit report prints what the type holds and what the throw
/// left allocated.
fn composeWithFaultyLastNameInChild(tc: *c.MVMThreadContext, attribute_count: usize, faulty_name: FaultyName) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const key = newOpaqueType(tc, "Key");
    const composed_type = newOpaqueType(tc, "Composed");
    const name = vmString(tc, "$!attribute");
    const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (0..attribute_count) |attribute_index| {
        const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        const name_object: *Object = if (attribute_index + 1 < attribute_count) @ptrCast(name) else switch (faulty_name) {
            .list => c.MVM_repr_alloc_init(tc, boot_types.BOOTArray),
            .box_of_no_string => c.MVM_repr_alloc_init(tc, boot_types.BOOTStr),
            .string_type_object => tc.instance.*.VMString,
        };
        c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, name_object);
        c.MVM_repr_push_o(tc, attribute_list, attribute_info);
    }
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, key);
    c.MVM_repr_push_o(tc, class_info, attribute_list);
    c.MVM_repr_push_o(tc, class_info, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_list, class_info);
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, str_consts.attribute, class_list);

    watched_st = composed_type.st;
    int_test.child_exit_report = &reportTypeAndLiveBytes;
    live_bytes_before_call = liveAllocatedBytes();
    c.MVM_repr_compose(tc, composed_type, info);
}

fn reportTypeAndLiveBytes() void {
    reportWatchedType();
    reportLiveBytesGrowth();
}

test "a compose that something it calls makes throw leaves no block behind" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 5 of the P6opaque table: compose allocated the REPR data and its
        // tables and then read the protocol, and freed them only where it
        // threw itself. A throw of a function it calls (here the read of a
        // name that is no string, in the last of 8,000 attributes) left them
        // allocated and referenced by nothing: about 290 KiB for this class.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(composeWithFaultyLastNameInChild, .{ tc, 8000, .list });
        try result.expectThrew("This representation (VMArray) cannot unbox to a native string (for type BOOTArray)");
        try result.expectHas("state: no REPR data\n");
        if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
    }
    // Without the heap's walk the blocks were not measured, on either side.
    if (liveAllocatedBytes() == null) return error.SkipZigTest;
}

test "compose refuses a name that holds no string" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // A box of a null string and a type object of the VM's string type are
        // not null objects, and compose stored the one's null and the other
        // itself as the attribute's name: the type composed, and every lookup
        // of an attribute of that class, by any name, threw in the comparison
        // with that entry.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        for ([_]FaultyName{ .box_of_no_string, .string_type_object }) |faulty_name| {
            errdefer std.debug.print("name: {s}\n", .{@tagName(faulty_name)});
            const result = try childRun(composeWithFaultyLastNameInChild, .{ tc, 3, faulty_name });
            try result.expectThrew("P6opaque: Composed missing attribute name for attribute 2");
            try result.expectHas("state: no REPR data\n");
            if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

// ---- rows of serialized REPR data --------------------------------------------------

/// The version of the serialization format that the rows are written in
/// (CURRENT_VERSION of serialization.c, and its MIN_VERSION: the reader
/// refuses any other). A row of it has the slot of the unsigned box.
const row_version = 24;

/// A serialization context, a string heap and a writer over them, set up
/// as `MVM_serialization_serialize` sets its writer up, so that a test can
/// write a row of REPR data: with P6opaque's `serialize_repr_data`, or
/// number by number with `writeRow`. The writer puts every STable and
/// object it is given a reference to into the context, where a `RowReader`
/// finds them.
const RowWriter = struct {
    sc: *c.MVMSerializationContext,
    grow: GrowBuffer,

    fn init(row_writer: *RowWriter, tc: *c.MVMThreadContext) void {
        const boot_types = &tc.instance.*.boot_types;
        row_writer.sc = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "p6opaque-test-rows"))));
        c.MVM_sc_set_description(tc, row_writer.sc, vmString(tc, "test rows"));
        row_writer.grow.init();
        const writer = &row_writer.grow.writer;
        writer.root.version = row_version;
        writer.root.sc = row_writer.sc;
        writer.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
        // Entry 0 of a heap is the null string.
        c.MVM_repr_push_s(tc, writer.root.string_heap, null);
        writer.seen_strings = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    }
    fn deinit(row_writer: *RowWriter) void {
        row_writer.grow.deinit();
    }
    /// Puts `string` into the heap, as the writer does for a string it
    /// has not seen. The writer's own way to note the heap index boxes it
    /// in the type of the running frame's language, and a test has no
    /// frame; with the string noted here, the writer only looks it up.
    fn noteString(row_writer: *RowWriter, tc: *c.MVMThreadContext, string: *c.MVMString) void {
        const writer = &row_writer.grow.writer;
        if (c.MVM_repr_exists_key(tc, writer.seen_strings, string) != 0) return;
        const heap_index: i64 = @intCast(c.MVM_repr_elems(tc, writer.root.string_heap));
        c.MVM_repr_bind_pos_s(tc, writer.root.string_heap, heap_index, string);
        c.MVM_repr_bind_key_o(tc, writer.seen_strings, string, c.MVM_repr_box_int(tc, tc.instance.*.boot_types.BOOTInt, heap_index));
    }
    /// Notes every attribute name of a composed type, for a call of
    /// `serialize_repr_data`.
    fn noteNamesOf(row_writer: *RowWriter, tc: *c.MVMThreadContext, repr_data: *const ReprData) void {
        var entry: [*]const c.MVMP6opaqueNameMap = repr_data.name_to_index_mapping;
        while (entry[0].class_key != null) : (entry += 1) {
            for (0..entry[0].num_attrs) |name_index| row_writer.noteString(tc, entry[0].names[name_index]);
        }
    }
    fn written(row_writer: *const RowWriter) []u8 {
        return row_writer.grow.written();
    }
};

/// A reader over the bytes of a row, with the context and the string heap
/// of the `RowWriter` that wrote it. The reader itself is a block of the
/// VM's allocator, because a read that fails frees it. Not movable once
/// `init` has pointed the reader at this structure's fields.
const RowReader = struct {
    read_buffer: [*c]u8,
    read_offset: c.MVMint32,
    read_end: [*c]u8,
    reader: *c.MVMSerializationReader,

    fn init(row_reader: *RowReader, row_writer: *const RowWriter, bytes: []u8) void {
        row_reader.read_buffer = bytes.ptr;
        row_reader.read_offset = 0;
        row_reader.read_end = bytes.ptr + bytes.len;
        row_reader.reader = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMSerializationReader))));
        row_reader.reader.root.version = row_version;
        row_reader.reader.root.sc = row_writer.sc;
        row_reader.reader.root.string_heap = row_writer.grow.writer.root.string_heap;
        row_reader.reader.cur_read_buffer = &row_reader.read_buffer;
        row_reader.reader.cur_read_offset = &row_reader.read_offset;
        row_reader.reader.cur_read_end = &row_reader.read_end;
    }
};

/// An STable of P6opaque with no REPR data, as the reader gives one to
/// `deserialize_repr_data`, with the size its stub read.
fn unreadStable(tc: *c.MVMThreadContext, size: u32) c.MVMSTable {
    var st = std.mem.zeroes(c.MVMSTable);
    st.REPR = opaqueOps(tc);
    st.size = size;
    return st;
}

/// One attribute of a hand-written row.
const RowAttribute = struct {
    /// The type flattened into the slot; none for a reference.
    flattened: ?*Object = null,
    /// The value to auto-vivify the attribute with, written when the row
    /// has the list of them.
    auto_viv: ?*Object = null,
};

/// One name of a class of a hand-written row; a null name is written as
/// string 0 of the heap, the null string.
const RowName = struct { name: ?[*:0]const u8 = "$!attribute", slot: i64 };

/// One class of a hand-written row's name map.
const RowClass = struct {
    key: ?*Object,
    names: []const RowName = &.{},
    /// The count written before the names; that of `names` when null.
    written_name_count: ?i64 = null,
};

/// One pair of a row's list of box targets by REPR.
const UnboxPair = struct { repr_id: i64, slot: i64 };

/// A row of P6opaque REPR data, number by number as `serialize_repr_data`
/// writes it, so that a test can write what that function never would.
const ReprDataRow = struct {
    attributes: []const RowAttribute = &.{},
    /// The count the row starts with; that of `attributes` when null.
    written_attribute_count: ?i64 = null,
    mi: i64 = 0,
    with_auto_viv_values: bool = false,
    unbox_int_slot: i64 = -1,
    unbox_uint_slot: i64 = -1,
    unbox_num_slot: i64 = -1,
    unbox_str_slot: i64 = -1,
    /// The pairs of the list of box targets by REPR, before the pairs
    /// (0,0) that fill the list up to one pair for each attribute, as the
    /// writer fills it. When null the row says that it has no list.
    unbox_pairs: ?[]const UnboxPair = null,
    classes: []const RowClass = &.{},
    /// The count written before the classes; that of `classes` when null.
    written_class_count: ?i64 = null,
    positional_delegate_slot: i64 = -1,
    associative_delegate_slot: i64 = -1,
};

fn writeRow(tc: *c.MVMThreadContext, row_writer: *RowWriter, row: ReprDataRow) void {
    const writer = &row_writer.grow.writer;
    c.MVM_serialization_write_int(tc, writer, row.written_attribute_count orelse @as(i64, @intCast(row.attributes.len)));
    for (row.attributes) |attribute| {
        c.MVM_serialization_write_int(tc, writer, @intFromBool(attribute.flattened != null));
        if (attribute.flattened) |flattened_type| c.MVM_serialization_write_stable_ref(tc, writer, flattened_type.st);
    }
    c.MVM_serialization_write_int(tc, writer, row.mi);
    c.MVM_serialization_write_int(tc, writer, @intFromBool(row.with_auto_viv_values));
    if (row.with_auto_viv_values) {
        for (row.attributes) |attribute| c.MVM_serialization_write_ref(tc, writer, attribute.auto_viv);
    }
    c.MVM_serialization_write_int(tc, writer, row.unbox_int_slot);
    c.MVM_serialization_write_int(tc, writer, row.unbox_uint_slot);
    c.MVM_serialization_write_int(tc, writer, row.unbox_num_slot);
    c.MVM_serialization_write_int(tc, writer, row.unbox_str_slot);
    if (row.unbox_pairs) |unbox_pairs| {
        c.MVM_serialization_write_int(tc, writer, 1);
        for (unbox_pairs) |unbox_pair| {
            c.MVM_serialization_write_int(tc, writer, unbox_pair.repr_id);
            c.MVM_serialization_write_int(tc, writer, unbox_pair.slot);
        }
        for (unbox_pairs.len..@max(unbox_pairs.len, row.attributes.len)) |_| {
            c.MVM_serialization_write_int(tc, writer, 0);
            c.MVM_serialization_write_int(tc, writer, 0);
        }
    } else {
        c.MVM_serialization_write_int(tc, writer, 0);
    }
    c.MVM_serialization_write_int(tc, writer, row.written_class_count orelse @as(i64, @intCast(row.classes.len)));
    for (row.classes) |class| {
        c.MVM_serialization_write_ref(tc, writer, class.key);
        c.MVM_serialization_write_int(tc, writer, class.written_name_count orelse @as(i64, @intCast(class.names.len)));
        for (class.names) |row_name| {
            if (row_name.name) |name_text| {
                const name = vmString(tc, name_text);
                row_writer.noteString(tc, name);
                c.MVM_serialization_write_str(tc, writer, name);
            } else {
                c.MVM_serialization_write_str(tc, writer, null);
            }
            c.MVM_serialization_write_int(tc, writer, row_name.slot);
        }
    }
    c.MVM_serialization_write_int(tc, writer, row.positional_delegate_slot);
    c.MVM_serialization_write_int(tc, writer, row.associative_delegate_slot);
}

/// That `read` is the REPR data `composed` is, table by table, for a row
/// that `serialize_repr_data` wrote of `composed`. The references are the
/// same objects, but for an auto-vivification value, which a row holds a
/// copy of. A table that one of the two does not have is not read: compose
/// leaves the four tables of the attributes and a class's names and slots
/// NULL when there are none, and the reader the auto-vivification values
/// when the row has none (the NULL table in the header of
/// reprs/P6opaque.zig).
fn expectSameReprData(tc: *c.MVMThreadContext, composed: *const ReprData, read: *const ReprData) !void {
    const attribute_count: usize = composed.num_attributes;
    try expectEqual(composed.num_attributes, read.num_attributes);
    try expectEqual(composed.mi, read.mi);
    for (0..attribute_count) |slot| {
        try expectEqual(composed.attribute_offsets[slot], read.attribute_offsets[slot]);
        try expectEqual(@intFromPtr(composed.flattened_stables[slot]), @intFromPtr(read.flattened_stables[slot]));
        const composed_value: ?*Object = composed.auto_viv_values[slot];
        const read_value: ?*Object = if (read.auto_viv_values != null) read.auto_viv_values[slot] else null;
        try expectEqual(composed_value == null, read_value == null);
        if (read_value) |value| try expectEqual(@intFromPtr(composed_value.?.st), @intFromPtr(value.st));
    }
    try expectEqual(composed.gc_obj_mark_offsets_count, read.gc_obj_mark_offsets_count);
    for (0..composed.gc_obj_mark_offsets_count) |mark_index| try expectEqual(composed.gc_obj_mark_offsets[mark_index], read.gc_obj_mark_offsets[mark_index]);
    try expectEqual(composed.unbox_int_slot, read.unbox_int_slot);
    try expectEqual(composed.unbox_uint_slot, read.unbox_uint_slot);
    try expectEqual(composed.unbox_num_slot, read.unbox_num_slot);
    try expectEqual(composed.unbox_str_slot, read.unbox_str_slot);
    try expectEqual(composed.pos_del_slot, read.pos_del_slot);
    try expectEqual(composed.ass_del_slot, read.ass_del_slot);
    try expectEqual(composed.unbox_slots == null, read.unbox_slots == null);
    if (composed.unbox_slots != null) {
        // REPR id 0 too: the pairs (0,0) that fill a row's list were read
        // as "REPR 0 unboxes from slot 0" (row 2 of the P6opaque table).
        for (0..c.MVM_REPR_MAX_COUNT) |repr_id| try expectEqual(composed.unbox_slots[repr_id], read.unbox_slots[repr_id]);
    }
    var class_index: usize = 0;
    while (composed.name_to_index_mapping[class_index].class_key != null) : (class_index += 1) {
        const composed_entry = &composed.name_to_index_mapping[class_index];
        const read_entry = &read.name_to_index_mapping[class_index];
        try expectEqual(@intFromPtr(composed_entry.class_key), @intFromPtr(read_entry.class_key));
        try expectEqual(composed_entry.num_attrs, read_entry.num_attrs);
        for (0..composed_entry.num_attrs) |name_index| {
            try expectEqual(composed_entry.slots[name_index], read_entry.slots[name_index]);
            try expect(c.MVM_string_equal(tc, composed_entry.names[name_index], read_entry.names[name_index]) != 0);
        }
    }
    try expect(read.name_to_index_mapping[class_index].class_key == null);
    inline for (.{ "initialize_slots", "gc_mark_slots", "gc_cleanup_slots" }) |list_name| {
        const composed_list: [*]const i16 = @field(composed, list_name);
        const read_list: [*]const i16 = @field(read, list_name);
        var list_index: usize = 0;
        while (composed_list[list_index] != -1) : (list_index += 1) try expectEqual(composed_list[list_index], read_list[list_index]);
        try expectEqual(@as(i16, -1), read_list[list_index]);
    }
    try expectEqual(composed.storage_spec.can_box, read.storage_spec.can_box);
    try expectEqual(composed.storage_spec.inlineable, read.storage_spec.inlineable);
}

test "a row of REPR data is read into what compose made" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // The reader reads a row twice, once to check it with nothing
        // allocated and once into the REPR data (rows 4 and 5 of the P6opaque
        // table). This holds what it makes to what the type was composed as,
        // table by table, and that it leaves the read position at the row's
        // end and no temporary root behind (the second pass roots the
        // auto-vivification values it reads until the last read).
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const composed_st: *c.MVMSTable = composeEveryKind(tc, &types).composed_type.st;
        var row_writer: RowWriter = undefined;
        row_writer.init(tc);
        defer row_writer.deinit();
        row_writer.noteNamesOf(tc, reprDataOf(composed_st).?);
        opaqueOps(tc).serialize_repr_data.?(tc, composed_st, &row_writer.grow.writer);

        var read_st = unreadStable(tc, composed_st.size);
        var row_reader: RowReader = undefined;
        row_reader.init(&row_writer, row_writer.written());
        defer c.MVM_free(row_reader.reader);
        const temp_roots_before = tc.num_temproots;
        opaqueOps(tc).deserialize_repr_data.?(tc, &read_st, row_reader.reader);
        defer opaqueOps(tc).gc_free_repr_data.?(tc, &read_st);
        try expectEqual(temp_roots_before, tc.num_temproots);
        try expectEqual(row_writer.written().len, @as(usize, @intCast(row_reader.read_offset)));
        try expectSameReprData(tc, reprDataOf(composed_st).?, reprDataOf(&read_st).?);

        // Written again, what was read is the row it was read from. It was
        // not: the stored "REPR 0 unboxes from slot 0" was written as a pair
        // (0,0) before the pairs of the box targets.
        const first_row = try std.testing.allocator.dupe(u8, row_writer.written());
        defer std.testing.allocator.free(first_row);
        row_writer.grow.write_offset = 0;
        opaqueOps(tc).serialize_repr_data.?(tc, &read_st, &row_writer.grow.writer);
        try std.testing.expectEqualSlices(u8, first_row, row_writer.written());
    }
}

/// The STable a child reads a row into.
var child_read_st: c.MVMSTable = undefined;

/// In a child: the row of a type of one class with `attribute_count`
/// reference attributes, without its last byte, read into an STable. The
/// exit report prints what the STable holds and what the throw left
/// allocated.
fn readRowCutShortInChild(tc: *c.MVMThreadContext, attribute_count: usize) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const page_allocator = std.heap.page_allocator;
    const attributes = page_allocator.alloc(RowAttribute, attribute_count) catch unreachable;
    const names = page_allocator.alloc(RowName, attribute_count) catch unreachable;
    for (attributes, names, 0..) |*attribute, *row_name, slot| {
        attribute.* = .{};
        row_name.* = .{ .slot = @intCast(slot) };
    }
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    writeRow(tc, &row_writer, .{
        .attributes = attributes,
        .with_auto_viv_values = true,
        .classes = &.{.{ .key = newOpaqueType(tc, "Key"), .names = names }},
    });
    const row = row_writer.written();
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, row[0 .. row.len - 1]);
    child_read_st = unreadStable(tc, @intCast(@sizeOf(c.MVMObject) + 8 + 8 * attribute_count));
    watched_st = &child_read_st;
    int_test.child_exit_report = &reportTypeAndLiveBytes;
    live_bytes_before_call = liveAllocatedBytes();
    opaqueOps(tc).deserialize_repr_data.?(tc, &child_read_st, row_reader.reader);
}

test "a row that ends before its last number leaves no block behind" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 4 of the P6opaque table and OB55's item: the reader allocated
        // the REPR data and its tables as it went, and a read that threw
        // (here the last one, past the row's end) left all of them allocated
        // and referenced by nothing: about 200 KiB for a row of 8,000
        // attributes.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(readRowCutShortInChild, .{ tc, 8000 });
        try result.expectThrew("Read past end of serialization data buffer");
        try result.expectHas("state: no REPR data\n");
        if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
    }
    // Without the heap's walk the blocks were not measured, on either side.
    if (liveAllocatedBytes() == null) return error.SkipZigTest;
}

// ---- the limits of a type ----------------------------------------------------------

/// What a child composes for a test of the limits.
const LimitProtocol = struct {
    /// Attributes of the one class with attributes.
    reference_attributes: usize = 0,
    byte_attributes: usize = 0,
    /// Classes without attributes after it.
    empty_classes: usize = 0,
};

/// In a child: a type `Composed` composed from `protocol`. The exit report
/// prints what the type holds.
fn composeLimitInChild(tc: *c.MVMThreadContext, protocol: LimitProtocol) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const page_allocator = std.heap.page_allocator;
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const attributes = page_allocator.alloc(Attribute, protocol.reference_attributes + protocol.byte_attributes) catch unreachable;
    for (attributes, 0..) |*attribute, attribute_index| {
        attribute.* = .{ .name = "$!attribute", .kind = if (attribute_index < protocol.reference_attributes) .object else .int8 };
    }
    const classes = page_allocator.alloc(Class, 1 + protocol.empty_classes) catch unreachable;
    classes[0] = .{ .key = key, .attributes = attributes };
    for (classes[1..]) |*class| class.* = .{ .key = key, .attributes = &.{} };
    const composed_type = newOpaqueType(tc, "Composed");
    watched_st = composed_type.st;
    int_test.child_exit_report = &reportWatchedType;
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, classes));
}

test "compose refuses a type beyond the limits of a layout" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 10 of the P6opaque table and OB65: nothing checked a type
        // against the 16 bits its offsets, its objects' size and its slot
        // numbers are held in. A type of 8,188 reference attributes was
        // composed with a size of 65,536, which an object's header holds as 0.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const Limit = struct { protocol: LimitProtocol, message: ?[]const u8, state: []const u8 = "state: no REPR data\n" };
        const limits = [_]Limit{
            // 24 bytes of header, 8 for a replaced body, 8,187 pointers.
            .{ .protocol = .{ .reference_attributes = 8187 }, .message = null, .state = "state: 8187 attributes, size 65528\n" },
            .{ .protocol = .{ .reference_attributes = 8187, .byte_attributes = 1 }, .message = "While composing Composed: Object too large (65536 bytes); an object can have 65528 at most" },
            .{ .protocol = .{ .reference_attributes = 8188 }, .message = "While composing Composed: Object too large (65536 bytes); an object can have 65528 at most" },
            .{ .protocol = .{ .byte_attributes = 32768 }, .message = null, .state = "state: 32768 attributes, size 32800\n" },
            .{ .protocol = .{ .byte_attributes = 32769 }, .message = "While composing Composed: Too many attributes (32769); a type can have 32768 at most" },
            // Too many attributes is said before too large.
            .{ .protocol = .{ .reference_attributes = 32769 }, .message = "While composing Composed: Too many attributes (32769); a type can have 32768 at most" },
            .{ .protocol = .{ .reference_attributes = 1, .empty_classes = 65534 }, .message = null, .state = "state: 1 attributes, size 40\n" },
            .{ .protocol = .{ .reference_attributes = 1, .empty_classes = 65535 }, .message = "While composing Composed: Too many classes (65536); a type can have 65535 at most" },
        };
        for (limits, 0..) |limit, limit_index| {
            errdefer std.debug.print("limit {d}\n", .{limit_index});
            const result = try childRun(composeLimitInChild, .{ tc, limit.protocol });
            if (limit.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(limit.state);
        }
    }
}

/// Which of the two functions that read a row of REPR data a child calls.
const ReadSlot = enum { repr_data, stable_size };

/// In a child: `row` written and then read into an STable of `held_size`
/// bytes without REPR data, by `deserialize_repr_data` or by
/// `deserialize_stable_size`. Prints `read, size N` when the read returns;
/// the exit report prints what the STable holds and what was left
/// allocated.
fn readRowInChild(tc: *c.MVMThreadContext, row: ReprDataRow, read_slot: ReadSlot, held_size: u32) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    writeRow(tc, &row_writer, row);
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, row_writer.written());
    child_read_st = unreadStable(tc, held_size);
    watched_st = &child_read_st;
    int_test.child_exit_report = &reportTypeAndLiveBytes;
    live_bytes_before_call = liveAllocatedBytes();
    switch (read_slot) {
        .repr_data => opaqueOps(tc).deserialize_repr_data.?(tc, &child_read_st, row_reader.reader),
        .stable_size => opaqueOps(tc).deserialize_stable_size.?(tc, &child_read_st, row_reader.reader),
    }
    childPrint("read, size {d}\n", .{child_read_st.size});
    if (reprDataOf(&child_read_st)) |repr_data| {
        if (repr_data.unbox_slots == null) return childPrint("unbox slots: no list\n", .{});
        childPrint("unbox slots:", .{});
        for (0..c.MVM_REPR_MAX_COUNT) |repr_id| {
            if (repr_data.unbox_slots[repr_id] != 0xffff) childPrint(" {d}={d}", .{ repr_id, repr_data.unbox_slots[repr_id] });
        }
        childPrint("\n", .{});
    }
}

/// `count` reference attributes, for a row.
fn referenceAttributes(count: usize) []const RowAttribute {
    const attributes = std.heap.page_allocator.alloc(RowAttribute, count) catch unreachable;
    for (attributes) |*attribute| attribute.* = .{};
    return attributes;
}

test "the reader refuses a row beyond the limits of a layout" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB65 and OB55's "sized from an unchecked count": the reader cut the
        // number of attributes and the number of classes to 16 bits without a
        // look, so a row that says 65,539 was read as one of 3, and checked
        // no size.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const key = newOpaqueType(tc, "Key");
        const three = referenceAttributes(3);
        const three_names: []const RowName = &.{ .{ .slot = 0 }, .{ .slot = 1 }, .{ .slot = 2 } };
        const one_class: []const RowClass = &.{.{ .key = key, .names = three_names }};
        const too_large = "Serialization error: P6opaque's object size out of range (65536 bytes).";
        const Limit = struct { row: ReprDataRow, read_slot: ReadSlot = .repr_data, held_size: u32 = 56, message: ?[]const u8, printed: []const u8 = "state: no REPR data\n" };
        const limits = [_]Limit{
            .{ .row = .{ .attributes = three, .classes = one_class }, .message = null, .printed = "state: 3 attributes, size 56\n" },
            .{ .row = .{ .attributes = three, .classes = one_class }, .read_slot = .stable_size, .held_size = 0, .message = null, .printed = "read, size 56\n" },
            // The number of attributes.
            .{ .row = .{ .written_attribute_count = -1 }, .message = "Serialization error: P6opaque's number of attributes out of range (-1)." },
            .{ .row = .{ .written_attribute_count = -1 }, .read_slot = .stable_size, .message = "Serialization error: P6opaque's number of attributes out of range (-1)." },
            .{ .row = .{ .written_attribute_count = 32769 }, .message = "Serialization error: P6opaque's number of attributes out of range (32769)." },
            .{ .row = .{ .written_attribute_count = 32769 }, .read_slot = .stable_size, .message = "Serialization error: P6opaque's number of attributes out of range (32769)." },
            // 65,536 + 3, which 16 bits hold as 3, with the row of 3.
            .{ .row = .{ .written_attribute_count = 65539, .attributes = three, .classes = one_class }, .message = "Serialization error: P6opaque's number of attributes out of range (65539)." },
            .{ .row = .{ .written_attribute_count = 65539, .attributes = three, .classes = one_class }, .read_slot = .stable_size, .message = "Serialization error: P6opaque's number of attributes out of range (65539)." },
            // The size: 8,187 pointers are the most.
            .{ .row = .{ .attributes = referenceAttributes(8187) }, .held_size = 65528, .message = null, .printed = "state: 8187 attributes, size 65528\n" },
            .{ .row = .{ .attributes = referenceAttributes(8187) }, .read_slot = .stable_size, .held_size = 0, .message = null, .printed = "read, size 65528\n" },
            .{ .row = .{ .attributes = referenceAttributes(8188) }, .held_size = 65528, .message = too_large },
            .{ .row = .{ .attributes = referenceAttributes(8188) }, .read_slot = .stable_size, .held_size = 0, .message = too_large },
            // The number of classes.
            .{ .row = .{ .attributes = three, .written_class_count = -1 }, .message = "Serialization error: P6opaque's number of classes out of range (-1)." },
            .{ .row = .{ .attributes = three, .written_class_count = 65536 }, .message = "Serialization error: P6opaque's number of classes out of range (65536)." },
            // 65,536 + 1, which 16 bits hold as 1, with the row of 1.
            .{ .row = .{ .attributes = three, .written_class_count = 65537, .classes = one_class }, .message = "Serialization error: P6opaque's number of classes out of range (65537)." },
            // The number of a class's names: no more than the type has
            // attributes, with a text of its own: the count is a class's.
            .{ .row = .{ .attributes = three, .classes = &.{.{ .key = key, .written_name_count = -1 }} }, .message = "Serialization error: P6opaque's number of attributes of a class out of range (-1)." },
            .{ .row = .{ .attributes = three, .classes = &.{.{ .key = key, .written_name_count = 4, .names = three_names }} }, .message = "Serialization error: P6opaque's number of attributes of a class out of range (4)." },
            // 2^32 + 3, which 32 bits hold as 3, with the names of 3.
            .{ .row = .{ .attributes = three, .classes = &.{.{ .key = key, .written_name_count = 4294967299, .names = three_names }} }, .message = "Serialization error: P6opaque's number of attributes of a class out of range (4294967299)." },
        };
        for (limits, 0..) |limit, limit_index| {
            errdefer std.debug.print("limit {d}\n", .{limit_index});
            const result = try childRun(readRowInChild, .{ tc, limit.row, limit.read_slot, limit.held_size });
            if (limit.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(limit.printed);
            if (liveAllocatedBytes() != null and limit.message != null) try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

test "the reader compares the size a row's layout comes to with the size of the STable" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 11 of the P6opaque table: an assert was the only comparison, so a
        // build without asserts read a layout into an STable of any size. An
        // STable without a size takes the size of the row.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const key = newOpaqueType(tc, "Key");
        const three_names: []const RowName = &.{ .{ .slot = 0 }, .{ .slot = 1 }, .{ .slot = 2 } };
        const row: ReprDataRow = .{ .attributes = referenceAttributes(3), .classes = &.{.{ .key = key, .names = three_names }} };
        const Case = struct { held_size: u32, message: ?[]const u8, printed: []const u8 = "state: no REPR data\n" };
        const cases = [_]Case{
            .{ .held_size = 56, .message = null, .printed = "state: 3 attributes, size 56\n" },
            .{ .held_size = 64, .message = "Serialization error: P6opaque's layout needs an object of 56 bytes and the type's size is 64." },
            .{ .held_size = 48, .message = "Serialization error: P6opaque's layout needs an object of 56 bytes and the type's size is 48." },
            .{ .held_size = 0, .message = null, .printed = "state: 3 attributes, size 56\n" },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(readRowInChild, .{ tc, row, .repr_data, case.held_size });
            if (case.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(case.printed);
            if (liveAllocatedBytes() != null and case.message != null) try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

/// A storage spec that no REPR of the VM reports: flattened, 64 bits wide,
/// with an alignment of 0.
var spec_without_alignment: c.MVMStorageSpec = undefined;

fn specWithoutAlignment(_: [*c]c.MVMThreadContext, _: [*c]c.MVMSTable) callconv(.c) [*c]const c.MVMStorageSpec {
    return &spec_without_alignment;
}

/// P6int's functions with `specWithoutAlignment` for the storage spec.
var repr_without_alignment: c.MVMREPROps = undefined;

/// A new type of P6int whose STable is given a table with
/// `specWithoutAlignment` for `get_storage_spec`. The collector frees an
/// STable through the table it has: a caller that goes on puts P6int's
/// table back before it collects.
fn typeWithoutAlignment(tc: *c.MVMThreadContext) *Object {
    const integer_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int);
    spec_without_alignment = std.mem.zeroes(c.MVMStorageSpec);
    spec_without_alignment.inlineable = c.MVM_STORAGE_SPEC_INLINED;
    spec_without_alignment.bits = 64;
    spec_without_alignment.@"align" = 0;
    spec_without_alignment.boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT;
    repr_without_alignment = integer_ops.*;
    repr_without_alignment.get_storage_spec = &specWithoutAlignment;
    const odd_type: *Object = integer_ops.*.type_object_for.?(tc, null);
    odd_type.st.*.REPR = &repr_without_alignment;
    return odd_type;
}

test "the reader refuses a flattened type whose storage spec has an alignment of 0" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Both functions that lay a row out divide by the alignment.
        // `deserialize_repr_data` refused 0; `deserialize_stable_size`, which
        // reads the row first, got the refusal with the limits. No REPR
        // reports such a spec, so the type here is one of P6int whose STable
        // is given a table with another `get_storage_spec`.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const odd_type = typeWithoutAlignment(tc);
        defer odd_type.st.*.REPR = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int);

        const row: ReprDataRow = .{ .attributes = &.{.{ .flattened = odd_type }}, .classes = &.{.{ .key = newOpaqueType(tc, "Key"), .names = &.{.{ .slot = 0 }} }} };
        for ([_]ReadSlot{ .stable_size, .repr_data }) |read_slot| {
            errdefer std.debug.print("read: {s}\n", .{@tagName(read_slot)});
            const result = try childRun(readRowInChild, .{ tc, row, read_slot, 0 });
            try result.expectThrew("Serialization error: Storage Spec of P6opaque must not have align set to 0.");
            try result.expectHas("state: no REPR data\n");
        }
    }
}

test "the reader refuses a flattened type that is not inlineable" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB210 and OB213 (X10 and L of the P6opaque campaign): the first pass
        // laid a flattened attribute out by its type's storage spec without
        // asking whether the type is inlined. A type that is not (a P6opaque,
        // 0 bits) took 0 bytes, where `deserialize_stable_size` gave it a
        // pointer's 8. An STable with a size refused the row by accident, with
        // the size text; one without (the read-aside STable of a repossession)
        // took the row. compose never flattens such a type.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const opaque_flattened = newOpaqueType(tc, "Flattened");
        c.MVM_repr_compose(tc, opaque_flattened, composeProtocol(tc, &types, &.{.{ .key = newOpaqueType(tc, "FlattenedKey"), .attributes = &.{.{ .name = "$!inner" }} }}));
        const row: ReprDataRow = .{ .attributes = &.{.{ .flattened = opaque_flattened }}, .classes = &.{.{ .key = newOpaqueType(tc, "Key"), .names = &.{.{ .slot = 0 }} }} };
        // Without a size (a read-aside STable) and with the one
        // `deserialize_stable_size` gives the row (a pointer for the slot).
        for ([_]u32{ 0, 40 }) |held_size| {
            errdefer std.debug.print("held size {d}\n", .{held_size});
            const result = try childRun(readRowInChild, .{ tc, row, .repr_data, held_size });
            try result.expectThrew("Serialization error: P6opaque's attribute 0 is flattened as a type that is not inlineable (P6opaque).");
            try result.expectHas("state: no REPR data\n");
            if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

/// In a child: a type `Composed` of a class with a reference attribute
/// and an attribute of `typeWithoutAlignment`, and a parent class with a
/// reference attribute, which takes slot 0. The exit report prints what
/// the type holds.
fn composeWithoutAlignmentInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var types = Types.make(tc);
    types.int64 = typeWithoutAlignment(tc);
    const first: Attribute = .{ .name = "$!first" };
    const without_alignment: Attribute = .{ .name = "$!without_alignment", .kind = .int64 };
    const inherited: Attribute = .{ .name = "$!inherited" };
    const composed_type = newOpaqueType(tc, "Composed");
    const info = composeProtocol(tc, &types, &.{
        .{ .key = newOpaqueType(tc, "ChildKey"), .attributes = &.{ first, without_alignment } },
        .{ .key = newOpaqueType(tc, "ParentKey"), .attributes = &.{inherited} },
    });
    watched_st = composed_type.st;
    int_test.child_exit_report = &reportWatchedType;
    c.MVM_repr_compose(tc, composed_type, info);
}

test "compose refuses a flattened type whose storage spec has an alignment of 0" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB82: compose divided by the alignment where the two readers refuse
        // 0. The number is the attribute's slot: the parent's attribute has
        // slot 0.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(composeWithoutAlignmentInChild, .{tc});
        try result.expectThrew("While composing Composed: The type of attribute 2 has a storage spec with an alignment of 0");
        try result.expectHas("state: no REPR data\n");
    }
}

// ---- the slot numbers of a row -----------------------------------------------------

test "the reader takes an unbox pair for what it names and checks every slot number" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // Row 2 of the P6opaque table and OB64. A row of three attributes: a
        // reference in slot 0, an integer in slot 1, a string in slot 2. The
        // reader stored whatever slot numbers a row has, narrowed to 16 bits;
        // its one check let a slot equal to the number of attributes pass.
        // The functions that use the numbers index the tables with them.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const key = newOpaqueType(tc, "Key");
        const attributes: []const RowAttribute = &.{ .{}, .{ .flattened = types.int64 }, .{ .flattened = types.str } };
        const one_class: []const RowClass = &.{.{ .key = key, .names = &.{ .{ .slot = 0 }, .{ .slot = 1 }, .{ .slot = 2 } } }};
        const int_id: i64 = c.MVM_REPR_ID_P6int;
        const str_id: i64 = c.MVM_REPR_ID_P6str;
        const num_id: i64 = c.MVM_REPR_ID_P6num;

        var text_buffer: [16][160]u8 = undefined;
        var texts_used: usize = 0;
        const Local = struct {
            fn text(buffers: *[16][160]u8, used: *usize, comptime format: []const u8, args: anytype) []const u8 {
                defer used.* += 1;
                return std.fmt.bufPrint(&buffers[used.*], format, args) catch unreachable;
            }
        };
        const Case = struct { row: ReprDataRow, message: ?[]const u8, printed: []const u8 = "state: no REPR data\n" };
        const cases = [_]Case{
            // What is taken. The pairs of the box targets, then the filling.
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 1, .unbox_str_slot = 2, .unbox_pairs = &.{ .{ .repr_id = str_id, .slot = 2 }, .{ .repr_id = int_id, .slot = 1 } } },
                .message = null,
                .printed = Local.text(&text_buffer, &texts_used, "unbox slots: {d}=1 {d}=2\n", .{ @min(int_id, str_id), @max(int_id, str_id) }),
            },
            // The row of a type that was read and written again by a libmoar
            // that stored the filling: a pair (0,0) first.
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 1, .unbox_pairs = &.{ .{ .repr_id = 0, .slot = 0 }, .{ .repr_id = int_id, .slot = 1 } } },
                .message = null,
                .printed = Local.text(&text_buffer, &texts_used, "unbox slots: {d}=1\n", .{int_id}),
            },
            // Nothing but filling: no list, as compose leaves a type without
            // box targets.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{} }, .message = null, .printed = "unbox slots: no list\n" },
            // The delegates and the box slots of a sound row. (The uint and num
            // box slots of a sound row are those of "the reader refuses a box
            // slot whose type does not box that kind": a signed integer is no
            // uint and no num box target.)
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 1, .unbox_str_slot = 2, .positional_delegate_slot = 0, .associative_delegate_slot = 0 }, .message = null, .printed = "state: 3 attributes, size 56\n" },

            // An unbox pair's slot.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = int_id, .slot = 3 }} }, .message = "Serialization error: P6opaque's unbox slot out of range (slot 3, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = int_id, .slot = 4 }} }, .message = "Serialization error: P6opaque's unbox slot out of range (slot 4, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = int_id, .slot = -1 }} }, .message = "Serialization error: P6opaque's unbox slot out of range (slot -1, 3 attributes)." },
            // 65,536 + 1, which 16 bits hold as the integer's slot.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = int_id, .slot = 65537 }} }, .message = "Serialization error: P6opaque's unbox slot out of range (slot 65537, 3 attributes)." },
            // An unbox pair's REPR id.
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = c.MVM_REPR_MAX_COUNT, .slot = 1 }} },
                .message = Local.text(&text_buffer, &texts_used, "Serialization error: P6opaque's unbox slot repr id out of range (repr id {d} >= {d}).", .{ c.MVM_REPR_MAX_COUNT, c.MVM_REPR_MAX_COUNT }),
            },
            // 65,536 and slot 0, which 16 bits hold as the filling.
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = 65536, .slot = 0 }} },
                .message = Local.text(&text_buffer, &texts_used, "Serialization error: P6opaque's unbox slot repr id out of range (repr id 65536 >= {d}).", .{c.MVM_REPR_MAX_COUNT}),
            },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = -1, .slot = 1 }} }, .message = "Serialization error: P6opaque's unbox slot 1 holds no attribute of REPR id -1." },
            // A pair for what the slot does not hold: a reference, another
            // REPR, and REPR 0 in another slot than 0.
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = int_id, .slot = 0 }} },
                .message = Local.text(&text_buffer, &texts_used, "Serialization error: P6opaque's unbox slot 0 holds no attribute of REPR id {d}.", .{int_id}),
            },
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{ .{ .repr_id = int_id, .slot = 1 }, .{ .repr_id = num_id, .slot = 1 } } },
                .message = Local.text(&text_buffer, &texts_used, "Serialization error: P6opaque's unbox slot 1 holds no attribute of REPR id {d}.", .{num_id}),
            },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = 0, .slot = 1 }} }, .message = "Serialization error: P6opaque's unbox slot 1 holds no attribute of REPR id 0." },

            // The four box slots.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 3 }, .message = "Serialization error: P6opaque's int box slot out of range (slot 3, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_uint_slot = -2 }, .message = "Serialization error: P6opaque's uint box slot out of range (slot -2, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_num_slot = 65537 }, .message = "Serialization error: P6opaque's num box slot out of range (slot 65537, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_str_slot = 0 }, .message = "Serialization error: P6opaque's str box slot 0 is not a flattened attribute." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 0 }, .message = "Serialization error: P6opaque's int box slot 0 is not a flattened attribute." },

            // The slots of the names.
            .{ .row = .{ .attributes = attributes, .classes = &.{.{ .key = key, .names = &.{ .{ .slot = 0 }, .{ .slot = 3 } } }} }, .message = "Serialization error: P6opaque's attribute name slot out of range (slot 3, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = &.{.{ .key = key, .names = &.{.{ .slot = -1 }} }} }, .message = "Serialization error: P6opaque's attribute name slot out of range (slot -1, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = &.{.{ .key = key, .names = &.{.{ .slot = 65536 }} }} }, .message = "Serialization error: P6opaque's attribute name slot out of range (slot 65536, 3 attributes)." },

            // The two delegates.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .positional_delegate_slot = 3 }, .message = "Serialization error: P6opaque's positional delegate slot out of range (slot 3, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .associative_delegate_slot = -2 }, .message = "Serialization error: P6opaque's associative delegate slot out of range (slot -2, 3 attributes)." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .positional_delegate_slot = 1 }, .message = "Serialization error: P6opaque's positional delegate slot 1 is a flattened attribute." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .associative_delegate_slot = 2 }, .message = "Serialization error: P6opaque's associative delegate slot 2 is a flattened attribute." },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(readRowInChild, .{ tc, case.row, .repr_data, 56 });
            if (case.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(case.printed);
            if (liveAllocatedBytes() != null and case.message != null) try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

test "the reader refuses a box slot whose type does not box that kind" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB205 (X5 of the P6opaque campaign): the reader asked of a box slot
        // only that its attribute is flattened. compose makes an attribute the
        // box target of the primitive its type's storage spec boxes: BP_INT
        // the int slot (a P6bigint boxes BP_INT), BP_UINT64 the uint slot,
        // BP_NUM the num slot, BP_STR the str slot. A crafted file put a
        // P6bigint into the uint box slot, which reached the box_u arm of the
        // specialiser (OB116), and an unsigned P6int into the int box slot.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const one_class: []const RowClass = &.{.{ .key = newOpaqueType(tc, "Key"), .names = &.{.{ .slot = 0 }} }};
        const BoxSlot = enum { int, uint, num, str };
        const Case = struct { flattened: *Object, box_slot: BoxSlot, message: ?[]const u8 };
        const cases = [_]Case{
            .{ .flattened = types.bigint, .box_slot = .uint, .message = "Serialization error: P6opaque's uint box slot 0 is an attribute of REPR P6bigint, which compose would not make the uint box target." },
            .{ .flattened = types.uint64, .box_slot = .int, .message = "Serialization error: P6opaque's int box slot 0 is an attribute of REPR P6int, which compose would not make the int box target." },
            .{ .flattened = types.str, .box_slot = .num, .message = "Serialization error: P6opaque's num box slot 0 is an attribute of REPR P6str, which compose would not make the num box target." },
            .{ .flattened = types.int64, .box_slot = .uint, .message = "Serialization error: P6opaque's uint box slot 0 is an attribute of REPR P6int, which compose would not make the uint box target." },
            // What compose makes.
            .{ .flattened = types.int64, .box_slot = .int, .message = null },
            .{ .flattened = types.bigint, .box_slot = .int, .message = null },
            .{ .flattened = types.uint64, .box_slot = .uint, .message = null },
            .{ .flattened = types.num64, .box_slot = .num, .message = null },
            .{ .flattened = types.str, .box_slot = .str, .message = null },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            var row: ReprDataRow = .{ .attributes = &.{.{ .flattened = case.flattened }}, .classes = one_class };
            switch (case.box_slot) {
                .int => row.unbox_int_slot = 0,
                .uint => row.unbox_uint_slot = 0,
                .num => row.unbox_num_slot = 0,
                .str => row.unbox_str_slot = 0,
            }
            const result = try childRun(readRowInChild, .{ tc, row, .repr_data, 40 });
            if (case.message) |message| {
                try result.expectThrew(message);
                try result.expectHas("state: no REPR data\n");
                if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
            } else {
                try result.expectReturned();
                try result.expectHas("state: 1 attributes, size 40\n");
            }
        }
    }
}

test "a refusal that needs the tables frees what the row was read into" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // The checks of a box slot, a delegate slot and an unbox pair run on
        // the REPR data the row was read into, which belongs to nothing yet.
        // A row of 8,000 attributes with names is about 200 KiB of tables.
        if (liveAllocatedBytes() == null) return error.SkipZigTest;
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const attribute_count = 8000;
        const page_allocator = std.heap.page_allocator;
        const attributes = try page_allocator.alloc(RowAttribute, attribute_count);
        defer page_allocator.free(attributes);
        const names = try page_allocator.alloc(RowName, attribute_count);
        defer page_allocator.free(names);
        for (attributes, names, 0..) |*attribute, *row_name, slot| {
            attribute.* = .{ .flattened = if (slot == 1) types.int64 else null };
            row_name.* = .{ .slot = @intCast(slot) };
        }
        const classes: []const RowClass = &.{.{ .key = newOpaqueType(tc, "Key"), .names = names }};
        const held_size: u32 = @sizeOf(c.MVMObject) + 8 + 8 * attribute_count;
        const Case = struct { row: ReprDataRow, message: []const u8 };
        var message_buffer: [160]u8 = undefined;
        const cases = [_]Case{
            .{ .row = .{ .attributes = attributes, .classes = classes, .with_auto_viv_values = true, .unbox_int_slot = 0 }, .message = "Serialization error: P6opaque's int box slot 0 is not a flattened attribute." },
            .{ .row = .{ .attributes = attributes, .classes = classes, .with_auto_viv_values = true, .positional_delegate_slot = 1 }, .message = "Serialization error: P6opaque's positional delegate slot 1 is a flattened attribute." },
            .{
                .row = .{ .attributes = attributes, .classes = classes, .with_auto_viv_values = true, .unbox_pairs = &.{ .{ .repr_id = c.MVM_REPR_ID_P6int, .slot = 1 }, .{ .repr_id = c.MVM_REPR_ID_P6int, .slot = 2 } } },
                .message = try std.fmt.bufPrint(&message_buffer, "Serialization error: P6opaque's unbox slot 2 holds no attribute of REPR id {d}.", .{c.MVM_REPR_ID_P6int}),
            },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(readRowInChild, .{ tc, case.row, .repr_data, held_size });
            try result.expectThrew(case.message);
            try result.expectHas("state: no REPR data\n");
            try result.expectHas("blocks left: about 0 KiB");
        }
    }
}

// ---- binding an object into a flattened attribute ---------------------------------

/// In a child: a type `Composed` of one class with the attribute `$!x` of
/// `kind`, whose type is named `Flat`, and an object of it; `$!x` is bound
/// to the type object of `Flat`, or to a box of it when `concrete`, then
/// read back as a native value.
fn bindIntoFlattenedInChild(tc: *c.MVMThreadContext, kind: Kind, concrete: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const flattened_type = types.of(kind).?;
    c.MVM_6model_set_debug_name(tc, flattened_type, vmString(tc, "Flat"));
    const key = newOpaqueType(tc, "Key");
    const composed_type = newOpaqueType(tc, "Composed");
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{.{ .name = "$!x", .kind = kind }} }}));
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const st: *c.MVMSTable = object.st;
    const name = vmString(tc, "$!x");
    const value: *Object = if (!concrete) flattened_type else switch (kind) {
        .int64 => c.MVM_repr_box_int(tc, flattened_type, 73),
        .num64 => c.MVM_repr_box_num(tc, flattened_type, 2.5),
        .str => c.MVM_repr_box_str(tc, flattened_type, vmString(tc, "seventy-three")),
        else => unreachable,
    };
    st.REPR.*.attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, name, c.MVM_NO_HINT, .{ .o = value }, c.MVM_reg_obj);
    var read_value: c.MVMRegister = undefined;
    switch (kind) {
        .int64 => {
            st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), key, name, c.MVM_NO_HINT, &read_value, c.MVM_reg_int64);
            childPrint("bound, read {d}\n", .{read_value.i64});
        },
        .num64 => {
            st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), key, name, c.MVM_NO_HINT, &read_value, c.MVM_reg_num64);
            childPrint("bound, read {d}\n", .{read_value.n64});
        },
        .str => {
            st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), key, name, c.MVM_NO_HINT, &read_value, c.MVM_reg_str);
            const text = c.MVM_string_utf8_encode_C_string(tc, read_value.s);
            defer c.MVM_free(text);
            childPrint("bound, read {s}\n", .{text});
        },
        else => unreachable,
    }
}

test "binding a type object into a flattened attribute is refused" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB206 (X6 of the P6opaque campaign): `bind_attribute` of an object
        // into a flattened attribute took a type object of the attribute's
        // type and copied its body, which a type object does not have: an
        // integer read garbage, a string slot got a pointer that crashed the
        // next collection.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const refusal = "P6opaque: cannot store a type object (of type Flat) into the flattened attribute '$!x' of type Flat";
        const Case = struct { kind: Kind, read: []const u8 };
        const cases = [_]Case{
            .{ .kind = .int64, .read = "bound, read 73\n" },
            .{ .kind = .num64, .read = "bound, read 2.5\n" },
            .{ .kind = .str, .read = "bound, read seventy-three\n" },
        };
        for (cases) |case| {
            errdefer std.debug.print("kind {s}\n", .{@tagName(case.kind)});
            const refused = try childRun(bindIntoFlattenedInChild, .{ tc, case.kind, false });
            try refused.expectThrew(refusal);
            // A box of the type is copied in, as before.
            const bound = try childRun(bindIntoFlattenedInChild, .{ tc, case.kind, true });
            try bound.expectReturned();
            try bound.expectHas(case.read);
        }
    }
}

// ---- atomic references to attributes ----------------------------------------------

/// In a child: a type `Composed` of one class with `attributes`, an object
/// of it, and `attribute_as_atomic` of the attribute `name` for `kind`.
/// Prints `atomic reference given` when it returns.
fn atomicReferenceInChild(tc: *c.MVMThreadContext, attributes: []const Attribute, name: [*:0]const u8, kind: u16) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const composed_type = newOpaqueType(tc, "Composed");
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = attributes }}));
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const st: *c.MVMSTable = object.st;
    _ = st.REPR.*.attr_funcs.attribute_as_atomic.?(tc, st, bodyOf(object), key, vmString(tc, name), kind);
    childPrint("atomic reference given\n", .{});
}

test "an atomic object operation on a flattened attribute is refused" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB202 (X2 of the P6opaque campaign): `attribute_as_atomic` gave an
        // object operation (`atomicbindattr`, `casattr`) the address of any
        // attribute, a flattened one too, which then had an 8-byte object
        // pointer stored over its neighbours or into a native string's slot.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const two_bytes: []const Attribute = &.{ .{ .name = "$!a", .kind = .int8 }, .{ .name = "$!b", .kind = .int8 } };
        const refused = try childRun(atomicReferenceInChild, .{ tc, two_bytes, "$!a", c.MVM_reg_obj });
        try refused.expectThrew("Can only perform atomic operations on object or atomicint attributes");
        const native_string: []const Attribute = &.{.{ .name = "$!s", .kind = .str }};
        const refused_string = try childRun(atomicReferenceInChild, .{ tc, native_string, "$!s", c.MVM_reg_obj });
        try refused_string.expectThrew("Can only perform atomic operations on object or atomicint attributes");
        // A reference attribute is given its slot.
        const reference: []const Attribute = &.{.{ .name = "$!o" }};
        const given = try childRun(atomicReferenceInChild, .{ tc, reference, "$!o", c.MVM_reg_obj });
        try given.expectReturned();
        try given.expectHas("atomic reference given\n");
    }
}

// ---- delegates ---------------------------------------------------------------------

/// What a child does through P6opaque's delegate functions.
const DelegateOperation = enum { push, elems, at_key };

/// Where a child allocates the object, the value pushed and the key.
const DelegateAllocation = enum {
    /// In the second generation, as the other children: nothing moves.
    gen2,
    /// In the nursery, with the nursery's limit set so that the first
    /// allocation inside the operation collects: the object, the value and
    /// the key move while the delegate is auto-vivified.
    nursery,
};

/// In a child: a type of one class whose one attribute `$!delegate` is
/// its positional delegate (its associative one for `at_key`), with an
/// empty list of the VM's (a hash for `at_key`) as its auto-vivification
/// value when `auto_viv`, and an object of it whose delegate was never
/// bound; `operation` on the object. Prints what it gave, the delegate's
/// elements after a push, and, for `.nursery`, whether the object moved
/// during the operation (a collection ran inside it).
fn delegateOperationInChild(tc: *c.MVMThreadContext, operation: DelegateOperation, auto_viv: bool, allocation: DelegateAllocation) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const boot_types = &tc.instance.*.boot_types;
    const key = newOpaqueType(tc, "Key");
    const composed_type = newOpaqueType(tc, "Composed");
    const delegate_attribute: Attribute = .{
        .name = "$!delegate",
        .positional_delegate = operation != .at_key,
        .associative_delegate = operation == .at_key,
        .auto_viv = auto_viv,
    };
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{delegate_attribute} }}));
    if (allocation == .nursery) c.MVM_gc_allocate_gen2_default_clear(tc);

    // Temporary roots: a collection moves what is in the nursery and
    // updates these variables.
    var object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    c.MVM_gc_root_temp_push(tc, @ptrCast(&object));
    // A list, not a boxed small integer: those come from the integer
    // cache, in the second generation, and do not move.
    var pushed_value: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_gc_root_temp_push(tc, @ptrCast(&pushed_value));
    var hash_key: *c.MVMString = vmString(tc, "key");
    c.MVM_gc_root_temp_push(tc, @ptrCast(&hash_key));
    const st: *c.MVMSTable = object.st;
    const address_before = @intFromPtr(object);
    if (allocation == .nursery) tc.nursery_alloc_limit = tc.nursery_alloc;
    switch (operation) {
        .push => st.REPR.*.pos_funcs.push.?(tc, st, object, bodyOf(object), .{ .o = pushed_value }, c.MVM_reg_obj),
        .elems => childPrint("elems {d}\n", .{st.REPR.*.elems.?(tc, st, object, bodyOf(object))}),
        .at_key => {
            var result: c.MVMRegister = undefined;
            st.REPR.*.ass_funcs.at_key.?(tc, st, object, bodyOf(object), @ptrCast(hash_key), &result, c.MVM_reg_obj);
            childPrint("at_key gave {s}\n", .{if (result.o == null or result.o == tc.instance.*.VMNull) "null" else "an object"});
        },
    }
    if (allocation == .nursery) childPrint("moved during the operation: {s}\n", .{if (@intFromPtr(object) != address_before) "yes" else "no"});
    if (operation == .push) {
        var bound: c.MVMRegister = undefined;
        st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!delegate"), c.MVM_NO_HINT, &bound, c.MVM_reg_obj);
        const first_element = c.MVM_repr_at_pos_o(tc, bound.o, 0);
        childPrint("pushed; the delegate bound has {d} elements, the first {s}; elems {d}\n", .{
            c.MVM_repr_elems(tc, bound.o),
            if (first_element == pushed_value) "the value pushed" else "another",
            st.REPR.*.elems.?(tc, st, object, bodyOf(object)),
        });
    }
    c.MVM_gc_root_temp_pop_n(tc, 3);
}

test "a delegate that was never bound is auto-vivified as get_attribute does" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB203 (X3 of the P6opaque campaign; the author's ruling R15): the
        // positional and associative delegate functions read the delegate's
        // slot and called its REPR without a look, so a delegate that was never
        // bound crashed every one of them, an `@!` attribute's too, whose
        // auto-vivification value `get_attribute` would have cloned. They now
        // auto-vivify the slot as `get_attribute` does: a clone of a concrete
        // value is bound into it, and without a value the delegate is VMNull,
        // whose REPR refuses the operation.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const Case = struct { operation: DelegateOperation, auto_viv: bool, message: ?[]const u8, printed: []const u8 = "" };
        const cases = [_]Case{
            .{ .operation = .push, .auto_viv = false, .message = "This representation (Null) does not support positional access (for type VMNull)" },
            .{ .operation = .push, .auto_viv = true, .message = null, .printed = "pushed; the delegate bound has 1 elements, the first the value pushed; elems 1\n" },
            .{ .operation = .elems, .auto_viv = false, .message = "This representation (Null) does not support elems (for type VMNull)" },
            .{ .operation = .elems, .auto_viv = true, .message = null, .printed = "elems 0\n" },
            .{ .operation = .at_key, .auto_viv = false, .message = "This representation (Null) does not support associative access (for type VMNull)" },
            .{ .operation = .at_key, .auto_viv = true, .message = null, .printed = "at_key gave null\n" },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(delegateOperationInChild, .{ tc, case.operation, case.auto_viv, DelegateAllocation.gen2 });
            if (case.message) |message| try result.expectThrew(message) else {
                try result.expectReturned();
                try result.expectHas(case.printed);
            }
        }
    }
}

test "a delegate auto-vivified in a collection keeps the object, the value and the key" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB203's fix (X3) allocates the delegate's clone while it holds the
        // object, the value to push and the key: it roots them. Here they are
        // in the nursery and the first allocation inside the operation
        // collects, so each of them moves while it is held. A root of the
        // object missed shows as a delegate bound into its old copy (bound has
        // 0 elements: get_attribute vivifies again), one of the value as an
        // element that is not the value pushed. The key's old copy reads as
        // the key until the next collection, so a root of the key missed does
        // not show here.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const Case = struct { operation: DelegateOperation, printed: []const u8 };
        const cases = [_]Case{
            .{ .operation = .push, .printed = "pushed; the delegate bound has 1 elements, the first the value pushed; elems 1\n" },
            .{ .operation = .elems, .printed = "elems 0\n" },
            .{ .operation = .at_key, .printed = "at_key gave null\n" },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(delegateOperationInChild, .{ tc, case.operation, true, DelegateAllocation.nursery });
            try result.expectReturned();
            try result.expectHas("moved during the operation: yes\n");
            try result.expectHas(case.printed);
        }
    }
}

test "an atomic integer operation on a big-integer attribute is refused" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB208 (X8 of the P6opaque campaign): the atomic integer check asked
        // for an inlined attribute that boxes BP_INT in 64 bits, which a
        // P6bigint is too, whose body is a small integer and a flag or a
        // pointer: `atomicinc_i` corrupted it.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const big: []const Attribute = &.{.{ .name = "$!big", .kind = .bigint, .box_target = true }};
        const refused = try childRun(atomicReferenceInChild, .{ tc, big, "$!big", c.MVM_reg_int64 });
        try refused.expectThrew("Can only do an atomic integer operation on an atomicint attribute");
        // A 64-bit P6int is given its slot.
        const integer: []const Attribute = &.{.{ .name = "$!int", .kind = .int64 }};
        const given = try childRun(atomicReferenceInChild, .{ tc, integer, "$!int", c.MVM_reg_int64 });
        try given.expectReturned();
        try given.expectHas("atomic reference given\n");
    }
}

/// What a child does to an attribute through the entry points of the
/// atomic ops.
const AttributeAtomic = enum {
    /// `MVM_repr_atomic_bind_attr_o` (the op `atomicbindattr_o`) of a list
    /// into `$!o`.
    atomic_bind,
    /// `MVM_repr_casattr_o` (the op `casattr_o`) on `$!o`, expecting null.
    compare_and_swap,
    /// `MVM_6model_container_atomic_load_i` (the op `atomicload_i`) of an
    /// attribute reference to `$!int`.
    integer_load,
};

/// In a child: a type `Composed` of one class with the reference attribute
/// `$!o` and the 64-bit integer `$!int`, and a target in the nursery with
/// a list allocated right after it. The target is an object of the type
/// when `concrete`, else a type object of it, whose 24 bytes have no body:
/// what `attribute_as_atomic` takes for one is the list's header (its
/// first word is 0, so read as the body's replaced pointer it is no hop;
/// `$!o` then lies on the word of the owner, the flags and the size, and
/// `$!int` on the STable pointer). Prints whether the list is the
/// target's neighbour (for a type object) and, when `operation` on the
/// target returns, whether the list's header is what it was.
fn attributeAtomicInChild(tc: *c.MVMThreadContext, operation: AttributeAtomic, concrete: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const boot_types = &tc.instance.*.boot_types;
    const str_consts = &tc.instance.*.str_consts;
    const key = newOpaqueType(tc, "Key");
    const composed_type = newOpaqueType(tc, "Composed");
    c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{ .{ .name = "$!o" }, .{ .name = "$!int", .kind = .int64 } } }}));
    // An attribute reference type for integers, composed as
    // `nqp::composetype` is given one.
    const reference_type: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_NativeRef).*.type_object_for.?(tc, null);
    const reference_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, reference_info, str_consts.type, types.int64);
    c.MVM_repr_bind_key_o(tc, reference_info, str_consts.refkind, c.MVM_repr_box_str(tc, boot_types.BOOTStr, str_consts.attribute));
    const reference_type_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, reference_type_info, str_consts.nativeref, reference_info);
    c.MVM_repr_compose(tc, reference_type, reference_type_info);
    const value = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    const object_name = vmString(tc, "$!o");
    const integer_name = vmString(tc, "$!int");
    c.MVM_gc_allocate_gen2_default_clear(tc);

    const composed_st: *c.MVMSTable = composed_type.st;
    const target: *Object = if (concrete) c.MVM_repr_alloc_init(tc, composed_type) else c.MVM_gc_allocate_type_object(tc, composed_st);
    const neighbour: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    if (!concrete)
        childPrint("the list right after the type object: {s}\n", .{if (@intFromPtr(neighbour) == @intFromPtr(target) + @sizeOf(c.MVMObject)) "yes" else "no"});
    const neighbour_before = neighbour.*;
    switch (operation) {
        .atomic_bind => c.MVM_repr_atomic_bind_attr_o(tc, target, key, object_name, value),
        .compare_and_swap => _ = c.MVM_repr_casattr_o(tc, target, key, object_name, null, value),
        .integer_load => {
            // In the nursery, after the list: the reference's pointers
            // need no barrier.
            const reference: *c.MVMNativeRef = @ptrCast(@alignCast(c.MVM_gc_allocate_object(tc, reference_type.st)));
            reference.body.u.attribute.obj = target;
            reference.body.u.attribute.class_handle = key;
            reference.body.u.attribute.name = integer_name;
            _ = c.MVM_6model_container_atomic_load_i(tc, @ptrCast(reference));
        },
    }
    childPrint("the list's header and STable: {s}\n", .{if (std.mem.eql(u8, std.mem.asBytes(&neighbour_before), std.mem.asBytes(neighbour))) "as they were" else "changed"});
}

test "an atomic operation on an attribute of a type object is refused" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB221 (the author's ruling R26): `MVM_repr_atomic_bind_attr_o`,
        // `MVM_repr_casattr_o` and the integer atomics of an attribute
        // reference (`MVM_nativeref_as_atomic_attribute_i`) gave
        // `attribute_as_atomic` the body of whatever they were handed, a type
        // object too, which has none: the address it answered lay in the
        // memory after the type object (or wherever the word there pointed),
        // and the store went there. They refuse a type object now, with the
        // words `bindattr` and `getattr` have for one.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const bind_refusal = "Cannot bind attributes in a Composed type object. Did you forget a '.new'?";
        const lookup_refusal = "Cannot look up attributes in a Composed type object. Did you forget a '.new'?";
        const Case = struct { operation: AttributeAtomic, refusal: []const u8 };
        const cases = [_]Case{
            .{ .operation = .atomic_bind, .refusal = bind_refusal },
            .{ .operation = .compare_and_swap, .refusal = bind_refusal },
            .{ .operation = .integer_load, .refusal = lookup_refusal },
        };
        for (cases) |case| {
            errdefer std.debug.print("operation {s}\n", .{@tagName(case.operation)});
            const refused = try childRun(attributeAtomicInChild, .{ tc, case.operation, false });
            try refused.expectHas("the list right after the type object: yes\n");
            try refused.expectThrew(case.refusal);
            // An object's attribute is operated on, as before.
            const done = try childRun(attributeAtomicInChild, .{ tc, case.operation, true });
            try done.expectReturned();
            try done.expectHas("the list's header and STable: as they were\n");
        }
    }
}

// ---- the big-integer offset ----------------------------------------------------------

test "the big-integer offset of an uncomposed type is 0" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB211 (X11 of the P6opaque campaign, at MVM_p6opaque_get_bigint_offset):
        // the function read the REPR data without a look, and a type that is
        // not composed has none (the specialiser asks for it of any P6opaque
        // type a big-integer op's operand is known to be).
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const uncomposed_type = newOpaqueType(tc, "Uncomposed");
        try expectEqual(@as(u16, 0), side_under_test.get_bigint_offset(tc, uncomposed_type.st));
    }
}

// ---- a container whose body was replaced ------------------------------------------

/// Makes `container_type` a `value_desc_cont` container whose value and
/// descriptor are the attributes `$!value` and `$!descriptor` of the class
/// `attributes_key`, configured as Rakudo's Scalar is (code handles that
/// are never called here).
fn configureValueDescContainer(tc: *c.MVMThreadContext, container_type: *Object, attributes_key: *Object) void {
    const boot_types = &tc.instance.*.boot_types;
    const st: *c.MVMSTable = container_type.st;
    const configurer = c.MVM_6model_get_container_config(tc, vmString(tc, "value_desc_cont"));
    configurer.*.set_container_spec.?(tc, st);
    const config = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    for ([_][*:0]const u8{ "store", "store_unchecked", "cas", "atomic_store" }) |code_key|
        c.MVM_repr_bind_key_o(tc, config, vmString(tc, code_key), c.MVM_repr_alloc_init(tc, boot_types.BOOTCode));
    c.MVM_repr_bind_key_o(tc, config, vmString(tc, "attrs_class"), attributes_key);
    c.MVM_repr_bind_key_o(tc, config, vmString(tc, "value_attr"), c.MVM_repr_box_str(tc, boot_types.BOOTStr, vmString(tc, "$!value")));
    c.MVM_repr_bind_key_o(tc, config, vmString(tc, "descriptor_attr"), c.MVM_repr_box_str(tc, boot_types.BOOTStr, vmString(tc, "$!descriptor")));
    configurer.*.configure_container_spec.?(tc, st, config);
}

/// In a child: a container of a type `Base` (the class `Attributes` with
/// `$!value` and `$!descriptor`) holding the value `First` is changed to a
/// mixin type `Mixin` (the classes `Added` and `Attributes`), whose objects
/// are larger: its body is replaced. `$!value` is bound to `Second` and
/// `$!descriptor` to a descriptor after the change. Prints what the
/// container spec's fetch, atomic load and can-store read.
fn containerAfterChangeInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const attributes_key = newOpaqueType(tc, "Attributes");
    const added_key = newOpaqueType(tc, "Added");
    const shared_attributes: []const Attribute = &.{ .{ .name = "$!value" }, .{ .name = "$!descriptor" } };
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = attributes_key, .attributes = shared_attributes }}));
    configureValueDescContainer(tc, base_type, attributes_key);
    const mixin_type = newMixinType(tc, "Mixin");
    c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{
        .{ .key = added_key, .attributes = &.{.{ .name = "$!added" }} },
        .{ .key = attributes_key, .attributes = shared_attributes },
    }));
    configureValueDescContainer(tc, mixin_type, attributes_key);
    const first_value = newOpaqueType(tc, "First");
    const second_value = newOpaqueType(tc, "Second");
    const descriptor = newOpaqueType(tc, "Descriptor");

    const container: *Object = c.MVM_repr_alloc_init(tc, base_type);
    const base_st: *c.MVMSTable = base_type.st;
    base_st.REPR.*.attr_funcs.bind_attribute.?(tc, base_st, container, bodyOf(container), attributes_key, vmString(tc, "$!value"), c.MVM_NO_HINT, .{ .o = first_value }, c.MVM_reg_obj);
    base_st.REPR.*.change_type.?(tc, container, mixin_type);
    const mixin_st: *c.MVMSTable = container.st;
    mixin_st.REPR.*.attr_funcs.bind_attribute.?(tc, mixin_st, container, bodyOf(container), attributes_key, vmString(tc, "$!value"), c.MVM_NO_HINT, .{ .o = second_value }, c.MVM_reg_obj);
    mixin_st.REPR.*.attr_funcs.bind_attribute.?(tc, mixin_st, container, bodyOf(container), attributes_key, vmString(tc, "$!descriptor"), c.MVM_NO_HINT, .{ .o = descriptor }, c.MVM_reg_obj);

    const container_spec = mixin_st.container_spec;
    var fetched: c.MVMRegister = undefined;
    container_spec.*.fetch.?(tc, container, &fetched);
    const loaded = container_spec.*.load_atomic.?(tc, container);
    const can_store = container_spec.*.can_store.?(tc, container);
    const Names = struct {
        fn of(value: ?*Object, first: *Object, second: *Object) []const u8 {
            return if (value == first) "First" else if (value == second) "Second" else "another object";
        }
    };
    childPrint("fetch {s}, atomic load {s}, can store {d}\n", .{
        Names.of(fetched.o, first_value, second_value),
        Names.of(loaded, first_value, second_value),
        can_store,
    });
}

test "a container whose body was replaced reads its value from the new body" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB67 (the author's ruling R6): value_desc_cont read the value and the
        // descriptor at a fixed offset from the start of the container, the
        // inline body, which is stale once the container's type was changed to
        // a larger mixin type (its body replaced): fetch read the value bound
        // before the change, can_store a descriptor that was never bound.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(containerAfterChangeInChild, .{tc});
        try result.expectReturned();
        try result.expectHas("fetch Second, atomic load Second, can store 1\n");
    }
}

/// In a child: a type object of a `value_desc_cont` container type
/// `Base` (the class `Attributes` with `$!value` and `$!descriptor`),
/// allocated in the nursery with a list right after it, so that the words
/// past its 24 bytes are the list's header: the first is 0 (read as a
/// body's replaced pointer, it is no hop), the next ones are not. Prints
/// whether the list is its neighbour, and what the container spec's fetch
/// and can_store give for the type object.
fn containerTypeObjectInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const boot_types = &tc.instance.*.boot_types;
    const attributes_key = newOpaqueType(tc, "Attributes");
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = attributes_key, .attributes = &.{ .{ .name = "$!value" }, .{ .name = "$!descriptor" } } }}));
    configureValueDescContainer(tc, base_type, attributes_key);
    c.MVM_gc_allocate_gen2_default_clear(tc);

    const base_st: *c.MVMSTable = base_type.st;
    const type_object: *Object = c.MVM_gc_allocate_type_object(tc, base_st);
    const neighbour: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    childPrint("the list right after the type object: {s}\n", .{if (@intFromPtr(neighbour) == @intFromPtr(type_object) + @sizeOf(c.MVMObject)) "yes" else "no"});

    const container_spec = base_st.container_spec;
    var fetched: c.MVMRegister = undefined;
    container_spec.*.fetch.?(tc, type_object, &fetched);
    const can_store = container_spec.*.can_store.?(tc, type_object);
    childPrint("fetch gives {s}, can store {d}\n", .{ if (fetched.o == type_object) "the type object" else "another object", can_store });
}

test "a container's type object is not read as a container" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB219 (the author's ruling R24): value_desc_cont's fetch and
        // can_store read the value and the descriptor in the body of the
        // container they are given, a type object too, whose 24 bytes have no
        // body: they read whatever follows it. can_store is reached with a
        // type object by isrwcont before OB218's fix, fetch by the argument
        // and result unboxing of src/core/args.c, a native callback's result
        // and the debug server. A type object now stores nothing, and its
        // fetch gives itself, as a decont of it does.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(containerTypeObjectInChild, .{tc});
        try result.expectReturned();
        try result.expectHas("the list right after the type object: yes\n");
        try result.expectHas("fetch gives the type object, can store 0\n");
    }
}

// ---- the storage spec --------------------------------------------------------------

test "the storage spec says once that a type with an int and a uint box target boxes an int" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB201 (X1 of the P6opaque campaign): mk_storage_spec added
        // CAN_BOX_INT for the int box slot and again for the uint one. can_box
        // is a set of bits (INT 1, NUM 2, STR 4), so a type with both read as
        // one that boxes a num and not an int, and with a num box target too
        // as one that boxes a str.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const int_target: Attribute = .{ .name = "$!int", .kind = .int64, .box_target = true };
        const uint_target: Attribute = .{ .name = "$!uint", .kind = .uint64, .box_target = true };
        const num_target: Attribute = .{ .name = "$!num", .kind = .num64, .box_target = true };
        const Case = struct { attributes: []const Attribute, can_box: u16 };
        const cases = [_]Case{
            .{ .attributes = &.{int_target}, .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT },
            .{ .attributes = &.{uint_target}, .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT },
            .{ .attributes = &.{ int_target, uint_target }, .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT },
            .{ .attributes = &.{ int_target, uint_target, num_target }, .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT | c.MVM_STORAGE_SPEC_CAN_BOX_NUM },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const composed_type = newOpaqueType(tc, "Composed");
            c.MVM_repr_compose(tc, composed_type, composeProtocol(tc, &types, &.{.{ .key = newOpaqueType(tc, "Key"), .attributes = case.attributes }}));
            try expectEqual(case.can_box, reprDataOf(composed_type.st).?.storage_spec.can_box);
        }
    }
}

// ---- the name map of a row ---------------------------------------------------------

test "the reader refuses a class key that is null" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB79 (traces llm/bench/cfix-open-bugs.md): the reader stored a null
        // class key read from a row, and every walker of the name map stops at
        // the first null key. The classes behind it were hidden from lookups,
        // their names were not marked, and their blocks leaked when the REPR
        // data was freed. The first pass now refuses the row.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const classes_with_null_key: []const RowClass = &.{
            .{ .key = newOpaqueType(tc, "KeyA"), .names = &.{.{ .name = "$!a", .slot = 0 }} },
            .{ .key = null, .names = &.{.{ .name = "$!b", .slot = 1 }} },
            .{ .key = newOpaqueType(tc, "KeyC"), .names = &.{.{ .name = "$!c", .slot = 2 }} },
        };
        const row: ReprDataRow = .{ .attributes = referenceAttributes(3), .classes = classes_with_null_key };
        const result = try childRun(readRowInChild, .{ tc, row, .repr_data, 56 });
        try result.expectThrew("Serialization error: P6opaque's class 1 of the name map has no class key.");
        try result.expectHas("state: no REPR data\n");
        if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
    }
}

test "the reader refuses an attribute name that is null" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB80: the reader stored a null attribute name (string 0 of the heap),
        // and every lookup that reached it threw "requires a concrete string",
        // so the names behind it in the class could not be found; the
        // specialiser's lookup threw on its own thread. The first pass now
        // refuses the row.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const class_with_null_name: []const RowClass = &.{
            .{ .key = newOpaqueType(tc, "KeyA"), .names = &.{ .{ .name = "$!a", .slot = 0 }, .{ .name = null, .slot = 1 } } },
        };
        const row: ReprDataRow = .{ .attributes = referenceAttributes(2), .classes = class_with_null_name };
        const result = try childRun(readRowInChild, .{ tc, row, .repr_data, 48 });
        try result.expectThrew("Serialization error: P6opaque's name 1 of class 0 of the name map is null.");
        try result.expectHas("state: no REPR data\n");
        if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
    }
}

/// The flattened type of the row a child reads, whose mark its exit
/// report prints.
var watched_flattened_st: ?*c.MVMSTable = null;

/// What `reportWatchedType` prints, then `flattened type used: N` (the
/// flattened type's `type_has_been_used`).
fn reportTypeAndFlattenedMark() void {
    reportWatchedType();
    const flattened_st = watched_flattened_st orelse return;
    childPrint("flattened type used: {d}\n", .{flattened_st.type_has_been_used});
}

/// In a child: `row` written and read by `deserialize_repr_data` into an
/// STable without REPR data or size, `row` flattening `flattened_type`.
/// Prints the flattened type's mark before the read; the exit report
/// prints what the STable holds and the mark after.
fn readRowMarkInChild(tc: *c.MVMThreadContext, row: ReprDataRow, flattened_type: *Object) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    writeRow(tc, &row_writer, row);
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, row_writer.written());
    child_read_st = unreadStable(tc, 0);
    watched_st = &child_read_st;
    watched_flattened_st = flattened_type.st;
    int_test.child_exit_report = &reportTypeAndFlattenedMark;
    childPrint("flattened type used before: {d}\n", .{flattened_type.st.*.type_has_been_used});
    opaqueOps(tc).deserialize_repr_data.?(tc, &child_read_st, row_reader.reader);
}

test "a refused row leaves its flattened types unmarked" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // The final review's m1 (traces llm/bench/kb-final-review.md): the
        // second pass marked every flattened type as used as it read the
        // type's reference, before the checks that need the tables could
        // refuse the row. A refused row then left its flattened types marked,
        // which can refuse a later first compose of such a type. The struct
        // readers mark after their checks (nativecall.c); so does P6opaque's
        // now, so that a refused row leaves nothing marked.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);

        const types = Types.make(tc);
        const key = newOpaqueType(tc, "Key");
        // A reference in slot 0 and an integer in slot 1.
        const attributes: []const RowAttribute = &.{ .{}, .{ .flattened = types.int64 } };
        const one_class: []const RowClass = &.{.{ .key = key, .names = &.{ .{ .slot = 0 }, .{ .slot = 1 } } }};
        var message_buffer: [160]u8 = undefined;
        const Case = struct { row: ReprDataRow, message: ?[]const u8, printed: []const u8 = "state: no REPR data\n", used_after: []const u8 = "flattened type used: 0\n" };
        const cases = [_]Case{
            // The three refusals that need the tables.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 0 }, .message = "Serialization error: P6opaque's int box slot 0 is not a flattened attribute." },
            .{ .row = .{ .attributes = attributes, .classes = one_class, .positional_delegate_slot = 1 }, .message = "Serialization error: P6opaque's positional delegate slot 1 is a flattened attribute." },
            .{
                .row = .{ .attributes = attributes, .classes = one_class, .unbox_pairs = &.{.{ .repr_id = c.MVM_REPR_ID_P6int, .slot = 0 }} },
                .message = try std.fmt.bufPrint(&message_buffer, "Serialization error: P6opaque's unbox slot 0 holds no attribute of REPR id {d}.", .{c.MVM_REPR_ID_P6int}),
            },
            // A sound row marks the type its slot was laid out from.
            .{ .row = .{ .attributes = attributes, .classes = one_class, .unbox_int_slot = 1 }, .message = null, .printed = "state: 2 attributes, size 48\n", .used_after = "flattened type used: 1\n" },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(readRowMarkInChild, .{ tc, case.row, types.int64 });
            if (case.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas("flattened type used before: 0\n");
            try result.expectHas(case.printed);
            try result.expectHas(case.used_after);
        }
    }
}

// ---- change_type -------------------------------------------------------------------

/// A P6opaque type that `change_type` takes as its target, not composed.
fn newMixinType(tc: *c.MVMThreadContext, debug_name: [*:0]const u8) *Object {
    const mixin_type = newOpaqueType(tc, debug_name);
    mixin_type.st.*.is_mixin_type = 1;
    return mixin_type;
}

/// The object a child changes the type of, its type and a copy of its
/// body from before the call.
var changed_object: *Object = undefined;
var type_before_change: *c.MVMSTable = undefined;
var body_before_change: [256]u8 = undefined;
var body_size_before_change: usize = 0;

fn noteObjectBeforeChange(object: *Object) void {
    changed_object = object;
    type_before_change = object.st;
    body_size_before_change = object.header.size - @sizeOf(c.MVMObject);
    const body: [*]const u8 = @ptrCast(bodyOf(object));
    @memcpy(body_before_change[0..body_size_before_change], body[0..body_size_before_change]);
}

/// `object: type T, body B`, where T is `as before` or `changed` and B
/// `as before` or `changed` (a body that was replaced is changed).
fn reportChangedObject() void {
    const body: [*]const u8 = @ptrCast(bodyOf(changed_object));
    const same_body = std.mem.eql(u8, body_before_change[0..body_size_before_change], body[0..body_size_before_change]);
    childPrint("object: type {s}, body {s}\n", .{
        if (changed_object.st == type_before_change) "as before" else "changed",
        if (same_body) "as before" else "changed",
    });
}

/// In a child: an object of a type `Base` whose one class `Shared` has
/// `base_attributes`, each bound (a reference to the type `Base`, an
/// integer to 2^40 + its position), is changed to a mixin type `Mixin`
/// of the classes `Added` (one reference attribute `$!added`) and
/// `Shared` with `mixin_attributes`. Prints what the attributes of
/// `Shared` read as through the new type when the change returns.
fn changeTypeInChild(tc: *c.MVMThreadContext, base_attributes: []const Attribute, mixin_attributes: []const Attribute) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const shared_key = newOpaqueType(tc, "Shared");
    const added_key = newOpaqueType(tc, "Added");
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = shared_key, .attributes = base_attributes }}));
    const mixin_type = newMixinType(tc, "Mixin");
    c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{
        .{ .key = added_key, .attributes = &.{.{ .name = "$!added" }} },
        .{ .key = shared_key, .attributes = mixin_attributes },
    }));
    const object: *Object = c.MVM_repr_alloc_init(tc, base_type);
    const base_st: *c.MVMSTable = base_type.st;
    for (base_attributes, 0..) |attribute, position| {
        const name = vmString(tc, attribute.name);
        switch (attribute.kind) {
            .object => base_st.REPR.*.attr_funcs.bind_attribute.?(tc, base_st, object, bodyOf(object), shared_key, name, c.MVM_NO_HINT, .{ .o = base_type }, c.MVM_reg_obj),
            else => base_st.REPR.*.attr_funcs.bind_attribute.?(tc, base_st, object, bodyOf(object), shared_key, name, c.MVM_NO_HINT, .{ .i64 = (1 << 40) + @as(i64, @intCast(position)) }, c.MVM_reg_int64),
        }
    }
    noteObjectBeforeChange(object);
    int_test.child_exit_report = &reportChangedObject;
    base_st.REPR.*.change_type.?(tc, object, mixin_type);

    const mixin_st: *c.MVMSTable = object.st;
    for (base_attributes) |attribute| {
        const name = vmString(tc, attribute.name);
        var value: c.MVMRegister = undefined;
        switch (attribute.kind) {
            .object => {
                mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), shared_key, name, c.MVM_NO_HINT, &value, c.MVM_reg_obj);
                childPrint("{s}: {s}\n", .{ attribute.name, if (value.o == base_type) "the object bound" else "another object" });
            },
            else => {
                mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), shared_key, name, c.MVM_NO_HINT, &value, c.MVM_reg_int64);
                childPrint("{s}: 2^40 + {d}\n", .{ attribute.name, value.i64 - (1 << 40) });
            },
        }
    }
}

test "change_type refuses another layout of a shared class and leaves the object" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // `change_type` compared the class keys of the two types and nothing
        // of the classes: an object was given a type whose shared class had
        // other attributes, or the same in other places, and its bytes were
        // read as what they are not (a pointer as an integer, an integer as
        // a pointer: a segmentation fault).
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const a_object: Attribute = .{ .name = "$!a" };
        const a_int: Attribute = .{ .name = "$!a", .kind = .int64 };
        const b_object: Attribute = .{ .name = "$!b" };
        const pad_int: Attribute = .{ .name = "$!pad", .kind = .int64 };
        const refusal = "Incompatible attribute layouts in P6opaque rebless for types Base and Mixin ";
        const Case = struct { base: []const Attribute, mixin: []const Attribute, message: ?[]const u8, printed: []const u8 = "" };
        const cases = [_]Case{
            // The same layout, from two protocols with name strings of their own.
            .{ .base = &.{ a_object, pad_int }, .mixin = &.{ a_object, pad_int }, .message = null, .printed = "$!a: the object bound\n$!pad: 2^40 + 1\n" },
            .{ .base = &.{a_object}, .mixin = &.{a_int}, .message = refusal ++ "(class Shared, attribute 0: $!a and $!a)" },
            .{ .base = &.{a_int}, .mixin = &.{a_object}, .message = refusal ++ "(class Shared, attribute 0: $!a and $!a)" },
            .{ .base = &.{ a_object, b_object, .{ .name = "$!c" }, .{ .name = "$!d" } }, .mixin = &.{a_object}, .message = refusal ++ "(class Shared has 4 and 1 attributes)" },
            .{ .base = &.{ a_object, b_object }, .mixin = &.{ b_object, a_object }, .message = refusal ++ "(class Shared, attribute 0: $!a and $!b)" },
            .{ .base = &.{ pad_int, a_object }, .mixin = &.{ a_object, pad_int }, .message = refusal ++ "(class Shared, attribute 0: $!pad and $!a)" },
            // A later attribute, and another width of the same REPR.
            .{ .base = &.{ a_object, b_object }, .mixin = &.{ a_object, .{ .name = "$!other" } }, .message = refusal ++ "(class Shared, attribute 1: $!b and $!other)" },
            .{ .base = &.{ a_object, pad_int }, .mixin = &.{ a_object, .{ .name = "$!pad", .kind = .int8 } }, .message = refusal ++ "(class Shared, attribute 1: $!pad and $!pad)" },
        };
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("case {d}\n", .{case_index});
            const result = try childRun(changeTypeInChild, .{ tc, case.base, case.mixin });
            if (case.message) |message| {
                try result.expectThrew(message);
                try result.expectHas("object: type as before, body as before\n");
            } else {
                try result.expectReturned();
                try result.expectHas(case.printed);
                try result.expectHas("object: type changed, body changed\n");
            }
        }
    }
}

/// In a child: an object of a composed type is changed to a mixin type
/// that was never composed.
fn changeToUncomposedTypeInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = newOpaqueType(tc, "Shared"), .attributes = &.{.{ .name = "$!a" }} }}));
    const object: *Object = c.MVM_repr_alloc_init(tc, base_type);
    noteObjectBeforeChange(object);
    int_test.child_exit_report = &reportChangedObject;
    base_type.st.*.REPR.*.change_type.?(tc, object, newMixinType(tc, "Mixin"));
}

test "change_type refuses a type that is not composed" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB70: the new type's REPR data was read without asking whether
        // there is any: a segmentation fault.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(changeToUncomposedTypeInChild, .{tc});
        try result.expectThrew("P6opaque: must compose Mixin before using change_type");
        try result.expectHas("object: type as before, body as before\n");
    }
}

/// In a child: an object of a type with a big integer attribute `$!held`,
/// bound to 2^40, is changed to a mixin type that adds a class with a big
/// integer attribute `$!added`. Prints what the two read as.
fn changeTypeAddingBigIntegerInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const shared_key = newOpaqueType(tc, "Shared");
    const added_key = newOpaqueType(tc, "Added");
    const shared_attributes: []const Attribute = &.{.{ .name = "$!held", .kind = .bigint }};
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = shared_key, .attributes = shared_attributes }}));
    const mixin_type = newMixinType(tc, "Mixin");
    c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{
        .{ .key = added_key, .attributes = &.{.{ .name = "$!added", .kind = .bigint }} },
        .{ .key = shared_key, .attributes = shared_attributes },
    }));
    const object: *Object = c.MVM_repr_alloc_init(tc, base_type);
    const base_st: *c.MVMSTable = base_type.st;
    base_st.REPR.*.attr_funcs.bind_attribute.?(tc, base_st, object, bodyOf(object), shared_key, vmString(tc, "$!held"), c.MVM_NO_HINT, .{ .i64 = 1 << 40 }, c.MVM_reg_int64);
    base_st.REPR.*.change_type.?(tc, object, mixin_type);

    const mixin_st: *c.MVMSTable = object.st;
    var value: c.MVMRegister = undefined;
    mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), added_key, vmString(tc, "$!added"), c.MVM_NO_HINT, &value, c.MVM_reg_int64);
    childPrint("$!added: {d}\n", .{value.i64});
    mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), shared_key, vmString(tc, "$!held"), c.MVM_NO_HINT, &value, c.MVM_reg_int64);
    childPrint("$!held: 2^40 + {d}\n", .{value.i64 - (1 << 40)});
}

test "change_type initializes the flattened attributes the new type adds" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // OB69: the body the object gets is zeroes where the new type adds
        // attributes, and nothing ran their REPR's `initialize`. A big
        // integer of all zeroes is one "with digits" whose digits are a null
        // pointer: reading it was a segmentation fault. An object created of
        // the mixin type reads 0. The attribute the object had keeps its
        // value, which lies outside the body.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(changeTypeAddingBigIntegerInChild, .{tc});
        try result.expectReturned();
        try result.expectHas("$!added: 0\n");
        try result.expectHas("$!held: 2^40 + 0\n");
    }
}

/// Reads the integer attribute `name` of the class `key` through the type
/// the object has now.
fn integerAttribute(tc: *c.MVMThreadContext, object: *Object, key: *Object, name: [*:0]const u8) i64 {
    const st: *c.MVMSTable = object.st;
    var value: c.MVMRegister = undefined;
    st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, name), c.MVM_NO_HINT, &value, c.MVM_reg_int64);
    return value.i64;
}

/// Binds the integer attribute `name` of the class `key` through the type
/// the object has now.
fn bindIntegerAttribute(tc: *c.MVMThreadContext, object: *Object, key: *Object, name: [*:0]const u8, value: i64) void {
    const st: *c.MVMSTable = object.st;
    st.REPR.*.attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, name), c.MVM_NO_HINT, .{ .i64 = value }, c.MVM_reg_int64);
}

/// What the first of two changes of type does to the object, before the
/// second adds a class with a big integer attribute `$!big`.
const FirstChange = enum {
    /// It adds a reference attribute: the body is replaced.
    replaces_the_body,
    /// It adds a big integer attribute `$!extra`, which is bound to 2^40:
    /// the body is replaced and holds an initialized attribute.
    adds_a_big_integer,
    /// The class has an 8-bit attribute `$!shared` and the change adds an
    /// 8-bit attribute `$!extra`, which fits the rounding of the size: no
    /// new body.
    keeps_the_size,
};

/// In a child: an object of a type `Base` (one class `Shared`) is changed
/// to a mixin type `First` (`Extra`, `Shared`) and then to a mixin type
/// `Second` (`More`, `Extra`, `Shared`), where `More` has a big integer
/// attribute `$!big`. Prints whether the first change replaced the body
/// and what the attributes read as after the second.
fn changeTypeTwiceInChild(tc: *c.MVMThreadContext, first_change: FirstChange) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const shared_key = newOpaqueType(tc, "Shared");
    const extra_key = newOpaqueType(tc, "Extra");
    const more_key = newOpaqueType(tc, "More");
    const shared_class: Class = .{ .key = shared_key, .attributes = &.{.{ .name = "$!shared", .kind = if (first_change == .keeps_the_size) .int8 else .int64 }} };
    const extra_class: Class = .{ .key = extra_key, .attributes = &.{.{ .name = "$!extra", .kind = switch (first_change) {
        .replaces_the_body => .object,
        .adds_a_big_integer => .bigint,
        .keeps_the_size => .int8,
    } }} };
    const more_class: Class = .{ .key = more_key, .attributes = &.{.{ .name = "$!big", .kind = .bigint }} };
    const base_type = newOpaqueType(tc, "Base");
    c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{shared_class}));
    const first_type = newMixinType(tc, "First");
    c.MVM_repr_compose(tc, first_type, composeProtocol(tc, &types, &.{ extra_class, shared_class }));
    const second_type = newMixinType(tc, "Second");
    c.MVM_repr_compose(tc, second_type, composeProtocol(tc, &types, &.{ more_class, extra_class, shared_class }));

    const object: *Object = c.MVM_repr_alloc_init(tc, base_type);
    const body: *const c.MVMP6opaqueBody = @ptrCast(@alignCast(bodyOf(object)));
    bindIntegerAttribute(tc, object, shared_key, "$!shared", 7);
    object.st.*.REPR.*.change_type.?(tc, object, first_type);
    childPrint("the first change: {s}\n", .{if (body.replaced != null) "a new body" else "no new body"});
    switch (first_change) {
        .replaces_the_body => {},
        .adds_a_big_integer => {
            childPrint("$!extra after the first change: {d}\n", .{integerAttribute(tc, object, extra_key, "$!extra")});
            bindIntegerAttribute(tc, object, extra_key, "$!extra", 1 << 40);
        },
        .keeps_the_size => bindIntegerAttribute(tc, object, extra_key, "$!extra", 9),
    }
    object.st.*.REPR.*.change_type.?(tc, object, second_type);
    childPrint("$!shared: {d}\n", .{integerAttribute(tc, object, shared_key, "$!shared")});
    switch (first_change) {
        .replaces_the_body => {},
        .adds_a_big_integer => childPrint("$!extra: 2^40 + {d}\n", .{integerAttribute(tc, object, extra_key, "$!extra") - (1 << 40)}),
        .keeps_the_size => childPrint("$!extra: {d}\n", .{integerAttribute(tc, object, extra_key, "$!extra")}),
    }
    childPrint("$!big: {d}\n", .{integerAttribute(tc, object, more_key, "$!big")});
    bindIntegerAttribute(tc, object, more_key, "$!big", (1 << 40) + 1);
    childPrint("$!big after a bind: 2^40 + {d}\n", .{integerAttribute(tc, object, more_key, "$!big") - (1 << 40)});
}

test "change_type initializes what a second change adds, whatever the first did to the body" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // The initialize of OB69's fix on a body that an earlier change of
        // type replaced, on one that holds an attribute the earlier change
        // initialized and the program bound since (which must keep its value:
        // a second initialize would make it 0 and lose its digits), and on an
        // object whose earlier change found room for its attribute in the
        // body the object was created with.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const Case = struct { first_change: FirstChange, printed: []const []const u8 };
        const cases = [_]Case{
            .{ .first_change = .replaces_the_body, .printed = &.{ "the first change: a new body\n", "$!shared: 7\n", "$!big: 0\n", "$!big after a bind: 2^40 + 1\n" } },
            .{ .first_change = .adds_a_big_integer, .printed = &.{ "the first change: a new body\n", "$!extra after the first change: 0\n", "$!shared: 7\n", "$!extra: 2^40 + 0\n", "$!big: 0\n", "$!big after a bind: 2^40 + 1\n" } },
            .{ .first_change = .keeps_the_size, .printed = &.{ "the first change: no new body\n", "$!shared: 7\n", "$!extra: 9\n", "$!big: 0\n", "$!big after a bind: 2^40 + 1\n" } },
        };
        for (cases) |case| {
            errdefer std.debug.print("the first change: {s}\n", .{@tagName(case.first_change)});
            const result = try childRun(changeTypeTwiceInChild, .{ tc, case.first_change });
            try result.expectReturned();
            for (case.printed) |line| try result.expectHas(line);
        }
    }
}

/// In a child: an object that was allocated for a type `Small` (one class
/// `Shared` with an integer attribute) says a type `Large` that has a
/// class `Extra` with a big integer attribute `$!big` as well, as an
/// object does whose type a repossession made larger. It is changed to a
/// mixin type of `Added`, `Extra` and `Shared`. Prints what `$!big` reads
/// as: the attribute is one of a class the two types share, and lies past
/// what the object holds.
fn changeTypeOfShortObjectInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const shared_key = newOpaqueType(tc, "Shared");
    const extra_key = newOpaqueType(tc, "Extra");
    const shared_class: Class = .{ .key = shared_key, .attributes = &.{.{ .name = "$!shared", .kind = .int64 }} };
    const extra_class: Class = .{ .key = extra_key, .attributes = &.{.{ .name = "$!big", .kind = .bigint }} };
    const small_type = newOpaqueType(tc, "Small");
    c.MVM_repr_compose(tc, small_type, composeProtocol(tc, &types, &.{shared_class}));
    const large_type = newOpaqueType(tc, "Large");
    c.MVM_repr_compose(tc, large_type, composeProtocol(tc, &types, &.{ extra_class, shared_class }));
    const mixin_type = newMixinType(tc, "Mixin");
    c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{ .{ .key = newOpaqueType(tc, "Added"), .attributes = &.{.{ .name = "$!added" }} }, extra_class, shared_class }));

    const object: *Object = c.MVM_repr_alloc_init(tc, small_type);
    bindIntegerAttribute(tc, object, shared_key, "$!shared", 7);
    object.st = large_type.st;
    object.st.*.REPR.*.change_type.?(tc, object, mixin_type);
    childPrint("$!shared: {d}\n", .{integerAttribute(tc, object, shared_key, "$!shared")});
    childPrint("$!big: {d}\n", .{integerAttribute(tc, object, extra_key, "$!big")});
}

test "change_type initializes an attribute of a shared class that lies past what the object holds" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // An object can hold less than its type says (its type grew in a
        // repossession and nothing read the object since). The body it gets
        // in a change of type is zeroes from where the object ended, for the
        // attributes of the shared classes too, and a big integer there needs
        // its initialize as one of an added class does.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(changeTypeOfShortObjectInChild, .{tc});
        try result.expectReturned();
        try result.expectHas("$!shared: 7\n");
        try result.expectHas("$!big: 0\n");
    }
}

test "change_type copies no more of an object than the object holds" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        // The read bound of `allocate_replaced_body` (Task 2 of the other
        // known bugs, review finding M3): an object says a type that is
        // larger than the object was allocated for. The copy into the body of
        // a still larger type took as many bytes as that type has, which are
        // the bytes of whatever lies behind the object. Here a second object
        // lies behind it in the nursery, its attributes all bits set.
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        c.MVM_gc_allocate_gen2_default_set(tc);

        const types = Types.make(tc);
        const shared_key = newOpaqueType(tc, "Shared");
        const extra_key = newOpaqueType(tc, "Extra");
        const added_key = newOpaqueType(tc, "Added");
        const shared_class: Class = .{ .key = shared_key, .attributes = &.{.{ .name = "$!a", .kind = .int64 }} };
        const extra_class: Class = .{ .key = extra_key, .attributes = &.{ .{ .name = "$!b", .kind = .int64 }, .{ .name = "$!c", .kind = .int64 }, .{ .name = "$!d", .kind = .int64 } } };
        const small_type = newOpaqueType(tc, "Small");
        c.MVM_repr_compose(tc, small_type, composeProtocol(tc, &types, &.{shared_class}));
        const large_type = newOpaqueType(tc, "Large");
        c.MVM_repr_compose(tc, large_type, composeProtocol(tc, &types, &.{ extra_class, shared_class }));
        const mixin_type = newMixinType(tc, "Mixin");
        c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{ .{ .key = added_key, .attributes = &.{.{ .name = "$!added", .kind = .int64 }} }, extra_class, shared_class }));
        const large_st: *c.MVMSTable = large_type.st;

        // The two objects, one behind the other in the nursery.
        c.MVM_gc_allocate_gen2_default_clear(tc);
        const object: *Object = c.MVM_repr_alloc_init(tc, small_type);
        const neighbour: *Object = c.MVM_repr_alloc_init(tc, large_type);
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);
        try expectEqual(@intFromPtr(object) + object.header.size, @intFromPtr(neighbour));
        const small_st: *c.MVMSTable = small_type.st;
        small_st.REPR.*.attr_funcs.bind_attribute.?(tc, small_st, object, bodyOf(object), shared_key, vmString(tc, "$!a"), c.MVM_NO_HINT, .{ .i64 = 0x1111111111111111 }, c.MVM_reg_int64);
        for ([_][*:0]const u8{ "$!b", "$!c", "$!d" }) |name|
            large_st.REPR.*.attr_funcs.bind_attribute.?(tc, large_st, neighbour, bodyOf(neighbour), extra_key, vmString(tc, name), c.MVM_NO_HINT, .{ .i64 = -1 }, c.MVM_reg_int64);
        large_st.REPR.*.attr_funcs.bind_attribute.?(tc, large_st, neighbour, bodyOf(neighbour), shared_key, vmString(tc, "$!a"), c.MVM_NO_HINT, .{ .i64 = -1 }, c.MVM_reg_int64);

        // The object says the large type and holds the small one's body.
        object.st = large_st;
        large_st.REPR.*.change_type.?(tc, object, mixin_type);
        // The collector frees the new body with the object.
        const body: *const c.MVMP6opaqueBody = @ptrCast(@alignCast(bodyOf(object)));
        const new_body: [*]const u8 = @ptrCast(body.replaced.?);
        const new_body_size = mixin_type.st.*.size - @sizeOf(c.MVMObject);
        try expectEqual(@as(usize, 48), new_body_size);
        // The pointer to a replaced body, then `$!a`, then zeroes.
        var expected_body: [48]u8 = @splat(0);
        @memset(expected_body[8..16], 0x11);
        try std.testing.expectEqualSlices(u8, &expected_body, new_body[0..new_body_size]);
    }
}

// OB193 (traces llm/bench/cfix-open-bugs.md): the reader stubs a type's
// STable with the size its row gives (`deserialize_stable_size`) and an
// object of it, and sets the STable's REPR data only at the end of the
// row. When the row is refused before that, the object's STable has no REPR
// data, and the next full collection that met the object crashed: `gc_mark`
// (the object still in its slot, before OB78) or `gc_free` (the object
// taken out of its slot and freed, after OB78) read the REPR data.

/// Makes the next collection a full one (orchestrate's
/// `is_full_collection`: past the threshold of bytes promoted since the
/// last full collection, and of the resident set).
fn nextCollectionFull(instance: *c.MVMInstance) void {
    instance.gc_promoted_bytes_since_last_full = 1 << 40;
}

/// In a child: a P6opaque STable as the reader leaves a refused row's, its
/// size set and no REPR data, and an object of it in the second generation.
/// A full collection marks the object (it is rooted), a second one frees
/// it (it is not).
fn collectObjectWithoutReprDataInChild(tc: *c.MVMThreadContext) void {
    const instance: *c.MVMInstance = tc.instance;
    // In the second generation, as the reader allocates: nothing moves.
    c.MVM_gc_allocate_gen2_default_set(tc);
    const stub_type = newOpaqueType(tc, "Stubbed");
    const st: *c.MVMSTable = stub_type.st;
    st.size = @sizeOf(c.MVMP6opaque);
    var stub_object: ?*Object = c.MVM_gc_allocate_object(tc, st);
    const allocated_object = stub_object;
    c.MVM_gc_allocate_gen2_default_clear(tc);
    childPrint("REPR data: {s}\n", .{if (st.REPR_data == null) "none" else "some"});
    c.MVM_gc_root_temp_push(tc, @ptrCast(&stub_object));
    nextCollectionFull(instance);
    c.MVM_gc_enter_from_allocator(tc);
    childPrint("marked: {s}\n", .{if (stub_object == allocated_object and stub_object.?.st == st and st.REPR_data == null) "the object kept" else "another"});
    c.MVM_gc_root_temp_pop(tc);
    stub_object = null;
    nextCollectionFull(instance);
    c.MVM_gc_enter_from_allocator(tc);
    childPrint("freed\n", .{});
}

test "an object whose STable has no REPR data is marked and freed by full collections (OB193)" {
    for (both_sides) |side| {
        side_under_test = side;
        errdefer std.debug.print("side: {s}\n", .{side.name});
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;

        const result = try childRun(collectObjectWithoutReprDataInChild, .{tc});
        try result.expectHas("REPR data: none\n");
        try result.expectHas("marked: the object kept\n");
        try result.expectHas("freed\n");
        try result.expectReturned();
    }
}

// ---- twin tests: the two sides held to each other ----------------------------------

/// One class of a twin case, most derived first in a case's list.
const TwinClass = struct { attributes: []const Attribute = &.{}, parent_count: usize = 0 };

/// One type of the twin tests: its classes, and what its objects can be
/// asked (a transcript skips what would throw for the type).
const TwinCase = struct {
    name: []const u8,
    classes: []const TwinClass,
};

/// The types the twin tests compose, on each side from one protocol.
const twin_cases = [_]TwinCase{
    .{ .name = "every kind of attribute, two classes, multiple inheritance", .classes = &.{
        .{ .parent_count = 2, .attributes = &.{
            .{ .name = "$!big", .kind = .bigint, .box_target = true },
            .{ .name = "$!narrow", .kind = .int8 },
            .{ .name = "$!hash", .associative_delegate = true, .auto_viv = true },
        } },
        .{ .attributes = &.{
            .{ .name = "$!list", .positional_delegate = true, .auto_viv = true },
            .{ .name = "$!text", .kind = .str, .box_target = true },
            .{ .name = "$!count", .kind = .int64 },
            .{ .name = "$!ratio", .kind = .num64, .box_target = true },
        } },
    } },
    .{ .name = "no class", .classes = &.{} },
    .{ .name = "one class without attributes", .classes = &.{.{}} },
    .{ .name = "single inheritance, three classes, the middle one empty, references only", .classes = &.{
        .{ .parent_count = 1, .attributes = &.{ .{ .name = "$!c" }, .{ .name = "$!d" } } },
        .{ .parent_count = 1 },
        .{ .attributes = &.{.{ .name = "$!a" }} },
    } },
    .{ .name = "an int box target", .classes = &.{.{ .attributes = &.{.{ .name = "$!value", .kind = .int64, .box_target = true }} }} },
    .{ .name = "a uint box target", .classes = &.{.{ .attributes = &.{.{ .name = "$!value", .kind = .uint64, .box_target = true }} }} },
    .{ .name = "an int and a uint box target", .classes = &.{.{ .attributes = &.{
        .{ .name = "$!signed", .kind = .int64, .box_target = true },
        .{ .name = "$!unsigned", .kind = .uint64, .box_target = true },
    } }} },
    .{ .name = "a num box target", .classes = &.{.{ .attributes = &.{.{ .name = "$!value", .kind = .num64, .box_target = true }} }} },
    .{ .name = "a str box target", .classes = &.{.{ .attributes = &.{.{ .name = "$!value", .kind = .str, .box_target = true }} }} },
    .{ .name = "a big integer box target after a byte", .classes = &.{.{ .attributes = &.{
        .{ .name = "$!flag", .kind = .int8 },
        .{ .name = "$!value", .kind = .bigint, .box_target = true },
    } }} },
    .{ .name = "narrow natives of every width between wider attributes, two classes", .classes = &.{
        .{ .parent_count = 1, .attributes = &.{
            .{ .name = "$!u8", .kind = .uint8 },
            .{ .name = "$!n32", .kind = .num32 },
            .{ .name = "$!u16", .kind = .uint16 },
            .{ .name = "$!wide", .kind = .num64 },
        } },
        .{ .attributes = &.{
            .{ .name = "$!i16", .kind = .int16 },
            .{ .name = "$!reference" },
            .{ .name = "$!i32", .kind = .int32 },
            .{ .name = "$!u32", .kind = .uint32 },
        } },
    } },
    .{ .name = "an int16 box target after a byte", .classes = &.{.{ .attributes = &.{
        .{ .name = "$!flag", .kind = .int8 },
        .{ .name = "$!value", .kind = .int16, .box_target = true },
    } }} },
    .{ .name = "an int32 and a uint8 box target", .classes = &.{.{ .attributes = &.{
        .{ .name = "$!unsigned", .kind = .uint8, .box_target = true },
        .{ .name = "$!signed", .kind = .int32, .box_target = true },
    } }} },
    .{ .name = "a uint16 box target", .classes = &.{.{ .attributes = &.{.{ .name = "$!value", .kind = .uint16, .box_target = true }} }} },
    .{ .name = "a uint32 and a num32 box target", .classes = &.{.{ .attributes = &.{
        .{ .name = "$!ratio", .kind = .num32, .box_target = true },
        .{ .name = "$!value", .kind = .uint32, .box_target = true },
    } }} },
    .{ .name = "a positional delegate without a value to vivify", .classes = &.{.{ .attributes = &.{.{ .name = "$!list", .positional_delegate = true }} }} },
    .{ .name = "bytes between wider attributes, and a native call site", .classes = &.{
        .{ .parent_count = 1, .attributes = &.{ .{ .name = "$!site", .kind = .native_call }, .{ .name = "$!last", .kind = .int8 } } },
        .{ .attributes = &.{ .{ .name = "$!first", .kind = .int8 }, .{ .name = "$!wide", .kind = .int64 }, .{ .name = "$!second", .kind = .int8 }, .{ .name = "$!reference" } } },
    } },
};

/// A twin case composed on each side: the two types, of one protocol (the
/// same class keys, name strings, flattened types and auto-vivification
/// values), so what the two sides leave is compared pointer for pointer.
const Twins = struct {
    zig_type: *Object,
    library_type: *Object,
    keys: [8]*Object,

    /// The type of `side`.
    fn typeOf(twins: *const Twins, side: *const Side) *Object {
        return if (side == &zig_side) twins.zig_type else twins.library_type;
    }
};

/// Composes `twin_case` on each side. The caller has set the gen2 default.
fn composeTwins(tc: *c.MVMThreadContext, types: *const Types, twin_case: *const TwinCase) Twins {
    var twins: Twins = undefined;
    var classes: [8]Class = undefined;
    // A class key is a type object that nothing composes: of either side.
    side_under_test = &library_side;
    // A case with fewer classes than keys has the first key, or a key of
    // no class, in the places behind them.
    twins.keys = @splat(newOpaqueType(tc, "Key"));
    for (twin_case.classes, 0..) |twin_class, class_index| {
        if (class_index > 0) twins.keys[class_index] = newOpaqueType(tc, "Key");
        classes[class_index] = .{ .key = twins.keys[class_index], .attributes = twin_class.attributes, .parent_count = twin_class.parent_count };
    }
    const info = composeProtocol(tc, types, classes[0..twin_case.classes.len]);
    side_under_test = &zig_side;
    twins.zig_type = newOpaqueType(tc, "Twin");
    c.MVM_repr_compose(tc, twins.zig_type, info);
    side_under_test = &library_side;
    twins.library_type = newOpaqueType(tc, "Twin");
    c.MVM_repr_compose(tc, twins.library_type, info);
    return twins;
}

/// That the REPR data of the two sides is the same, field by field: every
/// number, every table NULL where the other's is NULL (the ruling R8; the
/// table is in the header of reprs/P6opaque.zig), and every entry, the
/// pointers the same pointers. Past the name map's end mark nothing is
/// compared: the reader sets the mark's class key and nothing else of it.
/// The auto-vivification values are the same objects after a compose of
/// one protocol; a row holds a copy of such a value, and each read of the
/// row makes an object of its own (`.same_types`).
fn expectTwinReprData(zig_data: *const ReprData, library_data: *const ReprData, auto_viv_values: enum { same_objects, same_types }) !void {
    inline for (.{ "num_attributes", "pos_del_slot", "ass_del_slot", "mi", "unbox_int_slot", "unbox_uint_slot", "unbox_num_slot", "unbox_str_slot", "gc_obj_mark_offsets_count" }) |field_name| {
        errdefer std.debug.print("field {s}\n", .{field_name});
        try expectEqual(@field(library_data, field_name), @field(zig_data, field_name));
    }
    inline for (.{ "gc_obj_mark_offsets", "attribute_offsets", "flattened_stables", "auto_viv_values", "unbox_slots", "name_to_index_mapping", "initialize_slots", "gc_mark_slots", "gc_cleanup_slots" }) |field_name| {
        errdefer std.debug.print("field {s}: NULL on one side\n", .{field_name});
        try expectEqual(@field(library_data, field_name) == null, @field(zig_data, field_name) == null);
    }
    const attribute_count: usize = library_data.num_attributes;
    if (library_data.attribute_offsets != null)
        try std.testing.expectEqualSlices(u16, library_data.attribute_offsets[0..attribute_count], zig_data.attribute_offsets[0..attribute_count]);
    if (library_data.flattened_stables != null) {
        for (0..attribute_count) |slot| try expectEqual(@intFromPtr(library_data.flattened_stables[slot]), @intFromPtr(zig_data.flattened_stables[slot]));
    }
    if (library_data.auto_viv_values != null) {
        for (0..attribute_count) |slot| {
            const library_value: ?*Object = library_data.auto_viv_values[slot];
            const zig_value: ?*Object = zig_data.auto_viv_values[slot];
            switch (auto_viv_values) {
                .same_objects => try expectEqual(@intFromPtr(library_value), @intFromPtr(zig_value)),
                .same_types => {
                    try expectEqual(library_value == null, zig_value == null);
                    if (library_value) |value| {
                        try expectEqual(@intFromPtr(value.st), @intFromPtr(zig_value.?.st));
                        try expectEqual(value.header.flags1 & c.MVM_CF_TYPE_OBJECT, zig_value.?.header.flags1 & c.MVM_CF_TYPE_OBJECT);
                    }
                },
            }
        }
    }
    if (library_data.gc_obj_mark_offsets != null) {
        const mark_count: usize = library_data.gc_obj_mark_offsets_count;
        try std.testing.expectEqualSlices(u16, library_data.gc_obj_mark_offsets[0..mark_count], zig_data.gc_obj_mark_offsets[0..mark_count]);
    }
    if (library_data.unbox_slots != null)
        try std.testing.expectEqualSlices(u16, library_data.unbox_slots[0..c.MVM_REPR_MAX_COUNT], zig_data.unbox_slots[0..c.MVM_REPR_MAX_COUNT]);
    if (library_data.name_to_index_mapping != null) {
        var class_index: usize = 0;
        while (library_data.name_to_index_mapping[class_index].class_key != null) : (class_index += 1) {
            errdefer std.debug.print("name map entry {d}\n", .{class_index});
            const library_entry = &library_data.name_to_index_mapping[class_index];
            const zig_entry = &zig_data.name_to_index_mapping[class_index];
            try expectEqual(@intFromPtr(library_entry.class_key), @intFromPtr(zig_entry.class_key));
            try expectEqual(library_entry.num_attrs, zig_entry.num_attrs);
            try expectEqual(library_entry.names == null, zig_entry.names == null);
            try expectEqual(library_entry.slots == null, zig_entry.slots == null);
            for (0..library_entry.num_attrs) |name_index| {
                try expectEqual(@intFromPtr(library_entry.names[name_index]), @intFromPtr(zig_entry.names[name_index]));
                try expectEqual(library_entry.slots[name_index], zig_entry.slots[name_index]);
            }
        }
        try expect(zig_data.name_to_index_mapping[class_index].class_key == null);
    }
    inline for (.{ "initialize_slots", "gc_mark_slots", "gc_cleanup_slots" }) |list_name| {
        errdefer std.debug.print("list {s}\n", .{list_name});
        const library_list: [*]const i16 = @field(library_data, list_name);
        const zig_list: [*]const i16 = @field(zig_data, list_name);
        var list_index: usize = 0;
        while (library_list[list_index] != -1) : (list_index += 1) try expectEqual(library_list[list_index], zig_list[list_index]);
        try expectEqual(@as(i16, -1), zig_list[list_index]);
    }
    inline for (.{ "inlineable", "bits", "align", "boxed_primitive", "can_box", "is_unsigned" }) |field_name| {
        errdefer std.debug.print("storage spec field {s}\n", .{field_name});
        try expectEqual(@field(library_data.storage_spec, field_name), @field(zig_data.storage_spec, field_name));
    }
}

test "twins: compose leaves the same REPR data on the two sides, NULL where the other has NULL" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    for (&twin_cases) |*twin_case| {
        errdefer std.debug.print("case: {s}\n", .{twin_case.name});
        const twins = composeTwins(tc, &types, twin_case);
        const zig_st: *c.MVMSTable = twins.zig_type.st;
        const library_st: *c.MVMSTable = twins.library_type.st;
        try expect(zig_st.REPR == test_table);
        try expect(library_st.REPR == opaqueOpsOf(tc, &library_side));
        try expectEqual(library_st.size, zig_st.size);
        try expectTwinReprData(reprDataOf(zig_st).?, reprDataOf(library_st).?, .same_objects);
        // The spec each side hands out is the one in its REPR data.
        const zig_spec: *const c.MVMStorageSpec = zig_st.REPR.*.get_storage_spec.?(tc, zig_st);
        try expectEqual(@intFromPtr(&reprDataOf(zig_st).?.storage_spec), @intFromPtr(zig_spec));
        const library_spec: *const c.MVMStorageSpec = library_st.REPR.*.get_storage_spec.?(tc, library_st);
        try expectEqual(@intFromPtr(&reprDataOf(library_st).?.storage_spec), @intFromPtr(library_spec));
    }
}

test "twins: an uncomposed type has no REPR data, a size of 0 and the default storage spec" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    var specs: [2]c.MVMStorageSpec = undefined;
    for (both_sides, 0..) |side, side_index| {
        errdefer std.debug.print("side: {s}\n", .{side.name});
        side_under_test = side;
        const uncomposed_type = newOpaqueType(tc, "Uncomposed");
        const st: *c.MVMSTable = uncomposed_type.st;
        try expect(st.REPR == opaqueOpsOf(tc, side));
        try expect(st.REPR_data == null);
        try expectEqual(@as(u32, 0), st.size);
        try expect(st.WHAT == uncomposed_type);
        try expect(uncomposed_type.header.flags1 & c.MVM_CF_TYPE_OBJECT != 0);
        // A type object is a header and no body.
        try expectEqual(@as(u32, @sizeOf(c.MVMObject)), uncomposed_type.header.size);
        specs[side_index] = st.REPR.*.get_storage_spec.?(tc, st).*;
    }
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(&specs[1])[0..@offsetOf(c.MVMStorageSpec, "is_unsigned")], std.mem.asBytes(&specs[0])[0..@offsetOf(c.MVMStorageSpec, "is_unsigned")]);
    try expectEqual(specs[1].is_unsigned, specs[0].is_unsigned);
}

test "twins: each side writes the row the other writes and reads it into the same REPR data" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    defer row_writer.deinit();
    for (&twin_cases) |*twin_case| {
        errdefer std.debug.print("case: {s}\n", .{twin_case.name});
        const twins = composeTwins(tc, &types, twin_case);
        row_writer.noteNamesOf(tc, reprDataOf(twins.zig_type.st).?);

        // The row, byte for byte.
        var rows: [2][]u8 = undefined;
        for (both_sides, 0..) |side, side_index| {
            row_writer.grow.write_offset = 0;
            const st: *c.MVMSTable = twins.typeOf(side).st;
            st.REPR.*.serialize_repr_data.?(tc, st, &row_writer.grow.writer);
            rows[side_index] = try std.testing.allocator.dupe(u8, row_writer.written());
        }
        defer for (rows) |row| std.testing.allocator.free(row);
        try std.testing.expectEqualSlices(u8, rows[1], rows[0]);

        // Read by each side, with the size of the STable's stub and without.
        for ([_]bool{ true, false }) |with_held_size| {
            errdefer std.debug.print("with the size held: {}\n", .{with_held_size});
            var read_sts: [2]c.MVMSTable = undefined;
            var read_offsets: [2]c.MVMint32 = undefined;
            for (both_sides, 0..) |side, side_index| {
                errdefer std.debug.print("side: {s}\n", .{side.name});
                side_under_test = side;
                read_sts[side_index] = unreadStable(tc, if (with_held_size) twins.typeOf(side).st.*.size else 0);
                var row_reader: RowReader = undefined;
                row_reader.init(&row_writer, rows[side_index]);
                defer c.MVM_free(row_reader.reader);
                const temp_roots_before = tc.num_temproots;
                opaqueOpsOf(tc, side).deserialize_repr_data.?(tc, &read_sts[side_index], row_reader.reader);
                try expectEqual(temp_roots_before, tc.num_temproots);
                read_offsets[side_index] = row_reader.read_offset;
                try expectSameReprData(tc, reprDataOf(twins.typeOf(side).st).?, reprDataOf(&read_sts[side_index]).?);
                try expectEqual(twins.typeOf(side).st.*.size, read_sts[side_index].size);
            }
            try expectEqual(read_offsets[1], read_offsets[0]);
            try expectEqual(read_sts[1].size, read_sts[0].size);
            try expectTwinReprData(reprDataOf(&read_sts[0]).?, reprDataOf(&read_sts[1]).?, .same_types);
            // What a side read is a set of blocks of the VM's allocator,
            // which the other side frees (the reader's exchange hands REPR
            // data from one STable to another).
            opaqueOpsOf(tc, &library_side).gc_free_repr_data.?(tc, &read_sts[0]);
            opaqueOpsOf(tc, &zig_side).gc_free_repr_data.?(tc, &read_sts[1]);
            // Neither clears the STable's pointer (R8).
            try expect(read_sts[0].REPR_data != null and read_sts[1].REPR_data != null);
        }

        // The size of a stub: what the row's start comes to.
        var stub_sizes: [2]u32 = undefined;
        var stub_offsets: [2]c.MVMint32 = undefined;
        for (both_sides, 0..) |side, side_index| {
            side_under_test = side;
            var stub_st = unreadStable(tc, 0);
            var row_reader: RowReader = undefined;
            row_reader.init(&row_writer, rows[side_index]);
            defer c.MVM_free(row_reader.reader);
            opaqueOpsOf(tc, side).deserialize_stable_size.?(tc, &stub_st, row_reader.reader);
            stub_sizes[side_index] = stub_st.size;
            stub_offsets[side_index] = row_reader.read_offset;
            try expect(stub_st.REPR_data == null);
            try expectEqual(twins.typeOf(side).st.*.size, stub_st.size);
        }
        try expectEqual(stub_sizes[1], stub_sizes[0]);
        try expectEqual(stub_offsets[1], stub_offsets[0]);
    }
}

/// What one side answered, as text; the two sides' texts are compared.
const Transcript = struct {
    out: std.Io.Writer.Allocating,

    fn init() Transcript {
        return .{ .out = .init(std.testing.allocator) };
    }
    fn deinit(transcript: *Transcript) void {
        transcript.out.deinit();
    }
    fn print(transcript: *Transcript, comptime format: []const u8, args: anytype) void {
        transcript.out.writer.print(format, args) catch @panic("the transcript ran out of memory");
    }
    fn text(transcript: *Transcript) []const u8 {
        return transcript.out.written();
    }
};

/// Runs `transcribe` for each side on the type of `twin_case` that the
/// side composed, and holds the two texts to each other. `transcribe` is
/// `fn (tc, side, twins, types, *Transcript) void`.
fn expectTwinTranscripts(tc: *c.MVMThreadContext, types: *const Types, twin_case: *const TwinCase, comptime transcribe: anytype) !void {
    errdefer std.debug.print("case: {s}\n", .{twin_case.name});
    const twins = composeTwins(tc, types, twin_case);
    // A transcript may run a full collection, which frees what nothing
    // refers to: the types of the other side, which runs after it, and the
    // flattened types are held by a list that is rooted here.
    var kept_alive: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTArray);
    c.MVM_gc_root_temp_push(tc, @ptrCast(&kept_alive));
    defer c.MVM_gc_root_temp_pop(tc);
    c.MVM_repr_push_o(tc, kept_alive, twins.zig_type);
    c.MVM_repr_push_o(tc, kept_alive, twins.library_type);
    // Unrolled over the fields of `Types`: one push per flattened type.
    inline for (@typeInfo(Types).@"struct".field_names) |type_field_name| c.MVM_repr_push_o(tc, kept_alive, @field(types, type_field_name));
    for (twins.keys[0..twin_case.classes.len]) |key| c.MVM_repr_push_o(tc, kept_alive, key);
    var transcripts: [2]Transcript = .{ .init(), .init() };
    defer for (&transcripts) |*transcript| transcript.deinit();
    for (both_sides, 0..) |side, side_index| {
        side_under_test = side;
        transcribe(tc, side, &twins, types, &transcripts[side_index]);
    }
    try expect(transcripts[1].text().len > 0);
    try std.testing.expectEqualStrings(transcripts[1].text(), transcripts[0].text());
    // With P6OPAQUE_TEST_TRANSCRIPTS in the environment, what the two sides
    // agreed on is printed, for a reader of the test.
    if (std.c.getenv("P6OPAQUE_TEST_TRANSCRIPTS") != null) std.debug.print("---- {s}\n{s}", .{ twin_case.name, transcripts[0].text() });
}

/// The class key and the attribute of `twin_case` at `slot`, counted as
/// compose lays them out: the last class first.
const SlotName = struct { key: *Object, attribute: Attribute };

fn slotNames(twin_case: *const TwinCase, twins: *const Twins, buffer: *[16]SlotName) []const SlotName {
    var slot_count: usize = 0;
    var class_index = twin_case.classes.len;
    while (class_index > 0) {
        class_index -= 1;
        for (twin_case.classes[class_index].attributes) |attribute| {
            buffer[slot_count] = .{ .key = twins.keys[class_index], .attribute = attribute };
            slot_count += 1;
        }
    }
    return buffer[0..slot_count];
}

/// The register kind an attribute of `kind` is read and bound with.
fn registerKindOf(kind: Kind) u16 {
    return switch (kind) {
        .object, .native_call => c.MVM_reg_obj,
        .int8, .int16, .int32, .int64, .bigint => c.MVM_reg_int64,
        .uint8, .uint16, .uint32, .uint64 => c.MVM_reg_uint64,
        .num32, .num64 => c.MVM_reg_num64,
        .str => c.MVM_reg_str,
    };
}

/// Prints what an attribute of `kind` read as.
fn printRegister(transcript: *Transcript, tc: *c.MVMThreadContext, kind: Kind, value: c.MVMRegister, known_objects: []const *Object) void {
    switch (kind) {
        .object, .native_call => {
            if (value.o == null) return transcript.print("NULL", .{});
            if (value.o == tc.instance.*.VMNull) return transcript.print("VMNull", .{});
            for (known_objects, 0..) |known_object, known_index| {
                if (value.o == known_object) return transcript.print("known object {d}", .{known_index});
            }
            transcript.print("an object of REPR {d}, {s}", .{ value.o.*.st.*.REPR.*.ID, if (value.o.*.header.flags1 & c.MVM_CF_TYPE_OBJECT != 0) "a type object" else "concrete" });
        },
        .int8, .int16, .int32, .int64, .bigint => transcript.print("{d}", .{value.i64}),
        .uint8, .uint16, .uint32, .uint64 => transcript.print("{d}", .{value.u64}),
        .num32, .num64 => transcript.print("{d}", .{value.n64}),
        .str => {
            if (value.s == null) return transcript.print("the null string", .{});
            var text_buffer: [64]u8 = undefined;
            const length: usize = value.s.*.body.num_graphs;
            for (0..@min(length, text_buffer.len)) |index| text_buffer[index] = @intCast(c.MVM_string_get_grapheme_at(tc, value.s, @intCast(index)));
            transcript.print("\"{s}\"", .{text_buffer[0..@min(length, text_buffer.len)]});
        },
    }
}

/// The value test `position` binds into an attribute of `kind`.
fn valueToBind(tc: *c.MVMThreadContext, kind: Kind, position: usize, known_objects: []const *Object) c.MVMRegister {
    return switch (kind) {
        .object, .native_call => .{ .o = known_objects[position % known_objects.len] },
        .int8 => .{ .i64 = 300 + @as(i64, @intCast(position)) },
        .int64 => .{ .i64 = -(@as(i64, 1) << 40) - @as(i64, @intCast(position)) },
        .bigint => .{ .i64 = (@as(i64, 1) << 50) + @as(i64, @intCast(position)) },
        .uint64 => .{ .u64 = (@as(u64, 1) << 63) + position },
        .num64 => .{ .n64 = 1.5 + @as(f64, @floatFromInt(position)) },
        // The narrow ones: one value that fits the width, and one that
        // does not (a position of 4 or more), of which the attribute keeps
        // the low bits.
        .int16 => .{ .i64 = if (position < 4) -30000 - @as(i64, @intCast(position)) else 70000 + @as(i64, @intCast(position)) },
        .int32 => .{ .i64 = if (position < 4) -(@as(i64, 1) << 30) - @as(i64, @intCast(position)) else (@as(i64, 1) << 33) + @as(i64, @intCast(position)) },
        .uint8 => .{ .u64 = if (position < 4) 200 + position else 1000 + position },
        .uint16 => .{ .u64 = if (position < 4) 60000 + position else 70000 + position },
        .uint32 => .{ .u64 = if (position < 4) (@as(u64, 1) << 31) + position else (@as(u64, 1) << 40) + position },
        // 2.25 and its neighbours are exact in 32 bits; 0.1 is not.
        .num32 => .{ .n64 = if (position < 4) 2.25 + @as(f64, @floatFromInt(position)) else 0.1 + @as(f64, @floatFromInt(position)) },
        .str => .{ .s = vmString(tc, if (position % 2 == 0) "even" else "odd") },
    };
}

/// The attribute functions on an object of the side's type: every attribute
/// asked for before it is bound, bound, and asked for again, by name and by
/// hint; then the six functions of P6opaque.h that go by a type.
fn transcribeAttributes(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    _ = types;
    const twin_case = current_twin_case;
    const composed_type = twins.typeOf(side);
    const st: *c.MVMSTable = composed_type.st;
    const attr_funcs = &st.REPR.*.attr_funcs;
    var slot_buffer: [16]SlotName = undefined;
    const slots = slotNames(twin_case, twins, &slot_buffer);
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const known_objects = [_]*Object{ twins.keys[0], composed_type, object };

    for (slots, 0..) |slot, position| {
        const name = vmString(tc, slot.attribute.name);
        const kind = slot.attribute.kind;
        const hint = attr_funcs.hint_for.?(tc, st, slot.key, name);
        transcript.print("{s}: hint {d}, initialized {d}", .{ slot.attribute.name, hint, @intFromBool(attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), slot.key, name, hint) != 0) });
        // A native call site is read as nothing but a reference to a box of
        // it, and nothing binds one here.
        if (kind == .native_call) {
            transcript.print("\n", .{});
            continue;
        }
        var value: c.MVMRegister = undefined;
        attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, name, c.MVM_NO_HINT, &value, registerKindOf(kind));
        transcript.print(", unbound ", .{});
        printRegister(transcript, tc, kind, value, &known_objects);
        if (kind == .object) {
            // What was vivified is bound: the second read gives it again.
            var second_value: c.MVMRegister = undefined;
            attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, name, hint, &second_value, c.MVM_reg_obj);
            transcript.print(" ({s} again)", .{if (second_value.o == value.o) "the same" else "another"});
        }
        attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), slot.key, name, if (position % 2 == 0) hint else c.MVM_NO_HINT, valueToBind(tc, kind, position, &known_objects), registerKindOf(kind));
        attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, name, if (position % 2 == 0) c.MVM_NO_HINT else hint, &value, registerKindOf(kind));
        transcript.print(", bound ", .{});
        printRegister(transcript, tc, kind, value, &known_objects);
        transcript.print(", initialized {d}", .{@intFromBool(attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), slot.key, name, hint) != 0)});
        if (kind != .object) {
            // A flattened attribute read as an object is boxed into a new
            // object of its type, and bound from one by a copy.
            attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, name, hint, &value, c.MVM_reg_obj);
            transcript.print(", boxed into REPR {d}", .{value.o.*.st.*.REPR.*.ID});
            attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), slot.key, name, hint, value, c.MVM_reg_obj);
            var value_again: c.MVMRegister = undefined;
            attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, name, hint, &value_again, registerKindOf(kind));
            transcript.print(", bound from the box ", .{});
            printRegister(transcript, tc, kind, value_again, &known_objects);
        }
        if (kind == .object or kind == .int64) {
            const atomic_kind: u16 = if (kind == .object) c.MVM_reg_obj else c.MVM_reg_int64;
            const atomic_address = attr_funcs.attribute_as_atomic.?(tc, st, bodyOf(object), slot.key, name, atomic_kind);
            transcript.print(", atomic at {d}", .{@intFromPtr(atomic_address) - @intFromPtr(object)});
        }
        const offset = side.attr_offset(tc, composed_type, slot.key, name);
        transcript.print(", offset {d}, slot {d}", .{ offset, side.offset_to_attr_idx(tc, composed_type, offset) });
        // A native narrower than 64 bits and a big integer are no
        // arguments (the refusals are tested above).
        if (!kind.isNarrow() and kind != .bigint) {
            var offset_out: usize = 0;
            var arg_type: c.MVMCallsiteFlags = 0;
            side.attr_offset_and_arg_type(tc, composed_type, slot.key, name, &offset_out, &arg_type);
            transcript.print(", offset {d} with the argument type {d}", .{ offset_out, arg_type });
        }
        transcript.print("\n", .{});
    }
    // A name the class does not have, and a class the type does not have.
    if (slots.len > 0) {
        transcript.print("hint for a name not there: {d}; for a class not there: {d}\n", .{
            attr_funcs.hint_for.?(tc, st, slots[0].key, vmString(tc, "$!absent")),
            attr_funcs.hint_for.?(tc, st, composed_type, vmString(tc, slots[0].attribute.name)),
        });
    }
    transcript.print("big integer offset {d}; a box keeps:", .{side.get_bigint_offset(tc, st)});
    for ([_]u16{ c.MVM_reg_int64, c.MVM_reg_uint64, c.MVM_reg_num64, c.MVM_reg_str, c.MVM_reg_obj }) |register_kind|
        transcript.print(" {d}", .{side.box_keeps_value(tc, st, register_kind)});
    transcript.print("\nbody:", .{});
    printBodyWords(transcript, object, &known_objects);
}

/// The twin case a transcript function is called for (a `transcribe`
/// function has no parameter for it).
var current_twin_case: *const TwinCase = undefined;

/// The words of the object's body (of its replaced body when it has one),
/// each as a number, or as `->` for a word that is no small number: a
/// pointer, which is the same on the two sides only when they hold one
/// object. Known objects print as themselves.
fn printBodyWords(transcript: *Transcript, object: *Object, known_objects: []const *Object) void {
    const own_body: *const c.MVMP6opaqueBody = @ptrCast(@alignCast(bodyOf(object)));
    const replaced = own_body.replaced != null;
    const words: [*]const u64 = if (own_body.replaced) |replaced_body| @ptrCast(@alignCast(replaced_body)) else @ptrCast(@alignCast(bodyOf(object)));
    const word_count = (object.st.*.size - @sizeOf(c.MVMObject)) / 8;
    transcript.print(" {s}", .{if (replaced) "replaced" else "in place"});
    word: for (0..word_count) |word_index| {
        // The first word of a body in place is the pointer to a replaced one.
        const word = words[word_index];
        for (known_objects, 0..) |known_object, known_index| {
            if (word == @intFromPtr(known_object)) {
                transcript.print(" known{d}", .{known_index});
                continue :word;
            }
        }
        if (word < (1 << 32) or word > ~@as(u64, 0) - (1 << 32)) transcript.print(" {x}", .{word}) else transcript.print(" ->", .{});
    }
    transcript.print("\n", .{});
}

test "twins: the attribute functions and the functions of P6opaque.h answer the same on the two sides" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    for (&twin_cases) |*twin_case| {
        current_twin_case = twin_case;
        try expectTwinTranscripts(tc, &types, twin_case, transcribeAttributes);
    }
}

/// The box functions on an object of the side's type: each one the type
/// has a box target for, and the reads that fall back to another target.
fn transcribeBoxes(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    _ = types;
    const composed_type = twins.typeOf(side);
    const st: *c.MVMSTable = composed_type.st;
    const repr_data = reprDataOf(st).?;
    const box_funcs = &st.REPR.*.box_funcs;
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const body = bodyOf(object);
    const has_int = repr_data.unbox_int_slot >= 0;
    const has_uint = repr_data.unbox_uint_slot >= 0;
    const int_is_big = has_int and repr_data.flattened_stables[@intCast(repr_data.unbox_int_slot)].*.REPR.*.ID == c.MVM_REPR_ID_P6bigint;

    if (has_int) {
        for ([_]i64{ 0, 42, -5, std.math.minInt(i64), std.math.maxInt(i64) }) |value| {
            box_funcs.set_int.?(tc, st, object, body, value);
            transcript.print("set_int {d}: get_int {d}", .{ value, box_funcs.get_int.?(tc, st, object, body) });
            // A negative big integer is no unsigned one; a native integer's
            // bits are read as they are.
            if (!int_is_big or value >= 0) transcript.print(", get_uint {d}", .{box_funcs.get_uint.?(tc, st, object, body)});
            transcript.print("\n", .{});
        }
    }
    if (has_int or has_uint) {
        for ([_]u64{ 0, 7, 1 << 62, (1 << 63) + 1, std.math.maxInt(u64) }) |value| {
            box_funcs.set_uint.?(tc, st, object, body, value);
            transcript.print("set_uint {d}: get_uint {d}", .{ value, box_funcs.get_uint.?(tc, st, object, body) });
            if (!int_is_big or value <= std.math.maxInt(i64)) transcript.print(", get_int {d}", .{box_funcs.get_int.?(tc, st, object, body)});
            transcript.print("\n", .{});
        }
    }
    if (repr_data.unbox_num_slot >= 0) {
        for ([_]f64{ 0.0, -1.5, 1e300 }) |value| {
            box_funcs.set_num.?(tc, st, object, body, value);
            transcript.print("set_num {d}: get_num {d}\n", .{ value, box_funcs.get_num.?(tc, st, object, body) });
        }
    }
    if (repr_data.unbox_str_slot >= 0) {
        transcript.print("get_str before a set: {s}\n", .{if (box_funcs.get_str.?(tc, st, object, body) == null) "the null string" else "a string"});
        const text = vmString(tc, "boxed");
        box_funcs.set_str.?(tc, st, object, body, text);
        transcript.print("set_str: get_str gives {s}\n", .{if (box_funcs.get_str.?(tc, st, object, body) == text) "the string set" else "another"});
    }
    if (repr_data.unbox_slots != null) {
        for (0..c.MVM_REPR_MAX_COUNT) |repr_id| {
            if (repr_data.unbox_slots[repr_id] == 0xffff) continue;
            const boxed_address = box_funcs.get_boxed_ref.?(tc, st, object, body, @intCast(repr_id));
            transcript.print("get_boxed_ref of REPR {d}: at {d}\n", .{ repr_id, @intFromPtr(boxed_address.?) - @intFromPtr(object) });
        }
    }
    const spec: *const c.MVMStorageSpec = st.REPR.*.get_storage_spec.?(tc, st);
    transcript.print("spec: inlineable {d}, bits {d}, align {d}, boxed primitive {d}, can box {d}, unsigned {d}\n", .{ spec.inlineable, spec.bits, spec.@"align", spec.boxed_primitive, spec.can_box, spec.is_unsigned });
    transcript.print("a box keeps:", .{});
    for ([_]u16{ c.MVM_reg_int64, c.MVM_reg_uint64, c.MVM_reg_num64, c.MVM_reg_str }) |register_kind|
        transcript.print(" {d}", .{side.box_keeps_value(tc, st, register_kind)});
    transcript.print("\nbody:", .{});
    printBodyWords(transcript, object, &.{});
}

test "twins: the box functions answer the same on the two sides" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    for (&twin_cases) |*twin_case| try expectTwinTranscripts(tc, &types, twin_case, transcribeBoxes);
}

/// The delegate functions on an object of a type with a positional and an
/// associative delegate, each with a value to vivify: every slot of
/// `pos_funcs` and `ass_funcs` that P6opaque has, `elems`, and
/// `MVM_P6opaque_at_pos`.
fn transcribeDelegates(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    _ = types;
    const boot_types = &tc.instance.*.boot_types;
    const composed_type = twins.typeOf(side);
    const st: *c.MVMSTable = composed_type.st;
    const pos_funcs = &st.REPR.*.pos_funcs;
    const ass_funcs = &st.REPR.*.ass_funcs;
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const body = bodyOf(object);
    const known_objects = [_]*Object{ twins.keys[0], twins.keys[1], composed_type };
    var value: c.MVMRegister = undefined;

    transcript.print("elems of nothing bound: {d}\n", .{st.REPR.*.elems.?(tc, st, object, body)});
    pos_funcs.push.?(tc, st, object, body, .{ .o = known_objects[0] }, c.MVM_reg_obj);
    pos_funcs.push.?(tc, st, object, body, .{ .o = known_objects[1] }, c.MVM_reg_obj);
    pos_funcs.unshift.?(tc, st, object, body, .{ .o = known_objects[2] }, c.MVM_reg_obj);
    transcript.print("after two pushes and an unshift: elems {d};", .{st.REPR.*.elems.?(tc, st, object, body)});
    for (0..3) |index| {
        pos_funcs.at_pos.?(tc, st, object, body, @intCast(index), &value, c.MVM_reg_obj);
        transcript.print(" ", .{});
        printRegister(transcript, tc, .object, value, &known_objects);
    }
    side.at_pos(tc, st, object, body, 1, &value, c.MVM_reg_obj);
    transcript.print("; MVM_P6opaque_at_pos 1: ", .{});
    printRegister(transcript, tc, .object, value, &known_objects);
    pos_funcs.bind_pos.?(tc, st, object, body, 4, .{ .o = known_objects[1] }, c.MVM_reg_obj);
    transcript.print("\nafter bind_pos 4: elems {d}", .{st.REPR.*.elems.?(tc, st, object, body)});
    pos_funcs.set_elems.?(tc, st, object, body, 6);
    transcript.print("; after set_elems 6: elems {d}", .{st.REPR.*.elems.?(tc, st, object, body)});
    pos_funcs.set_elems.?(tc, st, object, body, 3);
    pos_funcs.pop.?(tc, st, object, body, &value, c.MVM_reg_obj);
    transcript.print("; after set_elems 3: pop ", .{});
    printRegister(transcript, tc, .object, value, &known_objects);
    pos_funcs.shift.?(tc, st, object, body, &value, c.MVM_reg_obj);
    transcript.print(", shift ", .{});
    printRegister(transcript, tc, .object, value, &known_objects);
    const spliced_in: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, spliced_in, known_objects[2]);
    c.MVM_repr_push_o(tc, spliced_in, known_objects[1]);
    pos_funcs.splice.?(tc, st, object, body, spliced_in, 0, 1);
    transcript.print("\nafter a splice of two for one: elems {d};", .{st.REPR.*.elems.?(tc, st, object, body)});
    for (0..2) |index| {
        pos_funcs.at_pos.?(tc, st, object, body, @intCast(index), &value, c.MVM_reg_obj);
        transcript.print(" ", .{});
        printRegister(transcript, tc, .object, value, &known_objects);
    }

    const hash_key: *Object = @ptrCast(vmString(tc, "key"));
    transcript.print("\nexists_key before: {d}", .{ass_funcs.exists_key.?(tc, st, object, body, hash_key)});
    ass_funcs.at_key.?(tc, st, object, body, hash_key, &value, c.MVM_reg_obj);
    transcript.print("; at_key before: ", .{});
    printRegister(transcript, tc, .object, value, &known_objects);
    ass_funcs.bind_key.?(tc, st, object, body, hash_key, .{ .o = known_objects[1] }, c.MVM_reg_obj);
    ass_funcs.at_key.?(tc, st, object, body, hash_key, &value, c.MVM_reg_obj);
    transcript.print("; after bind_key: exists_key {d}, at_key ", .{ass_funcs.exists_key.?(tc, st, object, body, hash_key)});
    printRegister(transcript, tc, .object, value, &known_objects);
    ass_funcs.delete_key.?(tc, st, object, body, hash_key);
    transcript.print("; after delete_key: exists_key {d}\n", .{ass_funcs.exists_key.?(tc, st, object, body, hash_key)});
}

/// A type with one delegate of each kind, each with a value to vivify.
const delegates_twin_case: TwinCase = .{ .name = "a positional and an associative delegate", .classes = &.{
    .{ .parent_count = 1, .attributes = &.{.{ .name = "$!hash", .associative_delegate = true, .auto_viv = true }} },
    .{ .attributes = &.{ .{ .name = "$!count", .kind = .int64 }, .{ .name = "$!list", .positional_delegate = true, .auto_viv = true } } },
} };

/// A type with only an associative delegate: `elems` asks it.
fn transcribeAssociativeElems(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    _ = types;
    const composed_type = twins.typeOf(side);
    const st: *c.MVMSTable = composed_type.st;
    const object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    const body = bodyOf(object);
    transcript.print("elems before: {d}", .{st.REPR.*.elems.?(tc, st, object, body)});
    st.REPR.*.ass_funcs.bind_key.?(tc, st, object, body, @ptrCast(vmString(tc, "key")), .{ .o = composed_type }, c.MVM_reg_obj);
    transcript.print("; after a bind_key: {d}\n", .{st.REPR.*.elems.?(tc, st, object, body)});
}

test "twins: the delegate functions answer the same on the two sides" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    try expectTwinTranscripts(tc, &types, &delegates_twin_case, transcribeDelegates);
    const associative_only: TwinCase = .{ .name = "an associative delegate only", .classes = &.{
        .{ .attributes = &.{.{ .name = "$!hash", .associative_delegate = true, .auto_viv = true }} },
    } };
    try expectTwinTranscripts(tc, &types, &associative_only, transcribeAssociativeElems);
}

/// Binds every attribute of the case that test values exist for, and
/// prints every one of them as it reads.
fn bindEveryAttribute(tc: *c.MVMThreadContext, object: *Object, slots: []const SlotName, known_objects: []const *Object) void {
    const st: *c.MVMSTable = object.st;
    for (slots, 0..) |slot, position| {
        if (slot.attribute.kind == .native_call) continue;
        st.REPR.*.attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), slot.key, vmString(tc, slot.attribute.name), c.MVM_NO_HINT, valueToBind(tc, slot.attribute.kind, position, known_objects), registerKindOf(slot.attribute.kind));
    }
}

fn printEveryAttribute(transcript: *Transcript, tc: *c.MVMThreadContext, object: *Object, slots: []const SlotName, known_objects: []const *Object) void {
    const st: *c.MVMSTable = object.st;
    for (slots) |slot| {
        if (slot.attribute.kind == .native_call) continue;
        var value: c.MVMRegister = undefined;
        st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, vmString(tc, slot.attribute.name), c.MVM_NO_HINT, &value, registerKindOf(slot.attribute.kind));
        transcript.print(" {s}=", .{slot.attribute.name});
        printRegister(transcript, tc, slot.attribute.kind, value, known_objects);
    }
    transcript.print("\n", .{});
}

/// `copy_to` (through `MVM_repr_clone`), `serialize` and `deserialize` of
/// an object with every attribute bound; then, where the case's type can
/// be a mixin's base, `change_type` to a mixin of the side that adds a
/// class, the attributes read through the new type from the replaced body,
/// a copy of the changed object, and a full collection of it.
fn transcribeCopies(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    const twin_case = current_twin_case;
    const composed_type = twins.typeOf(side);
    const st: *c.MVMSTable = composed_type.st;
    var slot_buffer: [16]SlotName = undefined;
    const slots = slotNames(twin_case, twins, &slot_buffer);
    var object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    // Objects the two sides share: an object's row names what it refers to
    // by its place in the serialization context, which is another for the
    // type of each side.
    const known_objects = [_]*Object{ twins.keys[0], twins.keys[twin_case.classes.len -| 1] };
    bindEveryAttribute(tc, object, slots, &known_objects);

    const clone: *Object = c.MVM_repr_clone(tc, object);
    transcript.print("the clone is {s} of the type; it reads", .{if (clone != object and clone.st == st) "another object" else "not an object"});
    printEveryAttribute(transcript, tc, clone, slots, &known_objects);
    transcript.print("its body:", .{});
    printBodyWords(transcript, clone, &known_objects);

    // The object's row, and an object read from it.
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    defer row_writer.deinit();
    for ([_][*:0]const u8{ "even", "odd" }) |text| row_writer.noteString(tc, vmString(tc, text));
    for (slots) |slot| {
        // A big integer beyond 32 bits is written as its decimal digits, a
        // string the heap must have (see `noteString`).
        if (slot.attribute.kind != .bigint) continue;
        var value: c.MVMRegister = undefined;
        st.REPR.*.attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), slot.key, vmString(tc, slot.attribute.name), c.MVM_NO_HINT, &value, c.MVM_reg_int64);
        var digits_buffer: [32]u8 = @splat(0);
        _ = std.fmt.bufPrint(digits_buffer[0..31], "{d}", .{value.i64}) catch unreachable;
        row_writer.noteString(tc, vmString(tc, @ptrCast(&digits_buffer)));
    }
    st.REPR.*.serialize.?(tc, st, bodyOf(object), &row_writer.grow.writer);
    transcript.print("the object's row: {x}\n", .{row_writer.written()});
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, row_writer.written());
    defer c.MVM_free(row_reader.reader);
    const read_object: *Object = st.REPR.*.allocate.?(tc, st);
    st.REPR.*.deserialize.?(tc, st, read_object, bodyOf(read_object), row_reader.reader);
    transcript.print("read to offset {d}; it reads", .{row_reader.read_offset});
    printEveryAttribute(transcript, tc, read_object, slots, &known_objects);

    // The mixin: a class `Added` in front of the case's classes.
    var classes: [8]Class = undefined;
    const added_key = newOpaqueType(tc, "Added");
    classes[0] = .{ .key = added_key, .parent_count = 1, .attributes = &.{ .{ .name = "$!added_big", .kind = .bigint }, .{ .name = "$!added" }, .{ .name = "$!added_count", .kind = .int64 } } };
    for (twin_case.classes, 0..) |twin_class, class_index|
        classes[class_index + 1] = .{ .key = twins.keys[class_index], .attributes = twin_class.attributes, .parent_count = twin_class.parent_count };
    const mixin_type = newMixinType(tc, "Mixin");
    c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, types, classes[0 .. twin_case.classes.len + 1]));
    st.REPR.*.change_type.?(tc, object, mixin_type);
    const mixin_st: *c.MVMSTable = object.st;
    transcript.print("changed: {s}; it reads", .{if (mixin_st == mixin_type.st) "the mixin's type" else "another type"});
    printEveryAttribute(transcript, tc, object, slots, &known_objects);
    var added_value: c.MVMRegister = undefined;
    mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), added_key, vmString(tc, "$!added_big"), c.MVM_NO_HINT, &added_value, c.MVM_reg_int64);
    transcript.print("the big integer added reads {d}; body:", .{added_value.i64});
    printBodyWords(transcript, object, &known_objects);
    mixin_st.REPR.*.attr_funcs.bind_attribute.?(tc, mixin_st, object, bodyOf(object), added_key, vmString(tc, "$!added"), c.MVM_NO_HINT, .{ .o = twins.keys[0] }, c.MVM_reg_obj);
    mixin_st.REPR.*.attr_funcs.bind_attribute.?(tc, mixin_st, object, bodyOf(object), added_key, vmString(tc, "$!added_count"), c.MVM_NO_HINT, .{ .i64 = 77 }, c.MVM_reg_int64);

    // A copy of an object whose body was replaced has its body in place.
    const changed_clone: *Object = c.MVM_repr_clone(tc, object);
    transcript.print("the changed object's clone reads", .{});
    printEveryAttribute(transcript, tc, changed_clone, slots, &known_objects);
    transcript.print("its body:", .{});
    printBodyWords(transcript, changed_clone, &known_objects);

    // A full collection marks the object through its replaced body.
    c.MVM_gc_root_temp_push(tc, @ptrCast(&object));
    nextCollectionFull(tc.instance);
    c.MVM_gc_enter_from_allocator(tc);
    c.MVM_gc_root_temp_pop(tc);
    transcript.print("after a full collection it reads", .{});
    printEveryAttribute(transcript, tc, object, slots, &known_objects);
    mixin_st.REPR.*.attr_funcs.get_attribute.?(tc, mixin_st, object, bodyOf(object), added_key, vmString(tc, "$!added_count"), c.MVM_NO_HINT, &added_value, c.MVM_reg_int64);
    transcript.print("the count added reads {d}\n", .{added_value.i64});
}

test "twins: copy_to, serialize, deserialize and change_type answer the same on the two sides" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    for (&twin_cases) |*twin_case| {
        // A native call site has no `serialize`, and P6opaque refuses to
        // write a type that flattens one.
        if (std.mem.find(u8, twin_case.name, "native call") != null) continue;
        current_twin_case = twin_case;
        try expectTwinTranscripts(tc, &types, twin_case, transcribeCopies);
    }
}

/// Objects in the nursery, their references to objects in the nursery: a
/// collection moves them, and `gc_mark` gives the collector every
/// reference and every flattened string.
fn transcribeCollection(tc: *c.MVMThreadContext, side: *const Side, twins: *const Twins, types: *const Types, transcript: *Transcript) void {
    _ = types;
    const boot_types = &tc.instance.*.boot_types;
    const twin_case = current_twin_case;
    const composed_type = twins.typeOf(side);
    var slot_buffer: [16]SlotName = undefined;
    const slots = slotNames(twin_case, twins, &slot_buffer);

    c.MVM_gc_allocate_gen2_default_clear(tc);
    defer c.MVM_gc_allocate_gen2_default_set(tc);
    var object: *Object = c.MVM_repr_alloc_init(tc, composed_type);
    c.MVM_gc_root_temp_push(tc, @ptrCast(&object));
    var referenced: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_gc_root_temp_push(tc, @ptrCast(&referenced));
    c.MVM_repr_push_o(tc, referenced, composed_type);
    {
        const st: *c.MVMSTable = object.st;
        for (slots, 0..) |slot, position| {
            const kind = slot.attribute.kind;
            if (kind == .native_call) continue;
            // The name first: it is allocated, and the value must not move
            // between its read and the bind.
            const name = vmString(tc, slot.attribute.name);
            const value: c.MVMRegister = if (kind == .object) .{ .o = referenced } else valueToBind(tc, kind, position, &.{composed_type});
            st.REPR.*.attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), slot.key, name, c.MVM_NO_HINT, value, registerKindOf(kind));
        }
    }
    const object_before = @intFromPtr(object);
    const referenced_before = @intFromPtr(referenced);
    c.MVM_gc_enter_from_allocator(tc);
    transcript.print("the object moved: {s}; what it refers to moved: {s}; it reads", .{
        if (@intFromPtr(object) != object_before) "yes" else "no",
        if (@intFromPtr(referenced) != referenced_before) "yes" else "no",
    });
    printEveryAttribute(transcript, tc, object, slots, &.{ twins.keys[0], composed_type, referenced });
    c.MVM_gc_root_temp_pop_n(tc, 2);
}

test "twins: a collection moves an object's references and flattened strings the same on the two sides" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    for (&twin_cases) |*twin_case| {
        current_twin_case = twin_case;
        try expectTwinTranscripts(tc, &types, twin_case, transcribeCollection);
    }
}

// ---- the specialiser hook: a big integer as the uint box target -------------------

/// The body of a big integer that is stored small (in 32 bits, with the
/// flag that says so).
fn smallBody(value: i32) c.MVMP6bigintBody {
    return .{ .u = .{ .smallint = .{ .flag = c.MVM_BIGINT_32_FLAG, .value = value } } };
}

/// A big integer that is stored big, for a test: `magnitude`, or 2**64 when
/// `two_to_the_64` is set, negated when `negative` is. `deinit` frees it.
const BigValue = struct {
    number: c.mp_int,

    fn init(big_value: *BigValue, magnitude: u64, two_to_the_64: bool, negative: bool) !void {
        try expectEqual(@as(c_int, c.MP_OKAY), c.mp_init(&big_value.number));
        if (two_to_the_64) {
            try expectEqual(@as(c_int, c.MP_OKAY), c.mp_2expt(&big_value.number, 64));
        } else c.mp_set_u64(&big_value.number, magnitude);
        if (negative) try expectEqual(@as(c_int, c.MP_OKAY), c.mp_neg(&big_value.number, &big_value.number));
    }
    fn deinit(big_value: *BigValue) void {
        c.mp_clear(&big_value.number);
    }
    fn body(big_value: *BigValue) c.MVMP6bigintBody {
        return .{ .u = .{ .bigint = &big_value.number } };
    }
};

/// Holds the comment the hook writes for a fold of `folded` to the C's.
/// Two texts are printed by the C library's `snprintf` and compared: the
/// C's format with the argument the C passes, `c_argument`, and the hook's
/// format constant with the value the decision folds. The C's format is a
/// copy by hand of the literal in `spesh`'s `unbox_i` and `unbox_u` arms
/// (P6opaque.c 2598 and 2670; a test cannot
/// reach the string in the C file), so what this holds is the hook's
/// constant and the folded value against that copy and the C's argument,
/// printed as the C prints it (`%ld` of an int64, for the unsigned arm too).
fn expectFoldComment(c_argument: c_long, folded: c.MVMint64) !void {
    var c_text: [64]u8 = undefined;
    var hook_text: [64]u8 = undefined;
    const c_length: usize = @intCast(c.snprintf(&c_text, c_text.len, "unboxed literal to value %ld", c_argument));
    const hook_length: usize = @intCast(c.snprintf(&hook_text, hook_text.len, spesh_hook.unboxed_integer_comment, folded));
    try std.testing.expectEqualStrings(c_text[0..c_length], hook_text[0..hook_length]);
}

/// Holds the decision of `unbox_u` / `decont_u` on a known body to
/// `expected`, with the object known to be concrete and not: `fold` and
/// `decline` do not go by that, and `emit` is `decline` for an object not
/// known to be concrete. A fold's comment is held to the C's, whose
/// argument is `c_argument`.
fn expectUnsignedDecision(body: *const c.MVMP6bigintBody, expected: spesh_hook.UnboxDecision, c_argument: c_long) !void {
    for ([_]bool{ true, false }) |known_concrete| {
        const decision = spesh_hook.bigIntegerUnboxDecision(.unsigned, body, known_concrete);
        const expected_here: spesh_hook.UnboxDecision = if (expected == .emit and !known_concrete) .decline else expected;
        try expectEqual(expected_here, decision);
        if (decision == .fold) try expectFoldComment(c_argument, decision.fold);
    }
}

test "the hook's decision on unbox_u of a known big integer: wrap a small one, fold up to 2**64 - 1, decline a big negative" {
    // The C's `value` of a small body is `body->u.smallint.value` and of a
    // big one `mp_get_mag_u64(i)`, both stored in an MVMint64 and printed
    // with %ld: the rows hand `expectFoldComment` that expression.

    // Small 5.
    var small_five = smallBody(5);
    try expectUnsignedDecision(&small_five, .{ .fold = 5 }, small_five.u.smallint.value);

    // Small -1 wraps, as P6bigint's get_uint gives 2**64 - 1 for it (R14):
    // the register's bits are those of -1, and the comment says -1.
    var small_minus_one = smallBody(-1);
    try expectUnsignedDecision(&small_minus_one, .{ .fold = -1 }, small_minus_one.u.smallint.value);
    try expectEqual(@as(u64, std.math.maxInt(u64)), @as(u64, @bitCast(spesh_hook.bigIntegerUnboxDecision(.unsigned, &small_minus_one, true).fold)));

    // Small -2**31, the least a small body holds, wraps too.
    var small_least = smallBody(std.math.minInt(i32));
    try expectUnsignedDecision(&small_least, .{ .fold = std.math.minInt(i32) }, small_least.u.smallint.value);

    // Big 2**63: folded; printed signed, as the C prints it.
    var two_to_the_63: BigValue = undefined;
    try two_to_the_63.init(1 << 63, false, false);
    defer two_to_the_63.deinit();
    var body = two_to_the_63.body();
    try expectUnsignedDecision(&body, .{ .fold = std.math.minInt(i64) }, @bitCast(c.mp_get_mag_u64(&two_to_the_63.number)));
    try expectEqual(@as(u64, 1 << 63), @as(u64, @bitCast(spesh_hook.bigIntegerUnboxDecision(.unsigned, &body, true).fold)));

    // Big 2**64 - 1: folded; printed as -1.
    var two_to_the_64_less_one: BigValue = undefined;
    try two_to_the_64_less_one.init(std.math.maxInt(u64), false, false);
    defer two_to_the_64_less_one.deinit();
    body = two_to_the_64_less_one.body();
    try expectUnsignedDecision(&body, .{ .fold = -1 }, @bitCast(c.mp_get_mag_u64(&two_to_the_64_less_one.number)));

    // Big 2**64: too big to fold; the read is emitted, which throws when it
    // runs as the unbox does.
    var two_to_the_64: BigValue = undefined;
    try two_to_the_64.init(0, true, false);
    defer two_to_the_64.deinit();
    body = two_to_the_64.body();
    try expectUnsignedDecision(&body, .emit, 0);

    // A big negative is declined, whatever it holds: -2**63, -2**64, and
    // -2**31, which is big when a big-integer operation made it (OB224).
    inline for (.{ .{ 1 << 63, false }, .{ 0, true }, .{ 1 << 31, false } }) |negative_row| {
        var negative: BigValue = undefined;
        try negative.init(negative_row[0], negative_row[1], true);
        defer negative.deinit();
        body = negative.body();
        try expectUnsignedDecision(&body, .decline, 0);
    }

    // No known value: the read for an object known to be concrete.
    try expectEqual(spesh_hook.UnboxDecision.emit, spesh_hook.bigIntegerUnboxDecision(.unsigned, null, true));
    try expectEqual(spesh_hook.UnboxDecision.decline, spesh_hook.bigIntegerUnboxDecision(.unsigned, null, false));
}

/// The argument the C's `unbox_i` arm prints for a big body it folds,
/// from the C's two expressions (P6opaque.c 2580 and 2586) and not from the
/// hook: `MP_NEG == i->sign ? -res : res` of the magnitude for at most 63
/// bits, and `-9223372036854775807ULL - 1` for -2**63.
fn signedFoldArgumentOfTheC(number: *const c.mp_int) c_long {
    const magnitude: u64 = c.mp_get_mag_u64(number);
    if (c.mp_count_bits(number) <= 63) return @bitCast(if (number.sign == c.MP_NEG) 0 -% magnitude else magnitude);
    return @bitCast(@as(u64, 0) -% 9223372036854775807 -% 1);
}

test "the hook's decision on unbox_i of a known big integer: fold what fits an int64" {
    // The signed arm, which programs reach (the census has its lines); its
    // decision is the other half of the function tested above.
    var small_minus_one = smallBody(-1);
    const small_decision = spesh_hook.bigIntegerUnboxDecision(.signed, &small_minus_one, false);
    try expectEqual(spesh_hook.UnboxDecision{ .fold = -1 }, small_decision);
    try expectFoldComment(small_minus_one.u.smallint.value, small_decision.fold);

    const Row = struct { magnitude: u64, two_to_the_64: bool = false, negative: bool, expected: spesh_hook.UnboxDecision };
    for ([_]Row{
        .{ .magnitude = 1 << 62, .negative = false, .expected = .{ .fold = 1 << 62 } },
        .{ .magnitude = 1 << 62, .negative = true, .expected = .{ .fold = -(1 << 62) } },
        .{ .magnitude = (1 << 63) - 1, .negative = false, .expected = .{ .fold = std.math.maxInt(i64) } },
        .{ .magnitude = 1 << 63, .negative = true, .expected = .{ .fold = std.math.minInt(i64) } },
        // Out of an int64's range: the read, which throws when it runs.
        .{ .magnitude = 1 << 63, .negative = false, .expected = .emit },
        .{ .magnitude = (1 << 63) + 1, .negative = true, .expected = .emit },
        .{ .magnitude = 0, .two_to_the_64 = true, .negative = false, .expected = .emit },
        .{ .magnitude = 0, .two_to_the_64 = true, .negative = true, .expected = .emit },
    }) |row| {
        var big_value: BigValue = undefined;
        try big_value.init(row.magnitude, row.two_to_the_64, row.negative);
        defer big_value.deinit();
        var body = big_value.body();
        const decision = spesh_hook.bigIntegerUnboxDecision(.signed, &body, true);
        try expectEqual(row.expected, decision);
        const not_concrete: spesh_hook.UnboxDecision = if (row.expected == .emit) .decline else row.expected;
        try expectEqual(not_concrete, spesh_hook.bigIntegerUnboxDecision(.signed, &body, false));
        // The comment of a fold: the C's argument, computed here as the C
        // computes it, against the value the hook's decision folds.
        if (decision == .fold) try expectFoldComment(signedFoldArgumentOfTheC(&big_value.number), decision.fold);
    }
}

test "the hook boxes into a big integer with the unsigned instruction for box_u, the int cache's form for a cached type" {
    // The place of a type in the int cache is 0 to 3, and below 0 for a
    // type outside it. The opcodes are held to the names the VM's op table
    // has for them too.
    const Row = struct { index: i32, signed_name: []const u8, unsigned_name: []const u8 };
    for ([_]Row{
        .{ .index = -1, .signed_name = "sp_fastbox_bi", .unsigned_name = "sp_fastbox_bu" },
        .{ .index = 0, .signed_name = "sp_fastbox_bi_ic", .unsigned_name = "sp_fastbox_bu_ic" },
        .{ .index = 3, .signed_name = "sp_fastbox_bi_ic", .unsigned_name = "sp_fastbox_bu_ic" },
    }) |row| {
        const unsigned_op = spesh_hook.bigIntegerBoxOp(.unsigned, row.index);
        const signed_op = spesh_hook.bigIntegerBoxOp(.signed, row.index);
        try expectEqual(@as(u16, if (row.index < 0) c.MVM_OP_sp_fastbox_bu else c.MVM_OP_sp_fastbox_bu_ic), unsigned_op);
        try expectEqual(@as(u16, if (row.index < 0) c.MVM_OP_sp_fastbox_bi else c.MVM_OP_sp_fastbox_bi_ic), signed_op);
        try std.testing.expectEqualStrings(row.unsigned_name, std.mem.span(@as([*:0]const u8, moar.opNameOf(c.MVM_op_get_op(unsigned_op)))));
        try std.testing.expectEqualStrings(row.signed_name, std.mem.span(@as([*:0]const u8, moar.opNameOf(c.MVM_op_get_op(signed_op)))));
    }
}

const made_up_register_count = support.made_up_register_count;
const MadeUpInstruction = support.MadeUpInstruction;

/// What the hook left: the instruction with its operands as the op
/// takes them, its comments in the order they were written, and of each
/// register the facts' flags, whether its guard is used and whether the
/// instruction reads it; then what the target is known to be and the
/// spesh slots. `box_type` is the type the hook was asked about;
/// `original_opcode` the op the instruction had.
fn printMadeUp(made_up: *const MadeUpInstruction, transcript: *Transcript, box_type: *Object, original_opcode: u16) void {
    const ins = &made_up.ins;
    const operands = ins.operands;
    const opcode = moar.opcodeOf(ins.info);
    transcript.print("    {s}", .{moar.opNameOf(ins.info)});
    if (opcode == original_opcode) {
        transcript.print(" (left as it is: its operands are {s})", .{if (@intFromPtr(operands) == @intFromPtr(&made_up.operands)) "the ones it had" else "others"});
    } else switch (opcode) {
        c.MVM_OP_const_i64 => transcript.print(" r{d}, {d} (as unsigned {d})", .{ operands[0].reg.orig, operands[1].lit_i64, @as(u64, @bitCast(operands[1].lit_i64)) }),
        c.MVM_OP_sp_p6oget_bi, c.MVM_OP_sp_p6oget_bu => transcript.print(" r{d}, r{d}, offset {d}", .{ operands[0].reg.orig, operands[1].reg.orig, operands[2].lit_i16 }),
        c.MVM_OP_sp_fastbox_bi, c.MVM_OP_sp_fastbox_bi_ic, c.MVM_OP_sp_fastbox_bu, c.MVM_OP_sp_fastbox_bu_ic => {
            const slot_index: usize = @intCast(operands[2].lit_i16);
            const slot_holds_the_type = slot_index < made_up.graph.num_spesh_slots and
                @intFromPtr(made_up.graph.spesh_slots[slot_index]) == @intFromPtr(box_type.st);
            transcript.print(" r{d}, size {d}, spesh slot {d} ({s}), offset {d}, r{d}, int cache place {d}", .{
                operands[0].reg.orig, operands[1].lit_i16,
                slot_index,           if (slot_holds_the_type) "the STable" else "something else",
                operands[3].lit_i16,  operands[4].reg.orig,
                operands[5].lit_i16,
            });
        },
        else => transcript.print(" (an instruction this test has no row for)", .{}),
    }
    transcript.print("\n", .{});

    // The annotations are a list with the last one first.
    var comments: [8][*c]const u8 = undefined;
    var comment_count: usize = 0;
    var annotation = ins.annotations;
    while (annotation != null) : (annotation = annotation.*.next) {
        if (annotation.*.type != c.MVM_SPESH_ANN_COMMENT) continue;
        comments[comment_count] = annotation.*.data.comment;
        comment_count += 1;
    }
    while (comment_count > 0) : (comment_count -= 1) transcript.print("    # {s}\n", .{comments[comment_count - 1]});

    for (0..made_up_register_count) |register| {
        transcript.print("    r{d}: flags {d}, guard {s}, {s}\n", .{
            register,
            made_up.facts[register].flags,
            if (made_up.log_guards[register].used != 0) "used" else "not used",
            if (made_up.reads(register)) "read by the instruction" else "not read by the instruction",
        });
    }
    const target_facts = &made_up.facts[0];
    if (target_facts.flags & c.MVM_SPESH_FACT_KNOWN_VALUE != 0) transcript.print("    r0 is known to be {d}\n", .{target_facts.value.i});
    if (target_facts.flags & c.MVM_SPESH_FACT_KNOWN_TYPE != 0) transcript.print("    r0 is known to be of {s}\n", .{if (target_facts.type == box_type) "the box type" else "another type"});
    transcript.print("    spesh slots: {d}\n", .{made_up.graph.num_spesh_slots});
}

/// A P6opaque type of the side under test whose uint box target is a big
/// integer: a type composed with a big integer as its box target, which
/// compose makes the int box target, and then given that slot as its uint
/// box target instead, by hand. Compose never makes such a type and the
/// reader refuses its row (X5); the hook's arms for it are the C's all the
/// same. `in_int_cache` puts the type into the VM's int cache first, while
/// it can still box an int.
fn newUnsignedBigIntegerBox(tc: *c.MVMThreadContext, types: *const Types, debug_name: [*:0]const u8, in_int_cache: bool) *Object {
    const box_type = newOpaqueType(tc, debug_name);
    const key = newOpaqueType(tc, "Key");
    const attributes: []const Attribute = &.{.{ .name = "$!value", .kind = .bigint, .box_target = true }};
    c.MVM_repr_compose(tc, box_type, composeProtocol(tc, types, &.{.{ .key = key, .attributes = attributes }}));
    if (in_int_cache) c.MVM_intcache_for(tc, box_type);
    const repr_data: *ReprData = @ptrCast(@alignCast(box_type.st.*.REPR_data));
    repr_data.unbox_uint_slot = repr_data.unbox_int_slot;
    repr_data.unbox_int_slot = -1;
    return box_type;
}

/// How the big integer of `boxed` is stored, for a transcript's row. The
/// body is read once, as every reader of a live body reads it
/// (`layout.loadBigIntegerBody`, OB238).
fn printBigIntegerOf(transcript: *Transcript, boxed: *Object) void {
    const repr_data = reprDataOf(boxed.st).?;
    const slot: usize = @intCast(repr_data.unbox_uint_slot);
    const body_in_object: *const c.MVMP6bigintBody = @ptrCast(@alignCast(@as([*]u8, @ptrCast(bodyOf(boxed))) + repr_data.attribute_offsets[slot]));
    const held_body = layout.loadBigIntegerBody(body_in_object);
    if (held_body.u.smallint.flag == c.MVM_BIGINT_32_FLAG) {
        transcript.print("stored small ({d})", .{held_body.u.smallint.value});
    } else transcript.print("stored big ({s}, {d} bits)", .{ if (held_body.u.bigint.*.sign == c.MP_NEG) "negative" else "not negative", c.mp_count_bits(held_body.u.bigint) });
}

/// The hook of `side` on made-up `unbox_u`, `decont_u` and `box_u`
/// instructions of types whose uint box target is a big integer, in a VM
/// of its own (so that the int cache gives the two sides the same place),
/// with the specialiser's log open, so that the comments are written. No
/// address is printed.
fn transcribeUnsignedBigIntegerArms(side: *const Side, transcript: *Transcript) !void {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    side_under_test = side;
    // Nothing made here moves or is collected before the VM goes.
    c.MVM_gc_allocate_gen2_default_set(tc);
    instance.*.spesh_log_fh = c.fopen("/dev/null", "w") orelse return error.NoLogToOpen;
    const hook = opaqueOpsOf(tc, side).spesh.?;
    const types = Types.make(tc);
    const plain_type = newUnsignedBigIntegerBox(tc, &types, "UintBigBox", false);
    const cached_type = newUnsignedBigIntegerBox(tc, &types, "CachedUintBigBox", true);

    const known = c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_KNOWN_VALUE | c.MVM_SPESH_FACT_CONCRETE;
    const UnboxRow = struct { decimal: ?[*:0]const u8, flags: c.MVMint32, what: []const u8 };
    const unbox_rows = [_]UnboxRow{
        .{ .decimal = "5", .flags = known, .what = "a known 5" },
        .{ .decimal = "-1", .flags = known, .what = "a known -1" },
        .{ .decimal = "9223372036854775808", .flags = known, .what = "a known 2**63" },
        .{ .decimal = "18446744073709551615", .flags = known, .what = "a known 2**64 - 1" },
        .{ .decimal = "18446744073709551616", .flags = known, .what = "a known 2**64" },
        .{ .decimal = "18446744073709551616", .flags = known & ~@as(c.MVMint32, c.MVM_SPESH_FACT_CONCRETE), .what = "a known 2**64 without the fact that it is concrete" },
        .{ .decimal = "-9223372036854775808", .flags = known, .what = "a known -2**63" },
        .{ .decimal = "-2147483648", .flags = known, .what = "a known -2**31 read from a string" },
        .{ .decimal = null, .flags = c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE, .what = "an object known to be concrete" },
        .{ .decimal = null, .flags = c.MVM_SPESH_FACT_KNOWN_TYPE, .what = "an object not known to be concrete" },
    };
    for ([_]u16{ c.MVM_OP_unbox_u, c.MVM_OP_decont_u }) |opcode| {
        for (unbox_rows) |row| {
            var made_up: MadeUpInstruction = undefined;
            made_up.setUp(tc, opcode, &.{1});
            defer made_up.tearDown(tc);
            transcript.print("{s} of {s}", .{ moar.opNameOf(made_up.ins.info), row.what });
            made_up.facts[1].flags = row.flags;
            made_up.facts[1].type = plain_type;
            if (row.decimal) |decimal| {
                const boxed: *Object = c.MVM_repr_alloc_init(tc, plain_type);
                c.MVM_bigint_from_str(tc, boxed, decimal);
                made_up.facts[1].value.o = boxed;
                transcript.print(", ", .{});
                printBigIntegerOf(transcript, boxed);
            }
            transcript.print(":\n", .{});
            hook(tc, plain_type.st, &made_up.graph, &made_up.basic_block, &made_up.ins);
            printMadeUp(&made_up, transcript, plain_type, opcode);
        }
    }

    for ([_]*Object{ plain_type, cached_type }) |box_type| {
        for ([_]bool{ false, true }) |value_is_known| {
            var made_up: MadeUpInstruction = undefined;
            made_up.setUp(tc, c.MVM_OP_box_u, &.{ 1, 2 });
            defer made_up.tearDown(tc);
            transcript.print("box_u of {s} into a type {s} the int cache:\n", .{
                if (value_is_known) "a known value" else "a value that is not known",
                if (box_type == cached_type) "in" else "outside",
            });
            if (value_is_known) {
                made_up.facts[1].flags = c.MVM_SPESH_FACT_KNOWN_VALUE;
                made_up.facts[1].value.i = 7;
            }
            made_up.facts[2].flags = c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_KNOWN_VALUE | c.MVM_SPESH_FACT_TYPEOBJ;
            made_up.facts[2].type = box_type;
            made_up.facts[2].value.o = box_type;
            hook(tc, box_type.st, &made_up.graph, &made_up.basic_block, &made_up.ins);
            printMadeUp(&made_up, transcript, box_type, c.MVM_OP_box_u);
        }
    }
}

test "twins: the hook's arms for a big integer as the uint box target leave a made-up instruction the same on the two sides" {
    // No program can make such a type, so no census has these arms'
    // lines: here the Zig hook and the linked library's (the C's, in a
    // build whose P6opaque is C) are handed the same made-up instructions,
    // and what each leaves is held to the other's: the instruction, its
    // operands, its comments, the guards kept and the registers read.
    var transcripts: [2]Transcript = .{ .init(), .init() };
    defer for (&transcripts) |*transcript| transcript.deinit();
    for (both_sides, 0..) |side, side_index| try transcribeUnsignedBigIntegerArms(side, &transcripts[side_index]);
    try expect(transcripts[1].text().len > 0);
    try std.testing.expectEqualStrings(transcripts[1].text(), transcripts[0].text());
    // What the decisions come to, whatever the sides: R14's and OB116's.
    errdefer std.debug.print("---- what the two sides agreed on\n{s}", .{transcripts[0].text()});
    for ([_][]const u8{
        "unbox_u of a known -1, stored small (-1):\n    const_i64 r0, -1 (as unsigned 18446744073709551615)\n    # unboxed literal to value -1\n",
        "unbox_u of a known 2**63, stored big (not negative, 64 bits):\n    const_i64 r0, -9223372036854775808 (as unsigned 9223372036854775808)\n    # unboxed literal to value -9223372036854775808\n",
        "unbox_u of a known 2**64, stored big (not negative, 65 bits):\n    sp_p6oget_bu r0, r1, offset 8\n    # unbox_u a UintBigBox\n",
        "unbox_u of a known -2**63, stored big (negative, 64 bits):\n    unbox_u (left as it is: its operands are the ones it had)\n    r0: flags 0, guard not used",
        "decont_u of an object known to be concrete:\n    sp_p6oget_bu r0, r1, offset 8\n    # decont_u a UintBigBox\n",
        "box_u of a known value into a type outside the int cache:\n    sp_fastbox_bu r0, size 40, spesh slot 0 (the STable), offset 32, r1, int cache place -1\n    # box_u into a UintBigBox\n    # could have made literal\n",
        // The place itself is the VM's to give (its own int type has the
        // first); the cached form with a place is what is held here.
        "box_u of a value that is not known into a type in the int cache:\n    sp_fastbox_bu_ic r0, size 40, spesh slot 0 (the STable), offset 32, r1, int cache place ",
    }) |expected_lines| try expect(std.mem.find(u8, transcripts[0].text(), expected_lines) != null);
    try expect(std.mem.find(u8, transcripts[0].text(), "sp_fastbox_bu_ic r0, size 40, spesh slot 0 (the STable), offset 32, r1, int cache place -1") == null);
    if (std.c.getenv("P6OPAQUE_TEST_TRANSCRIPTS") != null) std.debug.print("---- the hook's unsigned big-integer arms\n{s}", .{transcripts[0].text()});
}

test "the hook leaves the decont of a container type to the container's fetch, and lowers its unbox" {
    // `decont_s` of a concrete object of a type with a container spec is
    // the container's `fetch_s`, and so for the other three: what the
    // container holds, not the type's own box target. The C's hook rewrote
    // it into a read of the box target all the same, so that a program read
    // another value once it was specialised, until OB225 of traces
    // llm/bench/cfix-open-bugs.md was fixed in it. Now neither hook does,
    // so this is a test of both sides: the Zig one, and the library's,
    // whichever P6opaque it has. (While the C's hook rewrote it, the table
    // test below told by this which table was linked.)
    try expectContainerDecontLeftBy(&zig_side);
    try expectContainerDecontLeftBy(&library_side);
}

/// The body of the test above, for the hook of `side`.
fn expectContainerDecontLeftBy(side: *const Side) !void {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    side_under_test = side;
    // Nothing made here moves or is collected before the VM goes.
    c.MVM_gc_allocate_gen2_default_set(tc);
    instance.*.spesh_log_fh = c.fopen("/dev/null", "w") orelse return error.NoLogToOpen;
    const hook = opaqueOpsOf(tc, side).spesh.?;
    const types = Types.make(tc);

    // A type with a big integer, a num and a str as its box targets, and
    // one with a big integer as its uint box target.
    const signed_type = newOpaqueType(tc, "EveryBox");
    const attributes: []const Attribute = &.{
        .{ .name = "$!big", .kind = .bigint, .box_target = true },
        .{ .name = "$!num", .kind = .num64, .box_target = true },
        .{ .name = "$!str", .kind = .str, .box_target = true },
    };
    c.MVM_repr_compose(tc, signed_type, composeProtocol(tc, &types, &.{.{ .key = newOpaqueType(tc, "Key"), .attributes = attributes }}));
    const unsigned_type = newUnsignedBigIntegerBox(tc, &types, "UintBigBox", false);

    // The hook asks only whether the type has a container spec, and the
    // type has this one only while the hook runs.
    var made_up_spec = std.mem.zeroes(c.MVMContainerSpec);

    const Row = struct { box_type: *Object, decont_op: u16, unbox_op: u16, read_op: u16 };
    for ([_]Row{
        .{ .box_type = signed_type, .decont_op = c.MVM_OP_decont_i, .unbox_op = c.MVM_OP_unbox_i, .read_op = c.MVM_OP_sp_p6oget_bi },
        .{ .box_type = unsigned_type, .decont_op = c.MVM_OP_decont_u, .unbox_op = c.MVM_OP_unbox_u, .read_op = c.MVM_OP_sp_p6oget_bu },
        .{ .box_type = signed_type, .decont_op = c.MVM_OP_decont_n, .unbox_op = c.MVM_OP_unbox_n, .read_op = c.MVM_OP_sp_p6oget_n },
        .{ .box_type = signed_type, .decont_op = c.MVM_OP_decont_s, .unbox_op = c.MVM_OP_unbox_s, .read_op = c.MVM_OP_sp_p6oget_s },
    }) |row| {
        for ([_]bool{ false, true }) |is_container| {
            for ([_]u16{ row.decont_op, row.unbox_op }) |opcode| {
                for ([_]bool{ false, true }) |value_is_known| {
                    // A known value is folded by the arms; that is tested on
                    // the two sides above, and here only that the decont of
                    // a container is not folded either.
                    const left_as_it_is = is_container and opcode == row.decont_op;
                    if (value_is_known and !left_as_it_is) continue;
                    var made_up: MadeUpInstruction = undefined;
                    made_up.setUp(tc, opcode, &.{1});
                    defer made_up.tearDown(tc);
                    made_up.facts[1].flags = c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE;
                    made_up.facts[1].type = row.box_type;
                    if (value_is_known) {
                        made_up.facts[1].flags |= c.MVM_SPESH_FACT_KNOWN_VALUE;
                        made_up.facts[1].value.o = c.MVM_repr_alloc_init(tc, row.box_type);
                    }

                    row.box_type.st.*.container_spec = if (is_container) &made_up_spec else null;
                    hook(tc, row.box_type.st, &made_up.graph, &made_up.basic_block, &made_up.ins);
                    row.box_type.st.*.container_spec = null;

                    try expect(made_up.reads(1));
                    if (left_as_it_is) {
                        try expectEqual(opcode, moar.opcodeOf(made_up.ins.info));
                        try expectEqual(@intFromPtr(&made_up.operands), @intFromPtr(made_up.ins.operands));
                        try expect(made_up.ins.annotations == null);
                        // No guard is kept for an instruction that is left.
                        try expectEqual(@as(c.MVMuint32, 0), made_up.log_guards[1].used);
                        try expectEqual(@as(c.MVMint32, 0), made_up.facts[0].flags);
                    } else {
                        try expectEqual(row.read_op, moar.opcodeOf(made_up.ins.info));
                        try expect(made_up.ins.annotations != null);
                        try expect(made_up.log_guards[1].used != 0);
                    }
                }
            }
        }
    }
}

// ---- the dump (-Ddebug-helpers) ------------------------------------------------------

/// The tests of the dump, `MVM_dump_p6opaque` (reprs/p6opaque/dump.zig):
/// the namespace below with `-Ddebug-helpers`, an empty one without, so
/// that a build without the option analyses neither the tests nor the file
/// they import. (Zig still loads that file in every build, because the
/// import names it: the file must be there.) The `comptime` block after it
/// refers to the namespace, which is what makes the test runner see its
/// tests.
///
/// What the dump prints is held to the C's `dump_p6opaque` (P6opaque.c
/// 2982-3133, compiled under DEBUG_HELPERS only, which no zig build
/// defines): the expected text is written here from the C's format
/// strings, and was compared, byte for byte, with what
/// `call MVM_dump_p6opaque(tc, obj)` printed under gdb for the same
/// objects on a `perl Configure.pl --debug` build: for the first test's
/// object before the C's dump was fixed and after, for the others' after
/// (traces llm/bench/po-dump.md).
const dump_tests = if (zig_options.debug_helpers) struct {
    const dump = @import("../reprs/p6opaque/dump.zig");

    /// The linked library's dump, which it exports when it was built with
    /// `-Ddebug-helpers` and has P6opaque in Zig. No header declares it.
    extern fn MVM_dump_p6opaque(tc: [*c]c.MVMThreadContext, object: [*c]Object) void;

    const DumpFunction = *const fn ([*c]c.MVMThreadContext, [*c]Object) callconv(.c) void;

    /// Whose dump a test calls.
    const Dumper = struct { name: []const u8, function: DumpFunction };

    /// The Zig function in this binary, and the library's export where the
    /// library has one: a library whose P6opaque is C has no dump in a zig
    /// build, with the option or without. Generates a list of one or two
    /// entries; the extern is referred to only in the second.
    const dumpers: []const Dumper = if (library_has_zig_p6opaque)
        &.{ .{ .name = "the Zig function", .function = &dump.dumpP6opaque }, .{ .name = "the library's export", .function = &MVM_dump_p6opaque } }
    else
        &.{.{ .name = "the Zig function", .function = &dump.dumpP6opaque }};

    /// A code object, as a compilation unit's reader makes one: a static
    /// frame with a name and a compilation unit's id for the frame, and the
    /// code object's own name; null leaves a name out. The caller has set
    /// the gen2 default.
    fn newCodeObject(tc: *c.MVMThreadContext, code_name: ?[*:0]const u8, frame_name: ?[*:0]const u8, frame_cuuid: ?[*:0]const u8) *Object {
        const boot_types = &tc.instance.*.boot_types;
        const static_frame: *c.MVMStaticFrame = @ptrCast(@alignCast(c.MVM_repr_alloc_init(tc, boot_types.BOOTStaticFrame)));
        if (frame_name) |text| static_frame.body.name = vmString(tc, text);
        if (frame_cuuid) |text| static_frame.body.cuuid = vmString(tc, text);
        const code: *c.MVMCode = @ptrCast(@alignCast(c.MVM_repr_alloc_init(tc, boot_types.BOOTCode)));
        code.body.sf = static_frame;
        if (code_name) |text| code.body.name = vmString(tc, text);
        return @ptrCast(code);
    }

    fn bindAttribute(tc: *c.MVMThreadContext, object: *Object, key: *Object, name: [*:0]const u8, value: c.MVMRegister, register_kind: u16) void {
        const st: *c.MVMSTable = object.st;
        st.REPR.*.attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, name), c.MVM_NO_HINT, value, register_kind);
    }

    /// `%p` of `pointer`, as the C library prints it.
    fn pointerText(buffer: *[32]u8, pointer: *const anyopaque) []const u8 {
        const length = c.snprintf(buffer, buffer.len, "%p", pointer);
        return buffer[0..@intCast(length)];
    }

    /// `text` with each `<placeholder>` of `substitutions` replaced by its
    /// text. The caller frees the result.
    fn substituted(text: []const u8, substitutions: []const [2][]const u8) ![]u8 {
        var result = try std.testing.allocator.dupe(u8, text);
        for (substitutions) |substitution| {
            const replaced = try std.mem.replaceOwned(u8, std.testing.allocator, result, substitution[0], substitution[1]);
            std.testing.allocator.free(result);
            result = replaced;
        }
        return result;
    }

    /// In a child: `dumper` on each of `objects`, in turn.
    fn dumpInChild(dumper: DumpFunction, tc: *c.MVMThreadContext, objects: []const *Object) void {
        for (objects) |object| dumper(tc, object);
    }

    /// The attributes of the class `Shared` of the dumped object: one of
    /// every kind, the references first (each is bound to another shape of
    /// value, or left unbound).
    const shared_attributes = [_]Attribute{
        .{ .name = "$!unset" },
        .{ .name = "$!nested" },
        .{ .name = "$!type" },
        .{ .name = "$!again" },
        .{ .name = "$!uncomposed" },
        .{ .name = "$!list" },
        .{ .name = "$!code" },
        .{ .name = "$!anonymous" },
        .{ .name = "$!text", .kind = .str },
        .{ .name = "$!empty", .kind = .str },
        .{ .name = "$!long", .kind = .str },
        .{ .name = "$!count", .kind = .int64 },
        .{ .name = "$!narrow", .kind = .int8 },
        .{ .name = "$!short", .kind = .int16 },
        .{ .name = "$!word", .kind = .int32 },
        .{ .name = "$!unsigned", .kind = .uint64 },
        .{ .name = "$!byte", .kind = .uint8 },
        .{ .name = "$!ushort", .kind = .uint16 },
        .{ .name = "$!uword", .kind = .uint32 },
        .{ .name = "$!big", .kind = .bigint },
        .{ .name = "$!negative", .kind = .bigint },
        .{ .name = "$!small", .kind = .bigint },
        .{ .name = "$!ratio", .kind = .num64 },
        .{ .name = "$!single", .kind = .num32 },
        .{ .name = "$!handle", .kind = .native_call },
    };

    /// What the C prints for the object `makeDumped` makes, format string
    /// by format string (`dump_p6opaque`, P6opaque.c 2982-3133). `<list>`,
    /// `<code>` and `<anonymous>` stand for the `%p` of those three objects
    /// and `<256 x>` for 256 times the letter x.
    ///
    /// - `%s.new(`, the debug name of the object's type; `)\n` at the end.
    /// - "#`(from %s) " before the attributes of a class that has any: the
    ///   name map's order, so the class the mixin shares with the base
    ///   first; the class `Empty` has none and prints nothing.
    /// - `%s` for the attribute's name, then, for a reference: nothing for
    ///   NULL; `=` and the object, dumped in turn, for a P6opaque (a type
    ///   object as `(%s`, `)`; one without REPR data as `%s`; one the dump
    ///   has met before, and the object itself, as `<already seen>`);
    ///   `=%p %s (%s/cuuid %s)` for a code object, `<null>` for a name it
    ///   does not have; `=%s (%s) %p` for any other object, with its
    ///   REPR's name and its type's debug name.
    /// - For a flattened string `='%s'`, `<null>` for the null string, and
    ///   `='%s'(...%lu bytes)` with the first 256 bytes of a longer one;
    ///   for a P6int `=%` PRIi64, or PRIu64 for an unsigned type (those
    ///   here are below their sign bit, where the C printed the same
    ///   before d9ba7d382; the test after the next has the others); for a
    ///   big integer `=0x%s`, its hexadecimal digits behind the sign, or
    ///   `=%` PRIi32 ` (small)`; for any other flattened type `[%d]=%s`,
    ///   the attribute's offset in the body and the type's debug name.
    /// - `, ` after every attribute but the type's last.
    const expected_object_line =
        "Mixin.new(" ++
        "#`(from Shared) " ++
        "$!unset, " ++
        "$!nested=Inner.new(#`(from InnerKey) $!outer=<already seen>, $!depth=2, $!self=<already seen>), " ++
        "$!type=(Base), " ++
        "$!again=<already seen>, " ++
        "$!uncomposed=Stub, " ++
        "$!list=VMArray (BOOTArray) <list>, " ++
        "$!code=<code> routine (frame/cuuid 12), " ++
        "$!anonymous=<anonymous> <null> (<null>/cuuid <null>), " ++
        "$!text='text', " ++
        "$!empty='<null>', " ++
        "$!long='<256 x>'(...300 bytes), " ++
        "$!count=-1099511627779, " ++
        "$!narrow=-8, " ++
        "$!short=-30000, " ++
        "$!word=-1073741824, " ++
        "$!unsigned=1099511627783, " ++
        "$!byte=100, " ++
        "$!ushort=30000, " ++
        "$!uword=1073741824, " ++
        "$!big=0x10000000000, " ++
        "$!negative=0x-10000000000, " ++
        "$!small=-42 (small), " ++
        "$!ratio[152]=Num64, " ++
        "$!single[160]=Num32, " ++
        "$!handle[168]=Handle, " ++
        "#`(from Added) $!added=<already seen>)\n";

    /// What a test dumps.
    const Dumped = struct {
        /// The mixed-in object.
        object: *Object,
        mixin_type: *Object,
        base_type: *Object,
        /// A P6opaque type that is not composed.
        stub_type: *Object,
        list: *Object,
        code: *Object,
        anonymous_code: *Object,
    };

    /// An object of a type `Base` whose one class `Shared` has
    /// `shared_attributes`, each bound to the value `expected_object_line`
    /// shows, changed to a mixin type `Mixin` of the classes `Added` (one
    /// reference, bound to the object itself), `Empty` (no attribute) and
    /// `Shared`: the body is replaced. `$!nested` holds an object of a type
    /// `Inner` that refers to the outer object and to itself. On the side
    /// under test; the caller has set the gen2 default, so nothing moves.
    fn makeDumped(tc: *c.MVMThreadContext) Dumped {
        const boot_types = &tc.instance.*.boot_types;
        const types = Types.make(tc);
        c.MVM_6model_set_debug_name(tc, types.num64, vmString(tc, "Num64"));
        c.MVM_6model_set_debug_name(tc, types.num32, vmString(tc, "Num32"));
        c.MVM_6model_set_debug_name(tc, types.native_call, vmString(tc, "Handle"));

        const shared_key = newOpaqueType(tc, "Shared");
        const empty_key = newOpaqueType(tc, "Empty");
        const added_key = newOpaqueType(tc, "Added");
        const inner_key = newOpaqueType(tc, "InnerKey");
        const stub_type = newOpaqueType(tc, "Stub");
        const base_type = newOpaqueType(tc, "Base");
        c.MVM_repr_compose(tc, base_type, composeProtocol(tc, &types, &.{.{ .key = shared_key, .attributes = &shared_attributes }}));
        const mixin_type = newMixinType(tc, "Mixin");
        c.MVM_repr_compose(tc, mixin_type, composeProtocol(tc, &types, &.{
            .{ .key = added_key, .attributes = &.{.{ .name = "$!added" }} },
            .{ .key = empty_key, .attributes = &.{} },
            .{ .key = shared_key, .attributes = &shared_attributes },
        }));
        const inner_type = newOpaqueType(tc, "Inner");
        c.MVM_repr_compose(tc, inner_type, composeProtocol(tc, &types, &.{.{ .key = inner_key, .attributes = &.{
            .{ .name = "$!outer" },
            .{ .name = "$!depth", .kind = .int64 },
            .{ .name = "$!self" },
        } }}));

        const object: *Object = c.MVM_repr_alloc_init(tc, base_type);
        const inner: *Object = c.MVM_repr_alloc_init(tc, inner_type);
        bindAttribute(tc, inner, inner_key, "$!outer", .{ .o = object }, c.MVM_reg_obj);
        bindAttribute(tc, inner, inner_key, "$!depth", .{ .i64 = 2 }, c.MVM_reg_int64);
        bindAttribute(tc, inner, inner_key, "$!self", .{ .o = inner }, c.MVM_reg_obj);

        const list: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        const code = newCodeObject(tc, "routine", "frame", "12");
        const anonymous_code = newCodeObject(tc, null, null, null);
        var long_text: [301]u8 = @splat('x');
        long_text[300] = 0;

        bindAttribute(tc, object, shared_key, "$!nested", .{ .o = inner }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!type", .{ .o = base_type }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!again", .{ .o = base_type }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!uncomposed", .{ .o = stub_type }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!list", .{ .o = list }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!code", .{ .o = code }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!anonymous", .{ .o = anonymous_code }, c.MVM_reg_obj);
        bindAttribute(tc, object, shared_key, "$!text", .{ .s = vmString(tc, "text") }, c.MVM_reg_str);
        bindAttribute(tc, object, shared_key, "$!long", .{ .s = vmString(tc, long_text[0..300 :0]) }, c.MVM_reg_str);
        bindAttribute(tc, object, shared_key, "$!count", .{ .i64 = -(@as(i64, 1) << 40) - 3 }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!narrow", .{ .i64 = -8 }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!short", .{ .i64 = -30000 }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!word", .{ .i64 = -(@as(i64, 1) << 30) }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!unsigned", .{ .u64 = (@as(u64, 1) << 40) + 7 }, c.MVM_reg_uint64);
        bindAttribute(tc, object, shared_key, "$!byte", .{ .u64 = 100 }, c.MVM_reg_uint64);
        bindAttribute(tc, object, shared_key, "$!ushort", .{ .u64 = 30000 }, c.MVM_reg_uint64);
        bindAttribute(tc, object, shared_key, "$!uword", .{ .u64 = @as(u64, 1) << 30 }, c.MVM_reg_uint64);
        bindAttribute(tc, object, shared_key, "$!big", .{ .i64 = @as(i64, 1) << 40 }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!negative", .{ .i64 = -(@as(i64, 1) << 40) }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!small", .{ .i64 = -42 }, c.MVM_reg_int64);
        bindAttribute(tc, object, shared_key, "$!ratio", .{ .n64 = 1.5 }, c.MVM_reg_num64);
        bindAttribute(tc, object, shared_key, "$!single", .{ .n64 = 2.25 }, c.MVM_reg_num64);

        const base_st: *c.MVMSTable = base_type.st;
        base_st.REPR.*.change_type.?(tc, object, mixin_type);
        bindAttribute(tc, object, added_key, "$!added", .{ .o = object }, c.MVM_reg_obj);
        return .{ .object = object, .mixin_type = mixin_type, .base_type = base_type, .stub_type = stub_type, .list = list, .code = code, .anonymous_code = anonymous_code };
    }

    test "the dump prints a mixed-in object with an attribute of every kind, a nested object and a cycle as the C does" {
        for (both_sides) |side| {
            side_under_test = side;
            for (dumpers) |dumper| {
                errdefer std.debug.print("side: {s}, dumped by {s}\n", .{ side.name, dumper.name });
                const instance = c.MVM_vm_create_instance();
                defer c.MVM_vm_destroy_instance(instance);
                const tc: *c.MVMThreadContext = instance.*.main_thread;
                c.MVM_gc_allocate_gen2_default_set(tc);
                defer c.MVM_gc_allocate_gen2_default_clear(tc);

                const dumped = makeDumped(tc);
                // The body was replaced: the attributes are read from it.
                const body: *const c.MVMP6opaqueBody = @ptrCast(@alignCast(bodyOf(dumped.object)));
                try expect(body.replaced != null);

                const first_256_bytes: [256]u8 = @splat('x');
                var list_buffer: [32]u8 = undefined;
                var code_buffer: [32]u8 = undefined;
                var anonymous_buffer: [32]u8 = undefined;
                const expected_line = try substituted(expected_object_line, &.{
                    .{ "<list>", pointerText(&list_buffer, dumped.list) },
                    .{ "<code>", pointerText(&code_buffer, dumped.code) },
                    .{ "<anonymous>", pointerText(&anonymous_buffer, dumped.anonymous_code) },
                    .{ "<256 x>", &first_256_bytes },
                });
                defer std.testing.allocator.free(expected_line);

                // The object twice: the second dump starts with nothing
                // seen. Then the three shapes of a type object: composed (in
                // parentheses), not composed (its name), and one the object
                // has in an attribute, which a dump of its own prints whole.
                const result = try childRun(dumpInChild, .{ dumper.function, tc, @as([]const *Object, &.{ dumped.object, dumped.object, dumped.mixin_type, dumped.stub_type, dumped.base_type }) });
                const expected_output = try std.mem.concat(std.testing.allocator, u8, &.{ expected_line, expected_line, "(Mixin)\n", "Stub\n", "(Base)\n", "returned\n" });
                defer std.testing.allocator.free(expected_output);
                try std.testing.expectEqualStrings(expected_output, result.text());
                try expectEqual(@as(?u8, 0), result.exit_code);
            }
        }
    }

    test "the dump prints a code type object and a code object without a frame as any other object" {
        for (both_sides) |side| {
            side_under_test = side;
            for (dumpers) |dumper| {
                errdefer std.debug.print("side: {s}, dumped by {s}\n", .{ side.name, dumper.name });
                // Before 1adadb866 the C read a code object's static frame
                // and names from whatever has the code REPR: from the
                // memory after a type object, which has no body, and
                // through the NULL frame of a code object that was only
                // allocated (OB229; traces llm/bench/po-dump.md has what it
                // printed and where it stopped). The Zig dump, and the C
                // since, print both as an object of any other REPR:
                // `=%s (%s) %p`.
                const instance = c.MVM_vm_create_instance();
                defer c.MVM_vm_destroy_instance(instance);
                const tc: *c.MVMThreadContext = instance.*.main_thread;
                c.MVM_gc_allocate_gen2_default_set(tc);
                defer c.MVM_gc_allocate_gen2_default_clear(tc);

                const boot_types = &tc.instance.*.boot_types;
                const types = Types.make(tc);
                const holder_key = newOpaqueType(tc, "HolderKey");
                const holder_type = newOpaqueType(tc, "Holder");
                c.MVM_repr_compose(tc, holder_type, composeProtocol(tc, &types, &.{.{ .key = holder_key, .attributes = &.{
                    .{ .name = "$!code_type" },
                    .{ .name = "$!frameless" },
                } }}));
                const holder: *Object = c.MVM_repr_alloc_init(tc, holder_type);
                const code_type: *Object = boot_types.BOOTCode;
                const frameless_code: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTCode);
                bindAttribute(tc, holder, holder_key, "$!code_type", .{ .o = code_type }, c.MVM_reg_obj);
                bindAttribute(tc, holder, holder_key, "$!frameless", .{ .o = frameless_code }, c.MVM_reg_obj);

                var code_type_buffer: [32]u8 = undefined;
                var frameless_buffer: [32]u8 = undefined;
                const expected_output = try substituted("Holder.new(#`(from HolderKey) $!code_type=MVMCode (BOOTCode) <code type>, $!frameless=MVMCode (BOOTCode) <frameless>)\nreturned\n", &.{
                    .{ "<code type>", pointerText(&code_type_buffer, code_type) },
                    .{ "<frameless>", pointerText(&frameless_buffer, frameless_code) },
                });
                defer std.testing.allocator.free(expected_output);
                const result = try childRun(dumpInChild, .{ dumper.function, tc, @as([]const *Object, &.{holder}) });
                try std.testing.expectEqualStrings(expected_output, result.text());
                try expectEqual(@as(?u8, 0), result.exit_code);
            }
        }
    }

    test "the dump prints an unsigned native attribute as unsigned" {
        for (both_sides) |side| {
            side_under_test = side;
            for (dumpers) |dumper| {
                errdefer std.debug.print("side: {s}, dumped by {s}\n", .{ side.name, dumper.name });
                // Before d9ba7d382 the C read every P6int attribute with
                // `get_int`, which takes the attribute's bits as signed
                // whatever the type, and printed with PRIi64: these four as
                // -56, -5536, -2147483648 and -9223372036854775803 (OB230;
                // traces llm/bench/po-dump.md). The Zig dump, and the C
                // since, read an unsigned type with `get_uint` and print
                // with PRIu64.
                const instance = c.MVM_vm_create_instance();
                defer c.MVM_vm_destroy_instance(instance);
                const tc: *c.MVMThreadContext = instance.*.main_thread;
                c.MVM_gc_allocate_gen2_default_set(tc);
                defer c.MVM_gc_allocate_gen2_default_clear(tc);

                const types = Types.make(tc);
                const counters_key = newOpaqueType(tc, "CountersKey");
                const counters_type = newOpaqueType(tc, "Counters");
                c.MVM_repr_compose(tc, counters_type, composeProtocol(tc, &types, &.{.{ .key = counters_key, .attributes = &.{
                    .{ .name = "$!byte", .kind = .uint8 },
                    .{ .name = "$!ushort", .kind = .uint16 },
                    .{ .name = "$!uword", .kind = .uint32 },
                    .{ .name = "$!unsigned", .kind = .uint64 },
                    .{ .name = "$!signed", .kind = .int8 },
                } }}));
                const counters: *Object = c.MVM_repr_alloc_init(tc, counters_type);
                bindAttribute(tc, counters, counters_key, "$!byte", .{ .u64 = 200 }, c.MVM_reg_uint64);
                bindAttribute(tc, counters, counters_key, "$!ushort", .{ .u64 = 60000 }, c.MVM_reg_uint64);
                bindAttribute(tc, counters, counters_key, "$!uword", .{ .u64 = @as(u64, 1) << 31 }, c.MVM_reg_uint64);
                bindAttribute(tc, counters, counters_key, "$!unsigned", .{ .u64 = (@as(u64, 1) << 63) + 5 }, c.MVM_reg_uint64);
                bindAttribute(tc, counters, counters_key, "$!signed", .{ .i64 = -56 }, c.MVM_reg_int64);

                const result = try childRun(dumpInChild, .{ dumper.function, tc, @as([]const *Object, &.{counters}) });
                try std.testing.expectEqualStrings(
                    "Counters.new(#`(from CountersKey) $!byte=200, $!ushort=60000, $!uword=2147483648, $!unsigned=9223372036854775813, $!signed=-56)\nreturned\n",
                    result.text(),
                );
                try expectEqual(@as(?u8, 0), result.exit_code);
            }
        }
    }

    /// As many attributes of one byte as a type can have.
    const widest_attributes: [layout.max_attributes]Attribute = @splat(.{ .name = "$!a", .kind = .int8 });

    test "the dump separates the attributes of a type that has as many as a type can have" {
        for (both_sides) |side| {
            side_under_test = side;
            for (dumpers) |dumper| {
                errdefer std.debug.print("side: {s}, dumped by {s}\n", .{ side.name, dumper.name });
                // Before a04c326bb the C counted the attributes it had
                // printed in 16 signed bits and compared with the type's
                // count narrowed to the same: for 32,768 attributes that
                // count is -32,768, and no attribute was followed by ", "
                // (OB231; traces llm/bench/po-dump.md). The Zig dump, and
                // the C since, count in 32 bits.
                const instance = c.MVM_vm_create_instance();
                defer c.MVM_vm_destroy_instance(instance);
                const tc: *c.MVMThreadContext = instance.*.main_thread;
                c.MVM_gc_allocate_gen2_default_set(tc);
                defer c.MVM_gc_allocate_gen2_default_clear(tc);

                const types = Types.make(tc);
                const wide_key = newOpaqueType(tc, "WideKey");
                const wide_type = newOpaqueType(tc, "Wide");
                c.MVM_repr_compose(tc, wide_type, composeProtocol(tc, &types, &.{.{ .key = wide_key, .attributes = &widest_attributes }}));
                try expectEqual(@as(u16, layout.max_attributes), reprDataOf(wide_type.st).?.num_attributes);
                const wide: *Object = c.MVM_repr_alloc_init(tc, wide_type);

                // The parent keeps the first 4096 bytes of what the child
                // prints and closes the pipe: the rest of the child's
                // writes fail, or end it.
                const result = try childRun(dumpInChild, .{ dumper.function, tc, @as([]const *Object, &.{wide}) });
                try std.testing.expectStringStartsWith(result.text(), "Wide.new(#`(from WideKey) $!a=0, $!a=0, $!a=0, ");
                try expectEqual(@as(usize, result.output.len), result.length);
            }
        }
    }
} else struct {};

// Generates nothing: the reference that has the test runner collect the
// tests of `dump_tests` (there are none without `-Ddebug-helpers`).
comptime {
    _ = dump_tests;
}

// ---- the table ---------------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table with the intended differences" {
    // test/p6opaque_vtable_c.tsv is the dump of P6opaque.c's table;
    // test/p6opaque_vtable_intended.tsv lists the slots the Zig table is
    // meant to differ in, each with its class in the Zig table. It held
    // the specialiser hook until that was ported and is empty now: the C
    // dump is the Zig dump, exactly. (The C dump with the list's lines
    // replaced is what is compared, should the list get a line again.)
    var intended: std.StringHashMapUnmanaged([]const u8) = .empty;
    defer intended.deinit(std.testing.allocator);
    var intended_lines = std.mem.tokenizeScalar(u8, @embedFile("p6opaque_vtable_intended.tsv"), '\n');
    while (intended_lines.next()) |line| {
        const tab = std.mem.findScalar(u8, line, '\t') orelse return error.IntendedLineWithoutTab;
        try intended.put(std.testing.allocator, line[0..tab], line[tab + 1 ..]);
    }
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    var applied: usize = 0;
    var c_lines = std.mem.tokenizeScalar(u8, @embedFile("p6opaque_vtable_c.tsv"), '\n');
    while (c_lines.next()) |line| {
        const tab = std.mem.findScalar(u8, line, '\t') orelse return error.RecordedLineWithoutTab;
        if (intended.get(line[0..tab])) |intended_class| {
            // A line that changes nothing is no intended difference.
            try expect(!std.mem.eql(u8, intended_class, line[tab + 1 ..]));
            try expected.writer.print("{s}\t{s}\n", .{ line[0..tab], intended_class });
            applied += 1;
        } else try expected.writer.print("{s}\n", .{line});
    }
    // Every intended line named a slot of the table.
    try expectEqual(@as(usize, intended.count()), applied);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(test_table, &out.writer);
    try std.testing.expectEqualStrings(expected.written(), out.written());

    // The linked table dumps the same, whichever it is.
    {
        const instance = c.MVM_vm_create_instance();
        defer c.MVM_vm_destroy_instance(instance);
        const tc: *c.MVMThreadContext = instance.*.main_thread;
        var linked: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer linked.deinit();
        try repr.dumpOps(opaqueOpsOf(tc, &library_side), &linked.writer);
        try std.testing.expectEqualStrings(expected.written(), linked.written());

        // The linked table is the C's or the Zig one, and which of the two
        // is what the build selected: a control build that linked the Zig
        // table would make every twin test a comparison of the Zig
        // functions with themselves. No behaviour tells the two apart: the
        // dump did while the Zig table had no hook, then the one thing the
        // two hooks did differently did (the C's rewrote the decont of a
        // container, OB225), and with OB225 fixed in the C's hook the two
        // do the same. What tells them is the marker the library exports
        // (`MVM_zig_repr_ops` of src/zig/root.zig: the addresses of its Zig
        // REPR tables, null for a REPR it has in C): the linked table is
        // the marker's entry exactly when the build selected P6opaque.
        try support.expectLinkedTableAsSelected("P6opaque", opaqueOpsOf(tc, &library_side));
    }
}

test "the four positional slots of a REPR without dimensions hold the VM's functions, and the fifth associative slot none" {
    // P6opaque.c names `MVM_REPR_DEFAULT_*_NO_MULTIDIM` for these four
    // slots, not the defaults `repr.Ops` would fill in, and NULL for
    // `ass_funcs.get_value_storage_spec`: a dump says `own` for the four
    // whatever function they hold, so they are compared here, with the
    // linked table's too.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    for ([_]*const c.MVMREPROps{ test_table, opaqueOpsOf(tc, &library_side) }) |ops| {
        try expectEqual(@intFromPtr(&c.MVM_REPR_DEFAULT_AT_POS_MULTIDIM_NO_MULTIDIM), @intFromPtr(ops.pos_funcs.at_pos_multidim.?));
        try expectEqual(@intFromPtr(&c.MVM_REPR_DEFAULT_BIND_POS_MULTIDIM_NO_MULTIDIM), @intFromPtr(ops.pos_funcs.bind_pos_multidim.?));
        try expectEqual(@intFromPtr(&c.MVM_REPR_DEFAULT_DIMENSIONS_NO_MULTIDIM), @intFromPtr(ops.pos_funcs.dimensions.?));
        try expectEqual(@intFromPtr(&c.MVM_REPR_DEFAULT_SET_DIMENSIONS_NO_MULTIDIM), @intFromPtr(ops.pos_funcs.set_dimensions.?));
        try expect(ops.ass_funcs.get_value_storage_spec == null);
        try expect(ops.gc_cleanup == null);
        try expect(ops.unmanaged_size == null);
        try expect(ops.describe_refs == null);
    }
}

// ---- layouts -----------------------------------------------------------------------

// The C compiler's sizes and offsets of P6opaque.h's three structs
// (src/zig/test/layout_probe.c), which translate-c's must equal: the port
// reads and writes the structs through translate-c's types.
extern fn moar_probe_sizeof_p6opaque_body() usize;
extern fn moar_probe_sizeof_p6opaque() usize;
extern fn moar_probe_sizeof_p6opaque_name_map() usize;
extern fn moar_probe_sizeof_p6opaque_repr_data() usize;
extern fn moar_probe_offsetof_p6opaque_body_replaced() usize;
extern fn moar_probe_offsetof_p6opaque_replaced_in_body() usize;
extern fn moar_probe_offsetof_p6opaque_common() usize;
extern fn moar_probe_offsetof_p6opaque_body() usize;
extern fn moar_probe_offsetof_p6opaque_name_map_class_key() usize;
extern fn moar_probe_offsetof_p6opaque_name_map_names() usize;
extern fn moar_probe_offsetof_p6opaque_name_map_slots() usize;
extern fn moar_probe_offsetof_p6opaque_name_map_num_attrs() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_num_attributes() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_pos_del_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_ass_del_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_mi() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_unbox_int_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_unbox_uint_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_unbox_num_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_unbox_str_slot() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_gc_obj_mark_offsets_count() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_gc_obj_mark_offsets() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_attribute_offsets() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_flattened_stables() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_auto_viv_values() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_unbox_slots() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_name_to_index_mapping() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_initialize_slots() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_gc_mark_slots() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_gc_cleanup_slots() usize;
extern fn moar_probe_offsetof_p6opaque_repr_data_storage_spec() usize;

test "translate-c's layouts of P6opaque.h's structs are the C compiler's" {
    try expectEqual(moar_probe_sizeof_p6opaque_body(), @as(usize, @sizeOf(c.MVMP6opaqueBody)));
    try expectEqual(moar_probe_sizeof_p6opaque(), @as(usize, @sizeOf(c.MVMP6opaque)));
    try expectEqual(moar_probe_sizeof_p6opaque_name_map(), @as(usize, @sizeOf(c.MVMP6opaqueNameMap)));
    try expectEqual(moar_probe_sizeof_p6opaque_repr_data(), @as(usize, @sizeOf(c.MVMP6opaqueREPRData)));
    // The pointer to a replaced body, within the object (what the
    // specialiser's instructions and the JIT go by) and within the body
    // (what the REPR functions, handed the body, go by).
    try expectEqual(moar_probe_offsetof_p6opaque_body_replaced(), @as(usize, @offsetOf(c.MVMP6opaque, "body") + @offsetOf(c.MVMP6opaqueBody, "replaced")));
    try expectEqual(moar_probe_offsetof_p6opaque_replaced_in_body(), @as(usize, @offsetOf(c.MVMP6opaqueBody, "replaced")));
    try expectEqual(moar_probe_offsetof_p6opaque_common(), @as(usize, @offsetOf(c.MVMP6opaque, "common")));
    try expectEqual(moar_probe_offsetof_p6opaque_body(), @as(usize, @offsetOf(c.MVMP6opaque, "body")));
    // What the port's layout step starts from.
    try expectEqual(moar_probe_sizeof_p6opaque(), layout.instance_size);
    try expectEqual(moar_probe_sizeof_p6opaque_body(), layout.body_size);
    inline for (.{ "class_key", "names", "slots", "num_attrs" }) |field_name| {
        const probe = @field(@This(), "moar_probe_offsetof_p6opaque_name_map_" ++ field_name);
        try expectEqual(probe(), @as(usize, @offsetOf(c.MVMP6opaqueNameMap, field_name)));
    }
    // Every field of the REPR data: a field added to the header without a
    // probe fails here.
    inline for (@typeInfo(c.MVMP6opaqueREPRData).@"struct".field_names) |field_name| {
        const probe = @field(@This(), "moar_probe_offsetof_p6opaque_repr_data_" ++ field_name);
        try expectEqual(probe(), @as(usize, @offsetOf(c.MVMP6opaqueREPRData, field_name)));
    }
    try expectEqual(@as(usize, 19), @typeInfo(c.MVMP6opaqueREPRData).@"struct".field_names.len);
}
