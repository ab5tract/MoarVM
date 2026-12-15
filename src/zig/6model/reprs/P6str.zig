//! The P6str REPR: MoarVM's native string box (`MVMP6str`,
//! src/6model/reprs/P6str.h), in place of src/6model/reprs/P6str.c. An
//! object of it holds one string, which may be the null string; BOOTStr,
//! nqp's `str` and Raku's `Str` are P6str types. This file is what makes
//! the REPR part of libmoar and holds no logic of its own: it exports the
//! three C symbols of P6str.h, with the header's names and signatures.
//!
//! Everything else is in p6/: str.zig has P6str's functions, its
//! declaration (its name, ID and the function of each vtable slot it
//! implements, under the slot's name) and the table `repr.Ops`
//! (src/zig/6model/repr.zig) builds from it, which is also the table the
//! unit tests check; shared.zig has what P6str shares with P6int and P6num.
//! P6str has no REPR data and allocates nothing outside the collector's
//! heap, so, unlike the other two, it declares no allocator (spec 5.5).
const moar = @import("moar");
const c = moar.c;
const str = @import("p6/str.zig");
const shared = @import("p6/shared.zig");

/// The table's address, for the library's marker (`MVM_zig_repr_ops` of
/// src/zig/root.zig).
pub const ops_table: *const c.MVMREPROps = &str.table;

/// `MVMP6str_initialize`: the table's address, as the C returns
/// `&P6str_this_repr`.
fn initialize(tc: [*c]c.MVMThreadContext) callconv(.c) [*c]const c.MVMREPROps {
    _ = tc;
    return &str.table;
}

/// The exports: the three symbols P6str.h declares. `MVMP6str_set_str` and
/// `MVMP6str_get_str` are the functions in the table's `set_str` and
/// `get_str` slots; serialization.c calls the first directly.
const exports = .{
    .{ "MVMP6str_initialize", &initialize },
    .{ "MVMP6str_set_str", &str.setStr },
    .{ "MVMP6str_get_str", &str.getStr },
};

// Generates one `@export` per entry of `exports`, each checked against the
// header's declaration of its name (`shared.exportSymbols`).
comptime {
    shared.exportSymbols("P6str.zig", exports, @import("zig_options").lto);
}
