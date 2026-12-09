//! Tests of moar.h's `ALIGNOF`: for each type src/ applies it to, the value
//! equals the padding before the type in a struct (what the REPRs' storage
//! specs, P6opaque's layouts and the nursery's section size rely on) and
//! Zig's `@alignOf` of the translated type (what the Zig REPRs use). OB35,
//! traces llm/bench/cfix-open-bugs.md; the record is traces
//! llm/bench/kb-small.md.
//!
//! The values come from the probes of src/zig/test/layout_probe.c, compiled
//! as libmoar's C. In the safe test build (`-Doptimize=safe`, whose test C
//! has the undefined-behaviour sanitizer) the first probe trapped while
//! `ALIGNOF` measured the padding through a null pointer; it is `_Alignof`
//! now. The build itself checks the same equalities at compile time
//! (src/moar.c), on every target, which this test cannot.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;

const expectEqual = std.testing.expectEqual;

/// One type `ALIGNOF` is applied to: its probe name in layout_probe.c and
/// the translated type.
fn Probe(comptime name: []const u8, comptime T: type) type {
    return struct {
        const probe_name = name;
        const Translated = T;
        fn macroValue() usize {
            return @extern(*const fn () callconv(.c) usize, .{ .name = "moar_probe_alignof_macro_" ++ name })();
        }
        fn paddingValue() usize {
            return @extern(*const fn () callconv(.c) usize, .{ .name = "moar_probe_alignof_padding_" ++ name })();
        }
    };
}

const probes = .{
    Probe("pointer", ?*anyopaque),
    Probe("object_pointer", ?*c.MVMObject),
    Probe("int64", c.MVMint64),
    Probe("int32", c.MVMint32),
    Probe("int16", c.MVMint16),
    Probe("int8", c.MVMint8),
    Probe("num64", c.MVMnum64),
    Probe("num32", c.MVMnum32),
    Probe("ao_t", c.AO_t),
    Probe("native_call_body", c.MVMNativeCallBody),
    Probe("p6bigint_body", c.MVMP6bigintBody),
};

test "ALIGNOF equals the padding before the type and Zig's @alignOf" {
    inline for (probes) |probe| {
        errdefer std.debug.print("type {s}\n", .{probe.probe_name});
        const macro_value = probe.macroValue();
        try expectEqual(probe.paddingValue(), macro_value);
        try expectEqual(@as(usize, @alignOf(probe.Translated)), macro_value);
    }
}
