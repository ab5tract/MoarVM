# The P6 family serialization record (spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7 item 3).
#
# Serializes one serialization context per case. A case holds a type and
# boxed values of it:
#   int.<i|u><bits>    a P6int type of every width (1, 2, 4, 8, 16, 32, 64),
#                      signed and unsigned;
#   int.unsigned2, int.unsigned256, int.narrowed65544
#                      P6int types whose compose arguments were narrowed;
#   num.n32, num.n64   the two P6num widths;
#   str.own            a P6str type;
#   nqp.types          boxes of nqp's own int, num and str (their types live
#                      in nqp's setting, so only the boxes are written);
#   boot.list          a list of BOOTInt, BOOTNum and BOOTStr boxes, which
#                      the serializer writes inline and the reader makes
#                      through the int cache, MVMP6int_set_int and
#                      MVMP6str_set_str;
#   opaque.natives     a P6opaque object with an attribute of every width and
#                      kind (the three REPRs then serialize a body that lies
#                      inside another object);
#   int.failed<N>, num.failed<N>
#                      types a failed compose left at a width compose
#                      rejects. Reading them back reaches the two throws of
#                      the deserializers; P6num's accepts 1, 2, 4, 8 and 16
#                      (each is a case).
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
# object as its REPR, its primitive spec and what a box of it stores; an int
# box as its signed and unsigned read; a num box as the hex digits of its 64
# bits; a str box as its length and SHA-1; a list as its elements.
#
# The bytes come from nqp::serializetobuf into a uint8 VMArray; the reader
# feeds nqp::deserialize the same bytes as base64. Nothing in the output
# varies from run to run.
#
# Between the deserialization and the description the reader asks for every
# object of the context (deserialization is lazy: an object is read when it
# is first asked for), collects, writes the nursery over and collects again.
# A deserialized object is allocated in the old generation and its string
# comes from the string heap, which is young in the reader: P6str's
# deserialize and, for a boot box written inline, MVMP6str_set_str have to
# tell the collector (the write barrier), or the description reads the place
# the string had before it moved.
#
# Run: <prefix>/bin/nqp-m tools/bench/repr/p6-serial.nqp [--read=FILE]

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
# A type composed to a legal width and then to one compose rejects: the
# throw comes after the width is stored.
sub failed_int_type(int $legal_bits, int $rejected_bits) {
    my $type := int_type($legal_bits, 0);
    try { nqp::composetype($type, nqp::hash('integer', nqp::hash('bits', $rejected_bits))); CATCH { } }
    $type
}
sub failed_num_type(int $legal_bits, int $rejected_bits) {
    my $type := num_type($legal_bits);
    try { nqp::composetype($type, nqp::hash('float', nqp::hash('bits', $rejected_bits))); CATCH { } }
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
sub spec_of($type) {
    'prim=' ~ nqp::objprimspec($type) ~ ' bits=' ~ nqp::objprimbits($type) ~ ' unsigned=' ~ nqp::objprimunsigned($type)
}
# The box is put into this array and taken out again before it is read, so
# that the specialiser does not replace the read by the value that went in
# (OB29).
my @hiding_place := nqp::list(nqp::null());
sub hide($box) {
    nqp::bindpos(@hiding_place, 0, $box);
    nqp::atpos(@hiding_place, 0)
}
sub int_reads($box) {
    my int $signed_read := nqp::unbox_i($box);
    my uint $unsigned_read := nqp::unbox_u($box);
    my int $unsigned_read_bits := $unsigned_read;
    "$signed_read/$unsigned_read_bits"
}
sub str_text(str $value) {
    nqp::isnull_s($value) ?? '<null>' !! 'chars=' ~ nqp::chars($value) ~ ',sha1=' ~ nqp::sha1($value)
}
# What a new box of the type stores: of an int type the pattern, of a num
# type 0.1 (which 32 bits round), of a str type a string.
sub stores($type) {
    my int $primitive := nqp::objprimspec($type);
    if nqp::reprname($type) eq 'P6int' { 'stores=' ~ int_reads(hide(nqp::box_i($pattern, $type))) }
    elsif nqp::reprname($type) eq 'P6num' { 'stores=' ~ hex_of_num(nqp::unbox_n(hide(nqp::box_n(0.1e0, $type)))) }
    elsif nqp::reprname($type) eq 'P6str' { 'stores=' ~ str_text(nqp::unbox_s(hide(nqp::box_s('stored', $type)))) }
    else { 'stores=nothing' }
}
my @opaque_int_attributes := nqp::list_s('$!i8', '$!i16', '$!i32', '$!i64', '$!u8', '$!u16', '$!u32', '$!u64');
sub describe($object) {
    if nqp::isnull($object) { '<null>' }
    elsif !nqp::isconcrete($object) {
        'type(' ~ nqp::reprname($object) ~ ' ' ~ spec_of($object) ~ ' ' ~ stores($object) ~ ')'
    }
    elsif nqp::isint($object) { 'i:' ~ int_reads($object) }
    elsif nqp::isnum($object) { 'n:' ~ hex_of_num(nqp::unbox_n($object)) }
    elsif nqp::isstr($object) { 's:' ~ str_text(nqp::unbox_s($object)) }
    elsif nqp::islist($object) {
        my @parts := nqp::list_s();
        my int $index := 0;
        while $index < nqp::elems($object) {
            nqp::push_s(@parts, describe(nqp::atpos($object, $index)));
            $index++;
        }
        'list(' ~ nqp::join(' ', @parts) ~ ')'
    }
    elsif nqp::reprname($object) eq 'P6opaque' {
        # The one class of this program: its attributes by name.
        my $class := nqp::what($object);
        my @parts := nqp::list_s();
        for @opaque_int_attributes -> $attribute_name {
            my int $signed_read := nqp::getattr_i($object, $class, $attribute_name);
            my uint $unsigned_read := nqp::getattr_u($object, $class, $attribute_name);
            my int $unsigned_read_bits := $unsigned_read;
            nqp::push_s(@parts, nqp::substr($attribute_name, 2) ~ "=$signed_read/$unsigned_read_bits");
        }
        my $head := nqp::getattr($object, $class, '$!head');
        'opaque(head=' ~ describe($head) ~ ' ' ~ nqp::join(' ', @parts)
            ~ ' n32=' ~ hex_of_num(nqp::getattr_n($object, $class, '$!n32'))
            ~ ' n64=' ~ hex_of_num(nqp::getattr_n($object, $class, '$!n64'))
            ~ ' text=' ~ str_text(nqp::getattr_s($object, $class, '$!text'))
            ~ ' tail=' ~ str_text(nqp::getattr_s($object, $class, '$!tail')) ~ ')'
    }
    else { 'other(' ~ nqp::reprname($object) ~ ')' }
}
sub describe_context($context) {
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

# Deserializes one case into a context with the given handle and describes
# what it holds, after every object was asked for and the collector has run
# (see the header).
sub read_case(str $handle, str $hex, @string_heap) {
    my $result;
    try {
        my $context := nqp::createsc($handle);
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

# &objects returns the objects of the case's context, in order. It runs
# inside the try, so a case that cannot be built prints DIED as its blob.
sub write_case(str $case, &objects) {
    my $result;
    my str $hex := '';
    my @string_heap := nqp::list_s();
    try {
        my $context := nqp::createsc('P6_SERIAL_' ~ $case ~ '_IN');
        my int $index := 0;
        for objects() -> $object {
            nqp::scsetobj($context, $index, $object);
            nqp::setobjsc($object, $context);
            $index++;
        }
        $hex := bytes_to_hex(nqp::serializetobuf($context, @string_heap, $bytes_type));
        $result := $hex;
        CATCH { $result := 'DIED ' ~ nqp::getmessage($!) }
    }
    say("$case.blob: $result");
    say("$case.strings: " ~ string_heap_line(@string_heap));
    say("$case.roundtrip: " ~ ($hex eq '' ?? 'DIED no blob' !! read_case('P6_SERIAL_' ~ $case ~ '_OUT', $hex, @string_heap)));
}

# The values: every boundary of every width, and for the nums what 32 bits
# round, both zeros, the infinities and NaNs with payloads.
my @int_values := nqp::list_i(0, 1, -1, 14, 15, 127, 128, 255, 256, -128, -129, 32767, 32768, 65535, 65536, -32768, -32769,
    2147483647, 2147483648, 4294967295, 4294967296, -2147483648, -2147483649,
    $pattern, 9223372036854775807, nqp::bitshiftl_i(1, 63));
my @num_bits := nqp::list_i(0, nqp::bitshiftl_i(1, 63), 0x3FF0000000000000, 0x3FB999999999999A, 0x3FD5555555555555,
    0x47EFFFFFE0000000, 0x47EFFFFFF0000000, 0x3690000000000000, 0x3690000000000001, 0x4170000010000000,
    0x7FEFFFFFFFFFFFFF, 1, 0x7FF0000000000000, nqp::bitor_i(nqp::bitshiftl_i(1, 63), 0x7FF0000000000000),
    0x7FF8000000000000, nqp::bitor_i(nqp::bitshiftl_i(1, 63), 0x7FF8000000000000), 0x7FF8000000000123, 0x7FF4000000000001, $pattern);
my str $long_string := nqp::x('abcdefghij', 300);
my @str_values := nqp::list_s('', 'short', "e\x[301]\x[323] and o\x[308]", "\x[1F600] face", $long_string, 'short', nqp::null_s());

sub int_objects($type) {
    my @objects := nqp::list($type);
    my int $index := 0;
    while $index < nqp::elems(@int_values) {
        nqp::push(@objects, nqp::box_i(nqp::atpos_i(@int_values, $index), $type));
        $index++;
    }
    my uint $unsigned_value := 18446744073709551615;
    nqp::push(@objects, nqp::box_u($unsigned_value, $type));
    $unsigned_value := 9223372036854775808;
    nqp::push(@objects, nqp::box_u($unsigned_value, $type));
    @objects
}
sub num_objects($type) {
    my @objects := nqp::list($type);
    my int $index := 0;
    while $index < nqp::elems(@num_bits) {
        nqp::push(@objects, nqp::box_n(num_of_bits(nqp::atpos_i(@num_bits, $index)), $type));
        $index++;
    }
    @objects
}
sub str_objects($type) {
    my @objects := nqp::list($type);
    my int $index := 0;
    while $index < nqp::elems(@str_values) {
        nqp::push(@objects, nqp::box_s(nqp::atpos_s(@str_values, $index), $type));
        $index++;
    }
    @objects
}

sub opaque_objects() {
    my $class := nqp::newtype(nqp::null(), 'P6opaque');
    nqp::composetype($class, nqp::hash('attribute', nqp::list(nqp::list($class, nqp::list(
        nqp::hash('name', '$!head'),
        nqp::hash('name', '$!i8', 'type', int_type(8, 0)),
        nqp::hash('name', '$!n32', 'type', num_type(32)),
        nqp::hash('name', '$!u16', 'type', int_type(16, 1)),
        nqp::hash('name', '$!text', 'type', nqp::newtype(nqp::null(), 'P6str')),
        nqp::hash('name', '$!i64', 'type', int_type(64, 0)),
        nqp::hash('name', '$!u8', 'type', int_type(8, 1)),
        nqp::hash('name', '$!n64', 'type', num_type(64)),
        nqp::hash('name', '$!i16', 'type', int_type(16, 0)),
        nqp::hash('name', '$!u32', 'type', int_type(32, 1)),
        nqp::hash('name', '$!i32', 'type', int_type(32, 0)),
        nqp::hash('name', '$!u64', 'type', int_type(64, 1)),
        nqp::hash('name', '$!tail', 'type', str),
    ), nqp::list()))));
    my @objects := nqp::list($class);
    # Three objects: untouched, every attribute at -1 or its like, and
    # every attribute at a value of its own.
    nqp::push(@objects, nqp::create($class));
    my $all_ones := nqp::create($class);
    for @opaque_int_attributes -> $attribute_name { nqp::bindattr_i($all_ones, $class, $attribute_name, -1) }
    nqp::bindattr_n($all_ones, $class, '$!n32', num_of_bits(nqp::bitshiftl_i(1, 63)));
    nqp::bindattr_n($all_ones, $class, '$!n64', num_of_bits(0x7FF8000000000123));
    nqp::bindattr_s($all_ones, $class, '$!text', '');
    nqp::bindattr_s($all_ones, $class, '$!tail', $long_string);
    nqp::push(@objects, $all_ones);
    my $distinct := nqp::create($class);
    nqp::bindattr($distinct, $class, '$!head', nqp::box_i(1000, nqp::bootint()));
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
    nqp::bindattr_s($distinct, $class, '$!text', "e\x[301]\x[323] and o\x[308]");
    nqp::bindattr_s($distinct, $class, '$!tail', 'tail');
    nqp::push(@objects, $distinct);
    @objects
}

sub write_all() {
    for (1, 2, 4, 8, 16, 32, 64) -> $bits {
        write_case("int.i$bits", { int_objects(int_type($bits, 0)) });
        write_case("int.u$bits", { int_objects(int_type($bits, 1)) });
    }
    write_case('int.unsigned2', { int_objects(int_type(16, 2)) });
    write_case('int.unsigned256', { int_objects(int_type(16, 256)) });
    write_case('int.narrowed65544', { int_objects(int_type(65544, 0)) });
    write_case('num.n32', { num_objects(num_type(32)) });
    write_case('num.n64', { num_objects(num_type(64)) });
    write_case('str.own', { str_objects(nqp::newtype(nqp::null(), 'P6str')) });
    write_case('nqp.types', {
        nqp::list(nqp::box_i(-129, int), nqp::box_i(5, int), nqp::box_i($pattern, int),
            nqp::box_n(0.1e0, num), nqp::box_n(num_of_bits(0x7FF8000000000123), num),
            nqp::box_s('short', str), nqp::box_s($long_string, str), nqp::box_s(nqp::null_s(), str))
    });
    write_case('boot.list', {
        my @boxes := nqp::list();
        for (-2, -1, 0, 5, 14, 15, 16, 255, -129) -> $value { nqp::push(@boxes, nqp::box_i($value, nqp::bootint())) }
        nqp::push(@boxes, nqp::box_i($pattern, nqp::bootint()));
        nqp::push(@boxes, nqp::box_i(nqp::bitshiftl_i(1, 63), nqp::bootint()));
        my int $index := 0;
        while $index < nqp::elems(@num_bits) {
            nqp::push(@boxes, nqp::box_n(num_of_bits(nqp::atpos_i(@num_bits, $index)), nqp::bootnum()));
            $index++;
        }
        $index := 0;
        while $index < nqp::elems(@str_values) {
            nqp::push(@boxes, nqp::box_s(nqp::atpos_s(@str_values, $index), nqp::bootstr()));
            $index++;
        }
        nqp::push(@boxes, nqp::null());
        nqp::list(@boxes)
    });
    write_case('opaque.natives', { opaque_objects() });
    # Types a failed compose left behind. P6num's deserializer accepts the
    # integer widths; the others are the two throws of the deserializers.
    write_case('num.failed16', { num_objects(failed_num_type(32, 16)) });
    write_case('num.failed8', { num_objects(failed_num_type(64, 8)) });
    write_case('num.failed1', { num_objects(failed_num_type(32, 1)) });
    write_case('num.failed2', { num_objects(failed_num_type(32, 2)) });
    write_case('num.failed4', { num_objects(failed_num_type(64, 4)) });
    write_case('int.failed3', { int_objects(failed_int_type(16, 3)) });
    write_case('int.failed0', { int_objects(failed_int_type(16, 0)) });
    write_case('int.failed128', { int_objects(failed_int_type(32, 128)) });
    write_case('num.failed3', { num_objects(failed_num_type(32, 3)) });
    write_case('num.failed0', { num_objects(failed_num_type(32, 0)) });
    write_case('num.failed128', { num_objects(failed_num_type(32, 128)) });
    # After the throws a context still deserializes.
    write_case('int.after.failures', { int_objects(int_type(32, 1)) });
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
            say("$case.read: " ~ (nqp::eqat($hex, 'DIED', 0) ?? 'DIED no blob' !! read_case('P6_SERIAL_' ~ $case ~ '_IN', $hex, string_heap_from($value))));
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
        else { nqp::die("p6-serial.nqp: unknown argument $argument (usage: p6-serial.nqp [--read=FILE])") }
    }
    if $file_to_read eq '' { write_all() } else { read_all($file_to_read) }
}
