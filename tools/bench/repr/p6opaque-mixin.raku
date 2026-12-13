# The P6opaque mixin differential program, Raku half (spec
# traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md, section 2).
#
# Reaches what the nqp programs cannot: Rakudo's mixins. `does` reblesses an
# object to a mixin type that Rakudo's meta-object composes (change_type in
# src/6model/reprs/P6opaque.c replaces the body when the size grows), `but`
# clones and reblesses; here an object with attributes of every kind (an
# object, int8, int, uint16, uint, num32, num, str and an Int) takes eight
# roles one after another, each with attributes of its own, with a
# collection between each (spec Review Focus 3), and every attribute is
# read after each, also in a loop the specialiser compiles; an Int, a Num
# and a Str take roles too (their box targets are then read through the
# replaced body: the big-integer ops of the Int in a hot loop, the Raku route
# of the interlude's M10); and the refusals of `does` that P6opaque raises.
# Then Rakudo's Int, Num and Str in loops that box and unbox, so that the
# P6opaque hook's box arms (sp_fastbox_bi, sp_fastbox_bi_ic, box_n and
# box_s into sp_fastcreate) and its unbox arms on a known value (constants)
# run where Rakudo's code runs them (the census of
# tools/bench/repr/spesh-census.py --ops=p6opaque lists what it did).
#
# Every output line is
#     <case name>: <result>
# and a caught exception prints
#     <case name>: DIED <message>
# A num is printed as the sixteen hex digits of its 64 bits. Nothing in the
# output varies from run to run: no addresses, no WHICH, no hash iteration
# order, no timings, and the names of the mixin types only as Rakudo makes
# them from the role names. Each line prints the same with the specialiser
# and without it. tools/bench/repr/diff.sh --programs=p6opaque runs it on two
# builds and compares the output byte for byte; the record of what the C
# REPR prints is traces/llm/bench/po-base.md.
#
# Run: RAKUDO_NO_PRECOMPILATION=1 <rakudo>/rakudo-m tools/bench/repr/p6opaque-mixin.raku

use nqp;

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

# ------------------------------------------------- an object takes roles

class Holder {
    has $.obj;
    has int8 $.i8;
    has int $.int;
    has uint16 $.u16;
    has uint $.uint;
    has num32 $.n32;
    has num $.num;
    has str $.str;
    has Int $.big;
    method text() {
        "obj={$!obj.raku} i8=$!i8 int=$!int u16=$!u16 uint=$!uint n32={hex_of_num($!n32)} num={hex_of_num($!num)} str={$!str.chars}:{$!str.substr(0, 12)} big=$!big"
    }
}
role R1 { has $.r1_obj = 'r1'; method r() { "r1_obj={$!r1_obj.raku}" } }
role R2 { has int $.r2_int = -2; method r() { "r2_int=$!r2_int " ~ (callsame() // '') } }
role R3 { has str $.r3_str = 'three'; method r() { "r3_str=$!r3_str " ~ (callsame() // '') } }
role R4 { has num $.r4_num = 4.25e0; method r() { "r4_num={hex_of_num($!r4_num)} " ~ (callsame() // '') } }
role R5 { has uint8 $.r5_u8 = 255; method r() { "r5_u8=$!r5_u8 " ~ (callsame() // '') } }
role R6 { has Int $.r6_big = 2 ** 70; method r() { "r6_big=$!r6_big " ~ (callsame() // '') } }
role R7 { has @.r7_list = 1, 2, 3; method r() { "r7_list={@!r7_list.join(',')} " ~ (callsame() // '') } }
role R8 { has %.r8_hash = a => 1; has int32 $.r8_i32 = -8; method r() { "r8_hash={%!r8_hash<a>} r8_i32=$!r8_i32 " ~ (callsame() // '') } }
my @roles = R1, R2, R3, R4, R5, R6, R7, R8;

my $holder = Holder.new(obj => [1, 2], i8 => -7, int => 0x0123456789ABCDEF, u16 => 65535, uint => 2 ** 64 - 1,
    n32 => 0.1e0, num => 0.1e0, str => 'held ' x 100, big => -2 ** 70);
t('holder.before', { $holder.text });
for @roles.kv -> $index, $role {
    t("holder.does.{$index + 1}", {
        $holder does $role;
        VM.request-garbage-collection;
        $holder.^name ~ ' ' ~ $holder.text ~ ' | ' ~ $holder.r
    });
}
t('holder.does.all', { @roles.map({ $holder ~~ $_ ?? 1 !! 0 }).join });
t('holder.after.collections', { VM.request-garbage-collection; VM.request-garbage-collection; $holder.text ~ ' | ' ~ $holder.r });
# The attributes of the replaced body in a loop.
sub holder_loop($object) {
    my int $sum = 0;
    my int $index = 0;
    while $index < 100000 {
        $sum = $sum + $object.int +& 0xFFFF + $object.i8 + $object.u16 + $object.r2_int + $object.r5_u8 + $object.r8_i32
            + $object.str.chars + $object.r3_str.chars + $object.obj.elems + $object.r7_list.elems;
        $index = $index + 1;
    }
    $sum
}
t('holder.loop', { holder_loop($holder) });
# Writing the attributes through the mixin type.
t('holder.write', {
    nqp::bindattr_i(nqp::decont($holder), Holder, '$!int', -1);
    nqp::bindattr_u(nqp::decont($holder), Holder, '$!uint', 5);
    nqp::bindattr_s(nqp::decont($holder), Holder, '$!str', 'rewritten');
    nqp::bindattr_n(nqp::decont($holder), Holder, '$!n32', 1.5e0);
    nqp::bindattr(nqp::decont($holder), Holder, '$!big', 2 ** 65);
    $holder.text
});
t('holder.clone', { my $copy = $holder.clone; $copy.text ~ ' | ' ~ $copy.r });
t('holder.does.again', { $holder does R1; $holder.r });

# `but` makes a mixed-in copy and leaves the object as it was.
t('but', {
    my $plain = Holder.new(int => 3, str => 'plain', big => 10);
    my $mixed = $plain but R4;
    $mixed.text ~ ' | ' ~ $mixed.r ~ ' | plain ' ~ $plain.text ~ ' ' ~ ($plain ~~ R4 ?? 'mixed' !! 'not mixed')
});
t('but.chain', {
    my $mixed = ((Holder.new(int => 9) but R2) but R3) but R6;
    VM.request-garbage-collection;
    $mixed.int ~ ' | ' ~ $mixed.r
});

# Rakudo's boxes take roles: their box target is then read through the
# replaced body.
role Tag { has $.tag = 'tagged'; has int $.weight = 3; }
t('int.does', {
    my $value = 2 ** 70 + 1;
    $value does Tag;
    VM.request-garbage-collection;
    "$value {$value + 1} {$value.so} {$value.tag} {$value.weight} {$value.^name}"
});
t('int.small.does', {
    my $value = 5;
    $value = $value + 0;
    $value does Tag;
    my int $native = $value;
    "$value $native {$value * 3} {$value.so} {$value.tag}"
});
# The big-integer ops of a reblessed Int in hot loops: bool_I, add_I, the
# unbox (the interlude's M10, through Rakudo's operators).
sub truth_loop($value) { my int $count = 0; my int $index = 0; while $index < 100000 { $count = $count + ($value ?? 1 !! 0); $index = $index + 1 }; $count }
sub add_loop($value) { my $sum = 0; my int $index = 0; while $index < 100000 { $sum = $value + $value; $index = $index + 1 }; $sum }
sub unbox_loop($value) { my int $sum = 0; my int $index = 0; while $index < 100000 { my int $native = $value; $sum = $sum + $native; $index = $index + 1 }; $sum }
t('int.does.zero.loops', {
    my $value = 0 + 0;
    $value does Tag;
    "truth {truth_loop($value)} add {add_loop($value)} unbox {unbox_loop($value)}"
});
t('int.does.seven.loops', {
    my $value = 3 + 4;
    $value does Tag;
    "truth {truth_loop($value)} add {add_loop($value)} unbox {unbox_loop($value)}"
});
t('int.does.big.loops', {
    my $value = 2 ** 80;
    $value does Tag;
    "truth {truth_loop($value)} add {add_loop($value)}"
});
t('num.does', {
    my $value = 2.5e0;
    $value does Tag;
    my num $native = $value;
    "{hex_of_num($native)} {hex_of_num($value * 2)} {$value.tag}"
});
t('str.does', {
    my $value = 'text';
    $value does Tag;
    my str $native = $value;
    "$native {$value.chars} {$value ~ '!'} {$value.tag}"
});

# The refusals: `does` on a type object, on an object whose REPR is not
# P6opaque (an Array's is, a Buf's is not), and a role whose attribute
# clashes.
role Clash { has $.obj; }
t('does.typeobject', { my $type = Holder; $type does R1; $type.^name });
t('does.buf', { my $buf = buf8.new(1, 2); $buf does Tag; $buf.tag });
t('does.array', { my @array = 1, 2; @array does Tag; @array.tag ~ ' ' ~ @array.elems });
t('does.clash', { my $object = Holder.new; $object does Clash; 'mixed' });
t('rebless.not.mixin', { my $object = Holder.new; nqp::rebless(nqp::decont($object), Int); 'reblessed' });
t('rebless.other.class', {
    my class Other { has $.x }
    my $object = Holder.new;
    nqp::rebless(nqp::decont($object), (Other but R1).WHAT);
    'reblessed'
});

# ---------------------------------------------- Rakudo's boxes in loops

# Box and unbox of Rakudo's Int, Num and Str, each in its own routine
# called from a loop: box_i into Int (one attribute, a P6bigint box target)
# becomes sp_fastbox_bi, or sp_fastbox_bi_ic with the language's int cache;
# box_n into Num and box_s into Str become sp_fastcreate and a bind; unbox of
# a constant becomes a constant. box_literal_int and box_literal_str box a
# known value with nqp's ops, which reaches the hook's two comments on it
# ("could have made literal", "would have known literal value").
constant KNOWN_INT = 1234567890123;
constant KNOWN_NUM = 2.5e0;
constant KNOWN_STR = 'known';
sub box_int(int $value) { my Int $boxed = $value; $boxed }
sub box_small() { my int $five = 5; my Int $boxed = $five; $boxed }
sub unbox_int(Int $boxed) { my int $value = $boxed; $value }
sub known_int() { my int $value = KNOWN_INT; $value }
sub box_num(num $value) { my Num $boxed = $value; $boxed }
sub unbox_num(Num $boxed) { my num $value = $boxed; $value }
sub known_num() { my num $value = KNOWN_NUM; $value }
sub box_str(str $value) { my Str $boxed = $value; $boxed }
sub unbox_str(Str $boxed) { my str $value = $boxed; $value }
sub known_str() { my str $value = KNOWN_STR; $value }
sub box_literal_int() { nqp::box_i(5, Int) }
sub box_literal_str() { nqp::box_s('known', Str) }
t('loop.int', {
    my int $sum = 0; my int $index = 0;
    while $index < 100000 {
        $sum = $sum + unbox_int(box_int($index * 7)) +& 0xFFFFF + box_small() + known_int() +& 0xFF + box_literal_int();
        $index = $index + 1;
    }
    $sum
});
t('loop.num', {
    my num $sum = 0e0; my int $index = 0;
    while $index < 100000 {
        $sum = $sum + unbox_num(box_num($index * 0.25e0)) + known_num();
        $index = $index + 1;
    }
    hex_of_num($sum)
});
t('loop.str', {
    my int $sum = 0; my int $index = 0;
    my str @texts = '', 'one', 'three', 'a longer text';
    while $index < 100000 {
        $sum = $sum + unbox_str(box_str(@texts[$index +& 3])).chars + known_str().chars + box_literal_str().chars;
        $index = $index + 1;
    }
    $sum
});

say 'done: p6opaque-mixin';
