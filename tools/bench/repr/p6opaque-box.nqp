# The P6opaque box and delegate differential program (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Drives the box functions and the delegates of src/6model/reprs/P6opaque.c
# with fixed inputs: box_i, box_u, box_n, box_s into types whose box target
# is an int, an int32, a uint, an int and a uint (X1), a num, a num32, a
# str, a P6bigint (alone, and with another attribute), and an int, a num and
# a str together; unbox_*, decont_* of each; the uint edges of spec Review
# Focus 2 (0, 2**31-1, 2**31, 2**63-1, 2**63, 2**64-1 through box_u, unbox_u
# and decont_u; -1, -2**31, -2**63 and -2**64 into a uint, each read once
# and in a loop of 100,000: only -1, which a P6bigint holds as a small
# value, wraps; -2**31 and below, which nqp::fromstr_I leaves as big values,
# are refused, R13/R14); the storage spec's
# can_box (X1, through the can-unbox-to-* syscalls); the big-integer ops of
# an object with a P6bigint box target reblessed to a mixin type, with a hot
# bool_I (M10); the refusals of a type without the box target. Then the
# positional and associative delegates: every delegated operation on a
# bound delegate, an unbound one with an auto-viv value (vivified), an
# unbound one without (nqp's `@!` attribute: VMNull refuses, R21), and a
# type without a delegate. Then loops of 100,000 iterations of box and unbox
# compiled from text one copy per type, so that the specialiser's P6opaque
# hook rewrites them (sp_fastbox_bi, sp_fastcreate with sp_bind_n or
# sp_bind_s_nowb, sp_p6oget_bi, the constants of a known unbox; the census
# of tools/bench/repr/spesh-census.py --ops=p6opaque lists what it did), and
# loops of the delegated operations, which the hook has no arm for: it
# leaves each with the comment "reprop <op> unsupported in P6Opaque <type>"
# (its default arm), which the census keeps.
#
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# Nothing in the output varies from run to run: no addresses, no object ids,
# no hash iteration order, no timings. A num is printed as the sixteen hex
# digits of its 64 bits, a str as its length and SHA-1 where it is long.
# Each line prints the same with the specialiser and without it.
# tools/bench/repr/diff.sh --programs=p6opaque runs it on two builds and
# compares the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/po-base.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6opaque-box.nqp

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

class BigStore is repr('P6bigint') { }
class IntBox { has int $!v is box_target; }
class Int32Box { has int32 $!v is box_target; }
class UintBox { has uint $!v is box_target; }
class IntUintBox { has int $!i is box_target; has uint $!u is box_target; }
class IntUintNumBox { has int $!i is box_target; has uint $!u is box_target; has num $!n is box_target; }
class NumBox { has num $!v is box_target; }
class Num32Box { has num32 $!v is box_target; }
class StrBox { has str $!v is box_target; }
class BigBox { has BigStore $!v is box_target; }
class BigBoxExtra { has BigStore $!v is box_target; has $!other; }
class AllBox { has int $!i is box_target; has num $!n is box_target; has str $!s is box_target; has $!other; }
class NoBox { has $!x; has int $!i; }
my @box_types := nqp::list(IntBox, Int32Box, UintBox, IntUintBox, IntUintNumBox, NumBox, Num32Box, StrBox, BigBox, BigBoxExtra, AllBox, NoBox);
sub type_name($type) { $type.HOW.name($type) }

# ------------------------------------------------------- printing a value

my $byte_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($byte_type, nqp::hash('integer', nqp::hash('bits', 8, 'unsigned', 1)));
my $bytes_type := nqp::newtype(nqp::null(), 'VMArray');
nqp::composetype($bytes_type, nqp::hash('array', nqp::hash('type', $byte_type)));
my $scratch_bytes := nqp::create($bytes_type);
nqp::setelems($scratch_bytes, 8);
my str $hex_digits := '0123456789abcdef';
sub hex_of_num(num $value) {
    nqp::writenum($scratch_bytes, 0, $value, 13);
    my @parts := nqp::list_s();
    my int $index := 7;
    while $index >= 0 {
        my int $byte := nqp::atpos_i($scratch_bytes, $index);
        nqp::push_s(@parts, nqp::substr($hex_digits, nqp::bitshiftr_i($byte, 4), 1) ~ nqp::substr($hex_digits, nqp::bitand_i($byte, 15), 1));
        $index--;
    }
    nqp::join('', @parts)
}
sub num_of_bits(int $bits) { nqp::writeint($scratch_bytes, 0, $bits, 13); nqp::readnum($scratch_bytes, 0, 13) }
sub str_text(str $value) {
    nqp::isnull_s($value) ?? '<null>' !! nqp::chars($value) > 40 ?? 'chars=' ~ nqp::chars($value) ~ ',sha1=' ~ nqp::sha1($value) !! "'$value'"
}
sub uint_text(uint $value) { nqp::coerce_us($value) }

# Every way a box reads back: unbox_i, unbox_u, unbox_n, unbox_s, decont_i,
# decont_u, decont_n, decont_s, and the big-integer ops where the type has a
# P6bigint box target. With $type_object (the box is a type object) an
# unbox_i or unbox_u that throws prints only "refused": the text of those
# two depends on the path (the interpreter's own, "to an int." and "a
# P6opaque (T) type object", or that of MVM_repr_get_int and
# MVM_repr_get_uint, which JIT-compiled code calls: "to int." and "to an
# unsigned int."), so it is not the same with every setting, and it is not
# P6opaque's. The other seven reads of a type object print their message:
# each has one text on every path (unbox_n's is worded alike in the
# interpreter and in MVM_repr_get_num; unbox_s and the four deconts call
# the MVM_repr_get_* functions on every path; tostr_I's is bigintops.c's).
sub reads($box, int $type_object = 0) {
    my @parts := nqp::list_s();
    nqp::push_s(@parts, 'i=' ~ read_one({ nqp::unbox_i($box) }, $type_object));
    nqp::push_s(@parts, 'u=' ~ read_one({ uint_text(nqp::unbox_u($box)) }, $type_object));
    nqp::push_s(@parts, 'n=' ~ read_one({ hex_of_num(nqp::unbox_n($box)) }));
    nqp::push_s(@parts, 's=' ~ read_one({ str_text(nqp::unbox_s($box)) }));
    nqp::push_s(@parts, 'di=' ~ read_one({ nqp::decont_i($box) }));
    nqp::push_s(@parts, 'du=' ~ read_one({ uint_text(nqp::decont_u($box)) }));
    nqp::push_s(@parts, 'dn=' ~ read_one({ hex_of_num(nqp::decont_n($box)) }));
    nqp::push_s(@parts, 'ds=' ~ read_one({ str_text(nqp::decont_s($box)) }));
    nqp::push_s(@parts, 'I=' ~ read_one({ nqp::tostr_I($box) }));
    nqp::join(' ', @parts)
}
# A read that throws prints the message in brackets ("refused" with $quiet).
sub read_one(&read, int $quiet = 0) {
    my $text;
    try { $text := read(); CATCH { $text := $quiet ?? 'refused' !! '[' ~ nqp::getmessage($!) ~ ']' } }
    $text
}

# ------------------------------------------------------- the values

my @int_values := nqp::list_i(0, 1, -1, 127, -129, 32768, 2147483647, 2147483648, -2147483648, -2147483649,
    4294967295, 0x0123456789ABCDEF, 9223372036854775807, nqp::bitshiftl_i(1, 63));
my @int_names := nqp::list_s('0', '1', 'm1', '127', 'm129', '32768', '2p31m1', '2p31', 'm2p31', 'm2p31m1', '2p32m1',
    'pattern', '2p63m1', 'm2p63');
# The uint values of Review Focus 2, by their 64 bits.
my @uint_bits := nqp::list_i(0, 2147483647, 2147483648, 9223372036854775807, nqp::bitshiftl_i(1, 63), -1);
my @uint_names := nqp::list_s('0', '2p31m1', '2p31', '2p63m1', '2p63', '2p64m1');
my @num_bits := nqp::list_i(0, nqp::bitshiftl_i(1, 63), 0x3FF8000000000000, 0x3FB999999999999A, 0x47EFFFFFF0000000,
    1, 0x7FF0000000000000, 0xFFF0000000000000, 0x7FF8000000000123);
my @num_names := nqp::list_s('zero', 'minus_zero', '1.5', 'tenth', 'n32max_rounds', 'n64min', 'inf', 'minus_inf', 'nan_payload');
my str $long_string := nqp::x("abc\x[301]", 100);
my @str_values := nqp::list_s('', '42', '-7.5e0', 'text', "\x[1F600]", $long_string, nqp::null_s());
my @str_names := nqp::list_s('empty', '42', 'm7.5', 'text', 'emoji', 'long', 'null');
my @big_texts := nqp::list_s('0', '-1', '2147483647', '2147483648', '-2147483648', '-2147483649', '9223372036854775807',
    '9223372036854775808', '-9223372036854775808', '-9223372036854775809', '18446744073709551615', '18446744073709551616',
    '-18446744073709551616', '-1180591620717411303424');
my @big_names := nqp::list_s('0', 'm1', '2p31m1', '2p31', 'm2p31', 'm2p31m1', '2p63m1', '2p63', 'm2p63', 'm2p63m1',
    '2p64m1', '2p64', 'm2p64', 'm2p70');

# ------------------------------------------------------- the cases

for @box_types -> $type {
    my str $name := type_name($type);
    t("$name.can_box", {
        my $object := nqp::create($type);
        'int ' ~ nqp::syscall('can-unbox-to-int', $object) ~ ' num ' ~ nqp::syscall('can-unbox-to-num', $object)
            ~ ' str ' ~ nqp::syscall('can-unbox-to-str', $object)
    });
    t("$name.fresh", { reads(nqp::create($type)) });
    my int $index := 0;
    while $index < nqp::elems(@int_values) {
        t("$name.box_i." ~ nqp::atpos_s(@int_names, $index), { reads(nqp::box_i(nqp::atpos_i(@int_values, $index), $type)) });
        $index++;
    }
    $index := 0;
    while $index < nqp::elems(@uint_bits) {
        t("$name.box_u." ~ nqp::atpos_s(@uint_names, $index), { my uint $value := nqp::atpos_i(@uint_bits, $index); reads(nqp::box_u($value, $type)) });
        $index++;
    }
    $index := 0;
    while $index < nqp::elems(@num_bits) {
        t("$name.box_n." ~ nqp::atpos_s(@num_names, $index), { reads(nqp::box_n(num_of_bits(nqp::atpos_i(@num_bits, $index)), $type)) });
        $index++;
    }
    $index := 0;
    while $index < nqp::elems(@str_values) {
        t("$name.box_s." ~ nqp::atpos_s(@str_names, $index), { reads(nqp::box_s(nqp::atpos_s(@str_values, $index), $type)) });
        $index++;
    }
    $index := 0;
    while $index < nqp::elems(@big_texts) {
        t("$name.fromstr_I." ~ nqp::atpos_s(@big_names, $index), { reads(nqp::fromstr_I(nqp::atpos_s(@big_texts, $index), $type)) });
        $index++;
    }
    t("$name.typeobject", { reads($type, 1) });
}

# Review Focus 2 in one place: the uint edges through box_u, unbox_u and
# decont_u of a uint, an int and a big-integer box target, and the
# negatives into a uint, from a big-integer box made by nqp::fromstr_I: -1
# (held as a small value) wraps to 2**64-1; -2**31, -2**63 and -2**64 (held
# as big values) are refused. An int box target refuses the big integer
# itself (get_boxed_ref).
for nqp::list(UintBox, IntBox, BigBox) -> $type {
    my int $index := 0;
    while $index < nqp::elems(@uint_bits) {
        t('uint.' ~ type_name($type) ~ '.' ~ nqp::atpos_s(@uint_names, $index), {
            my uint $value := nqp::atpos_i(@uint_bits, $index);
            my $box := nqp::box_u($value, $type);
            uint_text(nqp::unbox_u($box)) ~ ' ' ~ uint_text(nqp::decont_u($box)) ~ ' ' ~ read_one({ nqp::unbox_i($box) })
        });
        $index++;
    }
}
for nqp::list_s('-1', '-2147483648', '-9223372036854775808', '-18446744073709551616') -> $text {
    t("uint.negative.$text", {
        my $box := nqp::fromstr_I($text, BigBox);
        read_one({ uint_text(nqp::unbox_u($box)) }) ~ ' ' ~ read_one({ uint_text(nqp::decont_u($box)) })
    });
    t("uint.negative.int.$text", {
        my $box := nqp::fromstr_I($text, IntBox);
        read_one({ uint_text(nqp::unbox_u($box)) })
    });
}
# The same negatives hot: each read 100,000 times through a routine the
# specialiser compiles (negative_unbox_u, negative_decont_u; the census has
# what it made of them), and the boxing into an int box target 100,000
# times. The result is the tally of the loop: every distinct outcome (the
# value read, or the message in brackets) with the number of iterations
# that gave it, in the order of first appearance; one outcome with all
# 100,000 on every setting is what the C gives.
sub negative_unbox_u($box) { nqp::unbox_u($box) }
sub negative_decont_u($box) { nqp::decont_u($box) }
sub negative_into_int_box(str $text) { nqp::unbox_u(nqp::fromstr_I($text, IntBox)) }
sub negative_outcome(&read, $subject) {
    my str $outcome;
    try { $outcome := uint_text(read($subject)); CATCH { $outcome := '[' ~ nqp::getmessage($!) ~ ']' } }
    $outcome
}
sub negative_tally(&read, $subject) {
    my %count_of_outcome := nqp::hash();
    my @outcomes_in_order := nqp::list_s();
    my int $iteration := 0;
    while $iteration < 100000 {
        my str $outcome := negative_outcome(&read, $subject);
        if nqp::existskey(%count_of_outcome, $outcome) {
            %count_of_outcome{$outcome} := %count_of_outcome{$outcome} + 1;
        }
        else {
            %count_of_outcome{$outcome} := 1;
            nqp::push_s(@outcomes_in_order, $outcome);
        }
        $iteration++;
    }
    my @parts := nqp::list_s();
    for @outcomes_in_order -> $outcome { nqp::push_s(@parts, $outcome ~ ' x' ~ %count_of_outcome{$outcome}) }
    nqp::join(' | ', @parts)
}
for nqp::list_s('-1', '-2147483648', '-9223372036854775808', '-18446744073709551616') -> $text {
    t("uint.negative.loop.$text", {
        my $box := nqp::fromstr_I($text, BigBox);
        'unbox_u ' ~ negative_tally(&negative_unbox_u, $box) ~ '; decont_u ' ~ negative_tally(&negative_decont_u, $box)
    });
    t("uint.negative.int.loop.$text", { negative_tally(&negative_into_int_box, $text) });
}

# The big-integer ops of each box with a P6bigint target, and of a box whose
# body was replaced by a rebless to a mixin type (M10): getattr_i, tostr_I,
# bool_I (also hot, in a loop the specialiser compiles: sp_bool_I reads the
# P6bigint through the replaced body), add_I.
my $shared_key := nqp::newtype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($shared_key, 'SharedKey');
my $extra_key := nqp::newtype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($extra_key, 'ExtraKey');
my $hand_big := nqp::newtype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($hand_big, 'HandBig');
nqp::composetype($hand_big, nqp::hash('attribute', nqp::list(
    nqp::list($shared_key, nqp::list(nqp::hash('name', '$!v', 'type', BigStore, 'box_target', 1)), nqp::list()))));
my $hand_big_mixin := nqp::newmixintype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($hand_big_mixin, 'HandBigMixin');
nqp::composetype($hand_big_mixin, nqp::hash('attribute', nqp::list(
    nqp::list($extra_key, nqp::list(nqp::hash('name', '$!extra')), nqp::list($shared_key)),
    nqp::list($shared_key, nqp::list(nqp::hash('name', '$!v', 'type', BigStore, 'box_target', 1)), nqp::list()))));
my $hand_big_other := nqp::newtype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($hand_big_other, 'HandBigOther');
nqp::composetype($hand_big_other, nqp::hash('attribute', nqp::list(
    nqp::list($extra_key, nqp::list(nqp::hash('name', '$!extra')), nqp::list($shared_key)),
    nqp::list($shared_key, nqp::list(nqp::hash('name', '$!v', 'type', BigStore, 'box_target', 1)), nqp::list()))));
sub truth_once($object) { nqp::bool_I($object) }
sub truth_loop($object) { my int $truth := 0; my int $count := 0; my int $index := 0; while $index < 100000 { $truth := truth_once($object); $count := $count + $truth; $index++ }; "last $truth count $count" }
sub add_once($object, $type) { nqp::add_I($object, $object, $type) }
sub add_loop($object) { my $sum; my int $index := 0; while $index < 100000 { $sum := add_once($object, nqp::what($object)); $index++ }; nqp::tostr_I($sum) }
t('m10.plain', { my $box := nqp::box_i(5, $hand_big); nqp::tostr_I($box) ~ ' ' ~ truth_loop($box) });
t('m10.rebless.nonmixin', { my $box := nqp::box_i(5, $hand_big); nqp::rebless($box, $hand_big_other); 'reblessed' });
t('m10.rebless.mixin', {
    my $box := nqp::box_i(5, $hand_big);
    nqp::rebless($box, $hand_big_mixin);
    nqp::force_gc();
    my str $first := 'getattr_i ' ~ nqp::getattr_i($box, $shared_key, '$!v') ~ ' tostr_I ' ~ nqp::tostr_I($box);
    nqp::bindattr_i($box, $shared_key, '$!v', 0);
    "$first; after a bind of 0: getattr_i " ~ nqp::getattr_i($box, $shared_key, '$!v') ~ ' tostr_I ' ~ nqp::tostr_I($box)
        ~ ' bool_I ' ~ truth_loop($box) ~ ' add_I ' ~ add_loop($box) ~ ' unbox_i ' ~ nqp::unbox_i($box)
});
t('m10.rebless.mixin.big', {
    my $box := nqp::fromstr_I('-1180591620717411303424', $hand_big);
    nqp::rebless($box, $hand_big_mixin);
    nqp::force_gc();
    nqp::tostr_I($box) ~ ' ' ~ truth_loop($box) ~ ' ' ~ nqp::tostr_I(nqp::add_I($box, $box, $hand_big_mixin))
});

# A type without a box target of the kind: the refusals.
t('refuse.box_i', { nqp::box_i(1, NoBox) });
t('refuse.box_u', { my uint $value := 1; nqp::box_u($value, NoBox) });
t('refuse.box_n', { nqp::box_n(1e0, NoBox) });
t('refuse.box_s', { nqp::box_s('x', NoBox) });
t('refuse.unbox', { reads(nqp::create(NoBox)) });
t('refuse.box_s.into.int', { nqp::box_s('x', IntBox) });
t('refuse.box_n.into.str', { nqp::box_n(1e0, StrBox) });
t('refuse.bigint.op', { nqp::bool_I(nqp::create(IntBox)) });

# ------------------------------------------------------------ delegates

class PosDel { has $!list is positional_delegate; }
class PosDelArray { has @!list is positional_delegate; }
class AssDel { has $!hash is associative_delegate; }
class AssDelHash { has %!hash is associative_delegate; }
class BothDel { has $!list is positional_delegate; has $!hash is associative_delegate; }
# Hand-made: a positional delegate whose auto-viv value is a list (each
# object vivifies a copy), an associative one whose value is a hash.
my $viv_del := nqp::newtype(nqp::null(), 'P6opaque');
nqp::setdebugtypename($viv_del, 'VivDel');
nqp::composetype($viv_del, nqp::hash('attribute', nqp::list(nqp::list($viv_del, nqp::list(
    nqp::hash('name', '$!list', 'positional_delegate', 1, 'auto_viv_container', nqp::list(10, 20)),
    nqp::hash('name', '$!hash', 'associative_delegate', 1, 'auto_viv_container', nqp::hash('k', 'v'))), nqp::list()))));
my $native_list_type := nqp::newtype(nqp::null(), 'VMArray');
my $int_type := nqp::newtype(nqp::null(), 'P6int');
nqp::composetype($int_type, nqp::hash('integer', nqp::hash('bits', 64)));
nqp::composetype($native_list_type, nqp::hash('array', nqp::hash('type', $int_type)));

sub list_text($list) {
    my @parts := nqp::list_s();
    my int $index := 0;
    while $index < nqp::elems($list) { nqp::push_s(@parts, ~nqp::atpos($list, $index)); $index++ }
    '[' ~ nqp::join(',', @parts) ~ ']'
}
# Every positional operation on an object, in order; each one's result.
sub positional_ops($object) {
    my @parts := nqp::list_s();
    nqp::push_s(@parts, 'push ' ~ read_one({ nqp::push($object, 1); nqp::elems($object) }));
    nqp::push_s(@parts, 'push2 ' ~ read_one({ nqp::push($object, 2); nqp::elems($object) }));
    nqp::push_s(@parts, 'unshift ' ~ read_one({ nqp::unshift($object, 0); nqp::elems($object) }));
    nqp::push_s(@parts, 'atpos ' ~ read_one({ nqp::atpos($object, 1) }));
    nqp::push_s(@parts, 'bindpos ' ~ read_one({ nqp::bindpos($object, 5, 'five'); nqp::elems($object) }));
    nqp::push_s(@parts, 'atpos.hole ' ~ read_one({ nqp::isnull(nqp::atpos($object, 4)) }));
    nqp::push_s(@parts, 'existspos ' ~ read_one({ nqp::existspos($object, 5) ~ nqp::existspos($object, 4) ~ nqp::existspos($object, 9) }));
    nqp::push_s(@parts, 'pop ' ~ read_one({ nqp::pop($object) }));
    nqp::push_s(@parts, 'shift ' ~ read_one({ nqp::shift($object) }));
    nqp::push_s(@parts, 'setelems ' ~ read_one({ nqp::setelems($object, 3); nqp::elems($object) }));
    nqp::push_s(@parts, 'splice ' ~ read_one({ nqp::splice($object, nqp::list('a', 'b'), 1, 1); nqp::elems($object) }));
    nqp::push_s(@parts, 'slice ' ~ read_one({ nqp::slice($object, 0, 1) }));
    nqp::push_s(@parts, 'elems ' ~ read_one({ nqp::elems($object) }));
    nqp::join('; ', @parts)
}
sub associative_ops($object) {
    my @parts := nqp::list_s();
    nqp::push_s(@parts, 'bindkey ' ~ read_one({ nqp::bindkey($object, 'a', 1); nqp::elems($object) }));
    nqp::push_s(@parts, 'atkey ' ~ read_one({ nqp::atkey($object, 'a') }));
    nqp::push_s(@parts, 'atkey.missing ' ~ read_one({ nqp::isnull(nqp::atkey($object, 'zz')) }));
    nqp::push_s(@parts, 'existskey ' ~ read_one({ nqp::existskey($object, 'a') ~ nqp::existskey($object, 'zz') }));
    nqp::push_s(@parts, 'deletekey ' ~ read_one({ nqp::deletekey($object, 'a'); nqp::existskey($object, 'a') }));
    nqp::push_s(@parts, 'elems ' ~ read_one({ nqp::elems($object) }));
    nqp::join('; ', @parts)
}
t('del.pos.bound', { my $object := nqp::create(PosDel); nqp::bindattr($object, PosDel, '$!list', nqp::list()); positional_ops($object) ~ '; delegate ' ~ list_text(nqp::getattr($object, PosDel, '$!list')) });
t('del.pos.bound.native', {
    my $object := nqp::create(PosDel);
    nqp::bindattr($object, PosDel, '$!list', nqp::create($native_list_type));
    nqp::push_i($object, 7); nqp::push_i($object, -8); nqp::bindpos_i($object, 3, 9); nqp::unshift_i($object, 6);
    my int $popped := nqp::pop_i($object);
    my int $shifted := nqp::shift_i($object);
    "popped $popped shifted $shifted atpos_i " ~ nqp::atpos_i($object, 0) ~ ' ' ~ nqp::atpos_i($object, 1) ~ ' elems ' ~ nqp::elems($object)
});
t('del.pos.bound.str', {
    my $object := nqp::create(PosDel);
    nqp::bindattr($object, PosDel, '$!list', nqp::list_s());
    nqp::push_s($object, 'x'); nqp::bindpos_s($object, 2, 'z'); nqp::unshift_s($object, 'w');
    nqp::atpos_s($object, 0) ~ nqp::atpos_s($object, 1) ~ ' ' ~ nqp::pop_s($object) ~ ' ' ~ nqp::shift_s($object) ~ ' elems ' ~ nqp::elems($object)
});
t('del.pos.bound.num', {
    my $object := nqp::create(PosDel);
    nqp::bindattr($object, PosDel, '$!list', nqp::list_n());
    nqp::push_n($object, 1.5e0); nqp::bindpos_n($object, 1, 2.5e0); nqp::unshift_n($object, 0.5e0);
    hex_of_num(nqp::atpos_n($object, 1)) ~ ' ' ~ hex_of_num(nqp::pop_n($object)) ~ ' ' ~ hex_of_num(nqp::shift_n($object)) ~ ' elems ' ~ nqp::elems($object)
});
t('del.pos.unbound', { positional_ops(nqp::create(PosDel)) });
t('del.pos.array.unbound', { positional_ops(nqp::create(PosDelArray)) });
t('del.pos.vivify', {
    my $object := nqp::create($viv_del);
    my str $ops := positional_ops($object);
    my $other := nqp::create($viv_del);
    "$ops; delegate " ~ list_text(nqp::getattr($object, $viv_del, '$!list')) ~ '; next object ' ~ list_text(nqp::getattr($other, $viv_del, '$!list'))
});
t('del.pos.vivify.elems.first', { my $object := nqp::create($viv_del); nqp::elems($object) ~ ' ' ~ list_text(nqp::getattr($object, $viv_del, '$!list')) });
t('del.ass.bound', { my $object := nqp::create(AssDel); nqp::bindattr($object, AssDel, '$!hash', nqp::hash()); associative_ops($object) });
t('del.ass.unbound', { associative_ops(nqp::create(AssDel)) });
t('del.ass.hash.unbound', { associative_ops(nqp::create(AssDelHash)) });
t('del.ass.vivify', {
    my $object := nqp::create($viv_del);
    my str $ops := associative_ops($object);
    "$ops; k " ~ nqp::atkey($object, 'k') ~ '; next object elems ' ~ nqp::elems(nqp::getattr(nqp::create($viv_del), $viv_del, '$!hash'))
});
t('del.both', {
    my $object := nqp::create(BothDel);
    nqp::bindattr($object, BothDel, '$!list', nqp::list(1, 2, 3));
    nqp::bindattr($object, BothDel, '$!hash', nqp::hash('a', 1));
    'elems ' ~ nqp::elems($object) ~ ' atkey ' ~ nqp::atkey($object, 'a') ~ ' atpos ' ~ nqp::atpos($object, 2)
});
t('del.ass.only.elems', {
    my $object := nqp::create(AssDel);
    nqp::bindattr($object, AssDel, '$!hash', nqp::hash('a', 1, 'b', 2));
    'elems ' ~ nqp::elems($object) ~ ' positional ' ~ read_one({ nqp::atpos($object, 0) })
});
t('del.none.positional', { positional_ops(nqp::create(NoBox)) });
t('del.none.associative', { associative_ops(nqp::create(NoBox)) });
t('del.after.collections', {
    my $object := nqp::create($viv_del);
    nqp::push($object, 'kept');
    nqp::force_gc();
    list_text(nqp::getattr($object, $viv_del, '$!list'))
});

# ---------------------------------------------------------------- the loops

# Each loop boxes a value derived from the iteration into one type and
# unboxes it, in routines compiled from text per type (census_<type>_box,
# census_<type>_unbox, census_<type>_decont, census_<type>_literal: a box
# and unbox in one routine, whose value the specialiser may know). The
# result is a checksum.
my $compiler := nqp::getcomp('nqp');
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
my %loop_sources := nqp::hash();
%loop_sources<int> := '
sub census_CENSUSNAME_box(int $v, $t) { nqp::box_i($v, $t) }
sub census_CENSUSNAME_unbox($b) { nqp::unbox_i($b) }
sub census_CENSUSNAME_decont($b) { nqp::decont_i($b) }
sub census_CENSUSNAME_literal($t) { nqp::unbox_i(nqp::box_i(1234567, $t)) }
sub census_CENSUSNAME_loop($t, int $count) {
    my int $sum := 0; my int $xor := 0; my int $index := 0;
    while $index < $count {
        my $b := census_CENSUSNAME_box(nqp::mul_i($index, 0x1E3779B97F4A7C15), $t);
        my int $read := census_CENSUSNAME_unbox($b);
        $sum := $sum + nqp::bitand_i($read, 0xFFFFFF) + nqp::bitand_i(census_CENSUSNAME_decont($b), 0xFF) + census_CENSUSNAME_literal($t);
        $xor := nqp::bitxor_i($xor, $read);
        $index++;
    }
    "sum=$sum xor=$xor"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<uint> := '
sub census_CENSUSNAME_box(int $v, $t) { my uint $u := $v; nqp::box_u($u, $t) }
sub census_CENSUSNAME_unbox($b) { my uint $u := nqp::unbox_u($b); my int $bits := $u; $bits }
sub census_CENSUSNAME_decont($b) { my uint $u := nqp::decont_u($b); my int $bits := $u; $bits }
sub census_CENSUSNAME_literal($t) { my uint $u := 1234567; my uint $r := nqp::unbox_u(nqp::box_u($u, $t)); my int $bits := $r; $bits }
sub census_CENSUSNAME_loop($t, int $count) {
    my int $sum := 0; my int $xor := 0; my int $index := 0;
    while $index < $count {
        my $b := census_CENSUSNAME_box(nqp::mul_i($index, 0x1E3779B97F4A7C15), $t);
        my int $read := census_CENSUSNAME_unbox($b);
        $sum := $sum + nqp::bitand_i($read, 0xFFFFFF) + nqp::bitand_i(census_CENSUSNAME_decont($b), 0xFF) + census_CENSUSNAME_literal($t);
        $xor := nqp::bitxor_i($xor, $read);
        $index++;
    }
    "sum=$sum xor=$xor"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<num> := '
sub census_CENSUSNAME_box(num $v, $t) { nqp::box_n($v, $t) }
sub census_CENSUSNAME_unbox($b) { nqp::unbox_n($b) }
sub census_CENSUSNAME_decont($b) { nqp::decont_n($b) }
sub census_CENSUSNAME_literal($t) { nqp::unbox_n(nqp::box_n(2.5e0, $t)) }
sub census_CENSUSNAME_loop($t, int $count) {
    my num $sum := 0e0; my int $index := 0;
    while $index < $count {
        my $b := census_CENSUSNAME_box(nqp::mul_n($index, 0.37e0), $t);
        $sum := nqp::add_n($sum, nqp::add_n(census_CENSUSNAME_unbox($b), nqp::add_n(census_CENSUSNAME_decont($b), census_CENSUSNAME_literal($t))));
        $index++;
    }
    $sum
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<str> := '
sub census_CENSUSNAME_box(str $v, $t) { nqp::box_s($v, $t) }
sub census_CENSUSNAME_unbox($b) { nqp::unbox_s($b) }
sub census_CENSUSNAME_decont($b) { nqp::decont_s($b) }
sub census_CENSUSNAME_literal($t) { nqp::unbox_s(nqp::box_s("known", $t)) }
sub census_CENSUSNAME_loop($t, int $count) {
    my @texts := nqp::list_s("", "one", "three", "a longer text");
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        my $b := census_CENSUSNAME_box(nqp::atpos_s(@texts, nqp::bitand_i($index, 3)), $t);
        $sum := $sum + nqp::chars(census_CENSUSNAME_unbox($b)) * 3 + nqp::chars(census_CENSUSNAME_decont($b)) + nqp::chars(census_CENSUSNAME_literal($t));
        $index++;
    }
    "sum=$sum"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
for nqp::list(nqp::list('IntBox', IntBox, 'int'), nqp::list('Int32Box', Int32Box, 'int'), nqp::list('BigBox', BigBox, 'int'),
        nqp::list('BigBoxExtra', BigBoxExtra, 'int'), nqp::list('AllBox_int', AllBox, 'int'),
        nqp::list('UintBox', UintBox, 'uint'), nqp::list('IntUintBox', IntUintBox, 'uint'), nqp::list('BigBox_uint', BigBox, 'uint'),
        nqp::list('NumBox', NumBox, 'num'), nqp::list('Num32Box', Num32Box, 'num'), nqp::list('AllBox_num', AllBox, 'num'),
        nqp::list('StrBox', StrBox, 'str'), nqp::list('AllBox_str', AllBox, 'str'),
        nqp::list('HandBigMixin', $hand_big_mixin, 'int')) -> @loop_case {
    t('loop.' ~ @loop_case[0], {
        $compiler.eval(named_source(%loop_sources{@loop_case[2]}, 'box_' ~ @loop_case[0]));
        my &loop := nqp::gethllsym('nqp', 'p6opaque_loop');
        my $result := loop(@loop_case[1], 100000);
        @loop_case[2] eq 'num' ?? hex_of_num($result) !! $result
    });
}

# The delegated operations hot: one routine per operation, compiled from
# text per delegate type (census_box_del_<type>_<operation>), called
# 100,000 times on one object. The specialiser knows the object's type in
# each routine and asks P6opaque's hook about the operation; the hook has
# no arm for any of them (its default arm) and leaves the instruction with
# the comment "reprop <op> unsupported in P6Opaque <type>", so the census
# has one line per operation. The result is a checksum of what was read.
my %delegate_loop_sources := nqp::hash();
%delegate_loop_sources<positional> := '
sub census_CENSUSNAME_push($delegating, $value) { nqp::push($delegating, $value) }
sub census_CENSUSNAME_unshift($delegating, $value) { nqp::unshift($delegating, $value) }
sub census_CENSUSNAME_pop($delegating) { nqp::pop($delegating) }
sub census_CENSUSNAME_shift($delegating) { nqp::shift($delegating) }
sub census_CENSUSNAME_atpos($delegating, int $position) { nqp::atpos($delegating, $position) }
sub census_CENSUSNAME_bindpos($delegating, int $position, $value) { nqp::bindpos($delegating, $position, $value) }
sub census_CENSUSNAME_existspos($delegating, int $position) { nqp::existspos($delegating, $position) }
sub census_CENSUSNAME_elems($delegating) { nqp::elems($delegating) }
sub census_CENSUSNAME_setelems($delegating, int $count) { nqp::setelems($delegating, $count) }
sub census_CENSUSNAME_loop($delegating, int $count) {
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_push($delegating, $index);
        census_CENSUSNAME_unshift($delegating, $index + 1);
        census_CENSUSNAME_bindpos($delegating, 1, $index + 2);
        $sum := $sum + census_CENSUSNAME_atpos($delegating, 0) + census_CENSUSNAME_atpos($delegating, 1) * 3
            + census_CENSUSNAME_existspos($delegating, 1) + census_CENSUSNAME_existspos($delegating, 99)
            + census_CENSUSNAME_elems($delegating);
        $sum := $sum + census_CENSUSNAME_pop($delegating) * 5 + census_CENSUSNAME_shift($delegating) * 7;
        census_CENSUSNAME_setelems($delegating, nqp::bitand_i($index, 3));
        $index++;
    }
    "sum=$sum elems=" ~ census_CENSUSNAME_elems($delegating)
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%delegate_loop_sources<positional_int> := '
sub census_CENSUSNAME_push_i($delegating, int $value) { nqp::push_i($delegating, $value) }
sub census_CENSUSNAME_unshift_i($delegating, int $value) { nqp::unshift_i($delegating, $value) }
sub census_CENSUSNAME_pop_i($delegating) { nqp::pop_i($delegating) }
sub census_CENSUSNAME_shift_i($delegating) { nqp::shift_i($delegating) }
sub census_CENSUSNAME_atpos_i($delegating, int $position) { nqp::atpos_i($delegating, $position) }
sub census_CENSUSNAME_bindpos_i($delegating, int $position, int $value) { nqp::bindpos_i($delegating, $position, $value) }
sub census_CENSUSNAME_elems($delegating) { nqp::elems($delegating) }
sub census_CENSUSNAME_loop($delegating, int $count) {
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_push_i($delegating, $index);
        census_CENSUSNAME_unshift_i($delegating, $index + 1);
        census_CENSUSNAME_bindpos_i($delegating, 1, $index + 2);
        $sum := $sum + census_CENSUSNAME_atpos_i($delegating, 0) + census_CENSUSNAME_atpos_i($delegating, 1) * 3
            + census_CENSUSNAME_elems($delegating);
        $sum := $sum + census_CENSUSNAME_pop_i($delegating) * 5 + census_CENSUSNAME_shift_i($delegating) * 7;
        $index++;
    }
    "sum=$sum elems=" ~ census_CENSUSNAME_elems($delegating)
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%delegate_loop_sources<associative> := '
sub census_CENSUSNAME_bindkey($delegating, str $key, $value) { nqp::bindkey($delegating, $key, $value) }
sub census_CENSUSNAME_atkey($delegating, str $key) { nqp::atkey($delegating, $key) }
sub census_CENSUSNAME_existskey($delegating, str $key) { nqp::existskey($delegating, $key) }
sub census_CENSUSNAME_deletekey($delegating, str $key) { nqp::deletekey($delegating, $key) }
sub census_CENSUSNAME_loop($delegating, int $count) {
    my @keys := nqp::list_s("north", "east", "south", "west");
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        my str $key := nqp::atpos_s(@keys, nqp::bitand_i($index, 3));
        census_CENSUSNAME_bindkey($delegating, $key, $index);
        $sum := $sum + census_CENSUSNAME_atkey($delegating, $key) * 3
            + census_CENSUSNAME_existskey($delegating, nqp::atpos_s(@keys, nqp::bitand_i($index + 1, 3)));
        census_CENSUSNAME_deletekey($delegating, $key) if nqp::bitand_i($index, 7) == 7;
        $index++;
    }
    "sum=$sum north=" ~ census_CENSUSNAME_existskey($delegating, "north") ~ " west=" ~ census_CENSUSNAME_existskey($delegating, "west")
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
sub bound_positional() { my $object := nqp::create(PosDel); nqp::bindattr($object, PosDel, '$!list', nqp::list()); $object }
sub bound_positional_int() { my $object := nqp::create(PosDel); nqp::bindattr($object, PosDel, '$!list', nqp::create($native_list_type)); $object }
sub bound_associative() { my $object := nqp::create(AssDel); nqp::bindattr($object, AssDel, '$!hash', nqp::hash()); $object }
for nqp::list(nqp::list('PosDel', bound_positional(), 'positional'), nqp::list('PosDel_int', bound_positional_int(), 'positional_int'),
        nqp::list('VivDel', nqp::create($viv_del), 'positional'),
        nqp::list('AssDel', bound_associative(), 'associative'), nqp::list('VivDel_ass', nqp::create($viv_del), 'associative')) -> @loop_case {
    t('loop.del.' ~ @loop_case[0], {
        $compiler.eval(named_source(%delegate_loop_sources{@loop_case[2]}, 'box_del_' ~ @loop_case[0]));
        my &loop := nqp::gethllsym('nqp', 'p6opaque_loop');
        loop(@loop_case[1], 100000)
    });
}

say('done: p6opaque-box');
