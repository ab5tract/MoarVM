//! Root of the `moar_zig` object. Each implementation file listed in the
//! [zig] section of build/sources.list must be referenced here so that its
//! `export fn`s are emitted; the build checks this. The [zig-gc] files are
//! imported only with -Dzig-gc (the default); without it src/gc stays C.
//! A [zig-reprs] file is imported only if -Dzig-reprs selected its REPR
//! (the default with the Zig collector selects all of them, `false` none,
//! a list of names those named); a REPR not selected stays C.
//! The debugger helpers are imported only with -Ddebug-helpers.
//! `MVM_zig_repr_ops` is exported in every selection: the marker by which a
//! test tells which REPR tables of the library are Zig (`zig_repr_ops`).
const std = @import("std");
const zig_options = @import("zig_options");
const repr = @import("6model/repr.zig");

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

/// The marker: the address of the Zig table of each REPR that -Dzig-reprs
/// selected, and null for a REPR this build has in C (`repr.ZigReprOps`,
/// one field per [zig-reprs] line). Exported as `MVM_zig_repr_ops`,
/// whatever the selection, so that the libraries of two selections export
/// the same names; with -Dzig-reprs=false every entry is null. Nothing in
/// the VM reads it. A test linked against the library holds the table the
/// library hands out for a REPR to it (test/p6_support.zig,
/// `expectLinkedTableAsSelected`): the C's table and the Zig one dump
/// alike and behave alike, so nothing else says which one was linked.
///
/// An entry reads its REPR's file only under `reprSelected`, as the
/// import lines below do, so an unselected REPR's file is not compiled.
const zig_repr_ops: repr.ZigReprOps = .{
    .VMArray = if (reprSelected("VMArray")) @import("6model/reprs/VMArray.zig").ops_table else null,
    .P6int = if (reprSelected("P6int")) @import("6model/reprs/P6int.zig").ops_table else null,
    .P6num = if (reprSelected("P6num")) @import("6model/reprs/P6num.zig").ops_table else null,
    .P6str = if (reprSelected("P6str")) @import("6model/reprs/P6str.zig").ops_table else null,
    .P6opaque = if (reprSelected("P6opaque")) @import("6model/reprs/P6opaque.zig").ops_table else null,
};

comptime {
    // A selected REPR without an entry would be one the tests cannot hold
    // the library to.
    for (zig_options.zig_reprs) |selected_name| {
        if (!@hasField(repr.ZigReprOps, selected_name))
            @compileError("src/zig/root.zig: the selected REPR " ++ selected_name ++ " has no entry in MVM_zig_repr_ops (repr.ZigReprOps)");
    }
    // Default visibility under -Dlto too: it is read from outside the
    // library only.
    @export(&zig_repr_ops, .{ .name = "MVM_zig_repr_ops", .visibility = .default });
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
