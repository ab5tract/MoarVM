//! The one module every Zig implementation file imports. Re-exports the
//! translated C API as `c` and holds the Zig equivalents of the C macros
//! translate-c cannot express.
pub const c = @import("c");

pub const ThreadContext = c.MVMThreadContext;
pub const Object = c.MVMObject;
pub const Collectable = c.MVMCollectable;
pub const STable = c.MVMSTable;
pub const REPROps = c.MVMREPROps;

const std = @import("std");

// ---- accessor macros from src/6model/6model.h --------------------------

/// STABLE(o)
pub inline fn stable(o: *Object) *STable {
    return o.st;
}
/// REPR(o)
pub inline fn repr(o: *Object) *const REPROps {
    return stable(o).REPR;
}
/// OBJECT_BODY(o)
pub inline fn objectBody(o: *Object) *anyopaque {
    const stooge: *c.MVMObjectStooge = @ptrCast(o);
    return @ptrCast(&stooge.data);
}
/// IS_CONCRETE(o)
pub inline fn isConcrete(o: *Object) bool {
    return (o.header.flags1 & c.MVM_CF_TYPE_OBJECT) == 0;
}

// ---- collectable type checks -------------------------------------------

/// True for MVMCollectable and for every struct that begins with one, either
/// directly (`header: MVMCollectable`: MVMObject, MVMSTable, MVMFrame, ...)
/// or through an embedded MVMObject (`common: MVMObject`: MVMString and the
/// REPR bodies). Being a prefix is what makes the C casts to MVMCollectable*
/// valid, so that is the test.
fn isCollectable(comptime T: type) bool {
    if (T == Collectable) return true;
    const info = @typeInfo(T);
    if (info != .@"struct") return false;
    const st = info.@"struct";
    if (st.field_names.len == 0) return false;
    const first_name = st.field_names[0];
    const first_type = st.field_types[0];
    if (std.mem.eql(u8, first_name, "header") and first_type == Collectable) return true;
    if (std.mem.eql(u8, first_name, "common") and isCollectable(first_type)) return true;
    return false;
}

/// The type a `*T`, `?*T` or `[*c]T` points at; null for anything else.
fn pointee(comptime P: type) ?type {
    var T = P;
    if (@typeInfo(T) == .optional) T = @typeInfo(T).optional.child;
    const info = @typeInfo(T);
    if (info != .pointer or info.pointer.size == .slice) return null;
    return info.pointer.child;
}

/// A collectable pointer: `*T`, `?*T` or `[*c]T` with T collectable.
fn isCollectablePtr(comptime P: type) bool {
    const T = pointee(P) orelse return false;
    return isCollectable(T);
}

// ---- MVM_ASSERT_NOT_FROMSPACE from src/gc/debug.h -----------------------

/// MVM_ASSERT_NOT_FROMSPACE(check_tc, c) (debug.h:12-26): panics if `p`
/// lies in any thread's nursery fromspace or is on a gen2 free list.
/// Compiled in when MVM_GC_DEBUG is non-zero; a no-op otherwise (debug.h:41).
pub inline fn assertNotFromspace(check_tc: *ThreadContext, p: ?*anyopaque) void {
    if (comptime c.MVM_GC_DEBUG == 0) return;
    var cur_thread: [*c]c.MVMThread = check_tc.instance.*.threads;
    if (p != null) {
        while (cur_thread != null) {
            const thread_tc: [*c]ThreadContext = cur_thread.*.body.tc;
            if (thread_tc != null and thread_tc.*.nursery_fromspace != null and
                @intFromPtr(p) >= @intFromPtr(thread_tc.*.nursery_fromspace) and
                @intFromPtr(p) < @intFromPtr(thread_tc.*.nursery_fromspace) + thread_tc.*.nursery_fromspace_size)
                c.MVM_panic(1, "Collectable %p in fromspace accessed", p);
            cur_thread = cur_thread.*.body.next;
        }
        if (@as(*Collectable, @ptrCast(@alignCast(p))).flags2 & c.MVM_CF_DEBUG_IN_GEN2_FREE_LIST != 0)
            c.MVM_panic(1, "Collectable %p in a gen2 freelist accessed", p);
    }
}

// ---- a C read through NULL ----------------------------------------------

/// What a C read through a NULL pointer does on the platforms MoarVM runs
/// on: a fault (SIGSEGV) in the unmapped low page. A port calls this where
/// the C dereferences a pointer that can be NULL on a path the C reaches,
/// instead of unwrapping it (`.?`, a `[*c]` to `[*]` conversion), which in
/// Zig is illegal behaviour the optimiser may build on. It reads, volatile,
/// the byte at `offset` (the offset the C reads at, or 0 where that varies):
/// the same fault at the same kind of address. Where the C's own address
/// would lie beyond the low page its access is undefined, and this fault is
/// the port's defined choice. If the read does not fault (a mapped page 0),
/// `abort()` (SIGABRT).
pub noinline fn nullDeref(offset: usize) noreturn {
    @branchHint(.cold);
    const p: *allowzero const volatile u8 = @ptrFromInt(offset);
    _ = p.*;
    std.c.abort();
}

// ---- the head of MVMOpInfo (src/core/interp.h) ---------------------------

/// The two leading fields of `MVMOpInfo` (src/core/interp.h), which
/// translate-c leaves opaque because the struct has bit-fields:
/// `MVMuint16 opcode` at offset 0 and `const char *name` after it. Only
/// these are read, by the REPRs' spesh hooks (6model/reprs/vmarray/spesh.zig
/// and 6model/reprs/p6/), through `opcodeOf` and `opNameOf`. This is the
/// one mirror of the struct; the test "OpInfoHead mirrors the opcode and
/// name fields of MVMOpInfo" below checks its offsets and sizes against the
/// C compiler (`layout_probe.c`).
pub const OpInfoHead = extern struct {
    opcode: c.MVMuint16,
    name: [*c]const u8,
};

/// The head of an instruction's op info (`ins->info`). The specializer
/// never hands a hook an instruction without op info; were it NULL, this
/// faults where the C's read does.
inline fn opInfoHead(info: ?*const c.MVMOpInfo) *const OpInfoHead {
    return @ptrCast(@alignCast(info orelse nullDeref(@offsetOf(OpInfoHead, "opcode"))));
}

/// `ins->info->opcode`, what a spesh hook switches on.
pub inline fn opcodeOf(info: ?*const c.MVMOpInfo) c.MVMuint16 {
    return opInfoHead(info).opcode;
}

/// `ins->info->name`, the op's name as a spesh hook prints it in a comment.
pub inline fn opNameOf(info: ?*const c.MVMOpInfo) [*c]const u8 {
    return opInfoHead(info).name;
}

// ---- MVM_ASSIGN_REF from src/gc/wb.h ------------------------------------

/// MVM_ASSIGN_REF(tc, update_root, update_addr, referenced) (wb.h:22-38):
/// under MVM_GC_DEBUG the owner check and MVM_ASSERT_NOT_FROMSPACE, then the
/// write barrier, then the store. `addr` is a pointer to the slot (`*?*T` or `*[*c]T`);
/// `v` is the collectable pointer being stored, or `null`.
pub inline fn assignRef(tc: *ThreadContext, update_root: *Collectable, addr: anytype, v: anytype) void {
    const V = @TypeOf(v);
    const referenced: ?*Collectable = if (V == @TypeOf(null)) null else blk: {
        if (comptime !isCollectablePtr(V)) @compileError("assignRef: expected a collectable pointer or null, got " ++ @typeName(V));
        break :blk @ptrCast(v);
    };
    const A = @TypeOf(addr);
    if (comptime (@typeInfo(A) != .pointer or @typeInfo(A).pointer.size != .one or !isCollectablePtr(@typeInfo(A).pointer.child)))
        @compileError("assignRef: expected a pointer to a collectable pointer slot, got " ++ @typeName(A));
    if (comptime c.MVM_GC_DEBUG != 0) {
        if (referenced) |r| {
            if (r.owner == 0) c.MVM_panic(1, "Invalid assignment (maybe of heap frame to stack frame?)");
        }
        assertNotFromspace(tc, referenced);
    }
    c.MVM_gc_write_barrier(tc, update_root, referenced);
    addr.* = v;
}

// ---- MVM_gc_worklist_add from src/gc/worklist.h -------------------------

/// MVM_gc_worklist_add(tc, worklist, item) (worklist.h:33-60 under
/// MVM_GC_DEBUG, :69-78 otherwise), which translate-c cannot express (a
/// statement macro). `item` is the address of a collectable pointer slot
/// (`*?*T`, `**T`, `*[*c]T` or `[*c][*c]T`); the macro casts it to
/// `MVMCollectable **`. A non-null pointee is pushed unless it is in gen2
/// and the worklist excludes gen2; a full list goes to
/// MVM_gc_worklist_add_slow.
pub inline fn worklistAdd(tc: [*c]ThreadContext, worklist: [*c]c.MVMGCWorklist, item: anytype) void {
    const item_to_add: [*c][*c]Collectable = @ptrCast(@alignCast(item));
    if (comptime c.MVM_GC_DEBUG != 0) {
        const o = item_to_add.*;
        if (o != null) {
            if (o.*.owner == 0)
                c.MVM_panic(1, "Zeroed owner in item added to GC worklist");
            // MVMuint32 against AO_t: the C widens the owner.
            if (@as(c.AO_t, o.*.owner) > tc.*.instance.*.next_user_thread_id)
                c.MVM_panic(1, "Invalid owner in item added to GC worklist");
            if (o.*.flags2 & c.MVM_CF_DEBUG_IN_GEN2_FREE_LIST != 0)
                c.MVM_panic(1, "Adding item to worklist already freed in gen2\n");
            if (o.*.flags1 & c.MVM_CF_FRAME != 0) {
                if (@as([*c]c.MVMFrame, @ptrCast(@alignCast(o))).*.static_info == null)
                    c.MVM_panic(1, "Frame with NULL static_info added to worklist");
            } else if ((o.*.flags1 & c.MVM_CF_STABLE) == 0 and @as([*c]Object, @ptrCast(@alignCast(o))).*.st == null)
                c.MVM_panic(1, "NULL STable in item added to GC worklist");
            if (@intFromPtr(o) >= @intFromPtr(tc.*.nursery_alloc) and
                @intFromPtr(o) < @intFromPtr(tc.*.nursery_alloc_limit))
                c.MVM_panic(1, "Adding pointer %p to past fromspace to GC worklist", @as(?*anyopaque, @ptrCast(o)));
        }
    }
    if (item_to_add.* != null and (worklist.*.include_gen2 != 0 or (item_to_add.*.*.flags2 & c.MVM_CF_SECOND_GEN) == 0)) {
        if (worklist.*.items == worklist.*.alloc) {
            c.MVM_gc_worklist_add_slow(tc, worklist, item_to_add);
        } else {
            worklist.*.list[worklist.*.items] = item_to_add;
            worklist.*.items += 1;
        }
    }
}

/// MVM_gc_worklist_add_include_gen2_nocheck(tc, worklist, item)
/// (worklist.h:62-63 under MVM_GC_DEBUG, :83-86 otherwise): pushes `item`
/// unconditionally, NULL pointee included. The caller has called
/// MVM_gc_worklist_presize_for for every item and knows `include_gen2` is
/// set. Under MVM_GC_DEBUG it is MVM_gc_worklist_add (`worklistAdd`).
pub inline fn worklistAddIncludeGen2Nocheck(tc: [*c]ThreadContext, worklist: [*c]c.MVMGCWorklist, item: anytype) void {
    if (comptime c.MVM_GC_DEBUG != 0) return worklistAdd(tc, worklist, item);
    worklist.*.list[worklist.*.items] = @ptrCast(@alignCast(item));
    // MVMuint64 `items++`; the presize leaves room, so it cannot wrap.
    worklist.*.items +%= 1;
}

/// MVM_gc_worklist_add_no_include_gen2_nocheck(tc, worklist, item)
/// (worklist.h:64-65 under MVM_GC_DEBUG, :91-96 otherwise): pushes `item`
/// when its pointee is non-NULL and not in gen2, without a capacity check
/// (the caller has presized). Under MVM_GC_DEBUG it is
/// MVM_gc_worklist_add (`worklistAdd`).
pub inline fn worklistAddNoIncludeGen2Nocheck(tc: [*c]ThreadContext, worklist: [*c]c.MVMGCWorklist, item: anytype) void {
    if (comptime c.MVM_GC_DEBUG != 0) return worklistAdd(tc, worklist, item);
    const item_to_add: [*c][*c]Collectable = @ptrCast(@alignCast(item));
    if (item_to_add.* != null and (item_to_add.*.*.flags2 & c.MVM_CF_SECOND_GEN) == 0) {
        worklist.*.list[worklist.*.items] = item_to_add;
        worklist.*.items +%= 1;
    }
}

// ---- MVMROOT .. MVMROOT6 from src/gc/roots.h ----------------------------

/// Handle returned by `rootN`; `defer r.pop(tc)` ends the scope.
pub const Root = struct {
    n: u32,
    pub inline fn pop(self: Root, tc: *ThreadContext) void {
        if (self.n == 1) c.MVM_gc_root_temp_pop(tc) else c.MVM_gc_root_temp_pop_n(tc, self.n);
    }
};

/// The argument of `root`/`rootN` must be the address of a collectable
/// pointer variable (`*?*T`, `**T` or `*[*c]T` with T collectable); the
/// collector reads and updates the pointee through it.
inline fn checkRef(comptime T: type) void {
    const info = @typeInfo(T);
    const ok = comptime (info == .pointer and info.pointer.size == .one and isCollectablePtr(info.pointer.child));
    if (!ok) @compileError("root: expected a pointer to a collectable pointer (e.g. *?*MVMObject), got " ++ @typeName(T));
}

/// MVM_gc_root_temp_push(tc, obj_ref) (roots.h:12-29) in Zig, so that it
/// inlines into its callers as the C inline does (the translate-c copy is a
/// separate `callconv(.c)` function the Zig callers call out of line): the
/// fast path stores into the always-allocated roots, the slow path is the
/// export `MVM_gc_root_temp_push_slow` (roots.zig `tempPushSlow`).
inline fn tempPush(tc: *ThreadContext, obj_ref: [*c][*c]Collectable) void {
    if (comptime c.MVM_TEMP_ROOT_DEBUG != 0) {
        if (obj_ref == null)
            c.MVM_panic(c.MVM_exitcode_gcroots, "Illegal attempt to add null object address as a temporary root");
    }
    if (tc.num_temproots < c.MVM_TEMP_ROOT_BASE_ALLOC) {
        @branchHint(.likely);
        tc.temproots[tc.num_temproots] = obj_ref;
        tc.num_temproots += 1;
    } else {
        c.MVM_gc_root_temp_push_slow(tc, obj_ref);
    }
}

/// Handle returned by `root`; `defer r.pop(tc)` ends the scope.
pub const TempRoot = struct {
    /// MVM_gc_root_temp_pop(tc) (roots.h:72-78) in Zig, inlined as the C.
    pub inline fn pop(self: TempRoot, tc: *ThreadContext) void {
        _ = self;
        if (comptime c.MVM_TEMP_ROOT_DEBUG != 0) {
            if (tc.num_temproots <= 0)
                c.MVM_panic(1, "Illegal attempt to pop empty temporary root stack");
        }
        // An unsigned decrement, as the C's.
        tc.num_temproots -%= 1;
    }
};

/// MVMROOT(tc, obj) { ... }  ->  const r = root(tc, &obj); defer r.pop(tc);
pub inline fn root(tc: *ThreadContext, slot: anytype) TempRoot {
    checkRef(@TypeOf(slot));
    tempPush(tc, @ptrCast(slot));
    return .{};
}

/// MVMROOTn(tc, a, b, ...) { ... }  ->  const r = rootN(tc, .{ &a, &b }); defer r.pop(tc);
pub inline fn rootN(tc: *ThreadContext, refs: anytype) Root {
    const n = refs.len;
    _ = c.__MVM_gc_root_temp_push_ensure_space(tc, n);
    inline for (refs) |ref| {
        checkRef(@TypeOf(ref));
        c.MVM_gc_root_temp_push(tc, @ptrCast(ref));
    }
    return .{ .n = n };
}

// ---- MVM_trycas from src/moar.h -----------------------------------------

/// MVM_trycas(addr, old, new): full-barrier compare-and-swap of a word-sized
/// slot. `addr` is `*usize` or a pointer to a pointer slot (`*?*T`, `**T`,
/// `*[*c]T`); `old` and `new` have the slot's type. True if the swap happened.
pub inline fn trycas(addr: anytype, old: anytype, new: anytype) bool {
    const A = @TypeOf(addr);
    if (comptime (@typeInfo(A) != .pointer or @typeInfo(A).pointer.size != .one))
        @compileError("trycas: expected a pointer to a word-sized slot, got " ++ @typeName(A));
    const S = @typeInfo(A).pointer.child;
    if (comptime S == usize) {
        return @cmpxchgStrong(usize, addr, old, new, .seq_cst, .seq_cst) == null;
    }
    if (comptime (pointee(S) == null)) @compileError("trycas: slot must be usize or a pointer, got " ++ @typeName(S));
    const slot: *usize = @ptrCast(addr);
    const old_word: usize = @intFromPtr(@as(S, old));
    const new_word: usize = @intFromPtr(@as(S, new));
    return @cmpxchgStrong(usize, slot, old_word, new_word, .seq_cst, .seq_cst) == null;
}

// ---- MVM_free_at_safepoint from src/core/alloc.h ------------------------

/// MVM_free_at_safepoint(tc, p) (alloc.h): queues an MVM_malloc'ed
/// block for MVM_free at the next safepoint (an entry without a free
/// function). The C is a static inline over
/// MVM_trycas_AO, itself a static inline over a C11 atomic that translate-c
/// leaves as an extern declaration nothing defines, so the translated
/// `c.MVM_free_at_safepoint` compiles but does not link; this is its port.
pub fn freeAtSafepoint(tc: *ThreadContext, to_free: *anyopaque) void {
    const Entry = c.MVMAllocSafepointFreeListEntry;
    // MVM_malloc panics rather than returning null.
    const to_add: *Entry = @ptrCast(@alignCast(c.MVM_malloc(@sizeOf(Entry)) orelse unreachable));
    to_add.to_free = to_free;
    to_add.free_function = null;
    const slot: *[*c]Entry = &tc.instance.*.free_at_safepoint;
    while (true) {
        const orig = slot.*;
        to_add.next = orig;
        if (trycas(slot, orig, @as([*c]Entry, to_add))) break;
    }
}

/// MVM_calloc(1, byte_count) (alloc.h): a zeroed block of the VM's
/// allocator, which `MVM_free` and `mvm_allocator` free. It is for REPR
/// data that the C allocates with `MVM_calloc` (P6opaque's REPR data, its
/// zeroed tables and a replaced body): a REPR's Zig file names this helper
/// and makes no `MVM_calloc` call of its own. Never null: the C panics
/// when the allocator has no memory.
pub fn allocZeroed(byte_count: usize) [*]u8 {
    return @ptrCast(c.MVM_calloc(1, byte_count) orelse unreachable);
}

// ---- std.mem.Allocator over MVM_malloc / MVM_free -------------------------

fn mvmAlloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
    // MVM_malloc gives malloc alignment (16 bytes); refuse more rather than
    // hand back misaligned memory.
    if (alignment.compare(.gt, .@"16")) return null;
    const p = c.MVM_malloc(len) orelse return null;
    return @ptrCast(p);
}

fn mvmResize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
    return false;
}

fn mvmRemap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, _: usize) ?[*]u8 {
    // As mvmAlloc: MVM_realloc keeps malloc alignment (16 bytes) only.
    if (alignment.compare(.gt, .@"16")) return null;
    // MVM_realloc may move the block, which remap allows; it panics rather
    // than returning null.
    const p = c.MVM_realloc(memory.ptr, new_len) orelse return null;
    return @ptrCast(p);
}

fn mvmFree(_: *anyopaque, memory: []u8, _: std.mem.Alignment, _: usize) void {
    c.MVM_free(memory.ptr);
}

/// Allocator over MVM_malloc/MVM_realloc/MVM_free. Remap is MVM_realloc (the
/// block may move); resize is unsupported, since MVM_realloc cannot promise
/// to stay in place. Allocations are at most 16-byte aligned.
pub const mvm_allocator: std.mem.Allocator = .{
    .ptr = undefined,
    .vtable = &.{
        .alloc = mvmAlloc,
        .resize = mvmResize,
        .remap = mvmRemap,
        .free = mvmFree,
    },
};

// ---- tests (compiled only by `zig build unit-test`, linked against libmoar)

extern fn moar_probe_sizeof_tc() usize;
extern fn moar_probe_sizeof_instance() usize;
extern fn moar_probe_offsetof_num_temproots() usize;
extern fn moar_probe_offsetof_int_const_cache() usize;
extern fn moar_probe_offsetof_object_st() usize;

test "translated struct layouts match the C compiler" {
    try std.testing.expectEqual(moar_probe_sizeof_tc(), @sizeOf(c.MVMThreadContext));
    try std.testing.expectEqual(moar_probe_sizeof_instance(), @sizeOf(c.MVMInstance));
    try std.testing.expectEqual(moar_probe_offsetof_num_temproots(), @offsetOf(c.MVMThreadContext, "num_temproots"));
    try std.testing.expectEqual(moar_probe_offsetof_int_const_cache(), @offsetOf(c.MVMInstance, "int_const_cache"));
    try std.testing.expectEqual(moar_probe_offsetof_object_st(), @offsetOf(c.MVMObject, "st"));
}

extern fn moar_probe_offsetof_opinfo_opcode() usize;
extern fn moar_probe_sizeof_opinfo_opcode() usize;
extern fn moar_probe_offsetof_opinfo_name() usize;
extern fn moar_probe_sizeof_opinfo_name() usize;

test "OpInfoHead mirrors the opcode and name fields of MVMOpInfo" {
    try std.testing.expectEqual(moar_probe_offsetof_opinfo_opcode(), @offsetOf(OpInfoHead, "opcode"));
    try std.testing.expectEqual(moar_probe_sizeof_opinfo_opcode(), @sizeOf(@FieldType(OpInfoHead, "opcode")));
    try std.testing.expectEqual(moar_probe_offsetof_opinfo_name(), @offsetOf(OpInfoHead, "name"));
    try std.testing.expectEqual(moar_probe_sizeof_opinfo_name(), @sizeOf(@FieldType(OpInfoHead, "name")));
    // And it reads what the op table holds: an op the array's hook
    // switches on and one the P6 family's hooks do.
    const elems_info = c.MVM_op_get_op(c.MVM_OP_elems);
    try std.testing.expectEqual(@as(c.MVMuint16, c.MVM_OP_elems), opcodeOf(elems_info));
    try std.testing.expectEqualStrings("elems", std.mem.span(opNameOf(elems_info)));
    const decont_u_info = c.MVM_op_get_op(c.MVM_OP_decont_u);
    try std.testing.expectEqual(@as(c.MVMuint16, c.MVM_OP_decont_u), opcodeOf(decont_u_info));
    try std.testing.expectEqualStrings("decont_u", std.mem.span(opNameOf(decont_u_info)));
}

test "root and rootN push and pop temp roots" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    const before = tc.num_temproots;
    var a: ?*Object = instance.*.VMNull;
    var b: ?*Object = instance.*.VMNull;
    var d: ?*Object = instance.*.VMNull;
    {
        const r = root(tc, &a);
        defer r.pop(tc);
        try std.testing.expectEqual(before + 1, tc.num_temproots);
    }
    try std.testing.expectEqual(before, tc.num_temproots);
    {
        const r = rootN(tc, .{ &a, &b });
        defer r.pop(tc);
        try std.testing.expectEqual(before + 2, tc.num_temproots);
    }
    try std.testing.expectEqual(before, tc.num_temproots);
    {
        const r = rootN(tc, .{ &a, &b, &d, &a, &b, &d });
        defer r.pop(tc);
        try std.testing.expectEqual(before + 6, tc.num_temproots);
    }
    try std.testing.expectEqual(before, tc.num_temproots);
}

test "root grows through the slow path past MVM_TEMP_ROOT_BASE_ALLOC" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    const before = tc.num_temproots;
    // Enough slots to pass the always-allocated roots from wherever the
    // boot left the stack.
    var slots: [c.MVM_TEMP_ROOT_BASE_ALLOC + 4]?*Object = @splat(instance.*.VMNull);
    var handles: [slots.len]TempRoot = undefined;
    for (&slots, &handles) |*slot, *h| h.* = root(tc, slot);
    try std.testing.expectEqual(before + slots.len, tc.num_temproots);
    try std.testing.expect(tc.alloc_temproots >= tc.num_temproots);
    for (&slots, 0..) |*slot, i|
        try std.testing.expectEqual(@intFromPtr(slot), @intFromPtr(tc.temproots[before + i]));
    for (handles) |h| h.pop(tc);
    try std.testing.expectEqual(before, tc.num_temproots);
}

test "assignRef stores and applies the write barrier" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    const array_type: *Object = instance.*.boot_types.BOOTArray;
    var holder: ?*Object = c.MVM_repr_alloc_init(tc, array_type);
    const r = root(tc, &holder);
    defer r.pop(tc);
    const value: ?*Object = c.MVM_repr_alloc_init(tc, array_type);
    var slot: ?*Object = null;
    const gen2_before = tc.num_gen2roots;
    assignRef(tc, @ptrCast(holder.?), &slot, value);
    try std.testing.expectEqual(value, slot);
    try std.testing.expectEqual(gen2_before, tc.num_gen2roots);
    // Pretend the holder is in gen2: the barrier must now record it.
    holder.?.header.flags2 |= c.MVM_CF_SECOND_GEN;
    assignRef(tc, @ptrCast(holder.?), &slot, value);
    try std.testing.expectEqual(gen2_before + 1, tc.num_gen2roots);
    try std.testing.expect((holder.?.header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST) != 0);
    // Undo so the destroy-time collection sees two ordinary nursery objects:
    // clear the flags, take the holder off the gen2 root list the barrier put
    // it on, and clear the "referenced from gen2" mark on the value. (The
    // root handle's defer pops before the destroy defer runs, so the holder
    // is unrooted by then, as any ordinary nursery object would be.)
    holder.?.header.flags2 &= ~@as(u8, c.MVM_CF_SECOND_GEN | c.MVM_CF_IN_GEN2_ROOT_LIST);
    tc.num_gen2roots = gen2_before;
    value.?.header.flags2 &= ~@as(u8, c.MVM_CF_REF_FROM_GEN2);
    try std.testing.expectEqual(gen2_before, tc.num_gen2roots);
}

test "assignRef of a live nursery object passes the debug checks" {
    // At -Dgc-debug=1 this walks every thread's fromspace and the gen2
    // free-list flag (MVM_ASSERT_NOT_FROMSPACE); at 0 the checks are absent.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    const array_type: *Object = instance.*.boot_types.BOOTArray;
    var holder: ?*Object = c.MVM_repr_alloc_init(tc, array_type);
    const r = root(tc, &holder);
    defer r.pop(tc);
    const value: ?*Object = c.MVM_repr_alloc_init(tc, array_type);
    try std.testing.expect(@intFromPtr(value) >= @intFromPtr(tc.nursery_tospace) and
        @intFromPtr(value) < @intFromPtr(tc.nursery_alloc_limit));
    var slot: ?*Object = null;
    assignRef(tc, @ptrCast(holder.?), &slot, value);
    try std.testing.expectEqual(value, slot);
    assignRef(tc, @ptrCast(holder.?), &slot, null);
    try std.testing.expectEqual(@as(?*Object, null), slot);
}

test "worklistAdd skips null and, unless include_gen2, gen2 items" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    var gen2_obj: ?*Object = instance.*.VMNull; // allocated in gen2 at boot
    try std.testing.expect(gen2_obj.?.header.flags2 & c.MVM_CF_SECOND_GEN != 0);
    var nursery_obj: ?*Object = c.MVM_repr_alloc_init(tc, instance.*.boot_types.BOOTArray);
    var none: ?*Object = null;
    inline for (.{ 0, 1 }) |include_gen2| {
        const wl = c.MVM_gc_worklist_create(tc, include_gen2);
        defer c.MVM_gc_worklist_destroy(tc, wl);
        worklistAdd(tc, wl, &none);
        worklistAdd(tc, wl, &gen2_obj);
        worklistAdd(tc, wl, &nursery_obj);
        try std.testing.expectEqual(@as(u64, 1 + include_gen2), wl.*.items);
        try std.testing.expectEqual(@intFromPtr(&nursery_obj), @intFromPtr(wl.*.list[include_gen2]));
        // Past alloc the slow path grows the list.
        for (0..300) |_| worklistAdd(tc, wl, &nursery_obj);
        try std.testing.expectEqual(@as(u64, 301 + include_gen2), wl.*.items);
        try std.testing.expectEqual(@as(u64, 512), wl.*.alloc);
    }
}

test "stable, repr, objectBody and isConcrete" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *ThreadContext = instance.*.main_thread;
    const null_obj: *Object = instance.*.VMNull;
    try std.testing.expect(!isConcrete(null_obj)); // VMNull is a type object
    try std.testing.expectEqual(stable(null_obj).REPR, repr(null_obj));
    const array_type: *Object = instance.*.boot_types.BOOTArray;
    try std.testing.expect(!isConcrete(array_type));
    const arr: *Object = c.MVM_repr_alloc_init(tc, array_type);
    try std.testing.expect(isConcrete(arr));
    try std.testing.expectEqual(@intFromPtr(arr) + @sizeOf(Object), @intFromPtr(objectBody(arr)));
}

test "trycas swaps only when the slot holds the expected value" {
    var slot: usize = 1;
    try std.testing.expect(trycas(&slot, @as(usize, 1), @as(usize, 2)));
    try std.testing.expectEqual(@as(usize, 2), slot);
    try std.testing.expect(!trycas(&slot, @as(usize, 1), @as(usize, 3)));
    try std.testing.expectEqual(@as(usize, 2), slot);
}

test "freeAtSafepoint queues the block on the instance's list" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance); // runs MVM_alloc_safepoint
    const tc: *ThreadContext = instance.*.main_thread;
    const before = instance.*.free_at_safepoint;
    const block = c.MVM_malloc(64).?;
    freeAtSafepoint(tc, block);
    const head = instance.*.free_at_safepoint;
    try std.testing.expect(head != before);
    try std.testing.expectEqual(@as(?*anyopaque, block), head.*.to_free);
    try std.testing.expect(head.*.free_function == null);
    try std.testing.expect(head.*.next == before);
}

/// What the free function of the test below was called with, and how often.
var safepoint_free_function_calls: usize = 0;
var safepoint_free_function_argument: ?*anyopaque = null;
fn countingSafepointFreeFunction(to_free: ?*anyopaque) callconv(.c) void {
    safepoint_free_function_calls += 1;
    safepoint_free_function_argument = to_free;
    c.MVM_free(to_free);
}

test "MVM_alloc_safepoint frees an entry that has a free function with it, once" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance); // runs MVM_alloc_safepoint again
    const tc: *ThreadContext = instance.*.main_thread;
    const Entry = c.MVMAllocSafepointFreeListEntry;
    // An entry as MVM_free_at_safepoint_with_function makes one (the C
    // function does not link here; see freeAtSafepoint), in front of a
    // plain one.
    const plain_block = c.MVM_malloc(64).?;
    freeAtSafepoint(tc, plain_block);
    const owning_block = c.MVM_malloc(64).?;
    const entry: *Entry = @ptrCast(@alignCast(c.MVM_malloc(@sizeOf(Entry)).?));
    entry.to_free = owning_block;
    entry.free_function = countingSafepointFreeFunction;
    entry.next = instance.*.free_at_safepoint;
    instance.*.free_at_safepoint = entry;

    safepoint_free_function_calls = 0;
    safepoint_free_function_argument = null;
    c.MVM_alloc_safepoint(tc);
    try std.testing.expectEqual(@as(usize, 1), safepoint_free_function_calls);
    try std.testing.expectEqual(@as(?*anyopaque, owning_block), safepoint_free_function_argument);
    try std.testing.expect(instance.*.free_at_safepoint == null);
}

test "mvm_allocator allocates and frees through MVM_malloc" {
    const buf = try mvm_allocator.alloc(u8, 4096);
    defer mvm_allocator.free(buf);
    @memset(buf, 0xAB);
    try std.testing.expectEqual(@as(u8, 0xAB), buf[4095]);
}

test "an ArrayList over mvm_allocator grows through remap one entry at a time" {
    // ensureTotalCapacityPrecise tries remap first (std/array_list.zig), so
    // with remap over MVM_realloc each growth is one MVM_realloc to exactly
    // len + 1 entries, the C's realloc sequence (collect.c:468-470).
    var list: std.ArrayList([2]usize) = .empty;
    defer list.deinit(mvm_allocator);
    for (1..12) |n| {
        list.ensureTotalCapacityPrecise(mvm_allocator, list.items.len + 1) catch unreachable;
        list.appendAssumeCapacity(.{ n, n });
        try std.testing.expectEqual(n, list.items.len);
        try std.testing.expectEqual(n, list.capacity);
    }
    // The contents survive the moves.
    for (list.items, 1..) |e, n| try std.testing.expectEqual([2]usize{ n, n }, e);
    // Remap is MVM_realloc: it hands back a usable block of the new size.
    const buf = try mvm_allocator.alloc(u8, 16);
    @memset(buf, 0x5A);
    const grown = mvm_allocator.remap(buf, 4096) orelse return error.TestUnexpectedResult;
    defer mvm_allocator.free(grown);
    try std.testing.expectEqual(@as(usize, 4096), grown.len);
    try std.testing.expectEqual(@as(u8, 0x5A), grown[15]);
}

test "trycas swaps pointer slots" {
    var x: u32 = 0;
    var y: u32 = 0;
    var opt: ?*u32 = null;
    try std.testing.expect(trycas(&opt, @as(?*u32, null), @as(?*u32, &x)));
    try std.testing.expectEqual(@as(?*u32, &x), opt);
    try std.testing.expect(!trycas(&opt, @as(?*u32, null), @as(?*u32, &y)));
    try std.testing.expectEqual(@as(?*u32, &x), opt);
    var cptr: [*c]u32 = &x;
    try std.testing.expect(trycas(&cptr, @as([*c]u32, &x), @as([*c]u32, &y)));
    try std.testing.expect(cptr == &y);
    try std.testing.expect(!trycas(&cptr, @as([*c]u32, &x), @as([*c]u32, &x)));
    try std.testing.expect(cptr == &y);
}
