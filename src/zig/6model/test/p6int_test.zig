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
//! of the test), and the specializer hook is not called here: the
//! differential programs of tools/bench/repr cover the throws, and their
//! spesh census the hook, instruction for instruction.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const shared = @import("../reprs/p6/shared.zig");
const int = @import("../reprs/p6/int.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;

const Object = c.MVMObject;
const ReprData = c.MVMP6intREPRData;

/// Where a function under test takes a thread context it does not use.
const no_tc: [*c]c.MVMThreadContext = undefined;

/// The functions under test, under the names of the table's slots.
const set_int = int.setter(.signed);
const get_int = int.getter(.signed);
const set_uint = int.setter(.unsigned);
const get_uint = int.getter(.unsigned);

/// The allocator source of the tests: REPR data made through it and not
/// freed fails the test that made it.
const TestSource = struct {
    pub fn get() std.mem.Allocator {
        return std.testing.allocator;
    }
};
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

/// Two storage specs hold the same six values (the struct has a padding
/// byte, so they are not compared as bytes).
fn expectSameSpec(want: *const c.MVMStorageSpec, got: *const c.MVMStorageSpec) !void {
    try expectEqual(want.inlineable, got.inlineable);
    try expectEqual(want.bits, got.bits);
    try expectEqual(want.@"align", got.@"align");
    try expectEqual(want.boxed_primitive, got.boxed_primitive);
    try expectEqual(want.can_box, got.can_box);
    try expectEqual(want.is_unsigned, got.is_unsigned);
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
/// 64, 32 and 16, and one byte for every other value, the legal 8, 4, 2 and
/// 1 and whatever a failed compose left (p6-differences.md D1).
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

/// Review Focus 2: each width's minimum and maximum as a signed and as an
/// unsigned number, one past each, -1, 2**63, 2**64 - 1, and two values
/// whose eight bytes all differ.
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

/// The byte the buffers around a window are filled with.
const marker: u8 = 0xa5;
/// Where the 8-byte window starts in a 24-byte buffer: the middle, and
/// three offsets no integer wider than a byte is aligned at.
const window_offsets = [_]usize{ 8, 7, 9, 3 };

// ---- the table -------------------------------------------------------------

test "the table built from the Zig functions dumps as the recorded C table" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try repr.dumpOps(test_table, &out.writer);
    try std.testing.expectEqualStrings(@embedFile("p6int_vtable_c.tsv"), out.written());
    // The dump says `own` for any function in the allocate slot; it has to
    // be the collector's (serialization.c allocates boot int boxes with it).
    try expectEqual(@intFromPtr(&c.MVM_gc_allocate_object), @intFromPtr(test_table.allocate.?));
}

// ---- the layouts -----------------------------------------------------------

extern fn moar_probe_sizeof_p6int_body() usize;
extern fn moar_probe_sizeof_p6int() usize;
extern fn moar_probe_sizeof_p6int_repr_data() usize;
extern fn moar_probe_offsetof_p6int_body_value() usize;
extern fn moar_probe_offsetof_p6int_repr_data_bits() usize;
extern fn moar_probe_offsetof_p6int_repr_data_is_unsigned() usize;
extern fn moar_probe_offsetof_p6int_repr_data_storage_spec() usize;
extern fn moar_probe_alignof_int(bits: c_int) usize;

test "translate-c's P6int structs have the C compiler's layout" {
    try expectEqual(moar_probe_sizeof_p6int_body(), @sizeOf(c.MVMP6intBody));
    try expectEqual(moar_probe_sizeof_p6int(), @sizeOf(c.MVMP6int));
    try expectEqual(moar_probe_sizeof_p6int_repr_data(), @sizeOf(ReprData));
    try expectEqual(moar_probe_offsetof_p6int_body_value(), @as(usize, @intCast(shared.valueOffset(c.MVMP6int))));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_bits(), @offsetOf(ReprData, "bits"));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_is_unsigned(), @offsetOf(ReprData, "is_unsigned"));
    try expectEqual(moar_probe_offsetof_p6int_repr_data_storage_spec(), @offsetOf(ReprData, "storage_spec"));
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

                    // Inside another body (Review Focus 1): only the
                    // width's bytes of the window change, at any offset, and
                    // a read takes only those bytes (the ones after them
                    // are the marker, which a wider read would return).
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

test "a width the REPR data holds after a failed compose is stored as one byte" {
    // p6-differences.md D1 and D4: compose stores the width before it
    // checks it, so 3, 128, 0 or a negative number can be what the
    // functions switch on. The REPR data is set by hand here (the compose
    // that leaves it so throws).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const int_type = newIntType(tc);
    const st = int_type.st;
    const library = &st.*.REPR.*.box_funcs;
    for ([_]i16{ 3, 128, 0, -9, -32768, 63, 65, 31, 33, 15, 17 }) |left_bits| {
        errdefer std.debug.print("bits {d}\n", .{left_bits});
        reprDataOf(int_type).bits = left_bits;
        for (edge_values) |value| {
            var zig_buffer: [24]u8 = @splat(marker);
            var library_buffer: [24]u8 = @splat(marker);
            var expected_buffer: [24]u8 = @splat(marker);
            expected_buffer[9] = @truncate(value);
            set_int(tc, st, null, &zig_buffer[9], @bitCast(value));
            library.set_int.?(tc, st, null, &library_buffer[9], @bitCast(value));
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
            try expectEqualSlices(u8, &library_buffer, &zig_buffer);
            try expectEqual(signedRead(value, 1), get_int(tc, st, null, &zig_buffer[9]));
            try expectEqual(unsignedRead(value, 1), get_uint(tc, st, null, &zig_buffer[9]));
            zig_buffer = @splat(marker);
            set_uint(tc, st, null, &zig_buffer[9], value);
            try expectEqualSlices(u8, &expected_buffer, &zig_buffer);
        }
    }
    reprDataOf(int_type).bits = 64;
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

test "get_storage_spec: a composed type's own spec, and the default for bits 0 and for no REPR data" {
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

    // `bits` 0, which a failed compose leaves (C6): the default, whatever
    // the type's own spec says, as the library answers.
    const zero_type = composedType(tc, 16, true);
    reprDataOf(zero_type).bits = 0;
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(int.getStorageSpec(tc, zero_type.st)));
    try expectSameSpec(storageSpecOf(tc, zero_type), int.getStorageSpec(tc, zero_type.st));
    reprDataOf(zero_type).bits = 16;

    // An STable without REPR data (a stub never deserialized): the default.
    var stub_st = std.mem.zeroes(c.MVMSTable);
    try expectEqual(@intFromPtr(default_spec), @intFromPtr(int.getStorageSpec(tc, &stub_st)));
}

// ---- compose ---------------------------------------------------------------

test "compose leaves the REPR data the library's compose leaves" {
    // Each row is a sequence of composes on one type; after every step the
    // type composed by the Zig function and its twin composed by the linked
    // library hold the same width, signedness and spec. Only widths the
    // check accepts: a refused one throws (the differential's `compose.*`).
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
        // Every legal width, signed and unsigned.
        &.{ .{ .bits = 1, .expected_bits = 1 }, .{ .bits = 2, .unsigned = 1 }, .{ .bits = 4 }, .{ .bits = 8, .unsigned = 0 } },
        &.{ .{ .bits = 16, .unsigned = 1 }, .{ .bits = 32 }, .{ .bits = 64, .unsigned = 0 }, .{ .bits = 8 } },
        // The C type codes (D6): char, short, int, long, long long, size_t,
        // bool, atomic.
        &.{
            .{ .bits = -1, .expected_bits = 8 },  .{ .bits = -2, .expected_bits = 16 }, .{ .bits = -3, .expected_bits = 32 },
            .{ .bits = -4, .expected_bits = 64 }, .{ .bits = -5, .expected_bits = 64 }, .{ .bits = -6, .expected_bits = 64 },
            .{ .bits = -7, .expected_bits = 8 },  .{ .bits = -8, .expected_bits = 64 },
        },
        // A value that is legal only after the narrowing to 16 bits (C1),
        // and one that narrows to a C type code.
        &.{
            .{ .bits = 65536 + 16, .expected_bits = 16 },    .{ .bits = 3 * 65536 + 1, .expected_bits = 1 },
            .{ .bits = -65536 + 32, .expected_bits = 32 },   .{ .bits = 65535, .expected_bits = 8 },
            .{ .bits = 0x1_0000_0040, .expected_bits = 64 }, .{ .bits = 65536 - 2, .expected_bits = 16 },
        },
        // `integer` without `bits` resets the width to 64 (C2).
        &.{ .{ .bits = 16, .unsigned = 1 }, .{ .expected_bits = 64, .expected_unsigned = 1 } },
        &.{ .{ .bits = 8 }, .{ .unsigned = 1, .expected_bits = 64, .expected_unsigned = 1 } },
        // No `integer` key, a null under it, a null in place of the hash:
        // nothing is read and the spec is made again from what is there.
        &.{
            .{ .bits = 16, .unsigned = 1 },
            .{ .shape = .empty_hash, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .shape = .vm_null, .expected_bits = 16, .expected_unsigned = 1 },
            .{ .shape = .integer_null, .expected_bits = 16, .expected_unsigned = 1 },
        },
        // `unsigned` is narrowed to 16 bits and is sticky (C3, D3).
        &.{
            .{ .bits = 32, .unsigned = 256, .expected_unsigned = 256 },     .{ .bits = 8, .expected_unsigned = 256 },
            .{ .bits = 8, .unsigned = 65536, .expected_unsigned = 0 },      .{ .bits = 8, .unsigned = -1, .expected_unsigned = -1 },
            .{ .bits = 8, .unsigned = 32768, .expected_unsigned = -32768 },
        },
        // On a type never composed before.
        &.{.{ .shape = .empty_hash, .expected_bits = 64, .expected_unsigned = 0 }},
        &.{.{ .unsigned = 2, .expected_bits = 64, .expected_unsigned = 2 }},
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
        }
    }
}

test "compose after a failed compose makes the spec from the width that was left" {
    // D13: with no `integer` key nothing is checked, and the spec is made
    // from whatever `bits` holds unless that is 0. The rejected width is
    // put there by hand (the compose that leaves it throws).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    for ([_]i16{ 3, 128, -9, 0 }) |left_bits| {
        errdefer std.debug.print("bits {d}\n", .{left_bits});
        const zig_type = composedType(tc, 16, true);
        const library_type = composedType(tc, 16, true);
        reprDataOf(zig_type).bits = left_bits;
        reprDataOf(library_type).bits = left_bits;
        const empty_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
        int.compose(tc, zig_type.st, empty_info);
        c.MVM_repr_compose(tc, library_type, empty_info);
        try expectSameReprData(reprDataOf(library_type), reprDataOf(zig_type));
        // 0 leaves the old spec (16 bits); any other value is written into
        // the spec as 16 unsigned bits, with a byte's alignment.
        const spec = &reprDataOf(zig_type).storage_spec;
        if (left_bits == 0) {
            try expectEqual(@as(u16, 16), spec.bits);
            try expectEqual(@as(u16, 2), spec.@"align");
        } else {
            try expectEqual(@as(u16, @bitCast(left_bits)), spec.bits);
            try expectEqual(@as(u16, 1), spec.@"align");
        }
    }
}

test "MVMP6int_is_unsigned answers with the 16 bits the REPR data holds" {
    // The function's one caller is a native call with a P6int object in a
    // variadic position (nativecall.c, determine_type_from_arg), and its
    // answer changes nothing a program prints (OB34), so the differential
    // cannot hold it; this does. `unsigned` is narrowed to 16 bits in the
    // REPR data, which the function returns, and to 8 in the storage spec
    // (p6-differences.md C3), and it is sticky across composes (D3).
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

    // What compose was given, the answer, and what the storage spec says:
    // 256 is unsigned by the answer and by the boxed primitive while the
    // spec's 8-bit field reads 0; 65536 is 0 after the narrowing, a signed
    // type; -1 is -1 in 16 bits and 255 in 8.
    const Case = struct { given: i64, answer: i16, spec_is_unsigned: u8, boxed_primitive: u16 };
    const cases = [_]Case{
        .{ .given = 0, .answer = 0, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT },
        .{ .given = 1, .answer = 1, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 2, .answer = 2, .spec_is_unsigned = 2, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 255, .answer = 255, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 256, .answer = 256, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 257, .answer = 257, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 32767, .answer = 32767, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 32768, .answer = -32768, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = -1, .answer = -1, .spec_is_unsigned = 255, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
        .{ .given = 65536, .answer = 0, .spec_is_unsigned = 0, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT },
        .{ .given = 65537, .answer = 1, .spec_is_unsigned = 1, .boxed_primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
    };
    for (cases) |case| {
        for ([_]i64{ 8, 16, 32, 64 }) |bits| {
            const composed_type = newIntType(tc);
            composeInteger(tc, composed_type, bits, case.given);
            const spec = storageSpecOf(tc, composed_type);
            errdefer std.debug.print("unsigned => {d}, bits => {d}\n", .{ case.given, bits });
            try expectEqual(case.answer, c.MVMP6int_is_unsigned(composed_type.st));
            try expectEqual(case.answer, int.isUnsigned(composed_type.st));
            try expectEqual(case.spec_is_unsigned, spec.is_unsigned);
            try expectEqual(case.boxed_primitive, spec.boxed_primitive);
            try expectEqual(@as(u16, @intCast(bits)), spec.bits);
        }
    }

    // Sticky: a later compose without the key keeps the answer, one with
    // the key replaces it.
    const sticky_type = newIntType(tc);
    composeInteger(tc, sticky_type, 16, 256);
    composeInteger(tc, sticky_type, 32, null);
    try expectEqual(@as(i16, 256), c.MVMP6int_is_unsigned(sticky_type.st));
    composeInteger(tc, sticky_type, null, null);
    try expectEqual(@as(i16, 256), c.MVMP6int_is_unsigned(sticky_type.st));
    try expectEqual(@as(i16, 256), int.isUnsigned(sticky_type.st));
    composeInteger(tc, sticky_type, 32, 0);
    try expectEqual(@as(i16, 0), c.MVMP6int_is_unsigned(sticky_type.st));
    try expectEqual(@as(i16, 0), int.isUnsigned(sticky_type.st));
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
    TestHooks.gcFreeReprData(no_tc, &st);

    // A stubbed STable that was never deserialized: the C's MVM_free(NULL).
    var stub_st = std.mem.zeroes(c.MVMSTable);
    TestHooks.gcFreeReprData(no_tc, &stub_st);
    try expect(stub_st.REPR_data == null);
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

    // The VM's own paths reach the Zig functions through the table.
    const box = c.MVM_repr_box_int(tc, zig_type, -5);
    try expectEqual(@intFromPtr(st), @intFromPtr(box.*.st));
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

test "deserializeStableSize sets the size of an MVMP6int" {
    var st = std.mem.zeroes(c.MVMSTable);
    int.deserializeStableSize(no_tc, &st, null);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), st.size);
}

// ---- serialization -----------------------------------------------------------

/// A reader over `bytes` as serialization.c sets one up for an object body
/// (vmarray_serial_test.zig's `OneBuffer`). Not movable once `init` has
/// pointed the reader at its own fields.
const OneBuffer = struct {
    read_buffer: [*c]u8,
    read_offset: c.MVMint32,
    read_end: [*c]u8,
    reader: c.MVMSerializationReader,

    fn init(one_buffer: *OneBuffer, bytes: []u8) void {
        one_buffer.read_buffer = bytes.ptr;
        one_buffer.read_offset = 0;
        one_buffer.read_end = bytes.ptr + bytes.len;
        one_buffer.reader = std.mem.zeroes(c.MVMSerializationReader);
        one_buffer.reader.cur_read_buffer = &one_buffer.read_buffer;
        one_buffer.reader.cur_read_offset = &one_buffer.read_offset;
        one_buffer.reader.cur_read_end = &one_buffer.read_end;
    }
};

/// A writer as serialization.c sets one up: an `MVM_malloc`ed buffer that
/// `MVM_serialization_write_*` grows with `MVM_realloc`.
const GrowBuffer = struct {
    write_buffer: [*c]u8,
    write_offset: c.MVMuint32,
    write_limit: c.MVMuint32,
    writer: c.MVMSerializationWriter,

    fn init(grow_buffer: *GrowBuffer) void {
        grow_buffer.write_limit = 32;
        grow_buffer.write_buffer = @ptrCast(c.MVM_malloc(grow_buffer.write_limit));
        grow_buffer.write_offset = 0;
        grow_buffer.writer = std.mem.zeroes(c.MVMSerializationWriter);
        grow_buffer.writer.cur_write_buffer = &grow_buffer.write_buffer;
        grow_buffer.writer.cur_write_offset = &grow_buffer.write_offset;
        grow_buffer.writer.cur_write_limit = &grow_buffer.write_limit;
    }
    fn written(grow_buffer: *const GrowBuffer) []u8 {
        return grow_buffer.write_buffer[0..grow_buffer.write_offset];
    }
    fn deinit(grow_buffer: *GrowBuffer) void {
        c.MVM_free(grow_buffer.write_buffer);
    }
};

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
        // 256 and -1: unsigned by the 16 bits, 0 and 255 in the spec (C3).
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

test "deserialize_repr_data narrows the width and the signedness to 16 bits before it checks the width" {
    // p6-differences.md D14: the reader's 64-bit integers go into the REPR
    // data's 16-bit fields, and the check looks at the field. No build
    // serializes such a blob (`serialize_repr_data` writes the 16-bit
    // fields), so these are made by hand: the width and the signedness as
    // written, and what they are after the narrowing. Only widths the check
    // then accepts: a refused one throws.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const library_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int);

    const Row = struct { written_bits: i64, written_unsigned: i64, bits: i16, is_unsigned: i16 };
    const rows = [_]Row{
        .{ .written_bits = 65536 + 16, .written_unsigned = 65537, .bits = 16, .is_unsigned = 1 },
        .{ .written_bits = 3 * 65536 + 64, .written_unsigned = 65536, .bits = 64, .is_unsigned = 0 },
        .{ .written_bits = -65536 + 8, .written_unsigned = 65536 + 256, .bits = 8, .is_unsigned = 256 },
        .{ .written_bits = 0x1_0000_0001, .written_unsigned = -1, .bits = 1, .is_unsigned = -1 },
        .{ .written_bits = 32, .written_unsigned = 32768, .bits = 32, .is_unsigned = -32768 },
    };
    for (rows) |row| {
        errdefer std.debug.print("bits written as {d}, unsigned as {d}\n", .{ row.written_bits, row.written_unsigned });
        var blob: GrowBuffer = undefined;
        blob.init();
        defer blob.deinit();
        c.MVM_serialization_write_int(tc, &blob.writer, row.written_bits);
        c.MVM_serialization_write_int(tc, &blob.writer, row.written_unsigned);

        // The Zig function, through the table's slot, over the testing
        // allocator.
        var zig_buffer: OneBuffer = undefined;
        zig_buffer.init(blob.written());
        var zig_st = std.mem.zeroes(c.MVMSTable);
        test_table.deserialize_repr_data.?(tc, &zig_st, &zig_buffer.reader);
        defer test_table.gc_free_repr_data.?(tc, &zig_st);
        try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), zig_buffer.read_offset);
        const zig_repr_data: *const ReprData = @ptrCast(@alignCast(zig_st.REPR_data.?));
        try expectEqual(row.bits, zig_repr_data.bits);
        try expectEqual(row.is_unsigned, zig_repr_data.is_unsigned);
        try expectEqual(@as(u16, @bitCast(row.bits)), zig_repr_data.storage_spec.bits);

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

    // deserialize_stable_size: the size and nothing else; it reads nothing.
    var read_st = std.mem.zeroes(c.MVMSTable);
    test_table.deserialize_stable_size.?(tc, &read_st, &one_buffer.reader);
    try expectEqual(@as(c.MVMuint32, @sizeOf(c.MVMP6int)), read_st.size);
    try expect(read_st.REPR_data == null);
    try expectEqual(@as(c.MVMint32, 0), one_buffer.read_offset);

    // deserialize_repr_data: the REPR data and nothing else; it reads the
    // two integers.
    read_st.size = 0;
    test_table.deserialize_repr_data.?(tc, &read_st, &one_buffer.reader);
    defer test_table.gc_free_repr_data.?(tc, &read_st);
    try expectEqual(@as(c.MVMuint32, 0), read_st.size);
    try expectEqual(repr_data_length, one_buffer.read_offset);
    const read_repr_data: *const ReprData = @ptrCast(@alignCast(read_st.REPR_data.?));
    const twin_type = composedType(tc, 16, true);
    try expectSameReprData(reprDataOf(twin_type), read_repr_data);

    // deserialize: the value into a box of the type just read, narrowed to
    // its 16 bits; it reads the third integer.
    const read_box: *Object = c.MVM_repr_alloc_init(tc, twin_type);
    test_table.deserialize.?(tc, &read_st, read_box, bodyOf(read_box), &one_buffer.reader);
    try expectEqual(@as(c.MVMint32, @intCast(blob.written().len)), one_buffer.read_offset);
    try expectEqualSlices(u8, &.{ 0xfe, 0xff, 0, 0, 0, 0, 0, 0 }, bodyBytes(read_box));
}
