/* The four wrappers never return NULL: a NULL from the allocator is a panic.
 * A request for 0 bytes is the exception. The C standard lets malloc(0) and
 * calloc with a count or a size of 0 return NULL (C17 7.22.3p1), and C23
 * leaves realloc(p, 0) undefined. mimalloc, glibc and AddressSanitizer's
 * allocator give a block for malloc(0) and calloc, so MVM_malloc and
 * MVM_calloc keep their path and ask once more, for one byte, only when
 * the allocator gives NULL for 0 bytes. MVM_calloc tests the count and the
 * size, never their product, which wraps to 0 for a request no allocator
 * can meet. MVM_realloc and MVM_recalloc ask for at least one byte, so a
 * block shrunk to 0 bytes is a block MVM_free takes, never a block the
 * allocator freed. (OB25.)
 *
 * What MVM_malloc and MVM_calloc do after a NULL (the retry for 0 bytes,
 * else the panic) is out of line, in exceptions.c, and cold, so that each
 * call site of the wrappers holds the allocator's call and one call for
 * the NULL, not a second allocation and a second panic. noinline keeps
 * them out of line under link-time optimisation. */
#if defined(__GNUC__)
#define MVM_ALLOC_COLD __attribute__((cold, noinline))
#else
#define MVM_ALLOC_COLD
#endif
MVM_PUBLIC void * MVM_malloc_after_null(size_t size) MVM_ALLOC_COLD;
MVM_PUBLIC void * MVM_calloc_after_null(size_t num, size_t size) MVM_ALLOC_COLD;

MVM_STATIC_INLINE void * MVM_malloc(size_t size) {
#ifdef MVM_USE_MIMALLOC
    void *ptr = mi_malloc(size);
#else
    void *ptr = malloc(size);
#endif

    if (!ptr)
        return MVM_malloc_after_null(size);

    return ptr;
}

MVM_STATIC_INLINE void * MVM_calloc(size_t num, size_t size) {
#ifdef MVM_USE_MIMALLOC
    void *ptr = mi_calloc(num, size);
#else
    void *ptr = calloc(num, size);
#endif

    if (!ptr)
        return MVM_calloc_after_null(num, size);

    return ptr;
}

MVM_STATIC_INLINE void * MVM_realloc(void *p, size_t size) {
    size_t request_size = size ? size : 1;
#ifdef MVM_USE_MIMALLOC
    void *ptr = mi_realloc(p, request_size);
#else
    void *ptr = realloc(p, request_size);
#endif

    if (!ptr)
        MVM_panic_allocation_failed(request_size);

    return ptr;
}

MVM_STATIC_INLINE void * MVM_recalloc(void *p, size_t old_size, size_t size) {
    size_t request_size = size ? size : 1;
#ifdef MVM_USE_MIMALLOC
    void *ptr = mi_realloc(p, request_size);
#else
    void *ptr = realloc(p, request_size);
#endif

    if (!ptr)
        MVM_panic_allocation_failed(request_size);

    if (size > old_size)
        memset((char *)ptr + old_size, 0, size - old_size);

    return ptr;
}

MVM_STATIC_INLINE void MVM_free(void *p) {
#ifdef MVM_USE_MIMALLOC
    mi_free(p);
#else
    free(p);
#endif
}

#define MVM_free_null(addr) do { \
    MVM_free((addr)); \
    (addr) = NULL; \
} while (0)

/* Entry in the "free at safe point" linked list. free_function is NULL for
 * a block that MVM_free takes. A block that owns memory outside itself, or
 * memory of another allocator, has the function that frees all of it
 * (P6bigint's mp_int, whose digits are libtommath's). */
struct MVMAllocSafepointFreeListEntry {
    void                           *to_free;
    void                          (*free_function)(void *to_free);
    MVMAllocSafepointFreeListEntry *next;
};

/* Race to add a piece of memory to be freed at the next global safe point,
 * by free_function, or by MVM_free when free_function is NULL. A global
 * safe point is defined as one in which all threads, since we requested the
 * freeing of the memory, have reached a safe point. free_function runs on
 * the thread that frees the list, while the world is stopped. */
MVM_STATIC_INLINE void MVM_free_at_safepoint_with_function(MVMThreadContext *tc, void *to_free,
        void (*free_function)(void *to_free)) {
    MVMAllocSafepointFreeListEntry *orig;
    MVMAllocSafepointFreeListEntry *to_add = MVM_malloc(sizeof(MVMAllocSafepointFreeListEntry));
    to_add->to_free = to_free;
    to_add->free_function = free_function;
    do {
        orig = tc->instance->free_at_safepoint;
        to_add->next = orig;
    } while (!MVM_trycas(&(tc->instance->free_at_safepoint), orig, to_add));
}

/* Race to add a piece of memory to be freed with MVM_free at the next global
 * safe point. */
MVM_STATIC_INLINE void MVM_free_at_safepoint(MVMThreadContext *tc, void *to_free) {
    MVM_free_at_safepoint_with_function(tc, to_free, NULL);
}

MVM_STATIC_INLINE void * MVM_realloc_at_safepoint(MVMThreadContext *tc, void *p, size_t old_bytes, size_t new_bytes) {
    void *allocd;
#ifdef MVM_USE_MIMALLOC
    /* mi_expand() is guaranteed to expand in-place or returns NULL if it can't,
     * and therefore is safe to do right away (and not at a safepoint). */
    allocd = mi_expand(p, new_bytes);
    if (!allocd) {
#endif
        allocd = MVM_malloc(new_bytes);
        memcpy(allocd, p, new_bytes > old_bytes ? old_bytes : new_bytes);
        MVM_free_at_safepoint(tc, p);
#ifdef MVM_USE_MIMALLOC
    }
#endif
    return allocd;
}

/* Called when we're at a safepoint, to free everything queued up to be freed
 * at the next safepoint. Assumes that it is only called on one thread at a
 * time, while the world is stopped. */
MVM_STATIC_INLINE void MVM_alloc_safepoint(MVMThreadContext *tc) {
    MVMAllocSafepointFreeListEntry *cur, *next;
    cur = tc->instance->free_at_safepoint;
    while (cur) {
        next = cur->next;
        if (cur->free_function)
            cur->free_function(cur->to_free);
        else
            MVM_free(cur->to_free);
        MVM_free(cur);
        cur = next;
    }
    tc->instance->free_at_safepoint = NULL;
}
