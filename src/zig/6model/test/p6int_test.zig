//! Tests of the P6int REPR (`reprs/p6/int.zig` over `reprs/p6/shared.zig`)
//! on a booted VM.
//!
//! The types are made and composed by the linked library (`type_object_for`,
//! `MVM_repr_compose`), whose P6int is the C file or, when `-Dzig-reprs`
//! selects it, the Zig one. The Zig functions are called directly on those
//! types, on boxes of them and on windows inside byte buffers (a native
//! value inside another object's body), and each result is held to two
//! things: a model written out here (what the C does: `storedBytes` and the
//! two extensions), and the linked library's function on a twin. In a build
//! whose P6int is C the second is the C against the Zig, case by case.
//!
//! `TestRepr` is `int.Repr` over `std.testing.allocator`: the declaration
//! reprs/P6int.zig ships (there over the VM's allocator) and the table
//! `repr.Ops` builds from it. So the paths that allocate and free REPR data
//! are checked for leaks, the table is compared with the C table's recorded
//! dump in every build, and a slot filled with the wrong function fails
//! here (the tests call the slots through `test_table`).
//!
//! In-process only paths that do not throw are tested (a throw longjmps out
//! of the test); a path that throws runs in a forked child (`childRun`),
//! which prints what the throw left and whose output the test reads. Of
//! the specializer hook one thing is tested here, on an instruction made
//! by hand: that it lowers an unbox and leaves the decont of a container
//! type. The rest of it the differential programs of tools/bench/repr hold
//! with their spesh census, instruction for instruction, and
//! traces/llm/bench/ob-repro/PB-D-fast-emission.nqp the mark it leaves on
//! a type whose fast box it emits.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const shared = @import("../reprs/p6/shared.zig");
const int = @import("../reprs/p6/int.zig");
const support = @import("p6_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

const Object = c.MVMObject;
const ReprData = c.MVMP6intREPRData;

const no_tc = support.no_tc;
const TestSource = support.TestSource;
const expectSameSpec = support.expectSameSpec;
const marker = support.marker;
const window_offsets = support.window_offsets;
const OneBuffer = support.OneBuffer;
const GrowBuffer = support.GrowBuffer;

/// The functions under test, under the names of the table's slots.
const set_int = int.setter(.signed);
const get_int = int.getter(.signed);
const set_uint = int.setter(.unsigned);
const get_uint = int.getter(.unsigned);

/// The REPR as reprs/P6int.zig ships it, with the testing allocator in
/// place of the VM's: one declaration (`int.Repr`), two allocators.
const TestRepr = int.Repr(TestSource);
const TestHooks = TestRepr.Hooks;
const TestData = shared.ReprDataStore(TestSource, ReprData);
const test_table: *const c.MVMREPROps = &TestRepr.table;

// ---- helpers ---------------------------------------------------------------

/// A new P6int type from the linked library, as `nqp::newtype(nqp::null(),
/// 'P6int')` makes one: 64 bits, signed, until composed.
fn newIntType(tc: *c.MVMThreadContext) *Object {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null);
}

/// The hash `{ integer => { bits => B, unsigned => U } }`, each of the two
/// inner keys only when given. The caller has set the gen2 default, so
/// nothing made here moves.
fn integerInfo(tc: *c.MVMThreadContext, bits: ?i64, unsigned: ?i64) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    if (bits) |bits_value|
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits_value));
    if (unsigned) |unsigned_value|
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.unsigned_str, c.MVM_repr_box_int(tc, boot_types.BOOTInt, unsigned_value));
    c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
    return info;
}

/// Composes `int_type` with `integerInfo(bits, unsigned)` through the
/// linked library's `compose`. Only for values the REPR accepts: a refused
/// width throws.
fn composeInteger(tc: *c.MVMThreadContext, int_type: *Object, bits: ?i64, unsigned: ?i64) void {
    c.MVM_repr_compose(tc, int_type, integerInfo(tc, bits, unsigned));
}

/// A type of the linked library composed with `bits` and, when `unsigned`,
/// `unsigned => 1`.
fn composedType(tc: *c.MVMThreadContext, bits: i64, unsigned: bool) *Object {
    const int_type = newIntType(tc);
    composeInteger(tc, int_type, bits, if (unsigned) 1 else null);
    return int_type;
}

/// The linked library's storage spec of `int_type`.
fn storageSpecOf(tc: *c.MVMThreadContext, int_type: *Object) *const c.MVMStorageSpec {
    return int_type.st.*.REPR.*.get_storage_spec.?(tc, int_type.st);
}

fn reprDataOf(int_type: *Object) *ReprData {
    return @ptrCast(@alignCast(int_type.st.*.REPR_data));
}

/// The body of a box, as the functions' `data`, and as its eight bytes.
fn bodyOf(box: *Object) *c.MVMP6intBody {
    return &@as(*c.MVMP6int, @ptrCast(@alignCast(box))).body;
}
fn bodyBytes(box: *Object) *[@sizeOf(c.MVMP6intBody)]u8 {
    return @ptrCast(bodyOf(box));
}

/// Two REPR data blocks hold the same width, signedness and spec.
fn expectSameReprData(want: *const ReprData, got: *const ReprData) !void {
    try expectEqual(want.bits, got.bits);
    try expectEqual(want.is_unsigned, got.is_unsigned);
    try expectSameSpec(&want.storage_spec, &got.storage_spec);
}

// ---- the model -------------------------------------------------------------

/// The widths a compose accepts.
const legal_bits = [_]i64{ 1, 2, 4, 8, 16, 32, 64 };

/// How many bytes a type stores whose REPR data says `bits`: 8, 4 and 2 for
/// 64, 32 and 16, and one byte for the other legal widths (8, 4, 2 and 1).
fn storedBytes(bits: i64) usize {
    return switch (bits) {
        64 => 8,
        32 => 4,
        16 => 2,
        else => 1,
    };
}

/// The bytes a store of `value` into `stored` bytes writes: the value
/// truncated to that width, in the machine's byte order.
fn storedImage(value: u64, stored: usize) [8]u8 {
    var image: [8]u8 = @splat(0);
    switch (stored) {
        inline 8, 4, 2, 1 => |byte_count| {
            const Stored = @Int(.unsigned, 8 * byte_count);
            image[0..byte_count].* = std.mem.toBytes(@as(Stored, @truncate(value)));
        },
        else => unreachable,
    }
    return image;
}

/// What the signed getter returns after a store of `value` into `stored`
/// bytes: the truncated value sign-extended. The unsigned getter returns it
/// zero-extended. Neither depends on the type's own signedness (D2).
fn signedRead(value: u64, stored: usize) i64 {
    return switch (stored) {
        inline 8, 4, 2, 1 => |byte_count| @as(@Int(.signed, 8 * byte_count), @bitCast(@as(@Int(.unsigned, 8 * byte_count), @truncate(value)))),
        else => unreachable,
    };
}
fn unsignedRead(value: u64, stored: usize) u64 {
    return switch (stored) {
        inline 8, 4, 2, 1 => |byte_count| @as(@Int(.unsigned, 8 * byte_count), @truncate(value)),
        else => unreachable,
    };
}

fn bitsOf(value: i64) u64 {
    return @bitCast(value);
}

/// The values at the edges of each width: each width's minimum and maximum
/// as a signed and as an unsigned number, one past each, -1, 2**63,
/// 2**64 - 1, and two values whose eight bytes all differ.
const edge_values = [_]u64{
    0,                     1,                     bitsOf(-1),
    0x7f,                  0x80,                  0xff,
    0x100,                 bitsOf(-128),          bitsOf(-129),
    0x7fff,                0x8000,                0xffff,
    0x1_0000,              bitsOf(-32768),        bitsOf(-32769),
    0x7fff_ffff,           0x8000_0000,           0xffff_ffff,
    0x1_0000_0000,         bitsOf(-2147483648),   bitsOf(-2147483649),
    0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0xffff_ffff_ffff_fffe,
    0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210,
};

// ---- the table -------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(test_table, &out.writer);
    try std.testing.expectEqualStrings(@embedFile("p6int_vtable_c.tsv"), out.written());
    // The dump says `own` for any function in the allocate slot. It is the
    // REPR's own and not the collector's: it marks the type as used before
    // it allocates, so that a compose to another width is refused once an
    // object exists (the refusals are tested below). serialization.c
    // allocates boot int boxes with the collector's function directly; that
    // stays right, because BOOTInt is used from the VM's start (the int
    // cache is filled through this slot) and nothing composes it.
    try expect(@intFromPtr(&c.MVM_gc_allocate_object) != @intFromPtr(test_table.allocate.?));
}

// ---- the layouts -----------------------------------------------------------

extern fn moar_probe_sizeof_p6int_body() usize;
extern fn moar_probe_sizeof_p6int() usize;
extern fn moar_probe_sizeof_p6int_repr_data() usize;
extern fn moar_probe_offsetof_p6int_body_value() usize;
extern fn moar_probe_offsetof_p6int_repr_data_bits() usize;
extern fn moar_probe_offsetof_p6int_repr_data_is_unsigned() usize;
extern fn moar_probe_offsetof_p6int_repr_data_storage_spec() usize;
extern fn moar_probe_offsetof_p6int_repr_data_composed() usize;
extern fn moar_probe_sizeof_stable() usize;
extern fn moar_probe_offsetof_stable_type_has_been_used() usize;
extern fn moar_probe_alignof_int(bits: c_int) usize;

test "translate-c's P6int structs have the C compiler's layout" {
    try expectEqual(moar_probe_sizeof_p6int_body(), @sizeOf(c.MVMP6intBody));
    try expectEqual(moar_probe_sizeof_p6int(), @sizeOf(c.MVMP6int));
    try expectEqual(moar_probe_sizeof_p6int_repr_data(), @sizeOf(ReprData));
    try expectEqual(moar_probe_offsetof_p6int_body_value(), @as(usize, @intCast(shared.valueOffset(c.MVMP6int))));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_bits(), @offsetOf(ReprData, "bits"));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_is_unsigned(), @offsetOf(ReprData, "is_unsigned"));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_storage_spec(), @offsetOf(ReprData, "storage_spec"));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_composed(), @offsetOf(ReprData, "composed"));
    // The STable and its "used" byte, which went into the padding at the
    // struct's end: 168 bytes, as before the byte.
    try expectEqual(moar_probe_sizeof_stable(), @sizeOf(c.MVMSTable));
    try expectEqual(@as(usize, 168), moar_probe_sizeof_stable());
    try expectEqual(moar_probe_offsetof_stable_type_has_been_used(), @offsetOf(c.MVMSTable, "type_has_been_used"));
    // The alignments `mk_storage_spec` writes into a spec (the C's ALIGNOF).
    inline for (int.stored_widths) |width| {
        try expectEqual(moar_probe_alignof_int(width.bits), @alignOf(width.Member(.signed)));
        try expectEqual(moar_probe_alignof_int(width.bits), @alignOf(width.Member(.unsigned)));
    }
}

// The spesh hook reads an instruction's opcode and name through
// `moar.opcodeOf` and `moar.opNameOf`; the mirror of `MVMOpInfo`'s head they
// go through is checked against the C compiler in src/zig/moar.zig.

// ---- the box functions -------------------------------------------------------

test "set and get of every width and signedness, on a box and inside another object's body" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const Setter = struct { name: []const u8, zig: *const fn ([*c]c.MVMThreadContext, [*c]c.MVMSTable, [*c]Object, ?*anyopaque, u64) void };
    const setters = [_]Setter{
        .{ .name = "set_int", .zig = &struct {
            fn set(set_tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable, root: [*c]Object, data: ?*anyopaque, value: u64) void {
                set_int(set_tc, st, root, data, @bitCast(value));
            }
        }.set },
        .{ .name = "set_uint", .zig = &struct {
            fn set(set_tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable, root: [*c]Object, data: ?*anyopaque, value: u64) void {
                set_uint(set_tc, st, root, data, value);
            }
        }.set },
    };

    for (legal_bits) |bits| {
        for ([_]bool{ false, true }) |unsigned| {
            const int_type = composedType(tc, bits, unsigned);
            const st = int_type.st;
            const library = &st.*.REPR.*.box_funcs;
            const stored = storedBytes(bits);
            for (edge_values) |value| {
                errdefer std.debug.print("bits => {d}, unsigned => {}, value 0x{x}\n", .{ bits, unsigned, value });
                const image = storedImage(value, stored);
                for (setters, 0..) |setter, setter_index| {
                    errdefer std.debug.print("{s}\n", .{setter.name});

                    // On a box: a new box is zero, the store writes the
                    // width's bytes and no other, and the four reads (the
                    // Zig ones and the library's) agree with the model.
                    const zig_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
                    const library_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
                    setter.zig(tc, st, zig_box, bodyOf(zig_box), value);
                    if (setter_index == 0)
                        library.set_int.?(tc, st, library_box, bodyOf(library_box), @bitCast(value))
                    else
                        library.set_uint.?(tc, st, library_box, bodyOf(library_box), value);
                    try expectEqualSlices(u8, &image, bodyBytes(zig_box));
                    try expectEqualSlices(u8, bodyBytes(library_box), bodyBytes(zig_box));
                    try expectEqual(signedRead(value, stored), get_int(tc, st, zig_box, bodyOf(zig_box)));
                    try expectEqual(unsignedRead(value, stored), get_uint(tc, st, zig_box, bodyOf(zig_box)));
                    try expectEqual(signedRead(value, stored), library.get_int.?(tc, st, zig_box, bodyOf(zig_box)));
                    try expectEqual(unsignedRead(value, stored), library.get_uint.?(tc, st, zig_box, bodyOf(zig_box)));

                    // Inside another body, at aligned and unaligned
                    // offsets, with neighbours: only the width's bytes of the
                    // window change, at any offset, and a read takes only
                    // those bytes (the ones after them are the marker,
                    // which a wider read would return).
                    // P6opaque passes its own object as the root; the
                    // functions do not use it, and the serializer passes
                    // NULL.
                    for (window_offsets) |window_offset| {
                        errdefer std.debug.print("window at {d}\n", .{window_offset});
                        var zig_buffer: [24]u8 = @splat(marker);
                        var library_buffer: [24]u8 = @splat(marker);
                        var expected_buffer: [24]u8 = @splat(marker);
                        @memcpy(expected_buffer[window_offset..][0..stored], image[0..stored]);
                        const zig_window: *anyopaque = &zig_buffer[window_offset];
                        const library_window: *anyopaque = &library_buffer[window_offset];
                        setter.zig(tc, st, null, zig_window, value);
                        if (setter_index == 0)
                            library.set_int.?(tc, st, null, library_window, @bitCast(value))
                        else
                            library.set_uint.?(tc, st, null, library_window, value);
                        try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
                        try expectEqualSlices(u8, &library_buffer, &zig_buffer);
                        try expectEqual(signedRead(value, stored), get_int(tc, st, null, zig_window));
                        try expectEqual(unsignedRead(value, stored), get_uint(tc, st, null, zig_window));
                        try expectEqual(library.get_int.?(tc, st, null, zig_window), get_int(tc, st, null, zig_window));
                        try expectEqual(library.get_uint.?(tc, st, null, zig_window), get_uint(tc, st, null, zig_window));
                        // The reads wrote nothing.
                        try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
                    }
                }
            }
        }
    }
}

test "copy_to copies the width's bytes and no other" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for (legal_bits) |bits| {
        errdefer std.debug.print("bits => {d}\n", .{bits});
        const int_type = composedType(tc, bits, false);
        const st = int_type.st;
        const stored = storedBytes(bits);

        // Between two boxes, as `nqp::clone` does: the destination is a new
        // box, and what the source holds past the width does not arrive.
        const source_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
        bodyBytes(source_box).* = .{ 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88 };
        const zig_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
        const library_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
        int.copyTo(tc, st, bodyOf(source_box), zig_box, bodyOf(zig_box));
        st.*.REPR.*.copy_to.?(tc, st, bodyOf(source_box), library_box, bodyOf(library_box));
        var expected_body: [8]u8 = @splat(0);
        @memcpy(expected_body[0..stored], bodyBytes(source_box)[0..stored]);
        try expectEqualSlices(u8, &expected_body, bodyBytes(zig_box));
        try expectEqualSlices(u8, bodyBytes(library_box), bodyBytes(zig_box));

        // Between two windows inside other bodies, at every pair of offsets.
        for (window_offsets) |source_offset| {
            for (window_offsets) |destination_offset| {
                errdefer std.debug.print("from {d} to {d}\n", .{ source_offset, destination_offset });
                var source_buffer: [24]u8 = undefined;
                for (&source_buffer, 0..) |*source_byte, byte_index| source_byte.* = @intCast(0x10 + byte_index);
                const source_before = source_buffer;
                var zig_buffer: [24]u8 = @splat(marker);
                var library_buffer: [24]u8 = @splat(marker);
                var expected_buffer: [24]u8 = @splat(marker);
                @memcpy(expected_buffer[destination_offset..][0..stored], source_buffer[source_offset..][0..stored]);
                int.copyTo(tc, st, &source_buffer[source_offset], null, &zig_buffer[destination_offset]);
                st.*.REPR.*.copy_to.?(tc, st, &source_buffer[source_offset], null, &library_buffer[destination_offset]);
                try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
                try expectEqualSlices(u8, &library_buffer, &zig_buffer);
                try expectEqualSlices(u8, &source_before, &source_buffer);
            }
        }
    }
}

// ---- the storage spec --------------------------------------------------------

test "get_storage_spec: a composed type's own spec, and the default for no REPR data" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // The default: 64 bits, signed.
    const default_spec = &int.default_storage_spec;
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), default_spec.inlineable);
    try expectEqual(@as(u16, 64), default_spec.bits);
    try expectEqual(@as(u16, 8), default_spec.@"align");
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_INT), default_spec.boxed_primitive);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_INT), default_spec.can_box);
    try expectEqual(@as(u8, 0), default_spec.is_unsigned);

    // A composed type: the spec inside its REPR data, which is also what
    // the library hands out, with the width's values.
    const Expected = struct { bits: i64, alignment: u16 };
    for ([_]Expected{
        .{ .bits = 64, .alignment = 8 }, .{ .bits = 32, .alignment = 4 }, .{ .bits = 16, .alignment = 2 },
        .{ .bits = 8, .alignment = 1 },  .{ .bits = 4, .alignment = 1 },  .{ .bits = 2, .alignment = 1 },
        .{ .bits = 1, .alignment = 1 },
    }) |expected| {
        for ([_]bool{ false, true }) |unsigned| {
            errdefer std.debug.print("bits => {d}, unsigned => {}\n", .{ expected.bits, unsigned });
            const int_type = composedType(tc, expected.bits, unsigned);
            const spec: *const c.MVMStorageSpec = int.getStorageSpec(tc, int_type.st);
            try expectEqual(@intFromPtr(&reprDataOf(int_type).storage_spec), @intFromPtr(spec));
            try expectEqual(@intFromPtr(storageSpecOf(tc, int_type)), @intFromPtr(spec));
            try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), spec.inlineable);
            try expectEqual(@as(u16, @intCast(expected.bits)), spec.bits);
            try expectEqual(expected.alignment, spec.@"align");
            try expectEqual(@as(u16, if (unsigned) c.MVM_STORAGE_SPEC_BP_UINT64 else c.MVM_STORAGE_SPEC_BP_INT), spec.boxed_primitive);
            try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_INT), spec.can_box);
            try expectEqual(@as(u8, @intFromBool(unsigned)), spec.is_unsigned);
        }
    }

    // A type never composed: its own spec too, 64 bits and signed (no path
    // stores a width of 0, so the function does not test for one).
    const fresh_type = newIntType(tc);
    try expectEqual(@intFromPtr(&reprDataOf(fresh_type).storage_spec), @intFromPtr(int.getStorageSpec(tc, fresh_type.st)));
    try expectSameSpec(default_spec, int.getStorageSpec(tc, fresh_type.st));

    // An STable without REPR data: the default. (A stub read from
    // serialized data has its REPR data from the moment it is stubbed; a
    // repossessed STable keeps its data while serialization.c reads its
    // row into a second STable.)
    var stub_st = std.mem.zeroes(c.MVMSTable);
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(int.getStorageSpec(tc, &stub_st)));
}

// ---- compose ---------------------------------------------------------------

test "compose leaves the REPR data the library's compose leaves" {
    // Each row is a sequence of composes on one type; after every step the
    // type composed by the Zig function and its twin composed by the linked
    // library hold the same width, signedness and spec. Only composes that
    // are accepted: a refused one throws (the tests in the forked child,
    // below).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const Shape = enum { integer_hash, empty_hash, vm_null, integer_null };
    const Step = struct {
        shape: Shape = .integer_hash,
        bits: ?i64 = null,
        unsigned: ?i64 = null,
        /// What the REPR data must hold after the step, where the row is
        /// here to pin a value and not only the agreement.
        expected_bits: ?i16 = null,
        expected_unsigned: ?i16 = null,
    };
    const sequences = [_][]const Step{
        // Every legal width, signed and unsigned, each on a type of its own
        // (a second compose to another width is refused: the tests of the
        // refusals are below).
        &.{.{ .bits = 1, .expected_bits = 1, .expected_unsigned = 0 }},
        &.{.{ .bits = 2, .unsigned = 1, .expected_bits = 2, .expected_unsigned = 1 }},
        &.{.{ .bits = 4, .expected_bits = 4 }},
        &.{.{ .bits = 8, .unsigned = 0, .expected_bits = 8, .expected_unsigned = 0 }},
        &.{.{ .bits = 16, .unsigned = 1, .expected_bits = 16, .expected_unsigned = 1 }},
        &.{.{ .bits = 32, .expected_bits = 32 }},
        &.{.{ .bits = 64, .unsigned = 0, .expected_bits = 64 }},
        &.{.{ .bits = 64, .unsigned = 1, .expected_bits = 64, .expected_unsigned = 1 }},
        // The C type codes: char, short, int, long, long long, size_t,
        // bool, atomic.
        &.{.{ .bits = -1, .expected_bits = 8 }},
        &.{.{ .bits = -2, .expected_bits = 16 }},
        &.{.{ .bits = -3, .expected_bits = 32 }},
        &.{.{ .bits = -4, .expected_bits = 64 }},
        &.{.{ .bits = -5, .expected_bits = 64 }},
        &.{.{ .bits = -6, .expected_bits = 64 }},
        &.{.{ .bits = -7, .expected_bits = 8 }},
        &.{.{ .bits = -8, .expected_bits = 64 }},
        // `integer` without `bits` means 64 bits (C2), and without
        // `unsigned` the signedness the type has.
        &.{.{ .expected_bits = 64, .expected_unsigned = 0 }},
        &.{.{ .unsigned = 1, .expected_bits = 64, .expected_unsigned = 1 }},
        &.{ .{ .bits = 64, .unsigned = 1 }, .{ .expected_bits = 64, .expected_unsigned = 1 } },
        // No `integer` key, a null under it, a null in place of the hash:
        // nothing is read and nothing changes; and such a compose does not
        // count as the type's compose (the one with the key that follows
        // may still choose the width).
        &.{
            .{ .bits = 16, .unsigned = 1 },
            .{ .shape = .empty_hash, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .shape = .vm_null, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .shape = .integer_null, .expected_bits = 16, .expected_unsigned = 1 },
        },
        &.{
            .{ .shape = .empty_hash, .expected_bits = 64, .expected_unsigned = 0 },
            .{ .shape = .vm_null, .expected_bits = 64, .expected_unsigned = 0 },
            .{ .shape = .integer_null, .expected_bits = 64, .expected_unsigned = 0 },
            .{ .bits = 8, .unsigned = 1, .expected_bits = 8, .expected_unsigned = 1 },
        },
        // `unsigned` is stored as 0 or 1: any value that is not 0 means
        // unsigned, whatever its low 16 bits are (C3).
        &.{.{ .bits = 32, .unsigned = 2, .expected_unsigned = 1 }},
        &.{.{ .bits = 32, .unsigned = 256, .expected_unsigned = 1 }},
        &.{.{ .bits = 8, .unsigned = 65536, .expected_unsigned = 1 }},
        &.{.{ .bits = 8, .unsigned = -1, .expected_unsigned = 1 }},
        &.{.{ .bits = 8, .unsigned = 32768, .expected_unsigned = 1 }},
        &.{.{ .bits = 8, .unsigned = 0x1_0000_0000, .expected_unsigned = 1 }},
        &.{.{ .unsigned = 2, .expected_bits = 64, .expected_unsigned = 1 }},
        // A second compose with the same result is accepted: the same
        // width and signedness, the width as its C type code, another
        // non-zero `unsigned`, and `unsigned` left out (the signedness the
        // type has is kept).
        &.{
            .{ .bits = 16, .unsigned = 1 },
            .{ .bits = 16, .unsigned = 1, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .bits = -2, .unsigned = 7, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .bits = 16, .expected_bits = 16, .expected_unsigned = 1 },
        },
        &.{ .{ .bits = 8 }, .{ .bits = 8, .unsigned = 0, .expected_bits = 8, .expected_unsigned = 0 }, .{ .bits = -1, .expected_bits = 8 } },
    };
    for (sequences, 0..) |sequence, sequence_index| {
        const zig_type = newIntType(tc);
        const library_type = newIntType(tc);
        for (sequence, 0..) |step, step_index| {
            errdefer std.debug.print("sequence {d}, step {d}\n", .{ sequence_index, step_index });
            const info: *Object = switch (step.shape) {
                .integer_hash => integerInfo(tc, step.bits, step.unsigned),
                .empty_hash => c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash),
                .vm_null => tc.instance.*.VMNull,
                .integer_null => with_null: {
                    const info_hash = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
                    c.MVM_repr_bind_key_o(tc, info_hash, tc.instance.*.str_consts.integer, tc.instance.*.VMNull);
                    break :with_null info_hash;
                },
            };
            int.compose(tc, zig_type.st, info);
            c.MVM_repr_compose(tc, library_type, info);
            try expectSameReprData(reprDataOf(library_type), reprDataOf(zig_type));
            if (step.expected_bits) |expected_bits| try expectEqual(expected_bits, reprDataOf(zig_type).bits);
            if (step.expected_unsigned) |expected_unsigned| try expectEqual(expected_unsigned, reprDataOf(zig_type).is_unsigned);
            // The spec is made from what the REPR data holds, at every step.
            const spec = &reprDataOf(zig_type).storage_spec;
            try expectEqual(@as(u16, @intCast(reprDataOf(zig_type).bits)), spec.bits);
            try expectEqual(@as(u8, @intCast(reprDataOf(zig_type).is_unsigned)), spec.is_unsigned);
        }
    }
}

// ---- the specializer hook ------------------------------------------------------

test "the hook lowers unbox_i and unbox_u at every stored width, and leaves the decont of a container type to the container's fetch" {
    // `decont_i` and `decont_u` of a concrete object of a type with a
    // container spec are the spec's `fetch_i` and `fetch_u`: what the
    // container holds, not the box's own value. The C's hook lowers them
    // into a read of the box all the same (OB225 of traces
    // llm/bench/cfix-open-bugs.md, registered and left open in the C); the
    // Zig hook does not. So this is a test of the Zig hook: of the table
    // built here, and of the library's when its P6int is the Zig one.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    // A hook writes its comment only into an open log.
    instance.*.spesh_log_fh = c.fopen("/dev/null", "w") orelse return error.NoLogToOpen;

    const Width = struct { bits: i64, signed_read_op: ?u16, unsigned_read_op: ?u16 };
    for ([_]Width{
        .{ .bits = 64, .signed_read_op = c.MVM_OP_sp_get_i64, .unsigned_read_op = c.MVM_OP_sp_get_u64 },
        .{ .bits = 32, .signed_read_op = c.MVM_OP_sp_get_i32, .unsigned_read_op = c.MVM_OP_sp_get_u32 },
        .{ .bits = 16, .signed_read_op = c.MVM_OP_sp_get_i16, .unsigned_read_op = c.MVM_OP_sp_get_u16 },
        .{ .bits = 8, .signed_read_op = c.MVM_OP_sp_get_i8, .unsigned_read_op = c.MVM_OP_sp_get_u8 },
        // Stored as one byte, and never lowered: the hook goes by the
        // exact width.
        .{ .bits = 4, .signed_read_op = null, .unsigned_read_op = null },
        .{ .bits = 2, .signed_read_op = null, .unsigned_read_op = null },
        .{ .bits = 1, .signed_read_op = null, .unsigned_read_op = null },
    }) |width| {
        // The instruction's signedness picks the read, not the type's.
        for ([_]bool{ false, true }) |type_is_unsigned| {
            const int_type = composedType(tc, width.bits, type_is_unsigned);
            for ([_]?support.SpeshHook{
                test_table.spesh.?,
                if (comptime support.libraryHasZig("P6int")) int_type.st.*.REPR.*.spesh.? else null,
            }) |hook_or_none| {
                const hook = hook_or_none orelse continue;
                for ([_]support.UnboxPair{
                    .{ .decont_op = c.MVM_OP_decont_i, .unbox_op = c.MVM_OP_unbox_i, .direct_read_op = width.signed_read_op },
                    .{ .decont_op = c.MVM_OP_decont_u, .unbox_op = c.MVM_OP_unbox_u, .direct_read_op = width.unsigned_read_op },
                }) |pair| try support.expectUnboxLoweredAndContainerDecontLeft(tc, hook, int_type, pair, shared.valueOffset(c.MVMP6int));
            }
        }
    }
}

// ---- throwing paths, in a forked child -----------------------------------------

extern "c" fn pipe(fds: *[2]c_int) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn read(fd: c_int, buffer: [*]u8, length: usize) isize;
extern "c" fn write(fd: c_int, buffer: [*]const u8, length: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn fork() c_int;
extern "c" fn atexit(handler: *const fn () callconv(.c) void) c_int;
extern "c" fn exit(status: c_int) noreturn;
extern "c" fn alarm(seconds: c_uint) c_uint;
extern "c" fn prctl(option: c_int, ...) c_int;
const PR_SET_DUMPABLE = 4;

/// What a `childRun` child prints when it exits, set by the child before
/// the call that may throw: the state the throw left behind.
pub var child_exit_report: ?*const fn () void = null;

fn reportAtChildExit() callconv(.c) void {
    if (child_exit_report) |report| report();
}

/// Writes formatted text to fd 1 (in a `childRun` child, the pipe).
pub fn childPrint(comptime format: []const u8, args: anytype) void {
    var text_buffer: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&text_buffer, format, args) catch unreachable;
    _ = write(1, text.ptr, text.len);
}

/// What a `childRun` child printed and how it ended.
pub const ChildResult = struct {
    output: [4096]u8 = undefined,
    length: usize = 0,
    /// The exit status, or null when the child died of a signal.
    exit_code: ?u8 = null,
    signal: ?std.c.SIG = null,

    pub fn text(result: *const ChildResult) []const u8 {
        return result.output[0..result.length];
    }
    /// Expects `needle` in the output (printed with the output if absent).
    pub fn expectHas(result: *const ChildResult, needle: []const u8) !void {
        if (std.mem.find(u8, result.text(), needle) == null) {
            std.debug.print("child output lacks \"{s}\" (signal {?}, exit {?}):\n{s}\n", .{ needle, result.signal, result.exit_code, result.text() });
            return error.TestUnexpectedResult;
        }
    }
    /// Expects the child to have thrown `message` with no handler (the VM
    /// prints "Unhandled exception: <message>" and exits 1).
    pub fn expectThrew(result: *const ChildResult, message: []const u8) !void {
        var needle_buffer: [512]u8 = undefined;
        try result.expectHas(std.fmt.bufPrint(&needle_buffer, "Unhandled exception: {s}\n", .{message}) catch unreachable);
        try expectEqual(@as(?u8, 1), result.exit_code);
    }
    /// Expects the call to have returned (no throw).
    pub fn expectReturned(result: *const ChildResult) !void {
        try result.expectHas("returned\n");
        try expectEqual(@as(?u8, 0), result.exit_code);
    }
};

/// Runs `function(args...)` in a forked child, with fds 1 and 2 on a pipe
/// the parent reads, and returns what it printed and how it ended. A throw
/// has no handler there (no interpreter frame), so the VM prints "Unhandled
/// exception: <message>" and exits 1; `child_exit_report`, which the
/// function sets, runs at that exit and prints what the throw left. If the
/// call returns, the child prints "returned" and exits 0 (reporting too).
/// So a test checks a throwing path, which in-process would longjmp out of
/// the test. (The array's tests have the same helper for their bodies,
/// vmarray_elements_test.zig `childThrow`.)
pub fn childRun(comptime function: anytype, args: anytype) !ChildResult {
    var pipe_fds: [2]c_int = undefined;
    try expectEqual(@as(c_int, 0), pipe(&pipe_fds));
    const pid = fork();
    if (pid == 0) {
        _ = close(pipe_fds[0]);
        _ = dup2(pipe_fds[1], 1);
        _ = dup2(pipe_fds[1], 2);
        _ = prctl(PR_SET_DUMPABLE, @as(c_ulong, 0));
        // A child that hangs dies of SIGALRM instead of stalling the test.
        _ = alarm(60);
        _ = atexit(&reportAtChildExit);
        @call(.auto, function, args);
        childPrint("returned\n", .{});
        exit(0);
    }
    _ = close(pipe_fds[1]);
    try expect(pid > 0);
    var result: ChildResult = .{};
    while (result.length < result.output.len) {
        const read_length = read(pipe_fds[0], result.output[result.length..].ptr, result.output.len - result.length);
        if (read_length <= 0) break;
        result.length += @intCast(read_length);
    }
    _ = close(pipe_fds[0]);
    var status: c_int = 0;
    try expectEqual(pid, std.c.waitpid(pid, &status, 0));
    const wait_status: u32 = @bitCast(status);
    if (std.c.W.IFSIGNALED(wait_status))
        result.signal = std.c.W.TERMSIG(wait_status)
    else
        result.exit_code = @intCast(std.c.W.EXITSTATUS(wait_status));
    return result;
}

/// Whose function a child calls: the Zig one directly, or the linked
/// library's (the C file or, when `-Dzig-reprs` selects it, the Zig one
/// over the VM's allocator).
pub const Side = enum { zig, library };
pub const both_sides = [_]Side{ .zig, .library };

/// The STable whose REPR data a child reports when it exits.
var watched_st: ?*c.MVMSTable = null;

/// `state: bits=B unsigned=U spec=bits/align/boxed_primitive/is_unsigned`,
/// or `state: no REPR data`.
fn reportWatchedType() void {
    const st = watched_st orelse return;
    const held_repr_data: ?*const ReprData = @ptrCast(@alignCast(st.REPR_data));
    const repr_data = held_repr_data orelse return childPrint("state: no REPR data\n", .{});
    const spec = &repr_data.storage_spec;
    childPrint("state: bits={d} unsigned={d} spec={d}/{d}/{d}/{d}\n", .{ repr_data.bits, repr_data.is_unsigned, spec.bits, spec.@"align", spec.boxed_primitive, spec.is_unsigned });
}

/// The states the tests leave a type in before the compose under test.
const state_fresh = "state: bits=64 unsigned=0 spec=64/8/1/0\n";
const state_16_unsigned = "state: bits=16 unsigned=1 spec=16/2/10/1\n";

/// What a compose's `bits` or `unsigned` is in a child: left out, a boxed
/// integer, or an object no integer can be read from (the BOOTInt type
/// object, for which `MVM_repr_get_int` throws).
const Given = union(enum) {
    absent,
    integer: i64,
    unreadable,

    fn object(given: Given, tc: *c.MVMThreadContext) ?*Object {
        return switch (given) {
            .absent => null,
            .integer => |value| c.MVM_repr_box_int(tc, tc.instance.*.boot_types.BOOTInt, value),
            .unreadable => tc.instance.*.boot_types.BOOTInt,
        };
    }
};
const unreadable_message = "Cannot unbox a type object (BOOTInt) to int.";

/// The hash `{ integer => { bits => ..., unsigned => ... } }` from two
/// `Given`s.
fn integerInfoFrom(tc: *c.MVMThreadContext, bits: Given, unsigned: Given) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    if (bits.object(tc)) |bits_object| c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, bits_object);
    if (unsigned.object(tc)) |unsigned_object| c.MVM_repr_bind_key_o(tc, integer_info, str_consts.unsigned_str, unsigned_object);
    c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
    return info;
}

/// What happened to a type before the compose under test.
const Prior = enum {
    /// Made and nothing else: 64 bits, signed, not composed, not used.
    fresh,
    /// Composed to 16 bits, unsigned.
    composed_16_unsigned,
    /// Composed to 64 bits, signed (what a fresh type is, but composed).
    composed_64_signed,
    /// Not composed; an object of it boxed (`MVM_repr_box_int`).
    boxed,
    /// Not composed; an object of it allocated (`MVM_repr_alloc_init`).
    allocated,
    /// Not composed; a box of it cloned.
    cloned,
    /// Composed to 16 bits, unsigned, and then an object of it boxed:
    /// composed and used.
    composed_16_unsigned_then_boxed,
    /// An object of it boxed, and then composed to 64 bits, signed (what
    /// it is, so accepted): used and composed.
    boxed_then_composed_64_signed,
};

/// In a child: a type in the state `prior`, with the debug name `name` when
/// given, composed on `side` with `bits` and `unsigned`. The exit report
/// prints the type's REPR data.
fn composeInChild(tc: *c.MVMThreadContext, side: Side, prior: Prior, name: ?[*:0]const u8, bits: Given, unsigned: Given) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const int_type = newIntType(tc);
    if (name) |debug_name|
        c.MVM_6model_set_debug_name(tc, int_type, c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, debug_name));
    switch (prior) {
        .fresh => {},
        .composed_16_unsigned => composeInteger(tc, int_type, 16, 1),
        .composed_64_signed => composeInteger(tc, int_type, 64, 0),
        .boxed => _ = c.MVM_repr_box_int(tc, int_type, 5),
        .allocated => _ = c.MVM_repr_alloc_init(tc, int_type),
        .cloned => _ = c.MVM_repr_clone(tc, c.MVM_repr_box_int(tc, int_type, 5)),
        .composed_16_unsigned_then_boxed => {
            composeInteger(tc, int_type, 16, 1);
            _ = c.MVM_repr_box_int(tc, int_type, 5);
        },
        .boxed_then_composed_64_signed => {
            _ = c.MVM_repr_box_int(tc, int_type, 5);
            composeInteger(tc, int_type, 64, 0);
        },
    }
    const info = integerInfoFrom(tc, bits, unsigned);
    watched_st = int_type.st;
    child_exit_report = &reportWatchedType;
    switch (side) {
        .zig => int.compose(tc, int_type.st, info),
        .library => c.MVM_repr_compose(tc, int_type, info),
    }
}

test "a compose that throws leaves the type as it was" {
    // Area A (p6-differences.md C1, C6, D4, D7, D11, D13, D15): the width
    // and the signedness are read into 64-bit locals and checked there, and
    // stored only when every read and check has passed. Before, the width
    // was stored first (so a refused one stayed in the REPR data, with the
    // spec of the compose before), and it was checked after the narrowing
    // to 16 bits (so 65544 was 8 bits and 65535 the C type code -1).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { prior: Prior, bits: Given, unsigned: Given = .absent, message: []const u8 };
    const rows = [_]Row{
        // The width is refused, with the value given in the message.
        .{ .prior = .fresh, .bits = .{ .integer = 3 }, .message = "MVMP6int: Unsupported int size (3bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 0 }, .message = "MVMP6int: Unsupported int size (0bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 128 }, .unsigned = .{ .integer = 1 }, .message = "MVMP6int: Unsupported int size (128bit)" },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 3 }, .message = "MVMP6int: Unsupported int size (3bit)" },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = -9 }, .message = "MVMP6int: Unsupported int size (-9bit)" },
        // Values whose low 16 bits are a legal width or a C type code.
        .{ .prior = .fresh, .bits = .{ .integer = 65536 + 8 }, .message = "MVMP6int: Unsupported int size (65544bit)" },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 65536 + 16 }, .message = "MVMP6int: Unsupported int size (65552bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 32768 }, .message = "MVMP6int: Unsupported int size (32768bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 65535 }, .message = "MVMP6int: Unsupported int size (65535bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 0x1_0000_0040 }, .message = "MVMP6int: Unsupported int size (4294967360bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = -65536 + 32 }, .message = "MVMP6int: Unsupported int size (-65504bit)" },
        // A read throws: of `bits`, and of `unsigned` after a width that
        // was read and accepted.
        .{ .prior = .fresh, .bits = .unreadable, .unsigned = .{ .integer = 1 }, .message = unreadable_message },
        .{ .prior = .fresh, .bits = .{ .integer = 8 }, .unsigned = .unreadable, .message = unreadable_message },
        .{ .prior = .fresh, .bits = .absent, .unsigned = .unreadable, .message = unreadable_message },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 32 }, .unsigned = .unreadable, .message = unreadable_message },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(composeInChild, .{ tc, side, row.prior, null, row.bits, row.unsigned });
            try result.expectThrew(row.message);
            try result.expectHas(if (row.prior == .fresh) state_fresh else state_16_unsigned);
        }
    }
}

test "a compose to another width or signedness is refused once the type is composed or used" {
    // Area D (p6-differences.md C8, D5): a type's width and signedness are
    // what its boxes, the attribute slots laid out from it and the code
    // specialised for it were made with. Once a compose with the `integer`
    // key has succeeded, or an object of the type has been allocated, a
    // compose whose result differs throws and leaves the type as it was; a
    // compose with the same result is accepted. (A type that the
    // specialiser emitted a fast box for, that a class laid a slot out
    // from, or that was read from a serialized blob is refused the same
    // way: ob-repro/PB-D-fast-emission.nqp and PB-D-recompose.nqp 6 and 7,
    // and for the blob the deserializer's test below.)
    //
    // The refusal says which of the two the type is. A type that has been
    // composed is "already composed", whether or not it has also been
    // used; a type that was never composed and is in use is "already in
    // use" (the spec's amendment of 2026-12-07; until then both had the
    // first text).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const refusal_of_anonymous = "MVMP6int: Type <anon> is already composed with another width or signedness";
    const refusal_of_named = "MVMP6int: Type narrow is already composed with another width or signedness";
    const in_use_refusal_of_anonymous = "MVMP6int: Type <anon> is already in use and cannot be composed with another width or signedness";
    const in_use_refusal_of_named = "MVMP6int: Type narrow is already in use and cannot be composed with another width or signedness";
    const Row = struct { prior: Prior, name: ?[*:0]const u8 = null, bits: Given, unsigned: Given = .absent, refusal: ?[]const u8, state: []const u8 };
    const state_64_signed = state_fresh;
    const rows = [_]Row{
        // After a compose: another width, another signedness, and `integer`
        // without `bits`, which means 64 bits.
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 32 }, .unsigned = .{ .integer = 1 }, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 8 }, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 16 }, .unsigned = .{ .integer = 0 }, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .absent, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = -3 }, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .name = "narrow", .bits = .{ .integer = 64 }, .refusal = refusal_of_named, .state = state_16_unsigned },
        .{ .prior = .composed_64_signed, .bits = .{ .integer = 64 }, .unsigned = .{ .integer = 1 }, .refusal = refusal_of_anonymous, .state = state_64_signed },
        .{ .prior = .composed_64_signed, .bits = .{ .integer = 32 }, .refusal = refusal_of_anonymous, .state = state_64_signed },
        // A refused width is reported before the refusal of the compose,
        // and so is a read that throws.
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 65536 + 16 }, .refusal = "MVMP6int: Unsupported int size (65552bit)", .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 32 }, .unsigned = .unreadable, .refusal = unreadable_message, .state = state_16_unsigned },
        // The same result is accepted.
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = 16 }, .unsigned = .{ .integer = 256 }, .refusal = null, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned, .bits = .{ .integer = -2 }, .refusal = null, .state = state_16_unsigned },
        .{ .prior = .composed_64_signed, .bits = .absent, .refusal = null, .state = state_64_signed },
        // A type never composed that has an object, by each way the VM's
        // own code allocates one through the REPR: its first compose may
        // only say what the type is, and the refusal says "in use".
        .{ .prior = .boxed, .bits = .{ .integer = 8 }, .refusal = in_use_refusal_of_anonymous, .state = state_64_signed },
        .{ .prior = .boxed, .name = "narrow", .bits = .{ .integer = 64 }, .unsigned = .{ .integer = 1 }, .refusal = in_use_refusal_of_named, .state = state_64_signed },
        .{ .prior = .allocated, .bits = .{ .integer = 16 }, .refusal = in_use_refusal_of_anonymous, .state = state_64_signed },
        .{ .prior = .cloned, .bits = .{ .integer = 32 }, .refusal = in_use_refusal_of_anonymous, .state = state_64_signed },
        .{ .prior = .boxed, .bits = .{ .integer = 64 }, .unsigned = .{ .integer = 0 }, .refusal = null, .state = state_64_signed },
        .{ .prior = .allocated, .bits = .absent, .refusal = null, .state = state_64_signed },
        // A fresh type composes to anything (the control).
        .{ .prior = .fresh, .bits = .{ .integer = 16 }, .unsigned = .{ .integer = 1 }, .refusal = null, .state = state_16_unsigned },
        // A type that is composed and used, in either order: "composed".
        .{ .prior = .composed_16_unsigned_then_boxed, .bits = .{ .integer = 32 }, .refusal = refusal_of_anonymous, .state = state_16_unsigned },
        .{ .prior = .composed_16_unsigned_then_boxed, .name = "narrow", .bits = .{ .integer = 8 }, .refusal = refusal_of_named, .state = state_16_unsigned },
        .{ .prior = .boxed_then_composed_64_signed, .bits = .{ .integer = 8 }, .refusal = refusal_of_anonymous, .state = state_64_signed },
        .{ .prior = .boxed_then_composed_64_signed, .name = "narrow", .bits = .{ .integer = 64 }, .unsigned = .{ .integer = 1 }, .refusal = refusal_of_named, .state = state_64_signed },
    };
    // Every row is run on both sides, also after one has failed, so that a
    // run says which rows do not hold.
    var failed_row_count: usize = 0;
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            expectComposeRow(tc, side, row.prior, row.name, row.bits, row.unsigned, row.refusal, row.state) catch |failure| {
                std.debug.print("row {d}, {t}: {s}\n", .{ row_index, side, @errorName(failure) });
                failed_row_count += 1;
            };
        }
    }
    try expectEqual(@as(usize, 0), failed_row_count);
}

/// One row of the test above: a type in the state `prior` composed on
/// `side`; the compose throws `refusal`, or returns when it is null, and
/// leaves the type in `state`.
fn expectComposeRow(tc: *c.MVMThreadContext, side: Side, prior: Prior, name: ?[*:0]const u8, bits: Given, unsigned: Given, refusal: ?[]const u8, state: []const u8) !void {
    const result = try childRun(composeInChild, .{ tc, side, prior, name, bits, unsigned });
    if (refusal) |refusal_text| try result.expectThrew(refusal_text) else try result.expectReturned();
    try result.expectHas(state);
}

/// In a child: a type made by the test table (the Zig REPR over the
/// testing allocator), an object of it allocated through the table's own
/// `allocate` slot, then composed to 8 bits by the Zig function.
fn composeAfterOwnAllocateInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const zig_type: *Object = test_table.type_object_for.?(tc, null);
    _ = test_table.allocate.?(tc, zig_type.st);
    watched_st = zig_type.st;
    child_exit_report = &reportWatchedType;
    test_table.compose.?(tc, zig_type.st, integerInfo(tc, 8, null));
}

test "the Zig table's allocate slot marks the type: its first compose to another width is refused" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const result = try childRun(composeAfterOwnAllocateInChild, .{tc});
    try result.expectThrew("MVMP6int: Type <anon> is already in use and cannot be composed with another width or signedness");
    try result.expectHas(state_fresh);
}

test "MVMP6int_is_unsigned answers 0 or 1" {
    // The function's one caller is a native call with a P6int object in a
    // variadic position (nativecall.c, determine_type_from_arg), and its
    // answer changes nothing a program prints (OB34), so the differential
    // cannot hold it; this does. Compose stores `unsigned` as 0 or 1: any
    // value that is not 0 means unsigned (before area A it was narrowed to
    // 16 bits in the REPR data and to 8 in the storage spec, so 256 was
    // unsigned by one and signed by the other and 65536 was signed:
    // p6-differences.md C3).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // Never composed, and composed without the key: signed.
    const fresh_type = newIntType(tc);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(fresh_type.st));
    try expectEqual(@as(i16, 0), int.isUnsigned(fresh_type.st));
    const signed_type = newIntType(tc);
    composeInteger(tc, signed_type, 16, null);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(signed_type.st));
    try expectEqual(@as(i16, 0), int.isUnsigned(signed_type.st));
    try expectEqual(@as(u8, 0), storageSpecOf(tc, signed_type).is_unsigned);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_INT), storageSpecOf(tc, signed_type).boxed_primitive);

    // What compose was given; the answer, the spec's field and the boxed
    // primitive agree for every value.
    for ([_]i64{ 0, 1, 2, 255, 256, 257, 32767, 32768, -1, 65536, 65537, 0x1_0000_0000, std.math.minInt(i64) }) |given| {
        for ([_]i64{ 8, 16, 32, 64 }) |bits| {
            const composed_type = newIntType(tc);
            composeInteger(tc, composed_type, bits, given);
            const spec = storageSpecOf(tc, composed_type);
            errdefer std.debug.print("unsigned => {d}, bits => {d}\n", .{ given, bits });
            const answer: i16 = @intFromBool(given != 0);
            try expectEqual(answer, c.MVMP6int_is_unsigned(composed_type.st));
            try expectEqual(answer, int.isUnsigned(composed_type.st));
            try expectEqual(@as(u8, @intCast(answer)), spec.is_unsigned);
            try expectEqual(@as(u16, if (given != 0) c.MVM_STORAGE_SPEC_BP_UINT64 else c.MVM_STORAGE_SPEC_BP_INT), spec.boxed_primitive);
            try expectEqual(@as(u16, @intCast(bits)), spec.bits);
        }
    }

    // A later compose that leaves `unsigned` out keeps the answer.
    const kept_type = newIntType(tc);
    composeInteger(tc, kept_type, 16, 256);
    composeInteger(tc, kept_type, 16, null);
    try expectEqual(@as(i16, 1), c.MVMP6int_is_unsigned(kept_type.st));
    try expectEqual(@as(i16, 1), int.isUnsigned(kept_type.st));
}

test "the type's used byte and the REPR data's composed byte are set where the type is used and composed" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // A new type, of the library and of the Zig table: neither.
    const library_type = newIntType(tc);
    try expectEqual(@as(u8, 0), library_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 0), reprDataOf(library_type).composed);
    const zig_type: *Object = test_table.type_object_for.?(tc, null);
    defer {
        TestHooks.gcFreeReprData(tc, zig_type.st);
        zig_type.st.*.REPR_data = null;
    }
    try expectEqual(@as(u8, 0), zig_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 0), reprDataOf(zig_type).composed);

    // A compose without the key composes nothing; one with it does, on
    // either side, and does not use the type.
    const empty_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    c.MVM_repr_compose(tc, library_type, empty_info);
    int.compose(tc, zig_type.st, empty_info);
    try expectEqual(@as(u8, 0), reprDataOf(library_type).composed);
    try expectEqual(@as(u8, 0), reprDataOf(zig_type).composed);
    composeInteger(tc, library_type, 64, 0);
    int.compose(tc, zig_type.st, integerInfo(tc, 64, 0));
    try expectEqual(@as(u8, 1), reprDataOf(library_type).composed);
    try expectEqual(@as(u8, 1), reprDataOf(zig_type).composed);
    try expectEqual(@as(u8, 0), library_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 0), zig_type.st.*.type_has_been_used);

    // An allocation through the slot uses the type.
    _ = c.MVM_repr_alloc_init(tc, library_type);
    _ = test_table.allocate.?(tc, zig_type.st);
    try expectEqual(@as(u8, 1), library_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 1), zig_type.st.*.type_has_been_used);
    // On an STable without REPR data too (`allocate` does not look at it).
    // The STable is a variable here, marked as old so that the object's
    // reference to it meets no write barrier.
    var stub_st = std.mem.zeroes(c.MVMSTable);
    stub_st.header.flags2 = c.MVM_CF_SECOND_GEN;
    stub_st.REPR = test_table;
    stub_st.size = @sizeOf(c.MVMP6int);
    _ = test_table.allocate.?(tc, &stub_st);
    try expectEqual(@as(u8, 1), stub_st.type_has_been_used);
    try expect(stub_st.REPR_data == null);

    // REPR data that was read is composed, and its type used.
    var blob: GrowBuffer = undefined;
    blob.init();
    defer blob.deinit();
    c.MVM_serialization_write_int(tc, &blob.writer, 8);
    c.MVM_serialization_write_int(tc, &blob.writer, 0);
    inline for (.{ test_table, c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int) }) |repr_ops| {
        var one_buffer: OneBuffer = undefined;
        one_buffer.init(blob.written());
        var read_st = std.mem.zeroes(c.MVMSTable);
        repr_ops.*.deserialize_repr_data.?(tc, &read_st, &one_buffer.reader);
        defer repr_ops.*.gc_free_repr_data.?(tc, &read_st);
        try expectEqual(@as(u8, 1), read_st.type_has_been_used);
        try expectEqual(@as(u8, 1), @as(*const ReprData, @ptrCast(@alignCast(read_st.REPR_data.?))).composed);
    }
}

// ---- REPR data and the allocator ---------------------------------------------

test "REPR data is allocated and freed through the REPR's allocator" {
    // Under the testing allocator, which fails the test for a block that is
    // not freed, freed twice or freed with another size.
    const repr_data = TestData.create();
    TestData.destroy(repr_data);

    // gc_free_repr_data frees what the STable holds and clears the pointer:
    // `deserialize_repr_data` fills the block an STable has, so a pointer
    // left in place would be filled after the free (OB44's fix). Only the
    // collector calls it since serialization.c reads the row of a
    // repossessed STable into a second STable.
    var st = std.mem.zeroes(c.MVMSTable);
    st.REPR_data = TestData.create();
    TestHooks.gcFreeReprData(no_tc, &st);
    try expect(st.REPR_data == null);

    // An STable without REPR data: the C's MVM_free(NULL).
    var bare_st = std.mem.zeroes(c.MVMSTable);
    TestHooks.gcFreeReprData(no_tc, &bare_st);
    try expect(bare_st.REPR_data == null);
}

test "type_object_for makes a 64-bit signed type that the VM boxes, composes and reads through the table" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // With no meta-object, as the boot types are made.
    const zig_type: *Object = test_table.type_object_for.?(tc, null);
    const st: *c.MVMSTable = zig_type.st;
    // The REPR data was made by the testing allocator: freed here, before
    // the VM goes (which then finds none to free).
    defer {
        TestHooks.gcFreeReprData(tc, st);
        st.REPR_data = null;
    }
    try expectEqual(@intFromPtr(test_table), @intFromPtr(st.REPR));
    try expectEqual(@intFromPtr(zig_type), @intFromPtr(st.WHAT));
    try expect(st.HOW == null);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), st.size);
    // A type object, not an instance.
    try expect(zig_type.header.flags1 & c.MVM_CF_TYPE_OBJECT != 0);
    // As the library's new type: 64 bits, signed, the spec made.
    try expectSameReprData(reprDataOf(newIntType(tc)), reprDataOf(zig_type));
    try expectEqual(@as(i16, 64), reprDataOf(zig_type).bits);
    try expectEqual(@as(i16, 0), reprDataOf(zig_type).is_unsigned);

    // The VM's own paths reach the Zig functions through the table. A
    // 64-bit box on a twin, because the type composed below may not have an
    // object before its compose (the compose would be refused: area D).
    const wide_type: *Object = test_table.type_object_for.?(tc, null);
    defer {
        TestHooks.gcFreeReprData(tc, wide_type.st);
        wide_type.st.*.REPR_data = null;
    }
    const box = c.MVM_repr_box_int(tc, wide_type, -5);
    try expectEqual(@intFromPtr(wide_type.st), @intFromPtr(box.*.st));
    try expectEqual(@as(i64, -5), c.MVM_repr_get_int(tc, box));
    try expectEqual(bitsOf(-5), c.MVM_repr_get_uint(tc, box));
    c.MVM_repr_compose(tc, zig_type, integerInfo(tc, 16, 1));
    try expectEqual(@as(i16, 16), reprDataOf(zig_type).bits);
    try expectEqual(@as(i16, 1), reprDataOf(zig_type).is_unsigned);
    const spec = st.REPR.*.get_storage_spec.?(tc, st);
    try expectEqual(@as(u16, 16), spec.*.bits);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_UINT64), spec.*.boxed_primitive);
    const narrow_box = c.MVM_repr_box_uint(tc, zig_type, 0x1_fffe);
    try expectEqual(@as(u64, 0xfffe), c.MVM_repr_get_uint(tc, narrow_box));
    try expectEqual(@as(i64, -2), c.MVM_repr_get_int(tc, narrow_box));
    const cloned_box = c.MVM_repr_clone(tc, narrow_box);
    try expectEqual(@as(u64, 0xfffe), c.MVM_repr_get_uint(tc, cloned_box));

    // A meta-object is stored as given.
    const how = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    const type_with_how: *Object = test_table.type_object_for.?(tc, how);
    defer {
        TestHooks.gcFreeReprData(tc, type_with_how.st);
        type_with_how.st.*.REPR_data = null;
    }
    try expectEqual(@intFromPtr(how), @intFromPtr(type_with_how.st.*.HOW));
}

test "deserialize_stable_size reads the type's REPR data, and deserialize_repr_data then fills the same block" {
    // OB44 (traces/llm/bench/cfix-open-bugs.md). serialization.c stubs an
    // STable with `deserialize_stable_size`, the reader standing at the
    // STable's REPR data, and reads the STable itself later, or never.
    // Until this fix a stubbed P6int type had no REPR data and answered
    // 64 bits, so a class laid out from it in between gave an 8-bit
    // attribute eight bytes. Now the stub has the type's width and
    // signedness from the moment it is stubbed, and the later
    // `deserialize_repr_data` stores into the block the stub has.
    //
    // Both tables: the Zig functions over the testing allocator (which
    // fails the test for a block that is leaked or freed twice), and the
    // linked library's.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    var narrow_blob: GrowBuffer = undefined;
    narrow_blob.init();
    defer narrow_blob.deinit();
    c.MVM_serialization_write_int(tc, &narrow_blob.writer, 16);
    c.MVM_serialization_write_int(tc, &narrow_blob.writer, 1);
    const narrow_length: c.MVMint32 = @intCast(narrow_blob.written().len);
    var other_blob: GrowBuffer = undefined;
    other_blob.init();
    defer other_blob.deinit();
    c.MVM_serialization_write_int(tc, &other_blob.writer, 32);
    c.MVM_serialization_write_int(tc, &other_blob.writer, 0);
    const narrow_twin = composedType(tc, 16, true);
    const other_twin = composedType(tc, 32, false);

    inline for (.{ test_table, c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int) }, .{ "the Zig table", "the linked library" }) |repr_ops, table_name| {
        errdefer std.debug.print("{s}\n", .{table_name});
        var stub_st = std.mem.zeroes(c.MVMSTable);
        stub_st.REPR = repr_ops;

        // At stub time: the size, and the REPR data read from where the
        // reader stands (serialization.c restores the reader afterwards).
        var stub_buffer: OneBuffer = undefined;
        stub_buffer.init(narrow_blob.written());
        repr_ops.*.deserialize_stable_size.?(tc, &stub_st, &stub_buffer.reader);
        try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), stub_st.size);
        try expectEqual(narrow_length, stub_buffer.read_offset);
        const stub_block: *const ReprData = @ptrCast(@alignCast(stub_st.REPR_data orelse return error.TestUnexpectedResult));
        try expectSameReprData(reprDataOf(narrow_twin), stub_block);
        // The stub answers its own spec, not the default.
        const stub_spec: *const c.MVMStorageSpec = repr_ops.*.get_storage_spec.?(tc, &stub_st);
        try expectEqual(@intFromPtr(&stub_block.storage_spec), @intFromPtr(stub_spec));
        try expectEqual(@as(u16, 16), stub_spec.bits);
        try expectEqual(@as(u16, 2), stub_spec.@"align");
        try expectEqual(@as(u8, 1), stub_spec.is_unsigned);
        // And counts as composed and as used from then on.
        try expectEqual(@as(u8, 1), stub_block.composed);
        try expectEqual(@as(u8, 1), stub_st.type_has_been_used);

        // An STable that has REPR data is not read a second time at stub
        // time (serialization.c's `stub_stable` can be handed an STable
        // that exists).
        var again_buffer: OneBuffer = undefined;
        again_buffer.init(other_blob.written());
        stub_st.size = 0;
        repr_ops.*.deserialize_stable_size.?(tc, &stub_st, &again_buffer.reader);
        try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), stub_st.size);
        try expectEqual(@as(c.MVMint32, 0), again_buffer.read_offset);
        try expectEqual(@intFromPtr(stub_block), @intFromPtr(stub_st.REPR_data));
        try expectSameReprData(reprDataOf(narrow_twin), stub_block);

        // The STable is read: the same two integers again, into the block
        // the stub has. No second block.
        var read_buffer: OneBuffer = undefined;
        read_buffer.init(narrow_blob.written());
        repr_ops.*.deserialize_repr_data.?(tc, &stub_st, &read_buffer.reader);
        try expectEqual(narrow_length, read_buffer.read_offset);
        try expectEqual(@intFromPtr(stub_block), @intFromPtr(stub_st.REPR_data));
        try expectSameReprData(reprDataOf(narrow_twin), stub_block);
        try expectEqual(@as(u8, 1), stub_block.composed);

        // The block is filled with what was read, not kept as it was: other
        // data read into the same STable lands in the same block.
        var other_buffer: OneBuffer = undefined;
        other_buffer.init(other_blob.written());
        repr_ops.*.deserialize_repr_data.?(tc, &stub_st, &other_buffer.reader);
        try expectEqual(@intFromPtr(stub_block), @intFromPtr(stub_st.REPR_data));
        try expectSameReprData(reprDataOf(other_twin), stub_block);

        // An STable without REPR data, as the second STable is that
        // serialization.c reads the row of a repossessed STable into: after
        // the free the pointer is cleared, the STable answers the default,
        // and `deserialize_repr_data` allocates.
        repr_ops.*.gc_free_repr_data.?(tc, &stub_st);
        try expect(stub_st.REPR_data == null);
        try expectSameSpec(&int.default_storage_spec, repr_ops.*.get_storage_spec.?(tc, &stub_st));
        var repossessed_buffer: OneBuffer = undefined;
        repossessed_buffer.init(narrow_blob.written());
        repr_ops.*.deserialize_repr_data.?(tc, &stub_st, &repossessed_buffer.reader);
        const repossessed_block: *const ReprData = @ptrCast(@alignCast(stub_st.REPR_data orelse return error.TestUnexpectedResult));
        try expectSameReprData(reprDataOf(narrow_twin), repossessed_block);
        repr_ops.*.gc_free_repr_data.?(tc, &stub_st);
        try expect(stub_st.REPR_data == null);
    }
}

// ---- an integer attribute of a P6opaque class ------------------------------------

/// The names of the attributes of a class `opaqueClass` made, by position.
const attribute_names = [_][*:0]const u8{ "$!a0", "$!a1", "$!a2", "$!a3", "$!a4", "$!a5", "$!a6", "$!a7", "$!a8", "$!a9" };

/// The name of the attribute at `attribute_index`, as a string of the VM.
fn attributeName(tc: *c.MVMThreadContext, attribute_index: usize) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, attribute_names[attribute_index]);
}

/// A P6opaque class of the linked library, composed as
/// `nqp::composetype($class, nqp::hash('attribute', nqp::list(nqp::list($class,
/// @attributes, nqp::list()))))` composes one. Its attributes are, in the
/// order of `attribute_widths`, an object reference for a 0 and else a
/// flattened signed P6int type of that many bits. The caller has set the
/// gen2 default.
fn opaqueClass(tc: *c.MVMThreadContext, attribute_widths: []const i64) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const class: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque).*.type_object_for.?(tc, null);
    const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (attribute_widths, 0..) |bits, attribute_index| {
        const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(attributeName(tc, attribute_index)));
        if (bits != 0) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.type, composedType(tc, bits, false));
        c.MVM_repr_push_o(tc, attribute_list, attribute_info);
    }
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, class);
    c.MVM_repr_push_o(tc, class_info, attribute_list);
    c.MVM_repr_push_o(tc, class_info, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray));
    const classes = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, classes, class_info);
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, str_consts.attribute, classes);
    c.MVM_repr_compose(tc, class, info);
    return class;
}

test "P6opaque gives an integer attribute of 1, 2 or 4 bits a byte of its own, inside the object" {
    // P6int stores a value of 1, 2 or 4 bits as one byte (`storedBytes`).
    // P6opaque gave an attribute of such a type `bits / 8` bytes, which is
    // none: the byte was the next attribute's first, or, for the last
    // attribute, the first byte after the object (cfix-open-bugs.md OB28;
    // area E of the ported-bugs interlude). The object's header is 24 bytes
    // and the body starts with one pointer, so the first attribute is at 8
    // in the body; the size is rounded up to a pointer's alignment.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const Layout = struct {
        attribute_widths: []const i64,
        attribute_offsets: []const u16,
        object_size: u32,
    };
    const layouts = [_]Layout{
        // The narrow attribute last, after an attribute that ends on the
        // object's alignment: its byte was the one after the object, and
        // the object grows by a pointer's width (40 before).
        .{ .attribute_widths = &.{ 64, 1 }, .attribute_offsets = &.{ 8, 16 }, .object_size = 48 },
        .{ .attribute_widths = &.{ 64, 2 }, .attribute_offsets = &.{ 8, 16 }, .object_size = 48 },
        .{ .attribute_widths = &.{ 64, 4 }, .attribute_offsets = &.{ 8, 16 }, .object_size = 48 },
        // Alone: 40 where it was 32.
        .{ .attribute_widths = &.{4}, .attribute_offsets = &.{8}, .object_size = 40 },
        // Before a byte: the two shared the byte at 8. The size stays,
        // the bytes come out of the padding.
        .{ .attribute_widths = &.{ 4, 8 }, .attribute_offsets = &.{ 8, 9 }, .object_size = 40 },
        .{ .attribute_widths = &.{ 1, 2, 4, 8 }, .attribute_offsets = &.{ 8, 9, 10, 11 }, .object_size = 40 },
        // The class of the differential program's `opaque.subbyte.*`
        // (with an object where it has a string): 64 before and after.
        .{ .attribute_widths = &.{ 0, 8, 4, 8, 2, 16, 1, 32, 8, 0 }, .attribute_offsets = &.{ 8, 16, 17, 18, 19, 20, 22, 24, 28, 32 }, .object_size = 64 },
        // Nine narrow attributes fill the padding and one byte more.
        .{ .attribute_widths = &.{ 4, 4, 4, 4, 4, 4, 4, 4, 4 }, .attribute_offsets = &.{ 8, 9, 10, 11, 12, 13, 14, 15, 16 }, .object_size = 48 },
        // The controls: classes without a narrow attribute are as they were.
        .{ .attribute_widths = &.{ 64, 8 }, .attribute_offsets = &.{ 8, 16 }, .object_size = 48 },
        .{ .attribute_widths = &.{ 8, 16, 32, 64 }, .attribute_offsets = &.{ 8, 10, 12, 16 }, .object_size = 48 },
        .{ .attribute_widths = &.{ 0, 8, 0 }, .attribute_offsets = &.{ 8, 16, 24 }, .object_size = 56 },
        .{ .attribute_widths = &.{64}, .attribute_offsets = &.{8}, .object_size = 40 },
    };
    const header_size: usize = @sizeOf(c.MVMObject);
    for (layouts, 0..) |layout, layout_index| {
        errdefer std.debug.print("layout {d}: widths {any}\n", .{ layout_index, layout.attribute_widths });
        const class = opaqueClass(tc, layout.attribute_widths);
        const st = class.st;
        const repr_data: *const c.MVMP6opaqueREPRData = @ptrCast(@alignCast(st.*.REPR_data.?));

        // The layout: every attribute where the table says, and the size.
        try expectEqual(layout.attribute_widths.len, @as(usize, repr_data.num_attributes));
        try expectEqualSlices(u16, layout.attribute_offsets, repr_data.attribute_offsets[0..layout.attribute_widths.len]);
        try expectEqual(layout.object_size, st.*.size);
        for (layout.attribute_widths, 0..) |bits, attribute_index| {
            const offset: usize = layout.attribute_offsets[attribute_index];
            const room: usize = if (bits == 0) @sizeOf(?*anyopaque) else storedBytes(bits);
            // What P6int writes lies before the next attribute and inside
            // the object.
            const room_end = if (attribute_index + 1 < layout.attribute_widths.len) layout.attribute_offsets[attribute_index + 1] else st.*.size - header_size;
            try expect(offset + room <= room_end);
            // The two lookups by name and by offset agree with the table;
            // an offset names one attribute only.
            try expectEqual(offset, c.MVM_p6opaque_attr_offset(tc, class, class, attributeName(tc, attribute_index)));
            try expectEqual(@as(u32, @intCast(attribute_index)), c.MVM_p6opaque_offset_to_attr_idx(tc, class, offset));
        }

        // The values: every integer attribute bound to a value of its own
        // through the REPR's own functions, then every one read. (Reached
        // only with the layout above: with an attribute outside the object
        // the binds would write there.) The values fit a signed byte.
        const attr_funcs = &st.*.REPR.*.attr_funcs;
        const object: *Object = c.MVM_repr_alloc_init(tc, class);
        const object_data: *anyopaque = @ptrCast(@as([*]u8, @ptrCast(object)) + header_size);
        for (layout.attribute_widths, 0..) |bits, attribute_index| {
            if (bits == 0) continue;
            const value: c.MVMRegister = .{ .i64 = @intCast(7 * (attribute_index + 1)) };
            attr_funcs.bind_attribute.?(tc, st, object, object_data, class, attributeName(tc, attribute_index), c.MVM_NO_HINT, value, c.MVM_reg_int64);
        }
        for (layout.attribute_widths, 0..) |bits, attribute_index| {
            if (bits == 0) continue;
            var value_read: c.MVMRegister = .{ .i64 = -1 };
            attr_funcs.get_attribute.?(tc, st, object, object_data, class, attributeName(tc, attribute_index), c.MVM_NO_HINT, &value_read, c.MVM_reg_int64);
            try expectEqual(@as(i64, @intCast(7 * (attribute_index + 1))), value_read.i64);
        }
    }
}

/// The attribute list of a class for `MVM_repr_compose`: one hash per width
/// of `attribute_widths` (an object reference for a 0, else a flattened
/// signed P6int type of that many bits), named from `first_attribute_index`
/// on. The caller has set the gen2 default.
fn attributeList(tc: *c.MVMThreadContext, attribute_widths: []const i64, first_attribute_index: usize) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (attribute_widths, 0..) |bits, attribute_index| {
        const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(attributeName(tc, first_attribute_index + attribute_index)));
        if (bits != 0) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.type, composedType(tc, bits, false));
        c.MVM_repr_push_o(tc, attribute_list, attribute_info);
    }
    return attribute_list;
}

/// One entry of the `attribute` list of a compose: the class, its own
/// attributes and its parents (`parent` or none).
fn classInfo(tc: *c.MVMThreadContext, class: *Object, attribute_list: *Object, parent: ?*Object) *Object {
    const boot_types = &tc.instance.*.boot_types;
    const parent_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    if (parent) |parent_class| c.MVM_repr_push_o(tc, parent_list, parent_class);
    const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, class_info, class);
    c.MVM_repr_push_o(tc, class_info, attribute_list);
    c.MVM_repr_push_o(tc, class_info, parent_list);
    return class_info;
}

/// A parent class and a child class of the linked library, composed as a
/// class HOW composes them: the parent from its own attributes, the child
/// from the list of both classes, most derived first, so that the child's
/// objects hold the parent's attributes first and then the child's. The
/// attributes are named by their position in that layout. The caller has
/// set the gen2 default.
const ParentAndChild = struct { parent: *Object, child: *Object };
fn opaqueParentAndChild(tc: *c.MVMThreadContext, parent_widths: []const i64, child_widths: []const i64) ParentAndChild {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const type_object_for = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque).*.type_object_for.?;
    const parent: *Object = type_object_for(tc, null);
    const child: *Object = type_object_for(tc, null);
    const parent_attributes = attributeList(tc, parent_widths, 0);
    const child_attributes = attributeList(tc, child_widths, parent_widths.len);

    const parent_classes = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, parent_classes, classInfo(tc, parent, parent_attributes, null));
    const parent_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, parent_info, str_consts.attribute, parent_classes);
    c.MVM_repr_compose(tc, parent, parent_info);

    const child_classes = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    c.MVM_repr_push_o(tc, child_classes, classInfo(tc, child, child_attributes, parent));
    c.MVM_repr_push_o(tc, child_classes, classInfo(tc, parent, parent_attributes, null));
    const child_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, child_info, str_consts.attribute, child_classes);
    c.MVM_repr_compose(tc, child, child_info);
    return .{ .parent = parent, .child = child };
}

test "P6opaque gives an inherited integer attribute of 1, 2 or 4 bits a byte of its own in the child's objects" {
    // The layout test above composes classes without a parent. A child
    // class lays its parent's attributes out again, first, and its own
    // after them (P6opaque.c, compose, from the end of the class list): a
    // narrow attribute that was the parent's last then has the child's
    // first attribute after it, in the byte it shared before area E's fix,
    // or, for a wider one, in the bytes from its own offset on.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const Layout = struct {
        parent_widths: []const i64,
        child_widths: []const i64,
        /// Of the child's objects: the parent's attributes, then its own.
        attribute_offsets: []const u16,
        parent_size: u32,
        child_size: u32,
    };
    const layouts = [_]Layout{
        // The parent ends in a narrow attribute at the object's alignment
        // and the child adds a byte: the two shared the byte at 16.
        .{ .parent_widths = &.{ 64, 1 }, .child_widths = &.{8}, .attribute_offsets = &.{ 8, 16, 17 }, .parent_size = 48, .child_size = 48 },
        .{ .parent_widths = &.{ 64, 2 }, .child_widths = &.{8}, .attribute_offsets = &.{ 8, 16, 17 }, .parent_size = 48, .child_size = 48 },
        .{ .parent_widths = &.{ 64, 4 }, .child_widths = &.{8}, .attribute_offsets = &.{ 8, 16, 17 }, .parent_size = 48, .child_size = 48 },
        // The child adds 64 bits: they began at the narrow attribute's
        // offset (the child's objects had 48 bytes; 56 now).
        .{ .parent_widths = &.{ 64, 1 }, .child_widths = &.{64}, .attribute_offsets = &.{ 8, 16, 24 }, .parent_size = 48, .child_size = 56 },
        .{ .parent_widths = &.{ 64, 2 }, .child_widths = &.{64}, .attribute_offsets = &.{ 8, 16, 24 }, .parent_size = 48, .child_size = 56 },
        .{ .parent_widths = &.{ 64, 4 }, .child_widths = &.{64}, .attribute_offsets = &.{ 8, 16, 24 }, .parent_size = 48, .child_size = 56 },
        // A narrow parent and narrow attributes of the child's own, the
        // last of them the object's last.
        .{ .parent_widths = &.{4}, .child_widths = &.{ 2, 1 }, .attribute_offsets = &.{ 8, 9, 10 }, .parent_size = 40, .child_size = 40 },
        .{ .parent_widths = &.{ 64, 4 }, .child_widths = &.{ 0, 1 }, .attribute_offsets = &.{ 8, 16, 24, 32 }, .parent_size = 48, .child_size = 64 },
        // A child without attributes of its own: the parent's layout.
        .{ .parent_widths = &.{ 64, 1 }, .child_widths = &.{}, .attribute_offsets = &.{ 8, 16 }, .parent_size = 48, .child_size = 48 },
        // The control: no narrow attribute, as it was.
        .{ .parent_widths = &.{ 64, 8 }, .child_widths = &.{64}, .attribute_offsets = &.{ 8, 16, 24 }, .parent_size = 48, .child_size = 56 },
    };
    const header_size: usize = @sizeOf(c.MVMObject);
    for (layouts, 0..) |layout, layout_index| {
        errdefer std.debug.print("layout {d}: parent widths {any}, child widths {any}\n", .{ layout_index, layout.parent_widths, layout.child_widths });
        const classes = opaqueParentAndChild(tc, layout.parent_widths, layout.child_widths);
        const st = classes.child.st;
        const repr_data: *const c.MVMP6opaqueREPRData = @ptrCast(@alignCast(st.*.REPR_data.?));
        const attribute_count = layout.parent_widths.len + layout.child_widths.len;

        // The layout of the child's objects, and the two sizes.
        try expectEqual(attribute_count, @as(usize, repr_data.num_attributes));
        try expectEqualSlices(u16, layout.attribute_offsets, repr_data.attribute_offsets[0..attribute_count]);
        try expectEqual(layout.parent_size, classes.parent.st.*.size);
        try expectEqual(layout.child_size, st.*.size);
        for (0..attribute_count) |attribute_index| {
            const inherited = attribute_index < layout.parent_widths.len;
            const bits = if (inherited) layout.parent_widths[attribute_index] else layout.child_widths[attribute_index - layout.parent_widths.len];
            const class_handle = if (inherited) classes.parent else classes.child;
            const offset: usize = layout.attribute_offsets[attribute_index];
            const room: usize = if (bits == 0) @sizeOf(?*anyopaque) else storedBytes(bits);
            // What P6int writes lies before the next attribute and inside
            // the object, also where the next attribute is another class's.
            const room_end = if (attribute_index + 1 < attribute_count) layout.attribute_offsets[attribute_index + 1] else st.*.size - header_size;
            try expect(offset + room <= room_end);
            // The lookups by name (with the class that declares the
            // attribute) and by offset agree with the table.
            try expectEqual(offset, c.MVM_p6opaque_attr_offset(tc, classes.child, class_handle, attributeName(tc, attribute_index)));
            try expectEqual(@as(u32, @intCast(attribute_index)), c.MVM_p6opaque_offset_to_attr_idx(tc, classes.child, offset));
        }

        // The values: every integer attribute of a child object bound to a
        // value of its own, the child's before the parent's and then the
        // other way round, so that a store into a shared byte shows in
        // either order; then every one read.
        const attr_funcs = &st.*.REPR.*.attr_funcs;
        const object: *Object = c.MVM_repr_alloc_init(tc, classes.child);
        const object_data: *anyopaque = @ptrCast(@as([*]u8, @ptrCast(object)) + header_size);
        for ([_]bool{ true, false }) |descending| {
            for (0..attribute_count) |step| {
                const attribute_index = if (descending) attribute_count - 1 - step else step;
                const inherited = attribute_index < layout.parent_widths.len;
                const bits = if (inherited) layout.parent_widths[attribute_index] else layout.child_widths[attribute_index - layout.parent_widths.len];
                if (bits == 0) continue;
                const value: c.MVMRegister = .{ .i64 = @intCast(7 * (attribute_index + 1)) };
                attr_funcs.bind_attribute.?(tc, st, object, object_data, if (inherited) classes.parent else classes.child, attributeName(tc, attribute_index), c.MVM_NO_HINT, value, c.MVM_reg_int64);
            }
            for (0..attribute_count) |attribute_index| {
                const inherited = attribute_index < layout.parent_widths.len;
                const bits = if (inherited) layout.parent_widths[attribute_index] else layout.child_widths[attribute_index - layout.parent_widths.len];
                if (bits == 0) continue;
                var value_read: c.MVMRegister = .{ .i64 = -1 };
                attr_funcs.get_attribute.?(tc, st, object, object_data, if (inherited) classes.parent else classes.child, attributeName(tc, attribute_index), c.MVM_NO_HINT, &value_read, c.MVM_reg_int64);
                try expectEqual(@as(i64, @intCast(7 * (attribute_index + 1))), value_read.i64);
            }
        }
    }
}

// ---- serialization -----------------------------------------------------------

test "a box is serialized as the library serializes it and read back into the width" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for (legal_bits) |bits| {
        for ([_]bool{ false, true }) |unsigned| {
            const int_type = composedType(tc, bits, unsigned);
            const st = int_type.st;
            const stored = storedBytes(bits);
            for (edge_values) |value| {
                errdefer std.debug.print("bits => {d}, unsigned => {}, value 0x{x}\n", .{ bits, unsigned, value });
                const source_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
                set_uint(tc, st, source_box, bodyOf(source_box), value);

                // The signed read of the width is what is written, for an
                // unsigned type too (D2), with a NULL root (C7).
                var zig_written: GrowBuffer = undefined;
                zig_written.init();
                defer zig_written.deinit();
                var library_written: GrowBuffer = undefined;
                library_written.init();
                defer library_written.deinit();
                var expected_written: GrowBuffer = undefined;
                expected_written.init();
                defer expected_written.deinit();
                int.serialize(tc, st, bodyOf(source_box), &zig_written.writer);
                st.*.REPR.*.serialize.?(tc, st, bodyOf(source_box), &library_written.writer);
                c.MVM_serialization_write_int(tc, &expected_written.writer, signedRead(value, stored));
                try expectEqualSlices(u8, expected_written.written(), zig_written.written());
                try expectEqualSlices(u8, library_written.written(), zig_written.written());

                // Read back into a new box and into a window: the width's
                // bytes, the reader moved past the whole number.
                var one_buffer: OneBuffer = undefined;
                one_buffer.init(zig_written.written());
                const read_box: *Object = c.MVM_repr_alloc_init(tc, int_type);
                int.deserialize(tc, st, read_box, bodyOf(read_box), &one_buffer.reader);
                try expectEqual(@as(c.MVMint32, @intCast(zig_written.written().len)), one_buffer.read_offset);
                try expectEqualSlices(u8, bodyBytes(source_box), bodyBytes(read_box));

                one_buffer.init(zig_written.written());
                var window_buffer: [24]u8 = @splat(marker);
                var expected_buffer: [24]u8 = @splat(marker);
                @memcpy(expected_buffer[7..][0..stored], storedImage(value, stored)[0..stored]);
                int.deserialize(tc, st, null, &window_buffer[7], &one_buffer.reader);
                try expectEqualSlices(u8, &expected_buffer, &window_buffer);
            }
        }
    }
}

test "REPR data is serialized as the library serializes it and deserialized into the same data" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for (legal_bits) |bits| {
        // 256 and -1: unsigned, stored and written as 1.
        for ([_]?i64{ null, 1, 256, -1 }) |unsigned| {
            errdefer std.debug.print("bits => {d}, unsigned => {?d}\n", .{ bits, unsigned });
            const int_type = newIntType(tc);
            composeInteger(tc, int_type, bits, unsigned);
            const st = int_type.st;

            var zig_written: GrowBuffer = undefined;
            zig_written.init();
            defer zig_written.deinit();
            var library_written: GrowBuffer = undefined;
            library_written.init();
            defer library_written.deinit();
            int.serializeReprData(tc, st, &zig_written.writer);
            st.*.REPR.*.serialize_repr_data.?(tc, st, &library_written.writer);
            try expectEqualSlices(u8, library_written.written(), zig_written.written());

            // Into an STable that has none yet, as the deserializer finds
            // it; the data comes from the REPR's allocator and goes back.
            var one_buffer: OneBuffer = undefined;
            one_buffer.init(zig_written.written());
            var read_st = std.mem.zeroes(c.MVMSTable);
            TestHooks.deserializeReprData(tc, &read_st, &one_buffer.reader);
            defer TestHooks.gcFreeReprData(tc, &read_st);
            try expectEqual(@as(c.MVMint32, @intCast(zig_written.written().len)), one_buffer.read_offset);
            const read_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data.?));
            try expectSameReprData(reprDataOf(int_type), read_repr_data);
        }
    }
}

test "deserialize_repr_data reads the seven widths, and `unsigned` as 0 or 1" {
    // Area A applied to the deserializer: the two integers are read into
    // 64-bit locals and checked there; any `unsigned` that is not 0 is read
    // as 1. No build writes another value than 0 or 1 (`serialize_repr_data`
    // writes what compose stored), so the others are written by hand.
    // Before, both went into 16-bit fields first (p6-differences.md D14):
    // 65536 was signed and 256 was unsigned with a spec that said signed.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const library_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int);

    for (legal_bits) |written_bits| {
        for ([_]i64{ 0, 1, 2, 256, -1, 32768, 65536, 65537, 0x1_0000_0000 }) |written_unsigned| {
            errdefer std.debug.print("bits written as {d}, unsigned as {d}\n", .{ written_bits, written_unsigned });
            var blob: GrowBuffer = undefined;
            blob.init();
            defer blob.deinit();
            c.MVM_serialization_write_int(tc, &blob.writer, written_bits);
            c.MVM_serialization_write_int(tc, &blob.writer, written_unsigned);
            const expected_unsigned: i16 = @intFromBool(written_unsigned != 0);

            // The Zig function, through the table's slot, over the testing
            // allocator.
            var zig_buffer: OneBuffer = undefined;
            zig_buffer.init(blob.written());
            var zig_st = std.mem.zeroes(c.MVMSTable);
            test_table.deserialize_repr_data.?(tc, &zig_st, &zig_buffer.reader);
            defer test_table.gc_free_repr_data.?(tc, &zig_st);
            try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), zig_buffer.read_offset);
            const zig_repr_data: *const ReprData = @ptrCast(@alignCast(zig_st.REPR_data.?));
            try expectEqual(@as(i16, @intCast(written_bits)), zig_repr_data.bits);
            try expectEqual(expected_unsigned, zig_repr_data.is_unsigned);
            try expectEqual(@as(u16, @intCast(written_bits)), zig_repr_data.storage_spec.bits);
            try expectEqual(@as(u8, @intCast(expected_unsigned)), zig_repr_data.storage_spec.is_unsigned);
            try expectEqual(@as(u16, if (written_unsigned != 0) c.MVM_STORAGE_SPEC_BP_UINT64 else c.MVM_STORAGE_SPEC_BP_INT), zig_repr_data.storage_spec.boxed_primitive);

            // The linked library's function on the same bytes; what it
            // allocated goes back through its own `gc_free_repr_data`.
            var library_buffer: OneBuffer = undefined;
            library_buffer.init(blob.written());
            var library_st = std.mem.zeroes(c.MVMSTable);
            library_ops.*.deserialize_repr_data.?(tc, &library_st, &library_buffer.reader);
            defer library_ops.*.gc_free_repr_data.?(tc, &library_st);
            try expectEqual(zig_buffer.read_offset, library_buffer.read_offset);
            const library_repr_data: *const ReprData = @ptrCast(@alignCast(library_st.REPR_data.?));
            try expectSameReprData(library_repr_data, zig_repr_data);
        }
    }
}

/// An allocator source that counts: the deserializer's tests in the child
/// print how many blocks the function asked for before it threw.
const CountingSource = struct {
    var counting_allocator: std.testing.FailingAllocator = .init(std.heap.page_allocator, .{});
    pub fn get() std.mem.Allocator {
        return counting_allocator.allocator();
    }
};
const counting_table: *const c.MVMREPROps = &int.Repr(CountingSource).table;

/// The STable a child deserializes REPR data into, and the reader's three
/// cursors (the reader itself is `MVM_calloc`ed: a read past the end frees
/// it, serialization.c `fail_deserialize`).
var child_st: c.MVMSTable = std.mem.zeroes(c.MVMSTable);
var child_read_buffer: [*c]u8 = null;
var child_read_offset: c.MVMint32 = 0;
var child_read_end: [*c]u8 = null;

fn reportChildStable() void {
    childPrint("allocations={d}\n", .{CountingSource.counting_allocator.allocations});
    childPrint("size={d}\n", .{child_st.size});
    reportWatchedType();
}

/// Which of the table's slots a child calls on the blob:
/// `deserialize_repr_data`; `deserialize_stable_size` (the stub-time
/// read); or the second and then, on the same bytes, the first, as
/// serialization.c does for an STable it stubs and later reads.
const ReadSlot = enum { repr_data, stable_size, stable_size_then_repr_data };

/// What a child does with the STable after `deserialize_repr_data`
/// returned.
const AfterRead = enum { nothing, compose_32_signed, compose_16_unsigned };

/// In a child: the integers of `written` serialized into a blob (none, one
/// or two: a blob that ends early makes the read throw), and `side`'s
/// `read_slot` on it, into a zeroed STable; then `after_read`, by `side`'s
/// compose. The Zig side runs over `CountingSource`.
fn deserializeInChild(tc: *c.MVMThreadContext, side: Side, read_slot: ReadSlot, written: []const i64, after_read: AfterRead) void {
    const repr_ops: *const c.MVMREPROps = switch (side) {
        .zig => counting_table,
        .library => c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int),
    };
    var blob: GrowBuffer = undefined;
    blob.init();
    for (written) |written_integer| c.MVM_serialization_write_int(tc, &blob.writer, written_integer);
    child_read_buffer = blob.written().ptr;
    child_read_end = blob.written().ptr + blob.written().len;
    const reader: *c.MVMSerializationReader = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMSerializationReader))));
    reader.cur_read_buffer = &child_read_buffer;
    reader.cur_read_offset = &child_read_offset;
    reader.cur_read_end = &child_read_end;
    child_st.REPR = repr_ops;
    watched_st = &child_st;
    // As the deserializer runs it (serialization.c enters the gen2 default
    // before it reads, and `fail_deserialize` leaves it).
    c.MVM_gc_allocate_gen2_default_set(tc);
    child_exit_report = &reportChildStable;
    switch (read_slot) {
        .repr_data => repr_ops.deserialize_repr_data.?(tc, &child_st, reader),
        .stable_size => repr_ops.deserialize_stable_size.?(tc, &child_st, reader),
        .stable_size_then_repr_data => {
            repr_ops.deserialize_stable_size.?(tc, &child_st, reader);
            child_read_offset = 0;
            repr_ops.deserialize_repr_data.?(tc, &child_st, reader);
        },
    }
    childPrint("read\n", .{});
    switch (after_read) {
        .nothing => {},
        .compose_32_signed => repr_ops.compose.?(tc, &child_st, integerInfo(tc, 32, 0)),
        .compose_16_unsigned => repr_ops.compose.?(tc, &child_st, integerInfo(tc, 16, 1)),
    }
}

test "deserialize_repr_data checks what it read before it allocates, and a type it read is composed and used" {
    // Area A (the width as the 64-bit number that was written, in the
    // check and in the message), area C (OB36: the reads and the check
    // come before the allocation, so a read past the blob's end or a
    // refused width leaves no block behind; the Zig side counts the
    // blocks) and area D (a type read from a blob counts as composed and
    // as used: the blob may hold objects of it; being composed, it is
    // refused with the text for a composed type).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const past_the_end = "Read past end of serialization data buffer";
    const Row = struct { written: []const i64, after_read: AfterRead = .nothing, message: ?[]const u8, allocations: usize, state: []const u8 };
    const rows = [_]Row{
        // A refused width.
        .{ .written = &.{ 0, 0 }, .message = "MVMP6int: Unsupported int size (0bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ 3, 1 }, .message = "MVMP6int: Unsupported int size (3bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ -1, 0 }, .message = "MVMP6int: Unsupported int size (-1bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ 65536 + 16, 1 }, .message = "MVMP6int: Unsupported int size (65552bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ 0x1_0000_0001, 0 }, .message = "MVMP6int: Unsupported int size (4294967297bit)", .allocations = 0, .state = "state: no REPR data\n" },
        // A blob that ends before the width, and before the signedness.
        .{ .written = &.{}, .message = past_the_end, .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{16}, .message = past_the_end, .allocations = 0, .state = "state: no REPR data\n" },
        // Read; then composed to something else, and to what it is.
        .{ .written = &.{ 16, 1 }, .message = null, .allocations = 1, .state = state_16_unsigned },
        .{ .written = &.{ 16, 1 }, .after_read = .compose_32_signed, .message = "MVMP6int: Type <anon> is already composed with another width or signedness", .allocations = 1, .state = state_16_unsigned },
        .{ .written = &.{ 16, 7 }, .after_read = .compose_16_unsigned, .message = null, .allocations = 1, .state = state_16_unsigned },
        .{ .written = &.{ 64, 0 }, .after_read = .compose_32_signed, .message = "MVMP6int: Type <anon> is already composed with another width or signedness", .allocations = 1, .state = state_fresh },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(deserializeInChild, .{ tc, side, .repr_data, row.written, row.after_read });
            if (row.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(row.state);
            if (side == .zig) {
                var allocations_buffer: [32]u8 = undefined;
                try result.expectHas(std.fmt.bufPrint(&allocations_buffer, "allocations={d}\n", .{row.allocations}) catch unreachable);
            }
        }
    }
}

test "deserialize_stable_size checks what it reads as deserialize_repr_data does, and the two make one block" {
    // OB44's fix: the stub-time read is the read of `deserialize_repr_data`
    // (one function for both), so it throws the same messages for a width
    // no type can have and for data that ends early, after the size is set
    // and before anything is allocated: the STable is left without REPR
    // data, as a stub was before the fix. A stub that was read counts as
    // composed and as used, and when the STable is read afterwards there
    // is still one block (the Zig side counts them).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const past_the_end = "Read past end of serialization data buffer";
    const size_is_set = "size=32\n";
    const refusal = "MVMP6int: Type <anon> is already composed with another width or signedness";
    const Row = struct { read_slot: ReadSlot = .stable_size, written: []const i64, after_read: AfterRead = .nothing, message: ?[]const u8, allocations: usize, state: []const u8 };
    const rows = [_]Row{
        // A refused width, at stub time.
        .{ .written = &.{ 0, 0 }, .message = "MVMP6int: Unsupported int size (0bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ 3, 1 }, .message = "MVMP6int: Unsupported int size (3bit)", .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{ 65536 + 16, 1 }, .message = "MVMP6int: Unsupported int size (65552bit)", .allocations = 0, .state = "state: no REPR data\n" },
        // A blob that ends before the width, and before the signedness.
        .{ .written = &.{}, .message = past_the_end, .allocations = 0, .state = "state: no REPR data\n" },
        .{ .written = &.{16}, .message = past_the_end, .allocations = 0, .state = "state: no REPR data\n" },
        // Stubbed; then composed to something else, and to what it is.
        .{ .written = &.{ 16, 1 }, .message = null, .allocations = 1, .state = state_16_unsigned },
        .{ .written = &.{ 16, 1 }, .after_read = .compose_32_signed, .message = refusal, .allocations = 1, .state = state_16_unsigned },
        .{ .written = &.{ 16, 7 }, .after_read = .compose_16_unsigned, .message = null, .allocations = 1, .state = state_16_unsigned },
        // Stubbed and then read: one block.
        .{ .read_slot = .stable_size_then_repr_data, .written = &.{ 16, 1 }, .message = null, .allocations = 1, .state = state_16_unsigned },
        .{ .read_slot = .stable_size_then_repr_data, .written = &.{ 16, 1 }, .after_read = .compose_32_signed, .message = refusal, .allocations = 1, .state = state_16_unsigned },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(deserializeInChild, .{ tc, side, row.read_slot, row.written, row.after_read });
            if (row.message) |message| try result.expectThrew(message) else try result.expectReturned();
            try result.expectHas(row.state);
            try result.expectHas(size_is_set);
            if (side == .zig) {
                var allocations_buffer: [32]u8 = undefined;
                try result.expectHas(std.fmt.bufPrint(&allocations_buffer, "allocations={d}\n", .{row.allocations}) catch unreachable);
            }
        }
    }
}

test "the table's three deserialize slots hold the functions of their names" {
    // `deserialize_stable_size` and `deserialize_repr_data` have one
    // function type, so the compiler does not notice the two swapped in the
    // declaration (`int.Repr`, which reprs/P6int.zig ships over the VM's
    // allocator). Each slot is called here through the table built from
    // that declaration, on one blob: REPR data (16 bits, unsigned), then a
    // box's value.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    var blob: GrowBuffer = undefined;
    blob.init();
    defer blob.deinit();
    c.MVM_serialization_write_int(tc, &blob.writer, 16);
    c.MVM_serialization_write_int(tc, &blob.writer, 1);
    const repr_data_length: c.MVMint32 = @intCast(blob.written().len);
    c.MVM_serialization_write_int(tc, &blob.writer, -2);
    var one_buffer: OneBuffer = undefined;
    one_buffer.init(blob.written());

    // deserialize_stable_size: the size, and the REPR data of an STable
    // that has none; it reads the two integers.
    var read_st = std.mem.zeroes(c.MVMSTable);
    test_table.deserialize_stable_size.?(tc, &read_st, &one_buffer.reader);
    defer test_table.gc_free_repr_data.?(tc, &read_st);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const twin_type = composedType(tc, 16, true);
    const stub_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data orelse return error.TestUnexpectedResult));
    try expectSameReprData(reprDataOf(twin_type), stub_repr_data);

    // deserialize_repr_data: the REPR data and not the size; it reads the
    // two integers, here again from the blob's start, as serialization.c
    // comes back to them when it reads a stubbed STable.
    read_st.size = 0;
    one_buffer.read_offset = 0;
    test_table.deserialize_repr_data.?(tc, &read_st, &one_buffer.reader);
    try expectEqual(@as(c.MVMuint32, 0), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const read_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data.?));
    try expectEqual(@intFromPtr(stub_repr_data), @intFromPtr(read_repr_data));
    try expectSameReprData(reprDataOf(twin_type), read_repr_data);

    // deserialize: the value into a box of the type just read, narrowed to
    // its 16 bits; it reads the third integer.
    const read_box: *Object = c.MVM_repr_alloc_init(tc, twin_type);
    test_table.deserialize.?(tc, &read_st, read_box, bodyOf(read_box), &one_buffer.reader);
    try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), one_buffer.read_offset);
    try expectEqualSlices(u8, &.{ 0xfe, 0xff, 0, 0, 0, 0, 0, 0 }, bodyBytes(read_box));
}
