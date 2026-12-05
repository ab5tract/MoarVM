//! What the tests of the three native box REPRs share (p6int_test.zig,
//! p6num_test.zig, p6str_test.zig): the allocator source of the tests, the
//! marker-filled buffers that stand for another object's body, and a
//! comparison of storage specs. The reader and the writer set up as
//! serialization.c sets them up for one object are in
//! serialization_support.zig, which the array's tests use too; they are
//! passed on here under the same names.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const serialization_support = @import("serialization_support.zig");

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
