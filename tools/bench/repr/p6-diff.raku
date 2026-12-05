# The P6 family differential program, Raku half (spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7 item 2).
#
# Reaches what the nqp programs (p6int-diff.nqp, p6num-diff.nqp,
# p6str-diff.nqp) cannot: the native types as Rakudo composes them (int8 to
# uint64, num32, num64, str, and NativeCall's types with C type codes) with
# their storage spec and their size for NativeCall; members of every native
# type in a CStruct class, where the box functions read and write a C struct
# and not an object's body; native references to attributes of every native
# type in an ordinary class (nqp::getattrref_i, _u, _n and _s), written and
# read through; the atomic operations on an integer attribute; Rakudo's
# Num and Str, whose boxed value is a P6num and a P6str inside a P6opaque
# object; and a P6int object as a variadic argument of a native call (the
# one caller of MVMP6int_is_unsigned). Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# A num is printed as the sixteen hex digits of its 64 bits. Nothing in the
# output varies from run to run. tools/bench/repr/diff.sh --programs=p6 runs
# it on two builds and compares the output byte for byte.
#
# Run: RAKUDO_NO_PRECOMPILATION=1 <rakudo>/rakudo-m -I<rakudo>/lib tools/bench/repr/p6-diff.raku
# (-I because the in-tree rakudo-m finds NativeCall only there.)

use nqp;
use NativeCall;

sub t(Str $name, &code) {
    my $result;
    try {
        # A Failure is an exception not yet thrown: print it as one, and mark
        # it handled so that no warning is left for its DESTROY.
        my \value = code();
        if value ~~ Failure { value.so; $result = 'DIED ' ~ value.exception.message } else { $result = value }
        CATCH { default { $result = 'DIED ' ~ .message } }
    }
    $result = '<undefined>' without $result;
    say "$name: " ~ $result.Str.subst("\n", ' | ', :g);
}

# A num as the hex digits of its 64 bits.
my $scratch_bytes := buf8.allocate(8);
sub hex_of_num(num $value) {
    $scratch_bytes.write-num64(0, $value, LittleEndian);
    $scratch_bytes.read-uint64(0, LittleEndian).fmt('%016x')
}
sub num_of_bits(Int $bits) {
    $scratch_bytes.write-uint64(0, $bits, LittleEndian);
    $scratch_bytes.read-num64(0, LittleEndian)
}
sub show_str($value) { nqp::isnull_s(nqp::unbox_s($value // '')) ?? '<null>' !! $value.defined ?? "'$value'" !! '<undefined>' }

# ----------------------------------------------------------- the types

sub spec_of(Mu \type_in_container) {
    my \type = nqp::decont(type_in_container);
    'repr=' ~ nqp::reprname(type) ~ ' prim=' ~ nqp::objprimspec(type) ~ ' bits=' ~ nqp::objprimbits(type) ~ ' unsigned=' ~ nqp::objprimunsigned(type)
}
my @native_types =
    'int8', int8, 'int16', int16, 'int32', int32, 'int64', int64, 'int', int,
    'uint8', uint8, 'uint16', uint16, 'uint32', uint32, 'uint64', uint64, 'uint', uint,
    'byte', byte, 'atomicint', atomicint,
    'num32', num32, 'num64', num64, 'num', num, 'str', str,
    'long', long, 'ulong', ulong, 'longlong', longlong, 'ulonglong', ulonglong,
    'size_t', size_t, 'ssize_t', ssize_t, 'bool', bool,
    'Int', Int, 'Num', Num, 'Str', Str, 'Pointer', Pointer;
for @native_types -> $type_name, Mu \type {
    t "type.$type_name.spec", { spec_of(type) };
    t "type.$type_name.nativesizeof", { nativesizeof(type) };
}

# ------------------------------------------------- members of a CStruct

# Every native member kind, in an order that puts padding between them, and
# a byte on each side of each so that a write of the wrong width shows.
class Members is repr('CStruct') {
    has int8   $.guard_0;
    has int64  $.i64;
    has uint8  $.guard_1;
    has int16  $.i16;
    has uint8  $.guard_2;
    has uint32 $.u32;
    has int8   $.i8;
    has uint8  $.guard_3;
    has uint16 $.u16;
    has uint8  $.u8;
    has uint8  $.guard_4;
    has int32  $.i32;
    has uint8  $.guard_5;
    has uint64 $.u64;
    has uint8  $.guard_6;
    has num32  $.n32;
    has uint8  $.guard_7;
    has num64  $.n64;
    has uint8  $.guard_8;
    has Str    $.text;
    has uint8  $.guard_9;

    method set_guards() {
        $!guard_0 = -91; $!guard_1 = 0xA1; $!guard_2 = 0xA2; $!guard_3 = 0xA3; $!guard_4 = 0xA4;
        $!guard_5 = 0xA5; $!guard_6 = 0xA6; $!guard_7 = 0xA7; $!guard_8 = 0xA8; $!guard_9 = 0xA9;
    }
    method set_text(Str $value) { $!text := $value }
    method show() {
        "guards=[$!guard_0 $!guard_1 $!guard_2 $!guard_3 $!guard_4 $!guard_5 $!guard_6 $!guard_7 $!guard_8 $!guard_9]"
            ~ " i8=$!i8 i16=$!i16 i32=$!i32 i64=$!i64 u8=$!u8 u16=$!u16 u32=$!u32 u64=$!u64"
            ~ ' n32=' ~ hex_of_num($!n32) ~ ' n64=' ~ hex_of_num($!n64) ~ ' text=' ~ show_str($!text)
    }
}
my @int_members = <i8 i16 i32 i64 u8 u16 u32 u64>;
my @int_values = 0, 1, -1, 127, 128, 255, 256, -128, -129, 32767, 32768, 65535, 65536, -32768, -32769,
    2147483647, 2147483648, 4294967295, 4294967296, -2147483648, -2147483649,
    0x0123456789ABCDEF, 9223372036854775807, -9223372036854775808;
my @unsigned_only_values = 9223372036854775808, 18446744073709551615;
sub value_name(Int $value) { $value < 0 ?? 'm' ~ $value.abs !! ~$value }

t 'cstruct.sizeof', { nativesizeof(Members) };
# Bound, not assigned: the nqp operations below take the object itself.
my $members := Members.new;
t 'cstruct.fresh', { $members.show };
t 'cstruct.guards', { $members.set_guards; $members.show };
t 'cstruct.new.with.values', {
    my $made := Members.new(i8 => -8, i16 => -16, i32 => -32, i64 => -64, u8 => 208, u16 => 65520, u32 => 4294967264,
        u64 => 18446744073709551552, n32 => 0.1e0, n64 => 0.1e0);
    $made.show
};
# Each integer member bound to each value with the signed and with the
# unsigned bind, and read back both ways; the whole struct is shown, so a
# neighbour that changes shows.
for @int_members -> $member {
    my str $attribute_name = '$!' ~ $member;
    for @int_values -> $value {
        t "cstruct.$member." ~ value_name($value) ~ '.bindattr_i', {
            nqp::bindattr_i($members, Members, $attribute_name, $value);
            'getattr_i=' ~ nqp::getattr_i($members, Members, $attribute_name)
                ~ ' getattr_u=' ~ nqp::getattr_u($members, Members, $attribute_name) ~ ' ' ~ $members.show
        };
    }
    for flat @int_values.grep(* >= 0), @unsigned_only_values -> $value {
        t "cstruct.$member." ~ value_name($value) ~ '.bindattr_u', {
            nqp::bindattr_u($members, Members, $attribute_name, $value);
            'getattr_i=' ~ nqp::getattr_i($members, Members, $attribute_name)
                ~ ' getattr_u=' ~ nqp::getattr_u($members, Members, $attribute_name) ~ ' ' ~ $members.show
        };
    }
}
my @num_values =
    'zero', 0e0, 'minus.zero', -0e0, 'one', 1e0, 'tenth', 0.1e0, 'third', 1e0 / 3e0,
    'n32max', num_of_bits(0x47EFFFFFE0000000), 'n32max.rounds.to.inf', num_of_bits(0x47EFFFFFF0000000),
    'ten.to.39', 1e39, 'n32min.half', num_of_bits(0x3690000000000000), 'two.to.24.plus.1', 16777217e0,
    'n64max', num_of_bits(0x7FEFFFFFFFFFFFFF), 'n64min', num_of_bits(1),
    'inf', Inf, 'minus.inf', -Inf, 'nan', NaN, 'nan.payload', num_of_bits(0x7FF8000000000123),
    'pattern', num_of_bits(0x0123456789ABCDEF);
for <n32 n64> -> $member {
    my str $attribute_name = '$!' ~ $member;
    for @num_values -> $value_name, $value {
        t "cstruct.$member.$value_name", {
            nqp::bindattr_n($members, Members, $attribute_name, $value);
            'getattr_n=' ~ hex_of_num(nqp::getattr_n($members, Members, $attribute_name)) ~ ' ' ~ $members.show
        };
    }
}
for 'empty', '', 'short', 'short', 'combining', "e\x[301]\x[323] and o\x[308]", 'long', 'abcdefghij' x 300, 'undefined', Str -> $value_name, $value {
    t "cstruct.text.$value_name", {
        $members.set_text($value);
        my $read = $members.text;
        ($read.defined ?? 'chars=' ~ $read.chars ~ ' sha1=' ~ nqp::sha1($read) !! '<undefined>') ~ ' ' ~ $members.show.substr(0, 60)
    };
}
# The accessors and what a member of the wrong kind says.
t 'cstruct.accessors', {
    $members.set_text('text');
    join ' ', $members.i8, $members.i16, $members.i32, $members.i64, $members.u8, $members.u16, $members.u32, $members.u64,
        hex_of_num($members.n32), hex_of_num($members.n64), $members.text
};
t 'cstruct.kind.getattr_n.of.int', { nqp::getattr_n($members, Members, '$!i8') };
t 'cstruct.kind.getattr_s.of.int', { nqp::getattr_s($members, Members, '$!i8') };
t 'cstruct.kind.bindattr_n.of.int', { nqp::bindattr_n($members, Members, '$!i8', 1e0); 'bound' };
t 'cstruct.kind.getattr_i.of.num', { nqp::getattr_i($members, Members, '$!n32') };
t 'cstruct.kind.bindattr_i.of.num', { nqp::bindattr_i($members, Members, '$!n32', 1); 'bound' };
t 'cstruct.kind.bindattr_s.of.num', { nqp::bindattr_s($members, Members, '$!n32', 'text'); 'bound' };
t 'cstruct.clone', { $members.clone.show };

# Members whose types carry a C type code.
class CodedMembers is repr('CStruct') {
    has bool      $.flag is rw;
    has long      $.long_value is rw;
    has uint8     $.guard_1 is rw;
    has ulong     $.ulong_value is rw;
    has longlong  $.longlong_value is rw;
    has ulonglong $.ulonglong_value is rw;
    has size_t    $.size_value is rw;
    has ssize_t   $.ssize_value is rw;
    has uint8     $.guard_2 is rw;
    method show() {
        "flag=$!flag long=$!long_value guard_1=$!guard_1 ulong=$!ulong_value longlong=$!longlong_value"
            ~ " ulonglong=$!ulonglong_value size=$!size_value ssize=$!ssize_value guard_2=$!guard_2"
    }
}
t 'cstruct.coded.sizeof', { nativesizeof(CodedMembers) };
t 'cstruct.coded.fresh', { CodedMembers.new.show };
t 'cstruct.coded.minus.one', {
    my $coded := CodedMembers.new(guard_1 => 0xA1, guard_2 => 0xA2);
    $coded.flag = -1; $coded.long_value = -1; $coded.longlong_value = -1; $coded.ssize_value = -1;
    $coded.ulong_value = 18446744073709551615; $coded.ulonglong_value = 18446744073709551615; $coded.size_value = 18446744073709551615;
    $coded.show
};
t 'cstruct.coded.values', {
    my $coded := CodedMembers.new(guard_1 => 0xA1, guard_2 => 0xA2);
    $coded.flag = 256; $coded.long_value = 0x0123456789ABCDEF; $coded.longlong_value = -9223372036854775808; $coded.ssize_value = 2147483648;
    $coded.ulong_value = 9223372036854775808; $coded.ulonglong_value = 4294967296; $coded.size_value = 65536;
    $coded.show
};

# ------------------------- native references to attributes of an object

class Natives {
    has int8   $.i8 is rw;
    has str    $.text is rw;
    has int16  $.i16 is rw;
    has num32  $.n32 is rw;
    has int32  $.i32 is rw;
    has        $.object is rw;
    has int64  $.i64 is rw;
    has uint8  $.u8 is rw;
    has num64  $.n64 is rw;
    has uint16 $.u16 is rw;
    has uint32 $.u32 is rw;
    has uint64 $.u64 is rw;
    has atomicint $.counter is rw;
    method show() {
        "i8=$!i8 i16=$!i16 i32=$!i32 i64=$!i64 u8=$!u8 u16=$!u16 u32=$!u32 u64=$!u64 counter=$!counter"
            ~ ' n32=' ~ hex_of_num($!n32) ~ ' n64=' ~ hex_of_num($!n64)
            ~ ' text=' ~ (nqp::isnull_s($!text) ?? '<null>' !! "'$!text'") ~ ' object=' ~ ($!object // '<undefined>')
    }
}
my $natives := Natives.new;
t 'ref.fresh', { $natives.show };
t 'ref.new.with.values', {
    Natives.new(i8 => 200, i16 => 40000, i32 => 3000000000, i64 => -64, u8 => 300, u16 => 70000, u32 => 5000000000,
        u64 => 18446744073709551552, n32 => 0.1e0, n64 => 0.1e0, text => 'made', object => 'object', counter => 7).show
};
# The attribute's name is written out in each of these: with a name that is
# not a literal, nqp compiles getattrref_u to the signed operation
# (getattrsref_i), and the reference is then a signed one (the case
# ref.u8.variable.name below shows it).
my %signed_reference_makers =
    i8  => { nqp::getattrref_i($natives, Natives, '$!i8') },  i16 => { nqp::getattrref_i($natives, Natives, '$!i16') },
    i32 => { nqp::getattrref_i($natives, Natives, '$!i32') }, i64 => { nqp::getattrref_i($natives, Natives, '$!i64') },
    u8  => { nqp::getattrref_i($natives, Natives, '$!u8') },  u16 => { nqp::getattrref_i($natives, Natives, '$!u16') },
    u32 => { nqp::getattrref_i($natives, Natives, '$!u32') }, u64 => { nqp::getattrref_i($natives, Natives, '$!u64') };
my %unsigned_reference_makers =
    i8  => { nqp::getattrref_u($natives, Natives, '$!i8') },  i16 => { nqp::getattrref_u($natives, Natives, '$!i16') },
    i32 => { nqp::getattrref_u($natives, Natives, '$!i32') }, i64 => { nqp::getattrref_u($natives, Natives, '$!i64') },
    u8  => { nqp::getattrref_u($natives, Natives, '$!u8') },  u16 => { nqp::getattrref_u($natives, Natives, '$!u16') },
    u32 => { nqp::getattrref_u($natives, Natives, '$!u32') }, u64 => { nqp::getattrref_u($natives, Natives, '$!u64') };
for @int_members -> $member {
    my $signed_reference := %signed_reference_makers{$member}();
    my $unsigned_reference := %unsigned_reference_makers{$member}();
    t "ref.$member.kind", {
        'signed iscont_i=' ~ nqp::iscont_i($signed_reference) ~ ' iscont_u=' ~ nqp::iscont_u($signed_reference)
            ~ ' unsigned iscont_i=' ~ nqp::iscont_i($unsigned_reference) ~ ' iscont_u=' ~ nqp::iscont_u($unsigned_reference)
    };
    for @int_values -> $value {
        t "ref.$member." ~ value_name($value) ~ '.assign_i', {
            nqp::assign_i($signed_reference, $value);
            'decont_i=' ~ nqp::decont_i($signed_reference) ~ ' decont_u=' ~ nqp::decont_u($unsigned_reference) ~ ' ' ~ $natives.show
        };
    }
    for flat @int_values.grep(* >= 0), @unsigned_only_values -> $value {
        t "ref.$member." ~ value_name($value) ~ '.assign_u', {
            nqp::assign_u($unsigned_reference, $value);
            'decont_i=' ~ nqp::decont_i($signed_reference) ~ ' decont_u=' ~ nqp::decont_u($unsigned_reference) ~ ' ' ~ $natives.show
        };
    }
    # A reference of one signedness used with the operations of the other.
    t "ref.$member.crossed", {
        my @results;
        for { nqp::assign_u($signed_reference, 200); 'assigned' }, { nqp::decont_u($signed_reference) },
            { nqp::assign_i($unsigned_reference, -3); 'assigned' }, { nqp::decont_i($unsigned_reference) } -> &operation {
            @results.push: (try operation()) // 'DIED ' ~ $!.message;
        }
        @results.join(' / ') ~ ' ' ~ $natives.show
    };
    # The accessor is a native reference too: an assignment through it, and
    # an increment across the member's top value.
    t "ref.$member.accessor", {
        $natives."$member"() = 127;
        $natives."$member"()++;
        my $after_one = $natives."$member"();
        $natives."$member"() = -1;
        $natives."$member"()++;
        "$after_one then " ~ $natives."$member"() ~ ' ' ~ $natives.show
    };
}
t 'ref.u8.variable.name', {
    my str $attribute_name = '$!u8';
    my $reference := nqp::getattrref_u($natives, Natives, $attribute_name);
    'iscont_i=' ~ nqp::iscont_i($reference) ~ ' iscont_u=' ~ nqp::iscont_u($reference)
};
for <n32 n64> -> $member {
    my str $attribute_name = '$!' ~ $member;
    my $num_reference := nqp::getattrref_n($natives, Natives, $attribute_name);
    t "ref.$member.kind", { 'iscont_n=' ~ nqp::iscont_n($num_reference) ~ ' iscont_i=' ~ nqp::iscont_i($num_reference) };
    for @num_values -> $value_name, $value {
        t "ref.$member.$value_name", {
            nqp::assign_n($num_reference, $value);
            'decont_n=' ~ hex_of_num(nqp::decont_n($num_reference)) ~ ' ' ~ $natives.show
        };
    }
    t "ref.$member.accessor", { $natives."$member"() = 0.1e0; hex_of_num($natives."$member"()) };
}
{
    my $str_reference := nqp::getattrref_s($natives, Natives, '$!text');
    t 'ref.text.kind', { 'iscont_s=' ~ nqp::iscont_s($str_reference) ~ ' iscont_n=' ~ nqp::iscont_n($str_reference) };
    t 'ref.text.fresh', { nqp::isnull_s(nqp::decont_s($str_reference)) ?? '<null>' !! nqp::decont_s($str_reference) };
    for 'empty', '', 'short', 'short', 'combining', "e\x[301]\x[323] and o\x[308]", 'long', 'abcdefghij' x 300 -> $value_name, $value {
        t "ref.text.$value_name", {
            nqp::assign_s($str_reference, $value);
            my str $read = nqp::decont_s($str_reference);
            'chars=' ~ nqp::chars($read) ~ ' sha1=' ~ nqp::sha1($read) ~ ' same=' ~ ($natives.text eq $value)
        };
    }
    t 'ref.text.accessor', { $natives.text = 'through the accessor'; $natives.text ~ ' ' ~ $natives.show };
}
# A reference of one kind to an attribute of another.
t 'ref.kind.getattrref_n.of.int', { my $reference := nqp::getattrref_n($natives, Natives, '$!i8'); nqp::decont_n($reference) };
t 'ref.kind.getattrref_i.of.num', { my $reference := nqp::getattrref_i($natives, Natives, '$!n32'); nqp::decont_i($reference) };
t 'ref.kind.getattrref_s.of.int', { my $reference := nqp::getattrref_s($natives, Natives, '$!i8'); nqp::decont_s($reference) };
t 'ref.kind.getattrref_i.of.str', { my $reference := nqp::getattrref_i($natives, Natives, '$!text'); nqp::decont_i($reference) };
t 'ref.kind.assign_n.to.int', { my $reference := nqp::getattrref_n($natives, Natives, '$!i8'); nqp::assign_n($reference, 1.5e0); 'assigned' };
t 'ref.kind.assign_i.to.str', { my $reference := nqp::getattrref_i($natives, Natives, '$!text'); nqp::assign_i($reference, 1); 'assigned' };

# The atomic operations: on the 64-bit attribute they work, on a narrower
# one the object refuses (it reads the attribute type's width to decide).
t 'atomic.counter', {
    my $object := Natives.new;
    my @seen;
    $object.counter ⚛= 40;
    @seen.push: ⚛$object.counter;
    @seen.push: $object.counter⚛++;
    @seen.push: ++⚛$object.counter;
    @seen.push: $object.counter ⚛+= 100;
    @seen.push: cas($object.counter, 142, -5);
    @seen.push: cas($object.counter, 142, -6);
    @seen.push: ⚛$object.counter;
    @seen.join(' ')
};
for <i8 i16 i32 i64 u8 u16 u32 u64> -> $member {
    my str $attribute_name = '$!' ~ $member;
    t "atomic.$member.load", {
        my $object := Natives.new;
        my $reference := nqp::getattrref_i($object, Natives, $attribute_name);
        nqp::assign_i($reference, 5);
        nqp::atomicload_i($reference)
    };
    t "atomic.$member.store.inc.cas", {
        my $object := Natives.new;
        my $reference := nqp::getattrref_i($object, Natives, $attribute_name);
        nqp::atomicstore_i($reference, 300);
        my $after_inc = nqp::atomicinc_i($reference);
        my $seen_by_cas = nqp::cas_i($reference, 301, -2);
        "$after_inc $seen_by_cas " ~ nqp::atomicload_i($reference) ~ ' ' ~ $object.show
    };
}

# ------------------------------------------- Rakudo's Num and Str boxes

# A Num is a P6opaque object whose one attribute is a 64-bit P6num; a Str
# the same with a P6str. Boxing and unboxing them goes through the object
# to the box functions of P6num and P6str.
class MyNum is Num { }
class MyStr is Str { }
t 'box.Num.spec', { spec_of(Num) ~ ' ' ~ spec_of(MyNum) };
t 'box.Str.spec', { spec_of(Str) ~ ' ' ~ spec_of(MyStr) };
for @num_values -> $value_name, $value {
    t "box.Num.$value_name", {
        my $box := nqp::box_n($value, Num);
        my $sub_box := nqp::box_n($value, MyNum);
        $box.^name ~ ' ' ~ hex_of_num(nqp::unbox_n($box)) ~ ' ' ~ $sub_box.^name ~ ' ' ~ hex_of_num(nqp::unbox_n($sub_box))
            ~ ' isnum=' ~ nqp::isnum($box) ~ ' clone=' ~ hex_of_num(nqp::unbox_n(nqp::clone($box)))
    };
}
for 'empty', '', 'short', 'short', 'combining', "e\x[301]\x[323] and o\x[308]", 'long', 'abcdefghij' x 300 -> $value_name, $value {
    t "box.Str.$value_name", {
        my $box := nqp::box_s($value, Str);
        my $sub_box := nqp::box_s($value, MyStr);
        my str $read = nqp::unbox_s($box);
        $box.^name ~ ' chars=' ~ nqp::chars($read) ~ ' sha1=' ~ nqp::sha1($read) ~ ' ' ~ $sub_box.^name ~ ' same=' ~ (nqp::unbox_s($sub_box) eq $value)
            ~ ' isstr=' ~ nqp::isstr($box) ~ ' clone.same=' ~ (nqp::unbox_s(nqp::clone($box)) eq $value)
    };
}
t 'box.Num.typeobject', { nqp::unbox_n(Num) };
t 'box.Str.typeobject', { nqp::unbox_s(Str) };
t 'box.Num.unbox_i', { nqp::unbox_i(1.5e0) };
t 'box.Str.unbox_n', { nqp::unbox_n('text') };
t 'box.Num.box_s', { nqp::box_s('text', Num); 'boxed' };
t 'box.Str.box_n', { nqp::box_n(1.5e0, Str); 'boxed' };

# ------------------------------- a native call's variadic arguments

# MVMP6int_is_unsigned has one caller: a native call with an object of the
# P6int REPR in a variadic position (determine_type_from_arg in MoarVM's
# src/core/nativecall.c) asks it whether to pass an unsigned long or a long.
# Rakudo unboxes a variadic argument whose type is an Int before the call,
# and every native integer type of the core is one, so the object only
# arrives for a P6int type that is not an Int. Two such types, 8 bits wide,
# are made here, and the C library's snprintf prints what it was passed.
# The function's answer does not show in what is printed: MoarVM reads the
# box with the signed getter for an unsigned long as for a long
# (MVM_nativecall_unmarshal_ulong) and passes both the same way, so a box of
# 255 arrives as -1 from either type. The cases show that the call is made
# with such an object and what arrives; a REPR whose function cannot be
# called shows here, one that answers wrongly does not (the answer is held
# by the test of MVMP6int_is_unsigned in src/zig/6model/test/p6int_test.zig).
my native OwnUnsigned8 is repr('P6int') is Any is nativesize(8) is unsigned { }
my native OwnSigned8 is repr('P6int') is Any is nativesize(8) { }
sub snprintf(CArray[uint8], size_t, Str, **@variadic) returns int32 is native { * }
sub formatted(Str $format, Mu \argument) {
    my $buffer := CArray[uint8].allocate(64);
    my int $length = snprintf($buffer, 64, $format, argument);
    "length=$length text=" ~ (^$length).map({ $buffer[$_].chr }).join
}
sub unsigned_box(Int $value, Mu \type) { my uint $unsigned_value = $value; nqp::box_u($unsigned_value, type) }
t 'native.variadic.spec', { spec_of(OwnUnsigned8) ~ ' ' ~ spec_of(OwnSigned8) };
for 'unsigned8', OwnUnsigned8, 'signed8', OwnSigned8 -> $type_name, Mu \type {
    for 0, 1, 127, 128, 255 -> $value {
        t "native.variadic.$type_name.$value.ld", { formatted('%ld', unsigned_box($value, type)) };
        t "native.variadic.$type_name.$value.lu", { formatted('%lu', unsigned_box($value, type)) };
    }
}
# The same call with arguments Rakudo unboxes itself (an Int, a native
# variable): MoarVM is then given an integer, not a P6int object.
t 'native.variadic.Int', { formatted('%ld', -1) ~ ' ' ~ formatted('%ld', 255) };
t 'native.variadic.uint8.variable', { my uint8 $byte = 255; formatted('%ld', $byte) };

# ------------------------------------------------------------ the loops

# Long enough to be specialised and compiled: each integer member of the
# struct and each attribute of the object written and read 120,000 times,
# the object's through native references.
my int $loop_count = 120000;
sub member_loop(Members $struct, str $attribute_name) {
    my int $sum = 0;
    my int $xor_fold = 0;
    my int $index = 0;
    while $index < $loop_count {
        nqp::bindattr_i($struct, Members, $attribute_name, nqp::bitxor_i(nqp::mul_i($index, 0x1E3779B97F4A7C15), $index));
        my int $read = nqp::getattr_i($struct, Members, $attribute_name);
        $sum = $sum + nqp::bitand_i($read, 0xFFFFFFFF);
        $xor_fold = nqp::bitxor_i($xor_fold, $read);
        $index = $index + 1;
    }
    "sum=$sum xor=$xor_fold"
}
for @int_members -> $member {
    t "loop.cstruct.$member", { member_loop($members, '$!' ~ $member) ~ ' ' ~ $members.show.substr(0, 70) };
}
t 'loop.cstruct.nums', {
    my int $index = 0;
    my int $sum = 0;
    while $index < $loop_count {
        my num $value = $index * 0.37e0;
        nqp::bindattr_n($members, Members, '$!n32', $value);
        nqp::bindattr_n($members, Members, '$!n64', $value);
        $sum = $sum + nqp::fromnum_I(nqp::getattr_n($members, Members, '$!n32') * 1024e0, Int)
            + nqp::fromnum_I(nqp::getattr_n($members, Members, '$!n64') * 1024e0, Int);
        $index = $index + 1;
    }
    "sum=$sum " ~ hex_of_num($members.n32) ~ ' ' ~ hex_of_num($members.n64)
};
# The parameter is raw: an ordinary one would take the value out of the reference.
sub reference_loop(\reference) {
    my int $sum = 0;
    my int $xor_fold = 0;
    my int $index = 0;
    while $index < $loop_count {
        nqp::assign_i(reference, nqp::bitxor_i(nqp::mul_i($index, 0x1E3779B97F4A7C15), $index));
        my int $read = nqp::decont_i(reference);
        $sum = $sum + nqp::bitand_i($read, 0xFFFFFFFF);
        $xor_fold = nqp::bitxor_i($xor_fold, $read);
        $index = $index + 1;
    }
    "sum=$sum xor=$xor_fold"
}
sub unsigned_reference_loop(\reference) {
    my int $sum = 0;
    my int $xor_fold = 0;
    my int $index = 0;
    while $index < $loop_count {
        nqp::assign_u(reference, nqp::bitxor_i(nqp::mul_i($index, 0x1E3779B97F4A7C15), $index));
        my int $read = nqp::decont_u(reference);
        $sum = $sum + nqp::bitand_i($read, 0xFFFFFFFF);
        $xor_fold = nqp::bitxor_i($xor_fold, $read);
        $index = $index + 1;
    }
    "sum=$sum xor=$xor_fold"
}
for @int_members -> $member {
    t "loop.ref.$member", { reference_loop(%signed_reference_makers{$member}()) ~ ' ' ~ $natives.show };
    t "loop.ref.$member.unsigned", { unsigned_reference_loop(%unsigned_reference_makers{$member}()) ~ ' ' ~ $natives.show };
}
t 'loop.accessors', {
    my $object := Natives.new;
    my int $index = 0;
    my num $num_sum = 0e0;
    while $index < $loop_count {
        $object.i8 = $index; $object.u8 = $index; $object.i16 = $index; $object.u16 = $index;
        $object.i32 = $index * 65537; $object.u32 = $index * 65537; $object.i64 = $index * 4294967311; $object.u64 = $index * 4294967311;
        $object.n32 = $index * 0.37e0; $object.n64 = $index * 0.37e0;
        $object.text = 'text ' ~ $index if $index %% 1000;
        $object.counter = $object.i8 + $object.u8 + $object.i16 + $object.u16 + $object.i32 + $object.u32 + $object.counter;
        $num_sum = $num_sum + $object.n32 + $object.n64;
        $index = $index + 1;
    }
    $object.show ~ ' num_sum=' ~ hex_of_num($num_sum)
};
t 'loop.Num.Str.boxes', {
    my int $index = 0;
    my num $num_sum = 0e0;
    my int $length_sum = 0;
    while $index < $loop_count {
        my $num_box := nqp::box_n($index * 0.37e0, Num);
        my $str_box := nqp::box_s($index %% 3 ?? 'three' !! 'other text', Str);
        $num_sum = $num_sum + nqp::unbox_n($num_box);
        $length_sum = $length_sum + nqp::chars(nqp::unbox_s($str_box));
        $index = $index + 1;
    }
    hex_of_num($num_sum) ~ ' ' ~ $length_sum
};

say 'done: p6-raku';
