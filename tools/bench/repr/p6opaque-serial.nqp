# The P6opaque serialization record (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Serializes one serialization context per case. A case holds P6opaque
# types and objects of them:
#   opaque.kinds       a class with an attribute of every kind (an object,
#                      int8 to int64, uint8 to uint64, num32, num64, str, a
#                      P6bigint) and four objects: untouched, every
#                      attribute at -1 or its like, every attribute at a
#                      value of its own, and a big integer past 64 bits;
#   opaque.inherit     a child class and its parent (two classes in the
#                      name map);
#   opaque.mi          a class with two parents (the REPR data's mi flag);
#   opaque.autoviv     a class whose attributes auto-vivify from a list, a
#                      hash, a P6opaque object and a type object (the
#                      REPR data's auto-viv values), an object whose slots
#                      are empty and one whose slots were vivified;
#   opaque.box.<kind>  box target types (int, uint, int and uint, num, str,
#                      big integer, and int, num and str together: the box
#                      slots and the unbox list of the REPR data) and boxes
#                      of them;
#   opaque.delegates   a positional and an associative delegate, bound;
#   opaque.mixin       a type, a mixin type with one attribute more, an
#                      object of the type reblessed to the mixin type (its
#                      body was replaced) and an object made of the mixin
#                      type;
#   opaque.nested      objects that refer to each other and to themselves;
#   opaque.empty       a class without attributes and an object of it;
#   opaque.uncomposed  a type that was never composed: refused by the
#                      writer (the blob is DIED, and so is the round trip).
#
# Without arguments it prints, per case,
#     <case>.blob: <the serialized bytes as hex>
#     <case>.strings: <count> <the string heap, '|'-separated>
#     <case>.roundtrip: <the context deserialized in this process>
# With --read=FILE, where FILE is the output of another run (of this or of
# another build), it deserializes each case's blob with its string heap and
# prints
#     <case>.read: <the context's objects>
# in the format of the .roundtrip lines, so that
#     sed -n 's/\.roundtrip: /.read: /p' FILE
# is what a correct reader prints. A caught exception prints DIED and its
# message in place of the objects.
#
# A context is printed as its object count and each object in order: a type
# object as its REPR; a P6opaque object as each attribute of its case's
# layout, read through the class key the layout names (a context object),
# and for a box type what it unboxes to; an int box as its value; a num as
# the hex digits of its 64 bits; a str as its length and SHA-1; a list or a
# hash as its elements (a hash by sorted keys). An object already printed
# in the line prints as a back reference.
#
# The bytes come from nqp::serializetobuf into a uint8 VMArray; the reader
# feeds nqp::deserialize the same bytes as base64. Nothing in the output
# varies from run to run. Between the deserialization and the description
# the reader asks for every object, collects, writes the nursery over and
# collects again (as p6-serial.nqp does).
#
# tools/bench/repr/diff.sh --programs=p6opaque runs it on two builds,
# compares the output and cross-reads each build's blobs with the other's
# reader; the record of what the C REPR prints is
# traces/llm/bench/po-base.md.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6opaque-serial.nqp [--read=FILE]

# ---------------------------------------------------------------- the types

sub int_type(int $bits, int $unsigned) {
    my $type := nqp::newtype(nqp::null(), 'P6int');
    my $integer_info := nqp::hash('bits', $bits);
    if $unsigned { $integer_info<unsigned> := $unsigned }
    nqp::composetype($type, nqp::hash('integer', $integer_info));
    $type
}
sub num_type(int $bits) {
    my $type := nqp::newtype(nqp::null(), 'P6num');
    nqp::composetype($type, nqp::hash('float', nqp::hash('bits', $bits)));
    $type
}
sub str_type() { my $type := nqp::newtype(nqp::null(), 'P6str'); nqp::composetype($type, nqp::hash()); $type }
sub big_type() { my $type := nqp::newtype(nqp::null(), 'P6bigint'); nqp::composetype($type, nqp::hash()); $type }
sub new_opaque(str $debug_name) {
    my $type := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}
# A class key that is only a key: composed without attributes, as a type
# that is serialized must be composed.
sub new_key(str $debug_name) {
    my $type := new_opaque($debug_name);
    nqp::composetype($type, nqp::hash('attribute', nqp::list()));
    $type
}
sub new_mixin(str $debug_name) {
    my $type := nqp::newmixintype(nqp::null(), 'P6opaque');
    nqp::setdebugtypename($type, $debug_name);
    $type
}

my $byte_type := int_type(8, 1);
my $bytes_type := nqp::newtype(nqp::null(), 'VMArray');
nqp::composetype($bytes_type, nqp::hash('array', nqp::hash('type', $byte_type)));

# ------------------------------------------------------- hex, base64, nums

my str $hex_digits := '0123456789abcdef';
sub bytes_to_hex($bytes) {
    my @parts := nqp::list_s();
    my int $byte_count := nqp::elems($bytes);
    my int $index := 0;
    while $index < $byte_count {
        my int $byte := nqp::atpos_i($bytes, $index);
        nqp::push_s(@parts, nqp::substr($hex_digits, nqp::bitshiftr_i($byte, 4), 1) ~ nqp::substr($hex_digits, nqp::bitand_i($byte, 15), 1));
        $index++;
    }
    nqp::join('', @parts)
}
sub hex_to_bytes(str $hex) {
    my $bytes := nqp::create($bytes_type);
    my int $digit_count := nqp::chars($hex);
    my int $index := 0;
    while $index < $digit_count {
        nqp::push_i($bytes, nqp::index($hex_digits, nqp::substr($hex, $index, 1)) * 16 + nqp::index($hex_digits, nqp::substr($hex, $index + 1, 1)));
        $index := $index + 2;
    }
    $bytes
}
my str $base64_digits := 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
sub bytes_to_base64($bytes) {
    my @parts := nqp::list_s();
    my int $byte_count := nqp::elems($bytes);
    my int $index := 0;
    while $index < $byte_count {
        my int $bytes_left := $byte_count - $index;
        my int $triple := nqp::atpos_i($bytes, $index) * 65536;
        $triple := $triple + nqp::atpos_i($bytes, $index + 1) * 256 if $bytes_left > 1;
        $triple := $triple + nqp::atpos_i($bytes, $index + 2) if $bytes_left > 2;
        nqp::push_s(@parts, nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 18), 63), 1));
        nqp::push_s(@parts, nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 12), 63), 1));
        nqp::push_s(@parts, $bytes_left > 1 ?? nqp::substr($base64_digits, nqp::bitand_i(nqp::bitshiftr_i($triple, 6), 63), 1) !! '=');
        nqp::push_s(@parts, $bytes_left > 2 ?? nqp::substr($base64_digits, nqp::bitand_i($triple, 63), 1) !! '=');
        $index := $index + 3;
    }
    nqp::join('', @parts)
}
# A num as the hex digits of its 64 bits, and a num from its bits.
my $scratch_bytes := nqp::create($bytes_type);
nqp::setelems($scratch_bytes, 8);
sub hex_of_num(num $value) {
    nqp::writenum($scratch_bytes, 0, $value, 13);
    bytes_to_hex(nqp::list_i(
        nqp::atpos_i($scratch_bytes, 7), nqp::atpos_i($scratch_bytes, 6), nqp::atpos_i($scratch_bytes, 5), nqp::atpos_i($scratch_bytes, 4),
        nqp::atpos_i($scratch_bytes, 3), nqp::atpos_i($scratch_bytes, 2), nqp::atpos_i($scratch_bytes, 1), nqp::atpos_i($scratch_bytes, 0)))
}
sub num_of_bits(int $bits) { nqp::writeint($scratch_bytes, 0, $bits, 13); nqp::readnum($scratch_bytes, 0, 13) }

# ------------------------------------------------------ what a context holds

my int $pattern := 0x0123456789ABCDEF;
sub str_text(str $value) {
    nqp::isnull_s($value) ?? '<null>' !! 'chars=' ~ nqp::chars($value) ~ ',sha1=' ~ nqp::sha1($value)
}
# The layout of each case's P6opaque objects, by the type's index in the
# context: a list of (class key index, attribute name, kind), kind one of
# obj, int, num, str, big, and the kinds the type unboxes to (int, uint,
# num, str).
my %layouts := nqp::hash();
my %unboxes := nqp::hash();
sub layout(str $case, int $type_index, @attributes, @unbox_kinds = nqp::list()) {
    %layouts{"$case/$type_index"} := @attributes;
    %unboxes{"$case/$type_index"} := @unbox_kinds;
}
# The case and context being read: the reader has no other way to tell the
# layout of an object.
my str $case_being_read := '';
my $context_being_read;
my @described;
sub type_index_of($object) {
    my $type := nqp::what($object);
    my int $object_count := nqp::scobjcount($context_being_read);
    my int $index := 0;
    while $index < $object_count {
        return $index if nqp::eqaddr(nqp::scgetobj($context_being_read, $index), $type);
        $index++;
    }
    -1
}
sub read_or_died(&read) {
    my $text;
    try { $text := read(); CATCH { $text := 'DIED ' ~ nqp::getmessage($!) } }
    $text
}
sub describe_opaque($object) {
    my str $key := "$case_being_read/" ~ type_index_of($object);
    return 'opaque(of a type not in the context)' unless nqp::existskey(%layouts, $key);
    my @parts := nqp::list_s();
    for %layouts{$key} -> @attribute {
        my $class := nqp::scgetobj($context_being_read, @attribute[0]);
        my str $name := @attribute[1];
        my str $kind := @attribute[2];
        my str $short := nqp::substr($name, 2);
        my str $text;
        if $kind eq 'obj' {
            $text := nqp::attrinited($object, $class, $name) ?? describe(nqp::getattr($object, $class, $name)) !! 'empty';
        }
        elsif $kind eq 'int' {
            my int $signed_read := nqp::getattr_i($object, $class, $name);
            my uint $unsigned_read := nqp::getattr_u($object, $class, $name);
            my int $unsigned_bits := $unsigned_read;
            $text := "$signed_read/$unsigned_bits";
        }
        elsif $kind eq 'num' { $text := hex_of_num(nqp::getattr_n($object, $class, $name)) }
        elsif $kind eq 'str' { $text := str_text(nqp::getattr_s($object, $class, $name)) }
        else { $text := nqp::tostr_I(nqp::getattr($object, $class, $name)) }
        nqp::push_s(@parts, "$short=$text");
    }
    for %unboxes{$key} -> $unbox_kind {
        if $unbox_kind eq 'int' { nqp::push_s(@parts, 'unbox_i=' ~ read_or_died({ nqp::unbox_i($object) })) }
        elsif $unbox_kind eq 'uint' { nqp::push_s(@parts, 'unbox_u=' ~ read_or_died({ nqp::coerce_us(nqp::unbox_u($object)) })) }
        elsif $unbox_kind eq 'num' { nqp::push_s(@parts, 'unbox_n=' ~ read_or_died({ hex_of_num(nqp::unbox_n($object)) })) }
        elsif $unbox_kind eq 'str' { nqp::push_s(@parts, 'unbox_s=' ~ read_or_died({ str_text(nqp::unbox_s($object)) })) }
        elsif $unbox_kind eq 'big' { nqp::push_s(@parts, 'tostr_I=' ~ read_or_died({ nqp::tostr_I($object) })) }
        elsif $unbox_kind eq 'positional' {
            nqp::push_s(@parts, 'elems=' ~ nqp::elems($object) ~ ' atpos1=' ~ describe(nqp::atpos($object, 1)));
        }
        elsif $unbox_kind eq 'associative' {
            nqp::push_s(@parts, 'existskey=' ~ nqp::existskey($object, 'b') ~ ' atkey=' ~ describe(nqp::atkey($object, 'b')));
        }
    }
    'opaque#' ~ type_index_of($object) ~ '(' ~ nqp::join(' ', @parts) ~ ')'
}
sub describe($object) {
    if nqp::isnull($object) { return '<null>' }
    my int $index := 0;
    while $index < nqp::elems(@described) {
        return "ref$index" if nqp::eqaddr(@described[$index], $object);
        $index++;
    }
    if !nqp::isconcrete($object) { 'type(' ~ nqp::reprname($object) ~ ')' }
    elsif nqp::reprname($object) eq 'P6opaque' { nqp::push(@described, $object); describe_opaque($object) }
    elsif nqp::reprname($object) eq 'P6bigint' { 'big:' ~ nqp::tostr_I($object) }
    elsif nqp::isint($object) { 'i:' ~ nqp::unbox_i($object) }
    elsif nqp::isnum($object) { 'n:' ~ hex_of_num(nqp::unbox_n($object)) }
    elsif nqp::isstr($object) { 's:' ~ str_text(nqp::unbox_s($object)) }
    elsif nqp::islist($object) {
        nqp::push(@described, $object);
        my @parts := nqp::list_s();
        my int $element := 0;
        while $element < nqp::elems($object) { nqp::push_s(@parts, describe(nqp::atpos($object, $element))); $element++ }
        'list(' ~ nqp::join(' ', @parts) ~ ')'
    }
    elsif nqp::ishash($object) {
        nqp::push(@described, $object);
        my @keys := nqp::list_s();
        for $object { nqp::push_s(@keys, $_.key) }
        # Sorted, by insertion into a sorted list (a few keys).
        my @sorted := nqp::list_s();
        for @keys -> $key {
            my int $at := 0;
            $at++ while $at < nqp::elems(@sorted) && nqp::cmp_s(nqp::atpos_s(@sorted, $at), $key) < 0;
            nqp::splice(@sorted, nqp::list_s($key), $at, 0);
        }
        my @parts := nqp::list_s();
        for @sorted -> $key { nqp::push_s(@parts, "$key=" ~ describe(nqp::atkey($object, $key))) }
        'hash(' ~ nqp::join(' ', @parts) ~ ')'
    }
    else { 'other(' ~ nqp::reprname($object) ~ ')' }
}
sub describe_context($context) {
    $context_being_read := $context;
    @described := nqp::list();
    my @parts := nqp::list_s();
    my int $object_count := nqp::scobjcount($context);
    my int $index := 0;
    while $index < $object_count {
        nqp::push_s(@parts, describe(nqp::scgetobj($context, $index)));
        $index++;
    }
    "objects=$object_count " ~ nqp::join(' ', @parts)
}

# Several nurseries' worth of objects (the nursery is 16 MB unless the build
# says otherwise; 140,000 objects of 60 attributes are about 70 MB), each
# stored into a slot so that the specialiser cannot drop the allocation as
# unused: after it, a place a string had in the nursery before a collection
# holds something else.
my $junk_class := nqp::newtype(nqp::null(), 'P6opaque');
my @junk_attributes := nqp::list();
my int $junk_attribute_number := 0;
while $junk_attribute_number < 60 {
    nqp::push(@junk_attributes, nqp::hash('name', '$!junk' ~ $junk_attribute_number));
    $junk_attribute_number++;
}
nqp::composetype($junk_class, nqp::hash('attribute', nqp::list(nqp::list($junk_class, @junk_attributes, nqp::list()))));
my @junk_slot := nqp::list(nqp::null());
sub collect_and_overwrite() {
    nqp::force_gc();
    my int $junk_number := 0;
    while $junk_number < 140000 {
        nqp::bindpos(@junk_slot, 0, nqp::create($junk_class));
        $junk_number++;
    }
    nqp::bindpos(@junk_slot, 0, nqp::null());
    nqp::force_gc();
}

# Every context this program makes stays referenced.
my @kept_contexts := nqp::list();

# Deserializes one case into a context with the given handle and describes
# what it holds, after every object was asked for and the collector has run.
sub read_case(str $case, str $handle, str $hex, @string_heap) {
    my $result;
    $case_being_read := $case;
    try {
        my $context := nqp::createsc($handle);
        nqp::push(@kept_contexts, $context);
        nqp::deserialize(bytes_to_base64(hex_to_bytes($hex)), $context, @string_heap, nqp::list(), nqp::null());
        my int $object_count := nqp::scobjcount($context);
        my int $object_index := 0;
        while $object_index < $object_count {
            nqp::bindpos(@junk_slot, 0, nqp::scgetobj($context, $object_index));
            $object_index++;
        }
        collect_and_overwrite();
        $result := describe_context($context);
        CATCH { $result := 'DIED ' ~ nqp::getmessage($!) }
    }
    $result
}

# &objects returns the objects of the case's context, in order. It runs
# inside the try, so a case that cannot be built prints DIED as its blob.
sub write_case(str $case, &objects) {
    my $result;
    my str $hex := '';
    my @string_heap := nqp::list_s();
    try {
        my $context := nqp::createsc('P6OPAQUE_SERIAL_' ~ $case ~ '_IN');
        nqp::push(@kept_contexts, $context);
        my int $index := 0;
        for objects() -> $object {
            nqp::scsetobj($context, $index, $object);
            nqp::setobjsc($object, $context);
            $index++;
        }
        my $blob := nqp::serializetobuf($context, @string_heap, $bytes_type);
        $hex := bytes_to_hex($blob);
        $result := $hex;
        CATCH { $result := 'DIED ' ~ nqp::getmessage($!) }
    }
    say("$case.blob: $result");
    say("$case.strings: " ~ string_heap_line(@string_heap));
    say("$case.roundtrip: " ~ ($hex eq '' ?? 'DIED no blob' !! read_case($case, 'P6OPAQUE_SERIAL_' ~ $case ~ '_OUT', $hex, @string_heap)));
}

sub string_heap_line(@string_heap) {
    my @parts := nqp::list_s();
    my int $string_count := nqp::elems(@string_heap);
    my int $index := 0;
    while $index < $string_count {
        my str $string := nqp::atpos_s(@string_heap, $index);
        nqp::push_s(@parts, nqp::isnull_s($string) ?? '<null>' !! $string);
        $index++;
    }
    $string_count ~ ' ' ~ nqp::join('|', @parts)
}
sub string_heap_from(str $line) {
    my @string_heap := nqp::list_s();
    my int $space := nqp::index($line, ' ');
    my int $string_count := +nqp::substr($line, 0, $space);
    if $string_count {
        for nqp::split('|', nqp::substr($line, $space + 1)) -> $string {
            if $string eq '<null>' { nqp::push_s(@string_heap, nqp::null_s()) } else { nqp::push_s(@string_heap, $string) }
        }
    }
    @string_heap
}

# ------------------------------------------------------------------ the cases

my str $long_string := nqp::x('abcdefghij', 300);
sub attribute(str $name, $type) { nqp::isnull($type) ?? nqp::hash('name', $name) !! nqp::hash('name', $name, 'type', $type) }
# Layout entries for a list of (name, kind) pairs, all through one key.
sub through(int $key_index, @pairs) {
    my @layout := nqp::list();
    for @pairs -> @pair { nqp::push(@layout, nqp::list($key_index, @pair[0], @pair[1])) }
    @layout
}

my @kinds_pairs := nqp::list(nqp::list('$!obj', 'obj'), nqp::list('$!i8', 'int'), nqp::list('$!i16', 'int'), nqp::list('$!i32', 'int'),
    nqp::list('$!i64', 'int'), nqp::list('$!u8', 'int'), nqp::list('$!u16', 'int'), nqp::list('$!u32', 'int'), nqp::list('$!u64', 'int'),
    nqp::list('$!n32', 'num'), nqp::list('$!n64', 'num'), nqp::list('$!str', 'str'), nqp::list('$!big', 'big'), nqp::list('$!tail', 'obj'));
layout('opaque.kinds', 0, through(0, @kinds_pairs));
sub kinds_objects() {
    my $class := new_opaque('Kinds');
    my $big := big_type();
    nqp::composetype($class, nqp::hash('attribute', nqp::list(nqp::list($class, nqp::list(
        attribute('$!obj', nqp::null()), attribute('$!i8', int_type(8, 0)), attribute('$!i16', int_type(16, 0)),
        attribute('$!i32', int_type(32, 0)), attribute('$!i64', int_type(64, 0)), attribute('$!u8', int_type(8, 1)),
        attribute('$!u16', int_type(16, 1)), attribute('$!u32', int_type(32, 1)), attribute('$!u64', int_type(64, 1)),
        attribute('$!n32', num_type(32)), attribute('$!n64', num_type(64)), attribute('$!str', str_type()),
        attribute('$!big', $big), attribute('$!tail', nqp::null())), nqp::list()))));
    my @objects := nqp::list($class, nqp::create($class));
    my $all_ones := nqp::create($class);
    for nqp::list_s('$!i8', '$!i16', '$!i32', '$!i64', '$!u8', '$!u16', '$!u32', '$!u64') -> $name { nqp::bindattr_i($all_ones, $class, $name, -1) }
    nqp::bindattr_n($all_ones, $class, '$!n32', num_of_bits(nqp::bitshiftl_i(1, 63)));
    nqp::bindattr_n($all_ones, $class, '$!n64', num_of_bits(0x7FF8000000000123));
    nqp::bindattr_s($all_ones, $class, '$!str', '');
    nqp::bindattr($all_ones, $class, '$!big', nqp::fromstr_I('-1', $big));
    nqp::bindattr($all_ones, $class, '$!obj', nqp::null());
    nqp::push(@objects, $all_ones);
    my $distinct := nqp::create($class);
    nqp::bindattr($distinct, $class, '$!obj', nqp::list(nqp::box_i(1000, nqp::bootint()), nqp::box_s('in a list', nqp::bootstr()), nqp::box_n(0.5e0, nqp::bootnum())));
    nqp::bindattr_i($distinct, $class, '$!i8', 0x81);
    nqp::bindattr_i($distinct, $class, '$!i16', 0x8002);
    nqp::bindattr_i($distinct, $class, '$!i32', 0x80000003);
    nqp::bindattr_i($distinct, $class, '$!i64', $pattern);
    nqp::bindattr_i($distinct, $class, '$!u8', 0x85);
    nqp::bindattr_i($distinct, $class, '$!u16', 0x8006);
    nqp::bindattr_i($distinct, $class, '$!u32', 0x80000007);
    nqp::bindattr_i($distinct, $class, '$!u64', nqp::bitor_i(nqp::bitshiftl_i(1, 63), 8));
    nqp::bindattr_n($distinct, $class, '$!n32', 0.1e0);
    nqp::bindattr_n($distinct, $class, '$!n64', 0.1e0);
    nqp::bindattr_s($distinct, $class, '$!str', "e\x[301]\x[323] and o\x[308]");
    nqp::bindattr($distinct, $class, '$!big', nqp::fromstr_I('2147483647', $big));
    nqp::bindattr($distinct, $class, '$!tail', nqp::hash('a', nqp::box_i(1, nqp::bootint()), 'b', nqp::list()));
    nqp::push(@objects, $distinct);
    my $big_one := nqp::create($class);
    nqp::bindattr($big_one, $class, '$!big', nqp::fromstr_I('-1180591620717411303424', $big));
    nqp::bindattr_s($big_one, $class, '$!str', $long_string);
    nqp::push(@objects, $big_one);
    @objects
}

# Parent at index 1, Child at 0.
layout('opaque.inherit', 0, nqp::list(nqp::list(1, '$!p_obj', 'obj'), nqp::list(1, '$!p_int', 'int'), nqp::list(1, '$!p_str', 'str'),
    nqp::list(0, '$!c_num', 'num'), nqp::list(0, '$!c_int', 'int')));
layout('opaque.inherit', 1, through(1, nqp::list(nqp::list('$!p_obj', 'obj'), nqp::list('$!p_int', 'int'), nqp::list('$!p_str', 'str'))));
sub inherit_objects() {
    my $child := new_opaque('Child');
    my $parent := new_opaque('Parent');
    my @parent_attributes := nqp::list(attribute('$!p_obj', nqp::null()), attribute('$!p_int', int_type(16, 0)), attribute('$!p_str', str_type()));
    nqp::composetype($parent, nqp::hash('attribute', nqp::list(nqp::list($parent, @parent_attributes, nqp::list()))));
    nqp::composetype($child, nqp::hash('attribute', nqp::list(
        nqp::list($child, nqp::list(attribute('$!c_num', num_type(64)), attribute('$!c_int', int_type(32, 1))), nqp::list($parent)),
        nqp::list($parent, @parent_attributes, nqp::list()))));
    my $child_object := nqp::create($child);
    nqp::bindattr($child_object, $parent, '$!p_obj', nqp::box_s('parent', nqp::bootstr()));
    nqp::bindattr_i($child_object, $parent, '$!p_int', -300);
    nqp::bindattr_s($child_object, $parent, '$!p_str', 'p');
    nqp::bindattr_n($child_object, $child, '$!c_num', -2.5e0);
    nqp::bindattr_i($child_object, $child, '$!c_int', 4000000000);
    my $parent_object := nqp::create($parent);
    nqp::bindattr_i($parent_object, $parent, '$!p_int', 7);
    nqp::list($child, $parent, $child_object, $parent_object)
}

# MIChild 0, keys A 1 and B 2.
layout('opaque.mi', 0, nqp::list(nqp::list(1, '$!a_int', 'int'), nqp::list(1, '$!a_obj', 'obj'), nqp::list(2, '$!b_str', 'str'),
    nqp::list(2, '$!b_num', 'num'), nqp::list(0, '$!own', 'int')));
sub mi_objects() {
    my $child := new_opaque('MIChild');
    my $a_key := new_key('MIA');
    my $b_key := new_key('MIB');
    nqp::composetype($child, nqp::hash('attribute', nqp::list(
        nqp::list($child, nqp::list(attribute('$!own', int_type(64, 0))), nqp::list($a_key, $b_key)),
        nqp::list($a_key, nqp::list(attribute('$!a_int', int_type(8, 1)), attribute('$!a_obj', nqp::null())), nqp::list()),
        nqp::list($b_key, nqp::list(attribute('$!b_str', str_type()), attribute('$!b_num', num_type(32))), nqp::list()))));
    my $object := nqp::create($child);
    nqp::bindattr_i($object, $a_key, '$!a_int', 255);
    nqp::bindattr($object, $a_key, '$!a_obj', nqp::list(nqp::box_i(-1, nqp::bootint())));
    nqp::bindattr_s($object, $b_key, '$!b_str', 'b');
    nqp::bindattr_n($object, $b_key, '$!b_num', 0.1e0);
    nqp::bindattr_i($object, $child, '$!own', $pattern);
    nqp::list($child, $a_key, $b_key, $object)
}

# Auto 0; Template 1 (the auto-viv value of $!av_object is an object of it).
layout('opaque.autoviv', 0, through(0, nqp::list(nqp::list('$!av_list', 'obj'), nqp::list('$!av_hash', 'obj'),
    nqp::list('$!av_object', 'obj'), nqp::list('$!av_type', 'obj'), nqp::list('$!plain', 'obj'))));
layout('opaque.autoviv', 1, through(1, nqp::list(nqp::list('$!t_int', 'int'), nqp::list('$!t_str', 'str'))));
sub autoviv_objects() {
    my $auto := new_opaque('Auto');
    my $template_type := new_opaque('Template');
    nqp::composetype($template_type, nqp::hash('attribute', nqp::list(nqp::list($template_type,
        nqp::list(attribute('$!t_int', int_type(64, 0)), attribute('$!t_str', str_type())), nqp::list()))));
    my $template := nqp::create($template_type);
    nqp::bindattr_i($template, $template_type, '$!t_int', 42);
    nqp::bindattr_s($template, $template_type, '$!t_str', 'template');
    my $array_type := nqp::newtype(nqp::null(), 'VMArray');
    nqp::composetype($array_type, nqp::hash());
    nqp::composetype($auto, nqp::hash('attribute', nqp::list(nqp::list($auto, nqp::list(
        nqp::hash('name', '$!av_list', 'auto_viv_container', nqp::list(nqp::box_i(1, nqp::bootint()), nqp::box_i(2, nqp::bootint()))),
        nqp::hash('name', '$!av_hash', 'auto_viv_container', nqp::hash('k', nqp::box_s('v', nqp::bootstr()))),
        nqp::hash('name', '$!av_object', 'auto_viv_container', $template),
        nqp::hash('name', '$!av_type', 'auto_viv_container', $array_type),
        nqp::hash('name', '$!plain')), nqp::list()))));
    my $vivified := nqp::create($auto);
    for nqp::list_s('$!av_list', '$!av_hash', '$!av_object', '$!av_type') -> $name { nqp::getattr($vivified, $auto, $name) }
    nqp::push(nqp::getattr($vivified, $auto, '$!av_list'), nqp::box_i(3, nqp::bootint()));
    nqp::list($auto, $template_type, nqp::create($auto), $vivified, $template)
}

# One box type per case at 0, and boxes of it.
sub box_case(str $case, @attributes, @layout_pairs, @unbox_kinds, &boxes) {
    write_case($case, {
        my $type := new_opaque($case);
        my @protocol_attributes := nqp::list();
        for @attributes -> @attribute {
            my %info := attribute(@attribute[0], @attribute[1]);
            %info<box_target> := 1 if @attribute[2];
            nqp::push(@protocol_attributes, %info);
        }
        nqp::composetype($type, nqp::hash('attribute', nqp::list(nqp::list($type, @protocol_attributes, nqp::list()))));
        my @objects := nqp::list($type);
        for boxes($type) -> $box { nqp::push(@objects, $box) }
        @objects
    });
}
sub uint_boxes($type) {
    my @boxes := nqp::list();
    for nqp::list_i(0, 2147483647, 2147483648, 9223372036854775807, nqp::bitshiftl_i(1, 63), -1) -> $bits {
        my uint $value := $bits;
        nqp::push(@boxes, nqp::box_u($value, $type));
    }
    @boxes
}
sub int_boxes($type) {
    my @boxes := nqp::list();
    for nqp::list_i(0, -1, 127, -129, 2147483647, -2147483648, $pattern, nqp::bitshiftl_i(1, 63)) -> $value { nqp::push(@boxes, nqp::box_i($value, $type)) }
    @boxes
}

# Positional 0, Associative 1, Both 2.
layout('opaque.delegates', 0, through(0, nqp::list(nqp::list('$!list', 'obj'))), nqp::list('positional'));
layout('opaque.delegates', 1, through(1, nqp::list(nqp::list('$!hash', 'obj'))), nqp::list('associative'));
layout('opaque.delegates', 2, through(2, nqp::list(nqp::list('$!list', 'obj'), nqp::list('$!hash', 'obj'))), nqp::list('positional', 'associative'));
sub delegate_objects() {
    my $positional := new_opaque('Positional');
    nqp::composetype($positional, nqp::hash('attribute', nqp::list(nqp::list($positional, nqp::list(nqp::hash('name', '$!list', 'positional_delegate', 1)), nqp::list()))));
    my $associative := new_opaque('Associative');
    nqp::composetype($associative, nqp::hash('attribute', nqp::list(nqp::list($associative, nqp::list(nqp::hash('name', '$!hash', 'associative_delegate', 1)), nqp::list()))));
    my $both := new_opaque('Both');
    nqp::composetype($both, nqp::hash('attribute', nqp::list(nqp::list($both, nqp::list(nqp::hash('name', '$!list', 'positional_delegate', 1),
        nqp::hash('name', '$!hash', 'associative_delegate', 1)), nqp::list()))));
    my $positional_object := nqp::create($positional);
    nqp::bindattr($positional_object, $positional, '$!list', nqp::list(nqp::box_i(1, nqp::bootint()), nqp::box_s('two', nqp::bootstr())));
    my $associative_object := nqp::create($associative);
    nqp::bindattr($associative_object, $associative, '$!hash', nqp::hash('b', nqp::box_i(2, nqp::bootint())));
    my $both_object := nqp::create($both);
    nqp::bindattr($both_object, $both, '$!list', nqp::list(nqp::null(), nqp::box_n(1.5e0, nqp::bootnum())));
    nqp::bindattr($both_object, $both, '$!hash', nqp::hash('a', nqp::null()));
    nqp::list($positional, $associative, $both, $positional_object, $associative_object, $both_object)
}

# Base 0, Mixin 1, keys BaseKey 2 and ExtraKey 3.
my @base_layout := nqp::list(nqp::list(2, '$!m_obj', 'obj'), nqp::list(2, '$!m_int', 'int'), nqp::list(2, '$!m_big', 'big'));
layout('opaque.mixin', 0, @base_layout);
my @mixin_layout := nqp::list(nqp::list(2, '$!m_obj', 'obj'), nqp::list(2, '$!m_int', 'int'), nqp::list(2, '$!m_big', 'big'),
    nqp::list(3, '$!extra_str', 'str'), nqp::list(3, '$!extra_num', 'num'));
layout('opaque.mixin', 1, @mixin_layout);
sub mixin_objects() {
    my $base := new_opaque('MixBase');
    my $mixin := new_mixin('MixMixin');
    my $base_key := new_key('MixBaseKey');
    my $extra_key := new_key('MixExtraKey');
    my $big := big_type();
    my $int := int_type(32, 0);
    my @base_attributes := nqp::list(attribute('$!m_obj', nqp::null()), attribute('$!m_int', $int), attribute('$!m_big', $big));
    nqp::composetype($base, nqp::hash('attribute', nqp::list(nqp::list($base_key, @base_attributes, nqp::list()))));
    nqp::composetype($mixin, nqp::hash('attribute', nqp::list(
        nqp::list($extra_key, nqp::list(attribute('$!extra_str', str_type()), attribute('$!extra_num', num_type(64))), nqp::list($base_key)),
        nqp::list($base_key, @base_attributes, nqp::list()))));
    my $reblessed := nqp::create($base);
    nqp::bindattr($reblessed, $base_key, '$!m_obj', nqp::list(nqp::box_s('kept', nqp::bootstr())));
    nqp::bindattr_i($reblessed, $base_key, '$!m_int', -5);
    nqp::bindattr($reblessed, $base_key, '$!m_big', nqp::fromstr_I('-1180591620717411303424', $big));
    nqp::rebless($reblessed, $mixin);
    nqp::bindattr_s($reblessed, $extra_key, '$!extra_str', 'added');
    nqp::bindattr_n($reblessed, $extra_key, '$!extra_num', 0.1e0);
    my $made := nqp::create($mixin);
    nqp::bindattr_i($made, $base_key, '$!m_int', 9);
    nqp::list($base, $mixin, $base_key, $extra_key, $reblessed, $made, nqp::create($base))
}

# Node 0: objects that refer to each other and to themselves.
layout('opaque.nested', 0, through(0, nqp::list(nqp::list('$!next', 'obj'), nqp::list('$!value', 'int'))));
sub nested_objects() {
    my $node := new_opaque('Node');
    nqp::composetype($node, nqp::hash('attribute', nqp::list(nqp::list($node, nqp::list(attribute('$!next', nqp::null()), attribute('$!value', int_type(64, 0))), nqp::list()))));
    my $first := nqp::create($node);
    my $second := nqp::create($node);
    my $itself := nqp::create($node);
    nqp::bindattr($first, $node, '$!next', $second);
    nqp::bindattr($second, $node, '$!next', $first);
    nqp::bindattr($itself, $node, '$!next', $itself);
    nqp::bindattr_i($first, $node, '$!value', 1);
    nqp::bindattr_i($second, $node, '$!value', 2);
    nqp::bindattr_i($itself, $node, '$!value', 3);
    nqp::list($node, $first, $itself)
}

# The box cases: (case, attributes as (name, type, is box target), layout
# pairs, unbox kinds, the boxes). Their layouts are known to the reader of
# either run (box_case registers them; the list is made in both).
my @box_cases := nqp::list(
    nqp::list('opaque.box.int', nqp::list(nqp::list('$!v', int_type(64, 0), 1)), nqp::list(nqp::list('$!v', 'int')), nqp::list('int', 'uint'), &int_boxes),
    nqp::list('opaque.box.uint', nqp::list(nqp::list('$!v', int_type(64, 1), 1)), nqp::list(nqp::list('$!v', 'int')), nqp::list('int', 'uint'), &uint_boxes),
    nqp::list('opaque.box.intuint', nqp::list(nqp::list('$!i', int_type(64, 0), 1), nqp::list('$!u', int_type(64, 1), 1)),
        nqp::list(nqp::list('$!i', 'int'), nqp::list('$!u', 'int')), nqp::list('int', 'uint'), &uint_boxes),
    nqp::list('opaque.box.num', nqp::list(nqp::list('$!v', num_type(64), 1)), nqp::list(nqp::list('$!v', 'num')), nqp::list('num'), -> $type {
        my @boxes := nqp::list();
        for nqp::list_i(0, nqp::bitshiftl_i(1, 63), 0x3FB999999999999A, 0x7FF0000000000000, 0x7FF8000000000123) -> $bits { nqp::push(@boxes, nqp::box_n(num_of_bits($bits), $type)) }
        @boxes
    }),
    nqp::list('opaque.box.num32', nqp::list(nqp::list('$!v', num_type(32), 1)), nqp::list(nqp::list('$!v', 'num')), nqp::list('num'), -> $type {
        nqp::list(nqp::box_n(0.1e0, $type), nqp::box_n(1.5e0, $type))
    }),
    nqp::list('opaque.box.str', nqp::list(nqp::list('$!v', str_type(), 1)), nqp::list(nqp::list('$!v', 'str')), nqp::list('str'), -> $type {
        nqp::list(nqp::box_s('', $type), nqp::box_s("\x[1F600] face", $type), nqp::box_s($long_string, $type), nqp::box_s(nqp::null_s(), $type))
    }),
    nqp::list('opaque.box.big', nqp::list(nqp::list('$!v', big_type(), 1)), nqp::list(nqp::list('$!v', 'big')), nqp::list('int', 'uint', 'big'), -> $type {
        my @boxes := int_boxes($type);
        for nqp::list_s('9223372036854775808', '18446744073709551615', '-1180591620717411303424') -> $text { nqp::push(@boxes, nqp::fromstr_I($text, $type)) }
        @boxes
    }),
    nqp::list('opaque.box.all', nqp::list(nqp::list('$!o', nqp::null(), 0), nqp::list('$!i', int_type(64, 0), 1), nqp::list('$!n', num_type(64), 1), nqp::list('$!s', str_type(), 1)),
        nqp::list(nqp::list('$!o', 'obj'), nqp::list('$!i', 'int'), nqp::list('$!n', 'num'), nqp::list('$!s', 'str')), nqp::list('int', 'num', 'str'), -> $type {
        my $box := nqp::box_i(-7, $type);
        nqp::bindattr_n($box, $type, '$!n', 2.5e0);
        nqp::bindattr_s($box, $type, '$!s', 'all');
        nqp::bindattr($box, $type, '$!o', nqp::list());
        nqp::list($box)
    })
);
for @box_cases -> @box_case { layout(@box_case[0], 0, through(0, @box_case[2]), @box_case[3]) }

layout('opaque.empty', 0, nqp::list());
sub write_all() {
    write_case('opaque.kinds', { kinds_objects() });
    write_case('opaque.inherit', { inherit_objects() });
    write_case('opaque.mi', { mi_objects() });
    write_case('opaque.autoviv', { autoviv_objects() });
    for @box_cases -> @box_case { box_case(|@box_case) }
    write_case('opaque.delegates', { delegate_objects() });
    write_case('opaque.mixin', { mixin_objects() });
    write_case('opaque.nested', { nested_objects() });
    write_case('opaque.empty', {
        my $empty := new_opaque('Empty');
        nqp::composetype($empty, nqp::hash('attribute', nqp::list(nqp::list($empty, nqp::list(), nqp::list()))));
        nqp::list($empty, nqp::create($empty))
    });
    write_case('opaque.uncomposed', { nqp::list(new_opaque('Uncomposed')) });
    say('done: 1');
}

sub read_all(str $file) {
    my str $hex := '';
    my int $case_count := 0;
    for nqp::split("\n", slurp($file)) -> $line {
        my int $colon := nqp::index($line, ': ');
        next if $colon < 0;
        my str $name := nqp::substr($line, 0, $colon);
        my str $value := nqp::substr($line, $colon + 2);
        if nqp::eqat($name, '.blob', nqp::chars($name) - 5) {
            $hex := $value;
        }
        elsif nqp::eqat($name, '.strings', nqp::chars($name) - 8) {
            my str $case := nqp::substr($name, 0, nqp::chars($name) - 8);
            say("$case.read: " ~ (nqp::eqat($hex, 'DIED', 0) ?? 'DIED no blob' !! read_case($case, 'P6OPAQUE_SERIAL_' ~ $case ~ '_IN', $hex, string_heap_from($value))));
            $case_count++;
        }
    }
    say("done: $case_count");
}

sub MAIN(*@ARGS) {
    my str $file_to_read := '';
    my int $is_program_name := 1;
    for @ARGS -> $argument {
        if $is_program_name { $is_program_name := 0 }
        elsif nqp::eqat($argument, '--read=', 0) { $file_to_read := nqp::substr($argument, 7) }
        else { nqp::die("p6opaque-serial.nqp: unknown argument $argument (usage: p6opaque-serial.nqp [--read=FILE])") }
    }
    if $file_to_read eq '' { write_all() } else { read_all($file_to_read) }
}
