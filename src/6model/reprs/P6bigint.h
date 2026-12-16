#include "tommath.h"

#define MVM_BIGINT_32_FLAG      0xFFFFFFFF
#define MVM_BIGINT_IS_BIG(body) ((body)->u.smallint.flag != 0xFFFFFFFF)
#define MVM_IS_32BIT_INT(i)     ((long long)(i) >= -2147483648LL && (long long)(i) <= 2147483647LL)

/* Representation used by big integers; inlined into P6bigint. We store any
 * values in 32-bit signed range without using the big integer library. */
struct MVMP6bigintBody {
    union {
        /* A 32-bit integer and a flag indicating this is not a pointer to a
         * big integer, but instead the 32-bit value should be read. Stored
         * so that the flag sets the lower bits of any 64-bit pointer, which
         * should never happen in a real pointer due to alignment. */
        struct {
#if defined(MVM_BIGENDIAN) && MVM_PTR_SIZE > 4
            MVMint32  value;
            MVMuint32 flag;
#else
            MVMuint32 flag;
            MVMint32  value;
#endif
        } smallint;

        /* Pointer to a libtommath big integer. */
        mp_int *bigint;
    } u;
};
struct MVMP6bigint {
    MVMObject common;
    MVMP6bigintBody body;
};

/* A body is read and written as one word (OB238). A flattened attribute's
 * body can be written again while another thread reads it (P6opaque's
 * bind_attribute calls set_int, set_uint and copy_to on it in place), and a
 * small integer is two halves: were the flag and the value stored one after
 * the other, a reader that tested the flag before the stores and took the
 * pointer between them would take a word that is half flag for a pointer.
 *
 * MVM_p6bigint_body_store writes a whole value with one store of the word
 * that holds the flag and the pointer, and MVM_p6bigint_body_load reads that
 * word once and answers from what it read: a reader gets the body as it was
 * before a write or as it is after, never part of each. The body is that
 * one word: pointers are 64 bits wide here, which the assertion below the
 * comment holds the compiler to (a build with pointers of 32 bits, where
 * the value would be a second word, is not supported).
 *
 * The store is a release and the load an acquire (MVM_store_release,
 * MVM_load_acquire): a reader that loads the pointer of a big integer also
 * sees the writes the storing thread made before it stored the pointer, so
 * the mp_int and its digits are whole when the pointer is seen. Without
 * that order a reader could, on a machine that does not keep the order of
 * stores (ARM64, POWER) or after the compiler moved them, take the pointer
 * before the digits. On x86 both are a plain move.
 *
 * What a racing reader is kept from is a torn word and a big integer that
 * is not yet whole, not an old value. The pointer a reader takes can still
 * be of a big integer that the writer then frees: see
 * free_held_big_integer in P6bigint.c. */
_Static_assert(sizeof(MVMP6bigintBody) == sizeof(AO_t) && sizeof(void *) == 8,
    "a P6bigint body is read and written as one 64-bit word: pointers of 64 bits only");
MVM_STATIC_INLINE void MVM_p6bigint_body_store(MVMP6bigintBody *body, MVMP6bigintBody new_body) {
    uintptr_t flag_and_pointer_word;
    memcpy(&flag_and_pointer_word, &new_body, sizeof(flag_and_pointer_word));
    MVM_store_release(body, flag_and_pointer_word);
}
MVM_STATIC_INLINE MVMP6bigintBody MVM_p6bigint_body_load(MVMP6bigintBody *body) {
    MVMP6bigintBody held_body;
    uintptr_t flag_and_pointer_word = MVM_load_acquire(body);
    memcpy(&held_body, &flag_and_pointer_word, sizeof(flag_and_pointer_word));
    return held_body;
}
/* Stores a small integer, and a pointer to a big one, each as a whole value.
 * No local body is made here: these are inlined into the interpreter's
 * function, whose setjmp makes gcc warn of one (-Wclobbered). The flag is
 * the low half of the word and the value its high half in either byte
 * order (the big-endian layout puts the value first). */
MVM_STATIC_INLINE void MVM_p6bigint_body_store_small(MVMP6bigintBody *body, MVMint32 value) {
    MVM_store_release(body, ((uintptr_t)(MVMuint32)value << 32) | (uintptr_t)MVM_BIGINT_32_FLAG);
}
MVM_STATIC_INLINE void MVM_p6bigint_body_store_big(MVMP6bigintBody *body, mp_int *big_integer) {
    MVM_store_release(body, big_integer);
}

/* Function for REPR setup. */
const MVMREPROps * MVMP6bigint_initialize(MVMThreadContext *tc);

MVMint64 MVM_p6bigint_get_int64(MVMThreadContext *tc, MVMP6bigintBody *body);
MVMuint64 MVM_p6bigint_get_uint64(MVMThreadContext *tc, MVMP6bigintBody *body);
void MVM_p6bigint_store_as_mp_int(MVMThreadContext *tc, MVMP6bigintBody *body, MVMint64 value);
void MVM_p6bigint_store_uint64_as_mp_int(MVMThreadContext *tc, MVMP6bigintBody *body, MVMuint64 value);
