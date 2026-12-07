# The P6num differential program (spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7 item 2).
#
# Drives every function of src/6model/reprs/P6num.c that nqp can reach, with
# fixed inputs: compose over the two legal widths, the three C type codes and
# the values it rejects or narrows; the storage spec operations; box, unbox
# and decont of the values where a 32-bit num differs from a 64-bit one; isnum;
# clone; num attributes inside a P6opaque object; and the same operations in
# loops long enough to be specialised and compiled.
#
# Since the ported-bugs interlude (2026-12-07, spec
# traces/llm/specs/2026-12-06-ported-bugs-interlude-design.md, areas A and D)
# compose checks a width at its full 64 bits before it stores anything, stores
# `unsigned` as 0 or 1, and refuses to change the width of a type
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
# A num is printed as the sixteen hex digits of its 64 bits, so that negative
# zero, the sign and the payload of a NaN and every rounding show. Nothing in
# the output varies from run to run: no addresses, no object ids, no hash
# iteration, no timings.
# tools/bench/repr/diff.sh --programs=p6 runs it on two builds and compares
# the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/p6-differential.md, and the places where the two widths
# differ, and where P6num differs from P6int, are listed in
# traces/llm/bench/p6-differences.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6num-diff.nqp
#
# The loops are compiled from source text at run time, one copy per type, for
# the reason given in p6int-diff.nqp. `opaque.stub.<bits>.*` (2026-12-07,
# OB44 of traces/llm/bench/cfix-open-bugs.md) reads a class back from a
# serialized context that holds its attribute type too and mixes a type
# composed here into an object of it; what the cases print with OB44's fix
# and without it is in traces/llm/bench/kb-expected/. Deliberately absent:
# an attribute whose type is recomposed to a wider width than its class laid
# out (a write past the attribute's slot).

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

# ------------------------------------------------------- nums as their bits

# A byte array to move 64 bits between a num and an int (nqp::writenum and
# nqp::readint with flags 13: eight bytes, little-endian).
my $byte_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($byte_type, nqp::hash('integer', nqp::hash('bits', 8, 'unsigned', 1)));
my $bytes_type := nqp::newtype(nqp::null(), 'VMArray');
nqp::composetype($bytes_type, nqp::hash('array', nqp::hash('type', $byte_type)));
my $scratch_bytes := nqp::create($bytes_type);
nqp::setelems($scratch_bytes, 8);
sub bits_of_num(num $value) { nqp::writenum($scratch_bytes, 0, $value, 13); nqp::readint($scratch_bytes, 0, 13) }
sub num_of_bits(int $bits) { nqp::writeint($scratch_bytes, 0, $bits, 13); nqp::readnum($scratch_bytes, 0, 13) }
my str $hex_digits := '0123456789abcdef';
sub hex_of_bits(int $bits) {
    my @digits := nqp::list_s();
    my int $shift := 60;
    while $shift >= 0 {
        nqp::push_s(@digits, nqp::substr($hex_digits, nqp::bitand_i(nqp::bitshiftr_i($bits, $shift), 15), 1));
        $shift := $shift - 4;
    }
    nqp::join('', @digits)
}
sub hex_of_num(num $value) { hex_of_bits(bits_of_num($value)) }
my int $sign_bit := nqp::bitshiftl_i(1, 63);

# ---------------------------------------------------------------- the types

sub new_num_type(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6num');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
# Composes $type with the given `float` hash. A throw leaves the type as the
# C left it, which is what the cases after a failed compose look at.
sub compose_float($type, $float_info) {
    nqp::composetype($type, nqp::hash('float', $float_info));
    $type
}
sub num_type(int $bits) { compose_float(new_num_type("n$bits"), nqp::hash('bits', $bits)) }

sub spec_of($type) {
    'prim=' ~ nqp::objprimspec($type) ~ ' bits=' ~ nqp::objprimbits($type) ~ ' unsigned=' ~ nqp::objprimunsigned($type)
}

# As in p6int-diff.nqp: a box that is read is put into this array and taken
# out again first, so that the specialiser does not replace the read by the
# value that went into the box (OB29).
my @hiding_place := nqp::list(nqp::null());
sub hide($box) {
    nqp::bindpos(@hiding_place, 0, $box);
    nqp::atpos(@hiding_place, 0)
}
sub box_num(num $value, $type) { hide(nqp::box_n($value, $type)) }

# 0.1 is 3fb999999999999a in 64 bits and 3fb99999a0000000 after a round trip
# through 32, so what comes back shows the stored width.
sub stored_as($type) { 'unbox_n=' ~ hex_of_num(nqp::unbox_n(box_num(0.1e0, $type))) }
sub reads_of($box) { 'unbox_n=' ~ hex_of_num(nqp::unbox_n($box)) ~ ' decont_n=' ~ hex_of_num(nqp::decont_n($box)) }

sub value_name(int $value) { $value < 0 ?? 'm' ~ (0 - $value) !! ~$value }

# ------------------------------------------------------------------ compose

for (32, 64) -> $bits {
    my $type;
    t("compose.bits.$bits.spec", { $type := num_type($bits); spec_of($type) });
    t("compose.bits.$bits.stores", { stored_as($type) });
}
# The C type codes: -1 float, -2 double, -3 long double (128 bits here, which
# compose rejects).
for (-1, -2, -3) -> $type_code {
    my str $case := 'compose.ctype.' ~ value_name($type_code);
    my $type := new_num_type('ctype');
    t("$case.compose", { compose_float($type, nqp::hash('bits', $type_code)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
}
# Values compose rejects, on a new type (64 bits) and on one composed to 32
# bits before. The type is used after the throw: the C has stored the
# rejected value by then.
for (0, 1, 2, 4, 8, 16, 31, 33, 63, 65, 80, 128, -4, -100) -> $bits {
    my str $case := 'compose.rejected.' ~ value_name($bits);
    my $type := new_num_type('rejected');
    t("$case.compose", { compose_float($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
}
for (0, 16, 128, -3) -> $bits {
    my str $case := 'compose.rejected.after32.' ~ value_name($bits);
    my $type := num_type(32);
    t("$case.compose", { compose_float($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
    t("$case.then32.spec", { compose_float($type, nqp::hash('bits', 32)); spec_of($type) });
    t("$case.then32.stores", { stored_as($type) });
}
# Values that only fit, or only fail, after the narrowing to 16 bits.
my @narrowed := nqp::list_i(65568, 65600, 65533, 65534, 65535, 65536, 32768, -65504, 4294967360, 9223372036854775807);
my int $narrowed_index := 0;
while $narrowed_index < nqp::elems(@narrowed) {
    my int $bits := nqp::atpos_i(@narrowed, $narrowed_index);
    my str $case := 'compose.narrowed.' ~ value_name($bits);
    my $type := new_num_type('narrowed');
    t("$case.compose", { compose_float($type, nqp::hash('bits', $bits)); 'composed' });
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
    $narrowed_index++;
}
# `float` present without `bits`: the width is left alone (P6int goes back
# to 64 in the same case).
t('compose.nobits.fresh.spec', { spec_of(compose_float(new_num_type('nobits'), nqp::hash())) });
t('compose.nobits.after32.spec', { spec_of(compose_float(num_type(32), nqp::hash())) });
t('compose.nobits.after32.stores', { stored_as(compose_float(num_type(32), nqp::hash())) });
t('compose.nobits.bits.null.after32.spec', { spec_of(compose_float(num_type(32), nqp::hash('bits', nqp::null()))) });
# No `float` key at all.
t('compose.nofloat.empty.fresh.spec', { my $type := new_num_type('nofloat'); nqp::composetype($type, nqp::hash()); spec_of($type) });
t('compose.nofloat.empty.after32.spec', { my $type := num_type(32); nqp::composetype($type, nqp::hash()); spec_of($type) });
t('compose.nofloat.integer.after32.spec', { my $type := num_type(32); nqp::composetype($type, nqp::hash('integer', nqp::hash('bits', 8))); spec_of($type) });
t('compose.nofloat.null.after32.spec', { my $type := num_type(32); nqp::composetype($type, nqp::null()); spec_of($type) });
t('compose.nofloat.float.null.after32.spec', { my $type := num_type(32); nqp::composetype($type, nqp::hash('float', nqp::null())); spec_of($type) });
t('compose.nofloat.after0.spec', {
    my $type := num_type(32);
    try { compose_float($type, nqp::hash('bits', 0)); CATCH { } }
    nqp::composetype($type, nqp::hash());
    spec_of($type) ~ ' ' ~ stored_as($type)
});
# After a failed compose to a width that is not 0 the same compose makes the
# spec from the width the failure left (`if (repr_data->bits)` is true), here
# through the `default:` arm of mk_storage_spec: the spec then says 16 bits,
# or 128, and a box holds 64.
t('compose.nofloat.after16.spec', {
    my $type := num_type(32);
    my str $after_failure := 'unset';
    try { compose_float($type, nqp::hash('bits', 16)); CATCH { $after_failure := spec_of($type) } }
    nqp::composetype($type, nqp::hash());
    "after the failure $after_failure then " ~ spec_of($type) ~ ' ' ~ stored_as($type)
});
t('compose.nofloat.after128.spec', {
    my $type := num_type(32);
    my str $after_failure := 'unset';
    try { compose_float($type, nqp::hash('bits', -3)); CATCH { $after_failure := spec_of($type) } }
    nqp::composetype($type, nqp::null());
    "after the failure $after_failure then " ~ spec_of($type) ~ ' ' ~ stored_as($type)
});
# The same with a `float` key that holds no `bits`, and one that holds a null.
t('compose.nobits.after16.spec', {
    my $type := num_type(32);
    try { compose_float($type, nqp::hash('bits', 16)); CATCH { } }
    compose_float($type, nqp::hash());
    spec_of($type) ~ ' ' ~ stored_as($type)
});
t('compose.nofloat.float.null.after16.spec', {
    my $type := num_type(32);
    try { compose_float($type, nqp::hash('bits', 16)); CATCH { } }
    nqp::composetype($type, nqp::hash('float', nqp::null()));
    spec_of($type) ~ ' ' ~ stored_as($type)
});
# Info of the wrong kind.
sub badinfo(str $case, $float_info) {
    my $type := num_type(32);
    t("compose.badinfo.$case.compose", { compose_float($type, $float_info); 'composed' });
    t("compose.badinfo.$case.spec", { spec_of($type) });
    t("compose.badinfo.$case.stores", { stored_as($type) });
}
badinfo('float.int', 64);
badinfo('float.str', 'sixty-four');
badinfo('float.list', nqp::list());
badinfo('bits.str', nqp::hash('bits', '64'));
badinfo('bits.num', nqp::hash('bits', 64e0));
badinfo('bits.typeobject', nqp::hash('bits', nqp::bootint()));
t('compose.badinfo.hash.int', { my $type := num_type(32); nqp::composetype($type, 64); spec_of($type) });
# A second compose and a third: each takes effect.
t('compose.second.32.then.64.then.32', {
    my $type := num_type(32);
    my str $first := stored_as($type);
    compose_float($type, nqp::hash('bits', 64));
    my str $second := spec_of($type) ~ ' ' ~ stored_as($type);
    compose_float($type, nqp::hash('bits', 32));
    "$first then $second then " ~ spec_of($type) ~ ' ' ~ stored_as($type)
});

# A box made at 64 bits and read after its type is composed to 32: the read
# takes the low four bytes as a 32-bit num. A clone made then, read at 64
# bits, has those four bytes and zeros. And a box made at 32 bits read at 64.
my num $pattern := num_of_bits(0x0123456789ABCDEF);
t('compose.live.64.read.at.32', {
    my $type := num_type(64);
    my $box := box_num($pattern, $type);
    compose_float($type, nqp::hash('bits', 32));
    my str $narrow_read := reads_of($box);
    my $narrow_clone := nqp::clone($box);
    compose_float($type, nqp::hash('bits', 64));
    "$narrow_read back " ~ reads_of($box) ~ ' clone ' ~ reads_of($narrow_clone)
});
t('compose.live.32.read.at.64', {
    my $type := num_type(32);
    my $box := box_num(0.1e0, $type);
    compose_float($type, nqp::hash('bits', 64));
    my str $wide_read := reads_of($box);
    my $wide_clone := nqp::clone($box);
    compose_float($type, nqp::hash('bits', 32));
    "$wide_read back " ~ reads_of($box) ~ ' clone ' ~ reads_of($wide_clone)
});

# ------------------------------------------------- the types of the matrix

# Name and type, in pairs: the two widths, the boot type, nqp's own num, and
# two types a failed compose left behind: `failed16` says 32 bits in its spec
# and stores 64, `failed0` has a width of 0 (the spec is then the default one
# and the specialiser treats it as 64).
my @matrix_types := nqp::list();
nqp::push(@matrix_types, 'n32'); nqp::push(@matrix_types, num_type(32));
nqp::push(@matrix_types, 'n64'); nqp::push(@matrix_types, num_type(64));
nqp::push(@matrix_types, 'bootnum'); nqp::push(@matrix_types, nqp::bootnum());
nqp::push(@matrix_types, 'nqpnum'); nqp::push(@matrix_types, num);
my $failed_16_type := num_type(32);
try { compose_float($failed_16_type, nqp::hash('bits', 16)); CATCH { } }
nqp::setdebugtypename($failed_16_type, 'failed16');
nqp::push(@matrix_types, 'failed16'); nqp::push(@matrix_types, $failed_16_type);
my $failed_0_type := num_type(32);
try { compose_float($failed_0_type, nqp::hash('bits', 0)); CATCH { } }
nqp::setdebugtypename($failed_0_type, 'failed0');
nqp::push(@matrix_types, 'failed0'); nqp::push(@matrix_types, $failed_0_type);

# The values, most given by their bits: zeros, the edges of the 32-bit num
# (its largest value, the last double that still rounds to it, the first that
# rounds to infinity; its smallest value, the tie below it that rounds to
# zero, the first double above that), a value 32 bits round, the edges of the
# 64-bit num, the infinities and NaNs of either sign, quiet and signalling,
# with payloads.
my @value_names := nqp::list_s();
my @values := nqp::list_n();
sub value(str $name, num $value) { nqp::push_s(@value_names, $name); nqp::push_n(@values, $value) }
value('zero', 0e0);
value('minus.zero', num_of_bits($sign_bit));
value('one', 1e0);
value('minus.one', -1e0);
value('tenth', 0.1e0);
value('third', nqp::div_n(1e0, 3e0));
value('pi', 3.141592653589793e0);
value('n32max', num_of_bits(0x47EFFFFFE0000000));
value('n32max.rounds.down', num_of_bits(0x47EFFFFFEFFFFFFF));
value('n32max.rounds.to.inf', num_of_bits(0x47EFFFFFF0000000));
value('n32max.negative.rounds.to.inf', num_of_bits(nqp::bitor_i($sign_bit, 0x47EFFFFFF0000000)));
value('ten.to.39', 1e39);
value('n32min', num_of_bits(0x36A0000000000000));
value('n32min.half.rounds.to.zero', num_of_bits(0x3690000000000000));
value('n32min.above.half', num_of_bits(0x3690000000000001));
value('n32min.negative.half', num_of_bits(nqp::bitor_i($sign_bit, 0x3690000000000000)));
value('two.to.24.plus.1', 16777217e0);
value('two.to.24.plus.3', 16777219e0);
value('n64max', num_of_bits(0x7FEFFFFFFFFFFFFF));
value('n64min', num_of_bits(0x0000000000000001));
value('inf', nqp::inf());
value('minus.inf', nqp::neginf());
value('nan', nqp::nan());
value('nan.negative', num_of_bits(nqp::bitor_i($sign_bit, 0x7FF8000000000000)));
value('nan.payload', num_of_bits(0x7FF8000000000123));
value('nan.payload.high', num_of_bits(0x7FFABCDE00000000));
value('nan.signalling', num_of_bits(0x7FF4000000000001));
value('nan.signalling.low', num_of_bits(0x7FF0000000000001));
value('nan.signalling.negative', num_of_bits(nqp::bitor_i($sign_bit, 0x7FF0000020000000)));
value('pattern', $pattern);

# ---------------------------------------------- the storage spec operations

my int $matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("spec.$type_name.type", { spec_of($type) });
    t("spec.$type_name.box", { spec_of(box_num(1e0, $type)) });
    $matrix_index := $matrix_index + 2;
}
t('spec.literal', { spec_of(1.5e0) });

# --------------------------------------------------- box, unbox and decont

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my num $value := nqp::atpos_n(@values, $value_index);
        t("value.$type_name." ~ nqp::atpos_s(@value_names, $value_index), {
            'boxed=' ~ hex_of_num($value) ~ ' ' ~ reads_of(box_num($value, $type))
        });
        $value_index++;
    }
    t("value.$type_name.typeobject.unbox_n", { hex_of_num(nqp::unbox_n($type)) });
    t("value.$type_name.typeobject.decont_n", { hex_of_num(nqp::decont_n($type)) });
    $matrix_index := $matrix_index + 2;
}

# The box functions P6num does not have, and the other tables' defaults.
my $kind_type := num_type(32);
nqp::setdebugtypename($kind_type, 'kind32');
my $kind_box := box_num(7.5e0, $kind_type);
t('kind.box_i', { nqp::box_i(1, $kind_type); 'boxed' });
t('kind.box_u', { my uint $unsigned_value := 1; nqp::box_u($unsigned_value, $kind_type); 'boxed' });
t('kind.box_s', { nqp::box_s('text', $kind_type); 'boxed' });
t('kind.unbox_i', { nqp::unbox_i($kind_box) });
t('kind.unbox_u', { my uint $unsigned_read := nqp::unbox_u($kind_box); my int $read_bits := $unsigned_read; $read_bits });
t('kind.unbox_s', { nqp::unbox_s($kind_box) });
t('kind.decont_i', { nqp::decont_i($kind_box) });
t('kind.decont_u', { my uint $unsigned_read := nqp::decont_u($kind_box); my int $read_bits := $unsigned_read; $read_bits });
t('kind.decont_s', { nqp::decont_s($kind_box) });
t('kind.getattr', { nqp::getattr($kind_box, $kind_type, '$!value'); 'read' });
t('kind.atpos', { nqp::atpos($kind_box, 0); 'read' });
t('kind.atkey', { nqp::atkey($kind_box, 'key'); 'read' });
t('kind.elems', { nqp::elems($kind_box) });
t('kind.reprname', { nqp::reprname($kind_box) ~ ' ' ~ nqp::reprname($kind_type) });
t('kind.create', { reads_of(hide(nqp::create($kind_type))) });

# -------------------------------------------------------------------- isnum

my $int_type_for_isnum := nqp::newtype(nqp::null(), 'P6int');
t('isnum.box', { nqp::isnum($kind_box) });
t('isnum.typeobject', { nqp::isnum($kind_type) });
t('isnum.bootnum.box', { nqp::isnum(box_num(1e0, nqp::bootnum())) });
t('isnum.bootnum.typeobject', { nqp::isnum(nqp::bootnum()) });
t('isnum.literal', { nqp::isnum(1.5e0) });
t('isnum.failed0.box', { nqp::isnum(box_num(1e0, $failed_0_type)) });
t('isnum.intbox', { nqp::isnum(nqp::box_i(1, $int_type_for_isnum)) });
t('isnum.intliteral', { nqp::isnum(1) });
t('isnum.str', { nqp::isnum('text') });
t('isnum.list', { nqp::isnum(nqp::list()) });
t('isnum.null', { nqp::isnum(nqp::null()) });
t('isnum.isint.isstr.box', { nqp::isint($kind_box) ~ ' ' ~ nqp::isstr($kind_box) });

# -------------------------------------------------------------------- clone

$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("clone.$type_name", {
        my $box := box_num($pattern, $type);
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
my $int8_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($int8_type, nqp::hash('integer', nqp::hash('bits', 8)));
my @num_attributes := nqp::list_s('$!n32', '$!n64', '$!n32b', '$!n64b');
my $attributes_class := opaque_class('Attributes', nqp::list(
    nqp::hash('name', '$!head'),
    attribute('$!n32', num_type(32)),
    attribute('$!byte', $int8_type),
    attribute('$!n64', num_type(64)),
    attribute('$!n32b', num_type(32)),
    attribute('$!n64b', num),
    attribute('$!tail', str),
));
sub all_attributes_of($object) {
    my $head := nqp::getattr($object, $attributes_class, '$!head');
    my str $tail := nqp::getattr_s($object, $attributes_class, '$!tail');
    'head=' ~ (nqp::isnull($head) ?? '<null>' !! $head)
        ~ ' n32=' ~ hex_of_num(nqp::getattr_n($object, $attributes_class, '$!n32'))
        ~ ' byte=' ~ nqp::getattr_i($object, $attributes_class, '$!byte')
        ~ ' n64=' ~ hex_of_num(nqp::getattr_n($object, $attributes_class, '$!n64'))
        ~ ' n32b=' ~ hex_of_num(nqp::getattr_n($object, $attributes_class, '$!n32b'))
        ~ ' n64b=' ~ hex_of_num(nqp::getattr_n($object, $attributes_class, '$!n64b'))
        ~ ' tail=' ~ (nqp::isnull_s($tail) ?? '<null>' !! $tail)
}
my $attributes_object := nqp::create($attributes_class);
t('opaque.fresh', { all_attributes_of($attributes_object) });
t('opaque.others.bound', {
    nqp::bindattr($attributes_object, $attributes_class, '$!head', 'head');
    nqp::bindattr_i($attributes_object, $attributes_class, '$!byte', -86);
    nqp::bindattr_s($attributes_object, $attributes_class, '$!tail', 'tail');
    nqp::bindattr_n($attributes_object, $attributes_class, '$!n32', 1.5e0);
    nqp::bindattr_n($attributes_object, $attributes_class, '$!n64', 2.5e0);
    nqp::bindattr_n($attributes_object, $attributes_class, '$!n32b', 3.5e0);
    nqp::bindattr_n($attributes_object, $attributes_class, '$!n64b', 4.5e0);
    all_attributes_of($attributes_object)
});
my int $attribute_index := 0;
while $attribute_index < nqp::elems(@num_attributes) {
    my str $attribute_name := nqp::atpos_s(@num_attributes, $attribute_index);
    my int $value_index := 0;
    while $value_index < nqp::elems(@values) {
        my num $value := nqp::atpos_n(@values, $value_index);
        t('opaque.' ~ nqp::substr($attribute_name, 2) ~ '.' ~ nqp::atpos_s(@value_names, $value_index), {
            nqp::bindattr_n($attributes_object, $attributes_class, $attribute_name, $value);
            all_attributes_of($attributes_object)
        });
        $value_index++;
    }
    $attribute_index++;
}
t('opaque.clone', { all_attributes_of(nqp::clone($attributes_object)) });
t('opaque.kind.getattr_i', { nqp::getattr_i($attributes_object, $attributes_class, '$!n32') });
t('opaque.kind.getattr_s', { nqp::getattr_s($attributes_object, $attributes_class, '$!n32') });
t('opaque.kind.bindattr_i', { nqp::bindattr_i($attributes_object, $attributes_class, '$!n32', 1); 'bound' });
t('opaque.kind.bindattr_s', { nqp::bindattr_s($attributes_object, $attributes_class, '$!n32', 'text'); 'bound' });
t('opaque.kind.getattr', {
    nqp::bindattr_n($attributes_object, $attributes_class, '$!n32', 0.1e0);
    my $boxed := nqp::getattr($attributes_object, $attributes_class, '$!n32');
    nqp::isnum($boxed) ~ ' ' ~ reads_of($boxed)
});

# A class read back from a serialized context that holds its attribute type
# too (OB44 in traces/llm/bench/cfix-open-bugs.md; p6int-diff.nqp has the
# account at its `opaque.stub.*`). The class is laid out while its attribute
# type is a stub; a stub of P6num has the type's width, so the class read
# back has the layout of the class composed here. A mixin type composed in
# this process from the class read back, with one 64-bit integer attribute
# of its own after the class's two, is then mixed into an object of it: the
# class's attributes must be where the class read back has them.
#
# Without OB44's fix a stub answered 64 bits. For the 32-bit type the class
# read back and the mixin type then have one size, nothing is copied, and
# `.mixin` prints `$!b` as zero (read from inside the eight bytes of `$!a`)
# and `$!extra` as the 32 bits of the num32 in `$!b`'s eight bytes. No
# attribute here is an object.
my @kept_contexts := nqp::list();
sub read_back_with_types(str $context_name, $class, @attribute_types) {
    my $own_context := nqp::createsc("P6NUM_DIFF_$context_name" ~ '_OWN');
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
    my $read_context := nqp::createsc("P6NUM_DIFF_$context_name" ~ '_OWN_READ');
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
sub stub_attributes_of($object, $class) {
    'a=' ~ hex_of_num(nqp::getattr_n($object, $class, '$!a')) ~ ' b=' ~ hex_of_num(nqp::getattr_n($object, $class, '$!b'))
}
for (32, 64) -> $stub_bits {
    my str $case := "opaque.stub.$stub_bits";
    my $attribute_type := num_type($stub_bits);
    my $class := opaque_class("Stub$stub_bits", nqp::list(attribute('$!a', $attribute_type), attribute('$!b', $attribute_type)));
    my $read_class;
    my $read_attribute_type;
    my $mixin_type;
    my $object;
    t("$case.read.spec", {
        my @read_objects := read_back_with_types("stub_$stub_bits", $class, nqp::list($attribute_type));
        $read_class := nqp::atpos(@read_objects, 0);
        $read_attribute_type := nqp::atpos(@read_objects, 1);
        nqp::setdebugtypename($read_class, "StubRead$stub_bits");
        spec_of($read_attribute_type)
    });
    t("$case.read.bound", {
        $object := nqp::create($read_class);
        nqp::bindattr_n($object, $read_class, '$!a', -2.5e0);
        nqp::bindattr_n($object, $read_class, '$!b', 0.1e0);
        nqp::force_gc();
        stub_attributes_of($object, $read_class)
    });
    t("$case.mixin", {
        $mixin_type := nqp::newmixintype(nqp::null(), 'P6opaque');
        nqp::setdebugtypename($mixin_type, "StubMixin$stub_bits");
        nqp::composetype($mixin_type, nqp::hash('attribute', nqp::list(
            nqp::list($mixin_type, nqp::list(attribute('$!extra', int)), nqp::list($read_class)),
            nqp::list($read_class, nqp::list(attribute('$!a', $read_attribute_type), attribute('$!b', $read_attribute_type)), nqp::list()))));
        nqp::rebless($object, $mixin_type);
        stub_attributes_of($object, $read_class) ~ ' extra=' ~ nqp::getattr_i($object, $mixin_type, '$!extra')
    });
    t("$case.mixin.bound", {
        nqp::bindattr_i($object, $mixin_type, '$!extra', -86);
        nqp::bindattr_n($object, $read_class, '$!b', 3.5e0);
        nqp::force_gc();
        stub_attributes_of($object, $read_class) ~ ' extra=' ~ nqp::getattr_i($object, $mixin_type, '$!extra')
    });
}

# An attribute whose type is composed to 32 bits after the class was laid
# out for 64: a bind writes four bytes of the slot and leaves the others.
my $retyped_type := num_type(64);
my $retyped_class := opaque_class('Retyped', nqp::list(
    attribute('$!before', num_type(64)),
    attribute('$!retyped', $retyped_type),
    attribute('$!after', num_type(64)),
));
my $retyped_object := nqp::create($retyped_class);
sub retyped_attributes() {
    'before=' ~ hex_of_num(nqp::getattr_n($retyped_object, $retyped_class, '$!before'))
        ~ ' retyped=' ~ hex_of_num(nqp::getattr_n($retyped_object, $retyped_class, '$!retyped'))
        ~ ' after=' ~ hex_of_num(nqp::getattr_n($retyped_object, $retyped_class, '$!after'))
}
t('opaque.retyped.fresh', {
    nqp::bindattr_n($retyped_object, $retyped_class, '$!before', num_of_bits(-1));
    nqp::bindattr_n($retyped_object, $retyped_class, '$!retyped', $pattern);
    nqp::bindattr_n($retyped_object, $retyped_class, '$!after', num_of_bits(-1));
    retyped_attributes()
});
t('opaque.retyped.narrow', {
    compose_float($retyped_type, nqp::hash('bits', 32));
    my str $before_bind := retyped_attributes();
    nqp::bindattr_n($retyped_object, $retyped_class, '$!retyped', 0.1e0);
    "$before_bind bound " ~ retyped_attributes()
});
t('opaque.retyped.wide', { compose_float($retyped_type, nqp::hash('bits', 64)); retyped_attributes() });

# ---------------------- what the ported-bugs interlude fixed (areas A, D)

# Cases added with the fixes of traces/llm/specs/
# 2026-12-06-ported-bugs-interlude-design.md (the list is
# traces/llm/bench/pb-expected/new-cases.tsv), so that the fixed behaviour is
# compared between the builds from then on. They are after the older cases
# and before the loops, so that no older line moves.

# Area A: a refused compose on a 64-bit type leaves it as it was (the older
# cases have the refused compose on a 32-bit type).
for (0, 16, 128) -> $bits {
    my str $case := 'compose.rejected.after64.' ~ value_name($bits);
    my $type := num_type(64);
    try { compose_float($type, nqp::hash('bits', $bits)); CATCH { } }
    t("$case.spec", { spec_of($type) });
    t("$case.stores", { stored_as($type) });
}

# Area D: a second compose to the width the type has is accepted and changes
# nothing.
for (32, 64) -> $bits {
    my $type := num_type($bits);
    t("compose.second.same.$bits.spec", { compose_float($type, nqp::hash('bits', $bits)); spec_of($type) });
    t("compose.second.same.$bits.stores", { stored_as($type) });
}

# Area D: the first compose of a type that has been used. The type is new
# (64 bits, never composed); one object of it is made by box_n or by cloning
# a box, and then the type is composed to 32 bits, which is refused, or to
# what it is, which is accepted. The refusal of a type that was never
# composed says "is already in use and cannot be composed with another
# width"; the refusal of a type that has been composed (every other refused
# compose of this program) says "is already composed with another width",
# also when the type has been used as well.
sub first_compose_after(str $case, &use_type, int $bits) {
    my $type := new_num_type('instantiated');
    use_type($type);
    t("compose.instance.first.$case", { compose_float($type, nqp::hash('bits', $bits)); 'composed; ' ~ spec_of($type) });
}
first_compose_after('box.32', -> $type { box_num($pattern, $type) }, 32);
first_compose_after('clone.32', -> $type { nqp::clone(box_num($pattern, $type)) }, 32);
first_compose_after('same', -> $type { box_num($pattern, $type) }, 64);
# A type without a debug name is <anon> in that text too.
t('compose.instance.first.anon.32', {
    my $unnamed_type := nqp::newtype(nqp::null(), 'P6num');
    box_num($pattern, $unnamed_type);
    compose_float($unnamed_type, nqp::hash('bits', 32));
    'composed; ' ~ spec_of($unnamed_type)
});
# One type through both texts. It has a box and was never composed: a
# compose to 32 bits is refused as "in use", and so is the same compose
# again (the refused compose did not make the type composed). The compose
# to the width the type has, 64 bits, is accepted, and from then on the
# type is composed: the refusal says so.
sub compose_outcome($type, int $bits) {
    my str $outcome := 'composed';
    try { compose_float($type, nqp::hash('bits', $bits)); CATCH { $outcome := 'DIED ' ~ nqp::getmessage($!) } }
    $outcome
}
t('compose.instance.first.then', {
    my $type := new_num_type('instantiated_then');
    box_num($pattern, $type);
    compose_outcome($type, 32) ~ ' / ' ~ compose_outcome($type, 32) ~ ' / ' ~ compose_outcome($type, 64)
        ~ ' / ' ~ compose_outcome($type, 32) ~ ' / ' ~ spec_of($type)
});

# ---------------------------------------------------------------- the loops

# Compiled from this text once per type (see p6int-diff.nqp). Iteration N
# boxes a value of the table above when N is odd and N * 0.37 when it is
# even; the result is three checksums over the bits of all reads. The
# routines are named census_<name>_<operation> for the spesh census
# (CENSUSNAME in the text is replaced by the name the case gives its type).
my str $box_loop_source := '
sub census_CENSUSNAME_box_n($type, num $value) { nqp::box_n($value, $type) }
sub census_CENSUSNAME_unbox_n($box) { nqp::unbox_n($box) }
sub census_CENSUSNAME_decont_n($box) { nqp::decont_n($box) }
sub census_CENSUSNAME_loop($type, @values, $scratch_bytes, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $low_sum := 0;
    my int $high_sum := 0;
    my int $xor_fold := 0;
    my int $index := 0;
    while $index < $count {
        my num $value := $index % 2 ?? nqp::atpos_n(@values, nqp::div_i($index, 2) % $value_count) !! nqp::mul_n($index, 0.37e0);
        my $box := census_CENSUSNAME_box_n($type, $value);
        nqp::writenum($scratch_bytes, 0, census_CENSUSNAME_unbox_n($box), 13);
        my int $read_1 := nqp::readint($scratch_bytes, 0, 13);
        nqp::writenum($scratch_bytes, 0, census_CENSUSNAME_decont_n($box), 13);
        my int $read_2 := nqp::readint($scratch_bytes, 0, 13);
        $low_sum := $low_sum + nqp::bitand_i($read_1, 0xFFFFFFFF) + nqp::bitand_i($read_2, 0xFFFFFFFF);
        $high_sum := $high_sum + nqp::bitand_i(nqp::bitshiftr_i($read_1, 32), 0xFFFFFFFF) + nqp::bitand_i(nqp::bitshiftr_i($read_2, 32), 0xFFFFFFFF);
        $xor_fold := nqp::bitxor_i($xor_fold, nqp::bitxor_i($read_1, nqp::bitshiftl_i($read_2, 1)));
        $index++;
    }
    "low=$low_sum high=$high_sum xor=$xor_fold"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);';
my $compiler := nqp::getcomp('nqp');
my int $loop_count := 120000;
# The text with CENSUSNAME replaced.
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
sub box_loop(str $census_name, $type) {
    $compiler.eval(named_source($box_loop_source, $census_name));
    my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
    loop($type, @values, $scratch_bytes, $loop_count)
}
$matrix_index := 0;
while $matrix_index < nqp::elems(@matrix_types) {
    my str $type_name := @matrix_types[$matrix_index];
    my $type := @matrix_types[$matrix_index + 1];
    t("loop.$type_name", { box_loop($type_name, $type) });
    $matrix_index := $matrix_index + 2;
}
# A 64-bit type whose objects are finalized: the box is not rewritten.
my $finalized_type := num_type(64);
nqp::setdebugtypename($finalized_type, 'finalized64');
nqp::settypefinalize($finalized_type, 1);
t('loop.finalized64', { box_loop('finalized64', $finalized_type) });

# The attributes of the P6opaque class, each bound and read in its own
# compiled copy of this text (the attribute name is written into it, and
# into the routines' names: census_attribute_<name>_<operation>).
sub attribute_loop_source(str $attribute_name) {
    my str $name_literal := "'" ~ $attribute_name ~ "'";
    named_source('
sub census_CENSUSNAME_bindattr_n($object, $class, num $value) { nqp::bindattr_n($object, $class, ' ~ $name_literal ~ ', $value) }
sub census_CENSUSNAME_getattr_n($object, $class) { nqp::getattr_n($object, $class, ' ~ $name_literal ~ ') }
sub census_CENSUSNAME_loop($object, $class, @values, $scratch_bytes, int $count) {
    my int $value_count := nqp::elems(@values);
    my int $low_sum := 0;
    my int $high_sum := 0;
    my int $xor_fold := 0;
    my int $index := 0;
    while $index < $count {
        my num $value := $index % 2 ?? nqp::atpos_n(@values, nqp::div_i($index, 2) % $value_count) !! nqp::mul_n($index, 0.37e0);
        census_CENSUSNAME_bindattr_n($object, $class, $value);
        nqp::writenum($scratch_bytes, 0, census_CENSUSNAME_getattr_n($object, $class), 13);
        my int $read := nqp::readint($scratch_bytes, 0, 13);
        $low_sum := $low_sum + nqp::bitand_i($read, 0xFFFFFFFF);
        $high_sum := $high_sum + nqp::bitand_i(nqp::bitshiftr_i($read, 32), 0xFFFFFFFF);
        $xor_fold := nqp::bitxor_i($xor_fold, $read);
        $index++;
    }
    "low=$low_sum high=$high_sum xor=$xor_fold"
}
nqp::bindhllsym("nqp", "p6_diff_loop", &census_CENSUSNAME_loop);', 'attribute_' ~ nqp::substr($attribute_name, 2))
}
$attribute_index := 0;
while $attribute_index < nqp::elems(@num_attributes) {
    my str $attribute_name := nqp::atpos_s(@num_attributes, $attribute_index);
    t('loop.opaque.' ~ nqp::substr($attribute_name, 2), {
        $compiler.eval(attribute_loop_source($attribute_name));
        my &loop := nqp::gethllsym('nqp', 'p6_diff_loop');
        loop($attributes_object, $attributes_class, @values, $scratch_bytes, $loop_count) ~ ' then ' ~ all_attributes_of($attributes_object)
    });
    $attribute_index++;
}

say('done: p6num');
