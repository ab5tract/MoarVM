//! The libmoar-linked test root of the GC port (`zig build unit-test`,
//! binary `gc-test`): the tests of the ports under `test/`, which boot a real
//! VM. The root sits in this directory because a module's files must lie
//! under its root file's directory.
const builtin = @import("builtin");

/// glibc's assert.h declares `__assert_single_arg` and never defines it:
/// assert() names it only inside a sizeof, which is not evaluated. The
/// debug info of a Debug build still refers to it, through the C inline
/// functions translated for this root that assert, and the test binary
/// then fails to link ("undefined symbol: __assert_single_arg"). Nothing
/// calls it; this definition exists for the linker, in Debug only.
fn assertSingleArgForTheLinker(value: bool) callconv(.c) bool {
    return value;
}
comptime {
    if (builtin.mode == .debug) @export(&assertSingleArgForTheLinker, .{ .name = "__assert_single_arg" });
}

test {
    // First: its panic test must be the first test the child runs.
    _ = @import("test/view_test.zig");
    _ = @import("test/worklist_test.zig");
    _ = @import("test/allocation_test.zig");
    _ = @import("test/gen2_test.zig");
    _ = @import("test/roots_test.zig");
    _ = @import("test/collect_test.zig");
    _ = @import("test/small_test.zig");
    _ = @import("test/orchestrate_test.zig");
}
