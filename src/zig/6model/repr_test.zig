//! The libmoar-linked test root of the REPR mechanism (`zig build
//! unit-test`, binary `repr-test`): the tests under `test/`, which reach the
//! C default functions and, for the array table, the tests of the three
//! native box REPRs (P6int, P6num, P6str) and those of P6opaque (each case
//! on the Zig table and on the linked library's, which is C or Zig by the
//! selection), boot a real VM. It runs with any `-Dzig-reprs`
//! selection. The root sits in this directory because a
//! module's files must lie under its root file's directory.
test {
    _ = @import("test/repr_ops_test.zig");
    _ = @import("test/vmarray_storage_test.zig");
    _ = @import("test/vmarray_elements_test.zig");
    _ = @import("test/vmarray_serial_test.zig");
    _ = @import("test/p6int_test.zig");
    _ = @import("test/p6num_test.zig");
    _ = @import("test/p6str_test.zig");
    _ = @import("test/p6opaque_test.zig");
    _ = @import("test/nativecall_rows_test.zig");
    // Not a REPR's: the serialization reader's unwinder and its demands,
    // which need the linked library and a booted VM as these do.
    _ = @import("test/serialization_unwind_test.zig");
    _ = @import("test/serialization_demand_test.zig");
    // Not a REPR's either: the allocation wrappers of alloc.h, whose
    // panic is checked in a forked child as the throws above are.
    _ = @import("test/alloc_wrappers_test.zig");
    // Nor moar.h's ALIGNOF, which the C REPRs' storage specs use.
    _ = @import("test/alignof_test.zig");
    // NFA's reader, a C REPR in every selection, whose stores of what it
    // reads go through the write barrier.
    _ = @import("test/nfa_deserialize_test.zig");
    // MVMHash's reader, C in every selection too, whose keys go through
    // the barrier as its values do.
    _ = @import("test/mvmhash_deserialize_test.zig");
    // reprconv.c's MVM_repr_* functions, which JIT-compiled code calls:
    // their refusal of a type object, and box_uint's use of the int cache.
    _ = @import("test/reprconv_test.zig");
    // P6bigint's box functions, C in every selection: the bound of a small
    // integer, and what a write over a big integer does with the held one.
    _ = @import("test/p6bigint_test.zig");
}
