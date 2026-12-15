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
const shared = @import("p6/shared.zig");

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

/// The table's address, for the library's marker (`MVM_zig_repr_ops` of
/// src/zig/root.zig).
pub const ops_table: *const c.MVMREPROps = table;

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

// Generates one `@export` per entry of `exports`, each checked against the
// header's declaration of its name (`shared.exportSymbols`).
comptime {
    shared.exportSymbols("P6int.zig", exports, @import("zig_options").lto);
}
