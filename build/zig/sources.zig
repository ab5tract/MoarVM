//! Reads build/sources.list: the C source list shared by build.zig and
//! (via Configure.pl) build/Makefile.in.
//!
//! Format: one path per line relative to the repo root, grouped under
//! `[section]` headers. Blank lines and lines starting with `#` are ignored.
//! The `[zig]` section is different: each line reads
//! `<zig file>: <c file> [<c file> ...]` and declares that the Zig file
//! replaces those C files when the Zig implementations are built.
//! The `[zig-gc]` section has the same line grammar and holds the garbage
//! collector's files, applied only when `-Dzig-gc` is on as well.
//! The `[zig-reprs]` section, same grammar again, holds the REPRs' files;
//! `-Dzig-reprs` selects which of its lines are applied (all, none, or the
//! ones named: a line's name is its Zig file's base name without `.zig`).
const std = @import("std");
const root_files = @import("root_files.zig");
const ReprSelection = @import("options.zig").ReprSelection;

pub const ZigEntry = struct {
    zig: []const u8,
    replaces: []const []const u8,
};

pub const Lists = struct {
    core: []const []const u8 = &.{},
    platform_posix: []const []const u8 = &.{},
    jit: []const []const u8 = &.{},
    jit_x64: []const []const u8 = &.{},
    jit_stub: []const []const u8 = &.{},
    main: []const []const u8 = &.{},
    zig: []const ZigEntry = &.{},
    zig_gc: []const ZigEntry = &.{},
    zig_reprs: []const ZigEntry = &.{},
};

pub const Error = error{
    UnknownSection,
    EntryOutsideSection,
    BadZigLine,
    ZigReplacesUnknownFile,
    ZigReplacesTwice,
    ZigReprsUnknownName,
    ZigReprsDuplicateName,
    OutOfMemory,
};

const Section = enum { core, platform_posix, jit, jit_x64, jit_stub, main, zig, zig_gc, zig_reprs };

const section_names = std.StaticStringMap(Section).initComptime(.{
    .{ "core", .core },
    .{ "platform-posix", .platform_posix },
    .{ "jit", .jit },
    .{ "jit-x64", .jit_x64 },
    .{ "jit-stub", .jit_stub },
    .{ "main", .main },
    .{ "zig", .zig },
    .{ "zig-gc", .zig_gc },
    .{ "zig-reprs", .zig_reprs },
});

const c_sections = [_]Section{ .core, .platform_posix, .jit, .jit_x64, .jit_stub, .main };

pub fn parse(allocator: std.mem.Allocator, text: []const u8) Error!Lists {
    const lists = try parseLines(allocator, text);
    try validateZig(lists);
    return lists;
}

/// The sections of `text` as they are written, not yet checked by
/// `validateZig` (`load` checks them itself, to name a duplicate REPR name
/// in its message).
fn parseLines(allocator: std.mem.Allocator, text: []const u8) Error!Lists {
    var buckets = [_]std.ArrayList([]const u8){ .empty, .empty, .empty, .empty, .empty, .empty };
    var zig_entries: std.ArrayList(ZigEntry) = .empty;
    var zig_gc_entries: std.ArrayList(ZigEntry) = .empty;
    var zig_reprs_entries: std.ArrayList(ZigEntry) = .empty;
    var current: ?Section = null;

    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            const end = std.mem.findScalar(u8, line, ']') orelse return error.UnknownSection;
            current = section_names.get(line[1..end]) orelse return error.UnknownSection;
            continue;
        }
        const section = current orelse return error.EntryOutsideSection;
        switch (section) {
            .zig => try zig_entries.append(allocator, try parseZigLine(allocator, line)),
            .zig_gc => try zig_gc_entries.append(allocator, try parseZigLine(allocator, line)),
            .zig_reprs => try zig_reprs_entries.append(allocator, try parseZigLine(allocator, line)),
            else => try buckets[@backingInt(section)].append(allocator, line),
        }
    }

    return .{
        .core = try buckets[@backingInt(Section.core)].toOwnedSlice(allocator),
        .platform_posix = try buckets[@backingInt(Section.platform_posix)].toOwnedSlice(allocator),
        .jit = try buckets[@backingInt(Section.jit)].toOwnedSlice(allocator),
        .jit_x64 = try buckets[@backingInt(Section.jit_x64)].toOwnedSlice(allocator),
        .jit_stub = try buckets[@backingInt(Section.jit_stub)].toOwnedSlice(allocator),
        .main = try buckets[@backingInt(Section.main)].toOwnedSlice(allocator),
        .zig = try zig_entries.toOwnedSlice(allocator),
        .zig_gc = try zig_gc_entries.toOwnedSlice(allocator),
        .zig_reprs = try zig_reprs_entries.toOwnedSlice(allocator),
    };
}

fn parseZigLine(allocator: std.mem.Allocator, line: []const u8) Error!ZigEntry {
    const colon = std.mem.findScalar(u8, line, ':') orelse return error.BadZigLine;
    const zig_file = std.mem.trim(u8, line[0..colon], " \t");
    if (zig_file.len == 0) return error.BadZigLine;
    var replaces: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeAny(u8, line[colon + 1 ..], " \t");
    while (words.next()) |w| try replaces.append(allocator, w);
    if (replaces.items.len == 0) return error.BadZigLine;
    return .{ .zig = zig_file, .replaces = try replaces.toOwnedSlice(allocator) };
}

fn cList(lists: Lists, section: Section) []const []const u8 {
    return switch (section) {
        .core => lists.core,
        .platform_posix => lists.platform_posix,
        .jit => lists.jit,
        .jit_x64 => lists.jit_x64,
        .jit_stub => lists.jit_stub,
        .main => lists.main,
        .zig, .zig_gc, .zig_reprs => unreachable,
    };
}

fn contains(list: []const []const u8, file: []const u8) bool {
    for (list) |f| if (std.mem.eql(u8, f, file)) return true;
    return false;
}

/// Every replaced C file must be listed in some C section, and only once
/// across all [zig], [zig-gc] and [zig-reprs] lines together. No two
/// [zig-reprs] lines may have the same name (`reprName`), which the same
/// base name in two directories would give: -Dzig-reprs selects by name.
fn validateZig(lists: Lists) Error!void {
    if (duplicateReprName(lists.zig_reprs) != null) return error.ZigReprsDuplicateName;
    for (0..lists.zig.len + lists.zig_gc.len + lists.zig_reprs.len) |i| {
        const entry = zigEntry(lists, i);
        for (entry.replaces) |file| {
            var found = false;
            for (c_sections) |s| {
                if (contains(cList(lists, s), file)) found = true;
            }
            if (!found) return error.ZigReplacesUnknownFile;
            for (0..i) |j| {
                if (contains(zigEntry(lists, j).replaces, file)) return error.ZigReplacesTwice;
            }
            // Also reject duplicates within the same line.
            var seen: usize = 0;
            for (entry.replaces) |other| if (std.mem.eql(u8, other, file)) {
                seen += 1;
            };
            if (seen > 1) return error.ZigReplacesTwice;
        }
    }
}

/// The `i`th entry of [zig] followed by [zig-gc] followed by [zig-reprs].
fn zigEntry(lists: Lists, i: usize) ZigEntry {
    if (i < lists.zig.len) return lists.zig[i];
    const j = i - lists.zig.len;
    return if (j < lists.zig_gc.len) lists.zig_gc[j] else lists.zig_reprs[j - lists.zig_gc.len];
}

fn isReplaced(lists: Lists, file: []const u8) bool {
    for (lists.zig) |entry| if (contains(entry.replaces, file)) return true;
    for (lists.zig_gc) |entry| if (contains(entry.replaces, file)) return true;
    for (lists.zig_reprs) |entry| if (contains(entry.replaces, file)) return true;
    return false;
}

fn without(allocator: std.mem.Allocator, lists: Lists, list: []const []const u8) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |f| if (!isReplaced(lists, f)) try out.append(allocator, f);
    return try out.toOwnedSlice(allocator);
}

/// The name `-Dzig-reprs` knows a [zig-reprs] line by: the base name of
/// its Zig file without `.zig` ("VMArray" for
/// `src/zig/6model/reprs/VMArray.zig`).
pub fn reprName(entry: ZigEntry) []const u8 {
    const last_slash = std.mem.findScalarLast(u8, entry.zig, '/');
    const base_name = if (last_slash) |slash_index| entry.zig[slash_index + 1 ..] else entry.zig;
    const extension = ".zig";
    return if (std.mem.endsWith(u8, base_name, extension)) base_name[0 .. base_name.len - extension.len] else base_name;
}

/// The names of `entries`, in their order.
pub fn reprNames(allocator: std.mem.Allocator, entries: []const ZigEntry) Error![]const []const u8 {
    const names = try allocator.alloc([]const u8, entries.len);
    for (entries, names) |entry, *name| name.* = reprName(entry);
    return names;
}

/// The name of the first entry of `entries` that an earlier entry has too,
/// or null.
fn duplicateReprName(entries: []const ZigEntry) ?[]const u8 {
    for (entries, 0..) |entry, entry_index| {
        const entry_name = reprName(entry);
        for (entries[0..entry_index]) |earlier_entry| {
            if (std.mem.eql(u8, reprName(earlier_entry), entry_name)) return entry_name;
        }
    }
    return null;
}

/// What `load` prints for `error.ZigReprsDuplicateName`: the name, and the
/// Zig files of the lines that have it.
fn duplicateReprNameMessage(allocator: std.mem.Allocator, entries: []const ZigEntry) Error![]const u8 {
    const duplicate_name = duplicateReprName(entries) orelse "";
    var files_with_name: std.ArrayList([]const u8) = .empty;
    for (entries) |entry| {
        if (std.mem.eql(u8, reprName(entry), duplicate_name)) try files_with_name.append(allocator, entry.zig);
    }
    return std.fmt.allocPrint(
        allocator,
        "build/sources.list: more than one [zig-reprs] line is named '{s}' ({s}); -Dzig-reprs selects a line by that name, so each needs its own",
        .{ duplicate_name, try std.mem.join(allocator, ", ", files_with_name.items) },
    );
}

/// The first name of `selection` that no entry of `entries` has, or null.
fn unknownReprName(entries: []const ZigEntry, selection: ReprSelection) ?[]const u8 {
    const selected_names = switch (selection) {
        .all, .none => return null,
        .names => |names| names,
    };
    for (selected_names) |selected_name| {
        for (entries) |entry| {
            if (std.mem.eql(u8, reprName(entry), selected_name)) break;
        } else return selected_name;
    }
    return null;
}

/// The [zig-reprs] entries `selection` keeps, in the section's order
/// whatever order the names were given in (so that the same set of REPRs
/// gives the same build). A name that matches no entry is
/// `error.ZigReprsUnknownName`.
fn selectReprs(allocator: std.mem.Allocator, entries: []const ZigEntry, selection: ReprSelection) Error![]const ZigEntry {
    const selected_names = switch (selection) {
        .all => return entries,
        .none => return &.{},
        .names => |names| names,
    };
    if (unknownReprName(entries, selection) != null) return error.ZigReprsUnknownName;
    var selected: std.ArrayList(ZigEntry) = .empty;
    for (entries) |entry| {
        if (contains(selected_names, reprName(entry))) try selected.append(allocator, entry);
    }
    return try selected.toOwnedSlice(allocator);
}

/// What `build.zig` prints for `error.ZigReprsUnknownName`: the first name
/// of `selection` that matches no [zig-reprs] line of `raw`, and the names
/// that exist.
pub fn unknownReprNameMessage(allocator: std.mem.Allocator, raw: Lists, selection: ReprSelection) Error![]const u8 {
    const unknown_name = unknownReprName(raw.zig_reprs, selection) orelse "";
    const known_names = try std.mem.join(allocator, ", ", try reprNames(allocator, raw.zig_reprs));
    return std.fmt.allocPrint(
        allocator,
        "-Dzig-reprs: no [zig-reprs] line of build/sources.list is named '{s}' (known names: {s})",
        .{ unknown_name, known_names },
    );
}

/// The lists as the build compiles them when the Zig implementations are
/// on: every C file named on a [zig] line is dropped from its section, and
/// with `zig_gc` every C file named on a [zig-gc] line too. Without
/// `zig_gc` the [zig-gc] entries are neither applied nor returned. Of the
/// [zig-reprs] lines, the ones `zig_reprs` selects are applied and
/// returned (see `selectReprs`); the C files of the others stay.
pub fn applyZig(allocator: std.mem.Allocator, raw: Lists, zig_gc: bool, zig_reprs: ReprSelection) Error!Lists {
    var lists = raw;
    if (!zig_gc) lists.zig_gc = &.{};
    lists.zig_reprs = try selectReprs(allocator, raw.zig_reprs, zig_reprs);
    return .{
        .core = try without(allocator, lists, lists.core),
        .platform_posix = try without(allocator, lists, lists.platform_posix),
        .jit = try without(allocator, lists, lists.jit),
        .jit_x64 = try without(allocator, lists, lists.jit_x64),
        .jit_stub = try without(allocator, lists, lists.jit_stub),
        .main = try without(allocator, lists, lists.main),
        .zig = lists.zig,
        .zig_gc = lists.zig_gc,
        .zig_reprs = lists.zig_reprs,
    };
}

/// Reads and parses `sub_path` relative to the build root at configure time.
pub fn load(b: *std.Build, sub_path: []const u8) Lists {
    const text = root_files.readRootFile(b, sub_path) orelse
        std.process.fatal("cannot read {s}: FileNotFound", .{sub_path});
    const lists = parseLines(b.allocator, text) catch |err|
        std.process.fatal("cannot parse {s}: {t}", .{ sub_path, err });
    validateZig(lists) catch |err| switch (err) {
        error.ZigReprsDuplicateName => std.process.fatal("{s}", .{duplicateReprNameMessage(b.allocator, lists.zig_reprs) catch @panic("OOM")}),
        else => std.process.fatal("cannot parse {s}: {t}", .{ sub_path, err }),
    };
    return lists;
}

test "parse: sections, comments, blanks and surrounding whitespace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\# comment
        \\[core]
        \\src/core/a.c
        \\
        \\  src/core/b.c  
        \\[jit-stub]
        \\src/jit/stub.c
        \\[main]
        \\src/main.c
    );
    try std.testing.expectEqual(@as(usize, 2), lists.core.len);
    try std.testing.expectEqualStrings("src/core/a.c", lists.core[0]);
    try std.testing.expectEqualStrings("src/core/b.c", lists.core[1]);
    try std.testing.expectEqual(@as(usize, 1), lists.jit_stub.len);
    try std.testing.expectEqualStrings("src/jit/stub.c", lists.jit_stub[0]);
    try std.testing.expectEqualStrings("src/main.c", lists.main[0]);
    try std.testing.expectEqual(@as(usize, 0), lists.jit.len);
    try std.testing.expectEqual(@as(usize, 0), lists.platform_posix.len);
}

test "parse: entry before any section is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.EntryOutsideSection, parse(arena.allocator(), "src/x.c\n"));
}

test "parse: unknown section is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.UnknownSection, parse(arena.allocator(), "[bogus]\nsrc/x.c\n"));
}

test "parse: [zig] lines name a zig file and the C files it replaces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/core/a.c
        \\src/core/intcache.c
        \\[platform-posix]
        \\src/platform/posix/time.c
        \\[main]
        \\src/main.c
        \\[zig]
        \\src/zig/platform/time.zig: src/platform/posix/time.c
        \\src/zig/core/intcache.zig:   src/core/intcache.c
    );
    try std.testing.expectEqual(@as(usize, 2), lists.zig.len);
    try std.testing.expectEqualStrings("src/zig/platform/time.zig", lists.zig[0].zig);
    try std.testing.expectEqualStrings("src/platform/posix/time.c", lists.zig[0].replaces[0]);
    try std.testing.expectEqualStrings("src/core/intcache.c", lists.zig[1].replaces[0]);
    // parse leaves the C lists intact
    try std.testing.expectEqual(@as(usize, 2), lists.core.len);
    try std.testing.expectEqual(@as(usize, 1), lists.platform_posix.len);

    const applied = try applyZig(arena.allocator(), lists, true, .all);
    try std.testing.expectEqual(@as(usize, 1), applied.core.len);
    try std.testing.expectEqualStrings("src/core/a.c", applied.core[0]);
    try std.testing.expectEqual(@as(usize, 0), applied.platform_posix.len);
    try std.testing.expectEqual(@as(usize, 2), applied.zig.len);
}

test "parse: [zig] line without a colon is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.BadZigLine, parse(arena.allocator(), "[core]\nsrc/a.c\n[main]\nsrc/main.c\n[zig]\nsrc/zig/x.zig\n"));
}

test "parse: [zig] replacing a file listed nowhere is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ZigReplacesUnknownFile, parse(arena.allocator(), "[core]\nsrc/a.c\n[main]\nsrc/main.c\n[zig]\nsrc/zig/x.zig: src/b.c\n"));
}

test "parse: a C file replaced on two [zig] lines is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ZigReplacesTwice, parse(arena.allocator(), "[core]\nsrc/a.c\n[main]\nsrc/main.c\n[zig]\nsrc/zig/x.zig: src/a.c\nsrc/zig/y.zig: src/a.c\n"));
}

test "parse: [zig-gc] lines are ZigEntry and separate from [zig]" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/core/a.c
        \\src/gc/x.c
        \\[main]
        \\src/main.c
        \\[zig]
        \\src/zig/core/a.zig: src/core/a.c
        \\[zig-gc]
        \\src/zig/gc/x.zig: src/gc/x.c
    );
    try std.testing.expectEqual(@as(usize, 1), lists.zig.len);
    try std.testing.expectEqual(@as(usize, 1), lists.zig_gc.len);
    try std.testing.expectEqualStrings("src/zig/core/a.zig", lists.zig[0].zig);
    try std.testing.expectEqualStrings("src/zig/gc/x.zig", lists.zig_gc[0].zig);
    try std.testing.expectEqualStrings("src/gc/x.c", lists.zig_gc[0].replaces[0]);
}

test "applyZig without gc keeps the gc C files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/core/a.c
        \\src/gc/x.c
        \\[main]
        \\src/main.c
        \\[zig]
        \\src/zig/core/a.zig: src/core/a.c
        \\[zig-gc]
        \\src/zig/gc/x.zig: src/gc/x.c
    );
    const without_gc = try applyZig(arena.allocator(), lists, false, .none);
    try std.testing.expectEqual(@as(usize, 1), without_gc.core.len);
    try std.testing.expectEqualStrings("src/gc/x.c", without_gc.core[0]);
    try std.testing.expectEqual(@as(usize, 1), without_gc.zig.len);
    try std.testing.expectEqual(@as(usize, 0), without_gc.zig_gc.len);

    const with_gc = try applyZig(arena.allocator(), lists, true, .all);
    try std.testing.expectEqual(@as(usize, 0), with_gc.core.len);
    try std.testing.expectEqual(@as(usize, 1), with_gc.zig.len);
    try std.testing.expectEqual(@as(usize, 1), with_gc.zig_gc.len);
}

test "validate: a C file replaced in both sections is ZigReplacesTwice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ZigReplacesTwice, parse(arena.allocator(), "[core]\nsrc/gc/x.c\n[main]\nsrc/main.c\n[zig]\nsrc/zig/x.zig: src/gc/x.c\n[zig-gc]\nsrc/zig/gc/x.zig: src/gc/x.c\n"));
}

test "parse: [zig-reprs] lines are ZigEntry and separate from [zig] and [zig-gc]" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/core/a.c
        \\src/gc/x.c
        \\src/6model/reprs/X.c
        \\[main]
        \\src/main.c
        \\[zig]
        \\src/zig/core/a.zig: src/core/a.c
        \\[zig-gc]
        \\src/zig/gc/x.zig: src/gc/x.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
    );
    try std.testing.expectEqual(@as(usize, 1), lists.zig.len);
    try std.testing.expectEqual(@as(usize, 1), lists.zig_gc.len);
    try std.testing.expectEqual(@as(usize, 1), lists.zig_reprs.len);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/X.zig", lists.zig_reprs[0].zig);
    try std.testing.expectEqualStrings("src/6model/reprs/X.c", lists.zig_reprs[0].replaces[0]);
}

test "applyZig without reprs keeps the REPR C files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/gc/x.c
        \\src/6model/reprs/X.c
        \\[main]
        \\src/main.c
        \\[zig-gc]
        \\src/zig/gc/x.zig: src/gc/x.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
    );
    const without_reprs = try applyZig(arena.allocator(), lists, true, .none);
    try std.testing.expectEqual(@as(usize, 1), without_reprs.core.len);
    try std.testing.expectEqualStrings("src/6model/reprs/X.c", without_reprs.core[0]);
    try std.testing.expectEqual(@as(usize, 1), without_reprs.zig_gc.len);
    try std.testing.expectEqual(@as(usize, 0), without_reprs.zig_reprs.len);

    const with_reprs = try applyZig(arena.allocator(), lists, true, .all);
    try std.testing.expectEqual(@as(usize, 0), with_reprs.core.len);
    try std.testing.expectEqual(@as(usize, 1), with_reprs.zig_reprs.len);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/X.zig", with_reprs.zig_reprs[0].zig);
}

test "validate: a C file replaced in [zig-gc] and [zig-reprs] is ZigReplacesTwice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.ZigReplacesTwice, parse(arena.allocator(), "[core]\nsrc/gc/x.c\n[main]\nsrc/main.c\n[zig-gc]\nsrc/zig/gc/x.zig: src/gc/x.c\n[zig-reprs]\nsrc/zig/6model/reprs/X.zig: src/gc/x.c\n"));
}

test "applyZig with a selection of REPR names keeps the other REPRs' C files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/6model/reprs/X.c
        \\src/6model/reprs/Y.c
        \\[main]
        \\src/main.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
        \\src/zig/6model/reprs/Y.zig: src/6model/reprs/Y.c
    );
    const all = try applyZig(arena.allocator(), lists, true, .all);
    try std.testing.expectEqual(@as(usize, 0), all.core.len);
    try std.testing.expectEqual(@as(usize, 2), all.zig_reprs.len);

    const none = try applyZig(arena.allocator(), lists, true, .none);
    try std.testing.expectEqual(@as(usize, 2), none.core.len);
    try std.testing.expectEqual(@as(usize, 0), none.zig_reprs.len);

    const only_y = try applyZig(arena.allocator(), lists, true, .{ .names = &.{"Y"} });
    try std.testing.expectEqual(@as(usize, 1), only_y.core.len);
    try std.testing.expectEqualStrings("src/6model/reprs/X.c", only_y.core[0]);
    try std.testing.expectEqual(@as(usize, 1), only_y.zig_reprs.len);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/Y.zig", only_y.zig_reprs[0].zig);

    // The entries come back in the section's order, whatever order the names were given in.
    const both_reversed = try applyZig(arena.allocator(), lists, true, .{ .names = &.{ "Y", "X" } });
    try std.testing.expectEqual(@as(usize, 0), both_reversed.core.len);
    try std.testing.expectEqual(@as(usize, 2), both_reversed.zig_reprs.len);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/X.zig", both_reversed.zig_reprs[0].zig);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/Y.zig", both_reversed.zig_reprs[1].zig);

    try std.testing.expectError(error.ZigReprsUnknownName, applyZig(arena.allocator(), lists, true, .{ .names = &.{"Z"} }));
    try std.testing.expectError(error.ZigReprsUnknownName, applyZig(arena.allocator(), lists, true, .{ .names = &.{ "Y", "Z" } }));
}

test "applyZig with a name given twice returns its entry once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/6model/reprs/X.c
        \\src/6model/reprs/Y.c
        \\[main]
        \\src/main.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
        \\src/zig/6model/reprs/Y.zig: src/6model/reprs/Y.c
    );
    const y_twice = try applyZig(arena.allocator(), lists, true, .{ .names = &.{ "Y", "Y" } });
    try std.testing.expectEqual(@as(usize, 1), y_twice.core.len);
    try std.testing.expectEqualStrings("src/6model/reprs/X.c", y_twice.core[0]);
    try std.testing.expectEqual(@as(usize, 1), y_twice.zig_reprs.len);
    try std.testing.expectEqualStrings("src/zig/6model/reprs/Y.zig", y_twice.zig_reprs[0].zig);
}

test "validate: two [zig-reprs] lines with one REPR name are ZigReprsDuplicateName" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // The same base name in two directories: -Dzig-reprs=X could not tell them apart.
    const text =
        \\[core]
        \\src/6model/reprs/X.c
        \\src/6model/reprs/Y.c
        \\[main]
        \\src/main.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
        \\src/zig/6model/other/X.zig: src/6model/reprs/Y.c
    ;
    try std.testing.expectError(error.ZigReprsDuplicateName, parse(arena.allocator(), text));
    const unchecked_lists = try parseLines(arena.allocator(), text);
    try std.testing.expectEqualStrings(
        "build/sources.list: more than one [zig-reprs] line is named 'X' (src/zig/6model/reprs/X.zig, src/zig/6model/other/X.zig); -Dzig-reprs selects a line by that name, so each needs its own",
        try duplicateReprNameMessage(arena.allocator(), unchecked_lists.zig_reprs),
    );
}

test "reprName and reprNames: the Zig file's base name without .zig" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("VMArray", reprName(.{ .zig = "src/zig/6model/reprs/VMArray.zig", .replaces = &.{} }));
    try std.testing.expectEqualStrings("X", reprName(.{ .zig = "X.zig", .replaces = &.{} }));
    const names = try reprNames(arena.allocator(), &.{
        .{ .zig = "src/zig/6model/reprs/X.zig", .replaces = &.{} },
        .{ .zig = "src/zig/6model/reprs/Y.zig", .replaces = &.{} },
    });
    try std.testing.expectEqual(@as(usize, 2), names.len);
    try std.testing.expectEqualStrings("X", names[0]);
    try std.testing.expectEqualStrings("Y", names[1]);
}

test "unknownReprNameMessage names the first unknown name and lists the known ones" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lists = try parse(arena.allocator(),
        \\[core]
        \\src/6model/reprs/X.c
        \\src/6model/reprs/Y.c
        \\[main]
        \\src/main.c
        \\[zig-reprs]
        \\src/zig/6model/reprs/X.zig: src/6model/reprs/X.c
        \\src/zig/6model/reprs/Y.zig: src/6model/reprs/Y.c
    );
    try std.testing.expectEqualStrings(
        "-Dzig-reprs: no [zig-reprs] line of build/sources.list is named 'Nope' (known names: X, Y)",
        try unknownReprNameMessage(arena.allocator(), lists, .{ .names = &.{ "Y", "Nope", "Z" } }),
    );
}
