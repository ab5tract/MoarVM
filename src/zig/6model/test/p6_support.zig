//! What the tests of the three native box REPRs share (p6int_test.zig,
//! p6num_test.zig, p6str_test.zig): the allocator source of the tests, the
//! marker-filled buffers that stand for another object's body, a comparison
//! of storage specs, and a reader and a writer set up as serialization.c
//! sets them up for one object.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const expectEqual = std.testing.expectEqual;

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

/// A reader over `bytes` as serialization.c sets one up for an object body
/// (vmarray_serial_test.zig's `OneBuffer`). Not movable once `init` has
/// pointed the reader at its own fields.
pub const OneBuffer = struct {
    read_buffer: [*c]u8,
    read_offset: c.MVMint32,
    read_end: [*c]u8,
    reader: c.MVMSerializationReader,

    pub fn init(one_buffer: *OneBuffer, bytes: []u8) void {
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
pub const GrowBuffer = struct {
    write_buffer: [*c]u8,
    write_offset: c.MVMuint32,
    write_limit: c.MVMuint32,
    writer: c.MVMSerializationWriter,

    pub fn init(grow_buffer: *GrowBuffer) void {
        grow_buffer.write_limit = 32;
        grow_buffer.write_buffer = @ptrCast(c.MVM_malloc(grow_buffer.write_limit));
        grow_buffer.write_offset = 0;
        grow_buffer.writer = std.mem.zeroes(c.MVMSerializationWriter);
        grow_buffer.writer.cur_write_buffer = &grow_buffer.write_buffer;
        grow_buffer.writer.cur_write_offset = &grow_buffer.write_offset;
        grow_buffer.writer.cur_write_limit = &grow_buffer.write_limit;
    }
    pub fn written(grow_buffer: *const GrowBuffer) []u8 {
        return grow_buffer.write_buffer[0..grow_buffer.write_offset];
    }
    pub fn deinit(grow_buffer: *GrowBuffer) void {
        c.MVM_free(grow_buffer.write_buffer);
    }
};
