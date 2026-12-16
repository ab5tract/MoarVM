# tools/bench/repr: the REPR differential programs and their runner

Three sets of programs: the VMArray set (below), the P6 family set (P6int,
P6num and P6str; the section "The P6 family set") and the P6opaque set (the
section "The P6opaque set"). `diff.sh` runs one set, or the first two
together.

## The VMArray set

Evidence machinery of the VMArray REPR port
(`traces/llm/specs/2026-11-16-zig-vmarray-repr-design.md`, section 7, items 2
and 3). The port has no line-by-line correspondence with
`src/6model/reprs/VMArray.c` to review, so identical behaviour rests on these
programs printing the same bytes on both builds. What the C array prints, the
coverage reached and the cases left out are recorded in
`traces/llm/bench/va-differential.md`; the control's raw outputs are in
`traces/llm/bench/va-differential-raw/`.

| File | What it is |
|---|---|
| `vmarray-diff.nqp` | The nqp half of the differential program. Twelve slot kinds with storage (OBJ, STR, I64, I32, I16, I8, U64, U32, U16, U8, N64, N32; the sized ones made with `nqp::newtype(..., 'VMArray')` and `nqp::composetype`), each through: `atpos`/`bindpos`/`push`/`pop`/`shift`/`unshift`/`setelems`/`elems`, growth through every branch of the policy and the size limit, `splice` (insert, delete, replace, from another kind, from itself), `slice`, `clone`, the multi-dimensional ops, `writeint`/`readint`/`writenum`/`readnum` at every size and endianness, every typed op with every register kind (the mismatches, and the state they leave), the integer and num boundary values, iteration, argument flattening, `join`, `existspos`. Then the six kinds without storage (4-, 2- and 1-bit element types; their compose is refused now and each of their cases prints the message), arrays whose type is composed for the first time while they have elements (and the refused second composes), the cases the cfix fixes made drivable (`cfix.*`), the collector's view (`nqp::force_gc`), hot loops, and megamorphic subs that reach the `MVM_VMArray_at_pos_*` entry points from compiled code. About 10,000 lines of output. |
| `vmarray-diff.raku` | The Raku half: what nqp cannot reach. `nqp::atposref_*` and `nqp::multidimref_*` (native references), the atomic operations on a position (`nqp::cas_i`, `nqp::atomicload_i`, ... and the `⚛` operators on an `atomicint` array), and the arrays as Rakudo uses them: `array[int8]` to `array[uint64]`, `array[num32]`, `array[num64]`, `array[str]`, `buf8` to `buf64`, `blob8` to `blob64` (with every `read-*`/`write-*` method), and the reified `IterationBuffer` inside an `Array`. About 2,500 lines. |
| `vmarray-serial.nqp` | The serialization record: one serialization context per case, an empty, a 3-element, a shifted and a 10,000-element array of each of 16 kinds, printed as hex (`<case>.blob`), with the string heap (`<case>.strings`) and the array as deserialized in the same process (`<case>.roundtrip`). `--read=FILE` deserializes the blobs in another run's output and prints `<case>.read` lines; `sed -n 's/\.roundtrip: /.read: /p' FILE` is what a correct reader prints. |
| `vmarray-devirt.nqp` | Ten lines of output for one purpose: the "Index out of bounds" errors of `vmarray_at_pos_int64` and `vmarray_bind_pos_int64`, the two functions the JIT calls directly. Only this program's shape was found to reach them (see its header); do not reshape it without measuring again. |
| `undefined-lines.txt` | The output lines (`<program> <case name>`) whose value in C is undefined, which `diff.sh` reads for exit 3. Empty (a header only) since the C array defines a splice of an array into itself (upstream b2cbdc57c, 6ee35f98a, 5febdef32): the 195 self-splice lines of the eleven kinds the C copied with an overlapping `memcpy` that it listed until then are compared like every other line. The mechanism is kept for a future undefined case. |
| `memmove-model.py` | `memmove-model.py PROGRAM OUTPUT NAME...`: whether the lines `NAME...` of `OUTPUT` print what the fixed `asplice` gives for a splice of an array into itself (memmove semantics in the last copy, no offset-0 start adjustment: the result of splicing from a clone). A copy of the model in `traces/llm/bench/va-differential-raw/selfsplice.py` (which derived the old entries of `undefined-lines.txt`), extended to start from given slots, so that it also covers the two splices of `<kind>.selfsplice.twice`, to render a whole output line as the program's `d()` prints it, and without the old offset-0 adjustment. It covers the diff-nqp `<kind>.selfsplice.*` lines and the diff-raku self-splices (`nqp::splice($a, $a, 3, 0)` on each type's six values, and the two splices of `array.reified.splice`); a name it does not model is named as "accepted without a model check". A case name printed twice in `OUTPUT`, or a `NAME` given twice, is refused (exit 64). `diff.sh` runs it only on listed lines, so with the list empty it is a check run by hand (its header shows how). |
| `diff.sh` | The runner: each program K times (default 3) per side and per spesh setting (`--settings`, below), repeatability of each side, base against head, and the serialization cross-read (each side deserializes what the other serialized); for the P6 family and P6opaque sets also the spesh census of each side and the settings of each side against each other (below). Exit 0 identical, 1 base and head differ (first differing line named; for the P6 and P6opaque sets also a differing census line, or a program that prints different lines with two settings), 2 a side is not repeatable (its outputs, or its censuses), 3 base and head differ only in lines listed in `undefined-lines.txt` and the head prints the memmove result on each of them (`memmove-model.py`; a listed line the model does not cover is named as accepted without a model check; every such line printed with both values and the model's verdict; a head value off the model is exit 1; the list is empty at present, so every difference is exit 1), 4 a run failed, wrote to stderr or a side did not load the libmoar under its prefix, 64 misuse (including prefixes of unequal length, and, without `P6_ALLOW_SAME_SIDE=1` in the environment, a `--base` and `--head` that are the same directory or whose `lib/libmoar.so` are the same library: the same sha256, or the same sha256 once the two prefix paths, which a build writes into its library, are blanked in both, as a head built with the base's options under another name has. A build compared with itself passes whatever it does, so the control run has to say that it means it). The caller's `MVM_*`, `RAKUDO_*`, `NQP_*`, `RAKU_*`, `PERL6*` variables and `RAKULIB` are removed from the runs. `--compare-only --out=DIR` repeats the checks on outputs already there, after deleting the `undefined-*.txt` and `model-*.txt` files an earlier pass left. `--help` prints the details. |

Every output line is `<case name>: <result>`; a caught exception prints
`<case name>: DIED <message>`. The case name says which kind and which
operation; a differing line therefore names what to look at. Nothing printed
varies from run to run: no addresses, no object ids, no hash order, no
timings.

## The P6 family set

Evidence machinery of the port of the three native box REPRs
(`traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md`, section 7,
items 2 and 3). What the C REPRs print, the coverage reached and the cases
left out are recorded in `traces/llm/bench/p6-differential.md` (raw outputs
in `traces/llm/bench/p6-differential-raw/`); the places where the widths of
one REPR, or two of the three REPRs, behave differently are listed in
`traces/llm/bench/p6-differences.md`.

| File | What it is |
|---|---|
| `p6int-diff.nqp` | P6int. `compose.*`: every legal width signed and unsigned, the C type codes -1 to -8, rejected values with the type used after the throw, values that fit or fail only after the narrowing to 16 bits, `integer` without `bits`, a compose without `integer` after a failed one (the spec is then made from the rejected width), the `unsigned` values, info of the wrong kind, second composes, and boxes read after their type is recomposed. `spec.*`: the primitive spec operations. `value.<type>.<value>.*`: `box_i` and `box_u` of 37 values into 18 types, read with `unbox_i`, `unbox_u`, `decont_i`, `decont_u`. `kind.*`: the operations P6int does not have. `intcache.*`, `isint.*`, `clone.*`. `opaque.*`: a P6opaque class with an attribute of every width and signedness between attributes of other kinds, bound and read with the signed and the unsigned operations, the sub-byte widths, an attribute type recomposed after the class was laid out, and `opaque.tracked.*` (a dispatcher that tracks a 64-bit attribute: the one reader of the storage spec inside the REPR data). `loop.*`: 120,000 iterations of box, unbox and decont per type, and of bind and read per attribute, as checksums; the box loops also count the boxes that have the type asked for, the pairs of `box_i` boxes of one small value that are one object (the int cache) and the values those hold. The int cache holds two of the program's types: BOOTInt, in the cache's first slot, and an own 64-bit type that the program makes the `int_box` of an HLL configuration of its own (`nqp::sethllconfig`), in the next slot (`intcache.*.own64.cached`, `loop.own64.cached`); nqp's `int` and another own 64-bit type are not in it (`loop.nqpint.cached`, `loop.own64.uncached`). |
| `p6num-diff.nqp` | P6num, the same plan: `compose.*` (32 and 64 bits, the C type codes -1 to -3, rejected and narrowed values, `float` without `bits`), `spec.*`, `value.<type>.<value>` (30 values, printed as the hex digits of their 64 bits, into six types), `kind.*`, `isnum.*`, `clone.*`, `opaque.*`, `loop.*`. |
| `p6str-diff.nqp` | P6str: `compose.*` (it does nothing), `spec.*`, `value.<type>.<value>` (13 strings: empty, short, combining characters, long ones in each storage form, the null string), `kind.*`, `isstr.*`, `clone.*`, `opaque.*`, `gc.*` (boxes held across collections; old objects given new strings through `bindattr_s`, which ends in `MVMP6str_set_str`, and through `bindattr` with a box, which ends in P6str's `copy_to`; the `overwritten` cases read only after the nursery has been written over, see "The collector cases" below), `loop.*`. A string prints as its length, first code points and SHA-1. |
| `p6-diff.raku` | The Raku half: `type.*` (Rakudo's native types and NativeCall's types with C type codes: spec and `nativesizeof`), `cstruct.*` (a CStruct class with a member of every native type between guard bytes, bound and read through both the signed and the unsigned operations; members with C type codes), `ref.*` (`nqp::getattrref_i`, `_u`, `_n`, `_s` on the attributes of an ordinary class, assigned and read through), `atomic.*`, `box.*` (Rakudo's Num and Str, whose value is a P6num and a P6str inside a P6opaque object), `native.variadic.*` (a P6int object as a variadic argument of the C library's `snprintf`: the one caller of `MVMP6int_is_unsigned`; the call is made, but the function's answer does not change what arrives, see the program), `loop.*`. It needs NativeCall: `diff.sh` passes `-I<rakudo>/lib` when the `rakudo-m` it runs has a `lib/NativeCall.rakumod` beside it. |
| `p6-serial.nqp` | The serialization record: one serialization context per case with a type and boxes of it (every P6int width and signedness, both P6num widths, a P6str type), boxes of nqp's own types, a list of boot-type boxes (written inline by the serializer), a P6opaque object with an attribute of every kind, and types a failed compose left at a width the deserializers reject or (P6num, the integer widths 1, 2, 4, 8 and 16) accept. Output and `--read=FILE` as in `vmarray-serial.nqp`; before it describes a context the reader asks for every object, collects, writes the nursery over and collects again (the deserialized objects are old and their strings young: P6str's `deserialize` and the inline boot box's `MVMP6str_set_str` need their write barriers for the description to come out). |
| `spesh-census.py` | `spesh-census.py SPESH_LOG PROGRAM_FILE [--ops=p6opaque]`: reduces the specialiser's log of one run (`MVM_SPESH_LOG`) to the census of the program's own routines, one line per box, unbox, decont and attribute instruction that the specialiser left or produced, with the comment the REPR's hook wrote on an instruction it rewrote, and `not rewritten, type <name>` on one a hook was asked about and left alone. `diff.sh --programs=p6` and `--programs=p6opaque` run it; "The spesh census" below. With `--ops=p6opaque` (what `diff.sh --programs=p6opaque` passes) it also keeps `const_i64`, `const_n64` and `const_s`, the constants P6opaque's hook leaves where it replaced an unbox of a known box by its value, `sp_getvc_o`/`sp_getvt_o`, the auto-vivifying reads the hook makes of an attribute read with a container or type object as its auto-viv value, and any instruction, whatever its name, that carries one of two comments of P6opaque's hook: `reprop <op> unsupported in P6Opaque <type>` (the hook was asked about an op it has no arm for, `elems`, `atpos_*`, `atkey_*`, `existskey` and the like through a delegate, and left it) or `unboxed literal string` (the unbox of a known string box, folded into `sp_getspeshslot`); without `--ops` the output is what it was. |
| `p6-box-bench.nqp` | Not a differential program: the throughput of box, unbox and attribute bind and read, one line per kind (`<kind> <seconds>`). `traces/llm/bench/p6-bench-driver.sh BASE HEAD ROUNDS` runs it on two prefixes, interleaved and pinned to one CPU; the control against itself, and how far a kind's time moves from run to run (5 to 10 percent, pinned), is in `traces/llm/bench/p6-bench-control.md`. Because of that, the comparison of the Zig REPRs with the C ones (`traces/llm/bench/p6-bench.md`; `traces/llm/bench/p6-bench-raw/bar.py CONTROL_DIR RUN_DIR` reads a run against the per-kind bar) also has the sums of kinds (`traces/llm/bench/p6-bench-raw/group-spread.py DIRECTORY`) and, per kind, the user-space instruction count of one process under `perf stat`, which repeats to a few hundredths of a percent: `traces/llm/bench/p6-bench-instructions.sh OUT_DIR BASE HEAD RUNS`. A kind is named on the command line to run it alone (`nqp-m tools/bench/repr/p6-box-bench.nqp attr_i8_read`). |

In these programs a box that is read is first put into an array and taken
out again (`hide`), and the loops call one small routine per operation. The
reason is OB29 (`traces/llm/bench/cfix-open-bugs.md`): the specialiser
replaces an unbox of a box made in the same routine by the value that went
in, whatever the width of the box type, so a narrow box read directly prints
one value when specialised and another when not. That is in
`src/spesh/optimize.c`, the same on both builds; the programs keep it out of
their output so that the two spesh settings print the same lines.

Left out on purpose: a P6opaque class whose last attribute has 1, 2 or 4
bits (OB28: the attribute's byte is the first byte after the object), an
attribute whose type is recomposed wider than the class laid it out, an
attribute whose type a failed compose left with one width in the storage
spec and another in the REPR data (OB30: P6opaque's spesh hook goes by the
spec and P6int's functions by the REPR data, so the value read depends on
whether the routine is specialised;
`traces/llm/bench/ob-repro/OB30-attribute-width-spec-against-repr-data.nqp`),
a dispatcher that tracks an attribute narrower than 64 bits (OB31: it reads
64 bits), and whether two `box_u` boxes of one small value are one object
(the interpreter's `box_u` never uses the int cache and `sp_fastbox_u_ic`
does: D9 of `p6-differences.md`; the census has the instruction).

### The spesh census

The programs print values. A REPR whose spesh hook rewrote an instruction
the C leaves alone, chose another instruction, passed another int cache slot
or dropped a rewrite can print the same values. So `diff.sh --programs=p6`
runs every spesh-setting run of the four differential programs with
`MVM_SPESH_LOG`, `diff.sh --programs=p6opaque` every one of the five
P6opaque programs but `p6opaque-serial.nqp` (reduced with
`--ops=p6opaque`), and `spesh-census.py` reduces the log to
`<side>-<program>-spesh-<i>.census`: for each specialisation of a routine
of the program, in the log's order, one line per instruction of interest,

    census_i64_box_i #1: sp_fastbox_i r2(2), liti16(32), sslot(0), liti16(24), r1(1) # box_i into a i64
    census_bootint_box_i #1: sp_fastbox_i_ic r2(2), liti16(32), sslot(0), liti16(24), r1(1), liti16(0) # box_i into a BOOTInt
    census_own64_cached_box_i #1: sp_fastbox_i_ic r2(2), liti16(32), sslot(0), liti16(24), r1(1), liti16(1) # box_i into a own64_cached
    census_i8_box_i #1: box_i r2(2), r1(1), r0(2) # not rewritten, type i8
    census_i8_unbox_i #1: sp_get_i8 r2(1), r1(2), liti16(24) # JIT: bailed completely because of <sp_get_i8> # unbox_i from a i8

(lines of the control's census, `traces/llm/bench/p6-differential-raw/p6int.census`;
operands as the log prints them: the object size, the spesh slot of the
STable, the offset of the value and, for the `_ic` forms, the int cache slot
of the type, 0 for BOOTInt and 1 for the program's own cached type; the
comment is the hook's own, with the JIT's on the same instruction before it;
a general instruction that is still there names the type the specialiser
knew for it, which is the evidence that the hook was asked and did nothing). The loops of
the nqp programs are compiled once per type from a text in which every
routine is named `census_<type>_<operation>`, so a census line is keyed by
the name the program gave the type; routines of the program file itself are
keyed `<name>@<line>`. Nothing in a census is an address. The K censuses of
a side must be equal (exit 2 if not) and the base's equal to the head's
(exit 1, first differing line named). An empty census is a failed run (exit
4), with `--compare-only` too. The log is deleted once reduced, and also
when the run or the script fails before that; `P6_KEEP_SPESH_LOG=1` in the
environment keeps the log of a failed run in `--out`.

### The two settings

Each P6 program, and each P6opaque program but `p6opaque-serial.nqp`,
prints the same lines with the specialiser and without it, by
construction, and `diff.sh` holds each side to that: the first output of
every setting of `--settings` must equal the first output of the list's
first setting (exit 1 naming the first line that differs; with the
default list, `<side>-<program>-spesh-1.out` against
`<side>-<program>-nospesh-1.out`), and likewise the cross-read outputs of
`p6-serial.nqp`. The VMArray set is not held to it (`*.mega.*`).

### The collector cases

A reference the collector was not told about (a store without the write
barrier, an object whose mark skips it) is not wrong at once: it points at
the place the string had in the nursery before the collection, and that
place keeps its bytes until something else is allocated there. A case that
collects and reads straight away passes on such a build. The `overwritten`
cases of `p6str-diff.nqp` and the reader of `p6-serial.nqp` therefore
collect, allocate about 70 MB of objects (more than four nurseries of the
default 16 MB), collect again and only then read. Which deliberate defect in
`P6str.c` each of them catches was checked on mutated builds:
`traces/llm/bench/p6-differential.md`, "The mutation check".

## The P6opaque set

Evidence machinery of the P6opaque REPR port
(`traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md`, section 2). What
the C REPR prints, the hook arms and the throw sites each program reaches,
and the cases left out are recorded in `traces/llm/bench/po-base.md` (raw
outputs in `traces/llm/bench/po-raw/base/`).

| File | What it is |
|---|---|
| `p6opaque-attrs.nqp` | Attributes. Hand-made classes (`nqp::composetype`) laid out four ways: one class, a parent and a child, two parents (the MI flag), and an nqp class with hints. Per layout, every attribute kind (object, int8 to int64, uint8 to uint64, num32, num64, str, a flattened P6bigint) bound with each value of its kind and read with every read op, a patterned bind, a clone, boxed reads and `bindattr` of a box, the hinted ops, the refusals (a mismatched box, a type object, the wrong kind, an unknown attribute). Replaced bodies: an object reblessed through six mixins, a collection after each, then every attribute read. OB67: a container object reblessed and read in a loop. `loop.*`: 100,000 or more binds and reads per attribute, compiled once per attribute from a text in which every routine is named `census_<layout>_<attribute>_<operation>`, as checksums (nums as the hex digits of their bits); object creation loops. |
| `p6opaque-autoviv.nqp` | Auto-vivification from a list, a hash, a P6opaque template object and a type object, on a plain and a mixin type, `attrinited`; the atomic attribute operations (`casattr`, `atomicbindattr`, the integer ones; their refusals), from four threads with only the totals printed; the vivifying read in loops (plain, mixin, reblessed, an nqp class). |
| `p6opaque-box.nqp` | Box targets (`is box_target`): int, uint, int and uint together, num, str, a P6bigint, and their combinations, each boxed and read with every unbox op; the unsigned edges (0, 2**31, 2**63, 2**64-1 and what each read gives) and the negatives into a uint, once and in loops of 100,000 (`uint.negative.*`: -1 wraps, -2**31 and below are refused); a big integer box's int cache arm (M10); the refusals; positional and associative delegates, and their natives; loops per box type, and per delegate type loops of the delegated operations (`loop.del.*`), which the hook leaves with its default arm's comment. An `unbox_i` or `unbox_u` of a type object prints `refused` without the message, whose wording differs between the settings and is not P6opaque's; its other reads print their message, which is one text on every setting. |
| `p6opaque-mixin.raku` | The Raku half: roles mixed into a class with `does` and `but`, a collection between each, every attribute read after; `Int`, `Num` and `Str` mixins (the box reads through the replaced body); loops over constants, so that the hook's literal arms appear in the census. |
| `p6opaque-serial.nqp` | The serialization record: one context per case (every attribute kind, inheritance, two parents, auto-viv values, each box type, delegates, a reblessed object and a mixin object, objects that refer to each other, a class without attributes, and an uncomposed type, refused by the writer). Output and `--read=FILE` as in `vmarray-serial.nqp`; a P6opaque object prints as its attributes read through the layout its case declares, and its unboxes. |
| `p6opaque-errors.nqp` | One case per `MVM_exception_throw_adhoc` site of `P6opaque.c` that a program can reach, with the message; the deserializer's sites through blobs that the program crafts from one it serialized (a row parser and writer for the REPR data; see its header). The record lists the sites no program can reach and why. |

The five programs other than `p6opaque-serial.nqp` are run with the
specialiser's log on the `spesh` setting and reduced to a census
(`spesh-census.py --ops=p6opaque`), and each is held to printing the same
lines on every setting of the run. The port was compared on all four
settings (`--settings="spesh nospesh spesh-async nojit"`); until its hook
existed, on `nospesh` alone, since a table without a hook changes the
census.

What the census cannot show: an arm of the hook that declines without a
comment writes nothing, and the arms for a big integer as a uint box
target are reached by no program (compose never makes that slot and the
reader refuses it), so those are held by the unit tests of
`src/zig/6model/test/p6opaque_test.zig` only. Which arms each program
reaches, counted from the specialiser's whole log, is
`traces/llm/bench/po-base.md` section 10.5 (its `coverage.sh`).

A census line that differs in one of the three blocks `run_threads` starts
in `p6opaque-autoviv.nqp` (`<block>@300`, `<block>@306`, `<block>@317`:
four threads specialise them, and what the specialiser saw can depend on
which thread got where first) is run again before it is read as a
difference of the hook. A hook's difference repeats and shows in the
single-threaded routines too; a timing difference does not repeat.

## Running

    tools/bench/repr/diff.sh --base=/tmp/claude-1000/va-c-base \
        --head=/tmp/claude-1000/va-n-base --out=<fresh directory>

`--programs=vmarray` (the default) runs the VMArray set, `--programs=p6` the
P6 family set (five programs and the cross-read of `p6-serial.nqp`),
`--programs=p6opaque` the P6opaque set (six programs and the cross-read of
`p6opaque-serial.nqp`), `--programs=all` the VMArray and the P6 family sets,
as before the P6opaque set was added. The exit codes are the same for every set; 3 can only
come from the VMArray set (the P6 and P6opaque sets have no line in
`undefined-lines.txt`). The P6 family's comparison, the control
(`-Dzig-reprs=VMArray`: the three box REPRs in C) against
`-Dzig-reprs=VMArray,P6int,P6num,P6str` (all of them in Zig; that was the
default build then, and the default has P6opaque in Zig too since its port
was committed), both sets:

    P=$PWD/.superpowers/p6
    tools/bench/repr/diff.sh --programs=all --base=$P/p6-c-base --head=$P/p6-n-base --out=<fresh directory>

and the control against itself:

    P=$PWD/.superpowers/p6/p6-c-base
    P6_ALLOW_SAME_SIDE=1 tools/bench/repr/diff.sh --programs=all --base=$P --head=$P --out=<fresh directory>

(`P6_ALLOW_SAME_SIDE=1` because both sides are one directory: without it
that is refused with exit 64, and so is a head whose `libmoar.so` is the
base's under another name. The P6 set alone took 231 s as recorded, the
VMArray set 191 s; the P6 set writes the specialiser's log of every
specialised run of four programs into `--out`, about 1 GB for the Raku
program, and deletes it once it is reduced to the census, so `--out` should
be on a disk, not in a memory file system.)

A side is chosen by `LD_LIBRARY_PATH=<prefix>/lib`; the nqp programs run
through `/tmp/claude-1000/tune-zig-prefix/bin/nqp-m` and the Raku one through
the in-tree `rakudo-m` with `RAKUDO_NO_PRECOMPILATION=1` (`--nqp=`,
`--rakudo=` override). That nqp path is a symbolic link to the runner
`.superpowers/p6/runner` of the checkout; `systemd-tmpfiles-clean` removes
it once it is ten days old, and every run then fails at the first probe.
Make it again with `ln -s <MoarVM>/.superpowers/p6/runner
/tmp/claude-1000/tune-zig-prefix` (`traces/llm/bench/p6-prefixes.md`). `--settings="LIST"` names the settings, a blank
separated list of `spesh` (`MVM_SPESH_DISABLE` unset, `MVM_SPESH_BLOCKING=1`),
`nospesh` (`MVM_SPESH_DISABLE=1`), `spesh-async` (neither: the specialiser
runs beside the program, as in a normal run) and `nojit`
(`MVM_SPESH_BLOCKING=1 MVM_JIT_DISABLE=1`); the default is `spesh nospesh`,
the two settings used before the option existed, and with it every output
file is what it was. A setting may be named once; an unknown one is misuse
(exit 64). The census is made on the `spesh` setting only (none if it is not
in the list), and the same-lines check compares each setting's first output
with the first setting's. The P6opaque control against itself:

    P=$PWD/.superpowers/pb/po-r-base
    P6_ALLOW_SAME_SIDE=1 tools/bench/repr/diff.sh --programs=p6opaque --settings="spesh nospesh spesh-async nojit" --base=$P --head=$P --out=<fresh directory>

and P6opaque's comparison, the control (`-Dzig-reprs=VMArray,P6int,P6num,P6str`:
P6opaque in C) against the head (`-Dzig-reprs=VMArray,P6int,P6num,P6str,P6opaque`,
the default), each set in its own `--out`:

    P=$PWD/.superpowers/pb
    for set in p6opaque all; do
        tools/bench/repr/diff.sh --programs=$set --settings="spesh nospesh spesh-async nojit" \
            --base=$P/po-c-base --head=$P/po-o-base --out=<fresh directory for $set>
    done

With three runs a side and the four settings the P6opaque set took about
six minutes as recorded and `--programs=all` about sixteen
(`traces/llm/bench/po-evidence.md` section 5.3). The prefix names do not
say which REPRs a library has in Zig; its marker does
(`traces/llm/bench/po-raw/evidence/marker.py <prefix>/lib/libmoar.so`; the
`MVM_zig_repr_ops` paragraph of `docs/zig-build.md`).

`MVM_SPESH_BLOCKING=1` makes the program wait for the specializer, so that
which code runs specialized and compiled is the same every run; the control's
output was also the same without it. A full run of the VMArray set on the
control against itself takes a little over three minutes (189 s as
recorded).

One program by hand:

    LD_LIBRARY_PATH=<prefix>/lib /tmp/claude-1000/tune-zig-prefix/bin/nqp-m \
        tools/bench/repr/vmarray-diff.nqp > out.txt

## What a difference can mean

- A `DIED` message that differs, or a `DIED` where the control has a value:
  an exception path. The messages are the C array's and must be byte
  identical; roast matches on some.
- `*.kind.*.state` lines: what a rejected operation leaves behind (the C
  array grows before it checks the register kind in `push` and `bindpos`,
  decrements `elems` before it checks in `pop`, moves `start` before it
  checks in `unshift`). These are per-kind accidents the port keeps.
- `*.selfsplice.*`, `*.splice.self*` and `array.reified.splice`: a splice
  from the array itself. The C array defines it (upstream b2cbdc57c,
  6ee35f98a, 5febdef32): memmove on the block path, a backwards element
  loop when the target lies above the source (STR, and OBJ into a
  second-generation target), and no offset-0 start adjustment, so the result
  is the splice from a clone of the array. The Zig array does the same, so
  these lines are compared like every other line; `memmove-model.py`
  computes what they must print. (Until those fixes the C passed
  overlapping ranges to `memcpy` there, the Zig array used memmove
  semantics on purpose, and `diff.sh` exited 3 on the 390 lines that
  differed; `traces/llm/bench/va-fix-wave.md`.)
- `*.limit.*`: the message carries the slot count the growth policy computed,
  so a different number is a different policy.
- `*.mega.*` lines list every distinct result a megamorphic sub gave, in
  order of first appearance: with spesh the interpreter's message first, then
  the message of the `MVM_VMArray_at_pos_s`/`_o` entry point compiled code
  calls. They differ between the two settings by design.

## Left out on purpose

The C array panics the VM in these places, so no case goes there (the
reasons are in `va-differential.md` and `cfix-baseline.md`): a size request
that is under the limit but cannot be allocated, including a `writeint` at
an offset whose byte position wraps but whose element count stays within the
kind's size budget (malloc is asked for exabytes: "Memory allocation
failed").

What was left out until the cfix fixes (upstream 52aa25019, 007382664,
98a84053a, f8a955192, 27ebea0b8, fd53df2e0, 156957654, 2acff2df5, f3ff57945,
40b448381; traces/llm/bench/cfix-mirror.md) because the C crashed, aborted
or read memory it did not own is driven now, each a throw or a defined
result: growth to within 4096 of 2**64 elements on 8,192 or more slots
(`cfix.<kind>.setelems.wrap.*`), a splice from a non-empty object that is
not a VMArray (`cfix.<kind>.splice.fromhash.full*`, `cfix.shaped.*` in the
Raku half), splices into, out of and within an array of a kind without
storage (`<kind>.late.splice.*`), the cross-kind splices between the
reference kinds and the rest in both directions (`cfix.cross.*`), growing an
array back over the slot a rejected `pop` left, and a rejected `unshift`
after a shift (`cfix.<kind>.pop.rejected.regrow`,
`cfix.<kind>.unshift.rejected.shifted`, and the reference kinds' `*.state`
lines, which now grow back too), self-splices at offset 0 of shifted OBJ
and STR arrays and with counts over elems (`<kind>.selfsplice.shifted.*`),
`read_buf` past the window or beyond the storage and at offsets whose byte
position wraps (`<kind>.buf.readint.shifted.beyond`, `*.wrap.*`,
`cfix.buf*` in the Raku half), and `writeint` on an array of a kind without
storage (`<kind>.late.writeint*`).

Recomposing a type to another element kind is refused now (upstream
40b448381), so the cases that recomposed an int8 array type with a live
array to a kind without storage (`<kind>.recomposed.*`) make that array as
the one route left: an object array whose type is composed for the first
time while it has elements (`<kind>.late.*`, same operations, plus the
splices and `writeint`); `recomposed.i8.u8` and `recomposed.i64.n64` are
replaced by `recomposed.refused.<from>.<to>` (every pair of nine element
kinds: the message, and the live and a new array used as the old kind) and
`recomposed.same.kind`; `u4.recomposed.serialize` is `u4.late.serialize`.

Since the open-bugs fixes (traces/llm/bench/ob-fixes.md, "K and M"), compose
refuses an integer element type of fewer than 8 bits: "MVMArray: Cannot
compose an array of N-bit integers, element types need at least 8 bits". No
array of a kind without storage can be made any more. The cases above that
made one keep their names and now print that message: in `vmarray-diff.nqp`
the `<kind>.odd.*` cases (the compose is made inside each case until one
succeeds, plus a new `<kind>.odd.compose` line), the `<kind>.late.*` cases,
`u4.late.serialize` and the `recomposed.refused.*` pairs with `u4`; in
`vmarray-serial.nqp` the `u4.0` case, whose type is now made inside the
case's `try` (blob line `DIED <message>`, roundtrip and read `DIED no blob`).
The recompose refusal names a type without a debug name `<anon>` (it printed
`Type  is`).

Since "Y and Q" of the open-bugs fixes, a type object as the source of a
splice (any REPR) or as the array sliced from is refused before anything is
read from it ("MVMArray: Cannot splice from a type object", "... Cannot
slice from a type object"); before, the C read elems and slots from the
memory after the type object (a huge growth, a panic or a segfault), so no
case went there. They are driven now: `ob.typeobj.splice.<kind>.<source>.<count>`
(and `.empty`) and `ob.typeobj.slice.<kind>` in the nqp half, and
`ob.typeobj.buf.*` (`Buf.new(array[int])` and the other `int @values`
candidates that pass the type object on) in the Raku half. A rejected `push`
or `bindpos` (a register kind the slot kind refuses) no longer grows the
array: `ob.push.rejected.<kind>.<class>.*` and
`ob.bindpos.rejected.<kind>.<class>.<index>` print the message and the array
as it was (the `<kind>.kind.*.state` lines changed with it).

Since "W, V and H" of the open-bugs fixes, a write_buf that needs growth
grows the array to `offset + ceil(bytes / element size)` elements, not
`offset + bytes` (so the `<kind>.buf.writeint.grow.*`, `.end.*`, `.empty.*`
and `.writenum.grow.*` lines of the wider kinds changed), and the refusal of
an object or string array says "requires an integer or num type".
`ob.writebuf.growth.<kind>.f<flags>.<at offset|empty>` drive the growth for
1, 2, 4 and 8 bytes, `ob.writebuf.<buf type>.write-*` the Raku route. A hole
of an object array (a NULL slot left by setelems growth) is VMNull from pop
and shift too, as from atpos: `ob.holes.pop`, `ob.holes.shift` and
`ob.holes.stored` (the results stored into an old array across a
collection). deserialize refuses an element count over set_size_internal's
limit before allocating; no case here drives it (a crafted blob:
traces/llm/bench/ob-repro/OB18-deserialize-size.nqp and the unit test
"deserialize refuses a size it cannot allocate").

Since "Z" of the open-bugs fixes, growth within the storage (a setelems,
bindpos or write_buf past the end that needs no reallocation) zeroes the
slots it exposes. Before, it only set elems, and a buffer adopted with room
past elems (normalizecodes, the socket and process reads) or the slots a
splice at offset 0 that removes every element leaves behind came back:
`ob.adopted.setelems.normalizecodes` (and `.encode`, which reallocates, a
control), `ob.splice.clear.setelems.<kind>` and
`ob.splice.clear.bindpos.<kind>`, and with a push and a shift before a
growth past ssize (the move to start 0 plus a reallocation, which zeroed
the new room only from the old ssize until Task 5's fix round 1)
`ob.splice.clear.shift.setelems.<kind>` and
`ob.splice.clear.shift.bindpos.<kind>`. The C array printed the old
elements there, so these cases were not driven before.
