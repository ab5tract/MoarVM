//! Root of the `moar_zig` object. Each implementation file listed in the
//! [zig] section of build/sources.list must be referenced here so that its
//! `export fn`s are emitted; the build checks this. The [zig-gc] files are
//! imported only with -Dzig-gc (the default); without it src/gc stays C.
//! A [zig-reprs] file is imported only if -Dzig-reprs selected its REPR
//! (the default with the Zig collector selects all of them, `false` none,
//! a list of names those named); a REPR not selected stays C.
//! The debugger helpers are imported only with -Ddebug-helpers.
const std = @import("std");
const zig_options = @import("zig_options");

/// Whether this build has the REPR `repr_name` in Zig: true when
/// `repr_name` is one of the names in `zig_options.zig_reprs`, the list
/// build.zig makes from the [zig-reprs] lines -Dzig-reprs selected (a
/// line's name is its Zig file's base name without `.zig`). Evaluated at
/// compile time in the block below, so an unselected REPR's file is never
/// compiled: with `zig_reprs` = { "VMArray" }, `reprSelected("VMArray")` is
/// true and VMArray.zig's exports are emitted; with an empty `zig_reprs`
/// (-Dzig-reprs=false) it is false and the array's symbols come from
/// VMArray.c.
fn reprSelected(comptime repr_name: []const u8) bool {
    for (zig_options.zig_reprs) |selected_name| {
        if (std.mem.eql(u8, selected_name, repr_name)) return true;
    }
    return false;
}

comptime {
    _ = @import("platform/time.zig");
    _ = @import("core/intcache.zig");
    _ = @import("core/hash/str_exports.zig");
    _ = @import("core/hash/ptr_exports.zig");
    _ = @import("core/hash/fixkey_exports.zig");
    _ = @import("core/hash/index_exports.zig");
    _ = @import("core/hash/uni_exports.zig");
    if (zig_options.zig_gc) {
        _ = @import("gc/worklist.zig");
        _ = @import("gc/allocation.zig");
        _ = @import("gc/gen2.zig");
        _ = @import("gc/roots.zig");
        _ = @import("gc/collect.zig");
        _ = @import("gc/wb.zig");
        _ = @import("gc/objectid.zig");
        _ = @import("gc/finalize.zig");
        _ = @import("gc/debug.zig");
        _ = @import("gc/orchestrate.zig");
    }
    // One line per [zig-reprs] line of build/sources.list, in this form
    // (the build looks for the line of every selected REPR).
    if (reprSelected("VMArray")) _ = @import("6model/reprs/VMArray.zig");
    if (reprSelected("P6int")) _ = @import("6model/reprs/P6int.zig");
    if (reprSelected("P6num")) _ = @import("6model/reprs/P6num.zig");
    if (reprSelected("P6str")) _ = @import("6model/reprs/P6str.zig");
    if (reprSelected("P6opaque")) _ = @import("6model/reprs/P6opaque.zig");
    // The debugger helpers, with -Ddebug-helpers. The dump of a P6opaque
    // object goes with the Zig P6opaque: where the REPR is C, the C file
    // has its own `MVM_dump_p6opaque` (under DEBUG_HELPERS, which the Perl
    // build's --debug defines and which passes -Ddebug-helpers too), and
    // the two would be one symbol twice.
    if (zig_options.debug_helpers and reprSelected("P6opaque")) _ = @import("6model/reprs/p6opaque/dump.zig");
}
