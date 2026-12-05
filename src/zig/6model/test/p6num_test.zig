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
//! of the test), and the specializer hook is not called here: the
//! differential programs of tools/bench/repr cover the throws, and their
//! spesh census the hook, instruction for instruction.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const shared = @import("../reprs/p6/shared.zig");
const num = @import("../reprs/p6/num.zig");
const support = @import("p6_support.zig");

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

/// How many bytes a type stores whose REPR data says `bits`: 4 for 32, and
/// 8 for every other value, 64 and whatever a failed compose left or the
/// deserializer accepted (p6-differences.md D1, C4).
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

/// The widths the functions are run with: the two a compose accepts, and
/// what a failed compose can leave or the deserializer accepts (D1, C4),
/// which are put in the REPR data by hand and all stored as 64 bits.
const composed_bits = [_]i64{ 32, 64 };
const left_bits = [_]i16{ 16, 8, 4, 2, 1, 0, 3, 128, -1, -3, -32768, 31, 33, 63, 65 };

// ---- the table -------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(test_table, &out.writer);
    try std.testing.expectEqualStrings(@embedFile("p6num_vtable_c.tsv"), out.written());
    // The dump says `own` for any function in the allocate slot; it has to
    // be the collector's, as in the C table.
    try expectEqual(@intFromPtr(&c.MVM_gc_allocate_object), @intFromPtr(test_table.allocate.?));
}

// ---- the layouts -----------------------------------------------------------

extern fn moar_probe_sizeof_p6num_body() usize;
extern fn moar_probe_sizeof_p6num() usize;
extern fn moar_probe_sizeof_p6num_repr_data() usize;
extern fn moar_probe_offsetof_p6num_body_value() usize;
extern fn moar_probe_offsetof_p6num_repr_data_bits() usize;
extern fn moar_probe_offsetof_p6num_repr_data_storage_spec() usize;
extern fn moar_probe_alignof_num(bits: c_int) usize;

test "translate-c's P6num structs have the C compiler's layout" {
    try expectEqual(moar_probe_sizeof_p6num_body(), @sizeOf(c.MVMP6numBody));
    try expectEqual(moar_probe_sizeof_p6num(), @sizeOf(c.MVMP6num));
    try expectEqual(moar_probe_sizeof_p6num_repr_data(), @sizeOf(ReprData));
    try expectEqual(moar_probe_offsetof_p6num_body_value(), @as(usize, @intCast(shared.valueOffset(c.MVMP6num))));
    try expectEqual(moar_probe_offsetof_p6num_repr_data_bits(), @offsetOf(ReprData, "bits"));
    try expectEqual(moar_probe_offsetof_p6num_repr_data_storage_spec(), @offsetOf(ReprData, "storage_spec"));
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

test "a width the REPR data holds after a failed compose or a deserialization is stored as 64 bits" {
    // p6-differences.md D1, C1 and C4: compose stores the width before it
    // checks it and the deserializer accepts the integer widths, so 16, 8,
    // 0, 128 or a negative number can be what the functions switch on. The
    // REPR data is set by hand here (the compose that leaves it so throws).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const num_type = composedType(tc, 32);
    for (left_bits) |bits| {
        reprDataOf(num_type).bits = bits;
        try expectSetAndGet(tc, num_type, bits);
    }
    reprDataOf(num_type).bits = 32;
}

test "copy_to copies the width's bytes and no other" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    // The two composed widths, then a width a failed compose left (16),
    // which copies 64 bits.
    const num_type = newNumType(tc);
    for ([_]i16{ 32, 64, 16 }) |bits| {
        errdefer std.debug.print("bits {d}\n", .{bits});
        if (bits == 16) reprDataOf(num_type).bits = bits else c.MVM_repr_compose(tc, num_type, floatInfo(tc, bits));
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
    reprDataOf(num_type).bits = 32;
}

// ---- the storage spec --------------------------------------------------------

test "get_storage_spec: a composed type's own spec, and the default for bits 0 and for no REPR data" {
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

    // `bits` 0, which a failed compose leaves (C6): the default, whatever
    // the type's own spec says, as the library answers.
    const zero_type = composedType(tc, 32);
    reprDataOf(zero_type).bits = 0;
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(num.getStorageSpec(tc, zero_type.st)));
    try expectSameSpec(storageSpecOf(tc, zero_type), num.getStorageSpec(tc, zero_type.st));
    reprDataOf(zero_type).bits = 32;

    // An STable without REPR data (a stub never deserialized): the default.
    var stub_st = std.mem.zeroes(c.MVMSTable);
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(num.getStorageSpec(tc, &stub_st)));
}

// ---- compose ---------------------------------------------------------------

test "compose leaves the REPR data the library's compose leaves" {
    // Each row is a sequence of composes on one type; after every step the
    // type composed by the Zig function and its twin composed by the linked
    // library hold the same width and spec. Only widths the check accepts:
    // a refused one throws (the differential's `compose.*`).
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
        // Both legal widths, there and back.
        &.{ .{ .bits = 32, .expected_bits = 32 }, .{ .bits = 64, .expected_bits = 64 }, .{ .bits = 32, .expected_bits = 32 } },
        // The C type codes that compose (D6): float, double. (The long
        // double code is 128 bits and throws: C5.)
        &.{ .{ .bits = -1, .expected_bits = 32 }, .{ .bits = -2, .expected_bits = 64 } },
        // A value that is legal only after the narrowing to 16 bits (C1),
        // and ones that narrow to a C type code.
        &.{
            .{ .bits = 65536 + 32, .expected_bits = 32 },  .{ .bits = 3 * 65536 + 64, .expected_bits = 64 },
            .{ .bits = 65535, .expected_bits = 32 },       .{ .bits = 65534, .expected_bits = 64 },
            .{ .bits = -65536 + 32, .expected_bits = 32 }, .{ .bits = 0x1_0000_0040, .expected_bits = 64 },
        },
        // `float` without `bits` leaves the width alone (C2: P6int would
        // reset its own to 64).
        &.{ .{ .bits = 32, .expected_bits = 32 }, .{ .expected_bits = 32 } },
        // No `float` key, a null under it, a null in place of the hash, an
        // `integer` key in its place: nothing is read and the spec is made
        // again from what is there.
        &.{
            .{ .bits = 32, .expected_bits = 32 },
            .{ .shape = .empty_hash, .expected_bits = 32 },
            .{ .shape = .vm_null, .expected_bits = 32 },
            .{ .shape = .float_null, .expected_bits = 32 },
            .{ .shape = .integer_hash, .bits = 16, .expected_bits = 32 },
        },
        // On a type never composed before.
        &.{.{ .shape = .empty_hash, .expected_bits = 64 }},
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

test "compose after a failed compose makes the spec from the width that was left" {
    // D13: with no `float` key, or with one that has no `bits` (C2),
    // nothing is checked, and the spec is made from whatever `bits` holds
    // unless that is 0: `mk_storage_spec`'s `default:` arm publishes a
    // width no compose accepts. The rejected width is put there by hand
    // (the compose that leaves it throws).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for ([_]i16{ 16, 128, 3, -9, 0 }) |left| {
        for ([_]bool{ false, true }) |with_float_key| {
            errdefer std.debug.print("bits {d}, float key {}\n", .{ left, with_float_key });
            const zig_type = composedType(tc, 32);
            const library_type = composedType(tc, 32);
            reprDataOf(zig_type).bits = left;
            reprDataOf(library_type).bits = left;
            const info = if (with_float_key) floatInfo(tc, null) else c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
            num.compose(tc, zig_type.st, info);
            c.MVM_repr_compose(tc, library_type, info);
            try expectSameReprData(reprDataOf(library_type), reprDataOf(zig_type));
            try expectEqual(left, reprDataOf(zig_type).bits);
            // 0 leaves the old spec (32 bits); any other value is written
            // into the spec as 16 unsigned bits, with a num64's alignment.
            const spec = &reprDataOf(zig_type).storage_spec;
            if (left == 0) {
                try expectEqual(@as(u16, 32), spec.bits);
                try expectEqual(@as(u16, 4), spec.@"align");
            } else {
                try expectEqual(@as(u16, @bitCast(left)), spec.bits);
                try expectEqual(@as(u16, 8), spec.@"align");
            }
        }
    }
}

// ---- REPR data and the allocator ---------------------------------------------

test "REPR data is allocated and freed through the REPR's allocator" {
    // Under the testing allocator, which fails the test for a block that is
    // not freed, freed twice or freed with another size.
    const repr_data = TestData.create();
    TestData.destroy(repr_data);

    // gc_free_repr_data frees what the STable holds.
    var st = std.mem.zeroes(c.MVMSTable);
    st.REPR_data = TestData.create();
    test_table.gc_free_repr_data.?(no_tc, &st);

    // A stubbed STable that was never deserialized: the C's MVM_free(NULL).
    var stub_st = std.mem.zeroes(c.MVMSTable);
    test_table.gc_free_repr_data.?(no_tc, &stub_st);
    try expect(stub_st.REPR_data == null);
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

    // The VM's own paths reach the Zig functions through the table.
    const box = c.MVM_repr_box_num(tc, zig_type, 0.1);
    try expectEqual(@intFromPtr(st), @intFromPtr(box.*.st));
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

    // The two widths compose accepts, then the integer widths that only the
    // deserializer accepts (C4), which a failed compose leaves in a type:
    // put in the REPR data by hand, with the spec stale as such a compose
    // leaves it. The deserialized type has a spec made from the width (D7).
    const num_type = newNumType(tc);
    for ([_]i16{ 32, 64, 16, 8, 4, 2, 1 }) |bits| {
        errdefer std.debug.print("bits {d}\n", .{bits});
        if (bits >= 32) c.MVM_repr_compose(tc, num_type, floatInfo(tc, bits)) else reprDataOf(num_type).bits = bits;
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
    reprDataOf(num_type).bits = 64;
}

test "deserialize_repr_data narrows the width to 16 bits before it checks it" {
    // p6-differences.md D14: the reader's 64-bit integer goes into the REPR
    // data's 16-bit field, and the check looks at the field. No build
    // serializes such a blob, so these are made by hand: the width as
    // written, and what it is after the narrowing. Only widths the check
    // then accepts: a refused one throws.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { written_bits: i64, bits: i16 };
    const rows = [_]Row{
        .{ .written_bits = 65536 + 32, .bits = 32 },
        .{ .written_bits = 3 * 65536 + 64, .bits = 64 },
        .{ .written_bits = 65536 + 16, .bits = 16 },
        .{ .written_bits = -65536 + 8, .bits = 8 },
        .{ .written_bits = 0x1_0000_0001, .bits = 1 },
    };
    for (rows) |row| {
        errdefer std.debug.print("bits written as {d}\n", .{row.written_bits});
        var blob: GrowBuffer = undefined;
        blob.init();
        defer blob.deinit();
        c.MVM_serialization_write_int(tc, &blob.writer, row.written_bits);

        var zig_buffer: OneBuffer = undefined;
        zig_buffer.init(blob.written());
        var zig_st = std.mem.zeroes(c.MVMSTable);
        test_table.deserialize_repr_data.?(tc, &zig_st, &zig_buffer.reader);
        defer test_table.gc_free_repr_data.?(tc, &zig_st);
        try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), zig_buffer.read_offset);
        const zig_repr_data: *const ReprData = @ptrCast(@alignCast(zig_st.REPR_data.?));
        try expectEqual(row.bits, zig_repr_data.bits);
        try expectEqual(@as(u16, @bitCast(row.bits)), zig_repr_data.storage_spec.bits);

        var library_buffer: OneBuffer = undefined;
        library_buffer.init(blob.written());
        var library_st = std.mem.zeroes(c.MVMSTable);
        libraryOps(tc).deserialize_repr_data.?(tc, &library_st, &library_buffer.reader);
        defer libraryOps(tc).gc_free_repr_data.?(tc, &library_st);
        try expectEqual(zig_buffer.read_offset, library_buffer.read_offset);
        const library_repr_data: *const ReprData = @ptrCast(@alignCast(library_st.REPR_data.?));
        try expectSameReprData(library_repr_data, zig_repr_data);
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

    // deserialize_stable_size: the size and nothing else; it reads nothing.
    var read_st = std.mem.zeroes(c.MVMSTable);
    test_table.deserialize_stable_size.?(tc, &read_st, &one_buffer.reader);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6num)), read_st.size);
    try expect(read_st.REPR_data == null);
    try expectEqual(@as(c.MVMint32, 0), one_buffer.read_offset);

    // deserialize_repr_data: the REPR data and nothing else; it reads the
    // one integer.
    read_st.size = 0;
    test_table.deserialize_repr_data.?(tc, &read_st, &one_buffer.reader);
    defer test_table.gc_free_repr_data.?(tc, &read_st);
    try expectEqual(@as(c.MVMuint32, 0), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const read_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data.?));
    const twin_type = composedType(tc, 32);
    try expectSameReprData(reprDataOf(twin_type), read_repr_data);

    // deserialize: the value into a box of the type just read, rounded to
    // its 32 bits; it reads the num.
    const read_box: *Object = c.MVM_repr_alloc_init(tc, twin_type);
    test_table.deserialize.?(tc, &read_st, read_box, bodyOf(read_box), &one_buffer.reader);
    try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), one_buffer.read_offset);
    try expectEqualSlices(u8, &.{ 0xcd, 0xcc, 0xcc, 0x3d, 0, 0, 0, 0 }, bodyBytes(read_box));
}
