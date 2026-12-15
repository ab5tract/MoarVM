//! What the tests of the three native box REPRs share (p6int_test.zig,
//! p6num_test.zig, p6str_test.zig): the allocator source of the tests, the
//! marker-filled buffers that stand for another object's body, and a
//! comparison of storage specs. The reader and the writer set up as
//! serialization.c sets them up for one object are in
//! serialization_support.zig, which the array's tests use too; they are
//! passed on here under the same names.
//!
//! And what the tests of a specialiser hook share, P6opaque's
//! (p6opaque_test.zig) among them: one instruction in a graph made by hand
//! (`MadeUpInstruction`), and the rows that hold a native box REPR's hook
//! to lowering an unbox and leaving the decont of a container type
//! (`expectUnboxLoweredAndContainerDecontLeft`).
//!
//! And what tells the linked library's table of a REPR from the Zig one of
//! the test binary: the build's selection (`libraryHasZig`) and the marker
//! the library exports (`expectLinkedTableAsSelected`).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const repr = @import("../repr.zig");
const serialization_support = @import("serialization_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

pub const OneBuffer = serialization_support.OneBuffer;
pub const GrowBuffer = serialization_support.GrowBuffer;

/// Where a function under test takes a thread context it does not use.
pub const no_tc: [*c]c.MVMThreadContext = undefined;

/// The allocator source of the tests: REPR data made through it and not
/// freed fails the test that made it.
pub const TestSource = struct {
    pub fn get() std.mem.Allocator {
        return std.testing.allocator;
    }
};

/// Two storage specs hold the same six values (the struct has a padding
/// byte, so they are not compared as bytes).
pub fn expectSameSpec(want: *const c.MVMStorageSpec, got: *const c.MVMStorageSpec) !void {
    try expectEqual(want.inlineable, got.inlineable);
    try expectEqual(want.bits, got.bits);
    try expectEqual(want.@"align", got.@"align");
    try expectEqual(want.boxed_primitive, got.boxed_primitive);
    try expectEqual(want.can_box, got.can_box);
    try expectEqual(want.is_unsigned, got.is_unsigned);
}

/// The byte the buffers around a window are filled with.
pub const marker: u8 = 0xa5;
/// Where the 8-byte window starts in a 24-byte buffer: the middle, and
/// three offsets no value wider than a byte is aligned at.
pub const window_offsets = [_]usize{ 8, 7, 9, 3 };

// ---- a specialiser hook on an instruction made by hand ------------------------

/// How many registers a made-up instruction has: the most operands of the
/// instructions the tests make up (`box_u target, value, type`).
pub const made_up_register_count = 3;

/// One instruction in a graph of the specialiser that holds nothing else:
/// what a REPR's hook is handed, made by hand. Register `n` is the
/// instruction's operand `n`, in its one version, with facts of its own and
/// one guard of its own (so that "the facts are relied on" shows as "the
/// guard is used"). The graph allocates as a real one does. It is set up in
/// place: its parts point at each other.
pub const MadeUpInstruction = struct {
    graph: c.MVMSpeshGraph,
    basic_block: c.MVMSpeshBB,
    ins: c.MVMSpeshIns,
    operands: [made_up_register_count]c.MVMSpeshOperand,
    facts: [made_up_register_count]c.MVMSpeshFacts,
    facts_of_register: [made_up_register_count][*c]c.MVMSpeshFacts,
    log_guards: [made_up_register_count]c.MVMSpeshLogGuard,
    guard_of_register: [made_up_register_count]c.MVMuint32,

    /// The instruction `opcode` over registers 0 to 2, of which it reads
    /// `read_registers`.
    pub fn setUp(made_up: *MadeUpInstruction, tc: *c.MVMThreadContext, opcode: u16, read_registers: []const usize) void {
        made_up.* = std.mem.zeroes(MadeUpInstruction);
        for (0..made_up_register_count) |register| {
            made_up.operands[register].reg = .{ .i = 0, .orig = @intCast(register) };
            made_up.facts_of_register[register] = &made_up.facts[register];
            made_up.guard_of_register[register] = @intCast(register);
            made_up.facts[register].log_guards = &made_up.guard_of_register[register];
            made_up.facts[register].num_log_guards = 1;
        }
        made_up.graph.facts = &made_up.facts_of_register;
        made_up.graph.log_guards = &made_up.log_guards;
        made_up.graph.num_log_guards = made_up_register_count;
        made_up.ins.info = c.MVM_op_get_op(opcode);
        made_up.ins.operands = &made_up.operands;
        made_up.basic_block.first_ins = &made_up.ins;
        made_up.basic_block.last_ins = &made_up.ins;
        for (read_registers) |register| c.MVM_spesh_usages_add_by_reg(tc, &made_up.graph, made_up.operands[register], &made_up.ins);
    }

    pub fn tearDown(made_up: *MadeUpInstruction, tc: *c.MVMThreadContext) void {
        c.MVM_free(@ptrCast(made_up.graph.spesh_slots));
        c.MVM_region_destroy(tc, &made_up.graph.region_alloc);
    }

    /// Whether the instruction is still in the list of register
    /// `register`'s readers.
    pub fn reads(made_up: *const MadeUpInstruction, register: usize) bool {
        var user = made_up.facts[register].usage.users;
        while (user != null) : (user = user.*.next) {
            if (user.*.user == &made_up.ins) return true;
        }
        return false;
    }
};

/// A REPR's `spesh` function, as its table's slot holds it.
pub const SpeshHook = *const fn ([*c]c.MVMThreadContext, [*c]c.MVMSTable, [*c]c.MVMSpeshGraph, [*c]c.MVMSpeshBB, [*c]c.MVMSpeshIns) callconv(.c) void;

/// The two instructions that read a native value of one kind out of a box,
/// and what the hook of a native box REPR makes of them for one type:
/// `direct_read_op`, the `sp_get_*` of the type's width, or null for a type
/// the hook lowers nothing of (a P6int of 4 bits, a P6num of 32).
pub const UnboxPair = struct { decont_op: u16, unbox_op: u16, direct_read_op: ?u16 };

/// Whether the build's selection of Zig REPRs names `repr_name`
/// (`zig_options.zig_reprs`, the names that `-Dzig-reprs` selected, as
/// src/zig/root.zig reads them): whether the linked library's table of
/// that REPR is the Zig one. Evaluated at compile time.
pub fn libraryHasZig(comptime repr_name: []const u8) bool {
    comptime {
        for (@import("zig_options").zig_reprs) |selected_name| {
            if (std.mem.eql(u8, selected_name, repr_name)) return true;
        }
        return false;
    }
}

/// The marker of the linked library (src/zig/root.zig): the address of its
/// Zig table of each REPR that `-Dzig-reprs` selected, and null for a REPR
/// that it has in C.
extern const MVM_zig_repr_ops: repr.ZigReprOps;

/// Holds the linked library's table of the REPR `repr_name` to the build's
/// selection. `linked_table` is the table the library hands out for the
/// REPR (its `initialize`, or `MVM_repr_get_by_id`). When `-Dzig-reprs`
/// selected the REPR, it must be the marker's entry, the library's Zig
/// table. When it did not, the marker's entry must be null, so the linked
/// table is not a Zig one.
///
/// Without this a control build that linked a Zig table would make every
/// twin test a comparison of the Zig functions with themselves, and
/// nothing a table does or dumps shows it: the two tables dump alike, do
/// the same, and the library is stripped. The marker is structural: it
/// rests on no difference of behaviour between the C and the Zig.
pub fn expectLinkedTableAsSelected(comptime repr_name: []const u8, linked_table: *const c.MVMREPROps) !void {
    const library_zig_table: ?*const c.MVMREPROps = @field(MVM_zig_repr_ops, repr_name);
    if (comptime libraryHasZig(repr_name)) {
        expect(library_zig_table == linked_table) catch |err| {
            std.debug.print("{s}: the build selected the Zig REPR, and the linked table is not the library's Zig table (the marker's entry is {s})\n", .{ repr_name, if (library_zig_table == null) "null" else "another table" });
            return err;
        };
    } else {
        expect(library_zig_table == null) catch |err| {
            std.debug.print("{s}: the build did not select the Zig REPR, and the library's marker has a Zig table of it (it is {s})\n", .{ repr_name, if (library_zig_table == linked_table) "the linked table" else "not the linked table" });
            return err;
        };
        try expect(library_zig_table != linked_table);
    }
}

/// Holds `hook`, asked about `box_type`, to four rows: the two instructions
/// of `pair`, each on a type without a container spec and on the same type
/// with one. The operand is known to be a concrete object of the type.
///
/// - `unbox_*` becomes `pair.direct_read_op target, object, value_offset`
///   whether the type is a container or not: it reads the box's own value
///   whatever the type is.
/// - `decont_*` becomes the same on a type without a container spec, where
///   it is the unbox.
/// - `decont_*` on a type with a container spec is the spec's `fetch_*`
///   (`MVM_6model_container_decont_*`, containers.c): what the container
///   holds, not the box's own value. The hook leaves the instruction, its
///   operands and the facts as they were, writes no comment and keeps no
///   guard. (The C hooks are held to the same: they lowered it until
///   OB225 of traces llm/bench/cfix-open-bugs.md was fixed in them.)
///
/// With `pair.direct_read_op` null all four rows are left as they were.
/// The type has the made-up spec only while the hook runs; the hook asks
/// only whether there is one. The caller has opened a specialiser log (a
/// comment is written only then).
pub fn expectUnboxLoweredAndContainerDecontLeft(
    tc: *c.MVMThreadContext,
    hook: SpeshHook,
    box_type: *c.MVMObject,
    pair: UnboxPair,
    value_offset: c.MVMint16,
) !void {
    var made_up_spec = std.mem.zeroes(c.MVMContainerSpec);
    for ([_]bool{ false, true }) |is_container| {
        for ([_]u16{ pair.decont_op, pair.unbox_op }) |opcode| {
            var made_up: MadeUpInstruction = undefined;
            made_up.setUp(tc, opcode, &.{1});
            defer made_up.tearDown(tc);
            made_up.facts[1].flags = c.MVM_SPESH_FACT_KNOWN_TYPE | c.MVM_SPESH_FACT_CONCRETE;
            made_up.facts[1].type = box_type;

            box_type.*.st.*.container_spec = if (is_container) &made_up_spec else null;
            hook(tc, box_type.*.st, &made_up.graph, &made_up.basic_block, &made_up.ins);
            box_type.*.st.*.container_spec = null;

            errdefer std.debug.print("the row that failed: {s} of a type {s} a container spec, which the hook left as {s}\n", .{
                std.mem.span(@as([*:0]const u8, moar.opNameOf(c.MVM_op_get_op(opcode)))),
                if (is_container) "with" else "without",
                std.mem.span(@as([*:0]const u8, moar.opNameOf(made_up.ins.info))),
            });
            try std.testing.expect(made_up.reads(1));
            const is_a_fetch = is_container and opcode == pair.decont_op;
            if (is_a_fetch or pair.direct_read_op == null) {
                try expectEqual(opcode, moar.opcodeOf(made_up.ins.info));
                try expectEqual(@intFromPtr(&made_up.operands), @intFromPtr(made_up.ins.operands));
                try std.testing.expect(made_up.ins.annotations == null);
                try expectEqual(@as(c.MVMuint32, 0), made_up.log_guards[1].used);
                try expectEqual(@as(c.MVMint32, 0), made_up.facts[0].flags);
            } else {
                try expectEqual(pair.direct_read_op.?, moar.opcodeOf(made_up.ins.info));
                try expectEqual(@as(u16, 0), made_up.ins.operands[0].reg.orig);
                try expectEqual(@as(u16, 1), made_up.ins.operands[1].reg.orig);
                try expectEqual(value_offset, made_up.ins.operands[2].lit_i16);
                try std.testing.expect(made_up.ins.annotations != null);
                try std.testing.expect(made_up.log_guards[1].used != 0);
            }
        }
    }
}
