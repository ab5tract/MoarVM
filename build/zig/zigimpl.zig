//! The Zig implementations: translate-c of src/moar.h (through
//! src/zig/moar_c.h, by the translate_c package), the `moar` module, and
//! the single object `moar_zig` that holds every file under src/zig/ named
//! in build/sources.list's [zig] section. See docs/zig-build.md.
const std = @import("std");
const Options = @import("options.zig").Options;
const moar = @import("moar.zig");
const sources = @import("sources.zig");
const root_files = @import("root_files.zig");
const Translator = @import("translate_c").Translator;

pub const Impl = struct {
    /// The translate-c output as a module (import name "c").
    c_mod: *std.Build.Module,
    /// src/zig/moar.zig with "c" imported.
    moar_mod: *std.Build.Module,
    /// The object linked into libmoar, root src/zig/root.zig.
    object: *std.Build.Step.Compile,
};

pub const ConfigSource = union(enum) {
    /// The ConfigHeader step this build renders.
    generated: *std.Build.Step.ConfigHeader,
    /// A directory containing gen/config.h written by another build.
    existing: std.Build.LazyPath,
};

/// Directory to put on the include path for `-Dconfig-h=<dir>/gen/config.h`.
pub fn configDir(b: *std.Build, config_h: []const u8) std.Build.LazyPath {
    return b.path(configDirName(config_h));
}

fn configDirName(config_h: []const u8) []const u8 {
    const suffix = "gen/config.h";
    const dir = std.mem.trimEnd(u8, config_h[0 .. config_h.len - suffix.len], "/");
    return if (dir.len == 0) "." else dir;
}

/// `zig_repr_names` are the names of the [zig-reprs] lines this build
/// compiles (`sources.reprNames` of the applied lists; empty when the REPRs
/// stay C): src/zig/root.zig imports a REPR's file only if its name is here.
pub fn add(b: *std.Build, opts: Options, config: ConfigSource, zig_repr_names: []const []const u8) Impl {
    // No stack probes in the modules of a Debug object (the translated C,
    // the `moar` module and the root; the test roots import the first two).
    // LLVM's Debug code probes the stack through `__zig_probe_stack`, which
    // is in Zig's compiler-rt: the zig build's own link has it, the Perl
    // build's link of libmoar.so (gcc) has not, and its `moar` would not
    // link (OB232; `use_llvm` below). Zig's own backend, which made the
    // Debug object before, emitted no probes either. Null in the other
    // modes: each keeps its default.
    const object_stack_check: ?bool = if (opts.optimize == .debug) false else null;
    const t: Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/zig/moar_c.h"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
    });
    switch (config) {
        .generated => |h| t.addConfigHeader(h),
        .existing => |dir| t.addIncludePath(dir),
    }
    for (moar.include_paths) |p| t.addIncludePath(b.path(p));
    for (moar.system_include_paths) |p| t.addSystemIncludePath(b.path(p));
    for (moar.defines(b, opts)) |d| t.defineCMacro(d.name, d.value);

    // Rooted at t.output_file, with the package's c_builtins and helpers
    // modules the translated file imports.
    const c_mod = t.mod;
    c_mod.stack_check = object_stack_check;
    const moar_mod = b.createModule(.{
        .root_source_file = b.path("src/zig/moar.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .stack_check = object_stack_check,
        .imports = &.{.{ .name = "c", .module = c_mod }},
    });
    // Read by src/zig/core/hash/*_exports.zig for the exports' visibility.
    const zig_opts = b.addOptions();
    zig_opts.addOption(bool, "lto", opts.lto);
    zig_opts.addOption(bool, "hash_stats", opts.hash_stats);
    zig_opts.addOption(bool, "uni_swiss", opts.uni_swiss);
    // Read by src/zig/root.zig: the gc/ files are imported only with -Dzig-gc.
    zig_opts.addOption(bool, "zig_gc", opts.zig_gc);
    // Likewise: a 6model/reprs/ file is imported only if -Dzig-reprs
    // selected it; this is the list of the selected REPRs' names.
    zig_opts.addOption([]const []const u8, "zig_reprs", zig_repr_names);
    // And: the debugger helpers are imported only with -Ddebug-helpers
    // (6model/reprs/p6opaque/dump.zig, when P6opaque is among `zig_reprs`).
    zig_opts.addOption(bool, "debug_helpers", opts.debug_helpers);
    const root_mod = b.createModule(.{
        .root_source_file = b.path("src/zig/root.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .pic = true,
        // Match thirdparty.newCModule for the optimize mode and -Dasan.
        .strip = opts.strip orelse (opts.optimize != .debug),
        .omit_frame_pointer = !opts.asan and opts.optimize != .debug,
        .stack_check = object_stack_check,
        .imports = &.{
            .{ .name = "moar", .module = moar_mod },
            .{ .name = "zig_options", .module = zig_opts.createModule() },
        },
    });
    // LLVM in every mode, as for the test roots (`addShimTests`). With
    // -Doptimize=debug Zig would pick its self-hosted x86_64 backend, whose
    // debug info refers to the symbol of every function the object merely
    // declares: glibc's `__assert_single_arg`, which assert.h declares and
    // nothing defines, was then undefined in libmoar.so, and the GNU linker
    // refused to link an executable against the library (the `moar` of
    // `perl Configure.pl --debug --zig`; OB232). LLVM's object has no such
    // reference. A definition for the linker, as the collector's test root
    // has, would be an exported one here: that backend does not make an
    // export hidden. LLVM's Debug object also describes a function that
    // returns nothing so that gdb calls it without a cast (`call
    // MVM_dump_p6opaque(tc, obj)`), which that backend's did not. The
    // other modes use LLVM already.
    const object = b.addObject(.{ .name = "moar_zig", .root_module = root_mod, .use_llvm = true });
    if (opts.lto) object.lto = .full;

    return .{ .c_mod = c_mod, .moar_mod = moar_mod, .object = object };
}

/// `zig build zig-objects`: install the object to <prefix>/lib/moar_zig.o.
/// The Perl Makefile calls this step; nothing else in the graph is needed.
pub fn addObjectsStep(b: *std.Build, impl: Impl) *std.Build.Step {
    const step = b.step("zig-objects", "Build the Zig implementations object into <prefix>/lib/moar_zig.o (used by the Perl Makefile with -Dconfig-h)");
    step.dependOn(&b.addInstallFile(impl.object.getEmittedBin(), "lib/moar_zig.o").step);
    return step;
}

/// Every [zig] file and, with `zig_gc`, every [zig-gc] file must be
/// imported by src/zig/root.zig, or its exports are never emitted and the
/// link fails with undefined symbols later. A [zig-reprs] file must be
/// imported there under the test of its own name,
///     if (reprSelected("<name>")) _ = @import("<file>");
/// so that -Dzig-reprs can leave it out; a line of root.zig that is exactly
/// that (see `hasLine`) is looked for, for the lines -Dzig-reprs selected
/// (`lists` is `sources.applyZig`'s result, so its `zig_reprs` holds those
/// only).
pub fn checkRootImports(b: *std.Build, lists: sources.Lists, zig_gc: bool) void {
    const root = root_files.readRootFile(b, "src/zig/root.zig") orelse
        std.process.fatal("cannot read src/zig/root.zig: FileNotFound", .{});
    checkImports(b, root, "zig", lists.zig);
    if (zig_gc) checkImports(b, root, "zig-gc", lists.zig_gc);
    for (lists.zig_reprs) |entry| {
        const needle = reprImportLine(b.allocator, entry) catch |err| switch (err) {
            error.OutOfMemory => @panic("OOM"),
            error.NotUnderSrcZig => std.process.fatal("build/sources.list: [zig-reprs] file {s} must live under src/zig/", .{entry.zig}),
        };
        if (!hasLine(root, needle))
            std.process.fatal("src/zig/root.zig does not have the line\n    {s}\nadd it so the REPR's exports are emitted when -Dzig-reprs selects it", .{needle});
    }
}

/// Whether `text` has a line that is `wanted_line` and nothing else, apart
/// from spaces, tabs and a carriage return around it. So an indented line
/// counts, and a commented-out one or one with more text after it does not.
fn hasLine(text: []const u8, wanted_line: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        if (std.mem.eql(u8, std.mem.trim(u8, raw_line, " \t\r"), wanted_line)) return true;
    }
    return false;
}

/// The line src/zig/root.zig must have for the [zig-reprs] line `entry`:
/// for `src/zig/6model/reprs/VMArray.zig`,
///     if (reprSelected("VMArray")) _ = @import("6model/reprs/VMArray.zig");
fn reprImportLine(allocator: std.mem.Allocator, entry: sources.ZigEntry) error{ OutOfMemory, NotUnderSrcZig }![]const u8 {
    const prefix = "src/zig/";
    if (!std.mem.startsWith(u8, entry.zig, prefix)) return error.NotUnderSrcZig;
    return std.fmt.allocPrint(
        allocator,
        "if (reprSelected(\"{s}\")) _ = @import(\"{s}\");",
        .{ sources.reprName(entry), entry.zig[prefix.len..] },
    );
}

fn checkImports(b: *std.Build, root: []const u8, section: []const u8, entries: []const sources.ZigEntry) void {
    for (entries) |entry| {
        const prefix = "src/zig/";
        if (!std.mem.startsWith(u8, entry.zig, prefix))
            std.process.fatal("build/sources.list: [{s}] file {s} must live under src/zig/", .{ section, entry.zig });
        const needle = b.fmt("@import(\"{s}\")", .{entry.zig[prefix.len..]});
        if (std.mem.find(u8, root, needle) == null)
            std.process.fatal("src/zig/root.zig does not {s}; add it so the file's exports are emitted", .{needle});
    }
}

test "reprImportLine: the import under the test of the REPR's own name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(
        "if (reprSelected(\"VMArray\")) _ = @import(\"6model/reprs/VMArray.zig\");",
        try reprImportLine(arena.allocator(), .{ .zig = "src/zig/6model/reprs/VMArray.zig", .replaces = &.{} }),
    );
    try std.testing.expectError(error.NotUnderSrcZig, reprImportLine(arena.allocator(), .{ .zig = "lib/X.zig", .replaces = &.{} }));
}

test "hasLine: the whole line, indented or not, and nothing else on it" {
    const wanted_line = "if (reprSelected(\"VMArray\")) _ = @import(\"6model/reprs/VMArray.zig\");";
    try std.testing.expect(hasLine("comptime {\n" ++ wanted_line ++ "\n}\n", wanted_line));
    try std.testing.expect(hasLine("comptime {\n    " ++ wanted_line ++ "\n}\n", wanted_line));
    try std.testing.expect(hasLine("comptime {\r\n\t" ++ wanted_line ++ " \r\n}\r\n", wanted_line));
    try std.testing.expect(hasLine(wanted_line, wanted_line));
    try std.testing.expect(!hasLine("comptime {\n    // " ++ wanted_line ++ "\n}\n", wanted_line));
    try std.testing.expect(!hasLine("comptime {\n    " ++ wanted_line ++ " // later\n}\n", wanted_line));
    try std.testing.expect(!hasLine("comptime {\n    " ++ wanted_line ++ " _ = 1;\n}\n", wanted_line));
    try std.testing.expect(!hasLine("comptime {\n}\n", wanted_line));
}

test "configDirName strips gen/config.h" {
    try std.testing.expectEqualStrings("src", configDirName("src/gen/config.h"));
    try std.testing.expectEqualStrings(".", configDirName("gen/config.h"));
    try std.testing.expectEqualStrings("a/b", configDirName("a/b//gen/config.h"));
}

/// A libmoar-linked test root (`root_source_file`, test binary `name`):
/// linked against libmoar (linkLibrary gives the cached test binary an rpath
/// to the cached .so, which the installed moar deliberately avoids) plus the
/// C layout probe. The root sees the translated C (`c`, what
/// src/zig/moar.zig imports), the shim module (`moar`, what everything under
/// src/zig/core/ imports) and `extra_imports`; a root ignores what it does
/// not use.
pub fn addShimTests(
    b: *std.Build,
    opts: Options,
    impl: Impl,
    libmoar: *std.Build.Step.Compile,
    config_h: *std.Build.Step.ConfigHeader,
    cflags: []const []const u8,
    root_source_file: []const u8,
    name: []const u8,
    extra_imports: []const std.Build.Module.Import,
) *std.Build.Step.Compile {
    const test_mod = b.createModule(.{
        .root_source_file = b.path(root_source_file),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "c", .module = impl.c_mod },
            .{ .name = "moar", .module = impl.moar_mod },
        },
    });
    for (extra_imports) |imp| test_mod.addImport(imp.name, imp.module);
    // The real unicode names, for the tag-distribution test of uni_test.zig.
    test_mod.addAnonymousImport("uni_bench_keys", .{ .root_source_file = b.path("tools/bench/uni-bench-keys.tsv") });
    moar.addIncludes(b, test_mod);
    test_mod.addConfigHeader(config_h);
    test_mod.addCSourceFile(.{ .file = b.path("src/zig/test/layout_probe.c"), .flags = cflags });
    moar.linkAsanRuntime(b, test_mod, opts);
    test_mod.linkLibrary(libmoar);
    moar.addAsanRuntimeRPath(b, test_mod, opts);
    // LLVM in every mode (OB27). With -Doptimize=debug Zig would pick its
    // self-hosted x86_64 backend, which addresses an extern thread-local
    // defined in a shared library (libmoar.so's MVM_running_threads_context,
    // written by the translated MVM_set_running_threads_context) as if the
    // test binary defined it, so the write lands outside the thread's TLS
    // block and segfaults; the other modes use LLVM already.
    return b.addTest(.{ .name = name, .root_module = test_mod, .use_llvm = true });
}

/// `zig build hash-bench`: the C-API microbenchmark executable, its root
/// src/zig/core/hash/bench.zig, linked like the shim tests (against the
/// cached libmoar, with the includes and config header a libmoar object
/// sees) plus the benchmark's C shim compiled with libmoar's flags, so with
/// the Zig groups off the shim calls the inline C of the headers and with
/// them on the Zig exports. `bench_options` is the `build_options` module
/// the benchmark reads its `zig_impl` engine column from; `zig_options` carries
/// `hash_stats` for stats.zig.
pub fn addHashBench(
    b: *std.Build,
    opts: Options,
    impl: Impl,
    libmoar: *std.Build.Step.Compile,
    config_h: *std.Build.Step.ConfigHeader,
    cflags: []const []const u8,
    bench_options: *std.Build.Module,
    zig_options: *std.Build.Module,
) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = b.path("src/zig/core/hash/bench.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "moar", .module = impl.moar_mod },
            .{ .name = "build_options", .module = bench_options },
            .{ .name = "zig_options", .module = zig_options },
        },
    });
    moar.addIncludes(b, mod);
    mod.addConfigHeader(config_h);
    mod.addCSourceFile(.{ .file = b.path("src/zig/core/hash/bench_shim.c"), .flags = cflags });
    moar.linkAsanRuntime(b, mod, opts);
    mod.linkLibrary(libmoar);
    moar.addAsanRuntimeRPath(b, mod, opts);
    return b.addExecutable(.{ .name = "hash-bench", .root_module = mod });
}

/// `zig build uni-bench`: the C-API benchmark of the four unicode tables,
/// root src/zig/core/hash/uni_bench.zig, wired like `addHashBench` plus the
/// key file `tools/bench/uni-bench-keys.tsv` as the anonymous import
/// `uni_bench_keys` (`@embedFile` cannot leave the module's directory).
pub fn addUniBench(
    b: *std.Build,
    opts: Options,
    impl: Impl,
    libmoar: *std.Build.Step.Compile,
    config_h: *std.Build.Step.ConfigHeader,
    cflags: []const []const u8,
    bench_options: *std.Build.Module,
    zig_options: *std.Build.Module,
) *std.Build.Step.Compile {
    const mod = b.createModule(.{
        .root_source_file = b.path("src/zig/core/hash/uni_bench.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "moar", .module = impl.moar_mod },
            .{ .name = "build_options", .module = bench_options },
            .{ .name = "zig_options", .module = zig_options },
        },
    });
    mod.addAnonymousImport("uni_bench_keys", .{ .root_source_file = b.path("tools/bench/uni-bench-keys.tsv") });
    moar.addIncludes(b, mod);
    mod.addConfigHeader(config_h);
    mod.addCSourceFile(.{ .file = b.path("src/zig/core/hash/uni_bench_shim.c"), .flags = cflags });
    moar.linkAsanRuntime(b, mod, opts);
    mod.linkLibrary(libmoar);
    moar.addAsanRuntimeRPath(b, mod, opts);
    return b.addExecutable(.{ .name = "uni-bench", .root_module = mod });
}
