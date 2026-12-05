//! The P6int REPR: MoarVM's native integer box (`MVMP6int`,
//! src/6model/reprs/P6int.h), in place of src/6model/reprs/P6int.c. An
//! object of it holds one integer of the width its type was composed with;
//! BOOTInt, nqp's `int` and Raku's `Int` and native integer types are
//! P6int types. This file is what makes the REPR part of libmoar and holds
//! no logic of its own:
//!
//! - `allocator`, the one allocator of the REPR data;
//! - `table`, the REPR's vtable: `int.Repr` over that allocator, which is
//!   the REPR's declaration (its name, ID and the function of each vtable
//!   slot it implements, under the slot's name) and the table `repr.Ops`
//!   (src/zig/6model/repr.zig) builds from it, every slot the declaration
//!   does not name filled with the C default, as the C's
//!   `MVM_REPR_DEFAULT_*` macros do;
//! - the four C symbols of P6int.h, exported with the header's names and
//!   signatures.
//!
//! The functions live in p6/: int.zig has P6int's own (the stored widths,
//! the box functions, `compose`, serialization, the specializer hook) and
//! the declaration, which the unit tests build a second table from over
//! the testing allocator; shared.zig has what P6int shares with P6num and
//! P6str.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const int = @import("p6/int.zig");

/// The REPR's allocator (spec 5.5): every REPR data block is allocated and
/// freed through it, and only through it; nothing else is allocated. No
/// code outside this REPR allocates or frees a `MVMP6intREPRData`
/// (traces/llm/bench/p6-differences.md, section 3).
/// Changing P6int's allocator is a change to this line.
const allocator: std.mem.Allocator = moar.mvm_allocator;

/// The allocator source `int.Repr` takes: it hands out `allocator`.
const Source = struct {
    pub fn get() std.mem.Allocator {
        return allocator;
    }
};

/// P6int's vtable, with static storage as the C's `P6int_this_repr`: the
/// table of `int.Repr` over `allocator`.
const table: *const c.MVMREPROps = &int.Repr(Source).table;

/// `MVMP6int_initialize`: the table's address, as the C returns
/// `&P6int_this_repr`.
fn initialize(tc: [*c]c.MVMThreadContext) callconv(.c) [*c]const c.MVMREPROps {
    _ = tc;
    return table;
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
