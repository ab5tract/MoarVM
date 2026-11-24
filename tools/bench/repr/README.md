# tools/bench/repr: the VMArray differential programs and their runner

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
| `diff.sh` | The runner: each program K times (default 3) per side and per spesh setting, repeatability of each side, base against head, and the serialization cross-read (each side deserializes what the other serialized). Exit 0 identical, 1 base and head differ (first differing line named), 2 a side is not repeatable, 3 base and head differ only in lines listed in `undefined-lines.txt` and the head prints the memmove result on each of them (`memmove-model.py`; a listed line the model does not cover is named as accepted without a model check; every such line printed with both values and the model's verdict; a head value off the model is exit 1; the list is empty at present, so every difference is exit 1), 4 a run failed, wrote to stderr or a side did not load the libmoar under its prefix, 64 misuse (including prefixes of unequal length). The caller's `MVM_*`, `RAKUDO_*`, `NQP_*`, `RAKU_*`, `PERL6*` variables and `RAKULIB` are removed from the runs. `--compare-only --out=DIR` repeats the checks on outputs already there, after deleting the `undefined-*.txt` and `model-*.txt` files an earlier pass left. `--help` prints the details. |

Every output line is `<case name>: <result>`; a caught exception prints
`<case name>: DIED <message>`. The case name says which kind and which
operation; a differing line therefore names what to look at. Nothing printed
varies from run to run: no addresses, no object ids, no hash order, no
timings.

## Running

    tools/bench/repr/diff.sh --base=/tmp/claude-1000/va-c-base \
        --head=/tmp/claude-1000/va-n-base --out=<fresh directory>

A side is chosen by `LD_LIBRARY_PATH=<prefix>/lib`; the nqp programs run
through `/tmp/claude-1000/tune-zig-prefix/bin/nqp-m` and the Raku one through
the in-tree `rakudo-m` with `RAKUDO_NO_PRECOMPILATION=1` (`--nqp=`,
`--rakudo=` override). The two settings are `spesh` (`MVM_SPESH_DISABLE`
unset, `MVM_SPESH_BLOCKING=1`) and `nospesh` (`MVM_SPESH_DISABLE=1`).
`MVM_SPESH_BLOCKING=1` makes the program wait for the specializer, so that
which code runs specialized and compiled is the same every run; the control's
output was also the same without it. A full run of the control against itself
takes a little over three minutes (189 s as recorded).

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
