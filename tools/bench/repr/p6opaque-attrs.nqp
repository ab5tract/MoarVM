# The P6opaque attribute differential program (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Drives the attribute functions of src/6model/reprs/P6opaque.c with fixed
# inputs: attributes of every kind (an object, int8 to int64, uint8 to uint64,
# num32, num64, str and a P6bigint), read and bound through each class
# handle, with the compiler's hints and without them, in a class of its own,
# under single inheritance and under multiple inheritance (where the hint is
# not used); the boxed read of a flattened attribute and the bind of a box
# into one; clone; an object whose body is replaced again and again by
# rebless to bigger mixin types, a collection after each (spec Review Focus
# 3); a container reblessed to a mixin type (OB67's case: the container
# reads its value from the replaced body). Then the same operations in loops
# of 100,000 iterations, compiled from text one copy per attribute so that
# the specialiser's P6opaque hook rewrites them (the census of
# tools/bench/repr/spesh-census.py --ops=p6opaque lists what it did).
#
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# Nothing in the output varies from run to run: no addresses, no object ids,
# no hash iteration, no timings. A num is printed as the sixteen hex digits
# of its 64 bits, a str as its length and SHA-1, a big integer as its decimal
# digits. Each line prints the same with the specialiser and without it.
# tools/bench/repr/diff.sh --programs=p6opaque runs it on two builds and
# compares the output byte for byte; the record of what the C REPR prints is
# traces/llm/bench/po-base.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6opaque-attrs.nqp

sub t($name, &code) {
    my $result;
    try { $result := code(); CATCH { $result := 'DIED ' ~ nqp::getmessage($!) } }
    say("$name: $result");
}

# ---------------------------------------------------------------- the types

sub int_type(str $debug_name, int $bits, int $unsigned) {
    my $type := nqp::newtype(nqp::null(), 'P6int');
    nqp::setdebugtypename($type, $debug_name);
    my $integer_info := nqp::hash('bits', $bits);
    if $unsigned { $integer_info<unsigned> := 1 }
    nqp::composetype($type, nqp::hash('integer', $integer_info));
    $type
}
sub num_type(str $debug_name, int $bits) {
    my $type := nqp::newtype(nqp::null(), 'P6num');
    nqp::setdebugtypename($type, $debug_name);
    nqp::composetype($type, nqp::hash('float', nqp::hash('bits', $bits)));
    $type
}
my $str_type := nqp::newtype(nqp::null(), 'P6str');
nqp::setdebugtypename($str_type, 'str_type');
nqp::composetype($str_type, nqp::hash());
my $big_type := nqp::newtype(nqp::null(), 'P6bigint');
nqp::setdebugtypename($big_type, 'big_type');
nqp::composetype($big_type, nqp::hash());

# The kinds, by attribute name: the kind decides how an attribute is read and
# bound, the type is its type (none for an object attribute).
my %kind_of := nqp::hash();
my %type_of := nqp::hash();
sub kind(str $name, str $kind, $type) { %kind_of{$name} := $kind; %type_of{$name} := $type; }
kind('$!obj', 'obj', nqp::null());
kind('$!i8', 'int', int_type('i8', 8, 0));
kind('$!i16', 'int', int_type('i16', 16, 0));
kind('$!i32', 'int', int_type('i32', 32, 0));
kind('$!i64', 'int', int_type('i64', 64, 0));
kind('$!u8', 'uint', int_type('u8', 8, 1));
kind('$!u16', 'uint', int_type('u16', 16, 1));
kind('$!u32', 'uint', int_type('u32', 32, 1));
kind('$!u64', 'uint', int_type('u64', 64, 1));
kind('$!n32', 'num', num_type('n32', 32));
kind('$!n64', 'num', num_type('n64', 64));
kind('$!str', 'str', $str_type);
kind('$!big', 'big', $big_type);
kind('$!tail', 'obj', nqp::null());
# The attributes of the multiple inheritance classes and of the mixins.
kind('$!a_i32', 'int', %type_of<$!i32>);
kind('$!a_obj', 'obj', nqp::null());
kind('$!b_u8', 'uint', %type_of<$!u8>);
kind('$!b_n64', 'num', %type_of<$!n64>);
kind('$!b_str', 'str', $str_type);
kind('$!mi_i64', 'int', %type_of<$!i64>);

sub attribute_info(str $name) {
    nqp::isnull(%type_of{$name}) ?? nqp::hash('name', $name) !! nqp::hash('name', $name, 'type', %type_of{$name})
}
sub attribute_infos(@names) {
    my @infos := nqp::list();
    for @names -> $name { nqp::push(@infos, attribute_info($name)) }
    @infos
}
# A P6opaque type composed from the attribute protocol: @classes holds, most
# derived first, a list of the class key, its attribute names and its
# parents' keys (a null key stands for the type itself).
sub compose_opaque($type, @classes) {
    my @protocol := nqp::list();
    for @classes -> @class {
        nqp::push(@protocol, nqp::list(nqp::isnull(nqp::atpos(@class, 0)) ?? $type !! @class[0], attribute_infos(@class[1]), @class[2]));
    }
    nqp::composetype($type, nqp::hash('attribute', @protocol));
    $type
}
sub new_opaque(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
sub new_mixin(str $debug_name) {
    my $type := nqp::newmixintype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
# A class key that is only a key (it is never composed).
sub new_key(str $debug_name) { new_opaque($debug_name) }

# The layouts. `single`: one class with every kind. `inherit`: a child whose
# parent holds half the kinds. `mi`: a child of two parents (the hint is not
# used for its objects). Each layout is a list of (attribute name, class
# handle) pairs, in the class's order, for reading every attribute.
my @all_names := nqp::list_s('$!obj', '$!i8', '$!i16', '$!i32', '$!i64', '$!u8', '$!u16', '$!u32', '$!u64',
    '$!n32', '$!n64', '$!str', '$!big', '$!tail');
my $single := compose_opaque(new_opaque('Single'), nqp::list(nqp::list(nqp::null(), @all_names, nqp::list())));
sub keyed(@pairs, $handle) {
    my @layout := nqp::list();
    for @pairs -> $name { nqp::push(@layout, nqp::list($name, $handle)) }
    @layout
}

my $parent := new_opaque('Parent');
compose_opaque($parent, nqp::list(nqp::list($parent, nqp::list_s('$!obj', '$!i8', '$!u16', '$!n32', '$!str', '$!big'), nqp::list())));
my $child := new_opaque('Child');
compose_opaque($child, nqp::list(
    nqp::list($child, nqp::list_s('$!i64', '$!u64', '$!n64', '$!i16', '$!u8', '$!i32', '$!u32', '$!tail'), nqp::list($parent)),
    nqp::list($parent, nqp::list_s('$!obj', '$!i8', '$!u16', '$!n32', '$!str', '$!big'), nqp::list())));

my $mi_a := new_key('MIA');
my $mi_b := new_key('MIB');
my $mi_child := new_opaque('MIChild');
compose_opaque($mi_child, nqp::list(
    nqp::list($mi_child, nqp::list_s('$!mi_i64'), nqp::list($mi_a, $mi_b)),
    nqp::list($mi_a, nqp::list_s('$!a_i32', '$!a_obj'), nqp::list()),
    nqp::list($mi_b, nqp::list_s('$!b_u8', '$!b_n64', '$!b_str'), nqp::list())));

# nqp classes, laid out by NQPClassHOW: the compiler passes the slot as a hint
# to a getattr whose class handle it knows and whose name is a literal.
class BigStore is repr('P6bigint') { }
class Hinted {
    has $!obj;
    has int8 $!i8;
    has int16 $!i16;
    has int32 $!i32;
    has int64 $!i64;
    has uint8 $!u8;
    has uint16 $!u16;
    has uint32 $!u32;
    has uint64 $!u64;
    has num32 $!n32;
    has num64 $!n64;
    has str $!str;
    has BigStore $!big;
    has $!tail;
}
class HintedChild is Hinted {
    has int64 $!c_i64;
    has str $!c_str;
}

my @single_layout := keyed(@all_names, $single);
my @child_layout := nqp::list();
for nqp::list_s('$!obj', '$!i8', '$!u16', '$!n32', '$!str', '$!big') -> $name { nqp::push(@child_layout, nqp::list($name, $parent)) }
for nqp::list_s('$!i64', '$!u64', '$!n64', '$!i16', '$!u8', '$!i32', '$!u32', '$!tail') -> $name { nqp::push(@child_layout, nqp::list($name, $child)) }
my @mi_layout := nqp::list(
    nqp::list('$!a_i32', $mi_a), nqp::list('$!a_obj', $mi_a),
    nqp::list('$!b_u8', $mi_b), nqp::list('$!b_n64', $mi_b), nqp::list('$!b_str', $mi_b),
    nqp::list('$!mi_i64', $mi_child));
my @hinted_layout := keyed(@all_names, Hinted);

# ------------------------------------------------------- printing a value

my $byte_type := int_type('byte', 8, 1);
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
    nqp::isnull_s($value) ?? '<null>' !! 'chars=' ~ nqp::chars($value) ~ ',sha1=' ~ nqp::sha1($value)
}
# An object an object attribute holds.
sub object_text($value) {
    if nqp::isnull($value) { '<null>' }
    elsif !nqp::isconcrete($value) { 'type ' ~ nqp::reprname($value) }
    elsif nqp::reprname($value) eq 'P6bigint' { 'big ' ~ nqp::tostr_I($value) }
    elsif nqp::isint($value) { 'int ' ~ nqp::unbox_i($value) }
    elsif nqp::isstr($value) { 'str ' ~ str_text(nqp::unbox_s($value)) }
    elsif nqp::islist($value) { 'list of ' ~ nqp::elems($value) }
    else { 'object ' ~ nqp::reprname($value) }
}
# One attribute as its kind reads it.
sub attribute_text($object, str $name, $handle) {
    my str $kind := %kind_of{$name};
    my str $short := nqp::substr($name, 2);
    if $kind eq 'obj' { "$short=" ~ object_text(nqp::getattr($object, $handle, $name)) }
    elsif $kind eq 'int' || $kind eq 'uint' {
        my int $signed_read := nqp::getattr_i($object, $handle, $name);
        my uint $unsigned_read := nqp::getattr_u($object, $handle, $name);
        my int $unsigned_bits := $unsigned_read;
        "$short=$signed_read/$unsigned_bits"
    }
    elsif $kind eq 'num' { "$short=" ~ hex_of_num(nqp::getattr_n($object, $handle, $name)) }
    elsif $kind eq 'str' { "$short=" ~ str_text(nqp::getattr_s($object, $handle, $name)) }
    else { "$short=" ~ nqp::tostr_I(nqp::getattr($object, $handle, $name)) }
}
sub layout_text($object, @layout) {
    my @parts := nqp::list_s();
    for @layout -> @pair { nqp::push_s(@parts, attribute_text($object, @pair[0], @pair[1])) }
    nqp::join(' ', @parts)
}

# ------------------------------------------------------- the values

# Every edge of every width: the low byte, low 16 and low 32 bits of
# 0x0123456789ABCDEF are each negative as a signed integer of that width.
my @int_values := nqp::list_i(0, 1, -1, 127, 128, 255, 256, -128, -129, 32767, 32768, 65535, -32769,
    2147483647, 2147483648, 4294967295, 4294967296, -2147483649, 0x0123456789ABCDEF,
    9223372036854775807, nqp::bitshiftl_i(1, 63));
my @int_value_names := nqp::list_s('0', '1', 'm1', '127', '128', '255', '256', 'm128', 'm129', '32767', '32768',
    '65535', 'm32769', '2p31m1', '2p31', '2p32m1', '2p32', 'm2p31m1', 'pattern', '2p63m1', 'm2p63');
# Nums by their bits: zero, minus zero, one, a tenth (which 32 bits round),
# the largest num32 and one that rounds to infinity there, the smallest
# num64, infinity, a NaN with a payload, the pattern.
my @num_bits := nqp::list_i(0, nqp::bitshiftl_i(1, 63), 0x3FF0000000000000, 0x3FB999999999999A,
    0x47EFFFFFE0000000, 0x47EFFFFFF0000000, 1, 0x7FF0000000000000, 0x7FF8000000000123, 0x0123456789ABCDEF);
my @num_names := nqp::list_s('zero', 'minus_zero', 'one', 'tenth', 'n32max', 'n32max_rounds', 'n64min', 'inf', 'nan_payload', 'pattern');
my str $long_string := nqp::x('abcdefghij', 300);
my @str_values := nqp::list_s('', 'short', "e\x[301]\x[323] and o\x[308]", "\x[1F600] face", $long_string, nqp::null_s());
my @str_names := nqp::list_s('empty', 'short', 'combining', 'emoji', 'long', 'null');
# Big integers as text: past 64 bits both ways, the edges of 64 bits, small.
my @big_texts := nqp::list_s('0', '-1', '5', '9223372036854775807', '9223372036854775808', '-9223372036854775808',
    '-9223372036854775809', '18446744073709551615', '18446744073709551616', '-1180591620717411303424',
    '123456789012345678901234567890123456789');
my @big_names := nqp::list_s('0', 'm1', '5', '2p63m1', '2p63', 'm2p63', 'm2p63m1', '2p64m1', '2p64', 'm2p70', 'long');

# The P6bigint type of a handle's big attribute (BigStore in the nqp class).
sub big_type_of($handle) { nqp::eqaddr($handle, Hinted) ?? BigStore !! $big_type }
# Binds one value of a kind, by the value's index in its table.
sub bind_value($object, str $name, $handle, str $how, int $index) {
    my str $kind := %kind_of{$name};
    if $kind eq 'obj' {
        nqp::bindattr($object, $handle, $name, $index == 0 ?? nqp::null() !! $index == 1 ?? nqp::list(1, 2, 3) !! nqp::box_s(nqp::atpos_s(@str_names, $index % 6), str));
    }
    elsif $kind eq 'int' || $kind eq 'uint' {
        if $how eq 'u' { my uint $unsigned_value := nqp::atpos_i(@int_values, $index); nqp::bindattr_u($object, $handle, $name, $unsigned_value) }
        else { nqp::bindattr_i($object, $handle, $name, nqp::atpos_i(@int_values, $index)) }
    }
    elsif $kind eq 'num' { nqp::bindattr_n($object, $handle, $name, num_of_bits(nqp::atpos_i(@num_bits, $index))) }
    elsif $kind eq 'str' { nqp::bindattr_s($object, $handle, $name, nqp::atpos_s(@str_values, $index)) }
    else {
        if $how eq 'i' { nqp::bindattr_i($object, $handle, $name, nqp::atpos_i(@int_values, $index)) }
        else { nqp::bindattr($object, $handle, $name, nqp::fromstr_I(nqp::atpos_s(@big_texts, $index), big_type_of($handle))) }
    }
}
# The values a kind is bound with: (how, index, name) triples.
sub values_of(str $kind) {
    my @values := nqp::list();
    if $kind eq 'obj' {
        for (0, 1, 2, 3) -> $index { nqp::push(@values, nqp::list('o', $index, ~$index)) }
    }
    elsif $kind eq 'int' || $kind eq 'uint' {
        my int $index := 0;
        while $index < nqp::elems(@int_values) {
            nqp::push(@values, nqp::list('i', $index, 'i.' ~ nqp::atpos_s(@int_value_names, $index)));
            nqp::push(@values, nqp::list('u', $index, 'u.' ~ nqp::atpos_s(@int_value_names, $index)));
            $index++;
        }
    }
    elsif $kind eq 'num' {
        my int $index := 0;
        while $index < nqp::elems(@num_bits) { nqp::push(@values, nqp::list('n', $index, nqp::atpos_s(@num_names, $index))); $index++ }
    }
    elsif $kind eq 'str' {
        my int $index := 0;
        while $index < nqp::elems(@str_values) { nqp::push(@values, nqp::list('s', $index, nqp::atpos_s(@str_names, $index))); $index++ }
    }
    else {
        my int $index := 0;
        while $index < 6 { nqp::push(@values, nqp::list('i', $index, 'i.' ~ nqp::atpos_s(@int_value_names, $index))); $index++ }
        $index := 0;
        while $index < nqp::elems(@big_texts) { nqp::push(@values, nqp::list('b', $index, 'b.' ~ nqp::atpos_s(@big_names, $index))); $index++ }
    }
    @values
}

# ------------------------------------------------------- the cases

# Every attribute of a layout bound with every value of its kind, the whole
# object read after each bind (so a bind that touched a neighbour shows).
sub layout_cases(str $layout_name, $class, @layout) {
    my $object := nqp::create($class);
    t("$layout_name.fresh", { layout_text($object, @layout) });
    for @layout -> @pair {
        my str $name := @pair[0];
        my $handle := @pair[1];
        my str $short := nqp::substr($name, 2);
        for values_of(%kind_of{$name}) -> @value {
            t("$layout_name.bind.$short." ~ @value[2], {
                bind_value($object, $name, $handle, @value[0], @value[1]);
                layout_text($object, @layout)
            });
        }
        # Last the value with bits in every byte (the pattern; for an
        # object, a str; for a num, a tenth; for a str, the combining text;
        # for a big integer, one past 64 bits).
        my str $kind := %kind_of{$name};
        bind_value($object, $name, $handle, $kind eq 'big' ?? 'b' !! 'i',
            $kind eq 'int' || $kind eq 'uint' ?? 18 !! $kind eq 'num' ?? 3 !! $kind eq 'big' ?? 9 !! 2);
    }
    t("$layout_name.patterned", { layout_text($object, @layout) });
    t("$layout_name.clone", { layout_text(nqp::clone($object), @layout) });
    # The boxed read of each flattened attribute, and a box bound back.
    for @layout -> @pair {
        my str $name := @pair[0];
        my $handle := @pair[1];
        my str $short := nqp::substr($name, 2);
        next if %kind_of{$name} eq 'obj';
        t("$layout_name.boxed.$short", {
            my $box := nqp::getattr($object, $handle, $name);
            nqp::reprname($box) ~ ' ' ~ (nqp::eqaddr(nqp::what($box), %type_of{$name}) ?? 'of the type' !! 'of another type')
        });
        t("$layout_name.bindbox.$short", {
            my $other := nqp::create($class);
            nqp::bindattr($other, $handle, $name, nqp::getattr($object, $handle, $name));
            attribute_text($other, $name, $handle)
        });
    }
    # A name the handle's class does not have.
    t("$layout_name.unknown", { nqp::getattr($object, $class, '$!nonesuch') });
    $object
}

my $single_object := layout_cases('single', $single, @single_layout);
my $child_object := layout_cases('inherit', $child, @child_layout);
my $mi_object := layout_cases('mi', $mi_child, @mi_layout);
my $hinted_object := layout_cases('hinted', Hinted, @hinted_layout);

# An attribute of a parent read through the child's handle is not found (the
# name map is per class), and through the parent's it is.
t('inherit.parent.attr.through.child', { nqp::getattr_i($child_object, $child, '$!i8') });
t('inherit.child.attr.through.parent', { nqp::getattr_i($child_object, $parent, '$!i64') });
t('mi.a.attr.through.b', { nqp::getattr_i($mi_object, $mi_b, '$!a_i32') });
t('mi.b.attr.through.child', { nqp::getattr_n($mi_object, $mi_child, '$!b_n64') });

# Hints: the same attributes of an nqp class read with the compiler's hint
# (a literal name and the class as the handle), by a name in a variable (the
# named form, no hint) and with the handle in a variable (no hint).
my $hinted := nqp::create(Hinted);
nqp::bindattr($hinted, Hinted, '$!obj', nqp::list(7));
nqp::bindattr_i($hinted, Hinted, '$!i8', -100);
nqp::bindattr_i($hinted, Hinted, '$!i16', -30000);
nqp::bindattr_i($hinted, Hinted, '$!i32', -2000000000);
nqp::bindattr_i($hinted, Hinted, '$!i64', 0x0123456789ABCDEF);
nqp::bindattr_u($hinted, Hinted, '$!u8', 200);
nqp::bindattr_u($hinted, Hinted, '$!u16', 60000);
nqp::bindattr_u($hinted, Hinted, '$!u32', 4000000000);
nqp::bindattr_u($hinted, Hinted, '$!u64', -2);
nqp::bindattr_n($hinted, Hinted, '$!n32', 0.1e0);
nqp::bindattr_n($hinted, Hinted, '$!n64', 0.1e0);
nqp::bindattr_s($hinted, Hinted, '$!str', 'hinted');
nqp::bindattr($hinted, Hinted, '$!big', nqp::fromstr_I('-1180591620717411303424', BigStore));
t('hint.values', {
    nqp::hintfor(Hinted, '$!i8') ~ ' ' ~ nqp::hintfor(Hinted, '$!big') ~ ' ' ~ nqp::hintfor(HintedChild, '$!c_str')
        ~ ' ' ~ nqp::hintfor(HintedChild, '$!i8') ~ ' ' ~ nqp::hintfor(Hinted, '$!nonesuch')
});
t('hint.literal', {
    object_text(nqp::getattr($hinted, Hinted, '$!obj')) ~ ' ' ~ nqp::getattr_i($hinted, Hinted, '$!i8')
        ~ ' ' ~ nqp::getattr_i($hinted, Hinted, '$!i16') ~ ' ' ~ nqp::getattr_i($hinted, Hinted, '$!i32')
        ~ ' ' ~ nqp::getattr_i($hinted, Hinted, '$!i64') ~ ' ' ~ nqp::getattr_u($hinted, Hinted, '$!u8')
        ~ ' ' ~ nqp::getattr_u($hinted, Hinted, '$!u16') ~ ' ' ~ nqp::getattr_u($hinted, Hinted, '$!u32')
        ~ ' ' ~ nqp::getattr_i($hinted, Hinted, '$!u64') ~ ' ' ~ hex_of_num(nqp::getattr_n($hinted, Hinted, '$!n32'))
        ~ ' ' ~ hex_of_num(nqp::getattr_n($hinted, Hinted, '$!n64')) ~ ' ' ~ nqp::getattr_s($hinted, Hinted, '$!str')
        ~ ' ' ~ nqp::tostr_I(nqp::getattr($hinted, Hinted, '$!big'))
});
t('hint.named', {
    my @parts := nqp::list_s();
    for @hinted_layout -> @pair { nqp::push_s(@parts, attribute_text($hinted, @pair[0], @pair[1])) }
    nqp::join(' ', @parts)
});
t('hint.handle.variable', {
    my $handle := Hinted;
    nqp::getattr_i($hinted, $handle, '$!i8') ~ ' ' ~ nqp::getattr_u($hinted, $handle, '$!u64') ~ ' ' ~ nqp::getattr_s($hinted, $handle, '$!str')
});
# The child of an nqp class: the parent's attributes with the parent's hints.
my $hinted_child := nqp::create(HintedChild);
nqp::bindattr_i($hinted_child, Hinted, '$!i8', 99);
nqp::bindattr_i($hinted_child, HintedChild, '$!c_i64', -5);
nqp::bindattr_s($hinted_child, HintedChild, '$!c_str', 'child');
nqp::bindattr_s($hinted_child, Hinted, '$!str', 'parent');
t('hint.child', {
    nqp::getattr_i($hinted_child, Hinted, '$!i8') ~ ' ' ~ nqp::getattr_i($hinted_child, HintedChild, '$!c_i64')
        ~ ' ' ~ nqp::getattr_s($hinted_child, HintedChild, '$!c_str') ~ ' ' ~ nqp::getattr_s($hinted_child, Hinted, '$!str')
});
t('hint.child.wrong.handle', { nqp::getattr_i($hinted_child, HintedChild, '$!i8') });

# A box of another type bound into a flattened attribute, and a box of the
# attribute's type bound into another kind's attribute.
t('bindbox.mismatch.int.into.num', { nqp::bindattr($single_object, $single, '$!n64', nqp::box_i(1, %type_of<$!i64>)); 'bound' });
t('bindbox.mismatch.i64.into.i32', { nqp::bindattr($single_object, $single, '$!i32', nqp::box_i(1, %type_of<$!i64>)); 'bound' });
t('bindbox.mismatch.str.into.big', { nqp::bindattr($single_object, $single, '$!big', nqp::box_s('x', $str_type)); 'bound' });
t('bindbox.typeobject.i64', { nqp::bindattr($single_object, $single, '$!i64', %type_of<$!i64>); 'bound' });
t('bindbox.typeobject.str', { nqp::bindattr($single_object, $single, '$!str', $str_type); 'bound' });
t('bindbox.typeobject.big', { nqp::bindattr($single_object, $single, '$!big', $big_type); 'bound' });
t('bindbox.after.refusals', { layout_text($single_object, @single_layout) });
# Native access to an object attribute, and the wrong kind on a flattened one.
t('kind.getattr_i.of.obj', { nqp::getattr_i($single_object, $single, '$!obj') });
t('kind.getattr_u.of.obj', { nqp::getattr_u($single_object, $single, '$!obj') });
t('kind.getattr_n.of.obj', { nqp::getattr_n($single_object, $single, '$!obj') });
t('kind.getattr_s.of.obj', { nqp::getattr_s($single_object, $single, '$!obj') });
t('kind.bindattr_i.of.obj', { nqp::bindattr_i($single_object, $single, '$!obj', 1); 'bound' });
t('kind.bindattr_u.of.obj', { nqp::bindattr_u($single_object, $single, '$!obj', 1); 'bound' });
t('kind.bindattr_n.of.obj', { nqp::bindattr_n($single_object, $single, '$!obj', 1e0); 'bound' });
t('kind.bindattr_s.of.obj', { nqp::bindattr_s($single_object, $single, '$!obj', 'x'); 'bound' });
t('kind.getattr_n.of.i64', { nqp::getattr_n($single_object, $single, '$!i64') });
t('kind.getattr_s.of.i64', { nqp::getattr_s($single_object, $single, '$!i64') });
t('kind.getattr_i.of.n64', { nqp::getattr_i($single_object, $single, '$!n64') });
t('kind.getattr_i.of.str', { nqp::getattr_i($single_object, $single, '$!str') });
t('kind.bindattr_s.of.big', { nqp::bindattr_s($single_object, $single, '$!big', '12'); 'bound' });
t('kind.getattr_n.of.big', { nqp::getattr_n($single_object, $single, '$!big') });
t('kind.after', { layout_text($single_object, @single_layout) });

# ------------------------------------------------ replaced bodies (rebless)

# An object of `Base` (every kind) reblessed to six mixin types, each the
# one before with one attribute more, so that every rebless changes the size
# and replaces the body (the replaced body before it is freed at the next
# safepoint). A collection after each; then the new attribute is bound and
# every attribute read through the replaced body.
my @base_names := nqp::list_s('$!obj', '$!i8', '$!i64', '$!u16', '$!u64', '$!n32', '$!n64', '$!str', '$!big');
my $base_key := new_key('BaseKey');
my $base := new_opaque('Base');
compose_opaque($base, nqp::list(nqp::list($base_key, @base_names, nqp::list())));
my @mixin_added := nqp::list_s('$!m1_i32', '$!m2_str', '$!m3_n64', '$!m4_obj', '$!m5_u8', '$!m6_big');
kind('$!m1_i32', 'int', %type_of<$!i32>);
kind('$!m2_str', 'str', $str_type);
kind('$!m3_n64', 'num', %type_of<$!n64>);
kind('$!m4_obj', 'obj', nqp::null());
kind('$!m5_u8', 'uint', %type_of<$!u8>);
kind('$!m6_big', 'big', $big_type);
my @mixin_types := nqp::list();
my @mixin_keys := nqp::list();
my @mixin_protocol := nqp::list(nqp::list($base_key, @base_names, nqp::list()));
my int $mixin_number := 0;
while $mixin_number < nqp::elems(@mixin_added) {
    my $key := new_key('MixinKey' ~ ($mixin_number + 1));
    my $parent_key := $mixin_number == 0 ?? $base_key !! @mixin_keys[$mixin_number - 1];
    nqp::unshift(@mixin_protocol, nqp::list($key, nqp::list_s(nqp::atpos_s(@mixin_added, $mixin_number)), nqp::list($parent_key)));
    my @protocol_copy := nqp::list();
    for @mixin_protocol -> @entry { nqp::push(@protocol_copy, @entry) }
    nqp::push(@mixin_types, compose_opaque(new_mixin('Mixin' ~ ($mixin_number + 1)), @protocol_copy));
    nqp::push(@mixin_keys, $key);
    $mixin_number++;
}
my @replaced_layout := keyed(@base_names, $base_key);
my $replaced := nqp::create($base);
nqp::bindattr($replaced, $base_key, '$!obj', nqp::list(1, 2));
nqp::bindattr_i($replaced, $base_key, '$!i8', -7);
nqp::bindattr_i($replaced, $base_key, '$!i64', 0x0123456789ABCDEF);
nqp::bindattr_u($replaced, $base_key, '$!u16', 65535);
nqp::bindattr_u($replaced, $base_key, '$!u64', -1);
nqp::bindattr_n($replaced, $base_key, '$!n32', 0.1e0);
nqp::bindattr_n($replaced, $base_key, '$!n64', num_of_bits(0x7FF8000000000123));
nqp::bindattr_s($replaced, $base_key, '$!str', $long_string);
nqp::bindattr($replaced, $base_key, '$!big', nqp::fromstr_I('-1180591620717411303424', $big_type));
t('replaced.before', { layout_text($replaced, @replaced_layout) });
$mixin_number := 0;
while $mixin_number < nqp::elems(@mixin_types) {
    my str $added := nqp::atpos_s(@mixin_added, $mixin_number);
    t('replaced.' ~ ($mixin_number + 1), {
        nqp::rebless($replaced, @mixin_types[$mixin_number]);
        nqp::force_gc();
        nqp::push(@replaced_layout, nqp::list($added, @mixin_keys[$mixin_number]));
        bind_value($replaced, $added, @mixin_keys[$mixin_number], %kind_of{$added} eq 'big' ?? 'b' !! 'i', 4);
        nqp::force_gc();
        nqp::reprname($replaced) ~ ' ' ~ (nqp::eqaddr(nqp::what($replaced), @mixin_types[$mixin_number]) ?? 'mixin' !! 'other') ~ ' ' ~ layout_text($replaced, @replaced_layout)
    });
    $mixin_number++;
}
t('replaced.clone', { layout_text(nqp::clone($replaced), @replaced_layout) });
t('replaced.same.type', { nqp::rebless($replaced, @mixin_types[nqp::elems(@mixin_types) - 1]); layout_text($replaced, @replaced_layout) });

# OB67: a container type whose container spec reads its value attribute
# (value_desc_cont), reblessed to a mixin type with one attribute more: the
# container reads its value from the replaced body, also in a loop that the
# specialiser compiles, and after collections. The container holds itself
# before the rebless (nqp decontainerizes the operands of rebless, so the
# container must decont to itself).
my $container_attrs := new_key('ContainerAttrs');
my $container_extra := new_key('ContainerExtra');
sub container_store($container, $value) { nqp::bindattr($container, $container_attrs, '$!value', $value) }
sub container_cas($container, $expected, $value) { nqp::die('cas is not used') }
sub configure_container($type, int $with_extra) {
    my @classes := nqp::list();
    nqp::push(@classes, nqp::list($container_extra, nqp::list(nqp::hash('name', '$!extra')), nqp::list($container_attrs))) if $with_extra;
    nqp::push(@classes, nqp::list($container_attrs, nqp::list(nqp::hash('name', '$!value'), nqp::hash('name', '$!descriptor')), nqp::list()));
    nqp::composetype($type, nqp::hash('attribute', @classes));
    nqp::setcontspec($type, 'value_desc_cont', nqp::hash('store', &container_store, 'store_unchecked', &container_store,
        'cas', &container_cas, 'atomic_store', &container_store, 'attrs_class', $container_attrs,
        'value_attr', '$!value', 'descriptor_attr', '$!descriptor'));
    $type
}
my $container_type := configure_container(new_opaque('ContainerType'), 0);
my $container_mixin := configure_container(new_mixin('ContainerMixin'), 1);
my $container := nqp::create($container_type);
sub container_read($read) { nqp::eqaddr($read, $container) ?? 'itself' !! object_text($read) }
nqp::bindattr($container, $container_attrs, '$!value', $container);
t('container.before', { container_read(nqp::decont($container)) });
t('container.rebless', {
    nqp::rebless($container, $container_mixin);
    nqp::bindattr($container, $container_attrs, '$!value', nqp::box_s('new', str));
    'getattr ' ~ container_read(nqp::getattr($container, $container_attrs, '$!value'))
        ~ ' decont ' ~ container_read(nqp::decont($container)) ~ ' atomicload ' ~ container_read(nqp::atomicload($container))
        ~ ' iscont ' ~ nqp::iscont($container) ~ ' isrwcont ' ~ nqp::isrwcont($container)
});
sub decont_once($c) { nqp::decont($c) }
t('container.loop', {
    my $last;
    my int $chars := 0;
    my int $index := 0;
    while $index < 100000 { $last := decont_once($container); $chars := $chars + nqp::chars(nqp::unbox_s($last)); $index++ }
    container_read($last) ~ ' chars ' ~ $chars
});
t('container.after.collections', { nqp::force_gc(); nqp::force_gc(); container_read(nqp::decont($container)) });
t('container.typeobject', { 'iscont ' ~ nqp::iscont($container_mixin) ~ ' isrwcont ' ~ nqp::isrwcont($container_mixin) ~ ' decont ' ~ object_text(nqp::decont($container_mixin)) });

# ---------------------------------------------------------------- the loops

# Each loop is compiled from a text for one attribute of one layout, so that
# every routine in it sees one type and one name, and the specialiser's
# P6opaque hook rewrites its getattr and bindattr where the C does. The text
# binds a value derived from the iteration and reads it back, through a
# literal name (getattr_*, bindattr_*) and through a name held in a variable
# (which nqp compiles to the named forms getattrs_*, bindattrs_*, whose name
# the specialiser knows from the constant). The routines are named census_<layout>_<attribute>_<op>
# (CENSUSNAME), so the census keys a line by them. The result is a checksum
# of every read; the object is made outside the routines (an object made in
# the same routine could be replaced by its values) and read once more by
# layout_text after the loop.
my $compiler := nqp::getcomp('nqp');
my int $loop_count := 100000;
sub named_source(str $source, str $census_name) { nqp::join($census_name, nqp::split('CENSUSNAME', $source)) }
sub with_name(str $source, str $attribute_name) { nqp::join("'" ~ $attribute_name ~ "'", nqp::split('ATTRNAME', $source)) }
# The text of each kind: BIND and GET are the literal-name routines, NBIND and
# NGET the named ones; VALUE makes the bound value from $index, READ folds a
# read into $sum.
my %loop_sources := nqp::hash();
%loop_sources<int> := '
sub census_CENSUSNAME_bind($o, $c, int $v) { nqp::bindattr_i($o, $c, ATTRNAME, $v) }
sub census_CENSUSNAME_get($o, $c) { nqp::getattr_i($o, $c, ATTRNAME) }
sub census_CENSUSNAME_nbind($o, $c, int $v) { my str $n := ATTRNAME; nqp::bindattr_i($o, $c, $n, $v) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; nqp::getattr_i($o, $c, $n) }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my int $sum := 0; my int $xor := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::mul_i($index, 0x1E3779B97F4A7C15));
        my int $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::bitxor_i($read, $index));
        my int $named_read := census_CENSUSNAME_nget($o, $c);
        $sum := $sum + nqp::bitand_i($read, 0xFFFFFF) + nqp::bitand_i($named_read, 0xFFFFFF);
        $xor := nqp::bitxor_i($xor, nqp::bitxor_i($read, nqp::bitshiftl_i($named_read, 1)));
        $index++;
    }
    "sum=$sum xor=$xor"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<uint> := '
sub census_CENSUSNAME_bind($o, $c, int $v) { my uint $u := $v; nqp::bindattr_u($o, $c, ATTRNAME, $u) }
sub census_CENSUSNAME_get($o, $c) { my uint $u := nqp::getattr_u($o, $c, ATTRNAME); my int $bits := $u; $bits }
sub census_CENSUSNAME_nbind($o, $c, int $v) { my uint $u := $v; my str $n := ATTRNAME; nqp::bindattr_u($o, $c, $n, $u) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; my uint $u := nqp::getattr_u($o, $c, $n); my int $bits := $u; $bits }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my int $sum := 0; my int $xor := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::mul_i($index, 0x1E3779B97F4A7C15));
        my int $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::bitxor_i($read, $index));
        my int $named_read := census_CENSUSNAME_nget($o, $c);
        $sum := $sum + nqp::bitand_i($read, 0xFFFFFF) + nqp::bitand_i($named_read, 0xFFFFFF);
        $xor := nqp::bitxor_i($xor, nqp::bitxor_i($read, nqp::bitshiftl_i($named_read, 1)));
        $index++;
    }
    "sum=$sum xor=$xor"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<num> := '
sub census_CENSUSNAME_bind($o, $c, num $v) { nqp::bindattr_n($o, $c, ATTRNAME, $v) }
sub census_CENSUSNAME_get($o, $c) { nqp::getattr_n($o, $c, ATTRNAME) }
sub census_CENSUSNAME_nbind($o, $c, num $v) { my str $n := ATTRNAME; nqp::bindattr_n($o, $c, $n, $v) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; nqp::getattr_n($o, $c, $n) }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my num $sum := 0e0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::mul_n($index, 0.37e0));
        my num $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::add_n($read, 1e0));
        $sum := nqp::add_n($sum, nqp::add_n($read, census_CENSUSNAME_nget($o, $c)));
        $index++;
    }
    $sum
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<str> := '
sub census_CENSUSNAME_bind($o, $c, str $v) { nqp::bindattr_s($o, $c, ATTRNAME, $v) }
sub census_CENSUSNAME_get($o, $c) { nqp::getattr_s($o, $c, ATTRNAME) }
sub census_CENSUSNAME_nbind($o, $c, str $v) { my str $n := ATTRNAME; nqp::bindattr_s($o, $c, $n, $v) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; nqp::getattr_s($o, $c, $n) }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my @texts := nqp::list_s("", "one", "three", "a longer text");
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::atpos_s(@texts, nqp::bitand_i($index, 3)));
        my str $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::atpos_s(@texts, nqp::bitand_i($index + nqp::chars($read), 3)));
        $sum := $sum + nqp::chars($read) * 7 + nqp::chars(census_CENSUSNAME_nget($o, $c));
        $index++;
    }
    "sum=$sum"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<obj> := '
sub census_CENSUSNAME_bind($o, $c, $v) { nqp::bindattr($o, $c, ATTRNAME, $v) }
sub census_CENSUSNAME_get($o, $c) { nqp::getattr($o, $c, ATTRNAME) }
sub census_CENSUSNAME_nbind($o, $c, $v) { my str $n := ATTRNAME; nqp::bindattr($o, $c, $n, $v) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; nqp::getattr($o, $c, $n) }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my @values := nqp::list(nqp::list(), nqp::list(1), nqp::list(1, 2), nqp::list(1, 2, 3));
    my int $sum := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::atpos(@values, nqp::bitand_i($index, 3)));
        my $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::atpos(@values, nqp::bitand_i($index + nqp::elems($read), 3)));
        $sum := $sum + nqp::elems($read) * 5 + nqp::elems(census_CENSUSNAME_nget($o, $c));
        $index++;
    }
    "sum=$sum"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
%loop_sources<big> := '
sub census_CENSUSNAME_bind($o, $c, int $v) { nqp::bindattr_i($o, $c, ATTRNAME, $v) }
sub census_CENSUSNAME_get($o, $c) { nqp::getattr_i($o, $c, ATTRNAME) }
sub census_CENSUSNAME_nbind($o, $c, int $v) { my str $n := ATTRNAME; nqp::bindattr_i($o, $c, $n, $v) }
sub census_CENSUSNAME_nget($o, $c) { my str $n := ATTRNAME; nqp::getattr_i($o, $c, $n) }
sub census_CENSUSNAME_loop($o, $c, int $count) {
    my int $sum := 0; my int $xor := 0; my int $index := 0;
    while $index < $count {
        census_CENSUSNAME_bind($o, $c, nqp::mul_i($index, 0x1E3779B97F4A7C15));
        my int $read := census_CENSUSNAME_get($o, $c);
        census_CENSUSNAME_nbind($o, $c, nqp::bitxor_i($read, $index));
        my int $named_read := census_CENSUSNAME_nget($o, $c);
        $sum := $sum + nqp::bitand_i($read, 0xFFFFFF) + nqp::bitand_i($named_read, 0xFFFFFF);
        $xor := nqp::bitxor_i($xor, nqp::bitxor_i($read, nqp::bitshiftl_i($named_read, 1)));
        $index++;
    }
    "sum=$sum xor=$xor"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
sub attribute_loop(str $layout_name, $object, str $name, $handle) {
    my str $census_name := $layout_name ~ '_' ~ nqp::substr($name, 2);
    $compiler.eval(named_source(with_name(%loop_sources{%kind_of{$name}}, $name), $census_name));
    my &loop := nqp::gethllsym('nqp', 'p6opaque_loop');
    my str $result := %kind_of{$name} eq 'num' ?? hex_of_num(loop($object, $handle, $loop_count)) !! loop($object, $handle, $loop_count);
    $result ~ ' then ' ~ attribute_text($object, $name, $handle)
}
for nqp::list(nqp::list('single', $single_object, @single_layout), nqp::list('inherit', $child_object, @child_layout),
        nqp::list('mi', $mi_object, @mi_layout), nqp::list('hinted', $hinted_object, @hinted_layout),
        nqp::list('replaced', $replaced, @replaced_layout)) -> @loop_layout {
    for @loop_layout[2] -> @pair {
        t('loop.' ~ @loop_layout[0] ~ '.' ~ nqp::substr(@pair[0], 2), { attribute_loop(@loop_layout[0], @loop_layout[1], @pair[0], @pair[1]) });
    }
}

# The compiler's hints in a loop: routines of this file, whose class handle
# is the nqp class itself (the hinted getattr and bindattr forms).
sub hinted_bind_i64($object, int $value) { nqp::bindattr_i($object, Hinted, '$!i64', $value) }
sub hinted_get_i64($object) { nqp::getattr_i($object, Hinted, '$!i64') }
sub hinted_bind_i32($object, int $value) { nqp::bindattr_i($object, Hinted, '$!i32', $value) }
sub hinted_get_u32($object) { my uint $unsigned_read := nqp::getattr_u($object, Hinted, '$!u32'); my int $bits := $unsigned_read; $bits }
sub hinted_bind_u32($object, int $value) { my uint $unsigned_value := $value; nqp::bindattr_u($object, Hinted, '$!u32', $unsigned_value) }
sub hinted_get_i32($object) { nqp::getattr_i($object, Hinted, '$!i32') }
sub hinted_bind_n64($object, num $value) { nqp::bindattr_n($object, Hinted, '$!n64', $value) }
sub hinted_get_n64($object) { nqp::getattr_n($object, Hinted, '$!n64') }
sub hinted_bind_str($object, str $value) { nqp::bindattr_s($object, Hinted, '$!str', $value) }
sub hinted_get_str($object) { nqp::getattr_s($object, Hinted, '$!str') }
sub hinted_bind_obj($object, $value) { nqp::bindattr($object, Hinted, '$!obj', $value) }
sub hinted_get_obj($object) { nqp::getattr($object, Hinted, '$!obj') }
sub hinted_loop($object) {
    my @values := nqp::list(nqp::list(), nqp::list(1));
    my int $sum := 0; my num $num_sum := 0e0; my int $index := 0;
    while $index < $loop_count {
        hinted_bind_i64($object, nqp::mul_i($index, 3));
        hinted_bind_i32($object, nqp::mul_i($index, 65537));
        hinted_bind_u32($object, nqp::mul_i($index, 65539));
        hinted_bind_n64($object, nqp::mul_n(nqp::coerce_in($index), 0.5e0));
        hinted_bind_str($object, nqp::bitand_i($index, 1) ?? 'odd' !! 'even');
        hinted_bind_obj($object, nqp::atpos(@values, nqp::bitand_i($index, 1)));
        $sum := nqp::add_i($sum, nqp::bitand_i(hinted_get_i64($object), 0xFFFF) + nqp::bitand_i(hinted_get_i32($object), 0xFFFF)
            + nqp::bitand_i(hinted_get_u32($object), 0xFFFF) + nqp::chars(hinted_get_str($object))
            + nqp::elems(hinted_get_obj($object)));
        $num_sum := nqp::add_n($num_sum, hinted_get_n64($object));
        $index++;
    }
    "sum=$sum num_sum=" ~ hex_of_num($num_sum)
}
t('loop.hinted.file', { hinted_loop(nqp::create(Hinted)) });

# Objects made in a loop: sp_fastcreate for a class without a REPR that
# needs initializing; the census line holds the size. Single has a P6bigint
# attribute (P6bigint initializes, so its create is not rewritten).
my $plain := compose_opaque(new_opaque('Plain'), nqp::list(nqp::list(nqp::null(), nqp::list_s('$!obj', '$!i8', '$!i64', '$!n32', '$!str'), nqp::list())));
my str $create_source := '
sub census_CENSUSNAME_create($class) { nqp::create($class) }
sub census_CENSUSNAME_loop($class, @slot, int $count) {
    my int $created := 0; my int $index := 0;
    while $index < $count {
        nqp::bindpos(@slot, 0, census_CENSUSNAME_create($class));
        $created := $created + nqp::eqaddr(nqp::what(nqp::atpos(@slot, 0)), $class);
        $index++;
    }
    "created=$created"
}
nqp::bindhllsym("nqp", "p6opaque_loop", &census_CENSUSNAME_loop);';
for nqp::list(nqp::list('plain', $plain), nqp::list('single', $single), nqp::list('child', $child), nqp::list('mixin6', @mixin_types[5])) -> @create_case {
    t('loop.create.' ~ @create_case[0], {
        $compiler.eval(named_source($create_source, 'create_' ~ @create_case[0]));
        my &loop := nqp::gethllsym('nqp', 'p6opaque_loop');
        loop(@create_case[1], nqp::list(nqp::null()), $loop_count)
    });
}

say('done: p6opaque-attrs');
