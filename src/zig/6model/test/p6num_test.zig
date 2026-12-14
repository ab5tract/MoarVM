//! Tests of the P6num REPR (`reprs/p6/num.zig` over `reprs/p6/shared.zig`)
//! on a booted VM.
//!
//! The types are made and composed by the linked library (`type_object_for`,
//! `MVM_repr_compose`), whose P6num is the C file or, when `-Dzig-reprs`
//! selects it, the Zig one. The Zig functions are called directly on those
//! types, on boxes of them and on windows inside byte buffers (a native
//! value inside another object's body), and each result is held to two
//! things: a model written out here (`edge_values`: for each num64 the bits
//! a num32 holds of it and the num64 that reads back), and the linked
//! library's function on a twin. In a build whose P6num is C the second is
//! the C against the Zig, case by case. Nums are compared as their bits, so
//! NaN payloads and the sign of a zero count.
//!
//! `TestRepr` is `num.Repr` over `std.testing.allocator`: the declaration
//! reprs/P6num.zig ships (there over the VM's allocator) and the table
//! `repr.Ops` builds from it. So the paths that allocate and free REPR data
//! are checked for leaks, the table is compared with the C table's recorded
//! dump in every build, and a slot filled with the wrong function fails
//! here (the tests call the slots through `test_table`).
//!
//! In-process only paths that do not throw are tested (a throw longjmps out
//! of the test); a path that throws runs in a forked child (`childRun` of
//! p6int_test.zig), which prints what the throw left and whose output the
//! test reads. Of the specializer hook one thing is tested here, on an
//! instruction made by hand: that it lowers an unbox and leaves the decont
//! of a container type. The rest of it the differential programs of
//! tools/bench/repr hold with their spesh census, instruction for
//! instruction, and traces/llm/bench/ob-repro/PB-D-fast-emission.nqp the
//! mark it leaves on a type whose fast allocation it emits.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const shared = @import("../reprs/p6/shared.zig");
const num = @import("../reprs/p6/num.zig");
const support = @import("p6_support.zig");
const int_test = @import("p6int_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

const Object = c.MVMObject;
const ReprData = c.MVMP6numREPRData;

const no_tc = support.no_tc;
const TestSource = support.TestSource;
const expectSameSpec = support.expectSameSpec;
const marker = support.marker;
const window_offsets = support.window_offsets;
const OneBuffer = support.OneBuffer;
const GrowBuffer = support.GrowBuffer;
const childRun = int_test.childRun;
const childPrint = int_test.childPrint;
const Side = int_test.Side;
const both_sides = int_test.both_sides;

/// The REPR as reprs/P6num.zig ships it, with the testing allocator in
/// place of the VM's: one declaration (`num.Repr`), two allocators.
const TestRepr = num.Repr(TestSource);
const TestHooks = TestRepr.Hooks;
const TestData = shared.ReprDataStore(TestSource, ReprData);
const test_table: *const c.MVMREPROps = &TestRepr.table;

// ---- helpers ---------------------------------------------------------------

/// The linked library's P6num table.
fn libraryOps(tc: *c.MVMThreadContext) *const c.MVMREPROps {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6num);
}

/// A new P6num type from the linked library, as `nqp::newtype(nqp::null(),
/// 'P6num')` makes one: 64 bits until composed.
fn newNumType(tc: *c.MVMThreadContext) *Object {
    return libraryOps(tc).type_object_for.?(tc, null);
}

/// The hash `{ float => { bits => B } }`, the inner key only when given.
/// The caller has set the gen2 default, so nothing made here moves.
fn floatInfo(tc: *c.MVMThreadContext, bits: ?i64) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const float_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    if (bits) |bits_value|
        c.MVM_repr_bind_key_o(tc, float_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits_value));
    c.MVM_repr_bind_key_o(tc, info, str_consts.float_str, float_info);
    return info;
}

/// A type of the linked library composed with `bits`. Only for widths the
/// REPR accepts (32, 64 and what narrows or translates to them): a refused
/// width throws.
fn composedType(tc: *c.MVMThreadContext, bits: i64) *Object {
    const num_type = newNumType(tc);
    c.MVM_repr_compose(tc, num_type, floatInfo(tc, bits));
    return num_type;
}

/// The linked library's storage spec of `num_type`.
fn storageSpecOf(tc: *c.MVMThreadContext, num_type: *Object) *const c.MVMStorageSpec {
    return num_type.st.*.REPR.*.get_storage_spec.?(tc, num_type.st);
}

fn reprDataOf(num_type: *Object) *ReprData {
    return @ptrCast(@alignCast(num_type.st.*.REPR_data));
}

/// The body of a box, as the functions' `data`, and as its eight bytes.
fn bodyOf(box: *Object) *c.MVMP6numBody {
    return &@as(*c.MVMP6num, @ptrCast(@alignCast(box))).body;
}
fn bodyBytes(box: *Object) *[@sizeOf(c.MVMP6numBody)]u8 {
    return @ptrCast(bodyOf(box));
}

/// Two REPR data blocks hold the same width and spec.
fn expectSameReprData(want: *const ReprData, got: *const ReprData) !void {
    try expectEqual(want.bits, got.bits);
    try expectSameSpec(&want.storage_spec, &got.storage_spec);
}

fn numOf(bits: u64) f64 {
    return @bitCast(bits);
}
fn bitsOf(value: f64) u64 {
    return @bitCast(value);
}

// ---- the model -------------------------------------------------------------

/// How many bytes a type stores whose REPR data says `bits`: 4 for 32 and
/// 8 for 64, the two widths a type can have.
fn storedBytes(bits: i64) usize {
    return if (bits == 32) 4 else 8;
}

/// One num64 (as its bits), the bits of the num32 a 32-bit type stores for
/// it (the C's `(MVMnum32)value`: rounded to nearest, ties to even) and the
/// bits of the num64 that reads back from that num32. A 64-bit type stores
/// and reads back the value itself. Written out by hand, not computed with
/// the conversion under test.
const Edge = struct { value: u64, stored32: u32, read32: u64 };

/// The values at the edges of a float: the zeros, the infinities, NaNs with
/// their payloads, the largest num32 and its neighbours, values a num32
/// rounds, and the denormals of both widths.
const edge_values = [_]Edge{
    // Zero and negative zero.
    .{ .value = 0x0000_0000_0000_0000, .stored32 = 0x0000_0000, .read32 = 0x0000_0000_0000_0000 },
    .{ .value = 0x8000_0000_0000_0000, .stored32 = 0x8000_0000, .read32 = 0x8000_0000_0000_0000 },
    // 1, -1.5: exact in both widths.
    .{ .value = 0x3ff0_0000_0000_0000, .stored32 = 0x3f80_0000, .read32 = 0x3ff0_0000_0000_0000 },
    .{ .value = 0xbff8_0000_0000_0000, .stored32 = 0xbfc0_0000, .read32 = 0xbff8_0000_0000_0000 },
    // 0.1, pi, 1/3, -1/3: a num32 rounds them.
    .{ .value = 0x3fb9_9999_9999_999a, .stored32 = 0x3dcc_cccd, .read32 = 0x3fb9_9999_a000_0000 },
    .{ .value = 0x4009_21fb_5444_2d18, .stored32 = 0x4049_0fdb, .read32 = 0x4009_21fb_6000_0000 },
    .{ .value = 0x3fd5_5555_5555_5555, .stored32 = 0x3eaa_aaab, .read32 = 0x3fd5_5555_6000_0000 },
    .{ .value = 0xbfd5_5555_5555_5555, .stored32 = 0xbeaa_aaab, .read32 = 0xbfd5_5555_6000_0000 },
    // 16777217 = 2**24 + 1, the first integer a num32 cannot hold (a tie:
    // to even, down).
    .{ .value = 0x4170_0000_1000_0000, .stored32 = 0x4b80_0000, .read32 = 0x4170_0000_0000_0000 },
    // The infinities.
    .{ .value = 0x7ff0_0000_0000_0000, .stored32 = 0x7f80_0000, .read32 = 0x7ff0_0000_0000_0000 },
    .{ .value = 0xfff0_0000_0000_0000, .stored32 = 0xff80_0000, .read32 = 0xfff0_0000_0000_0000 },
    // The largest num32; one num64 step above it (rounds back down); half a
    // num32 step above it less one num64 step (down); exactly half a step
    // above it (a tie: to even, which is the infinity).
    .{ .value = 0x47ef_ffff_e000_0000, .stored32 = 0x7f7f_ffff, .read32 = 0x47ef_ffff_e000_0000 },
    .{ .value = 0x47ef_ffff_e000_0001, .stored32 = 0x7f7f_ffff, .read32 = 0x47ef_ffff_e000_0000 },
    .{ .value = 0x47ef_ffff_efff_ffff, .stored32 = 0x7f7f_ffff, .read32 = 0x47ef_ffff_e000_0000 },
    .{ .value = 0x47ef_ffff_f000_0000, .stored32 = 0x7f80_0000, .read32 = 0x7ff0_0000_0000_0000 },
    // 1e300 and the largest num64, positive and negative: infinities in 32
    // bits.
    .{ .value = 0x7e37_e43c_8800_759c, .stored32 = 0x7f80_0000, .read32 = 0x7ff0_0000_0000_0000 },
    .{ .value = 0x7fef_ffff_ffff_ffff, .stored32 = 0x7f80_0000, .read32 = 0x7ff0_0000_0000_0000 },
    .{ .value = 0xffef_ffff_ffff_ffff, .stored32 = 0xff80_0000, .read32 = 0xfff0_0000_0000_0000 },
    // The smallest normal num32; the smallest num32 denormal (2**-149);
    // half of it (a tie: to even, zero); one num64 step above half (up); a
    // quarter of it (zero).
    .{ .value = 0x3810_0000_0000_0000, .stored32 = 0x0080_0000, .read32 = 0x3810_0000_0000_0000 },
    .{ .value = 0x36a0_0000_0000_0000, .stored32 = 0x0000_0001, .read32 = 0x36a0_0000_0000_0000 },
    .{ .value = 0x3690_0000_0000_0000, .stored32 = 0x0000_0000, .read32 = 0x0000_0000_0000_0000 },
    .{ .value = 0x3690_0000_0000_0001, .stored32 = 0x0000_0001, .read32 = 0x36a0_0000_0000_0000 },
    .{ .value = 0x3680_0000_0000_0000, .stored32 = 0x0000_0000, .read32 = 0x0000_0000_0000_0000 },
    // The smallest num64 denormal, positive and negative: zeros with the
    // sign kept.
    .{ .value = 0x0000_0000_0000_0001, .stored32 = 0x0000_0000, .read32 = 0x0000_0000_0000_0000 },
    .{ .value = 0x8000_0000_0000_0001, .stored32 = 0x8000_0000, .read32 = 0x8000_0000_0000_0000 },
    // NaNs. A quiet NaN, positive and negative; one whose payload is in the
    // bits a num32 keeps (the top 22 of the 51) and below them; one whose
    // payload is only in the bits a num32 drops. A signaling NaN is made
    // quiet by the conversion (its payload's top bits kept), in both
    // directions.
    .{ .value = 0x7ff8_0000_0000_0000, .stored32 = 0x7fc0_0000, .read32 = 0x7ff8_0000_0000_0000 },
    .{ .value = 0xfff8_0000_0000_0000, .stored32 = 0xffc0_0000, .read32 = 0xfff8_0000_0000_0000 },
    .{ .value = 0x7ff8_1234_5000_0000, .stored32 = 0x7fc0_91a2, .read32 = 0x7ff8_1234_4000_0000 },
    .{ .value = 0x7ff8_0000_0000_0001, .stored32 = 0x7fc0_0000, .read32 = 0x7ff8_0000_0000_0000 },
    .{ .value = 0x7ff0_0000_0000_0001, .stored32 = 0x7fc0_0000, .read32 = 0x7ff8_0000_0000_0000 },
    .{ .value = 0x7ff4_0000_0000_0000, .stored32 = 0x7fe0_0000, .read32 = 0x7ffc_0000_0000_0000 },
};

/// The bytes a store of `edge` into `stored` bytes writes.
fn storedImage(edge: Edge, stored: usize) [8]u8 {
    var image: [8]u8 = @splat(0);
    if (stored == 4) image[0..4].* = std.mem.toBytes(edge.stored32) else image = std.mem.toBytes(edge.value);
    return image;
}

/// The bits `get_num` returns after a store of `edge` into `stored` bytes.
fn readBack(edge: Edge, stored: usize) u64 {
    return if (stored == 4) edge.read32 else edge.value;
}

/// The widths the functions are run with: the two a compose and the
/// deserializer accept.
const composed_bits = [_]i64{ 32, 64 };

// ---- the table -------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(test_table, &out.writer);
    try std.testing.expectEqualStrings(@embedFile("p6num_vtable_c.tsv"), out.written());
    // The dump says `own` for any function in the allocate slot. It is the
    // REPR's own and not the collector's: it marks the type as used before
    // it allocates, so that a compose to another width is refused once an
    // object exists (the refusals are tested below). serialization.c makes
    // boot num boxes through `MVM_repr_alloc_init`, that is, this slot.
    try expect(@intFromPtr(&c.MVM_gc_allocate_object) != @intFromPtr(test_table.allocate.?));
}

// ---- the layouts -----------------------------------------------------------

extern fn moar_probe_sizeof_p6num_body() usize;
extern fn moar_probe_sizeof_p6num() usize;
extern fn moar_probe_sizeof_p6num_repr_data() usize;
extern fn moar_probe_offsetof_p6num_body_value() usize;
extern fn moar_probe_offsetof_p6num_repr_data_bits() usize;
extern fn moar_probe_offsetof_p6num_repr_data_storage_spec() usize;
extern fn moar_probe_offsetof_p6num_repr_data_composed() usize;
extern fn moar_probe_alignof_num(bits: c_int) usize;

test "translate-c's P6num structs have the C compiler's layout" {
    try expectEqual(moar_probe_sizeof_p6num_body(), @sizeOf(c.MVMP6numBody));
    try expectEqual(moar_probe_sizeof_p6num(), @sizeOf(c.MVMP6num));
    try expectEqual(moar_probe_sizeof_p6num_repr_data(), @sizeOf(ReprData));
    try expectEqual(moar_probe_offsetof_p6num_body_value(), @as(usize, @intCast(shared.valueOffset(c.MVMP6num))));
    try expectEqual(moar_probe_offsetof_p6num_repr_data_bits(), @offsetOf(ReprData, "bits"));
    try expectEqual(moar_probe_offsetof_p6num_repr_data_storage_spec(), @offsetOf(ReprData, "storage_spec"));
    try expectEqual(moar_probe_offsetof_p6num_repr_data_composed(), @offsetOf(ReprData, "composed"));
    // The alignments `mk_storage_spec` writes into a spec (the C's ALIGNOF).
    inline for (num.stored_widths) |width|
        try expectEqual(moar_probe_alignof_num(width.bits), @alignOf(width.Member()));
}

// ---- the box functions -------------------------------------------------------

/// `set_num` and `get_num` of `num_type`, whose REPR data says `bits`, with
/// every edge value: on a box and on windows inside a marker-filled buffer,
/// against the model and against the linked library.
fn expectSetAndGet(tc: *c.MVMThreadContext, num_type: *Object, bits: i64) !void {
    const st = num_type.st;
    const library = &st.*.REPR.*.box_funcs;
    const stored = storedBytes(bits);
    for (edge_values) |edge| {
        errdefer std.debug.print("bits {d}, value 0x{x}\n", .{ bits, edge.value });
        const image = storedImage(edge, stored);
        const value = numOf(edge.value);

        // On a box: a new box is zero, the store writes the width's bytes
        // and no other, and the reads (the Zig one and the library's) agree
        // with the model.
        const zig_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
        const library_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
        num.setNum(tc, st, zig_box, bodyOf(zig_box), value);
        library.set_num.?(tc, st, library_box, bodyOf(library_box), value);
        try expectEqualSlices(u8, &image, bodyBytes(zig_box));
        try expectEqualSlices(u8, bodyBytes(library_box), bodyBytes(zig_box));
        try expectEqual(readBack(edge, stored), bitsOf(num.getNum(tc, st, zig_box, bodyOf(zig_box))));
        try expectEqual(readBack(edge, stored), bitsOf(library.get_num.?(tc, st, zig_box, bodyOf(zig_box))));

        // Inside another body, at aligned and unaligned offsets, with
        // neighbours: only the width's bytes of the window change, at any
        // offset, and a read takes only those bytes (the ones after them
        // are the marker, which a wider read would return). The functions
        // do not use the root; the serializer passes NULL.
        for (window_offsets) |window_offset| {
            errdefer std.debug.print("window at {d}\n", .{window_offset});
            var zig_buffer: [24]u8 = @splat(marker);
            var library_buffer: [24]u8 = @splat(marker);
            var expected_buffer: [24]u8 = @splat(marker);
            @memcpy(expected_buffer[window_offset..][0..stored], image[0..stored]);
            const zig_window: *anyopaque = &zig_buffer[window_offset];
            const library_window: *anyopaque = &library_buffer[window_offset];
            num.setNum(tc, st, null, zig_window, value);
            library.set_num.?(tc, st, null, library_window, value);
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
            try expectEqualSlices(u8, &library_buffer, &zig_buffer);
            try expectEqual(readBack(edge, stored), bitsOf(num.getNum(tc, st, null, zig_window)));
            try expectEqual(bitsOf(library.get_num.?(tc, st, null, zig_window)), bitsOf(num.getNum(tc, st, null, zig_window)));
            // The read wrote nothing.
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
        }
    }
}

test "set and get of both widths, on a box and inside another object's body" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for (composed_bits) |bits| try expectSetAndGet(tc, composedType(tc, bits), bits);
}

test "copy_to copies the width's bytes and no other" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // The two widths, each on a type of its own.
    for (composed_bits) |bits| {
        errdefer std.debug.print("bits {d}\n", .{bits});
        const num_type = composedType(tc, bits);
        const st = num_type.st;
        const stored = storedBytes(bits);

        // Between two boxes, as `nqp::clone` does: the destination is a new
        // box, and what the source holds past the width does not arrive.
        // The bytes are a signaling NaN in either width: a copy that went
        // through a conversion would change them.
        const source_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
        bodyBytes(source_box).* = .{ 0x01, 0x00, 0xa0, 0x7f, 0x55, 0x66, 0xf4, 0x7f };
        const zig_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
        const library_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
        num.copyTo(tc, st, bodyOf(source_box), zig_box, bodyOf(zig_box));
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
                num.copyTo(tc, st, &source_buffer[source_offset], null, &zig_buffer[destination_offset]);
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

    // The default: 64 bits.
    const default_spec = &num.default_storage_spec;
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), default_spec.inlineable);
    try expectEqual(@as(u16, 64), default_spec.bits);
    try expectEqual(@as(u16, 8), default_spec.@"align");
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NUM), default_spec.boxed_primitive);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_NUM), default_spec.can_box);
    try expectEqual(@as(u8, 0), default_spec.is_unsigned);

    // A composed type: the spec inside its REPR data, which is also what
    // the library hands out, with the width's values.
    const Expected = struct { bits: i64, alignment: u16 };
    for ([_]Expected{ .{ .bits = 64, .alignment = 8 }, .{ .bits = 32, .alignment = 4 } }) |expected| {
        errdefer std.debug.print("bits => {d}\n", .{expected.bits});
        const num_type = composedType(tc, expected.bits);
        const spec: *const c.MVMStorageSpec = num.getStorageSpec(tc, num_type.st);
        try expectEqual(@intFromPtr(&reprDataOf(num_type).storage_spec), @intFromPtr(spec));
        try expectEqual(@intFromPtr(storageSpecOf(tc, num_type)), @intFromPtr(spec));
        try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), spec.inlineable);
        try expectEqual(@as(u16, @intCast(expected.bits)), spec.bits);
        try expectEqual(expected.alignment, spec.@"align");
        try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NUM), spec.boxed_primitive);
        try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_NUM), spec.can_box);
        try expectEqual(@as(u8, 0), spec.is_unsigned);
    }

    // A type never composed: its own spec too, 64 bits (no path stores a
    // width of 0, so the function does not test for one).
    const fresh_type = newNumType(tc);
    try expectEqual(@intFromPtr(&reprDataOf(fresh_type).storage_spec), @intFromPtr(num.getStorageSpec(tc, fresh_type.st)));
    try expectSameSpec(default_spec, num.getStorageSpec(tc, fresh_type.st));

    // An STable without REPR data: the default. (A stub read from
    // serialized data has its REPR data from the moment it is stubbed; a
    // repossessed STable keeps its data while serialization.c reads its
    // row into a second STable.)
    var stub_st = std.mem.zeroes(c.MVMSTable);
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(num.getStorageSpec(tc, &stub_st)));
}

// ---- compose ---------------------------------------------------------------

test "compose leaves the REPR data the library's compose leaves" {
    // Each row is a sequence of composes on one type; after every step the
    // type composed by the Zig function and its twin composed by the linked
    // library hold the same width and spec. Only composes that are
    // accepted: a refused one throws (the tests in the forked child, below).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const Shape = enum { float_hash, empty_hash, vm_null, float_null, integer_hash };
    const Step = struct {
        shape: Shape = .float_hash,
        bits: ?i64 = null,
        /// What the REPR data must hold after the step: the width, and with
        /// it the storage spec of that width, written out below. The
        /// agreement with the linked library pins nothing in the default
        /// build, where the library's compose is this same Zig function.
        expected_bits: i16,
    };
    // The spec of a width, by hand from P6num.c 6-17: a num32 is aligned to
    // 4 and a num64 to 8; everything else is the same for both.
    const ExpectedSpec = struct { bits: u16, alignment: u16 };
    const expected_specs = [_]ExpectedSpec{ .{ .bits = 32, .alignment = 4 }, .{ .bits = 64, .alignment = 8 } };
    const sequences = [_][]const Step{
        // Both legal widths, each on a type of its own (a second compose to
        // the other width is refused: the tests of the refusals are below),
        // and a second compose with the same result, which is accepted.
        &.{ .{ .bits = 32, .expected_bits = 32 }, .{ .bits = 32, .expected_bits = 32 }, .{ .bits = -1, .expected_bits = 32 } },
        &.{ .{ .bits = 64, .expected_bits = 64 }, .{ .bits = -2, .expected_bits = 64 }, .{ .bits = 64, .expected_bits = 64 } },
        // The C type codes that compose: float, double. (The long double
        // code is 128 bits and throws: C5.)
        &.{.{ .bits = -1, .expected_bits = 32 }},
        &.{.{ .bits = -2, .expected_bits = 64 }},
        // `float` without `bits` leaves the width alone (C2: P6int takes
        // 64 for its own).
        &.{ .{ .bits = 32, .expected_bits = 32 }, .{ .expected_bits = 32 } },
        // No `float` key, a null under it, a null in place of the hash, an
        // `integer` key in its place: nothing is read and nothing changes;
        // and such a compose does not count as the type's compose (the one
        // with the key that follows may still choose the width).
        &.{
            .{ .bits = 32, .expected_bits = 32 },
            .{ .shape = .empty_hash, .expected_bits = 32 },
            .{ .shape = .vm_null, .expected_bits = 32 },
            .{ .shape = .float_null, .expected_bits = 32 },
            .{ .shape = .integer_hash, .bits = 16, .expected_bits = 32 },
        },
        &.{
            .{ .shape = .empty_hash, .expected_bits = 64 },
            .{ .shape = .vm_null, .expected_bits = 64 },
            .{ .shape = .float_null, .expected_bits = 64 },
            .{ .shape = .integer_hash, .bits = 16, .expected_bits = 64 },
            .{ .bits = 32, .expected_bits = 32 },
        },
        // On a type never composed before.
        &.{.{ .expected_bits = 64 }},
    };
    for (sequences, 0..) |sequence, sequence_index| {
        const zig_type = newNumType(tc);
        const library_type = newNumType(tc);
        for (sequence, 0..) |step, step_index| {
            errdefer std.debug.print("sequence {d}, step {d}\n", .{ sequence_index, step_index });
            const boot_types = &tc.instance.*.boot_types;
            const str_consts = &tc.instance.*.str_consts;
            const info: *Object = switch (step.shape) {
                .float_hash => floatInfo(tc, step.bits),
                .empty_hash => c.MVM_repr_alloc_init(tc, boot_types.BOOTHash),
                .vm_null => tc.instance.*.VMNull,
                .float_null => with_null: {
                    const info_hash = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
                    c.MVM_repr_bind_key_o(tc, info_hash, str_consts.float_str, tc.instance.*.VMNull);
                    break :with_null info_hash;
                },
                .integer_hash => with_integer: {
                    const info_hash = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
                    const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
                    c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, step.bits.?));
                    c.MVM_repr_bind_key_o(tc, info_hash, str_consts.integer, integer_info);
                    break :with_integer info_hash;
                },
            };
            num.compose(tc, zig_type.st, info);
            c.MVM_repr_compose(tc, library_type, info);
            try expectSameReprData(reprDataOf(library_type), reprDataOf(zig_type));
            try expectEqual(step.expected_bits, reprDataOf(zig_type).bits);
            const expected_spec = for (expected_specs) |candidate_spec| {
                if (candidate_spec.bits == step.expected_bits) break candidate_spec;
            } else return error.TestRowHasNoExpectedSpec;
            const composed_spec = &reprDataOf(zig_type).storage_spec;
            try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_INLINED), composed_spec.inlineable);
            try expectEqual(expected_spec.bits, composed_spec.bits);
            try expectEqual(expected_spec.alignment, composed_spec.@"align");
            try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NUM), composed_spec.boxed_primitive);
            try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_CAN_BOX_NUM), composed_spec.can_box);
            try expectEqual(@as(u8, 0), composed_spec.is_unsigned);
        }
    }
}

// ---- the specializer hook ------------------------------------------------------

test "the hook lowers unbox_n of a 64-bit type, and leaves the decont of a container type to the container's fetch" {
    // `decont_n` of a concrete object of a type with a container spec is
    // the spec's `fetch_n`: what the container holds, not the box's own
    // value. The C's hook lowers it into a read of the box all the same
    // (OB225 of traces llm/bench/cfix-open-bugs.md, registered and left
    // open in the C); the Zig hook does not. So this is a test of the Zig
    // hook: of the table built here, and of the library's when its P6num
    // is the Zig one.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    // A hook writes its comment only into an open log.
    instance.*.spesh_log_fh = c.fopen("/dev/null", "w") orelse return error.NoLogToOpen;

    const Width = struct { bits: i64, direct_read_op: ?u16 };
    for ([_]Width{
        .{ .bits = 64, .direct_read_op = c.MVM_OP_sp_get_n },
        // `sp_get_n` reads 64 bits: a 32-bit type is never lowered.
        .{ .bits = 32, .direct_read_op = null },
    }) |width| {
        const num_type = composedType(tc, width.bits);
        for ([_]?support.SpeshHook{
            test_table.spesh.?,
            if (comptime support.libraryHasZig("P6num")) libraryOps(tc).spesh.? else null,
        }) |hook_or_none| {
            const hook = hook_or_none orelse continue;
            try support.expectUnboxLoweredAndContainerDecontLeft(
                tc,
                hook,
                num_type,
                .{ .decont_op = c.MVM_OP_decont_n, .unbox_op = c.MVM_OP_unbox_n, .direct_read_op = width.direct_read_op },
                shared.valueOffset(c.MVMP6num),
            );
        }
    }
}

// ---- throwing paths, in a forked child -----------------------------------------

/// The STable whose REPR data a child reports when it exits.
var watched_st: ?*c.MVMSTable = null;

/// `state: bits=B spec=bits/align/boxed_primitive`, or `state: no REPR
/// data`.
fn reportWatchedType() void {
    const st = watched_st orelse return;
    const held_repr_data: ?*const ReprData = @ptrCast(@alignCast(st.REPR_data));
    const repr_data = held_repr_data orelse return childPrint("state: no REPR data\n", .{});
    const spec = &repr_data.storage_spec;
    childPrint("state: bits={d} spec={d}/{d}/{d}\n", .{ repr_data.bits, spec.bits, spec.@"align", spec.boxed_primitive });
}

/// The states the tests leave a type in before the compose under test.
const state_64 = "state: bits=64 spec=64/8/2\n";
const state_32 = "state: bits=32 spec=32/4/2\n";

/// What a compose's `bits` is in a child: left out, a boxed integer, or an
/// object no integer can be read from (the BOOTInt type object, for which
/// `MVM_repr_get_int` throws).
const Given = union(enum) { absent, integer: i64, unreadable };
const unreadable_message = "Cannot unbox a type object (BOOTInt) to int.";

/// The hash `{ float => { bits => ... } }` from a `Given`.
fn floatInfoFrom(tc: *c.MVMThreadContext, bits: Given) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const float_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    switch (bits) {
        .absent => {},
        .integer => |value| c.MVM_repr_bind_key_o(tc, float_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, value)),
        .unreadable => c.MVM_repr_bind_key_o(tc, float_info, str_consts.bits, boot_types.BOOTInt),
    }
    c.MVM_repr_bind_key_o(tc, info, str_consts.float_str, float_info);
    return info;
}

/// What happened to a type before the compose under test.
const Prior = enum {
    /// Made and nothing else: 64 bits, not composed, not used.
    fresh,
    composed_32,
    /// Composed to 64 bits (what a fresh type is, but composed).
    composed_64,
    /// Not composed; an object of it boxed (`MVM_repr_box_num`).
    boxed,
    /// Not composed; an object of it allocated (`MVM_repr_alloc_init`).
    allocated,
    /// Not composed; a box of it cloned.
    cloned,
    /// Composed to 32 bits, and then an object of it boxed: composed and
    /// used.
    composed_32_then_boxed,
    /// An object of it boxed, and then composed to 64 bits (what it is, so
    /// accepted): used and composed.
    boxed_then_composed_64,
};

/// In a child: a type in the state `prior`, with the debug name `name` when
/// given, composed on `side` with `bits`. The exit report prints the type's
/// REPR data.
fn composeInChild(tc: *c.MVMThreadContext, side: Side, prior: Prior, name: ?[*:0]const u8, bits: Given) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const num_type = newNumType(tc);
    if (name) |debug_name|
        c.MVM_6model_set_debug_name(tc, num_type, c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, debug_name));
    switch (prior) {
        .fresh => {},
        .composed_32 => c.MVM_repr_compose(tc, num_type, floatInfo(tc, 32)),
        .composed_64 => c.MVM_repr_compose(tc, num_type, floatInfo(tc, 64)),
        .boxed => _ = c.MVM_repr_box_num(tc, num_type, 0.5),
        .allocated => _ = c.MVM_repr_alloc_init(tc, num_type),
        .cloned => _ = c.MVM_repr_clone(tc, c.MVM_repr_box_num(tc, num_type, 0.5)),
        .composed_32_then_boxed => {
            c.MVM_repr_compose(tc, num_type, floatInfo(tc, 32));
            _ = c.MVM_repr_box_num(tc, num_type, 0.5);
        },
        .boxed_then_composed_64 => {
            _ = c.MVM_repr_box_num(tc, num_type, 0.5);
            c.MVM_repr_compose(tc, num_type, floatInfo(tc, 64));
        },
    }
    const info = floatInfoFrom(tc, bits);
    watched_st = num_type.st;
    int_test.child_exit_report = &reportWatchedType;
    switch (side) {
        .zig => num.compose(tc, num_type.st, info),
        .library => c.MVM_repr_compose(tc, num_type, info),
    }
}

test "a compose that throws leaves the type as it was" {
    // Area A (p6-differences.md C1, C6, D4, D7, D11, D13, D15): the width
    // is read into a 64-bit local and checked there, and stored only when
    // the read and the check have passed. Before, it was stored first (so
    // a refused one stayed in the REPR data, with the spec of the compose
    // before), and it was checked after the narrowing to 16 bits (so 65568
    // was 32 bits and 65535 the C type code -1). The long double code
    // prints the width it stands for, as before.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { prior: Prior, bits: Given, message: []const u8 };
    const rows = [_]Row{
        .{ .prior = .fresh, .bits = .{ .integer = 16 }, .message = "MVMP6num: Unsupported num size (16bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 0 }, .message = "MVMP6num: Unsupported num size (0bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = -3 }, .message = "MVMP6num: Unsupported num size (128bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = -4 }, .message = "MVMP6num: Unsupported num size (-4bit)" },
        .{ .prior = .composed_32, .bits = .{ .integer = 16 }, .message = "MVMP6num: Unsupported num size (16bit)" },
        .{ .prior = .composed_32, .bits = .{ .integer = -3 }, .message = "MVMP6num: Unsupported num size (128bit)" },
        // Values whose low 16 bits are a legal width or a C type code.
        .{ .prior = .fresh, .bits = .{ .integer = 65536 + 32 }, .message = "MVMP6num: Unsupported num size (65568bit)" },
        .{ .prior = .composed_32, .bits = .{ .integer = 3 * 65536 + 64 }, .message = "MVMP6num: Unsupported num size (196672bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 65535 }, .message = "MVMP6num: Unsupported num size (65535bit)" },
        .{ .prior = .composed_32, .bits = .{ .integer = 65534 }, .message = "MVMP6num: Unsupported num size (65534bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = 0x1_0000_0040 }, .message = "MVMP6num: Unsupported num size (4294967360bit)" },
        .{ .prior = .fresh, .bits = .{ .integer = -65536 + 32 }, .message = "MVMP6num: Unsupported num size (-65504bit)" },
        // The read throws.
        .{ .prior = .fresh, .bits = .unreadable, .message = unreadable_message },
        .{ .prior = .composed_32, .bits = .unreadable, .message = unreadable_message },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(composeInChild, .{ tc, side, row.prior, null, row.bits });
            try result.expectThrew(row.message);
            try result.expectHas(if (row.prior == .fresh) state_64 else state_32);
        }
    }
}

test "a compose to another width is refused once the type is composed or used" {
    // Area D (p6-differences.md C8, D5): a type's width is what its boxes,
    // the attribute slots laid out from it and the code specialised for it
    // were made with. Once a compose with the `float` key has succeeded, or
    // an object of the type has been allocated, a compose to the other
    // width throws and leaves the type as it was; a compose to the width
    // the type has is accepted. (A type that the specialiser emitted a
    // fast allocation for, that a class laid a slot out from, or that was
    // read from a serialized blob is refused the same way:
    // ob-repro/PB-D-fast-emission.nqp and PB-D-recompose.nqp 6 and 7, and
    // for the blob the deserializer's test below.)
    //
    // The refusal says which of the two the type is. A type that has been
    // composed is "already composed", whether or not it has also been
    // used; a type that was never composed and is in use is "already in
    // use" (the spec's amendment of 2026-12-07; until then both had the
    // first text).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const refusal_of_anonymous = "MVMP6num: Type <anon> is already composed with another width";
    const refusal_of_named = "MVMP6num: Type narrow is already composed with another width";
    const in_use_refusal_of_anonymous = "MVMP6num: Type <anon> is already in use and cannot be composed with another width";
    const in_use_refusal_of_named = "MVMP6num: Type narrow is already in use and cannot be composed with another width";
    const Row = struct { prior: Prior, name: ?[*:0]const u8 = null, bits: Given, refusal: ?[]const u8, state: []const u8 };
    const rows = [_]Row{
        // After a compose.
        .{ .prior = .composed_32, .bits = .{ .integer = 64 }, .refusal = refusal_of_anonymous, .state = state_32 },
        .{ .prior = .composed_32, .bits = .{ .integer = -2 }, .refusal = refusal_of_anonymous, .state = state_32 },
        .{ .prior = .composed_32, .name = "narrow", .bits = .{ .integer = 64 }, .refusal = refusal_of_named, .state = state_32 },
        .{ .prior = .composed_64, .bits = .{ .integer = 32 }, .refusal = refusal_of_anonymous, .state = state_64 },
        // A refused width is reported before the refusal of the compose,
        // and so is a read that throws.
        .{ .prior = .composed_32, .bits = .{ .integer = 16 }, .refusal = "MVMP6num: Unsupported num size (16bit)", .state = state_32 },
        .{ .prior = .composed_32, .bits = .unreadable, .refusal = unreadable_message, .state = state_32 },
        // The same width is accepted, and `float` without `bits`, which
        // leaves the width alone.
        .{ .prior = .composed_32, .bits = .{ .integer = 32 }, .refusal = null, .state = state_32 },
        .{ .prior = .composed_32, .bits = .{ .integer = -1 }, .refusal = null, .state = state_32 },
        .{ .prior = .composed_32, .bits = .absent, .refusal = null, .state = state_32 },
        // A type never composed that has an object, by each way the VM's
        // own code allocates one through the REPR: its first compose may
        // only say what the type is, and the refusal says "in use".
        .{ .prior = .boxed, .bits = .{ .integer = 32 }, .refusal = in_use_refusal_of_anonymous, .state = state_64 },
        .{ .prior = .boxed, .name = "narrow", .bits = .{ .integer = -1 }, .refusal = in_use_refusal_of_named, .state = state_64 },
        .{ .prior = .allocated, .bits = .{ .integer = 32 }, .refusal = in_use_refusal_of_anonymous, .state = state_64 },
        .{ .prior = .cloned, .bits = .{ .integer = 32 }, .refusal = in_use_refusal_of_anonymous, .state = state_64 },
        .{ .prior = .boxed, .bits = .{ .integer = 64 }, .refusal = null, .state = state_64 },
        .{ .prior = .allocated, .bits = .absent, .refusal = null, .state = state_64 },
        // A fresh type composes to either width (the control).
        .{ .prior = .fresh, .bits = .{ .integer = 32 }, .refusal = null, .state = state_32 },
        // A type that is composed and used, in either order: "composed".
        .{ .prior = .composed_32_then_boxed, .bits = .{ .integer = 64 }, .refusal = refusal_of_anonymous, .state = state_32 },
        .{ .prior = .composed_32_then_boxed, .name = "narrow", .bits = .{ .integer = 64 }, .refusal = refusal_of_named, .state = state_32 },
        .{ .prior = .boxed_then_composed_64, .bits = .{ .integer = 32 }, .refusal = refusal_of_anonymous, .state = state_64 },
        .{ .prior = .boxed_then_composed_64, .name = "narrow", .bits = .{ .integer = -1 }, .refusal = refusal_of_named, .state = state_64 },
    };
    // Every row is run on both sides, also after one has failed, so that a
    // run says which rows do not hold.
    var failed_row_count: usize = 0;
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            expectComposeRow(tc, side, row.prior, row.name, row.bits, row.refusal, row.state) catch |failure| {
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
fn expectComposeRow(tc: *c.MVMThreadContext, side: Side, prior: Prior, name: ?[*:0]const u8, bits: Given, refusal: ?[]const u8, state: []const u8) !void {
    const result = try childRun(composeInChild, .{ tc, side, prior, name, bits });
    if (refusal) |refusal_text| try result.expectThrew(refusal_text) else try result.expectReturned();
    try result.expectHas(state);
}

/// In a child: a type made by the test table (the Zig REPR over the
/// testing allocator), an object of it allocated through the table's own
/// `allocate` slot, then composed to 32 bits by the Zig function.
fn composeAfterOwnAllocateInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const zig_type: *Object = test_table.type_object_for.?(tc, null);
    _ = test_table.allocate.?(tc, zig_type.st);
    watched_st = zig_type.st;
    int_test.child_exit_report = &reportWatchedType;
    test_table.compose.?(tc, zig_type.st, floatInfo(tc, 32));
}

test "the Zig table's allocate slot marks the type: its first compose to another width is refused" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const result = try childRun(composeAfterOwnAllocateInChild, .{tc});
    try result.expectThrew("MVMP6num: Type <anon> is already in use and cannot be composed with another width");
    try result.expectHas(state_64);
}

test "the type's used byte and the REPR data's composed byte are set where the type is used and composed" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // A new type, of the library and of the Zig table: neither.
    const library_type = newNumType(tc);
    try expectEqual(@as(u8, 0), library_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 0), reprDataOf(library_type).composed);
    const zig_type: *Object = test_table.type_object_for.?(tc, null);
    defer {
        test_table.gc_free_repr_data.?(tc, zig_type.st);
        zig_type.st.*.REPR_data = null;
    }
    try expectEqual(@as(u8, 0), zig_type.st.*.type_has_been_used);
    try expectEqual(@as(u8, 0), reprDataOf(zig_type).composed);

    // A compose without the key composes nothing; one with it does, on
    // either side (also when it has no `bits`), and does not use the type.
    const empty_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    c.MVM_repr_compose(tc, library_type, empty_info);
    num.compose(tc, zig_type.st, empty_info);
    try expectEqual(@as(u8, 0), reprDataOf(library_type).composed);
    try expectEqual(@as(u8, 0), reprDataOf(zig_type).composed);
    c.MVM_repr_compose(tc, library_type, floatInfo(tc, null));
    num.compose(tc, zig_type.st, floatInfo(tc, 64));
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
    stub_st.size = @sizeOf(c.MVMP6num);
    _ = test_table.allocate.?(tc, &stub_st);
    try expectEqual(@as(u8, 1), stub_st.type_has_been_used);
    try expect(stub_st.REPR_data == null);

    // REPR data that was read is composed, and its type used.
    var blob: GrowBuffer = undefined;
    blob.init();
    defer blob.deinit();
    c.MVM_serialization_write_int(tc, &blob.writer, 32);
    inline for (.{ test_table, libraryOps(tc) }) |repr_ops| {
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
    test_table.gc_free_repr_data.?(no_tc, &st);
    try expect(st.REPR_data == null);

    // An STable without REPR data: the C's MVM_free(NULL).
    var bare_st = std.mem.zeroes(c.MVMSTable);
    test_table.gc_free_repr_data.?(no_tc, &bare_st);
    try expect(bare_st.REPR_data == null);
}

test "deserialize_stable_size reads the type's REPR data, and deserialize_repr_data then fills the same block" {
    // OB44 (traces/llm/bench/cfix-open-bugs.md). serialization.c stubs an
    // STable with `deserialize_stable_size`, the reader standing at the
    // STable's REPR data, and reads the STable itself later, or never.
    // Until this fix a stubbed P6num type had no REPR data and answered
    // 64 bits, so a class laid out from it in between gave a 32-bit
    // attribute eight bytes. Now the stub has the type's width from the
    // moment it is stubbed, and the later `deserialize_repr_data` stores
    // into the block the stub has.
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
    c.MVM_serialization_write_int(tc, &narrow_blob.writer, 32);
    const narrow_length: c.MVMint32 = @intCast(narrow_blob.written().len);
    var other_blob: GrowBuffer = undefined;
    other_blob.init();
    defer other_blob.deinit();
    c.MVM_serialization_write_int(tc, &other_blob.writer, 64);
    const narrow_twin = composedType(tc, 32);
    const other_twin = composedType(tc, 64);

    inline for (.{ test_table, libraryOps(tc) }, .{ "the Zig table", "the linked library" }) |repr_ops, table_name| {
        errdefer std.debug.print("{s}\n", .{table_name});
        var stub_st = std.mem.zeroes(c.MVMSTable);
        stub_st.REPR = repr_ops;

        // At stub time: the size, and the REPR data read from where the
        // reader stands (serialization.c restores the reader afterwards).
        var stub_buffer: OneBuffer = undefined;
        stub_buffer.init(narrow_blob.written());
        repr_ops.*.deserialize_stable_size.?(tc, &stub_st, &stub_buffer.reader);
        try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6num)), stub_st.size);
        try expectEqual(narrow_length, stub_buffer.read_offset);
        const stub_block: *const ReprData = @ptrCast(@alignCast(stub_st.REPR_data orelse return error.TestUnexpectedResult));
        try expectSameReprData(reprDataOf(narrow_twin), stub_block);
        // The stub answers its own spec, not the default.
        const stub_spec: *const c.MVMStorageSpec = repr_ops.*.get_storage_spec.?(tc, &stub_st);
        try expectEqual(@intFromPtr(&stub_block.storage_spec), @intFromPtr(stub_spec));
        try expectEqual(@as(u16, 32), stub_spec.bits);
        try expectEqual(@as(u16, 4), stub_spec.@"align");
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
        try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6num)), stub_st.size);
        try expectEqual(@as(c.MVMint32, 0), again_buffer.read_offset);
        try expectEqual(@intFromPtr(stub_block), @intFromPtr(stub_st.REPR_data));
        try expectSameReprData(reprDataOf(narrow_twin), stub_block);

        // The STable is read: the same integer again, into the block the
        // stub has. No second block.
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
        try expectSameSpec(&num.default_storage_spec, repr_ops.*.get_storage_spec.?(tc, &stub_st));
        var repossessed_buffer: OneBuffer = undefined;
        repossessed_buffer.init(narrow_blob.written());
        repr_ops.*.deserialize_repr_data.?(tc, &stub_st, &repossessed_buffer.reader);
        const repossessed_block: *const ReprData = @ptrCast(@alignCast(stub_st.REPR_data orelse return error.TestUnexpectedResult));
        try expectSameReprData(reprDataOf(narrow_twin), repossessed_block);
        repr_ops.*.gc_free_repr_data.?(tc, &stub_st);
        try expect(stub_st.REPR_data == null);
    }
}

test "type_object_for makes a 64-bit type that the VM boxes, composes and reads through the table" {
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
        test_table.gc_free_repr_data.?(tc, st);
        st.REPR_data = null;
    }
    try expectEqual(@intFromPtr(test_table), @intFromPtr(st.REPR));
    try expectEqual(@intFromPtr(zig_type), @intFromPtr(st.WHAT));
    try expect(st.HOW == null);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6num)), st.size);
    // A type object, not an instance.
    try expect(zig_type.header.flags1 & c.MVM_CF_TYPE_OBJECT != 0);
    // As the library's new type: 64 bits, the spec made.
    try expectSameReprData(reprDataOf(newNumType(tc)), reprDataOf(zig_type));
    try expectEqual(@as(i16, 64), reprDataOf(zig_type).bits);

    // The VM's own paths reach the Zig functions through the table. A
    // 64-bit box on a twin, because the type composed below may not have an
    // object before its compose (the compose would be refused: area D).
    const wide_type: *Object = test_table.type_object_for.?(tc, null);
    defer {
        test_table.gc_free_repr_data.?(tc, wide_type.st);
        wide_type.st.*.REPR_data = null;
    }
    const box = c.MVM_repr_box_num(tc, wide_type, 0.1);
    try expectEqual(@intFromPtr(wide_type.st), @intFromPtr(box.*.st));
    try expectEqual(@as(u64, 0x3fb9_9999_9999_999a), bitsOf(c.MVM_repr_get_num(tc, box)));
    c.MVM_repr_compose(tc, zig_type, floatInfo(tc, 32));
    try expectEqual(@as(i16, 32), reprDataOf(zig_type).bits);
    const spec = st.REPR.*.get_storage_spec.?(tc, st);
    try expectEqual(@as(u16, 32), spec.*.bits);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NUM), spec.*.boxed_primitive);
    const narrow_box = c.MVM_repr_box_num(tc, zig_type, 0.1);
    try expectEqual(@as(u64, 0x3fb9_9999_a000_0000), bitsOf(c.MVM_repr_get_num(tc, narrow_box)));
    const cloned_box = c.MVM_repr_clone(tc, narrow_box);
    try expectEqual(@as(u64, 0x3fb9_9999_a000_0000), bitsOf(c.MVM_repr_get_num(tc, cloned_box)));

    // A meta-object is stored as given.
    const how = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    const type_with_how: *Object = test_table.type_object_for.?(tc, how);
    defer {
        test_table.gc_free_repr_data.?(tc, type_with_how.st);
        type_with_how.st.*.REPR_data = null;
    }
    try expectEqual(@intFromPtr(how), @intFromPtr(type_with_how.st.*.HOW));
}

// ---- serialization -----------------------------------------------------------

test "a box is serialized as the library serializes it and read back into the width" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for (composed_bits) |bits| {
        const num_type = composedType(tc, bits);
        const st = num_type.st;
        const stored = storedBytes(bits);
        for (edge_values) |edge| {
            errdefer std.debug.print("bits => {d}, value 0x{x}\n", .{ bits, edge.value });
            const source_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
            num.setNum(tc, st, source_box, bodyOf(source_box), numOf(edge.value));

            // What `get_num` reads is what is written, as a num64 whatever
            // the width, with a NULL root (C7).
            var zig_written: GrowBuffer = undefined;
            zig_written.init();
            defer zig_written.deinit();
            var library_written: GrowBuffer = undefined;
            library_written.init();
            defer library_written.deinit();
            var expected_written: GrowBuffer = undefined;
            expected_written.init();
            defer expected_written.deinit();
            test_table.serialize.?(tc, st, bodyOf(source_box), &zig_written.writer);
            st.*.REPR.*.serialize.?(tc, st, bodyOf(source_box), &library_written.writer);
            c.MVM_serialization_write_num(tc, &expected_written.writer, numOf(readBack(edge, stored)));
            try expectEqualSlices(u8, expected_written.written(), zig_written.written());
            try expectEqualSlices(u8, library_written.written(), zig_written.written());

            // Read back into a new box and into a window: the width's
            // bytes, the reader moved past the whole number.
            var one_buffer: OneBuffer = undefined;
            one_buffer.init(zig_written.written());
            const read_box: *Object = c.MVM_repr_alloc_init(tc, num_type);
            test_table.deserialize.?(tc, st, read_box, bodyOf(read_box), &one_buffer.reader);
            try expectEqual(@as(c.MVMint32, @intCast(zig_written.written().len)), one_buffer.read_offset);
            try expectEqualSlices(u8, bodyBytes(source_box), bodyBytes(read_box));

            one_buffer.init(zig_written.written());
            var window_buffer: [24]u8 = @splat(marker);
            var expected_buffer: [24]u8 = @splat(marker);
            @memcpy(expected_buffer[7..][0..stored], bodyBytes(source_box)[0..stored]);
            test_table.deserialize.?(tc, st, null, &window_buffer[7], &one_buffer.reader);
            try expectEqualSlices(u8, &expected_buffer, &window_buffer);
        }
    }
}

test "REPR data is serialized as the library serializes it and deserialized into the same data" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // The two widths a type can have, which are the two the deserializer
    // accepts (the integer widths it accepted before area B are refused:
    // the test in the forked child, below).
    for ([_]i16{ 32, 64 }) |bits| {
        errdefer std.debug.print("bits {d}\n", .{bits});
        const num_type = composedType(tc, bits);
        const st = num_type.st;

        var zig_written: GrowBuffer = undefined;
        zig_written.init();
        defer zig_written.deinit();
        var library_written: GrowBuffer = undefined;
        library_written.init();
        defer library_written.deinit();
        test_table.serialize_repr_data.?(tc, st, &zig_written.writer);
        st.*.REPR.*.serialize_repr_data.?(tc, st, &library_written.writer);
        try expectEqualSlices(u8, library_written.written(), zig_written.written());

        // Into an STable that has none yet, as the deserializer finds it;
        // the data comes from the REPR's allocator and goes back. And the
        // linked library's function on the same bytes, whose data goes back
        // through its own `gc_free_repr_data`.
        var zig_buffer: OneBuffer = undefined;
        zig_buffer.init(zig_written.written());
        var zig_st = std.mem.zeroes(c.MVMSTable);
        test_table.deserialize_repr_data.?(tc, &zig_st, &zig_buffer.reader);
        defer test_table.gc_free_repr_data.?(tc, &zig_st);
        try expectEqual(@as(c.MVMint32, @intCast(zig_written.written().len)), zig_buffer.read_offset);
        const zig_repr_data: *const ReprData = @ptrCast(@alignCast(zig_st.REPR_data.?));
        try expectEqual(bits, zig_repr_data.bits);
        try expectEqual(@as(u16, @bitCast(bits)), zig_repr_data.storage_spec.bits);
        try expectEqual(@as(u16, if (bits == 32) 4 else 8), zig_repr_data.storage_spec.@"align");
        try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NUM), zig_repr_data.storage_spec.boxed_primitive);

        var library_buffer: OneBuffer = undefined;
        library_buffer.init(zig_written.written());
        var library_st = std.mem.zeroes(c.MVMSTable);
        libraryOps(tc).deserialize_repr_data.?(tc, &library_st, &library_buffer.reader);
        defer libraryOps(tc).gc_free_repr_data.?(tc, &library_st);
        try expectEqual(zig_buffer.read_offset, library_buffer.read_offset);
        const library_repr_data: *const ReprData = @ptrCast(@alignCast(library_st.REPR_data.?));
        try expectSameReprData(library_repr_data, zig_repr_data);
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
const counting_table: *const c.MVMREPROps = &num.Repr(CountingSource).table;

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
const AfterRead = enum { nothing, compose_32, compose_64 };

/// In a child: `written_bits` serialized into a blob (an empty blob when
/// null: the read then throws), and `side`'s `read_slot` on it, into a
/// zeroed STable; then `after_read`, by `side`'s compose. The Zig side runs
/// over `CountingSource`.
fn deserializeInChild(tc: *c.MVMThreadContext, side: Side, read_slot: ReadSlot, written_bits: ?i64, after_read: AfterRead) void {
    const repr_ops: *const c.MVMREPROps = switch (side) {
        .zig => counting_table,
        .library => libraryOps(tc),
    };
    var blob: GrowBuffer = undefined;
    blob.init();
    if (written_bits) |bits| c.MVM_serialization_write_int(tc, &blob.writer, bits);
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
    int_test.child_exit_report = &reportChildStable;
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
        .compose_32 => repr_ops.compose.?(tc, &child_st, floatInfo(tc, 32)),
        .compose_64 => repr_ops.compose.?(tc, &child_st, floatInfo(tc, 64)),
    }
}

test "deserialize_repr_data accepts 32 and 64 bits, checks before it allocates, and a type it read is composed and used" {
    // Area B (p6-differences.md C4: the deserializer accepted the seven
    // integer widths, so a type could be read with a width its own compose
    // refuses, and its message said "int size"), area A (the width as the
    // 64-bit number that was written, in the check and in the message; D14),
    // area C (OB36: the read and the check come before the allocation, so
    // a read past the blob's end or a refused width leaves no block behind;
    // the Zig side counts the blocks) and area D (a type read from a blob
    // counts as composed and as used: the blob may hold objects of it;
    // being composed, it is refused with the text for a composed type).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const no_repr_data = "state: no REPR data\n";
    const refusal = "MVMP6num: Type <anon> is already composed with another width";
    const Row = struct { written_bits: ?i64, after_read: AfterRead = .nothing, message: ?[]const u8, allocations: usize, state: []const u8 };
    const rows = [_]Row{
        // The integer widths, and other refused widths.
        .{ .written_bits = 16, .message = "MVMP6num: Unsupported num size (16bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 8, .message = "MVMP6num: Unsupported num size (8bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 4, .message = "MVMP6num: Unsupported num size (4bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 2, .message = "MVMP6num: Unsupported num size (2bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 1, .message = "MVMP6num: Unsupported num size (1bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 0, .message = "MVMP6num: Unsupported num size (0bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = -1, .message = "MVMP6num: Unsupported num size (-1bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 65536 + 32, .message = "MVMP6num: Unsupported num size (65568bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 3 * 65536 + 64, .message = "MVMP6num: Unsupported num size (196672bit)", .allocations = 0, .state = no_repr_data },
        // A blob that ends before the width.
        .{ .written_bits = null, .message = "Read past end of serialization data buffer", .allocations = 0, .state = no_repr_data },
        // Read; then composed to the other width, and to what it is.
        .{ .written_bits = 32, .message = null, .allocations = 1, .state = state_32 },
        .{ .written_bits = 64, .message = null, .allocations = 1, .state = state_64 },
        .{ .written_bits = 32, .after_read = .compose_64, .message = refusal, .allocations = 1, .state = state_32 },
        .{ .written_bits = 64, .after_read = .compose_32, .message = refusal, .allocations = 1, .state = state_64 },
        .{ .written_bits = 32, .after_read = .compose_32, .message = null, .allocations = 1, .state = state_32 },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(deserializeInChild, .{ tc, side, .repr_data, row.written_bits, row.after_read });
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

    const no_repr_data = "state: no REPR data\n";
    const size_is_set = "size=32\n";
    const refusal = "MVMP6num: Type <anon> is already composed with another width";
    const Row = struct { read_slot: ReadSlot = .stable_size, written_bits: ?i64, after_read: AfterRead = .nothing, message: ?[]const u8, allocations: usize, state: []const u8 };
    const rows = [_]Row{
        // A refused width, at stub time.
        .{ .written_bits = 16, .message = "MVMP6num: Unsupported num size (16bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 0, .message = "MVMP6num: Unsupported num size (0bit)", .allocations = 0, .state = no_repr_data },
        .{ .written_bits = 65536 + 32, .message = "MVMP6num: Unsupported num size (65568bit)", .allocations = 0, .state = no_repr_data },
        // A blob that ends before the width.
        .{ .written_bits = null, .message = "Read past end of serialization data buffer", .allocations = 0, .state = no_repr_data },
        // Stubbed; then composed to the other width, and to what it is.
        .{ .written_bits = 32, .message = null, .allocations = 1, .state = state_32 },
        .{ .written_bits = 32, .after_read = .compose_64, .message = refusal, .allocations = 1, .state = state_32 },
        .{ .written_bits = 32, .after_read = .compose_32, .message = null, .allocations = 1, .state = state_32 },
        // Stubbed and then read: one block.
        .{ .read_slot = .stable_size_then_repr_data, .written_bits = 32, .message = null, .allocations = 1, .state = state_32 },
        .{ .read_slot = .stable_size_then_repr_data, .written_bits = 32, .after_read = .compose_64, .message = refusal, .allocations = 1, .state = state_32 },
    };
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            errdefer std.debug.print("row {d}, {t}\n", .{ row_index, side });
            const result = try childRun(deserializeInChild, .{ tc, side, row.read_slot, row.written_bits, row.after_read });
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
    // declaration (`num.Repr`, which reprs/P6num.zig ships over the VM's
    // allocator). Each slot is called here through the table built from
    // that declaration, on one blob: REPR data (32 bits), then a box's
    // value.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    var blob: GrowBuffer = undefined;
    blob.init();
    defer blob.deinit();
    c.MVM_serialization_write_int(tc, &blob.writer, 32);
    const repr_data_length: c.MVMint32 = @intCast(blob.written().len);
    c.MVM_serialization_write_num(tc, &blob.writer, 0.1);
    var one_buffer: OneBuffer = undefined;
    one_buffer.init(blob.written());

    // deserialize_stable_size: the size, and the REPR data of an STable
    // that has none; it reads the one integer.
    var read_st = std.mem.zeroes(c.MVMSTable);
    test_table.deserialize_stable_size.?(tc, &read_st, &one_buffer.reader);
    defer test_table.gc_free_repr_data.?(tc, &read_st);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6num)), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const twin_type = composedType(tc, 32);
    const stub_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data orelse return error.TestUnexpectedResult));
    try expectSameReprData(reprDataOf(twin_type), stub_repr_data);

    // deserialize_repr_data: the REPR data and not the size; it reads the
    // one integer, here again from the blob's start, as serialization.c
    // comes back to it when it reads a stubbed STable.
    read_st.size = 0;
    one_buffer.read_offset = 0;
    test_table.deserialize_repr_data.?(tc, &read_st, &one_buffer.reader);
    try expectEqual(@as(c.MVMuint32, 0), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const read_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data.?));
    try expectEqual(@intFromPtr(stub_repr_data), @intFromPtr(read_repr_data));
    try expectSameReprData(reprDataOf(twin_type), read_repr_data);

    // deserialize: the value into a box of the type just read, rounded to
    // its 32 bits; it reads the num.
    const read_box: *Object = c.MVM_repr_alloc_init(tc, twin_type);
    test_table.deserialize.?(tc, &read_st, read_box, bodyOf(read_box), &one_buffer.reader);
    try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), one_buffer.read_offset);
    try expectEqualSlices(u8, &.{ 0xcd, 0xcc, 0xcc, 0x3d, 0, 0, 0, 0 }, bodyBytes(read_box));
}
