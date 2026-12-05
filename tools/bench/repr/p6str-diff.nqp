# The P6str differential program (spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7 item 2).
#
# Drives every function of src/6model/reprs/P6str.c that nqp can reach, with
# fixed inputs: compose (which does nothing); the storage spec operations;
# box, unbox and decont of the empty string, short strings, a string with
# combining characters, long strings of each internal form and the null
# string; isstr; clone; string attributes inside a P6opaque object; boxes
# held across collections, and old objects given new strings in each of the
# two ways that reach P6str (the mark, and the write barriers of set_str and
# copy_to), each read back after the nursery has been written over; and the
# same operations in loops long enough to be specialised and compiled.
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# A string is printed as its length in graphemes, its first code points and
# the SHA-1 of its text, or as <null>. Nothing in the output varies from run
# to run: no addresses, no object ids, no hash iteration, no timings.
# tools/bench/repr/diff.sh --programs=p6 runs it on two builds and compares
# the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/p6-differential.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6str-diff.nqp
#
# The loops are compiled from source text at run time, one copy per type, for
# the reason given in p6int-diff.nqp.

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

# ---------------------------------------------------------------- the types

sub new_str_type(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6str');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
sub spec_of($type) {
    'prim=' ~ nqp::objprimspec($type) ~ ' bits=' ~ nqp::objprimbits($type) ~ ' unsigned=' ~ nqp::objprimunsigned($type)
}

# As in p6int-diff.nqp: a box that is read is put into this array and taken
# out again first, so that the specialiser does not replace the read by the
# string that went into the box (OB29); here every read then goes to the box.
my @hiding_place := nqp::list(nqp::null());
sub hide($box) {
    nqp::bindpos(@hiding_place, 0, $box);
    nqp::atpos(@hiding_place, 0)
}
sub box_str(str $value, $type) { hide(nqp::box_s($value, $type)) }

# A string as text that does not vary: graphemes, up to four first code
# points, SHA-1.
sub show(str $value) {
    if nqp::isnull_s($value) { return '<null>' }
    my int $grapheme_count := nqp::chars($value);
    my @codes := nqp::list_s();
    my int $position := 0;
    while $position < $grapheme_count && $position < 4 {
        nqp::push_s(@codes, ~nqp::ord($value, $position));
        $position++;
    }
    "chars=$grapheme_count ords=[" ~ nqp::join(',', @codes) ~ '] sha1=' ~ nqp::sha1($value)
}
sub reads_of($box) { 'unbox_s=' ~ show(nqp::unbox_s($box)) ~ ' decont_s=' ~ show(nqp::decont_s($box)) }

# ------------------------------------------------------------------ compose

my $composed_type := new_str_type('composed');
t('compose.fresh.spec', { spec_of(new_str_type('fresh')) });
t('compose.empty', { nqp::composetype($composed_type, nqp::hash()); spec_of($composed_type) });
t('compose.null', { nqp::composetype($composed_type, nqp::null()); spec_of($composed_type) });
t('compose.integer', { nqp::composetype($composed_type, nqp::hash('integer', nqp::hash('bits', 8, 'unsigned', 1))); spec_of($composed_type) });
t('compose.float', { nqp::composetype($composed_type, nqp::hash('float', nqp::hash('bits', 32))); spec_of($composed_type) });
t('compose.notahash', { nqp::composetype($composed_type, 42); spec_of($composed_type) });
t('compose.result', { nqp::eqaddr(nqp::composetype($composed_type, nqp::hash()), $composed_type) });
t('compose.then.use', { reads_of(box_str('after compose', $composed_type)) });

# ------------------------------------------------- the types of the matrix

my @matrix_types := nqp::list();
nqp::push(@matrix_types, 'own'); nqp::push(@matrix_types, new_str_type('own'));
nqp::push(@matrix_types, 'composed'); nqp::push(@matrix_types, $composed_type);
nqp::push(@matrix_types, 'bootstr'); nqp::push(@matrix_types, nqp::bootstr());
nqp::push(@matrix_types, 'nqpstr'); nqp::push(@matrix_types, str);

# The strings: empty; short; with combining characters (a synthetic
# grapheme) and a character outside the BMP; long ones in each form the VM
# stores strings in (8-bit, 32-bit, a repetition, a concatenation, a
# substring); and the null string.
my @value_names := nqp::list_s();
my @values := nqp::list_s();
sub value(str $name, str $value) { nqp::push_s(@value_names, $name); nqp::push_s(@values, $value) }
my str $long_repetition := nqp::x('abcdefghij', 5000);
my str $long_wide := nqp::x("\x[3b1]\x[3b2]\x[3b3]", 3000);
value('empty', '');
value('short', 'short');
value('one.char', 'x');
value('combining', "e\x[301]\x[323] and o\x[308]");
value('astral', "\x[1F600] face");
value('newlines', "line 1\nline 2\r\nline 3");
value('long.repetition', $long_repetition);
value('long.wide', $long_wide);
value('long.concatenation', $long_repetition ~ ' and ' ~ $long_wide ~ ' and ' ~ 'tail');
value('long.substring', nqp::substr($long_repetition, 12345, 23456));
value('long.flat', nqp::join('', nqp::split('', nqp::substr($long_repetition, 0, 3000))));
value('number.text', ~1234567890123);
value('null', nqp::null_s());

# ---------------------------------------------- the storage spec operations

my int $matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("spec.$type_name.type", { spec_of($type) });
    t("spec.$type_name.box", { spec_of(box_str('text', $type)) });
    $matrix_index := $matrix_index + 2;
}
t('spec.literal', { spec_of('text') });

# --------------------------------------------------- box, unbox and decont

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my str $value := nqp::atpos_s(@values, $value_index);
        t("value.$type_name." ~ nqp::atpos_s(@value_names, $value_index), { reads_of(box_str($value, $type)) });
        $value_index++;
    }
    t("value.$type_name.typeobject.unbox_s", { show(nqp::unbox_s($type)) });
    t("value.$type_name.typeobject.decont_s", { show(nqp::decont_s($type)) });
    t("value.$type_name.create", { reads_of(hide(nqp::create($type))) });
    $matrix_index := $matrix_index + 2;
}

# The box functions P6str does not have, and the other tables' defaults.
my $kind_type := new_str_type('kind');
my $kind_box := box_str('kind text', $kind_type);
t('kind.box_i', { nqp::box_i(1, $kind_type); 'boxed' });
t('kind.box_u', { my uint $unsigned_value := 1; nqp::box_u($unsigned_value, $kind_type); 'boxed' });
t('kind.box_n', { nqp::box_n(1.5e0, $kind_type); 'boxed' });
t('kind.unbox_i', { nqp::unbox_i($kind_box) });
t('kind.unbox_u', { my uint $unsigned_read := nqp::unbox_u($kind_box); my int $read_bits := $unsigned_read; $read_bits });
t('kind.unbox_n', { nqp::unbox_n($kind_box) });
t('kind.decont_i', { nqp::decont_i($kind_box) });
t('kind.decont_u', { my uint $unsigned_read := nqp::decont_u($kind_box); my int $read_bits := $unsigned_read; $read_bits });
t('kind.decont_n', { nqp::decont_n($kind_box) });
t('kind.getattr', { nqp::getattr($kind_box, $kind_type, '$!value'); 'read' });
t('kind.atpos', { nqp::atpos($kind_box, 0); 'read' });
t('kind.atkey', { nqp::atkey($kind_box, 'key'); 'read' });
t('kind.elems', { nqp::elems($kind_box) });
t('kind.reprname', { nqp::reprname($kind_box) ~ ' ' ~ nqp::reprname($kind_type) });

# -------------------------------------------------------------------- isstr

my $int_type_for_isstr := nqp::newtype(nqp::null(), 'P6int');
t('isstr.box', { nqp::isstr($kind_box) });
t('isstr.typeobject', { nqp::isstr($kind_type) });
t('isstr.bootstr.box', { nqp::isstr(box_str('text', nqp::bootstr())) });
t('isstr.bootstr.typeobject', { nqp::isstr(nqp::bootstr()) });
t('isstr.literal', { nqp::isstr('text') });
t('isstr.nullstring.box', { nqp::isstr(box_str(nqp::null_s(), $kind_type)) });
t('isstr.intbox', { nqp::isstr(nqp::box_i(1, $int_type_for_isstr)) });
t('isstr.intliteral', { nqp::isstr(1) });
t('isstr.numliteral', { nqp::isstr(1.5e0) });
t('isstr.list', { nqp::isstr(nqp::list()) });
t('isstr.null', { nqp::isstr(nqp::null()) });
t('isstr.isint.isnum.box', { nqp::isint($kind_box) ~ ' ' ~ nqp::isnum($kind_box) });

# -------------------------------------------------------------------- clone

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("clone.$type_name", {
        my $box := box_str($long_wide, $type);
        my $clone := nqp::clone($box);
        'same=' ~ nqp::eqaddr($box, $clone) ~ ' sametype=' ~ nqp::eqaddr(nqp::what($box), nqp::what($clone))
            ~ ' ' ~ reads_of($clone) ~ ' original ' ~ reads_of($box)
    });
    t("clone.$type_name.nullstring", { reads_of(nqp::clone(box_str(nqp::null_s(), $type))) });
    t("clone.$type_name.typeobject", { nqp::eqaddr(nqp::clone($type), $type) });
    $matrix_index := $matrix_index + 2;
}

# ------------------------------------------ attributes of a P6opaque object

sub attribute(str $name, $type) { nqp::hash('name', $name, 'type', $type) }
sub opaque_class(str $debug_name, @attributes) {
    my $class := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($class, $debug_name);
    nqp::composetype($class, nqp::hash('attribute', nqp::list(nqp::list($class, @attributes, nqp::list()))));
    $class
}
my $int8_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($int8_type, nqp::hash('integer', nqp::hash('bits', 8)));
my @str_attributes := nqp::list_s('$!first', '$!second', '$!third');
my $second_attribute_type := new_str_type('second');
my $attributes_class := opaque_class('Attributes', nqp::list(
    nqp::hash('name', '$!head'),
    attribute('$!first', str),
    attribute('$!byte', $int8_type),
    attribute('$!second', $second_attribute_type),
    attribute('$!number', num),
    attribute('$!third', nqp::bootstr()),
    nqp::hash('name', '$!tail'),
));
sub all_attributes_of($object) {
    my $head := nqp::getattr($object, $attributes_class, '$!head');
    my $tail := nqp::getattr($object, $attributes_class, '$!tail');
    'head=' ~ (nqp::isnull($head) ?? '<null>' !! $head)
        ~ ' first=' ~ show(nqp::getattr_s($object, $attributes_class, '$!first'))
        ~ ' byte=' ~ nqp::getattr_i($object, $attributes_class, '$!byte')
        ~ ' second=' ~ show(nqp::getattr_s($object, $attributes_class, '$!second'))
        ~ ' number=' ~ nqp::getattr_n($object, $attributes_class, '$!number')
        ~ ' third=' ~ show(nqp::getattr_s($object, $attributes_class, '$!third'))
        ~ ' tail=' ~ (nqp::isnull($tail) ?? '<null>' !! $tail)
}
my $attributes_object := nqp::create($attributes_class);
t('opaque.fresh', { all_attributes_of($attributes_object) });
t('opaque.others.bound', {
    nqp::bindattr($attributes_object, $attributes_class, '$!head', 'head');
    nqp::bindattr_i($attributes_object, $attributes_class, '$!byte', -86);
    nqp::bindattr_n($attributes_object, $attributes_class, '$!number', 2.5e0);
    nqp::bindattr($attributes_object, $attributes_class, '$!tail', 'tail');
    all_attributes_of($attributes_object)
});
my int $attribute_index := 0;
while $attribute_index < nqp::elems(@str_attributes) {
    my str $attribute_name := nqp::atpos_s(@str_attributes, $attribute_index);
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my str $value := nqp::atpos_s(@values, $value_index);
        t('opaque.' ~ nqp::substr($attribute_name, 2) ~ '.' ~ nqp::atpos_s(@value_names, $value_index), {
            nqp::bindattr_s($attributes_object, $attributes_class, $attribute_name, $value);
            all_attributes_of($attributes_object)
        });
        $value_index++;
    }
    $attribute_index++;
}
t('opaque.rebound', {
    nqp::bindattr_s($attributes_object, $attributes_class, '$!first', 'first');
    nqp::bindattr_s($attributes_object, $attributes_class, '$!second', $long_wide);
    nqp::bindattr_s($attributes_object, $attributes_class, '$!third', 'third');
    all_attributes_of($attributes_object)
});
t('opaque.clone', { all_attributes_of(nqp::clone($attributes_object)) });
t('opaque.kind.getattr_i', { nqp::getattr_i($attributes_object, $attributes_class, '$!first') });
t('opaque.kind.getattr_n', { nqp::getattr_n($attributes_object, $attributes_class, '$!first') });
t('opaque.kind.bindattr_i', { nqp::bindattr_i($attributes_object, $attributes_class, '$!first', 1); 'bound' });
t('opaque.kind.bindattr_n', { nqp::bindattr_n($attributes_object, $attributes_class, '$!first', 1.5e0); 'bound' });
t('opaque.kind.getattr', {
    my $boxed := nqp::getattr($attributes_object, $attributes_class, '$!second');
    'isstr=' ~ nqp::isstr($boxed) ~ ' of.attribute.type=' ~ nqp::eqaddr(nqp::what($boxed), $second_attribute_type) ~ ' ' ~ reads_of($boxed)
});

# ---------------------------------------------------------- the collector

# Strings made at run time, so that each is a new object in the nursery.
sub fresh_string(int $number) { 'string ' ~ $number ~ ' ' ~ nqp::x('z', $number % 40) }
# The SHA-1 of what a list of boxes holds, in order.
sub digest_of_boxes(@boxes) {
    my @texts := nqp::list_s();
    my int $box_index := 0;
    while $box_index < nqp::elems(@boxes) {
        my str $text := nqp::unbox_s(nqp::atpos(@boxes, $box_index));
        nqp::push_s(@texts, nqp::isnull_s($text) ?? '<null>' !! $text);
        $box_index++;
    }
    nqp::elems(@boxes) ~ ' boxes sha1=' ~ nqp::sha1(nqp::join('|', @texts))
}

# A reference the collector was not told about (no mark, or no write barrier)
# keeps pointing at the place its string had before the collection, and that
# place keeps its bytes until something else is allocated there: a read
# straight after a collection still finds the string. So the cases below that
# are named `overwritten` collect, allocate several nurseries' worth of
# objects (the nursery is 16 MB unless the build says otherwise; 140,000
# objects of 60 attributes are about 70 MB), collect again and only then
# read. Each object is stored into a slot, so that the specialiser cannot
# drop the allocation as unused. (traces/llm/bench/p6-differential.md records
# which change to P6str.c each case catches.)
my @junk_attributes := nqp::list();
my int $junk_attribute_number := 0;
while $junk_attribute_number < 60 {
    nqp::push(@junk_attributes, nqp::hash('name', '$!junk' ~ $junk_attribute_number));
    $junk_attribute_number++;
}
my $junk_class := opaque_class('Junk', @junk_attributes);
my @junk_slot := nqp::list(nqp::null());
sub overwrite_nursery() {
    my int $junk_number := 0;
    while $junk_number < 140000 {
        nqp::bindpos(@junk_slot, 0, nqp::create($junk_class));
        $junk_number++;
    }
    nqp::bindpos(@junk_slot, 0, nqp::null());
}
sub collect_and_overwrite() {
    nqp::force_gc();
    overwrite_nursery();
    nqp::force_gc();
}

# Boxes held while the collector runs: the mark keeps each string alive, and
# the box still reads it after both have moved.
my $collected_type := new_str_type('collected');
my @held_boxes := nqp::list();
t('gc.boxes.made', {
    my int $number := 0;
    while $number < 3000 {
        nqp::push(@held_boxes, nqp::box_s($number % 97 == 0 ?? nqp::null_s() !! fresh_string($number), $collected_type));
        nqp::force_gc() if $number % 500 == 499;
        $number++;
    }
    digest_of_boxes(@held_boxes)
});
t('gc.boxes.after.one.collection', { nqp::force_gc(); digest_of_boxes(@held_boxes) });
t('gc.boxes.after.three.collections', { nqp::force_gc(); nqp::force_gc(); digest_of_boxes(@held_boxes) });
# New boxes again, made in a routine that has returned, so that only the
# boxes refer to the strings. They are read after the nursery was written
# over (boxes and strings have moved by then), and again after a second time.
sub make_held_boxes(int $first_number) {
    @held_boxes := nqp::list();
    my int $number := $first_number;
    while $number < $first_number + 3000 {
        nqp::push(@held_boxes, nqp::box_s($number % 97 == 0 ?? nqp::null_s() !! fresh_string($number), $collected_type));
        $number++;
    }
}
t('gc.boxes.overwritten', {
    make_held_boxes(50000);
    my str $made := digest_of_boxes(@held_boxes);
    collect_and_overwrite();
    my str $after_one := digest_of_boxes(@held_boxes);
    collect_and_overwrite();
    "$made then $after_one then " ~ digest_of_boxes(@held_boxes)
});
# Clones of boxes that are old by now: a new box that points at an old string.
t('gc.clones.of.old.boxes', {
    my @clones := nqp::list();
    my int $box_index := 0;
    while $box_index < nqp::elems(@held_boxes) {
        nqp::push(@clones, nqp::clone(nqp::atpos(@held_boxes, $box_index)));
        $box_index++;
    }
    nqp::force_gc();
    digest_of_boxes(@clones)
});

# Objects that are old (they have survived three collections) each given a
# new string, then a collection: the string is reachable only through the
# old object, so the read after the collection holds only if the write
# barrier told the collector about it.
my $barrier_class := opaque_class('Barrier', nqp::list(
    attribute('$!number', $int8_type),
    attribute('$!text', $collected_type),
));
my @old_objects := nqp::list();
sub digest_of_objects() {
    my @texts := nqp::list_s();
    my int $object_index := 0;
    while $object_index < nqp::elems(@old_objects) {
        my str $text := nqp::getattr_s(nqp::atpos(@old_objects, $object_index), $barrier_class, '$!text');
        nqp::push_s(@texts, nqp::isnull_s($text) ?? '<null>' !! $text);
        $object_index++;
    }
    nqp::elems(@old_objects) ~ ' objects sha1=' ~ nqp::sha1(nqp::join('|', @texts))
}
t('gc.barrier.objects.made', {
    my int $number := 0;
    while $number < 2000 {
        my $object := nqp::create($barrier_class);
        nqp::bindattr_s($object, $barrier_class, '$!text', fresh_string($number));
        nqp::push(@old_objects, $object);
        $number++;
    }
    nqp::force_gc(); nqp::force_gc(); nqp::force_gc();
    digest_of_objects()
});
for (1, 2, 3) -> $round {
    t("gc.barrier.round.$round", {
        my int $object_index := 0;
        while $object_index < nqp::elems(@old_objects) {
            nqp::bindattr_s(nqp::atpos(@old_objects, $object_index), $barrier_class, '$!text',
                fresh_string($object_index * 7 + $round * 100000));
            $object_index++;
        }
        nqp::force_gc();
        my str $after_one := digest_of_objects();
        nqp::force_gc();
        $after_one ~ ' then ' ~ digest_of_objects()
    });
}
# The same for old clones: copy_to into a new object, then a collection.
t('gc.barrier.clones', {
    my @clones := nqp::list();
    my int $object_index := 0;
    while $object_index < nqp::elems(@old_objects) {
        nqp::push(@clones, nqp::clone(nqp::atpos(@old_objects, $object_index)));
        $object_index++;
    }
    nqp::force_gc();
    @old_objects := @clones;
    nqp::force_gc();
    digest_of_objects()
});

# The objects are old now and none is in the collector's list of old objects
# that point into the nursery. Each is given a new string, which nothing else
# refers to (the strings are made in a routine that has returned before the
# collection), through each of the two paths that end in P6str with the old
# object as the root:
#   bindattr_s  P6opaque's bind_attribute, native form: MVMP6str_set_str;
#   bindattr    P6opaque's bind_attribute, object form, with a box of the
#               attribute's own type: P6str's copy_to out of the box's body
#               (P6opaque.c, `value_st->REPR->copy_to(tc, attr_st, ...)`).
# Then the nursery is written over, and every object is read back. Only the
# write barrier of the path keeps the strings.
sub bind_new_strings(int $first_number) {
    my int $object_index := 0;
    while $object_index < nqp::elems(@old_objects) {
        nqp::bindattr_s(nqp::atpos(@old_objects, $object_index), $barrier_class, '$!text',
            fresh_string($object_index * 11 + $first_number));
        $object_index++;
    }
}
sub bind_new_boxes(int $first_number) {
    my int $object_index := 0;
    while $object_index < nqp::elems(@old_objects) {
        nqp::bindattr(nqp::atpos(@old_objects, $object_index), $barrier_class, '$!text',
            nqp::box_s(fresh_string($object_index * 13 + $first_number), $collected_type));
        $object_index++;
    }
}
t('gc.barrier.settled', { collect_and_overwrite(); digest_of_objects() });
for (1, 2, 3) -> $round {
    t("gc.barrier.set_str.overwritten.round.$round", {
        bind_new_strings($round * 1000000);
        collect_and_overwrite();
        digest_of_objects()
    });
    t("gc.barrier.copy_to.overwritten.round.$round", {
        bind_new_boxes($round * 2000000);
        collect_and_overwrite();
        digest_of_objects()
    });
}
# A box of another P6str type is refused by the object form, and the object
# keeps its string.
t('gc.barrier.copy_to.other.type', {
    nqp::bindattr(nqp::atpos(@old_objects, 0), $barrier_class, '$!text', nqp::box_s('refused', nqp::bootstr()));
    'bound'
});
t('gc.barrier.copy_to.other.type.kept', { show(nqp::getattr_s(nqp::atpos(@old_objects, 0), $barrier_class, '$!text')) });

# ---------------------------------------------------------------- the loops

# Compiled from this text once per type (see p6int-diff.nqp). Iteration N
# boxes string N modulo the table above, or a new string every seventh
# iteration, and reads the box both ways; the result is the count of null
# strings read, the sum of the lengths and the sum of the first code points.
# The routines are named census_<name>_<operation> for the spesh census
# (CENSUSNAME in the text is replaced by the name the case gives its type).
my str $box_loop_source := '
sub census_CENSUSNAME_box_s($type, str $value) { nqp::box_s($value, $type) }
sub census_CENSUSNAME_unbox_s($box) { nqp::unbox_s($box) }
sub census_CENSUSNAME_decont_s($box) { nqp::decont_s($box) }
sub census_CENSUSNAME_loop($type, @values, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $null_count := 0;
    my int $length_sum := 0;
    my int $code_sum := 0;
    my int $index := 0;
    while $index < $count {
        my str $value := $index % 7 == 3 ?? "new " ~ $index !! nqp::atpos_s(@values, $index % $value_count);
        my $box := census_CENSUSNAME_box_s($type, $value);
        my str $read_1 := census_CENSUSNAME_unbox_s($box);
        my str $read_2 := census_CENSUSNAME_decont_s($box);
        if nqp::isnull_s($read_1) || nqp::isnull_s($read_2) {
            $null_count := $null_count + nqp::isnull_s($read_1) + nqp::isnull_s($read_2);
        }
        else {
            $length_sum := $length_sum + nqp::chars($read_1) + nqp::chars($read_2);
            $code_sum := $code_sum + nqp::ord($read_1, 0) + nqp::ord($read_2, nqp::chars($read_2) - 1) if nqp::chars($read_1);
        }
        $index++;
    }
    "nulls=$null_count lengths=$length_sum codes=$code_sum"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);';
my $compiler := nqp::getcomp('nqp');
my int $loop_count := 120000;
# The text with CENSUSNAME replaced.
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
sub box_loop(str $census_name, $type) {
    $compiler.eval(named_source($box_loop_source, $census_name));
    my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
    loop($type, @values, $loop_count)
}
$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("loop.$type_name", { box_loop($type_name, $type) });
    $matrix_index := $matrix_index + 2;
}
# A type whose objects are finalized: the box is not rewritten.
my $finalized_type := new_str_type('finalized');
nqp::settypefinalize($finalized_type, 1);
t('loop.finalized', { box_loop('finalized', $finalized_type) });

# The string attributes of the P6opaque class, each bound and read in its own
# compiled copy of this text (the attribute name is written into it, and
# into the routines' names: census_attribute_<name>_<operation>).
sub attribute_loop_source(str $attribute_name) {
    my str $name_literal := "'" ~ $attribute_name ~ "'";
    named_source('
sub census_CENSUSNAME_bindattr_s($object, $class, str $value) { nqp::bindattr_s($object, $class, ' ~ $name_literal ~ ', $value) }
sub census_CENSUSNAME_getattr_s($object, $class) { nqp::getattr_s($object, $class, ' ~ $name_literal ~ ') }
sub census_CENSUSNAME_loop($object, $class, @values, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $null_count := 0;
    my int $length_sum := 0;
    my int $code_sum := 0;
    my int $index := 0;
    while $index < $count {
        my str $value := $index % 7 == 3 ?? "new " ~ $index !! nqp::atpos_s(@values, $index % $value_count);
        census_CENSUSNAME_bindattr_s($object, $class, $value);
        nqp::force_gc() if $index % 20000 == 19999;
        my str $read := census_CENSUSNAME_getattr_s($object, $class);
        if nqp::isnull_s($read) { $null_count++ }
        else {
            $length_sum := $length_sum + nqp::chars($read);
            $code_sum := $code_sum + nqp::ord($read, 0) if nqp::chars($read);
        }
        $index++;
    }
    "nulls=$null_count lengths=$length_sum codes=$code_sum"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);', 'attribute_' ~ nqp::substr($attribute_name, 2))
}
$attribute_index := 0;
while $attribute_index < nqp::elems(@str_attributes) {
    my str $attribute_name := nqp::atpos_s(@str_attributes, $attribute_index);
    t('loop.opaque.' ~ nqp::substr($attribute_name, 2), {
        $compiler.eval(attribute_loop_source($attribute_name));
        my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
        loop($attributes_object, $attributes_class, @values, $loop_count) ~ ' then ' ~ all_attributes_of($attributes_object)
    });
    $attribute_index++;
}

say('done: p6str');
