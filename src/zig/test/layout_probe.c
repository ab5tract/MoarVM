/* Compiled into the shim unit tests with libmoar's flags: the C compiler's
 * view of struct layouts, to compare with translate-c's. */
#include "moar.h"
#include <stddef.h>
size_t moar_probe_sizeof_tc(void) { return sizeof(MVMThreadContext); }
size_t moar_probe_sizeof_instance(void) { return sizeof(MVMInstance); }
size_t moar_probe_offsetof_num_temproots(void) { return offsetof(MVMThreadContext, num_temproots); }
size_t moar_probe_offsetof_int_const_cache(void) { return offsetof(MVMInstance, int_const_cache); }
size_t moar_probe_offsetof_object_st(void) { return offsetof(MVMObject, st); }
/* MVMDebugServerData is opaque to translate-c (bit-fields); orchestrate.zig
 * mirrors it and checks these against its mirror. */
size_t moar_probe_sizeof_debugserver(void) { return sizeof(MVMDebugServerData); }
size_t moar_probe_offsetof_debugserver_mutex_cond(void) { return offsetof(MVMDebugServerData, mutex_cond); }
size_t moar_probe_offsetof_debugserver_tell_threads(void) { return offsetof(MVMDebugServerData, tell_threads); }
size_t moar_probe_offsetof_debugserver_request_data(void) { return offsetof(MVMDebugServerData, request_data); }
size_t moar_probe_offsetof_debugserver_debugspam_protocol(void) { return offsetof(MVMDebugServerData, debugspam_protocol); }
/* The worklist.h macro the Zig worklist tests check against (translate-c
 * cannot translate its do/while body). */
void moar_probe_worklist_add_include_gen2_nocheck(MVMThreadContext *tc, MVMGCWorklist *worklist, MVMCollectable **item) {
    MVM_gc_worklist_add_include_gen2_nocheck(tc, worklist, item);
}
/* The array body, object and REPR data (VMArray.h), whose layouts the Zig
 * array's kind table and storage (src/zig/6model/reprs/vmarray) rely on. */
size_t moar_probe_sizeof_array_body(void) { return sizeof(MVMArrayBody); }
size_t moar_probe_sizeof_array(void) { return sizeof(MVMArray); }
size_t moar_probe_sizeof_array_repr_data(void) { return sizeof(MVMArrayREPRData); }
size_t moar_probe_offsetof_array_body_elems(void) { return offsetof(MVMArrayBody, elems); }
size_t moar_probe_offsetof_array_body_start(void) { return offsetof(MVMArrayBody, start); }
size_t moar_probe_offsetof_array_body_ssize(void) { return offsetof(MVMArrayBody, ssize); }
size_t moar_probe_offsetof_array_body_slots(void) { return offsetof(MVMArrayBody, slots); }
size_t moar_probe_offsetof_array_body(void) { return offsetof(MVMArray, body); }
size_t moar_probe_offsetof_array_repr_data_elem_size(void) { return offsetof(MVMArrayREPRData, elem_size); }
size_t moar_probe_offsetof_array_repr_data_slot_type(void) { return offsetof(MVMArrayREPRData, slot_type); }
size_t moar_probe_offsetof_array_repr_data_elem_type(void) { return offsetof(MVMArrayREPRData, elem_type); }
/* MVMOpInfo is opaque to translate-c (bit-fields); the Zig REPRs' spesh
 * hooks read only its leading opcode and its name (which the P6 family's
 * hooks print in a comment) through one mirror, src/zig/moar.zig's
 * OpInfoHead, whose test checks these against it. */
size_t moar_probe_offsetof_opinfo_opcode(void) { return offsetof(MVMOpInfo, opcode); }
size_t moar_probe_sizeof_opinfo_opcode(void) { return sizeof(((MVMOpInfo *)0)->opcode); }
size_t moar_probe_offsetof_opinfo_name(void) { return offsetof(MVMOpInfo, name); }
size_t moar_probe_sizeof_opinfo_name(void) { return sizeof(((MVMOpInfo *)0)->name); }
/* P6int's body, object and REPR data (P6int.h), which the Zig P6int
 * (src/zig/6model/reprs/p6/int.zig) uses through translate-c, and the
 * alignment mk_storage_spec gives each stored width. That is moar.h's
 * ALIGNOF, which until OB35's fix measured the padding of
 * struct { char c; t _h; } by arithmetic on a null pointer (the sanitizer
 * of a safe test build trapped that here), so the probe asks for the same
 * padding with offsetof; ALIGNOF itself is checked against it below. */
#define MOAR_PROBE_ALIGNOF(t) offsetof(struct { char c; t _h; }, _h)
size_t moar_probe_sizeof_p6int_body(void) { return sizeof(MVMP6intBody); }
size_t moar_probe_sizeof_p6int(void) { return sizeof(MVMP6int); }
size_t moar_probe_sizeof_p6int_repr_data(void) { return sizeof(MVMP6intREPRData); }
size_t moar_probe_offsetof_p6int_body_value(void) { return offsetof(MVMP6int, body.value); }
size_t moar_probe_offsetof_p6int_repr_data_bits(void) { return offsetof(MVMP6intREPRData, bits); }
size_t moar_probe_offsetof_p6int_repr_data_is_unsigned(void) { return offsetof(MVMP6intREPRData, is_unsigned); }
size_t moar_probe_offsetof_p6int_repr_data_storage_spec(void) { return offsetof(MVMP6intREPRData, storage_spec); }
size_t moar_probe_offsetof_p6int_repr_data_composed(void) { return offsetof(MVMP6intREPRData, composed); }
/* MVMSTable's size and the byte that says a type has been used (it sits in
 * what was padding at the struct's end; reprs/p6/shared.zig pins both). */
size_t moar_probe_sizeof_stable(void) { return sizeof(MVMSTable); }
size_t moar_probe_offsetof_stable_type_has_been_used(void) { return offsetof(MVMSTable, type_has_been_used); }
size_t moar_probe_alignof_int(int bits) {
    switch (bits) {
    case 64: return MOAR_PROBE_ALIGNOF(MVMint64);
    case 32: return MOAR_PROBE_ALIGNOF(MVMint32);
    case 16: return MOAR_PROBE_ALIGNOF(MVMint16);
    default: return MOAR_PROBE_ALIGNOF(MVMint8);
    }
}
/* P6num's body, object and REPR data (P6num.h), which the Zig P6num
 * (src/zig/6model/reprs/p6/num.zig) uses through translate-c, and the
 * alignment mk_storage_spec gives each stored width (measured with
 * offsetof, as above). */
size_t moar_probe_sizeof_p6num_body(void) { return sizeof(MVMP6numBody); }
size_t moar_probe_sizeof_p6num(void) { return sizeof(MVMP6num); }
size_t moar_probe_sizeof_p6num_repr_data(void) { return sizeof(MVMP6numREPRData); }
size_t moar_probe_offsetof_p6num_body_value(void) { return offsetof(MVMP6num, body.value); }
size_t moar_probe_offsetof_p6num_repr_data_bits(void) { return offsetof(MVMP6numREPRData, bits); }
size_t moar_probe_offsetof_p6num_repr_data_storage_spec(void) { return offsetof(MVMP6numREPRData, storage_spec); }
size_t moar_probe_offsetof_p6num_repr_data_composed(void) { return offsetof(MVMP6numREPRData, composed); }
size_t moar_probe_alignof_num(int bits) {
    switch (bits) {
    case 32: return MOAR_PROBE_ALIGNOF(MVMnum32);
    default: return MOAR_PROBE_ALIGNOF(MVMnum64);
    }
}
/* P6str's body and object (P6str.h), which the Zig P6str
 * (src/zig/6model/reprs/p6/str.zig) uses through translate-c, and the
 * alignment its storage spec carries. */
size_t moar_probe_sizeof_p6str_body(void) { return sizeof(MVMP6strBody); }
size_t moar_probe_sizeof_p6str(void) { return sizeof(MVMP6str); }
size_t moar_probe_offsetof_p6str_body_value(void) { return offsetof(MVMP6str, body.value); }
size_t moar_probe_alignof_pointer(void) { return MOAR_PROBE_ALIGNOF(void *); }
/* The allocation wrappers of alloc.h, compiled as libmoar's C compiles them
 * (Zig code calls translate-c's translation of the same inline functions):
 * alloc_wrappers_test.zig checks that none answers a request for 0 bytes
 * with NULL (OB25). */
void *moar_probe_malloc(size_t size) { return MVM_malloc(size); }
void *moar_probe_calloc(size_t num, size_t size) { return MVM_calloc(num, size); }
void *moar_probe_realloc(void *p, size_t size) { return MVM_realloc(p, size); }
void *moar_probe_recalloc(void *p, size_t old_size, size_t size) { return MVM_recalloc(p, old_size, size); }
void moar_probe_free(void *p) { MVM_free(p); }
/* moar.h's ALIGNOF for each type src/ applies it to, through moar.h as the
 * REPRs see it, beside the padding before the type in a struct of its own
 * (offsetof on a named struct), the value ALIGNOF stands for: alignof_test.zig
 * compares the two, and both with Zig's @alignOf of the translated type
 * (OB35). In the safe test build the sanitizer stopped at the first of
 * these while ALIGNOF measured the padding through a null pointer. */
#define MOAR_PROBE_ALIGNMENT(name, t) \
    struct moar_probe_padding_##name { char c; t h; }; \
    size_t moar_probe_alignof_macro_##name(void) { return ALIGNOF(t); } \
    size_t moar_probe_alignof_padding_##name(void) { return offsetof(struct moar_probe_padding_##name, h); }
MOAR_PROBE_ALIGNMENT(pointer, void *)
MOAR_PROBE_ALIGNMENT(object_pointer, MVMObject *)
MOAR_PROBE_ALIGNMENT(int64, MVMint64)
MOAR_PROBE_ALIGNMENT(int32, MVMint32)
MOAR_PROBE_ALIGNMENT(int16, MVMint16)
MOAR_PROBE_ALIGNMENT(int8, MVMint8)
MOAR_PROBE_ALIGNMENT(num64, MVMnum64)
MOAR_PROBE_ALIGNMENT(num32, MVMnum32)
MOAR_PROBE_ALIGNMENT(ao_t, AO_t)
MOAR_PROBE_ALIGNMENT(native_call_body, MVMNativeCallBody)
MOAR_PROBE_ALIGNMENT(p6bigint_body, MVMP6bigintBody)
