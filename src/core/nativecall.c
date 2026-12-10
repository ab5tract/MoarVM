#include "moar.h"
#ifndef _WIN32
#include <dlfcn.h>
#endif
#include <platform/time.h>

/* Grabs a NativeCall body. */
MVMNativeCallBody * MVM_nativecall_get_nc_body(MVMThreadContext *tc, MVMObject *obj) {
    if (REPR(obj)->ID == MVM_REPR_ID_MVMNativeCall)
        return (MVMNativeCallBody *)OBJECT_BODY(obj);
    else
        return (MVMNativeCallBody *)REPR(obj)->box_funcs.get_boxed_ref(tc,
            STABLE(obj), obj, OBJECT_BODY(obj), MVM_REPR_ID_MVMNativeCall);
}

/* Gets the flag for whether to free a string after a call or not. */
static MVMint16 get_str_free_flag(MVMThreadContext *tc, MVMObject *info) {
    MVMString *flag = tc->instance->str_consts.free_str;
    if (MVM_repr_exists_key(tc, info, flag))
        if (!MVM_repr_get_int(tc, MVM_repr_at_key_o(tc, info, flag)))
            return MVM_NATIVECALL_ARG_NO_FREE_STR;
    return MVM_NATIVECALL_ARG_FREE_STR;
}

/* Gets the flag for whether an arg is rw or not. */
static MVMint16 get_rw_flag(MVMThreadContext *tc, MVMObject *info) {
    MVMString *flag = tc->instance->str_consts.rw;
    if (MVM_repr_exists_key(tc, info, flag)) {
        if (MVM_repr_get_int(tc, MVM_repr_at_key_o(tc, info, flag)))
            return MVM_NATIVECALL_ARG_RW;
    }
    return MVM_NATIVECALL_ARG_NO_RW;
}

/* Gets the flag for whether an arg is rw or not. */
static MVMint16 get_refresh_flag(MVMThreadContext *tc, MVMObject *info) {
    MVMString *typeobj_str = tc->instance->str_consts.typeobj;
    if (MVM_repr_exists_key(tc, info, typeobj_str)) {
        MVMObject *typeobj = MVM_repr_at_key_o(tc, info, typeobj_str);

        if (REPR(typeobj)->ID == MVM_REPR_ID_MVMCArray) {
            MVMCArrayREPRData  *repr_data = (MVMCArrayREPRData *)STABLE(typeobj)->REPR_data;

            /* No need to refresh numbers. They're stored directly in the array. */
            if (repr_data->elem_kind == MVM_CARRAY_ELEM_KIND_NUMERIC)
                return MVM_NATIVECALL_ARG_NO_REFRESH;

            return MVM_NATIVECALL_ARG_REFRESH;
        }
    }

    /* We don't know, so fail safe by assuming we have to refresh */
    return MVM_NATIVECALL_ARG_REFRESH;
}

/* Takes a hash describing a type hands back an argument type code. */
MVMint16 MVM_nativecall_get_arg_type(MVMThreadContext *tc, MVMObject *info, MVMint16 is_return) {
    MVMString *typename = MVM_repr_get_str(tc, MVM_repr_at_key_o(tc, info,
        tc->instance->str_consts.type));
    char *ctypename = MVM_string_utf8_encode_C_string(tc, typename);
    MVMint16 result;
    if (strcmp(ctypename, "void") == 0) {
        if (!is_return) {
            MVM_free(ctypename);
            MVM_exception_throw_adhoc(tc,
                "Cannot use 'void' type except for on native call return values");
        }
        result = MVM_NATIVECALL_ARG_VOID;
    }
    else if (strcmp(ctypename, "char") == 0)
        result = MVM_NATIVECALL_ARG_CHAR | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "short") == 0)
        result = MVM_NATIVECALL_ARG_SHORT | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "int") == 0)
        result = MVM_NATIVECALL_ARG_INT | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "long") == 0)
        result = MVM_NATIVECALL_ARG_LONG | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "longlong") == 0)
        result = MVM_NATIVECALL_ARG_LONGLONG | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "uchar") == 0)
        result = MVM_NATIVECALL_ARG_UCHAR | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "ushort") == 0)
        result = MVM_NATIVECALL_ARG_USHORT | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "uint") == 0)
        result = MVM_NATIVECALL_ARG_UINT | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "ulong") == 0)
        result = MVM_NATIVECALL_ARG_ULONG | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "ulonglong") == 0)
        result = MVM_NATIVECALL_ARG_ULONGLONG | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "float") == 0)
        result = MVM_NATIVECALL_ARG_FLOAT | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "double") == 0)
        result = MVM_NATIVECALL_ARG_DOUBLE | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "asciistr") == 0)
        result = MVM_NATIVECALL_ARG_ASCIISTR | get_str_free_flag(tc, info);
    else if (strcmp(ctypename, "utf8str") == 0)
        result = MVM_NATIVECALL_ARG_UTF8STR | get_str_free_flag(tc, info);
    else if (strcmp(ctypename, "utf16str") == 0)
        result = MVM_NATIVECALL_ARG_UTF16STR | get_str_free_flag(tc, info);
    else if (strcmp(ctypename, "cstruct") == 0)
        result = MVM_NATIVECALL_ARG_CSTRUCT;
    else if (strcmp(ctypename, "cppstruct") == 0)
        result = MVM_NATIVECALL_ARG_CPPSTRUCT;
    else if (strcmp(ctypename, "cpointer") == 0)
        result = MVM_NATIVECALL_ARG_CPOINTER | get_rw_flag(tc, info);
    else if (strcmp(ctypename, "carray") == 0)
        result = MVM_NATIVECALL_ARG_CARRAY | get_refresh_flag(tc, info);
    else if (strcmp(ctypename, "cunion") == 0)
        result = MVM_NATIVECALL_ARG_CUNION;
    else if (strcmp(ctypename, "vmarray") == 0)
        result = MVM_NATIVECALL_ARG_VMARRAY;
    else if (strcmp(ctypename, "callback") == 0)
        result = MVM_NATIVECALL_ARG_CALLBACK;
    else {
        char *waste[] = { ctypename, NULL };
        MVM_exception_throw_adhoc_free(tc, waste, "Unknown type '%s' used for native call", ctypename);
    }
    MVM_free(ctypename);
    return result;
}

MVMint16 determine_type_from_arg(MVMThreadContext *tc, MVMArgs args, MVMint16 pos, unsigned int interval_id) {
    if (args.callsite->arg_flags[pos + 1] & MVM_CALLSITE_ARG_OBJ) {
        MVMObject *value = args.source[args.map[pos + 1]].o;
        if (!value) {
            MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
            MVM_exception_throw_adhoc(tc, "Internal error: missing object for argument %d in MVM_nativecall_dispatch",
                pos);
        }
        else if (!IS_CONCRETE(value)) {
            MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
            MVM_exception_throw_adhoc(tc, "Type object for argument %d is not allowed", pos);
        }
        switch (REPR(value)->ID) {
            case MVM_REPR_ID_P6int:
                if (MVMP6int_is_unsigned(STABLE(value))) {
                    return MVM_NATIVECALL_ARG_ULONG;
                }
                else {
                    return MVM_NATIVECALL_ARG_LONG;
                }
            case MVM_REPR_ID_P6num:
                return MVM_NATIVECALL_ARG_DOUBLE;
            case MVM_REPR_ID_P6str:
                return MVM_NATIVECALL_ARG_UTF8STR;

            case MVM_REPR_ID_NativeRef:
                ; // Need that semicolon to not trip up the compiler which
                  // doesn't like declarations after switch labels.
                MVMNativeRefREPRData *repr_data = (MVMNativeRefREPRData *)STABLE(value)->REPR_data;
                switch (repr_data->primitive_type) {
                    case MVM_STORAGE_SPEC_BP_INT8:
                    case MVM_STORAGE_SPEC_BP_INT16:
                    case MVM_STORAGE_SPEC_BP_INT32:
                    case MVM_STORAGE_SPEC_BP_INT:
                        return MVM_NATIVECALL_ARG_LONG;
                    case MVM_STORAGE_SPEC_BP_UINT8:
                    case MVM_STORAGE_SPEC_BP_UINT16:
                    case MVM_STORAGE_SPEC_BP_UINT32:
                    case MVM_STORAGE_SPEC_BP_UINT64:
                        return MVM_NATIVECALL_ARG_ULONG;
                    case MVM_STORAGE_SPEC_BP_NUM:
                        return MVM_NATIVECALL_ARG_DOUBLE;
                    case MVM_STORAGE_SPEC_BP_STR:
                        return MVM_NATIVECALL_ARG_UTF8STR;
                    default:
                        MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
                        MVM_exception_throw_adhoc(tc, "Internal error: unexpected storage spec %d "
                            " processing argument %d in MVM_nativecall_dispatch",
                            repr_data->primitive_type, pos);
                        break;
                }
            case MVM_REPR_ID_P6opaque:
                MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
                MVM_exception_throw_adhoc(tc, "Incompatible high level Raku object seen when processing argument %d",
                    pos);
                break;

            case MVM_REPR_ID_MVMCArray:
                return MVM_NATIVECALL_ARG_CARRAY;

            case MVM_REPR_ID_MVMCStruct:
                return MVM_NATIVECALL_ARG_CSTRUCT;

            case MVM_REPR_ID_MVMCUnion:
                return MVM_NATIVECALL_ARG_CUNION;

            case MVM_REPR_ID_MVMString:
            case MVM_REPR_ID_VMArray:
            case MVM_REPR_ID_MVMCode:
            case MVM_REPR_ID_MVMCPointer:
            case MVM_REPR_ID_MVMCStr:
            case MVM_REPR_ID_MVMNull:
            case MVM_REPR_ID_MVMCPPStruct:
                MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
                MVM_exception_throw_adhoc(tc, "Internal error: NYI REPR type %d "
                    " processing argument %d in MVM_nativecall_dispatch",
                    REPR(value)->ID, pos);
                break;
            default:
                MVM_telemetry_interval_stop(tc, interval_id, "nativecall dispatch failed");
                MVM_exception_throw_adhoc(tc, "Internal error: unexpected REPR type %d "
                    " processing argument %d in MVM_nativecall_dispatch",
                    REPR(value)->ID, pos);
                break;
        }
    }
    else if (args.callsite->arg_flags[pos + 1] & MVM_CALLSITE_ARG_INT) {
        return MVM_NATIVECALL_ARG_LONG;
    }
    else if (args.callsite->arg_flags[pos + 1] & MVM_CALLSITE_ARG_UINT) {
        return MVM_NATIVECALL_ARG_ULONG;
    }
    else if (args.callsite->arg_flags[pos + 1] & MVM_CALLSITE_ARG_NUM) {
        return MVM_NATIVECALL_ARG_DOUBLE;
    }
    else if (args.callsite->arg_flags[pos + 1] & MVM_CALLSITE_ARG_STR) {
        return MVM_NATIVECALL_ARG_UTF8STR;
    }
    else {
        MVM_telemetry_interval_stop(tc, interval_id, "nativecall invoke failed");
        MVM_exception_throw_adhoc(tc, "Internal error: unhandled dyncall argument flags %d "
            " processing argument %d in MVM_nativecall_dispatch",
            args.callsite->arg_flags[pos + 1], pos);
    }

    // Should never be reached.
    return 0;
}

void MVM_nativecall_fill_var_arg_types(MVMThreadContext *tc, MVMArgs args, MVMuint64 variadic_rw_bitfield, MVMint16 *arg_types, MVMint16 i, MVMint16 num_args, unsigned int interval_id) {
    for (; i < num_args; i++) {
        arg_types[i] = determine_type_from_arg(tc, args, i, interval_id);
        if (variadic_rw_bitfield & 1<<i)
            arg_types[i] |= MVM_NATIVECALL_ARG_RW_MASK;
    }
}

MVMObject * MVM_nativecall_make_int(MVMThreadContext *tc, MVMObject *type, MVMint64 value) {
    return type ? MVM_repr_box_int(tc, type, value) : NULL;
}

MVMObject * MVM_nativecall_make_uint(MVMThreadContext *tc, MVMObject *type, MVMuint64 value) {
    return type ? MVM_repr_box_int(tc, type, (MVMint64)value) : NULL;
}

MVMObject * MVM_nativecall_make_num(MVMThreadContext *tc, MVMObject *type, MVMnum64 value) {
    return type ? MVM_repr_box_num(tc, type, value) : NULL;
}

MVMObject * MVM_nativecall_make_str(MVMThreadContext *tc, MVMObject *type, MVMint16 ret_type, char *cstring) {
    MVMObject *result = type;
    if (cstring && type) {
        MVMString *value;

        MVM_gc_root_temp_push(tc, (MVMCollectable **)&type);

        switch (ret_type & MVM_NATIVECALL_ARG_TYPE_MASK) {
            case MVM_NATIVECALL_ARG_ASCIISTR:
                value = MVM_string_ascii_decode(tc, tc->instance->VMString, cstring, strlen(cstring));
                break;
            case MVM_NATIVECALL_ARG_UTF8STR:
                value = MVM_string_utf8_decode(tc, tc->instance->VMString, cstring, strlen(cstring));
                break;
            case MVM_NATIVECALL_ARG_UTF16STR:
                value = MVM_string_utf16_decode(tc, tc->instance->VMString, cstring, strlen(cstring));
                break;
            default:
                MVM_exception_throw_adhoc(tc, "Internal error: unhandled encoding");
        }

        MVM_gc_root_temp_pop(tc);
        result = MVM_repr_box_str(tc, type, value);
        if (ret_type & MVM_NATIVECALL_ARG_FREE_STR)
            MVM_free(cstring);
    }

    return result;
}

/* Constructs a boxed result using a CStruct REPR type. */
MVMObject * MVM_nativecall_make_cstruct(MVMThreadContext *tc, MVMObject *type, void *cstruct) {
    MVMObject *result = type;
    if (cstruct && type) {
        MVMCStructREPRData *repr_data = (MVMCStructREPRData *)STABLE(type)->REPR_data;
        if (REPR(type)->ID != MVM_REPR_ID_MVMCStruct)
            MVM_exception_throw_adhoc(tc,
                "Native call expected return type with CStruct representation, but got a %s (%s)", REPR(type)->name, MVM_6model_get_debug_name(tc, type));
        if (!repr_data)
            MVM_exception_throw_adhoc(tc, "CStruct: must compose %s before allocating",
                MVM_6model_get_debug_name(tc, type));
        result = REPR(type)->allocate(tc, STABLE(type));
        ((MVMCStruct *)result)->body.cstruct = cstruct;
        if (repr_data->num_child_objs)
            ((MVMCStruct *)result)->body.child_objs = MVM_calloc(repr_data->num_child_objs, sizeof(MVMObject *));
    }
    return result;
}

/* Constructs a boxed result using a CUnion REPR type. */
MVMObject * MVM_nativecall_make_cunion(MVMThreadContext *tc, MVMObject *type, void *cunion) {
    MVMObject *result = type;
    if (cunion && type) {
        MVMCUnionREPRData *repr_data = (MVMCUnionREPRData *)STABLE(type)->REPR_data;
        if (REPR(type)->ID != MVM_REPR_ID_MVMCUnion)
            MVM_exception_throw_adhoc(tc,
                "Native call expected return type with CUnion representation, but got a %s (%s)", REPR(type)->name, MVM_6model_get_debug_name(tc, type));
        if (!repr_data)
            MVM_exception_throw_adhoc(tc, "CUnion: must compose %s before allocating",
                MVM_6model_get_debug_name(tc, type));
        result = REPR(type)->allocate(tc, STABLE(type));
        ((MVMCUnion *)result)->body.cunion = cunion;
        if (repr_data->num_child_objs)
            ((MVMCUnion *)result)->body.child_objs = MVM_calloc(repr_data->num_child_objs, sizeof(MVMObject *));
    }
    return result;
}

MVMObject * MVM_nativecall_make_cppstruct(MVMThreadContext *tc, MVMObject *type, void *cppstruct) {
    MVMObject *result = type;
    if (cppstruct && type) {
        MVMCPPStructREPRData *repr_data = (MVMCPPStructREPRData *)STABLE(type)->REPR_data;
        if (REPR(type)->ID != MVM_REPR_ID_MVMCPPStruct)
            MVM_exception_throw_adhoc(tc,
                "Native call expected return type with CPPStruct representation, but got a %s (%s)", REPR(type)->name, MVM_6model_get_debug_name(tc, type));
        if (!repr_data)
            MVM_exception_throw_adhoc(tc, "CPPStruct: must compose %s before allocating",
                MVM_6model_get_debug_name(tc, type));
        result = REPR(type)->allocate(tc, STABLE(type));
        ((MVMCPPStruct *)result)->body.cppstruct = cppstruct;
        if (repr_data->num_child_objs)
            ((MVMCPPStruct *)result)->body.child_objs = MVM_calloc(repr_data->num_child_objs, sizeof(MVMObject *));
    }
    return result;
}

/* Constructs a boxed result using a CPointer REPR type. */
MVMObject * MVM_nativecall_make_cpointer(MVMThreadContext *tc, MVMObject *type, void *ptr) {
    MVMObject *result = type;
    if (ptr && type) {
        if (REPR(type)->ID != MVM_REPR_ID_MVMCPointer)
            MVM_exception_throw_adhoc(tc,
                "Native call expected return type with CPointer representation, but got a %s (%s)", REPR(type)->name, MVM_6model_get_debug_name(tc, type));
        result = REPR(type)->allocate(tc, STABLE(type));
        ((MVMCPointer *)result)->body.ptr = ptr;
    }
    return result;
}

/* Constructs a boxed result using a CArray REPR type. */
MVMObject * MVM_nativecall_make_carray(MVMThreadContext *tc, MVMObject *type, void *carray) {
    MVMObject *result = type;
    if (carray && type) {
        if (REPR(type)->ID != MVM_REPR_ID_MVMCArray)
            MVM_exception_throw_adhoc(tc,
                "Native call expected return type with CArray representation, but got a %s (%s)", REPR(type)->name, MVM_6model_get_debug_name(tc, type));
        if (!STABLE(type)->REPR_data)
            MVM_exception_throw_adhoc(tc, "CArray type must be composed before use");
        result = REPR(type)->allocate(tc, STABLE(type));
        ((MVMCArray *)result)->body.storage = carray;
    }
    return result;
}

signed char MVM_nativecall_unmarshal_char(MVMThreadContext *tc, MVMObject *value) {
    return (signed char)MVM_repr_get_int(tc, value);
}

signed short MVM_nativecall_unmarshal_short(MVMThreadContext *tc, MVMObject *value) {
    return (signed short)MVM_repr_get_int(tc, value);
}

signed int MVM_nativecall_unmarshal_int(MVMThreadContext *tc, MVMObject *value) {
    return (signed int)MVM_repr_get_int(tc, value);
}

signed long MVM_nativecall_unmarshal_long(MVMThreadContext *tc, MVMObject *value) {
    return (signed long)MVM_repr_get_int(tc, value);
}

signed long long MVM_nativecall_unmarshal_longlong(MVMThreadContext *tc, MVMObject *value) {
    return (signed long long)MVM_repr_get_int(tc, value);
}

unsigned char MVM_nativecall_unmarshal_uchar(MVMThreadContext *tc, MVMObject *value) {
    return (unsigned char)MVM_repr_get_int(tc, value);
}

unsigned short MVM_nativecall_unmarshal_ushort(MVMThreadContext *tc, MVMObject *value) {
    return (unsigned short)MVM_repr_get_int(tc, value);
}

unsigned int MVM_nativecall_unmarshal_uint(MVMThreadContext *tc, MVMObject *value) {
    return (unsigned int)MVM_repr_get_int(tc, value);
}

/* A 64-bit unsigned argument is read with the getter of the box's own
 * signedness: the signed getter sign-extends an unsigned box narrower than
 * 64 bits (a uint8 of 255 arrived as 2**64 - 1, OB34). The narrower
 * functions above need no such care: their cast cuts the extension off. */
static MVMuint64 unmarshal_unsigned_64(MVMThreadContext *tc, MVMObject *value) {
    if (IS_CONCRETE(value) && REPR(value)->get_storage_spec(tc, STABLE(value))->is_unsigned)
        return MVM_repr_get_uint(tc, value);
    return (MVMuint64)MVM_repr_get_int(tc, value);
}

unsigned long MVM_nativecall_unmarshal_ulong(MVMThreadContext *tc, MVMObject *value) {
    return (unsigned long)unmarshal_unsigned_64(tc, value);
}

unsigned long long MVM_nativecall_unmarshal_ulonglong(MVMThreadContext *tc, MVMObject *value) {
    return (unsigned long long)unmarshal_unsigned_64(tc, value);
}

float MVM_nativecall_unmarshal_float(MVMThreadContext *tc, MVMObject *value) {
    return (float)MVM_repr_get_num(tc, value);
}

double MVM_nativecall_unmarshal_double(MVMThreadContext *tc, MVMObject *value) {
    return (double)MVM_repr_get_num(tc, value);
}

char * MVM_nativecall_encode_string(MVMThreadContext *tc, MVMString *value_str, MVMint16 type, MVMint16 *free, MVMint16 unmarshal_kind, const MVMREPROps *repr) {
    /* Encode string. */
    char *str;
    switch (type & MVM_NATIVECALL_ARG_TYPE_MASK) {
        case MVM_NATIVECALL_ARG_ASCIISTR:
            str = MVM_string_ascii_encode_malloc(tc, value_str);
            break;
        case MVM_NATIVECALL_ARG_UTF16STR:
        {
            MVMuint64 output_size;
            /* This adds a (two byte) U-0000 at the end, but doesn't include
             * that code point in the returned output_size. */
            char *temp = MVM_string_utf16_encode_substr(tc, value_str, &output_size, 0, -1, NULL, 0);
            /* output_size is in 2 byte units, and doesn't include the
             * terminating U-0000, which was written. */
            size_t octet_len = 2 * (output_size + 1);
            str = malloc(octet_len);
            memcpy(str, temp, octet_len);
            MVM_free(temp);
            break;
        }
        default:
            str = MVM_string_utf8_encode_C_string_malloc(tc, value_str);
    }


    /* Set whether to free it or not. */
    if (free) {
        if (repr->ID == MVM_REPR_ID_MVMCStr)
            *free = 0; /* Manually managed. */
        else if (type & MVM_NATIVECALL_ARG_FREE_STR_MASK)
            *free = 1;
        else
            *free = 0;
    }

    return str;
}

char * MVM_nativecall_unmarshal_string(MVMThreadContext *tc, MVMObject *value, MVMint16 type, MVMint16 *free, MVMint16 unmarshal_kind) {
    return IS_CONCRETE(value)
        ? MVM_nativecall_encode_string(tc, MVM_repr_get_str(tc, value), type, free, unmarshal_kind, REPR(value))
        : NULL;
}

MVM_NO_RETURN static void unmarshal_error(MVMThreadContext *tc, char *desired_repr, MVMObject *value, MVMint16 unmarshal_kind) MVM_NO_RETURN_ATTRIBUTE;
MVM_NO_RETURN static void unmarshal_error(MVMThreadContext *tc, char *desired_repr, MVMObject *value, MVMint16 unmarshal_kind) {
    if (unmarshal_kind == MVM_NATIVECALL_UNMARSHAL_KIND_GENERIC) {
        MVM_exception_throw_adhoc(tc,
            "NativeCall conversion expected type with %s representation, but got a %s (%s)", desired_repr, REPR(value)->name, MVM_6model_get_debug_name(tc, value));
    }
    else if (unmarshal_kind == MVM_NATIVECALL_UNMARSHAL_KIND_RETURN) {
        MVM_exception_throw_adhoc(tc,
            "Expected return value with %s representation, but got a %s (%s)", desired_repr, REPR(value)->name, MVM_6model_get_debug_name(tc, value));
    }
    else if (unmarshal_kind == MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST) {
        MVM_exception_throw_adhoc(tc,
            "NativeCast expected value with %s representation, but got a %s (%s)", desired_repr, REPR(value)->name, MVM_6model_get_debug_name(tc, value));
    }
    else {
        MVM_exception_throw_adhoc(tc,
            "Native call expected argument %d with %s representation, but got a %s (%s)", unmarshal_kind + 1, desired_repr, REPR(value)->name, MVM_6model_get_debug_name(tc, value));
    }
}

void * MVM_nativecall_unmarshal_cstruct(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_MVMCStruct)
        return ((MVMCStruct *)value)->body.cstruct;
    else
        unmarshal_error(tc, "CStruct", value, unmarshal_kind);
}

void * MVM_nativecall_unmarshal_cppstruct(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_MVMCPPStruct)
        return ((MVMCPPStruct *)value)->body.cppstruct;
    else
        unmarshal_error(tc, "CPPStruct", value, unmarshal_kind);
}

void * MVM_nativecall_unmarshal_cpointer(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_MVMCPointer)
        return ((MVMCPointer *)value)->body.ptr;
    else
        unmarshal_error(tc, "CPointer", value, unmarshal_kind);
}

void * MVM_nativecall_unmarshal_carray(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_MVMCArray)
        return ((MVMCArray *)value)->body.storage;
    else
        unmarshal_error(tc, "CArray", value, unmarshal_kind);
}

void * MVM_nativecall_unmarshal_vmarray(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_VMArray) {
        MVMArrayBody *body          = &((MVMArray *)value)->body;
        MVMArrayREPRData *repr_data = (MVMArrayREPRData *)STABLE(value)->REPR_data;
        size_t start_pos            = body->start * repr_data->elem_size;
        return ((char *)body->slots.any) + start_pos;
    }
    else
        unmarshal_error(tc, "VMArray", value, unmarshal_kind);
}

void * MVM_nativecall_unmarshal_cunion(MVMThreadContext *tc, MVMObject *value, MVMint16 unmarshal_kind) {
    if (!IS_CONCRETE(value))
        return NULL;
    else if (REPR(value)->ID == MVM_REPR_ID_MVMCUnion)
        return ((MVMCUnion *)value)->body.cunion;
    else
        unmarshal_error(tc, "CUnion", value, unmarshal_kind);
}

#ifdef _WIN32
static const char *dlerror(void)
{
    static char buf[32];
    DWORD dw = GetLastError();
    if (dw == 0)
        return NULL;
    snprintf(buf, 32, "error 0x%"PRIx32"", (MVMuint32)dw);
    return buf;
}
#endif

void MVM_nativecall_setup(MVMThreadContext *tc, MVMNativeCallBody *body, unsigned int interval_id) {
    /* Try to load the library. */
    DLLib *lib_handle = MVM_nativecall_load_lib(body->lib_name[0] ? body->lib_name : NULL);

    if (!lib_handle) {
        char *waste[] = { body->lib_name, NULL };
        MVM_free_null(body->sym_name);
        body->lib_name = NULL;
        if (interval_id)
            MVM_telemetry_interval_stop(tc, interval_id, "error building native call");
        MVM_exception_throw_adhoc_free(tc, waste, "Cannot locate native library '%s': %s", waste[0], dlerror());
    }

    if (!body->entry_point) {
        body->entry_point = MVM_nativecall_find_sym(lib_handle, body->sym_name);
        if (!body->entry_point) {
            char *waste[] = { body->sym_name, body->lib_name, NULL };
            body->sym_name = NULL;
            body->lib_name = NULL;
            if (interval_id)
                MVM_telemetry_interval_stop(tc, interval_id, "error building native call");
            MVM_exception_throw_adhoc_free(tc, waste, "Cannot locate symbol '%s' in native library '%s'",
                waste[0], waste[1]);
        }
    }

    /* Initialize body->lib_handle as late as possible, so get_int won't report
       that the NativeCall site is set up too early */
    body->lib_handle = lib_handle;
}

/* Frees what a body that was read, or a build whose setup threw, holds: a
 * body with data and no library handle (P6, Q4). The count goes to 0 first,
 * so that nothing reads the arrays after they are freed. */
static void free_unbuilt_body(MVMNativeCallBody *body) {
    body->num_args = 0;
    MVM_barrier();
    MVM_free_null(body->lib_name);
    MVM_free_null(body->sym_name);
    MVM_free_null(body->arg_types);
    MVM_free_null(body->arg_info);
#ifdef HAVE_LIBFFI
    MVM_free_null(body->ffi_arg_types);
#endif
    body->entry_point = NULL;
}

/* The struct size a member type has, for an inlined struct-kind member;
 * -1 for a type that is no struct type or is not composed. */
static MVMint64 struct_size_of_type(MVMSTable *st) {
    if ((st->REPR->ID == MVM_REPR_ID_MVMCStruct || st->REPR->ID == MVM_REPR_ID_MVMCPPStruct
            || st->REPR->ID == MVM_REPR_ID_MVMCUnion) && st->REPR_data)
        /* The three REPR data share their layout up to initialize_slots. */
        return ((MVMCStructREPRData *)st->REPR_data)->struct_size;
    return -1;
}

/* The length in bytes of the integer of a row's tail that starts at offset,
 * or 0 when there is none there (Q1g (i-b), OB151): when the integer would
 * not end at or before the row's end, or when its first byte starts the
 * 9-byte form, which holds values above 2^59 and so no sound dimension. The
 * last row of a file is followed by the padding of the STables data, zero
 * bytes, and a zero byte starts that form; so the padding after a row
 * written without a tail is no tail. */
static MVMint32 tail_integer_length(MVMSerializationReader *reader, MVMint32 offset) {
    const MVMuint8 *buffer   = (const MVMuint8 *)*(reader->cur_read_buffer);
    MVMint64        row_end  = reader->stables_row_end;
    MVMint64        read_end = *(reader->cur_read_end) - *(reader->cur_read_buffer);
    MVMint32        length;
    if (row_end > read_end)
        row_end = read_end;
    if (offset < 0 || offset >= row_end)
        return 0;
    if (buffer[offset] & 0x80)
        length = 1;
    else if (buffer[offset] >> 4)
        length = 1 + (buffer[offset] >> 4);
    else
        return 0;
    return offset + length <= row_end ? length : 0;
}

/* The element size of an inlined array member's type: that of its CArray
 * REPR data, or 0 when it has none (no CArray type object, or one that is
 * not composed). */
static MVMint64 inlined_array_elem_size(MVMObject *member_type) {
    if (member_type && !IS_CONCRETE(member_type)
            && STABLE(member_type)->REPR->ID == MVM_REPR_ID_MVMCArray && STABLE(member_type)->REPR_data)
        return ((MVMCArrayREPRData *)STABLE(member_type)->REPR_data)->elem_size;
    return 0;
}

/* The REPR the member type of an inlined member of `kind` must have: the get
 * and the bind make a view of the member type's REPR over the member's room,
 * and the reader bounds that room by the kind (an inlined array's room ends
 * at the next offset, a struct's is its type's size). The kinds that cannot
 * be inlined are refused before this is asked. */
static MVMuint32 inlined_kind_repr_id(MVMint64 kind) {
    switch (kind) {
        case MVM_CSTRUCT_ATTR_CARRAY:    return MVM_REPR_ID_MVMCArray;
        case MVM_CSTRUCT_ATTR_CSTRUCT:   return MVM_REPR_ID_MVMCStruct;
        case MVM_CSTRUCT_ATTR_CPPSTRUCT: return MVM_REPR_ID_MVMCPPStruct;
        default:                         return MVM_REPR_ID_MVMCUnion;
    }
}

/* Frees the REPR data the second pass read a row into, and the row's
 * dimensions, for a refusal that needs the tables: they belong to nothing
 * yet. */
static void free_read_struct_repr_data(MVMCStructREPRData *repr_data, MVMint32 *dimensions) {
    MVM_free(repr_data->attribute_locations);
    MVM_free(repr_data->struct_offsets);
    MVM_free(repr_data->flattened_stables);
    MVM_free(repr_data->member_types);
    MVM_free(repr_data->name_to_index_mapping);
    MVM_free(repr_data->initialize_slots);
    MVM_free(dimensions);
    MVM_free(repr_data);
}

/* Reads the row of a CStruct, CPPStruct or CUnion (OB48, OB55, OB59, P4),
 * on P6opaque's model: a first pass makes every read and every call that
 * can throw and checks every number as the 64-bit value read, allocating
 * nothing; then the read position is put back and a second pass allocates,
 * reads the same bytes into the blocks with barriers. The checks that need
 * the tables (whether an initialize slot has an STable, whether a
 * dimension of the tail fits its array's room) come after the last read,
 * on the complete blocks, and free them before they throw; then the marks
 * of P1, and the REPR data is installed. So a read that throws leaves
 * nothing allocated (the review of Task 4, m1). The three REPR data share
 * their layout up to initialize_slots, so they are filled through
 * MVMCStructREPRData; repr_data_size is the REPR's own (CUnion's has no
 * inlined_array_dimensions). In CStruct and CPPStruct the offsets do not
 * go down (offsets_ordered). */
void MVM_nativecall_deserialize_struct_repr_data(MVMThreadContext *tc, MVMSTable *st,
        MVMSerializationReader *reader, const char *repr_name, size_t repr_data_size,
        MVMint32 offsets_ordered, MVMint32 has_inlined_array_dimensions) {
    const MVMint32 row_start = *(reader->cur_read_offset);
    MVMint64 row_struct_size, row_struct_align, row_num_attributes, row_num_child_objs;
    MVMint64 row_num_classes, row_num_slots, row_index, next_child_slot, previous_offset;
    /* The inlined arrays: a sound writer writes one integer of the tail
     * for each. When the type of one has no element size, the row's tail
     * is not read (the review of Task 4, m3). */
    MVMint64 row_num_inlined_arrays = 0;
    MVMint32 row_has_unsized_array  = 0;
    MVMint32 row_has_tail = 0;
    MVMint64 refused_dimension_attribute = -1, refused_dimension = 0;
    MVMCStructREPRData *repr_data;
    MVMint32 *dimensions = NULL;
    MVMint32 i;

    /* First pass. */
    row_struct_size = MVM_serialization_read_int(tc, reader);
    if (row_struct_size < 0 || row_struct_size > 2147483647)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's struct size out of range (%"PRId64" bytes).", repr_name, row_struct_size);
    row_struct_align = MVM_serialization_read_int(tc, reader);
    row_num_attributes = MVM_serialization_read_int(tc, reader);
    if (row_num_attributes < 0 || row_num_attributes > 134217727)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's number of attributes out of range (%"PRId64").", repr_name, row_num_attributes);
    if (row_struct_align < 0 || row_struct_align > 2147483647 || (row_struct_align == 0 && row_num_attributes > 0))
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's struct alignment out of range (%"PRId64").", repr_name, row_struct_align);
    row_num_child_objs = MVM_serialization_read_int(tc, reader);
    if (row_num_child_objs < 0 || row_num_child_objs > row_num_attributes)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's number of child objects out of range (%"PRId64").", repr_name, row_num_child_objs);

    /* The count of attributes is bounded by the reads: a row too short for
     * it throws in the loop below, with nothing allocated. */
    next_child_slot = 0;
    previous_offset = 0;
    for (row_index = 0; row_index < row_num_attributes; row_index++) {
        MVMint64 location = MVM_serialization_read_int(tc, reader);
        MVMint64 offset   = MVM_serialization_read_int(tc, reader);
        MVMint64 has_stable = MVM_serialization_read_int(tc, reader);
        MVMint64 kind     = location & MVM_CSTRUCT_ATTR_MASK;
        MVMint64 inlined  = location & MVM_CSTRUCT_ATTR_INLINED;
        MVMint64 width    = 0;
        MVMSTable *flattened_st = NULL;
        MVMObject *member_type;
        const char *refusal = NULL;
        MVMint64 refusal_number = 0;
        /* An inlined member whose type is not of its kind's REPR (OB188):
         * the kind's REPR name, and the member type's (NULL without one). */
        const char *refused_kind_name = NULL, *refused_member_repr_name = NULL;

        if (has_stable)
            flattened_st = MVM_serialization_read_stable_ref(tc, reader);
        member_type = MVM_serialization_read_ref(tc, reader);

        if (kind == 7) {
            refusal = "Serialization error: %s's attribute %"PRId64" has an unknown kind (%"PRId64").";
            refusal_number = kind;
        }
        else if (inlined && (kind == MVM_CSTRUCT_ATTR_IN_STRUCT || kind == MVM_CSTRUCT_ATTR_CPTR
                || kind == MVM_CSTRUCT_ATTR_STRING)) {
            refusal = "Serialization error: %s's attribute %"PRId64" is marked inlined with a kind that cannot be (%"PRId64").";
            refusal_number = kind;
        }
        else if (kind == MVM_CSTRUCT_ATTR_IN_STRUCT) {
            MVMint64 bits = location >> MVM_CSTRUCT_ATTR_SHIFT;
            if (!flattened_st) {
                refusal = "Serialization error: %s's attribute %"PRId64" is a flattened number without a storage type.";
            }
            else if ((bits != 8 && bits != 16 && bits != 32 && bits != 64)
                    || (MVMint64)flattened_st->REPR->get_storage_spec(tc, flattened_st)->bits != bits) {
                refusal = "Serialization error: %s's attribute %"PRId64" has a width that is not its type's (%"PRId64" bits).";
                refusal_number = bits;
            }
            width = bits / 8;
        }
        else {
            MVMint64 child_slot = location >> MVM_CSTRUCT_ATTR_SHIFT;
            if (child_slot != next_child_slot)
                MVM_exception_throw_adhoc(tc,
                    "Serialization error: %s's attribute %"PRId64" has child object slot %"PRId64" where slot %"PRId64" is expected.",
                    repr_name, row_index, child_slot, next_child_slot);
            next_child_slot++;
            if (inlined && (!member_type || REPR(member_type)->ID != inlined_kind_repr_id(kind))) {
                /* The member type's REPR is known here, whether or not its
                 * STable has been read: a reference returns an object with
                 * its STable, and an STable is stubbed with its REPR. */
                refused_kind_name        = MVM_repr_get_by_id(tc, inlined_kind_repr_id(kind))->name;
                refused_member_repr_name = member_type ? REPR(member_type)->name : NULL;
            }
            else if (!inlined || kind == MVM_CSTRUCT_ATTR_CARRAY) {
                /* A pointer; an inlined array's room is bounded by the next
                 * offset (P7), so it has no width here. */
                width = inlined ? 0 : (MVMint64)sizeof(void *);
                if (inlined) {
                    if (member_type && !IS_CONCRETE(member_type))
                        MVM_serialization_force_stable(tc, reader, STABLE(member_type));
                    row_num_inlined_arrays++;
                    if (!inlined_array_elem_size(member_type))
                        row_has_unsized_array = 1;
                }
            }
            else {
                MVMint64 member_size = -1;
                if (member_type && IS_CONCRETE(member_type) == 0) {
                    MVM_serialization_force_stable(tc, reader, STABLE(member_type));
                    member_size = struct_size_of_type(STABLE(member_type));
                }
                if (member_size < 0)
                    refusal = "Serialization error: %s's attribute %"PRId64" inlines a type that is not composed.";
                width = member_size;
            }
        }
        if (!refusal && !refused_kind_name && (offset < 0 || offset > row_struct_size || offset + width > row_struct_size))
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's attribute %"PRId64" lies outside the struct (offset %"PRId64", struct size %"PRId64").",
                repr_name, row_index, offset, row_struct_size);
        if (!refusal && !refused_kind_name && offsets_ordered && offset < previous_offset)
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's attribute %"PRId64" lies before the attribute before it (offset %"PRId64" after %"PRId64").",
                repr_name, row_index, offset, previous_offset);
        if (refused_kind_name && refused_member_repr_name)
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's attribute %"PRId64" is an inlined %s with a member type of REPR %s.",
                repr_name, row_index, refused_kind_name, refused_member_repr_name);
        if (refused_kind_name)
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's attribute %"PRId64" is an inlined %s without a member type.",
                repr_name, row_index, refused_kind_name);
        if (refusal)
            MVM_exception_throw_adhoc(tc, refusal, repr_name, row_index, refusal_number);
        previous_offset = offset;
    }
    if (next_child_slot != row_num_child_objs)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's number of child objects (%"PRId64") is not the number its attributes need (%"PRId64").",
            repr_name, row_num_child_objs, next_child_slot);

    row_num_classes = MVM_serialization_read_int(tc, reader);
    if (row_num_classes < 0 || row_num_classes > *(reader->cur_read_end) - (*(reader->cur_read_buffer) + *(reader->cur_read_offset)))
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's number of classes out of range (%"PRId64").", repr_name, row_num_classes);
    for (row_index = 0; row_index < row_num_classes; row_index++) {
        MVM_serialization_read_ref(tc, reader);
        MVM_serialization_read_ref(tc, reader);
    }

    /* Whether an initialize slot names an attribute with an STable is
     * checked on the tables, after the second pass. */
    row_num_slots = MVM_serialization_read_int(tc, reader);
    if (row_num_slots < 0 || row_num_slots > row_num_attributes)
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's number of initialize slots out of range (%"PRId64").", repr_name, row_num_slots);
    for (row_index = 0; row_index < row_num_slots; row_index++) {
        MVMint64 slot = MVM_serialization_read_int(tc, reader);
        if (slot < 0 || slot >= row_num_attributes)
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's initialize slot out of range (slot %"PRId64", %"PRId64" attributes).",
                repr_name, slot, row_num_attributes);
    }

    /* The tail (Q1g (i-b)): the declared dimension of each inlined array, in
     * attribute order, when each of them ends at or before the row's end
     * (tail_integer_length). A row written before the tail has none, and
     * its views take the room's length; so has a row whose bytes after it
     * cannot be the tail, such as the padding after the last row of a file
     * (OB151); and so has a row with an inlined array whose type has no
     * element size, which no room can bound. The tail is measured here and
     * read in the second pass, where each dimension is bounded by the
     * array's room, so a damaged tail cannot pass the room. */
    if (has_inlined_array_dimensions && row_num_inlined_arrays && !row_has_unsized_array) {
        MVMint32 tail_offset = *(reader->cur_read_offset);
        row_has_tail = 1;
        for (row_index = 0; row_index < row_num_inlined_arrays; row_index++) {
            MVMint32 length = tail_integer_length(reader, tail_offset);
            if (!length) {
                row_has_tail = 0;
                break;
            }
            tail_offset += length;
        }
    }

    /* Second pass: the reads of the first again, on the same bytes, so
     * nothing from here to the checks on the tables throws. */
    *(reader->cur_read_offset) = row_start;
    repr_data = (MVMCStructREPRData *)MVM_calloc(1, repr_data_size);
    repr_data->struct_size    = (MVMint32)MVM_serialization_read_int(tc, reader);
    repr_data->struct_align   = (MVMint32)MVM_serialization_read_int(tc, reader);
    repr_data->num_attributes = (MVMint32)MVM_serialization_read_int(tc, reader);
    repr_data->num_child_objs = (MVMint32)MVM_serialization_read_int(tc, reader);

    repr_data->attribute_locations = (MVMint32 *)MVM_calloc(row_num_attributes ? row_num_attributes : 1, sizeof(MVMint32));
    repr_data->struct_offsets      = (MVMint32 *)MVM_calloc(row_num_attributes ? row_num_attributes : 1, sizeof(MVMint32));
    repr_data->flattened_stables   = (MVMSTable **)MVM_calloc(row_num_attributes ? row_num_attributes : 1, sizeof(MVMSTable *));
    repr_data->member_types        = (MVMObject **)MVM_calloc(row_num_attributes ? row_num_attributes : 1, sizeof(MVMObject *));
    for (i = 0; i < repr_data->num_attributes; i++) {
        repr_data->attribute_locations[i] = (MVMint32)MVM_serialization_read_int(tc, reader);
        repr_data->struct_offsets[i]      = (MVMint32)MVM_serialization_read_int(tc, reader);
        if (MVM_serialization_read_int(tc, reader))
            MVM_ASSIGN_REF(tc, &(st->header), repr_data->flattened_stables[i],
                MVM_serialization_read_stable_ref(tc, reader));
        MVM_ASSIGN_REF(tc, &(st->header), repr_data->member_types[i],
            MVM_serialization_read_ref(tc, reader));
    }

    MVM_serialization_read_int(tc, reader);
    repr_data->name_to_index_mapping = (MVMCStructNameMap *)MVM_calloc(1 + row_num_classes, sizeof(MVMCStructNameMap));
    for (i = 0; i < row_num_classes; i++) {
        MVM_ASSIGN_REF(tc, &(st->header), repr_data->name_to_index_mapping[i].class_key,
            MVM_serialization_read_ref(tc, reader));
        MVM_ASSIGN_REF(tc, &(st->header), repr_data->name_to_index_mapping[i].name_map,
            MVM_serialization_read_ref(tc, reader));
    }

    MVM_serialization_read_int(tc, reader);
    repr_data->initialize_slots = (MVMint32 *)MVM_malloc(sizeof(MVMint32) * (1 + row_num_slots));
    for (i = 0; i < row_num_slots; i++)
        repr_data->initialize_slots[i] = (MVMint32)MVM_serialization_read_int(tc, reader);
    repr_data->initialize_slots[i] = -1;

    if (row_has_tail) {
        /* Only CStruct's and CPPStruct's REPR data have the field. Each
         * dimension is compared as the 64-bit value read, before it is
         * narrowed; the first that does not fit is refused below. */
        dimensions = (MVMint32 *)MVM_malloc(sizeof(MVMint32) * (row_num_attributes ? row_num_attributes : 1));
        for (i = 0; i < row_num_attributes; i++) {
            MVMint32 location  = repr_data->attribute_locations[i];
            MVMint64 elem_size = (location & MVM_CSTRUCT_ATTR_MASK) == MVM_CSTRUCT_ATTR_CARRAY
                && (location & MVM_CSTRUCT_ATTR_INLINED)
                ? inlined_array_elem_size(repr_data->member_types[i]) : 0;
            dimensions[i] = -1;
            if (elem_size) {
                MVMint64 dimension = MVM_serialization_read_int(tc, reader);
                MVMint64 room_end  = i + 1 < row_num_attributes
                    ? repr_data->struct_offsets[i + 1] : repr_data->struct_size;
                MVMint64 room      = room_end - repr_data->struct_offsets[i];
                if ((dimension < 0 || dimension > room / elem_size) && refused_dimension_attribute < 0) {
                    refused_dimension_attribute = i;
                    refused_dimension           = dimension;
                }
                dimensions[i] = (MVMint32)dimension;
            }
        }
    }

    /* The checks that need the tables. */
    for (i = 0; i < row_num_slots; i++) {
        MVMint64 slot = repr_data->initialize_slots[i];
        if (!repr_data->flattened_stables[slot]) {
            free_read_struct_repr_data(repr_data, dimensions);
            MVM_exception_throw_adhoc(tc,
                "Serialization error: %s's initialize slot %"PRId64" is an attribute without a storage type.",
                repr_name, slot);
        }
    }
    if (refused_dimension_attribute >= 0) {
        free_read_struct_repr_data(repr_data, dimensions);
        MVM_exception_throw_adhoc(tc,
            "Serialization error: %s's attribute %"PRId64" has an inlined array dimension out of range (%"PRId64").",
            repr_name, refused_dimension_attribute, refused_dimension);
    }

    /* A native member's width was taken from its type (OB39, P1). */
    for (i = 0; i < repr_data->num_attributes; i++)
        if ((repr_data->attribute_locations[i] & MVM_CSTRUCT_ATTR_MASK) == MVM_CSTRUCT_ATTR_IN_STRUCT)
            MVM_6model_note_type_used(repr_data->flattened_stables[i]);
    if (dimensions)
        repr_data->inlined_array_dimensions = dimensions;

    st->REPR_data = repr_data;
}

/* Builds up a native call site out of the supplied arguments. A body that is
 * built is never built again (OB57, Q4 (a)); a body with data and no handle
 * is freed and built. Everything that can throw is done before anything is
 * allocated or installed: a refused build leaves the body as it was. */
MVMint8 MVM_nativecall_build(MVMThreadContext *tc, MVMObject *site, MVMString *lib,
        MVMString *sym, MVMString *conv, MVMObject *in_arg_info, MVMObject *ret_info) {
    MVMNativeCallBody *body = MVM_nativecall_get_nc_body(tc, site);
    MVMObject *entry_point_o, *resolve_lib_name, *resolve_lib_name_arg;
    MVMint64   variadic, num_args_requested;
    MVMint16   num_args, ret_type, i;
    void      *entry_point = NULL;
    char      *lib_name, *sym_name;
    MVMint16  *arg_types;
    MVMObject **arg_info;
#ifdef HAVE_LIBFFI
    ffi_abi    convention;
    ffi_type **ffi_arg_types;
#else
    MVMint16   convention;
#endif
    unsigned int interval_id;

    if (body->lib_handle)
        MVM_exception_throw_adhoc(tc,
            "Native call site for symbol '%s' is already built and cannot be built again",
            body->sym_name ? body->sym_name : "");

    entry_point_o = (MVMObject *)MVM_repr_at_key_o(tc, ret_info,
        tc->instance->str_consts.entry_point);
    resolve_lib_name = (MVMObject *)MVM_repr_at_key_o(tc, ret_info,
        tc->instance->str_consts.resolve_lib_name);
    resolve_lib_name_arg = (MVMObject *)MVM_repr_at_key_o(tc, ret_info,
        tc->instance->str_consts.resolve_lib_name_arg);
    variadic = MVM_repr_exists_key(tc, ret_info,
        tc->instance->str_consts.variadic);
    if (!MVM_is_null(tc, resolve_lib_name) && !MVM_code_iscode(tc, resolve_lib_name))
        MVM_exception_throw_adhoc(tc, "resolve_lib_name must be a code handle");
    if (entry_point_o && !MVM_is_null(tc, entry_point_o))
        entry_point = MVM_nativecall_unmarshal_cpointer(tc, entry_point_o, MVM_NATIVECALL_UNMARSHAL_KIND_GENERIC);

    convention = MVM_nativecall_get_calling_convention(tc, conv);

    /* The count is held in 16 bits. */
    num_args_requested = MVM_repr_elems(tc, in_arg_info);
    if (num_args_requested > 32767)
        MVM_exception_throw_adhoc(tc,
            "Native call cannot have more than 32767 arguments (got %"PRIu64")",
            (MVMuint64)num_args_requested);
    num_args = (MVMint16)num_args_requested;

    /* The argument and return types are checked before anything is
     * allocated; the second pass below cannot throw. */
    for (i = 0; i < num_args; i++) {
        MVMint16 arg_type = MVM_nativecall_get_arg_type(tc, MVM_repr_at_pos_o(tc, in_arg_info, i), 0);
#ifdef HAVE_LIBFFI
        MVM_nativecall_get_ffi_type(tc, arg_type);
#else
        (void)arg_type;
#endif
    }
    ret_type = MVM_nativecall_get_arg_type(tc, ret_info, 1);
#ifdef HAVE_LIBFFI
    MVM_nativecall_get_ffi_type(tc, ret_type);
#endif

    lib_name = MVM_string_utf8_c8_encode_C_string(tc, lib);
    sym_name = MVM_string_utf8_c8_encode_C_string(tc, sym);

    interval_id = MVM_telemetry_interval_start(tc, "building native call");
    MVM_telemetry_interval_annotate_dynamic((uintptr_t)entry_point, interval_id, sym_name);

    arg_types = MVM_malloc(sizeof(MVMint16) * (num_args ? num_args : 1));
    arg_info  = MVM_calloc(num_args ? num_args : 1, sizeof(MVMObject *));
#ifdef HAVE_LIBFFI
    ffi_arg_types = MVM_malloc(sizeof(ffi_type *) * (num_args ? num_args : 1));
#endif
    for (i = 0; i < num_args; i++) {
        arg_types[i] = MVM_nativecall_get_arg_type(tc, MVM_repr_at_pos_o(tc, in_arg_info, i), 0);
#ifdef HAVE_LIBFFI
        ffi_arg_types[i] = MVM_nativecall_get_ffi_type(tc, arg_types[i]);
#endif
    }

    /* A body that was read, or whose setup threw, is freed and built. */
    free_unbuilt_body(body);

    body->lib_name    = lib_name;
    body->sym_name    = sym_name;
    body->entry_point = entry_point;
    body->convention  = convention;
    if (!MVM_is_null(tc, resolve_lib_name)) {
        MVM_ASSIGN_REF(tc, &(site->header), body->resolve_lib_name, resolve_lib_name);
        MVM_ASSIGN_REF(tc, &(site->header), body->resolve_lib_name_arg, resolve_lib_name_arg);
    }
#ifdef HAVE_LIBFFI
    body->ffi_arg_types = ffi_arg_types;
#endif
    body->arg_types = arg_types;
    body->arg_info  = arg_info;
    for (i = 0; i < num_args; i++) {
        if (arg_types[i] == MVM_NATIVECALL_ARG_CALLBACK) {
            MVMObject *info = MVM_repr_at_pos_o(tc, in_arg_info, i);
            MVM_ASSIGN_REF(tc, &(site->header), arg_info[i],
                MVM_repr_at_key_o(tc, info, tc->instance->str_consts.callback_args));
        }
    }
    MVM_barrier();
    body->num_args  = num_args; /* ensure we have properly populated arrays before setting num */
    body->variadic  = variadic;

    /* Transform return argument type info a flag. */
    body->ret_type     = ret_type;
#ifdef HAVE_LIBFFI
    body->ffi_ret_type = MVM_nativecall_get_ffi_type(tc, ret_type);
#endif

    MVM_nativecall_setup(tc, body, interval_id);

    MVM_telemetry_interval_stop(tc, interval_id, "nativecall built");

    return 0;
}

static MVMObject * nativecall_cast(MVMThreadContext *tc, MVMObject *target_spec, MVMObject *target_type, void *cpointer_body) {
    MVMObject *result = NULL;

    MVMROOT2(tc, target_spec, target_type) {
        switch (REPR(target_type)->ID) {
            case MVM_REPR_ID_P6opaque: {
                const MVMStorageSpec *ss = REPR(target_spec)->get_storage_spec(tc, STABLE(target_spec));
                if(ss->can_box & MVM_STORAGE_SPEC_CAN_BOX_INT) {
                    MVMint64 value = 0;
                    if (ss->is_unsigned)
                        switch(ss->bits) {
                            case 1: case 2: case 4: /* one byte, not masked (Q2) */
                            case 8:
                                value = *(MVMuint8 *)cpointer_body;
                                break;
                            case 16:
                                value = *(MVMuint16 *)cpointer_body;
                                break;
                            case 32:
                                value = *(MVMuint32 *)cpointer_body;
                                break;
                            case 64:
                                value = *(MVMuint64 *)cpointer_body;
                                break;
                            default:
                                MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                        }
                    else
                        switch(ss->bits) {
                            case 1: case 2: case 4: /* one byte, not masked (Q2) */
                            case 8:
                                value = *(MVMint8 *)cpointer_body;
                                break;
                            case 16:
                                value = *(MVMint16 *)cpointer_body;
                                break;
                            case 32:
                                value = *(MVMint32 *)cpointer_body;
                                break;
                            case 64:
                                value = *(MVMint64 *)cpointer_body;
                                break;
                            default:
                                MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                        }

                    result = MVM_nativecall_make_int(tc, target_type, value);
                }
                else if(ss->can_box & MVM_STORAGE_SPEC_CAN_BOX_NUM) {
                    MVMnum64 value;

                    switch(ss->bits) {
                        case 32:
                            value = *(MVMnum32 *)cpointer_body;
                            break;
                        case 64:
                            value = *(MVMnum64 *)cpointer_body;
                            break;
                        default:
                            MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                    }

                    result = MVM_nativecall_make_num(tc, target_type, value);
                }
                else if(ss->can_box & MVM_STORAGE_SPEC_CAN_BOX_STR) {
                    result = MVM_nativecall_make_str(tc, target_type, MVM_NATIVECALL_ARG_UTF8STR,
                    (char *)cpointer_body);
                }
                else
                    MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");

                break;
            }
            case MVM_REPR_ID_P6int: {
                const MVMStorageSpec *ss = REPR(target_spec)->get_storage_spec(tc, STABLE(target_spec));
                MVMint64 value;
                if (ss->is_unsigned)
                    switch(ss->bits) {
                        case 1: case 2: case 4: /* one byte, not masked (Q2) */
                        case 8:
                            value = *(MVMuint8 *)cpointer_body;
                            break;
                        case 16:
                            value = *(MVMuint16 *)cpointer_body;
                            break;
                        case 32:
                            value = *(MVMuint32 *)cpointer_body;
                            break;
                        case 64:
                            value = *(MVMuint64 *)cpointer_body;
                            break;
                        default:
                            MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                    }
                else
                    switch(ss->bits) {
                        case 1: case 2: case 4: /* one byte, not masked (Q2) */
                        case 8:
                            value = *(MVMint8 *)cpointer_body;
                            break;
                        case 16:
                            value = *(MVMint16 *)cpointer_body;
                            break;
                        case 32:
                            value = *(MVMint32 *)cpointer_body;
                            break;
                        case 64:
                            value = *(MVMint64 *)cpointer_body;
                            break;
                        default:
                            MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                    }
                result = MVM_nativecall_make_int(tc, target_type, value);
                break;
            }
            case MVM_REPR_ID_P6num: {
                const MVMStorageSpec *ss = REPR(target_spec)->get_storage_spec(tc, STABLE(target_spec));
                MVMnum64 value;

                switch(ss->bits) {
                    case 32:
                        value = *(MVMnum32 *)cpointer_body;
                        break;
                    case 64:
                        value = *(MVMnum64 *)cpointer_body;
                        break;
                    default:
                        MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
                }

                result = MVM_nativecall_make_num(tc, target_type, value);
                break;
            }
            case MVM_REPR_ID_MVMCStr:
            case MVM_REPR_ID_P6str:
                result = MVM_nativecall_make_str(tc, target_type, MVM_NATIVECALL_ARG_UTF8STR,
                    (char *)cpointer_body);
                break;
            case MVM_REPR_ID_MVMCStruct:
                result = MVM_nativecall_make_cstruct(tc, target_type, (void *)cpointer_body);
                break;
            case MVM_REPR_ID_MVMCPPStruct:
                result = MVM_nativecall_make_cppstruct(tc, target_type, (void *)cpointer_body);
                break;
            case MVM_REPR_ID_MVMCUnion:
                result = MVM_nativecall_make_cunion(tc, target_type, (void *)cpointer_body);
                break;
            case MVM_REPR_ID_MVMCPointer:
                result = MVM_nativecall_make_cpointer(tc, target_type, (void *)cpointer_body);
                break;
            case MVM_REPR_ID_MVMCArray: {
                result = MVM_nativecall_make_carray(tc, target_type, (void *)cpointer_body);
                break;
            }
            default:
                MVM_exception_throw_adhoc(tc, "Internal error: unhandled target type");
        }
    }

    return result;
}

MVMObject * MVM_nativecall_global(MVMThreadContext *tc, MVMString *lib, MVMString *sym, MVMObject *target_spec, MVMObject *target_type) {
    char *lib_name = MVM_string_utf8_c8_encode_C_string(tc, lib);
    char *sym_name = MVM_string_utf8_c8_encode_C_string(tc, sym);
    DLLib *lib_handle;
    void *entry_point;
    MVMObject *ret = NULL;

    /* Try to load the library. */
    lib_handle = MVM_nativecall_load_lib(lib_name[0] ? lib_name : NULL);
    if (!lib_handle) {
        char *waste[] = { lib_name, NULL };
        MVM_free(sym_name);
        MVM_exception_throw_adhoc_free(tc, waste, "Cannot locate native library '%s': %s", lib_name, dlerror());
    }

    /* Try to locate the symbol. */
    entry_point = MVM_nativecall_find_sym(lib_handle, sym_name);
    if (!entry_point) {
        char *waste[] = { sym_name, lib_name, NULL };
        MVM_exception_throw_adhoc_free(tc, waste, "Cannot locate symbol '%s' in native library '%s'",
            sym_name, lib_name);
    }
    MVM_free(sym_name);
    MVM_free(lib_name);

    if (REPR(target_type)->ID == MVM_REPR_ID_MVMCStr
    ||  REPR(target_type)->ID == MVM_REPR_ID_P6str
    || (REPR(target_type)->ID == MVM_REPR_ID_P6opaque
        && REPR(target_spec)->get_storage_spec(tc, STABLE(target_spec))->can_box & MVM_STORAGE_SPEC_CAN_BOX_STR)) {
        entry_point = *(void **)entry_point;
    }

    ret = nativecall_cast(tc, target_spec, target_type, entry_point);
    MVM_nativecall_free_lib(lib_handle);
    return ret;
}

MVMObject * MVM_nativecall_cast(MVMThreadContext *tc, MVMObject *target_spec, MVMObject *target_type, MVMObject *source) {
    void *data_body;

    if (!source)
        return target_type;

    if (REPR(source)->ID == MVM_REPR_ID_MVMCStruct)
        data_body = MVM_nativecall_unmarshal_cstruct(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else if (REPR(source)->ID == MVM_REPR_ID_MVMCPPStruct)
        data_body = MVM_nativecall_unmarshal_cppstruct(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else if (REPR(source)->ID == MVM_REPR_ID_MVMCUnion)
        data_body = MVM_nativecall_unmarshal_cunion(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else if (REPR(source)->ID == MVM_REPR_ID_MVMCPointer)
        data_body = MVM_nativecall_unmarshal_cpointer(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else if (REPR(source)->ID == MVM_REPR_ID_MVMCArray)
        data_body = MVM_nativecall_unmarshal_carray(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else if (REPR(source)->ID == MVM_REPR_ID_VMArray)
        data_body = MVM_nativecall_unmarshal_vmarray(tc, source, MVM_NATIVECALL_UNMARSHAL_KIND_NATIVECAST);
    else
        MVM_exception_throw_adhoc(tc,
            "Native call cast expected return type with CPointer, CStruct, CArray, or VMArray representation, but got a %s (%s)", REPR(source)->name, MVM_6model_get_debug_name(tc, source));
    return nativecall_cast(tc, target_spec, target_type, data_body);
}

MVMint64 MVM_nativecall_sizeof(MVMThreadContext *tc, MVMObject *obj) {
    if ((REPR(obj)->ID == MVM_REPR_ID_MVMCStruct || REPR(obj)->ID == MVM_REPR_ID_MVMCPPStruct
            || REPR(obj)->ID == MVM_REPR_ID_MVMCUnion) && !STABLE(obj)->REPR_data)
        MVM_exception_throw_adhoc(tc, "%s: must compose %s before asking for its size",
            REPR(obj)->name, MVM_6model_get_debug_name(tc, obj));
    if (REPR(obj)->ID == MVM_REPR_ID_MVMCStruct)
        return ((MVMCStructREPRData *)STABLE(obj)->REPR_data)->struct_size;
    else if (REPR(obj)->ID == MVM_REPR_ID_MVMCPPStruct)
        return ((MVMCPPStructREPRData *)STABLE(obj)->REPR_data)->struct_size;
    else if (REPR(obj)->ID == MVM_REPR_ID_MVMCUnion)
        return ((MVMCUnionREPRData *)STABLE(obj)->REPR_data)->struct_size;
    /* A type of 1, 2 or 4 bits takes a byte (Q2). */
    else if (REPR(obj)->ID == MVM_REPR_ID_P6int)
        return (((MVMP6intREPRData *)STABLE(obj)->REPR_data)->bits + 7) / 8;
    else if (REPR(obj)->ID == MVM_REPR_ID_P6num)
        return (((MVMP6numREPRData *)STABLE(obj)->REPR_data)->bits + 7) / 8;
    else if (REPR(obj)->ID == MVM_REPR_ID_MVMCPointer
          || REPR(obj)->ID == MVM_REPR_ID_MVMCArray
          || REPR(obj)->ID == MVM_REPR_ID_MVMCStr
          || REPR(obj)->ID == MVM_REPR_ID_P6str)
        return sizeof(void *);
    else
        MVM_exception_throw_adhoc(tc,
            "NativeCall op sizeof expected type with CPointer, CStruct, CArray, P6int or P6num representation, but got a %s (%s)",
            REPR(obj)->name, MVM_6model_get_debug_name(tc, obj));
}

/* What the code shared by the three struct REPRs (the refresh, and an
 * inlined member's get and bind) needs of a CStruct, CPPStruct or CUnion
 * object: the three REPRs have the same REPR data, member kinds 0
 * (flattened), 2 (CArray), 3 (CPointer) and 4 (string) and the inlined bit
 * in common; 1, 5 and 6 are the three struct kinds in an order of each
 * REPR's own, so the shared code takes a member's kind from the REPR of its
 * type. CUnion keeps no array dimensions (it inlines no array). */
typedef struct {
    MVMint32    struct_size;
    MVMint32    num_attributes;
    MVMint32   *attribute_locations;
    MVMint32   *struct_offsets;
    MVMObject **member_types;
    MVMint32   *inlined_array_dimensions;
    char       *memory;
    MVMObject **child_objs;
} NativeStructParts;

static MVMint32 native_struct_parts(MVMSTable *st, void *data, NativeStructParts *parts) {
    switch (st->REPR->ID) {
        case MVM_REPR_ID_MVMCStruct: {
            MVMCStructREPRData *repr_data = (MVMCStructREPRData *)st->REPR_data;
            MVMCStructBody     *body      = (MVMCStructBody *)data;
            if (!repr_data) return 0;
            parts->struct_size              = repr_data->struct_size;
            parts->num_attributes           = repr_data->num_attributes;
            parts->attribute_locations      = repr_data->attribute_locations;
            parts->struct_offsets           = repr_data->struct_offsets;
            parts->member_types             = repr_data->member_types;
            parts->inlined_array_dimensions = repr_data->inlined_array_dimensions;
            parts->memory                   = (char *)body->cstruct;
            parts->child_objs               = body->child_objs;
            return 1;
        }
        case MVM_REPR_ID_MVMCPPStruct: {
            MVMCPPStructREPRData *repr_data = (MVMCPPStructREPRData *)st->REPR_data;
            MVMCPPStructBody     *body      = (MVMCPPStructBody *)data;
            if (!repr_data) return 0;
            parts->struct_size              = repr_data->struct_size;
            parts->num_attributes           = repr_data->num_attributes;
            parts->attribute_locations      = repr_data->attribute_locations;
            parts->struct_offsets           = repr_data->struct_offsets;
            parts->member_types             = repr_data->member_types;
            parts->inlined_array_dimensions = repr_data->inlined_array_dimensions;
            parts->memory                   = (char *)body->cppstruct;
            parts->child_objs               = body->child_objs;
            return 1;
        }
        case MVM_REPR_ID_MVMCUnion: {
            MVMCUnionREPRData *repr_data = (MVMCUnionREPRData *)st->REPR_data;
            MVMCUnionBody     *body      = (MVMCUnionBody *)data;
            if (!repr_data) return 0;
            parts->struct_size              = repr_data->struct_size;
            parts->num_attributes           = repr_data->num_attributes;
            parts->attribute_locations      = repr_data->attribute_locations;
            parts->struct_offsets           = repr_data->struct_offsets;
            parts->member_types             = repr_data->member_types;
            parts->inlined_array_dimensions = NULL;
            parts->memory                   = (char *)body->cunion;
            parts->child_objs               = body->child_objs;
            return 1;
        }
        default:
            return 0;
    }
}

/* An inlined member of a CStruct, CPPStruct or CUnion (P7): its room is the
 * bytes of the outer's C memory from its offset, which hold the member's
 * bytes; a get answers a view of the room, a bind copies bytes into it. */

/* The room's size in bytes: to the next member's offset, or to the end of
 * the struct for the last member and in a CUnion. */
static MVMint64 inlined_room_size(MVMSTable *st, NativeStructParts *parts, MVMint64 slot) {
    MVMint64 room_start = parts->struct_offsets[slot];
    MVMint64 room_end   = parts->struct_size;
    if (st->REPR->ID != MVM_REPR_ID_MVMCUnion && slot + 1 < parts->num_attributes)
        room_end = parts->struct_offsets[slot + 1];
    return room_end > room_start ? room_end - room_start : 0;
}

/* The length of an inlined array's view: the declared dimension, or, for a
 * type whose dimensions are not known (read from a file without them), the
 * room's length in elements. 0 is "no length" (a flexible array member). */
static MVMint64 inlined_array_length(MVMSTable *st, NativeStructParts *parts, MVMint64 slot,
        MVMCArrayREPRData *array_repr_data) {
    if (parts->inlined_array_dimensions && parts->inlined_array_dimensions[slot] >= 0)
        return parts->inlined_array_dimensions[slot];
    return inlined_room_size(st, parts, slot) / array_repr_data->elem_size;
}

static MVMint32 is_struct_element_kind(MVMint32 elem_kind) {
    return elem_kind == MVM_CARRAY_ELEM_KIND_CSTRUCT || elem_kind == MVM_CARRAY_ELEM_KIND_CPPSTRUCT
        || elem_kind == MVM_CARRAY_ELEM_KIND_CUNION;
}

/* A view of `room`, an object of `member_type` that owns no memory. An array
 * view with a length refuses an index outside it and never grows. */
static MVMObject * make_inlined_view(MVMThreadContext *tc, MVMObject *member_type, void *room,
        MVMint64 array_length) {
    switch (REPR(member_type)->ID) {
        case MVM_REPR_ID_MVMCArray: {
            MVMint32 elem_kind = ((MVMCArrayREPRData *)STABLE(member_type)->REPR_data)->elem_kind;
            MVMObject *view = MVM_nativecall_make_carray(tc, member_type, room);
            if (array_length > 0) {
                MVMCArrayBody *view_body = &((MVMCArray *)view)->body;
                view_body->elems           = (MVMint32)array_length;
                view_body->allocated       = (MVMint32)array_length;
                view_body->length_is_known = 1;
                if (elem_kind != MVM_CARRAY_ELEM_KIND_NUMERIC)
                    view_body->child_objs = (MVMObject **)MVM_calloc(array_length, sizeof(MVMObject *));
            }
            return view;
        }
        case MVM_REPR_ID_MVMCStruct:
            return MVM_nativecall_make_cstruct(tc, member_type, room);
        case MVM_REPR_ID_MVMCPPStruct:
            return MVM_nativecall_make_cppstruct(tc, member_type, room);
        case MVM_REPR_ID_MVMCUnion:
            return MVM_nativecall_make_cunion(tc, member_type, room);
        default:
            MVM_exception_throw_adhoc(tc, "Internal error: an inlined member of a %s",
                REPR(member_type)->name);
    }
}

MVMObject * MVM_nativecall_inlined_get(MVMThreadContext *tc, MVMSTable *st, MVMObject *root,
        void *data, MVMint64 slot) {
    NativeStructParts parts;
    MVMint32   child_index;
    MVMObject *member_type, *view;
    MVMint64   array_length = 0;

    /* The callers are the three REPRs' own get_attribute, after their
     * check for REPR data, so this cannot fail. */
    if (!native_struct_parts(st, data, &parts))
        MVM_oops(tc, "Internal error: an inlined get on a %s without its REPR data", st->REPR->name);
    child_index = parts.attribute_locations[slot] >> MVM_CSTRUCT_ATTR_SHIFT;
    view        = parts.child_objs[child_index];
    if (view)
        return view;

    member_type = parts.member_types[slot];
    if (REPR(member_type)->ID == MVM_REPR_ID_MVMCArray) {
        MVMCArrayREPRData *array_repr_data = (MVMCArrayREPRData *)STABLE(member_type)->REPR_data;
        if (is_struct_element_kind(array_repr_data->elem_kind))
            MVM_exception_throw_adhoc(tc,
                "%s can't perform get on an inlined CArray attribute of struct elements yet",
                st->REPR->name);
        array_length = inlined_array_length(st, &parts, slot, array_repr_data);
    }
    MVMROOT(tc, root) {
        view = make_inlined_view(tc, member_type, parts.memory + parts.struct_offsets[slot], array_length);
    }
    MVM_ASSIGN_REF(tc, &(root->header), parts.child_objs[child_index], view);
    return view;
}

/* Rule 7 (Q1i): after a struct value's bytes were copied into a room, the
 * room's view takes over the value's cached children, member by member, so
 * that what a copied pointer points at keeps its owner. An inlined member's
 * view is made anew over the new room and takes over in turn; one the value
 * has no view of is cleared. */
static void inlined_take_children(MVMThreadContext *tc, MVMObject *target, MVMObject *source) {
    NativeStructParts target_parts, source_parts;
    MVMint64 i;
    if (!native_struct_parts(STABLE(target), OBJECT_BODY(target), &target_parts) || !target_parts.child_objs)
        return;
    if (!native_struct_parts(STABLE(source), OBJECT_BODY(source), &source_parts))
        return;
    for (i = 0; i < target_parts.num_attributes; i++) {
        MVMint32   location    = target_parts.attribute_locations[i];
        MVMint32   child_index = location >> MVM_CSTRUCT_ATTR_SHIFT;
        MVMObject *source_child;
        if ((location & MVM_CSTRUCT_ATTR_MASK) == MVM_CSTRUCT_ATTR_IN_STRUCT)
            continue;
        source_child = source_parts.child_objs ? source_parts.child_objs[child_index] : NULL;
        if (!(location & MVM_CSTRUCT_ATTR_INLINED)) {
            MVM_ASSIGN_REF(tc, &(target->header), target_parts.child_objs[child_index], source_child);
        }
        else if (source_child && IS_CONCRETE(source_child)) {
            MVMObject *new_view;
            MVMint64   array_length = 0;
            if (REPR(source_child)->ID == MVM_REPR_ID_MVMCArray
                    && ((MVMCArray *)source_child)->body.length_is_known)
                array_length = ((MVMCArray *)source_child)->body.elems;
            MVMROOT3(tc, target, source, source_child) {
                new_view = make_inlined_view(tc, target_parts.member_types[i],
                    target_parts.memory + target_parts.struct_offsets[i], array_length);
                MVMROOT(tc, new_view) {
                    if (REPR(new_view)->ID == MVM_REPR_ID_MVMCArray) {
                        MVMCArrayBody *new_body    = &((MVMCArray *)new_view)->body;
                        MVMCArrayBody *source_body = &((MVMCArray *)source_child)->body;
                        MVMint64 j;
                        if (new_body->child_objs && source_body->child_objs)
                            for (j = 0; j < new_body->elems && j < source_body->elems; j++)
                                MVM_ASSIGN_REF(tc, &(new_view->header), new_body->child_objs[j],
                                    source_body->child_objs[j]);
                    }
                    else {
                        inlined_take_children(tc, new_view, source_child);
                    }
                }
            }
            MVM_ASSIGN_REF(tc, &(target->header), target_parts.child_objs[child_index], new_view);
        }
        else {
            target_parts.child_objs[child_index] = NULL;
        }
    }
}

void MVM_nativecall_inlined_bind(MVMThreadContext *tc, MVMSTable *st, MVMObject *root,
        void *data, MVMint64 slot, MVMObject *value) {
    NativeStructParts parts;
    MVMObject  *member_type;
    const char *outer_name, *member_name;
    MVMint32    child_index;
    char       *room;

    /* As in MVM_nativecall_inlined_get: the callers are the three REPRs'
     * own bind_attribute, after their check for REPR data. */
    if (!native_struct_parts(st, data, &parts))
        MVM_oops(tc, "Internal error: an inlined bind on a %s without its REPR data", st->REPR->name);
    member_type = parts.member_types[slot];
    outer_name  = st->REPR->name;
    member_name = REPR(member_type)->name;
    child_index = parts.attribute_locations[slot] >> MVM_CSTRUCT_ATTR_SHIFT;
    room        = parts.memory + parts.struct_offsets[slot];

    if (REPR(value)->ID != REPR(member_type)->ID)
        MVM_exception_throw_adhoc(tc, "Can only store %s attribute in %s slot in %s",
            member_name, member_name, outer_name);
    if (!IS_CONCRETE(value))
        MVM_exception_throw_adhoc(tc, "Cannot store a type object in an inlined %s slot in %s",
            member_name, outer_name);
    if (STABLE(value) != STABLE(member_type))
        MVM_exception_throw_adhoc(tc,
            "Can only store an object of the attribute's own type in an inlined %s slot in %s",
            member_name, outer_name);

    if (REPR(member_type)->ID == MVM_REPR_ID_MVMCArray) {
        MVMCArrayREPRData *array_repr_data = (MVMCArrayREPRData *)STABLE(member_type)->REPR_data;
        MVMCArrayBody     *value_body      = &((MVMCArray *)value)->body;
        MVMuint64          value_elems;
        MVMint64           array_length, room_size, copied_size;
        if (!value_body->managed && !value_body->length_is_known)
            MVM_exception_throw_adhoc(tc,
                "Cannot store a CArray of unknown length in an inlined CArray slot in %s", outer_name);
        value_elems = (MVMuint64)value_body->elems;
        if (is_struct_element_kind(array_repr_data->elem_kind)) {
            /* Q1f: the layout is kept, an access refused; what Rakudo's
             * construction binds (an empty array) is accepted. */
            if (value_elems > 0)
                MVM_exception_throw_adhoc(tc,
                    "%s can't perform bind on an inlined CArray attribute of struct elements yet",
                    outer_name);
            return;
        }
        if (array_repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_NUMERIC) {
            /* Q1h: the elements are pointers their owner would take along;
             * they are set through the view, one by one. */
            if (value_elems > 0)
                MVM_exception_throw_adhoc(tc,
                    "Cannot store a CArray that holds elements in an inlined CArray slot of pointers in %s",
                    outer_name);
            return;
        }
        array_length = inlined_array_length(st, &parts, slot, array_repr_data);
        if (value_elems > (MVMuint64)array_length)
            MVM_exception_throw_adhoc(tc,
                "Cannot store a CArray of %"PRIu64" elements in an inlined CArray slot of %"PRId64" elements in %s",
                value_elems, array_length, outer_name);
        room_size   = inlined_room_size(st, &parts, slot);
        copied_size = (MVMint64)value_elems * array_repr_data->elem_size;
        if (copied_size > room_size)
            copied_size = room_size;
        memmove(room, value_body->storage, copied_size);
        if (room_size > copied_size)
            memset(room + copied_size, 0, room_size - copied_size);
    }
    else {
        NativeStructParts value_parts;
        MVMObject *view;
        /* The value has the member type's STable, so it is a struct when
         * the member is. The composes give an inlined member a type of its
         * kind's REPR and the reader refuses a row that does not (OB188),
         * so neither a row read nor a compose reaches this refusal (the
         * get's text); it is kept, as the get's default case is. */
        if (!native_struct_parts(STABLE(value), OBJECT_BODY(value), &value_parts))
            MVM_exception_throw_adhoc(tc, "Internal error: an inlined member of a %s",
                REPR(member_type)->name);
        memmove(room, value_parts.memory, value_parts.struct_size);
        view = parts.child_objs[child_index];
        if (!view) {
            MVMROOT2(tc, root, value) {
                view = make_inlined_view(tc, member_type, room, 0);
            }
            MVM_ASSIGN_REF(tc, &(root->header), parts.child_objs[child_index], view);
        }
        MVMROOT(tc, root) {
            inlined_take_children(tc, view, value);
        }
    }
}

/* The C memory a concrete wrapper object stands for; *has_pointer is 0 for
 * an object that stands for none (a decoded string, an object of another
 * REPR). */
static void * refresh_child_pointer(MVMObject *child, MVMint32 *has_pointer) {
    *has_pointer = 1;
    switch (REPR(child)->ID) {
        case MVM_REPR_ID_MVMCArray:     return ((MVMCArray *)child)->body.storage;
        case MVM_REPR_ID_MVMCPointer:   return ((MVMCPointer *)child)->body.ptr;
        case MVM_REPR_ID_MVMCStruct:    return ((MVMCStruct *)child)->body.cstruct;
        case MVM_REPR_ID_MVMCPPStruct:  return ((MVMCPPStruct *)child)->body.cppstruct;
        case MVM_REPR_ID_MVMCUnion:     return ((MVMCUnion *)child)->body.cunion;
        default:
            *has_pointer = 0;
            return NULL;
    }
}

/* The objects MVM_nativecall_refresh has still to look at, and the set of
 * those it has entered, so that it enters none twice (an array that holds
 * itself, a ring of structs). Both are outside the collector's heap and
 * are allocated only when the first child is kept. */
typedef struct {
    MVMObject      **pending;
    MVMuint64        pending_count;
    MVMuint64        pending_allocated;
    MVMPtrHashTable  entered;
    MVMint32         entered_built;
} RefreshWork;

static void refresh_work_free(MVMThreadContext *tc, RefreshWork *work) {
    MVM_free(work->pending);
    work->pending = NULL;
    if (work->entered_built) {
        MVM_ptr_hash_demolish(tc, &work->entered);
        work->entered_built = 0;
    }
}

/* Notes that `child` is kept; a child that holds children of its own and was
 * not entered yet goes on the work list. */
static void refresh_keep(MVMThreadContext *tc, RefreshWork *work, MVMObject *root, MVMObject *child) {
    struct MVMPtrHashEntry *entry;
    MVMuint32 child_repr_id;
    if (!IS_CONCRETE(child))
        return;
    child_repr_id = REPR(child)->ID;
    if (child_repr_id != MVM_REPR_ID_MVMCArray && child_repr_id != MVM_REPR_ID_MVMCStruct
            && child_repr_id != MVM_REPR_ID_MVMCPPStruct && child_repr_id != MVM_REPR_ID_MVMCUnion)
        return;
    if (!work->entered_built) {
        MVM_ptr_hash_build(tc, &work->entered);
        work->entered_built = 1;
        MVM_ptr_hash_lvalue_fetch(tc, &work->entered, root)->key = root;
    }
    entry = MVM_ptr_hash_lvalue_fetch(tc, &work->entered, child);
    if (entry->key)
        return;
    entry->key = child;
    if (work->pending_count == work->pending_allocated) {
        work->pending_allocated = work->pending_allocated ? 2 * work->pending_allocated : 16;
        work->pending = MVM_realloc(work->pending, work->pending_allocated * sizeof(MVMObject *));
    }
    work->pending[work->pending_count++] = child;
}

/* Refreshes the cached children of one array or struct; the ones kept go on
 * the work list. */
static void refresh_one(MVMThreadContext *tc, RefreshWork *work, MVMObject *thing) {
    NativeStructParts members;
    if (REPR(thing)->ID == MVM_REPR_ID_MVMCArray) {
        MVMCArrayBody      *body      = (MVMCArrayBody *)OBJECT_BODY(thing);
        MVMCArrayREPRData  *repr_data = (MVMCArrayREPRData *)STABLE(thing)->REPR_data;
        void              **storage   = (void **) body->storage;
        MVMint64            i;

        /* No need to check for numbers. They're stored directly in the array. */
        if (!repr_data || repr_data->elem_kind == MVM_CARRAY_ELEM_KIND_NUMERIC || !body->child_objs)
            return;

        for (i = 0; i < body->elems; i++) {
            MVMObject *child = body->child_objs[i];
            void *element_pointer; /* What the element holds in the C storage. */
            void *child_pointer;   /* What the cached object stands for. */
            MVMint32 has_pointer;

            /* Ignore elements where we haven't generated an object. */
            if (!child)
                continue;

            element_pointer = storage[i];
            if (repr_data->elem_kind == MVM_CARRAY_ELEM_KIND_STRING) {
                /* A concrete string is a decoded copy: decode again what C
                 * left. A type object stays while the element is NULL. */
                if (IS_CONCRETE(child) || element_pointer)
                    body->child_objs[i] = NULL;
                continue;
            }
            if (repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_CARRAY
                    && repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_CPOINTER
                    && repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_CSTRUCT
                    && repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_CPPSTRUCT
                    && repr_data->elem_kind != MVM_CARRAY_ELEM_KIND_CUNION) {
                refresh_work_free(tc, work);
                MVM_exception_throw_adhoc(tc,
                    "Fatal error: bad elem_kind (%d) in CArray write barrier",
                    repr_data->elem_kind);
            }
            if (IS_CONCRETE(child)) {
                child_pointer = refresh_child_pointer(child, &has_pointer);
                if (!has_pointer || child_pointer != element_pointer)
                    body->child_objs[i] = NULL;
                else
                    refresh_keep(tc, work, thing, child);
            }
            else if (element_pointer) {
                body->child_objs[i] = NULL;
            }
        }
    }
    else if (native_struct_parts(STABLE(thing), OBJECT_BODY(thing), &members)) {
        const char *repr_name = REPR(thing)->name;
        MVMint64 i;

        if (!members.child_objs)
            return;

        for (i = 0; i < members.num_attributes; i++) {
            MVMint32   location = members.attribute_locations[i];
            MVMint32   kind     = location & MVM_CSTRUCT_ATTR_MASK;
            MVMint32   slot     = location >> MVM_CSTRUCT_ATTR_SHIFT;
            MVMObject *child;
            char      *slot_address; /* The member's address in the C memory. */
            void      *child_pointer;
            MVMint32   has_pointer;

            if (kind == MVM_CSTRUCT_ATTR_IN_STRUCT)
                continue;
            if (kind == MVM_CSTRUCT_ATTR_MASK) {
                refresh_work_free(tc, work);
                MVM_exception_throw_adhoc(tc,
                    "Fatal error: bad kind (%d) in %s write barrier",
                    kind, repr_name);
            }
            child = members.child_objs[slot];
            if (!child)
                continue;

            slot_address = members.memory + members.struct_offsets[i];
            if (kind == MVM_CSTRUCT_ATTR_STRING) {
                /* A concrete string is a decoded copy that owns nothing. */
                if (IS_CONCRETE(child) || *(void **)slot_address)
                    members.child_objs[slot] = NULL;
            }
            else if (location & MVM_CSTRUCT_ATTR_INLINED) {
                /* A view of the member's room in this struct's memory. */
                child_pointer = IS_CONCRETE(child) ? refresh_child_pointer(child, &has_pointer) : NULL;
                if (IS_CONCRETE(child) && has_pointer && child_pointer == (void *)slot_address)
                    refresh_keep(tc, work, thing, child);
                else
                    members.child_objs[slot] = NULL;
            }
            else if (IS_CONCRETE(child)) {
                /* A pointer member: kept while the slot holds the pointer
                 * the child stands for. */
                child_pointer = refresh_child_pointer(child, &has_pointer);
                if (has_pointer && child_pointer == *(void **)slot_address)
                    refresh_keep(tc, work, thing, child);
                else
                    members.child_objs[slot] = NULL;
            }
            else if (*(void **)slot_address) {
                /* A type object stays while the slot is NULL. */
                members.child_objs[slot] = NULL;
            }
        }
    }
}

/* Write-barriers a dyncall object so that delayed changes to the C-side of
 * objects are propagated to the HLL side. All CArray and CStruct arguments to
 * C functions are write-barriered automatically, so this should be necessary
 * only in the rarest of cases.
 *
 * A cached child is dropped only when the C memory says it is no longer what
 * the member or element is: a pointer member or element whose pointer C
 * replaced; a concrete string, which is a decoded copy; a type object whose
 * slot is no longer NULL. Every other child is kept, and so is what it owns
 * (an array bound in Raku is its storage's only owner), and is refreshed in
 * turn. The function is a loop over a work list and enters no object twice;
 * it allocates nothing from the collector's heap. */
void MVM_nativecall_refresh(MVMThreadContext *tc, MVMObject *cthingy) {
    RefreshWork work;
    if (!IS_CONCRETE(cthingy))
        return;
    work.pending           = NULL;
    work.pending_count     = 0;
    work.pending_allocated = 0;
    work.entered_built     = 0;
    refresh_one(tc, &work, cthingy);
    while (work.pending_count > 0)
        refresh_one(tc, &work, work.pending[--work.pending_count]);
    refresh_work_free(tc, &work);
}

typedef struct ResolverData {
    MVMObject *site;
} ResolverData;
static void callback_invoke(MVMThreadContext *tc, void *data) {
    /* Invoke the coderef, to set up the nested interpreter. */
    ResolverData *r = (ResolverData*)data;
    MVMNativeCallBody *body = MVM_nativecall_get_nc_body(tc, r->site);
    MVMCallStackArgsFromC *args_record = MVM_callstack_allocate_args_from_c(tc,
            MVM_callsite_get_common(tc, MVM_CALLSITE_ID_OBJ));
    args_record->args.source[0].o = body->resolve_lib_name_arg;
    MVM_frame_dispatch(tc, body->resolve_lib_name, args_record->args, -1);

    /* Ensure we exit interp after callback. */
    tc->thread_entry_frame = tc->cur_frame;
}
void MVM_nativecall_restore_library(MVMThreadContext *tc, MVMNativeCallBody *body, MVMObject *root) {
    if (body->resolve_lib_name && !MVM_is_null(tc, body->resolve_lib_name_arg)) {
        MVMRegister res = {NULL};
        ResolverData data = {root};

        MVM_interp_run_nested(tc, callback_invoke, &data, &res);

        /* Handle return value. */
        if (res.o) {
            MVMContainerSpec const *contspec = STABLE(res.o)->container_spec;
            if (contspec && contspec->fetch_never_invokes)
                contspec->fetch(tc, res.o, &res);
        }

        body->lib_name = MVM_string_utf8_encode_C_string(tc, MVM_repr_get_str(tc, res.o));
    }
    if (body->lib_name && body->sym_name && !body->lib_handle) {
        MVM_nativecall_setup(tc, body, 0);
    }
}
