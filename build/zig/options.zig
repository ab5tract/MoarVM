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
    /// AddressSanitizer build (`-Dasan`): every C file of libmoar, of the
    /// bundled libraries and of `moar` is compiled with
    /// `thirdparty.asan_cflags`, mimalloc is off, and symbols and frame
    /// pointers are kept (forces `strip` off). The Zig object is not
    /// instrumented. See docs/zig-build.md, "AddressSanitizer".
    asan: bool,
    /// Absolute path of the shared AddressSanitizer runtime that libmoar,
    /// `moar` and the test binaries link (zig ships none); null without
    /// `asan`. `-Dasan-runtime`, or the system clang's.
    /// The port was run with clang 23's; see the docs for gcc's.
    asan_runtime: ?[]const u8,
    /// Compile the debugger helpers of the Zig implementations
    /// (`-Ddebug-helpers`). There is one: `MVM_dump_p6opaque`
    /// (src/zig/6model/reprs/p6opaque/dump.zig), which libmoar then
    /// exports when `zig_reprs` selects P6opaque, and which the dump's unit
    /// test is compiled for. It defines nothing for the C files: their
    /// `DEBUG_HELPERS` code stays out of a zig build, so a build whose
    /// P6opaque is C has no dump with or without it.
    debug_helpers: bool,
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

pub const asan_with_mimalloc_message = "-Dasan needs -Dmimalloc=false (AddressSanitizer has to own malloc); leave -Dmimalloc out and -Dasan turns it off";
pub const asan_with_static_message = "-Dasan with -Dstatic=true has not been tried; build the shared libmoar";
pub const asan_runtime_without_asan_message = "-Dasan-runtime needs -Dasan";
pub const asan_runtime_not_found_message = "-Dasan: zig has no AddressSanitizer runtime and `clang -print-file-name` found no shared one " ++
    "(libclang_rt.asan.so, libclang_rt.asan-<arch>.so); give the absolute path of a clang's with -Dasan-runtime=<path>";

/// The -Dmimalloc value under -Dasan: AddressSanitizer has to own malloc,
/// so mimalloc is off with it and asking for both is an error.
pub fn mimallocChoice(asan: bool, given: ?bool) error{AsanWithMimalloc}!bool {
    if (!asan) return given orelse true;
    if (given == true) return error.AsanWithMimalloc;
    return false;
}

/// What `clang -print-file-name=<name>` printed, if it is the path of a
/// file clang found: clang echoes the bare name back when it found nothing.
pub fn printedFilePath(printed: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, printed, " \t\r\n");
    return if (std.fs.path.isAbsolute(trimmed)) trimmed else null;
}

/// The shared AddressSanitizer runtime of the system clang: asked for
/// under its name in the per-target runtime directory, then under the
/// older name that carries the architecture.
fn findAsanRuntime(b: *std.Build, arch_name: []const u8) ?[]const u8 {
    const runtime_names = [_][]const u8{ "libclang_rt.asan.so", b.fmt("libclang_rt.asan-{s}.so", .{arch_name}) };
    for (runtime_names) |runtime_name| {
        const argv = [_][]const u8{ "clang", b.fmt("-print-file-name={s}", .{runtime_name}) };
        switch (b.runFallible(&argv, .{ .stderr_behavior = .ignore })) {
            .success => |printed| if (printedFilePath(printed)) |runtime_path| return runtime_path,
            .spawn_failed, .bad_exit_code, .crashed => {},
        }
    }
    return null;
}

/// The -Dnursery-size value, defaulted.
pub fn nurserySize(raw: ?u32) u32 {
    return raw orelse nursery_size_default;
}

pub const debug_helpers_default: bool = false;
pub const debug_helpers_help = "Compile the debugger helpers of the Zig implementations: libmoar exports MVM_dump_p6opaque(tc, obj), which prints a P6opaque object to stderr (`call (void)MVM_dump_p6opaque(tc, obj)` in gdb: the cast is for a build without debug info, as this one is unless -Dstrip=false or -Doptimize=debug), when -Dzig-reprs selects P6opaque; it defines no DEBUG_HELPERS for the C files, so a build whose P6opaque is C has no dump (default false)";

/// The -Ddebug-helpers value, defaulted.
pub fn debugHelpers(raw: ?bool) bool {
    return raw orelse debug_helpers_default;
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

    const debug_helpers = debugHelpers(b.option(bool, "debug-helpers", debug_helpers_help));

    const uni_swiss = b.option(bool, "uni-swiss", "Compile the Swiss set (strategy 1) of the Unicode hash tables into libmoar; no internal site uses it, the uni benchmark and the strategy tests do (default false)") orelse false;

    const zig_impl = b.option(bool, "zig-impl", "Build the Zig implementations from the [zig] section of build/sources.list in place of the C files they replace (default true)") orelse true;
    const zig_gc = zigGc(zig_impl, b.option(bool, "zig-gc", "Build the Zig garbage collector from the [zig-gc] section of build/sources.list (default true); false keeps src/gc in C while the other Zig implementations stay Zig: the control of every GC comparison. Needs -Dzig-impl=true")) catch
        std.process.fatal("{s}", .{zig_gc_needs_zig_impl_message});
    const zig_reprs = zigReprs(b.allocator, zig_impl, zig_gc, b.option([]const u8, "zig-reprs", "Which Zig REPRs of the [zig-reprs] section of build/sources.list to build in place of their C files: true (every line; the default with the Zig collector), false (none: those REPRs stay C while the collector and the other Zig implementations stay Zig), or REPR names separated by commas, a name being the Zig file's base name without .zig (-Dzig-reprs=VMArray builds that REPR in Zig and leaves the others C; the control of a REPR comparison is the list without the REPR compared). A name that matches no line is an error. Anything but false needs -Dzig-impl=true and -Dzig-gc=true")) catch |err| switch (err) {
        error.ZigReprsNeedsZigGc => std.process.fatal("{s}", .{zig_reprs_needs_zig_gc_message}),
        error.ZigReprsEmptyName => std.process.fatal("{s}", .{zig_reprs_empty_name_message}),
        error.OutOfMemory => @panic("OOM"),
    };

    const static = b.option(bool, "static", "Build libmoar as a static library (default: shared)") orelse false;
    const asan = b.option(bool, "asan", "AddressSanitizer build: compile every C file with -fsanitize=address and link the shared runtime of -Dasan-runtime; turns mimalloc off and keeps symbols; the Zig code is not instrumented (default false)") orelse false;
    const asan_runtime_given = b.option([]const u8, "asan-runtime", "Absolute path of the shared AddressSanitizer runtime for -Dasan (default: the system clang's libclang_rt.asan.so, found with `clang -print-file-name`)");
    if (asan and static) std.process.fatal("{s}", .{asan_with_static_message});
    if (!asan and asan_runtime_given != null) std.process.fatal("{s}", .{asan_runtime_without_asan_message});
    const asan_runtime: ?[]const u8 = if (asan)
        asan_runtime_given orelse findAsanRuntime(b, @tagName(target.result.cpu.arch)) orelse
            std.process.fatal("{s}", .{asan_runtime_not_found_message})
    else
        null;
    if (asan_runtime) |runtime_path| {
        if (!std.fs.path.isAbsolute(runtime_path)) std.process.fatal("-Dasan-runtime must be an absolute path, got {s}", .{runtime_path});
        // The link and the RUNPATH take the path's directory, so the path
        // has to name a file: without this a wrong path fails only at the
        // link, and `/` has no directory to take.
        const runtime_stat = std.Io.Dir.cwd().statFile(b.graph.io, runtime_path, .{}) catch |stat_error|
            std.process.fatal("-Dasan-runtime: cannot read {s}: {t}", .{ runtime_path, stat_error });
        if (runtime_stat.kind != .file) std.process.fatal("-Dasan-runtime must name the runtime's file, got {s}", .{runtime_path});
    }
    const mimalloc = mimallocChoice(asan, b.option(bool, "mimalloc", "Use the bundled mimalloc allocator (default true; false under -Dasan)")) catch
        std.process.fatal("{s}", .{asan_with_mimalloc_message});

    return .{
        .target = target,
        .optimize = optimize,
        .jit = jit,
        .static = static,
        .mimalloc = mimalloc,
        .asan = asan,
        .asan_runtime = asan_runtime,
        .zstd = b.option(bool, "zstd", "Link the system libzstd and use heap snapshot format 3 (default true)") orelse true,
        .zig_impl = zig_impl,
        .zig_gc = zig_gc,
        .zig_reprs = zig_reprs,
        .config_h = config_h,
        .hash_stats = hash_stats,
        .uni_swiss = uni_swiss,
        .debug_helpers = debug_helpers,
        .gc_debug = gc_debug,
        .nursery_size = nursery_size,
        .strip = if (hash_stats or asan) false else strip,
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

test "debug-helpers is off unless asked for, and its help says what it leaves out" {
    try std.testing.expectEqual(false, debugHelpers(null));
    try std.testing.expectEqual(false, debugHelpers(false));
    try std.testing.expectEqual(true, debugHelpers(true));
    // The two things a reader of `zig build --help` cannot guess: the
    // symbol the option adds, and that it is not the C's DEBUG_HELPERS.
    try std.testing.expect(std.mem.find(u8, debug_helpers_help, "MVM_dump_p6opaque(tc, obj)") != null);
    try std.testing.expect(std.mem.find(u8, debug_helpers_help, "defines no DEBUG_HELPERS for the C files") != null);
    try std.testing.expect(std.mem.endsWith(u8, debug_helpers_help, "(default false)"));
}

test "asan turns mimalloc off and refuses it when asked for" {
    try std.testing.expectEqual(true, try mimallocChoice(false, null));
    try std.testing.expectEqual(true, try mimallocChoice(false, true));
    try std.testing.expectEqual(false, try mimallocChoice(false, false));
    try std.testing.expectEqual(false, try mimallocChoice(true, null));
    try std.testing.expectEqual(false, try mimallocChoice(true, false));
    try std.testing.expectError(error.AsanWithMimalloc, mimallocChoice(true, true));
}

test "printedFilePath: a path clang found, not a name it echoed back" {
    try std.testing.expectEqualStrings("/usr/lib/clang/23/lib/x86_64-pc-linux-gnu/libclang_rt.asan.so", printedFilePath("/usr/lib/clang/23/lib/x86_64-pc-linux-gnu/libclang_rt.asan.so\n").?);
    try std.testing.expectEqual(@as(?[]const u8, null), printedFilePath("libclang_rt.asan.so\n"));
    try std.testing.expectEqual(@as(?[]const u8, null), printedFilePath(""));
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
