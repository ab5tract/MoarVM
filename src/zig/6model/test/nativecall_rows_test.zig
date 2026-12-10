//! Tests of the readers of the native-call REPRs on a booted VM: the row of
//! a CStruct, CPPStruct or CUnion (`MVM_nativecall_deserialize_struct_repr_data`
//! in src/core/nativecall.c), the rows of CArray, MultiDimArray and
//! NativeRef, and the body of a NativeCall site; and the bound of a slot a
//! struct's name map gives (OB103); and the cast of `nqp::nativecast` to an
//! integer or num box of a width it has no case for (P3); and the two
//! properties of the writer that Q1g (i-b) rests on, on a context written
//! and read back whole. These REPRs are C in every `-Dzig-reprs` selection,
//! so the tests call the linked library's tables.
//!
//! A row is written number by number as the REPR's `serialize_repr_data`
//! writes it, so that a test can write what that function never would: a
//! damaged row, or a row written before the tail of inlined array
//! dimensions (Q1g (i-b)) followed by the padding of the STables data.
//! What throws runs in a forked child (`childRun` of p6int_test.zig), which
//! prints the message and what the throw left behind.
//!
//! The texts are those of section 4 of traces
//! llm/bench/kb-nativecall-proposal.md (P4); the record is traces
//! llm/bench/kb-nativecall.md.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int_test = @import("p6int_test.zig");
const opaque_test = @import("p6opaque_test.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Object = c.MVMObject;
const StructReprData = c.MVMCStructREPRData;

const GrowBuffer = @import("serialization_support.zig").GrowBuffer;

const childRun = int_test.childRun;
const childPrint = int_test.childPrint;
const liveAllocatedBytes = opaque_test.liveAllocatedBytes;

fn vmString(tc: *c.MVMThreadContext, text: [*:0]const u8) *c.MVMString {
    return c.MVM_string_ascii_decode_nt(tc, tc.instance.*.VMString, text);
}

fn bodyOf(object: *Object) *anyopaque {
    return @ptrCast(@as([*]u8, @ptrCast(object)) + @sizeOf(c.MVMObject));
}

fn opsOf(tc: *c.MVMThreadContext, repr_id: u32) *const c.MVMREPROps {
    return c.MVM_repr_get_by_id(tc, repr_id);
}

// ---- the types a row names ---------------------------------------------------------

/// The types the rows of a test refer to. They are the test's own, not the
/// VM's, so that a row that names one needs no other context than the one
/// it is written to.
const Types = struct {
    int8: *Object,
    int32: *Object,
    str: *Object,
    /// A CArray of int8, composed.
    carray_int8: *Object,
    /// A CArray type that is not composed: it has no REPR data.
    carray_uncomposed: *Object,
    /// A CStruct type that is not composed.
    cstruct_uncomposed: *Object,
    /// A CPPStruct type and a CUnion type that are not composed.
    cppstruct_uncomposed: *Object,
    cunion_uncomposed: *Object,
    /// A class key.
    key: *Object,
    native_call: *Object,

    fn integerType(tc: *c.MVMThreadContext, bits: i64) *Object {
        const str_consts = &tc.instance.*.str_consts;
        const boot_types = &tc.instance.*.boot_types;
        const integer_type: *Object = opsOf(tc, c.MVM_REPR_ID_P6int).type_object_for.?(tc, null);
        const integer_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, integer_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, bits));
        const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, info, str_consts.integer, integer_info);
        c.MVM_repr_compose(tc, integer_type, info);
        return integer_type;
    }

    fn make(tc: *c.MVMThreadContext) Types {
        const str_consts = &tc.instance.*.str_consts;
        const boot_types = &tc.instance.*.boot_types;
        const int8 = integerType(tc, 8);
        const carray_int8: *Object = opsOf(tc, c.MVM_REPR_ID_MVMCArray).type_object_for.?(tc, null);
        const array_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, array_info, str_consts.type, int8);
        const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
        c.MVM_repr_bind_key_o(tc, info, str_consts.array, array_info);
        c.MVM_repr_compose(tc, carray_int8, info);
        return .{
            .int8 = int8,
            .int32 = integerType(tc, 32),
            .str = opsOf(tc, c.MVM_REPR_ID_P6str).type_object_for.?(tc, null),
            .carray_int8 = carray_int8,
            .carray_uncomposed = opsOf(tc, c.MVM_REPR_ID_MVMCArray).type_object_for.?(tc, null),
            .cstruct_uncomposed = opsOf(tc, c.MVM_REPR_ID_MVMCStruct).type_object_for.?(tc, null),
            .cppstruct_uncomposed = opsOf(tc, c.MVM_REPR_ID_MVMCPPStruct).type_object_for.?(tc, null),
            .cunion_uncomposed = opsOf(tc, c.MVM_REPR_ID_MVMCUnion).type_object_for.?(tc, null),
            .key = opsOf(tc, c.MVM_REPR_ID_P6opaque).type_object_for.?(tc, null),
            .native_call = opsOf(tc, c.MVM_REPR_ID_MVMNativeCall).type_object_for.?(tc, null),
        };
    }
};

// ---- writing and reading a row -----------------------------------------------------

/// The version of the serialization format (CURRENT_VERSION of
/// serialization.c).
const row_version = 24;

/// A serialization context, a string heap and a writer over them, as
/// `MVM_serialization_serialize` sets its writer up (p6opaque_test.zig's
/// `RowWriter`). The writer puts every STable and object it is given a
/// reference to into the context, where the reader finds them.
const RowWriter = struct {
    sc: *c.MVMSerializationContext,
    grow: GrowBuffer,

    fn init(row_writer: *RowWriter, tc: *c.MVMThreadContext) void {
        const boot_types = &tc.instance.*.boot_types;
        row_writer.sc = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "nativecall-test-rows"))));
        c.MVM_sc_set_description(tc, row_writer.sc, vmString(tc, "test rows"));
        row_writer.grow.init();
        const writer = &row_writer.grow.writer;
        writer.root.version = row_version;
        writer.root.sc = row_writer.sc;
        writer.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
        c.MVM_repr_push_s(tc, writer.root.string_heap, null);
        writer.seen_strings = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    }
    fn serializationWriter(row_writer: *RowWriter) *c.MVMSerializationWriter {
        return &row_writer.grow.writer;
    }
    /// A reference whose kind byte no reference has (127), so that its read
    /// throws ("Unimplemented case of read_ref").
    fn writeUnreadableReference(row_writer: *RowWriter, tc: *c.MVMThreadContext) void {
        const position = row_writer.grow.write_offset;
        c.MVM_serialization_write_ref(tc, row_writer.serializationWriter(), null);
        row_writer.grow.write_buffer[position] = 127;
    }
    fn written(row_writer: *const RowWriter) []u8 {
        return row_writer.grow.written();
    }
};

/// A reader over `bytes`, with the context and the string heap of the
/// `RowWriter` that wrote them, as the reader of an STable's row is set up:
/// `stables_row_end` is where the row ends (the next row's start, or the
/// end of the STables data). The reader is a block of the VM's allocator,
/// because a read that fails frees it. Not movable once `init` has pointed
/// the reader at this structure's fields.
const RowReader = struct {
    read_buffer: [*c]u8,
    read_offset: c.MVMint32,
    read_end: [*c]u8,
    reader: *c.MVMSerializationReader,

    fn init(row_reader: *RowReader, row_writer: *const RowWriter, bytes: []u8, row_end: usize) void {
        row_reader.read_buffer = bytes.ptr;
        row_reader.read_offset = 0;
        row_reader.read_end = bytes.ptr + bytes.len;
        row_reader.reader = @ptrCast(@alignCast(c.MVM_calloc(1, @sizeOf(c.MVMSerializationReader))));
        row_reader.reader.root.version = row_version;
        row_reader.reader.root.sc = row_writer.sc;
        row_reader.reader.root.string_heap = row_writer.grow.writer.root.string_heap;
        row_reader.reader.cur_read_buffer = &row_reader.read_buffer;
        row_reader.reader.cur_read_offset = &row_reader.read_offset;
        row_reader.reader.cur_read_end = &row_reader.read_end;
        row_reader.reader.stables_row_end = @intCast(row_end);
    }
};

/// What follows a row in the bytes the reader is given.
const RowEnd = struct {
    /// Zero bytes after the row, inside it as the reader sees it: the
    /// padding of the STables data after a file's last row.
    padding: usize = 0,
    /// Bytes of the row's own end that lie past `stables_row_end` (they
    /// stay in the buffer: they are the next row's, as the reader sees it).
    cut: usize = 0,
};

/// The bytes of the row `row_writer` wrote, with `row_end.padding` zero
/// bytes after them, in a block that lives until the child exits.
fn rowBytes(row_writer: *const RowWriter, row_end: RowEnd) []u8 {
    const written = row_writer.written();
    const bytes = std.heap.page_allocator.alloc(u8, written.len + row_end.padding) catch unreachable;
    @memset(bytes, 0);
    @memcpy(bytes[0..written.len], written);
    return bytes;
}

/// The STable a child reads a row into, and what its exit report prints.
var child_read_st: c.MVMSTable = undefined;
var child_reports_dimensions = false;
var live_bytes_before_call: ?usize = null;

/// `state: no REPR data`, or `state: N attributes, size S` and, for a
/// CStruct or CPPStruct, `dimensions: none` or `dimensions: d0 d1 ...`;
/// then the growth of the live blocks since the call.
fn reportStructAndLiveBytes() void {
    reportStruct();
    reportLiveBytesGrowth();
}

fn reportStruct() void {
    const held: ?*const StructReprData = @ptrCast(@alignCast(child_read_st.REPR_data));
    const repr_data = held orelse return childPrint("state: no REPR data\n", .{});
    childPrint("state: {d} attributes, size {d}\n", .{ repr_data.num_attributes, repr_data.struct_size });
    if (!child_reports_dimensions) return;
    if (repr_data.inlined_array_dimensions == null) return childPrint("dimensions: none\n", .{});
    childPrint("dimensions:", .{});
    for (0..@intCast(repr_data.num_attributes)) |index| childPrint(" {d}", .{repr_data.inlined_array_dimensions[index]});
    childPrint("\n", .{});
}

/// `blocks left: about N KiB (B bytes)`, the growth of the VM allocator's
/// live blocks since `live_bytes_before_call`, in whole units of 16 KiB,
/// or `blocks left: not measured` (p6opaque_test.zig's report).
fn reportLiveBytesGrowth() void {
    const before = live_bytes_before_call orelse return childPrint("blocks left: not measured\n", .{});
    const now = liveAllocatedBytes().?;
    const grown = if (now > before) now - before else 0;
    childPrint("blocks left: about {d} KiB ({d} bytes)\n", .{ (grown / (16 * 1024)) * 16, grown });
}

// ---- the row of a struct -----------------------------------------------------------

const attr_in_struct = c.MVM_CSTRUCT_ATTR_IN_STRUCT;
const attr_cstruct = c.MVM_CSTRUCT_ATTR_CSTRUCT;
const attr_carray = c.MVM_CSTRUCT_ATTR_CARRAY;
const attr_cptr = c.MVM_CSTRUCT_ATTR_CPTR;
const attr_string = c.MVM_CSTRUCT_ATTR_STRING;
const attr_cunion = c.MVM_CSTRUCT_ATTR_CUNION;
const attr_cppstruct = c.MVM_CSTRUCT_ATTR_CPPSTRUCT;
const attr_inlined = c.MVM_CSTRUCT_ATTR_INLINED;
const attr_shift = c.MVM_CSTRUCT_ATTR_SHIFT;

/// A location as the compose makes one: the kind, the inlined bit, and the
/// width in bits (a flattened number) or the child object slot (any other).
fn location(kind: i64, inlined: bool, number: i64) i64 {
    return (number << attr_shift) | kind | (if (inlined) attr_inlined else 0);
}

/// One attribute of a hand-written struct row.
const StructAttribute = struct {
    location: i64,
    offset: i64,
    /// The STable written after the flag; the flag is 0 without one.
    flattened: ?*Object = null,
    member_type: ?*Object = null,
    /// The member type's reference cannot be read (kind 127).
    unreadable_member_type: bool = false,
};

/// A row of CStruct, CPPStruct or CUnion REPR data, number by number as
/// `serialize_repr_data` writes it.
const StructRow = struct {
    struct_size: i64,
    struct_align: i64 = 8,
    attributes: []const StructAttribute,
    /// The count the row starts with; that of `attributes` when null.
    written_attribute_count: ?i64 = null,
    num_child_objs: i64,
    /// Classes of the name map: each a reference to `class_key` and a null
    /// name map. With a negative count nothing follows it.
    class_count: i64 = 0,
    class_key: ?*Object = null,
    initialize_slots: []const i64 = &.{},
    /// The count written before the slots; that of `initialize_slots` when
    /// null.
    written_slot_count: ?i64 = null,
    /// The tail: one integer per inlined array (Q1g (i-b)); none written
    /// when empty, as by a writer of before the tail.
    tail: []const i64 = &.{},
};

fn writeStructRow(tc: *c.MVMThreadContext, row_writer: *RowWriter, row: StructRow) void {
    const writer = row_writer.serializationWriter();
    c.MVM_serialization_write_int(tc, writer, row.struct_size);
    c.MVM_serialization_write_int(tc, writer, row.struct_align);
    c.MVM_serialization_write_int(tc, writer, row.written_attribute_count orelse @as(i64, @intCast(row.attributes.len)));
    c.MVM_serialization_write_int(tc, writer, row.num_child_objs);
    for (row.attributes) |attribute| {
        c.MVM_serialization_write_int(tc, writer, attribute.location);
        c.MVM_serialization_write_int(tc, writer, attribute.offset);
        c.MVM_serialization_write_int(tc, writer, @intFromBool(attribute.flattened != null));
        if (attribute.flattened) |flattened_type| c.MVM_serialization_write_stable_ref(tc, writer, flattened_type.st);
        if (attribute.unreadable_member_type)
            row_writer.writeUnreadableReference(tc)
        else
            c.MVM_serialization_write_ref(tc, writer, attribute.member_type);
    }
    c.MVM_serialization_write_int(tc, writer, row.class_count);
    var class_index: i64 = 0;
    while (class_index < row.class_count) : (class_index += 1) {
        c.MVM_serialization_write_ref(tc, writer, row.class_key);
        c.MVM_serialization_write_ref(tc, writer, null);
    }
    c.MVM_serialization_write_int(tc, writer, row.written_slot_count orelse @as(i64, @intCast(row.initialize_slots.len)));
    for (row.initialize_slots) |slot| c.MVM_serialization_write_int(tc, writer, slot);
    for (row.tail) |dimension| c.MVM_serialization_write_int(tc, writer, dimension);
}

/// In a child: `row` written and read by the `deserialize_repr_data` of
/// the REPR `repr_id` into an STable without REPR data. The exit report
/// prints what the STable holds and what was left allocated.
fn readStructRowInChild(tc: *c.MVMThreadContext, repr_id: u32, row: StructRow, row_end: RowEnd) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    writeStructRow(tc, &row_writer, row);
    const bytes = rowBytes(&row_writer, row_end);
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, bytes, bytes.len - row_end.cut);
    child_read_st = std.mem.zeroes(c.MVMSTable);
    child_read_st.REPR = opsOf(tc, repr_id);
    child_reports_dimensions = repr_id != c.MVM_REPR_ID_MVMCUnion;
    int_test.child_exit_report = &reportStructAndLiveBytes;
    live_bytes_before_call = liveAllocatedBytes();
    opsOf(tc, repr_id).deserialize_repr_data.?(tc, &child_read_st, row_reader.reader);
    childPrint("read to byte {d} of {d}\n", .{ row_reader.read_offset, bytes.len });
}

/// The row of a sound struct of four attributes: an int32 at 0, a string at
/// 8, a pointer at 16 and an inlined CArray of int8 at 24 with room for 4
/// elements, declared with 3 (the tail).
fn soundRow(types: *const Types) StructRow {
    const attributes = std.heap.page_allocator.alloc(StructAttribute, 4) catch unreachable;
    attributes[0] = .{ .location = location(attr_in_struct, false, 32), .offset = 0, .flattened = types.int32 };
    attributes[1] = .{ .location = location(attr_string, false, 0), .offset = 8, .flattened = types.str, .member_type = types.str };
    attributes[2] = .{ .location = location(attr_cptr, false, 1), .offset = 16 };
    attributes[3] = .{ .location = location(attr_carray, true, 2), .offset = 24, .member_type = types.carray_int8 };
    return .{
        .struct_size = 28,
        .attributes = attributes,
        .num_child_objs = 3,
        .class_count = 1,
        .class_key = types.key,
        .initialize_slots = &.{ 0, 1 },
        .tail = &.{3},
    };
}

/// `row`'s attributes with attribute `index` replaced by `attribute`.
fn withAttribute(row: StructRow, index: usize, attribute: StructAttribute) StructRow {
    const attributes = std.heap.page_allocator.dupe(StructAttribute, row.attributes) catch unreachable;
    attributes[index] = attribute;
    var changed = row;
    changed.attributes = attributes;
    return changed;
}

test "a sound struct row is read with the dimensions of its tail" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), soundRow(&types), RowEnd{} });
    try result.expectReturned();
    try result.expectHas("state: 4 attributes, size 28\n");
    try result.expectHas("dimensions: -1 -1 -1 3\n");
}

test "the padding after a last row written without a tail is no tail (OB151)" {
    // The last STable row of a file is followed by up to 7 zero bytes, the
    // padding of the STables data. A zero first byte starts the 9-byte form
    // of an integer, so a row written before the tail (Q1g (i-b)) whose
    // padding was taken for a tail ran its read past the end of the data
    // ("Read past end of serialization data buffer"), and the file did not
    // load. With a tail the padding is after it and is not read.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    var without_tail = soundRow(&types);
    without_tail.tail = &.{};
    for (0..8) |padding| {
        errdefer std.debug.print("padding {d}\n", .{padding});
        const result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), without_tail, RowEnd{ .padding = padding } });
        try result.expectReturned();
        try result.expectHas("dimensions: none\n");
        const with_tail = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), soundRow(&types), RowEnd{ .padding = padding } });
        try with_tail.expectReturned();
        try with_tail.expectHas("dimensions: -1 -1 -1 3\n");
    }
}

test "an integer of the tail that would end past the row's end is no tail (OB151)" {
    // 200 is written in two bytes; with the row's end after the first, the
    // second is the next row's.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const row: StructRow = .{
        .struct_size = 256,
        .attributes = &.{.{ .location = location(attr_carray, true, 0), .offset = 0, .member_type = types.carray_int8 }},
        .num_child_objs = 1,
        .tail = &.{200},
    };
    const whole = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), row, RowEnd{} });
    try whole.expectReturned();
    try whole.expectHas("dimensions: 200\n");
    const cut = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), row, RowEnd{ .cut = 1 } });
    try cut.expectReturned();
    try cut.expectHas("dimensions: none\n");
}

/// `count` pointer attributes 8 bytes apart, each with the next child
/// object slot; the last is an inlined CArray of int8 with room for 8
/// elements when `last_inlined_array` is set.
fn pointerAttributes(types: *const Types, count: usize, last_inlined_array: bool) []StructAttribute {
    const attributes = std.heap.page_allocator.alloc(StructAttribute, count) catch unreachable;
    for (attributes, 0..) |*attribute, index| {
        attribute.* = .{ .location = location(attr_cptr, false, @intCast(index)), .offset = @intCast(8 * index) };
    }
    if (last_inlined_array) {
        attributes[count - 1].location = location(attr_carray, true, @intCast(count - 1));
        attributes[count - 1].member_type = types.carray_int8;
    }
    return attributes;
}

test "a read or a refusal after the first attribute leaves no block behind" {
    // The review of Task 4, m1: the first pass allocated its arrays (whether
    // each attribute has an STable, the offsets, the element sizes) at the
    // first attribute and freed them only before its own refusals; a read
    // that threw after that (a reference, a forced STable, a read past the
    // row's end) left them allocated. Rows of 8,000 attributes, so that
    // what a throw leaves shows in units of 16 KiB; the refusals that need
    // the tables (an initialize slot, a dimension) come after the read. The
    // initialize-slot refusal's row has 8,000 classes and 8,000 initialize
    // slots too, so that the name map (16 bytes a class) and the slots (4
    // bytes a slot) the second pass allocated show if either is not freed
    // (the review of Task 4's fix wave, m2).
    if (liveAllocatedBytes() == null) return error.SkipZigTest;
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const attribute_count = 8000;
    const unreadable = pointerAttributes(&types, attribute_count, false);
    unreadable[attribute_count - 1].unreadable_member_type = true;
    const outside = pointerAttributes(&types, attribute_count, false);
    outside[attribute_count - 1].offset = 64001;
    const pointers = pointerAttributes(&types, attribute_count, false);
    const with_array = pointerAttributes(&types, attribute_count, true);
    // Every slot names attribute 7998, a pointer without an STable.
    const slots_without_stable = std.heap.page_allocator.alloc(i64, attribute_count) catch unreachable;
    @memset(slots_without_stable, 7998);
    const Case = struct { row: StructRow, message: []const u8 };
    const cases = [_]Case{
        .{ .row = .{ .struct_size = 64000, .attributes = unreadable, .num_child_objs = attribute_count }, .message = "Serialization Error: Unimplemented case of read_ref" },
        .{ .row = .{ .struct_size = 64000, .attributes = outside, .num_child_objs = attribute_count }, .message = "Serialization error: CStruct's attribute 7999 lies outside the struct (offset 64001, struct size 64000)." },
        .{ .row = .{ .struct_size = 64000, .attributes = pointers, .num_child_objs = attribute_count, .written_slot_count = 3 }, .message = "Read past end of serialization data buffer" },
        .{ .row = .{ .struct_size = 64000, .attributes = pointers, .num_child_objs = attribute_count, .class_count = attribute_count, .class_key = types.key, .initialize_slots = slots_without_stable }, .message = "Serialization error: CStruct's initialize slot 7998 is an attribute without a storage type." },
        .{ .row = .{ .struct_size = 64000, .attributes = with_array, .num_child_objs = attribute_count, .tail = &.{9} }, .message = "Serialization error: CStruct's attribute 7999 has an inlined array dimension out of range (9)." },
    };
    for (cases, 0..) |case, case_index| {
        errdefer std.debug.print("case {d}\n", .{case_index});
        const result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), case.row, RowEnd{} });
        try result.expectThrew(case.message);
        try result.expectHas("state: no REPR data\n");
        try result.expectHas("blocks left: about 0 KiB");
    }
    // The same rows sound are read.
    const sound = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), StructRow{ .struct_size = 64000, .attributes = with_array, .num_child_objs = attribute_count, .tail = &.{8} }, RowEnd{} });
    try sound.expectReturned();
    try sound.expectHas("state: 8000 attributes, size 64000\n");
}

test "a row with an inlined array whose type has no element size reads no tail" {
    // The review of Task 4, m3: an inlined array whose CArray type has no
    // REPR data when the row is read has no element size. Its integer of
    // the tail was skipped and the others read, so a sound writer's
    // integers (one for every inlined array) went to the wrong arrays: here
    // the second array got the first one's 4. The record said that no tail
    // is read for such a row; now none is, and every view takes its room.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const row: StructRow = .{
        .struct_size = 8,
        .attributes = &.{
            .{ .location = location(attr_carray, true, 0), .offset = 0, .member_type = types.carray_uncomposed },
            .{ .location = location(attr_carray, true, 1), .offset = 4, .member_type = types.carray_int8 },
        },
        .num_child_objs = 2,
        .tail = &.{ 4, 2 },
    };
    const result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), row, RowEnd{} });
    try result.expectReturned();
    try result.expectHas("dimensions: none\n");
    // With both types composed, both integers are read.
    var both = row;
    both.attributes = &.{
        .{ .location = location(attr_carray, true, 0), .offset = 0, .member_type = types.carray_int8 },
        .{ .location = location(attr_carray, true, 1), .offset = 4, .member_type = types.carray_int8 },
    };
    const both_result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), both, RowEnd{} });
    try both_result.expectReturned();
    try both_result.expectHas("dimensions: 4 2\n");
}

test "each refusal of a struct row has its text, and leaves the STable without REPR data" {
    // P4's texts (section 4 of the proposal), each reached by a row with
    // one damage of the sound row. Task 4 ran three damages only.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const sound = soundRow(&types);
    var struct_size = sound;
    struct_size.struct_size = -1;
    var struct_size_large = sound;
    struct_size_large.struct_size = 2147483648;
    var struct_align = sound;
    struct_align.struct_align = -1;
    var struct_align_zero = sound;
    struct_align_zero.struct_align = 0;
    var attribute_count = sound;
    attribute_count.written_attribute_count = -1;
    var attribute_count_large = sound;
    attribute_count_large.written_attribute_count = 134217728;
    var child_count = sound;
    child_count.num_child_objs = 5;
    var child_count_short = sound;
    child_count_short.num_child_objs = 2;
    var class_count = sound;
    class_count.class_count = -1;
    var slot_count = sound;
    slot_count.written_slot_count = 5;
    var slot = sound;
    slot.initialize_slots = &.{ 0, 4 };
    var slot_negative = sound;
    slot_negative.initialize_slots = &.{-1};
    var slot_without_stable = sound;
    slot_without_stable.initialize_slots = &.{ 0, 2 };
    var dimension = sound;
    dimension.tail = &.{5};
    var dimension_negative = sound;
    dimension_negative.tail = &.{-1};

    const Case = struct { row: StructRow, message: []const u8 };
    const cases = [_]Case{
        .{ .row = struct_size, .message = "Serialization error: CStruct's struct size out of range (-1 bytes)." },
        .{ .row = struct_size_large, .message = "Serialization error: CStruct's struct size out of range (2147483648 bytes)." },
        .{ .row = struct_align, .message = "Serialization error: CStruct's struct alignment out of range (-1)." },
        .{ .row = struct_align_zero, .message = "Serialization error: CStruct's struct alignment out of range (0)." },
        .{ .row = attribute_count, .message = "Serialization error: CStruct's number of attributes out of range (-1)." },
        .{ .row = attribute_count_large, .message = "Serialization error: CStruct's number of attributes out of range (134217728)." },
        .{ .row = child_count, .message = "Serialization error: CStruct's number of child objects out of range (5)." },
        .{ .row = withAttribute(sound, 3, .{ .location = location(7, false, 2), .offset = 24, .member_type = types.carray_int8 }), .message = "Serialization error: CStruct's attribute 3 has an unknown kind (7)." },
        .{ .row = withAttribute(sound, 0, .{ .location = location(attr_in_struct, true, 32), .offset = 0, .flattened = types.int32 }), .message = "Serialization error: CStruct's attribute 0 is marked inlined with a kind that cannot be (0)." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cptr, true, 1), .offset = 16 }), .message = "Serialization error: CStruct's attribute 2 is marked inlined with a kind that cannot be (3)." },
        .{ .row = withAttribute(sound, 0, .{ .location = location(attr_in_struct, false, 16), .offset = 0, .flattened = types.int32 }), .message = "Serialization error: CStruct's attribute 0 has a width that is not its type's (16 bits)." },
        .{ .row = withAttribute(sound, 0, .{ .location = location(attr_in_struct, false, 24), .offset = 0, .flattened = types.int32 }), .message = "Serialization error: CStruct's attribute 0 has a width that is not its type's (24 bits)." },
        .{ .row = withAttribute(sound, 0, .{ .location = location(attr_in_struct, false, 32), .offset = 0 }), .message = "Serialization error: CStruct's attribute 0 is a flattened number without a storage type." },
        .{ .row = withAttribute(sound, 1, .{ .location = location(attr_string, false, 1), .offset = 8, .flattened = types.str, .member_type = types.str }), .message = "Serialization error: CStruct's attribute 1 has child object slot 1 where slot 0 is expected." },
        .{ .row = child_count_short, .message = "Serialization error: CStruct's number of child objects (2) is not the number its attributes need (3)." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cptr, false, 1), .offset = 40 }), .message = "Serialization error: CStruct's attribute 2 lies outside the struct (offset 40, struct size 28)." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cptr, false, 1), .offset = 24 }), .message = "Serialization error: CStruct's attribute 2 lies outside the struct (offset 24, struct size 28)." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cptr, false, 1), .offset = 4 }), .message = "Serialization error: CStruct's attribute 2 lies before the attribute before it (offset 4 after 8)." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cstruct, true, 1), .offset = 16, .member_type = types.cstruct_uncomposed }), .message = "Serialization error: CStruct's attribute 2 inlines a type that is not composed." },
        .{ .row = withAttribute(sound, 2, .{ .location = location(attr_cstruct, true, 1), .offset = 16, .member_type = types.int32 }), .message = "Serialization error: CStruct's attribute 2 is an inlined CStruct with a member type of REPR P6int." },
        .{ .row = class_count, .message = "Serialization error: CStruct's number of classes out of range (-1)." },
        .{ .row = slot_count, .message = "Serialization error: CStruct's number of initialize slots out of range (5)." },
        .{ .row = slot, .message = "Serialization error: CStruct's initialize slot out of range (slot 4, 4 attributes)." },
        .{ .row = slot_negative, .message = "Serialization error: CStruct's initialize slot out of range (slot -1, 4 attributes)." },
        .{ .row = slot_without_stable, .message = "Serialization error: CStruct's initialize slot 2 is an attribute without a storage type." },
        .{ .row = dimension, .message = "Serialization error: CStruct's attribute 3 has an inlined array dimension out of range (5)." },
        .{ .row = dimension_negative, .message = "Serialization error: CStruct's attribute 3 has an inlined array dimension out of range (-1)." },
    };
    for (cases, 0..) |case, case_index| {
        errdefer std.debug.print("case {d}\n", .{case_index});
        const result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCStruct), case.row, RowEnd{} });
        try result.expectThrew(case.message);
        try result.expectHas("state: no REPR data\n");
    }
    // The two other struct REPRs read the same row with their own names;
    // a CUnion's offsets may go down, and it has no tail.
    var union_row = withAttribute(sound, 2, .{ .location = location(attr_cptr, false, 1), .offset = 4 });
    union_row.tail = &.{};
    const union_result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCUnion), union_row, RowEnd{} });
    try union_result.expectReturned();
    try union_result.expectHas("state: 4 attributes, size 28\n");
    const repr_cases = [_]struct { repr_id: u32, message: []const u8 }{
        .{ .repr_id = c.MVM_REPR_ID_MVMCPPStruct, .message = "Serialization error: CPPStruct's struct size out of range (-1 bytes)." },
        .{ .repr_id = c.MVM_REPR_ID_MVMCUnion, .message = "Serialization error: CUnion's struct size out of range (-1 bytes)." },
    };
    for (repr_cases) |repr_case| {
        const result = try childRun(readStructRowInChild, .{ tc, repr_case.repr_id, struct_size, RowEnd{} });
        try result.expectThrew(repr_case.message);
        try result.expectHas("state: no REPR data\n");
    }
    const cpp_result = try childRun(readStructRowInChild, .{ tc, @as(u32, c.MVM_REPR_ID_MVMCPPStruct), sound, RowEnd{} });
    try cpp_result.expectReturned();
    try cpp_result.expectHas("dimensions: -1 -1 -1 3\n");
}

test "an inlined member whose type is not of its kind's REPR is refused (OB188)" {
    // The get and the bind of an inlined member make a view of the member
    // type's REPR over the member's room, and the reader bounds that room
    // by the kind: an inlined array has no width of its own (its room ends
    // at the next offset), a struct member the size of its type. A row
    // whose inlined member is of kind CArray with a type of another REPR
    // was read (OB188's damaged file: a P6str type; the bind then copied
    // from a value that has no struct parts); one of kind CArray with a
    // struct type got a struct view over a room the struct may not fit.
    // Each inlined kind (CArray, CStruct, CPPStruct, CUnion) is now
    // compared with the REPR of its member type, which the reader knows
    // from the type's STable (stubbed with its REPR), and a member without
    // a type is refused too: the get asks its REPR. In each of the three
    // struct REPRs, attribute 3 of the sound row is changed.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const sound = soundRow(&types);
    const Case = struct { kind: i64, member_type: ?*Object, message: []const u8 };
    const cases = [_]Case{
        .{ .kind = attr_carray, .member_type = types.str, .message = "attribute 3 is an inlined CArray with a member type of REPR P6str." },
        .{ .kind = attr_carray, .member_type = types.int8, .message = "attribute 3 is an inlined CArray with a member type of REPR P6int." },
        .{ .kind = attr_carray, .member_type = types.cstruct_uncomposed, .message = "attribute 3 is an inlined CArray with a member type of REPR CStruct." },
        .{ .kind = attr_carray, .member_type = types.key, .message = "attribute 3 is an inlined CArray with a member type of REPR P6opaque." },
        .{ .kind = attr_carray, .member_type = null, .message = "attribute 3 is an inlined CArray without a member type." },
        .{ .kind = attr_cstruct, .member_type = types.carray_int8, .message = "attribute 3 is an inlined CStruct with a member type of REPR CArray." },
        .{ .kind = attr_cstruct, .member_type = types.int32, .message = "attribute 3 is an inlined CStruct with a member type of REPR P6int." },
        .{ .kind = attr_cstruct, .member_type = types.cunion_uncomposed, .message = "attribute 3 is an inlined CStruct with a member type of REPR CUnion." },
        .{ .kind = attr_cstruct, .member_type = null, .message = "attribute 3 is an inlined CStruct without a member type." },
        .{ .kind = attr_cppstruct, .member_type = types.cstruct_uncomposed, .message = "attribute 3 is an inlined CPPStruct with a member type of REPR CStruct." },
        .{ .kind = attr_cppstruct, .member_type = types.str, .message = "attribute 3 is an inlined CPPStruct with a member type of REPR P6str." },
        .{ .kind = attr_cunion, .member_type = types.cppstruct_uncomposed, .message = "attribute 3 is an inlined CUnion with a member type of REPR CPPStruct." },
        .{ .kind = attr_cunion, .member_type = types.carray_int8, .message = "attribute 3 is an inlined CUnion with a member type of REPR CArray." },
        // A type of the kind's REPR passes this check and meets the next.
        .{ .kind = attr_cstruct, .member_type = types.cstruct_uncomposed, .message = "attribute 3 inlines a type that is not composed." },
        .{ .kind = attr_cppstruct, .member_type = types.cppstruct_uncomposed, .message = "attribute 3 inlines a type that is not composed." },
        .{ .kind = attr_cunion, .member_type = types.cunion_uncomposed, .message = "attribute 3 inlines a type that is not composed." },
    };
    const repr_ids = [_]u32{ c.MVM_REPR_ID_MVMCStruct, c.MVM_REPR_ID_MVMCPPStruct, c.MVM_REPR_ID_MVMCUnion };
    for (repr_ids) |repr_id| {
        const repr_name = std.mem.span(opsOf(tc, repr_id).name);
        for (cases, 0..) |case, case_index| {
            errdefer std.debug.print("{s}, case {d}\n", .{ repr_name, case_index });
            var row = withAttribute(sound, 3, .{ .location = location(case.kind, true, 2), .offset = 24, .member_type = case.member_type });
            if (repr_id == c.MVM_REPR_ID_MVMCUnion) row.tail = &.{};
            var message_buffer: [256]u8 = undefined;
            const message = std.fmt.bufPrint(&message_buffer, "Serialization error: {s}'s {s}", .{ repr_name, case.message }) catch unreachable;
            const result = try childRun(readStructRowInChild, .{ tc, repr_id, row, RowEnd{} });
            try result.expectThrew(message);
            try result.expectHas("state: no REPR data\n");
            if (liveAllocatedBytes() != null) try result.expectHas("blocks left: about 0 KiB");
        }
        // The sound row's inlined CArray of a CArray type is read.
        var sound_row = sound;
        if (repr_id == c.MVM_REPR_ID_MVMCUnion) sound_row.tail = &.{};
        const sound_result = try childRun(readStructRowInChild, .{ tc, repr_id, sound_row, RowEnd{} });
        try sound_result.expectReturned();
        try sound_result.expectHas("state: 4 attributes, size 28\n");
    }
}

// ---- the rows of CArray, MultiDimArray and NativeRef --------------------------------

/// What a three-number row's reader is given: integers, and the
/// references between them where the REPR's writer writes one.
const ThreeRow = struct { repr_id: u32, numbers: [3]i64 = .{ 0, 0, 0 }, reference: ?*Object = null };

/// In a child: `row` written as its REPR's `serialize_repr_data` writes
/// it (CArray: size, type, kind; MultiDimArray: count, type when the count
/// is positive; NativeRef: three integers) and read by its
/// `deserialize_repr_data` into an STable without REPR data.
fn readThreeRowInChild(tc: *c.MVMThreadContext, row: ThreeRow) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    const writer = row_writer.serializationWriter();
    switch (row.repr_id) {
        c.MVM_REPR_ID_MVMCArray => {
            c.MVM_serialization_write_int(tc, writer, row.numbers[0]);
            c.MVM_serialization_write_ref(tc, writer, row.reference);
            c.MVM_serialization_write_int(tc, writer, row.numbers[1]);
        },
        c.MVM_REPR_ID_MultiDimArray => {
            c.MVM_serialization_write_int(tc, writer, row.numbers[0]);
            if (row.numbers[0] > 0) c.MVM_serialization_write_ref(tc, writer, row.reference);
        },
        else => for (row.numbers) |number| c.MVM_serialization_write_int(tc, writer, number),
    }
    const bytes = rowBytes(&row_writer, .{});
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, bytes, bytes.len);
    child_read_st = std.mem.zeroes(c.MVMSTable);
    child_read_st.REPR = opsOf(tc, row.repr_id);
    int_test.child_exit_report = &reportReprDataHeld;
    opsOf(tc, row.repr_id).deserialize_repr_data.?(tc, &child_read_st, row_reader.reader);
}

fn reportReprDataHeld() void {
    childPrint("state: {s}\n", .{if (child_read_st.REPR_data == null) "no REPR data" else "REPR data"});
}

test "each refusal of a CArray, MultiDimArray or NativeRef row has its text" {
    // P4's texts for the three readers whose row is a few numbers: read
    // into locals, checked, then allocated. Task 4 wrote no damaged row of
    // these (the review's "not checked").
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const carray = c.MVM_REPR_ID_MVMCArray;
    const multidim = c.MVM_REPR_ID_MultiDimArray;
    const nativeref = c.MVM_REPR_ID_NativeRef;
    // CArray's numbers are size, kind; kind 1 is numeric, 2 string.
    const Case = struct { row: ThreeRow, message: ?[]const u8, state: []const u8 = "state: no REPR data\n" };
    const cases = [_]Case{
        .{ .row = .{ .repr_id = carray, .numbers = .{ 1, 1, 0 }, .reference = types.int8 }, .message = null, .state = "state: REPR data\n" },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 8, 2, 0 }, .reference = types.str }, .message = null, .state = "state: REPR data\n" },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 1, 0, 0 }, .reference = types.int8 }, .message = "Serialization error: CArray's element kind out of range (0)." },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 1, 8, 0 }, .reference = types.int8 }, .message = "Serialization error: CArray's element kind out of range (8)." },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 3, 1, 0 }, .reference = types.int8 }, .message = "Serialization error: CArray's element size out of range (3 bytes)." },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 4, 2, 0 }, .reference = types.str }, .message = "Serialization error: CArray's element size out of range (4 bytes)." },
        .{ .row = .{ .repr_id = carray, .numbers = .{ 1, 1, 0 } }, .message = "Serialization error: CArray has no element type." },
        .{ .row = .{ .repr_id = multidim, .numbers = .{ 0, 0, 0 } }, .message = null },
        .{ .row = .{ .repr_id = multidim, .numbers = .{ 2, 0, 0 }, .reference = types.int8 }, .message = null, .state = "state: REPR data\n" },
        .{ .row = .{ .repr_id = multidim, .numbers = .{ -1, 0, 0 } }, .message = "Serialization error: MultiDimArray's number of dimensions out of range (-1)." },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 0, 0, 0 } }, .message = null },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 1, 1, 0 } }, .message = null, .state = "state: REPR data\n" },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 4, 1, 0 } }, .message = "Serialization error: NativeRef's primitive type out of range (4)." },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 1, 0, 0 } }, .message = "Serialization error: NativeRef's reference kind out of range (0)." },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 1, 5, 0 } }, .message = "Serialization error: NativeRef's reference kind out of range (5)." },
        .{ .row = .{ .repr_id = nativeref, .numbers = .{ 1, 1, 2 } }, .message = "Serialization error: NativeRef's unsigned flag out of range (2)." },
    };
    for (cases, 0..) |case, case_index| {
        errdefer std.debug.print("case {d}\n", .{case_index});
        const result = try childRun(readThreeRowInChild, .{ tc, case.row });
        if (case.message) |message| try result.expectThrew(message) else try result.expectReturned();
        try result.expectHas(case.state);
    }
}

// ---- the body of a NativeCall site ---------------------------------------------------

/// A NativeCall body as `serialize` writes it, number by number.
const CallRow = struct {
    convention: i64 = 0,
    /// The count written; that of `arg_types` when null.
    written_arg_count: ?i64 = null,
    ret_type: i64 = c.MVM_NATIVECALL_ARG_INT,
    arg_types: []const i64 = &.{c.MVM_NATIVECALL_ARG_INT},
    variadic: i64 = 0,
};

/// The site the child reads a body into.
var child_site: ?*Object = null;

fn reportSite() void {
    const site = child_site orelse return;
    const body: *const c.MVMNativeCallBody = @ptrCast(@alignCast(bodyOf(site)));
    childPrint("site: {d} arguments, {s}\n", .{ body.num_args, if (body.sym_name == null) "no symbol" else "a symbol" });
}

/// In a child: `row` written and read by NativeCall's `deserialize` into
/// a new site.
fn readCallRowInChild(tc: *c.MVMThreadContext, types: Types, row: CallRow) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    const writer = row_writer.serializationWriter();
    c.MVM_serialization_write_cstr(tc, writer, "libkb");
    c.MVM_serialization_write_cstr(tc, writer, "kb_symbol");
    c.MVM_serialization_write_int(tc, writer, row.convention);
    c.MVM_serialization_write_int(tc, writer, row.written_arg_count orelse @as(i64, @intCast(row.arg_types.len)));
    c.MVM_serialization_write_int(tc, writer, row.ret_type);
    for (row.arg_types) |arg_type| c.MVM_serialization_write_int(tc, writer, arg_type);
    for (row.arg_types) |_| c.MVM_serialization_write_ref(tc, writer, null);
    c.MVM_serialization_write_ref(tc, writer, null);
    c.MVM_serialization_write_ref(tc, writer, null);
    c.MVM_serialization_write_int(tc, writer, row.variadic);
    const bytes = rowBytes(&row_writer, .{});
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, bytes, bytes.len);
    const site = c.MVM_repr_alloc_init(tc, types.native_call);
    child_site = site;
    int_test.child_exit_report = &reportSite;
    site.*.st.*.REPR.*.deserialize.?(tc, site.*.st, site, bodyOf(site), row_reader.reader);
}

test "each refusal of a NativeCall body has its text, and leaves the site empty" {
    // P4's texts for the NativeCall REPR's reader (two passes; the first
    // keeps nothing). Task 4 wrote no damaged body.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const Case = struct { row: CallRow, message: ?[]const u8, state: []const u8 = "site: 0 arguments, no symbol\n" };
    const cases = [_]Case{
        .{ .row = .{}, .message = null, .state = "site: 1 arguments, a symbol\n" },
        .{ .row = .{ .convention = -1 }, .message = "Serialization error: NativeCall's calling convention out of range (-1)." },
        .{ .row = .{ .convention = 32768 }, .message = "Serialization error: NativeCall's calling convention out of range (32768)." },
        .{ .row = .{ .written_arg_count = -1, .arg_types = &.{} }, .message = "Serialization error: NativeCall's number of arguments out of range (-1)." },
        .{ .row = .{ .written_arg_count = 32768, .arg_types = &.{} }, .message = "Serialization error: NativeCall's number of arguments out of range (32768)." },
        .{ .row = .{ .ret_type = 46 }, .message = "Serialization error: NativeCall's return type out of range (46)." },
        .{ .row = .{ .ret_type = 512 }, .message = "Serialization error: NativeCall's return type out of range (512)." },
        .{ .row = .{ .arg_types = &.{ c.MVM_NATIVECALL_ARG_INT, c.MVM_NATIVECALL_ARG_VOID } }, .message = "Serialization error: NativeCall's argument 1 has a type out of range (0)." },
        .{ .row = .{ .variadic = 2 }, .message = "Serialization error: NativeCall's variadic flag out of range (2)." },
    };
    for (cases, 0..) |case, case_index| {
        errdefer std.debug.print("case {d}\n", .{case_index});
        const result = try childRun(readCallRowInChild, .{ tc, types, case.row });
        if (case.message) |message| try result.expectThrew(message) else try result.expectReturned();
        try result.expectHas(case.state);
    }
}

// ---- the slot a name map gives (OB103) ------------------------------------------------

/// In a child: a type of the struct REPR `repr_id` read from a row of two
/// int32 attributes `$!a` (at 0) and `$!b` (at 4) of one class, whose name
/// map is then made by hand: `$!a` gives `a_slot`, `$!b` slot 1. An object
/// of it has `$!b` bound to 42 by name; then `$!a` is got by name, and
/// `$!b` is got with the hint `b_hint`.
fn slotInChild(tc: *c.MVMThreadContext, types: Types, repr_id: u32, a_slot: i64, b_hint: i64) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const boot_types = &tc.instance.*.boot_types;
    var row_writer: RowWriter = undefined;
    row_writer.init(tc);
    writeStructRow(tc, &row_writer, .{
        .struct_size = 8,
        .struct_align = 4,
        .attributes = &.{
            .{ .location = location(attr_in_struct, false, 32), .offset = 0, .flattened = types.int32 },
            .{ .location = location(attr_in_struct, false, 32), .offset = if (repr_id == c.MVM_REPR_ID_MVMCUnion) 0 else 4, .flattened = types.int32 },
        },
        .num_child_objs = 0,
        .class_count = 1,
        .class_key = types.key,
    });
    const bytes = rowBytes(&row_writer, .{});
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, bytes, bytes.len);
    const struct_type: *Object = opsOf(tc, repr_id).type_object_for.?(tc, null);
    const st: *c.MVMSTable = struct_type.st;
    opsOf(tc, repr_id).deserialize_repr_data.?(tc, st, row_reader.reader);
    const repr_data: *StructReprData = @ptrCast(@alignCast(st.REPR_data));
    const name_map = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, name_map, vmString(tc, "$!a"), c.MVM_repr_box_int(tc, boot_types.BOOTInt, a_slot));
    c.MVM_repr_bind_key_o(tc, name_map, vmString(tc, "$!b"), c.MVM_repr_box_int(tc, boot_types.BOOTInt, 1));
    repr_data.name_to_index_mapping[0].name_map = name_map;

    const object = c.MVM_repr_alloc_init(tc, struct_type);
    const attr_funcs = &st.REPR.*.attr_funcs;
    attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), types.key, vmString(tc, "$!b"), c.MVM_NO_HINT, .{ .i64 = 42 }, c.MVM_reg_int64);
    var value: c.MVMRegister = undefined;
    attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), types.key, vmString(tc, "$!b"), b_hint, &value, c.MVM_reg_int64);
    childPrint("$!b with hint {d}: {d}\n", .{ b_hint, value.i64 });
    attr_funcs.get_attribute.?(tc, st, object, bodyOf(object), types.key, vmString(tc, "$!a"), c.MVM_NO_HINT, &value, c.MVM_reg_int64);
    childPrint("$!a: {d}\n", .{value.i64});
    attr_funcs.bind_attribute.?(tc, st, object, bodyOf(object), types.key, vmString(tc, "$!a"), c.MVM_NO_HINT, .{ .i64 = 7 }, c.MVM_reg_int64);
    childPrint("$!a bound\n", .{});
}

test "a slot a name map gives outside the attributes is refused, and a hint outside them is looked up (OB103)" {
    // P4 (I3): the slot is bounded where it is used, as the 64-bit value
    // the map answers, in the three struct REPRs; a hint that is no slot
    // is looked up by name. Task 4 ran no program against it.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const types = Types.make(tc);

    const ReprCase = struct { repr_id: u32, name: []const u8 };
    const repr_cases = [_]ReprCase{
        .{ .repr_id = c.MVM_REPR_ID_MVMCStruct, .name = "CStruct" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCPPStruct, .name = "CPPStruct" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCUnion, .name = "CUnion" },
    };
    var message_buffer: [160]u8 = undefined;
    for (repr_cases) |repr_case| {
        errdefer std.debug.print("{s}\n", .{repr_case.name});
        // A sound map, and a hint of the number of attributes: `$!b` is
        // looked up by name.
        const sound = try childRun(slotInChild, .{ tc, types, repr_case.repr_id, 0, 2 });
        try sound.expectReturned();
        try sound.expectHas("$!b with hint 2: 42\n");
        try sound.expectHas("$!a bound\n");
        // The hint 1 is the slot.
        const hinted = try childRun(slotInChild, .{ tc, types, repr_case.repr_id, 0, 1 });
        try hinted.expectHas("$!b with hint 1: 42\n");
        for ([_]i64{ 2, 1 << 32, -1 }) |a_slot| {
            errdefer std.debug.print("slot {d}\n", .{a_slot});
            const result = try childRun(slotInChild, .{ tc, types, repr_case.repr_id, a_slot, c.MVM_NO_HINT });
            try result.expectHas("$!b with hint -1: 42\n");
            try result.expectThrew(try std.fmt.bufPrint(&message_buffer, "{s}: attribute slot out of range (slot {d}, 2 attributes)", .{ repr_case.name, a_slot }));
        }
    }
}

// ---- the cast ----------------------------------------------------------------------

/// An integer storage spec of a width no case of the cast is for (24 bits),
/// signed or not, which no REPR reports.
var spec_of_odd_width: c.MVMStorageSpec = undefined;

fn specOfOddWidth(_: [*c]c.MVMThreadContext, _: [*c]c.MVMSTable) callconv(.c) [*c]const c.MVMStorageSpec {
    return &spec_of_odd_width;
}

/// P6int's functions with `specOfOddWidth` for the storage spec.
var repr_of_odd_width: c.MVMREPROps = undefined;

/// In a child: a cast of a CPointer to 8 bytes to `target_type` through
/// the spec of `target_spec`.
fn castInChild(tc: *c.MVMThreadContext, target_spec: *Object, target_type: *Object) void {
    c.MVM_gc_allocate_gen2_default_set(tc);
    const bytes = std.heap.page_allocator.alloc(u8, 8) catch unreachable;
    @memset(bytes, 7);
    const pointer_type: *Object = opsOf(tc, c.MVM_REPR_ID_MVMCPointer).type_object_for.?(tc, null);
    const pointer = c.MVM_repr_alloc_init(tc, pointer_type);
    const pointer_body: *c.MVMCPointerBody = @ptrCast(@alignCast(bodyOf(pointer)));
    pointer_body.ptr = bytes.ptr;
    _ = c.MVM_nativecall_cast(tc, target_spec, target_type, pointer);
    childPrint("cast\n", .{});
}

test "a cast to an integer box of a width the cast has no case for is an internal error (P3)" {
    // The review of Task 4, m2: P3 made 64 a case of the integer arms of
    // the cast to a P6opaque box and the default the existing "Internal
    // error: unhandled target type". The default read 8 bytes for any
    // width. No REPR reports another width, so the spec here is one of
    // P6int whose STable is given a table with another get_storage_spec.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);

    const integer_ops = opsOf(tc, c.MVM_REPR_ID_P6int);
    repr_of_odd_width = integer_ops.*;
    repr_of_odd_width.get_storage_spec = &specOfOddWidth;
    const odd_type: *Object = integer_ops.*.type_object_for.?(tc, null);
    odd_type.st.*.REPR = &repr_of_odd_width;
    // The collector frees the STable through the table it has.
    defer odd_type.st.*.REPR = integer_ops;
    const box_type: *Object = opsOf(tc, c.MVM_REPR_ID_P6opaque).type_object_for.?(tc, null);

    for ([_]u8{ 0, 1 }) |is_unsigned| {
        errdefer std.debug.print("unsigned {d}\n", .{is_unsigned});
        spec_of_odd_width = std.mem.zeroes(c.MVMStorageSpec);
        spec_of_odd_width.inlineable = c.MVM_STORAGE_SPEC_INLINED;
        spec_of_odd_width.bits = 24;
        spec_of_odd_width.@"align" = 4;
        spec_of_odd_width.boxed_primitive = c.MVM_STORAGE_SPEC_BP_INT;
        spec_of_odd_width.can_box = c.MVM_STORAGE_SPEC_CAN_BOX_INT;
        spec_of_odd_width.is_unsigned = is_unsigned;
        const result = try childRun(castInChild, .{ tc, odd_type, box_type });
        try result.expectThrew("Internal error: unhandled target type");
    }
}

/// P6num's functions with `specOfOddWidth` for the storage spec.
var repr_of_odd_num_width: c.MVMREPROps = undefined;

test "a cast to a num box of a width the cast has no case for is an internal error (P3)" {
    // The review of Task 4's fix wave, m1: the num switches of the P6opaque
    // and P6num arms kept "case 64: default:", so a num of any width but 32
    // read 8 bytes. P6num composes 32 and 64 only, so the spec here is one
    // of P6num whose STable is given a table with another get_storage_spec
    // (16 bits). The box of the P6num arm is a P6num type composed to 64.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const str_consts = &tc.instance.*.str_consts;
    const boot_types = &tc.instance.*.boot_types;

    const num_ops = opsOf(tc, c.MVM_REPR_ID_P6num);
    repr_of_odd_num_width = num_ops.*;
    repr_of_odd_num_width.get_storage_spec = &specOfOddWidth;
    const odd_num_type: *Object = num_ops.*.type_object_for.?(tc, null);
    odd_num_type.st.*.REPR = &repr_of_odd_num_width;
    // The collector frees the STable through the table it has.
    defer odd_num_type.st.*.REPR = num_ops;

    const num_box_type: *Object = num_ops.*.type_object_for.?(tc, null);
    const float_info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, float_info, str_consts.bits, c.MVM_repr_box_int(tc, boot_types.BOOTInt, 64));
    const info = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    c.MVM_repr_bind_key_o(tc, info, str_consts.float_str, float_info);
    c.MVM_repr_compose(tc, num_box_type, info);
    const opaque_box_type: *Object = opsOf(tc, c.MVM_REPR_ID_P6opaque).type_object_for.?(tc, null);

    spec_of_odd_width = std.mem.zeroes(c.MVMStorageSpec);
    spec_of_odd_width.inlineable = c.MVM_STORAGE_SPEC_INLINED;
    spec_of_odd_width.bits = 16;
    spec_of_odd_width.@"align" = 2;
    spec_of_odd_width.boxed_primitive = c.MVM_STORAGE_SPEC_BP_NUM;
    spec_of_odd_width.can_box = c.MVM_STORAGE_SPEC_CAN_BOX_NUM;
    // Both arms run, so that a failure names each arm that fails.
    var failed_arms: usize = 0;
    for ([_]*Object{ opaque_box_type, num_box_type }, [_][]const u8{ "P6opaque", "P6num" }) |box_type, arm_name| {
        const result = try childRun(castInChild, .{ tc, odd_num_type, box_type });
        result.expectThrew("Internal error: unhandled target type") catch {
            std.debug.print("arm {s}\n", .{arm_name});
            failed_arms += 1;
        };
    }
    try expectEqual(@as(usize, 0), failed_arms);
}

// ---- the rows the writer writes: Q1g (i-b)'s condition -----------------------------

/// The instance's REPR tables, and the copies the reader of the round trip
/// below reads through, whose `deserialize_repr_data` notes where each read
/// of an STable row ends (`notedDeserializeReprData`).
var library_tables: [c.MVM_REPR_MAX_COUNT]?*const c.MVMREPROps = @splat(null);
var noting_tables: [c.MVM_REPR_MAX_COUNT]c.MVMREPROps = undefined;

/// One read of an STable row's REPR data: where it ended, and where the row
/// ends as the reader sees it (`stables_row_end`: the next row's start, or
/// the end of the STables data for the last row of a file).
const RowRead = struct {
    stable_index: i64,
    repr_id: u32,
    read_end: i32,
    row_end: i32,
    /// Every byte from the read's end to the row's end is zero.
    rest_is_zero: bool,
};
var row_reads: [64]RowRead = undefined;
var row_read_count: usize = 0;

fn notedDeserializeReprData(tc: [*c]c.MVMThreadContext, st: [*c]c.MVMSTable, reader: [*c]c.MVMSerializationReader) callconv(.c) void {
    const repr_id: u32 = st.*.REPR.*.ID;
    library_tables[repr_id].?.deserialize_repr_data.?(tc, st, reader);
    // Only a read of an STable row is noted.
    if (@intFromPtr(reader.*.cur_read_buffer) != @intFromPtr(&reader.*.root.stables_data)) return;
    const read_end: i32 = reader.*.cur_read_offset.*;
    const row_end: i32 = reader.*.stables_row_end;
    const buffer = reader.*.cur_read_buffer.*;
    var rest_is_zero = true;
    var offset = read_end;
    while (offset < row_end) : (offset += 1) {
        if (buffer[@intCast(offset)] != 0) rest_is_zero = false;
    }
    if (row_read_count == row_reads.len) return;
    row_reads[row_read_count] = .{
        .stable_index = c.MVM_sc_find_stable_idx(tc, reader.*.root.sc, st),
        .repr_id = repr_id,
        .read_end = read_end,
        .row_end = row_end,
        .rest_is_zero = rest_is_zero,
    };
    row_read_count += 1;
}

/// Reads `row` into the STable of `struct_type` (a CStruct or CPPStruct
/// type object, not composed), so that the type holds what a compose would
/// have made of the row. The row's references are written into `sc`, where
/// the writer finds the types they name.
fn readStructRowInto(tc: *c.MVMThreadContext, sc: *c.MVMSerializationContext, struct_type: *Object, repr_id: u32, row: StructRow) void {
    const boot_types = &tc.instance.*.boot_types;
    var row_writer: RowWriter = .{ .sc = sc, .grow = undefined };
    row_writer.grow.init();
    defer row_writer.grow.deinit();
    const writer = row_writer.serializationWriter();
    writer.root.version = row_version;
    writer.root.sc = sc;
    writer.root.string_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    c.MVM_repr_push_s(tc, writer.root.string_heap, null);
    writer.seen_strings = c.MVM_repr_alloc_init(tc, boot_types.BOOTHash);
    writeStructRow(tc, &row_writer, row);
    const written = row_writer.written();
    var row_reader: RowReader = undefined;
    row_reader.init(&row_writer, written, written.len);
    defer c.MVM_free(row_reader.reader);
    opsOf(tc, repr_id).deserialize_repr_data.?(tc, struct_type.st, row_reader.reader);
}

test "the writer ends each STable row where the next begins, the last before the padding (Q1g (i-b))" {
    // Ruling Q1g (i-b) (traces llm/bench/kb-nativecall-proposal.md, Q1g)
    // keeps the dimensions of a struct's inlined arrays in a tail after its
    // REPR data, which a reader of before the tail never reaches. It rests
    // on two properties of the writer that the format does not state: the
    // REPR data is the last thing in an STable's row, and the rows are
    // written one after another in index order. A struct reader takes the
    // bytes from the end of its REPR data to the row's end (the next row's
    // start) as the tail, so a row followed by anything else would be read
    // with a wrong tail, and without an error. kb-nativecall.md section 2
    // proved the two properties with a probe that was not kept (the final
    // review's m5).
    //
    // This writes a context with the real writer (MVM_serialization_
    // serialize) and reads it back with the real reader, through REPR
    // tables that note where each read of a row's REPR data ends. Six
    // STables: a CStruct first, a CPPStruct in the middle and a CStruct
    // last, each with inlined arrays, and between them the types they name.
    // Every row but the last must end exactly where the next begins; the
    // last is followed only by the padding of the STables data (zero
    // bytes, fewer than 8). Each struct is read back with the dimensions of
    // its tail.
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;
    c.MVM_gc_allocate_gen2_default_set(tc);
    defer c.MVM_gc_allocate_gen2_default_clear(tc);
    const boot_types = &tc.instance.*.boot_types;

    // The writer boxes a string's heap index in the int box type of the
    // language of the running compilation unit, and the reader clears that
    // unit's serialized data. No interpreter runs here, so the test gives
    // a unit of its own.
    const comp_unit: *c.MVMCompUnit = @ptrCast(@alignCast(c.MVM_repr_alloc_init(tc, boot_types.BOOTCompUnit)));
    comp_unit.body.hll_config = c.MVM_hll_get_config_for(tc, vmString(tc, "nativecall-test"));
    var current_comp_unit: [*c]c.MVMCompUnit = comp_unit;
    const interp_cu = tc.interp_cu;
    tc.interp_cu = &current_comp_unit;
    defer tc.interp_cu = interp_cu;

    const types = Types.make(tc);
    const sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "nativecall-test-q1g-writer"))));
    c.MVM_sc_set_description(tc, sc, vmString(tc, "q1g writer"));
    const first_struct: *Object = opsOf(tc, c.MVM_REPR_ID_MVMCStruct).type_object_for.?(tc, null);
    const middle_struct: *Object = opsOf(tc, c.MVM_REPR_ID_MVMCPPStruct).type_object_for.?(tc, null);
    const last_struct: *Object = opsOf(tc, c.MVM_REPR_ID_MVMCStruct).type_object_for.?(tc, null);
    // Every STable in the context before the writer runs, in this order, so
    // that it adds none (a type it meets that has no context goes to the
    // end). Each has a HOW, the VM's KnowHOW, which the writer writes as a
    // reference into the VM's own context.
    const in_order = [_]*Object{ first_struct, types.int8, types.int32, types.carray_int8, middle_struct, last_struct };
    for (in_order, 0..) |type_object, index| {
        type_object.st.*.HOW = tc.instance.*.KnowHOW;
        c.MVM_sc_push_stable(tc, sc, type_object.st);
        c.MVM_sc_set_stable_sc(tc, type_object.st, sc);
        c.MVM_sc_set_idx_in_sc(&type_object.st.*.header, @intCast(index));
    }

    // An array of int8 has a room of 4 here, declared with 3; then an
    // int32.
    readStructRowInto(tc, sc, first_struct, c.MVM_REPR_ID_MVMCStruct, .{
        .struct_size = 8,
        .struct_align = 4,
        .attributes = &.{
            .{ .location = location(attr_carray, true, 0), .offset = 0, .member_type = types.carray_int8 },
            .{ .location = location(attr_in_struct, false, 32), .offset = 4, .flattened = types.int32 },
        },
        .num_child_objs = 1,
        .tail = &.{3},
    });
    // An int32, then an array with a room of 8, declared with 5.
    readStructRowInto(tc, sc, middle_struct, c.MVM_REPR_ID_MVMCPPStruct, .{
        .struct_size = 12,
        .struct_align = 4,
        .attributes = &.{
            .{ .location = location(attr_in_struct, false, 32), .offset = 0, .flattened = types.int32 },
            .{ .location = location(attr_carray, true, 0), .offset = 4, .member_type = types.carray_int8 },
        },
        .num_child_objs = 1,
        .tail = &.{5},
    });
    // Two arrays with a room of 8 each, declared with 2 and 6.
    readStructRowInto(tc, sc, last_struct, c.MVM_REPR_ID_MVMCStruct, .{
        .struct_size = 16,
        .attributes = &.{
            .{ .location = location(attr_carray, true, 0), .offset = 0, .member_type = types.carray_int8 },
            .{ .location = location(attr_carray, true, 1), .offset = 8, .member_type = types.carray_int8 },
        },
        .num_child_objs = 2,
        .tail = &.{ 2, 6 },
    });

    const writer_heap = c.MVM_repr_alloc_init(tc, boot_types.BOOTStrArray);
    const serialized: *c.MVMString = @ptrCast(c.MVM_serialization_serialize(tc, sc, writer_heap, null));
    try expectEqual(@as(u64, in_order.len), sc.body.*.num_stables);

    // The reader reads through the noting tables from here.
    const repr_count: usize = tc.instance.*.num_reprs;
    for (0..repr_count) |repr_id| {
        const library_table = tc.instance.*.repr_vtables[repr_id];
        library_tables[repr_id] = library_table;
        noting_tables[repr_id] = library_table.*;
        if (library_table.*.deserialize_repr_data != null) noting_tables[repr_id].deserialize_repr_data = &notedDeserializeReprData;
        tc.instance.*.repr_vtables[repr_id] = &noting_tables[repr_id];
    }
    // The STables the reader made keep the noting tables, which stay.
    defer for (0..repr_count) |repr_id| {
        tc.instance.*.repr_vtables[repr_id] = library_tables[repr_id];
    };
    const read_sc: *c.MVMSerializationContext = @ptrCast(@alignCast(c.MVM_sc_create(tc, vmString(tc, "nativecall-test-q1g-reader"))));
    row_read_count = 0;
    c.MVM_serialization_deserialize(tc, read_sc, writer_heap, c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), c.MVM_repr_alloc_init(tc, boot_types.BOOTArray), serialized);
    try expectEqual(@as(u64, in_order.len), read_sc.body.*.num_stables);
    for (0..in_order.len) |index| _ = c.MVM_sc_get_stable(tc, read_sc, @intCast(index));

    var rows_read: [in_order.len]bool = @splat(false);
    for (row_reads[0..row_read_count]) |row_read| {
        errdefer std.debug.print("row {d} (REPR {d}): read to {d}, row ends at {d}, rest zero {}\n", .{ row_read.stable_index, row_read.repr_id, row_read.read_end, row_read.row_end, row_read.rest_is_zero });
        const index: usize = @intCast(row_read.stable_index);
        try expectEqual(in_order[index].st.*.REPR.*.ID, row_read.repr_id);
        rows_read[index] = true;
        if (index + 1 < in_order.len) {
            try expectEqual(row_read.row_end, row_read.read_end);
        } else {
            try expect(row_read.read_end <= row_read.row_end);
            try expect(row_read.row_end - row_read.read_end < 8);
            try expect(row_read.rest_is_zero);
        }
    }
    for (rows_read) |was_read| try expect(was_read);

    const read_first: *const StructReprData = @ptrCast(@alignCast(c.MVM_sc_get_stable(tc, read_sc, 0).*.REPR_data));
    try std.testing.expectEqualSlices(i32, &.{ 3, -1 }, read_first.inlined_array_dimensions[0..2]);
    const read_middle: *const c.MVMCPPStructREPRData = @ptrCast(@alignCast(c.MVM_sc_get_stable(tc, read_sc, 4).*.REPR_data));
    try std.testing.expectEqualSlices(i32, &.{ -1, 5 }, read_middle.inlined_array_dimensions[0..2]);
    const read_last: *const StructReprData = @ptrCast(@alignCast(c.MVM_sc_get_stable(tc, read_sc, 5).*.REPR_data));
    try std.testing.expectEqualSlices(i32, &.{ 2, 6 }, read_last.inlined_array_dimensions[0..2]);
}

// OB193 (traces llm/bench/cfix-open-bugs.md): the reader stubs an object of
// a type whose STable it has only stubbed, with the size of
// `deserialize_stable_size` and no REPR data; when the STable's row is
// refused, the object stays without it. The per-object hooks the collector
// and the heap snapshot call (`gc_mark`, `unmanaged_size`) read the REPR
// data at once in these REPRs, and crashed on such an object. Now they
// return first: the object's body is zeroed and holds nothing.

/// Which hook a child calls.
const ObjectHook = enum { gc_mark, unmanaged_size };

/// In a child: an object of a fresh STable of the REPR `repr_id`, sized by
/// the REPR's `deserialize_stable_size` (which reads nothing for these
/// REPRs) and without REPR data, as the reader leaves it; `hook` is called
/// on it and what it did is printed.
fn objectHookWithoutReprDataInChild(tc: *c.MVMThreadContext, repr_id: u32, hook: ObjectHook) void {
    const ops = opsOf(tc, repr_id);
    c.MVM_gc_allocate_gen2_default_set(tc);
    const st: *c.MVMSTable = c.MVM_gc_allocate_stable(tc, ops, null);
    ops.deserialize_stable_size.?(tc, st, null);
    const stub_object: *Object = c.MVM_gc_allocate_object(tc, st);
    c.MVM_gc_allocate_gen2_default_clear(tc);
    childPrint("REPR data: {s}\n", .{if (st.REPR_data == null) "none" else "some"});
    switch (hook) {
        .gc_mark => {
            const worklist = c.MVM_gc_worklist_create(tc, 1);
            ops.gc_mark.?(tc, st, bodyOf(stub_object), worklist);
            childPrint("gc_mark: {d} items\n", .{worklist.*.items});
            c.MVM_gc_worklist_destroy(tc, worklist);
        },
        .unmanaged_size => childPrint("unmanaged_size: {d}\n", .{ops.unmanaged_size.?(tc, st, bodyOf(stub_object))}),
    }
}

test "the collector's hooks of an object whose STable has no REPR data read none (OB193)" {
    const instance = c.MVM_vm_create_instance();
    defer c.MVM_vm_destroy_instance(instance);
    const tc: *c.MVMThreadContext = instance.*.main_thread;

    const Row = struct { repr_id: u32, hook: ObjectHook, printed: []const u8 };
    const rows = [_]Row{
        .{ .repr_id = c.MVM_REPR_ID_NativeRef, .hook = .gc_mark, .printed = "gc_mark: 0 items\n" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCStruct, .hook = .gc_mark, .printed = "gc_mark: 0 items\n" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCPPStruct, .hook = .gc_mark, .printed = "gc_mark: 0 items\n" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCUnion, .hook = .gc_mark, .printed = "gc_mark: 0 items\n" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCStruct, .hook = .unmanaged_size, .printed = "unmanaged_size: 0\n" },
        .{ .repr_id = c.MVM_REPR_ID_MVMCArray, .hook = .unmanaged_size, .printed = "unmanaged_size: 0\n" },
    };
    for (rows, 0..) |row, row_index| {
        errdefer std.debug.print("row {d}\n", .{row_index});
        const result = try childRun(objectHookWithoutReprDataInChild, .{ tc, row.repr_id, row.hook });
        try result.expectHas("REPR data: none\n");
        try result.expectHas(row.printed);
        try result.expectReturned();
    }
}
