#include "moar.h"

#ifndef MAX
    #define MAX(x,y) ((x)>(y)?(x):(y))
#endif

#define P6OMAX(x, y) ((y) > (x) ? (y) : (x))
#define REFVAR_VM_HASH_STR_VAR 10
#define MVM_P6OPAQUE_NO_UNBOX_SLOT 0xFFFF

/* This representation's function pointer table. */
static const MVMREPROps P6opaque_this_repr;

/* Helpers for reading/writing values. */
MVM_STATIC_INLINE MVMObject * get_obj_at_offset(void *data, MVMint64 offset) {
    void *location = (char *)data + offset;
    return *((MVMObject **)location);
}
MVM_STATIC_INLINE void set_obj_at_offset(MVMThreadContext *tc, MVMObject *root, void *data, MVMint64 offset, MVMObject *value) {
    void *location = (char *)data + offset;
    MVM_ASSIGN_REF(tc, &(root->header), *((MVMObject **)location), value);
}

/* Helper for aligning sizes */
MVM_STATIC_INLINE void align_to(MVMuint64 *size, MVMuint32 align) {
    if (*size % align) {
        *size += align - *size % align;
    }
}

/* The number of bytes an attribute takes in the object's body when the type
 * flattened into it has a storage spec of this many bits. The three places
 * that lay a class out (compose, deserialize_stable_size and
 * deserialize_repr_data) all ask here, so that they cannot disagree.
 *
 * A width that is not a whole number of bytes is rounded up. Only P6int has
 * such widths (1, 2 and 4 bits), and it stores a value of each as one byte,
 * so such an attribute has one byte of its own. Rounded down, as it was, it
 * had none: its byte was the first byte of the next attribute or, for the
 * last attribute of a class, the first byte after the object. */
MVM_STATIC_INLINE MVMuint32 attribute_storage_bytes(MVMuint32 bits) {
    return (bits + 7) / 8;
}

/* The limits of a type. They follow from the widths of what holds a layout.
 * An object's size is the 16 bits of its header, and a size is a multiple of
 * 8 bytes, so 65,528 is the largest; with the size bounded, every offset fits
 * the 16 bits of attribute_offsets and of the interpreter's operands. The
 * lists of slots (initialize_slots, gc_mark_slots, gc_cleanup_slots, the
 * box and delegate slots) are signed 16 bits with -1 for "none", so a slot
 * number is 32,767 at most. The entries of the name map are counted in 16
 * bits when a type is serialized. compose and the reader refuse a type
 * beyond these. */
#define MVM_P6OPAQUE_MAX_OBJECT_SIZE 65528
#define MVM_P6OPAQUE_MAX_ATTRIBUTES  32768
#define MVM_P6OPAQUE_MAX_CLASSES     65535

/* Helper for finding a slot number. */
static MVMint64 try_get_slot(MVMThreadContext *tc, MVMP6opaqueREPRData *repr_data, MVMObject *class_key, MVMString *name) {
    if (repr_data->name_to_index_mapping) {
        MVMP6opaqueNameMap *cur_map_entry = repr_data->name_to_index_mapping;
        while (cur_map_entry->class_key != NULL) {
            if (cur_map_entry->class_key == class_key) {
                MVMuint32 i;
                for (i = 0; i < cur_map_entry->num_attrs; i++) {
                    if (MVM_string_equal(tc, cur_map_entry->names[i], name)) {
                        return cur_map_entry->slots[i];
                    }
                }
            }
            cur_map_entry++;
        }
    }
    return -1;
}

/* Creates a new type object of this representation, and associates it with
 * the given HOW. */
static MVMObject * type_object_for(MVMThreadContext *tc, MVMObject *HOW) {
    MVMSTable *st = MVM_gc_allocate_stable(tc, &P6opaque_this_repr, HOW);

    MVMROOT(tc, st) {
        MVMObject *obj = MVM_gc_allocate_type_object(tc, st);
        MVM_ASSIGN_REF(tc, &(st->header), st->WHAT, obj);
        st->size = 0; /* Is updated later. */
    }

    return st->WHAT;
}

/* Creates a new instance based on the type object. */
static MVMObject * allocate(MVMThreadContext *tc, MVMSTable *st) {
    if (st->size)
        return MVM_gc_allocate_object(tc, st);
    else
        MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before allocating", MVM_6model_get_stable_debug_name(tc, st));
}

/* Initializes a new instance. */
static void initialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData * repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data) {
        MVMint64 i;
        for (i = 0; repr_data->initialize_slots[i] >= 0; i++) {
            MVMint64   offset = repr_data->attribute_offsets[repr_data->initialize_slots[i]];
            MVMSTable *st     = repr_data->flattened_stables[repr_data->initialize_slots[i]];
            st->REPR->initialize(tc, st, root, (char *)data + offset);
        }
    }
    else {
        MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using initialize", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Copies the body of one object to another. */
static void copy_to(MVMThreadContext *tc, MVMSTable *st, void *src, MVMObject *dest_root, void *dest) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMuint16 i;
    src = MVM_p6opaque_real_data(tc, src);

    /* Flattened in REPRs need a chance to copy 'emselves. */
    for (i = 0; i < repr_data->num_attributes; i++) {
        MVMSTable *st_copy = repr_data->flattened_stables[i];
        MVMuint16  offset  = repr_data->attribute_offsets[i];
        if (st_copy) {
            st_copy->REPR->copy_to(tc, st_copy, (char*)src + offset, dest_root, (char*)dest + offset);
        }
        else {
            MVMObject *ref = get_obj_at_offset(src, offset);
            if (ref)
                set_obj_at_offset(tc, dest_root, dest, offset, ref);
        }
    }
}

/* Called by the VM to mark any GCable items. */
static void gc_mark(MVMThreadContext *tc, MVMSTable *st, void *data, MVMGCWorklist *worklist) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint64 i;

    /* An STable the reader stubbed whose row was refused before its REPR
     * data was read has none, and the objects of it the reader stubbed are
     * zeroed: there is nothing to mark (OB193). */
    if (!repr_data)
        return;
    data = MVM_p6opaque_real_data(tc, data);

    /* Mark objects. */
    for (i = 0; i < repr_data->gc_obj_mark_offsets_count; i++) {
        MVMuint16 offset = repr_data->gc_obj_mark_offsets[i];
        MVM_gc_worklist_add(tc, worklist, (char *)data + offset);
    }

    /* Mark any nested reprs that need it. */
    for (i = 0; repr_data->gc_mark_slots[i] >= 0; i++) {
        MVMuint16  offset = repr_data->attribute_offsets[repr_data->gc_mark_slots[i]];
        MVMSTable *st     = repr_data->flattened_stables[repr_data->gc_mark_slots[i]];
        st->REPR->gc_mark(tc, st, (char *)data + offset, worklist);
    }
}

/* Called by the VM in order to free memory associated with this object. */
static void gc_free(MVMThreadContext *tc, MVMObject *obj) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)STABLE(obj)->REPR_data;
    MVMint64 i;
    void *data = MVM_p6opaque_real_data(tc, OBJECT_BODY(obj));

    /* Cleanup any nested reprs that need it. An STable stubbed by a
     * refused row has no REPR data, and so no nested reprs (OB193). */
    if (repr_data) {
        for (i = 0; repr_data->gc_cleanup_slots[i] >= 0; i++) {
            MVMuint16  offset = repr_data->attribute_offsets[repr_data->gc_cleanup_slots[i]];
            MVMSTable *st     = repr_data->flattened_stables[repr_data->gc_cleanup_slots[i]];
            st->REPR->gc_cleanup(tc, st, (char *)data + offset);
        }
    }

    /* If we replaced the object body, free the replacement. */
    void *replaced = ((MVMP6opaque *)obj)->body.replaced;
    if (replaced)
        MVM_free(replaced);
}

/* Marks the representation data in an STable.*/
static void gc_mark_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMGCWorklist *worklist) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;

    /* May not be composed yet. */
    if (repr_data == NULL)
        return;

    if (repr_data->flattened_stables) {
        int i;
        for (i = 0; i < repr_data->num_attributes; i++)
            if (repr_data->flattened_stables[i])
                MVM_gc_worklist_add(tc, worklist, &repr_data->flattened_stables[i]);
    }

    if (repr_data->auto_viv_values) {
        int i;
        for (i = 0; i < repr_data->num_attributes; i++)
            if (repr_data->auto_viv_values[i])
                MVM_gc_worklist_add(tc, worklist, &repr_data->auto_viv_values[i]);
    }

    if (repr_data->name_to_index_mapping) {
        MVMP6opaqueNameMap *cur_map_entry = repr_data->name_to_index_mapping;
        while (cur_map_entry->class_key != NULL) {
            MVMuint32 i;
            for (i = 0; i < cur_map_entry->num_attrs; i++) {
                MVM_gc_worklist_add(tc, worklist, &cur_map_entry->names[i]);
            }
            MVM_gc_worklist_add(tc, worklist, &cur_map_entry->class_key);
            cur_map_entry++;
        }
    }
}

/* Frees the representation data.*/
static void free_repr_data(MVMP6opaqueREPRData *repr_data) {
    if (repr_data->name_to_index_mapping) {
        MVMP6opaqueNameMap *cur_map_entry = repr_data->name_to_index_mapping;
        while (cur_map_entry->class_key != NULL) {
            MVM_free(cur_map_entry->names);
            MVM_free(cur_map_entry->slots);
            cur_map_entry++;
        }
        MVM_free(repr_data->name_to_index_mapping);
    }

    MVM_free(repr_data->attribute_offsets);
    MVM_free(repr_data->flattened_stables);
    MVM_free(repr_data->auto_viv_values);
    MVM_free(repr_data->unbox_slots);
    MVM_free(repr_data->gc_obj_mark_offsets);
    MVM_free(repr_data->initialize_slots);
    MVM_free(repr_data->gc_mark_slots);
    MVM_free(repr_data->gc_cleanup_slots);

    MVM_free(repr_data);
}

/* Frees the representation data in an STable.*/
static void gc_free_repr_data(MVMThreadContext *tc, MVMSTable *st) {
    /* May not have survived to composition. */
    if (st->REPR_data)
        free_repr_data((MVMP6opaqueREPRData *)st->REPR_data);
}

/* Helper for complaining about attribute access errors. */
MVM_NO_RETURN static void no_such_attribute(MVMThreadContext *tc, const char *action, MVMObject *class_handle, MVMString *name, MVMSTable *target_type) MVM_NO_RETURN_ATTRIBUTE;
MVM_NO_RETURN static void no_such_attribute(MVMThreadContext *tc, const char *action, MVMObject *class_handle, MVMString *name, MVMSTable *target_type) {
    char *c_name = MVM_string_utf8_encode_C_string(tc, name);
    char *waste[] = { c_name, NULL };
    MVM_exception_throw_adhoc_free(tc, waste, "P6opaque: no such attribute '%s' on type %s in a %s when trying to %s", c_name, MVM_6model_get_debug_name(tc, class_handle), MVM_6model_get_stable_debug_name(tc, target_type), action);
}

MVM_NO_RETURN static void invalid_access_kind(MVMThreadContext *tc, const char *action, MVMObject *class_handle, MVMString *name, const char *kind_desc) MVM_NO_RETURN_ATTRIBUTE;
MVM_NO_RETURN static void invalid_access_kind(MVMThreadContext *tc, const char *action, MVMObject *class_handle, MVMString *name, const char *kind_desc) {
    char *c_name = MVM_string_utf8_encode_C_string(tc, name);
    char *waste[] = { c_name, NULL };
    MVM_exception_throw_adhoc_free(tc, waste, "P6opaque: invalid %s attribute '%s' in type %s for kind %s", action, c_name, MVM_6model_get_debug_name(tc, class_handle), kind_desc);
}

/* Gets the current value for an attribute. */
static void get_attribute(MVMThreadContext *tc, MVMSTable *st, MVMObject *root,
        void *data, MVMObject *class_handle, MVMString *name, MVMint64 hint,
        MVMRegister *result_reg, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint64 slot;
    data = MVM_p6opaque_real_data(tc, data);

    if (!repr_data)
        MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using get_attribute", MVM_6model_get_stable_debug_name(tc, st));

    /* Try the slot allocation first. */
    slot = hint >= 0 && hint < repr_data->num_attributes && !(repr_data->mi) ? hint :
        try_get_slot(tc, repr_data, class_handle, name);
    if (slot >= 0) {
        MVMSTable *attr_st = repr_data->flattened_stables[slot];
        if (attr_st) {
            switch (kind) {
            case MVM_reg_obj: {
                MVMROOT2(tc, root, attr_st) {
                    /* Need to produce a boxed version of this attribute. */
                    MVMObject *cloned = attr_st->REPR->allocate(tc, attr_st);

                    /* Ordering here matters too. see comments above */
                    result_reg->o = cloned;
                    attr_st->REPR->copy_to(tc, attr_st,
                        (char *)MVM_p6opaque_real_data(tc, OBJECT_BODY(root)) + repr_data->attribute_offsets[slot],
                        cloned, OBJECT_BODY(cloned));
                }
                break;
            }
            case MVM_reg_int64: {
                result_reg->i64 = attr_st->REPR->box_funcs.get_int(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot]);
                break;
            }
            case MVM_reg_uint64: {
                result_reg->i64 = attr_st->REPR->box_funcs.get_uint(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot]);
                break;
            }
            case MVM_reg_num64: {
                result_reg->n64 = attr_st->REPR->box_funcs.get_num(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot]);
                break;
            }
            case MVM_reg_str: {
                result_reg->s = attr_st->REPR->box_funcs.get_str(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot]);
                break;
            }
            default: {
                MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute lookup in %s", MVM_6model_get_stable_debug_name(tc, st));
            }
            }
        }
        else {
            switch (kind) {
            case MVM_reg_obj:
            {
                MVMObject *result = get_obj_at_offset(data, repr_data->attribute_offsets[slot]);
                if (result) {
                    result_reg->o = result;
                }
                else {
                    /* Maybe we know how to auto-viv it to a container. */
                    if (repr_data->auto_viv_values) {
                        MVMObject *value = repr_data->auto_viv_values[slot];
                        if (value != NULL) {
                            if (IS_CONCRETE(value)) {
                                MVMROOT2(tc, value, root) {
                                    MVMObject *cloned = REPR(value)->allocate(tc, STABLE(value));
                                    /* Ordering here matters. We write the object into the
                                    * register before calling copy_to. This is because
                                    * if copy_to allocates, obj may have moved after
                                    * we called it. This saves us having to put things on
                                    * the temporary stack. The GC will know to update it
                                    * in the register if it moved. */
                                    result_reg->o = cloned;
                                    REPR(value)->copy_to(tc, STABLE(value), OBJECT_BODY(value),
                                        cloned, OBJECT_BODY(cloned));
                                    set_obj_at_offset(tc, root, MVM_p6opaque_real_data(tc, OBJECT_BODY(root)),
                                        repr_data->attribute_offsets[slot], result_reg->o);
                                }
                            }
                            else {
                                set_obj_at_offset(tc, root, data, repr_data->attribute_offsets[slot], value);
                                result_reg->o = value;
                            }
                        }
                        else {
                            result_reg->o = tc->instance->VMNull;
                        }
                    }
                    else {
                        result_reg->o = tc->instance->VMNull;
                    }
                }
                break;
            }
            case MVM_reg_int64: {
                invalid_access_kind(tc, "native access", class_handle, name, "int64");
                break;
            }
            case MVM_reg_uint64: {
                invalid_access_kind(tc, "native access", class_handle, name, "uint64");
                break;
            }
            case MVM_reg_num64: {
                invalid_access_kind(tc, "native access", class_handle, name, "num64");
                break;
            }
            case MVM_reg_str: {
                invalid_access_kind(tc, "native access", class_handle, name, "str");
                break;
            }
            default: {
                MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute lookup in %s", MVM_6model_get_stable_debug_name(tc, st));
            }
            }
        }
    }
    else {
        /* Otherwise, complain that the attribute doesn't exist. */
        no_such_attribute(tc, "get a value", class_handle, name, st);
    }
}

/* Binds the given value to the specified attribute. */
static void bind_attribute(MVMThreadContext *tc, MVMSTable *st, MVMObject *root,
        void *data, MVMObject *class_handle, MVMString *name, MVMint64 hint,
        MVMRegister value_reg, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint64 slot;
    data = MVM_p6opaque_real_data(tc, data);

    if (!repr_data)
        MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using bind_attribute_boxed", MVM_6model_get_stable_debug_name(tc, st));

    /* Try the slot allocation first. */
    slot = hint >= 0 && hint < repr_data->num_attributes && !(repr_data->mi) ? hint :
        try_get_slot(tc, repr_data, class_handle, name);
    if (slot >= 0) {
        MVMSTable *attr_st = repr_data->flattened_stables[slot];
        switch (kind) {
        case MVM_reg_obj: {
            MVMObject *value = value_reg.o;
            if (attr_st) {
                MVMSTable *value_st = STABLE(value);
                if (attr_st == value_st && !IS_CONCRETE(value)) {
                    /* A type object has no body to copy from. */
                    char *c_name = MVM_string_utf8_encode_C_string(tc, name);
                    char *waste[] = { c_name, NULL };
                    MVM_exception_throw_adhoc_free(tc, waste,
                        "P6opaque: cannot store a type object (of type %s) into the flattened attribute '%s' of type %s",
                        MVM_6model_get_stable_debug_name(tc, value_st), c_name,
                        MVM_6model_get_stable_debug_name(tc, attr_st));
                }
                if (attr_st == value_st)
                    value_st->REPR->copy_to(tc, attr_st, OBJECT_BODY(value), root,
                        (char *)data + repr_data->attribute_offsets[slot]);
                else
                    MVM_exception_throw_adhoc(tc,
                        "P6opaque: representation mismatch when storing value (of type %s) to attribute (of type %s)",
                        MVM_6model_get_stable_debug_name(tc, value_st), MVM_6model_get_stable_debug_name(tc, attr_st));
            }
            else {
                set_obj_at_offset(tc, root, data, repr_data->attribute_offsets[slot], value);
            }
            break;
        }
        case MVM_reg_int64: {
            if (attr_st)
                attr_st->REPR->box_funcs.set_int(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot],
                    value_reg.i64);
            else
                invalid_access_kind(tc, "native bind to", class_handle, name, "int64");
            break;
        }
        case MVM_reg_uint64: {
            if (attr_st)
                attr_st->REPR->box_funcs.set_uint(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot],
                    value_reg.i64);
            else
                invalid_access_kind(tc, "native bind to", class_handle, name, "uint64");
            break;
        }
        case MVM_reg_num64: {
            if (attr_st)
                attr_st->REPR->box_funcs.set_num(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot],
                    value_reg.n64);
            else
                invalid_access_kind(tc, "native bind to", class_handle, name, "num64");
            break;
        }
        case MVM_reg_str: {
            if (attr_st)
                attr_st->REPR->box_funcs.set_str(tc, attr_st, root,
                    (char *)data + repr_data->attribute_offsets[slot],
                    value_reg.s);
            else
                invalid_access_kind(tc, "native bind to", class_handle, name, "str");
            break;
        }
        default: {
            MVM_exception_throw_adhoc(tc, "P6opaque: invalid kind in attribute bind in %s", MVM_6model_get_stable_debug_name(tc, st));
        }
        }
    }
    else {
        /* Otherwise, complain that the attribute doesn't exist. */
        no_such_attribute(tc, "bind a value", class_handle, name, st);
    }
}

/* Checks if an attribute has been initialized. A reference attribute is
 * initialized when it holds an object. A flattened attribute has no state
 * "not bound": it holds a value from the moment the object exists, so the
 * answer for it is 1, and its bytes, which are as many as its type takes and
 * not a pointer's, are not looked at. A native string is the exception: its
 * slot is the pointer to the string, null until one is bound. */
static MVMint64 is_attribute_initialized(MVMThreadContext *tc, MVMSTable *st, void *data, MVMObject *class_handle, MVMString *name, MVMint64 hint) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint64 slot;

    if (!repr_data)
        MVM_exception_throw_adhoc(tc, "P6opaque: must compose %s before using is_attribute_initialized", MVM_6model_get_stable_debug_name(tc, st));

    data = MVM_p6opaque_real_data(tc, data);
    /* This can stay commented out until we actually pass something other than NO_HINT
    slot = hint >= 0 && hint < repr_data->num_attributes && !(repr_data->mi) ? hint :
        try_get_slot(tc, repr_data, class_handle, name);
    */
    slot = try_get_slot(tc, repr_data, class_handle, name);
    if (slot >= 0) {
        MVMSTable *flattened_st = repr_data->flattened_stables[slot];
        if (flattened_st && flattened_st->REPR->ID != MVM_REPR_ID_P6str)
            return 1;
        return NULL != get_obj_at_offset(data, repr_data->attribute_offsets[slot]);
    }
    else
        no_such_attribute(tc, "check if it's initialized", class_handle, name, st);
    return 0;
}

/* Gets the hint for the given attribute ID. */
static MVMint64 hint_for(MVMThreadContext *tc, MVMSTable *st, MVMObject *class_key, MVMString *name) {
    MVMint64 slot;
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    if (!repr_data)
        return MVM_NO_HINT;
    slot = try_get_slot(tc, repr_data, class_key, name);
    return slot >= 0 ? slot : MVM_NO_HINT;
}

/* Gets an architecture atomic sized native integer attribute as an atomic
 * reference. */
static AO_t * attribute_as_atomic(MVMThreadContext *tc, MVMSTable *st, void *data,
                                  MVMObject *class_handle, MVMString *name,
                                  MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint64 slot;
    data = MVM_p6opaque_real_data(tc, data);
    if (!repr_data)
        MVM_exception_throw_adhoc(tc,
            "P6opaque: must compose %s before using get_attribute", MVM_6model_get_stable_debug_name(tc, st));
    slot = try_get_slot(tc, repr_data, class_handle, name);
    if (slot >= 0) {
        if (kind == MVM_reg_int64) {
            MVMSTable *attr_st = repr_data->flattened_stables[slot];
            if (attr_st) {
                const MVMStorageSpec *ss = attr_st->REPR->get_storage_spec(tc, attr_st);
                /* A P6bigint boxes BP_INT in 64 bits too, but its body is a
                 * small integer and a flag, or a pointer. */
                if (attr_st->REPR->ID == MVM_REPR_ID_P6int &&
                        ss->inlineable && ss->boxed_primitive == MVM_STORAGE_SPEC_BP_INT &&
                        ss->bits / 8 == sizeof(AO_t))
                    return (AO_t *)((char *)data + repr_data->attribute_offsets[slot]);
            }
            MVM_exception_throw_adhoc(tc,
                "Can only do an atomic integer operation on an atomicint attribute");
        }
        else if (kind == MVM_reg_obj && !repr_data->flattened_stables[slot]) {
            /* An object operation stores a pointer: only into a reference
             * attribute, not over a flattened one's bytes. */
            return (AO_t *)((char *)data + repr_data->attribute_offsets[slot]);
        }
        else {
            MVM_exception_throw_adhoc(tc,
                "Can only perform atomic operations on object or atomicint attributes");
        }
    }
    else {
        no_such_attribute(tc, "get atomic reference to", class_handle, name, st);
    }
}

/* Used with boxing. Sets an integer value, for representations that can hold
 * one. */
static void set_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 value) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_int_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_int_slot];
        st->REPR->box_funcs.set_int(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_int_slot], value);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot box a native integer: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Gets an integer value, for representations that can
 * hold one. */
static MVMint64 get_int(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_int_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_int_slot];
        return st->REPR->box_funcs.get_int(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_int_slot]);
    }
    else if (repr_data->unbox_uint_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_uint_slot];
        return st->REPR->box_funcs.get_int(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_uint_slot]);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot unbox to a native integer: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Sets a floating point value, for representations that can
 * hold one. */
static void set_num(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMnum64 value) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_num_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_num_slot];
        st->REPR->box_funcs.set_num(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_num_slot], value);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot box a native number: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Gets a floating point value, for representations that can
 * hold one. */
static MVMnum64 get_num(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_num_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_num_slot];
        return st->REPR->box_funcs.get_num(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_num_slot]);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot unbox to a native number: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Sets a string value, for representations that can hold
 * one. */
static void set_str(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMString *value) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_str_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_str_slot];
        st->REPR->box_funcs.set_str(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_str_slot], value);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot box a native string: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Gets a string value, for representations that can hold
 * one. */
static MVMString * get_str(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_str_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_str_slot];
        return st->REPR->box_funcs.get_str(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_str_slot]);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot unbox to a native string: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Sets an unsigned integer value, for representations that can hold
 * one. */
static void set_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint64 value) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_uint_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_uint_slot];
        st->REPR->box_funcs.set_uint(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_uint_slot], value);
    }
    else if (repr_data->unbox_int_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_int_slot];
        st->REPR->box_funcs.set_uint(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_int_slot], value);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot box a native unsigned integer: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Used with boxing. Gets an unsigned integer value, for representations that can
 * hold one. */
static MVMuint64 get_uint(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_uint_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_uint_slot];
        return st->REPR->box_funcs.get_uint(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_uint_slot]);
    }
    if (repr_data->unbox_int_slot >= 0) {
        MVMSTable *st = repr_data->flattened_stables[repr_data->unbox_int_slot];
        return st->REPR->box_funcs.get_uint(tc, st, root, (char *)data + repr_data->attribute_offsets[repr_data->unbox_int_slot]);
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "This type cannot unbox to a native unsigned integer: P6opaque, %s", MVM_6model_get_stable_debug_name(tc, st));
    }
}

static void * get_boxed_ref(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint32 repr_id) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->unbox_slots) {
        MVMuint16 offset = repr_data->unbox_slots[repr_id];
        if (offset != MVM_P6OPAQUE_NO_UNBOX_SLOT)
            return (char *)data + repr_data->attribute_offsets[offset];
    }

    MVM_exception_throw_adhoc(tc,
        "P6opaque: get_boxed_ref could not unbox for the representation '%s' of type %s", MVM_repr_get_by_id(tc, repr_id)->name, MVM_6model_get_stable_debug_name(tc, st));
}

static const MVMStorageSpec default_storage_spec = {
    MVM_STORAGE_SPEC_REFERENCE, /* inlineable */
    0,                          /* bits */
    ALIGNOF(void *),            /* align */
    MVM_STORAGE_SPEC_BP_NONE,   /* boxed_primitive */
    0,                          /* can_box */
    0,                          /* is_unsigned */
};


/* Gets the storage specification for this representation. */
static const MVMStorageSpec * get_storage_spec(MVMThreadContext *tc, MVMSTable *st) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    if (repr_data)
        return &repr_data->storage_spec;
    return &default_storage_spec;
}

static void mk_storage_spec(MVMThreadContext *tc, MVMP6opaqueREPRData * repr_data, MVMStorageSpec *spec) {

    spec->inlineable      = MVM_STORAGE_SPEC_REFERENCE;
    spec->boxed_primitive = MVM_STORAGE_SPEC_BP_NONE;
    spec->can_box         = 0;

    /* can_box is a set of bits: an int and a uint box target both say
     * "boxes an int", once. */
    if (repr_data->unbox_int_slot >= 0)
        spec->can_box |= MVM_STORAGE_SPEC_CAN_BOX_INT;
    if (repr_data->unbox_uint_slot >= 0)
        spec->can_box |= MVM_STORAGE_SPEC_CAN_BOX_INT;
    if (repr_data->unbox_num_slot >= 0)
        spec->can_box |= MVM_STORAGE_SPEC_CAN_BOX_NUM;
    if (repr_data->unbox_str_slot >= 0)
        spec->can_box |= MVM_STORAGE_SPEC_CAN_BOX_STR;
}

/* Compose the representation. */
static MVMuint16 * allocate_unbox_slots(void) {
    MVMuint16 *slots = MVM_malloc(MVM_REPR_MAX_COUNT * sizeof(MVMuint16));
    MVMuint16 i;
    for (i = 0; i < MVM_REPR_MAX_COUNT; i++)
        slots[i] = MVM_P6OPAQUE_NO_UNBOX_SLOT;
    return slots;
}
static void compose(MVMThreadContext *tc, MVMSTable *st, MVMObject *info_hash) {
    MVMint64   mro_pos, mro_count, num_parents, total_attrs, num_attrs,
               cur_slot, cur_type, cur_obj_attr,
               cur_init_slot, cur_mark_slot, cur_cleanup_slot,
               unboxed_type, i;
    MVMint64   unbox_int_slot, unbox_uint_slot, unbox_num_slot, unbox_str_slot,
               pos_del_slot, ass_del_slot;
    MVMuint16  mi;
    MVMuint64  cur_alloc_addr, object_size;
    MVMObject *info;
    MVMP6opaqueREPRData *repr_data;

    MVMStringConsts       str_consts = tc->instance->str_consts;
    MVMString        * const str_avc = str_consts.auto_viv_container;
    MVMString       * const str_name = str_consts.name;
    MVMString       * const str_type = str_consts.type;
    MVMString    * const str_ass_del = str_consts.associative_delegate;
    MVMString    * const str_pos_del = str_consts.positional_delegate;
    MVMString  * const str_attribute = str_consts.attribute;
    MVMString * const str_box_target = str_consts.box_target;

    /* Check not already composed. */
    if (st->REPR_data)
        MVM_exception_throw_adhoc(tc, "Type %s is already composed", MVM_6model_get_stable_debug_name(tc, st));

    /* Find attribute information. */
    info = MVM_repr_at_key_o(tc, info_hash, str_attribute);
    if (MVM_is_null(tc, info))
        MVM_exception_throw_adhoc(tc, "P6opaque: missing attribute protocol in compose of %s", MVM_6model_get_stable_debug_name(tc, st));

    /* The first pass checks, and allocates nothing: it makes every call into
     * the objects of the protocol that the second pass makes, and every
     * check. Not in the second pass's order: of a class it reads the
     * attributes and the parents before the key, and it makes calls the
     * second pass does not (the parents, the delegates). So when a protocol
     * has faults in two places, the one that is reported is the first this
     * pass meets. Anything that throws, here or in what is called, throws
     * before there is REPR data that the throw would leave behind. On the
     * way it looks for multiple inheritance, counts the attributes and finds
     * the slots to box and to delegate to; -1 says that a type has none. It
     * also lays the object out, for its size. */
    mro_count       = REPR(info)->elems(tc, STABLE(info), info, OBJECT_BODY(info));
    if (mro_count > MVM_P6OPAQUE_MAX_CLASSES)
        MVM_exception_throw_adhoc(tc,
            "While composing %s: Too many classes (%"PRId64"); a type can have %d at most",
            MVM_6model_get_stable_debug_name(tc, st), mro_count, MVM_P6OPAQUE_MAX_CLASSES);
    mro_pos         = mro_count;
    mi              = 0;
    cur_slot        = 0;
    cur_alloc_addr  = sizeof(MVMP6opaqueBody);
    unbox_int_slot  = -1;
    unbox_uint_slot = -1;
    unbox_num_slot  = -1;
    unbox_str_slot  = -1;
    pos_del_slot    = -1;
    ass_del_slot    = -1;
    while (mro_pos--) {
        /* Get info for the class at the current position. */
        MVMObject *class_info = MVM_repr_at_pos_o(tc, info, mro_pos);

        /* Get its list of attributes and parents. */
        MVMObject *attr_list = MVM_repr_at_pos_o(tc, class_info, 1);
        MVMObject *parent_list = MVM_repr_at_pos_o(tc, class_info, 2);

        /* If there's more than one parent, set the multiple inheritance
         * flag (this means we have non-linear layout). */
        num_parents = REPR(parent_list)->elems(tc, STABLE(parent_list),
            parent_list, OBJECT_BODY(parent_list));
        if (num_parents > 1)
            mi = 1;

        num_attrs = REPR(attr_list)->elems(tc, STABLE(attr_list),
            attr_list, OBJECT_BODY(attr_list));

        /* The class key is read in the second pass. */
        MVM_repr_at_pos_o(tc, class_info, 0);

        /* Go over the attributes. */
        for (i = 0; i < num_attrs; i++) {
            MVMObject *attr_info = MVM_repr_at_pos_o(tc, attr_list, i);

            /* Extract name, type and if it's a box target. */
            MVMObject *name_obj = MVM_repr_at_key_o(tc, attr_info, str_name);
            MVMObject *type = MVM_repr_at_key_o(tc, attr_info, str_type);
            MVMint64 is_box_target = REPR(attr_info)->ass_funcs.exists_key(tc,
                STABLE(attr_info), attr_info, OBJECT_BODY(attr_info), (MVMObject *)str_box_target);
            MVMint8 inlined = 0;
            MVMuint32 bits = sizeof(MVMObject *) * 8;
            MVMuint32 align = ALIGNOF(void *);
            MVMString *name;

            /* Ensure we have a name, and one that a string can be had of.
             * A box that holds no string and a type object where a string
             * should be are no name either: stored, they made every lookup
             * of an attribute of the class throw, for the names beside
             * them as well. */
            if (MVM_is_null(tc, name_obj))
                MVM_exception_throw_adhoc(tc, "P6opaque: %s missing attribute name for attribute %"PRId64, MVM_6model_get_stable_debug_name(tc, st), i);
            name = REPR(name_obj)->ID == MVM_REPR_ID_MVMString
                ? (MVMString *)name_obj
                : MVM_repr_get_str(tc, name_obj);
            if (!name || !IS_CONCRETE(name))
                MVM_exception_throw_adhoc(tc, "P6opaque: %s missing attribute name for attribute %"PRId64, MVM_6model_get_stable_debug_name(tc, st), i);

            /* Consider the type. */
            unboxed_type = MVM_STORAGE_SPEC_BP_NONE;
            if (!MVM_is_null(tc, type)) {
                const MVMStorageSpec *spec = REPR(type)->get_storage_spec(tc, STABLE(type));
                if (spec->inlineable == MVM_STORAGE_SPEC_INLINED) {
                    unboxed_type = spec->boxed_primitive;
                    bits = spec->bits;
                    align = spec->align;
                    inlined = 1;

                    /* Both passes align by it, as the readers do, which
                     * refuse 0 too. */
                    if (align == 0)
                        MVM_exception_throw_adhoc(tc,
                            "While composing %s: The type of attribute %"PRId64" has a storage spec with an alignment of 0", MVM_6model_get_stable_debug_name(tc, st), cur_slot);

                    /* A type has one target at most for each primitive it
                     * boxes. */
                    if (is_box_target) {
                        switch (unboxed_type) {
                            case MVM_STORAGE_SPEC_BP_INT:
                                if (unbox_int_slot >= 0)
                                    MVM_exception_throw_adhoc(tc,
                                        "While composing %s: Duplicate box_target for native int: attributes %"PRId64" and %"PRId64, MVM_6model_get_stable_debug_name(tc, st), unbox_int_slot, cur_slot);
                                unbox_int_slot = cur_slot;
                                break;
                            case MVM_STORAGE_SPEC_BP_UINT64:
                                if (unbox_uint_slot >= 0)
                                    MVM_exception_throw_adhoc(tc,
                                        "While composing %s: Duplicate box_target for native uint: attributes %"PRId64" and %"PRId64, MVM_6model_get_stable_debug_name(tc, st), unbox_uint_slot, cur_slot);
                                unbox_uint_slot = cur_slot;
                                break;
                            case MVM_STORAGE_SPEC_BP_NUM:
                                if (unbox_num_slot >= 0)
                                    MVM_exception_throw_adhoc(tc,
                                        "While composing %s: Duplicate box_target for native num: attributes %"PRId64" and %"PRId64, MVM_6model_get_stable_debug_name(tc, st), unbox_num_slot, cur_slot);
                                unbox_num_slot = cur_slot;
                                break;
                            case MVM_STORAGE_SPEC_BP_STR:
                                if (unbox_str_slot >= 0)
                                    MVM_exception_throw_adhoc(tc,
                                        "While composing %s: Duplicate box_target for native str: attributes %"PRId64" and %"PRId64, MVM_6model_get_stable_debug_name(tc, st), unbox_str_slot, cur_slot);
                                unbox_str_slot = cur_slot;
                                break;
                            default:
                                /* nothing, just suppress 'missing default' warning */
                                break;
                        }
                    }
                }
            }

            /* The attribute's place in the object, as the second pass
             * gives it. */
            align_to(&cur_alloc_addr, align);
            cur_alloc_addr += attribute_storage_bytes(bits);

            /* An object attribute may have a value to auto-viv it with. */
            if (!inlined && MVM_repr_exists_key(tc, attr_info, str_avc))
                MVM_repr_at_key_o(tc, attr_info, str_avc);

            /* Is it a positional or associative delegate? A delegate is an
             * object the attribute refers to. An attribute that is flattened
             * has none, whether or not its type boxes a primitive. */
            if (MVM_repr_exists_key(tc, attr_info, str_pos_del)) {
                if (pos_del_slot != -1)
                    MVM_exception_throw_adhoc(tc,
                        "While composing %s: Duplicate positional delegate attributes: %"PRId64" and %"PRId64"", MVM_6model_get_stable_debug_name(tc, st), pos_del_slot, cur_slot);
                if (inlined)
                    MVM_exception_throw_adhoc(tc,
                        "While composing %s: Positional delegate attribute must be a reference type", MVM_6model_get_stable_debug_name(tc, st));
                pos_del_slot = cur_slot;
            }
            if (MVM_repr_exists_key(tc, attr_info, str_ass_del)) {
                if (ass_del_slot != -1)
                    MVM_exception_throw_adhoc(tc,
                        "While composing %s: Duplicate associative delegate attributes: %"PRId64" and %"PRId64, MVM_6model_get_stable_debug_name(tc, st), ass_del_slot, cur_slot);
                if (inlined)
                    MVM_exception_throw_adhoc(tc,
                        "While composing %s: Associative delegate attribute must be a reference type", MVM_6model_get_stable_debug_name(tc, st));
                ass_del_slot = cur_slot;
            }

            /* Increment slot count. */
            cur_slot++;
        }
    }
    total_attrs = cur_slot;

    /* A type beyond the limits is refused. Until this was checked, a type of
     * more than 65,528 bytes was composed with offsets cut to 16 bits, and
     * its objects were allocated with a size cut to 16 bits. */
    if (total_attrs > MVM_P6OPAQUE_MAX_ATTRIBUTES)
        MVM_exception_throw_adhoc(tc,
            "While composing %s: Too many attributes (%"PRId64"); a type can have %d at most",
            MVM_6model_get_stable_debug_name(tc, st), total_attrs, MVM_P6OPAQUE_MAX_ATTRIBUTES);
    align_to(&cur_alloc_addr, ALIGNOF(void *));
    object_size = sizeof(MVMP6opaque) + (cur_alloc_addr - sizeof(MVMP6opaqueBody));
    if (object_size > MVM_P6OPAQUE_MAX_OBJECT_SIZE)
        MVM_exception_throw_adhoc(tc,
            "While composing %s: Object too large (%"PRIu64" bytes); an object can have %d at most",
            MVM_6model_get_stable_debug_name(tc, st), object_size, MVM_P6OPAQUE_MAX_OBJECT_SIZE);

    /* Allocate the representation data and what the counts size. */
    repr_data = (MVMP6opaqueREPRData *)MVM_calloc(1, sizeof(MVMP6opaqueREPRData));
    repr_data->num_attributes = total_attrs;
    repr_data->mi             = mi;
    if (total_attrs) {
        repr_data->attribute_offsets   = MVM_malloc(total_attrs * sizeof(MVMuint16));
        repr_data->flattened_stables   = (MVMSTable **)MVM_calloc(total_attrs, sizeof(MVMSTable *));
        repr_data->auto_viv_values     = (MVMObject **)MVM_calloc(total_attrs, sizeof(MVMObject *));
        repr_data->gc_obj_mark_offsets = MVM_malloc(total_attrs * sizeof(MVMuint16));
    }
    repr_data->name_to_index_mapping = (MVMP6opaqueNameMap *)MVM_calloc((mro_count + 1), sizeof(MVMP6opaqueNameMap));
    repr_data->initialize_slots      = MVM_malloc((total_attrs + 1) * sizeof(MVMuint16));
    repr_data->gc_mark_slots         = MVM_malloc((total_attrs + 1) * sizeof(MVMuint16));
    repr_data->gc_cleanup_slots      = MVM_malloc((total_attrs + 1) * sizeof(MVMuint16));

    repr_data->unbox_int_slot  = unbox_int_slot;
    repr_data->unbox_uint_slot = unbox_uint_slot;
    repr_data->unbox_num_slot  = unbox_num_slot;
    repr_data->unbox_str_slot  = unbox_str_slot;
    repr_data->pos_del_slot    = pos_del_slot;
    repr_data->ass_del_slot    = ass_del_slot;

    /* Second pass populates the rest of the REPR data. It makes the calls of
     * the first pass again and nothing in it throws.
     *
     * From its first store to the installation at the end, the REPR data
     * holds references that the collector does not know of (class keys,
     * names, flattened STables, auto-viv values), as the locals of this
     * function do in both passes (info, class_info, type_obj, attr_list,
     * attr_info, name_obj, type). All of them are reachable from the
     * protocol, which the caller holds, so they stay alive; but a collection
     * may move them, and would update neither the block nor the locals. So
     * nothing that is called in here may allocate from the collector's heap
     * or block: the elems, at_pos, at_key and exists_key of the protocol's
     * lists and hashes, the get_str of a name, the get_storage_spec of an
     * attribute's type. That holds for VMArray lists, MVMHash hashes and
     * names that are strings or P6str boxes, which is what the meta-objects
     * of nqp and Rakudo pass. It does not hold for a protocol made of
     * objects whose REPR allocates in these functions (a CArray of
     * structures, a context).
     *
     * The tables have room for what the first pass counted, and the limits
     * were checked on what it laid out. A protocol that another thread
     * changes between the passes can show this pass more attributes, fewer,
     * or others. More would be written behind the tables, so that is looked
     * for before every attribute; fewer would leave entries of the tables
     * unset under a count that names them, and another size is one the
     * limits were not checked on, so the count and the size are compared at
     * the end. Each of the three ends the process: an exception would say
     * that the type can be composed again, and a protocol that changes
     * while it is read can also differ where nothing here sees it (the type
     * of an attribute of the same size, a box target). */
    mro_pos          = mro_count;
    cur_slot         = 0;
    cur_type         = 0;
    cur_alloc_addr   = sizeof(MVMP6opaqueBody);
    cur_obj_attr     = 0;
    cur_init_slot    = 0;
    cur_mark_slot    = 0;
    cur_cleanup_slot = 0;
    while (mro_pos--) {
        /* Get info for the class at the current position. */
        MVMObject *class_info = MVM_repr_at_pos_o(tc, info, mro_pos);
        MVMObject *type_obj = MVM_repr_at_pos_o(tc, class_info, 0);
        MVMObject *attr_list = MVM_repr_at_pos_o(tc, class_info, 1);

        /* Set up name map entry. */
        MVMP6opaqueNameMap *name_map = &repr_data->name_to_index_mapping[cur_type];
        num_attrs = REPR(attr_list)->elems(tc, STABLE(attr_list),
            attr_list, OBJECT_BODY(attr_list));
        MVM_ASSIGN_REF(tc, &(st->header), name_map->class_key, type_obj);
        name_map->num_attrs = num_attrs;
        if (num_attrs) {
            name_map->names = MVM_malloc(num_attrs * sizeof(MVMString *));
            name_map->slots = MVM_malloc(num_attrs * sizeof(MVMuint16));
        }

        /* Go over the attributes. */
        for (i = 0; i < num_attrs; i++) {
            MVMObject *attr_info = MVM_repr_at_pos_o(tc, attr_list, i);

            /* Extract name, type and if it's a box target. */
            MVMObject *name_obj = MVM_repr_at_key_o(tc, attr_info, str_name);
            MVMObject *type = MVM_repr_at_key_o(tc, attr_info, str_type);
            MVMint64 is_box_target = REPR(attr_info)->ass_funcs.exists_key(tc,
                STABLE(attr_info), attr_info, OBJECT_BODY(attr_info), (MVMObject *)str_box_target);
            MVMint8 inlined = 0;
            MVMuint32 bits;
            MVMuint32 align;

            if (cur_slot >= total_attrs)
                MVM_oops(tc, "P6opaque: the attribute protocol of %s changed while the type was composed",
                    MVM_6model_get_stable_debug_name(tc, st));

            if (REPR(name_obj)->ID == MVM_REPR_ID_MVMString) {
                MVM_ASSIGN_REF(tc, &(st->header), name_map->names[i], (MVMString *)name_obj);
            }
            else {
                MVM_ASSIGN_REF(tc, &(st->header), name_map->names[i], MVM_repr_get_str(tc, name_obj));
            }
            name_map->slots[i] = cur_slot;

            /* Consider the type. */
            bits         = sizeof(MVMObject *) * 8;
            align        = ALIGNOF(void *);
            if (!MVM_is_null(tc, type)) {
                /* Get the storage spec of the type and see what it wants. */
                const MVMStorageSpec *spec = REPR(type)->get_storage_spec(tc, STABLE(type));
                if (spec->inlineable == MVM_STORAGE_SPEC_INLINED) {
                    /* Yes, it's something we'll flatten. The first pass
                     * refused an alignment of 0. */
                    bits = spec->bits;
                    align = spec->align;
                    MVM_ASSIGN_REF(tc, &(st->header), repr_data->flattened_stables[cur_slot], STABLE(type));
                    /* The slot is laid out from what the type is now. */
                    MVM_6model_note_type_used(STABLE(type));
                    inlined = 1;

                    /* Does it need special initialization? */
                    if (REPR(type)->initialize) {
                        repr_data->initialize_slots[cur_init_slot] = cur_slot;
                        cur_init_slot++;
                    }

                    /* Does it have special GC needs? */
                    if (REPR(type)->gc_mark) {
                        repr_data->gc_mark_slots[cur_mark_slot] = cur_slot;
                        cur_mark_slot++;
                    }
                    if (REPR(type)->gc_cleanup) {
                        repr_data->gc_cleanup_slots[cur_cleanup_slot] = cur_slot;
                        cur_cleanup_slot++;
                    }

                    /* A target for box/unbox operations is also listed in
                     * the by-repr unbox list. */
                    if (is_box_target) {
                        if (repr_data->unbox_slots == NULL)
                            repr_data->unbox_slots = allocate_unbox_slots();
                        repr_data->unbox_slots[REPR(type)->ID] = cur_slot;
                    }
                }
            }

            /* C structure needs careful alignment. If cur_alloc_addr is not
             * aligned to align bytes (cur_alloc_addr % align), make sure it is
             * before we add the next element. */
            align_to(&cur_alloc_addr, align);

            /* Attribute will live at the current position in the object. */
            repr_data->attribute_offsets[cur_slot] = cur_alloc_addr;

            /* Handle object attributes, which need marking and may have auto-viv needs. */
            if (!inlined) {
                repr_data->gc_obj_mark_offsets[cur_obj_attr] = cur_alloc_addr;
                if (MVM_repr_exists_key(tc, attr_info, str_avc))
                    MVM_ASSIGN_REF(tc, &(st->header), repr_data->auto_viv_values[cur_slot],
                        MVM_repr_at_key_o(tc, attr_info, str_avc));
                cur_obj_attr++;
            }

            /* Add the required space for this type.
             *
             * Note: This is the only place in this function where cur_alloc_addr can
             * become unaligned.
             */
            cur_alloc_addr += attribute_storage_bytes(bits);

            /* Increment slot count. */
            cur_slot++;
        }

        /* Increment name map type index. */
        cur_type++;
    }

    align_to(&cur_alloc_addr, ALIGNOF(void *));

    if (cur_slot != total_attrs
            || sizeof(MVMP6opaque) + (cur_alloc_addr - sizeof(MVMP6opaqueBody)) != object_size)
        MVM_oops(tc, "P6opaque: the attribute protocol of %s changed while the type was composed",
            MVM_6model_get_stable_debug_name(tc, st));

    /* Add allocated amount for body to have total object size. */
    st->size = sizeof(MVMP6opaque) + (cur_alloc_addr - sizeof(MVMP6opaqueBody));
    MVM_ASSERT_ALIGNED(st->size, ALIGNOF(void *));

    /* Add sentinels/counts. */
    repr_data->gc_obj_mark_offsets_count = cur_obj_attr;
    repr_data->initialize_slots[cur_init_slot] = -1;
    repr_data->gc_mark_slots[cur_mark_slot] = -1;
    repr_data->gc_cleanup_slots[cur_cleanup_slot] = -1;

    /* Add storage spec */
    mk_storage_spec(tc, repr_data, &repr_data->storage_spec);

    /* Install representation data. */
    st->REPR_data = repr_data;
}

/* Set the size of the STable. */
static void deserialize_stable_size(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    /* To calculate size, we need number of attributes and to know about
     * anything flattend in. */
    MVMint64  num_attributes = MVM_serialization_read_int(tc, reader);
    MVMuint64 cur_offset = sizeof(MVMP6opaque);
    MVMint64  i;
    if (num_attributes < 0 || num_attributes > MVM_P6OPAQUE_MAX_ATTRIBUTES)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's number of attributes out of range (%"PRId64").", num_attributes);
    for (i = 0; i < num_attributes; i++) {
        if (MVM_serialization_read_int(tc, reader)) {
            MVMSTable *st = MVM_serialization_read_stable_ref(tc, reader);
            const MVMStorageSpec *ss = st->REPR->get_storage_spec(tc, st);
            if (ss->inlineable) {
                if (ss->align == 0)
                    MVM_exception_throw_adhoc(tc, "Serialization error: Storage Spec of P6opaque must not have align set to 0.");
                /* A width below a byte takes one byte, here as in compose
                 * and in deserialize_repr_data (attribute_storage_bytes). */
                align_to(&cur_offset, (MVMuint32)ss->align);
                cur_offset += attribute_storage_bytes(ss->bits);
            }
            else {
                align_to(&cur_offset, ALIGNOF(MVMObject *));
                cur_offset += sizeof(MVMObject *);
            }
        }
        else {
            align_to(&cur_offset, ALIGNOF(MVMObject *));
            cur_offset += sizeof(MVMObject *);
        }
    }

    align_to(&cur_offset, ALIGNOF(void *));
    if (cur_offset > MVM_P6OPAQUE_MAX_OBJECT_SIZE)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's object size out of range (%"PRIu64" bytes).", cur_offset);
    st->size = cur_offset;
    MVM_ASSERT_ALIGNED(st->size, ALIGNOF(void *));
}

/* Serializes the REPR data. */
static void serialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationWriter *writer) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMuint16 i, num_classes;

    if (!repr_data) {
        MVM_gc_allocate_gen2_default_clear(tc);
        MVM_exception_throw_adhoc(tc,
            "Representation for %s must be composed before it can be serialized", MVM_6model_get_stable_debug_name(tc, st));
    }

    MVM_serialization_write_int(tc, writer, repr_data->num_attributes);

    for (i = 0; i < repr_data->num_attributes; i++) {
        MVM_serialization_write_int(tc, writer, repr_data->flattened_stables[i] != NULL);
        if (repr_data->flattened_stables[i])
            MVM_serialization_write_stable_ref(tc, writer, repr_data->flattened_stables[i]);
    }

    MVM_serialization_write_int(tc, writer, repr_data->mi);

    if (repr_data->auto_viv_values) {
        MVM_serialization_write_int(tc, writer, 1);
        for (i = 0; i < repr_data->num_attributes; i++)
            MVM_serialization_write_ref(tc, writer, repr_data->auto_viv_values[i]);
    }
    else {
        MVM_serialization_write_int(tc, writer, 0);
    }

    MVM_serialization_write_int(tc, writer, repr_data->unbox_int_slot);
    MVM_serialization_write_int(tc, writer, repr_data->unbox_uint_slot);
    MVM_serialization_write_int(tc, writer, repr_data->unbox_num_slot);
    MVM_serialization_write_int(tc, writer, repr_data->unbox_str_slot);

    if (repr_data->unbox_slots) {
        MVMuint32 num_written = 0;
        MVM_serialization_write_int(tc, writer, 1);
        for (i = 0; i < MVM_REPR_MAX_COUNT; i++) {
            if (repr_data->unbox_slots[i] != MVM_P6OPAQUE_NO_UNBOX_SLOT) {
                MVM_serialization_write_int(tc, writer, i);
                MVM_serialization_write_int(tc, writer, repr_data->unbox_slots[i]);
                num_written++;
            }
        }
        for (i = num_written; i < repr_data->num_attributes; i++) {
            MVM_serialization_write_int(tc, writer, 0);
            MVM_serialization_write_int(tc, writer, 0);
        }
    }
    else {
        MVM_serialization_write_int(tc, writer, 0);
    }

    i = 0;
    while (repr_data->name_to_index_mapping[i].class_key)
        i++;
    num_classes = i;
    MVM_serialization_write_int(tc, writer, num_classes);
    for (i = 0; i < num_classes; i++) {
        const MVMuint32 num_attrs = repr_data->name_to_index_mapping[i].num_attrs;
        MVMuint32 j;
        MVM_serialization_write_ref(tc, writer, repr_data->name_to_index_mapping[i].class_key);
        MVM_serialization_write_int(tc, writer, num_attrs);
        for (j = 0; j < num_attrs; j++) {
            MVM_serialization_write_str(tc, writer, repr_data->name_to_index_mapping[i].names[j]);
            MVM_serialization_write_int(tc, writer, repr_data->name_to_index_mapping[i].slots[j]);
        }
    }

    MVM_serialization_write_int(tc, writer, repr_data->pos_del_slot);
    MVM_serialization_write_int(tc, writer, repr_data->ass_del_slot);
}

/* Reads a slot number of a row and refuses one that is not a slot of the
 * type: lowest is -1 where the row may say "none" and 0 where it may not.
 * For deserialize_repr_data's first pass, which has nothing allocated. */
static MVMint64 read_slot_number(MVMThreadContext *tc, MVMSerializationReader *reader,
        const char *slot_kind, MVMint64 lowest, MVMint64 num_attributes) {
    MVMint64 slot = MVM_serialization_read_int(tc, reader);
    if (slot < lowest || slot >= num_attributes)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's %s slot out of range (slot %"PRId64", %"PRId64" attributes).",
            slot_kind, slot, num_attributes);
    return slot;
}

/* Deserializes representation data.
 *
 * The row is read twice. The first pass allocates nothing. It makes every
 * call that can throw (the reads, which may run past the row's end or meet a
 * reference that cannot be resolved, and the get_storage_spec of the
 * flattened types) and every check that needs no table. The second pass
 * allocates the REPR data and reads the row into it. It makes the reads of
 * the first pass again on the same bytes, so what the first resolved it finds
 * resolved, and nothing that is called throws while the block belongs to
 * nothing that would free it. The checks that need the tables (is the
 * attribute in this slot flattened, and with which REPR) come after the last
 * read, on the complete block, and free it before they throw. Then the
 * flattened types are marked as used, and the REPR data is installed. */
static void deserialize_repr_data(MVMThreadContext *tc, MVMSTable *st, MVMSerializationReader *reader) {
    const MVMint32 row_start = *(reader->cur_read_offset);
    MVMint64 row_num_attributes, row_num_classes, row_index;
    MVMint64 refused_unbox_repr_id, refused_unbox_slot;
    MVMuint16 i, num_classes;
    MVMuint32 j, num_rooted_objects;
    MVMuint64 cur_offset;
    MVMuint32 row_object_size;
    MVMint16 cur_initialize_slot, cur_gc_mark_slot, cur_gc_cleanup_slot;
    MVMP6opaqueREPRData *repr_data;

    /* First pass. Every number is compared as the 64-bit value that was
     * read, before the second pass stores it into a narrower field. */
    row_num_attributes = MVM_serialization_read_int(tc, reader);
    if (row_num_attributes < 0 || row_num_attributes > MVM_P6OPAQUE_MAX_ATTRIBUTES)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's number of attributes out of range (%"PRId64").", row_num_attributes);
    cur_offset = sizeof(MVMP6opaqueBody);
    for (row_index = 0; row_index < row_num_attributes; row_index++) {
        if (MVM_serialization_read_int(tc, reader)) {
            MVMSTable *flattened_st = MVM_serialization_read_stable_ref(tc, reader);
            const MVMStorageSpec *spec = flattened_st->REPR->get_storage_spec(tc, flattened_st);
            /* compose flattens only a type that is inlined. The layout below
             * would give one that is not its bits (0 for a P6opaque), where
             * deserialize_stable_size gives it a pointer, and an STable
             * without a size (a repossession's read-aside STable) would take
             * that layout. */
            if (spec->inlineable != MVM_STORAGE_SPEC_INLINED)
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's attribute %"PRId64" is flattened as a type that is not inlineable (%s).",
                    row_index, flattened_st->REPR->name);
            if (spec->align == 0)
                MVM_exception_throw_adhoc(tc, "Serialization error: Storage Spec of P6opaque must not have align set to 0.");
            align_to(&cur_offset, spec->align);
            cur_offset += attribute_storage_bytes(spec->bits);
        }
        else {
            align_to(&cur_offset, ALIGNOF(MVMObject *));
            cur_offset += sizeof(MVMObject *);
        }
    }
    align_to(&cur_offset, ALIGNOF(void *));
    cur_offset += sizeof(MVMP6opaque) - sizeof(MVMP6opaqueBody);
    if (cur_offset > MVM_P6OPAQUE_MAX_OBJECT_SIZE)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's object size out of range (%"PRIu64" bytes).", cur_offset);
    /* The STable has the size deserialize_stable_size computed from this
     * row, and the two functions must agree: a layout that needs more is
     * written past the end of every object, one that needs less says that
     * one of the two read the row wrongly. An STable without a size takes
     * the row's below: that is the second STable the row of a repossessed
     * STable is read into, whose layout serialization.c compares with the
     * one the type has. */
    if (st->size && cur_offset != st->size)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's layout needs an object of %"PRIu64" bytes and the type's size is %u.",
            cur_offset, st->size);
    row_object_size = (MVMuint32)cur_offset;

    MVM_serialization_read_int(tc, reader); /* mi */

    if (MVM_serialization_read_int(tc, reader))
        for (row_index = 0; row_index < row_num_attributes; row_index++)
            MVM_serialization_read_ref(tc, reader);

    read_slot_number(tc, reader, "int box", -1, row_num_attributes);
    read_slot_number(tc, reader, "uint box", -1, row_num_attributes);
    read_slot_number(tc, reader, "num box", -1, row_num_attributes);
    read_slot_number(tc, reader, "str box", -1, row_num_attributes);

    if (MVM_serialization_read_int(tc, reader)) {
        for (row_index = 0; row_index < row_num_attributes; row_index++) {
            MVMint64 repr_id = MVM_serialization_read_int(tc, reader);
            MVMint64 slot = read_slot_number(tc, reader, "unbox", 0, row_num_attributes);
            if (repr_id >= MVM_REPR_MAX_COUNT)
                MVM_exception_throw_adhoc(tc, "Serialization error: P6opaque's unbox slot repr id out of range (repr id %"PRId64" >= %d).", repr_id, MVM_REPR_MAX_COUNT);
            /* No attribute has a negative REPR id. */
            if (repr_id < 0)
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's unbox slot %"PRId64" holds no attribute of REPR id %"PRId64".", slot, repr_id);
        }
    }

    row_num_classes = MVM_serialization_read_int(tc, reader);
    if (row_num_classes < 0 || row_num_classes > MVM_P6OPAQUE_MAX_CLASSES)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's number of classes out of range (%"PRId64").", row_num_classes);
    for (row_index = 0; row_index < row_num_classes; row_index++) {
        MVMint64 class_num_attributes, name_index;
        /* The name map ends at the first class without a key, for every
         * function that walks it: a null key in the row would hide the
         * classes after it, and leave their names unmarked and their blocks
         * unfreed. */
        if (!MVM_serialization_read_ref(tc, reader))
            MVM_exception_throw_adhoc(tc,
                "Serialization error: P6opaque's class %"PRId64" of the name map has no class key.", row_index);
        /* A class has no more attributes than the type. */
        class_num_attributes = MVM_serialization_read_int(tc, reader);
        if (class_num_attributes < 0 || class_num_attributes > row_num_attributes)
            MVM_exception_throw_adhoc(tc,
                "Serialization error: P6opaque's number of attributes of a class out of range (%"PRId64").", class_num_attributes);
        for (name_index = 0; name_index < class_num_attributes; name_index++) {
            /* A lookup compares every name it passes with the one it looks
             * for, and a null name throws there, the specialiser's lookup on
             * its own thread too. */
            if (!MVM_serialization_read_str(tc, reader))
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's name %"PRId64" of class %"PRId64" of the name map is null.",
                    name_index, row_index);
            read_slot_number(tc, reader, "attribute name", 0, row_num_attributes);
        }
    }

    read_slot_number(tc, reader, "positional delegate", -1, row_num_attributes);
    read_slot_number(tc, reader, "associative delegate", -1, row_num_attributes);

    /* Second pass, from the row's start. */
    *(reader->cur_read_offset) = row_start;

    repr_data = MVM_calloc(1, sizeof(MVMP6opaqueREPRData));

    repr_data->num_attributes = (MVMuint16)MVM_serialization_read_int(tc, reader);

    repr_data->flattened_stables = (MVMSTable **)MVM_malloc(P6OMAX(repr_data->num_attributes, 1) * sizeof(MVMSTable *));
    for (i = 0; i < repr_data->num_attributes; i++)
        if (MVM_serialization_read_int(tc, reader)) {
            MVM_ASSIGN_REF(tc, &(st->header), repr_data->flattened_stables[i], MVM_serialization_read_stable_ref(tc, reader));
        }
        else {
            repr_data->flattened_stables[i] = NULL;
        }

    repr_data->mi = MVM_serialization_read_int(tc, reader) != 0;

    num_rooted_objects = 0;
    if (MVM_serialization_read_int(tc, reader)) {
        repr_data->auto_viv_values = (MVMObject **)MVM_malloc(P6OMAX(repr_data->num_attributes, 1) * sizeof(MVMObject *));
        for (i = 0; i < repr_data->num_attributes; i++) {
            MVM_ASSIGN_REF(tc, &(st->header), repr_data->auto_viv_values[i], MVM_serialization_read_ref(tc, reader));
            /* A value that was written inline (the empty list or hash of an
             * nqp @ or % attribute) is an object this read made. Until the
             * REPR data is installed only this block refers to it, and the
             * collector does not know the block. A later read of the row may
             * block, on the mutex of a context that another thread is
             * reading, and a collection that runs meanwhile must find the
             * value. */
            if (repr_data->auto_viv_values[i]) {
                MVM_gc_root_temp_push(tc, (MVMCollectable **)&repr_data->auto_viv_values[i]);
                num_rooted_objects++;
            }
        }
    } else {
        repr_data->auto_viv_values = NULL;
    }

    repr_data->unbox_int_slot = MVM_serialization_read_int(tc, reader);
    repr_data->unbox_uint_slot = MVM_serialization_read_int(tc, reader);
    repr_data->unbox_num_slot = MVM_serialization_read_int(tc, reader);
    repr_data->unbox_str_slot = MVM_serialization_read_int(tc, reader);

    /* The list of box targets by REPR. compose enters a pair (REPR id, slot)
     * for a box target, which is a flattened attribute, under the id of the
     * REPR of the attribute's type. The writer fills the list up to one pair
     * for each attribute with pairs (0,0). So a pair is taken when the
     * attribute in its slot is flattened with the REPR of its id; a pair
     * (0,0) that is not taken is the filling, and is skipped (it was stored,
     * as "REPR 0 unboxes from slot 0"); any other pair is refused, after the
     * last read. What is left is what compose made. */
    refused_unbox_repr_id = -1;
    refused_unbox_slot    = -1;
    if (MVM_serialization_read_int(tc, reader)) {
        for (i = 0; i < repr_data->num_attributes; i++) {
            MVMint64 repr_id = MVM_serialization_read_int(tc, reader);
            MVMint64 slot = MVM_serialization_read_int(tc, reader);
            MVMSTable *flattened_st = repr_data->flattened_stables[slot];
            if (flattened_st && flattened_st->REPR->ID == repr_id) {
                if (repr_data->unbox_slots == NULL)
                    repr_data->unbox_slots = allocate_unbox_slots();
                repr_data->unbox_slots[repr_id] = slot;
            }
            else if ((repr_id != 0 || slot != 0) && refused_unbox_slot < 0) {
                refused_unbox_repr_id = repr_id;
                refused_unbox_slot    = slot;
            }
        }
    }

    num_classes = (MVMuint16)MVM_serialization_read_int(tc, reader);
    repr_data->name_to_index_mapping = (MVMP6opaqueNameMap *)MVM_malloc((num_classes + 1) * sizeof(MVMP6opaqueNameMap));
    for (i = 0; i < num_classes; i++) {
        MVMuint32 num_attrs = 0;

        MVM_ASSIGN_REF(tc, &(st->header), repr_data->name_to_index_mapping[i].class_key,
            MVM_serialization_read_ref(tc, reader));
        /* A class key can be an object that was written inline too (a list
         * of the VM's that a protocol made by hand uses as a key), and is
         * rooted as the auto-viv values are. */
        if (repr_data->name_to_index_mapping[i].class_key) {
            MVM_gc_root_temp_push(tc, (MVMCollectable **)&repr_data->name_to_index_mapping[i].class_key);
            num_rooted_objects++;
        }

        num_attrs = MVM_serialization_read_int(tc, reader);
        repr_data->name_to_index_mapping[i].names = (MVMString **)MVM_malloc(P6OMAX(num_attrs, 1) * sizeof(MVMString *));
        repr_data->name_to_index_mapping[i].slots = (MVMuint16 *)MVM_malloc(P6OMAX(num_attrs, 1) * sizeof(MVMuint16));
        for (j = 0; j < num_attrs; j++) {
            MVM_ASSIGN_REF(tc, &(st->header), repr_data->name_to_index_mapping[i].names[j],
                MVM_serialization_read_str(tc, reader));

            repr_data->name_to_index_mapping[i].slots[j] = (MVMuint16)MVM_serialization_read_int(tc, reader);
        }

        repr_data->name_to_index_mapping[i].num_attrs = num_attrs;
    }

    /* set the last one to be NULL */
    repr_data->name_to_index_mapping[i].class_key = NULL;

    repr_data->pos_del_slot = (MVMint16)MVM_serialization_read_int(tc, reader);
    repr_data->ass_del_slot = (MVMint16)MVM_serialization_read_int(tc, reader);

    /* That was the last read. */
    MVM_gc_root_temp_pop_n(tc, num_rooted_objects);

    /* The checks that need the tables. A box slot is the slot of a flattened
     * attribute, and a delegate slot the slot of one that is not: the
     * functions that use them read the attribute as the one or the other
     * without asking. A box slot holds what compose makes the box target of
     * that kind: an attribute whose type's storage spec boxes the primitive
     * of the kind (a P6bigint boxes BP_INT), which the box functions and the
     * specialiser's box arms read as that primitive. */
    if (refused_unbox_slot >= 0) {
        free_repr_data(repr_data);
        MVM_exception_throw_adhoc(tc,
            "Serialization error: P6opaque's unbox slot %"PRId64" holds no attribute of REPR id %"PRId64".",
            refused_unbox_slot, refused_unbox_repr_id);
    }
    {
        const MVMint16 box_slots[4] = { repr_data->unbox_int_slot, repr_data->unbox_uint_slot,
                                        repr_data->unbox_num_slot, repr_data->unbox_str_slot };
        const char * const box_slot_kinds[4] = { "int box", "uint box", "num box", "str box" };
        const MVMuint8 box_slot_primitives[4] = { MVM_STORAGE_SPEC_BP_INT, MVM_STORAGE_SPEC_BP_UINT64,
                                                  MVM_STORAGE_SPEC_BP_NUM, MVM_STORAGE_SPEC_BP_STR };
        const MVMint16 delegate_slots[2] = { repr_data->pos_del_slot, repr_data->ass_del_slot };
        const char * const delegate_slot_kinds[2] = { "positional delegate", "associative delegate" };
        MVMuint32 kind_index;
        for (kind_index = 0; kind_index < 4; kind_index++) {
            MVMSTable *box_st;
            if (box_slots[kind_index] < 0)
                continue;
            box_st = repr_data->flattened_stables[box_slots[kind_index]];
            if (!box_st) {
                free_repr_data(repr_data);
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's %s slot %d is not a flattened attribute.",
                    box_slot_kinds[kind_index], box_slots[kind_index]);
            }
            /* The first pass asked the same storage spec, which did not
             * throw. */
            if (box_st->REPR->get_storage_spec(tc, box_st)->boxed_primitive != box_slot_primitives[kind_index]) {
                const char *box_repr_name = box_st->REPR->name;
                free_repr_data(repr_data);
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's %s slot %d is an attribute of REPR %s, which compose would not make the %s target.",
                    box_slot_kinds[kind_index], box_slots[kind_index], box_repr_name, box_slot_kinds[kind_index]);
            }
        }
        for (kind_index = 0; kind_index < 2; kind_index++) {
            if (delegate_slots[kind_index] >= 0 && repr_data->flattened_stables[delegate_slots[kind_index]]) {
                free_repr_data(repr_data);
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: P6opaque's %s slot %d is a flattened attribute.",
                    delegate_slot_kinds[kind_index], delegate_slots[kind_index]);
            }
        }
    }

    /* Re-calculate the remaining info, which is platform specific or
     * derived information. */
    repr_data->attribute_offsets   = (MVMuint16 *)MVM_malloc(P6OMAX(repr_data->num_attributes, 1) * sizeof(MVMuint16));
    repr_data->gc_obj_mark_offsets = (MVMuint16 *)MVM_malloc(P6OMAX(repr_data->num_attributes, 1) * sizeof(MVMuint16));
    repr_data->initialize_slots    = (MVMint16 *)MVM_malloc((repr_data->num_attributes + 1) * sizeof(MVMint16));
    repr_data->gc_mark_slots       = (MVMint16 *)MVM_malloc((repr_data->num_attributes + 1) * sizeof(MVMint16));
    repr_data->gc_cleanup_slots    = (MVMint16 *)MVM_malloc((repr_data->num_attributes + 1) * sizeof(MVMint16));
    repr_data->gc_obj_mark_offsets_count = 0;
    cur_offset          = sizeof(MVMP6opaqueBody);
    cur_initialize_slot = 0;
    cur_gc_mark_slot    = 0;
    cur_gc_cleanup_slot = 0;
    for (i = 0; i < repr_data->num_attributes; i++) {
        if (repr_data->flattened_stables[i] == NULL) {
            align_to(&cur_offset, ALIGNOF(MVMObject *));
            /* Store position. */
            repr_data->attribute_offsets[i] = cur_offset;

            /* Reference type. Needs marking. */
            repr_data->gc_obj_mark_offsets[repr_data->gc_obj_mark_offsets_count] = cur_offset;
            repr_data->gc_obj_mark_offsets_count++;

            /* Increment by pointer size. */
            cur_offset += sizeof(MVMObject *);
        }
        else {
            /* Store position. */
            MVMSTable *cur_st = repr_data->flattened_stables[i];
            const MVMStorageSpec *spec = cur_st->REPR->get_storage_spec(tc, cur_st);
            /* Set up flags for initialization and GC. */
            if (cur_st->REPR->initialize)
                repr_data->initialize_slots[cur_initialize_slot++] = i;
            if (cur_st->REPR->gc_mark)
                repr_data->gc_mark_slots[cur_gc_mark_slot++] = i;
            if (cur_st->REPR->gc_cleanup)
                repr_data->gc_cleanup_slots[cur_gc_cleanup_slot++] = i;

            /* The first pass refused an alignment of 0. */
            align_to(&cur_offset, spec->align);

            repr_data->attribute_offsets[i] = cur_offset;

            /* Increment by size reported by representation. */
            cur_offset += attribute_storage_bytes(spec->bits);
        }
    }
    repr_data->initialize_slots[cur_initialize_slot] = -1;
    repr_data->gc_mark_slots[cur_gc_mark_slot] = -1;
    repr_data->gc_cleanup_slots[cur_gc_cleanup_slot] = -1;

    mk_storage_spec(tc, repr_data, &repr_data->storage_spec);

    /* A slot of a flattened type was laid out from what that type was. The
     * marks come after the last refusal, as in the struct readers, so that
     * a refused row leaves no type marked. */
    for (i = 0; i < repr_data->num_attributes; i++)
        if (repr_data->flattened_stables[i])
            MVM_6model_note_type_used(repr_data->flattened_stables[i]);

    if (!st->size)
        st->size = row_object_size;
    st->REPR_data = repr_data;
}

static void allocate_replaced_body(MVMThreadContext *tc, MVMObject *obj, MVMSTable *new_type) {
    /* Get current object body. */
    MVMP6opaqueBody *body = (MVMP6opaqueBody *)OBJECT_BODY(obj);
    void            *old  = body->replaced ? body->replaced : body;

    /* Allocate new memory. The size of what the object holds now is the
     * size it was allocated with while its body is its own block, which a
     * change of its STable does not change; a replaced body has the size of
     * the object's type. */
    size_t  new_size = new_type->size - sizeof(MVMObject);
    size_t  old_size = (body->replaced ? STABLE(obj)->size : obj->header.size) - sizeof(MVMObject);
    void   *new      = MVM_calloc(1, new_size);

    /* Copy existing to new, no more than the one holds and the other takes.
     *
     * The pointers this copies need no write barrier. The barrier is not
     * about where a pointer is stored but about which object holds it: it
     * puts the object on the list of old objects that may refer to young
     * ones, and a collection finds the pointers of such an object through
     * its REPR, which follows body->replaced. The copy gives the object no
     * pointer it did not hold, so if it is old and holds a young one, it is
     * on that list already. What a body grows by is zeroes.
     *
     * The copy moves what a flattened attribute owns outside the body (the
     * mp_int of a P6bigint, the strings and arrays of a NativeCall body),
     * where the REPR's copy_to would make a second one. That is why the old
     * block is freed as bytes, with no gc_cleanup of its attributes. It
     * needs the new body to be no shorter than what the old one holds: a
     * copy that is cut leaves what lay past the cut owned by nothing.
     * change_type refuses a type that lays a class of the object's type out
     * differently, so it does not come here with a shorter one, and
     * deserialize passes the object's own type. */
    memcpy(new, old, old_size < new_size ? old_size : new_size);

    /* Pointer switch, taking care of existing body issues. */
    if (body->replaced) {
        body->replaced = new;
        MVM_free_at_safepoint(tc, old);
    }
    else {
        body->replaced = new;
    }
}

/* Deserializes the data. */
static void deserialize(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMSerializationReader *reader) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMuint16 num_attributes = repr_data->num_attributes;
    MVMuint16 i;
    if (root->header.size != st->size && !((MVMP6opaque*)root)->body.replaced) {
        allocate_replaced_body(tc, root, st);
    }
    data = MVM_p6opaque_real_data(tc, data);
    for (i = 0; i < num_attributes; i++) {
        MVMuint16 a_offset = repr_data->attribute_offsets[i];
        MVMSTable *a_st = repr_data->flattened_stables[i];
        if (a_st)
            a_st->REPR->deserialize(tc, a_st, root, (char *)data + a_offset, reader);
        else
            set_obj_at_offset(tc, root, data, a_offset, MVM_serialization_read_ref(tc, reader));
    }
}

/* Serializes the object's body. */
static void serialize(MVMThreadContext *tc, MVMSTable *st, void *data, MVMSerializationWriter *writer) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMuint16 num_attributes;
    MVMuint16 i;

    if (!repr_data)
        MVM_exception_throw_adhoc(tc,
            "Representation of %s must be composed before it can be serialized", MVM_6model_get_stable_debug_name(tc, st));

    num_attributes = repr_data->num_attributes;

    data = MVM_p6opaque_real_data(tc, data);

    for (i = 0; i < num_attributes; i++) {
        MVMuint16  a_offset = repr_data->attribute_offsets[i];
        MVMSTable *a_st     = repr_data->flattened_stables[i];
        if (a_st) {
            if (a_st->REPR->serialize)
                a_st->REPR->serialize(tc, a_st, (char *)data + a_offset, writer);
            else
                MVM_exception_throw_adhoc(tc, "Missing serialize REPR function for REPR %s in type %s", a_st->REPR->name, MVM_6model_get_stable_debug_name(tc, a_st));
        }
        else
            MVM_serialization_write_ref(tc, writer, get_obj_at_offset(data, a_offset));
    }
}

/* Throws unless a class that the type of an object and the type it is to
 * change to both have is laid out in the new type as it is in the object's:
 * as many attributes, and each with the same slot, name, offset in the body
 * and flattened type. The types that nqp's and Rakudo's meta-objects make for
 * a mixin are composed from the attributes of the type they are mixed into,
 * and pass. A type composed by hand need not, and the object's bytes would
 * then be read as something they are not. */
static void check_shared_class_layout(MVMThreadContext *tc, MVMObject *obj, MVMObject *new_type,
        MVMP6opaqueNameMap *cur_map_entry, MVMP6opaqueNameMap *new_map_entry) {
    MVMP6opaqueREPRData *cur_repr_data = (MVMP6opaqueREPRData *)STABLE(obj)->REPR_data;
    MVMP6opaqueREPRData *new_repr_data = (MVMP6opaqueREPRData *)STABLE(new_type)->REPR_data;
    MVMuint32 attr_index;

    if (cur_map_entry->num_attrs != new_map_entry->num_attrs)
        MVM_exception_throw_adhoc(tc,
            "Incompatible attribute layouts in P6opaque rebless for types %s and %s (class %s has %u and %u attributes)",
            MVM_6model_get_debug_name(tc, obj), MVM_6model_get_debug_name(tc, new_type),
            MVM_6model_get_debug_name(tc, cur_map_entry->class_key),
            cur_map_entry->num_attrs, new_map_entry->num_attrs);

    for (attr_index = 0; attr_index < cur_map_entry->num_attrs; attr_index++) {
        MVMuint16  cur_slot = cur_map_entry->slots[attr_index];
        MVMuint16  new_slot = new_map_entry->slots[attr_index];
        MVMString *cur_name = cur_map_entry->names[attr_index];
        MVMString *new_name = new_map_entry->names[attr_index];
        if (cur_slot != new_slot
                || (cur_name != new_name && !MVM_string_equal(tc, cur_name, new_name))
                || cur_repr_data->attribute_offsets[cur_slot] != new_repr_data->attribute_offsets[new_slot]
                || cur_repr_data->flattened_stables[cur_slot] != new_repr_data->flattened_stables[new_slot]) {
            char *c_cur_name = MVM_string_utf8_encode_C_string(tc, cur_name);
            char *c_new_name = MVM_string_utf8_encode_C_string(tc, new_name);
            char *waste[] = { c_cur_name, c_new_name, NULL };
            MVM_exception_throw_adhoc_free(tc, waste,
                "Incompatible attribute layouts in P6opaque rebless for types %s and %s (class %s, attribute %d: %s and %s)",
                MVM_6model_get_debug_name(tc, obj), MVM_6model_get_debug_name(tc, new_type),
                MVM_6model_get_debug_name(tc, cur_map_entry->class_key),
                (int)attr_index, c_cur_name, c_new_name);
        }
    }
}

/* Performs a change of type, where possible. */
static void change_type(MVMThreadContext *tc, MVMObject *obj, MVMObject *new_type) {
    MVMP6opaqueREPRData *cur_repr_data = (MVMP6opaqueREPRData *)STABLE(obj)->REPR_data;
    MVMP6opaqueREPRData *new_repr_data = (MVMP6opaqueREPRData *)STABLE(new_type)->REPR_data;
    MVMP6opaqueNameMap *cur_map_entry, *new_map_entry;
    MVMP6opaqueBody *body = (MVMP6opaqueBody *)OBJECT_BODY(obj);
    size_t held_body_size, new_body_size;
    void *data;
    MVMint64 i;

    /* Ensure we don't have a type object. */
    if (!IS_CONCRETE(obj))
        MVM_exception_throw_adhoc(tc,
            "Cannot change the type of a %s type object", MVM_6model_get_debug_name(tc, obj));

    /* If the type is already the same, nothing to do. */
    if (STABLE(obj) == STABLE(new_type))
        return;

    /* Ensure that the REPR of the new type is also P6opaque. */
    if (REPR(new_type)->ID != REPR(obj)->ID)
        MVM_exception_throw_adhoc(tc,
            "New type for %s must have a matching representation (P6opaque vs %s)", MVM_6model_get_debug_name(tc, obj), REPR(new_type)->name);

    /* Ensure the target type is a mixin type. */
    if (!STABLE(new_type)->is_mixin_type)
        MVM_exception_throw_adhoc(tc,
            "New type %s for %s is not a mixin type",
            MVM_6model_get_debug_name(tc, new_type),
            MVM_6model_get_debug_name(tc, obj));

    /* Ensure the target type has a layout. */
    if (!new_repr_data)
        MVM_exception_throw_adhoc(tc,
            "P6opaque: must compose %s before using change_type", MVM_6model_get_debug_name(tc, new_type));

    /* Ensure the MRO prefixes match up, and that the classes the two types
     * share have one layout. */
    cur_map_entry = cur_repr_data->name_to_index_mapping;
    new_map_entry = new_repr_data->name_to_index_mapping;
    while (cur_map_entry->class_key != NULL && cur_map_entry->num_attrs == 0)
        cur_map_entry++;
    while (new_map_entry->class_key != NULL && new_map_entry->num_attrs == 0)
        new_map_entry++;
    while (cur_map_entry->class_key != NULL) {
        if (new_map_entry->class_key == NULL || new_map_entry->class_key != cur_map_entry->class_key)
            MVM_exception_throw_adhoc(tc,
                "Incompatible MROs in P6opaque rebless for types %s and %s", MVM_6model_get_debug_name(tc, obj), MVM_6model_get_debug_name(tc, new_type));
        check_shared_class_layout(tc, obj, new_type, cur_map_entry, new_map_entry);
        cur_map_entry++;
        new_map_entry++;
    }

    /* Resize if needed. The size of what the object holds is worked out as
     * in allocate_replaced_body. */
    held_body_size = (body->replaced ? STABLE(obj)->size : obj->header.size) - sizeof(MVMObject);
    new_body_size  = held_body_size;
    if (STABLE(obj)->size != STABLE(new_type)->size) {
        allocate_replaced_body(tc, obj, STABLE(new_type));
        new_body_size = STABLE(new_type)->size - sizeof(MVMObject);
    }

    /* The flattened attributes that the new type adds are zeroes now. Those
     * whose REPR has an initialize get it, as they do in an object that is
     * created of the new type: for a P6bigint, all zeroes is not the value
     * 0 but a big integer without its digits. The attributes of the classes
     * the two types share keep what they hold; they come first in both and
     * have the same slots. */
    data = MVM_p6opaque_real_data(tc, body);
    for (i = 0; new_repr_data->initialize_slots[i] >= 0; i++) {
        MVMint16  slot   = new_repr_data->initialize_slots[i];
        MVMuint16 offset = new_repr_data->attribute_offsets[slot];
        if ((slot >= cur_repr_data->num_attributes || offset >= held_body_size) && offset < new_body_size) {
            MVMSTable *flattened_st = new_repr_data->flattened_stables[slot];
            flattened_st->REPR->initialize(tc, flattened_st, obj, (char *)data + offset);
        }
    }

    /* Finally, ready to switch over the STable. */
    MVM_ASSIGN_REF(tc, &(obj->header), obj->st, STABLE(new_type));
}

static void die_no_pos_del(MVMThreadContext *tc, MVMSTable *st) {
    MVM_exception_throw_adhoc(tc, "This type (%s) does not support positional operations", MVM_6model_get_stable_debug_name(tc, st));
}

/* The delegate in delegate_slot, auto-vivified as get_attribute does when
 * the slot holds none: a concrete auto-viv value is cloned and the clone
 * bound into the slot, a type object is bound as it is, and without a value
 * the delegate is VMNull, whose REPR refuses what is asked of it. A clone is
 * an allocation, which can move what the caller hands on to the delegate:
 * the object or string in value (when kind says it holds one) and the
 * object in key are kept rooted across it (either may be NULL; kind is not
 * looked at without a value). */
static MVMObject * get_delegate(MVMThreadContext *tc, MVMP6opaqueREPRData *repr_data, MVMObject *root,
        void *data, MVMint16 delegate_slot, MVMRegister *value, MVMuint16 kind, MVMObject **key) {
    MVMuint16  delegate_offset = repr_data->attribute_offsets[delegate_slot];
    MVMObject *delegate        = get_obj_at_offset(data, delegate_offset);
    MVMObject *auto_viv_value;
    if (delegate)
        return delegate;
    auto_viv_value = repr_data->auto_viv_values ? repr_data->auto_viv_values[delegate_slot] : NULL;
    if (!auto_viv_value)
        return tc->instance->VMNull;
    if (!IS_CONCRETE(auto_viv_value)) {
        set_obj_at_offset(tc, root, data, delegate_offset, auto_viv_value);
        return auto_viv_value;
    }
    {
        MVMuint32 num_kept_roots = 0;
        if (value && (kind == MVM_reg_obj || kind == MVM_reg_str)) {
            MVM_gc_root_temp_push(tc, (MVMCollectable **)&(value->o));
            num_kept_roots++;
        }
        if (key) {
            MVM_gc_root_temp_push(tc, (MVMCollectable **)key);
            num_kept_roots++;
        }
        MVMROOT2(tc, auto_viv_value, root) {
            delegate = REPR(auto_viv_value)->allocate(tc, STABLE(auto_viv_value));
            MVMROOT(tc, delegate) {
                REPR(auto_viv_value)->copy_to(tc, STABLE(auto_viv_value), OBJECT_BODY(auto_viv_value),
                    delegate, OBJECT_BODY(delegate));
            }
            set_obj_at_offset(tc, root, MVM_p6opaque_real_data(tc, OBJECT_BODY(root)),
                delegate_offset, delegate);
        }
        MVM_gc_root_temp_pop_n(tc, num_kept_roots);
    }
    return delegate;
}

static void at_pos(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 index, MVMRegister *value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, kind, NULL);
    REPR(del)->pos_funcs.at_pos(tc, STABLE(del), del, OBJECT_BODY(del), index, value, kind);
}
void MVM_P6opaque_at_pos(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 index, MVMRegister *value, MVMuint16 kind) {
    at_pos(tc, st, root, data, index, value, kind);
}

static void bind_pos(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMint64 index, MVMRegister value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, &value, kind, NULL);
    REPR(del)->pos_funcs.bind_pos(tc, STABLE(del), del, OBJECT_BODY(del), index, value, kind);
}

static void set_elems(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMuint64 count) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, 0, NULL);
    REPR(del)->pos_funcs.set_elems(tc, STABLE(del), del, OBJECT_BODY(del), count);
}

static void push(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMRegister value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, &value, kind, NULL);
    REPR(del)->pos_funcs.push(tc, STABLE(del), del, OBJECT_BODY(del), value, kind);
}

static void pop(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMRegister *value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, kind, NULL);
    REPR(del)->pos_funcs.pop(tc, STABLE(del), del, OBJECT_BODY(del), value, kind);
}

static void unshift(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMRegister value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, &value, kind, NULL);
    REPR(del)->pos_funcs.unshift(tc, STABLE(del), del, OBJECT_BODY(del), value, kind);
}

static void shift(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMRegister *value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, kind, NULL);
    REPR(del)->pos_funcs.shift(tc, STABLE(del), del, OBJECT_BODY(del), value, kind);
}

/* A slice is not delegated. The slice op allocates the result from the type
 * of the source, so dest is an object of this P6opaque type, and the
 * delegate's slice would fill it in as an object of its own REPR. */
static void oslice(MVMThreadContext *tc, MVMSTable *st, MVMObject *src, void *data, MVMObject *dest, MVMint64 start, MVMint64 end) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    MVM_exception_throw_adhoc(tc, "This type (%s) does not support slice: its positional operations are delegated",
        MVM_6model_get_stable_debug_name(tc, st));
}

static void osplice(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMObject *target_array, MVMint64 offset, MVMuint64 elems) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->pos_del_slot == -1)
        die_no_pos_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, 0, &target_array);
    REPR(del)->pos_funcs.splice(tc, STABLE(del), del, OBJECT_BODY(del), target_array, offset, elems);
}

static void die_no_ass_del(MVMThreadContext *tc, MVMSTable *st) {
    MVM_exception_throw_adhoc(tc, "This type (%s) does not support associative operations", MVM_6model_get_stable_debug_name(tc, st));
}

static void at_key(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMObject *key, MVMRegister *result, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->ass_del_slot == -1)
        die_no_ass_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->ass_del_slot, NULL, kind, &key);
    REPR(del)->ass_funcs.at_key(tc, STABLE(del), del, OBJECT_BODY(del), key, result, kind);
}

static void bind_key(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMObject *key, MVMRegister value, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->ass_del_slot == -1)
        die_no_ass_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->ass_del_slot, &value, kind, &key);
    REPR(del)->ass_funcs.bind_key(tc, STABLE(del), del, OBJECT_BODY(del), key, value, kind);
}

static MVMint64 exists_key(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMObject *key) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->ass_del_slot == -1)
        die_no_ass_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->ass_del_slot, NULL, 0, &key);
    return REPR(del)->ass_funcs.exists_key(tc, STABLE(del), del, OBJECT_BODY(del), key);
}

static void delete_key(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data, MVMObject *key) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMObject *del;
    if (repr_data->ass_del_slot == -1)
        die_no_ass_del(tc, st);
    data = MVM_p6opaque_real_data(tc, data);
    del = get_delegate(tc, repr_data, root, data, repr_data->ass_del_slot, NULL, 0, &key);
    REPR(del)->ass_funcs.delete_key(tc, STABLE(del), del, OBJECT_BODY(del), key);
}

static MVMuint64 elems(MVMThreadContext *tc, MVMSTable *st, MVMObject *root, void *data) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    data = MVM_p6opaque_real_data(tc, data);
    if (repr_data->pos_del_slot >= 0) {
        MVMObject *del = get_delegate(tc, repr_data, root, data, repr_data->pos_del_slot, NULL, 0, NULL);
        return REPR(del)->elems(tc, STABLE(del), del, OBJECT_BODY(del));
    }
    else if (repr_data->ass_del_slot >= 0) {
        MVMObject *del = get_delegate(tc, repr_data, root, data, repr_data->ass_del_slot, NULL, 0, NULL);
        return REPR(del)->elems(tc, STABLE(del), del, OBJECT_BODY(del));
    }
    else {
        MVM_exception_throw_adhoc(tc, "This type (%s) does not support elems", MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Bytecode specialization for this REPR. */
static void add_slot_name_comment(MVMThreadContext *tc, MVMSpeshGraph *g, MVMSpeshIns *ins,
                                  MVMString *name, MVMSpeshFacts *type_handle_facts, MVMSTable *st) {
    if (MVM_spesh_debug_enabled(tc)) {
        char *name_cstr = MVM_string_utf8_encode_C_string(tc, name);
        if (type_handle_facts->type != st->WHAT) {
            MVM_spesh_graph_add_comment(tc, g, ins, "%s of '%s' in %s of a %s",
                    ins->info->name,
                    name_cstr,
                    MVM_6model_get_debug_name(tc, type_handle_facts->type),
                    MVM_6model_get_stable_debug_name(tc, st));
        }
        else {
            MVM_spesh_graph_add_comment(tc, g, ins, "%s of '%s' in %s",
                    ins->info->name,
                    name_cstr,
                    MVM_6model_get_debug_name(tc, type_handle_facts->type));
        }
        MVM_free(name_cstr);
    }
}
static MVMString * spesh_attr_name(MVMThreadContext *tc, MVMSpeshGraph *g, MVMSpeshOperand o, MVMint32 indirect) {
    if (indirect) {
        MVMSpeshFacts *name_facts = MVM_spesh_get_and_use_facts(tc, g, o);
        if (name_facts->flags & MVM_SPESH_FACT_KNOWN_VALUE)
            return name_facts->value.s;
        else
            return NULL;
    }
    else {
        return MVM_spesh_get_string(tc, g, o);
    }
}
static void spesh(MVMThreadContext *tc, MVMSTable *st, MVMSpeshGraph *g, MVMSpeshBB *bb, MVMSpeshIns *ins) {
    MVMP6opaqueREPRData * repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMuint16             opcode    = ins->info->opcode;
    if (!repr_data)
        return;
    /* The decont_* of a container type is the container's fetch, not a read
     * of the type's own box target: it is left as it is, before any of its
     * facts is read or used, so that it gets no comment and keeps no guard
     * (OB225). The unbox_* arms below share their code with decont_*. */
    if (MVM_6model_container_decont_is_a_fetch(st, opcode))
        return;
    switch (opcode) {
    case MVM_OP_create: {
        /* Create can be optimized if there are no initialization slots. */
        if (repr_data->initialize_slots[0] < 0 && !(st->mode_flags & MVM_FINALIZE_TYPE)) {
            MVMSpeshOperand target   = ins->operands[0];
            MVMSpeshOperand type     = ins->operands[1];
            MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, target);

            ins->info                = MVM_op_get_op(MVM_OP_sp_fastcreate);
            ins->operands            = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
            ins->operands[0]         = target;
            ins->operands[1].lit_i16 = st->size;
            ins->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
            MVM_spesh_usages_delete_by_reg(tc, g, type, ins);

            MVM_spesh_graph_add_comment(tc, g, ins, "%s of a %s",
                    ins->info->name,
                    MVM_6model_get_stable_debug_name(tc, st));

            tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE;
            tgt_facts->type = st->WHAT;
        }
        break;
    }
    case MVM_OP_getattr_o:
    case MVM_OP_getattrs_o: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMSpeshFacts *ch_facts  = MVM_spesh_get_and_use_facts(tc, g, ins->operands[2]);
        MVMString     *name      = spesh_attr_name(tc, g, ins->operands[3], opcode == MVM_OP_getattrs_o);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && !repr_data->flattened_stables[slot]) {
                MVMint8 mixin = st->is_mixin_type;
                add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                if (repr_data->auto_viv_values && repr_data->auto_viv_values[slot]) {
                    MVMObject *av_value = repr_data->auto_viv_values[slot];
                    if (IS_CONCRETE(av_value)) {
                        ins->info = MVM_op_get_op(mixin
                                ? MVM_OP_sp_p6ogetvc_o
                                : MVM_OP_sp_getvc_o);
                    }
                    else {
                        ins->info = MVM_op_get_op(mixin
                                ? MVM_OP_sp_p6ogetvt_o
                                : MVM_OP_sp_getvt_o);
                    }
                    if (opcode == MVM_OP_getattrs_o)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    ins->operands[2].lit_i16 = mixin
                        ? repr_data->attribute_offsets[slot]
                        : sizeof(MVMObject) + repr_data->attribute_offsets[slot];
                    ins->operands[3].lit_i16 = MVM_spesh_add_spesh_slot(tc, g,
                        (MVMCollectable *)av_value);
                }
                else {
                    if (opcode == MVM_OP_getattrs_o)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    if (mixin) {
                        ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_o);
                        ins->operands[2].lit_i16 = repr_data->attribute_offsets[slot];
                    }
                    else {
                        ins->info = MVM_op_get_op(MVM_OP_sp_get_o);
                        ins->operands[2].lit_i16 = sizeof(MVMObject) +
                            repr_data->attribute_offsets[slot];
                    }
                }
            }
        }
        break;
    }
    case MVM_OP_getattr_i:
    case MVM_OP_getattrs_i: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[2]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[3], opcode == MVM_OP_getattrs_i);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6int &&
                        (flat_ss->bits == 64 || flat_ss->bits == 32)) {
                    if (opcode == MVM_OP_getattrs_i)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    ins->info = MVM_op_get_op(
                            flat_ss->bits == 64 ? MVM_OP_sp_p6oget_i
                                                : MVM_OP_sp_p6oget_i32
                            );
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[slot];
                }
            }
        }
        break;
    }
    case MVM_OP_getattr_u:
    case MVM_OP_getattrs_u: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[2]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[3], opcode == MVM_OP_getattrs_u);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6int &&
                        (flat_ss->bits == 64 || flat_ss->bits == 32)) {
                    if (opcode == MVM_OP_getattrs_u)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    ins->info = MVM_op_get_op(
                            flat_ss->bits == 64 ? MVM_OP_sp_p6oget_u
                                                : MVM_OP_sp_p6oget_u32
                            );
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[slot];
                }
            }
        }
        break;
    }
    case MVM_OP_getattr_n:
    case MVM_OP_getattrs_n: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[2]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[3], opcode == MVM_OP_getattrs_n);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6num && flat_ss->bits == 64) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_getattrs_n)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_n);
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[slot];
                }
            }
        }
        break;
    }
    case MVM_OP_getattr_s:
    case MVM_OP_getattrs_s: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[2]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[3], opcode == MVM_OP_getattrs_s);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                if (flat_st->REPR->ID == MVM_REPR_ID_P6str) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_getattrs_s)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[3], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_s);
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[slot];
                }
            }
        }
        break;
    }
    case MVM_OP_bindattr_o:
    case MVM_OP_bindattrs_o: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[2], opcode == MVM_OP_bindattrs_o);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && !repr_data->flattened_stables[slot]) {
                MVMint8 mixin = st->is_mixin_type;
                add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                if (opcode == MVM_OP_bindattrs_o)
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                if (mixin) {
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6obind_o);
                    ins->operands[1].lit_i16 = repr_data->attribute_offsets[slot];
                }
                else {
                    ins->info = MVM_op_get_op(MVM_OP_sp_bind_o);
                    ins->operands[1].lit_i16 = sizeof(MVMObject) + repr_data->attribute_offsets[slot];
                }
                ins->operands[2] = ins->operands[3];
            }
        }
        break;
    }
    case MVM_OP_bindattr_i:
    case MVM_OP_bindattrs_i: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[2], opcode == MVM_OP_bindattrs_i);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6int &&
                        (flat_ss->bits == 64 || flat_ss->bits == 32)) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_bindattrs_i)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->info = MVM_op_get_op(
                            flat_ss->bits == 64 ? MVM_OP_sp_p6obind_i
                                                : MVM_OP_sp_p6obind_i32
                            );
                    ins->operands[1].lit_i16 = repr_data->attribute_offsets[slot];
                    ins->operands[2] = ins->operands[3];
                }
            }
        }
        break;
    }
    case MVM_OP_bindattr_u:
    case MVM_OP_bindattrs_u: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[2], opcode == MVM_OP_bindattrs_u);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6int &&
                        (flat_ss->bits == 64 || flat_ss->bits == 32)) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_bindattrs_u)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->info = MVM_op_get_op(
                            flat_ss->bits == 64 ? MVM_OP_sp_p6obind_u
                                                : MVM_OP_sp_p6obind_u32
                            );
                    ins->operands[1].lit_i16 = repr_data->attribute_offsets[slot];
                    ins->operands[2] = ins->operands[3];
                }
            }
        }
        break;
    }
    case MVM_OP_bindattr_n:
    case MVM_OP_bindattrs_n: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[2], opcode == MVM_OP_bindattrs_n);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                const MVMStorageSpec *flat_ss = flat_st->REPR->get_storage_spec(tc, flat_st);
                if (flat_st->REPR->ID == MVM_REPR_ID_P6num && flat_ss->bits == 64) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_bindattrs_n)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6obind_n);
                    ins->operands[1].lit_i16 = repr_data->attribute_offsets[slot];
                    ins->operands[2] = ins->operands[3];
                }
            }
        }
        break;
    }
    case MVM_OP_bindattr_s:
    case MVM_OP_bindattrs_s: {
        MVMSpeshFacts *obj_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
        MVMSpeshFacts *ch_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
        MVMString     *name     = spesh_attr_name(tc, g, ins->operands[2], opcode == MVM_OP_bindattrs_s);
        if (name && ch_facts->flags & MVM_SPESH_FACT_KNOWN_TYPE && ch_facts->type
            && obj_facts->flags & MVM_SPESH_FACT_CONCRETE) {
            MVMint64 slot = try_get_slot(tc, repr_data, ch_facts->type, name);
            if (slot >= 0 && repr_data->flattened_stables[slot]) {
                MVMSTable      *flat_st = repr_data->flattened_stables[slot];
                if (flat_st->REPR->ID == MVM_REPR_ID_P6str) {
                    add_slot_name_comment(tc, g, ins, name, ch_facts, st);
                    if (opcode == MVM_OP_bindattrs_s)
                        MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6obind_s);
                    ins->operands[1].lit_i16 = repr_data->attribute_offsets[slot];
                    ins->operands[2] = ins->operands[3];
                }
            }
        }
        break;
    }
    case MVM_OP_box_i:
        if (repr_data->num_attributes == 1 && repr_data->unbox_int_slot >= 0 &&
                !(st->mode_flags & MVM_FINALIZE_TYPE)) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_int_slot];
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6bigint) {
                MVMSpeshFacts *value_facts = MVM_spesh_get_facts(tc, g, ins->operands[1]);

                /* Turn into a sp_fastbox_bi[_ic] instruction. */
                MVMint32 int_cache_type_idx = MVM_intcache_type_index(tc, st->WHAT);
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                MVMSpeshOperand *orig_operands = ins->operands;
                ins->info = MVM_op_get_op(int_cache_type_idx < 0
                        ? MVM_OP_sp_fastbox_bi
                        : MVM_OP_sp_fastbox_bi_ic);
                ins->operands = MVM_spesh_alloc(tc, g, 6 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1].lit_i16 = st->size;
                ins->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                ins->operands[3].lit_i16 = sizeof(MVMObject) +
                    repr_data->attribute_offsets[repr_data->unbox_int_slot];
                ins->operands[4] = orig_operands[1];
                ins->operands[5].lit_i16 = (MVMint16)int_cache_type_idx;
                MVM_spesh_usages_delete_by_reg(tc, g, orig_operands[2], ins);
                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE | MVM_SPESH_FACT_KNOWN_BOX_SRC;
                tgt_facts->type = st->WHAT;

                MVM_spesh_graph_add_comment(tc, g, ins, "box_i into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                if (value_facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) {
                    MVM_spesh_graph_add_comment(tc, g, ins, "could have made literal");
                }
            }
        }
        break;
    case MVM_OP_box_u:
        if (repr_data->num_attributes == 1 && repr_data->unbox_uint_slot >= 0 &&
                !(st->mode_flags & MVM_FINALIZE_TYPE)) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_uint_slot];
            /* Unreachable through compose and the reader (R4): neither makes a P6bigint the uint box target. */
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6bigint) {
                MVMSpeshFacts *value_facts = MVM_spesh_get_facts(tc, g, ins->operands[1]);

                /* Turn into a sp_fastbox_bu[_ic] instruction, which reads
                 * the value as unsigned. */
                MVMint32 int_cache_type_idx = MVM_intcache_type_index(tc, st->WHAT);
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                MVMSpeshOperand *orig_operands = ins->operands;
                ins->info = MVM_op_get_op(int_cache_type_idx < 0
                        ? MVM_OP_sp_fastbox_bu
                        : MVM_OP_sp_fastbox_bu_ic);
                ins->operands = MVM_spesh_alloc(tc, g, 6 * sizeof(MVMSpeshOperand));
                ins->operands[0] = orig_operands[0];
                ins->operands[1].lit_i16 = st->size;
                ins->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                ins->operands[3].lit_i16 = sizeof(MVMObject) +
                    repr_data->attribute_offsets[repr_data->unbox_uint_slot];
                ins->operands[4] = orig_operands[1];
                ins->operands[5].lit_i16 = (MVMint16)int_cache_type_idx;
                MVM_spesh_usages_delete_by_reg(tc, g, orig_operands[2], ins);
                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE | MVM_SPESH_FACT_KNOWN_BOX_SRC;
                tgt_facts->type = st->WHAT;

                MVM_spesh_graph_add_comment(tc, g, ins, "box_u into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                if (value_facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) {
                    MVM_spesh_graph_add_comment(tc, g, ins, "could have made literal");
                }
            }
        }
        break;
    case MVM_OP_box_n:
        if (repr_data->num_attributes == 1 && repr_data->unbox_num_slot >= 0 &&
                !(st->mode_flags & MVM_FINALIZE_TYPE)) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_num_slot];
            /* sp_bind_n stores 64 bits: a num32 box target is left to box_n. */
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6num
                    && embedded_st->REPR->get_storage_spec(tc, embedded_st)->bits == 64) {
                /* Prepend a fastcreate instruction. */
                MVMSpeshIns *fastcreate = MVM_spesh_alloc(tc, g, sizeof(MVMSpeshIns));
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                fastcreate->info = MVM_op_get_op(MVM_OP_sp_fastcreate);
                fastcreate->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                fastcreate->operands[0] = ins->operands[0];
                tgt_facts->writer = fastcreate;
                fastcreate->operands[1].lit_i16 = st->size;
                fastcreate->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                MVM_spesh_manipulate_insert_ins(tc, bb, ins->prev, fastcreate);

                MVM_spesh_graph_add_comment(tc, g, fastcreate, "box_n into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE | MVM_SPESH_FACT_KNOWN_BOX_SRC;
                tgt_facts->type = st->WHAT;

                /* Change instruction to a bind. */
                MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                ins->info = MVM_op_get_op(MVM_OP_sp_bind_n);
                ins->operands[2] = ins->operands[1];
                ins->operands[1].lit_i16 = sizeof(MVMObject) +
                    repr_data->attribute_offsets[repr_data->unbox_num_slot];
                MVM_spesh_usages_add_by_reg(tc, g, ins->operands[0], ins);
            }
        }
        break;
    case MVM_OP_box_s:
        if (repr_data->num_attributes == 1 && repr_data->unbox_str_slot >= 0 &&
                !(st->mode_flags & MVM_FINALIZE_TYPE)) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_str_slot];
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6str) {
                MVMSpeshFacts *value_facts = MVM_spesh_get_facts(tc, g, ins->operands[1]);

                /* Prepend a fastcreate instruction. */
                MVMSpeshIns *fastcreate = MVM_spesh_alloc(tc, g, sizeof(MVMSpeshIns));
                MVMSpeshFacts *tgt_facts = MVM_spesh_get_facts(tc, g, ins->operands[0]);
                fastcreate->info = MVM_op_get_op(MVM_OP_sp_fastcreate);
                fastcreate->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                fastcreate->operands[0] = ins->operands[0];
                tgt_facts->writer = fastcreate;
                fastcreate->operands[1].lit_i16 = st->size;
                fastcreate->operands[2].lit_i16 = MVM_spesh_add_spesh_slot(tc, g, (MVMCollectable *)st);
                MVM_spesh_manipulate_insert_ins(tc, bb, ins->prev, fastcreate);

                MVM_spesh_graph_add_comment(tc, g, fastcreate, "box_s into a %s",
                        MVM_6model_get_stable_debug_name(tc, st));

                tgt_facts->flags |= MVM_SPESH_FACT_KNOWN_TYPE | MVM_SPESH_FACT_CONCRETE | MVM_SPESH_FACT_KNOWN_BOX_SRC;
                tgt_facts->type = st->WHAT;

                /* Change instruction to a bind. */
                MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[2], ins);
                ins->info = MVM_op_get_op(MVM_OP_sp_bind_s_nowb);
                ins->operands[2] = ins->operands[1];
                ins->operands[1].lit_i16 = sizeof(MVMObject) +
                    repr_data->attribute_offsets[repr_data->unbox_str_slot];
                MVM_spesh_usages_add_by_reg(tc, g, ins->operands[0], ins);

                if (value_facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) {
                    MVM_spesh_graph_add_comment(tc, g, ins, "would have known literal value");
                }
            }
        }
        break;
    case MVM_OP_unbox_i:
    case MVM_OP_decont_i:
        if (repr_data->unbox_int_slot >= 0) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_int_slot];
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6bigint) {
                MVMSpeshFacts *facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
                int have_value = 0;
                MVMint64 value;

                if ((facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) && IS_CONCRETE(facts->value.o)) {
                    /* Effectively this is the call chain for
                     * MVM_repr_get_int(tc, facts->value.o)
                     * inlined all the way to P6bigint.c:mp_get_int64
                     * We have to do this because that will throw for an out of
                     * range integer, whereas we need to handle that case here.
                     */
                    void * data = OBJECT_BODY(facts->value.o);
                    data = MVM_p6opaque_real_data(tc, data);
                    /* The body is read once (OB238). */
                    MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)((char *)data + repr_data->attribute_offsets[repr_data->unbox_int_slot]));
                    MVMP6bigintBody *body = &held_body;

                    if (MVM_BIGINT_IS_BIG(body)) {
                        mp_int *i = body->u.bigint;
                        const int bits = mp_count_bits(i);
                        if (bits <= 63) {
                            MVMuint64 res = mp_get_mag_u64(i);
                            value = MP_NEG == i->sign ? -res : res;
                            have_value = 1;
                        }
                        else if (bits == 64
                                 && MP_NEG == i->sign
                                 && mp_get_mag_u64(i) == 9223372036854775808ULL) {
                            value = -9223372036854775807ULL - 1;
                            have_value = 1;
                        }
                    }
                    else {
                        value = body->u.smallint.value;
                        have_value = 1;
                    }
                }

                if (have_value) {
                    MVMSpeshFacts *target_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
                    MVM_spesh_graph_add_comment(tc, g, ins, "unboxed literal to value %ld", value);
                    ins->info = MVM_op_get_op(MVM_OP_const_i64);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->operands[1].lit_i64 = value;
                    target_facts->flags |= MVM_SPESH_FACT_KNOWN_VALUE;
                    target_facts->value.i = value;
                }
                else if (facts->flags & MVM_SPESH_FACT_CONCRETE) {
                    MVMSpeshOperand *orig_operands = ins->operands;
                    MVM_spesh_graph_add_comment(tc, g, ins, "%s a %s",
                        ins->info->name, MVM_6model_get_stable_debug_name(tc, st));
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_bi);
                    ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                    ins->operands[0] = orig_operands[0];
                    ins->operands[1] = orig_operands[1];
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[repr_data->unbox_int_slot];
                }
            }
        }
        break;
    case MVM_OP_unbox_u:
    case MVM_OP_decont_u:
        if (repr_data->unbox_uint_slot >= 0) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_uint_slot];
            /* Unreachable through compose and the reader (R4): neither makes a P6bigint the uint box target. */
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6bigint) {
                /* The facts are marked used only where the instruction is
                 * rewritten on them: a declined rewrite keeps no guard. */
                MVMSpeshFacts *facts = MVM_spesh_get_facts(tc, g, ins->operands[1]);
                int have_value = 0;
                int known_negative_big = 0;
                MVMint64 value;

                if ((facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) && IS_CONCRETE(facts->value.o)) {
                    /* Effectively this is the call chain for
                     * MVM_repr_get_uint(tc, facts->value.o)
                     * inlined all the way to P6bigint.c:get_uint
                     * We have to do this because that will throw for an out of
                     * range integer, whereas we need to handle that case here.
                     * As get_uint, a small negative value wraps (its register
                     * holds the same bits) and a big negative one is refused:
                     * the instruction is left as it is, to throw when it runs.
                     */
                    void * data = OBJECT_BODY(facts->value.o);
                    data = MVM_p6opaque_real_data(tc, data);
                    /* The body is read once (OB238). */
                    MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)((char *)data + repr_data->attribute_offsets[repr_data->unbox_uint_slot]));
                    MVMP6bigintBody *body = &held_body;

                    if (MVM_BIGINT_IS_BIG(body)) {
                        mp_int *i = body->u.bigint;
                        const int bits = mp_count_bits(i);
                        if (MP_NEG == i->sign) {
                            known_negative_big = 1;
                        }
                        else if (bits <= 64) {
                            value = mp_get_mag_u64(i);
                            have_value = 1;
                        }
                    }
                    else {
                        value = body->u.smallint.value;
                        have_value = 1;
                    }
                }

                if (known_negative_big) {
                    /* Left to the interpreter's unbox, which refuses it. */
                }
                else if (have_value) {
                    MVMSpeshFacts *target_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
                    MVM_spesh_use_facts(tc, g, facts);
                    MVM_spesh_graph_add_comment(tc, g, ins, "unboxed literal to value %ld", value);
                    ins->info = MVM_op_get_op(MVM_OP_const_i64);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->operands[1].lit_i64 = value;
                    target_facts->flags |= MVM_SPESH_FACT_KNOWN_VALUE;
                    target_facts->value.i = value;
                }
                else if (facts->flags & MVM_SPESH_FACT_CONCRETE) {
                    MVMSpeshOperand *orig_operands = ins->operands;
                    MVM_spesh_use_facts(tc, g, facts);
                    MVM_spesh_graph_add_comment(tc, g, ins, "%s a %s",
                        ins->info->name, MVM_6model_get_stable_debug_name(tc, st));
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_bu);
                    ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                    ins->operands[0] = orig_operands[0];
                    ins->operands[1] = orig_operands[1];
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[repr_data->unbox_uint_slot];
                }
            }
        }
        break;
    case MVM_OP_unbox_n:
    case MVM_OP_decont_n:
        if (repr_data->unbox_num_slot >= 0) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_num_slot];
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6num) {
                MVMSpeshFacts *facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
                if ((facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) && IS_CONCRETE(facts->value.o)) {
                    MVMnum64 result = MVM_repr_get_num(tc, facts->value.o);
                    MVMSpeshFacts *target_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
                    MVM_spesh_graph_add_comment(tc, g, ins, "unboxed literal to value %f", result);
                    ins->info = MVM_op_get_op(MVM_OP_const_n64);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->operands[1].lit_n64 = result;
                    target_facts->flags |= MVM_SPESH_FACT_KNOWN_VALUE;
                    target_facts->value.n = result;
                }
                else if ((facts->flags & MVM_SPESH_FACT_CONCRETE)
                        && embedded_st->REPR->get_storage_spec(tc, embedded_st)->bits == 64) {
                    /* sp_p6oget_n reads 64 bits: a num32 box target is left
                     * to the unbox (a known value is folded above through
                     * MVM_repr_get_num, which reads it at its width). */
                    MVMSpeshOperand *orig_operands = ins->operands;
                    MVM_spesh_graph_add_comment(tc, g, ins, "%s a %s",
                        ins->info->name, MVM_6model_get_stable_debug_name(tc, st));
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_n);
                    ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                    ins->operands[0] = orig_operands[0];
                    ins->operands[1] = orig_operands[1];
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[repr_data->unbox_num_slot];
                }
            }
        }
        break;
    case MVM_OP_unbox_s:
    case MVM_OP_decont_s:
        if (repr_data->unbox_str_slot >= 0) {
            MVMSTable *embedded_st = repr_data->flattened_stables[repr_data->unbox_str_slot];
            if (embedded_st->REPR->ID == MVM_REPR_ID_P6str) {
                MVMSpeshFacts *facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[1]);
                if ((facts->flags & MVM_SPESH_FACT_KNOWN_VALUE) && IS_CONCRETE(facts->value.o)) {
                    MVMString *result = MVM_repr_get_str(tc, facts->value.o);
                    MVMSpeshFacts *target_facts = MVM_spesh_get_and_use_facts(tc, g, ins->operands[0]);
                    MVM_spesh_graph_add_comment(tc, g, ins, "unboxed literal string", result);
                    ins->info = MVM_op_get_op(MVM_OP_sp_getspeshslot);
                    MVM_spesh_usages_delete_by_reg(tc, g, ins->operands[1], ins);
                    ins->operands[1].lit_i16 = MVM_spesh_add_spesh_slot_try_reuse(tc, g, (MVMCollectable *)result);
                    target_facts->flags |= MVM_SPESH_FACT_KNOWN_VALUE;
                    target_facts->value.s = result;
                }
                else if (facts->flags & MVM_SPESH_FACT_CONCRETE) {
                    MVMSpeshOperand *orig_operands = ins->operands;
                    MVM_spesh_graph_add_comment(tc, g, ins, "%s a %s",
                        ins->info->name, MVM_6model_get_stable_debug_name(tc, st));
                    ins->info = MVM_op_get_op(MVM_OP_sp_p6oget_s);
                    ins->operands = MVM_spesh_alloc(tc, g, 3 * sizeof(MVMSpeshOperand));
                    ins->operands[0] = orig_operands[0];
                    ins->operands[1] = orig_operands[1];
                    ins->operands[2].lit_i16 = repr_data->attribute_offsets[repr_data->unbox_str_slot];
                }
            }
        }
        break;
    default:
        MVM_spesh_graph_add_comment(tc, g, ins, "reprop %s unsupported in P6Opaque %s",
                ins->info->name,
                MVM_6model_get_stable_debug_name(tc, st));
    }
}

/* Initializes the representation. */
const MVMREPROps * MVMP6opaque_initialize(MVMThreadContext *tc) {
    return &P6opaque_this_repr;
}

static const MVMREPROps P6opaque_this_repr = {
    type_object_for,
    allocate,
    initialize,
    copy_to,
    {
        get_attribute,
        bind_attribute,
        hint_for,
        is_attribute_initialized,
        attribute_as_atomic
    },    /* attr_funcs */
    {
        set_int,
        get_int,
        set_num,
        get_num,
        set_str,
        get_str,
        set_uint,
        get_uint,
        get_boxed_ref
    },    /* box_funcs */
    {
        at_pos,
        bind_pos,
        set_elems,
        push,
        pop,
        unshift,
        shift,
        oslice,
        osplice,
        MVM_REPR_DEFAULT_AT_POS_MULTIDIM_NO_MULTIDIM,
        MVM_REPR_DEFAULT_BIND_POS_MULTIDIM_NO_MULTIDIM,
        MVM_REPR_DEFAULT_DIMENSIONS_NO_MULTIDIM,
        MVM_REPR_DEFAULT_SET_DIMENSIONS_NO_MULTIDIM,
        MVM_REPR_DEFAULT_GET_ELEM_STORAGE_SPEC,
        MVM_REPR_DEFAULT_POS_AS_ATOMIC,
        MVM_REPR_DEFAULT_POS_AS_ATOMIC_MULTIDIM,
        MVM_REPR_DEFAULT_POS_WRITE_BUF,
        MVM_REPR_DEFAULT_POS_READ_BUF,
    },    /* pos_funcs */
    {
        at_key,
        bind_key,
        exists_key,
        delete_key,
        NULL
    },    /* ass_funcs */
    elems,
    get_storage_spec,
    change_type,
    serialize,
    deserialize, /* deserialize */
    serialize_repr_data,
    deserialize_repr_data,
    deserialize_stable_size,
    gc_mark,
    gc_free,
    NULL, /* gc_cleanup */
    gc_mark_repr_data,
    gc_free_repr_data,
    compose,
    spesh,
    "P6opaque", /* name */
    MVM_REPR_ID_P6opaque,
    NULL, /* unmanaged_size */
    NULL, /* describe_refs */
};

/* The REPR data of a type that is asked for the offset of an attribute. The
 * type is whatever the caller was given (the configurer of a container spec
 * asks for the type that setcontspec names), so it may be of another
 * representation, whose REPR data is not P6opaque's, or not composed yet. */
static MVMP6opaqueREPRData * repr_data_for_attr_offset(MVMThreadContext *tc, MVMObject *type) {
    MVMSTable *st = STABLE(type);
    if (st->REPR->ID != MVM_REPR_ID_P6opaque)
        MVM_exception_throw_adhoc(tc,
            "P6opaque: cannot get the offset of an attribute of %s, a type of the representation %s",
            MVM_6model_get_stable_debug_name(tc, st), st->REPR->name);
    if (!st->REPR_data)
        MVM_exception_throw_adhoc(tc,
            "P6opaque: must compose %s before asking for the offset of an attribute",
            MVM_6model_get_stable_debug_name(tc, st));
    return (MVMP6opaqueREPRData *)st->REPR_data;
}

/* Get the pointer offset of an attribute. Used for optimizing access to it on
 * precisely known types. */
size_t MVM_p6opaque_attr_offset(MVMThreadContext *tc, MVMObject *type,
                                MVMObject *class_handle, MVMString *name) {
    MVMP6opaqueREPRData *repr_data = repr_data_for_attr_offset(tc, type);
    MVMint64 slot = try_get_slot(tc, repr_data, class_handle, name);
    if (slot < 0)
        no_such_attribute(tc, "get the offset of", class_handle, name, type->st);
    return repr_data->attribute_offsets[slot];
}

/* A dispatcher reads a tracked attribute as 64 bits (the dispatch program's
 * attribute loads and the specialiser's translation of them), so a native
 * attribute narrower than that is refused rather than read with the bytes
 * after it. */
MVM_NO_RETURN static void narrow_tracked_attribute(MVMThreadContext *tc, MVMString *name, MVMint16 bits) MVM_NO_RETURN_ATTRIBUTE;
MVM_NO_RETURN static void narrow_tracked_attribute(MVMThreadContext *tc, MVMString *name, MVMint16 bits) {
    char *c_name = MVM_string_utf8_encode_C_string(tc, name);
    char *waste[] = { c_name, NULL };
    MVM_exception_throw_adhoc_free(tc, waste,
        "Cannot use dispatcher-track-attr on a native attribute narrower than 64 bits (attribute %s is %d bits)",
        c_name, (int)bits);
}

/* Get the pointer offset of an attribute along with the kind of arg type it
 * is. Only valid on attribute types that can be passed as arguments. */
void MVM_p6opaque_attr_offset_and_arg_type(MVMThreadContext *tc, MVMObject *type,
        MVMObject *class_handle, MVMString *name, size_t *offset_out, MVMCallsiteFlags *type_out) {
    MVMP6opaqueREPRData *repr_data = repr_data_for_attr_offset(tc, type);
    MVMint64 slot = try_get_slot(tc, repr_data, class_handle, name);
    if (slot < 0)
        no_such_attribute(tc, "get a value", class_handle, name, type->st);
    *offset_out = repr_data->attribute_offsets[slot];
    MVMSTable *flattened = repr_data->flattened_stables[slot];
    if (flattened == NULL) {
        *type_out = MVM_CALLSITE_ARG_OBJ;
    }
    else if (flattened->REPR->ID == MVM_REPR_ID_P6int) {
        MVMP6intREPRData *int_repr_data = (MVMP6intREPRData *)flattened->REPR_data;
        if (int_repr_data->bits != 64)
            narrow_tracked_attribute(tc, name, int_repr_data->bits);
        *type_out = int_repr_data->storage_spec.boxed_primitive == MVM_STORAGE_SPEC_BP_INT ? MVM_CALLSITE_ARG_INT : MVM_CALLSITE_ARG_UINT;
    }
    else if (flattened->REPR->ID == MVM_REPR_ID_P6num) {
        MVMP6numREPRData *num_repr_data = (MVMP6numREPRData *)flattened->REPR_data;
        if (num_repr_data->bits != 64)
            narrow_tracked_attribute(tc, name, num_repr_data->bits);
        *type_out = MVM_CALLSITE_ARG_NUM;
    }
    else if (flattened->REPR->ID == MVM_REPR_ID_P6str) {
        *type_out = MVM_CALLSITE_ARG_STR;
    }
    else {
        MVM_exception_throw_adhoc(tc, "Cannot use this kind of attribute like an argument");
    }
}

/* Whether boxing a native of the register kind into an object of this type
 * and unboxing it again gives back every value: the attribute the box goes
 * into is a big integer (for an int or a uint) or a native of 64 bits. The
 * specialiser removes a box/unbox pair only then (OB29). */
MVMint32 MVM_p6opaque_box_keeps_value(MVMThreadContext *tc, MVMSTable *st, MVMuint16 kind) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    MVMint16 slot;
    MVMSTable *flattened;
    if (!repr_data)
        return 0;
    switch (kind) {
        case MVM_reg_int64:
            slot = repr_data->unbox_int_slot;
            break;
        case MVM_reg_uint64:
            slot = repr_data->unbox_uint_slot >= 0
                ? repr_data->unbox_uint_slot
                : repr_data->unbox_int_slot;
            break;
        case MVM_reg_num64:
            slot = repr_data->unbox_num_slot;
            break;
        default:
            return 0;
    }
    if (slot < 0)
        return 0;
    flattened = repr_data->flattened_stables[slot];
    if (!flattened)
        return 0;
    switch (flattened->REPR->ID) {
        case MVM_REPR_ID_P6bigint:
            return kind == MVM_reg_int64 || kind == MVM_reg_uint64;
        case MVM_REPR_ID_P6int:
            return kind != MVM_reg_num64
                && ((MVMP6intREPRData *)flattened->REPR_data)->bits == 64;
        case MVM_REPR_ID_P6num:
            return kind == MVM_reg_num64
                && ((MVMP6numREPRData *)flattened->REPR_data)->bits == 64;
        default:
            return 0;
    }
}

/* Find the offset into the object of a bigint attribute. */
MVMuint16 MVM_p6opaque_get_bigint_offset(MVMThreadContext *tc, MVMSTable *st) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)st->REPR_data;
    /* A type that is not composed has no big-integer attribute. */
    if (!repr_data)
        return 0;
    if (repr_data->unbox_slots) {
        MVMuint16 slot = repr_data->unbox_slots[MVM_REPR_ID_P6bigint];
        if (slot != MVM_P6OPAQUE_NO_UNBOX_SLOT)
            return sizeof(MVMObject) + repr_data->attribute_offsets[slot];
    }
    return 0;
}

/* Gets the attribute index given we know the slot offset. */
MVMuint32 MVM_p6opaque_offset_to_attr_idx(MVMThreadContext *tc, MVMObject *type, size_t offset) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)type->st->REPR_data;
    MVMuint32 i;
    for (i = 0; i < repr_data->num_attributes; i++)
        if (repr_data->attribute_offsets[i] == offset)
            return i;
    MVM_oops(tc, "P6opaque: slot offset not found");
}

#ifdef DEBUG_HELPERS
/* This is meant to be called in a debugging session and not used anywhere else.
 * Please don't delete. */
MVM_VECTOR_DECL(MVMObject*, dump_p6opaque_seen);
static void dump_p6opaque(MVMThreadContext *tc, MVMObject *obj, int nested) {
    MVMP6opaqueREPRData *repr_data = (MVMP6opaqueREPRData *)STABLE(obj)->REPR_data;
    MVM_VECTOR_PUSH(dump_p6opaque_seen, obj);
    if (repr_data) {
        /* 32 bits: a type may have 32,768 attributes, which 16 signed bits
         * do not count. */
        MVMuint32 const num_attributes = repr_data->num_attributes;
        MVMuint32 cur_attribute = 0;
        MVMP6opaqueNameMap * const name_to_index_mapping = repr_data->name_to_index_mapping;
        MVMP6opaqueBody *data;
        if (!IS_CONCRETE(obj)) {
            fprintf(stderr, "(%s", MVM_6model_get_debug_name(tc, obj));
            fprintf(stderr, nested ? ")" : ")\n");
            return;
        }
        /* Read for a concrete object only: a type object has no body. */
        data = MVM_p6opaque_real_data(tc, OBJECT_BODY(obj));
        fprintf(stderr, "%s.new(", MVM_6model_get_debug_name(tc, obj));
        if (name_to_index_mapping != NULL) {
            MVMP6opaqueNameMap *cur_map_entry = name_to_index_mapping;

            while (cur_map_entry->class_key != NULL) {
                MVMuint32 i;
                MVMint64 slot;
                if (cur_map_entry->num_attrs > 0) {
                    fprintf(stderr, "#`(from %s) ", MVM_6model_get_stable_debug_name(tc, cur_map_entry->class_key->st));
                }
                for (i = 0; i < cur_map_entry->num_attrs; i++) {
                    char * name = MVM_string_utf8_encode_C_string(tc, cur_map_entry->names[i]);
                    fprintf(stderr, "%s", name);
                    MVM_free(name);

                    slot = cur_map_entry->slots[i];
                    if (slot >= 0) {
                        MVMuint16 const offset = repr_data->attribute_offsets[slot];
                        MVMSTable * const attr_st = repr_data->flattened_stables[slot];
                        if (attr_st == NULL) {
                            MVMObject *value = get_obj_at_offset(data, offset);
                            if (value != NULL && REPR(value)->ID == MVM_REPR_ID_P6opaque) {
                                fprintf(stderr, "=");
                                size_t i = 0;
                                int recurse = 1;
                                for (; i < MVM_VECTOR_ELEMS(dump_p6opaque_seen); i++)
                                    if (dump_p6opaque_seen[i] == value)
                                        recurse = 0;
                                if (recurse)
                                    dump_p6opaque(tc, value, 1);
                                else
                                    fprintf(stderr, "<already seen>");
                            }
                            else if (value != NULL && REPR(value)->ID == MVM_REPR_ID_MVMCode
                                    && IS_CONCRETE(value) && ((MVMCode *)value)->body.sf != NULL) {
                                /* A code object with a static frame. A type object of the
                                 * code REPR has no body to read a frame from, and a code
                                 * object that was only allocated has no frame: both are
                                 * printed by the arm below, as an object of any other REPR. */
                                MVMCode *code = (MVMCode*)value;
                                MVMStaticFrame *sf = code->body.sf;
                                /* The encoded names are the caller's to free. */
                                char *code_name   = code->body.name ? MVM_string_utf8_maybe_encode_C_string(tc, code->body.name) : NULL;
                                char *frame_name  = sf->body.name   ? MVM_string_utf8_maybe_encode_C_string(tc, sf->body.name)   : NULL;
                                char *frame_cuuid = sf->body.cuuid  ? MVM_string_utf8_maybe_encode_C_string(tc, sf->body.cuuid)  : NULL;
                                fprintf(
                                    stderr,
                                    "=%p %s (%s/cuuid %s)",
                                    code,
                                    code_name   ? code_name   : "<null>",
                                    frame_name  ? frame_name  : "<null>",
                                    frame_cuuid ? frame_cuuid : "<null>"
                                );
                                MVM_free(code_name);
                                MVM_free(frame_name);
                                MVM_free(frame_cuuid);
                            }
                            else if (value != NULL) {
                                fprintf(stderr, "=%s (%s) %p", value->st->REPR->name, value->st->debug_name, value);
                            }
                        }
                        else {
                            if (attr_st->REPR->ID == MVM_REPR_ID_P6str) {
                                MVMString *str = (MVMString *)get_obj_at_offset(data, offset);
                                char * const c_str = str ? MVM_string_utf8_encode_C_string(tc, str) : "<null>";
                                unsigned long orig_len = strlen(c_str);
                                if (orig_len > 256) {
                                    c_str[256] = 0;
                                    fprintf(stderr, "='%s'(...%lu bytes)", c_str, orig_len);
                                }
                                else {
                                    fprintf(stderr, "='%s'", c_str);
                                }
                                if (str)
                                    MVM_free(c_str);
                            }
                            else if (attr_st->REPR->ID == MVM_REPR_ID_P6int) {
                                /* An unsigned type's value is read and printed as unsigned:
                                 * get_int takes the attribute's bits as signed, so that an
                                 * unsigned byte of 200 came out as -56. */
                                const MVMStorageSpec *spec = attr_st->REPR->get_storage_spec(tc, attr_st);
                                if (spec->is_unsigned) {
                                    MVMuint64 val = attr_st->REPR->box_funcs.get_uint(tc, attr_st, obj, (char *)data + offset);
                                    fprintf(stderr, "=%"PRIu64, val);
                                }
                                else {
                                    MVMint64 val = attr_st->REPR->box_funcs.get_int(tc, attr_st, obj, (char *)data + offset);
                                    fprintf(stderr, "=%"PRIi64, val);
                                }
                            }
                            else if (attr_st->REPR->ID == MVM_REPR_ID_P6bigint) {
                                /* The body is read once (OB238). */
                                MVMP6bigintBody held_body = MVM_p6bigint_body_load((MVMP6bigintBody *)((char *)data + offset));
                                MVMP6bigintBody *body = &held_body;
                                if (MVM_BIGINT_IS_BIG(body)) {
                                    mp_int *i = body->u.bigint;
                                    const int bits = mp_count_bits(i);
                                    /* With hexadecimal digits eight bits translates to 2 characters.
                                     * Not exactly sure why 4 extra seems to be the right magic number,
                                     * but anything shorter still overflowed. */
                                    /* This puts a - in between 0x and the number, but this is just a
                                     * debug helper, so does it really matter? */
                                    char *str = MVM_calloc(1, bits / 4 + 4);
                                    mp_err err = mp_to_radix(i, str, bits / 4 + 3, NULL, 16);
                                    if (err != MP_OKAY)
                                        fprintf(stderr, "Error getting the string representation of a big integer: %s", mp_error_to_string(err));
                                    else
                                        fprintf(stderr, "=0x%s", str);
                                    MVM_free(str);
                                }
                                else {
                                    fprintf(stderr, "=%"PRIi32" (small)", body->u.smallint.value);
                                }
                            }
                            else {
                                fprintf(stderr, "[%d]=%s", repr_data->attribute_offsets[slot], MVM_6model_get_stable_debug_name(tc, attr_st));
                            }
                            /*MVMString * const s = attr_st->REPR->box_funcs.get_str(tc, attr_st, obj, (char *)data + offset);*/
                            /*char * const str = MVM_string_utf8_encode_C_string(tc, s);*/
                            /*fprintf(stderr, "='%s'", str);*/
                            /*MVM_free(str);*/
                        }
                    }
                    if (++cur_attribute < num_attributes)
                        fprintf(stderr, ", ");
                }
                cur_map_entry++;
            }
        }
        fprintf(stderr, nested ? ")" : ")\n");
    }
    else {
        fprintf(stderr, "%s%s", MVM_6model_get_debug_name(tc, obj), nested ? "" : "\n");
    }
}

void MVM_dump_p6opaque(MVMThreadContext *tc, MVMObject *obj) {
    MVM_VECTOR_INIT(dump_p6opaque_seen, 8);
    dump_p6opaque(tc, obj, 0);
    MVM_VECTOR_DESTROY(dump_p6opaque_seen);
}
#endif
