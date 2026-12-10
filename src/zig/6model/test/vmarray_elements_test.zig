//! Tests of the array's element operations (`reprs/vmarray/elements.zig`)
//! and its collector hooks (`reprs/vmarray/mark.zig`) on a booted VM. The
//! arrays are allocated by the linked library (`MVM_repr_alloc_init`), whose
//! VMArray is the Zig one where `-Dzig-reprs` selects VMArray (the default
//! does) and the C one otherwise (`-Dzig-reprs=false`, or a list of names
//! without it);
//! the Zig functions are called directly on them, with the storage over
//! `moar.mvm_allocator`, so the library frees what the Zig code allocated.
//! `Vm`, `A`, `E`, `sample` and `filled` are public for
//! vmarray_serial_test.zig. In-process only paths that do not throw are
//! tested (spec 7.1): a throw longjmps out of the test. A throwing path is
//! run in a forked child (`childThrow`), which reports the message and the
//! state the throw left; the differential programs cover the rest.
const std = @import("std");
const builtin = @import("builtin");
const moar = @import("moar");
const c = moar.c;
const kinds = @import("../reprs/vmarray/kinds.zig");
const storage = @import("../reprs/vmarray/storage.zig");
const elements = @import("../reprs/vmarray/elements.zig");
const mark = @import("../reprs/vmarray/mark.zig");
const serialization_support = @import("serialization_support.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Kind = kinds.Kind;
const Reg = c.MVMRegister;
const Object = c.MVMObject;

/// The element operations over the production allocator.
pub const E = elements.Elements(storage.Storage(struct {
    pub fn get() std.mem.Allocator {
        return moar.mvm_allocator;
    }
}));

const n_samples = 32;

/// A booted VM with an array type per kind and gen2 sample values. The
/// types and samples are permanent roots, so the struct must stay where
/// `boot` was called on it until `deinit`.
pub const Vm = struct {
    instance: *c.MVMInstance,
    tc: *c.MVMThreadContext,
    types: [kinds.kinds.len]?*Object,
    objs: [n_samples]?*Object,
    strs: [n_samples]?*c.MVMString,

    pub fn boot(vm: *Vm) void {
        vm.instance = c.MVM_vm_create_instance();
        vm.tc = vm.instance.main_thread;
        const tc = vm.tc;
        const boot_types = &vm.instance.boot_types;
        // Everything made here is in gen2, so no nursery collection moves it.
        c.MVM_gc_allocate_gen2_default_set(tc);
        defer c.MVM_gc_allocate_gen2_default_clear(tc);
        inline for (kinds.kinds) |ki| {
            const slot = &vm.types[@backingInt(ki.kind)];
            slot.* = switch (ki.kind) {
                // The boot types for the four kinds the VM has them for.
                .obj => boot_types.BOOTArray,
                .str => boot_types.BOOTStrArray,
                .i64 => boot_types.BOOTIntArray,
                .n64 => boot_types.BOOTNumArray,
                else => composedArray(tc, elemType(tc, ki.kind)),
            };
            c.MVM_gc_root_add_permanent_desc(tc, @ptrCast(slot), "vmarray test type");
        }
        for (&vm.objs, &vm.strs, 0..) |*o, *s, i| {
            o.* = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1000 + @as(i64, @intCast(i)));
            s.* = c.MVM_coerce_i_s(tc, 2000 + @as(i64, @intCast(i)));
            c.MVM_gc_root_add_permanent_desc(tc, @ptrCast(o), "vmarray test object");
            c.MVM_gc_root_add_permanent_desc(tc, @ptrCast(s), "vmarray test string");
        }
        for (vm.types, 0..) |t, i| std.debug.assert(reprData(t.?).slot_type == i);
    }

    pub fn deinit(vm: *Vm) void {
        c.MVM_vm_destroy_instance(vm.instance);
    }

    /// A fresh, empty nursery array of kind `k`.
    pub fn new(vm: *Vm, k: Kind) A {
        return .{ .o = c.MVM_repr_alloc_init(vm.tc, vm.types[@backingInt(k)]) };
    }

    /// A fresh, empty gen2 array of kind `k`.
    pub fn newGen2(vm: *Vm, k: Kind) A {
        c.MVM_gc_allocate_gen2_default_set(vm.tc);
        defer c.MVM_gc_allocate_gen2_default_clear(vm.tc);
        return vm.new(k);
    }
};

fn reprData(type_obj: *Object) *c.MVMArrayREPRData {
    return @ptrCast(@alignCast(type_obj.st.*.REPR_data));
}

/// A VMArray type composed as `boot_typed_array` (bootstrap.c) does, with
/// `{ array => { type => elem_type } }`; no element type gives an OBJ array.
fn composedArray(tc: *c.MVMThreadContext, elem_type: ?*Object) *Object {
    const repr = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray);
    const array = repr.*.type_object_for.?(tc, null);
    if (elem_type) |t| {
        const consts = tc.instance.*.str_consts;
        const info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
        const arr_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, arr_info, consts.type, t);
        c.MVM_repr_bind_key_o(tc, info, consts.array, arr_info);
        c.MVM_repr_compose(tc, array, info);
    }
    return array;
}

/// A native element type for kind `k`: `BOOTStr`, or a P6int / P6num type
/// composed with the kind's width and signedness. `bits` overrides the
/// width (4, 2 or 1 give the widths an array compose refuses).
fn nativeType(tc: *c.MVMThreadContext, repr_id: c_int, key: [*c]c.MVMString, bits: i64, unsigned: bool) *Object {
    const consts = tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const t = c.MVM_repr_get_by_id(tc, @intCast(repr_id)).*.type_object_for.?(tc, null);
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    const sub = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, sub, consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits));
    if (unsigned) c.MVM_repr_bind_key_o(tc, sub, consts.unsigned_str, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1));
    c.MVM_repr_bind_key_o(tc, info, key, sub);
    c.MVM_repr_compose(tc, t, info);
    return t;
}

fn elemType(tc: *c.MVMThreadContext, comptime k: Kind) ?*Object {
    const T = kinds.Elem(k);
    return switch (@typeInfo(T)) {
        .pointer => if (k == .obj) null else tc.instance.*.boot_types.BOOTStr,
        .int => |i| nativeType(tc, c.MVM_REPR_ID_P6int, tc.instance.*.str_consts.integer, i.bits, i.signedness == .unsigned),
        .float => |f| nativeType(tc, c.MVM_REPR_ID_P6num, tc.instance.*.str_consts.float_str, f.bits, false),
        else => comptime unreachable,
    };
}

/// An array object and the calls the tests make on it. Each operation
/// passes the kind's own register kind (`reg_kind`, or the one
/// `stack_reg_kinds` accepts for push, pop, shift and unshift).
pub const A = struct {
    o: ?*Object,

    pub fn st(a: A) [*c]c.MVMSTable {
        return a.o.?.st;
    }
    pub fn body(a: A) *c.MVMArrayBody {
        return &@as(*c.MVMArray, @ptrCast(@alignCast(a.o.?))).body;
    }
    pub fn elems(a: A) u64 {
        return a.body().elems;
    }
    pub fn push(a: A, tc: *c.MVMThreadContext, comptime k: Kind, v: Reg) void {
        E.push(tc, a.st(), a.o, a.body(), v, kinds.info(k).stack_reg_kinds[0]);
    }
    pub fn unshift(a: A, tc: *c.MVMThreadContext, comptime k: Kind, v: Reg) void {
        E.unshift(tc, a.st(), a.o, a.body(), v, kinds.info(k).stack_reg_kinds[0]);
    }
    pub fn pop(a: A, tc: *c.MVMThreadContext, comptime k: Kind) Reg {
        var r: Reg = undefined;
        E.pop(tc, a.st(), a.o, a.body(), &r, kinds.info(k).stack_reg_kinds[0]);
        return r;
    }
    pub fn shift(a: A, tc: *c.MVMThreadContext, comptime k: Kind) Reg {
        var r: Reg = undefined;
        E.shift(tc, a.st(), a.o, a.body(), &r, kinds.info(k).stack_reg_kinds[0]);
        return r;
    }
    pub fn at(a: A, tc: *c.MVMThreadContext, comptime k: Kind, i: i64) Reg {
        var r: Reg = undefined;
        E.atPos(tc, a.st(), a.o, a.body(), i, &r, kinds.info(k).reg_kind);
        return r;
    }
    pub fn bind(a: A, tc: *c.MVMThreadContext, comptime k: Kind, i: i64, v: Reg) void {
        E.bindPos(tc, a.st(), a.o, a.body(), i, v, kinds.info(k).reg_kind);
    }
    /// The raw slot `i` (start not added) as bytes.
    pub fn slotBytes(a: A, comptime k: Kind, i: u64) []const u8 {
        return std.mem.asBytes(&kinds.slots(k, a.body())[i]);
    }
};

/// Sample value `i` of kind `k` in its register member: a gen2 object or
/// string of the VM, `3i + 1` for the integers (exact in every width) and
/// `i + 0.5` for the nums (exact in f32).
pub fn sample(vm: *const Vm, comptime k: Kind, i: usize) Reg {
    var r = std.mem.zeroes(Reg);
    switch (@typeInfo(kinds.Elem(k))) {
        .pointer => if (k == .obj) {
            r.o = vm.objs[i];
        } else {
            r.s = vm.strs[i];
        },
        .int => @field(r, kinds.info(k).reg) = @intCast(i * 3 + 1),
        .float => r.n64 = @as(f64, @floatFromInt(i)) + 0.5,
        else => comptime unreachable,
    }
    return r;
}

/// What `at_pos` gives for a hole or past `elems`: VMNull for OBJ, NULL
/// for STR, zero otherwise (va-kind-differences.md row 12c).
fn hole(vm: *const Vm, comptime k: Kind) Reg {
    var r = std.mem.zeroes(Reg);
    if (k == .obj) r.o = vm.instance.VMNull;
    return r;
}

fn expectReg(comptime k: Kind, want: Reg, got: Reg) !void {
    const m = kinds.info(k).reg;
    try expectEqual(@field(want, m), @field(got, m));
}

fn expectZeroBytes(bytes: []const u8) !void {
    for (bytes) |b| try expectEqual(@as(u8, 0), b);
}

/// Expects the array to hold the samples `want` (indices into `sample`).
fn expectSamples(vm: *Vm, a: A, comptime k: Kind, want: []const usize) !void {
    try expectEqual(@as(u64, want.len), a.elems());
    for (want, 0..) |w, i| try expectReg(k, sample(vm, k, w), a.at(vm.tc, k, @intCast(i)));
}

/// An array of kind `k` holding the samples `which`.
pub fn filled(vm: *Vm, comptime k: Kind, which: []const usize) A {
    const a = vm.new(k);
    for (which) |w| a.push(vm.tc, k, sample(vm, k, w));
    return a;
}

test "push then pop returns the value, and pop clears the slot" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = vm.new(k);
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        for (0..3) |i| a.push(tc, k, sample(&vm, k, i));
        try expectEqual(@as(u64, 3), a.elems());
        try expectEqual(@as(u64, 8), a.body().ssize);
        var i: usize = 3;
        while (i > 0) {
            i -= 1;
            try expectReg(k, sample(&vm, k, i), a.pop(tc, k));
            try expectZeroBytes(a.slotBytes(k, i));
        }
        try expectEqual(@as(u64, 0), a.elems());
    }
}

test "unshift then shift returns the values, making front room as the C" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        // On an empty array: 8 slots of front room, start 8 - 1.
        var a = vm.new(k);
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        a.unshift(tc, k, sample(&vm, k, 0));
        try expectEqual(@as(u64, 7), a.body().start);
        try expectEqual(@as(u64, 8), a.body().ssize);
        a.unshift(tc, k, sample(&vm, k, 1));
        a.unshift(tc, k, sample(&vm, k, 2));
        try expectSamples(&vm, a, k, &.{ 2, 1, 0 });
        try expectReg(k, sample(&vm, k, 2), a.shift(tc, k));
        try expectReg(k, sample(&vm, k, 1), a.shift(tc, k));
        try expectReg(k, sample(&vm, k, 0), a.shift(tc, k));
        try expectEqual(@as(u64, 0), a.elems());
        try expectEqual(@as(u64, 8), a.body().start);

        // On an array with elements and start 0: min(max(elems, 8), 8192)
        // slots of room, the elements moved behind it.
        var b = filled(&vm, k, &.{ 3, 4 });
        const rb = moar.root(tc, &b.o);
        defer rb.pop(tc);
        b.unshift(tc, k, sample(&vm, k, 5));
        try expectEqual(@as(u64, 7), b.body().start);
        try expectEqual(@as(u64, 16), b.body().ssize);
        try expectSamples(&vm, b, k, &.{ 5, 3, 4 });
        try expectZeroBytes(std.mem.sliceAsBytes(kinds.slots(k, b.body())[0..7]));
    }
}

test "bindPos beyond elems grows and zero-fills the gap" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = vm.new(k);
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        a.bind(tc, k, 5, sample(&vm, k, 7));
        try expectEqual(@as(u64, 6), a.elems());
        try expectEqual(@as(u64, 8), a.body().ssize);
        for (0..5) |i| try expectZeroBytes(a.slotBytes(k, i));
        try expectReg(k, sample(&vm, k, 7), a.at(tc, k, 5));
        // A hole reads as the kind's null (OBJ: VMNull, row 12c).
        try expectReg(k, hole(&vm, k), a.at(tc, k, 2));
        // Within elems: no growth.
        a.bind(tc, k, 1, sample(&vm, k, 8));
        try expectEqual(@as(u64, 6), a.elems());
        try expectReg(k, sample(&vm, k, 8), a.at(tc, k, 1));
    }
}

test "atPos past elems gives the kind's null or zero, for every accepted register kind" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = filled(&vm, k, &.{ 0, 1 });
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        inline for (ki.reg_kinds) |rk| {
            for ([_]i64{ 2, 7, 100, std.math.maxInt(i64) }) |i| {
                var got: Reg = undefined;
                E.atPos(tc, a.st(), a.o, a.body(), i, &got, rk);
                try expectReg(k, hole(&vm, k), got);
            }
            var got: Reg = undefined;
            E.atPos(tc, a.st(), a.o, a.body(), 1, &got, rk);
            try expectReg(k, sample(&vm, k, 1), got);
        }
    }
}

test "a negative index within range resolves from the end" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = filled(&vm, k, &.{ 0, 1, 2 });
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        try expectReg(k, sample(&vm, k, 2), a.at(tc, k, -1));
        try expectReg(k, sample(&vm, k, 0), a.at(tc, k, -3));
        a.bind(tc, k, -3, sample(&vm, k, 9));
        a.bind(tc, k, -1, sample(&vm, k, 10));
        try expectSamples(&vm, a, k, &.{ 9, 1, 10 });
    }
}

test "setElems grows with zeroed slots and shrinks clearing the dropped ones" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = filled(&vm, k, &.{ 0, 1, 2 });
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        E.setElems(tc, a.st(), a.o, a.body(), 10);
        try expectEqual(@as(u64, 10), a.elems());
        try expectEqual(@as(u64, 16), a.body().ssize);
        for (3..16) |i| try expectZeroBytes(a.slotBytes(k, i));
        try expectReg(k, sample(&vm, k, 2), a.at(tc, k, 2));
        E.setElems(tc, a.st(), a.o, a.body(), 2);
        try expectEqual(@as(u64, 2), a.elems());
        try expectEqual(@as(u64, 16), a.body().ssize);
        try expectZeroBytes(a.slotBytes(k, 2));
        try expectSamples(&vm, a, k, &.{ 0, 1 });
        // setDimensions with one dimension is setElems.
        var dims = [_]i64{4};
        E.setDimensions(tc, a.st(), a.o, a.body(), 1, &dims);
        try expectEqual(@as(u64, 4), a.elems());
    }
}

test "aslice copies the inclusive range, negative ends from the end" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var src = filled(&vm, k, &.{ 0, 1, 2, 3, 4, 5 });
        var d1 = vm.new(k);
        var d2 = vm.new(k);
        const r = moar.rootN(tc, .{ &src.o, &d1.o, &d2.o });
        defer r.pop(tc);
        E.aslice(tc, src.st(), src.o, src.body(), d1.o, 1, 3);
        try expectSamples(&vm, d1, k, &.{ 1, 2, 3 });
        E.aslice(tc, src.st(), src.o, src.body(), d2.o, -2, -1);
        try expectSamples(&vm, d2, k, &.{ 4, 5 });
        // The source is unchanged.
        try expectSamples(&vm, src, k, &.{ 0, 1, 2, 3, 4, 5 });
    }
}

test "asplice inserts, deletes and replaces, also at offset 0 with start > 0" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        const Case = struct { offset: i64, count: u64, from: []const usize, want: []const usize, shifts: usize = 0 };
        const cases = [_]Case{
            .{ .offset = 2, .count = 0, .from = &.{ 10, 11 }, .want = &.{ 0, 1, 10, 11, 2, 3, 4, 5 } },
            .{ .offset = 1, .count = 2, .from = &.{}, .want = &.{ 0, 3, 4, 5 } },
            .{ .offset = 1, .count = 2, .from = &.{ 10, 11, 12 }, .want = &.{ 0, 10, 11, 12, 3, 4, 5 } },
            .{ .offset = -2, .count = 1, .from = &.{10}, .want = &.{ 0, 1, 2, 3, 10, 5 } },
            .{ .offset = 6, .count = 0, .from = &.{ 10, 11 }, .want = &.{ 0, 1, 2, 3, 4, 5, 10, 11 } },
            .{ .offset = 0, .count = 6, .from = &.{}, .want = &.{} },
            // start = 2 after two shifts; the offset-0 adjustment moves the
            // window back over the shifted-off slots (row 26).
            .{ .offset = 0, .count = 1, .from = &.{ 10, 11, 12 }, .want = &.{ 10, 11, 12, 3, 4, 5 }, .shifts = 2 },
            .{ .offset = 0, .count = 0, .from = &.{10}, .want = &.{ 10, 2, 3, 4, 5 }, .shifts = 2 },
        };
        for (cases) |case| {
            var a = filled(&vm, k, &.{ 0, 1, 2, 3, 4, 5 });
            var from = filled(&vm, k, case.from);
            const r = moar.rootN(tc, .{ &a.o, &from.o });
            defer r.pop(tc);
            for (0..case.shifts) |_| _ = a.shift(tc, k);
            E.asplice(tc, a.st(), a.o, a.body(), from.o, case.offset, case.count);
            try expectSamples(&vm, a, k, case.want);
        }
    }
}

/// The value an element of `To` holds after a cross-kind copy of `v` from
/// an element of `From`, by the C's rule: `at_pos` widens into the source
/// kind's register (sign- or zero-extended), `bind_pos` keeps the low bits
/// of `.i64` (row 15d).
fn crossInt(comptime From: type, comptime To: type, v: From) To {
    const wide: u64 = if (@typeInfo(From).int.signedness == .signed)
        @bitCast(@as(i64, v))
    else
        @as(u64, v);
    return @bitCast(@as(@Int(.unsigned, @bitSizeOf(To)), @truncate(wide)));
}

test "asplice and aslice copy from another kind as the C's at_pos and bind_pos convert" {
    // 144 kind pairs unrolled, each comparing type names at compile time
    // in the rooting helpers.
    @setEvalBranchQuota(100_000);
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |from_ki| {
        inline for (kinds.kinds) |to_ki| {
            const F = from_ki.Elem;
            const T = to_ki.Elem;
            const fi = @typeInfo(F);
            const same_class = (fi == .int and @typeInfo(T) == .int) or (fi == .float and @typeInfo(T) == .float);
            if (comptime same_class and from_ki.kind != to_ki.kind) {
                var src = vm.new(from_ki.kind);
                var dst = filled(&vm, to_ki.kind, &.{ 0, 1 });
                var sliced = vm.new(to_ki.kind);
                const r = moar.rootN(tc, .{ &src.o, &dst.o, &sliced.o });
                defer r.pop(tc);
                const values: [4]F = if (fi == .int)
                    .{ std.math.minInt(F), std.math.maxInt(F), 0, ~@as(F, 1) }
                else
                    .{ 0.1, -1.5e38, 3.0e38, std.math.inf(F) };
                E.setElems(tc, src.st(), src.o, src.body(), 4);
                for (values, 0..) |v, i| kinds.slots(from_ki.kind, src.body())[i] = v;
                E.asplice(tc, dst.st(), dst.o, dst.body(), src.o, 1, 0);
                E.aslice(tc, src.st(), src.o, src.body(), sliced.o, 0, 3);
                try expectEqual(@as(u64, 6), dst.elems());
                const got = kinds.slots(to_ki.kind, dst.body());
                const got_sliced = kinds.slots(to_ki.kind, sliced.body());
                for (values, 0..) |v, i| {
                    const want: T = if (fi == .int) crossInt(F, T, v) else @floatCast(@as(f64, v));
                    try expectEqual(want, got[1 + i]);
                    try expectEqual(want, got_sliced[i]);
                }
                try expectReg(to_ki.kind, sample(&vm, to_ki.kind, 0), dst.at(tc, to_ki.kind, 0));
                try expectReg(to_ki.kind, sample(&vm, to_ki.kind, 1), dst.at(tc, to_ki.kind, 5));
            }
        }
    }
}

test "a splice from the array itself gives the splice from its clone, on the block and the element path" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const ten = [_]usize{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    // Splicing [0..9] into itself at 2: the array inserted into itself, as
    // from a clone (VMArray.c copy_elements: memmove on the block path, the
    // element loop backwards when the target lies above the source).
    const moved = [_]usize{ 0, 1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 2, 3, 4, 5, 6, 7, 8, 9 };
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        var array = filled(&vm, kind, &ten);
        const array_root = moar.root(tc, &array.o);
        defer array_root.pop(tc);
        E.asplice(tc, array.st(), array.o, array.body(), array.o, 2, 0);
        try expectSamples(&vm, array, kind, &moved);
    }
    // An OBJ array in gen2 takes the element path (row 22a), through the
    // write barrier: the same result.
    var promoted = vm.newGen2(.obj);
    const promoted_root = moar.root(tc, &promoted.o);
    defer promoted_root.pop(tc);
    for (ten) |sample_index| promoted.push(tc, .obj, sample(&vm, .obj, sample_index));
    E.asplice(tc, promoted.st(), promoted.o, promoted.body(), promoted.o, 2, 0);
    try expectSamples(&vm, promoted, .obj, &moved);
}

test "a splice from the array itself at offset 0 leaves start alone: no shifted-off slot comes back, none is dropped" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        // T3 (cfix-repro/T3-self-splice-shifted.nqp): 0 1 2 3 with two
        // shifted off, spliced into itself at 0 replacing nothing: the
        // clone result 2 3 2 3, not the shifted-off 0 1 back in front.
        var array = filled(&vm, kind, &.{ 0, 1, 2, 3 });
        const array_root = moar.root(tc, &array.o);
        defer array_root.pop(tc);
        _ = array.shift(tc, kind);
        _ = array.shift(tc, kind);
        E.asplice(tc, array.st(), array.o, array.body(), array.o, 0, 0);
        try expectSamples(&vm, array, kind, &.{ 2, 3, 2, 3 });
        // The other direction (cfix-repro/T3-self-splice-overcount.nqp): a
        // count above elems replaces the whole array with itself.
        var overcounted = filled(&vm, kind, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
        const overcounted_root = moar.root(tc, &overcounted.o);
        defer overcounted_root.pop(tc);
        E.asplice(tc, overcounted.st(), overcounted.o, overcounted.body(), overcounted.o, 0, 9);
        try expectSamples(&vm, overcounted, kind, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
        // Shifted and replacing two at 0: the clone result.
        var shifted = filled(&vm, kind, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 });
        const shifted_root = moar.root(tc, &shifted.o);
        defer shifted_root.pop(tc);
        for (0..3) |_| _ = shifted.shift(tc, kind);
        E.asplice(tc, shifted.st(), shifted.o, shifted.body(), shifted.o, 0, 2);
        try expectSamples(&vm, shifted, kind, &.{ 3, 4, 5, 6, 7, 8, 5, 6, 7, 8 });
    }
}

test "writeBuf and readBuf copy bytes for the integer kinds" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        if (@typeInfo(ki.Elem) == .int) {
            const k = ki.kind;
            const es = ki.elem_size;
            var a = vm.new(k);
            const r = moar.root(tc, &a.o);
            defer r.pop(tc);
            var bytes = [_]u8{ 0x11, 0x22, 0x33, 0x44 };
            E.writeBuf(tc, a.st(), a.o, a.body(), &bytes, 1, 4);
            // The array grows to offset + ceil(count / elem_size) elements,
            // count being bytes (OB8; it grew to offset + count before).
            const grown_elems: u64 = 1 + (4 + es - 1) / es;
            try expectEqual(grown_elems, a.elems());
            const raw = std.mem.sliceAsBytes(kinds.slots(k, a.body())[0..grown_elems]);
            try expectEqual(bytes, raw[es..][0..4].*);
            try expectZeroBytes(raw[0..es]);
            try expectEqual(@as(i64, 0x44332211), E.readBuf(tc, a.st(), a.o, a.body(), 1, 4));
            try expectEqual(@as(i64, 0x2211), E.readBuf(tc, a.st(), a.o, a.body(), 1, 2));
            try expectEqual(@as(i64, 0), E.readBuf(tc, a.st(), a.o, a.body(), 0, 1));
            try expectEqual(@as(i64, 0), E.readBuf(tc, a.st(), a.o, a.body(), @intCast(grown_elems), 0));
            // Within the elements: no growth.
            var two = [_]u8{ 0xfe, 0xff };
            E.writeBuf(tc, a.st(), a.o, a.body(), &two, 0, 2);
            try expectEqual(grown_elems, a.elems());
            try expectEqual(@as(i64, 0xfffe), E.readBuf(tc, a.st(), a.o, a.body(), 0, 2));
        }
    }
}

/// The C's rule for an integer element, written out: a
/// bind keeps the low bits of the 64-bit register (`(MVMint8)value.i64`),
/// a read sign-extends a signed element and zero-extends an unsigned one.
fn cStoreRead(comptime T: type, v: i64) u64 {
    const low: @Int(.unsigned, @bitSizeOf(T)) = @truncate(@as(u64, @bitCast(v)));
    const elem: T = @bitCast(low);
    return if (@typeInfo(T).int.signedness == .signed) @bitCast(@as(i64, elem)) else @as(u64, elem);
}

test "integer binds truncate to the element and reads extend by signedness" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        if (@typeInfo(ki.Elem) == .int) {
            const k = ki.kind;
            const T = ki.Elem;
            var a = vm.new(k);
            const r = moar.root(tc, &a.o);
            defer r.pop(tc);
            const min: i128 = std.math.minInt(T);
            const max: i128 = std.math.maxInt(T);
            const inputs = [_]i64{
                @truncate(min),        @truncate(max),       @truncate(max + 1),
                @truncate(min - 1),    -1,                   0,
                1,                     std.math.maxInt(i64), std.math.minInt(i64),
                0x0123_4567_89ab_cdef,
            };
            for (inputs) |v| {
                const want = cStoreRead(T, v);
                // bind_pos/at_pos with every register kind they accept.
                inline for (ki.reg_kinds) |rk| {
                    var in = std.mem.zeroes(Reg);
                    in.i64 = v;
                    E.bindPos(tc, a.st(), a.o, a.body(), 0, in, rk);
                    var out: Reg = undefined;
                    E.atPos(tc, a.st(), a.o, a.body(), 0, &out, rk);
                    try expectEqual(want, out.u64);
                }
                // push/pop with int64.
                var in = std.mem.zeroes(Reg);
                in.i64 = v;
                E.push(tc, a.st(), a.o, a.body(), in, c.MVM_reg_int64);
                var out: Reg = undefined;
                E.pop(tc, a.st(), a.o, a.body(), &out, c.MVM_reg_int64);
                try expectEqual(want, out.u64);
            }
        }
    }
    // The same rule at a few points, as literals.
    const Lit = struct { k: Kind, in: i64, out: u64 };
    const lits = [_]Lit{
        .{ .k = .i8, .in = 128, .out = @bitCast(@as(i64, -128)) },
        .{ .k = .i8, .in = 0x1ff, .out = @bitCast(@as(i64, -1)) },
        .{ .k = .u8, .in = -1, .out = 255 },
        .{ .k = .u8, .in = 256, .out = 0 },
        .{ .k = .i16, .in = 0x18000, .out = @bitCast(@as(i64, -32768)) },
        .{ .k = .u16, .in = -2, .out = 65534 },
        .{ .k = .i32, .in = 0x1_0000_0001, .out = 1 },
        .{ .k = .i32, .in = 0x8000_0000, .out = @bitCast(@as(i64, -2147483648)) },
        .{ .k = .u32, .in = -1, .out = 4294967295 },
        .{ .k = .u64, .in = -1, .out = std.math.maxInt(u64) },
        .{ .k = .i64, .in = std.math.minInt(i64), .out = 1 << 63 },
    };
    inline for (kinds.kinds) |ki| {
        if (@typeInfo(ki.Elem) == .int) {
            var a = vm.new(ki.kind);
            const r = moar.root(tc, &a.o);
            defer r.pop(tc);
            for (lits) |l| {
                if (l.k != ki.kind) continue;
                var in = std.mem.zeroes(Reg);
                in.i64 = l.in;
                a.bind(tc, ki.kind, 0, in);
                try expectEqual(l.out, a.at(tc, ki.kind, 0).u64);
            }
        }
    }
}

test "an N32 bind rounds to float and a read widens to double" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var a = vm.new(.n32);
    const r = moar.root(tc, &a.o);
    defer r.pop(tc);
    const Lit = struct { in: f64, out: f64 };
    const lits = [_]Lit{
        .{ .in = 0.1, .out = 0.100000001490116119384765625 },
        .{ .in = 1.0e39, .out = std.math.inf(f64) },
        .{ .in = -1.0e39, .out = -std.math.inf(f64) },
        .{ .in = 3.4028234663852886e38, .out = 3.4028234663852886e38 },
        .{ .in = 1.0e-50, .out = 0.0 },
    };
    for (lits) |l| {
        var in = std.mem.zeroes(Reg);
        in.n64 = l.in;
        a.bind(tc, .n32, 0, in);
        try expectEqual(l.out, a.at(tc, .n32, 0).n64);
        a.push(tc, .n32, in);
        try expectEqual(l.out, a.pop(tc, .n32).n64);
    }
}

test "an object bind into a gen2 array triggers the write barrier" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (.{ Kind.obj, Kind.str }) |k| {
        // bind_pos, push and unshift each store through MVM_ASSIGN_REF.
        inline for (0..3) |op| {
            var a = vm.newGen2(k);
            var v = std.mem.zeroes(Reg);
            if (k == .obj) {
                v.o = c.MVM_repr_box_int(tc, vm.instance.boot_types.BOOTInt, 5000);
            } else {
                v.s = c.MVM_coerce_i_s(tc, 5000);
            }
            const header: *c.MVMCollectable = &a.o.?.header;
            try expect(header.flags2 & c.MVM_CF_SECOND_GEN != 0);
            try expect(header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST == 0);
            const before = tc.num_gen2roots;
            switch (op) {
                0 => a.bind(tc, k, 0, v),
                1 => a.push(tc, k, v),
                else => a.unshift(tc, k, v),
            }
            try expect(header.flags2 & c.MVM_CF_IN_GEN2_ROOT_LIST != 0);
            try expectEqual(before + 1, tc.num_gen2roots);
            try expectReg(k, v, a.at(tc, k, 0));
        }
    }
}

test "a collection marks exactly the live range" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    // Fresh array types whose STables use the Zig gc_mark (a copy of the
    // linked table with that one slot replaced), so the collection runs it.
    c.MVM_gc_allocate_gen2_default_set(tc);
    var obj_type: ?*Object = composedArray(tc, null);
    var str_type: ?*Object = composedArray(tc, vm.instance.boot_types.BOOTStr);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    const rt = moar.rootN(tc, .{ &obj_type, &str_type });
    defer rt.pop(tc);
    var ops: c.MVMREPROps = obj_type.?.st.*.REPR.*;
    ops.gc_mark = &mark.gcMark;
    obj_type.?.st.*.REPR = &ops;
    str_type.?.st.*.REPR = &ops;

    var objs: A = .{ .o = c.MVM_repr_alloc_init(tc, obj_type) };
    var strs: A = .{ .o = c.MVM_repr_alloc_init(tc, str_type) };
    var empty: A = .{ .o = c.MVM_repr_alloc_init(tc, obj_type) };
    const ra = moar.rootN(tc, .{ &objs.o, &strs.o, &empty.o });
    defer ra.pop(tc);
    const BOOTInt = vm.instance.boot_types.BOOTInt;
    var v = std.mem.zeroes(Reg);
    // 10 pushes, 3 shifts, 2 unshifts: slots 1..9 live (start 1), slot 0
    // holds the first shifted-off element, not cleared by shift.
    for (0..10) |i| {
        v.o = c.MVM_repr_box_int(tc, BOOTInt, 3000 + @as(i64, @intCast(i)));
        objs.push(tc, .obj, v);
        v.s = c.MVM_coerce_i_s(tc, 3000 + @as(i64, @intCast(i)));
        strs.push(tc, .str, v);
    }
    for (0..3) |_| {
        _ = objs.shift(tc, .obj);
        _ = strs.shift(tc, .str);
    }
    for (0..2) |i| {
        v.o = c.MVM_repr_box_int(tc, BOOTInt, 4000 + @as(i64, @intCast(i)));
        objs.unshift(tc, .obj, v);
        v.s = c.MVM_coerce_i_s(tc, 4000 + @as(i64, @intCast(i)));
        strs.unshift(tc, .str, v);
    }
    try expectEqual(@as(u64, 1), objs.body().start);
    try expectEqual(@as(u64, 9), objs.elems());
    // Live values in index order: the unshifted 4001, 4000, then 3003..3009.
    var want: [9]i64 = undefined;
    want[0] = 4001;
    want[1] = 4000;
    for (2..9) |i| want[i] = 3001 + @as(i64, @intCast(i));
    var old_objs: [10]usize = undefined;
    var old_strs: [10]usize = undefined;
    for (0..10) |i| {
        old_objs[i] = @intFromPtr(kinds.slots(.obj, objs.body())[i]);
        old_strs[i] = @intFromPtr(kinds.slots(.str, strs.body())[i]);
    }
    // An array with elems == 0 and storage.
    v.o = c.MVM_repr_box_int(tc, BOOTInt, 1);
    empty.push(tc, .obj, v);
    _ = empty.pop(tc, .obj);
    const empty_slots = empty.body().slots.any;
    try expect(empty_slots != null);

    c.MVM_gc_enter_from_allocator(tc);

    for (0..9) |i| {
        const o = kinds.slots(.obj, objs.body())[1 + i];
        const s = kinds.slots(.str, strs.body())[1 + i];
        try expect(@intFromPtr(o) != old_objs[1 + i]);
        try expect(@intFromPtr(s) != old_strs[1 + i]);
        try expectEqual(want[i], c.MVM_repr_get_int(tc, o));
        try expectEqual(want[i], c.MVM_coerce_s_i(tc, s));
        try expectEqual(o, objs.at(tc, .obj, @intCast(i)).o);
    }
    // Outside the window nothing was marked, so nothing was updated.
    try expectEqual(old_objs[0], @intFromPtr(kinds.slots(.obj, objs.body())[0]));
    try expectEqual(old_strs[0], @intFromPtr(kinds.slots(.str, strs.body())[0]));
    // The empty array survives with its storage.
    try expectEqual(@as(u64, 0), empty.elems());
    try expectEqual(empty_slots, empty.body().slots.any);
    empty.push(tc, .obj, sample(&vm, .obj, 3));
    try expectReg(.obj, sample(&vm, .obj, 3), empty.at(tc, .obj, 0));
}

test "gcMark presizes and adds in index order" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const BOOTInt = vm.instance.boot_types.BOOTInt;
    var objs = vm.new(.obj);
    var big = vm.new(.obj);
    var ints = filled(&vm, .i64, &.{ 0, 1, 2, 3, 4 });
    const r = moar.rootN(tc, .{ &objs.o, &big.o, &ints.o });
    defer r.pop(tc);
    var v = std.mem.zeroes(Reg);
    // Six fresh nursery objects, one shifted off: five live from start 1.
    for (0..6) |i| {
        v.o = c.MVM_repr_box_int(tc, BOOTInt, 6000 + @as(i64, @intCast(i)));
        objs.push(tc, .obj, v);
    }
    _ = objs.shift(tc, .obj);
    for (0..300) |i| {
        v.o = c.MVM_repr_box_int(tc, BOOTInt, 7000 + @as(i64, @intCast(i)));
        big.push(tc, .obj, v);
    }
    for ([_]u8{ 0, 1 }) |include_gen2| {
        const wl = c.MVM_gc_worklist_create(tc, include_gen2);
        defer c.MVM_gc_worklist_destroy(tc, wl);
        mark.gcMark(tc, objs.st(), objs.body(), wl);
        try expectEqual(@as(u64, 5), wl.*.items);
        for (0..5) |i| try expectEqual(@intFromPtr(&kinds.slots(.obj, objs.body())[1 + i]), @intFromPtr(wl.*.list[i]));
        // A numeric array adds nothing.
        mark.gcMark(tc, ints.st(), ints.body(), wl);
        try expectEqual(@as(u64, 5), wl.*.items);
    }
    // Presized to exactly items + elems = 300 slots, past the start size
    // of 256: the C's presize, not the doubling of add_slow.
    const wl = c.MVM_gc_worklist_create(tc, 0);
    defer c.MVM_gc_worklist_destroy(tc, wl);
    mark.gcMark(tc, big.st(), big.body(), wl);
    try expectEqual(@as(u64, 300), wl.*.items);
    try expectEqual(@as(u64, 300), wl.*.alloc);
    for (0..300) |i| try expectEqual(@intFromPtr(&kinds.slots(.obj, big.body())[i]), @intFromPtr(wl.*.list[i]));
}

test "gcMarkReprData adds the element type" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const wl = c.MVM_gc_worklist_create(tc, 1);
    defer c.MVM_gc_worklist_destroy(tc, wl);
    const st = vm.types[@backingInt(Kind.i64)].?.st;
    mark.gcMarkReprData(tc, st, wl);
    try expectEqual(@as(u64, 1), wl.*.items);
    try expectEqual(@intFromPtr(&reprData(vm.types[@backingInt(Kind.i64)].?).elem_type), @intFromPtr(wl.*.list[0]));
    // An OBJ array's element type is NULL: nothing added.
    mark.gcMarkReprData(tc, vm.types[@backingInt(Kind.obj)].?.st, wl);
    try expectEqual(@as(u64, 1), wl.*.items);
}

test "describeRefs reports each object and string element with its index" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (.{ Kind.obj, Kind.str, Kind.i64 }) |k| {
        // A snapshot state as record_snapshot (heapsnapshot.c) starts it,
        // with the referring collectable at index 0.
        var col = std.mem.zeroes(c.MVMHeapSnapshotCollection);
        var hs = std.mem.zeroes(c.MVMHeapSnapshot);
        hs.collectables = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMHeapSnapshotCollectable))));
        hs.num_collectables = 1;
        hs.alloc_collectables = 1;
        var ss = std.mem.zeroes(c.MVMHeapSnapshotState);
        ss.col = &col;
        ss.hs = &hs;
        defer {
            c.MVM_free(hs.collectables);
            c.MVM_free(hs.references);
            c.MVM_free(ss.workitems);
            c.MVM_ptr_hash_demolish(tc, &ss.seen);
        }
        // [s1, hole, s0, s1] from start 1: four elements, a NULL among them.
        var a = filled(&vm, k, &.{ 9, 1 });
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        a.bind(tc, k, 3, sample(&vm, k, 0));
        a.bind(tc, k, 4, sample(&vm, k, 1));
        _ = a.shift(tc, k);
        try expectEqual(@as(u64, 1), a.body().start);
        mark.describeRefs(tc, &ss, a.st(), a.body());
        if (k == .i64) {
            try expectEqual(@as(u64, 0), hs.num_references);
        } else {
            // Index 1 is NULL and skipped; the value at 0 and 3 is the same
            // collectable, so the same snapshot index.
            const refs = hs.references[0..hs.num_references];
            try expectEqual(@as(usize, 3), refs.len);
            const kind_index = c.MVM_SNAPSHOT_REF_KIND_INDEX;
            const bits = c.MVM_SNAPSHOT_REF_KIND_BITS;
            try expectEqual(@as(u64, (0 << bits) | kind_index), refs[0].description);
            try expectEqual(@as(u64, (2 << bits) | kind_index), refs[1].description);
            try expectEqual(@as(u64, (3 << bits) | kind_index), refs[2].description);
            try expectEqual(@as(u64, 1), refs[0].collectable_index);
            try expectEqual(@as(u64, 2), refs[1].collectable_index);
            try expectEqual(@as(u64, 1), refs[2].collectable_index);
            try expectEqual(@as(u32, 3), hs.collectables[0].num_refs);
            try expectEqual(@as(u64, 3), hs.num_collectables);
        }
    }
}

test "the register-kind messages are the C's, byte for byte" {
    const M = struct { op: elements.Op, k: Kind, text: []const u8 };
    // Copied from src/6model/reprs/VMArray.c, one line per arm (the
    // push, pop, unshift and shift lines extracted from its source in
    // that order).
    const table = [_]M{
        .{ .op = .atpos, .k = .obj, .text = "MVMArray: atpos expected object register" },
        .{ .op = .atpos, .k = .str, .text = "MVMArray: atpos expected string register" },
        .{ .op = .atpos, .k = .i64, .text = "MVMArray: atpos I64 expected int register" },
        .{ .op = .atpos, .k = .i32, .text = "MVMArray: atpos I32 expected int register" },
        .{ .op = .atpos, .k = .i16, .text = "MVMArray: atpos I16 expected int register" },
        .{ .op = .atpos, .k = .i8, .text = "MVMArray: atpos I8 expected int register" },
        .{ .op = .atpos, .k = .n64, .text = "MVMArray: atpos expected num register" },
        .{ .op = .atpos, .k = .n32, .text = "MVMArray: atpos expected num register" },
        .{ .op = .atpos, .k = .u64, .text = "MVMArray: atpos U64 expected int register, got %d instead" },
        .{ .op = .atpos, .k = .u32, .text = "MVMArray: atpos U32 expected int register" },
        .{ .op = .atpos, .k = .u16, .text = "MVMArray: atpos U16 expected int register" },
        .{ .op = .atpos, .k = .u8, .text = "MVMArray: atpos U8 expected int register" },
        .{ .op = .bindpos, .k = .obj, .text = "MVMArray: bindpos expected object register" },
        .{ .op = .bindpos, .k = .str, .text = "MVMArray: bindpos expected string register" },
        .{ .op = .bindpos, .k = .i64, .text = "MVMArray: bindpos I64 expected int register" },
        .{ .op = .bindpos, .k = .i32, .text = "MVMArray: bindpos I32 expected int register" },
        .{ .op = .bindpos, .k = .i16, .text = "MVMArray: bindpos I16 expected int register" },
        .{ .op = .bindpos, .k = .i8, .text = "MVMArray: bindpos I8 expected int register" },
        .{ .op = .bindpos, .k = .n64, .text = "MVMArray: bindpos expected num register" },
        .{ .op = .bindpos, .k = .n32, .text = "MVMArray: bindpos expected num register" },
        .{ .op = .bindpos, .k = .u64, .text = "MVMArray: bindpos U64 expected int register" },
        .{ .op = .bindpos, .k = .u32, .text = "MVMArray: bindpos U32 expected int register" },
        .{ .op = .bindpos, .k = .u16, .text = "MVMArray: bindpos U16 expected int register" },
        .{ .op = .bindpos, .k = .u8, .text = "MVMArray: bindpos U8 expected int register" },
        .{ .op = .push, .k = .obj, .text = "MVMArray: push expected object register" },
        .{ .op = .push, .k = .str, .text = "MVMArray: push expected string register" },
        .{ .op = .push, .k = .i64, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .i32, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .i16, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .i8, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .n64, .text = "MVMArray: push expected num register" },
        .{ .op = .push, .k = .n32, .text = "MVMArray: push expected num register" },
        .{ .op = .push, .k = .u64, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .u32, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .u16, .text = "MVMArray: push expected int register" },
        .{ .op = .push, .k = .u8, .text = "MVMArray: push expected int register" },
        .{ .op = .pop, .k = .obj, .text = "MVMArray: pop expected object register" },
        .{ .op = .pop, .k = .str, .text = "MVMArray: pop expected string register" },
        .{ .op = .pop, .k = .i64, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .i32, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .i16, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .i8, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .n64, .text = "MVMArray: pop expected num register" },
        .{ .op = .pop, .k = .n32, .text = "MVMArray: pop expected num register" },
        .{ .op = .pop, .k = .u64, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .u32, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .u16, .text = "MVMArray: pop expected int register" },
        .{ .op = .pop, .k = .u8, .text = "MVMArray: pop expected int register" },
        .{ .op = .unshift, .k = .obj, .text = "MVMArray: unshift expected object register" },
        .{ .op = .unshift, .k = .str, .text = "MVMArray: unshift expected string register" },
        .{ .op = .unshift, .k = .i64, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .i32, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .i16, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .i8, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .n64, .text = "MVMArray: unshift expected num register" },
        .{ .op = .unshift, .k = .n32, .text = "MVMArray: unshift expected num register" },
        .{ .op = .unshift, .k = .u64, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .u32, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .u16, .text = "MVMArray: unshift expected int register" },
        .{ .op = .unshift, .k = .u8, .text = "MVMArray: unshift expected int register" },
        .{ .op = .shift, .k = .obj, .text = "MVMArray: shift expected object register" },
        .{ .op = .shift, .k = .str, .text = "MVMArray: shift expected string register" },
        .{ .op = .shift, .k = .i64, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .i32, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .i16, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .i8, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .n64, .text = "MVMArray: shift expected num register" },
        .{ .op = .shift, .k = .n32, .text = "MVMArray: shift expected num register" },
        .{ .op = .shift, .k = .u64, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .u32, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .u16, .text = "MVMArray: shift expected int register" },
        .{ .op = .shift, .k = .u8, .text = "MVMArray: shift expected int register" },
    };
    inline for (table) |m| try std.testing.expectEqualStrings(m.text, comptime elements.kindMessage(m.op, m.k));
    // One entry per operation and kind: 6 x 12.
    try expectEqual(@as(usize, 6 * kinds.kinds.len), table.len);
}

test "the per-kind entry points read without a register kind; the JIT bind grows" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (.{ Kind.str, Kind.obj, Kind.i64, Kind.u64, Kind.n64 }) |k| {
        var a = filled(&vm, k, &.{ 0, 1 });
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        a.bind(tc, k, 3, sample(&vm, k, 2));
        const P = E.atPosKind(k);
        var out: Reg = undefined;
        P.withRoot(tc, a.st(), a.o, a.body(), -1, &out);
        try expectReg(k, sample(&vm, k, 2), out);
        P.withRoot(tc, a.st(), a.o, a.body(), 0, &out);
        try expectReg(k, sample(&vm, k, 0), out);
        P.withRoot(tc, a.st(), a.o, a.body(), 2, &out); // a hole
        try expectReg(k, hole(&vm, k), out);
        P.withRoot(tc, a.st(), a.o, a.body(), 9, &out);
        try expectReg(k, hole(&vm, k), out);
        P.jit(tc, a.st(), a.body(), 1, &out);
        try expectReg(k, sample(&vm, k, 1), out);
    }
    // vmarray_bind_pos_int64: grows like bind_pos, stores .i64; it serves U64 too.
    inline for (.{ Kind.i64, Kind.u64 }) |k| {
        var a = vm.new(k);
        const r = moar.root(tc, &a.o);
        defer r.pop(tc);
        var v = std.mem.zeroes(Reg);
        v.i64 = -5;
        E.bindPosKind(k).jit(tc, a.st(), a.body(), 4, v);
        try expectEqual(@as(u64, 5), a.elems());
        v.i64 = 6;
        E.bindPosKind(k).jit(tc, a.st(), a.body(), -5, v);
        try expectEqual(@as(u64, 5), a.elems());
        try expectEqual(@as(u64, @bitCast(@as(i64, -5))), a.at(tc, k, 4).u64);
        try expectEqual(@as(u64, 6), a.at(tc, k, 0).u64);
        try expectEqual(@as(u64, 0), a.at(tc, k, 2).u64);
    }
}

test "elems, dimensions, multidim access, storage specs, atomics, unmanaged size, copyTo and gcFree" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var a = filled(&vm, k, &.{ 0, 1, 2, 3 });
        var copy = vm.new(k);
        const r = moar.rootN(tc, .{ &a.o, &copy.o });
        defer r.pop(tc);
        _ = a.shift(tc, k);
        try expectEqual(@as(u64, 3), E.elems(tc, a.st(), a.o, a.body()));

        var n: i64 = 0;
        var dims: [*c]i64 = null;
        E.dimensions(tc, a.st(), a.o, a.body(), &n, &dims);
        try expectEqual(@as(i64, 1), n);
        try expectEqual(@intFromPtr(&a.body().elems), @intFromPtr(dims));

        var index = [_]i64{-1};
        var out: Reg = undefined;
        E.atPosMultidim(tc, a.st(), a.o, a.body(), 1, &index, &out, ki.reg_kind);
        try expectReg(k, sample(&vm, k, 3), out);
        E.bindPosMultidim(tc, a.st(), a.o, a.body(), 1, &index, sample(&vm, k, 5), ki.reg_kind);
        try expectSamples(&vm, a, k, &.{ 1, 2, 5 });

        // Row 28: by group; OBJ is reported as a reference array.
        const spec = E.getElemStorageSpec(tc, a.st());
        try expectEqual(@as(u16, 0), spec.bits);
        try expectEqual(@as(u16, 0), spec.@"align");
        const Want = struct { u16, u16, u16, u8 };
        const want: Want = switch (@typeInfo(ki.Elem)) {
            .pointer => if (k == .obj)
                .{ c.MVM_STORAGE_SPEC_REFERENCE, c.MVM_STORAGE_SPEC_BP_NONE, 0, 0 }
            else
                .{ c.MVM_STORAGE_SPEC_INLINED, c.MVM_STORAGE_SPEC_BP_STR, c.MVM_STORAGE_SPEC_CAN_BOX_STR, 0 },
            .int => |i| if (i.signedness == .signed)
                .{ c.MVM_STORAGE_SPEC_INLINED, c.MVM_STORAGE_SPEC_BP_INT, c.MVM_STORAGE_SPEC_CAN_BOX_INT, 0 }
            else
                .{ c.MVM_STORAGE_SPEC_INLINED, c.MVM_STORAGE_SPEC_BP_UINT64, c.MVM_STORAGE_SPEC_CAN_BOX_INT, 1 },
            .float => .{ c.MVM_STORAGE_SPEC_INLINED, c.MVM_STORAGE_SPEC_BP_NUM, c.MVM_STORAGE_SPEC_CAN_BOX_NUM, 0 },
            else => comptime unreachable,
        };
        try expectEqual(want, Want{ spec.inlineable, spec.boxed_primitive, spec.can_box, spec.is_unsigned });

        // Row 29: an element pointer for the integer kinds of AO_t's size.
        if (comptime @typeInfo(ki.Elem) == .int and ki.elem_size == @sizeOf(c.AO_t)) {
            const p = E.posAsAtomic(tc, a.st(), a.o, a.body(), -3);
            try expectEqual(@intFromPtr(&kinds.slots(k, a.body())[1]), @intFromPtr(p));
            var idx = [_]i64{2};
            const q = E.posAsAtomicMultidim(tc, a.st(), a.o, a.body(), 1, &idx);
            try expectEqual(@intFromPtr(&kinds.slots(k, a.body())[3]), @intFromPtr(q));
        }

        try expectEqual(a.body().ssize * ki.elem_size, E.unmanagedSize(tc, a.st(), a.body()));

        // copyTo: exactly elems slots from start, start 0.
        E.copyTo(tc, a.st(), a.body(), copy.o, copy.body());
        try expectEqual(@as(u64, 3), copy.body().ssize);
        try expectEqual(@as(u64, 0), copy.body().start);
        try expectSamples(&vm, copy, k, &.{ 1, 2, 5 });
        // gcFree frees the slots (the library will not free them again).
        E.gcFree(tc, copy.o);
        copy.body().* = std.mem.zeroes(c.MVMArrayBody);
    }
    const spec = E.getStorageSpec(tc, vm.types[0].?.st);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_REFERENCE), spec.*.inlineable);
    try expectEqual(@as(u16, c.MVM_STORAGE_SPEC_BP_NONE), spec.*.boxed_primitive);
    try expectEqual(@as(u16, 0), spec.*.bits);
    try expectEqual(@as(u16, 0), spec.*.can_box);
    try expectEqual(@as(u8, 0), spec.*.is_unsigned);
}

comptime {
    // The tests above assume a little-endian target for readBuf's values.
    std.debug.assert(builtin.cpu.arch.endian() == .little);
}

extern "c" fn fork() c_int;
extern "c" fn signal(sig: c_int, handler: ?*anyopaque) ?*anyopaque;
extern "c" fn prctl(option: c_int, ...) c_int;
/// prctl's PR_SET_DUMPABLE (linux/prctl.h).
const PR_SET_DUMPABLE = 4;

/// Runs `f(args...)` in a forked child with the default SIGSEGV action
/// and returns the signal the child died of, or null if it exited. The
/// child never returns to the test runner, and is made non-dumpable so its
/// fault leaves no core dump (a pipe `core_pattern` ignores RLIMIT_CORE).
fn childSignal(comptime f: anytype, args: anytype) !?std.c.SIG {
    const pid = fork();
    if (pid == 0) {
        _ = signal(@backingInt(std.c.SIG.SEGV), null);
        _ = prctl(PR_SET_DUMPABLE, @as(c_ulong, 0));
        @call(.auto, f, args);
        std.c._exit(0);
    }
    try expect(pid > 0);
    var status: c_int = 0;
    try expectEqual(pid, std.c.waitpid(pid, &status, 0));
    const w: u32 = @bitCast(status);
    return if (std.c.W.IFSIGNALED(w)) std.c.W.TERMSIG(w) else null;
}

extern "c" fn pipe(fds: *[2]c_int) c_int;
extern "c" fn dup2(old_fd: c_int, new_fd: c_int) c_int;
extern "c" fn read(fd: c_int, buffer: [*]u8, length: usize) isize;
extern "c" fn write(fd: c_int, buffer: [*]const u8, length: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn atexit(handler: *const fn () callconv(.c) void) c_int;
extern "c" fn exit(status: c_int) noreturn;
extern "c" fn alarm(seconds: c_uint) c_uint;

/// The array whose state a `childThrow` child reports when it exits.
var watched: ?*c.MVMArrayBody = null;
var watched_elem_size: usize = 0;
/// A type's REPR data a `childThrow` child reports too, when set.
var watched_repr_data: ?*c.MVMArrayREPRData = null;

/// Writes `text` to fd 1 (the child's pipe).
fn say(text: []const u8) void {
    _ = write(1, text.ptr, text.len);
}

/// The child's exit handler: `repr: ...` for `watched_repr_data`, then
/// `state: ` and the `stateLine` of `watched`, so that the parent sees what
/// a throw left behind. It runs from the exit the unhandled exception ends
/// in (exceptions.c panic_unhandled_ex), or from the child's own exit
/// after the call returned.
fn reportWatched() callconv(.c) void {
    if (watched_repr_data) |repr_data| {
        var repr_buffer: [128]u8 = undefined;
        say(std.fmt.bufPrint(&repr_buffer, "repr: slot_type={d} elem_size={d} elem_type={x}\n", .{ repr_data.slot_type, repr_data.elem_size, @intFromPtr(repr_data.elem_type) }) catch unreachable);
    }
    const body = watched orelse return;
    var state_buffer: [512]u8 = undefined;
    say("state: ");
    say(stateLine(&state_buffer, body, watched_elem_size));
    say("\n");
}

/// `elems=E start=S ssize=Z bytes=<hex of the live window, at most 64
/// bytes, or "null" without slots>`, as `reportWatched` prints it.
fn stateLine(buffer: *[512]u8, body: *const c.MVMArrayBody, elem_size: usize) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writer.print("elems={d} start={d} ssize={d} bytes=", .{ body.elems, body.start, body.ssize }) catch unreachable;
    if (body.slots.any) |slots| {
        const slot_bytes: [*]const u8 = @ptrCast(slots);
        const shown_length = @min(body.elems *% elem_size, 64);
        for (slot_bytes[body.start *% elem_size ..][0..shown_length]) |byte| writer.print("{x:0>2}", .{byte}) catch unreachable;
    } else writer.writeAll("null") catch unreachable;
    return writer.buffered();
}

/// What a `childThrow` child printed and how it ended.
const ChildResult = struct {
    output: [16384]u8 = undefined,
    length: usize = 0,
    /// The exit status, or null when the child died of a signal.
    exit_code: ?u8 = null,
    signal: ?std.c.SIG = null,

    fn text(result: *const ChildResult) []const u8 {
        return result.output[0..result.length];
    }
    /// Expects `needle` in the output (printed with the output if absent).
    fn expectHas(result: *const ChildResult, needle: []const u8) !void {
        if (std.mem.find(u8, result.text(), needle) == null) {
            std.debug.print("child output lacks \"{s}\":\n{s}\n", .{ needle, result.text() });
            return error.TestUnexpectedResult;
        }
    }
};

/// Runs `function(args...)` in a forked child, with fds 1 and 2 on a pipe
/// the parent reads, and returns what it printed and how it ended. A throw
/// has no handler (no interpreter frame), so the VM prints "Unhandled
/// exception: <message>" and exits 1; `body` (with its kind's
/// `elem_size`), when given, is reported by `reportWatched` at that exit,
/// which is how a test sees the state a throw leaves. If the call returns,
/// the child prints "returned" and exits 0 (reporting too). A test thereby
/// checks throwing paths, which in-process would longjmp out of the test.
fn childThrow(comptime function: anytype, args: anytype, body: ?*c.MVMArrayBody, elem_size: usize) !ChildResult {
    var pipe_fds: [2]c_int = undefined;
    try expectEqual(@as(c_int, 0), pipe(&pipe_fds));
    const pid = fork();
    if (pid == 0) {
        _ = close(pipe_fds[0]);
        _ = dup2(pipe_fds[1], 1);
        _ = dup2(pipe_fds[1], 2);
        _ = signal(@backingInt(std.c.SIG.SEGV), null);
        _ = prctl(PR_SET_DUMPABLE, @as(c_ulong, 0));
        // A child that hangs (a collection waiting for a thread fork did
        // not copy) dies of SIGALRM instead of stalling the test.
        _ = alarm(60);
        watched = body;
        watched_elem_size = elem_size;
        _ = atexit(&reportWatched);
        @call(.auto, function, args);
        say("returned\n");
        exit(0);
    }
    _ = close(pipe_fds[1]);
    try expect(pid > 0);
    var result: ChildResult = .{};
    while (result.length < result.output.len) {
        const read_length = read(pipe_fds[0], result.output[result.length..].ptr, result.output.len - result.length);
        if (read_length <= 0) break;
        result.length += @intCast(read_length);
    }
    _ = close(pipe_fds[0]);
    var status: c_int = 0;
    try expectEqual(pid, std.c.waitpid(pid, &status, 0));
    const wait_status: u32 = @bitCast(status);
    if (std.c.W.IFSIGNALED(wait_status))
        result.signal = std.c.W.TERMSIG(wait_status)
    else
        result.exit_code = @intCast(std.c.W.EXITSTATUS(wait_status));
    return result;
}

/// Expects a `childThrow` child to have thrown `message` (no signal, exit
/// 1) and left `state` (the start of a `stateLine`).
fn expectThrew(result: *const ChildResult, message: []const u8, state: ?[]const u8) !void {
    var needle_buffer: [512]u8 = undefined;
    result.expectHas(std.fmt.bufPrint(&needle_buffer, "Unhandled exception: {s}\n", .{message}) catch unreachable) catch |err| {
        std.debug.print("(signal {?}, exit {?})\n", .{ result.signal, result.exit_code });
        return err;
    };
    try expectEqual(@as(?u8, 1), result.exit_code);
    if (state) |expected_state| try result.expectHas(std.fmt.bufPrint(&needle_buffer, "state: {s}", .{expected_state}) catch unreachable);
}

fn setElemsTo(tc: *c.MVMThreadContext, array: A, size: u64) void {
    E.setElems(tc, array.st(), array.o, array.body(), size);
}

test "growing to within 4096 of 2**64 elements throws instead of wrapping, and leaves the array" {
    // cfix-repro/G1-size-wrap.nqp: from 8,192 slots on the new size is
    // (n + 0x1000) & ~0xfff, which wraps to 0 for n >= 2**64 - 4096; the C
    // (upstream 52aa25019) now throws the limit's message with n there.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for ([_]Kind{ .i64, .u8, .obj }) |kind| {
        const elem_size = kinds.info(kind).elem_size;
        var array = vm.new(kind);
        var pushed = filled(&vm, kind, &.{ 0, 1, 2, 3 });
        const roots = moar.rootN(tc, .{ &array.o, &pushed.o });
        defer roots.pop(tc);
        E.setElems(tc, array.st(), array.o, array.body(), 9000);
        try expectEqual(@as(u64, 9000), array.body().ssize);
        var message_buffer: [96]u8 = undefined;
        for ([_]u64{ 1, 4095, 4096 }) |distance_below| {
            const size = @as(u64, 0) -% distance_below;
            const result = try childThrow(setElemsTo, .{ tc, array, size }, array.body(), elem_size);
            try expectThrew(&result, try std.fmt.bufPrint(&message_buffer, "Unable to allocate an array of {d} elements", .{size}), "elems=9000 start=0 ssize=9000 bytes=");
        }
        // One more below does not wrap: the limit check, which prints the
        // rounded size, as before.
        const over_result = try childThrow(setElemsTo, .{ tc, array, @as(u64, 0) -% 4097 }, array.body(), elem_size);
        try expectThrew(&over_result, "Unable to allocate an array of 18446744073709547520 elements", "elems=9000 start=0 ssize=9000 bytes=");
        // With start > 0 (after shifts), on 9,000 slots grown by pushes.
        for (0..8996) |push_index| pushed.push(tc, kind, sample(&vm, kind, push_index % n_samples));
        for (0..3) |_| _ = pushed.shift(tc, kind);
        try expectEqual(@as(u64, 12288), pushed.body().ssize);
        const shifted_result = try childThrow(setElemsTo, .{ tc, pushed, @as(u64, 0) -% 1 }, pushed.body(), elem_size);
        try expectThrew(&shifted_result, "Unable to allocate an array of 18446744073709551615 elements", "elems=8997 start=3 ssize=12288 bytes=");
        // 2**64 - 4095 with start 3: n + start does not wrap and passes
        // ssize, so setSize first moves the elements to start 0 (as the
        // C's set_size_internal), then the rounding wraps and grow throws:
        // start is 0, elems and the element values are unchanged.
        var parent_buffer: [512]u8 = undefined;
        const parent_state = stateLine(&parent_buffer, pushed.body(), elem_size);
        const parent_bytes = parent_state[std.mem.find(u8, parent_state, "bytes=").?..];
        var expected_buffer: [600]u8 = undefined;
        const expected_state = try std.fmt.bufPrint(&expected_buffer, "elems=8997 start=0 ssize=12288 {s}\n", .{parent_bytes});
        const compacted_result = try childThrow(setElemsTo, .{ tc, pushed, @as(u64, 0) -% 4095 }, pushed.body(), elem_size);
        try expectThrew(&compacted_result, "Unable to allocate an array of 18446744073709547521 elements", expected_state);
    }
}

fn spliceInto(tc: *c.MVMThreadContext, a: A, from: [*c]Object) void {
    E.asplice(tc, a.st(), a.o, a.body(), from, 0, 0);
}

test "where the C reads through NULL the Zig array faults with SIGSEGV too" {
    // The helper itself, at the offset of a field.
    try expectEqual(@as(?std.c.SIG, .SEGV), try childSignal(moar.nullDeref, .{@as(usize, 8)}));

    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var a = filled(&vm, .obj, &.{ 0, 1 });
    var hash: ?*Object = c.MVM_repr_alloc_init(tc, vm.instance.boot_types.BOOTHash);
    const r = moar.rootN(tc, .{ &a.o, &hash });
    defer r.pop(tc);
    c.MVM_repr_bind_key_o(tc, hash, vm.strs[0], vm.objs[0]);
    // A splice from a NULL object (`IS_CONCRETE(from)`, the first read
    // from it). (A splice from a non-VMArray with elements, which
    // faulted in copy_elements, is now refused first: the next test.)
    try expectEqual(@as(?std.c.SIG, .SEGV), try childSignal(spliceInto, .{ tc, a, @as([*c]Object, null) }));
    // The parent's array is untouched.
    try expectSamples(&vm, a, .obj, &.{ 0, 1 });
}

fn spliceFrom(tc: *c.MVMThreadContext, array: A, from: [*c]Object, offset: i64, count: u64) void {
    E.asplice(tc, array.st(), array.o, array.body(), from, offset, count);
}

/// `a`'s `stateLine`, for an `expectThrew` that the array is unchanged.
fn stateOf(buffer: *[512]u8, array: A, comptime kind: Kind) []const u8 {
    return stateLine(buffer, array.body(), kinds.info(kind).elem_size);
}

test "a splice from a non-empty source that is not a VMArray throws before changing anything" {
    // cfix-repro/P1-splice-from-non-vmarray.nqp: the C read the source's
    // REPR data through NULL in copy_elements; upstream 007382664 throws.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var array = filled(&vm, .obj, &.{ 0, 1, 2 });
    var hash: ?*Object = c.MVM_repr_alloc_init(tc, vm.instance.boot_types.BOOTHash);
    var empty: ?*Object = c.MVM_repr_alloc_init(tc, vm.instance.boot_types.BOOTHash);
    const roots = moar.rootN(tc, .{ &array.o, &hash, &empty });
    defer roots.pop(tc);
    c.MVM_repr_bind_key_o(tc, hash, vm.strs[0], vm.objs[0]);
    var state_buffer: [512]u8 = undefined;
    for ([_]struct { i64, u64 }{ .{ 1, 1 }, .{ 0, 0 }, .{ 3, 0 }, .{ -1, 5 } }) |offset_and_count| {
        const result = try childThrow(spliceFrom, .{ tc, array, hash, offset_and_count[0], offset_and_count[1] }, array.body(), 8);
        try expectThrew(&result, "MVMArray: Can only splice from a VMArray, got a VMHash", stateOf(&state_buffer, array, .obj));
    }
    // The offset check comes first.
    const bad_offset_result = try childThrow(spliceFrom, .{ tc, array, hash, -4, 0 }, array.body(), 8);
    try expectThrew(&bad_offset_result, "MVMArray: Illegal splice offset", stateOf(&state_buffer, array, .obj));
    // An empty source of any REPR copies nothing: the count is deleted
    // (cfix-repro/P1-splice-empty-non-vmarray.nqp).
    E.asplice(tc, array.st(), array.o, array.body(), empty, 1, 1);
    try expectSamples(&vm, array, .obj, &.{ 0, 2 });
}

/// What the cross-kind message calls the elements of register kind `kind`.
fn elementsName(kind: u16) []const u8 {
    return switch (kind) {
        c.MVM_reg_obj => "objects",
        c.MVM_reg_str => "strings",
        c.MVM_reg_int64 => "integers",
        c.MVM_reg_uint64 => "unsigned integers",
        c.MVM_reg_num64 => "numbers",
        else => unreachable,
    };
}

test "a splice between kinds whose registers would be reinterpreted throws; the others copy" {
    // cfix-repro/P3-splice-kind-matrix.nqp: the 144 pairs of stored kinds.
    // Kept: the same register kind (the integer widths among themselves,
    // N64 and N32), STR into OBJ, and int with uint; every other pair
    // throws (upstream f8a955192), with the target unchanged.
    @setEvalBranchQuota(10_000);
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var sources: [kinds.kinds.len]A = undefined;
    var targets: [kinds.kinds.len]A = undefined;
    inline for (kinds.kinds, 0..) |kind_info, kind_index| {
        sources[kind_index] = filled(&vm, kind_info.kind, &.{ 3, 4 });
        c.MVM_gc_root_temp_push(tc, @ptrCast(&sources[kind_index].o));
        targets[kind_index] = filled(&vm, kind_info.kind, &.{ 0, 1 });
        c.MVM_gc_root_temp_push(tc, @ptrCast(&targets[kind_index].o));
    }
    defer c.MVM_gc_root_temp_pop_n(tc, 2 * kinds.kinds.len);
    var refused: usize = 0;
    var state_buffer: [512]u8 = undefined;
    var message_buffer: [128]u8 = undefined;
    inline for (kinds.kinds, 0..) |source_info, source_index| {
        inline for (kinds.kinds, 0..) |target_info, target_index| {
            const source_kind = source_info.reg_kind;
            const target_kind = target_info.reg_kind;
            const is_integer_kind = struct {
                fn isInteger(register_kind: u16) bool {
                    return register_kind == c.MVM_reg_int64 or register_kind == c.MVM_reg_uint64;
                }
            }.isInteger;
            const fits = source_kind == target_kind or (source_kind == c.MVM_reg_str and target_kind == c.MVM_reg_obj) or (is_integer_kind(source_kind) and is_integer_kind(target_kind));
            if (!fits) {
                refused += 1;
                const target = targets[target_index];
                const result = try childThrow(spliceFrom, .{ tc, target, sources[source_index].o, 1, 0 }, target.body(), target_info.elem_size);
                const expected_message = try std.fmt.bufPrint(&message_buffer, "MVMArray: Cannot splice from an array of {s} into an array of {s}", .{ elementsName(source_kind), elementsName(target_kind) });
                try expectThrew(&result, expected_message, stateOf(&state_buffer, target, target_info.kind));
            }
        }
    }
    try expectEqual(@as(usize, 73), refused);
    // STR into OBJ copies the string pointers as objects.
    var objects = filled(&vm, .obj, &.{0});
    const objects_root = moar.root(tc, &objects.o);
    defer objects_root.pop(tc);
    E.asplice(tc, objects.st(), objects.o, objects.body(), sources[c.MVM_ARRAY_STR].o, 1, 0);
    try expectEqual(@as(u64, 3), objects.elems());
    try expectEqual(@intFromPtr(vm.strs[3]), @intFromPtr(kinds.slots(.obj, objects.body())[1]));
    try expectEqual(@intFromPtr(vm.strs[4]), @intFromPtr(kinds.slots(.obj, objects.body())[2]));
}

test "on a stubbed STable without REPR data an empty array is left alone where the C does not read it" {
    // A nested MVM_serialization_demand_stable only stubs an STable
    // (REPR_data NULL) and objects of it can be allocated, zeroed, before
    // deserialize_repr_data runs; the collector marks and frees them.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    c.MVM_gc_allocate_gen2_default_set(tc);
    var t: ?*Object = composedArray(tc, null);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    var a: A = .{ .o = c.MVM_repr_alloc_init(tc, t) };
    var other = vm.new(.obj);
    const r = moar.rootN(tc, .{ &t, &a.o, &other.o });
    defer r.pop(tc);
    const st = t.?.st;
    const saved = st.*.REPR_data;
    st.*.REPR_data = null;
    defer st.*.REPR_data = saved;
    try expectEqual(@as(u64, 0), a.elems());
    try expect(a.body().slots.any == null);

    // gc_mark: the empty check comes before the read (VMArray.c:84-87).
    const wl = c.MVM_gc_worklist_create(tc, 1);
    defer c.MVM_gc_worklist_destroy(tc, wl);
    mark.gcMark(tc, st, a.body(), wl);
    // gc_mark_repr_data: its own NULL check (VMArray.c:128).
    mark.gcMarkReprData(tc, st, wl);
    try expectEqual(@as(u64, 0), wl.*.items);
    // gc_free reads only the object; copy_to reads the REPR data only for
    // elements (VMArray.c:63-64); elems never reads it.
    E.gcFree(tc, a.o);
    var copy = std.mem.zeroes(c.MVMArrayBody);
    copy.slots.any = @ptrFromInt(0x10); // overwritten, not freed
    E.copyTo(tc, st, a.body(), a.o, &copy);
    try expect(copy.slots.any == null);
    try expectEqual(@as(u64, 0), copy.elems);
    try expectEqual(@as(u64, 0), E.elems(tc, st, a.o, a.body()));
    // set_elems to the current size and a splice with nothing to copy or
    // delete return before any read (VMArray.c:456-457, 1226-1229).
    E.setElems(tc, st, a.o, a.body(), 0);
    E.asplice(tc, st, a.o, a.body(), other.o, 0, 0);
    try expectEqual(@as(u64, 0), a.elems());
    try expect(a.body().slots.any == null);
}

// OB193 (traces llm/bench/cfix-open-bugs.md): the heap snapshot calls
// `describe_refs` and `unmanaged_size` of every object it reaches, and the
// collector `unmanaged_size` of an object it promotes. Both read the REPR
// data at once, so an object of an STable stub whose row was refused (no
// REPR data) crashed them. Now they return first: such an object is empty.

/// In a child: an empty array of a type whose REPR data is taken away, as
/// the reader leaves a refused row's STable; `unmanaged_size` and
/// `describe_refs`, the Zig functions and the linked library's (C or Zig as
/// `-Dzig-reprs` selects), each print what they return.
fn snapshotHooksWithoutReprDataInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const array_type = composedArray(tc, null);
    const array_object: *Object = c.MVM_repr_alloc_init(tc, array_type);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    const st = array_type.st;
    st.*.REPR_data = null;
    const body: *anyopaque = @ptrCast(&@as(*c.MVMArray, @ptrCast(@alignCast(array_object))).body);
    const library_ops = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray);
    sayUnmanagedSize("zig", E.unmanagedSize(tc, st, body));
    mark.describeRefs(tc, null, st, body);
    say("zig describe_refs: returned\n");
    sayUnmanagedSize("library", library_ops.*.unmanaged_size.?(tc, st, body));
    library_ops.*.describe_refs.?(tc, null, st, body);
    say("library describe_refs: returned\n");
}

fn sayUnmanagedSize(side: []const u8, size: u64) void {
    var line_buffer: [64]u8 = undefined;
    say(std.fmt.bufPrint(&line_buffer, "{s} unmanaged_size: {d}\n", .{ side, size }) catch unreachable);
}

test "on a stubbed STable without REPR data the heap snapshot's hooks read nothing (OB193)" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const result = try childThrow(snapshotHooksWithoutReprDataInChild, .{vm.tc}, null, 0);
    errdefer std.debug.print("child (signal {?}, exit {?}):\n{s}\n", .{ result.signal, result.exit_code, result.output[0..result.length] });
    try expect(result.signal == null);
    const output = result.output[0..result.length];
    for ([_][]const u8{ "zig unmanaged_size: 0\n", "zig describe_refs: returned\n", "library unmanaged_size: 0\n", "library describe_refs: returned\n", "returned\n" }) |line| {
        try expect(std.mem.indexOf(u8, output, line) != null);
    }
}

/// One step of the twin-array test: what to do to an array, through either
/// the linked library's REPR functions or `E`.
const TwinStep = union(enum) {
    push: usize, // this many samples pushed
    unshift: usize,
    shift: usize,
    pop: usize,
    set_elems: u64,
    bind: i64, // a sample bound at this index
    splice: struct { offset: i64, count: u64 }, // from the 3-sample `from`
    self_splice: struct { offset: i64, count: u64 }, // from the array itself
};

const twin_steps = [_]TwinStep{
    .{ .push = 10 },
    .{ .unshift = 3 }, // start == 0: front room made
    .{ .shift = 2 },
    .{ .unshift = 1 }, // start > 0: no room made
    .{ .pop = 1 },
    .{ .set_elems = 40 }, // start > 0 and past ssize: moved to the front
    .{ .set_elems = 5 },
    .{ .bind = 100 },
    .{ .shift = 4 },
    .{ .splice = .{ .offset = 0, .count = 1 } }, // offset 0 with start > 0
    .{ .splice = .{ .offset = 3, .count = 50 } },
    .{ .shift = 2 },
    .{ .self_splice = .{ .offset = 0, .count = 1 } }, // offset 0 with start > 0
    .{ .self_splice = .{ .offset = 2, .count = 0 } }, // overlapping, target above
    .{ .self_splice = .{ .offset = 0, .count = 20 } }, // count > elems
    .{ .push = 9000 }, // across 8,192: both growth branches
    .{ .set_elems = 0 },
};

/// Applies `step` to `a`, through the library's table (`lib`) or `E`:
/// the same calls, with the function pointers taken from one or the other
/// (each `E` function has its slot's exact type).
fn twinApply(vm: *Vm, a: A, from: A, comptime k: Kind, step: TwinStep, lib: bool) void {
    const tc = vm.tc;
    const pf = a.st().*.REPR.*.pos_funcs;
    const push = if (lib) pf.push.? else &E.push;
    const unshift = if (lib) pf.unshift.? else &E.unshift;
    const shift = if (lib) pf.shift.? else &E.shift;
    const pop = if (lib) pf.pop.? else &E.pop;
    const set_elems = if (lib) pf.set_elems.? else &E.setElems;
    const bind_pos = if (lib) pf.bind_pos.? else &E.bindPos;
    const splice = if (lib) pf.splice.? else &E.asplice;
    const stack_kind = kinds.info(k).stack_reg_kinds[0];
    const st = a.st();
    const body = a.body();
    var r: Reg = undefined;
    switch (step) {
        .push => |n| for (0..n) |i| {
            push(tc, st, a.o, body, sample(vm, k, i % n_samples), stack_kind);
        },
        .unshift => |n| for (0..n) |i| {
            unshift(tc, st, a.o, body, sample(vm, k, i % n_samples), stack_kind);
        },
        .shift => |n| for (0..n) |_| shift(tc, st, a.o, body, &r, stack_kind),
        .pop => |n| for (0..n) |_| pop(tc, st, a.o, body, &r, stack_kind),
        .set_elems => |n| set_elems(tc, st, a.o, body, n),
        .bind => |i| bind_pos(tc, st, a.o, body, i, sample(vm, k, 7), kinds.info(k).reg_kind),
        .splice => |sp| splice(tc, st, a.o, body, from.o, sp.offset, sp.count),
        .self_splice => |self_splice| splice(tc, st, a.o, body, a.o, self_splice.offset, self_splice.count),
    }
}

test "the linked library's array and E keep elems, start and ssize alike, step by step" {
    // Where the selection leaves VMArray out (-Dzig-reprs=false) the
    // library's array is the C one, so this compares the C's growth,
    // shifting and splicing with the Zig's on two arrays given the same
    // steps; in the default build, and in every build whose selection
    // names VMArray (-Dzig-reprs=VMArray, the P6 family's control, is
    // one), the library's array is this Zig array and the comparison is
    // Zig against Zig.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |ki| {
        const k = ki.kind;
        var lib = vm.new(k);
        var zig = vm.new(k);
        var from = filled(&vm, k, &.{ 20, 21, 22 });
        const r = moar.rootN(tc, .{ &lib.o, &zig.o, &from.o });
        defer r.pop(tc);
        for (twin_steps, 0..) |step, i| {
            twinApply(&vm, lib, from, k, step, true);
            twinApply(&vm, zig, from, k, step, false);
            const want = lib.body();
            const got = zig.body();
            if (want.elems != got.elems or want.start != got.start or want.ssize != got.ssize) {
                std.debug.print("{s} step {d}: library (elems, start, ssize) {d} {d} {d}", .{
                    @tagName(k), i, want.elems, want.start, want.ssize,
                });
                std.debug.print(", E {d} {d} {d}\n", .{ got.elems, got.start, got.ssize });
                return error.TwinsDiffer;
            }
            // And the live windows hold the same bytes.
            if (want.elems > 0) {
                const n = want.elems * ki.elem_size;
                const wp: [*]const u8 = @ptrCast(kinds.slots(k, want) + want.start);
                const gp: [*]const u8 = @ptrCast(kinds.slots(k, got) + got.start);
                try std.testing.expectEqualSlices(u8, wp[0..n], gp[0..n]);
            }
        }
    }
}

fn popWithKind(tc: *c.MVMThreadContext, array: A, register_kind: u16) void {
    var result: Reg = undefined;
    E.pop(tc, array.st(), array.o, array.body(), &result, register_kind);
}

fn unshiftWithKind(tc: *c.MVMThreadContext, array: A, value: Reg, register_kind: u16) void {
    E.unshift(tc, array.st(), array.o, array.body(), value, register_kind);
}

/// A register kind the stack operations of kind `k` refuse.
fn refusedStackKind(comptime kind: Kind) u16 {
    return if (kind == .obj) c.MVM_reg_int64 else c.MVM_reg_obj;
}

test "a pop or unshift with the wrong register kind throws and leaves the array as it was" {
    // cfix-repro/T1-rejected-pop.nqp, T2-rejected-unshift.nqp,
    // T-rejected-leaves-array.nqp: the C decremented elems (pop) or moved
    // start (unshift) before the kind check (rows 18c, 19b); upstream
    // 27ebea0b8 and fd53df2e0 check first.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        const refused = refusedStackKind(kind);
        // pop: elements 0 1 2, after a shift too (start > 0).
        var popped = filled(&vm, kind, &.{ 0, 1, 2, 3 });
        const popped_root = moar.root(tc, &popped.o);
        defer popped_root.pop(tc);
        _ = popped.shift(tc, kind);
        const pop_state = stateOf(&state_buffer, popped, kind);
        const pop_result = try childThrow(popWithKind, .{ tc, popped, refused }, popped.body(), kind_info.elem_size);
        try expectThrew(&pop_result, comptime elements.kindMessage(.pop, kind), pop_state);
        // unshift with start > 0 (after a shift): the slot in front keeps
        // the shifted-off value and start stays.
        const unshift_state = stateOf(&state_buffer, popped, kind);
        const unshift_result = try childThrow(unshiftWithKind, .{ tc, popped, sample(&vm, kind, 9), refused }, popped.body(), kind_info.elem_size);
        try expectThrew(&unshift_result, comptime elements.kindMessage(.unshift, kind), unshift_state);
        // unshift at start 0: the front room is made before the check (as
        // the C; not caller-visible), the elements are where they were.
        var fresh = filled(&vm, kind, &.{ 0, 1 });
        const fresh_root = moar.root(tc, &fresh.o);
        defer fresh_root.pop(tc);
        const room_result = try childThrow(unshiftWithKind, .{ tc, fresh, sample(&vm, kind, 9), refused }, fresh.body(), kind_info.elem_size);
        try expectThrew(&room_result, comptime elements.kindMessage(.unshift, kind), "elems=2 start=8 ssize=16 bytes=");
        // In-process, the array grows back over the popped slot and reads
        // what was pushed there (the pop cleared it).
        _ = popped.pop(tc, kind);
        try expectSamples(&vm, popped, kind, &.{ 1, 2 });
        popped.push(tc, kind, sample(&vm, kind, 5));
        try expectSamples(&vm, popped, kind, &.{ 1, 2, 5 });
    }
}

/// The register kinds a REPR call can pass, for the rejected-kind tests.
const all_register_kinds = [_]u16{ c.MVM_reg_obj, c.MVM_reg_str, c.MVM_reg_int64, c.MVM_reg_num64, c.MVM_reg_uint64 };

/// Whether `register_kind` is one of `accepted_kinds`.
fn registerKindAccepted(accepted_kinds: []const u16, register_kind: u16) bool {
    return std.mem.findScalar(u16, accepted_kinds, register_kind) != null;
}

/// push with `register_kind`, through the Zig code or through the
/// library's table (the C REPR where the selection leaves VMArray out,
/// as -Dzig-reprs=false does).
fn pushWithKind(tc: *c.MVMThreadContext, array: A, register_kind: u16, through_library: bool) void {
    const push = if (through_library) array.st().*.REPR.*.pos_funcs.push.? else &E.push;
    push(tc, array.st(), array.o, array.body(), std.mem.zeroes(Reg), register_kind);
}

/// bind_pos with `register_kind`, through the Zig code or through the
/// library's table.
fn bindWithKind(tc: *c.MVMThreadContext, array: A, index: i64, register_kind: u16, through_library: bool) void {
    const bind_pos = if (through_library) array.st().*.REPR.*.pos_funcs.bind_pos.? else &E.bindPos;
    bind_pos(tc, array.st(), array.o, array.body(), index, std.mem.zeroes(Reg), register_kind);
}

test "a rejected push leaves the array as it was" {
    // ob-repro/OB7-rejected-push.nqp: the C grew the array by one element
    // before the kind check (row 17a); now the check comes first. Each case
    // runs through E and through the library's table. The refused kinds
    // include a uint64 register into every integer kind (push takes int64
    // only), which only the C API can pass.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        try expect(!registerKindAccepted(kind_info.stack_reg_kinds, refusedStackKind(kind)));
        // Three elements (room to spare), and eight (ssize 8, so a push
        // would reallocate).
        var roomy = filled(&vm, kind, &.{ 0, 1, 2 });
        var full = filled(&vm, kind, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
        const roots = moar.rootN(tc, .{ &roomy.o, &full.o });
        defer roots.pop(tc);
        try expectEqual(@as(u64, 8), full.body().ssize);
        for ([_]bool{ false, true }) |through_library| {
            for (all_register_kinds) |register_kind| {
                if (registerKindAccepted(kind_info.stack_reg_kinds, register_kind)) continue;
                for ([_]A{ roomy, full }) |array| {
                    const state_before = stateOf(&state_buffer, array, kind);
                    const result = try childThrow(pushWithKind, .{ tc, array, register_kind, through_library }, array.body(), kind_info.elem_size);
                    try expectThrew(&result, comptime elements.kindMessage(.push, kind), state_before);
                }
            }
        }
        try expectSamples(&vm, roomy, kind, &.{ 0, 1, 2 });
    }
}

test "a rejected bind_pos leaves the array as it was" {
    // ob-repro/OB7-rejected-bindpos.nqp: the C grew the array to
    // `index + 1` before the kind check (row 15a); now the check comes
    // first, past the end and inside alike. Each case runs through E and
    // through the library's table.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        try expect(!registerKindAccepted(kind_info.reg_kinds, refusedStackKind(kind)));
        var array = filled(&vm, kind, &.{ 0, 1, 2, 3, 4 });
        const array_root = moar.root(tc, &array.o);
        defer array_root.pop(tc);
        const past_end_index: i64 = @intCast(array.elems() + 3);
        for ([_]bool{ false, true }) |through_library| {
            for (all_register_kinds) |register_kind| {
                if (registerKindAccepted(kind_info.reg_kinds, register_kind)) continue;
                for ([_]i64{ past_end_index, 2 }) |index| {
                    const state_before = stateOf(&state_buffer, array, kind);
                    const result = try childThrow(bindWithKind, .{ tc, array, index, register_kind, through_library }, array.body(), kind_info.elem_size);
                    try expectThrew(&result, comptime elements.kindMessage(.bindpos, kind), state_before);
                }
            }
        }
        try expectSamples(&vm, array, kind, &.{ 0, 1, 2, 3, 4 });
    }
}

test "bind_pos with a negative index and the wrong kind" {
    // The negative index is resolved first, as in the C before the fix
    // (ob-fixes-raw/before-t3/negidx.nqp.ob-c.txt): -1 on three elements
    // resolves to 2 and gets the kind message; -5 stays negative and gets
    // "Index out of bounds". Neither changes the array.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        var array = filled(&vm, kind, &.{ 0, 1, 2 });
        const array_root = moar.root(tc, &array.o);
        defer array_root.pop(tc);
        const state_before = stateOf(&state_buffer, array, kind);
        const resolved_result = try childThrow(bindWithKind, .{ tc, array, -1, refusedStackKind(kind), false }, array.body(), kind_info.elem_size);
        try expectThrew(&resolved_result, comptime elements.kindMessage(.bindpos, kind), state_before);
        const negative_result = try childThrow(bindWithKind, .{ tc, array, -5, refusedStackKind(kind), false }, array.body(), kind_info.elem_size);
        try expectThrew(&negative_result, "MVMArray: Index out of bounds", state_before);
    }
}

fn sliceFrom(tc: *c.MVMThreadContext, source: *Object, destination: A) void {
    E.aslice(tc, source.st, source, moar.objectBody(source), destination.o, 0, 0);
}

test "asplice refuses a type object as source" {
    // ob-repro/OB2-typeobj-splice.nqp: the C read the source's elems (and
    // then its slots pointer) from the memory after the type object. The
    // check comes before anything is read from the source, so it also
    // comes before the offset check, and before any REPR check.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    const hash_type: *Object = vm.instance.boot_types.BOOTHash;
    try expect(!moar.isConcrete(hash_type));
    inline for (.{ .{ Kind.obj, Kind.i64 }, .{ Kind.i64, Kind.obj } }) |kind_pair| {
        const target_kind = kind_pair[0];
        const other_kind = kind_pair[1];
        const elem_size = kinds.info(target_kind).elem_size;
        const own_type: *Object = vm.types[@backingInt(target_kind)].?;
        const other_array_type: *Object = vm.types[@backingInt(other_kind)].?;
        var empty_target = vm.new(target_kind);
        var five_target = filled(&vm, target_kind, &.{ 0, 1, 2, 3, 4 });
        const roots = moar.rootN(tc, .{ &empty_target.o, &five_target.o });
        defer roots.pop(tc);
        for ([_]*Object{ own_type, other_array_type, hash_type }) |source_type| {
            for ([_]A{ empty_target, five_target }) |target| {
                for ([_]u64{ 0, 2 }) |count| {
                    const state_before = stateOf(&state_buffer, target, target_kind);
                    const result = try childThrow(spliceFrom, .{ tc, target, source_type, 0, count }, target.body(), elem_size);
                    try expectThrew(&result, "MVMArray: Cannot splice from a type object", state_before);
                }
            }
            // An offset the offset check would refuse: the type object is
            // refused first.
            const five_state_before = stateOf(&state_buffer, five_target, target_kind);
            const bad_offset_result = try childThrow(spliceFrom, .{ tc, five_target, source_type, -9, 0 }, five_target.body(), elem_size);
            try expectThrew(&bad_offset_result, "MVMArray: Cannot splice from a type object", five_state_before);
        }
        try expectSamples(&vm, five_target, target_kind, &.{ 0, 1, 2, 3, 4 });
        try expectEqual(@as(u64, 0), empty_target.elems());
    }
}

test "aslice refuses a type object as source" {
    // nqp::slice does not check that its source is concrete (interp.c
    // OP(slice)); the C read the type object's elems from the memory after
    // it (a segfault in ob-fixes-raw/before-t3/OB2-typeobj-slice.nqp).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (.{ Kind.obj, Kind.i64 }) |kind| {
        const array_type: *Object = vm.types[@backingInt(kind)].?;
        var destination = vm.new(kind);
        const destination_root = moar.root(tc, &destination.o);
        defer destination_root.pop(tc);
        const state_before = stateOf(&state_buffer, destination, kind);
        const result = try childThrow(sliceFrom, .{ tc, array_type, destination }, destination.body(), kinds.info(kind).elem_size);
        try expectThrew(&result, "MVMArray: Cannot slice from a type object", state_before);
    }
}

fn readBufAt(tc: *c.MVMThreadContext, array: A, offset: i64, count: u64) void {
    var buffer: [64]u8 = undefined;
    const value = E.readBuf(tc, array.st(), array.o, array.body(), offset, count);
    say(std.fmt.bufPrint(&buffer, "read {d}\n", .{value}) catch unreachable);
}

fn writeBufAt(tc: *c.MVMThreadContext, array: A, offset: i64, count: u64) void {
    var bytes: [8]u8 = @splat(0x63);
    E.writeBuf(tc, array.st(), array.o, array.body(), &bytes, offset, count);
}

test "read_buf and write_buf compare the offset with elems first: nothing past the window, no wrapped byte offset" {
    // cfix-repro/B1-read-buf-past-storage.nqp (start > 0 let a read past
    // the last element through; upstream 156957654) and
    // B2-buf-offset-wrap.nqp, B2-buf-offset-before-storage.nqp (offset *
    // elem_size wrapped to a byte inside, or before, the storage; upstream
    // 2acff2df5).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    var message_buffer: [160]u8 = undefined;
    var shifted = filled(&vm, .i64, &.{ 0, 1, 2, 3 });
    var plain = filled(&vm, .i64, &.{ 0, 1, 2, 3 });
    var halves = filled(&vm, .u16, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
    const roots = moar.rootN(tc, .{ &shifted.o, &plain.o, &halves.o });
    defer roots.pop(tc);
    _ = shifted.shift(tc, .i64);
    _ = shifted.shift(tc, .i64);
    // B1: elements 2 3 at start 2; a read at element 2 is past the window.
    const past = try childThrow(readBufAt, .{ tc, shifted, 2, 8 }, shifted.body(), 8);
    try expectThrew(&past, "MVMArray: read_buf out of bounds offset 2 start 2 elems 2 count 8", stateOf(&state_buffer, shifted, .i64));
    const past_partial = try childThrow(readBufAt, .{ tc, shifted, 1, 9 }, shifted.body(), 8);
    try expectThrew(&past_partial, "MVMArray: read_buf out of bounds offset 1 start 2 elems 2 count 9", stateOf(&state_buffer, shifted, .i64));
    try expectEqual(@as(i64, 3 * 3 + 1), E.readBuf(tc, shifted.st(), shifted.o, shifted.body(), 1, 8));
    // B2: 2**61 + 1 eight-byte elements is byte 8 after the wrap. The
    // refused growth is to offset + ceil(count / elem_size) elements (OB8;
    // offset + count before).
    const wrapping: i64 = (1 << 61) + 1;
    const wrapped_read = try childThrow(readBufAt, .{ tc, plain, wrapping, 8 }, plain.body(), 8);
    try expectThrew(&wrapped_read, "MVMArray: read_buf out of bounds offset 2305843009213693953 start 0 elems 4 count 8", stateOf(&state_buffer, plain, .i64));
    const wrapped_write = try childThrow(writeBufAt, .{ tc, plain, wrapping, 8 }, plain.body(), 8);
    try expectThrew(&wrapped_write, "Unable to allocate an array of 2305843009213693954 elements", stateOf(&state_buffer, plain, .i64));
    // A 2-byte kind at 2**63 - 1: two bytes before the storage.
    const before_read = try childThrow(readBufAt, .{ tc, halves, std.math.maxInt(i64), 4 }, halves.body(), 2);
    try expectThrew(&before_read, "MVMArray: read_buf out of bounds offset 9223372036854775807 start 0 elems 8 count 4", stateOf(&state_buffer, halves, .u16));
    const before_write = try childThrow(writeBufAt, .{ tc, halves, std.math.maxInt(i64), 4 }, halves.body(), 2);
    try expectThrew(&before_write, try std.fmt.bufPrint(&message_buffer, "Unable to allocate an array of {d} elements", .{@as(u64, std.math.maxInt(i64)) + 2}), stateOf(&state_buffer, halves, .u16));
    // At elems exactly: a read of 0 bytes is in bounds, a write appends.
    try expectEqual(@as(i64, 0), E.readBuf(tc, plain.st(), plain.o, plain.body(), 4, 0));
    var bytes = [_]u8{ 0x2a, 0, 0, 0, 0, 0, 0, 0 };
    E.writeBuf(tc, plain.st(), plain.o, plain.body(), &bytes, 4, 8);
    try expectEqual(@as(u64, 5), plain.elems());
    try expectEqual(@as(i64, 42), E.readBuf(tc, plain.st(), plain.o, plain.body(), 4, 8));
}

fn composeWith(tc: *c.MVMThreadContext, array_type_in: ?*Object, element_type_in: ?*Object) void {
    // Every object is rooted across the allocations and binds (a
    // collection may move them); the defer pops on every path that returns
    // (a throw in a childThrow child exits the process instead).
    var array_type = array_type_in;
    var element_type = element_type_in;
    var info: ?*Object = null;
    var array_info: ?*Object = null;
    c.MVM_gc_root_temp_push(tc, @ptrCast(&array_type));
    c.MVM_gc_root_temp_push(tc, @ptrCast(&element_type));
    c.MVM_gc_root_temp_push(tc, @ptrCast(&info));
    c.MVM_gc_root_temp_push(tc, @ptrCast(&array_info));
    defer c.MVM_gc_root_temp_pop_n(tc, 4);
    const consts = tc.instance.*.str_consts;
    info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    array_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, array_info, consts.type, element_type);
    c.MVM_repr_bind_key_o(tc, info, consts.array, array_info);
    zig_compose(tc, array_type.?.st, info);
}

/// The Zig type-level hooks (serial.zig), on the library's types.
const zig_serial = @import("../reprs/vmarray/serial.zig").Serial(storage.Storage(struct {
    pub fn get() std.mem.Allocator {
        return moar.mvm_allocator;
    }
}));
const zig_compose = zig_serial.compose;

test "a composed array type may not change its element kind; a failed compose changes nothing" {
    // cfix-repro/R1-recompose-object-type.nqp, R-recompose-matrix.nqp,
    // X1-recompose-wider-kind.nqp: recomposing changed the kind of live
    // arrays in place; upstream 40b448381 refuses a kind change once an
    // element type is set, and works the kind out before storing anything.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const consts = vm.instance.str_consts;
    c.MVM_gc_allocate_gen2_default_set(tc);
    var int_type: ?*Object = composedArray(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false));
    var other_int64: ?*Object = nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false);
    var int32_element: ?*Object = nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 32, false);
    var fresh_type: ?*Object = composedArray(tc, null);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    const roots = moar.rootN(tc, .{ &int_type, &other_int64, &int32_element, &fresh_type });
    defer roots.pop(tc);
    const int_repr = reprData(int_type.?);
    const old_element = int_repr.elem_type;
    var repr_buffer: [128]u8 = undefined;
    const unchanged = try std.fmt.bufPrint(&repr_buffer, "repr: slot_type={d} elem_size=8 elem_type={x}\n", .{ c.MVM_ARRAY_I64, @intFromPtr(old_element) });
    watched_repr_data = int_repr;
    defer watched_repr_data = null;
    // To an object type and to another width. (An unsupported width, whose
    // throw now also comes before anything is stored, cannot be made: the
    // P6int and P6num types refuse those widths first.)
    const to_object = try childThrow(composeWith, .{ tc, int_type, vm.instance.boot_types.BOOTHash }, null, 0);
    try expectThrew(&to_object, "MVMArray: Type <anon> is already composed with another element kind", null);
    try to_object.expectHas(unchanged);
    const to_int32 = try childThrow(composeWith, .{ tc, int_type, int32_element }, null, 0);
    try expectThrew(&to_int32, "MVMArray: Type <anon> is already composed with another element kind", null);
    try to_int32.expectHas(unchanged);
    watched_repr_data = null;
    // The same kind again: allowed, the element type replaced.
    composeWith(tc, int_type, other_int64);
    try expectEqual(@as(u8, c.MVM_ARRAY_I64), int_repr.slot_type);
    try expectEqual(@intFromPtr(other_int64), @intFromPtr(int_repr.elem_type));
    // A first compose: any kind.
    composeWith(tc, fresh_type, int32_element);
    try expectEqual(@as(u8, c.MVM_ARRAY_I32), reprData(fresh_type.?).slot_type);
    try expectEqual(@as(usize, 4), reprData(fresh_type.?).elem_size);
}

test "compose refuses integer element types narrower than 8 bits" {
    // ob-repro/K-compose-small.nqp, K-smallnatives.raku: an array of 4-,
    // 2- or 1-bit integers had elem_size 0 and no operation could store an
    // element; compose now refuses them, before anything is stored, and
    // before the recompose check, so a composed type gives the same message.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const consts = vm.instance.str_consts;
    var repr_buffer: [128]u8 = undefined;
    var message_buffer: [128]u8 = undefined;
    defer watched_repr_data = null;
    for ([_]i64{ 4, 2, 1 }) |bits| {
        for ([_]bool{ true, false }) |is_unsigned| {
            c.MVM_gc_allocate_gen2_default_set(tc);
            var fresh_type: ?*Object = composedArray(tc, null);
            var int64_type: ?*Object = composedArray(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false));
            var narrow_element: ?*Object = nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, bits, is_unsigned);
            c.MVM_gc_allocate_gen2_default_clear(tc);
            const roots = moar.rootN(tc, .{ &fresh_type, &int64_type, &narrow_element });
            defer roots.pop(tc);
            const expected_message = try std.fmt.bufPrint(&message_buffer, "MVMArray: Cannot compose an array of {d}-bit integers, element types need at least 8 bits", .{bits});
            // A first compose: the type stays an object array.
            watched_repr_data = reprData(fresh_type.?);
            const fresh_unchanged = try std.fmt.bufPrint(&repr_buffer, "repr: slot_type={d} elem_size=8 elem_type=0\n", .{c.MVM_ARRAY_OBJ});
            const fresh_result = try childThrow(composeWith, .{ tc, fresh_type, narrow_element }, null, 0);
            try expectThrew(&fresh_result, expected_message, null);
            try fresh_result.expectHas(fresh_unchanged);
            // A type already composed to int64: the narrow-bits message, not
            // the recompose one; the type keeps its kind and element type.
            const int64_repr = reprData(int64_type.?);
            watched_repr_data = int64_repr;
            const int64_unchanged = try std.fmt.bufPrint(&repr_buffer, "repr: slot_type={d} elem_size=8 elem_type={x}\n", .{ c.MVM_ARRAY_I64, @intFromPtr(int64_repr.elem_type) });
            const composed_result = try childThrow(composeWith, .{ tc, int64_type, narrow_element }, null, 0);
            try expectThrew(&composed_result, expected_message, null);
            try composed_result.expectHas(int64_unchanged);
            watched_repr_data = null;
        }
    }
}

test "recompose message names an anonymous type <anon>" {
    // ob-repro/OB12-anon-recompose.nqp: the #2081 message printed "Type  is"
    // for a type without a debug name (NULL or empty).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const consts = vm.instance.str_consts;
    c.MVM_gc_allocate_gen2_default_set(tc);
    var anonymous_type: ?*Object = composedArray(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false));
    var empty_named_type: ?*Object = composedArray(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false));
    var named_type: ?*Object = composedArray(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false));
    var int32_element: ?*Object = nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 32, false);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    const roots = moar.rootN(tc, .{ &anonymous_type, &empty_named_type, &named_type, &int32_element });
    defer roots.pop(tc);
    try expect(anonymous_type.?.st.*.debug_name == null);
    // An empty debug name (MVM_6model_set_debug_name stores NULL for an
    // empty string, so it is set directly; the STable frees it).
    const empty_name: [*]u8 = @ptrCast(c.MVM_malloc(1));
    empty_name[0] = 0;
    empty_named_type.?.st.*.debug_name = @ptrCast(empty_name);
    c.MVM_6model_set_debug_name(tc, named_type, c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, "NamedArray"));
    const anonymous_result = try childThrow(composeWith, .{ tc, anonymous_type, int32_element }, null, 0);
    try expectThrew(&anonymous_result, "MVMArray: Type <anon> is already composed with another element kind", null);
    const empty_named_result = try childThrow(composeWith, .{ tc, empty_named_type, int32_element }, null, 0);
    try expectThrew(&empty_named_result, "MVMArray: Type <anon> is already composed with another element kind", null);
    const named_result = try childThrow(composeWith, .{ tc, named_type, int32_element }, null, 0);
    try expectThrew(&named_result, "MVMArray: Type NamedArray is already composed with another element kind", null);
}

// ---- a first compose of a type in use, and the element type's mark ---------
//
// The ported-bugs interlude, area G (traces/llm/bench/cfix-open-bugs.md OB11
// and the array's row of OB39). An array type that was never composed makes
// object arrays; a first compose to another kind changed the arrays that
// existed in place. The type's STable now has a byte that says the type has
// been used (an array of it was allocated, a fast allocation of it was
// emitted into specialised code, or its REPR data was read from serialized
// data), and a first compose of a used type to anything but an object array
// is refused. And an array type that takes its kind from an element type's
// storage spec marks that element type as used, when it is composed and when
// it is read, so that a P6int or P6num type cannot be given another width
// afterwards. (The specialiser's two emissions are not reached from here;
// tools/bench/repr/vmarray-diff.nqp `i8.late.emitted` and
// ob-repro/PB-G-fast-emission.nqp hold them.)

/// Whose function a test calls: the Zig one directly, or the linked
/// library's (the C array, or the Zig one where `-Dzig-reprs` selects
/// VMArray).
const Side = enum { zig, library };
const both_sides = [_]Side{ .zig, .library };

/// The serialized form of a NULL reference and of a reference to object 0
/// of the reader's own context (serialization.c: REFVAR_NULL is 1; 2 is
/// REFVAR_OBJECT, followed by the packed context and index, and
/// `MVM_serialization_write_int` of 0 is the byte 0x81).
const null_reference = [_]u8{1};
const reference_to_object_0 = [_]u8{ 2, 0x81 };

/// Reads an array type's REPR data into `st` from `bytes`, by the side's
/// `deserialize_repr_data`; an object reference in the bytes is resolved in
/// `own_context`.
fn readReprData(tc: *c.MVMThreadContext, side: Side, st: *c.MVMSTable, bytes: []const u8, own_context: ?*c.MVMSerializationContext) void {
    var read_bytes: [8]u8 = undefined;
    @memcpy(read_bytes[0..bytes.len], bytes);
    var one_buffer: serialization_support.OneBuffer = undefined;
    one_buffer.init(read_bytes[0..bytes.len]);
    one_buffer.reader.root.sc = own_context;
    switch (side) {
        .zig => zig_serial.deserializeReprData(tc, st, &one_buffer.reader),
        .library => c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray).*.deserialize_repr_data.?(tc, st, &one_buffer.reader),
    }
}

/// A new array type of the linked library: an object array type that
/// nothing has composed or used.
fn newArrayType(tc: *c.MVMThreadContext) *Object {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray).*.type_object_for.?(tc, null);
}

/// A new P6int type that nothing has composed or used: 64 bits, signed.
fn uncomposedIntType(tc: *c.MVMThreadContext) *Object {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null);
}

/// `{ array => { type => element_type } }`, or `{ array => {} }` without an
/// element type.
fn arrayInfo(tc: *c.MVMThreadContext, element_type: ?*Object) *Object {
    const consts = tc.instance.*.str_consts;
    const info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    const array_info = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTHash);
    if (element_type) |given_type| c.MVM_repr_bind_key_o(tc, array_info, consts.type, given_type);
    c.MVM_repr_bind_key_o(tc, info, consts.array, array_info);
    return info;
}

/// Composes `array_type` with `info` on `side`.
fn composeOn(tc: *c.MVMThreadContext, side: Side, array_type: *Object, info: *Object) void {
    switch (side) {
        .zig => zig_compose(tc, array_type.st, info),
        .library => c.MVM_repr_compose(tc, array_type, info),
    }
}

/// What happened to an array type before the compose under test.
const UsedBy = enum {
    /// Made and nothing else.
    nothing,
    /// An array of it was allocated (`MVM_repr_alloc_init`: the REPR's
    /// `allocate` slot).
    an_array,
    /// Its REPR data was read from serialized data (a NULL element type),
    /// by the side's `deserialize_repr_data`.
    a_read,
    /// Composed with a 64-bit integer type, then an array of it allocated.
    a_compose_to_int64_and_an_array,
};

/// What the type is composed with.
const ElementOf = enum {
    /// P6int types composed to 8 and to 4 bits, a P6num type composed to 32.
    int8,
    int4,
    num32,
    /// A P6int type that nothing has composed (64 bits).
    uncomposed_int,
    /// A new P6str type.
    str,
    /// An object type (BOOTHash): object slots.
    object,
    /// An `array` entry without a `type`.
    no_type,
};

/// What an `composeInUseInChild` child reports when it exits.
var in_use_array_st: ?*c.MVMSTable = null;
var in_use_element_type: ?*Object = null;

/// `in use: slot_type=T elem_size=S elem_type=<none|the element type|another
/// type> array_used=U element_used=<U|null>`: the array type's REPR data and
/// used byte, and the used byte of the element type the compose named.
fn reportInUse() callconv(.c) void {
    const array_st = in_use_array_st orelse return;
    const repr_data: *const c.MVMArrayREPRData = @ptrCast(@alignCast(array_st.REPR_data.?));
    const held_element_type: ?*Object = repr_data.elem_type;
    const element_text = if (held_element_type == null) "none" else if (held_element_type == in_use_element_type) "the element type" else "another type";
    const element_used: ?u8 = if (in_use_element_type) |element_type| element_type.st.*.type_has_been_used else null;
    var report_buffer: [256]u8 = undefined;
    say(std.fmt.bufPrint(&report_buffer, "in use: slot_type={d} elem_size={d} elem_type={s} array_used={d} element_used={?d}\n", .{ repr_data.slot_type, repr_data.elem_size, element_text, array_st.type_has_been_used, element_used }) catch unreachable);
}

/// In a child: a new array type, with the debug name `name` when given,
/// brought into the state `used_by` and then composed on `side` with
/// `element`. The exit report is `reportInUse`'s.
fn composeInUseInChild(tc: *c.MVMThreadContext, side: Side, used_by: UsedBy, name: ?[*:0]const u8, element: ElementOf) void {
    // Everything is made in gen2, so that no collection moves it.
    c.MVM_gc_allocate_gen2_default_set(tc);
    const consts = tc.instance.*.str_consts;
    const array_repr = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray);
    const array_type = newArrayType(tc);
    if (name) |debug_name|
        c.MVM_6model_set_debug_name(tc, array_type, c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, debug_name));
    switch (used_by) {
        .nothing => {},
        .an_array => _ = c.MVM_repr_alloc_init(tc, array_type),
        .a_read => {
            // The deserializer reads into an STable that has no REPR data.
            array_repr.*.gc_free_repr_data.?(tc, array_type.st);
            array_type.st.*.REPR_data = null;
            readReprData(tc, side, array_type.st, &null_reference, null);
        },
        .a_compose_to_int64_and_an_array => {
            c.MVM_repr_compose(tc, array_type, arrayInfo(tc, nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 64, false)));
            _ = c.MVM_repr_alloc_init(tc, array_type);
        },
    }
    const element_type: ?*Object = switch (element) {
        .int8 => nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 8, false),
        .int4 => nativeType(tc, c.MVM_REPR_ID_P6int, consts.integer, 4, false),
        .num32 => nativeType(tc, c.MVM_REPR_ID_P6num, consts.float_str, 32, false),
        .uncomposed_int => uncomposedIntType(tc),
        .str => c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6str).*.type_object_for.?(tc, null),
        .object => tc.instance.*.boot_types.BOOTHash,
        .no_type => null,
    };
    const info = arrayInfo(tc, element_type);
    in_use_array_st = array_type.st;
    in_use_element_type = element_type;
    _ = atexit(&reportInUse);
    composeOn(tc, side, array_type, info);
}

/// The text of `reportInUse` after "in use: ".
fn inUseState(comptime slot_type: u8, comptime elem_size: usize, comptime elem_type: []const u8, comptime array_used: u8, comptime element_used: ?u8) []const u8 {
    return std.fmt.comptimePrint("in use: slot_type={d} elem_size={d} elem_type={s} array_used={d} element_used={?d}\n", .{ slot_type, elem_size, elem_type, array_used, element_used });
}

test "a first compose of an array type in use to another element kind is refused" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;

    // The text of this refusal (the spec's amendment of 2026-12-07 aligned
    // it with P6int's and P6num's for a type in use; until then it was
    // "already has instances and cannot be composed ..."). The older
    // refusal of a type that has an element type keeps its text.
    const refusal_of_anonymous = "MVMArray: Type <anon> is already in use and cannot be composed with another element kind";
    const refusal_of_named = "MVMArray: Type InUse is already in use and cannot be composed with another element kind";
    // What a refused compose leaves: the object array type the type was,
    // used, and the element type it named not marked.
    const object_array_in_use = inUseState(c.MVM_ARRAY_OBJ, 8, "none", 1, 0);
    const Row = struct { used_by: UsedBy, name: ?[*:0]const u8 = null, element: ElementOf, refusal: ?[]const u8, state: []const u8 };
    const rows = [_]Row{
        // A type that nothing has used composes to any kind. The compose
        // does not use it; it marks the element type its kind was taken
        // from, and not an object type, which gives object slots.
        .{ .used_by = .nothing, .element = .int8, .refusal = null, .state = inUseState(c.MVM_ARRAY_I8, 1, "the element type", 0, 1) },
        .{ .used_by = .nothing, .element = .uncomposed_int, .refusal = null, .state = inUseState(c.MVM_ARRAY_I64, 8, "the element type", 0, 1) },
        .{ .used_by = .nothing, .element = .num32, .refusal = null, .state = inUseState(c.MVM_ARRAY_N32, 4, "the element type", 0, 1) },
        .{ .used_by = .nothing, .element = .str, .refusal = null, .state = inUseState(c.MVM_ARRAY_STR, 8, "the element type", 0, 1) },
        .{ .used_by = .nothing, .element = .object, .refusal = null, .state = inUseState(c.MVM_ARRAY_OBJ, 8, "the element type", 0, 0) },
        // A type that has an array: refused for every kind but the object
        // kind, with the type's name, and nothing is changed or marked.
        .{ .used_by = .an_array, .element = .int8, .refusal = refusal_of_anonymous, .state = object_array_in_use },
        .{ .used_by = .an_array, .name = "InUse", .element = .num32, .refusal = refusal_of_named, .state = object_array_in_use },
        .{ .used_by = .an_array, .element = .str, .refusal = refusal_of_anonymous, .state = object_array_in_use },
        .{ .used_by = .an_array, .element = .uncomposed_int, .refusal = refusal_of_anonymous, .state = object_array_in_use },
        // An element type narrower than 8 bits is refused for its width
        // first, as on a type that is not in use.
        .{ .used_by = .an_array, .element = .int4, .refusal = "MVMArray: Cannot compose an array of 4-bit integers, element types need at least 8 bits", .state = object_array_in_use },
        // A compose to an object array, and one that names no type, are
        // accepted.
        .{ .used_by = .an_array, .element = .object, .refusal = null, .state = inUseState(c.MVM_ARRAY_OBJ, 8, "the element type", 1, 0) },
        .{ .used_by = .an_array, .element = .no_type, .refusal = null, .state = inUseState(c.MVM_ARRAY_OBJ, 8, "none", 1, null) },
        // A type that was read from serialized data counts as used.
        .{ .used_by = .a_read, .element = .int8, .refusal = refusal_of_anonymous, .state = object_array_in_use },
        .{ .used_by = .a_read, .element = .object, .refusal = null, .state = inUseState(c.MVM_ARRAY_OBJ, 8, "the element type", 1, 0) },
        // A type that already has an element type follows the older rule:
        // another type of the same kind replaces it (and is marked), another
        // kind has the older message.
        .{ .used_by = .a_compose_to_int64_and_an_array, .element = .uncomposed_int, .refusal = null, .state = inUseState(c.MVM_ARRAY_I64, 8, "the element type", 1, 1) },
        .{ .used_by = .a_compose_to_int64_and_an_array, .element = .int8, .refusal = "MVMArray: Type <anon> is already composed with another element kind", .state = inUseState(c.MVM_ARRAY_I64, 8, "another type", 1, 0) },
    };
    // Every row is run on both sides, also after one has failed, so that a
    // run says which rows do not hold.
    var failed_row_count: usize = 0;
    for (rows, 0..) |row, row_index| {
        for (both_sides) |side| {
            expectComposeInUseRow(tc, side, row.used_by, row.name, row.element, row.refusal, row.state) catch |failure| {
                std.debug.print("row {d}, {t}: {s}\n", .{ row_index, side, @errorName(failure) });
                failed_row_count += 1;
            };
        }
    }
    try expectEqual(@as(usize, 0), failed_row_count);
}

/// One row of the test above: an array type in the state `used_by` composed
/// on `side` with `element`; the compose throws `refusal`, or returns when
/// it is null, and leaves the type in `state`.
fn expectComposeInUseRow(tc: *c.MVMThreadContext, side: Side, used_by: UsedBy, name: ?[*:0]const u8, element: ElementOf, refusal: ?[]const u8, state: []const u8) !void {
    const result = try childThrow(composeInUseInChild, .{ tc, side, used_by, name, element }, null, 0);
    if (refusal) |refusal_text| {
        try expectThrew(&result, refusal_text, null);
    } else {
        try result.expectHas("returned\n");
        try expectEqual(@as(?u8, 0), result.exit_code);
    }
    try result.expectHas(state);
}

test "an array type's used byte is set where an array is allocated and where the type is read; an element type's where an array type takes its kind from it" {
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const boot_types = &vm.instance.boot_types;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const array_repr = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_VMArray);

    // A new type is not used, and a compose does not use it.
    const array_type = newArrayType(tc);
    try expectEqual(@as(u8, 0), array_type.st.*.type_has_been_used);
    c.MVM_repr_compose(tc, array_type, arrayInfo(tc, null));
    try expectEqual(@as(u8, 0), array_type.st.*.type_has_been_used);
    // An allocation through the REPR's slot uses it.
    _ = c.MVM_repr_alloc_init(tc, array_type);
    try expectEqual(@as(u8, 1), array_type.st.*.type_has_been_used);
    // On a stub STable too (no REPR data yet: the deserializer allocates
    // the objects of a file before it reads their type's REPR data). The
    // stub is a variable here, marked as old so that the object's reference
    // to it meets no write barrier.
    var stub_st = std.mem.zeroes(c.MVMSTable);
    stub_st.header.flags2 = c.MVM_CF_SECOND_GEN;
    stub_st.REPR = array_repr;
    stub_st.size = @sizeOf(c.MVMArray);
    _ = array_repr.*.allocate.?(tc, &stub_st);
    try expectEqual(@as(u8, 1), stub_st.type_has_been_used);
    try expect(stub_st.REPR_data == null);

    for (both_sides) |side| {
        errdefer std.debug.print("{t}\n", .{side});
        // REPR data that was read: the type is used, an object array type
        // when no element type was written.
        var read_st = std.mem.zeroes(c.MVMSTable);
        readReprData(tc, side, &read_st, &null_reference, null);
        defer array_repr.*.gc_free_repr_data.?(tc, &read_st);
        try expectEqual(@as(u8, 1), read_st.type_has_been_used);
        const read_repr_data: *const c.MVMArrayREPRData = @ptrCast(@alignCast(read_st.REPR_data.?));
        try expectEqual(@as(u8, c.MVM_ARRAY_OBJ), read_repr_data.slot_type);
        try expect(read_repr_data.elem_type == null);

        // An element type that was read, here one that is alive in the
        // reader's process and that nothing has composed or used (object 0
        // of the reader's own context): the array type takes the int64
        // kind from it and marks it.
        const context: *c.MVMSerializationContext = @ptrCast(c.MVM_sc_create(tc, c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, if (side == .zig) "vmarray test context, zig" else "vmarray test context, library")));
        const read_element_type = uncomposedIntType(tc);
        c.MVM_sc_set_object(tc, context, 0, read_element_type);
        try expectEqual(@as(u8, 0), read_element_type.st.*.type_has_been_used);
        var typed_st = std.mem.zeroes(c.MVMSTable);
        readReprData(tc, side, &typed_st, &reference_to_object_0, context);
        defer array_repr.*.gc_free_repr_data.?(tc, &typed_st);
        const typed_repr_data: *const c.MVMArrayREPRData = @ptrCast(@alignCast(typed_st.REPR_data.?));
        try expectEqual(@as(u8, c.MVM_ARRAY_I64), typed_repr_data.slot_type);
        try expect(typed_repr_data.elem_type == read_element_type);
        try expectEqual(@as(u8, 1), typed_st.type_has_been_used);
        try expectEqual(@as(u8, 1), read_element_type.st.*.type_has_been_used);

        // A compose marks the element type the kind is taken from, and does
        // not use the array type.
        const composed_type = newArrayType(tc);
        const composed_element_type = uncomposedIntType(tc);
        composeOn(tc, side, composed_type, arrayInfo(tc, composed_element_type));
        try expectEqual(@as(u8, c.MVM_ARRAY_I64), reprData(composed_type).slot_type);
        try expectEqual(@as(u8, 1), composed_element_type.st.*.type_has_been_used);
        try expectEqual(@as(u8, 0), composed_type.st.*.type_has_been_used);
        // An element type that gives object slots is not marked: nothing is
        // laid out from it. Here it is an array type, which could then not
        // be composed to another kind although it has no array.
        const outer_type = newArrayType(tc);
        const inner_type = newArrayType(tc);
        composeOn(tc, side, outer_type, arrayInfo(tc, inner_type));
        try expectEqual(@as(u8, c.MVM_ARRAY_OBJ), reprData(outer_type).slot_type);
        try expect(reprData(outer_type).elem_type == inner_type);
        try expectEqual(@as(u8, 0), inner_type.st.*.type_has_been_used);
    }

    // The three boot array types the deserializer allocates with the
    // collector's function directly (serialization.c read_array_var,
    // read_array_int, read_array_str), without the mark of the slot. That
    // stays right: BOOTArray, which has no element type, is used from the
    // VM's start (bootstrap.c makes arrays of it through the slot), and
    // BOOTIntArray and BOOTStrArray have an element type from the VM's
    // start, so the older rule refuses them another kind.
    try expectEqual(@as(u8, 1), boot_types.BOOTArray.*.st.*.type_has_been_used);
    try expect(reprData(boot_types.BOOTArray).elem_type == null);
    try expect(reprData(boot_types.BOOTIntArray).elem_type != null);
    try expect(reprData(boot_types.BOOTStrArray).elem_type != null);
}

/// `write_buf` of `bytes` at element `offset`, through the library's table
/// (`through_library`: the C array where the selection leaves VMArray out,
/// as -Dzig-reprs=false does) or `E`.
fn writeBufVia(through_library: bool, tc: *c.MVMThreadContext, array: A, bytes: []u8, offset: i64) void {
    const write_buf = if (through_library) array.st().*.REPR.*.pos_funcs.write_buf.? else &E.writeBuf;
    write_buf(tc, array.st(), array.o, array.body(), bytes.ptr, offset, bytes.len);
}

test "write_buf grows by whole elements" {
    // ob-repro/OB8-write-buf-growth.nqp, OB8-write-uint64.raku: the growth
    // was to offset + count elements, count being bytes; now to offset +
    // ceil(count / elem_size). The throws of #2077 and #2080 are the test
    // "read_buf and write_buf compare the offset with elems first".
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var source_bytes: [9]u8 = undefined;
    for (&source_bytes, 0..) |*source_byte, byte_index| source_byte.* = @intCast(0xa1 + byte_index);
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        const elem_size = kind_info.elem_size;
        if (comptime !kind_info.holds_refs and elem_size >= 2) {
            for ([_]bool{ false, true }) |through_library| {
                for (1..10) |count| {
                    // elems - 1, elems and elems + 2 on three elements.
                    for ([_]u64{ 2, 3, 5 }) |offset| {
                        var array = filled(&vm, kind, &.{ 0, 1, 2 });
                        const array_root = moar.root(tc, &array.o);
                        defer array_root.pop(tc);
                        const old_elems = array.elems();
                        const old_byte_count = old_elems * elem_size;
                        var old_bytes: [3 * 8]u8 = undefined;
                        @memcpy(old_bytes[0..old_byte_count], std.mem.sliceAsBytes(kinds.slots(kind, array.body())[0..old_elems]));
                        writeBufVia(through_library, tc, array, source_bytes[0..count], @intCast(offset));
                        const written_elems = (count + elem_size - 1) / elem_size;
                        const expected_elems = @max(old_elems, offset + written_elems);
                        expectEqual(expected_elems, array.elems()) catch |err| {
                            std.debug.print("kind {s}, library {}, count {d}, offset {d}\n", .{ @tagName(kind), through_library, count, offset });
                            return err;
                        };
                        const new_bytes = std.mem.sliceAsBytes(kinds.slots(kind, array.body())[0..array.elems()]);
                        const write_start = offset * elem_size;
                        const write_end = write_start + count;
                        try std.testing.expectEqualSlices(u8, source_bytes[0..count], new_bytes[write_start..write_end]);
                        // The old elements' bytes around the write are kept.
                        const kept_before = @min(write_start, old_byte_count);
                        try std.testing.expectEqualSlices(u8, old_bytes[0..kept_before], new_bytes[0..kept_before]);
                        if (write_end < old_byte_count)
                            try std.testing.expectEqualSlices(u8, old_bytes[write_end..old_byte_count], new_bytes[write_end..old_byte_count]);
                        // Every new byte not written is zero: the gap before
                        // the offset and the rest of the last element.
                        if (old_byte_count < write_start) try expectZeroBytes(new_bytes[old_byte_count..write_start]);
                        try expectZeroBytes(new_bytes[@max(write_end, old_byte_count)..]);
                    }
                }
            }
        }
    }
}

fn readBufThrough(tc: *c.MVMThreadContext, array: A, through_library: bool) void {
    const read_buf = if (through_library) array.st().*.REPR.*.pos_funcs.read_buf.? else &E.readBuf;
    _ = read_buf(tc, array.st(), array.o, array.body(), 0, 8);
}

fn writeBufThrough(tc: *c.MVMThreadContext, array: A, through_library: bool) void {
    var bytes: [8]u8 = @splat(0x63);
    writeBufVia(through_library, tc, array, &bytes, 0);
}

test "read_buf and write_buf name integer or num" {
    // ob-repro/OB16-num-buf-message.nqp: the nums are accepted, and the
    // message said "requires an integer type" (VMArray.c write_buf and
    // read_buf). OBJ and STR are the kinds refused.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var state_buffer: [512]u8 = undefined;
    inline for (.{ Kind.obj, Kind.str }) |kind| {
        var array = filled(&vm, kind, &.{ 0, 1 });
        const array_root = moar.root(tc, &array.o);
        defer array_root.pop(tc);
        for ([_]bool{ false, true }) |through_library| {
            const write_result = try childThrow(writeBufThrough, .{ tc, array, through_library }, array.body(), kinds.info(kind).elem_size);
            try expectThrew(&write_result, "MVMArray: write_buf requires an integer or num type", stateOf(&state_buffer, array, kind));
            const read_result = try childThrow(readBufThrough, .{ tc, array, through_library }, array.body(), kinds.info(kind).elem_size);
            try expectThrew(&read_result, "MVMArray: read_buf requires an integer or num type", stateOf(&state_buffer, array, kind));
        }
    }
}

/// A reader over one serialized element count, written by the library's
/// `MVM_serialization_write_int` (the varint `deserialize` reads the count
/// from) and set up as serialization.c sets one up for an object body
/// (serialization_support.zig's `OneBuffer`). Not movable once `init` has
/// pointed the reader at its own fields.
const CountReader = struct {
    bytes: [16]u8,
    read_buffer: [*c]u8,
    read_offset: c.MVMint32,
    read_end: [*c]u8,
    reader: c.MVMSerializationReader,

    fn init(count_reader: *CountReader, tc: *c.MVMThreadContext, count: u64) void {
        // Room for the 9-byte form, so the writer never reallocates.
        var write_buffer: [*c]u8 = &count_reader.bytes;
        var write_offset: c.MVMuint32 = 0;
        var write_limit: c.MVMuint32 = count_reader.bytes.len;
        var writer = std.mem.zeroes(c.MVMSerializationWriter);
        writer.cur_write_buffer = &write_buffer;
        writer.cur_write_offset = &write_offset;
        writer.cur_write_limit = &write_limit;
        c.MVM_serialization_write_int(tc, &writer, @bitCast(count));
        count_reader.read_buffer = &count_reader.bytes;
        count_reader.read_offset = 0;
        count_reader.read_end = count_reader.read_buffer + write_offset;
        count_reader.reader = std.mem.zeroes(c.MVMSerializationReader);
        count_reader.reader.cur_read_buffer = &count_reader.read_buffer;
        count_reader.reader.cur_read_offset = &count_reader.read_offset;
        count_reader.reader.cur_read_end = &count_reader.read_end;
    }
};

fn deserializeCount(tc: *c.MVMThreadContext, array: A, count: u64, through_library: bool) void {
    var count_reader: CountReader = undefined;
    count_reader.init(tc, count);
    const deserialize = if (through_library) array.st().*.REPR.*.deserialize.? else &zig_serial.deserialize;
    deserialize(tc, array.st(), array.o, array.body(), &count_reader.reader);
}

test "deserialize refuses a size it cannot allocate" {
    // ob-repro/OB18-deserialize-size.nqp: the count was not checked, and
    // count * elem_size could wrap to a small block that the element loop
    // then wrote past. Now refused before anything is allocated or stored,
    // with set_size_internal's message, where set_size_internal refuses the
    // size: over its limit (2 ** 60 elements of 8 bytes, 2 ** 61 of 4,
    // 2 ** 62 of 2, 2 ** 63 of 1), which also covers every count whose byte
    // count would wrap.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    var message_buffer: [96]u8 = undefined;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        const elem_size: u64 = kind_info.elem_size;
        const elem_addr_bits: u7 = switch (elem_size) {
            8 => 4,
            4 => 3,
            2 => 2,
            else => 1,
        };
        const slot_budget = @as(u64, 1) << @intCast(64 - elem_addr_bits);
        // 2 ** 64 / elem_size + 1: the first count whose byte count wraps
        // (none for 1-byte elements).
        const first_wrapping: ?u64 = if (elem_size == 1) null else (@as(u64, 1) << @intCast(64 - @ctz(elem_size))) + 1;
        // 2 ** 63 is the limit itself for 1-byte elements (below).
        const at_two_to_63: ?u64 = if (elem_size == 1) null else @as(u64, 1) << 63;
        const counts = [_]?u64{ at_two_to_63, std.math.maxInt(u64), first_wrapping, slot_budget + 1 };
        for (counts) |maybe_count| {
            const count = maybe_count orelse continue;
            for ([_]bool{ false, true }) |through_library| {
                var array = vm.new(kind);
                const array_root = moar.root(tc, &array.o);
                defer array_root.pop(tc);
                const result = try childThrow(deserializeCount, .{ tc, array, count, through_library }, array.body(), elem_size);
                expectThrew(&result, try std.fmt.bufPrint(&message_buffer, "Unable to allocate an array of {d} elements", .{count}), "elems=0 start=0 ssize=0 bytes=null") catch |err| {
                    std.debug.print("kind {s}, library {}, count {d}\n", .{ @tagName(kind), through_library, count });
                    return err;
                };
            }
        }
        // 2 ** 63 one-byte elements is within the limit (set_size_internal
        // would try to allocate it too), so the allocation itself fails:
        // the allocator's panic, not a heap overflow.
        if (elem_size == 1) {
            for ([_]bool{ false, true }) |through_library| {
                var array = vm.new(kind);
                const array_root = moar.root(tc, &array.o);
                defer array_root.pop(tc);
                const result = try childThrow(deserializeCount, .{ tc, array, slot_budget, through_library }, array.body(), elem_size);
                try result.expectHas("Memory allocation failed; could not allocate 9223372036854775808 bytes");
                try expectEqual(@as(?u8, 1), result.exit_code);
            }
        }
    }
}

fn popOrShiftVia(through_library: bool, comptime operation: enum { pop, shift }, tc: *c.MVMThreadContext, array: A) Reg {
    const pos_funcs = array.st().*.REPR.*.pos_funcs;
    const take = switch (operation) {
        .pop => if (through_library) pos_funcs.pop.? else &E.pop,
        .shift => if (through_library) pos_funcs.shift.? else &E.shift,
    };
    var taken: Reg = undefined;
    take(tc, array.st(), array.o, array.body(), &taken, c.MVM_reg_obj);
    return taken;
}

test "pop and shift return VMNull for a hole" {
    // ob-repro/OB19-holes.nqp, OB19-hole-to-sub.nqp: a hole (a NULL slot of
    // an object array, made by setelems growth) read as VMNull through
    // at_pos but came back NULL from pop and shift. Also checked: the
    // result stored into a gen2 array, then collections (run under
    // -Dgc-debug=1 too).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const vm_null = vm.instance.VMNull;
    var stored_into = vm.newGen2(.obj);
    const stored_into_root = moar.root(tc, &stored_into.o);
    defer stored_into_root.pop(tc);
    for ([_]bool{ false, true }) |holey_in_gen2| {
        for ([_]bool{ false, true }) |through_library| {
            var holey = if (holey_in_gen2) vm.newGen2(.obj) else vm.new(.obj);
            const holey_root = moar.root(tc, &holey.o);
            defer holey_root.pop(tc);
            try expectEqual(holey_in_gen2, holey.o.?.header.flags2 & c.MVM_CF_SECOND_GEN != 0);
            setElemsTo(tc, holey, 4);
            // The holes are NULL slots, and at_pos reads them as VMNull.
            for (kinds.slots(.obj, holey.body())[0..4]) |slot| try expect(slot == null);
            try expectEqual(vm_null, holey.at(tc, .obj, 3).o);
            const popped = popOrShiftVia(through_library, .pop, tc, holey);
            const shifted = popOrShiftVia(through_library, .shift, tc, holey);
            try expectEqual(vm_null, popped.o);
            try expectEqual(vm_null, shifted.o);
            try expectEqual(@as(u64, 2), holey.elems());
            stored_into.push(tc, .obj, popped);
            stored_into.push(tc, .obj, shifted);
        }
    }
    c.MVM_gc_enter_from_allocator(tc);
    c.MVM_gc_enter_from_allocator(tc);
    // A full run as well where the build can force one (collect_test.zig).
    if (comptime @hasField(c.MVMInstance, "gc_debug_rss_override")) {
        @atomicStore(c.AO_t, &vm.instance.gc_promoted_bytes_since_last_full, c.MVM_GC_GEN2_THRESHOLD_MINIMUM, .seq_cst);
        vm.instance.gc_debug_rss_override = 1;
        c.MVM_gc_enter_from_allocator(tc);
        vm.instance.gc_debug_rss_override = 0;
        try expect(vm.instance.gc_full_collect != 0);
    }
    try expectEqual(@as(u64, 8), stored_into.elems());
    for (kinds.slots(.obj, stored_into.body())[0..8]) |slot| try expectEqual(vm_null, slot);
}

test "write_buf into spare room of an adopted buffer" {
    // A buffer adopted from outside (nqp::encode and the
    // other sites of traces/llm/bench/va-adoption-audit.md) whose room past
    // elems was never written; a write_buf past the end with a byte count
    // that is not a multiple of the element size grows within that room,
    // and the spare bytes of the last element must read as zero (area Z).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (.{ Kind.u16, Kind.u32, Kind.i64, Kind.n32 }) |kind| {
        const elem_size = kinds.info(kind).elem_size;
        for ([_]bool{ false, true }) |through_library| {
            var adopted = vm.new(kind);
            const adopted_root = moar.root(tc, &adopted.o);
            defer adopted_root.pop(tc);
            // Three elements in a buffer of eight slots whose spare room
            // holds garbage, as an adopting site leaves it.
            const adopted_slots: [*]u8 = @ptrCast(c.MVM_malloc(8 * elem_size));
            @memset(adopted_slots[0 .. 8 * elem_size], 0xaa);
            @memset(adopted_slots[0 .. 3 * elem_size], 0x11);
            adopted.body().slots.any = adopted_slots;
            adopted.body().ssize = 8;
            adopted.body().elems = 3;
            var one_byte = [_]u8{0x5c};
            writeBufVia(through_library, tc, adopted, &one_byte, 3);
            try expectEqual(@as(u64, 4), adopted.elems());
            try expectEqual(@as(u8, 0x5c), adopted_slots[3 * elem_size]);
            try expectZeroBytes(adopted_slots[3 * elem_size + 1 .. 4 * elem_size]);
        }
    }
}

/// `set_elems` through the library's table (`through_library`: the C array
/// where the selection leaves VMArray out, as -Dzig-reprs=false does) or
/// `E`.
fn setElemsVia(through_library: bool, tc: *c.MVMThreadContext, array: A, size: u64) void {
    const set_elems = if (through_library) array.st().*.REPR.*.pos_funcs.set_elems.? else &E.setElems;
    set_elems(tc, array.st(), array.o, array.body(), size);
}

test "growth within storage zeroes the exposed slots" {
    // ob-repro/OB4-adopted-setelems.nqp and Z-splice-clear-setelems.nqp:
    // growth that stays within ssize only set elems, so slots past the old
    // window holding bytes never written for this array (an adopted buffer's
    // spare room, elements a splice at offset 0 dropped) came back. Each case
    // starts from three elements in eight slots (`filled`), sets the window
    // (start > 0 as a shift leaves it: the slot before start keeps its
    // element) and fills every slot past the window with non-zero bytes:
    // - start 0, elems 3, grow to 6: slots 3-5 exposed, 6-7 kept;
    // - start 1, elems 2, grow to 5: start + 5 <= ssize, no move; slots 3-5
    //   exposed, 6-7 kept;
    // - start 1, elems 2, grow to 8: start + 8 > ssize, so the elements move
    //   to start 0 first; slot 2 was the old window's (the move zeroes it),
    //   3-7 are exposed;
    // - start 1, elems 2, grow to 9 (fix round 1): the move, then a
    //   reallocation to 16 slots; slots 2-15 must be zero (the reallocation
    //   used to zero only from the old ssize, so 3-7 kept their bytes).
    // Slots are absolute indices (start included).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    const GrowthCase = struct {
        start: u64,
        elems: u64,
        grow_to: u64,
        start_after: u64,
        first_zero_slot: u64,
        end_zero_slot: u64,
        ssize_after: u64,
    };
    const growth_cases = [_]GrowthCase{
        .{ .start = 0, .elems = 3, .grow_to = 6, .start_after = 0, .first_zero_slot = 3, .end_zero_slot = 6, .ssize_after = 8 },
        .{ .start = 1, .elems = 2, .grow_to = 5, .start_after = 1, .first_zero_slot = 3, .end_zero_slot = 6, .ssize_after = 8 },
        .{ .start = 1, .elems = 2, .grow_to = 8, .start_after = 0, .first_zero_slot = 2, .end_zero_slot = 8, .ssize_after = 8 },
        .{ .start = 1, .elems = 2, .grow_to = 9, .start_after = 0, .first_zero_slot = 2, .end_zero_slot = 16, .ssize_after = 16 },
    };
    const slot_count = 8;
    const garbage_byte = 0xa5;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        const elem_size = kind_info.elem_size;
        for ([_]bool{ false, true }) |through_library| {
            for (growth_cases) |growth_case| {
                var array = filled(&vm, kind, &.{ 0, 1, 2 });
                const array_root = moar.root(tc, &array.o);
                defer array_root.pop(tc);
                const body = array.body();
                try expectEqual(@as(u64, slot_count), body.ssize);
                const slot_bytes: [*]u8 = @ptrCast(body.slots.any.?);
                const window_end = growth_case.start + growth_case.elems;
                var live_bytes_before: [3 * 8]u8 = undefined;
                const live_byte_count = growth_case.elems * elem_size;
                @memcpy(live_bytes_before[0..live_byte_count], slot_bytes[growth_case.start * elem_size ..][0..live_byte_count]);
                body.start = growth_case.start;
                body.elems = growth_case.elems;
                @memset(slot_bytes[window_end * elem_size .. slot_count * elem_size], garbage_byte);

                setElemsVia(through_library, tc, array, growth_case.grow_to);

                const elems_after = body.elems;
                const start_after = body.start;
                const ssize_after = body.ssize;
                // A reallocation may have moved the slots.
                const slot_bytes_after: [*]u8 = @ptrCast(body.slots.any.?);
                var live_bytes_after: [3 * 8]u8 = undefined;
                @memcpy(live_bytes_after[0..live_byte_count], slot_bytes_after[start_after * elem_size ..][0..live_byte_count]);
                const exposed_are_zero = ssize_after == growth_case.ssize_after and
                    std.mem.allEqual(u8, slot_bytes_after[growth_case.first_zero_slot * elem_size .. growth_case.end_zero_slot * elem_size], 0);
                const rest_is_kept = growth_case.end_zero_slot >= ssize_after or
                    std.mem.allEqual(u8, slot_bytes_after[growth_case.end_zero_slot * elem_size .. ssize_after * elem_size], garbage_byte);
                // Clear every slot before any check can return, so that no
                // garbage pointer of an OBJ or STR array is left to be seen.
                @memset(slot_bytes_after[0 .. ssize_after * elem_size], 0);
                body.start = 0;
                body.elems = 0;

                expectEqual(growth_case.grow_to, elems_after) catch |err| {
                    std.debug.print("kind {s}, library {}, case {}\n", .{ @tagName(kind), through_library, growth_case });
                    return err;
                };
                try expectEqual(growth_case.ssize_after, ssize_after);
                try expectEqual(growth_case.start_after, start_after);
                try std.testing.expectEqualSlices(u8, live_bytes_before[0..live_byte_count], live_bytes_after[0..live_byte_count]);
                expect(exposed_are_zero) catch |err| {
                    std.debug.print("kind {s}, library {}, case {}: exposed slots not zero\n", .{ @tagName(kind), through_library, growth_case });
                    return err;
                };
                try expect(rest_is_kept);
            }
        }
    }
}

fn pushVia(through_library: bool, tc: *c.MVMThreadContext, array: A, comptime kind: Kind, value: Reg) void {
    const push = if (through_library) array.st().*.REPR.*.pos_funcs.push.? else &E.push;
    push(tc, array.st(), array.o, array.body(), value, kinds.info(kind).stack_reg_kinds[0]);
}

fn unshiftVia(through_library: bool, tc: *c.MVMThreadContext, array: A, comptime kind: Kind, value: Reg) void {
    const unshift = if (through_library) array.st().*.REPR.*.pos_funcs.unshift.? else &E.unshift;
    unshift(tc, array.st(), array.o, array.body(), value, kinds.info(kind).stack_reg_kinds[0]);
}

fn asliceVia(through_library: bool, tc: *c.MVMThreadContext, source: A, destination: A, first: i64, last: i64) void {
    const slice = if (through_library) source.st().*.REPR.*.pos_funcs.slice.? else &E.aslice;
    slice(tc, source.st(), source.o, source.body(), destination.o, first, last);
}

fn spliceVia(through_library: bool, tc: *c.MVMThreadContext, array: A, source: A, offset: i64, count: u64) void {
    const splice = if (through_library) array.st().*.REPR.*.pos_funcs.splice.? else &E.asplice;
    splice(tc, array.st(), array.o, array.body(), source.o, offset, count);
}

/// Fills the slots past the window (`start + elems` to `ssize`) with
/// non-zero bytes, as an adopted buffer's spare room can hold them.
fn dirtySpareRoom(array: A, elem_size: usize) void {
    const body = array.body();
    const slot_bytes: [*]u8 = @ptrCast(body.slots.any.?);
    @memset(slot_bytes[(body.start + body.elems) * elem_size .. body.ssize * elem_size], 0xa5);
}

/// Zeroes every slot, so that no garbage pointer of an OBJ or STR array is
/// left behind whatever a test's checks found.
fn clearAllSlots(array: A, elem_size: usize) void {
    const body = array.body();
    const slot_bytes: [*]u8 = @ptrCast(body.slots.any orelse return);
    @memset(slot_bytes[0 .. body.ssize * elem_size], 0);
}

fn expectHoles(vm: *Vm, array: A, comptime kind: Kind, first: u64, end: u64) !void {
    for (first..end) |index| try expectReg(kind, hole(vm, kind), array.at(vm.tc, kind, @intCast(index)));
}

test "push, unshift and aslice into dirty spare room leave no stale slot observable" {
    // Area Z, second mechanism: push and unshift grow through
    // set_size_internal_caller_writes / setSizeCallerWrites, which does not
    // zero what a growth within the storage exposes, because they write
    // every such slot themselves; aslice stays on the zeroing default. Each
    // case dirties the spare room past the window, runs the operation
    // within the storage (ssize unchanged), reads every element, then grows
    // with setelems over the rest of the storage and reads holes there.
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    inline for (kinds.kinds) |kind_info| {
        const kind = kind_info.kind;
        const elem_size = kind_info.elem_size;
        for ([_]bool{ false, true }) |through_library| {
            errdefer std.debug.print("kind {s}, library {}\n", .{ @tagName(kind), through_library });
            // push: three elements in eight slots, then a fourth.
            {
                var array = filled(&vm, kind, &.{ 0, 1, 2 });
                const array_root = moar.root(tc, &array.o);
                defer array_root.pop(tc);
                defer clearAllSlots(array, elem_size);
                dirtySpareRoom(array, elem_size);
                pushVia(through_library, tc, array, kind, sample(&vm, kind, 3));
                try expectEqual(@as(u64, 8), array.body().ssize);
                try expectSamples(&vm, array, kind, &.{ 0, 1, 2, 3 });
                setElemsVia(through_library, tc, array, 8);
                try expectHoles(&vm, array, kind, 4, 8);
            }
            // unshift at start 0: three elements in sixteen slots, so the
            // front room of eight fits (3 + 8 <= 16).
            {
                var array = filled(&vm, kind, &.{ 0, 1, 2 });
                const array_root = moar.root(tc, &array.o);
                defer array_root.pop(tc);
                defer clearAllSlots(array, elem_size);
                setElemsVia(through_library, tc, array, 16);
                setElemsVia(through_library, tc, array, 3);
                try expectEqual(@as(u64, 16), array.body().ssize);
                dirtySpareRoom(array, elem_size);
                unshiftVia(through_library, tc, array, kind, sample(&vm, kind, 3));
                try expectEqual(@as(u64, 16), array.body().ssize);
                try expectEqual(@as(u64, 7), array.body().start);
                try expectSamples(&vm, array, kind, &.{ 3, 0, 1, 2 });
                setElemsVia(through_library, tc, array, 9);
                try expectHoles(&vm, array, kind, 4, 9);
            }
            // aslice into a destination with one element in eight slots.
            {
                var source = filled(&vm, kind, &.{ 0, 1, 2 });
                const source_root = moar.root(tc, &source.o);
                defer source_root.pop(tc);
                var destination = filled(&vm, kind, &.{5});
                const destination_root = moar.root(tc, &destination.o);
                defer destination_root.pop(tc);
                defer clearAllSlots(destination, elem_size);
                dirtySpareRoom(destination, elem_size);
                asliceVia(through_library, tc, source, destination, 0, 1);
                try expectEqual(@as(u64, 8), destination.body().ssize);
                try expectSamples(&vm, destination, kind, &.{ 0, 1 });
                setElemsVia(through_library, tc, destination, 8);
                try expectHoles(&vm, destination, kind, 2, 8);
            }
        }
    }
}

test "OB21: a splice at offset 0 removing every element leaves nothing for growth to bring back" {
    // ob-repro/Z-splice-clear-setelems.nqp: asplice's offset-0 adjustment
    // sets start 0 and elems 0 without clearing the removed elements'
    // slots; a later setelems within the storage brought them back (for an
    // object array, pointers the collector no longer marks). Area Z's
    // zeroing growth covers it. The object array's elements are fresh
    // nursery objects, collected between the splice and the growth (and in
    // a full run where the build can force one, -Dgc-debug=1).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    for ([_]bool{ false, true }) |through_library| {
        errdefer std.debug.print("library {}\n", .{through_library});
        {
            var array = vm.new(.i64);
            const array_root = moar.root(tc, &array.o);
            defer array_root.pop(tc);
            var empty_source = vm.new(.i64);
            const empty_source_root = moar.root(tc, &empty_source.o);
            defer empty_source_root.pop(tc);
            for ([_]i64{ 11, 22, 33 }) |value| array.push(tc, .i64, .{ .i64 = value });
            spliceVia(through_library, tc, array, empty_source, 0, 3);
            try expectEqual(@as(u64, 0), array.elems());
            setElemsVia(through_library, tc, array, 3);
            try expectHoles(&vm, array, .i64, 0, 3);
        }
        {
            var array = vm.new(.obj);
            const array_root = moar.root(tc, &array.o);
            defer array_root.pop(tc);
            var empty_source = vm.new(.obj);
            const empty_source_root = moar.root(tc, &empty_source.o);
            defer empty_source_root.pop(tc);
            for (0..3) |_| {
                const element = vm.new(.obj);
                array.push(tc, .obj, .{ .o = element.o });
            }
            spliceVia(through_library, tc, array, empty_source, 0, 3);
            try expectEqual(@as(u64, 0), array.elems());
            c.MVM_gc_enter_from_allocator(tc);
            c.MVM_gc_enter_from_allocator(tc);
            if (comptime @hasField(c.MVMInstance, "gc_debug_rss_override")) {
                @atomicStore(c.AO_t, &vm.instance.gc_promoted_bytes_since_last_full, c.MVM_GC_GEN2_THRESHOLD_MINIMUM, .seq_cst);
                vm.instance.gc_debug_rss_override = 1;
                c.MVM_gc_enter_from_allocator(tc);
                vm.instance.gc_debug_rss_override = 0;
                try expect(vm.instance.gc_full_collect != 0);
            }
            setElemsVia(through_library, tc, array, 3);
            for (kinds.slots(.obj, array.body())[0..3]) |slot| try expect(slot == null);
            try expectHoles(&vm, array, .obj, 0, 3);
        }
    }
}

fn collectFully(vm: *Vm) !void {
    const tc = vm.tc;
    c.MVM_gc_enter_from_allocator(tc);
    c.MVM_gc_enter_from_allocator(tc);
    if (comptime @hasField(c.MVMInstance, "gc_debug_rss_override")) {
        @atomicStore(c.AO_t, &vm.instance.gc_promoted_bytes_since_last_full, c.MVM_GC_GEN2_THRESHOLD_MINIMUM, .seq_cst);
        vm.instance.gc_debug_rss_override = 1;
        c.MVM_gc_enter_from_allocator(tc);
        vm.instance.gc_debug_rss_override = 0;
        try expect(vm.instance.gc_full_collect != 0);
    }
}

fn shiftVia(through_library: bool, tc: *c.MVMThreadContext, array: A, comptime kind: Kind) void {
    const shift = if (through_library) array.st().*.REPR.*.pos_funcs.shift.? else &E.shift;
    var shifted: Reg = undefined;
    shift(tc, array.st(), array.o, array.body(), &shifted, kinds.info(kind).stack_reg_kinds[0]);
}

test "OB21 through a reallocation: a shift before the growth leaves nothing to bring back" {
    // ob-repro/Z-shift-realloc.nqp (Task 5 fix round 1, found in review):
    // splice every element away at offset 0, push one and shift it off
    // (start 1, elems 0, the removed elements still in slots 1-3), then
    // grow past ssize: the move to start 0 and the reallocation used to
    // zero only the old window's slot and the room from the old ssize, so
    // slots 1-3 became elements again. The object array's elements are fresh
    // nursery objects, collected before the growth (fully under -Dgc-debug=1).
    var vm: Vm = undefined;
    vm.boot();
    defer vm.deinit();
    const tc = vm.tc;
    for ([_]bool{ false, true }) |through_library| {
        errdefer std.debug.print("library {}\n", .{through_library});
        {
            var array = vm.new(.i64);
            const array_root = moar.root(tc, &array.o);
            defer array_root.pop(tc);
            var empty_source = vm.new(.i64);
            const empty_source_root = moar.root(tc, &empty_source.o);
            defer empty_source_root.pop(tc);
            for ([_]i64{ 11, 22, 33, 44 }) |value| array.push(tc, .i64, .{ .i64 = value });
            spliceVia(through_library, tc, array, empty_source, 0, 4);
            pushVia(through_library, tc, array, .i64, .{ .i64 = 5 });
            shiftVia(through_library, tc, array, .i64);
            try expectEqual(@as(u64, 1), array.body().start);
            try expectEqual(@as(u64, 8), array.body().ssize);
            setElemsVia(through_library, tc, array, 20);
            try expect(array.body().ssize > 8);
            try expectHoles(&vm, array, .i64, 0, 20);
        }
        {
            var array = vm.new(.obj);
            const array_root = moar.root(tc, &array.o);
            defer array_root.pop(tc);
            var empty_source = vm.new(.obj);
            const empty_source_root = moar.root(tc, &empty_source.o);
            defer empty_source_root.pop(tc);
            // Before the fix the growth exposes freed objects: never leave them.
            defer clearAllSlots(array, kinds.info(.obj).elem_size);
            for (0..4) |_| {
                const element = vm.new(.obj);
                array.push(tc, .obj, .{ .o = element.o });
            }
            spliceVia(through_library, tc, array, empty_source, 0, 4);
            pushVia(through_library, tc, array, .obj, .{ .o = vm.instance.VMNull });
            shiftVia(through_library, tc, array, .obj);
            try expectEqual(@as(u64, 1), array.body().start);
            try collectFully(&vm);
            setElemsVia(through_library, tc, array, 20);
            try expect(array.body().ssize > 8);
            for (kinds.slots(.obj, array.body())[0..20]) |slot| try expect(slot == null);
            try expectHoles(&vm, array, .obj, 0, 20);
        }
    }
}
