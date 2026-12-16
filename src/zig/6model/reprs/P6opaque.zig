//! The P6opaque REPR: MoarVM's representation of an object with attributes
//! (`MVMP6opaque`, src/6model/reprs/P6opaque.h), in place of
//! src/6model/reprs/P6opaque.c. The objects of nqp's and Raku's classes are
//! P6opaque objects: a header, the pointer to a replaced body, and then the
//! attributes of every class of the type, a reference each or the body of a
//! native type flattened into the object. This file is what makes the REPR
//! part of libmoar and holds no logic of its own:
//!
//! - `allocator`, the one allocator of the REPR data;
//! - `table`, the REPR's vtable: `Repr` of p6opaque/table.zig over that
//!   allocator, which is the REPR's declaration (its name, ID and the
//!   function of each vtable slot it implements, under the slot's name) and
//!   the table `repr.Ops` (src/zig/6model/repr.zig) builds from it;
//! - the seven C symbols of P6opaque.h, exported with the header's names
//!   and signatures. The header's inline readers stay C.
//!
//! The functions live in p6opaque/:
//!
//! - layout.zig: the structs, the limits of a type, the layout step, the
//!   walkers of the name map and the slot lists, the blocks;
//! - compose.zig: `compose`;
//! - serial.zig: the size of a stub, the reader and the writer of the REPR
//!   data, the row of an object;
//! - body.zig: type objects, objects, the collector's hooks, the replaced
//!   body, `change_type`;
//! - attrs.zig: the attribute functions and the offsets of attributes;
//! - box.zig: the box functions and the storage spec;
//! - delegate.zig: the positional and associative delegates;
//! - spesh.zig: the specialiser hook (the `spesh` slot), which rewrites
//!   the instructions on a type it is asked about into ones that go
//!   straight to the type's layout;
//! - table.zig: the declaration and the table, which the unit tests build
//!   in their own binary.
//!
//! One file of p6opaque/ is not reached from here: dump.zig, the dump of an
//! object for a debugger (`MVM_dump_p6opaque`). src/zig/root.zig imports
//! it beside this file when the build has -Ddebug-helpers, and it exports
//! its one symbol itself.
//!
//! The comments of these files name records of the port by short names:
//!
//! - "the ruling R7" (R4, R8, R14, R20): a decision of the port's author,
//!   in the table at the top of
//!   traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md;
//! - OB116, OB203 and the like: a defect found in the C, a row of
//!   traces/llm/bench/cfix-open-bugs.md, which says whether it is fixed;
//!   X7 and the like are that spec's names for the candidates it started
//!   from;
//! - "the twin tests": the tests of src/zig/6model/test/p6opaque_test.zig
//!   that make the same types with this port's table and with the table of
//!   the library the test links (the C REPR's, in a build that leaves
//!   P6opaque in C), in one process, and compare what the two leave: the
//!   REPR data field by field, the serialized rows, the results;
//! - "the census": tools/bench/repr/spesh-census.py, which lists from a
//!   specialiser log the instructions and comments the hook left, so that
//!   two builds can be compared line for line.
//!
//! # The REPR data's conventions and its owners
//!
//! The REPR data is the C's struct with the C's conventions, which every
//! reader of it goes by, the header's inline readers, the specialiser and
//! serialization.c among them:
//!
//! - the name map ends with an entry whose class key is NULL;
//! - `initialize_slots`, `gc_mark_slots` and `gc_cleanup_slots` end with -1;
//! - -1 says "no slot" for the four box targets and the two delegates;
//! - `unbox_slots`, when a type has it, has `MVM_REPR_MAX_COUNT` entries,
//!   0xFFFF for a REPR the type has no box target of;
//! - the storage spec is handed out by its address inside the REPR data.
//!
//! The STable owns its REPR data block and every table of it: compose or
//! the reader allocates them, the exchange moves the block whole to
//! another STable, and `gc_free_repr_data` frees them. The object owns a
//! replaced body: `change_type` or `deserialize` allocates it, `gc_free`
//! frees it, and one that a second change replaces is freed at the next
//! safepoint. All of them are blocks of the VM's allocator.
//!
//! # Where the REPR data is NULL
//!
//! Three paths make or move a type's REPR data: `compose`, the reader
//! (`deserialize_repr_data`), and the reader's exchange
//! (`exchange_with_read_aside_stable` of src/6model/serialization.c, for a
//! repossessed STable). The C is not uniform in what is NULL after each,
//! and its readers go by that; the port keeps it, field by field (the
//! ruling R8), and the twin tests compare the pointers for NULL
//! (test/p6opaque_test.zig `expectTwinReprData`).
//!
//! ```text
//! field                    compose                         the reader
//! -----------------------  ------------------------------  ------------------------------
//! st->REPR_data            NULL until the last store; a    NULL until the last store (a
//!                          zeroed block                    refused row leaves NULL); a
//!                                                          zeroed block
//! attribute_offsets,       NULL without attributes         never NULL once installed (1
//! gc_obj_mark_offsets                                      entry at least); NULL while
//!                                                          the table checks run (*)
//! flattened_stables        NULL without attributes; else   never NULL (1 entry at least);
//!                          zeroed, NULL per reference      NULL per reference
//! auto_viv_values          NULL without attributes; else   NULL when the row's flag is 0;
//!                          zeroed, NULL per attribute      else 1 entry at least, NULL
//!                          without a value                 per attribute without a value
//! unbox_slots              NULL unless an attribute is a   NULL unless a pair of the
//!                          flattened box target            row's list is taken
//! name_to_index_mapping    never NULL: one zeroed entry    never NULL: one entry per
//!                          per class and the end mark      class and the end mark, of
//!                          (all of it zero)                which only the class key is
//!                                                          set (NULL)
//!   .names, .slots         NULL for a class without        never NULL (1 entry at least)
//!                          attributes
//!   .class_key             the key the protocol has        never NULL but in the end
//!                          (NULL would end the map)        mark (a row with one is
//!                                                          refused)
//! initialize_slots,        never NULL: the -1 at least     never NULL once installed: the
//! gc_mark_slots,                                           -1 at least; NULL while the
//! gc_cleanup_slots                                         table checks run (*)
//! ```
//!
//! (*) The reader allocates these five tables last (`deserialize_repr_data`,
//! P6opaque.c 1582-1586), after the checks that need the tables it has read
//! (1534-1578: the unbox list, the box slots, the delegate slots). A row
//! one of those checks refuses has its block freed with the five still
//! NULL, which `free_repr_data` takes; nothing else sees the block in that
//! state.
//!
//! The exchange changes no field: it swaps the `REPR_data` pointers of the
//! STable and of the read-aside STable the row was read into. The type's
//! REPR data is then the reader's block, with the reader's column above,
//! whatever made the block it held; the read-aside STable holds that block
//! (compose's or a reader's, or NULL for a type that had none) until the
//! collector frees it through `gc_free_repr_data`. Before it exchanges,
//! serialization.c compares the two layouts (`p6opaque_layout_differs`):
//! it reads `attribute_offsets` and `flattened_stables` of both blocks
//! without a test, for the attributes the two counts agree on, and the
//! name maps with a test for NULL.
//!
//! What goes by the table: `gc_mark_repr_data` tests `flattened_stables`,
//! `auto_viv_values` and the name map; the name lookup tests the name map;
//! `get_attribute`, the delegates and the specialiser hook's `getattr_o`
//! arm test `auto_viv_values`; the writer writes its flag from
//! `auto_viv_values` and from `unbox_slots`;
//! `get_boxed_ref` and `MVM_p6opaque_get_bigint_offset` test
//! `unbox_slots`; freeing takes NULL for any table. Nothing tests the
//! offsets or the slot lists, and the writer and `change_type` read the
//! name map without a test. `gc_free_repr_data` frees the block and leaves
//! `st->REPR_data` as it is.
//!
//! A type's REPR data itself is NULL for a type that is not composed and
//! for an STable the reader stubbed whose row was refused. Each function
//! that the C has test it tests it here, with the C's answer; the others
//! unwrap it with the panic `P6opaque <function>: no REPR data` where the
//! C dereferences NULL (the ruling R7; `layout.requireReprData`).
const std = @import("std");
const moar = @import("moar");
const c = moar.c;
const attrs = @import("p6opaque/attrs.zig");
const box = @import("p6opaque/box.zig");
const delegate = @import("p6opaque/delegate.zig");
const opaque_table = @import("p6opaque/table.zig");
const shared = @import("p6/shared.zig");

/// The REPR's allocator: the blocks of a type's REPR data are allocated and
/// freed through it, and a replaced body is freed through it. Two helpers
/// of src/zig/moar.zig stand beside it, over the same allocator of the VM:
/// `moar.allocZeroed` for the blocks the C allocates zeroed (the REPR data
/// block, compose's zeroed tables, a replaced body) and
/// `moar.freeAtSafepoint` for a replaced body that another thread may still
/// read. The blocks must be the VM's: the reader's exchange hands REPR
/// data from one STable to another.
const allocator: std.mem.Allocator = moar.mvm_allocator;

/// The allocator source `opaque_table.Repr` takes: it hands out `allocator`.
/// The REPR's functions are generic over it so that the allocator is named
/// in this file's one line (`Repr` of p6opaque/table.zig has the reason and
/// what another allocator would still need).
const Source = struct {
    pub fn get() std.mem.Allocator {
        return allocator;
    }
};

/// P6opaque's vtable, with static storage as the C's `P6opaque_this_repr`:
/// the table of `opaque_table.Repr` over `allocator`.
const table: *const c.MVMREPROps = &opaque_table.Repr(Source).table;

/// The table's address, for the library's marker (`MVM_zig_repr_ops` of
/// src/zig/root.zig).
pub const ops_table: *const c.MVMREPROps = table;

/// `MVMP6opaque_initialize`: the table's address, as the C returns
/// `&P6opaque_this_repr`.
fn initialize(tc: [*c]c.MVMThreadContext) callconv(.c) [*c]const c.MVMREPROps {
    _ = tc;
    return table;
}

/// The exports: the seven symbols P6opaque.h declares (its lines 102 and
/// 137-144). `MVMP6opaque_initialize` hands the VM the table.
/// `MVM_P6opaque_at_pos` is the function in the table's `at_pos` slot,
/// which `MVM_repr_at_pos_o` (reprconv.c) calls directly. The other five
/// answer questions about a type for the specialiser, the dispatcher and
/// the container configurers.
const exports = .{
    .{ "MVMP6opaque_initialize", &initialize },
    .{ "MVM_p6opaque_attr_offset", &attrs.attrOffset },
    .{ "MVM_p6opaque_attr_offset_and_arg_type", &attrs.attrOffsetAndArgType },
    .{ "MVM_p6opaque_box_keeps_value", &box.boxKeepsValue },
    .{ "MVM_p6opaque_get_bigint_offset", &box.getBigintOffset },
    .{ "MVM_p6opaque_offset_to_attr_idx", &attrs.offsetToAttrIdx },
    .{ "MVM_P6opaque_at_pos", &delegate.atPos },
};

// Generates, per entry of `exports`, `@export(function, .{ .name = symbol,
// .visibility = ... })`, after a compile-time check that the function's
// type is the type translate-c gives the header's declaration of that
// symbol: a mismatch is a compile error that names this file (the first
// argument) and the symbol (`shared.exportSymbols`, ../p6/shared.zig). The
// visibility is protected under -Dlto (the third argument) and default
// otherwise: a protected symbol stays in libmoar's dynamic table for
// outside callers, while a call from inside libmoar binds to this
// definition, which is what lets the LTO link inline it into its C callers.
comptime {
    shared.exportSymbols("P6opaque.zig", exports, @import("zig_options").lto);
}
