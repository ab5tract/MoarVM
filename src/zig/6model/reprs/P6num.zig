//! The P6num REPR: MoarVM's native floating-point box (`MVMP6num`,
//! src/6model/reprs/P6num.h), in place of src/6model/reprs/P6num.c. An
//! object of it holds one number of the width its type was composed with;
//! BOOTNum, nqp's `num` and Raku's `Num`, `num32` and `num64` are P6num
//! types. This file is what makes the REPR part of libmoar and holds no
//! logic of its own:
//!
//! - `allocator`, the one allocator of the REPR data;
//! - `table`, the REPR's vtable: `num.Repr` over that allocator, which is
//!   the REPR's declaration (its name, ID and the function of each vtable
//!   slot it implements, under the slot's name) and the table `repr.Ops`
//!   (src/zig/6model/repr.zig) builds from it, every slot the declaration
//!   does not name filled with the C default, as the C's
//!   `MVM_REPR_DEFAULT_*` macros do;
//! - the one C symbol of P6num.h, exported with the header's name and
//!   signature.
//!
//! The functions live in p6/: num.zig has P6num's own (the stored widths,
//! the box functions, `compose`, serialization, the specializer hook) and
//! the declaration, which the unit tests build a second table from over
//! the testing allocator; shared.zig has what P6num shares with P6int and
//! P6str.
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const num = @import("p6/num.zig");
const shared = @import("p6/shared.zig");

/// The REPR's allocator (spec 5.5): every REPR data block is allocated and
/// freed through it, and only through it; nothing else is allocated. No
/// code outside this REPR allocates or frees a `MVMP6numREPRData`
/// (traces/llm/bench/p6-differences.md, section 3).
/// Changing P6num's allocator is a change to this line.
const allocator: std.mem.Allocator = moar.mvm_allocator;

/// The allocator source `num.Repr` takes: it hands out `allocator`.
const Source = struct {
    pub fn get() std.mem.Allocator {
        return allocator;
    }
};

/// P6num's vtable, with static storage as the C's `P6num_this_repr`: the
/// table of `num.Repr` over `allocator`.
const table: *const c.MVMREPROps = &num.Repr(Source).table;

/// The table's address, for the library's marker (`MVM_zig_repr_ops` of
/// src/zig/root.zig).
pub const ops_table: *const c.MVMREPROps = table;

/// `MVMP6num_initialize`: the table's address, as the C returns
/// `&P6num_this_repr`.
fn initialize(tc: [*c]c.MVMThreadContext) callconv(.c) [*c]const c.MVMREPROps {
    _ = tc;
    return table;
}

/// The export: the one symbol P6num.h declares. The box functions are
/// reached through the table only.
const exports = .{
    .{ "MVMP6num_initialize", &initialize },
};

// Generates one `@export` per entry of `exports`, each checked against the
// header's declaration of its name (`shared.exportSymbols`).
comptime {
    shared.exportSymbols("P6num.zig", exports, @import("zig_options").lto);
}
