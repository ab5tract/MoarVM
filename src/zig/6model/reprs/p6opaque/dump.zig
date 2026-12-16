//! `MVM_dump_p6opaque(tc, obj)`: prints a P6opaque object to stderr, its
//! type and every attribute with its value, in the shape of a constructor
//! call. It is called from a debugger and by nothing in the VM, and no
//! header declares it. The port of `dump_p6opaque` and `MVM_dump_p6opaque`
//! of src/6model/reprs/P6opaque.c (2978-3140), which the C compiles under
//! `DEBUG_HELPERS`.
//!
//! In gdb the call is `call (void)MVM_dump_p6opaque(tc, obj)`. The cast is
//! for a build whose Zig object has no debug info (a zig build strips it
//! unless -Dstrip=false or -Doptimize=debug): gdb then does not know what
//! the function returns and refuses the plain call ("has unknown return
//! type; cast the call to its declared return type"). With debug info, as
//! on a `perl Configure.pl --debug --zig` build, the plain `call
//! MVM_dump_p6opaque(tc, obj)` that the C's dump answers works too. It did
//! not while the Debug object was made by Zig's own backend, which
//! describes `void` to the debugger as an unspecified type
//! (build/zig/zigimpl.zig has the object built by LLVM since; traces
//! llm/bench/po-dump.md).
//!
//! The file is analysed only with `-Ddebug-helpers` (src/zig/root.zig
//! imports it then, where P6opaque is Zig; Zig loads the file in every
//! build, because the import names it) and exports the one symbol. The zig
//! build defines no `DEBUG_HELPERS`, so where P6opaque is C a zig build has
//! no dump.
//!
//! What it prints, format string by format string as the C: `Type.new(`,
//! then per class of the name map that has attributes "#`(from Class) " and
//! its attributes, `, ` between the attributes of the type, and `)`. An
//! attribute is its name and
//!
//! - for a reference: nothing for NULL; `=` and the dump of the object for
//!   a P6opaque, or `=<already seen>` for one this dump has met; `=%p %s
//!   (%s/cuuid %s)` for a code object (its address, its name, its frame's
//!   name and compilation unit's id); `=%s (%s) %p` for any other object
//!   (its REPR's name, its type's debug name, its address);
//! - for a flattened string `='%s'`, cut at 256 bytes with the length
//!   after it; for a P6int `=` and the number; for a big integer `=0x` and
//!   its hexadecimal digits, or `=%d (small)`; for any other flattened
//!   type `[offset]=` and the type's debug name.
//!
//! A type object is `(Type)`, and an object of a type without REPR data its
//! type's debug name. The outermost object's line ends with a newline.
//!
//! Four things were not the C's when the port was made, each a defect of
//! the C that the port did not copy. The C has had each fixed since, to
//! what is here (OB228 to OB231 of traces llm/bench/cfix-open-bugs.md;
//! llm/bench/po-dump.md; the tests of test/p6opaque_test.zig after the
//! first hold the three that show in the output):
//!
//! - before 6a13e4869 the C read the pointer to a replaced body before it
//!   asked whether the object is concrete, so from the memory after a type
//!   object; `dumpObject` reads it for a concrete object only;
//! - before 1adadb866 the C printed whatever has the code REPR as a code
//!   object, and so read a static frame and names from the memory after a
//!   code type object, or through the NULL frame of a code object that was
//!   only allocated; `printReference` prints those two as any other
//!   object;
//! - before d9ba7d382 the C read every P6int attribute as signed, so an
//!   unsigned one whose highest bit is set was printed negative;
//!   `printFlattened` reads and prints an unsigned type's value as
//!   unsigned;
//! - before a04c326bb the C counted the attributes it had printed in 16
//!   signed bits, so a type of 32,768 attributes got no `, `; the counts
//!   here are 32 bits.
//!
//! The encoded names are freed, as in the C since b0fb57c93 (the
//! interlude's fix of the three that leaked), through the VM's allocator,
//! which made them (`layout.freeBlock`); the digits of a big integer too.
const std = @import("std");
const builtin = @import("builtin");
const moar = @import("moar");
const c = moar.c;
const layout = @import("layout.zig");

const Tc = layout.Tc;
const St = layout.St;
const Obj = layout.Obj;
const ReprData = layout.ReprData;

/// The objects the dump in progress has printed or is printing
/// (`dump_p6opaque_seen`): every P6opaque it has come to, type objects
/// too, in the order met. An object in the list is printed as
/// `<already seen>` when an attribute holds it again, which ends a cycle
/// and also shortens a second reference to one object. One list for the
/// process, as in the C: the dump is for one debugger at a time. Its block
/// is the VM's allocator's.
var seen_objects: std.ArrayList(Obj) = .empty;

/// `MVM_VECTOR_PUSH(dump_p6opaque_seen, obj)`.
fn noteSeen(object: Obj) void {
    seen_objects.append(moar.mvm_allocator, object) catch c.MVM_panic_allocation_failed(@sizeOf(Obj) * (seen_objects.items.len + 1));
}

/// Whether the dump in progress has met `object`.
fn alreadySeen(object: Obj) bool {
    for (seen_objects.items) |seen_object| {
        if (seen_object == object) return true;
    }
    return false;
}

/// The UTF-8 of an optional name, or NULL for a name that is NULL or that
/// cannot be encoded (`MVM_string_utf8_maybe_encode_C_string`). The caller
/// frees it.
fn encodedOrNull(tc: Tc, name: [*c]c.MVMString) [*c]u8 {
    return if (name != null) c.MVM_string_utf8_maybe_encode_C_string(tc, name) else null;
}

/// What the C prints for a name it does not have: `name ? name : "<null>"`.
fn orNullText(name: [*c]const u8) [*c]const u8 {
    return if (name != null) name else "<null>";
}

/// The value of a reference attribute, after its name: nothing for NULL,
/// the dump of a P6opaque, a code object's names, or the REPR and type of
/// anything else.
fn printReference(tc: Tc, value: Obj) void {
    if (value == null) return;
    const value_st: St = value.*.st;
    const repr_id = value_st.*.REPR.*.ID;
    if (repr_id == c.MVM_REPR_ID_P6opaque) {
        _ = c.fprintf(c.stderr, "=");
        if (alreadySeen(value))
            _ = c.fprintf(c.stderr, "<already seen>")
        else
            dumpObject(tc, value, true);
        return;
    }
    // A code object with a static frame. A type object of the code REPR
    // has no body to read a frame from, and a code object that was only
    // allocated has no frame: both are printed below, as any other object
    // (before 1adadb866 the C read the frame and the names of both).
    if (repr_id == c.MVM_REPR_ID_MVMCode and layout.isConcrete(value)) {
        const code: *c.MVMCode = @ptrCast(@alignCast(value));
        if (code.body.sf != null) {
            const static_frame: *c.MVMStaticFrame = code.body.sf;
            // The encoded names are the caller's to free.
            const code_name = encodedOrNull(tc, code.body.name);
            const frame_name = encodedOrNull(tc, static_frame.body.name);
            const frame_cuuid = encodedOrNull(tc, static_frame.body.cuuid);
            _ = c.fprintf(
                c.stderr,
                "=%p %s (%s/cuuid %s)",
                @as(?*anyopaque, code),
                orNullText(code_name),
                orNullText(frame_name),
                orNullText(frame_cuuid),
            );
            layout.freeBlock(moar.mvm_allocator, code_name);
            layout.freeBlock(moar.mvm_allocator, frame_name);
            layout.freeBlock(moar.mvm_allocator, frame_cuuid);
            return;
        }
    }
    _ = c.fprintf(c.stderr, "=%s (%s) %p", value_st.*.REPR.*.name, value_st.*.debug_name, @as(?*anyopaque, value));
}

/// The value of a flattened attribute of the type `attribute_st` at
/// `offset` of the body `data` of `object`, after its name.
fn printFlattened(tc: Tc, object: Obj, data: [*]u8, offset: c.MVMuint16, attribute_st: St) void {
    const repr_id = attribute_st.*.REPR.*.ID;
    if (repr_id == c.MVM_REPR_ID_P6str) {
        const string: [*c]c.MVMString = @ptrCast(@alignCast(layout.objectAt(data, offset)));
        if (string == null) {
            _ = c.fprintf(c.stderr, "='%s'", "<null>");
            return;
        }
        const text = c.MVM_string_utf8_encode_C_string(tc, string);
        const byte_count: c_ulong = c.strlen(text);
        if (byte_count > 256) {
            text[256] = 0;
            _ = c.fprintf(c.stderr, "='%s'(...%lu bytes)", text, byte_count);
        } else {
            _ = c.fprintf(c.stderr, "='%s'", text);
        }
        layout.freeBlock(moar.mvm_allocator, text);
    } else if (repr_id == c.MVM_REPR_ID_P6int) {
        // An unsigned type's value is read and printed as unsigned.
        // (Before d9ba7d382 the C read every P6int with `get_int`, which
        // takes the attribute's bits as signed, and printed an unsigned
        // byte of 200 as -56.)
        const storage_spec: *const c.MVMStorageSpec = attribute_st.*.REPR.*.get_storage_spec.?(tc, attribute_st);
        if (storage_spec.is_unsigned != 0) {
            const number: c.MVMuint64 = attribute_st.*.REPR.*.box_funcs.get_uint.?(tc, attribute_st, object, data + offset);
            _ = c.fprintf(c.stderr, "=%" ++ c.PRIu64, number);
        } else {
            const number: c.MVMint64 = attribute_st.*.REPR.*.box_funcs.get_int.?(tc, attribute_st, object, data + offset);
            _ = c.fprintf(c.stderr, "=%" ++ c.PRIi64, number);
        }
    } else if (repr_id == c.MVM_REPR_ID_P6bigint) {
        // The body is read once (OB238).
        const held_big_integer_body = layout.loadBigIntegerBody(@ptrCast(@alignCast(data + offset)));
        const big_integer_body = &held_big_integer_body;
        // `MVM_BIGINT_IS_BIG(body)` (P6bigint.h).
        if (big_integer_body.u.smallint.flag != c.MVM_BIGINT_32_FLAG) {
            const big_integer: [*c]const c.mp_int = big_integer_body.u.bigint;
            const bit_count: c_int = c.mp_count_bits(big_integer);
            // A hexadecimal digit for every four bits, rounded up, a sign
            // and the end: at most `bit_count / 4 + 3` bytes. The C
            // allocates one more than it lets the conversion use. This
            // puts a - in between 0x and the number, as the C says of
            // itself.
            const digits_size: usize = @intCast(@divTrunc(bit_count, 4) + 4);
            const digits: [*c]u8 = moar.allocZeroed(digits_size);
            const conversion_error = c.mp_to_radix(big_integer, digits, digits_size - 1, null, 16);
            if (conversion_error != c.MP_OKAY)
                _ = c.fprintf(c.stderr, "Error getting the string representation of a big integer: %s", c.mp_error_to_string(conversion_error))
            else
                _ = c.fprintf(c.stderr, "=0x%s", digits);
            layout.freeBlock(moar.mvm_allocator, digits);
        } else {
            _ = c.fprintf(c.stderr, "=%" ++ c.PRIi32 ++ " (small)", @as(c.MVMint32, big_integer_body.u.smallint.value));
        }
    } else {
        _ = c.fprintf(c.stderr, "[%d]=%s", @as(c_int, offset), c.MVM_6model_get_stable_debug_name(tc, attribute_st));
    }
}

/// `dump_p6opaque`: prints `object`; `nested` is whether it is the value of
/// an attribute of an object being printed, which gets no newline.
fn dumpObject(tc: Tc, object: Obj, nested: bool) void {
    const st: St = object.*.st;
    noteSeen(object);
    const repr_data: *const ReprData = layout.reprDataOf(st) orelse {
        _ = c.fprintf(c.stderr, "%s%s", c.MVM_6model_get_debug_name(tc, object), @as([*:0]const u8, if (nested) "" else "\n"));
        return;
    };
    const closing: [*:0]const u8 = if (nested) ")" else ")\n";
    if (!layout.isConcrete(object)) {
        _ = c.fprintf(c.stderr, "(%s", c.MVM_6model_get_debug_name(tc, object));
        _ = c.fprintf(c.stderr, closing);
        return;
    }
    // Read for a concrete object only: a type object has no body.
    const data = layout.realData(layout.bodyOf(object));
    const attribute_count: u32 = repr_data.num_attributes;
    var printed_attributes: u32 = 0;
    _ = c.fprintf(c.stderr, "%s.new(", c.MVM_6model_get_debug_name(tc, object));
    var walker: layout.NameMapWalker = .of(repr_data);
    while (walker.next()) |entry| {
        if (entry.num_attrs > 0)
            _ = c.fprintf(c.stderr, "#`(from %s) ", c.MVM_6model_get_stable_debug_name(tc, entry.class_key.*.st));
        for (0..entry.num_attrs) |name_index| {
            const name = c.MVM_string_utf8_encode_C_string(tc, entry.names[name_index]);
            _ = c.fprintf(c.stderr, "%s", name);
            layout.freeBlock(moar.mvm_allocator, name);

            // The C tests the slot for being 0 or more, which a slot of
            // the name map always is: its 16 bits are unsigned.
            const slot: usize = entry.slots[name_index];
            const offset: c.MVMuint16 = repr_data.attribute_offsets[slot];
            const attribute_st: St = repr_data.flattened_stables[slot];
            if (attribute_st == null)
                printReference(tc, layout.objectAt(data, offset))
            else
                printFlattened(tc, object, data, offset, attribute_st);

            printed_attributes += 1;
            if (printed_attributes < attribute_count) _ = c.fprintf(c.stderr, ", ");
        }
    }
    _ = c.fprintf(c.stderr, closing);
}

/// `MVM_dump_p6opaque`: prints `object` and what it refers to, starting
/// with nothing seen. The list of seen objects is freed when the dump is
/// done; one that an earlier dump left (a dump that a throw cut short) is
/// freed first.
pub fn dumpP6opaque(tc: Tc, object: Obj) callconv(.c) void {
    seen_objects.clearAndFree(moar.mvm_allocator);
    // `MVM_VECTOR_INIT(dump_p6opaque_seen, 8)`.
    seen_objects.ensureTotalCapacity(moar.mvm_allocator, 8) catch c.MVM_panic_allocation_failed(@sizeOf(Obj) * 8);
    dumpObject(tc, object, false);
    seen_objects.clearAndFree(moar.mvm_allocator);
}

// Generates the export of `dumpP6opaque` as the C symbol
// `MVM_dump_p6opaque`, protected under -Dlto as the other Zig exports: a
// protected symbol stays in libmoar's dynamic table for a debugger or
// another outside caller, while a call from inside libmoar binds to this
// definition, which is what lets the LTO link inline it into a C caller.
// Not in a test binary: the unit test imports this file for the function
// and calls the linked library's symbol beside it, which a symbol of its
// own with the name would hide.
comptime {
    if (!builtin.is_test) @export(&dumpP6opaque, .{
        .name = "MVM_dump_p6opaque",
        .visibility = if (@import("zig_options").lto) .protected else .default,
    });
}
