# P6int, P6num and P6str throughput (plan
# traces/llm/plans/2026-12-04-zig-p6-family-reprs.md, Task 2 Step 8; spec
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 8.2).
#
# One line per kind, "<kind> <seconds>": wall time from nqp::time
# (nanoseconds) around the kind's loops only.
#
#   box_i, box_u       per iteration one box of each width (8, 16, 32, 64
#                      bits; signed types for box_i, unsigned for box_u),
#                      each kept in a list so that none is dead code
#   unbox_i, unbox_u   per iteration one unbox of a box of each width
#   box_n, unbox_n     the same over the two num widths (32, 64)
#   box_s, unbox_s     the same with two boxes of one P6str type
#   attr_<t>_bind      per iteration one bind of the attribute of that type
#   attr_<t>_read      per iteration one read of it
#                      for <t> in i8 i16 i32 i64 u8 u16 u32 u64 n32 n64 s, on
#                      one P6opaque object that has all eleven attributes
#
# A kind's iterations run in a routine of its own that is called once per
# 1,000 iterations with the types, boxes or object as arguments. That is
# for the run with the specialiser: a routine called many times is
# specialised on the types of its arguments, and then the operations in its
# loop are the specialised ones (a direct read for an unbox, the fast box for
# a 64-bit box, a direct write for most attributes) as in a hot routine of a
# real program; one long loop entered once is replaced on the stack, the
# argument types are not known in it and every operation stays the general
# one. Without the specialiser the call is one in a thousand iterations.
#
# Each kind checks a sum or the last value it wrote and dies if it is wrong,
# so a kind that measured nothing cannot pass. The boxes that are unboxed
# are made outside the routine that unboxes them, because the specialiser
# replaces an unbox of a box made in the same routine by the value that went
# in (and then nothing of the REPR runs).
#
# The iteration counts make each kind last between 1 and 3 seconds without
# the specialiser (MVM_SPESH_DISABLE=1) on the machine of the record
# traces/llm/bench/p6-bench-control.md. With the specialiser (run it with
# MVM_SPESH_BLOCKING=1, so that what runs specialised and compiled does not
# depend on thread timing) they last between a fifth and four fifths of
# that. Specialised is not always compiled: the spesh log of unbox_i says
# the JIT gives up on its routine because of the 8-bit read (sp_get_i8).
# A side is chosen with LD_LIBRARY_PATH=<prefix>/lib, as diff.sh does;
# traces/llm/bench/p6-bench-driver.sh runs the two sides interleaved and
# pinned to one CPU. One kind's seconds differ by 5 to 10 percent from run
# to run even so (the record says what was tried); the instruction count of
# a run does not.
#
# Usage: nqp-m p6-box-bench.nqp [KIND...]     (no KIND: all of them)

sub seconds_since(int $start_ns) {
    nqp::div_n(nqp::coerce_in(nqp::sub_i(nqp::time(), $start_ns)), 1000000000.0)
}
sub report(str $kind, $seconds) {
    say($kind ~ ' ' ~ nqp::sprintf('%.4f', [$seconds]));
}

sub int_type(int $bits, int $unsigned) {
    my $type := nqp::newtype(nqp::null(), 'P6int');
    my $integer_info := nqp::hash('bits', $bits);
    if $unsigned { $integer_info<unsigned> := 1 }
    nqp::composetype($type, nqp::hash('integer', $integer_info));
    $type
}
sub num_type(int $bits) {
    my $type := nqp::newtype(nqp::null(), 'P6num');
    nqp::composetype($type, nqp::hash('float', nqp::hash('bits', $bits)));
    $type
}

my int $chunk := 1000;

# ------------------------------------------------------------ box and unbox

sub box_i_chunk($type_8, $type_16, $type_32, $type_64, @kept, int $first, int $past_last) {
    my int $index := $first;
    while $index < $past_last {
        nqp::bindpos(@kept, 0, nqp::box_i($index, $type_8));
        nqp::bindpos(@kept, 1, nqp::box_i($index, $type_16));
        nqp::bindpos(@kept, 2, nqp::box_i($index, $type_32));
        nqp::bindpos(@kept, 3, nqp::box_i($index, $type_64));
        $index++;
    }
}
sub box_u_chunk($type_8, $type_16, $type_32, $type_64, @kept, int $first, int $past_last) {
    my int $index := $first;
    my uint $unsigned_value := 0;
    while $index < $past_last {
        $unsigned_value := $index;
        nqp::bindpos(@kept, 0, nqp::box_u($unsigned_value, $type_8));
        nqp::bindpos(@kept, 1, nqp::box_u($unsigned_value, $type_16));
        nqp::bindpos(@kept, 2, nqp::box_u($unsigned_value, $type_32));
        nqp::bindpos(@kept, 3, nqp::box_u($unsigned_value, $type_64));
        $index++;
    }
}
sub bench_box_i(int $count, int $unsigned) {
    my $type_8 := int_type(8, $unsigned);
    my $type_16 := int_type(16, $unsigned);
    my $type_32 := int_type(32, $unsigned);
    my $type_64 := int_type(64, $unsigned);
    my @kept := nqp::list(nqp::null(), nqp::null(), nqp::null(), nqp::null());
    my int $start_ns := nqp::time();
    my int $first := 0;
    if $unsigned {
        while $first < $count {
            box_u_chunk($type_8, $type_16, $type_32, $type_64, @kept, $first, $first + $chunk);
            $first := $first + $chunk;
        }
    }
    else {
        while $first < $count {
            box_i_chunk($type_8, $type_16, $type_32, $type_64, @kept, $first, $first + $chunk);
            $first := $first + $chunk;
        }
    }
    my $seconds := seconds_since($start_ns);
    my int $last := $count - 1;
    nqp::die("box: the 64-bit box holds " ~ nqp::unbox_i(nqp::atpos(@kept, 3)) ~ ", not $last")
        unless nqp::unbox_i(nqp::atpos(@kept, 3)) == $last;
    nqp::die("box: the 16-bit box holds " ~ nqp::unbox_u(nqp::atpos(@kept, 1)))
        unless nqp::unbox_u(nqp::atpos(@kept, 1)) == nqp::bitand_i($last, 0xFFFF);
    $seconds
}

sub unbox_i_chunk($box_8, $box_16, $box_32, $box_64, int $iterations) {
    my int $sum := 0;
    my int $index := 0;
    while $index < $iterations {
        $sum := $sum + nqp::unbox_i($box_8) + nqp::unbox_i($box_16) + nqp::unbox_i($box_32) + nqp::bitand_i(nqp::unbox_i($box_64), 0xFF);
        $index++;
    }
    $sum
}
sub unbox_u_chunk($box_8, $box_16, $box_32, $box_64, int $iterations) {
    my uint $sum := 0;
    my uint $low_byte := 0xFF;
    my int $index := 0;
    while $index < $iterations {
        $sum := $sum + nqp::unbox_u($box_8) + nqp::unbox_u($box_16) + nqp::unbox_u($box_32) + nqp::bitand_i(nqp::unbox_u($box_64), $low_byte);
        $index++;
    }
    my int $signed_sum := $sum;
    $signed_sum
}
sub bench_unbox_i(int $count, int $unsigned) {
    my $box_8 := nqp::box_i(0x71, int_type(8, $unsigned));
    my $box_16 := nqp::box_i(0x7002, int_type(16, $unsigned));
    my $box_32 := nqp::box_i(0x70000003, int_type(32, $unsigned));
    my $box_64 := nqp::box_i(0x7000000000000004, int_type(64, $unsigned));
    my int $sum := 0;
    my int $start_ns := nqp::time();
    my int $done := 0;
    if $unsigned {
        while $done < $count {
            $sum := $sum + unbox_u_chunk($box_8, $box_16, $box_32, $box_64, $chunk);
            $done := $done + $chunk;
        }
    }
    else {
        while $done < $count {
            $sum := $sum + unbox_i_chunk($box_8, $box_16, $box_32, $box_64, $chunk);
            $done := $done + $chunk;
        }
    }
    my $seconds := seconds_since($start_ns);
    my int $expected := $count * (0x71 + 0x7002 + 0x70000003 + 4);
    nqp::die("unbox: sum $sum, not $expected") unless $sum == $expected;
    $seconds
}

sub box_n_chunk($type_32, $type_64, @kept, int $first, int $past_last) {
    my int $index := $first;
    my num $value := 0e0;
    while $index < $past_last {
        $value := $index;
        nqp::bindpos(@kept, 0, nqp::box_n($value, $type_32));
        nqp::bindpos(@kept, 1, nqp::box_n($value, $type_64));
        $index++;
    }
}
sub bench_box_n(int $count) {
    my $type_32 := num_type(32);
    my $type_64 := num_type(64);
    my @kept := nqp::list(nqp::null(), nqp::null());
    my int $start_ns := nqp::time();
    my int $first := 0;
    while $first < $count {
        box_n_chunk($type_32, $type_64, @kept, $first, $first + $chunk);
        $first := $first + $chunk;
    }
    my $seconds := seconds_since($start_ns);
    my num $last := $count - 1;
    nqp::die("box_n: the 64-bit box holds " ~ nqp::unbox_n(nqp::atpos(@kept, 1)))
        unless nqp::iseq_n(nqp::unbox_n(nqp::atpos(@kept, 1)), $last);
    $seconds
}
# nqp::add_n, not `+`: nqp's `+` adds two native nums as integers.
sub unbox_n_chunk($box_32, $box_64, int $iterations) {
    my num $sum := 0e0;
    my int $index := 0;
    while $index < $iterations {
        $sum := nqp::add_n(nqp::add_n($sum, nqp::unbox_n($box_32)), nqp::unbox_n($box_64));
        $index++;
    }
    $sum
}
sub bench_unbox_n(int $count) {
    my $box_32 := nqp::box_n(0.5e0, num_type(32));
    my $box_64 := nqp::box_n(0.25e0, num_type(64));
    my num $sum := 0e0;
    my int $start_ns := nqp::time();
    my int $done := 0;
    while $done < $count {
        $sum := nqp::add_n($sum, unbox_n_chunk($box_32, $box_64, $chunk));
        $done := $done + $chunk;
    }
    my $seconds := seconds_since($start_ns);
    my num $expected := nqp::mul_n($count, 0.75e0);
    nqp::die("unbox_n: sum $sum, not $expected") unless nqp::iseq_n($sum, $expected);
    $seconds
}

sub box_s_chunk($type, @kept, str $first_string, str $second_string, int $iterations) {
    my int $index := 0;
    while $index < $iterations {
        nqp::bindpos(@kept, 0, nqp::box_s($first_string, $type));
        nqp::bindpos(@kept, 1, nqp::box_s($second_string, $type));
        $index++;
    }
}
sub bench_box_s(int $count) {
    my $type := nqp::newtype(nqp::null(), 'P6str');
    my @kept := nqp::list(nqp::null(), nqp::null());
    my int $start_ns := nqp::time();
    my int $done := 0;
    while $done < $count {
        box_s_chunk($type, @kept, 'first string', 'second string', $chunk);
        $done := $done + $chunk;
    }
    my $seconds := seconds_since($start_ns);
    nqp::die("box_s: the last box holds " ~ nqp::unbox_s(nqp::atpos(@kept, 1)))
        unless nqp::unbox_s(nqp::atpos(@kept, 1)) eq 'second string';
    $seconds
}
sub unbox_s_chunk($box_1, $box_2, int $iterations) {
    my int $sum := 0;
    my int $index := 0;
    while $index < $iterations {
        $sum := $sum + nqp::chars(nqp::unbox_s($box_1)) + nqp::chars(nqp::unbox_s($box_2));
        $index++;
    }
    $sum
}
sub bench_unbox_s(int $count) {
    my $type := nqp::newtype(nqp::null(), 'P6str');
    my $box_1 := nqp::box_s('first string', $type);
    my $box_2 := nqp::box_s('second', $type);
    my int $sum := 0;
    my int $start_ns := nqp::time();
    my int $done := 0;
    while $done < $count {
        $sum := $sum + unbox_s_chunk($box_1, $box_2, $chunk);
        $done := $done + $chunk;
    }
    my $seconds := seconds_since($start_ns);
    my int $expected := $count * 18;
    nqp::die("unbox_s: sum $sum, not $expected") unless $sum == $expected;
    $seconds
}

# ----------------------------------------- attributes of a P6opaque object

my $attributes_class := nqp::newtype(nqp::null(), 'P6opaque');
nqp::composetype($attributes_class, nqp::hash('attribute', nqp::list(nqp::list($attributes_class, nqp::list(
    nqp::hash('name', '$!i8', 'type', int_type(8, 0)),
    nqp::hash('name', '$!i16', 'type', int_type(16, 0)),
    nqp::hash('name', '$!i32', 'type', int_type(32, 0)),
    nqp::hash('name', '$!i64', 'type', int_type(64, 0)),
    nqp::hash('name', '$!u8', 'type', int_type(8, 1)),
    nqp::hash('name', '$!u16', 'type', int_type(16, 1)),
    nqp::hash('name', '$!u32', 'type', int_type(32, 1)),
    nqp::hash('name', '$!u64', 'type', int_type(64, 1)),
    nqp::hash('name', '$!n32', 'type', num_type(32)),
    nqp::hash('name', '$!n64', 'type', num_type(64)),
    nqp::hash('name', '$!s', 'type', nqp::newtype(nqp::null(), 'P6str')),
), nqp::list()))));

# One routine per attribute and direction, compiled from this text with the
# attribute's name and operations written in: the name has to be a literal
# for the operation to be the one a class's own code uses. A bind routine
# binds the low seven bits of each index (every width and both num widths
# hold them exactly) and returns nothing; a read routine returns the sum of
# its reads (of a str attribute, of the lengths).
my $compiler := nqp::getcomp('nqp');
sub attribute_routine(str $attribute_name, str $kind_letter, str $direction) {
    my str $name_literal := "'" ~ $attribute_name ~ "'";
    my str $source;
    if $direction eq 'bind' {
        my str $value_declaration := $kind_letter eq 'n' ?? 'my num $value := 0e0;'
            !! $kind_letter eq 's' ?? 'my str $value := "a string";'
            !! $kind_letter eq 'u' ?? 'my uint $value := 0;'
            !! 'my int $value := 0;';
        my str $value_update := $kind_letter eq 's' ?? '' !! '$value := nqp::bitand_i($index, 0x7F);';
        $source := '
nqp::bindhllsym("nqp", "p6_bench_routine", -> $object, $class, int $first, int $past_last {
    ' ~ $value_declaration ~ '
    my int $index := $first;
    while $index < $past_last {
        ' ~ $value_update ~ '
        nqp::bindattr_' ~ $kind_letter ~ '($object, $class, ' ~ $name_literal ~ ', $value);
        $index++;
    }
});';
    }
    else {
        my str $read := $kind_letter eq 's'
            ?? 'nqp::chars(nqp::getattr_s($object, $class, ' ~ $name_literal ~ '))'
            !! 'nqp::getattr_' ~ $kind_letter ~ '($object, $class, ' ~ $name_literal ~ ')';
        my str $sum_declaration := $kind_letter eq 'n' ?? 'my num $sum := 0e0;' !! $kind_letter eq 'u' ?? 'my uint $sum := 0;' !! 'my int $sum := 0;';
        my str $sum_update := $kind_letter eq 'n' ?? 'nqp::add_n($sum, ' ~ $read ~ ')' !! '$sum + ' ~ $read;
        my str $result := $kind_letter eq 'u' ?? 'my int $signed_sum := $sum; $signed_sum' !! '$sum';
        $source := '
nqp::bindhllsym("nqp", "p6_bench_routine", -> $object, $class, int $first, int $past_last {
    ' ~ $sum_declaration ~ '
    my int $index := $first;
    while $index < $past_last {
        $sum := ' ~ $sum_update ~ ';
        $index++;
    }
    ' ~ $result ~ '
});';
    }
    $compiler.eval($source);
    nqp::gethllsym('nqp', 'p6_bench_routine')
}
sub bench_attribute(str $attribute_name, str $kind_letter, str $direction, int $count) {
    my &routine := attribute_routine($attribute_name, $kind_letter, $direction);
    my $object := nqp::create($attributes_class);
    my $seconds;
    if $direction eq 'bind' {
        my int $start_ns := nqp::time();
        my int $first := 0;
        while $first < $count {
            routine($object, $attributes_class, $first, $first + $chunk);
            $first := $first + $chunk;
        }
        $seconds := seconds_since($start_ns);
        my int $last := nqp::bitand_i($count - 1, 0x7F);
        if $kind_letter eq 'n' {
            my num $last_as_num := $last;
            nqp::die("$attribute_name bind: wrong last value") unless nqp::iseq_n(nqp::getattr_n($object, $attributes_class, $attribute_name), $last_as_num);
        }
        elsif $kind_letter eq 's' {
            nqp::die("$attribute_name bind: wrong last value") unless nqp::getattr_s($object, $attributes_class, $attribute_name) eq 'a string';
        }
        else {
            nqp::die("$attribute_name bind: wrong last value") unless nqp::getattr_i($object, $attributes_class, $attribute_name) == $last;
        }
    }
    elsif $kind_letter eq 'n' {
        nqp::bindattr_n($object, $attributes_class, $attribute_name, 0.5e0);
        my num $sum := 0e0;
        my int $start_ns := nqp::time();
        my int $first := 0;
        while $first < $count {
            $sum := nqp::add_n($sum, routine($object, $attributes_class, $first, $first + $chunk));
            $first := $first + $chunk;
        }
        $seconds := seconds_since($start_ns);
        nqp::die("$attribute_name read: sum $sum") unless nqp::iseq_n($sum, nqp::mul_n($count, 0.5e0));
    }
    else {
        my int $each := 5;
        if $kind_letter eq 's' {
            nqp::bindattr_s($object, $attributes_class, $attribute_name, 'seven characters');
            $each := 16;
        }
        else {
            nqp::bindattr_i($object, $attributes_class, $attribute_name, 5);
        }
        my int $sum := 0;
        my int $start_ns := nqp::time();
        my int $first := 0;
        while $first < $count {
            $sum := $sum + routine($object, $attributes_class, $first, $first + $chunk);
            $first := $first + $chunk;
        }
        $seconds := seconds_since($start_ns);
        nqp::die("$attribute_name read: sum $sum") unless $sum == $count * $each;
    }
    $seconds
}

# ----------------------------------------------------------------- the kinds

# Name, then the iteration count (a multiple of the 1,000 of a call) that
# makes the kind last 1 to 3 seconds without the specialiser.
my @kinds := nqp::list(
    'box_i', 25000000, 'unbox_i', 50000000, 'box_u', 25000000, 'unbox_u', 50000000,
    'box_n', 50000000, 'unbox_n', 80000000, 'box_s', 50000000, 'unbox_s', 75000000,
);
# Without the specialiser an attribute is found by its name, and the search
# is longer for an attribute further down the class: hence a count of its
# own for each.
my @attribute_counts := nqp::list(
    'i8', 75000000, 'i16', 62000000, 'i32', 58000000, 'i64', 45000000,
    'u8', 50000000, 'u16', 40000000, 'u32', 33000000, 'u64', 32000000,
    'n32', 29000000, 'n64', 28000000, 's', 50000000,
);
my int $attribute_index := 0;
while $attribute_index < nqp::elems(@attribute_counts) {
    my str $attribute := @attribute_counts[$attribute_index];
    nqp::push(@kinds, "attr_{$attribute}_bind"); nqp::push(@kinds, @attribute_counts[$attribute_index + 1]);
    nqp::push(@kinds, "attr_{$attribute}_read"); nqp::push(@kinds, @attribute_counts[$attribute_index + 1]);
    $attribute_index := $attribute_index + 2;
}

sub run_kind(str $kind, int $count) {
    if    $kind eq 'box_i'   { bench_box_i($count, 0) }
    elsif $kind eq 'box_u'   { bench_box_i($count, 1) }
    elsif $kind eq 'unbox_i' { bench_unbox_i($count, 0) }
    elsif $kind eq 'unbox_u' { bench_unbox_i($count, 1) }
    elsif $kind eq 'box_n'   { bench_box_n($count) }
    elsif $kind eq 'unbox_n' { bench_unbox_n($count) }
    elsif $kind eq 'box_s'   { bench_box_s($count) }
    elsif $kind eq 'unbox_s' { bench_unbox_s($count) }
    else {
        # attr_<type>_<direction>
        my @parts := nqp::split('_', $kind);
        my str $attribute := @parts[1];
        my str $kind_letter := nqp::substr($attribute, 0, 1);
        bench_attribute('$!' ~ $attribute, $kind_letter, @parts[2], $count)
    }
}

sub MAIN(*@ARGS) {
    my %wanted;
    my int $is_program_name := 1;
    my int $wanted_count := 0;
    for @ARGS -> $argument {
        if $is_program_name { $is_program_name := 0 }
        else { %wanted{$argument} := 1; $wanted_count++ }
    }
    my int $kind_index := 0;
    my int $ran := 0;
    while $kind_index < nqp::elems(@kinds) {
        my str $kind := @kinds[$kind_index];
        if !$wanted_count || nqp::existskey(%wanted, $kind) {
            report($kind, run_kind($kind, @kinds[$kind_index + 1]));
            $ran++;
        }
        $kind_index := $kind_index + 2;
    }
    nqp::die("p6-box-bench.nqp: no kind of that name (kinds: box_i unbox_i box_u unbox_u box_n unbox_n box_s unbox_s attr_<i8|i16|i32|i64|u8|u16|u32|u64|n32|n64|s>_<bind|read>)") unless $ran;
}
