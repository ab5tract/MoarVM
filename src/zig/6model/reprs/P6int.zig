//! The P6int REPR: MoarVM's native integer box (`MVMP6int`,
//! src/6model/reprs/P6int.h), in place of src/6model/reprs/P6int.c. An
//! object of it holds one integer of the width its type was composed with;
//! BOOTInt, nqp's `int` and Raku's `Int` and native integer types are
//! P6int types. This file is its table of contents and holds no logic of
//! its own:
//!
//! - `allocator`, the one allocator of the REPR data;
//! - `P6int`, the REPR's declaration: its name, ID and the function of each
//!   vtable slot it implements, under the slot's name. `repr.Ops`
//!   (src/zig/6model/repr.zig) builds the table from it and fills every
//!   slot it does not name with the C default, as the C's
//!   `MVM_REPR_DEFAULT_*` macros do;
//! - `table`, that table, and the four C symbols of P6int.h, exported with
//!   the header's names and signatures.
//!
//! The functions live in p6/: int.zig has P6int's own (the stored widths,
//! the box functions, `compose`, serialization, the specializer hook), and
//! shared.zig what P6int shares with P6num and P6str.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const repr = @import("../repr.zig");
const int = @import("p6/int.zig");

/// The REPR's allocator (spec 5.5): every REPR data block is allocated and
/// freed through it, and only through it; nothing else is allocated. No
/// code outside this REPR allocates or frees a `MVMP6intREPRData`
/// (traces/llm/bench/p6-differences.md, section 3).
/// Changing P6int's allocator is a change to this line.
const allocator: std.mem.Allocator = moar.mvm_allocator;

/// The hooks that allocate or free REPR data, over `allocator`.
const Hooks = int.TypeHooks(struct {
    pub fn get() std.mem.Allocator {
        return allocator;
    }
});

/// The REPR as `repr.Ops` reads it: each public declaration fills the
/// vtable slot of its name (the nested `box_funcs` the slots of
/// `MVMREPROps_Boxing`), in the C table's order. Not declared, so the C
/// defaults: `initialize`, `change_type`, the collector's hooks and
/// `unmanaged_size`, `describe_refs` (null: a box holds no reference and
/// owns no memory), `attr_funcs`, `pos_funcs`, `ass_funcs`, `elems` and the
/// num, str and boxed-ref slots of `box_funcs` (the `MVM_REPR_DEFAULT_*`
/// functions), exactly as P6int.c's table.
const P6int = struct {
    pub const name = "P6int";
    pub const ID = c.MVM_REPR_ID_P6int;
    // `table` below is built from this struct, and this slot refers to
    // `table`: a cycle that compiles because the slot needs only `&table`,
    // the address of a container-level constant (see VMArray.zig).
    pub const type_object_for = Hooks.typeObjectFor(&table);
    /// The C function itself: serialization.c allocates boot int boxes
    /// with it directly, which is right only while this slot is that
    /// function and `initialize` is null.
    pub const allocate = &c.MVM_gc_allocate_object;
    pub const copy_to = int.copyTo;
    pub const box_funcs = struct {
        pub const set_int = int.setter(.signed);
        pub const get_int = int.getter(.signed);
        pub const set_uint = int.setter(.unsigned);
        pub const get_uint = int.getter(.unsigned);
    };
    pub const get_storage_spec = int.getStorageSpec;
    pub const serialize = int.serialize;
    pub const deserialize = int.deserialize;
    pub const serialize_repr_data = int.serializeReprData;
    pub const deserialize_repr_data = Hooks.deserializeReprData;
    pub const deserialize_stable_size = int.deserializeStableSize;
    pub const gc_free_repr_data = Hooks.gcFreeReprData;
    pub const compose = int.compose;
    pub const spesh = int.spesh;
};

/// P6int's vtable, with static storage as the C's `P6int_this_repr`.
/// `P6int.type_object_for` holds its address (see there).
const table: c.MVMREPROps = repr.Ops(P6int);

/// `MVMP6int_initialize`: the table's address, as the C returns
/// `&P6int_this_repr`.
fn initialize(tc: [*c]c.MVMThreadContext) callconv(.c) [*c]const c.MVMREPROps {
    _ = tc;
    return &table;
}

/// The exports: the four symbols P6int.h declares. `MVMP6int_set_int` and
/// `MVMP6int_get_int` are the functions in the table's `set_int` and
/// `get_int` slots (`int.setter(.signed)` names one function however often
/// it is written), which P6opaque.c, CStruct.c and others call directly.
const exports = .{
    .{ "MVMP6int_initialize", &initialize },
    .{ "MVMP6int_set_int", &int.setter(.signed) },
    .{ "MVMP6int_get_int", &int.getter(.signed) },
    .{ "MVMP6int_is_unsigned", &int.isUnsigned },
};

// Under -Dlto the exports are protected, as the other Zig exports
// (gc/worklist.zig): calls from inside libmoar bind to them.
const visibility: std.lang.SymbolVisibility = if (@import("zig_options").lto) .protected else .default;

// Generates one `@export` per entry of `exports`, after checking that the
// function has exactly the type of the header's declaration of that name
// (translate-c's extern of it; only its type is taken, so the extern is
// not referenced).
comptime {
    for (exports) |exported| {
        if (@TypeOf(exported[1].*) != @TypeOf(@field(c, exported[0])))
            @compileError("P6int.zig: " ++ exported[0] ++ " does not have the header's signature");
        @export(exported[1], .{ .name = exported[0], .visibility = visibility });
    }
}
