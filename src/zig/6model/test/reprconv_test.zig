//! Tests of the `MVM_repr_*` functions of src/6model/reprconv.c on a booted
//! VM, for two entries of Task 5 of "the other known bugs" (traces
//! llm/bench/kb-spesh.md):
//!
//! - OB23 and OB117: the positional and associative functions that
//!   JIT-compiled code calls for an op whose operand is not known to be
//!   concrete refuse a type object with the interpreter's text for the op
//!   ("<op> requires a concrete object (got a <type> type object
//!   instead)"), before they call the REPR, whose function reads the body
//!   of the object it is given. `MVM_repr_at_pos_o` and `MVM_repr_at_key_o`
//!   hand a type object back as null, as the interpreter's ops do.
//! - D9: `MVM_repr_box_uint` gives the int cache's object for 0 to 14, the
//!   same object `MVM_repr_box_int` gives for the value, and tests the value
//!   as unsigned (2**64-1 is not the cached -1).
//! - OB182 (the last wave): `MVM_coerce_u_s` (src/core/coerce.c), which the
//!   interpreter's, the JIT's and the specialiser's `coerce_us` call, gives
//!   the unsigned decimal form (2**64-1 is not "-1"), cached or not.
//!
//! and for OB222 of the P6opaque campaign (traces llm/bench/po-interlude.md
//! section 7): the integer atomics of a positional or multi-dimensional
//! reference (`MVM_nativeref_as_atomic_positional_i` and
//! `MVM_nativeref_as_atomic_multidim_i` of src/6model/reprs/NativeRef.c)
//! refuse an array type object with the same text, before they ask the
//! array's REPR for the element's address;
//!
//! and for OB223 (the same record, section 8): the positional functions
//! that take more than one index (`MVM_repr_at_pos_multidim_*`, `_2d_*`,
//! `_3d_*` and the three bind forms, behind `atposnd_*`, `atpos2d_*`,
//! `atpos3d_*`, `bindposnd_*`, `bindpos2d_*` and `bindpos3d_*`) refuse a
//! type object as the one-index functions do, and so do a read and a write
//! through a multi-dimensional reference, which call them;
//!
//! and for OB240 (traces llm/bench/po-evidence.md section 6.5):
//! `MVM_repr_elems` of a continuation throws the default function's
//! refusal. MVMContinuation.c's table had NULL for `elems`, and the call
//! was a jump to address 0.
//!
//! What throws runs in a forked child (`childRun` of p6int_test.zig).
//! reprconv.c is C in every `-Dzig-reprs` selection; the array type's REPR
//! is the Zig VMArray when the selection has it.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;

const childRun = int_test.childRun;
const childPrint = int_test.childPrint;

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

/// Each function OB23 (and OB117, `at_key_u`) puts the check into, by the
/// name of the interpreter's op that the message names.
const Checked = enum {
    atpos_i,
    atpos_n,
    atpos_s,
    atpos_u,
    bindpos_i,
    bindpos_n,
    bindpos_s,
    bindpos_o,
    bindpos_u,
    push_i,
    push_n,
    push_s,
    push_o,
    pop_i,
    pop_n,
    pop_s,
    pop_o,
    shift_i,
    shift_n,
    shift_s,
    shift_o,
    unshift_i,
    unshift_n,
    unshift_s,
    unshift_o,
    splice,
    setelemspos,
    existspos,
    elems,
    atkey_i,
    atkey_n,
    atkey_s,
    atkey_u,
    bindkey_i,
    bindkey_n,
    bindkey_s,
    bindkey_o,
    existskey,
    deletekey,

    /// The associative ones are given the BOOTHash type object, the others
    /// the BOOTIntArray one.
    fn isAssociative(checked: Checked) bool {
        return switch (checked) {
            .atkey_i, .atkey_n, .atkey_s, .atkey_u, .bindkey_i, .bindkey_n, .bindkey_s, .bindkey_o, .existskey, .deletekey => true,
            else => false,
        };
    }
};

/// In a child: the function of `checked` called on a type object.
fn callOnTypeObject(tc: *c.MVMThreadContext, checked: Checked) void {
    const boot_types = &tc.instance.*.boot_types;
    const type_object: *Object = if (checked.isAssociative()) boot_types.BOOTHash else boot_types.BOOTIntArray;
    const key = vmString(tc, "key");
    const value_string = vmString(tc, "value");
    const value_object = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 20);
    switch (checked) {
        .atpos_i => _ = c.MVM_repr_at_pos_i(tc, type_object, 0),
        .atpos_n => _ = c.MVM_repr_at_pos_n(tc, type_object, 0),
        .atpos_s => _ = c.MVM_repr_at_pos_s(tc, type_object, 0),
        .atpos_u => _ = c.MVM_repr_at_pos_u(tc, type_object, 0),
        .bindpos_i => c.MVM_repr_bind_pos_i(tc, type_object, 0, 1),
        .bindpos_n => c.MVM_repr_bind_pos_n(tc, type_object, 0, 1.5),
        .bindpos_s => c.MVM_repr_bind_pos_s(tc, type_object, 0, value_string),
        .bindpos_o => c.MVM_repr_bind_pos_o(tc, type_object, 0, value_object),
        .bindpos_u => c.MVM_repr_bind_pos_u(tc, type_object, 0, 1),
        .push_i => c.MVM_repr_push_i(tc, type_object, 1),
        .push_n => c.MVM_repr_push_n(tc, type_object, 1.5),
        .push_s => c.MVM_repr_push_s(tc, type_object, value_string),
        .push_o => c.MVM_repr_push_o(tc, type_object, value_object),
        .pop_i => _ = c.MVM_repr_pop_i(tc, type_object),
        .pop_n => _ = c.MVM_repr_pop_n(tc, type_object),
        .pop_s => _ = c.MVM_repr_pop_s(tc, type_object),
        .pop_o => _ = c.MVM_repr_pop_o(tc, type_object),
        .shift_i => _ = c.MVM_repr_shift_i(tc, type_object),
        .shift_n => _ = c.MVM_repr_shift_n(tc, type_object),
        .shift_s => _ = c.MVM_repr_shift_s(tc, type_object),
        .shift_o => _ = c.MVM_repr_shift_o(tc, type_object),
        .unshift_i => c.MVM_repr_unshift_i(tc, type_object, 1),
        .unshift_n => c.MVM_repr_unshift_n(tc, type_object, 1.5),
        .unshift_s => c.MVM_repr_unshift_s(tc, type_object, value_string),
        .unshift_o => c.MVM_repr_unshift_o(tc, type_object, value_object),
        .splice => c.MVM_repr_pos_splice(tc, type_object, c.MVM_repr_alloc_init(tc, boot_types.BOOTIntArray), 0, 0),
        .setelemspos => c.MVM_repr_pos_set_elems(tc, type_object, 4),
        .existspos => _ = c.MVM_repr_exists_pos(tc, type_object, 0),
        .elems => _ = c.MVM_repr_elems(tc, type_object),
        .atkey_i => _ = c.MVM_repr_at_key_i(tc, type_object, key),
        .atkey_n => _ = c.MVM_repr_at_key_n(tc, type_object, key),
        .atkey_s => _ = c.MVM_repr_at_key_s(tc, type_object, key),
        .atkey_u => _ = c.MVM_repr_at_key_u(tc, type_object, key),
        .bindkey_i => c.MVM_repr_bind_key_i(tc, type_object, key, 1),
        .bindkey_n => c.MVM_repr_bind_key_n(tc, type_object, key, 1.5),
        .bindkey_s => c.MVM_repr_bind_key_s(tc, type_object, key, value_string),
        .bindkey_o => c.MVM_repr_bind_key_o(tc, type_object, key, value_object),
        .existskey => _ = c.MVM_repr_exists_key(tc, type_object, key),
        .deletekey => c.MVM_repr_delete_key(tc, type_object, key),
    }
}

test "the positional and associative functions refuse a type object with the op's text" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var message_buffer: [256]u8 = undefined;
    for (std.enums.values(Checked)) |checked| {
        errdefer std.debug.print("function of {s}\n", .{@tagName(checked)});
        const type_name = if (checked.isAssociative()) "BOOTHash" else "BOOTIntArray";
        const message = std.fmt.bufPrint(&message_buffer, "{s} requires a concrete object (got a {s} type object instead)", .{ @tagName(checked), type_name }) catch unreachable;
        const result = try childRun(callOnTypeObject, .{ tc, checked });
        try result.expectThrew(message);
    }
}

test "at_pos_o and at_key_o hand a type object back as null" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const boot_types = &tc.instance.*.boot_types;

    try expectEqual(tc.instance.*.VMNull, c.MVM_repr_at_pos_o(tc, boot_types.BOOTArray, 0));
    try expectEqual(tc.instance.*.VMNull, c.MVM_repr_at_key_o(tc, boot_types.BOOTHash, vmString(tc, "key")));
}

// ---- the integer atomics of a reference to an array element -------------------------

/// How a native reference names its element: by one index, or by a list of
/// indices.
const ReferenceKind = enum { positional, multidim };

/// The REPR of the array a reference points into.
const ArrayRepr = enum { vmarray, multidim_array };

/// A new native integer reference type of `reference_kind`, composed as
/// `nqp::composetype` is given one. The caller has set the gen2 default.
fn integerReferenceType(tc: *c.MVMThreadContext, reference_kind: ReferenceKind) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const reference_type: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_NativeRef).*.type_object_for.?(tc, null);
    const reference_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, reference_info, str_consts.type, boot_types.BOOTInt);
    const kind_name = switch (reference_kind) {
        .positional => str_consts.positional,
        .multidim => str_consts.multidim,
    };
    c.MVM_repr_bind_key_o(tc, reference_info, str_consts.refkind, c.MVM_repr_box_str(tc, boot_types.BOOTStr, kind_name));
    const type_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, type_info, str_consts.nativeref, reference_info);
    c.MVM_repr_compose(tc, reference_type, type_info);
    return reference_type;
}

/// The type of the arrays of `array_repr`: the VM's integer array type, or
/// a new one-dimensional MultiDimArray type of 64-bit integers named
/// `Grid`. The caller has set the gen2 default.
fn integerArrayType(tc: *c.MVMThreadContext, array_repr: ArrayRepr) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    switch (array_repr) {
        .vmarray => return boot_types.BOOTIntArray,
        .multidim_array => {
            const grid_type: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_MultiDimArray).*.type_object_for.?(tc, null);
            c.MVM_6model_set_debug_name(tc, grid_type, vmString(tc, "Grid"));
            const array_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
            c.MVM_repr_bind_key_o(tc, array_info, str_consts.type, boot_types.BOOTInt);
            c.MVM_repr_bind_key_o(tc, array_info, str_consts.dimensions, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1));
            const type_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
            c.MVM_repr_bind_key_o(tc, type_info, str_consts.array, array_info);
            c.MVM_repr_compose(tc, grid_type, type_info);
            return grid_type;
        },
    }
}

/// What a child does through a reference: `MVM_6model_container_atomic_load_i`
/// (the op `atomicload_i`), or what the reference's container spec calls
/// for `decont_i` (`MVM_nativeref_read_positional_i` or `_multidim_i`) and
/// for `assign_i` (`MVM_nativeref_write_positional_i` or `_multidim_i`).
const ReferenceAccess = enum { atomic_load, read, write };

/// In a child: `access` through a reference of `reference_kind` to element
/// 1 of an array of `array_repr`. The array is one of three elements
/// holding 41 at index 1 when `concrete`, else a type object of the array
/// type, allocated in the nursery with a list right after it: a type
/// object is 24 bytes and has no body, so what the REPR's function reads
/// as one is the list's header. Prints whether the list is the type
/// object's neighbour, and when the access returns the value loaded or
/// read, or the element after a write of 7.
fn accessThroughReferenceInChild(tc: *c.MVMThreadContext, reference_kind: ReferenceKind, array_repr: ArrayRepr, concrete: bool, access: ReferenceAccess) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const reference_type = integerReferenceType(tc, reference_kind);
    const array_type = integerArrayType(tc, array_repr);
    const index_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTIntArray);
    c.MVM_repr_push_i(tc, index_list, 1);
    const dimension_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTIntArray);
    c.MVM_repr_push_i(tc, dimension_list, 3);
    c.MVM_gc_allocate_gen2_default_clear(tc);

    var array: *Object = undefined;
    if (concrete) {
        array = c.MVM_repr_alloc_init(tc, array_type);
        switch (array_repr) {
            .vmarray => c.MVM_repr_pos_set_elems(tc, array, 3),
            .multidim_array => c.MVM_repr_set_dimensions(tc, array, dimension_list),
        }
        c.MVM_repr_bind_pos_i(tc, array, 1, 41);
    } else {
        array = c.MVM_gc_allocate_type_object(tc, array_type.*.st);
        const neighbour: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        childPrint("the list right after the type object: {s}\n", .{if (@intFromPtr(neighbour) == @intFromPtr(array) + @sizeOf(c.MVMObject)) "yes" else "no"});
    }
    // In the nursery, after the array: the reference's pointers need no
    // barrier.
    const reference: *c.MVMNativeRef = @ptrCast(@alignCast(c.MVM_gc_allocate_object(tc, reference_type.*.st)));
    switch (reference_kind) {
        .positional => {
            reference.body.u.positional.obj = array;
            reference.body.u.positional.idx = 1;
        },
        .multidim => {
            reference.body.u.multidim.obj = array;
            reference.body.u.multidim.indices = index_list;
        },
    }
    const reference_object: *Object = @ptrCast(reference);
    switch (access) {
        .atomic_load => childPrint("loaded {d}\n", .{c.MVM_6model_container_atomic_load_i(tc, reference_object)}),
        .read => childPrint("read {d}\n", .{switch (reference_kind) {
            .positional => c.MVM_nativeref_read_positional_i(tc, reference_object),
            .multidim => c.MVM_nativeref_read_multidim_i(tc, reference_object),
        }}),
        .write => {
            switch (reference_kind) {
                .positional => c.MVM_nativeref_write_positional_i(tc, reference_object, 7),
                .multidim => c.MVM_nativeref_write_multidim_i(tc, reference_object, 7),
            }
            childPrint("wrote, the element is {d}\n", .{c.MVM_repr_at_pos_i(tc, array, 1)});
        },
    }
}

test "an integer atomic through a reference to an element of an array type object is refused" {
    // OB222 (the author's ruling R28): the two functions that turn a
    // positional or a multi-dimensional reference into the address of its
    // element gave the REPR's `pos_as_atomic` the body of whatever the
    // reference names, a type object too, which has none: VMArray read its
    // element count from the memory after the type object, MultiDimArray
    // its dimensions. They refuse a type object now, as a read through the
    // reference does (`MVM_repr_at_pos_i`'s text; the op of a read by a
    // list of indices is `atposnd_i`).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var message_buffer: [256]u8 = undefined;
    for (std.enums.values(ReferenceKind)) |reference_kind| {
        for (std.enums.values(ArrayRepr)) |array_repr| {
            errdefer std.debug.print("a {s} reference into a {s}\n", .{ @tagName(reference_kind), @tagName(array_repr) });
            const op_name = switch (reference_kind) {
                .positional => "atpos_i",
                .multidim => "atposnd_i",
            };
            const type_name = switch (array_repr) {
                .vmarray => "BOOTIntArray",
                .multidim_array => "Grid",
            };
            const message = std.fmt.bufPrint(&message_buffer, "{s} requires a concrete object (got a {s} type object instead)", .{ op_name, type_name }) catch unreachable;
            const refused = try childRun(accessThroughReferenceInChild, .{ tc, reference_kind, array_repr, false, .atomic_load });
            try refused.expectHas("the list right after the type object: yes\n");
            try refused.expectThrew(message);
            // An element of an array that exists is loaded, as before.
            const loaded = try childRun(accessThroughReferenceInChild, .{ tc, reference_kind, array_repr, true, .atomic_load });
            try loaded.expectReturned();
            try loaded.expectHas("loaded 41\n");
        }
    }
}

// ---- the positional functions that take more than one index -------------------------

/// Each function OB223 puts the check into, by the name of the
/// interpreter's op that the message names.
const CheckedMultiIndex = enum {
    atposnd_i,
    atposnd_u,
    atposnd_n,
    atposnd_s,
    atposnd_o,
    atpos2d_i,
    atpos2d_u,
    atpos2d_n,
    atpos2d_s,
    atpos2d_o,
    atpos3d_i,
    atpos3d_u,
    atpos3d_n,
    atpos3d_s,
    atpos3d_o,
    bindposnd_i,
    bindposnd_u,
    bindposnd_n,
    bindposnd_s,
    bindposnd_o,
    bindpos2d_i,
    bindpos2d_u,
    bindpos2d_n,
    bindpos2d_s,
    bindpos2d_o,
    bindpos3d_i,
    bindpos3d_u,
    bindpos3d_n,
    bindpos3d_s,
    bindpos3d_o,
};

/// In a child: the function of `checked` called on a type object of the
/// array type of `array_repr`, allocated in the nursery with a list right
/// after it (as `accessThroughReferenceInChild` does). The functions that
/// take a list of indices are given one index.
fn callMultiIndexOnTypeObject(tc: *c.MVMThreadContext, checked: CheckedMultiIndex, array_repr: ArrayRepr) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const array_type = integerArrayType(tc, array_repr);
    const index_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTIntArray);
    c.MVM_repr_push_i(tc, index_list, 0);
    const value_string = vmString(tc, "value");
    const value_object = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 20);
    c.MVM_gc_allocate_gen2_default_clear(tc);

    const type_object: *Object = c.MVM_gc_allocate_type_object(tc, array_type.*.st);
    const neighbour: *Object = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    childPrint("the list right after the type object: {s}\n", .{if (@intFromPtr(neighbour) == @intFromPtr(type_object) + @sizeOf(c.MVMObject)) "yes" else "no"});
    switch (checked) {
        .atposnd_i => _ = c.MVM_repr_at_pos_multidim_i(tc, type_object, index_list),
        .atposnd_u => _ = c.MVM_repr_at_pos_multidim_u(tc, type_object, index_list),
        .atposnd_n => _ = c.MVM_repr_at_pos_multidim_n(tc, type_object, index_list),
        .atposnd_s => _ = c.MVM_repr_at_pos_multidim_s(tc, type_object, index_list),
        .atposnd_o => _ = c.MVM_repr_at_pos_multidim_o(tc, type_object, index_list),
        .atpos2d_i => _ = c.MVM_repr_at_pos_2d_i(tc, type_object, 0, 0),
        .atpos2d_u => _ = c.MVM_repr_at_pos_2d_u(tc, type_object, 0, 0),
        .atpos2d_n => _ = c.MVM_repr_at_pos_2d_n(tc, type_object, 0, 0),
        .atpos2d_s => _ = c.MVM_repr_at_pos_2d_s(tc, type_object, 0, 0),
        .atpos2d_o => _ = c.MVM_repr_at_pos_2d_o(tc, type_object, 0, 0),
        .atpos3d_i => _ = c.MVM_repr_at_pos_3d_i(tc, type_object, 0, 0, 0),
        .atpos3d_u => _ = c.MVM_repr_at_pos_3d_u(tc, type_object, 0, 0, 0),
        .atpos3d_n => _ = c.MVM_repr_at_pos_3d_n(tc, type_object, 0, 0, 0),
        .atpos3d_s => _ = c.MVM_repr_at_pos_3d_s(tc, type_object, 0, 0, 0),
        .atpos3d_o => _ = c.MVM_repr_at_pos_3d_o(tc, type_object, 0, 0, 0),
        .bindposnd_i => c.MVM_repr_bind_pos_multidim_i(tc, type_object, index_list, 1),
        .bindposnd_u => c.MVM_repr_bind_pos_multidim_u(tc, type_object, index_list, 1),
        .bindposnd_n => c.MVM_repr_bind_pos_multidim_n(tc, type_object, index_list, 1.5),
        .bindposnd_s => c.MVM_repr_bind_pos_multidim_s(tc, type_object, index_list, value_string),
        .bindposnd_o => c.MVM_repr_bind_pos_multidim_o(tc, type_object, index_list, value_object),
        .bindpos2d_i => c.MVM_repr_bind_pos_2d_i(tc, type_object, 0, 0, 1),
        .bindpos2d_u => c.MVM_repr_bind_pos_2d_u(tc, type_object, 0, 0, 1),
        .bindpos2d_n => c.MVM_repr_bind_pos_2d_n(tc, type_object, 0, 0, 1.5),
        .bindpos2d_s => c.MVM_repr_bind_pos_2d_s(tc, type_object, 0, 0, value_string),
        .bindpos2d_o => c.MVM_repr_bind_pos_2d_o(tc, type_object, 0, 0, value_object),
        .bindpos3d_i => c.MVM_repr_bind_pos_3d_i(tc, type_object, 0, 0, 0, 1),
        .bindpos3d_u => c.MVM_repr_bind_pos_3d_u(tc, type_object, 0, 0, 0, 1),
        .bindpos3d_n => c.MVM_repr_bind_pos_3d_n(tc, type_object, 0, 0, 0, 1.5),
        .bindpos3d_s => c.MVM_repr_bind_pos_3d_s(tc, type_object, 0, 0, 0, value_string),
        .bindpos3d_o => c.MVM_repr_bind_pos_3d_o(tc, type_object, 0, 0, 0, value_object),
    }
}

test "the multi-index positional functions refuse a type object with the op's text" {
    // OB223 (the author's ruling R30): the functions behind atposnd_*,
    // atpos2d_*, atpos3d_*, bindposnd_*, bindpos2d_* and bindpos3d_* gave
    // the REPR's `at_pos_multidim` or `bind_pos_multidim` the body of
    // whatever they were given, a type object too, which has none: VMArray
    // read its element count from the memory after the type object (and
    // answered the two- and three-index forms with its text about one
    // dimension), MultiDimArray its dimensions. They refuse a type object
    // now, in OB23's shape. Every function is tried, on both REPRs; what
    // each one that fails did is printed, and the test fails at the end.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var message_buffer: [256]u8 = undefined;
    var failed_count: usize = 0;
    for (std.enums.values(ArrayRepr)) |array_repr| {
        const type_name = switch (array_repr) {
            .vmarray => "BOOTIntArray",
            .multidim_array => "Grid",
        };
        for (std.enums.values(CheckedMultiIndex)) |checked| {
            const message = std.fmt.bufPrint(&message_buffer, "{s} requires a concrete object (got a {s} type object instead)", .{ @tagName(checked), type_name }) catch unreachable;
            const result = try childRun(callMultiIndexOnTypeObject, .{ tc, checked, array_repr });
            try result.expectHas("the list right after the type object: yes\n");
            result.expectThrew(message) catch {
                std.debug.print("function of {s} on a {s} type object\n", .{ @tagName(checked), @tagName(array_repr) });
                failed_count += 1;
            };
        }
    }
    try expectEqual(@as(usize, 0), failed_count);
}

test "a read or a write through a reference to an element of an array type object is refused" {
    // OB223: a multi-dimensional reference reads through
    // `MVM_repr_at_pos_multidim_i` and writes through
    // `MVM_repr_bind_pos_multidim_i`, so it refuses an array type object
    // with atposnd_i's or bindposnd_i's text once they do; a positional
    // one has refused it with atpos_i's or bindpos_i's since OB23.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    var message_buffer: [256]u8 = undefined;
    var failed_count: usize = 0;
    for (std.enums.values(ReferenceKind)) |reference_kind| {
        for (std.enums.values(ArrayRepr)) |array_repr| {
            for ([_]ReferenceAccess{ .read, .write }) |access| {
                errdefer std.debug.print("a {s} through a {s} reference into a {s}\n", .{ @tagName(access), @tagName(reference_kind), @tagName(array_repr) });
                const op_name = switch (reference_kind) {
                    .positional => if (access == .read) "atpos_i" else "bindpos_i",
                    .multidim => if (access == .read) "atposnd_i" else "bindposnd_i",
                };
                const type_name = switch (array_repr) {
                    .vmarray => "BOOTIntArray",
                    .multidim_array => "Grid",
                };
                const message = std.fmt.bufPrint(&message_buffer, "{s} requires a concrete object (got a {s} type object instead)", .{ op_name, type_name }) catch unreachable;
                const refused = try childRun(accessThroughReferenceInChild, .{ tc, reference_kind, array_repr, false, access });
                try refused.expectHas("the list right after the type object: yes\n");
                refused.expectThrew(message) catch {
                    std.debug.print("a {s} through a {s} reference into a {s} type object\n", .{ @tagName(access), @tagName(reference_kind), @tagName(array_repr) });
                    failed_count += 1;
                };
                // An element of an array that exists is read or written, as before.
                const done = try childRun(accessThroughReferenceInChild, .{ tc, reference_kind, array_repr, true, access });
                try done.expectReturned();
                try done.expectHas(if (access == .read) "read 41\n" else "wrote, the element is 7\n");
            }
        }
    }
    try expectEqual(@as(usize, 0), failed_count);
}

/// In a child: `MVM_repr_elems` of a continuation that holds no stack yet,
/// which is what src/core/continuation.c allocates before it fills it in.
fn elemsOfContinuationInChild(tc: *c.MVMThreadContext) void {
    const continuation: *Object = c.MVM_repr_alloc_init(tc, tc.instance.*.boot_types.BOOTContinuation);
    childPrint("elems {d}\n", .{c.MVM_repr_elems(tc, continuation)});
}

test "elems of a continuation is refused with the default function's text" {
    // OB240: before MVMContinuation.c's table had MVM_REPR_DEFAULT_ELEMS
    // the child died of SIGSEGV here, which `expectThrew` does not take
    // for a throw (it wants the message and exit status 1).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const result = try childRun(elemsOfContinuationInChild, .{tc});
    errdefer std.debug.print("signal {?}, exit {?}\n", .{ result.signal, result.exit_code });
    try result.expectThrew("This representation (MVMContinuation) does not support elems (for type BOOTContinuation)");
}

test "box_uint shares the int cache's object for 0 to 14, tested as unsigned" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    const int_type: *Object = tc.instance.*.boot_types.BOOTInt;

    // 0 to 14: one object, the one box_int gives.
    for (0..15) |value| {
        errdefer std.debug.print("value {d}\n", .{value});
        const first = c.MVM_repr_box_uint(tc, int_type, value);
        const second = c.MVM_repr_box_uint(tc, int_type, value);
        try expectEqual(first, second);
        try expectEqual(c.MVM_repr_box_int(tc, int_type, @intCast(value)), first);
        try expectEqual(@as(u64, value), c.MVM_repr_get_uint(tc, first));
    }

    // 15: a new object each time.
    try expect(c.MVM_repr_box_uint(tc, int_type, 15) != c.MVM_repr_box_uint(tc, int_type, 15));

    // 2**64-1 is not the cached -1 (whose bits it has), and keeps its value.
    const all_ones: u64 = std.math.maxInt(u64);
    const boxed_all_ones = c.MVM_repr_box_uint(tc, int_type, all_ones);
    try expect(boxed_all_ones != c.MVM_repr_box_int(tc, int_type, -1));
    try expectEqual(all_ones, c.MVM_repr_get_uint(tc, boxed_all_ones));
}

test "coerce_u_s gives the unsigned decimal form" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Case = struct { value: u64, text: []const u8 };
    const cases = [_]Case{
        .{ .value = std.math.maxInt(u64), .text = "18446744073709551615" },
        .{ .value = @as(u64, 1) << 63, .text = "9223372036854775808" },
        .{ .value = (@as(u64, 1) << 63) - 1, .text = "9223372036854775807" },
        .{ .value = 0, .text = "0" },
        .{ .value = 5, .text = "5" },
        .{ .value = 12345678, .text = "12345678" },
        .{ .value = 123456789, .text = "123456789" },
    };
    // Twice: the second round of the small values reads the int cache.
    for (0..2) |round| {
        for (cases) |case| {
            errdefer std.debug.print("round {d}, value {d}\n", .{ round, case.value });
            const string = c.MVM_coerce_u_s(tc, case.value);
            const encoded = c.MVM_string_utf8_encode_C_string(tc, string);
            defer c.MVM_free(encoded);
            try std.testing.expectEqualStrings(case.text, std.mem.span(encoded));
        }
    }
}
