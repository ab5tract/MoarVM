//! The P6str REPR: the native string box (`MVMP6str`,
//! src/6model/reprs/P6str.h), as src/6model/reprs/P6str.c does it: its
//! functions, its declaration and its table. The exports are in
//! ../P6str.zig; what P6str shares with P6int and P6num is in shared.zig.
//!
//! A P6str box holds one `MVMString *`, which is a reference to a collected
//! object. That is what sets this REPR apart from the other two:
//!
//! - every store of the value goes through the write barrier
//!   (`moar.assignRef`, the C's `MVM_ASSIGN_REF`): `copyTo`, `setStr` and
//!   `deserialize`. Without it a string in the nursery stored into an
//!   object of the old generation is not kept by the next collection;
//! - `gcMark` gives the collector the slot, so it keeps the string and
//!   writes its new address into the box when it moves it;
//! - `describeRefs` gives the heap snapshot the string by name ("Boxed
//!   string"). Until the ported-bugs interlude the slot was null, in the C
//!   and here, and the snapshot took the reference from `gcMark`, without a
//!   description (p6-differences.md C9);
//! - there is no width and no REPR data: one storage spec for every type,
//!   an empty `compose`, no allocator;
//! - the specializer rewrites every type, a finalizer excepted for the box.
//!
//! The null string is a value like any other: it is stored, read, copied,
//! serialized and skipped by the mark (C's NULL in the slot).
//!
//! Pointers. `data` is where the slot lies: the body of a box, or a place
//! inside the body of another object (a P6opaque attribute), and then
//! `root`, the object the barrier is applied to, is that other object. The
//! slot is read and written with no alignment assumed (`shared.valueAt`).
//! The one function here that takes `data` as aligned is `gcMark`: the
//! collector's worklist holds aligned slot addresses (`moar.worklistAdd`
//! casts to one itself), and every caller of a P6str's `gc_mark` passes an
//! aligned slot. A build has two callers. One passes an object's body: the
//! collector, where it marks an object (`markCollectable` in
//! src/zig/gc/collect.zig in the default build, `MVM_gc_mark_collectable`
//! in src/gc/collect.c with `-Dzig-gc=false`; a build has one of the two).
//! The other, P6opaque's own `gc_mark` (src/6model/reprs/P6opaque.c),
//! passes a flattened attribute at the storage spec's alignment; the heap
//! snapshot reaches a flattened attribute the same way, since P6opaque has
//! no `describe_refs` (`process_object` in src/profiler/heapsnapshot.c).
//! For a box the snapshot calls `describeRefs`, which reads the slot and
//! assumes no alignment. `root` is
//! dereferenced by the barrier, as in the C, and is an object wherever the
//! C calls these functions; `getStr` does not use it.
//!
//! Nothing here is exported, so the unit tests link this file beside
//! libmoar.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../../repr.zig");
const shared = @import("shared.zig");

const Tc = shared.Tc;
const St = shared.St;
const Obj = shared.Obj;
const Reader = shared.Reader;
const Writer = shared.Writer;

/// This file, for the declaration: there a slot has its vtable name, and
/// four of the functions below have that name too (`serialize`,
/// `deserialize`, `compose`, `spesh`), so the declaration names them through
/// this.
const functions = @This();

/// The object, its body and the body's one field, all defined once, in
/// P6str.h.
const Instance = c.MVMP6str;
const Body = c.MVMP6strBody;
const Value = @FieldType(Body, "value");

// ---- the layouts ---------------------------------------------------------------

// Generates nothing: what the code below and its C readers rely on
// (debugserver.c reads the body directly). The value is the body's first
// and only field, one string pointer, 24 bytes into the object.
// `layout_probe.c` gives the C compiler's values for the same, which
// test/p6str_test.zig compares with translate-c's.
comptime {
    std.debug.assert(Value == [*c]c.MVMString);
    std.debug.assert(@sizeOf(Body) == @sizeOf(Value));
    std.debug.assert(@offsetOf(Body, "value") == 0);
    std.debug.assert(@sizeOf(Instance) == 32);
    std.debug.assert(shared.valueOffset(Instance) == 24);
}

// ---- the box functions and copy_to -----------------------------------------------

/// `MVMP6str_set_str` (P6str.c 27-29), the table's `set_str`: stores
/// `value`, which may be the null string, in the slot at `data`, through
/// the write barrier on `root`, the object the slot lies in.
pub fn setStr(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: [*c]c.MVMString) callconv(.c) void {
    _ = st;
    moar.assignRef(tc, &root.*.header, &shared.valueAt(Value, data).*, value);
}

/// `MVMP6str_get_str` (P6str.c 31-33), the table's `get_str`: the string in
/// the slot at `data`, NULL for the null string.
pub fn getStr(tc: Tc, st: St, root: Obj, data: ?*anyopaque) callconv(.c) [*c]c.MVMString {
    _ = tc;
    _ = st;
    _ = root;
    return shared.valueAt(Value, data).*;
}

/// `copy_to` (P6str.c 21-25): the string of the slot at `source` into the
/// slot at `destination`, through the write barrier on `destination_root`.
pub fn copyTo(tc: Tc, st: St, source: ?*anyopaque, destination_root: Obj, destination: ?*anyopaque) callconv(.c) void {
    _ = st;
    moar.assignRef(tc, &destination_root.*.header, &shared.valueAt(Value, destination).*, shared.valueAt(Value, source).*);
}

// ---- the collector ---------------------------------------------------------------

/// `gc_mark` (P6str.c 54-56): adds the slot at `data` to the worklist, so
/// the collector keeps the string and, when it moves it, stores the new
/// address in the slot. A slot that holds the null string is not added
/// (`moar.worklistAdd`). The slot's address goes to the collector as the
/// aligned `MVMCollectable **` its worklist holds; see "Pointers" above.
pub fn gcMark(tc: Tc, st: St, data: ?*anyopaque, worklist: [*c]c.MVMGCWorklist) callconv(.c) void {
    _ = st;
    const body: [*c]Body = @ptrCast(@alignCast(data));
    moar.worklistAdd(tc, worklist, &body.*.value);
}

// ---- the heap snapshot -----------------------------------------------------------

/// The name a heap snapshot gives the reference from a box to its string.
/// A constant with static storage: the snapshot keeps the pointer and does
/// not free it (`MVM_profile_heap_add_collectable_rel_const_cstr`).
const boxed_string_description: [*:0]const u8 = "Boxed string";

/// `describe_refs` (P6str.c 128-131): reports the string in the slot at
/// `data` to the heap snapshot as one reference with a name. The null
/// string is no reference (the C function called here skips it). The slot
/// is read, not handed over, so nothing is assumed of its alignment.
pub fn describeRefs(tc: Tc, snapshot_state: [*c]c.MVMHeapSnapshotState, st: St, data: ?*anyopaque) callconv(.c) void {
    _ = st;
    const string = shared.valueAt(Value, data).*;
    c.MVM_profile_heap_add_collectable_rel_const_cstr(tc, snapshot_state, @ptrCast(string), boxed_string_description);
}

// ---- the storage spec and compose ------------------------------------------------

/// The one storage spec of every P6str type (P6str.c 35-42): a pointer's
/// width and alignment, boxing a string.
pub const storage_spec: c.MVMStorageSpec = .{
    .inlineable = c.MVM_STORAGE_SPEC_INLINED,
    .bits = @bitSizeOf(Value),
    .@"align" = @alignOf(?*anyopaque),
    .boxed_primitive = c.MVM_STORAGE_SPEC_BP_STR,
    .can_box = c.MVM_STORAGE_SPEC_CAN_BOX_STR,
    .is_unsigned = 0,
};

/// `get_storage_spec` (P6str.c 45-47): `storage_spec`, for every type.
pub fn getStorageSpec(tc: Tc, st: St) callconv(.c) [*c]const c.MVMStorageSpec {
    _ = tc;
    _ = st;
    return &storage_spec;
}

/// `compose` (P6str.c 50-51): nothing; a P6str type has nothing to
/// configure, and whatever the info hash holds is ignored.
pub fn compose(tc: Tc, st: St, info_hash: Obj) callconv(.c) void {
    _ = tc;
    _ = st;
    _ = info_hash;
}

// ---- serialization ---------------------------------------------------------------

/// `deserialize_stable_size` (P6str.c 59-61): `st->size =
/// sizeof(MVMP6str)`.
pub const deserializeStableSize = shared.deserializeStableSize(Instance);

/// `deserialize` (P6str.c 63-66): the string read (first, as the C's macro
/// evaluates it) is stored in the slot at `data` through the write barrier
/// on `root`. The deserializer allocates its objects in the old generation
/// and the string can be young, so this barrier is the one that keeps the
/// strings of a precompiled file (p6-differences.md D10).
pub fn deserialize(tc: Tc, st: St, root: Obj, data: ?*anyopaque, reader: Reader) callconv(.c) void {
    _ = st;
    const value = c.MVM_serialization_read_str(tc, reader);
    moar.assignRef(tc, &root.*.header, &shared.valueAt(Value, data).*, value);
}

/// `serialize` (P6str.c 68-70): writes the string in the slot at `data`. It
/// reads the slot itself, where P6int and P6num call their getters.
pub fn serialize(tc: Tc, st: St, data: ?*anyopaque, writer: Writer) callconv(.c) void {
    _ = st;
    c.MVM_serialization_write_str(tc, writer, shared.valueAt(Value, data).*);
}

// ---- the specializer ---------------------------------------------------------------

/// The REPR's `spesh` (P6str.c 72-123), for every P6str type (there is no
/// width to go by; p6-differences.md D8):
///
/// - `box_s` into a type without a finalizer becomes `sp_fastcreate` then
///   `sp_bind_s_nowb` (`shared.boxIntoNewObject`; no write barrier, the
///   object is new); a type with a finalizer is left alone;
/// - `unbox_s` and `decont_s` become `sp_get_s`
///   (`shared.lowerToDirectRead`) for every type, on an object known to be
///   concrete (OB183's sibling). A `decont_s` of a type with a container
///   spec is left alone: it is the container's fetch (OB225, open in the
///   C);
/// - every other instruction is left as it is.
pub fn spesh(tc: Tc, st: St, graph: shared.Graph, basic_block: shared.BasicBlock, ins: shared.Ins) callconv(.c) void {
    switch (moar.opcodeOf(ins.*.info)) {
        c.MVM_OP_box_s => if ((st.*.mode_flags & c.MVM_FINALIZE_TYPE) == 0)
            shared.boxIntoNewObject(Instance, tc, st, graph, basic_block, ins, c.MVM_OP_sp_bind_s_nowb),
        c.MVM_OP_unbox_s, c.MVM_OP_decont_s => shared.lowerToDirectRead(Instance, tc, st, graph, ins, c.MVM_OP_sp_get_s),
        else => {},
    }
}

// ---- the declaration and the table -------------------------------------------------

/// The REPR as `repr.Ops` reads it: each public declaration fills the
/// vtable slot of its name (the nested `box_funcs` the slots of
/// `MVMREPROps_Boxing`), in the C table's order. Of the slots not
/// declared, nine have no default function and are null: `initialize`,
/// `change_type`, `serialize_repr_data`, `deserialize_repr_data` and
/// `gc_free_repr_data` (there is no REPR data), `gc_free`, `gc_cleanup`,
/// `gc_mark_repr_data` and `unmanaged_size`. Every
/// other one gets its `MVM_REPR_DEFAULT_*` function: `attr_funcs`,
/// `pos_funcs`, `ass_funcs`, `elems` and the int, uint, num and boxed-ref
/// slots of `box_funcs`. That is P6str.c's table, slot for slot
/// (test/p6str_vtable_c.tsv). P6str allocates nothing, so, unlike P6int
/// and P6num, the declaration is not generic over an allocator:
/// `MVMP6str_initialize` in ../P6str.zig returns the address of this
/// `table` (the table itself is not an exported symbol, as the C's is
/// static) and the unit tests check the same one.
pub const declaration = struct {
    pub const name = "P6str";
    pub const ID = c.MVM_REPR_ID_P6str;
    // `table` below is built from this struct, and this slot refers to
    // `table`: a cycle that compiles because the slot needs only `&table`,
    // the address of a container-level constant (see ../VMArray.zig). The
    // `null` says that the type has no REPR data.
    pub const type_object_for = shared.typeObjectFor(&table, Instance, null);
    /// The C function itself: serialization.c allocates boot string boxes
    /// with it directly, which is right only while this slot is that
    /// function and `initialize` is null.
    pub const allocate = &c.MVM_gc_allocate_object;
    pub const copy_to = copyTo;
    pub const box_funcs = struct {
        pub const set_str = setStr;
        pub const get_str = getStr;
    };
    pub const get_storage_spec = getStorageSpec;
    pub const serialize = functions.serialize;
    pub const deserialize = functions.deserialize;
    pub const deserialize_stable_size = deserializeStableSize;
    pub const gc_mark = gcMark;
    pub const compose = functions.compose;
    pub const spesh = functions.spesh;
    pub const describe_refs = describeRefs;
};

/// P6str's vtable, with static storage as the C's `P6str_this_repr`.
/// `declaration.type_object_for` holds its address (see there).
pub const table: c.MVMREPROps = repr.Ops(declaration);
