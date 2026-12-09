//! Tests of the allocation wrappers of src/core/alloc.h (`MVM_malloc`,
//! `MVM_calloc`, `MVM_realloc`, `MVM_recalloc`): none answers a request for
//! 0 bytes with NULL, whatever the C library does with 0 (C17 7.22.3p1 lets
//! it return NULL; C23 leaves `realloc(p, 0)` undefined), and a request that
//! cannot be met still panics. OB25, traces llm/bench/cfix-open-bugs.md; the
//! record is traces llm/bench/kb-small.md.
//!
//! Each wrapper is called both as the C compiles it (the probes of
//! src/zig/test/layout_probe.c) and as translate-c translates it (`c.`),
//! which is what the Zig code calls. On mimalloc every zero-byte request got
//! a block before the fix too; with `-Dmimalloc=false` the C library's
//! `realloc(p, 0)` frees `p` and returns NULL, which the wrappers passed on.
//! A C library whose `malloc(0)` is NULL is the subject of the KB6 row with
//! a preloaded shim (traces llm/bench/ob-repro/KB6-small/fix/).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const childRun = int_test.childRun;

extern fn moar_probe_malloc(size: usize) ?*anyopaque;
extern fn moar_probe_calloc(num: usize, size: usize) ?*anyopaque;
extern fn moar_probe_realloc(p: ?*anyopaque, size: usize) ?*anyopaque;
extern fn moar_probe_recalloc(p: ?*anyopaque, old_size: usize, size: usize) ?*anyopaque;
extern fn moar_probe_free(p: ?*anyopaque) void;

/// Who compiled the wrapper a test calls.
const Side = enum { c_compiler, translate_c };

/// The block a wrapper gave, kept from the optimizer: a block that is only
/// tested for NULL and freed lets it drop the C library's call inside the
/// translated wrapper (inlined here) and take the call as a success. Seen
/// on the translate-c side of the wrapping calloc below before this.
fn kept(block: ?*anyopaque) ?*anyopaque {
    std.mem.doNotOptimizeAway(block);
    return block;
}

fn wrapperMalloc(side: Side, size: usize) ?*anyopaque {
    return kept(switch (side) {
        .c_compiler => moar_probe_malloc(size),
        .translate_c => c.MVM_malloc(size),
    });
}
fn wrapperCalloc(side: Side, num: usize, size: usize) ?*anyopaque {
    return kept(switch (side) {
        .c_compiler => moar_probe_calloc(num, size),
        .translate_c => c.MVM_calloc(num, size),
    });
}
fn wrapperRealloc(side: Side, p: ?*anyopaque, size: usize) ?*anyopaque {
    return kept(switch (side) {
        .c_compiler => moar_probe_realloc(p, size),
        .translate_c => c.MVM_realloc(p, size),
    });
}
fn wrapperRecalloc(side: Side, p: ?*anyopaque, old_size: usize, size: usize) ?*anyopaque {
    return kept(switch (side) {
        .c_compiler => moar_probe_recalloc(p, old_size, size),
        .translate_c => c.MVM_recalloc(p, old_size, size),
    });
}
fn wrapperFree(side: Side, p: ?*anyopaque) void {
    switch (side) {
        .c_compiler => moar_probe_free(p),
        .translate_c => c.MVM_free(p),
    }
}

test "a request for 0 bytes gets a block from every allocation wrapper" {
    for ([_]Side{ .c_compiler, .translate_c }) |side| {
        errdefer std.debug.print("side {s}\n", .{@tagName(side)});

        const from_malloc = wrapperMalloc(side, 0);
        try expect(from_malloc != null);
        wrapperFree(side, from_malloc);

        // A count of 0 and a size of 0, each with the other not 0.
        const from_calloc_no_count = wrapperCalloc(side, 0, 8);
        try expect(from_calloc_no_count != null);
        wrapperFree(side, from_calloc_no_count);
        const from_calloc_no_size = wrapperCalloc(side, 8, 0);
        try expect(from_calloc_no_size != null);
        wrapperFree(side, from_calloc_no_size);

        const from_realloc_of_null = wrapperRealloc(side, null, 0);
        try expect(from_realloc_of_null != null);
        wrapperFree(side, from_realloc_of_null);

        // A block shrunk to 0 bytes: a block, which MVM_free takes (the C
        // library's realloc(p, 0) frees p and returns NULL).
        const block_for_realloc = wrapperMalloc(side, 8);
        try expect(block_for_realloc != null);
        const from_realloc_of_block = wrapperRealloc(side, block_for_realloc, 0);
        try expect(from_realloc_of_block != null);
        wrapperFree(side, from_realloc_of_block);

        const block_for_recalloc = wrapperCalloc(side, 1, 8);
        try expect(block_for_recalloc != null);
        const from_recalloc_of_block = wrapperRecalloc(side, block_for_recalloc, 8, 0);
        try expect(from_recalloc_of_block != null);
        wrapperFree(side, from_recalloc_of_block);

        // The growing half of recalloc still zeroes what it adds.
        const grown = wrapperRecalloc(side, wrapperMalloc(side, 0), 0, 16);
        try expect(grown != null);
        const grown_bytes: [*]const u8 = @ptrCast(grown.?);
        for (grown_bytes[0..16]) |byte| try expectEqual(@as(u8, 0), byte);
        wrapperFree(side, grown);
    }
}

fn callocWhoseProductWraps(side: Side) void {
    // 2**63 * 2 is 0 in a size_t: a request no allocator can meet, not a
    // request for 0 bytes. The count and the size are tested, never their
    // product, so this panics rather than returning a block.
    _ = wrapperCalloc(side, @as(usize, 1) << 63, 2);
}

test "a calloc whose product wraps to 0 still panics" {
    for ([_]Side{ .c_compiler, .translate_c }) |side| {
        errdefer std.debug.print("side {s}\n", .{@tagName(side)});
        const result = try childRun(callocWhoseProductWraps, .{side});
        try result.expectHas("MoarVM panic: Memory allocation failed; could not allocate 0 bytes\n");
        try expectEqual(@as(?u8, 1), result.exit_code);
    }
}
