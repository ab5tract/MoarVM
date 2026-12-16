//! P6opaque's delegate functions (P6opaque.c 1858-2060): the slots of the
//! vtable's `pos_funcs` and `ass_funcs` that P6opaque has, `elems`, and
//! `MVM_P6opaque_at_pos`, which the root exports.
//!
//! A type may name one reference attribute as its positional delegate and
//! one as its associative delegate (`pos_del_slot`, `ass_del_slot`; -1 for
//! none). A positional or associative operation on an object of the type
//! is handed to the object in that attribute, by that object's REPR. A
//! delegate that was never bound is auto-vivified first, as
//! `get_attribute` vivifies the attribute (`getDelegate`).
//!
//! None of these functions tests the REPR data in the C. Each unwraps it
//! here (`layout.requireReprData`, the ruling R7).
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;

/// `die_no_pos_del` (P6opaque.c 1858-1860).
fn dieNoPosDel(tc: Tc, st: St) noreturn {
    c.MVM_exception_throw_adhoc(tc, "This type (%s) does not support positional operations", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `die_no_ass_del` (P6opaque.c 2002-2004).
fn dieNoAssDel(tc: Tc, st: St) noreturn {
    c.MVM_exception_throw_adhoc(tc, "This type (%s) does not support associative operations", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `get_delegate` (P6opaque.c 1862-1906): the delegate in `delegate_slot`,
/// auto-vivified as `get_attribute` does when the slot holds none: a
/// concrete auto-viv value is cloned and the clone bound into the slot, a
/// type object is bound as it is, and without a value the delegate is
/// VMNull, whose REPR refuses what is asked of it. A clone is an
/// allocation, which can move what the caller hands on to the delegate:
/// the object or string in `value` (when `kind` says it holds one) and the
/// object in `key` are kept rooted across it (either may be null; `kind`
/// is not looked at without a value). `data` is the object's real body.
/// A delegate that is a type object is handed back as any other, as in the
/// C: OB203 of traces llm/bench/cfix-open-bugs.md, its type-object case,
/// open (the ruling R20).
fn getDelegate(tc: Tc, repr_data: *const ReprData, root_arg: Obj, data: [*]u8, delegate_slot: c.MVMint16, value: ?*c.MVMRegister, kind: c.MVMuint16, key: ?*Obj) Obj {
    const slot: usize = @intCast(delegate_slot);
    const delegate_offset = repr_data.attribute_offsets[slot];
    const held_delegate = layout.objectAt(data, delegate_offset);
    if (held_delegate != null) return held_delegate;
    var auto_viv_value: Obj = if (repr_data.auto_viv_values != null) repr_data.auto_viv_values[slot] else null;
    if (auto_viv_value == null) return tc.*.instance.*.VMNull;
    if (!layout.isConcrete(auto_viv_value)) {
        layout.setObjectAt(tc, root_arg, data, delegate_offset, auto_viv_value);
        return auto_viv_value;
    }

    var num_kept_roots: c.MVMuint32 = 0;
    if (value) |held_value| {
        if (kind == c.MVM_reg_obj or kind == c.MVM_reg_str) {
            c.MVM_gc_root_temp_push(tc, @ptrCast(&held_value.o));
            num_kept_roots += 1;
        }
    }
    if (key) |held_key| {
        c.MVM_gc_root_temp_push(tc, @ptrCast(held_key));
        num_kept_roots += 1;
    }
    var root = root_arg;
    var delegate: Obj = undefined;
    {
        const roots = moar.rootN(tc, .{ &auto_viv_value, &root });
        defer roots.pop(tc);
        delegate = auto_viv_value.*.st.*.REPR.*.allocate.?(tc, auto_viv_value.*.st);
        {
            const delegate_root = moar.root(tc, &delegate);
            defer delegate_root.pop(tc);
            const copy_to = auto_viv_value.*.st.*.REPR.*.copy_to orelse moar.nullDeref(0);
            copy_to(tc, auto_viv_value.*.st, layout.bodyOf(auto_viv_value), delegate, layout.bodyOf(delegate));
        }
        layout.setObjectAt(tc, root, layout.realData(layout.bodyOf(root)), delegate_offset, delegate);
    }
    c.MVM_gc_root_temp_pop_n(tc, num_kept_roots);
    return delegate;
}

/// The positional delegate of an object for the C function `function`:
/// the refusal of a type without one, then `getDelegate`. Generates, per
/// site, the unwrap of the REPR data with the function's name in its panic.
inline fn positionalDelegate(tc: Tc, st: St, root: Obj, data: ?*anyopaque, comptime function: []const u8, value: ?*c.MVMRegister, kind: c.MVMuint16, key: ?*Obj) Obj {
    const repr_data = layout.requireReprData(st, function);
    if (repr_data.pos_del_slot == -1) dieNoPosDel(tc, st);
    return getDelegate(tc, repr_data, root, layout.realData(data), repr_data.pos_del_slot, value, kind, key);
}

/// The associative delegate of an object for the C function `function`, as
/// `positionalDelegate`.
inline fn associativeDelegate(tc: Tc, st: St, root: Obj, data: ?*anyopaque, comptime function: []const u8, value: ?*c.MVMRegister, kind: c.MVMuint16, key: ?*Obj) Obj {
    const repr_data = layout.requireReprData(st, function);
    if (repr_data.ass_del_slot == -1) dieNoAssDel(tc, st);
    return getDelegate(tc, repr_data, root, layout.realData(data), repr_data.ass_del_slot, value, kind, key);
}

// ---- positional --------------------------------------------------------------------

/// `at_pos` (P6opaque.c 1908-1916), and `MVM_P6opaque_at_pos` (1917-1919),
/// which is the same function under an exported name.
pub fn atPos(tc: Tc, st: St, root: Obj, data: ?*anyopaque, index: c.MVMint64, value: [*c]c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    const delegate = positionalDelegate(tc, st, root, data, "at_pos", null, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.at_pos.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), index, value, kind);
}

/// `bind_pos` (P6opaque.c 1921-1929).
pub fn bindPos(tc: Tc, st: St, root: Obj, data: ?*anyopaque, index: c.MVMint64, value_arg: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var value = value_arg;
    const delegate = positionalDelegate(tc, st, root, data, "bind_pos", &value, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.bind_pos.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), index, value, kind);
}

/// `set_elems` (P6opaque.c 1931-1939).
pub fn setElems(tc: Tc, st: St, root: Obj, data: ?*anyopaque, count: c.MVMuint64) callconv(.c) void {
    const delegate = positionalDelegate(tc, st, root, data, "set_elems", null, 0, null);
    delegate.*.st.*.REPR.*.pos_funcs.set_elems.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), count);
}

/// `push` (P6opaque.c 1941-1949).
pub fn push(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value_arg: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var value = value_arg;
    const delegate = positionalDelegate(tc, st, root, data, "push", &value, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.push.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), value, kind);
}

/// `pop` (P6opaque.c 1951-1959).
pub fn pop(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: [*c]c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    const delegate = positionalDelegate(tc, st, root, data, "pop", null, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.pop.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), value, kind);
}

/// `unshift` (P6opaque.c 1961-1969).
pub fn unshift(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value_arg: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var value = value_arg;
    const delegate = positionalDelegate(tc, st, root, data, "unshift", &value, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.unshift.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), value, kind);
}

/// `shift` (P6opaque.c 1971-1979).
pub fn shift(tc: Tc, st: St, root: Obj, data: ?*anyopaque, value: [*c]c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    const delegate = positionalDelegate(tc, st, root, data, "shift", null, kind, null);
    delegate.*.st.*.REPR.*.pos_funcs.shift.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), value, kind);
}

/// `oslice` (P6opaque.c 1981-1990). A slice is not delegated. The slice op
/// allocates the result from the type of the source, so `dest` is an
/// object of this P6opaque type, and the delegate's slice would fill it in
/// as an object of its own REPR.
pub fn slice(tc: Tc, st: St, src: Obj, data: ?*anyopaque, dest: Obj, start: c.MVMint64, end: c.MVMint64) callconv(.c) void {
    _ = .{ src, data, dest, start, end };
    const repr_data = layout.requireReprData(st, "oslice");
    if (repr_data.pos_del_slot == -1) dieNoPosDel(tc, st);
    c.MVM_exception_throw_adhoc(tc, "This type (%s) does not support slice: its positional operations are delegated", c.MVM_6model_get_stable_debug_name(tc, st));
}

/// `osplice` (P6opaque.c 1992-2000).
pub fn splice(tc: Tc, st: St, root: Obj, data: ?*anyopaque, target_array_arg: Obj, offset: c.MVMint64, elem_count: c.MVMuint64) callconv(.c) void {
    var target_array = target_array_arg;
    const delegate = positionalDelegate(tc, st, root, data, "osplice", null, 0, &target_array);
    delegate.*.st.*.REPR.*.pos_funcs.splice.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), target_array, offset, elem_count);
}

// ---- associative -------------------------------------------------------------------

/// `at_key` (P6opaque.c 2006-2014).
pub fn atKey(tc: Tc, st: St, root: Obj, data: ?*anyopaque, key_arg: Obj, result: [*c]c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var key = key_arg;
    const delegate = associativeDelegate(tc, st, root, data, "at_key", null, kind, &key);
    delegate.*.st.*.REPR.*.ass_funcs.at_key.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), key, result, kind);
}

/// `bind_key` (P6opaque.c 2016-2024).
pub fn bindKey(tc: Tc, st: St, root: Obj, data: ?*anyopaque, key_arg: Obj, value_arg: c.MVMRegister, kind: c.MVMuint16) callconv(.c) void {
    var key = key_arg;
    var value = value_arg;
    const delegate = associativeDelegate(tc, st, root, data, "bind_key", &value, kind, &key);
    delegate.*.st.*.REPR.*.ass_funcs.bind_key.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), key, value, kind);
}

/// `exists_key` (P6opaque.c 2026-2034).
pub fn existsKey(tc: Tc, st: St, root: Obj, data: ?*anyopaque, key_arg: Obj) callconv(.c) c.MVMint64 {
    var key = key_arg;
    const delegate = associativeDelegate(tc, st, root, data, "exists_key", null, 0, &key);
    return delegate.*.st.*.REPR.*.ass_funcs.exists_key.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), key);
}

/// `delete_key` (P6opaque.c 2036-2044).
pub fn deleteKey(tc: Tc, st: St, root: Obj, data: ?*anyopaque, key_arg: Obj) callconv(.c) void {
    var key = key_arg;
    const delegate = associativeDelegate(tc, st, root, data, "delete_key", null, 0, &key);
    delegate.*.st.*.REPR.*.ass_funcs.delete_key.?(tc, delegate.*.st, delegate, layout.bodyOf(delegate), key);
}

// ---- elems -------------------------------------------------------------------------

/// `elems` (P6opaque.c 2046-2060): the elements of the positional
/// delegate, else of the associative one. A delegate whose REPR has no
/// elems function faults here as the C's call through NULL does; no core
/// REPR is without one (layout.zig's file comment).
pub fn elems(tc: Tc, st: St, root: Obj, data_arg: ?*anyopaque) callconv(.c) c.MVMuint64 {
    const repr_data = layout.requireReprData(st, "elems");
    const data = layout.realData(data_arg);
    const delegate_slot = if (repr_data.pos_del_slot >= 0) repr_data.pos_del_slot else repr_data.ass_del_slot;
    if (delegate_slot < 0)
        c.MVM_exception_throw_adhoc(tc, "This type (%s) does not support elems", c.MVM_6model_get_stable_debug_name(tc, st));
    const delegate = getDelegate(tc, repr_data, root, data, delegate_slot, null, 0, null);
    const elems_of_delegate = delegate.*.st.*.REPR.*.elems orelse moar.nullDeref(0);
    return elems_of_delegate(tc, delegate.*.st, delegate, layout.bodyOf(delegate));
}
