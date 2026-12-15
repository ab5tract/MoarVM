/* This represents the root of the serialization data; everything hangs
 * off this. In read mode, we don't do much besides populate and then
 * read this. In write mode, however, the tables and data chunks will be
 * filled out and grown as needed. */
struct MVMSerializationRoot {
    /* The version of the serialization format. */
    MVMint32 version;

    /* How many parameterized type intern entries we have */
    MVMint32  num_param_interns;

    /* The SC we're serializing/deserializing. */
    MVMSerializationContext *sc;

    /* List of the serialization context objects that we depend on. */
    MVMSerializationContext **dependent_scs;

    /* The number of dependencies, as well as a pointer to the
     * dependencies table. */
    char     *dependencies_table;
    MVMuint32 num_dependencies;

    /* The number of STables, as well as pointers to the STables
     * table and data chunk. */
    MVMint32  num_stables;
    char     *stables_table;
    char     *stables_data;

    /* The number of objects, as well as pointers to the objects
     * table and data chunk. */
    char     *objects_table;
    char     *objects_data;
    MVMint32  num_objects;

    /* The number of closures, as we as a pointer to the closures
     * table. */
    MVMint32  num_closures;
    char     *closures_table;

    /* The number of contexts (e.g. frames), as well as pointers to
     * the contexts table and data chunk. */
    char     *contexts_table;
    char     *contexts_data;
    MVMuint32 num_contexts;

    /* The number of repossessions and pointer to repossessions table. */
    MVMint32  num_repos;
    char     *repos_table;

    /* The the data segment containing them parameterized type intern entries */
    char     *param_interns_data;

    /* Array of strings making up the string heap we are constructing. If we
     * are reading, this will either contain a string heap array or be NULL
     * and the next field will be set. */
    MVMObject *string_heap;

    /* The compilation unit whose string heap we will use to locate strings.
     * This must be set of string_heap about is set to NULL. */
    MVMCompUnit *string_comp_unit;
};

/* Indexes the deserializer still has to work on. */
struct MVMDeserializeWorklist {
    MVMuint32 *indexes;
    MVMuint32  num_indexes;
    MVMuint32  alloc_indexes;
};

/* Represents the serialization reader and the various functions available
 * on it. */
struct MVMSerializationReader {
    /* Serialization root data. */
    MVMSerializationRoot root;

    /* Current offsets for the data chunks (also correspond to the amount of
     * data written in to them). */
    MVMint32 stables_data_offset;
    MVMint32 objects_data_offset;
    MVMint32 contexts_data_offset;
    MVMint32 param_interns_data_offset;

    /* Where the STable row being read ends: the start of the next row, or
     * the end of the STables data for the last row. A struct REPR's row has
     * a tail there that an earlier reader never reaches (Q1g (i-b)). */
    MVMint32 stables_row_end;

    /* Limits up to where we can read stables, objects and contexts data. */
    char *stables_data_end;
    char *objects_data_end;
    char *contexts_data_end;
    char *param_interns_data_end;

    /* Where to find details related to the current buffer we're reading from:
     * the buffer pointer itself, the current offset and the amount that is
     * allocated. These are all pointers back into this data structure. */
    char     **cur_read_buffer;
    MVMint32  *cur_read_offset;
    char     **cur_read_end;

    /* List of code objects (static first, then all the closures). */
    MVMObject *codes_list;

    /* Number of static code objects. */
    MVMuint32 num_static_codes;

    /* Whether we're already working on these worklists. */
    AO_t working;

    /* Array of contexts (num_contexts in length). */
    MVMFrame **contexts;

    /* Set of current worklists, for things we need to fully desrialize. When
     * they are all empty, the current (usually lazy) deserialization work is
     * done, and we have the required object graph. */
    MVMDeserializeWorklist wl_objects;
    MVMDeserializeWorklist wl_stables;

    /* The slots of the context's objects and STables that the current run
     * of the work lists stubbed (stub_object, stub_stable). A run begins
     * when an entry raises the working count from 0 and ends when the work
     * loop that entry runs returns, with every slot it stubbed read; these
     * are emptied then. A slot a repossession filled is not in them: it
     * holds what another context had. A refusal empties the slots in them
     * (free_reader), so that no lookup is handed a stub the run did not
     * finish (OB78). */
    MVMDeserializeWorklist run_stubbed_objects;
    MVMDeserializeWorklist run_stubbed_stables;

    /* The slots of the context's list of code objects (codes_list) that
     * the current run put a closure into (deserialize_closure), which
     * does so before it reads the rest of the closure's row. Ended and
     * emptied as the two lists above (OB194). */
    MVMDeserializeWorklist run_stored_closures;

    /* The current object we're deserializing. */
    MVMObject *current_object;

    /* Repossession conflicts list, so the lazy demand path records
     * conflict backups on the same list the main repossess loop uses. */
    MVMObject *repo_conflicts;

    /* Nonzero from reader setup until the repossession loops have
     * populated every repossession target slot. While set, lazy object
     * demands consult the repossession table ahead of interning or
     * stubbing. */
    AO_t repossessing;

    /* The data, which we may want to free when the SC goes away; a flag
     * indicates when it should be. */
    char      *data;
    MVMuint32  data_needs_free;
};

/* An entry into the reader: MVM_serialization_deserialize, or a demand of an
 * object, an STable or a code object. For the time of the call an entry
 * raises the thread's count of allocations in the second generation and the
 * reader's working count, holds the serialization context's mutex (a demand)
 * and moves the reader's read position; and what it calls can throw. An
 * exception does not return through the C stack, so each entry leaves this
 * record of what it found in the thread context, and the exception code puts
 * back what lives on after the reader and removes the reader
 * (MVM_serialization_unwind_reader_entries). */
struct MVMSerializationReaderEntry {
    /* The body of the serialization context (it does not move), and the
     * reader the context had when the entry began. A failed deserialization
     * frees the reader and takes it off the context, and so does an
     * exception that leaves the entry; then the entries still open that
     * have this reader are set to NULL. */
    MVMSerializationContextBody *sc_body;
    MVMSerializationReader      *reader;

    /* What the entry found. */
    MVMuint32   saved_allocate_in_gen2;

    /* A demand of an STable clears the STable's entry of the context's
     * param_intern_st_lookup while it reads the parameterization, against
     * endless recursion: the index of that entry and the value to put back,
     * or an index of -1. */
    MVMint64    cleared_param_intern_st_index;
    MVMuint32   cleared_param_intern_st_value;

    /* Whether the entry holds the context's mutex. */
    MVMuint8    holds_sc_mutex;

    /* The entry this one is inside of, if any. */
    MVMSerializationReaderEntry *outer_entry;
};

/* Represents the serialization writer and the various functions available
 * on it. */
struct MVMSerializationWriter {
    /* Serialization root data. */
    MVMSerializationRoot root;

    /* The code refs we're working through/adding to. */
    MVMObject *codes_list;

    /* Frames that we're to serialize, along with memory management. */
    MVMFrame **contexts_list;
    MVMuint32 num_contexts;
    MVMuint32 alloc_contexts;

    /* Current position in the stables, objects and contexts lists. */
    MVMuint64 stables_list_pos;
    MVMuint64 objects_list_pos;
    MVMuint64 contexts_list_pos;

    /* Hash of strings we've already seen while serializing to the index they
     * are placed at in the string heap. */
    MVMObject *seen_strings;

    /* Amount of memory allocated for various things. */
    MVMuint32 dependencies_table_alloc;
    MVMuint32 stables_table_alloc;
    MVMuint32 stables_data_alloc;
    MVMuint32 objects_table_alloc;
    MVMuint32 objects_data_alloc;
    MVMuint32 closures_table_alloc;
    MVMuint32 contexts_table_alloc;
    MVMuint32 contexts_data_alloc;
    MVMuint32 repos_table_alloc;
    MVMuint32 param_interns_data_alloc;

    /* Current offsets for the data chunks (also correspond to the amount of
     * data written in to them). */
    MVMuint32 stables_data_offset;
    MVMuint32 objects_data_offset;
    MVMuint32 contexts_data_offset;
    MVMuint32 param_interns_data_offset;

    /* Where to find details related to the current buffer we're writing in
     * to: the buffer pointer itself, the current offset and the amount that
     * is allocated. These are all pointers back into this data structure. */
    char      **cur_write_buffer;
    MVMuint32  *cur_write_offset;
    MVMuint32  *cur_write_limit;
};

/* Frees a writer and the blocks it owns: the list of contexts, the list of
 * dependencies and the tables. Both ends of a serialization call this, the
 * one that returns (MVM_serialization_serialize) and the one that an
 * exception abandons (MVM_serialization_unwind_writer), so that a block
 * added to the writer is freed on both. The writer roots nothing: the
 * collector does not know of it, and what it points to in the collector's
 * heap (the serialization context, the list of code objects, the string
 * heap, the hash of the strings seen, the frames of the contexts) is
 * neither kept alive by it nor touched here. */
MVM_STATIC_INLINE void MVM_serialization_free_writer(MVMSerializationWriter *writer) {
    MVM_free(writer->contexts_list);
    MVM_free(writer->root.dependent_scs);
    MVM_free(writer->root.dependencies_table);
    MVM_free(writer->root.stables_table);
    MVM_free(writer->root.stables_data);
    MVM_free(writer->root.objects_table);
    MVM_free(writer->root.objects_data);
    MVM_free(writer->root.closures_table);
    MVM_free(writer->root.contexts_table);
    MVM_free(writer->root.contexts_data);
    MVM_free(writer->root.param_interns_data);
    MVM_free(writer->root.repos_table);
    MVM_free(writer);
}

/* For the exception code: frees the writer that the thread is inside of, if
 * any. An exception does not return through the C stack, so
 * MVM_serialization_serialize leaves its writer in the thread context for
 * the time of the call, and an exception that abandons the call frees the
 * writer here, whatever threw (a REPR's serialize, a demand of the reader,
 * the writer itself). A writer below a nested runloop is not in the thread
 * context while that runloop runs. */
MVM_STATIC_INLINE void MVM_serialization_unwind_writer(MVMThreadContext *tc) {
    MVMSerializationWriter *writer = tc->serialization_writer;
    if (writer) {
        tc->serialization_writer = NULL;
        MVM_serialization_free_writer(writer);
    }
}

/* Core serialize and deserialize functions. */
void MVM_serialization_deserialize(MVMThreadContext *tc, MVMSerializationContext *sc,
    MVMObject *string_heap, MVMObject *codes_static, MVMObject *repo_conflicts,
    MVMString *data);
MVMString * MVM_sha1(MVMThreadContext *tc, MVMString *str);
MVMObject * MVM_serialization_serialize(MVMThreadContext *tc, MVMSerializationContext *sc,
    MVMObject *empty_string_heap, MVMObject *type);

/* Functions for demanding an object/STable/code be made available (that is,
 * by lazily deserializing it). */
MVMObject * MVM_serialization_demand_object(MVMThreadContext *tc, MVMSerializationContext *sc, MVMint64 idx);
MVMSTable * MVM_serialization_demand_stable(MVMThreadContext *tc, MVMSerializationContext *sc, MVMint64 idx);
MVMObject * MVM_serialization_demand_code(MVMThreadContext *tc, MVMSerializationContext *sc, MVMint64 idx);

/* For the exception code: puts back what the entries into the reader that
 * the thread is inside of changed. */
void MVM_serialization_unwind_reader_entries(MVMThreadContext *tc);

/* Frees the blocks a reader owns (not the reader itself). */
void MVM_serialization_free_reader_blocks(MVMThreadContext *tc, MVMSerializationReader *reader);

/* Reader/writer functions. */
MVMint64 MVM_serialization_read_int64(MVMThreadContext *tc, MVMSerializationReader *reader);
MVMint64 MVM_serialization_read_int(MVMThreadContext *tc, MVMSerializationReader *reader);
MVMnum64 MVM_serialization_read_num(MVMThreadContext *tc, MVMSerializationReader *reader);
MVMString * MVM_serialization_read_str(MVMThreadContext *tc, MVMSerializationReader *reader);
void * MVM_serialization_read_ptr(MVMThreadContext *tc, MVMSerializationReader *reader, size_t *size);
char * MVM_serialization_read_cstr(MVMThreadContext *tc, MVMSerializationReader *reader, size_t *len);
MVM_PUBLIC MVMObject * MVM_serialization_read_ref(MVMThreadContext *tc, MVMSerializationReader *reader);
MVMSTable * MVM_serialization_read_stable_ref(MVMThreadContext *tc, MVMSerializationReader *reader);
MVMint32 MVM_serialization_layout_differs(MVMThreadContext *tc, MVMuint32 repr_id,
    void *held_REPR_data, void *read_REPR_data);
void MVM_serialization_force_stable(MVMThreadContext *tc, MVMSerializationReader *reader, MVMSTable *st);
void MVM_serialization_write_int(MVMThreadContext *tc, MVMSerializationWriter *writer, MVMint64 value);
void MVM_serialization_write_num(MVMThreadContext *tc, MVMSerializationWriter *writer, MVMnum64 value);
void MVM_serialization_write_str(MVMThreadContext *tc, MVMSerializationWriter *writer, MVMString *value);
void MVM_serialization_write_ptr(MVMThreadContext *tc, MVMSerializationWriter *writer, const void *ptr, size_t size);
void MVM_serialization_write_cstr(MVMThreadContext *tc, MVMSerializationWriter *writer, const char *cstr);
MVM_PUBLIC void MVM_serialization_write_ref(MVMThreadContext *tc, MVMSerializationWriter *writer, MVMObject *ref);
void MVM_serialization_write_stable_ref(MVMThreadContext *tc, MVMSerializationWriter *writer, MVMSTable *st);
