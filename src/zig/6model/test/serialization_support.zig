//! A serialization reader and a writer for the REPR tests, each set up as
//! src/6model/serialization.c sets one up for one object, so that a test
//! can call a REPR's `serialize` and `deserialize` (and the library's
//! `MVM_serialization_read_*` and `_write_*`) on bytes of its own. Used by
//! the array's tests (vmarray_serial_test.zig) and, through
//! p6_support.zig, by those of the three native box REPRs.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

/// A reader over `bytes` as serialization.c sets one up for an object
/// body: the current buffer, offset and end. Not movable once `init` has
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
/// `MVM_serialization_write_*` grows with `MVM_realloc`. It starts at 16
/// bytes and grows when a write would pass its end, so a test that writes
/// more than 16 bytes (three 64-bit numbers, or two 9-byte integers) grows
/// it; two 64-bit numbers fill it exactly and do not.
pub const GrowBuffer = struct {
    write_buffer: [*c]u8,
    write_offset: c.MVMuint32,
    write_limit: c.MVMuint32,
    writer: c.MVMSerializationWriter,

    pub fn init(grow_buffer: *GrowBuffer) void {
        grow_buffer.write_limit = 16;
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
