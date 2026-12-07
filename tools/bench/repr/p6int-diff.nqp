# The P6int differential program (spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7 item 2).
#
# Drives every function of src/6model/reprs/P6int.c that nqp can reach, with
# fixed inputs: compose over every legal width, every C type code and the
# values it rejects or narrows; the storage spec operations; box, unbox and
# decont through the signed and the unsigned functions at the edges of every
# width; the int cache; isint; clone; integer attributes of every width inside
# a P6opaque object; and the same operations in loops long enough to be
# specialised and compiled.
#
# Since the ported-bugs interlude (2026-12-07, spec
# traces/llm/specs/2026-12-06-ported-bugs-interlude-design.md, areas A and D)
# compose checks a width at its full 64 bits before it stores anything, stores
# `unsigned` as 0 or 1, and refuses to change the width or signedness of a type
# that is composed or in use. The older cases are unchanged; the comments at
# them that speak of a rejected or narrowed value left in the type, or of a
# second compose taking effect, describe the C until then. What each of those
# cases printed before and prints now is in traces/llm/bench/pb-expected/
# A.tsv and D.tsv, with the rule; the cases the interlude added are in the
# section before the loops.
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# Nothing in the output varies from run to run: no addresses, no object ids,
# no hash iteration, no timings. An unsigned result is printed as the signed
# 64-bit integer with the same bits (2**64 - 1 prints as -1): nqp prints a
# uint that way, and the bits are what is compared.
# tools/bench/repr/diff.sh --programs=p6 runs it on two builds and compares
# the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/p6-differential.md, and the places where the widths differ
# are listed in traces/llm/bench/p6-differences.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6int-diff.nqp
#
# The loops are compiled from source text at run time, one copy per type (see
# "the loops" below): a routine shared by sixteen types is megamorphic, and
# the specialiser then leaves box and unbox alone.
#
# An attribute of 1, 2 or 4 bits has one byte of its own in a P6opaque object
# since the ported-bugs interlude (OB28 in traces/llm/bench/cfix-open-bugs.md:
# P6opaque gave it `bits / 8` bytes, none, and P6int writes one, so the byte
# was the next attribute's or, for the last attribute, the one after the
# object). `opaque.subbyte.*` drives such attributes between others,
# `opaque.subbyte.last.<bits>.*` as the last attribute of a class, also of a
# class read from a serialized context, `opaque.subbyte.inherited.<bits>.*`
# as the last attribute of a parent class, followed in the child's objects
# by the child's own, also read back; the loops `loop.opaque.subbyte.*`
# make objects of those classes in routines whose census line holds the
# object's size (the literal of sp_fastcreate). Run this program only on a
# build with that fix: before it the `last` cases write outside their objects.
# Absent: an attribute whose type is recomposed to a wider width than its
# class laid out (refused since the same interlude, `compose.instance.first.*`).
#
# `opaque.stub.<bits>.*` (2026-12-07, OB44 of the same register) reads a
# class back from a serialized context that holds its attribute type too, so
# that the class is laid out while that type is a stub, and mixes a type
# composed here into an object of it. The cases print wrong values, and
# write nowhere they should not, on a build without OB44's fix; what they
# print with it and without it is in traces/llm/bench/kb-expected/, written
# before the fix.

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

# ---------------------------------------------------------------- the types

sub new_int_type(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6int');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
# Composes $type with the given `integer` hash. A throw leaves the type as
# the C left it, which is what the cases after a failed compose look at.
sub compose_integer($type, $integer_info) {
    nqp::composetype($type, nqp::hash('integer', $integer_info));
    $type
}
sub int_type(int $bits, int $unsigned) {
    my $type := new_int_type(($unsigned ?? 'u' !! 'i') ~ $bits);
    my $integer_info := nqp::hash('bits', $bits);
    if $unsigned { $integer_info<unsigned> := 1 }
    compose_integer($type, $integer_info)
}

# The three storage spec operations on a type.
sub spec_of($type) {
    'prim=' ~ nqp::objprimspec($type) ~ ' bits=' ~ nqp::objprimbits($type) ~ ' unsigned=' ~ nqp::objprimunsigned($type)
}

# 0x0123456789ABCDEF: its low byte, low 16 bits and low 32 bits are each
# negative as a signed integer of that width, so a read shows both how many
# bits were stored and whether they were sign- or zero-extended.
my int $pattern := 0x0123456789ABCDEF;

# The specialiser replaces an unbox or decont of a value that the same code
# has just boxed by the value that went into the box, whatever the width of
# the box's type (OB29 in traces/llm/bench/cfix-open-bugs.md): for a type
# narrower than 64 bits the result then depends on whether that code has
# been specialised yet. A box that is read here is therefore put into this
# array and taken out again first, which the specialiser does not follow, so
# that every read goes to the REPR or to the instruction the REPR chose.
my @hiding_place := nqp::list(nqp::null());
sub hide($box) {
    nqp::bindpos(@hiding_place, 0, $box);
    nqp::atpos(@hiding_place, 0)
}
sub box_signed(int $value, $type) { hide(nqp::box_i($value, $type)) }
sub box_unsigned(int $value, $type) { my uint $unsigned_value := $value; hide(nqp::box_u($unsigned_value, $type)) }

# What a box of $type holds after box_i of the pattern: the signed and the
# unsigned read.
sub stored_as($type) {
    my $box := box_signed($pattern, $type);
    my int $signed_read := nqp::unbox_i($box);
    my uint $unsigned_read := nqp::unbox_u($box);
    my int $unsigned_read_bits := $unsigned_read;
    "unbox_i=$signed_read unbox_u=$unsigned_read_bits"
}

# The four reads of a box.
sub reads_of($box) {
    my int $signed_read := nqp::unbox_i($box);
    my uint $unsigned_read := nqp::unbox_u($box);
    my int $unsigned_read_bits := $unsigned_read;
    my int $signed_decont := nqp::decont_i($box);
    my uint $unsigned_decont := nqp::decont_u($box);
    my int $unsigned_decont_bits := $unsigned_decont;
    "unbox_i=$signed_read unbox_u=$unsigned_read_bits decont_i=$signed_decont decont_u=$unsigned_decont_bits"
}

sub signed_name(int $unsigned) { $unsigned ?? 'unsigned' !! 'signed' }
# A case name cannot hold a minus sign followed by digits that reads well, so
# -3 is "m3".
sub value_name(int $value) { $value < 0 ?? 'm' ~ (0 - $value) !! ~$value }

# ------------------------------------------------------------------ compose

# Every legal width, signed and unsigned.
for (1, 2, 4, 8, 16, 32, 64) -> $bits {
    for (0, 1) -> $unsigned {
        my str $case := "compose.bits.$bits." ~ signed_name($unsigned);
        my $type;
        t("$case.spec", { $type := int_type($bits, $unsigned); spec_of($type) });
        t("$case.stores", { stored_as($type) });
    }
}

# The C type codes, -1 (char) to -8 (atomic).
for (-1, -2, -3, -4, -5, -6, -7, -8) -> $type_code {
    for (0, 1) -> $unsigned {
        my str $case := 'compose.ctype.' ~ value_name($type_code) ~ '.' ~ signed_name($unsigned);
        my $type;
        t("$case.spec", { $type := int_type($type_code, $unsigned); spec_of($type) });
        t("$case.stores", { stored_as($type) });
    }
}

# Values compose rejects, on a new type (64 bits, signed). The type is used
# after the throw: the C has stored the rejected value by then.
for (0, 3, 5, 6, 7, 9, 12, 15, 17, 24, 31, 33, 48, 63, 65, 128, 256, -9, -10, -100) -> $bits {
    my str $case := 'compose.rejected.' ~ value_name($bits);
    my $type := new_int_type('rejected');
    t("$case.compose", { compose_integer($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
}
# The same on a type that was composed to 16 bits, unsigned, before.
for (0, 3, 128) -> $bits {
    my str $case := 'compose.rejected.after16u.' ~ value_name($bits);
    my $type := int_type(16, 1);
    t("$case.compose", { compose_integer($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
    # A good compose after the failed one.
    t("$case.then32.spec", { compose_integer($type, nqp::hash('bits', 32)); spec_of($type) });
    t("$case.then32.stores", { stored_as($type) });
}

# Values that only fit, or only fail, after the narrowing to 16 bits:
# 65544 is 8 there, 65535 is -1 (the char code), 131072 is 0.
my @narrowed := nqp::list_i(65537, 65538, 65540, 65544, 65552, 65568, 65600, 65539, 65527, 65528, 65529, 65530,
    65531, 65532, 65533, 65534, 65535, 131072, 32768, -65528, -65535, 4294967304, 9223372036854775807);
my int $narrowed_index := 0;
while $narrowed_index < nqp::elems(@narrowed) {
    my int $bits := nqp::atpos_i(@narrowed, $narrowed_index);
    my str $case := 'compose.narrowed.' ~ value_name($bits);
    my $type := new_int_type('narrowed');
    t("$case.compose", { compose_integer($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
    $narrowed_index++;
}

# `integer` present without `bits`: the width goes back to 64.
t('compose.nobits.fresh.spec', { spec_of(compose_integer(new_int_type('nobits'), nqp::hash())) });
t('compose.nobits.after8.spec', { spec_of(compose_integer(int_type(8, 0), nqp::hash())) });
t('compose.nobits.after8.stores', { stored_as(compose_integer(int_type(8, 0), nqp::hash())) });
t('compose.nobits.unsigned.only.spec', { spec_of(compose_integer(new_int_type('nobits'), nqp::hash('unsigned', 1))) });
t('compose.nobits.after16u.spec', { spec_of(compose_integer(int_type(16, 1), nqp::hash())) });
t('compose.nobits.after16u.unsigned0.spec', { spec_of(compose_integer(int_type(16, 1), nqp::hash('unsigned', 0))) });
t('compose.nobits.bits.null.spec', { spec_of(compose_integer(int_type(8, 0), nqp::hash('bits', nqp::null()))) });

# No `integer` key at all: nothing is read, the spec is made again.
t('compose.nointeger.empty.fresh.spec', { my $type := new_int_type('nointeger'); nqp::composetype($type, nqp::hash()); spec_of($type) });
t('compose.nointeger.empty.after8u.spec', { my $type := int_type(8, 1); nqp::composetype($type, nqp::hash()); spec_of($type) });
t('compose.nointeger.float.after8u.spec', { my $type := int_type(8, 1); nqp::composetype($type, nqp::hash('float', nqp::hash('bits', 32))); spec_of($type) });
t('compose.nointeger.null.after8u.spec', { my $type := int_type(8, 1); nqp::composetype($type, nqp::null()); spec_of($type) });
t('compose.nointeger.integer.null.after8u.spec', { my $type := int_type(8, 1); nqp::composetype($type, nqp::hash('integer', nqp::null())); spec_of($type) });
# After a failed compose to 0 bits a compose without `integer` leaves the spec
# alone (the C makes it only for a width that is not 0).
t('compose.nointeger.after0.spec', {
    my $type := int_type(16, 1);
    try { compose_integer($type, nqp::hash('bits', 0)); CATCH { } }
    nqp::composetype($type, nqp::hash());
    spec_of($type) ~ ' ' ~ stored_as($type)
});

# After a failed compose to a width that is not 0 the same compose makes the
# spec from the width the failure left (`if (repr_data->bits)` is true): the
# spec then says 3 bits, or 128, and a box still holds one byte.
t('compose.nointeger.after3.spec', {
    my $type := int_type(16, 1);
    my str $after_failure := 'unset';
    try { compose_integer($type, nqp::hash('bits', 3)); CATCH { $after_failure := spec_of($type) } }
    nqp::composetype($type, nqp::hash());
    "after the failure $after_failure then " ~ spec_of($type) ~ ' ' ~ stored_as($type)
});
t('compose.nointeger.after128.spec', {
    my $type := int_type(32, 0);
    my str $after_failure := 'unset';
    try { compose_integer($type, nqp::hash('bits', 128)); CATCH { $after_failure := spec_of($type) } }
    nqp::composetype($type, nqp::null());
    "after the failure $after_failure then " ~ spec_of($type) ~ ' ' ~ stored_as($type)
});
# The same with an `integer` key that holds a null, and with a `float` key.
t('compose.nointeger.integer.null.after3.spec', {
    my $type := int_type(16, 0);
    try { compose_integer($type, nqp::hash('bits', 3)); CATCH { } }
    nqp::composetype($type, nqp::hash('integer', nqp::null()));
    spec_of($type) ~ ' ' ~ stored_as($type)
});
t('compose.nointeger.float.after3.spec', {
    my $type := int_type(16, 0);
    try { compose_integer($type, nqp::hash('bits', 3)); CATCH { } }
    nqp::composetype($type, nqp::hash('float', nqp::hash('bits', 32)));
    spec_of($type) ~ ' ' ~ stored_as($type)
});

# `unsigned` values: narrowed to 16 bits in the REPR data, to 8 in the spec.
my @unsigned_values := nqp::list_i(0, 1, 2, -1, 255, 256, 257, 32768, 65535, 65536, 65537, 4294967296);
my int $unsigned_index := 0;
while $unsigned_index < nqp::elems(@unsigned_values) {
    my int $unsigned_value := nqp::atpos_i(@unsigned_values, $unsigned_index);
    t('compose.unsigned.' ~ value_name($unsigned_value) ~ '.spec', {
        spec_of(compose_integer(new_int_type('unsigned'), nqp::hash('bits', 16, 'unsigned', $unsigned_value)))
    });
    $unsigned_index++;
}
# `unsigned` is kept by a later compose that does not name it.
t('compose.unsigned.sticky.spec', { spec_of(compose_integer(int_type(8, 1), nqp::hash('bits', 32))) });
t('compose.unsigned.cleared.spec', { spec_of(compose_integer(int_type(8, 1), nqp::hash('bits', 32, 'unsigned', 0))) });

# Info of the wrong kind. Each case then shows what the type is.
sub badinfo(str $case, $integer_info) {
    my $type := int_type(16, 1);
    t("compose.badinfo.$case.compose", { compose_integer($type, $integer_info); 'composed' });
    t("compose.badinfo.$case.spec", { spec_of($type) });
    t("compose.badinfo.$case.stores", { stored_as($type) });
}
badinfo('integer.int', 8);
badinfo('integer.str', 'eight');
badinfo('integer.list', nqp::list());
badinfo('bits.str', nqp::hash('bits', '8'));
badinfo('bits.num', nqp::hash('bits', 8e0));
badinfo('bits.typeobject', nqp::hash('bits', nqp::bootint()));
badinfo('bits.list', nqp::hash('bits', nqp::list()));
badinfo('unsigned.str', nqp::hash('bits', 8, 'unsigned', 'yes'));
badinfo('unsigned.num', nqp::hash('bits', 8, 'unsigned', 1e0));
badinfo('unsigned.typeobject', nqp::hash('bits', 32, 'unsigned', nqp::bootint()));
badinfo('unsigned.str.nobits', nqp::hash('unsigned', 'yes'));
t('compose.badinfo.hash.int', { my $type := int_type(16, 1); nqp::composetype($type, 8); spec_of($type) });
t('compose.badinfo.hash.list', { my $type := int_type(16, 1); nqp::composetype($type, nqp::list()); spec_of($type) });

# A second compose, and a third: each takes effect.
t('compose.second.8.then.32', { my $type := int_type(8, 0); my str $first := stored_as($type); compose_integer($type, nqp::hash('bits', 32)); $first ~ ' then ' ~ spec_of($type) ~ ' ' ~ stored_as($type) });
t('compose.second.64.then.1.then.16u', {
    my $type := int_type(64, 0);
    compose_integer($type, nqp::hash('bits', 1));
    my str $second := spec_of($type) ~ ' ' ~ stored_as($type);
    compose_integer($type, nqp::hash('bits', 16, 'unsigned', 1));
    $second ~ ' then ' ~ spec_of($type) ~ ' ' ~ stored_as($type)
});

# A box made at 64 bits, read after its type is composed to each other
# width: the read takes that many of the bits that are there. Then a clone
# made while the type is narrow, read at 64 bits: copy_to copied that many
# bits and the rest of the clone is zero.
for (32, 16, 8, 4, 2, 1) -> $bits {
    for (0, 1) -> $unsigned {
        my str $case := "compose.live.$bits." ~ signed_name($unsigned);
        my $type := int_type(64, $unsigned);
        my $box := box_signed($pattern, $type);
        my $inverse_box := box_signed(nqp::bitxor_i($pattern, -1), $type);
        my $narrow_clone;
        my $narrow_inverse_clone;
        t("$case.read", {
            compose_integer($type, nqp::hash('bits', $bits));
            $narrow_clone := nqp::clone($box);
            $narrow_inverse_clone := nqp::clone($inverse_box);
            reads_of($box) ~ ' inverse ' ~ reads_of($inverse_box)
        });
        t("$case.back", { compose_integer($type, nqp::hash('bits', 64)); reads_of($box) ~ ' inverse ' ~ reads_of($inverse_box) });
        t("$case.clone", { reads_of($narrow_clone) ~ ' inverse ' ~ reads_of($narrow_inverse_clone) });
    }
}

# ------------------------------------------------- the types of the matrix

# Name and type, in pairs: the fourteen composed widths, the boot type, nqp's
# own int, and two types a failed compose left behind (the spec says one
# width, the box functions use another).
my @matrix_types := nqp::list();
for (1, 2, 4, 8, 16, 32, 64) -> $bits {
    nqp::push(@matrix_types, "i$bits"); nqp::push(@matrix_types, int_type($bits, 0));
    nqp::push(@matrix_types, "u$bits"); nqp::push(@matrix_types, int_type($bits, 1));
}
nqp::push(@matrix_types, 'bootint'); nqp::push(@matrix_types, nqp::bootint());
nqp::push(@matrix_types, 'nqpint');  nqp::push(@matrix_types, int);
my $failed_3_type := int_type(16, 0);
try { compose_integer($failed_3_type, nqp::hash('bits', 3)); CATCH { } }
nqp::setdebugtypename($failed_3_type, 'failed3');
nqp::push(@matrix_types, 'failed3'); nqp::push(@matrix_types, $failed_3_type);
my $failed_0_type := int_type(16, 1);
try { compose_integer($failed_0_type, nqp::hash('bits', 0)); CATCH { } }
nqp::setdebugtypename($failed_0_type, 'failed0');
nqp::push(@matrix_types, 'failed0'); nqp::push(@matrix_types, $failed_0_type);

# The values: each width's minimum and maximum and one past each, -1 (which
# is 2**64 - 1 as an unsigned value), 2**63 (the smallest int64), and the
# pattern and its inverse.
my @value_names := nqp::list_s();
my @values := nqp::list_i();
sub value(str $name, int $value) { nqp::push_s(@value_names, $name); nqp::push_i(@values, $value) }
value('zero', 0);
value('one', 1);
value('minus1', -1);
value('two', 2);
value('minus2', -2);
value('minus3', -3);
value('three', 3);
value('four', 4);
value('seven', 7);
value('eight', 8);
value('minus8', -8);
value('minus9', -9);
value('fifteen', 15);
value('sixteen', 16);
value('i8max', 127);
value('i8max.plus1', 128);
value('i8min', -128);
value('i8min.minus1', -129);
value('u8max', 255);
value('u8max.plus1', 256);
value('i16max', 32767);
value('i16max.plus1', 32768);
value('i16min', -32768);
value('i16min.minus1', -32769);
value('u16max', 65535);
value('u16max.plus1', 65536);
value('i32max', 2147483647);
value('i32max.plus1', 2147483648);
value('i32min', -2147483648);
value('i32min.minus1', -2147483649);
value('u32max', 4294967295);
value('u32max.plus1', 4294967296);
value('i64max', 9223372036854775807);
value('i64min', nqp::bitshiftl_i(1, 63));
value('i64min.plus1', nqp::bitshiftl_i(1, 63) + 1);
value('pattern', $pattern);
value('pattern.inverse', nqp::bitxor_i($pattern, -1));

# ---------------------------------------------- the storage spec operations

my int $matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("spec.$type_name.type", { spec_of($type) });
    t("spec.$type_name.box", { spec_of(box_signed(1, $type)) });
    $matrix_index := $matrix_index + 2;
}
t('spec.null', { spec_of(nqp::null()) });
t('spec.literal', { spec_of(42) });

# --------------------------------------------------- box, unbox and decont

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my int $value := nqp::atpos_i(@values, $value_index);
        my str $case := "value.$type_name." ~ nqp::atpos_s(@value_names, $value_index);
        t("$case.box_i", { reads_of(box_signed($value, $type)) });
        t("$case.box_u", { reads_of(box_unsigned($value, $type)) });
        $value_index++;
    }
    # The type object in place of a box.
    t("value.$type_name.typeobject.unbox_i", { nqp::unbox_i($type) });
    t("value.$type_name.typeobject.unbox_u", { my uint $unsigned_read := nqp::unbox_u($type); my int $read_bits := $unsigned_read; $read_bits });
    t("value.$type_name.typeobject.decont_i", { nqp::decont_i($type) });
    t("value.$type_name.typeobject.decont_u", { my uint $unsigned_read := nqp::decont_u($type); my int $read_bits := $unsigned_read; $read_bits });
    $matrix_index := $matrix_index + 2;
}

# The box functions P6int does not have, and the other tables' defaults.
my $kind_type := int_type(32, 0);
nqp::setdebugtypename($kind_type, 'kind32');
my $kind_box := box_signed(7, $kind_type);
t('kind.box_n', { nqp::box_n(1.5e0, $kind_type); 'boxed' });
t('kind.box_s', { nqp::box_s('text', $kind_type); 'boxed' });
t('kind.unbox_n', { nqp::unbox_n($kind_box) });
t('kind.unbox_s', { nqp::unbox_s($kind_box) });
t('kind.decont_n', { nqp::decont_n($kind_box) });
t('kind.decont_s', { nqp::decont_s($kind_box) });
t('kind.getattr', { nqp::getattr($kind_box, $kind_type, '$!value'); 'read' });
t('kind.bindattr', { nqp::bindattr($kind_box, $kind_type, '$!value', 1); 'bound' });
t('kind.atpos', { nqp::atpos($kind_box, 0); 'read' });
t('kind.bindpos', { nqp::bindpos($kind_box, 0, 1); 'bound' });
t('kind.push', { nqp::push($kind_box, 1); 'pushed' });
t('kind.atkey', { nqp::atkey($kind_box, 'key'); 'read' });
t('kind.bindkey', { nqp::bindkey($kind_box, 'key', 1); 'bound' });
t('kind.existskey', { nqp::existskey($kind_box, 'key') });
t('kind.elems', { nqp::elems($kind_box) });
t('kind.reprname', { nqp::reprname($kind_box) ~ ' ' ~ nqp::reprname($kind_type) });
t('kind.isconcrete', { nqp::isconcrete($kind_box) ~ ' ' ~ nqp::isconcrete($kind_type) });
t('kind.create', { my $created := hide(nqp::create($kind_type)); reads_of($created) });

# ------------------------------------------------------------- the int cache

# Two boxes of one value are the same object only for a type and a value the
# int cache holds.
sub same_box($type, int $value) { nqp::eqaddr(nqp::box_i($value, $type), nqp::box_i($value, $type)) }
sub same_box_unsigned($type, int $value) { my uint $unsigned_value := $value; nqp::eqaddr(nqp::box_u($unsigned_value, $type), nqp::box_u($unsigned_value, $type)) }
my $own_int64_type := int_type(64, 0);
# An own 64-bit type that the int cache does hold, and not in BOOTInt's slot:
# a type becomes a cache type when it is the int_box of an HLL's
# configuration (MVM_hll_set_config calls MVM_intcache_for; BOOTInt is in
# from the bootstrap, and nqp's own configuration names no int_box). The HLL
# named here exists only for that. A REPR that passed BOOTInt's slot for any
# cached type would hand out BOOTInt's objects for this type's small values:
# the loop below counts the type of every box, and the census has the slot.
my $own_cached_int64_type := new_int_type('own64_cached');
compose_integer($own_cached_int64_type, nqp::hash('bits', 64));
nqp::sethllconfig('p6int-diff-int-cache', nqp::hash('int_box', $own_cached_int64_type));
for (-3, -2, -1, 0, 1, 7, 13, 14, 15, 16, 100) -> $value {
    my str $case := 'intcache.' ~ value_name($value);
    t("$case.bootint", { same_box(nqp::bootint(), $value) ~ ' value ' ~ nqp::unbox_i(box_signed($value, nqp::bootint())) });
    t("$case.bootint.box_u", { same_box_unsigned(nqp::bootint(), $value) });
    t("$case.nqpint", { same_box(int, $value) });
    t("$case.own64", { same_box($own_int64_type, $value) });
    t("$case.own64.cached", { same_box($own_cached_int64_type, $value) ~ ' value ' ~ nqp::unbox_i(box_signed($value, $own_cached_int64_type)) ~ ' type ' ~ nqp::eqaddr(nqp::what(box_signed($value, $own_cached_int64_type)), $own_cached_int64_type) });
}

# -------------------------------------------------------------------- isint

my $num_type_for_isint := nqp::newtype(nqp::null(), 'P6num');
t('isint.box', { nqp::isint($kind_box) });
t('isint.typeobject', { nqp::isint($kind_type) });
t('isint.bootint.box', { nqp::isint(box_signed(1, nqp::bootint())) });
t('isint.bootint.typeobject', { nqp::isint(nqp::bootint()) });
t('isint.literal', { nqp::isint(42) });
t('isint.failed3.box', { nqp::isint(box_signed(1, $failed_3_type)) });
t('isint.numbox', { nqp::isint(nqp::box_n(1e0, $num_type_for_isint)) });
t('isint.numliteral', { nqp::isint(1.5e0) });
t('isint.str', { nqp::isint('text') });
t('isint.list', { nqp::isint(nqp::list()) });
t('isint.null', { nqp::isint(nqp::null()) });
t('isint.isnum.isstr.box', { nqp::isnum($kind_box) ~ ' ' ~ nqp::isstr($kind_box) });

# -------------------------------------------------------------------- clone

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("clone.$type_name", {
        my $box := box_signed(nqp::bitxor_i($pattern, -1), $type);
        my $clone := nqp::clone($box);
        'same=' ~ nqp::eqaddr($box, $clone) ~ ' sametype=' ~ nqp::eqaddr(nqp::what($box), nqp::what($clone))
            ~ ' ' ~ reads_of($clone) ~ ' original ' ~ reads_of($box)
    });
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

# One attribute of every width and signedness, between an object, a num and
# a string, laid out by P6opaque in this order.
my @integer_attributes := nqp::list_s('$!i8', '$!u8', '$!i16', '$!u16', '$!i32', '$!u32', '$!i64', '$!u64');
my $attributes_class := opaque_class('Attributes', nqp::list(
    nqp::hash('name', '$!head'),
    attribute('$!i8', int_type(8, 0)),
    attribute('$!u8', int_type(8, 1)),
    attribute('$!i16', int_type(16, 0)),
    attribute('$!u16', int_type(16, 1)),
    attribute('$!i32', int_type(32, 0)),
    attribute('$!u32', int_type(32, 1)),
    attribute('$!middle', num),
    attribute('$!i64', int_type(64, 0)),
    attribute('$!u64', int_type(64, 1)),
    attribute('$!tail', str),
));

# Every attribute of the object, the integer ones read both ways.
sub attributes_of($object, $class, @names) {
    my @parts := nqp::list_s();
    my int $name_index := 0;
    while $name_index < nqp::elems(@names) {
        my str $name := nqp::atpos_s(@names, $name_index);
        my int $signed_read := nqp::getattr_i($object, $class, $name);
        my uint $unsigned_read := nqp::getattr_u($object, $class, $name);
        my int $unsigned_read_bits := $unsigned_read;
        nqp::push_s(@parts, nqp::substr($name, 2) ~ "=$signed_read/$unsigned_read_bits");
        $name_index++;
    }
    nqp::join(' ', @parts)
}
sub all_attributes_of($object) {
    my $head := nqp::getattr($object, $attributes_class, '$!head');
    my str $tail := nqp::getattr_s($object, $attributes_class, '$!tail');
    'head=' ~ (nqp::isnull($head) ?? '<null>' !! $head)
        ~ ' ' ~ attributes_of($object, $attributes_class, @integer_attributes)
        ~ ' middle=' ~ nqp::getattr_n($object, $attributes_class, '$!middle')
        ~ ' tail=' ~ (nqp::isnull_s($tail) ?? '<null>' !! $tail)
}

my $attributes_object := nqp::create($attributes_class);
t('opaque.fresh', { all_attributes_of($attributes_object) });
t('opaque.others.bound', {
    nqp::bindattr($attributes_object, $attributes_class, '$!head', 'head');
    nqp::bindattr_n($attributes_object, $attributes_class, '$!middle', 2.5e0);
    nqp::bindattr_s($attributes_object, $attributes_class, '$!tail', 'tail');
    all_attributes_of($attributes_object)
});
# Every integer attribute starts from its own value, so that a bind which
# touched a neighbour would show.
t('opaque.sentinels', {
    my int $sentinel_index := 0;
    while $sentinel_index < nqp::elems(@integer_attributes) {
        nqp::bindattr_i($attributes_object, $attributes_class, nqp::atpos_s(@integer_attributes, $sentinel_index),
            nqp::bitxor_i($pattern, -1) - $sentinel_index);
        $sentinel_index++;
    }
    all_attributes_of($attributes_object)
});
my int $attribute_index := 0;
while $attribute_index < nqp::elems(@integer_attributes) {
    my str $attribute_name := nqp::atpos_s(@integer_attributes, $attribute_index);
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my int $value := nqp::atpos_i(@values, $value_index);
        my str $case := 'opaque.' ~ nqp::substr($attribute_name, 2) ~ '.' ~ nqp::atpos_s(@value_names, $value_index);
        t("$case.bindattr_i", {
            nqp::bindattr_i($attributes_object, $attributes_class, $attribute_name, $value);
            all_attributes_of($attributes_object)
        });
        t("$case.bindattr_u", {
            my uint $unsigned_value := nqp::bitxor_i($value, 0x5555);
            nqp::bindattr_u($attributes_object, $attributes_class, $attribute_name, $unsigned_value);
            all_attributes_of($attributes_object)
        });
        $value_index++;
    }
    $attribute_index++;
}
t('opaque.clone', { all_attributes_of(nqp::clone($attributes_object)) });
t('opaque.kind.getattr_n', { nqp::getattr_n($attributes_object, $attributes_class, '$!i16') });
t('opaque.kind.getattr_s', { nqp::getattr_s($attributes_object, $attributes_class, '$!i16') });
t('opaque.kind.bindattr_n', { nqp::bindattr_n($attributes_object, $attributes_class, '$!i16', 1.5e0); 'bound' });
t('opaque.kind.bindattr_s', { nqp::bindattr_s($attributes_object, $attributes_class, '$!i16', 'text'); 'bound' });
t('opaque.kind.getattr', { my $boxed := nqp::getattr($attributes_object, $attributes_class, '$!i16'); nqp::isint($boxed) ~ ' ' ~ reads_of($boxed) });

# A dispatcher that tracks an attribute (the syscall dispatcher-track-attr)
# asks P6opaque for the attribute's offset and kind, and P6opaque takes the
# kind of a flattened P6int attribute from the storage spec inside the type's
# REPR data (MVM_p6opaque_attr_offset_and_arg_type): an int argument for a
# signed type, a uint argument for an unsigned one. No dispatcher of nqp or
# Rakudo tracks a native attribute, so two are made here. Each replaces its
# argument by the tracked attribute and calls a routine with it, one that
# takes an int for the signed attribute and one that takes a uint for the
# unsigned one; the primitive spec and the value the dispatcher saw while
# recording are kept for the case to print. The routine that dispatches is
# called three times: the first call records, the others run the recorded
# program. A third dispatcher gives the signed attribute to boot-value, which
# returns it.
# Kept out: boot-value with the unsigned attribute (the VM stops with "Unknown
# result kind in dispatch value outcome": OB32 in
# traces/llm/bench/cfix-open-bugs.md), and the attributes narrower than 64
# bits (the dispatcher reads 64 bits at the attribute's offset whatever the
# attribute's width: OB31).
my @tracker_recordings := nqp::list_s();
sub tracked_attribute_capture($capture, str $attribute_name) {
    my $tracked_attribute := nqp::track('attr', nqp::track('arg', $capture, 0), $attributes_class, $attribute_name);
    my $attribute_capture := nqp::syscall('dispatcher-insert-arg',
        nqp::syscall('dispatcher-drop-arg', $capture, 0), 0, $tracked_attribute);
    nqp::push_s(@tracker_recordings, 'primspec=' ~ nqp::captureposprimspec($attribute_capture, 0)
        ~ ' value=' ~ nqp::captureposarg_i($attribute_capture, 0));
    $attribute_capture
}
sub received_signed(int $value) { "int $value" }
sub received_unsigned(uint $value) { "uint $value" }
nqp::register('p6-diff-track-i64', -> $capture {
    nqp::delegate('boot-code-constant', nqp::syscall('dispatcher-insert-arg-literal-obj',
        tracked_attribute_capture($capture, '$!i64'), 0, &received_signed));
});
nqp::register('p6-diff-track-u64', -> $capture {
    nqp::delegate('boot-code-constant', nqp::syscall('dispatcher-insert-arg-literal-obj',
        tracked_attribute_capture($capture, '$!u64'), 0, &received_unsigned));
});
nqp::register('p6-diff-track-i64-value', -> $capture {
    nqp::delegate('boot-value', tracked_attribute_capture($capture, '$!i64'));
});
sub tracked_i64($object) { nqp::dispatch('p6-diff-track-i64', $object) }
sub tracked_u64($object) { nqp::dispatch('p6-diff-track-u64', $object) }
sub tracked_i64_value($object) { nqp::dispatch('p6-diff-track-i64-value', $object) }
my $tracked_object := nqp::create($attributes_class);
nqp::bindattr_i($tracked_object, $attributes_class, '$!i64', nqp::bitxor_i($pattern, -1));
nqp::bindattr_i($tracked_object, $attributes_class, '$!u64', -3);
sub tracked_case(&tracked) {
    my @results := nqp::list_s();
    for (1, 2, 3) { nqp::push_s(@results, ~&tracked($tracked_object)) }
    my str $recorded := nqp::join(' | ', @tracker_recordings);
    @tracker_recordings := nqp::list_s();
    'results [' ~ nqp::join('] [', @results) ~ '] recorded ' ~ $recorded
}
t('opaque.tracked.i64', { tracked_case(&tracked_i64) });
t('opaque.tracked.u64', { tracked_case(&tracked_u64) });
t('opaque.tracked.i64.value', { tracked_case(&tracked_i64_value) });

# Attributes of 4, 2 and 1 bits. P6int stores 8 bits for each and P6opaque
# gives each one byte of its own, so a bind of one changes that one only.
# (Until the ported-bugs interlude each shared its byte with the attribute
# after it.)
my @subbyte_attributes := nqp::list_s('$!before', '$!four', '$!after4', '$!two', '$!after2', '$!one', '$!after1', '$!last');
my $subbyte_class := opaque_class('Subbyte', nqp::list(
    nqp::hash('name', '$!head'),
    attribute('$!before', int_type(8, 0)),
    attribute('$!four', int_type(4, 0)),
    attribute('$!after4', int_type(8, 1)),
    attribute('$!two', int_type(2, 1)),
    attribute('$!after2', int_type(16, 0)),
    attribute('$!one', int_type(1, 0)),
    attribute('$!after1', int_type(32, 1)),
    attribute('$!last', int_type(8, 0)),
    attribute('$!tail', str),
));
my $subbyte_object := nqp::create($subbyte_class);
sub subbyte_step(str $case, str $attribute_name, int $value) {
    t("opaque.subbyte.$case", {
        nqp::bindattr_i($subbyte_object, $subbyte_class, $attribute_name, $value);
        attributes_of($subbyte_object, $subbyte_class, @subbyte_attributes)
    });
}
t('opaque.subbyte.fresh', { attributes_of($subbyte_object, $subbyte_class, @subbyte_attributes) });
subbyte_step('before.17', '$!before', 17);
subbyte_step('after4.200', '$!after4', 200);
subbyte_step('after2.m2', '$!after2', -2);
subbyte_step('after1.pattern', '$!after1', $pattern);
subbyte_step('last.m1', '$!last', -1);
subbyte_step('four.7', '$!four', 7);
subbyte_step('four.m8', '$!four', -8);
subbyte_step('four.255', '$!four', 255);
subbyte_step('two.3', '$!two', 3);
subbyte_step('two.256', '$!two', 256);
subbyte_step('one.1', '$!one', 1);
subbyte_step('one.m1', '$!one', -1);
subbyte_step('after4.again', '$!after4', 9);
t('opaque.subbyte.clone', { attributes_of(nqp::clone($subbyte_object), $subbyte_class, @subbyte_attributes) });

# A class whose last attribute is 1, 2 or 4 bits wide, after a 64-bit
# attribute, so that what lies before it ends on the object's alignment: the
# attribute's byte must be inside the object all the same. Three objects made
# one after the other; a bind changes one attribute of one object, and the
# values stay through a collection (which copies the object's size and no
# more) and a clone.
my @subbyte_last_attributes := nqp::list_s('$!before', '$!last');
sub three_objects(@objects, $class) {
    my @parts := nqp::list_s();
    my int $object_index := 0;
    while $object_index < 3 {
        nqp::push_s(@parts, nqp::substr('abc', $object_index, 1) ~ '['
            ~ attributes_of(nqp::atpos(@objects, $object_index), $class, @subbyte_last_attributes) ~ ']');
        $object_index++;
    }
    nqp::join(' ', @parts)
}
sub bind_three_objects(@objects, $class) {
    nqp::bindattr_i(nqp::atpos(@objects, 0), $class, '$!before', $pattern);
    nqp::bindattr_i(nqp::atpos(@objects, 0), $class, '$!last', -1);
    nqp::bindattr_i(nqp::atpos(@objects, 1), $class, '$!before', -2);
    nqp::bindattr_i(nqp::atpos(@objects, 1), $class, '$!last', 90);
    nqp::bindattr_i(nqp::atpos(@objects, 2), $class, '$!before', 3);
    nqp::bindattr_i(nqp::atpos(@objects, 2), $class, '$!last', 5);
}
# The class read back from a serialized context, in this process: the reader
# lays it out again from the serialized REPR data (deserialize_stable_size
# for the size, deserialize_repr_data for the offsets). The attribute types
# go into a context of their own, so that the class's context refers to
# them and the reader finds them whole, with the widths they have (a type
# read from the class's own blob is a stub while the class is laid out:
# `opaque.stub.*` below is that case).
# The contexts stay referenced: a context nothing refers to is collected,
# and its objects are still in use.
my @kept_contexts := nqp::list();
# Several classes in one context (a class and its parent), read back in
# their order.
sub read_back_classes(str $context_name, @classes, @attribute_types) {
    my $types_context := nqp::createsc("P6INT_DIFF_$context_name" ~ '_TYPES');
    my int $type_index := 0;
    for @attribute_types -> $type {
        nqp::scsetobj($types_context, $type_index, $type);
        nqp::setobjsc($type, $types_context);
        $type_index++;
    }
    my $class_context := nqp::createsc("P6INT_DIFF_$context_name" ~ '_CLASS');
    my int $class_index := 0;
    for @classes -> $class {
        nqp::scsetobj($class_context, $class_index, $class);
        nqp::setobjsc($class, $class_context);
        $class_index++;
    }
    my @string_heap := nqp::list_s();
    my str $serialized := nqp::serialize($class_context, @string_heap);
    my $read_context := nqp::createsc("P6INT_DIFF_$context_name" ~ '_READ');
    nqp::deserialize($serialized, $read_context, @string_heap, nqp::list(), nqp::null());
    nqp::push(@kept_contexts, $types_context);
    nqp::push(@kept_contexts, $class_context);
    nqp::push(@kept_contexts, $read_context);
    my @read_classes := nqp::list();
    $class_index := 0;
    while $class_index < nqp::elems(@classes) {
        nqp::push(@read_classes, nqp::scgetobj($read_context, $class_index));
        $class_index++;
    }
    @read_classes
}
sub read_back(str $context_name, $class, @attribute_types) {
    nqp::atpos(read_back_classes($context_name, nqp::list($class), @attribute_types), 0)
}
my %subbyte_last_classes;
my %subbyte_last_read_classes;
for (1, 2, 4) -> $last_bits {
    my str $case := "opaque.subbyte.last.$last_bits";
    my $before_type := int_type(64, 0);
    my $last_type := int_type($last_bits, 0);
    my $class := opaque_class("SubbyteLast$last_bits", nqp::list(
        attribute('$!before', $before_type),
        attribute('$!last', $last_type),
    ));
    nqp::bindkey(%subbyte_last_classes, ~$last_bits, $class);
    my @objects := nqp::list(nqp::create($class), nqp::create($class), nqp::create($class));
    t("$case.fresh", { three_objects(@objects, $class) });
    t("$case.bound", { bind_three_objects(@objects, $class); three_objects(@objects, $class) });
    t("$case.rebound", { nqp::bindattr_i(nqp::atpos(@objects, 1), $class, '$!last', -128); three_objects(@objects, $class) });
    t("$case.collected", { nqp::force_gc(); three_objects(@objects, $class) });
    t("$case.clone", {
        three_objects(nqp::list(nqp::clone(nqp::atpos(@objects, 0)), nqp::clone(nqp::atpos(@objects, 1)), nqp::clone(nqp::atpos(@objects, 2))), $class)
    });
    t("$case.read.bound", {
        my $read_class := read_back("subbyte_last_$last_bits", $class, nqp::list($before_type, $last_type));
        nqp::setdebugtypename($read_class, "SubbyteLast$last_bits" ~ 'Read');
        nqp::bindkey(%subbyte_last_read_classes, ~$last_bits, $read_class);
        my @read_objects := nqp::list(nqp::create($read_class), nqp::create($read_class), nqp::create($read_class));
        bind_three_objects(@read_objects, $read_class);
        nqp::force_gc();
        three_objects(@read_objects, $read_class)
    });
}

# The narrow attribute inherited: the last attribute of a parent class, and
# a child class with a 64-bit attribute of its own. The child's objects hold
# the parent's attributes first, so the child's attribute follows the narrow
# one: it must begin after that attribute's byte, in a class composed here
# and in the two classes read back from a serialized context. A bind of
# either leaves the other.
my %subbyte_child_classes;
my %subbyte_child_read_classes;
sub inherited_attributes_of($object, $parent, $child) {
    attributes_of($object, $parent, nqp::list_s('$!before', '$!narrow')) ~ ' ' ~ attributes_of($object, $child, nqp::list_s('$!own'))
}
sub bind_inherited($object, $parent, $child) {
    nqp::bindattr_i($object, $parent, '$!before', -2);
    nqp::bindattr_i($object, $child, '$!own', $pattern);
    nqp::bindattr_i($object, $parent, '$!narrow', -1);
}
for (1, 2, 4) -> $narrow_bits {
    my str $case := "opaque.subbyte.inherited.$narrow_bits";
    my $before_type := int_type(64, 0);
    my $narrow_type := int_type($narrow_bits, 0);
    my $own_type := int_type(64, 0);
    my @parent_attributes := nqp::list(attribute('$!before', $before_type), attribute('$!narrow', $narrow_type));
    my $parent := opaque_class("SubbyteParent$narrow_bits", @parent_attributes);
    my $child := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($child, "SubbyteChild$narrow_bits");
    nqp::composetype($child, nqp::hash('attribute', nqp::list(
        nqp::list($child, nqp::list(attribute('$!own', $own_type)), nqp::list($parent)),
        nqp::list($parent, @parent_attributes, nqp::list()))));
    nqp::bindkey(%subbyte_child_classes, ~$narrow_bits, $child);
    my $object := nqp::create($child);
    t("$case.fresh", { inherited_attributes_of($object, $parent, $child) });
    t("$case.bound", { bind_inherited($object, $parent, $child); inherited_attributes_of($object, $parent, $child) });
    t("$case.rebound", { nqp::bindattr_i($object, $child, '$!own', 3); inherited_attributes_of($object, $parent, $child) });
    t("$case.collected", { nqp::force_gc(); inherited_attributes_of($object, $parent, $child) });
    t("$case.clone", { inherited_attributes_of(nqp::clone($object), $parent, $child) });
    t("$case.read.bound", {
        my @read_classes := read_back_classes("subbyte_inherited_$narrow_bits", nqp::list($child, $parent),
            nqp::list($before_type, $narrow_type, $own_type));
        my $read_child := nqp::atpos(@read_classes, 0);
        my $read_parent := nqp::atpos(@read_classes, 1);
        nqp::setdebugtypename($read_child, "SubbyteChild$narrow_bits" ~ 'Read');
        nqp::bindkey(%subbyte_child_read_classes, ~$narrow_bits, $read_child);
        my $read_object := nqp::create($read_child);
        bind_inherited($read_object, $read_parent, $read_child);
        nqp::force_gc();
        inherited_attributes_of($read_object, $read_parent, $read_child)
    });
}

# A class read back from a serialized context that holds its attribute type
# too (OB44 in traces/llm/bench/cfix-open-bugs.md). The reader stubs the
# class's STable when the class is asked for and, to size it, the STable of
# the attribute type; it then reads the class's STable before the type's.
# So the class is laid out, its size and its offsets, while its attribute
# type is a stub. A stub of P6int has the type's width (its REPR data is
# read when it is stubbed), so the class read back has the layout of the
# class composed here.
#
# A mixin type is then composed in this process from the class read back,
# with one 64-bit attribute of its own after the class's two; its compose
# asks the same attribute type, which is whole by then. An object of the
# class read back is reblessed to it, which copies the object's body when
# the sizes differ and changes nothing else: the class's attributes must be
# where the class read back has them.
#
# Without OB44's fix a stub answered 64 bits: the class read back had eight
# bytes for each attribute and the mixin type the real width. For a width
# under 64 bits the two types then have one size (two 8-byte slots; the two
# narrow attributes, padding and the 64-bit one), nothing is copied, and
# `.mixin` prints `$!b` as 0 (read from inside the eight bytes of `$!a`)
# and `$!extra` as 77 (the eight bytes of `$!b`). No attribute here is an
# object, so that such a build prints wrong integers and reads no pointer.
# The types and the class go into one context, the class first; the class is
# the first object asked for.
sub read_back_with_types(str $context_name, $class, @attribute_types) {
    my $own_context := nqp::createsc("P6INT_DIFF_$context_name" ~ '_OWN');
    nqp::scsetobj($own_context, 0, $class);
    nqp::setobjsc($class, $own_context);
    my int $object_index := 1;
    for @attribute_types -> $type {
        nqp::scsetobj($own_context, $object_index, $type);
        nqp::setobjsc($type, $own_context);
        $object_index++;
    }
    my @string_heap := nqp::list_s();
    my str $serialized := nqp::serialize($own_context, @string_heap);
    my $read_context := nqp::createsc("P6INT_DIFF_$context_name" ~ '_OWN_READ');
    nqp::deserialize($serialized, $read_context, @string_heap, nqp::list(), nqp::null());
    nqp::push(@kept_contexts, $own_context);
    nqp::push(@kept_contexts, $read_context);
    my @read_objects := nqp::list();
    $object_index := 0;
    while $object_index <= nqp::elems(@attribute_types) {
        nqp::push(@read_objects, nqp::scgetobj($read_context, $object_index));
        $object_index++;
    }
    @read_objects
}
my %stub_classes;
my %stub_read_classes;
my @stub_attributes := nqp::list_s('$!a', '$!b');
for (1, 2, 4, 8, 16, 32, 64) -> $stub_bits {
    my str $case := "opaque.stub.$stub_bits";
    my $attribute_type := int_type($stub_bits, 0);
    my $class := opaque_class("Stub$stub_bits", nqp::list(attribute('$!a', $attribute_type), attribute('$!b', $attribute_type)));
    nqp::bindkey(%stub_classes, ~$stub_bits, $class);
    my $read_class;
    my $read_attribute_type;
    my $mixin_type;
    my $object;
    t("$case.read.spec", {
        my @read_objects := read_back_with_types("stub_$stub_bits", $class, nqp::list($attribute_type));
        $read_class := nqp::atpos(@read_objects, 0);
        $read_attribute_type := nqp::atpos(@read_objects, 1);
        nqp::setdebugtypename($read_class, "StubRead$stub_bits");
        nqp::bindkey(%stub_read_classes, ~$stub_bits, $read_class);
        spec_of($read_attribute_type)
    });
    t("$case.read.bound", {
        $object := nqp::create($read_class);
        nqp::bindattr_i($object, $read_class, '$!a', -2);
        nqp::bindattr_i($object, $read_class, '$!b', 77);
        nqp::force_gc();
        attributes_of($object, $read_class, @stub_attributes)
    });
    t("$case.mixin", {
        $mixin_type := nqp::newmixintype(nqp::null(), 'P6opaque');
        nqp::setdebugtypename($mixin_type, "StubMixin$stub_bits");
        nqp::composetype($mixin_type, nqp::hash('attribute', nqp::list(
            nqp::list($mixin_type, nqp::list(attribute('$!extra', int_type(64, 0))), nqp::list($read_class)),
            nqp::list($read_class, nqp::list(attribute('$!a', $read_attribute_type), attribute('$!b', $read_attribute_type)), nqp::list()))));
        nqp::rebless($object, $mixin_type);
        attributes_of($object, $read_class, @stub_attributes) ~ ' ' ~ attributes_of($object, $mixin_type, nqp::list_s('$!extra'))
    });
    t("$case.mixin.bound", {
        nqp::bindattr_i($object, $mixin_type, '$!extra', $pattern);
        nqp::bindattr_i($object, $read_class, '$!b', -3);
        nqp::force_gc();
        attributes_of($object, $read_class, @stub_attributes) ~ ' ' ~ attributes_of($object, $mixin_type, nqp::list_s('$!extra'))
    });
}

# An attribute whose type is composed to a narrower width after the class was
# laid out for 64 bits: a bind writes that many bits of the slot and leaves
# the others, a read takes that many.
my $retyped_type := int_type(64, 0);
my @retyped_attributes := nqp::list_s('$!before', '$!retyped', '$!after');
my $retyped_class := opaque_class('Retyped', nqp::list(
    attribute('$!before', int_type(64, 0)),
    attribute('$!retyped', $retyped_type),
    attribute('$!after', int_type(64, 0)),
));
my $retyped_object := nqp::create($retyped_class);
nqp::bindattr_i($retyped_object, $retyped_class, '$!before', -1);
nqp::bindattr_i($retyped_object, $retyped_class, '$!retyped', $pattern);
nqp::bindattr_i($retyped_object, $retyped_class, '$!after', -1);
t('opaque.retyped.fresh', { attributes_of($retyped_object, $retyped_class, @retyped_attributes) });
sub retyped_step(int $bits, int $unsigned, int $value) {
    my str $case := "opaque.retyped.$bits." ~ signed_name($unsigned) ~ '.' ~ value_name($value);
    t("$case.narrow", {
        compose_integer($retyped_type, nqp::hash('bits', $bits, 'unsigned', $unsigned));
        my str $before_bind := attributes_of($retyped_object, $retyped_class, @retyped_attributes);
        if $unsigned { my uint $unsigned_value := $value; nqp::bindattr_u($retyped_object, $retyped_class, '$!retyped', $unsigned_value) }
        else { nqp::bindattr_i($retyped_object, $retyped_class, '$!retyped', $value) }
        $before_bind ~ ' bound ' ~ attributes_of($retyped_object, $retyped_class, @retyped_attributes)
    });
    t("$case.wide", {
        compose_integer($retyped_type, nqp::hash('bits', 64, 'unsigned', 0));
        attributes_of($retyped_object, $retyped_class, @retyped_attributes)
    });
}
retyped_step(8, 0, 127);
retyped_step(8, 1, 128);
retyped_step(16, 0, -2);
retyped_step(16, 1, 4660);
retyped_step(32, 0, 0);
retyped_step(32, 1, -1);
retyped_step(4, 0, 85);
retyped_step(2, 1, 170);
retyped_step(1, 0, 1);

# ------------------------- what the ported-bugs interlude fixed (areas A, D)

# Cases added with the fixes of traces/llm/specs/
# 2026-12-06-ported-bugs-interlude-design.md (the list is
# traces/llm/bench/pb-expected/new-cases.tsv), so that the fixed behaviour is
# compared between the builds from then on. They are after the older cases
# and before the loops, so that no older line moves.

# Area A: `unsigned` is stored as 0 or 1. What a box of each type of
# compose.unsigned.<value>.spec stores: the spec line alone does not show
# that the reads agree with it.
$unsigned_index := 0;
while $unsigned_index < nqp::elems(@unsigned_values) {
    my int $unsigned_value := nqp::atpos_i(@unsigned_values, $unsigned_index);
    t('compose.unsigned.' ~ value_name($unsigned_value) ~ '.stores', {
        stored_as(compose_integer(new_int_type('unsigned'), nqp::hash('bits', 16, 'unsigned', $unsigned_value)))
    });
    $unsigned_index++;
}

# Area D: a second compose with the same result is accepted and changes
# nothing.
for (1, 2, 4, 8, 16, 32, 64) -> $bits {
    for (0, 1) -> $unsigned {
        my str $case := "compose.second.same.$bits." ~ signed_name($unsigned);
        my $type := int_type($bits, $unsigned);
        t("$case.spec", { compose_integer($type, nqp::hash('bits', $bits, 'unsigned', $unsigned)); spec_of($type) });
        t("$case.stores", { stored_as($type) });
    }
}
# The same when the second compose names the width and leaves `unsigned`
# out: the type keeps the signedness it has.
my $unsigned_omitted_type := int_type(16, 1);
t('compose.second.same.unsigned.omitted.spec', { compose_integer($unsigned_omitted_type, nqp::hash('bits', 16)); spec_of($unsigned_omitted_type) });
t('compose.second.same.unsigned.omitted.stores', { stored_as($unsigned_omitted_type) });

# Area D: the first compose of a type that has been used. The type is new
# (64 bits, signed, never composed); one object of it is made by box_i, by
# create or by cloning a box, and then the type is composed to another width
# or signedness, which is refused, or to what it is, which is accepted. The
# refusal of a type that was never composed says "is already in use and
# cannot be composed with ..."; the refusal of a type that has been composed
# (every other refused compose of this program) says "is already composed
# with ...", also when the type has been used as well.
sub first_compose_after(str $case, &use_type, $integer_info) {
    my $type := new_int_type('instantiated');
    use_type($type);
    t("compose.instance.first.$case", { compose_integer($type, $integer_info); 'composed; ' ~ spec_of($type) });
}
first_compose_after('box.8', -> $type { box_signed($pattern, $type) }, nqp::hash('bits', 8));
first_compose_after('box.16u', -> $type { box_signed($pattern, $type) }, nqp::hash('bits', 16, 'unsigned', 1));
first_compose_after('create.8', -> $type { nqp::create($type) }, nqp::hash('bits', 8));
first_compose_after('create.16u', -> $type { nqp::create($type) }, nqp::hash('bits', 16, 'unsigned', 1));
first_compose_after('clone.8', -> $type { nqp::clone(box_signed($pattern, $type)) }, nqp::hash('bits', 8));
first_compose_after('clone.16u', -> $type { nqp::clone(box_signed($pattern, $type)) }, nqp::hash('bits', 16, 'unsigned', 1));
first_compose_after('same', -> $type { box_signed($pattern, $type) }, nqp::hash('bits', 64, 'unsigned', 0));
# No object of the type at all: a class laid an attribute slot out from it
# (no object of the class either).
first_compose_after('attribute', -> $type { opaque_class('FirstAttribute', nqp::list(attribute('$!value', $type))) }, nqp::hash('bits', 8));
# A type without a debug name is <anon> in that text too.
t('compose.instance.first.anon.8', {
    my $unnamed_type := nqp::newtype(nqp::null(), 'P6int');
    box_signed($pattern, $unnamed_type);
    compose_integer($unnamed_type, nqp::hash('bits', 8));
    'composed; ' ~ spec_of($unnamed_type)
});
# One type through both texts. It has a box and was never composed: a
# compose to 8 bits is refused as "in use", and so is the next one, to 16
# bits unsigned (the refused compose did not make the type composed). The
# compose that says what the type is, 64 bits signed, is accepted, and
# from then on the type is composed: the refusal says so.
sub compose_outcome($type, $integer_info) {
    my str $outcome := 'composed';
    try { compose_integer($type, $integer_info); CATCH { $outcome := 'DIED ' ~ nqp::getmessage($!) } }
    $outcome
}
t('compose.instance.first.then', {
    my $type := new_int_type('instantiated_then');
    box_signed($pattern, $type);
    compose_outcome($type, nqp::hash('bits', 8))
        ~ ' / ' ~ compose_outcome($type, nqp::hash('bits', 16, 'unsigned', 1))
        ~ ' / ' ~ compose_outcome($type, nqp::hash('bits', 64, 'unsigned', 0))
        ~ ' / ' ~ compose_outcome($type, nqp::hash('bits', 8))
        ~ ' / ' ~ spec_of($type)
});

# ---------------------------------------------------------------- the loops

# Each loop is compiled from this text for one type, so that every routine in
# it sees one type only and the specialiser rewrites its box and unbox
# instructions (P6int.c's spesh function) where the C does. The inner
# routines are called once per iteration; the outer loop is long enough to
# be replaced while it runs. A box is made by box_i and by box_u from the
# same value, and each is read all four ways. (The boxes are not hidden
# here: each read is in a routine of its own whose argument type is known,
# so it is rewritten into a direct read before the routines are joined, and
# a direct read is not what OB29 replaces.) The value of iteration N is a
# value of the table above with N xor-ed in, so every width's edges recur
# with different low bits. The result is three checksums of all reads: the
# sum of their low halves, the sum of their high halves, and their xor.
#
# The routines are named census_<name>_<operation> (CENSUSNAME in the text is
# replaced by the name the case gives its type), so that the spesh census of
# tools/bench/repr/spesh-census.py can say, per type, which instruction the
# specialiser left or produced for each operation.
#
# Then what the checksums cannot show: which object a box is. Iteration N
# also boxes N % 23 - 4 (-4 to 18: both sides of the int cache's -1 to 14)
# twice with box_i and twice with box_u, and counts
#   types=        of the six boxes of the iteration, those whose type is the
#                 type asked for (a box handed out from another type's int
#                 cache entry would not be);
#   same.signed=  the iterations whose two box_i boxes are one object (the int
#                 cache: a type it holds, a value in its range);
#   small=        the sum of the reads of the second box_i box and the second
#                 box_u box (a cache entry must hold its own value).
# A box whose type or value is asked goes through an array slot first
# (census_<name>_hide), so that the answer comes from the object and not from
# what the specialiser believes about the instruction that made it.
# Whether the two box_u boxes are one object is not counted: the interpreter's
# box_u never uses the int cache and sp_fastbox_u_ic does (D9 of
# traces/llm/bench/p6-differences.md), so that count is one number with the
# specialiser and another without it. The census has the instruction and its
# cache slot, and `types=` covers a box_u box from a wrong slot.
my str $box_loop_source := '
sub census_CENSUSNAME_box_i($type, int $value) { nqp::box_i($value, $type) }
sub census_CENSUSNAME_box_u($type, int $value) { my uint $unsigned_value := $value; nqp::box_u($unsigned_value, $type) }
sub census_CENSUSNAME_unbox_i($box) { nqp::unbox_i($box) }
sub census_CENSUSNAME_unbox_u($box) { my uint $unsigned_read := nqp::unbox_u($box); my int $read_bits := $unsigned_read; $read_bits }
sub census_CENSUSNAME_decont_i($box) { nqp::decont_i($box) }
sub census_CENSUSNAME_decont_u($box) { my uint $unsigned_read := nqp::decont_u($box); my int $read_bits := $unsigned_read; $read_bits }
my @census_hiding_place := nqp::list(nqp::null());
sub census_CENSUSNAME_hide($box) { nqp::bindpos(@census_hiding_place, 0, $box); nqp::atpos(@census_hiding_place, 0) }
sub census_CENSUSNAME_is_type($box, $type) { nqp::eqaddr(nqp::what(census_CENSUSNAME_hide($box)), $type) }
sub census_CENSUSNAME_loop($type, @values, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $low_sum := 0;
    my int $high_sum := 0;
    my int $xor_fold := 0;
    my int $type_count := 0;
    my int $same_signed_count := 0;
    my int $small_sum := 0;
    my int $index := 0;
    while $index < $count {
        my int $value := nqp::bitxor_i(nqp::atpos_i(@values, $index % $value_count), $index);
        my $signed_box := census_CENSUSNAME_box_i($type, $value);
        my $unsigned_box := census_CENSUSNAME_box_u($type, $value);
        my int $read_1 := census_CENSUSNAME_unbox_i($signed_box);
        my int $read_2 := census_CENSUSNAME_unbox_u($signed_box);
        my int $read_3 := census_CENSUSNAME_decont_i($signed_box);
        my int $read_4 := census_CENSUSNAME_decont_u($signed_box);
        my int $read_5 := census_CENSUSNAME_unbox_i($unsigned_box);
        my int $read_6 := census_CENSUSNAME_unbox_u($unsigned_box);
        my int $read_7 := census_CENSUSNAME_decont_i($unsigned_box);
        my int $read_8 := census_CENSUSNAME_decont_u($unsigned_box);
        $low_sum := $low_sum + nqp::bitand_i($read_1, 0xFFFFFFFF) + nqp::bitand_i($read_2, 0xFFFFFFFF)
            + nqp::bitand_i($read_3, 0xFFFFFFFF) + nqp::bitand_i($read_4, 0xFFFFFFFF)
            + nqp::bitand_i($read_5, 0xFFFFFFFF) + nqp::bitand_i($read_6, 0xFFFFFFFF)
            + nqp::bitand_i($read_7, 0xFFFFFFFF) + nqp::bitand_i($read_8, 0xFFFFFFFF);
        $high_sum := $high_sum + nqp::bitand_i(nqp::bitshiftr_i($read_1, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_2, 32), 0xFFFFFFFF)
            + nqp::bitand_i(nqp::bitshiftr_i($read_3, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_4, 32), 0xFFFFFFFF)
            + nqp::bitand_i(nqp::bitshiftr_i($read_5, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_6, 32), 0xFFFFFFFF)
            + nqp::bitand_i(nqp::bitshiftr_i($read_7, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_8, 32), 0xFFFFFFFF);
        $xor_fold := nqp::bitxor_i($xor_fold, nqp::bitxor_i(nqp::bitxor_i($read_1, nqp::bitshiftl_i($read_2, 1)), nqp::bitxor_i(nqp::bitshiftl_i($read_5, 2), nqp::bitshiftl_i($read_8, 3))));
        my int $small_value := $index % 23 - 4;
        my $small_signed_box_1 := census_CENSUSNAME_box_i($type, $small_value);
        my $small_signed_box_2 := census_CENSUSNAME_box_i($type, $small_value);
        my $small_unsigned_box_1 := census_CENSUSNAME_box_u($type, $small_value);
        my $small_unsigned_box_2 := census_CENSUSNAME_box_u($type, $small_value);
        $type_count := $type_count + census_CENSUSNAME_is_type($signed_box, $type) + census_CENSUSNAME_is_type($unsigned_box, $type)
            + census_CENSUSNAME_is_type($small_signed_box_1, $type) + census_CENSUSNAME_is_type($small_signed_box_2, $type)
            + census_CENSUSNAME_is_type($small_unsigned_box_1, $type) + census_CENSUSNAME_is_type($small_unsigned_box_2, $type);
        $same_signed_count := $same_signed_count + nqp::eqaddr($small_signed_box_1, $small_signed_box_2);
        $small_sum := $small_sum + census_CENSUSNAME_unbox_i(census_CENSUSNAME_hide($small_signed_box_2))
            + census_CENSUSNAME_unbox_i(census_CENSUSNAME_hide($small_unsigned_box_2));
        $index++;
    }
    "low=$low_sum high=$high_sum xor=$xor_fold types=$type_count same.signed=$same_signed_count small=$small_sum"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);';
my $compiler := nqp::getcomp('nqp');
my int $loop_count := 120000;
# The text with CENSUSNAME replaced.
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
sub box_loop_of(str $census_name, $type, @loop_values, int $count) {
    $compiler.eval(named_source($box_loop_source, $census_name));
    my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
    loop($type, @loop_values, $count)
}
sub box_loop(str $census_name, $type, @loop_values) { box_loop_of($census_name, $type, @loop_values, $loop_count) }

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("loop.$type_name", { box_loop($type_name, $type, @values) });
    $matrix_index := $matrix_index + 2;
}
# Values the int cache holds, on the two types it holds them for (BOOTInt in
# the cache's first slot, the own type made an HLL's int_box above in a later
# one) and on two it does not hold (nqp's int and an own 64-bit type).
my @cached_values := nqp::list_i(-1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14);
t('loop.bootint.cached', { box_loop_of('bootint_cached_short', nqp::bootint(), @cached_values, 16) ~ ' ' ~ box_loop('bootint_cached', nqp::bootint(), nqp::list_i(-1, 14, 3, 0)) });
t('loop.nqpint.cached', { box_loop('nqpint_cached', int, nqp::list_i(-1, 14, 3, 0)) });
t('loop.own64.cached', { box_loop('own64_cached', $own_cached_int64_type, nqp::list_i(-1, 14, 3, 0)) });
t('loop.own64.uncached', { box_loop('own64_uncached', $own_int64_type, nqp::list_i(-1, 14, 3, 0)) });
# A 64-bit type whose objects are finalized: the box is not rewritten.
my $finalized_type := int_type(64, 0);
nqp::setdebugtypename($finalized_type, 'finalized64');
nqp::settypefinalize($finalized_type, 1);
t('loop.finalized64', { box_loop('finalized64', $finalized_type, @values) });

# The attributes of the P6opaque class, each bound and read in its own
# compiled copy of this text (the attribute name is written into it, and
# into the routines' names: census_attribute_<name>_<operation>).
sub attribute_loop_source(str $attribute_name) {
    my str $name_literal := "'" ~ $attribute_name ~ "'";
    named_source('
sub census_CENSUSNAME_bindattr_i($object, $class, int $value) { nqp::bindattr_i($object, $class, ' ~ $name_literal ~ ', $value) }
sub census_CENSUSNAME_bindattr_u($object, $class, int $value) { my uint $unsigned_value := $value; nqp::bindattr_u($object, $class, ' ~ $name_literal ~ ', $unsigned_value) }
sub census_CENSUSNAME_getattr_i($object, $class) { nqp::getattr_i($object, $class, ' ~ $name_literal ~ ') }
sub census_CENSUSNAME_getattr_u($object, $class) { my uint $unsigned_read := nqp::getattr_u($object, $class, ' ~ $name_literal ~ '); my int $read_bits := $unsigned_read; $read_bits }
sub census_CENSUSNAME_loop($object, $class, @values, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $low_sum := 0;
    my int $high_sum := 0;
    my int $xor_fold := 0;
    my int $index := 0;
    while $index < $count {
        my int $value := nqp::bitxor_i(nqp::atpos_i(@values, $index % $value_count), $index);
        census_CENSUSNAME_bindattr_i($object, $class, $value);
        my int $read_1 := census_CENSUSNAME_getattr_i($object, $class);
        my int $read_2 := census_CENSUSNAME_getattr_u($object, $class);
        census_CENSUSNAME_bindattr_u($object, $class, nqp::bitxor_i($value, 0x5555));
        my int $read_3 := census_CENSUSNAME_getattr_i($object, $class);
        my int $read_4 := census_CENSUSNAME_getattr_u($object, $class);
        $low_sum := $low_sum + nqp::bitand_i($read_1, 0xFFFFFFFF) + nqp::bitand_i($read_2, 0xFFFFFFFF)
            + nqp::bitand_i($read_3, 0xFFFFFFFF) + nqp::bitand_i($read_4, 0xFFFFFFFF);
        $high_sum := $high_sum + nqp::bitand_i(nqp::bitshiftr_i($read_1, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_2, 32), 0xFFFFFFFF)
            + nqp::bitand_i(nqp::bitshiftr_i($read_3, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_4, 32), 0xFFFFFFFF);
        $xor_fold := nqp::bitxor_i($xor_fold, nqp::bitxor_i(nqp::bitxor_i($read_1, nqp::bitshiftl_i($read_2, 1)), nqp::bitxor_i(nqp::bitshiftl_i($read_3, 2), nqp::bitshiftl_i($read_4, 3))));
        $index++;
    }
    "low=$low_sum high=$high_sum xor=$xor_fold"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);', 'attribute_' ~ nqp::substr($attribute_name, 2))
}
my $loop_object := nqp::create($attributes_class);
nqp::bindattr($loop_object, $attributes_class, '$!head', 'head');
nqp::bindattr_n($loop_object, $attributes_class, '$!middle', 2.5e0);
nqp::bindattr_s($loop_object, $attributes_class, '$!tail', 'tail');
$attribute_index := 0;
while $attribute_index < nqp::elems(@integer_attributes) {
    my str $attribute_name := nqp::atpos_s(@integer_attributes, $attribute_index);
    t('loop.opaque.' ~ nqp::substr($attribute_name, 2), {
        $compiler.eval(attribute_loop_source($attribute_name));
        my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
        loop($loop_object, $attributes_class, @values, $loop_count) ~ ' then ' ~ all_attributes_of($loop_object)
    });
    $attribute_index++;
}

# Objects of the classes with attributes narrower than a byte, made in a
# routine of its own per class. The line is the number of objects made; what
# the loop is for is the routine's census line, whose sp_fastcreate holds the
# object's size as P6opaque computed it: at compose for `subbyte` and
# `subbyte_last_<bits>`, from the serialized REPR data for
# `subbyte_last_<bits>_read`.
my str $create_loop_source := '
sub census_CENSUSNAME_create($class) { nqp::create($class) }
sub census_CENSUSNAME_loop($class, @slot, int $count) {
    my int $created := 0;
    my int $index := 0;
    while $index < $count {
        nqp::bindpos(@slot, 0, census_CENSUSNAME_create($class));
        if nqp::eqaddr(nqp::what(nqp::atpos(@slot, 0)), $class) { $created++ }
        $index++;
    }
    "created=$created"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);';
sub create_loop(str $census_name, $class) {
    $compiler.eval(named_source($create_loop_source, $census_name));
    my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
    loop($class, nqp::list(nqp::null()), $loop_count)
}
t('loop.opaque.subbyte.create', { create_loop('subbyte', $subbyte_class) });
for (1, 2, 4) -> $last_bits {
    t("loop.opaque.subbyte.last.$last_bits.create", { create_loop("subbyte_last_$last_bits", nqp::atkey(%subbyte_last_classes, ~$last_bits)) });
    t("loop.opaque.subbyte.last.$last_bits.read.create", { create_loop("subbyte_last_$last_bits" ~ '_read', nqp::atkey(%subbyte_last_read_classes, ~$last_bits)) });
}
for (1, 2, 4) -> $narrow_bits {
    t("loop.opaque.subbyte.inherited.$narrow_bits.create", { create_loop("subbyte_inherited_$narrow_bits", nqp::atkey(%subbyte_child_classes, ~$narrow_bits)) });
    t("loop.opaque.subbyte.inherited.$narrow_bits.read.create", { create_loop("subbyte_inherited_$narrow_bits" ~ '_read', nqp::atkey(%subbyte_child_read_classes, ~$narrow_bits)) });
}
# The classes of `opaque.stub.*`: the census line of each routine holds the
# object's size, of the class composed here and of the class read back with
# its attribute type as a stub. The two are one size.
for (1, 2, 4, 8, 16, 32, 64) -> $stub_bits {
    t("loop.opaque.stub.$stub_bits.create", { create_loop("stub_$stub_bits", nqp::atkey(%stub_classes, ~$stub_bits)) });
    t("loop.opaque.stub.$stub_bits.read.create", { create_loop("stub_$stub_bits" ~ '_read', nqp::atkey(%stub_read_classes, ~$stub_bits)) });
}

say('done: p6int');
