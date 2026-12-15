#include "moar.h"
#ifdef MVM_BOOL
#include <stdbool.h>
#endif

/* This representation's function pointer table. */
static const MVMREPROps P6int_this_repr;

static void mk_storage_spec(MVMThreadContext *tc, MVMuint16 bits, MVMuint16 is_unsigned, MVMStorageSpec *spec) {
    /* create storage spec */
    spec->inlineable      = MVM_STORAGE_SPEC_INLINED;
    spec->boxed_primitive = is_unsigned ? MVM_STORAGE_SPEC_BP_UINT64 : MVM_STORAGE_SPEC_BP_INT;
    spec->can_box         = MVM_STORAGE_SPEC_CAN_BOX_INT;
    spec->bits            = bits;
    spec->is_unsigned     = is_unsigned;
    switch (bits) {
    case 64: spec->align = ALIGNOF(MVMint64); break;
    case 32: spec->align = ALIGNOF(MVMint32); break;
    case 16: spec->align = ALIGNOF(MVMint16); break;
    default: spec->align = ALIGNOF(MVMint8);  break;
    }
}


/* Creates a new type object of this representation, and associates it with
 * the given HOW. */
static MVMObject * type_object_for(MVMThreadContext *tc, MVMObject *HOW) {
    MVMSTable *st  = MVM_gc_allocate_stable(tc, &P6int_this_repr, HOW);

    MVMROOT(tc, st) {
        MVMObject *obj = MVM_gc_allocate_type_object(tc, st);
        MVMP6intREPRData *repr_data = (MVMP6intREPRData *)MVM_malloc(sizeof(MVMP6intREPRData));

        repr_data->bits = sizeof(MVMint64) * 8;
        repr_data->is_unsigned = 0;
        repr_data->composed = 0;
        mk_storage_spec(tc, repr_data->bits, repr_data->is_unsigned, &repr_data->storage_spec);
        MVM_ASSIGN_REF(tc, &(st->header), st->WHAT, obj);
        st->size = sizeof(MVMP6int);
        st->REPR_data = repr_data;

    }

    return st->WHAT;
}

/* Allocates an object of this representation, and notes that the type now has
 * one: from then on it cannot be composed to another width or signedness. */
static MVMObject * allocate(MVMThreadContext *tc, MVMSTable *st) {
    MVM_6model_note_type_used(st);
    return MVM_gc_allocate_object(tc, st);
}

/* Copies the body of one object to another. */
static void copy_to(MVMThreadContext *tc, MVMSTable *st, void *src, MVMObject *dest_root, void *dest) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    MVMP6intBody *src_body  = (MVMP6intBody *)src;
    MVMP6intBody *dest_body = (MVMP6intBody *)dest;
    switch (repr_data->bits) {
        case 64: dest_body->value.i64 = src_body->value.i64; break;
        case 32: dest_body->value.i32 = src_body->value.i32; break;
        case 16: dest_body->value.i16 = src_body->value.i16; break;
        default: dest_body->value.i8 = src_body->value.i8; break;
    }
}

static void set_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint64 value) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 64: ((MVMP6intBody *)data)->value.u64 = value; break;
        case 32: ((MVMP6intBody *)data)->value.u32 = (MVMuint32)value; break;
        case 16: ((MVMP6intBody *)data)->value.u16 = (MVMuint16)value; break;
        default: ((MVMP6intBody *)data)->value.u8 = (MVMuint8)value; break;
    }
}

static MVMuint64 get_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 64: return ((MVMP6intBody *)data)->value.u64;
        case 32: return ((MVMP6intBody *)data)->value.u32;
        case 16: return ((MVMP6intBody *)data)->value.u16;
        default: return ((MVMP6intBody *)data)->value.u8;
    }
}

void MVMP6int_set_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 value) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 64: ((MVMP6intBody *)data)->value.i64 = value; break;
        case 32: ((MVMP6intBody *)data)->value.i32 = (MVMint32)value; break;
        case 16: ((MVMP6intBody *)data)->value.i16 = (MVMint16)value; break;
        default: ((MVMP6intBody *)data)->value.i8 = (MVMint8)value; break;
    }
}

MVMint64 MVMP6int_get_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 64: return ((MVMP6intBody *)data)->value.i64;
        case 32: return ((MVMP6intBody *)data)->value.i32;
        case 16: return ((MVMP6intBody *)data)->value.i16;
        default: return ((MVMP6intBody *)data)->value.i8;
    }
}

MVMint16 MVMP6int_is_unsigned(MVMSTable *st) {
    return ((MVMP6intREPRData *)st->REPR_data)->is_unsigned;
}

/* Frees the representation data of an STable and clears the pointer. The
 * collector calls this when it frees the STable (MVM_6model_stable_gc_free).
 * A repossessed STable's REPR data is freed the same way: serialization.c
 * moves it into a second STable (deserialize_stable) and leaves that one to
 * the collector, so no STable that is in use goes on without its data. */
static void gc_free_repr_data(MVMThreadContext *tc, MVMSTable *st) {
    MVM_free_null(st->REPR_data);
}

static const MVMStorageSpec default_storage_spec = {
    MVM_STORAGE_SPEC_INLINED,     /* inlineable */
    sizeof(MVMint64) * 8,         /* bits */
    ALIGNOF(MVMint64),            /* align */
    MVM_STORAGE_SPEC_BP_INT,      /* boxed_primitive */
    MVM_STORAGE_SPEC_CAN_BOX_INT, /* can_box */
    0,                            /* is_unsigned */
};


/* Gets the storage specification for this representation. An STable without
 * REPR data answers with the default. An STable stubbed from serialized data
 * is not one: it has its REPR data, and so its own width, from the moment it
 * is stubbed (deserialize_stable_size). The one that is left is a stub whose
 * serialized REPR data was refused; a repossessed STable keeps its data while
 * the row is read (deserialize_stable in serialization.c). REPR data always
 * holds one of the supported widths (the new type's 64, or what compose or
 * the deserializer checked), and its spec is made from that width. */
static const MVMStorageSpec * get_storage_spec(MVMThreadContext *tc, MVMSTable *st) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    if (repr_data)
        return &repr_data->storage_spec;
    return &default_storage_spec;
}

/* The widths a type of this representation can have. */
static MVMint32 width_is_supported(MVMint64 bits) {
    return bits ==  1 || bits ==  2 || bits ==  4 || bits == 8
        || bits == 16 || bits == 32 || bits == 64;
}

/* Compose the representation. The width and the signedness are read and
 * checked as the 64-bit integers they are given as, and stored only when every
 * read and check has passed: a compose that throws leaves the type as it was.
 *
 * A type's width and signedness are what its boxes, the attribute slots laid
 * out from it and the code specialized for it were made with. So once they
 * are settled (a compose with the "integer" key has succeeded, or the type
 * was read from serialized data) or the type has been used, a compose that
 * would change either is refused; one that says what the type already is
 * does nothing. The refusal says which it is: a type that is settled is
 * "already composed", whether or not it has also been used; a type that was
 * never composed and has only been used is "already in use". */
static void compose(MVMThreadContext *tc, MVMSTable *st, MVMObject *info_hash) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    MVMStringConsts  str_consts = tc->instance->str_consts;

    MVMObject *info = MVM_repr_at_key_o(tc, info_hash, str_consts.integer);
    if (!MVM_is_null(tc, info)) {
        MVMObject *bits_object        = MVM_repr_at_key_o(tc, info, str_consts.bits);
        MVMObject *is_unsigned_object = MVM_repr_at_key_o(tc, info, str_consts.unsigned_str);
        /* Without "bits" the width is the default's; without "unsigned" the
         * signedness is the one the type has. */
        MVMint64 new_bits        = default_storage_spec.bits;
        MVMint64 new_is_unsigned = repr_data->is_unsigned;

        if (!MVM_is_null(tc, bits_object)) {
            new_bits = MVM_repr_get_int(tc, bits_object);

            switch (new_bits) {
                case MVM_P6INT_C_TYPE_CHAR:     new_bits = 8 * sizeof(char);      break;
                case MVM_P6INT_C_TYPE_SHORT:    new_bits = 8 * sizeof(short);     break;
                case MVM_P6INT_C_TYPE_INT:      new_bits = 8 * sizeof(int);       break;
                case MVM_P6INT_C_TYPE_LONG:     new_bits = 8 * sizeof(long);      break;
                case MVM_P6INT_C_TYPE_LONGLONG: new_bits = 8 * sizeof(long long); break;
                case MVM_P6INT_C_TYPE_SIZE_T:   new_bits = 8 * sizeof(size_t);    break;
#ifdef MVM_BOOL
                case MVM_P6INT_C_TYPE_BOOL:     new_bits = 8 * sizeof(MVM_BOOL);  break;
#else
                case MVM_P6INT_C_TYPE_BOOL:     new_bits = 8 * sizeof(char);      break;
#endif
                case MVM_P6INT_C_TYPE_ATOMIC:   new_bits = 8 * sizeof(AO_t);      break;
            }

            if (!width_is_supported(new_bits))
                MVM_exception_throw_adhoc(tc, "MVMP6int: Unsupported int size (%"PRId64"bit)", new_bits);
        }

        /* Any value that is not 0 means unsigned. */
        if (!MVM_is_null(tc, is_unsigned_object))
            new_is_unsigned = MVM_repr_get_int(tc, is_unsigned_object) != 0;

        if ((repr_data->composed || st->type_has_been_used)
                && (new_bits != repr_data->bits || new_is_unsigned != repr_data->is_unsigned)) {
            const char *debug_name = MVM_6model_get_stable_debug_name(tc, st);
            if (repr_data->composed)
                MVM_exception_throw_adhoc(tc,
                    "MVMP6int: Type %s is already composed with another width or signedness",
                    *debug_name ? debug_name : "<anon>");
            else
                MVM_exception_throw_adhoc(tc,
                    "MVMP6int: Type %s is already in use and cannot be composed with another width or signedness",
                    *debug_name ? debug_name : "<anon>");
        }

        repr_data->bits        = (MVMint16)new_bits;
        repr_data->is_unsigned = (MVMint16)new_is_unsigned;
        mk_storage_spec(tc, repr_data->bits, repr_data->is_unsigned, &repr_data->storage_spec);
        repr_data->composed    = 1;
    }
}

/* Serializes the REPR data. */
static void serialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationWriter *writer) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    MVM_serialization_write_int(tc, writer, repr_data->bits);
    MVM_serialization_write_int(tc, writer, repr_data->is_unsigned);
}

/* Deserializes representation data. The two reads throw when the data ends
 * early and the check throws for a width no type can have, so nothing is
 * allocated or stored before them: a throw leaves the STable as it was.
 *
 * An STable that was stubbed has REPR data already, read from these same
 * bytes by deserialize_stable_size, and it is filled in place: no second
 * block. An STable without REPR data gets a new block; that is the second
 * STable that serialization.c reads the row of a repossessed STable into
 * (deserialize_stable), which gives the block to the repossessed STable when
 * the whole row has been read. */
static void deserialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    MVMint64 bits        = MVM_serialization_read_int(tc, reader);
    MVMint64 is_unsigned = MVM_serialization_read_int(tc, reader);
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;

    if (!width_is_supported(bits))
        MVM_exception_throw_adhoc(tc, "MVMP6int: Unsupported int size (%"PRId64"bit)", bits);

    if (!repr_data)
        repr_data = (MVMP6intREPRData *)MVM_malloc(sizeof(MVMP6intREPRData));
    repr_data->bits        = (MVMint16)bits;
    /* Any value that is not 0 means unsigned, as in compose. */
    repr_data->is_unsigned = is_unsigned != 0;
    mk_storage_spec(tc, repr_data->bits, repr_data->is_unsigned, &repr_data->storage_spec);

    /* The compose that settled these is not in the data, and the data may
     * hold objects of the type that have not been asked for yet: the type
     * counts as composed and as used. */
    repr_data->composed = 1;
    MVM_6model_note_type_used(st);

    st->REPR_data = repr_data;
}

/* Sets the size of the STable and, for an STable that has no REPR data, reads
 * its REPR data. serialization.c calls this when it stubs an STable
 * (stub_stable), with the reader at the STable's serialized REPR data, and
 * restores the reader afterwards; it reads the STable itself later, or never.
 * In between, other types are laid out from what this one answers for its
 * storage spec: P6opaque sizes a class and places its attributes that way,
 * and the reader comes to a class before the attribute types it stubbed for
 * it. So the stub must answer its own width. With the default instead, a class
 * read from the serialized data that also holds its 8-bit attribute type had
 * eight bytes for the attribute, and another layout than a mixin type
 * composed from it later in the process. */
static void deserialize_stable_size(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    st->size = sizeof(MVMP6int);
    if (!st->REPR_data)
        deserialize_repr_data(tc, st, reader);
}

static void deserialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMSerializationReader *reader) {
    MVMP6int_set_int(tc, st, root, data, MVM_serialization_read_int(tc, reader));
}

static void serialize(MVMThreadContext *tc, MVMSTable *st, void *data, MVMSerializationWriter *writer) {
    MVM_serialization_write_int(tc, writer, MVMP6int_get_int(tc, st, NULL, data));
}

static void spesh(MVMThreadContext *tc, MVMSTable *st, MVMSpeshGraph *g, MVMSpeshBB *bb, MVMSpeshIns *ins) {
    MVMP6intREPRData *repr_data = (MVMP6intREPRData *)st->REPR_data;
    switch (ins->info->opcode) {
        case MVM_OP_box_i: {
            if (repr_data->bits == 64 && !(st->mode_flags & MVM_FINALIZE_TYPE)) {
                /* Turn into a sp_fastbox_i[_ic] instruction. */
                MVMint32 int_cache_type_idx = MVM_intcache_type_index(tc, st->WHAT);
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                MVMSpeshOperand *orig_operands = ins->operands;

                MVM_spesh_graph_add_comment(tc, g, ins, "box_i into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                /* The instruction allocates without calling allocate, with the
                 * width baked in: the type counts as used from here on. */
                MVM_6model_note_type_used(st);
                ins->info = MVM_op_get_op(int_cache_type_idx < 0
                        ? MVM_OP_sp_fastbox_i
                        : MVM_OP_sp_fastbox_i_ic);
                ins->operands = MVM_spesh_alloc(tc, g, 6 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1].lit_i16 = st->size;
                ins->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                ins->operands[3].lit_i16 = offsetof(MVMP6int, body.value);
                ins->operands[4] = orig_operands[1];
                ins->operands[5].lit_i16 = (MVMint16)int_cache_type_idx;
                MVM_spesh_usages_delete_by_reg(tc, g, orig_operands[2], ins);
                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE;
                tgt_facts->type = st->WHAT;
            }
            break;
        }
        case MVM_OP_box_u: {
            if (repr_data->bits == 64 && !(st->mode_flags & MVM_FINALIZE_TYPE)) {
                /* Turn into a sp_fastbox_u[_ic] instruction. */
                MVMint32 int_cache_type_idx = MVM_intcache_type_index(tc, st->WHAT);
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                MVMSpeshOperand *orig_operands = ins->operands;

                MVM_spesh_graph_add_comment(tc, g, ins, "box_u into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                /* As for box_i. */
                MVM_6model_note_type_used(st);
                ins->info = MVM_op_get_op(int_cache_type_idx < 0
                        ? MVM_OP_sp_fastbox_u
                        : MVM_OP_sp_fastbox_u_ic);
                ins->operands = MVM_spesh_alloc(tc, g, 6 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1].lit_i16 = st->size;
                ins->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                ins->operands[3].lit_i16 = offsetof(MVMP6int, body.value);
                ins->operands[4] = orig_operands[1];
                ins->operands[5].lit_i16 = (MVMint16)int_cache_type_idx;
                MVM_spesh_usages_delete_by_reg(tc, g, orig_operands[2], ins);
                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE;
                tgt_facts->type = st->WHAT;
            }
            break;
        }
        case MVM_OP_unbox_i:
        case MVM_OP_decont_i: {
            MVMint32 bits = repr_data->bits;
            MVMuint16 op = bits == 64 ? MVM_OP_sp_get_i64 :
                           bits == 32 ? MVM_OP_sp_get_i32 :
                           bits == 16 ? MVM_OP_sp_get_i16 :
                           bits == 8  ? MVM_OP_sp_get_i8  : 0;
            /* The decont of a container type is the container's fetch and
             * is left as it is, before its facts are used (OB225). Only an
             * object known to be concrete has a value to read: the
             * interpreter refuses a type object (OB183's sibling). */
            if (op > 0 && !MVM_6model_container_decont_is_a_fetch(st, ins->info->opcode)
                    && (MVM_spesh_get_and_use_facts(tc, g, ins->operands[1])->flags & MVM_SPESH_FACT_CONCRETE)) {
                /* Lower into a direct memory read. */
                MVMSpeshOperand *orig_operands = ins->operands;

                MVM_spesh_graph_add_comment(tc, g, ins, "%s from a %s",
                        ins->info->name,
                        MVM_6model_get_stable_debug_name(tc, st));

                ins->info = MVM_op_get_op(op);
                ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1] = orig_operands[1];
                ins->operands[2].lit_i16 = offsetof(MVMP6int, body.value);
            }
            break;
        }
        case MVM_OP_unbox_u:
        case MVM_OP_decont_u: {
            MVMint32 bits = repr_data->bits;
            MVMuint16 op = bits == 64 ? MVM_OP_sp_get_u64 :
                           bits == 32 ? MVM_OP_sp_get_u32 :
                           bits == 16 ? MVM_OP_sp_get_u16 :
                           bits == 8  ? MVM_OP_sp_get_u8  : 0;
            /* The decont of a container type is the container's fetch and
             * is left as it is, before its facts are used (OB225). Only an
             * object known to be concrete has a value to read: the
             * interpreter refuses a type object (OB183's sibling). */
            if (op > 0 && !MVM_6model_container_decont_is_a_fetch(st, ins->info->opcode)
                    && (MVM_spesh_get_and_use_facts(tc, g, ins->operands[1])->flags & MVM_SPESH_FACT_CONCRETE)) {
                /* Lower into a direct memory read. */
                MVMSpeshOperand *orig_operands = ins->operands;

                MVM_spesh_graph_add_comment(tc, g, ins, "%s from a %s",
                        ins->info->name,
                        MVM_6model_get_stable_debug_name(tc, st));

                ins->info = MVM_op_get_op(op);
                ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1] = orig_operands[1];
                ins->operands[2].lit_i16 = offsetof(MVMP6int, body.value);
            }
            break;
        }
    }
}
/* Initializes the representation. */
const MVMREPROps * MVMP6int_initialize(MVMThreadContext *tc) {
    return &P6int_this_repr;
}

static const MVMREPROps P6int_this_repr = {
    type_object_for,
    /* serialization.c allocates boxes of BOOTInt with MVM_gc_allocate_object
     * itself and relies on the next line. It skips the note allocate makes,
     * which BOOTInt does not need: the int cache is filled through this slot
     * when the VM starts. */
    allocate,
    NULL, /* initialize */
    copy_to,
    MVM_REPR_DEFAULT_ATTR_FUNCS,
    {
        MVMP6int_set_int,
        MVMP6int_get_int,
        MVM_REPR_DEFAULT_SET_NUM,
        MVM_REPR_DEFAULT_GET_NUM,
        MVM_REPR_DEFAULT_SET_STR,
        MVM_REPR_DEFAULT_GET_STR,
        set_uint,
        get_uint,
        MVM_REPR_DEFAULT_GET_BOXED_REF
    },    /* box_funcs */
    MVM_REPR_DEFAULT_POS_FUNCS,
    MVM_REPR_DEFAULT_ASS_FUNCS,
    MVM_REPR_DEFAULT_ELEMS,
    get_storage_spec,
    NULL, /* change_type */
    serialize,
    deserialize,
    serialize_repr_data,
    deserialize_repr_data,
    deserialize_stable_size,
    NULL, /* gc_mark */
    NULL, /* gc_free */
    NULL, /* gc_cleanup */
    NULL, /* gc_mark_repr_data */
    gc_free_repr_data,
    compose,
    spesh,
    "P6int", /* name */
    MVM_REPR_ID_P6int,
    NULL, /* unmanaged_size */
    NULL, /* describe_refs */
};
