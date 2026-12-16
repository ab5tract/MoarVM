//! The P6opaque REPR's declaration and the vtable built from it: which
//! function of this directory fills which slot of `MVMREPROps`
//! (`P6opaque_this_repr`, P6opaque.c 2765-2834). It is here, and not in
//! ../P6opaque.zig, so that the unit tests can build the table in their own
//! binary: a test cannot import the root file, whose exported symbols the
//! linked library defines too.
const moar = @import("moar");
const c = moar.c;
const repr = @import("../../repr.zig");
const attrs = @import("attrs.zig");
const body = @import("body.zig");
const box = @import("box.zig");
const compose_file = @import("compose.zig");
const delegate = @import("delegate.zig");
const serial = @import("serial.zig");
const spesh_file = @import("spesh.zig");

/// The P6opaque REPR over an allocator: its declaration and the vtable
/// `repr.Ops` builds from it. `Source` is a struct type with `pub fn get()
/// std.mem.Allocator`, the allocator of the REPR data's blocks and of a
/// replaced body's free, which must be the VM's (`layout.Blocks` has why):
/// ../P6opaque.zig passes one that returns `moar.mvm_allocator`, and so do
/// the unit tests. The REPR is generic over `Source` although every caller
/// passes the same allocator: the allocator is named once, in the root
/// file, and the functions that allocate or free reach it through this
/// parameter, as in the P6 family (../p6/int.zig). That is the place where
/// another allocator would be tried; none is correct until the zeroed
/// blocks and the free at a safepoint go through `Source` too.
/// `Repr(Source)` is the namespace
///
/// ```zig
/// struct {
///     pub const declaration = struct { ... }; // slot name => function, below
///     pub const table: c.MVMREPROps = repr.Ops(declaration);
/// }
/// ```
///
/// with no state; one `table` exists per `Source`. Four slots hold
/// functions that are generated per `Source` (`compose`,
/// `deserialize_repr_data`, `gc_free`, `gc_free_repr_data`: the ones that
/// allocate or free through it) and one a function generated per table
/// (`type_object_for`, which installs the table's address in the STables
/// it makes).
pub fn Repr(comptime Source: type) type {
    return struct {
        const Frees = body.Frees(Source);

        /// The REPR as `repr.Ops` reads it: each public declaration fills
        /// the vtable slot of its name, in the C table's order.
        /// `repr.Ops` (../../repr.zig) goes by these rules. A public
        /// declaration whose name is no slot (a misspelling) or whose type
        /// is not the slot's is a compile error, and so is a missing
        /// `name`, `ID`, `type_object_for`, `allocate`, `get_storage_spec`
        /// or `compose`. A slot that is not declared gets the VM's
        /// `MVM_REPR_DEFAULT_*` function where reprs.h has one for it (the
        /// attribute, box, positional and associative functions and
        /// `elems`) and null where it has none (the other hooks). A slot
        /// declared `null` is null whatever its default (the six required
        /// ones cannot be). A slot is written as a bare function where the
        /// function is one of this directory, in Zig, and as `&c.MVM_...`
        /// where it is a C function of the VM; `repr.Ops` takes both.
        ///
        /// The result is P6opaque.c's table, slot for slot
        /// (test/p6opaque_vtable_c.tsv; test/p6opaque_vtable_intended.tsv,
        /// the list of slots meant to differ, is empty):
        ///
        /// - the four `pos_funcs` slots of a REPR without dimensions
        ///   (`at_pos_multidim`, `bind_pos_multidim`, `dimensions`,
        ///   `set_dimensions`) hold the VM's
        ///   `MVM_REPR_DEFAULT_*_NO_MULTIDIM` functions, named here because
        ///   `repr.Ops` would fill in the plain defaults;
        /// - the five `pos_funcs` slots after them
        ///   (`get_elem_storage_spec`, `pos_as_atomic`,
        ///   `pos_as_atomic_multidim`, `write_buf`, `read_buf`) are not
        ///   declared and get `repr.Ops`'s plain defaults, as the C table
        ///   names them;
        /// - `ass_funcs.get_value_storage_spec` is declared null: the C
        ///   table has NULL there, and `repr.Ops` would fill in a default;
        /// - `gc_cleanup`, `unmanaged_size` and `describe_refs` are not
        ///   declared and have no default: null, as in the C.
        pub const declaration = struct {
            pub const name = "P6opaque";
            pub const ID = c.MVM_REPR_ID_P6opaque;
            // `table` below is built from this struct, and this slot refers
            // to `table`: a cycle that compiles because the slot needs only
            // `&table`, the address of a container-level constant (see
            // ../VMArray.zig).
            pub const type_object_for = body.typeObjectFor(&table);
            pub const allocate = body.allocate;
            pub const initialize = body.initialize;
            pub const copy_to = body.copyTo;
            pub const attr_funcs = struct {
                pub const get_attribute = attrs.getAttribute;
                pub const bind_attribute = attrs.bindAttribute;
                pub const hint_for = attrs.hintFor;
                pub const is_attribute_initialized = attrs.isAttributeInitialized;
                pub const attribute_as_atomic = attrs.attributeAsAtomic;
            };
            pub const box_funcs = struct {
                pub const set_int = box.setInt;
                pub const get_int = box.getInt;
                pub const set_num = box.setNum;
                pub const get_num = box.getNum;
                pub const set_str = box.setStr;
                pub const get_str = box.getStr;
                pub const set_uint = box.setUint;
                pub const get_uint = box.getUint;
                pub const get_boxed_ref = box.getBoxedRef;
            };
            pub const pos_funcs = struct {
                pub const at_pos = delegate.atPos;
                pub const bind_pos = delegate.bindPos;
                pub const set_elems = delegate.setElems;
                pub const push = delegate.push;
                pub const pop = delegate.pop;
                pub const unshift = delegate.unshift;
                pub const shift = delegate.shift;
                pub const slice = delegate.slice;
                pub const splice = delegate.splice;
                pub const at_pos_multidim = &c.MVM_REPR_DEFAULT_AT_POS_MULTIDIM_NO_MULTIDIM;
                pub const bind_pos_multidim = &c.MVM_REPR_DEFAULT_BIND_POS_MULTIDIM_NO_MULTIDIM;
                pub const dimensions = &c.MVM_REPR_DEFAULT_DIMENSIONS_NO_MULTIDIM;
                pub const set_dimensions = &c.MVM_REPR_DEFAULT_SET_DIMENSIONS_NO_MULTIDIM;
            };
            pub const ass_funcs = struct {
                pub const at_key = delegate.atKey;
                pub const bind_key = delegate.bindKey;
                pub const exists_key = delegate.existsKey;
                pub const delete_key = delegate.deleteKey;
                pub const get_value_storage_spec = null;
            };
            pub const elems = delegate.elems;
            pub const get_storage_spec = box.getStorageSpec;
            pub const change_type = body.changeType;
            pub const serialize = serial.serialize;
            pub const deserialize = serial.deserialize;
            pub const serialize_repr_data = serial.serializeReprData;
            pub const deserialize_repr_data = serial.ReprDataReader(Source).deserializeReprData;
            pub const deserialize_stable_size = serial.deserializeStableSize;
            pub const gc_mark = body.gcMark;
            pub const gc_free = Frees.gcFree;
            pub const gc_mark_repr_data = body.gcMarkReprData;
            pub const gc_free_repr_data = Frees.gcFreeReprData;
            pub const compose = compose_file.Compose(Source).compose;
            pub const spesh = spesh_file.spesh;
        };

        /// P6opaque's vtable over `Source`'s allocator, with static
        /// storage as the C's `P6opaque_this_repr`.
        /// `declaration.type_object_for` holds its address (see there).
        pub const table: c.MVMREPROps = repr.Ops(declaration);
    };
}
