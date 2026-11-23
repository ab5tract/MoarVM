# VMArray push throughput (plan traces/llm/plans/2026-11-23-open-bugs-port-fixes.md,
# Task 1 Step 5; spec traces/llm/specs/2026-11-20-open-bugs-port-fixes-design.md,
# area Z). Area Z makes a growth within the existing storage zero the slots
# it exposes; this measures what that costs on the two paths it touches:
#
#   <kind>.push10m    push 10,000,000 elements one at a time into a fresh
#                     array (growth by reallocation, and growth within the
#                     storage between reallocations); done 3 times, each
#                     into its own fresh array, and the 3 times summed
#   <kind>.pushpop8   on an array of 1,000 elements, 10,000,000 rounds of
#                     push 8 then pop 8 (growth within the storage every push)
#
# The repetitions and the round count make each case last about a second or
# more (Task 1's cases of 0.1-0.2 s spread by up to 9 % within one case,
# more than the 5 % the area Z rule compares; plan Task 5, controller's
# ruling).
# for <kind> int (nqp::list_i, pushing the loop counter) and obj (nqp::list,
# pushing one object made before the loop). Output: one line per case,
# "<case> <seconds>", wall time from nqp::time (nanoseconds) around the
# case's loop only (for push10m the sum of its 3 loops). Run with MVM_SPESH_BLOCKING=1, so that what runs
# specialized and compiled does not depend on thread timing, against a
# prefix chosen with LD_LIBRARY_PATH=<prefix>/lib (as diff.sh does).
# Usage: nqp-m vmarray-push-bench.nqp

sub seconds_since(int $start_ns) {
    nqp::div_n(nqp::coerce_in(nqp::sub_i(nqp::time(), $start_ns)), 1000000000.0)
}

sub report($case_name, $seconds) {
    say($case_name ~ ' ' ~ nqp::sprintf('%.4f', [$seconds]));
}

sub int_push_10m() {
    my $array := nqp::list_i();
    my int $count := 10000000;
    my int $start_ns := nqp::time();
    my int $i := 0;
    while $i < $count { nqp::push_i($array, $i); $i++ }
    my $seconds := seconds_since($start_ns);
    nqp::die("int.push10m: elems " ~ nqp::elems($array)) unless nqp::elems($array) == $count;
    $seconds
}

sub obj_push_10m() {
    my $array := nqp::list();
    my $element := nqp::hash();
    my int $count := 10000000;
    my int $start_ns := nqp::time();
    my int $i := 0;
    while $i < $count { nqp::push($array, $element); $i++ }
    my $seconds := seconds_since($start_ns);
    nqp::die("obj.push10m: elems " ~ nqp::elems($array)) unless nqp::elems($array) == $count;
    $seconds
}

sub int_push_pop_8() {
    my $array := nqp::list_i();
    my int $i := 0;
    while $i < 1000 { nqp::push_i($array, $i); $i++ }
    my int $rounds := 10000000;
    my int $start_ns := nqp::time();
    my int $round := 0;
    while $round < $rounds {
        nqp::push_i($array, 1); nqp::push_i($array, 2); nqp::push_i($array, 3); nqp::push_i($array, 4);
        nqp::push_i($array, 5); nqp::push_i($array, 6); nqp::push_i($array, 7); nqp::push_i($array, 8);
        nqp::pop_i($array); nqp::pop_i($array); nqp::pop_i($array); nqp::pop_i($array);
        nqp::pop_i($array); nqp::pop_i($array); nqp::pop_i($array); nqp::pop_i($array);
        $round++;
    }
    my $seconds := seconds_since($start_ns);
    nqp::die("int.pushpop8: elems " ~ nqp::elems($array)) unless nqp::elems($array) == 1000;
    $seconds
}

sub obj_push_pop_8() {
    my $array := nqp::list();
    my $element := nqp::hash();
    my int $i := 0;
    while $i < 1000 { nqp::push($array, $element); $i++ }
    my int $rounds := 10000000;
    my int $start_ns := nqp::time();
    my int $round := 0;
    while $round < $rounds {
        nqp::push($array, $element); nqp::push($array, $element); nqp::push($array, $element); nqp::push($array, $element);
        nqp::push($array, $element); nqp::push($array, $element); nqp::push($array, $element); nqp::push($array, $element);
        nqp::pop($array); nqp::pop($array); nqp::pop($array); nqp::pop($array);
        nqp::pop($array); nqp::pop($array); nqp::pop($array); nqp::pop($array);
        $round++;
    }
    my $seconds := seconds_since($start_ns);
    nqp::die("obj.pushpop8: elems " ~ nqp::elems($array)) unless nqp::elems($array) == 1000;
    $seconds
}

# The seconds of one_run() done 3 times, summed.
sub summed_over_three_runs(&one_run) {
    my num $total_seconds := 0e0;
    my int $repetition := 0;
    while $repetition < 3 { $total_seconds := nqp::add_n($total_seconds, one_run()); $repetition++ }
    $total_seconds
}

report('int.push10m', summed_over_three_runs(&int_push_10m));
report('obj.push10m', summed_over_three_runs(&obj_push_10m));
report('int.pushpop8', int_push_pop_8());
report('obj.pushpop8', obj_push_pop_8());
