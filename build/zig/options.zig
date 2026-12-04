const std = @import("std");

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    jit: bool,
    static: bool,
    mimalloc: bool,
    zstd: bool,
    /// Compile the Zig implementations listed in build/sources.list's [zig]
    /// section and drop the C files they replace.
    zig_impl: bool,
    /// Also compile the garbage collector's Zig files from the [zig-gc]
    /// section and drop src/gc's C files; false is the C-collector control
    /// (the other Zig implementations stay on). Needs `zig_impl`.
    zig_gc: bool,
    /// Which Zig REPRs of the [zig-reprs] section to compile in place of
    /// the C files they replace: all of them, none (every REPR in C while
    /// the collector and the other Zig implementations stay on), or the
    /// ones named. `.all` and `.names` need `zig_impl` and `zig_gc`.
    zig_reprs: ReprSelection,
    /// Use an existing <dir>/gen/config.h (the Perl build's) instead of the
    /// generated one. Only the `zig-objects` step is supported in this mode.
    config_h: ?[]const u8,
    /// Strip symbols from libmoar's C objects and the Zig object; null means
    /// the default (strip unless debug). `-Dstrip=false` keeps them for
    /// `perf report`/`perf annotate` without changing the generated code.
    strip: ?bool,
    /// Full link-time optimisation for libmoar and the moar_zig object, so
    /// the LTO link binds the hash engine's exports locally and can inline
    /// the small ones (iteration); the lookup exports are still called.
    /// On by default except in debug, so the LTO path (protected exports,
    /// bitcode object) is the one every build exercises; `-Dlto=false`
    /// turns it off for a faster link.
    lto: bool,
    /// Diagnostic build: compile the hash engine's statistics hooks in
    /// (src/zig/core/hash/stats.zig) and keep debug info and symbols so the
    /// dump's call sites can be resolved; forces `strip` off.
    hash_stats: bool,
    /// Compile the Unicode tables' Swiss set into libmoar (`-Duni-swiss`).
    uni_swiss: bool,
    /// Prefix of an installed MoarVM + nqp (`<P>/bin/nqp-m`) for the
    /// `strategy-test` step; when set, `zig build test` runs it too.
    nqp_prefix: ?[]const u8,
    /// MVM_GC_DEBUG for every C compile and the translate-c step (0-3, see
    /// src/gc/debug.h); 1 and up also compile in the per-collection log
    /// ($MVM_GC_LOG) and the RSS pin ($MVM_GC_DEBUG_RSS).
    gc_debug: u8,
    /// MVM_NURSERY_SIZE (src/gc/collect.h), the maximum nursery size in
    /// bytes; a small value is the GC stress configuration.
    nursery_size: u32,
};

pub const gc_debug_default: u8 = 0;
pub const nursery_size_default: u32 = 16777216;
pub const gc_debug_range_message = "-Dgc-debug must be 0..3";

/// The -Dgc-debug value, defaulted; MVM_GC_DEBUG has levels 0..3 only.
pub fn gcDebugLevel(raw: ?u8) error{GcDebugOutOfRange}!u8 {
    const v = raw orelse gc_debug_default;
    if (v > 3) return error.GcDebugOutOfRange;
    return v;
}

pub const zig_gc_needs_zig_impl_message = "-Dzig-gc needs -Dzig-impl=true (with -Dzig-impl=false the collector is C already)";

/// The -Dzig-gc value: defaults to true with the Zig implementations on;
/// with them off the collector is C and an explicit -Dzig-gc is an error.
pub fn zigGc(zig_impl: bool, given: ?bool) error{ZigGcNeedsZigImpl}!bool {
    if (zig_impl) return given orelse true;
    if (given != null) return error.ZigGcNeedsZigImpl;
    return false;
}

/// What -Dzig-reprs selects among the lines of the [zig-reprs] section of
/// build/sources.list.
pub const ReprSelection = union(enum) {
    /// Every line (`-Dzig-reprs=true`, and the default with the Zig collector).
    all,
    /// No line (`-Dzig-reprs=false`): every REPR stays C.
    none,
    /// The lines whose Zig file is `<name>.zig` for one of these names
    /// (`-Dzig-reprs=VMArray`, or several separated by commas), in the
    /// order given. Whether each name matches a line is checked by
    /// `sources.applyZig`, which has the section.
    names: []const []const u8,
};

pub const zig_reprs_needs_zig_gc_message = "-Dzig-reprs needs -Dzig-impl=true and -Dzig-gc=true (the Zig REPRs call the Zig collector)";
pub const zig_reprs_empty_name_message = "-Dzig-reprs has an empty REPR name; give true, false, or REPR names separated by commas (-Dzig-reprs=VMArray)";

/// The -Dzig-reprs value. Not given: every REPR with the Zig
/// implementations and the Zig collector both on, none with either off.
/// "true" is every REPR and "false" none; anything else is a list of REPR
/// names separated by commas, and an empty name in it (also an empty value)
/// is an error. Asking for any Zig REPR with the Zig implementations or the
/// Zig collector off is an error (they call the Zig collector's worklist
/// directly); "false" is always accepted. The names are slices of `given`.
pub fn zigReprs(
    allocator: std.mem.Allocator,
    zig_impl: bool,
    zig_gc: bool,
    given: ?[]const u8,
) error{ ZigReprsNeedsZigGc, ZigReprsEmptyName, OutOfMemory }!ReprSelection {
    const collector_is_zig = zig_impl and zig_gc;
    const value = given orelse return if (collector_is_zig) .all else .none;
    if (std.mem.eql(u8, value, "false")) return .none;
    if (!collector_is_zig) return error.ZigReprsNeedsZigGc;
    if (std.mem.eql(u8, value, "true")) return .all;
    var names: std.ArrayList([]const u8) = .empty;
    var name_iterator = std.mem.splitScalar(u8, value, ',');
    while (name_iterator.next()) |name| {
        if (name.len == 0) return error.ZigReprsEmptyName;
        try names.append(allocator, name);
    }
    return .{ .names = try names.toOwnedSlice(allocator) };
}

/// The -Dnursery-size value, defaulted.
pub fn nurserySize(raw: ?u32) u32 {
    return raw orelse nursery_size_default;
}

pub fn parse(b: *std.Build) Options {
    var target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_model = .baseline },
    });
    // On x86_64 the default CPU is x86-64-v3 (the AVX2 class: Haswell and
    // Zen and everything after them), not the generic baseline gcc defaults
    // to: the hash engine's group probes and the hot paths vectorise with
    // it. -Dcpu=baseline restores the generic build, -Dcpu=native tunes
    // for the host. The Perl build passes the same level through -march
    // (Configure.pl --march), so the two builds stay in sync.
    if (target.result.cpu.arch == .x86_64 and !b.user_input_options.contains("cpu")) {
        var query = target.query;
        query.cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 };
        target = b.resolveTargetQuery(query);
    }
    // Perl's Configure.pl defaults to --optimize (-O3); match that. Pass
    // -Doptimize=debug for a -g style build.
    const optimize = b.option(std.lang.Optimize, "optimize", "Prioritize performance, safety, or binary size (default fast)") orelse .fast;

    const x86_64 = target.result.cpu.arch == .x86_64;
    const jit = b.option(bool, "jit", "Build the x86-64 JIT compiler (default: true on x86_64)") orelse x86_64;
    if (jit and !x86_64) std.process.fatal(
        "the JIT is only available on x86_64 (target is {s}); build with -Djit=false",
        .{@tagName(target.result.cpu.arch)},
    );

    const config_h = b.option([]const u8, "config-h", "Path to an existing gen/config.h to build the Zig implementations against (the Perl build passes src/gen/config.h); only `zig build zig-objects` is supported with it");
    if (config_h) |p| {
        if (!std.mem.endsWith(u8, p, "gen/config.h")) std.process.fatal("-Dconfig-h must end in gen/config.h, got {s}", .{p});
    }

    const strip = b.option(bool, "strip", "Strip symbols from libmoar and the Zig object (default: true unless -Doptimize=debug); false keeps them for perf");
    const hash_stats = b.option(bool, "hash-stats", "Diagnostic build with the hash engine's statistics (dump to $MVM_HASH_STATS/<pid>.tsv at exit); keeps debug info, forces -Dstrip=false (default false)") orelse false;

    const gc_debug = gcDebugLevel(b.option(u8, "gc-debug", "MVM_GC_DEBUG level 0..3 for the C sources and translate-c; 1 and up compile in the per-collection log ($MVM_GC_LOG) and the RSS pin ($MVM_GC_DEBUG_RSS) (default 0)")) catch
        std.process.fatal("{s}", .{gc_debug_range_message});
    const nursery_size = nurserySize(b.option(u32, "nursery-size", "MVM_NURSERY_SIZE, the maximum nursery size in bytes; small values stress the GC (default 16777216)"));

    const uni_swiss = b.option(bool, "uni-swiss", "Compile the Swiss set (strategy 1) of the Unicode hash tables into libmoar; no internal site uses it, the uni benchmark and the strategy tests do (default false)") orelse false;

    const zig_impl = b.option(bool, "zig-impl", "Build the Zig implementations from the [zig] section of build/sources.list in place of the C files they replace (default true)") orelse true;
    const zig_gc = zigGc(zig_impl, b.option(bool, "zig-gc", "Build the Zig garbage collector from the [zig-gc] section of build/sources.list (default true); false keeps src/gc in C while the other Zig implementations stay Zig: the control of every GC comparison. Needs -Dzig-impl=true")) catch
        std.process.fatal("{s}", .{zig_gc_needs_zig_impl_message});
    const zig_reprs = zigReprs(b.allocator, zig_impl, zig_gc, b.option([]const u8, "zig-reprs", "Which Zig REPRs of the [zig-reprs] section of build/sources.list to build in place of their C files: true (every line; the default with the Zig collector), false (none: those REPRs stay C while the collector and the other Zig implementations stay Zig), or REPR names separated by commas, a name being the Zig file's base name without .zig (-Dzig-reprs=VMArray builds that REPR in Zig and leaves the others C; the control of a REPR comparison is the list without the REPR compared). A name that matches no line is an error. Anything but false needs -Dzig-impl=true and -Dzig-gc=true")) catch |err| switch (err) {
        error.ZigReprsNeedsZigGc => std.process.fatal("{s}", .{zig_reprs_needs_zig_gc_message}),
        error.ZigReprsEmptyName => std.process.fatal("{s}", .{zig_reprs_empty_name_message}),
        error.OutOfMemory => @panic("OOM"),
    };

    return .{
        .target = target,
        .optimize = optimize,
        .jit = jit,
        .static = b.option(bool, "static", "Build libmoar as a static library (default: shared)") orelse false,
        .mimalloc = b.option(bool, "mimalloc", "Use the bundled mimalloc allocator (default true)") orelse true,
        .zstd = b.option(bool, "zstd", "Link the system libzstd and use heap snapshot format 3 (default true)") orelse true,
        .zig_impl = zig_impl,
        .zig_gc = zig_gc,
        .zig_reprs = zig_reprs,
        .config_h = config_h,
        .hash_stats = hash_stats,
        .uni_swiss = uni_swiss,
        .gc_debug = gc_debug,
        .nursery_size = nursery_size,
        .strip = if (hash_stats) false else strip,
        .lto = b.option(bool, "lto", "Full link-time optimisation for libmoar and the Zig object (default: true unless -Doptimize=debug); false links about three times faster") orelse (optimize != .debug),
        .nqp_prefix = b.option([]const u8, "nqp-prefix", "Prefix of an installed MoarVM and nqp (<P>/bin/nqp-m) for `zig build strategy-test`; when given, `zig build test` runs that step too"),
    };
}

test "gc-debug and nursery-size default and parse" {
    try std.testing.expectEqual(@as(u8, 0), try gcDebugLevel(null));
    try std.testing.expectEqual(@as(u32, 16777216), nurserySize(null));
    try std.testing.expectEqual(@as(u8, 3), try gcDebugLevel(3));
    try std.testing.expectEqual(@as(u32, 524288), nurserySize(524288));
    try std.testing.expectError(error.GcDebugOutOfRange, gcDebugLevel(4));
    try std.testing.expectEqualStrings("-Dgc-debug must be 0..3", gc_debug_range_message);
}

test "zig-gc needs zig-impl" {
    try std.testing.expectEqual(true, try zigGc(true, null));
    try std.testing.expectEqual(true, try zigGc(true, true));
    try std.testing.expectEqual(false, try zigGc(true, false));
    try std.testing.expectEqual(false, try zigGc(false, null));
    try std.testing.expectError(error.ZigGcNeedsZigImpl, zigGc(false, true));
    try std.testing.expectError(error.ZigGcNeedsZigImpl, zigGc(false, false));
}

test "zig-reprs: true, false, a list of names, and the Zig collector rule" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();
    try std.testing.expectEqual(ReprSelection.all, try zigReprs(arena_allocator, true, true, null));
    try std.testing.expectEqual(ReprSelection.all, try zigReprs(arena_allocator, true, true, "true"));
    try std.testing.expectEqual(ReprSelection.none, try zigReprs(arena_allocator, true, true, "false"));
    try std.testing.expectEqual(ReprSelection.none, try zigReprs(arena_allocator, true, false, null));
    try std.testing.expectEqual(ReprSelection.none, try zigReprs(arena_allocator, true, false, "false"));
    try std.testing.expectEqual(ReprSelection.none, try zigReprs(arena_allocator, false, false, null));
    const selection = try zigReprs(arena_allocator, true, true, "VMArray,P6int");
    try std.testing.expectEqual(@as(usize, 2), selection.names.len);
    try std.testing.expectEqualStrings("VMArray", selection.names[0]);
    try std.testing.expectEqualStrings("P6int", selection.names[1]);
    const single_name = try zigReprs(arena_allocator, true, true, "VMArray");
    try std.testing.expectEqual(@as(usize, 1), single_name.names.len);
    try std.testing.expectEqualStrings("VMArray", single_name.names[0]);
    try std.testing.expectError(error.ZigReprsNeedsZigGc, zigReprs(arena_allocator, true, false, "true"));
    try std.testing.expectError(error.ZigReprsNeedsZigGc, zigReprs(arena_allocator, true, false, "VMArray"));
    try std.testing.expectError(error.ZigReprsNeedsZigGc, zigReprs(arena_allocator, false, false, "true"));
    try std.testing.expectError(error.ZigReprsEmptyName, zigReprs(arena_allocator, true, true, "VMArray,"));
    try std.testing.expectError(error.ZigReprsEmptyName, zigReprs(arena_allocator, true, true, ""));
    try std.testing.expectError(error.ZigReprsEmptyName, zigReprs(arena_allocator, true, true, ",VMArray"));
    try std.testing.expectEqualStrings("-Dzig-reprs needs -Dzig-impl=true and -Dzig-gc=true (the Zig REPRs call the Zig collector)", zig_reprs_needs_zig_gc_message);
}
