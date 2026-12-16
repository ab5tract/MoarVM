//! What every file of the P6opaque port goes by: the three structs of
//! src/6model/reprs/P6opaque.h as translate-c gives them (nothing is
//! redefined here), the limits of a type, the readers of an object's body,
//! the one layout step that compose and the three readers share, the
//! walkers of the two sentinel-ended tables, and the blocks of the REPR
//! data.
//!
//! The conventions of the REPR data are the C's, kept exactly (the per-field
//! NULL table is in the header of ../P6opaque.zig): the name map ends with
//! an entry whose class key is NULL; the three slot lists end with -1; -1
//! says "no slot" for a box target or a delegate; `unbox_slots`, when a type
//! has it, has `MVM_REPR_MAX_COUNT` entries with 0xFFFF for "none".
//!
//! Two spellings stand where these files call another REPR's function
//! through its vtable. `slot.?(...)` is for a slot that every REPR's table
//! fills, with its own function or with the VM's default one: `allocate`,
//! `get_storage_spec` and the box, positional and associative functions.
//! `slot orelse moar.nullDeref(0)` is for a slot that a REPR may leave
//! NULL: `initialize`, `copy_to`, `gc_mark`, `gc_cleanup`, `deserialize`,
//! and `elems`. (No core REPR leaves `elems` NULL: MVMContinuation's
//! table, the one that did, has the default function since OB240, and
//! repr_ops_test.zig holds every core table to that. A table registered
//! with `MVM_repr_register_dynamic_repr` is not checked, so the slot can
//! still be NULL.) The C calls through the NULL pointer at those sites, a
//! jump to address 0, which faults. `moar.nullDeref` (src/zig/moar.zig)
//! faults in the same way: it reads the byte at the address it is given,
//! here 0, in the unmapped low page (SIGSEGV), and aborts if that read
//! returns. An unwrap of a null slot would instead be illegal behaviour
//! in a release build, which the optimiser may build on. In the walks of
//! the three slot lists the fault cannot happen: a slot is in a list
//! because its REPR has the function.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const shared = @import("../p6/shared.zig");

pub const Tc = shared.Tc;
pub const St = shared.St;
pub const Obj = shared.Obj;

/// `MVMP6opaqueREPRData`, what a composed type's `st->REPR_data` points at.
pub const ReprData = c.MVMP6opaqueREPRData;
/// `MVMP6opaqueNameMap`, one class of the name map.
pub const NameMap = c.MVMP6opaqueNameMap;
/// `MVMP6opaqueBody`: the pointer to a replaced body; the attributes follow.
pub const Body = c.MVMP6opaqueBody;
/// `MVMP6opaque`: the object header, then the body.
pub const Instance = c.MVMP6opaque;

/// `sizeof(MVMP6opaque)`: the size of an object without attributes, and
/// where `deserialize_stable_size` starts its layout.
pub const instance_size: usize = @sizeOf(Instance);
/// `sizeof(MVMP6opaqueBody)`: where the first attribute lies in the body,
/// and where compose and the REPR-data reader start their layouts.
pub const body_size: usize = @sizeOf(Body);

/// `MVM_P6OPAQUE_NO_UNBOX_SLOT`: the entry of `unbox_slots` for a REPR the
/// type has no box target of.
pub const no_unbox_slot: u16 = 0xFFFF;

/// The limits of a type (P6opaque.c 45-56). They follow from the widths of
/// what holds a layout. An object's size is the 16 bits of its header, and
/// a size is a multiple of 8 bytes, so 65,528 is the largest; with the size
/// bounded, every offset fits the 16 bits of `attribute_offsets` and of the
/// interpreter's operands. The lists of slots are signed 16 bits with -1
/// for "none", so a slot number is 32,767 at most. The entries of the name
/// map are counted in 16 bits when a type is serialized. Compose and the
/// reader refuse a type beyond these.
pub const max_object_size = 65528;
pub const max_attributes = 32768;
pub const max_classes = 65535;

/// `ALIGNOF(void *)`: the alignment of a reference attribute, and of an
/// object's size.
pub const pointer_alignment: u32 = @alignOf(?*anyopaque);
/// The bits of a reference attribute (`sizeof(MVMObject *) * 8`).
pub const pointer_bits: u32 = @bitSizeOf(usize);

// Generates nothing: the layouts the port's arithmetic relies on, one
// assertion each. The body is one pointer, `replaced`, at its start, and
// directly follows the object header (the specialiser and the JIT read
// `replaced` at that offset), so an object without attributes is the header
// and that pointer. The offsets (`attribute_offsets`), the box targets by
// REPR (`unbox_slots`) and a class's `slots` are lists of unsigned 16-bit
// values. The three slot lists, the four box slots and the two delegate
// slots are signed 16 bits (-1 ends a list and says "no slot"). The storage
// spec is a struct inside the REPR data, so it can be handed out by its
// address. Pointers are 8 bytes, aligned to 8: a 32-bit build does not
// compile.
comptime {
    std.debug.assert(@sizeOf(Body) == @sizeOf(?*anyopaque));
    std.debug.assert(@offsetOf(Body, "replaced") == 0);
    std.debug.assert(@offsetOf(Instance, "body") == @sizeOf(c.MVMObject));
    std.debug.assert(@sizeOf(Instance) == @sizeOf(c.MVMObject) + @sizeOf(Body));
    std.debug.assert(@FieldType(ReprData, "attribute_offsets") == [*c]c.MVMuint16);
    for (.{ "initialize_slots", "gc_mark_slots", "gc_cleanup_slots" }) |slot_list|
        std.debug.assert(@FieldType(ReprData, slot_list) == [*c]c.MVMint16);
    for (.{ "unbox_int_slot", "unbox_uint_slot", "unbox_num_slot", "unbox_str_slot", "pos_del_slot", "ass_del_slot" }) |slot_field|
        std.debug.assert(@FieldType(ReprData, slot_field) == c.MVMint16);
    std.debug.assert(@FieldType(ReprData, "unbox_slots") == [*c]c.MVMuint16);
    std.debug.assert(@FieldType(ReprData, "storage_spec") == c.MVMStorageSpec);
    std.debug.assert(@FieldType(NameMap, "slots") == [*c]c.MVMuint16);
    std.debug.assert(pointer_alignment == 8 and pointer_bits == 64);
}

// ---- the REPR data of an STable ----------------------------------------------------

/// `(MVMP6opaqueREPRData *)st->REPR_data`, null for a type that is not
/// composed (or whose row the reader refused): for the sites where the C
/// tests it.
pub inline fn reprDataOf(st: St) ?*ReprData {
    return @ptrCast(@alignCast(st.*.REPR_data));
}

/// The REPR data of a type at a site where the C reads it without a test
/// (the ruling R7): the C dereferences NULL there, and this panics with
/// `P6opaque <function>: no REPR data`. `function` is the C function's
/// name. Generates the unwrap and, per site, the message.
pub inline fn requireReprData(st: St, comptime function: []const u8) *ReprData {
    return reprDataOf(st) orelse @panic("P6opaque " ++ function ++ ": no REPR data");
}

// ---- an object's body --------------------------------------------------------------

/// `MVM_p6opaque_real_data` (P6opaque.h 109-112): the body the attributes
/// are in, which is the replaced one when the object was mixed into.
pub inline fn realData(data: ?*anyopaque) [*]u8 {
    const body: *const Body = @ptrCast(@alignCast(data));
    return @ptrCast(body.replaced orelse data);
}

/// `MVM_p6bigint_body_load(body)` (P6bigint.h, OB238): the body of a big
/// integer read once. The word that holds the flag and the pointer is
/// loaded whole and the answer is made from it, so that a reader which
/// races a write gets the body as it was before the write or as it is
/// after, never the flag of one and the pointer of the other. The load is
/// an acquire (`MVM_load_acquire`) against the writer's release: the big
/// integer a loaded pointer leads to is whole. The body is that word:
/// pointers are 64 bits wide here, as P6bigint.h asserts (a build with
/// pointers of 32 bits is not supported).
pub fn loadBigIntegerBody(body: *const c.MVMP6bigintBody) c.MVMP6bigintBody {
    comptime std.debug.assert(@sizeOf(c.MVMP6bigintBody) == 8);
    comptime std.debug.assert(@sizeOf(usize) == @sizeOf(c.MVMP6bigintBody));
    comptime std.debug.assert(@offsetOf(c.MVMP6bigintBody, "u") == 0);
    const flag_and_pointer_word: usize = @atomicLoad(usize, @as(*const usize, @ptrCast(@alignCast(body))), .acquire);
    var held_body: c.MVMP6bigintBody = undefined;
    const held_bytes: *[@sizeOf(c.MVMP6bigintBody)]u8 = @ptrCast(&held_body);
    @memcpy(held_bytes[0..@sizeOf(usize)], std.mem.asBytes(&flag_and_pointer_word));
    return held_body;
}

/// `OBJECT_BODY(object)`.
pub inline fn bodyOf(object: Obj) ?*anyopaque {
    return @as([*]u8, @ptrCast(object)) + @sizeOf(c.MVMObject);
}

/// The slot of a reference attribute at `offset` of the body `data`.
pub inline fn referenceSlot(data: [*]u8, offset: usize) *Obj {
    return @ptrCast(@alignCast(data + offset));
}

/// `get_obj_at_offset` (P6opaque.c 15-18).
pub inline fn objectAt(data: [*]u8, offset: usize) Obj {
    return referenceSlot(data, offset).*;
}

/// `set_obj_at_offset` (P6opaque.c 19-22): the store with the write
/// barrier of `root`.
pub inline fn setObjectAt(tc: Tc, root: Obj, data: [*]u8, offset: usize, value: Obj) void {
    moar.assignRef(tc, &root.*.header, referenceSlot(data, offset), value);
}

/// `IS_CONCRETE(object)`.
pub inline fn isConcrete(object: Obj) bool {
    return object.*.header.flags1 & c.MVM_CF_TYPE_OBJECT == 0;
}

/// `REPR(object)->elems(tc, STABLE(object), object, OBJECT_BODY(object))`,
/// as compose asks the lists of a protocol. A REPR without an elems
/// function faults here as the C's call through NULL does; no core REPR
/// is without one (the file comment).
pub inline fn elemsOf(tc: Tc, object: Obj) c.MVMuint64 {
    const st: St = object.*.st;
    const elems_of_repr = st.*.REPR.*.elems orelse moar.nullDeref(0);
    return elems_of_repr(tc, st, object, bodyOf(object));
}

// ---- the layout step ---------------------------------------------------------------

/// `attribute_storage_bytes` (P6opaque.c 31-43): the bytes an attribute
/// takes in the body when the type flattened into it has a storage spec of
/// `bits` bits. A width that is not a whole number of bytes is rounded up:
/// only P6int has such widths (1, 2 and 4 bits), and it stores a value of
/// each as one byte.
pub inline fn attributeStorageBytes(bits: u32) u32 {
    return (bits + 7) / 8;
}

/// Where the next attribute goes: the one step that the five loops of the
/// C share (compose's two passes, `deserialize_stable_size`, and the two
/// layouts of `deserialize_repr_data`), each of which keeps its own checks
/// and messages around it. The C's `cur_alloc_addr`, `cur_offset` and
/// `row_object_size`.
pub const Cursor = struct {
    /// The first byte no attribute has yet.
    next: u64,

    /// At the first attribute of a body: compose and the REPR-data reader
    /// count from the body's start, where the pointer to a replaced body
    /// lies.
    pub const at_body_start: Cursor = .{ .next = body_size };
    /// At the first attribute of an object: `deserialize_stable_size`
    /// counts from the object's start.
    pub const at_instance_start: Cursor = .{ .next = instance_size };

    /// `align_to` (P6opaque.c 25-29). The caller has refused an alignment
    /// of 0.
    pub inline fn alignTo(cursor: *Cursor, alignment: u32) void {
        const bytes_past_alignment = cursor.next % alignment;
        if (bytes_past_alignment != 0) cursor.next += alignment - bytes_past_alignment;
    }

    /// Places an attribute of `bits` bits aligned to `alignment`: aligns,
    /// and gives the attribute's offset, with the cursor behind it.
    pub inline fn place(cursor: *Cursor, alignment: u32, bits: u32) u64 {
        cursor.alignTo(alignment);
        const offset = cursor.next;
        cursor.next += attributeStorageBytes(bits);
        return offset;
    }

    /// The size of an object whose last attribute was placed, for a cursor
    /// that started at the body's start: aligned to a pointer, and with
    /// the header (`sizeof(MVMP6opaque) + (cur_alloc_addr -
    /// sizeof(MVMP6opaqueBody))`).
    pub inline fn objectSize(cursor: *Cursor) u64 {
        cursor.alignTo(pointer_alignment);
        return instance_size + (cursor.next - body_size);
    }
};

// ---- the box slots -----------------------------------------------------------------

/// The four primitives a type can have a box target of, in the order
/// compose and the REPR-data reader check them: the field of the REPR data
/// that holds the target's slot, the primitive's name in a refusal
/// ("native int" in compose's, "int box" in the reader's), and the boxed
/// primitive of the storage spec that compose makes the target from. The
/// loops over it are unrolled (`inline for`), so that each iteration reads
/// its own field and has its own message.
pub const box_slot_kinds = [_]struct { field: []const u8, native_name: []const u8, primitive: c.MVMuint16 }{
    .{ .field = "unbox_int_slot", .native_name = "int", .primitive = c.MVM_STORAGE_SPEC_BP_INT },
    .{ .field = "unbox_uint_slot", .native_name = "uint", .primitive = c.MVM_STORAGE_SPEC_BP_UINT64 },
    .{ .field = "unbox_num_slot", .native_name = "num", .primitive = c.MVM_STORAGE_SPEC_BP_NUM },
    .{ .field = "unbox_str_slot", .native_name = "str", .primitive = c.MVM_STORAGE_SPEC_BP_STR },
};

// ---- the sentinel walkers ----------------------------------------------------------

/// The classes of a name map, up to the entry whose class key is NULL. A
/// type with no name map (NULL) has no class: the C tests the pointer at
/// every walk.
pub const NameMapWalker = struct {
    entry: [*c]NameMap,

    pub inline fn of(repr_data: *const ReprData) NameMapWalker {
        return .{ .entry = repr_data.name_to_index_mapping };
    }

    pub inline fn next(walker: *NameMapWalker) ?*NameMap {
        if (walker.entry == null or walker.entry.*.class_key == null) return null;
        const entry: *NameMap = walker.entry;
        walker.entry += 1;
        return entry;
    }
};

/// The slots of one of the three lists (`initialize_slots`,
/// `gc_mark_slots`, `gc_cleanup_slots`), up to the entry below 0.
pub const SlotListWalker = struct {
    entry: [*]const c.MVMint16,

    pub inline fn of(list: [*c]const c.MVMint16) SlotListWalker {
        return .{ .entry = list };
    }

    pub inline fn next(walker: *SlotListWalker) ?usize {
        const slot = walker.entry[0];
        if (slot < 0) return null;
        walker.entry += 1;
        return @intCast(slot);
    }
};

/// `try_get_slot` (P6opaque.c 59-75): the slot of the attribute `name` of
/// the class `class_key`, or -1.
pub fn tryGetSlot(tc: Tc, repr_data: *const ReprData, class_key: Obj, name: [*c]c.MVMString) c.MVMint64 {
    var walker: NameMapWalker = .of(repr_data);
    while (walker.next()) |entry| {
        if (entry.class_key != class_key) continue;
        for (0..entry.num_attrs) |name_index| {
            if (c.MVM_string_equal(tc, entry.names[name_index], name) != 0) return entry.slots[name_index];
        }
    }
    return -1;
}

// ---- the blocks of the REPR data ---------------------------------------------------

/// `MVM_calloc(count, sizeof(T))`: a zeroed block for `count` values of
/// `T`, from the VM's allocator. Generates one call of `moar.allocZeroed`
/// with the byte count.
pub inline fn allocZeroed(comptime T: type, count: usize) [*]T {
    return @ptrCast(@alignCast(moar.allocZeroed(count * @sizeOf(T))));
}

/// `MVM_free(block)`: gives `block` back to `allocator`, which must be the
/// one it came from; nothing for NULL. For a C pointer or an optional
/// pointer of any type. The one immediate free of a raw block in the
/// P6opaque files: `Blocks(Source).free` for the REPR's own blocks, and
/// with `moar.mvm_allocator` for a block the VM made (the C string of
/// `MVM_string_utf8_encode_C_string`, in spesh.zig and dump.zig). The
/// other frees are not immediate or not of a raw block: a replaced body
/// that another thread may still read goes to `moar.freeAtSafepoint`
/// (body.zig), and dump.zig's list of seen objects frees its own storage.
/// The length (0) and the alignment (1) passed to `rawFree` are not the
/// block's: neither is known here, and the VM's allocator ignores both (as
/// vmarray/storage.zig). Generates, at each call, the cast of that pointer
/// type to bytes and the call of the allocator.
pub inline fn freeBlock(allocator: std.mem.Allocator, block: anytype) void {
    const pointer: ?*anyopaque = @ptrCast(block);
    const bytes: [*]u8 = @ptrCast(pointer orelse return);
    allocator.rawFree(bytes[0..0], .@"1", @returnAddress());
}

/// The blocks of the REPR data over an allocator: `Source` is a struct
/// type with `pub fn get() std.mem.Allocator` (../P6opaque.zig's returns
/// `moar.mvm_allocator`). The allocator must be the VM's: the zeroed blocks
/// come from `moar.allocZeroed`, the reader's exchange moves REPR data
/// between STables, and a C REPR's or the VM's `MVM_free` may meet a block.
/// `Blocks(Source)` is the namespace
///
/// ```zig
/// struct {
///     pub fn alloc(comptime T: type, count: usize) [*]T  // MVM_malloc(count * sizeof(T))
///     pub fn free(block: anytype) void                   // MVM_free(block); NULL is nothing
///     pub fn unboxSlots() [*]u16                         // allocate_unbox_slots
///     pub fn freeReprData(repr_data: *ReprData) void     // free_repr_data
/// }
/// ```
pub fn Blocks(comptime Source: type) type {
    return struct {
        /// `MVM_malloc(count * sizeof(T))`, not zeroed. The allocator's
        /// NULL is the VM's panic, as `MVM_malloc`'s. Generates one
        /// function per element type, with the type's size and alignment
        /// in its call of the allocator.
        pub fn alloc(comptime T: type, count: usize) [*]T {
            const byte_count = count * @sizeOf(T);
            const block = Source.get().rawAlloc(byte_count, .of(T), @returnAddress()) orelse
                c.MVM_panic_allocation_failed(byte_count);
            return @ptrCast(@alignCast(block));
        }

        /// `MVM_free(block)` for a C pointer field or an optional pointer:
        /// nothing for NULL (`freeBlock` with this namespace's allocator).
        /// Generates one function per pointer type it is called with, each
        /// the same cast to bytes and the same call.
        pub fn free(block: anytype) void {
            freeBlock(Source.get(), block);
        }

        /// `allocate_unbox_slots` (P6opaque.c 748-754): the list of box
        /// targets by REPR, every entry "none".
        pub fn unboxSlots() [*]c.MVMuint16 {
            const slots = alloc(c.MVMuint16, c.MVM_REPR_MAX_COUNT);
            @memset(slots[0..c.MVM_REPR_MAX_COUNT], no_unbox_slot);
            return slots;
        }

        /// `free_repr_data` (P6opaque.c 221-242): every table, then the
        /// block. The names and slots of each class up to the end mark are
        /// freed, NULL or not.
        pub fn freeReprData(repr_data: *ReprData) void {
            if (repr_data.name_to_index_mapping != null) {
                var walker: NameMapWalker = .of(repr_data);
                while (walker.next()) |entry| {
                    free(entry.names);
                    free(entry.slots);
                }
                free(repr_data.name_to_index_mapping);
            }
            free(repr_data.attribute_offsets);
            free(repr_data.flattened_stables);
            free(repr_data.auto_viv_values);
            free(repr_data.unbox_slots);
            free(repr_data.gc_obj_mark_offsets);
            free(repr_data.initialize_slots);
            free(repr_data.gc_mark_slots);
            free(repr_data.gc_cleanup_slots);
            free(repr_data);
        }
    };
}
