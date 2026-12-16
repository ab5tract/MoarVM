#include "moar.h"

#ifndef MIN
   #define MIN(x,y) ((x)<(y)?(x):(y))
#endif

/* Get a native int64 from an mp_int. */
static MVMint64 mp_get_int64(MVMThreadContext *tc, mp_int * a) {
    MVMuint64 res;
    MVMuint64 signed_max = 9223372036854775807ULL;
    const int bits = mp_count_bits(a);

    /* For 64-bit 2's complement numbers the positive max is 2**63-1, which is 63 bits,
     * but the negative max is -(2**63), which is 64 bits. */
    if (MP_NEG == a->sign) {
        if (bits > 64) {
            MVM_exception_throw_adhoc(tc, "Cannot unbox %d bit wide bigint into native integer. Did you mix int and Int or literals?", bits);
        }
        ++signed_max;
    }
    else {
        if (bits > 63) {
            MVM_exception_throw_adhoc(tc, "Cannot unbox %d bit wide bigint into native integer. Did you mix int and Int or literals?", bits);
        }
    }

    res = mp_get_mag_u64(a);

    if (res > signed_max) {
        /* The mp_int was bigger than a signed result could be. */
        MVM_exception_throw_adhoc(tc, "Cannot unbox %d bit wide bigint into native integer. Did you mix int and Int or literals?", bits);
    }

    return MP_NEG == a->sign ? -res : res;
}

/* What get_int answers for a body, for a caller that found a big integer in
 * it (sp_p6oget_bi and the JIT's). The body is read once here, and a small
 * integer that was written since the caller looked is answered as one. */
MVMint64 MVM_p6bigint_get_int64(MVMThreadContext *tc, MVMP6bigintBody *body) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load(body);
    if (!MVM_BIGINT_IS_BIG(&held_body))
        return held_body.u.smallint.value;
    return mp_get_int64(tc, held_body.u.bigint);
}

/* Get a native uint64 from an mp_int. */
static MVMuint64 mp_get_uint64(MVMThreadContext *tc, mp_int * a) {
    const int bits = mp_count_bits(a);

    if (bits > 64) {
        MVM_exception_throw_adhoc(tc, "Cannot unbox %d bit wide bigint into native integer. Did you mix int and Int or literals?", bits);
    }

    return mp_get_mag_u64(a);
}

/* This representation's function pointer table. */
static const MVMREPROps P6bigint_this_repr;

/* Creates a new type object of this representation, and associates it with
 * the given HOW. */
static MVMObject * type_object_for(MVMThreadContext *tc, MVMObject *HOW) {
    MVMSTable *st  = MVM_gc_allocate_stable(tc, &P6bigint_this_repr, HOW);

    MVMROOT(tc, st) {
        MVMObject *obj = MVM_gc_allocate_type_object(tc, st);
        MVM_ASSIGN_REF(tc, &(st->header), st->WHAT, obj);
        st->size = sizeof(MVMP6bigint);
    }

    return st->WHAT;
}

/* Initializes a new instance. */
static void initialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6bigintBody *body = (MVMP6bigintBody *)data;
    MVM_p6bigint_body_store_small(body, 0);
}

/* Frees the big integer that a body held, if it held one, when the body has
 * been given another value. A body that is written a second time is a
 * flattened attribute: P6opaque's bind_attribute calls set_int, set_uint and
 * copy_to on the attribute in place, and its box functions call set_int and
 * set_uint on it. A body of all zeroes tests as big and holds nothing: that
 * is the body of an object between its allocation and its first value (the
 * destination of a clone, a flattened attribute that initialize has not
 * seen).
 *
 * The big integer is freed at once: the author's ruling (OB234). A reader
 * that races the write (another thread that reads the attribute; the
 * specialiser's thread folding an unbox of a known object) and took the
 * body's pointer before it can therefore read freed memory. That is known
 * and accepted. Freeing at a safe point instead was tried and measured: what
 * a loop gives up then waits for a collection, a loop that writes over a
 * big integer and allocates nothing on the collector's heap reaches none,
 * and it grew by about 330 bytes a write without bound. The only general
 * cure, a collection that the thread asks of itself at its next sync point,
 * is not small. */
static void free_held_big_integer(MVMP6bigintBody held_body) {
    if (MVM_BIGINT_IS_BIG(&held_body) && held_body.u.bigint) {
        mp_clear(held_body.u.bigint);
        MVM_free(held_body.u.bigint);
    }
}

/* Gives a body a new value over the one it holds: the body is read once,
 * the new value is stored whole (OB238), and then the big integer that was
 * held is freed. A reader that comes after the store finds the new value. */
static void write_over_body(MVMP6bigintBody *body, MVMP6bigintBody new_body) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load(body);
    MVM_p6bigint_body_store(body, new_body);
    free_held_big_integer(held_body);
}

/* Copies the body of one object to another. The source is read once. The
 * copy is made before the destination is written, so that a copy that
 * throws leaves the destination as it was. */
static void copy_to(MVMThreadContext *tc, MVMSTable *st, void *src, MVMObject *dest_root, void *dest) {
    MVMP6bigintBody new_body = MVM_p6bigint_body_load((MVMP6bigintBody *)src);
    if (MVM_BIGINT_IS_BIG(&new_body)) {
        mp_err err;
        mp_int *copied_big_integer = MVM_malloc(sizeof(mp_int));
        if ((err = mp_init_copy(copied_big_integer, new_body.u.bigint)) != MP_OKAY) {
            MVM_free(copied_big_integer);
            MVM_exception_throw_adhoc(tc, "Error copying one big integer to another: %s", mp_error_to_string(err));
        }
        new_body.u.bigint = copied_big_integer;
    }
    write_over_body((MVMP6bigintBody *)dest, new_body);
}

/* Stores a value into a body as an mp_int. What the body held is written
 * over, not freed: the callers have a body that holds no big integer (a new
 * object's in sp_fastbox_bi[_ic], a local one in set_int). */
void MVM_p6bigint_store_as_mp_int(MVMThreadContext *tc, MVMP6bigintBody *body, MVMint64 value) {
    mp_err err;
    mp_int *i = MVM_malloc(sizeof(mp_int));
    if ((err = mp_init_i64(i, value)) != MP_OKAY) {
        MVM_free(i);
        MVM_exception_throw_adhoc(tc, "Error creating a big integer from a native integer (%"PRIi64"): %s", value, mp_error_to_string(err));
    }
    MVM_p6bigint_body_store_big(body, i);
}

/* Stores an unsigned value into a body as an mp_int, whatever its size: for
 * set_uint and sp_fastbox_bu[_ic], which keep a value of 32 bits signed
 * as a small integer. As MVM_p6bigint_store_as_mp_int, what the body held
 * is written over, not freed. */
void MVM_p6bigint_store_uint64_as_mp_int(MVMThreadContext *tc, MVMP6bigintBody *body, MVMuint64 value) {
    mp_err err;
    mp_int *i = MVM_malloc(sizeof(mp_int));
    if ((err = mp_init_u64(i, value)) != MP_OKAY) {
        MVM_free(i);
        MVM_exception_throw_adhoc(tc, "Error creating a big integer from a native integer (%"PRIu64"): %s", value, mp_error_to_string(err));
    }
    MVM_p6bigint_body_store_big(body, i);
}

static void set_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 value) {
    /* The new value is made first, in a local body, so that a store that
     * throws leaves the body as it was. */
    MVMP6bigintBody new_body;
    if (MVM_IS_32BIT_INT(value)) {
        new_body.u.smallint.flag  = MVM_BIGINT_32_FLAG;
        new_body.u.smallint.value = (MVMint32)value;
    }
    else {
        MVM_p6bigint_store_as_mp_int(tc, &new_body, value);
    }
    write_over_body((MVMP6bigintBody *)data, new_body);
}
static MVMint64 get_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)data);
    if (MVM_BIGINT_IS_BIG(&held_body)) {
        mp_int *i = held_body.u.bigint;
        return mp_get_int64(tc, i);
    }
    else {
        return held_body.u.smallint.value;
    }
}

static void set_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint64 value) {
    /* As in set_int: made first, then stored. */
    MVMP6bigintBody new_body;
    if (value <= 2147483647ULL) {
        new_body.u.smallint.flag  = MVM_BIGINT_32_FLAG;
        new_body.u.smallint.value = (MVMint32)value;
    }
    else {
        MVM_p6bigint_store_uint64_as_mp_int(tc, &new_body, value);
    }
    write_over_body((MVMP6bigintBody *)data, new_body);
}
/* What get_uint answers for a body: a small integer as it is (a negative
 * one to its bits as an unsigned value); of an mp_int, a negative value is
 * refused, another is read as unsigned (refused above 64 bits). For
 * get_uint, which calls it without looking at the body, and for
 * sp_p6oget_bu, which calls it once it has found a big integer there (the
 * interpreter with the body it holds, the JIT with the object's): the body
 * is read once here, and a small integer is answered as one, also when it
 * was written since the JIT's code looked. */
MVMuint64 MVM_p6bigint_get_uint64(MVMThreadContext *tc, MVMP6bigintBody *body) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load(body);
    mp_int *i;
    if (!MVM_BIGINT_IS_BIG(&held_body))
        return held_body.u.smallint.value;
    i = held_body.u.bigint;
    if (MP_NEG == i->sign)
        MVM_exception_throw_adhoc(tc, "Cannot unbox negative bigint into native unsigned integer");
    return mp_get_uint64(tc, i);
}
static MVMuint64 get_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    return MVM_p6bigint_get_uint64(tc, (MVMP6bigintBody *)data);
}

static void * get_boxed_ref(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint32 repr_id) {
    if (repr_id == MVM_REPR_ID_P6bigint)
        return data;

    MVM_exception_throw_adhoc(tc,
        "P6bigint representation cannot unbox to representation %s", MVM_repr_get_by_id(tc, repr_id)->name);
}


static const MVMStorageSpec storage_spec = {
    MVM_STORAGE_SPEC_INLINED,      /* inlineable */
    sizeof(MVMP6bigintBody) * 8,   /* bits */
    ALIGNOF(MVMP6bigintBody),      /* align */
    MVM_STORAGE_SPEC_BP_INT,       /* boxed_primitive */
    MVM_STORAGE_SPEC_CAN_BOX_INT,  /* can_box */
    0,                             /* is_unsigned */
};


/* Gets the storage specification for this representation. */
static const MVMStorageSpec * get_storage_spec(MVMThreadContext *tc, MVMSTable *st) {
    return &storage_spec;
}

/* Compose the representation. */
static void compose(MVMThreadContext *tc, MVMSTable *st, MVMObject *info) {
    /* Nothing to do for this REPR. */
}

static void gc_cleanup(MVMThreadContext *tc, MVMSTable *st, void *data) {
    MVMP6bigintBody *body = (MVMP6bigintBody *)data;
    if (MVM_BIGINT_IS_BIG(body)) {
        mp_clear(body->u.bigint);
        MVM_free(body->u.bigint);
    }
}

static void gc_free(MVMThreadContext *tc, MVMObject *obj) {
    MVMP6bigintBody *body = &((MVMP6bigint *)obj)->body;
    if (MVM_BIGINT_IS_BIG(body)) {
        mp_clear(body->u.bigint);
        MVM_free(body->u.bigint);
    }
}

/* Serializes the bigint. */
static void serialize(MVMThreadContext *tc, MVMSTable *st, void *data, MVMSerializationWriter *writer) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)data);
    MVMP6bigintBody *body = &held_body;
    if (MVM_BIGINT_IS_BIG(body)) {
        mp_err err;
        mp_int *i = body->u.bigint;
        int len;
        char *buf;
        MVMString *str;
        if ((err = mp_radix_size(i, 10, &len)) != MP_OKAY) {
            MVM_exception_throw_adhoc(tc, "Error calculating the size of a big integer: %s", mp_error_to_string(err));
        }
        buf = (char *)MVM_malloc(len);
        if ((err = mp_to_decimal(i, buf, len)) != MP_OKAY) {
            MVM_free(buf);
            MVM_exception_throw_adhoc(tc, "Error converting a big integer to a string: %s", mp_error_to_string(err));
        }

        /* len - 1 because buf is \0-terminated */
        str = MVM_string_ascii_decode(tc, tc->instance->VMString, buf, len - 1);

        /* write the "is small" flag */
        MVM_serialization_write_int(tc, writer, 0);
        MVM_serialization_write_str(tc, writer, str);
        MVM_free(buf);
    }
    else {
        /* write the "is small" flag */
        MVM_serialization_write_int(tc, writer, 1);
        MVM_serialization_write_int(tc, writer, body->u.smallint.value);
    }
}

/* Set the size on the STable. */
static void deserialize_stable_size(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    st->size = sizeof(MVMP6bigint);
}

/* Deserializes the bigint. */
static void deserialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMSerializationReader *reader) {
    MVMP6bigintBody *body = (MVMP6bigintBody *)data;

    if (MVM_serialization_read_int(tc, reader) == 1) { /* Is it small int? */
        MVM_p6bigint_body_store_small(body, (MVMint32)MVM_serialization_read_int(tc, reader));
    } else {  /* big int */
        /* The big integer is made whole before the body is given it, in
         * one store (OB238): the body never points at one that is not yet
         * read, or that a failure below has freed. */
        mp_err err;
        char *buf = MVM_string_ascii_encode_any(tc, MVM_serialization_read_str(tc, reader));
        mp_int *read_big_integer = MVM_malloc(sizeof(mp_int));
        if ((err = mp_init(read_big_integer)) != MP_OKAY) {
            MVM_free(read_big_integer);
            MVM_free(buf);
            MVM_exception_throw_adhoc(tc, "Error initializing a big integer: %s", mp_error_to_string(err));
        }
        if ((err = mp_read_radix(read_big_integer, buf, 10)) != MP_OKAY) {
            mp_clear(read_big_integer);
            MVM_free(read_big_integer);
            MVM_free(buf);
            MVM_exception_throw_adhoc(tc, "Error converting a string to a big integer: %s", mp_error_to_string(err));
        }
        MVM_free(buf);
        MVM_p6bigint_body_store_big(body, read_big_integer);
    }
}

/* Calculates the non-GC-managed memory we hold on to. */
static MVMuint64 unmanaged_size(MVMThreadContext *tc, MVMSTable *st, void *data) {
    MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)data);
    if (MVM_BIGINT_IS_BIG(&held_body))
        return held_body.u.bigint->alloc;
    else
        return 0;
}

/* Initializes the representation. */
const MVMREPROps * MVMP6bigint_initialize(MVMThreadContext *tc) {
    return &P6bigint_this_repr;
}

static const MVMREPROps P6bigint_this_repr = {
    type_object_for,
    MVM_gc_allocate_object,
    initialize,
    copy_to,
    MVM_REPR_DEFAULT_ATTR_FUNCS,
    {
        set_int,
        get_int,
        MVM_REPR_DEFAULT_SET_NUM,
        MVM_REPR_DEFAULT_GET_NUM,
        MVM_REPR_DEFAULT_SET_STR,
        MVM_REPR_DEFAULT_GET_STR,
        set_uint,
        get_uint,
        get_boxed_ref
    },    /* box_funcs */
    MVM_REPR_DEFAULT_POS_FUNCS,
    MVM_REPR_DEFAULT_ASS_FUNCS,
    MVM_REPR_DEFAULT_ELEMS,
    get_storage_spec,
    NULL, /* change_type */
    serialize,
    deserialize,
    NULL, /* serialize_repr_data */
    NULL, /* deserialize_repr_data */
    deserialize_stable_size,
    NULL, /* gc_mark */
    gc_free,
    gc_cleanup,
    NULL, /* gc_mark_repr_data */
    NULL, /* gc_free_repr_data */
    compose,
    NULL, /* spesh */
    "P6bigint", /* name */
    MVM_REPR_ID_P6bigint,
    unmanaged_size, /* unmanaged_size */
    NULL, /* describe_refs */
};
