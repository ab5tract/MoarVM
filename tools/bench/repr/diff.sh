#!/bin/sh
# REPR differential runner (specs
# traces/llm/specs/2026-11-16-zig-vmarray-repr-design.md and
# traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md, section 7, items
# 2 and 3 of each; traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md,
# section 2): the output of the programs that drive a REPR, compared byte for
# byte between two prefixes.
#
# The programs, all in this directory, in three sets. --programs=vmarray (the
# default) runs the first set, --programs=p6 the second, --programs=all both
# (all stays the VMArray and P6 sets, so that earlier records remain
# comparable), --programs=p6opaque the third:
#   vmarray:
#   diff-nqp   vmarray-diff.nqp    every operation over every slot kind
#   diff-raku  vmarray-diff.raku   native references, atomics, Rakudo's arrays
#   serial     vmarray-serial.nqp  serialized bytes of arrays of every kind
#   devirt     vmarray-devirt.nqp  the errors of the two functions the JIT
#                                  calls directly (a small program of its own
#                                  because only its shape reaches them)
#   p6:
#   p6int      p6int-diff.nqp      P6int: compose, the spec, box and unbox at
#                                  every width, attributes, loops
#   p6num      p6num-diff.nqp      the same for P6num
#   p6str      p6str-diff.nqp      the same for P6str, and the collector
#   p6-raku    p6-diff.raku        CStruct members, native references to
#                                  attributes, NativeCall's sizes, Num and Str
#   p6-serial  p6-serial.nqp       serialized bytes of types and boxes of the
#                                  three REPRs
#   p6opaque:
#   p6opaque-attrs    p6opaque-attrs.nqp    attributes of every kind, read
#                                           and bound through each class
#                                           handle, single and multiple
#                                           inheritance, replaced bodies
#   p6opaque-autoviv  p6opaque-autoviv.nqp  auto-vivification,
#                                           is_attribute_initialized, the
#                                           atomic attribute operations
#   p6opaque-box      p6opaque-box.nqp      box and unbox of each primitive,
#                                           the delegates
#   p6opaque-mixin    p6opaque-mixin.raku   Rakudo's does and but, rebless
#   p6opaque-serial   p6opaque-serial.nqp   serialized bytes of P6opaque
#                                           types and objects
#   p6opaque-errors   p6opaque-errors.nqp   the error messages of P6opaque.c
# For each side (base, then head), each program and each setting of
# --settings (default "spesh nospesh") the script runs the program K times
# with
#     LD_LIBRARY_PATH=<prefix>/lib
# and, for the setting
#     spesh        MVM_SPESH_DISABLE unset and MVM_SPESH_BLOCKING=1 (the
#                  program waits for the specializer, so what runs
#                  specialized and compiled does not depend on thread
#                  timing),
#     nospesh      MVM_SPESH_DISABLE=1,
#     spesh-async  neither (the specializer runs on its own thread as it
#                  does by default),
#     nojit        MVM_SPESH_BLOCKING=1 and MVM_JIT_DISABLE=1.
# The nqp programs run through --nqp (default
# /tmp/claude-1000/tune-zig-prefix/bin/nqp-m), the Raku one through --rakudo
# (default $RAKUDO, else the in-tree
# /home/longwalker/code/raku/x.core/zmoarz/rakudo/rakudo-m) with
# RAKUDO_NO_PRECOMPILATION=1; both load libmoar from LD_LIBRARY_PATH first.
# p6-diff.raku uses NativeCall, which an in-tree rakudo-m finds only in the
# lib directory beside it: when that directory holds NativeCall.rakumod the
# program runs with -I on it.
# Every MVM_*, RAKUDO_*, NQP_*, RAKU_* and PERL6* variable and RAKULIB of the
# caller's environment is removed from the runs before the setting's own are
# set, so both sides see the same, known environment.
# Every run is under `systemd-run --user --scope -q -p MemoryMax=8G` and
# `timeout 900`, after the 1-minute load has dropped below 2.0 (polled every
# 60 s; the value is logged in <DIR>/load.log). Output goes to
#     <DIR>/<side>-<program>-<setting>-<i>.out     (stdout)
#     <DIR>/<side>-<program>-<setting>-<i>.err     (stderr, must stay empty)
# Before a side's runs, a probe through each runner prints the libmoar.so the
# process has mapped (from /proc/self/maps) and the variables of those
# families it sees; the library must lie under the side's prefix, else the
# script stops with exit 4. The probes are logged in <DIR>/libmoar.log.
# Then, per side and per serialization program of the set (serial,
# p6-serial, both, or p6opaque-serial), the serialization cross-read: the
# side deserializes what the other side serialized,
#     vmarray-serial.nqp --read=<DIR>/<other>-serial-<setting>-1.out
#         > <DIR>/<side>-serial-read-<setting>.out
#     p6-serial.nqp --read=<DIR>/<other>-p6-serial-<setting>-1.out
#         > <DIR>/<side>-p6-serial-read-<setting>.out
#     p6opaque-serial.nqp --read=<DIR>/<other>-p6opaque-serial-<setting>-1.out
#         > <DIR>/<side>-p6opaque-serial-read-<setting>.out
# and that must equal the `.roundtrip` lines of the writer's own output
# (<DIR>/<other>-serial-<setting>.expect, <DIR>/<other>-p6-serial-<setting>.expect,
# <DIR>/<other>-p6opaque-serial-<setting>.expect).
#
# The spesh census (P6 and P6opaque sets). The differential programs print
# values, and a REPR whose spesh hook chose another instruction, or none,
# can print the same values. So every run of p6int, p6num, p6str and
# p6-raku, and of every P6opaque program but p6opaque-serial, with the spesh
# setting also has MVM_SPESH_LOG=<DIR>/<side>-<program>-spesh-<i>.spesh.log,
# and spesh-census.py (beside this script; its header gives the line format)
# reduces the log to
#     <DIR>/<side>-<program>-spesh-<i>.census
# one line per box, unbox, decont and attribute instruction that the
# specialiser left or produced in the program's own routines, keyed by the
# routine (the loops are named census_<type>_<operation>) and by the debug
# name the program gave the type; an instruction a hook was asked about and
# left alone has a line that says so. For the P6opaque programs the census
# is made with --ops=p6opaque, which also keeps const_i64, const_n64 and
# const_s (what the hook's unbox arms fold a known value into), sp_getvc_o
# and sp_getvt_o (what it makes of a getattr_o of an auto-vivifying
# attribute in a type that is not a mixin), and any instruction that carries
# the hook's comment "reprop <op> unsupported in P6Opaque <type>" (an op it
# has no arm for, left as it is) or "unboxed literal string" (an unbox of a
# known string box, folded into sp_getspeshslot). The census
# is taken on the spesh setting only: with a --settings list without spesh
# there is none. The log is deleted once it is reduced
# (the Raku one is about 1 GB), and also when the run, the reduction or the
# script itself fails before that, unless P6_KEEP_SPESH_LOG=1 is in the
# environment (then a failure leaves the log of the failed run in DIR). The
# censuses of a side's K runs must be equal, and the base's equal to the
# head's. A census must not be empty (exit 4), with --compare-only too.
#
# The settings (P6 and P6opaque sets). Each P6 program, and each P6opaque
# program but p6opaque-serial, prints the same lines with the specialiser
# and without it, by construction (what would differ is kept out of the
# output: OB29, OB30 and D9 of traces/llm/bench/p6-differences.md). So for
# each side and each such program the first output of every setting must
# equal the first output of the first setting of the list (with the default
# list: the spesh output equals the nospesh output), and likewise the
# cross-read outputs of p6-serial. The VMArray set is not held to this: its
# `*.mega.*` lines differ between the settings by design.
#
# Checks, in this order:
#   * a run that exits non-zero, times out or writes to stderr, or a probe
#     that finds another libmoar: exit 4;
#   * repeatability: the K outputs of a side, program and setting must be
#     identical, and so must the K censuses of a side and program, else
#     exit 2 "not repeatable" with the first differing line;
#   * fidelity: base-...-1 against head-...-1 for every program and setting,
#     and each cross-read against its expectation. A difference in a line
#     that undefined-lines.txt (beside this script) does not list, a
#     different number of lines, or a cross-read that differs: exit 1 naming
#     the first differing line. So is a census line of the head that differs
#     from the base's (the first differing line is named), and a P6 or
#     P6opaque program held to it that prints different lines with two
#     settings on one side;
#   * if base and head differ, but only in lines listed in
#     undefined-lines.txt (lines whose value in C is undefined; it lists
#     none since the C defines a splice of an array into itself, so today
#     every difference is exit 1), each such line of the head must print
#     what memmove gives: memmove-model.py (beside this script) models the
#     diff-nqp `<kind>.selfsplice.*` lines and the diff-raku self-splices,
#     and a head value that differs from the model is exit 1 like any other
#     difference. A listed line the model does not cover would be named in
#     the output as "accepted without a model check". Then exit 3 "differs
#     only in undefined self-splice lines, and equals memmove there", with
#     every differing line, both values and the model's verdict. This is
#     not a pass: it is recorded and put to the user;
#   * exit 0 "identical" with the line counts.
#
# Usage: tools/bench/repr/diff.sh --base=PREFIX --head=PREFIX --out=DIR
#            [--programs=vmarray|p6|p6opaque|all (default vmarray)]
#            [--settings="LIST" (default "spesh nospesh")]
#            [--runs=K (default 3)] [--nqp=PATH] [--rakudo=PATH]
#        tools/bench/repr/diff.sh --compare-only [--programs=SET] [--settings="LIST"] [--runs=K] --out=DIR
#        tools/bench/repr/diff.sh --help
# LIST holds settings of spesh, nospesh, spesh-async and nojit, separated by
# blanks, each once; the runs and checks go in the list's order.
# PREFIX is an install (<prefix>/lib/libmoar.so). DIR must not exist, except
# with --compare-only, which runs nothing and repeats the checks on the
# outputs already in DIR (K, SET and LIST as in the run that made them; it first deletes
# the undefined-*.txt and model-*.txt files an earlier pass left there, so
# its verdict rests on this pass alone). The two
# PREFIX strings must be of equal length (the install path is baked into
# libmoar and its length moves the heap; when undefined-lines.txt listed
# the C's overlapping memcpy cases, what they printed could follow the
# alignment of the storage); an unequal pair is misuse and refused before
# anything runs. So is a --base and a --head that name the same directory
# (a build compared with itself passes whatever it does), and a --base and a
# --head whose lib/libmoar.so are the same library: the same sha256, or the
# same sha256 once each prefix's own path, which the build writes into the
# library, is blanked in both files (a head built with the base's options
# under another name, for example without its Zig REPR selected, differs
# from the base in those bytes only). Both are refused unless
# P6_ALLOW_SAME_SIDE=1 is in the environment: that is the control run, which
# shows that the programs repeat.
# Exit: 0 identical, 1 base and head differ (in a line, a census line or
# between the settings), 2 a side not repeatable,
# 3 base and head differ only in the listed undefined self-splice lines and
# the head equals memmove there (or the line is named as not model-checked),
# 4 a run failed or a side did not load its own libmoar, 64 misuse.
set -e

root=$(cd "$(dirname "$0")/../../.." && pwd)

base= head= out= runs=3 compare_only= program_set=vmarray settings="spesh nospesh"
nqp=/tmp/claude-1000/tune-zig-prefix/bin/nqp-m
rakudo=${RAKUDO:-/home/longwalker/code/raku/x.core/zmoarz/rakudo/rakudo-m}
for a in "$@"; do
    case $a in
        --base=*)   base=${a#--base=} ;;
        --head=*)   head=${a#--head=} ;;
        --out=*)    out=${a#--out=} ;;
        --runs=*)   runs=${a#--runs=} ;;
        --programs=*) program_set=${a#--programs=} ;;
        --settings=*) settings=${a#--settings=} ;;
        --nqp=*)    nqp=${a#--nqp=} ;;
        --rakudo=*) rakudo=${a#--rakudo=} ;;
        --compare-only) compare_only=1 ;;
        --help|-h)  sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        *) echo "diff.sh: unknown argument $a (see --help)" >&2; exit 64 ;;
    esac
done
usage() { echo "diff.sh: $1 (see --help)" >&2; exit 64; }
[ -n "$out" ] || usage "--out is required"
case $out in /*) ;; *) out=$PWD/$out ;; esac
case $runs in ''|*[!0-9]*|0) usage "--runs must be a positive number" ;; esac
# The settings, each known and named once; blanks squeezed.
settings_seen=
for setting in $settings; do
    case $setting in
        spesh|nospesh|spesh-async|nojit) ;;
        *) usage "--settings: unknown setting '$setting' (spesh, nospesh, spesh-async, nojit)" ;;
    esac
    case " $settings_seen " in *" $setting "*) usage "--settings names $setting twice" ;; esac
    settings_seen="${settings_seen:+$settings_seen }$setting"
done
[ -n "$settings_seen" ] || usage "--settings is empty"
settings=$settings_seen
if [ -n "$compare_only" ]; then
    [ -d "$out" ] || usage "$out is not a directory"
else
    [ -n "$base" ] && [ -n "$head" ] || usage "--base and --head are required"
    for p in "$base" "$head"; do
        [ -e "$p/lib/libmoar.so" ] || usage "$p/lib/libmoar.so missing"
    done
    [ -x "$nqp" ] || usage "$nqp is not executable"
    [ -x "$rakudo" ] || usage "$rakudo is not executable"
    [ -e "$out" ] && usage "$out exists; pick a fresh --out"
    if [ "${#base}" != "${#head}" ]; then
        usage "--base and --head differ in length (base $base is ${#base} characters, head $head is ${#head}); use prefixes of equal length"
    fi
    base_real=$(cd "$base" && pwd -P) head_real=$(cd "$head" && pwd -P)
    if [ "$base_real" = "$head_real" ] && [ "${P6_ALLOW_SAME_SIDE:-}" != 1 ]; then
        usage "--base and --head are both $base_real; set P6_ALLOW_SAME_SIDE=1 for a control run against itself"
    fi
    # The same library under two names: equal bytes (a copy), or equal bytes
    # once the two prefix paths (as given and resolved) are blanked in both
    # files. Prints "same" or "same-but-for-the-prefix-path", else nothing.
    same_library=$(python3 - "$base/lib/libmoar.so" "$head/lib/libmoar.so" "$base" "$head" "$base_real" "$head_real" <<'PYTHON'
import hashlib, sys
base_bytes = open(sys.argv[1], 'rb').read()
head_bytes = open(sys.argv[2], 'rb').read()
def blanked(library_bytes):
    # Longest first, so that a path that contains another is blanked whole.
    for prefix_path in sorted(set(sys.argv[3:]), key=len, reverse=True):
        path_bytes = prefix_path.encode()
        library_bytes = library_bytes.replace(path_bytes, b'\0' * len(path_bytes))
    return hashlib.sha256(library_bytes).hexdigest()
if hashlib.sha256(base_bytes).hexdigest() == hashlib.sha256(head_bytes).hexdigest():
    print('same')
elif blanked(base_bytes) == blanked(head_bytes):
    print('same-but-for-the-prefix-path')
PYTHON
    ) || usage "could not compare $base/lib/libmoar.so with $head/lib/libmoar.so"
    if [ -n "$same_library" ] && [ "${P6_ALLOW_SAME_SIDE:-}" != 1 ]; then
        case $same_library in
            same) same_library_how="have the same sha256" ;;
            *)    same_library_how="have the same sha256 once the two prefix paths are blanked (the same build under two names)" ;;
        esac
        usage "$base/lib/libmoar.so and $head/lib/libmoar.so $same_library_how: the head is the base's library, not another build; set P6_ALLOW_SAME_SIDE=1 for a control run against itself"
    fi
fi

undefined_list="$root/tools/bench/repr/undefined-lines.txt"
[ -r "$undefined_list" ] || usage "$undefined_list missing"
memmove_model="$root/tools/bench/repr/memmove-model.py"
[ -r "$memmove_model" ] || usage "$memmove_model missing"
spesh_census="$root/tools/bench/repr/spesh-census.py"
[ -r "$spesh_census" ] || usage "$spesh_census missing"
vmarray_programs="diff-nqp diff-raku serial devirt"
p6_programs="p6int p6num p6str p6-raku p6-serial"
p6_census_programs="p6int p6num p6str p6-raku"
p6opaque_programs="p6opaque-attrs p6opaque-autoviv p6opaque-box p6opaque-mixin p6opaque-serial p6opaque-errors"
p6opaque_census_programs="p6opaque-attrs p6opaque-autoviv p6opaque-box p6opaque-mixin p6opaque-errors"
# serial_programs: the programs of the set that have a cross-read.
# census_programs: those whose spesh runs are reduced to a census.
# same_setting_programs: those that must print the same lines with every
# setting.
case $program_set in
    vmarray)  programs=$vmarray_programs serial_programs="serial" census_programs= same_setting_programs= ;;
    p6)       programs=$p6_programs serial_programs="p6-serial" census_programs=$p6_census_programs same_setting_programs=$p6_programs ;;
    all)      programs="$vmarray_programs $p6_programs" serial_programs="serial p6-serial" census_programs=$p6_census_programs same_setting_programs=$p6_programs ;;
    p6opaque) programs=$p6opaque_programs serial_programs="p6opaque-serial" census_programs=$p6opaque_census_programs same_setting_programs=$p6opaque_census_programs ;;
    *)        usage "--programs must be vmarray, p6, p6opaque or all, not '$program_set'" ;;
esac
# The census is taken on the spesh setting only.
case " $settings " in *" spesh "*) ;; *) census_programs= ;; esac
# has_census PROGRAM: whether PROGRAM's spesh runs are reduced to a census.
has_census() {
    case " $census_programs " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}
# The setting the others are compared with for same_setting_programs.
first_setting=${settings%% *}
max_load=2.0

# first_diff A B: the first line where files A and B differ. Lines are cut
# at 300 characters for the report (a serialized blob is long). When no line
# differs but the bytes do (awk reads a last line without its newline as a
# whole line), it says which file ends without a newline.
first_diff() {
    fd_lines=$(first_line_diff "$1" "$2")
    if [ -n "$fd_lines" ]; then
        printf '%s\n' "$fd_lines"
    elif ! cmp -s "$1" "$2"; then
        fd_ends=
        for fd_f in "$1" "$2"; do
            if [ ! -s "$fd_f" ]; then
                fd_end="is empty"
            elif [ "$(tail -c 1 "$fd_f" | od -An -c | tr -d ' ')" = '\n' ]; then
                fd_end="ends with a newline"
            else
                fd_end="does not end with a newline"
            fi
            echo "  $fd_f $fd_end"
            fd_ends="$fd_ends|$fd_end"
        done
        case $fd_ends in
            "|ends with a newline|does not end with a newline"|"|does not end with a newline|ends with a newline")
                echo "  (no line differs; the files differ only in their final newline)" ;;
            *)  echo "  (no line differs as awk reads them; cmp: $(cmp "$1" "$2" 2>&1 || :))" ;;
        esac
    fi
}
first_line_diff() {
    awk -v A="$1" -v B="$2" '
        function show(s) { return length(s) > 300 ? substr(s, 1, 300) "... (" length(s) " characters)" : s }
        FILENAME == A { a[FNR] = $0; n = FNR; next }
        !done {
            if (FNR > n || a[FNR] != $0) {
                printf "line %d:\n  %s: %s\n  %s: %s\n", FNR, A, (FNR > n ? "<end of file>" : show(a[FNR])), B, show($0)
                done = 1
            }
            m = FNR
        }
        END { if (!done && n > m) printf "line %d:\n  %s: %s\n  %s: <end of file>\n", m + 1, A, show(a[m + 1]), B }
    ' "$1" "$2"
}

wait_load() {
    waited=0
    until awk -v m="$max_load" '{ exit !($1 < m) }' /proc/loadavg; do
        if [ "$waited" -ge 3600 ]; then
            echo "diff.sh: load average stayed at or above $max_load for an hour; giving up" >&2
            exit 4
        fi
        sleep 60
        waited=$((waited + 60))
    done
}

# The variables of the caller's environment that could change what a run
# does, as `-u NAME` arguments for env.
scrub=$(env | sed -n 's/^\(\(MVM_\|RAKUDO_\|NQP_\|RAKU_\|PERL6\)[A-Za-z0-9_]*\|RAKULIB\)=.*/-u \1/p')

# run_env LIBPREFIX SETTING COMMAND...: COMMAND with the side's library and
# the setting's variables, and none of the caller's. When spesh_log_file is
# not empty the run also writes the specialiser's log there.
spesh_log_file=
# The log of a run that is not reduced yet is removed when the script exits
# for any reason (a failed run, a failed or empty census, a signal), unless
# P6_KEEP_SPESH_LOG=1: it can be 1 GB, and the failed run's .out and .err say
# what happened.
drop_spesh_log() {
    if [ -n "$spesh_log_file" ] && [ -e "$spesh_log_file" ]; then
        if [ "${P6_KEEP_SPESH_LOG:-}" = 1 ]; then
            echo "diff.sh: P6_KEEP_SPESH_LOG=1: the specialiser's log of the failed run is kept, $spesh_log_file" >&2
        else
            rm -f "$spesh_log_file"
            echo "diff.sh: removed the specialiser's log of the failed run ($spesh_log_file); set P6_KEEP_SPESH_LOG=1 to keep it" >&2
        fi
    fi
}
trap drop_spesh_log EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
run_env() {
    re_prefix=$1 re_setting=$2
    shift 2
    # The setting's variables, as words for env (none for spesh-async).
    case $re_setting in
        spesh)       spesh_env="MVM_SPESH_BLOCKING=1" ;;
        nospesh)     spesh_env="MVM_SPESH_DISABLE=1" ;;
        spesh-async) spesh_env= ;;
        nojit)       spesh_env="MVM_SPESH_BLOCKING=1 MVM_JIT_DISABLE=1" ;;
    esac
    # shellcheck disable=SC2086
    env $scrub \
        LD_LIBRARY_PATH="$re_prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        RAKUDO_NO_PRECOMPILATION=1 $spesh_env ${spesh_log_file:+MVM_SPESH_LOG=$spesh_log_file} \
        systemd-run --user --scope -q -p MemoryMax=8G timeout 900 "$@"
}

# run_one LIBPREFIX SETTING STEM COMMAND...: one program run; stdout to
# STEM.out, stderr to STEM.err. Exit 4 on failure or on any stderr output.
run_one() {
    prefix=$1 setting=$2 stem=$3
    shift 3
    wait_load
    echo "$(basename "$stem") load $(cut -d' ' -f1 /proc/loadavg)" >> "$out/load.log"
    status=0
    run_env "$prefix" "$setting" "$@" > "$stem.out" 2> "$stem.err" || status=$?
    if [ "$status" != 0 ]; then
        echo "diff.sh: $(basename "$stem") failed with exit $status; see $stem.out and $stem.err" >&2
        exit 4
    fi
    if [ -s "$stem.err" ]; then
        echo "diff.sh: $(basename "$stem") wrote to stderr; see $stem.err" >&2
        exit 4
    fi
}

# probe SIDE LIBPREFIX: through each runner, which libmoar.so the process has
# mapped and which variables of the scrubbed families it sees. The library
# must lie under the prefix (symbolic links resolved), else exit 4: without
# this a side that silently ran another library would pass as identical.
nqp_probe='for nqp::split("\n", slurp("/proc/self/maps")) { if nqp::index($_, "libmoar") >= 0 { say(nqp::substr($_, nqp::index($_, "/"))); last } }; for nqp::getenvhash() { my $n := $_.key; say($n ~ "=" ~ $_.value) if nqp::eqat($n, "MVM_", 0) || nqp::eqat($n, "RAKU", 0) || nqp::eqat($n, "NQP_", 0) || nqp::eqat($n, "PERL6", 0) }'
raku_probe='say "/proc/self/maps".IO.lines.first(*.contains("libmoar")).words[*-1]; .say for %*ENV.pairs.grep({ .key ~~ /^[MVM_|RAKU|NQP_|PERL6]/ }).map({ .key ~ "=" ~ .value })'
probe() {
    pr_side=$1 pr_prefix=$2
    pr_real=$(cd "$pr_prefix" && pwd -P)
    for pr_runner in nqp rakudo; do
        if [ "$pr_runner" = nqp ]; then
            pr_out=$(run_env "$pr_prefix" nospesh "$nqp" -e "$nqp_probe" 2>&1) || { echo "diff.sh: the $pr_runner probe of $pr_side failed: $pr_out" >&2; exit 4; }
        else
            pr_out=$(run_env "$pr_prefix" nospesh "$rakudo" -e "$raku_probe" 2>&1) || { echo "diff.sh: the $pr_runner probe of $pr_side failed: $pr_out" >&2; exit 4; }
        fi
        pr_lib=$(printf '%s\n' "$pr_out" | sed -n 1p)
        pr_env=$(printf '%s\n' "$pr_out" | sed 1d | sort | tr '\n' ' ')
        echo "$pr_side $pr_runner libmoar=$pr_lib env: $pr_env" >> "$out/libmoar.log"
        echo "diff.sh: $pr_side through $pr_runner loads $pr_lib" >&2
        case $pr_lib in
            "$pr_real"/*) ;;
            *) echo "diff.sh: $pr_side ($pr_runner) loaded $pr_lib, which is not under its prefix $pr_real" >&2; exit 4 ;;
        esac
    done
}

# An in-tree rakudo-m has NativeCall only in the lib directory beside it.
rakudo_lib_dir=$(dirname "$rakudo")/lib
if [ -e "$rakudo_lib_dir/NativeCall.rakumod" ]; then
    native_call_include="-I$rakudo_lib_dir"
else
    native_call_include=
fi
command_of() {
    case $1 in
        diff-nqp)  echo "$nqp tools/bench/repr/vmarray-diff.nqp" ;;
        diff-raku) echo "$rakudo tools/bench/repr/vmarray-diff.raku" ;;
        serial)    echo "$nqp tools/bench/repr/vmarray-serial.nqp" ;;
        devirt)    echo "$nqp tools/bench/repr/vmarray-devirt.nqp" ;;
        p6int)     echo "$nqp tools/bench/repr/p6int-diff.nqp" ;;
        p6num)     echo "$nqp tools/bench/repr/p6num-diff.nqp" ;;
        p6str)     echo "$nqp tools/bench/repr/p6str-diff.nqp" ;;
        p6-raku)   echo "$rakudo $native_call_include tools/bench/repr/p6-diff.raku" ;;
        p6-serial) echo "$nqp tools/bench/repr/p6-serial.nqp" ;;
        p6opaque-attrs)   echo "$nqp tools/bench/repr/p6opaque-attrs.nqp" ;;
        p6opaque-autoviv) echo "$nqp tools/bench/repr/p6opaque-autoviv.nqp" ;;
        p6opaque-box)     echo "$nqp tools/bench/repr/p6opaque-box.nqp" ;;
        p6opaque-mixin)   echo "$rakudo tools/bench/repr/p6opaque-mixin.raku" ;;
        p6opaque-serial)  echo "$nqp tools/bench/repr/p6opaque-serial.nqp" ;;
        p6opaque-errors)  echo "$nqp tools/bench/repr/p6opaque-errors.nqp" ;;
    esac
}
# The serialization program behind a cross-read.
serial_source_of() {
    case $1 in
        serial)    echo tools/bench/repr/vmarray-serial.nqp ;;
        p6-serial) echo tools/bench/repr/p6-serial.nqp ;;
        p6opaque-serial) echo tools/bench/repr/p6opaque-serial.nqp ;;
    esac
}
# The file name of a census program, as the specialiser's log gives it.
census_source_of() {
    case $1 in
        p6int)   echo p6int-diff.nqp ;;
        p6num)   echo p6num-diff.nqp ;;
        p6str)   echo p6str-diff.nqp ;;
        p6-raku) echo p6-diff.raku ;;
        p6opaque-mixin) echo p6opaque-mixin.raku ;;
        p6opaque-*)     echo "$1.nqp" ;;
    esac
}
# The options of spesh-census.py for a census program (none for the P6 set).
census_options_of() {
    case $1 in
        p6opaque-*) echo --ops=p6opaque ;;
    esac
}

cd "$root"
if [ -z "$compare_only" ]; then
    mkdir -p "$out"
    for side in base head; do
        if [ "$side" = base ]; then prefix=$base; else prefix=$head; fi
        probe "$side" "$prefix"
        for program in $programs; do
            for setting in $settings; do
                i=1
                while [ "$i" -le "$runs" ]; do
                    echo "diff.sh: $side $program $setting run $i (load $(cut -d' ' -f1 /proc/loadavg))" >&2
                    if [ "$setting" = spesh ] && has_census "$program"; then
                        spesh_log_file=$out/$side-$program-$setting-$i.spesh.log
                    fi
                    # shellcheck disable=SC2046
                    run_one "$prefix" "$setting" "$out/$side-$program-$setting-$i" $(command_of "$program")
                    if [ -n "$spesh_log_file" ]; then
                        # shellcheck disable=SC2046
                        if ! python3 "$spesh_census" "$spesh_log_file" "$(census_source_of "$program")" $(census_options_of "$program") > "$out/$side-$program-$setting-$i.census"; then
                            echo "diff.sh: spesh-census.py failed on $spesh_log_file" >&2
                            exit 4
                        fi
                        if [ ! -s "$out/$side-$program-$setting-$i.census" ]; then
                            echo "diff.sh: the census of $side $program run $i is empty (no routine of the program was specialised, or the log $spesh_log_file was not written)" >&2
                            exit 4
                        fi
                        rm -f "$spesh_log_file"
                        spesh_log_file=
                    fi
                    i=$((i + 1))
                done
            done
        done
    done
else
    # The undefined-* and model-* files are this pass's findings: one left by
    # an earlier pass would be read below as if this pass had written it.
    rm -f "$out"/undefined-*.txt "$out"/model-*.txt
    for side in base head; do
        for program in $programs; do
            for setting in $settings; do
                i=1
                while [ "$i" -le "$runs" ]; do
                    [ -e "$out/$side-$program-$setting-$i.out" ] || usage "$out/$side-$program-$setting-$i.out missing"
                    if [ "$setting" = spesh ] && has_census "$program"; then
                        [ -e "$out/$side-$program-$setting-$i.census" ] || usage "$out/$side-$program-$setting-$i.census missing"
                        if [ ! -s "$out/$side-$program-$setting-$i.census" ]; then
                            echo "diff.sh: the census of $side $program run $i is empty ($out/$side-$program-$setting-$i.census)" >&2
                            exit 4
                        fi
                    fi
                    i=$((i + 1))
                done
            done
        done
    done
fi

# Repeatability, per side.
for side in base head; do
    for program in $programs; do
        for setting in $settings; do
            i=2
            while [ "$i" -le "$runs" ]; do
                if ! cmp -s "$out/$side-$program-$setting-1.out" "$out/$side-$program-$setting-$i.out"; then
                    echo "diff.sh: $side not repeatable ($program, $setting): run 1 against run $i, first difference at" >&2
                    first_diff "$out/$side-$program-$setting-1.out" "$out/$side-$program-$setting-$i.out" >&2
                    exit 2
                fi
                if [ "$setting" = spesh ] && has_census "$program" &&
                    ! cmp -s "$out/$side-$program-spesh-1.census" "$out/$side-$program-spesh-$i.census"; then
                    echo "diff.sh: $side not repeatable (the spesh census of $program): run 1 against run $i, first difference at" >&2
                    first_diff "$out/$side-$program-spesh-1.census" "$out/$side-$program-spesh-$i.census" >&2
                    exit 2
                fi
                i=$((i + 1))
            done
        done
    done
done

# The serialization cross-read: each side reads what the other wrote.
for serial_program in $serial_programs; do
    for setting in $settings; do
        for side in base head; do
            sed -n 's/\.roundtrip: /.read: /p' "$out/$side-$serial_program-$setting-1.out" > "$out/$side-$serial_program-$setting.expect"
            echo "done: $(wc -l < "$out/$side-$serial_program-$setting.expect" | tr -d ' ')" >> "$out/$side-$serial_program-$setting.expect"
        done
        for side in base head; do
            if [ "$side" = base ]; then prefix=$base other=head; else prefix=$head other=base; fi
            if [ -n "$compare_only" ]; then
                [ -e "$out/$side-$serial_program-read-$setting.out" ] || usage "$out/$side-$serial_program-read-$setting.out missing"
                continue
            fi
            echo "diff.sh: $side reads the serialization of $other, $serial_program, $setting (load $(cut -d' ' -f1 /proc/loadavg))" >&2
            run_one "$prefix" "$setting" "$out/$side-$serial_program-read-$setting" \
                "$nqp" "$(serial_source_of "$serial_program")" --read="$out/$other-$serial_program-$setting-1.out"
        done
    done
done

# only_listed PROGRAM A B: succeeds when A and B have the same number of
# lines, at least one line differs, and every line that differs has the same
# case name in both and that name is listed for PROGRAM in
# undefined-lines.txt; it then prints those lines with both values. Fails,
# printing nothing, otherwise (also when no line differs although the bytes
# do: a missing final newline).
only_listed() {
    awk -v P="$1" -v L="$undefined_list" -v A="$2" -v B="$3" '
        function name(s,  i) { i = index(s, ": "); return i ? substr(s, 1, i - 1) : s }
        function show(s) { return length(s) > 300 ? substr(s, 1, 300) "... (" length(s) " characters)" : s }
        FILENAME == L { if ($0 !~ /^#/ && $1 == P) { sub(/^[^ ]+ /, ""); listed[$0] = 1 } next }
        FILENAME == A { a[FNR] = $0; n = FNR; next }
        { m = FNR
          if (FNR > n) { bad = 1; exit }
          if (a[FNR] != $0) {
              if (name(a[FNR]) != name($0) || !(name($0) in listed)) { bad = 1; exit }
              d[++k] = sprintf("  %s\n    base: %s\n    head: %s", name($0), show(substr(a[FNR], length(name($0)) + 3)), show(substr($0, length(name($0)) + 3)))
          } }
        END { if (bad || m != n || k == 0) exit 1; for (i = 1; i <= k; i++) print d[i] }
    ' "$undefined_list" "$2" "$3"
}

# Fidelity.
differ=0 undefined=0
for program in $programs; do
    for setting in $settings; do
        if ! cmp -s "$out/base-$program-$setting-1.out" "$out/head-$program-$setting-1.out"; then
            if only_listed "$program" "$out/base-$program-$setting-1.out" "$out/head-$program-$setting-1.out" > "$out/undefined-$program-$setting.txt"; then
                undefined=$((undefined + $(grep -c '^  [^ ]' "$out/undefined-$program-$setting.txt" || :)))
                # The head's value on each such line against the memmove model.
                if ! sed -n 's/^  \([^ ].*\)$/\1/p' "$out/undefined-$program-$setting.txt" |
                    xargs -d '\n' python3 "$memmove_model" "$program" "$out/head-$program-$setting-1.out" > "$out/model-$program-$setting.txt"; then
                    echo "diff.sh: base and head differ ($program, $setting) only in listed lines, but the head does not print what memmove gives on all of them:" >&2
                    grep -A2 '^MISMATCH' "$out/model-$program-$setting.txt" >&2 || cat "$out/model-$program-$setting.txt" >&2
                    differ=1
                fi
            else
                rm -f "$out/undefined-$program-$setting.txt"
                echo "diff.sh: base and head differ ($program, $setting), first difference at" >&2
                first_diff "$out/base-$program-$setting-1.out" "$out/head-$program-$setting-1.out" >&2
                differ=1
            fi
        fi
    done
done
for serial_program in $serial_programs; do
    for setting in $settings; do
        for side in base head; do
            if [ "$side" = base ]; then other=head; else other=base; fi
            if ! cmp -s "$out/$other-$serial_program-$setting.expect" "$out/$side-$serial_program-read-$setting.out"; then
                echo "diff.sh: $side does not read the serialization of $other as $other does ($serial_program, $setting), first difference at" >&2
                first_diff "$out/$other-$serial_program-$setting.expect" "$out/$side-$serial_program-read-$setting.out" >&2
                differ=1
            fi
        done
    done
done
# The spesh census: the head's against the base's.
for program in $census_programs; do
    if ! cmp -s "$out/base-$program-spesh-1.census" "$out/head-$program-spesh-1.census"; then
        echo "diff.sh: the spesh census of base and head differ ($program): the specialiser left or produced other instructions; first difference at" >&2
        first_diff "$out/base-$program-spesh-1.census" "$out/head-$program-spesh-1.census" >&2
        differ=1
    fi
done
# The settings of one side: the same lines. Each setting after the first is
# compared with the first (spesh against nospesh with the default list).
# how_differs SETTING: the words of the message for the first setting
# against SETTING.
how_differs() {
    if [ "$first_setting $1" = "spesh nospesh" ]; then
        echo "with the specialiser and without it"
    else
        echo "with the settings $first_setting and $1"
    fi
}
for side in base head; do
    for program in $same_setting_programs; do
        for setting in $settings; do
            [ "$setting" != "$first_setting" ] || continue
            if ! cmp -s "$out/$side-$program-$first_setting-1.out" "$out/$side-$program-$setting-1.out"; then
                echo "diff.sh: $side prints different lines $(how_differs "$setting") ($program), first difference at" >&2
                first_diff "$out/$side-$program-$first_setting-1.out" "$out/$side-$program-$setting-1.out" >&2
                differ=1
            fi
            case " $serial_programs " in
                *" $program "*)
                    if ! cmp -s "$out/$side-$program-read-$first_setting.out" "$out/$side-$program-read-$setting.out"; then
                        echo "diff.sh: $side prints different lines $(how_differs "$setting") (the cross-read of $program), first difference at" >&2
                        first_diff "$out/$side-$program-read-$first_setting.out" "$out/$side-$program-read-$setting.out" >&2
                        differ=1
                    fi ;;
            esac
        done
    done
done
[ "$differ" = 0 ] || exit 1
if [ "$undefined" != 0 ]; then
    accepted=$(cat "$out"/model-*.txt | grep -c '^accepted without a model check' || :)
    echo "diff.sh: differs only in undefined self-splice lines, and equals memmove there ($undefined differing lines over the programs and settings, all listed in tools/bench/repr/undefined-lines.txt; $((undefined - accepted)) of them equal to memmove-model.py's memmove result, $accepted accepted without a model check, named below; everything else and the cross-read identical). Record this and put it to the user:" >&2
    for program in $programs; do
        for setting in $settings; do
            if [ -s "$out/undefined-$program-$setting.txt" ]; then
                echo "$program, $setting:" >&2
                cat "$out/undefined-$program-$setting.txt" >&2
                echo "$program, $setting, the head against the memmove model:" >&2
                sed 's/^/  /' "$out/model-$program-$setting.txt" >&2
            fi
        done
    done
    exit 3
fi

summary=
for program in $programs; do
    for setting in $settings; do
        summary="$summary $program/$setting $(wc -l < "$out/base-$program-$setting-1.out" | tr -d ' ')"
    done
done
census_summary=
for program in $census_programs; do
    census_summary="$census_summary $program $(wc -l < "$out/base-$program-spesh-1.census" | tr -d ' ')"
done
if [ "$settings" = "spesh nospesh" ]; then
    same_setting_words="the two settings print the same lines"
elif [ "$settings" = "$first_setting" ]; then
    same_setting_words="one setting, $settings: no two settings to compare"
else
    same_setting_words="the settings $settings print the same lines"
fi
echo "diff.sh: identical ($runs runs a side; lines:$summary; cross-read identical${census_summary:+; spesh census identical, lines:$census_summary}${same_setting_programs:+; $same_setting_words})" >&2
exit 0
