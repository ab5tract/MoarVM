#include "moar.h"

/* This representation's function pointer table. */
static const MVMREPROps P6num_this_repr;

static void mk_storage_spec(MVMThreadContext *tc, MVMuint16 bits, MVMStorageSpec *spec) {
    spec->bits = bits;
    spec->inlineable      = MVM_STORAGE_SPEC_INLINED;
    spec->boxed_primitive = MVM_STORAGE_SPEC_BP_NUM;
    spec->can_box         = MVM_STORAGE_SPEC_CAN_BOX_NUM;
    spec->is_unsigned     = 0;
    switch (bits) {
        case 64: spec->align = ALIGNOF(MVMnum64); break;
        case 32: spec->align = ALIGNOF(MVMnum32); break;
        default: spec->align = ALIGNOF(MVMnum64); break;
    }
}

/* Creates a new type object of this representation, and associates it with
 * the given HOW. */
static MVMObject * type_object_for(MVMThreadContext *tc, MVMObject *HOW) {
    MVMSTable *st  = MVM_gc_allocate_stable(tc, &P6num_this_repr, HOW);

    MVMROOT(tc, st) {
        MVMObject *obj = MVM_gc_allocate_type_object(tc, st);
        MVMP6numREPRData *repr_data = (MVMP6numREPRData *)MVM_malloc(sizeof(MVMP6numREPRData));

        repr_data->bits = sizeof(MVMnum64) * 8;
        repr_data->composed = 0;
        mk_storage_spec(tc, repr_data->bits, &repr_data->storage_spec);
        MVM_ASSIGN_REF(tc, &(st->header), st->WHAT, obj);
        st->size = sizeof(MVMP6num);
        st->REPR_data = repr_data;
    }

    return st->WHAT;
}

/* Allocates an object of this representation, and notes that the type now has
 * one: from then on it cannot be composed to another width. */
static MVMObject * allocate(MVMThreadContext *tc, MVMSTable *st) {
    MVM_6model_note_type_used(st);
    return MVM_gc_allocate_object(tc, st);
}

/* Copies the body of one object to another. */
static void copy_to(MVMThreadContext *tc, MVMSTable *st, void *src, MVMObject *dest_root, void *dest) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    MVMP6numBody     *src_body  = (MVMP6numBody *)src;
    MVMP6numBody     *dest_body = (MVMP6numBody *)dest;
    switch (repr_data->bits) {
        case 32: dest_body->value.n32 = src_body->value.n32; break;
        default: dest_body->value.n64 = src_body->value.n64; break;
    }
}

static void set_num(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMnum64 value) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 32: ((MVMP6numBody *)data)->value.n32 = (MVMnum32)value; break;
        default: ((MVMP6numBody *)data)->value.n64 = value; break;
    }
}

static MVMnum64 get_num(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    switch (repr_data->bits) {
        case 32: return ((MVMP6numBody *)data)->value.n32;
        default: return ((MVMP6numBody *)data)->value.n64;
    }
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
    sizeof(MVMnum64) * 8,         /* bits */
    ALIGNOF(MVMnum64),            /* align */
    MVM_STORAGE_SPEC_BP_NUM,      /* boxed_primitive */
    MVM_STORAGE_SPEC_CAN_BOX_NUM, /* can_box */
    0,                            /* is_unsigned */
};


/* Gets the storage specification for this representation. An STable without
 * REPR data answers with the default. An STable stubbed from serialized data
 * is not one: it has its REPR data, and so its own width, from the moment it
 * is stubbed (deserialize_stable_size). The one that is left is a stub whose
 * serialized REPR data was refused; a repossessed STable keeps its data while
 * the row is read (deserialize_stable in serialization.c). REPR data always
 * holds a width that was checked (the new type's 64, or what compose or the
 * deserializer accepted), and its spec is made from that width. */
static const MVMStorageSpec * get_storage_spec(MVMThreadContext *tc, MVMSTable *st) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    if (repr_data)
        return &repr_data->storage_spec;
    return &default_storage_spec;
}

/* The widths a type of this representation can have. */
static MVMint32 width_is_supported(MVMint64 bits) {
    return bits == 32 || bits == 64;
}

/* Compose the representation. The width is read and checked as the 64-bit
 * integer it is given as, and stored only when the read and the check have
 * passed: a compose that throws leaves the type as it was.
 *
 * A type's width is what its boxes, the attribute slots laid out from it and
 * the code specialized for it were made with. So once it is settled (a compose
 * with the "float" key has succeeded, or the type was read from serialized
 * data) or the type has been used, a compose to the other width is refused;
 * one to the width the type already has does nothing. The refusal says
 * which it is: a type whose width is settled is "already composed", whether
 * or not it has also been used; a type that was never composed and has only
 * been used is "already in use". */
static void compose(MVMThreadContext *tc, MVMSTable *st, MVMObject *info_hash) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    MVMStringConsts  str_consts = tc->instance->str_consts;

    MVMObject *info = MVM_repr_at_key_o(tc, info_hash, str_consts.float_str);
    if (!MVM_is_null(tc, info)) {
        MVMObject *bits_object = MVM_repr_at_key_o(tc, info, str_consts.bits);
        /* Without "bits" the width is the one the type has. */
        MVMint64 new_bits = repr_data->bits;

        if (!MVM_is_null(tc, bits_object)) {
            new_bits = MVM_repr_get_int(tc, bits_object);

            switch (new_bits) {
                case MVM_P6NUM_C_TYPE_FLOAT:      new_bits = 8 * sizeof(float);       break;
                case MVM_P6NUM_C_TYPE_DOUBLE:     new_bits = 8 * sizeof(double);      break;
                case MVM_P6NUM_C_TYPE_LONGDOUBLE: new_bits = 8 * sizeof(long double); break;
            }

            if (!width_is_supported(new_bits))
                MVM_exception_throw_adhoc(tc, "MVMP6num: Unsupported num size (%"PRId64"bit)", new_bits);
        }

        if ((repr_data->composed || st->type_has_been_used) && new_bits != repr_data->bits) {
            const char *debug_name = MVM_6model_get_stable_debug_name(tc, st);
            if (repr_data->composed)
                MVM_exception_throw_adhoc(tc,
                    "MVMP6num: Type %s is already composed with another width",
                    *debug_name ? debug_name : "<anon>");
            else
                MVM_exception_throw_adhoc(tc,
                    "MVMP6num: Type %s is already in use and cannot be composed with another width",
                    *debug_name ? debug_name : "<anon>");
        }

        repr_data->bits     = (MVMint16)new_bits;
        mk_storage_spec(tc, repr_data->bits, &repr_data->storage_spec);
        repr_data->composed = 1;
    }
}

/* Serializes the REPR data. */
static void serialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationWriter *writer) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    MVM_serialization_write_int(tc, writer, repr_data->bits);
}

/* Deserializes representation data. The read throws when the data ends early
 * and the check throws for a width no type can have (the two compose accepts),
 * so nothing is allocated or stored before them: a throw leaves the STable as
 * it was.
 *
 * An STable that was stubbed has REPR data already, read from these same
 * bytes by deserialize_stable_size, and it is filled in place: no second
 * block. An STable without REPR data gets a new block; that is the second
 * STable that serialization.c reads the row of a repossessed STable into
 * (deserialize_stable), which gives the block to the repossessed STable when
 * the whole row has been read. */
static void deserialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    MVMint64 bits = MVM_serialization_read_int(tc, reader);
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;

    if (!width_is_supported(bits))
        MVM_exception_throw_adhoc(tc, "MVMP6num: Unsupported num size (%"PRId64"bit)", bits);

    if (!repr_data)
        repr_data = (MVMP6numREPRData *)MVM_malloc(sizeof(MVMP6numREPRData));
    repr_data->bits = (MVMint16)bits;
    mk_storage_spec(tc, repr_data->bits, &repr_data->storage_spec);

    /* The compose that settled the width is not in the data, and the data may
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
 * read from the serialized data that also holds its 32-bit attribute type
 * had eight bytes for the attribute, and another layout than a mixin type
 * composed from it later in the process. */
static void deserialize_stable_size(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    st->size = sizeof(MVMP6num);
    if (!st->REPR_data)
        deserialize_repr_data(tc, st, reader);
}

static void deserialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMSerializationReader *reader) {
    MVMnum64 value = MVM_serialization_read_num(tc, reader);
    set_num(tc, st, root, data, value);
}

static void serialize(MVMThreadContext *tc, MVMSTable *st, void *data, MVMSerializationWriter *writer) {
    MVM_serialization_write_num(tc, writer, get_num(tc, st, NULL, data));
}

static void spesh(MVMThreadContext *tc, MVMSTable *st, MVMSpeshGraph *g, MVMSpeshBB *bb, MVMSpeshIns *ins) {
    MVMP6numREPRData *repr_data = (MVMP6numREPRData *)st->REPR_data;
    switch (ins->info->opcode) {
        case MVM_OP_box_n: {
            if (repr_data->bits == 64 && !(st->mode_flags & MVM_FINALIZE_TYPE)) {
                /* Prepend a fastcreate instruction. */
                MVMSpeshIns *fastcreate = MVM_spesh_alloc(tc, g, sizeof(MVMSpeshIns));
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);

                /* The instruction allocates without calling allocate, and the
                 * bind after it has the width baked in: the type counts as
                 * used from here on. */
                MVM_6model_note_type_used(st);

                fastcreate->info = MVM_op_get_op(MVM_OP_sp_fastcreate);
                fastcreate->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                fastcreate->operands[0] = ins->operands[0];
                tgt_facts->writer = fastcreate;
                fastcreate->operands[1].lit_i16 = st->size;
                fastcreate->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                MVM_spesh_manipulate_insert_ins(tc, bb, ins->prev, fastcreate);
                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE;
                tgt_facts->type = st->WHAT;

                MVM_spesh_graph_add_comment(tc, g, fastcreate, "%s into a %s",
                        ins->info->name,
                        MVM_6model_get_stable_debug_name(tc, st));

                /* Change instruction to a bind. */
                MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                ins->info = MVM_op_get_op(MVM_OP_sp_bind_n);
                ins->operands[2] = ins->operands[1];
                ins->operands[1].lit_i16 = offsetof(MVMP6num, body.value);
                MVM_spesh_usages_add_by_reg(tc, g, ins->operands[0], ins);
            }
            break;
        }
        case MVM_OP_unbox_n:
        case MVM_OP_decont_n: {
            /* The decont of a container type is the container's fetch and
             * is left as it is, before its facts are used (OB225). Only an
             * object known to be concrete has a value to read: the
             * interpreter refuses a type object (OB183's sibling). */
            if (repr_data->bits == 64 && !MVM_6model_container_decont_is_a_fetch(st, ins->info->opcode)
                    && (MVM_spesh_get_and_use_facts(tc, g, ins->operands[1])->flags & MVM_SPESH_FACT_CONCRETE)) {
                /* Lower into a direct memory read. */
                MVMSpeshOperand *orig_operands = ins->operands;

                MVM_spesh_graph_add_comment(tc, g, ins, "%s from a %s",
                        ins->info->name,
                        MVM_6model_get_stable_debug_name(tc, st));

                ins->info = MVM_op_get_op(MVM_OP_sp_get_n);
                ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1] = orig_operands[1];
                ins->operands[2].lit_i16 = offsetof(MVMP6num, body.value);
            }
            break;
        }
    }
}

/* Initializes the representation. */
const MVMREPROps * MVMP6num_initialize(MVMThreadContext *tc) {
    return &P6num_this_repr;
}

static const MVMREPROps P6num_this_repr = {
    type_object_for,
    allocate,
    NULL, /* initialize */
    copy_to,
    MVM_REPR_DEFAULT_ATTR_FUNCS,
    {
        MVM_REPR_DEFAULT_SET_INT,
        MVM_REPR_DEFAULT_GET_INT,
        set_num,
        get_num,
        MVM_REPR_DEFAULT_SET_STR,
        MVM_REPR_DEFAULT_GET_STR,
        MVM_REPR_DEFAULT_SET_UINT,
        MVM_REPR_DEFAULT_GET_UINT,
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
    "P6num", /* name */
    MVM_REPR_ID_P6num,
    NULL, /* unmanaged_size */
    NULL, /* describe_refs */
};
