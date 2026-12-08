//! Tests of P6opaque (src/6model/reprs/P6opaque.c) on a booted VM. P6opaque
//! is C in every `-Dzig-reprs` selection, so these call the linked
//! library's table and nothing of Zig's; what varies with the selection is
//! the REPR of the types flattened into the classes made here (P6int,
//! P6num, P6str).
//!
//! The classes are made by hand, as `nqp::composetype` is given them: a
//! list of classes, most derived first, each a list of the class key, its
//! attributes (hashes) and its parents. What throws runs in a forked child
//! (`childRun` of p6int_test.zig), which prints the message and what the
//! throw left behind.
//!
//! The programs of traces llm/bench/ob-repro/KB3-p6opaque show the same
//! defects on whole programs; the record is traces
//! llm/bench/kb-p6opaque.md.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;
const ReprData = c.MVMP6opaqueREPRData;

const childRun = int_test.childRun;
const childPrint = int_test.childPrint;

fn opaqueOps(tc: *c.MVMThreadContext) *const c.MVMREPROps {
    return c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6opaque);
}

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

fn reprDataOf(st: *const c.MVMSTable) ?*const ReprData {
    return @ptrCast(@alignCast(st.REPR_data));
}

/// The body of an object, as the REPR functions are given it.
fn bodyOf(object: *Object) *anyopaque {
    return @ptrCast(@as([*]u8, @ptrCast(object)) + @sizeOf(c.MVMObject));
}

// ---- hand-made classes -----------------------------------------------------------

/// What an attribute of a hand-made class holds: a reference, or a value of
/// a type that P6opaque flattens into the object.
const Kind = enum { object, int8, int64, num64, str, bigint, native_call };

/// The types of the flattened kinds. One set per test, so that two classes
/// of a test flatten the same STables.
const Types = struct {
    int8: *Object,
    bigint: *Object,
    native_call: *Object,

    fn make(tc: *c.MVMThreadContext) Types {
        const str_consts = &tc.instance.*.str_consts;
        const boot_types = &tc.instance.*.boot_types;
        const int8: *Object = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6int).*.type_object_for.?(tc, null);
        const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 8));
        const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
        c.MVM_repr_compose(tc, int8, info);
        return .{
            .int8 = int8,
            .bigint = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_P6bigint).*.type_object_for.?(tc, null),
            .native_call = c.MVM_repr_get_by_id(tc, c.MVM_REPR_ID_MVMNativeCall).*.type_object_for.?(tc, null),
        };
    }

    /// The type an attribute of `kind` is declared with; none for a
    /// reference.
    fn of(types: *const Types, tc: *c.MVMThreadContext, kind: Kind) ?*Object {
        const boot_types = &tc.instance.*.boot_types;
        return switch (kind) {
            .object => null,
            .int8 => types.int8,
            .int64 => boot_types.BOOTInt,
            .num64 => boot_types.BOOTNum,
            .str => boot_types.BOOTStr,
            .bigint => types.bigint,
            .native_call => types.native_call,
        };
    }
};

/// One attribute of a hand-made class.
const Attribute = struct {
    name: [*:0]const u8,
    kind: Kind = .object,
    box_target: bool = false,
    positional_delegate: bool = false,
    associative_delegate: bool = false,
};

/// One class of a compose protocol: its key, its own attributes and how
/// many parents it names (two or more make the type one of multiple
/// inheritance).
const Class = struct {
    key: *Object,
    attributes: []const Attribute,
    parent_count: usize = 0,
};

/// A new P6opaque type object, not composed, with a debug name. It serves
/// as a type to compose and as a class key.
fn newOpaqueType(tc: *c.MVMThreadContext, debug_name: [*:0]const u8) *Object {
    const opaque_type: *Object = opaqueOps(tc).type_object_for.?(tc, null);
    c.MVM_6model_set_debug_name(tc, opaque_type, vmString(tc, debug_name));
    return opaque_type;
}

/// The hash of one attribute, as a class HOW passes it to the compose.
fn attributeInfo(tc: *c.MVMThreadContext, types: *const Types, attribute: Attribute) *Object {
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;
    const attribute_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.name, @ptrCast(vmString(tc, attribute.name)));
    if (types.of(tc, attribute.kind)) |attribute_type| c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.type, attribute_type);
    const flag = c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1);
    if (attribute.box_target) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.box_target, flag);
    if (attribute.positional_delegate) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.positional_delegate, flag);
    if (attribute.associative_delegate) c.MVM_repr_bind_key_o(tc, attribute_info, str_consts.associative_delegate, flag);
    return attribute_info;
}

/// The hash `{ attribute => [ [key, [attributes], [parents]], ... ] }` for
/// `classes`, most derived first. The caller has set the gen2 default.
fn composeProtocol(tc: *c.MVMThreadContext, types: *const Types, classes: []const Class) *Object {
    const boot_types = &tc.instance.*.boot_types;
    const class_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (classes) |class| {
        const attribute_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        for (class.attributes) |attribute| c.MVM_repr_push_o(tc, attribute_list, attributeInfo(tc, types, attribute));
        const parent_list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        for (0..class.parent_count) |_| c.MVM_repr_push_o(tc, parent_list, class.key);
        const class_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
        c.MVM_repr_push_o(tc, class_info, class.key);
        c.MVM_repr_push_o(tc, class_info, attribute_list);
        c.MVM_repr_push_o(tc, class_info, parent_list);
        c.MVM_repr_push_o(tc, class_list, class_info);
    }
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, tc.instance.*.str_consts.attribute, class_list);
    return info;
}

/// The STable a child reports when it exits.
var watched_st: ?*c.MVMSTable = null;

/// `state: no REPR data`, or `state: N attributes, size S`.
fn reportWatchedType() void {
    const st = watched_st orelse return;
    const repr_data = reprDataOf(st) orelse return childPrint("state: no REPR data\n", .{});
    childPrint("state: {d} attributes, size {d}\n", .{ repr_data.num_attributes, st.size });
}

/// In a child: a new type `Composed` composed from one class per element
/// of `attribute_lists`, most derived first, each with a key of its own.
/// The exit report prints what the type holds.
fn composeInChild(tc: *c.MVMThreadContext, attribute_lists: []const []const Attribute) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    var classes: [8]Class = undefined;
    for (attribute_lists, 0..) |attributes, class_index|
        classes[class_index] = .{ .key = newOpaqueType(tc, "Key"), .attributes = attributes };
    const composed_type = newOpaqueType(tc, "Composed");
    const info = composeProtocol(tc, &types, classes[0..attribute_lists.len]);
    watched_st = composed_type.st;
    int_test.child_exit_report = &reportWatchedType;
    c.MVM_repr_compose(tc, composed_type, info);
}

// ---- compose: what it refuses, and with what words --------------------------------

test "a second delegate of one kind is refused with the slots of the two" {
    // OB43 (traces llm/bench/cfix-open-bugs.md): for a second associative
    // delegate the message printed the positional delegate's slot (-1
    // when the class has none) in place of the first associative
    // delegate's.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const ordinary: Attribute = .{ .name = "$!ordinary" };
    const positional: Attribute = .{ .name = "$!positional", .positional_delegate = true };
    const associative: Attribute = .{ .name = "$!associative", .associative_delegate = true };
    const Row = struct { attributes: []const Attribute, message: ?[]const u8 };
    const rows = [_]Row{
        .{ .attributes = &.{ associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 0 and 1" },
        .{ .attributes = &.{ positional, associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 1 and 2" },
        .{ .attributes = &.{ ordinary, associative, associative }, .message = "While composing Composed: Duplicate associative delegate attributes: 1 and 2" },
        .{ .attributes = &.{ positional, positional }, .message = "While composing Composed: Duplicate positional delegate attributes: 0 and 1" },
        .{ .attributes = &.{ ordinary, positional, associative }, .message = null },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{row.attributes}) });
        if (row.message) |message| {
            try result.expectThrew(message);
            try result.expectHas("state: no REPR data\n");
        } else {
            try result.expectReturned();
            try result.expectHas("state: 3 attributes, size 56\n");
        }
    }
}

test "a second box target of one kind is refused with the slots of the two" {
    // OB66: the second number printed was the attribute's index within its
    // class where the first is a slot. The two are one number only for a
    // class whose parents have no attributes.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const inherited: Attribute = .{ .name = "$!inherited" };
    const Row = struct { kind: Kind, message: []const u8 };
    const rows = [_]Row{
        .{ .kind = .int64, .message = "While composing Composed: Duplicate box_target for native int: attributes 1 and 2" },
        .{ .kind = .num64, .message = "While composing Composed: Duplicate box_target for native num: attributes 1 and 2" },
        .{ .kind = .str, .message = "While composing Composed: Duplicate box_target for native str: attributes 1 and 2" },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const first: Attribute = .{ .name = "$!first", .kind = row.kind, .box_target = true };
        const second: Attribute = .{ .name = "$!second", .kind = row.kind, .box_target = true };
        // The child class first, as a class HOW lists them: the parent's
        // attribute gets slot 0.
        const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{ &.{ first, second }, &.{inherited} }) });
        try result.expectThrew(row.message);
        try result.expectHas("state: no REPR data\n");
    }
}

test "a flattened attribute is refused as a delegate, whatever its type boxes" {
    // OB71: the test was "the attribute's type boxes no primitive", which
    // a flattened type that is no box passes too (a NativeCall type here).
    // The delegated operations then used the attribute's bytes as an
    // object pointer.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const positional_refusal = "While composing Composed: Positional delegate attribute must be a reference type";
    const associative_refusal = "While composing Composed: Associative delegate attribute must be a reference type";
    const Row = struct { attribute: Attribute, message: ?[]const u8 };
    const rows = [_]Row{
        .{ .attribute = .{ .name = "$!delegate", .kind = .native_call, .positional_delegate = true }, .message = positional_refusal },
        .{ .attribute = .{ .name = "$!delegate", .kind = .native_call, .associative_delegate = true }, .message = associative_refusal },
        // A flattened box was refused before, and a reference is taken.
        .{ .attribute = .{ .name = "$!delegate", .kind = .int64, .positional_delegate = true }, .message = positional_refusal },
        .{ .attribute = .{ .name = "$!delegate", .kind = .str, .associative_delegate = true }, .message = associative_refusal },
        .{ .attribute = .{ .name = "$!delegate", .positional_delegate = true }, .message = null },
        .{ .attribute = .{ .name = "$!delegate", .associative_delegate = true }, .message = null },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(composeInChild, .{ tc, @as([]const []const Attribute, &.{&.{row.attribute}}) });
        if (row.message) |message| {
            try result.expectThrew(message);
            try result.expectHas("state: no REPR data\n");
        } else {
            try result.expectReturned();
            try result.expectHas("state: 1 attributes, size 40\n");
        }
    }
}

// ---- positional delegation --------------------------------------------------------

/// In a child: an object of a class `Sliced` with one reference attribute,
/// a positional delegate when `with_delegate`, bound to a list of four;
/// then the REPR's slice of it into an object of the same type, which is
/// what the slice op passes.
fn sliceInChild(tc: *c.MVMThreadContext, with_delegate: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const sliced_type = newOpaqueType(tc, "Sliced");
    c.MVM_repr_compose(tc, sliced_type, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{.{ .name = "$!list", .positional_delegate = with_delegate }} }}));
    const st: *c.MVMSTable = sliced_type.st;
    const source: *Object = c.MVM_repr_alloc_init(tc, sliced_type);
    const list = c.MVM_repr_alloc_init(tc, boot_types.BOOTArray);
    for (0..4) |element| c.MVM_repr_push_o(tc, list, c.MVM_repr_box_int(tc, boot_types.BOOTInt, @intCast(element)));
    st.REPR.*.attr_funcs.bind_attribute.?(tc, st, source, bodyOf(source), key, vmString(tc, "$!list"), c.MVM_NO_HINT, .{ .o = list }, c.MVM_reg_obj);
    if (with_delegate) childPrint("elems through the delegate: {d}\n", .{c.MVM_repr_elems(tc, source)});
    const dest: *Object = c.MVM_repr_alloc_init(tc, sliced_type);
    st.REPR.*.pos_funcs.slice.?(tc, st, source, bodyOf(source), dest, 0, 1);
}

test "a slice of an object with a positional delegate is refused" {
    // OB22: the slice was handed on to the delegate with the op's `dest`,
    // an object of the P6opaque type, which the array's slice then filled
    // in as an array (a size read from the object's attribute bytes, and
    // an allocation of that many).
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const delegating = try childRun(sliceInChild, .{ tc, true });
    try delegating.expectHas("elems through the delegate: 4\n");
    try delegating.expectThrew("This type (Sliced) does not support slice: its positional operations are delegated");
    const plain = try childRun(sliceInChild, .{ tc, false });
    try plain.expectThrew("This type (Sliced) does not support positional operations");
}

// ---- the offset of an attribute ----------------------------------------------------

/// What `attributeOffsetInChild` asks for an offset.
const OffsetQuestion = enum {
    /// An attribute the class has.
    known_name,
    /// A name the class does not have.
    missing_name,
    /// A P6opaque type that is not composed.
    not_composed,
    /// A type of another REPR (BOOTArray).
    not_p6opaque,
};

/// In a child: `MVM_p6opaque_attr_offset`, or its sibling that also gives
/// the argument kind, for `question` on a class `Holder` with one integer
/// attribute `$!value`.
fn attributeOffsetInChild(tc: *c.MVMThreadContext, question: OffsetQuestion, with_arg_type: bool) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const holder = newOpaqueType(tc, "Holder");
    c.MVM_repr_compose(tc, holder, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{.{ .name = "$!value", .kind = .int64 }} }}));
    const asked_type: *Object = switch (question) {
        .known_name, .missing_name => holder,
        .not_composed => newOpaqueType(tc, "NotComposed"),
        .not_p6opaque => tc.instance.*.boot_types.BOOTArray,
    };
    const name = vmString(tc, if (question == .missing_name) "$!no_such" else "$!value");
    var offset: usize = 0;
    if (with_arg_type) {
        var arg_type: c.MVMCallsiteFlags = 0;
        c.MVM_p6opaque_attr_offset_and_arg_type(tc, asked_type, key, name, &offset, &arg_type);
        childPrint("offset {d}, argument kind {d}\n", .{ offset, arg_type });
    } else {
        offset = c.MVM_p6opaque_attr_offset(tc, asked_type, key, name);
        childPrint("offset {d}\n", .{offset});
    }
}

test "the offset of an attribute is refused for what has none" {
    // OB62 and row 3 of the P6opaque table: `MVM_p6opaque_attr_offset`
    // read the REPR data of any type as a composed P6opaque's (a NULL for
    // a type not composed, another REPR's data for a type of another
    // REPR) and indexed the offsets with the -1 of a name the class does
    // not have. Its caller is the container spec `value_desc_cont`, with
    // the type and the names that `setcontspec` was given. The sibling
    // checked the name and not the type.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const not_composed = "P6opaque: must compose NotComposed before asking for the offset of an attribute";
    const not_p6opaque = "P6opaque: cannot get the offset of an attribute of BOOTArray, a type of the representation VMArray";
    const Row = struct { question: OffsetQuestion, with_arg_type: bool = false, message: ?[]const u8, printed: []const u8 = "" };
    const rows = [_]Row{
        .{ .question = .known_name, .message = null, .printed = "offset 8\n" },
        .{ .question = .missing_name, .message = "P6opaque: no such attribute '$!no_such' on type Key in a Holder when trying to get the offset of" },
        .{ .question = .not_composed, .message = not_composed },
        .{ .question = .not_p6opaque, .message = not_p6opaque },
        // 2 is MVM_CALLSITE_ARG_INT.
        .{ .question = .known_name, .with_arg_type = true, .message = null, .printed = "offset 8, argument kind 2\n" },
        .{ .question = .missing_name, .with_arg_type = true, .message = "P6opaque: no such attribute '$!no_such' on type Key in a Holder when trying to get a value" },
        .{ .question = .not_composed, .with_arg_type = true, .message = not_composed },
        .{ .question = .not_p6opaque, .with_arg_type = true, .message = not_p6opaque },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(attributeOffsetInChild, .{ tc, row.question, row.with_arg_type });
        if (row.message) |message| try result.expectThrew(message) else try result.expectReturned();
        try result.expectHas(row.printed);
    }
}

// ---- attrinited ---------------------------------------------------------------------

/// In a child: `is_attribute_initialized` on a type that is not composed.
fn attributeInitializedOfUncomposedInChild(tc: *c.MVMThreadContext) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const key = newOpaqueType(tc, "Key");
    const not_composed = newOpaqueType(tc, "NotComposed");
    var body = std.mem.zeroes(c.MVMP6opaqueBody);
    const answer = opaqueOps(tc).attr_funcs.is_attribute_initialized.?(tc, not_composed.st, &body, key, vmString(tc, "$!value"), c.MVM_NO_HINT);
    childPrint("answered {d}\n", .{answer});
}

test "is_attribute_initialized: 1 for a flattened attribute, the pointer for a reference and a native string" {
    // Row 7 of the P6opaque table: the answer for every attribute was
    // "the eight bytes at its offset are not zero". For an integer or a
    // number that is "its value is not 0", for an attribute narrower than
    // a pointer it takes in the bytes of the attributes after it, and for
    // the last narrow attribute of a body it reads past the body.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const types = Types.make(tc);
    const key = newOpaqueType(tc, "Key");
    const holder = newOpaqueType(tc, "Holder");
    c.MVM_repr_compose(tc, holder, composeProtocol(tc, &types, &.{.{ .key = key, .attributes = &.{
        .{ .name = "$!object" },
        .{ .name = "$!int", .kind = .int64 },
        .{ .name = "$!num", .kind = .num64 },
        .{ .name = "$!narrow", .kind = .int8 },
        .{ .name = "$!narrow_too", .kind = .int8 },
        .{ .name = "$!str", .kind = .str },
        .{ .name = "$!last_narrow", .kind = .int8 },
    } }}));
    const st: *c.MVMSTable = holder.st;
    const attr_funcs = &st.REPR.*.attr_funcs;
    const object: *Object = c.MVM_repr_alloc_init(tc, holder);
    const Asked = struct { name: [*:0]const u8, fresh: i64, bound: i64 };
    const asked = [_]Asked{
        .{ .name = "$!object", .fresh = 0, .bound = 1 },
        .{ .name = "$!int", .fresh = 1, .bound = 1 },
        .{ .name = "$!num", .fresh = 1, .bound = 1 },
        .{ .name = "$!narrow", .fresh = 1, .bound = 1 },
        .{ .name = "$!narrow_too", .fresh = 1, .bound = 1 },
        .{ .name = "$!str", .fresh = 0, .bound = 1 },
        .{ .name = "$!last_narrow", .fresh = 1, .bound = 1 },
    };
    for (asked) |attribute| {
        errdefer std.debug.print("{s}, fresh\n", .{attribute.name});
        try expectEqual(attribute.fresh, attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), key, vmString(tc, attribute.name), c.MVM_NO_HINT));
    }
    // Bound: the reference and the string to something, the integers and
    // the number to zero.
    attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!object"), c.MVM_NO_HINT, .{ .o = holder }, c.MVM_reg_obj);
    attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!str"), c.MVM_NO_HINT, .{ .s = vmString(tc, "text") }, c.MVM_reg_str);
    for ([_][*:0]const u8{ "$!int", "$!narrow", "$!narrow_too", "$!last_narrow" }) |name|
        attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, name), c.MVM_NO_HINT, .{ .i64 = 0 }, c.MVM_reg_int64);
    attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), key, vmString(tc, "$!num"), c.MVM_NO_HINT, .{ .n64 = 0.0 }, c.MVM_reg_num64);
    for (asked) |attribute| {
        errdefer std.debug.print("{s}, bound\n", .{attribute.name});
        try expectEqual(attribute.bound, attr_funcs.is_attribute_initialized.?(tc, st, bodyOf(object), key, vmString(tc, attribute.name), c.MVM_NO_HINT));
    }

    // The refusal for a type that is not composed named another function.
    const uncomposed = try childRun(attributeInitializedOfUncomposedInChild, .{tc});
    try uncomposed.expectThrew("P6opaque: must compose NotComposed before using is_attribute_initialized");
}
