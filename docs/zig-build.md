# Building MoarVM with zig

An alternative to `perl Configure.pl && make` that needs only zig (0.17.1):

    zig build --prefix /abs/path/to/prefix install
    zig build unit-test       # unit tests of the build helpers (sources.list parser, version, config rendering) and of the JIT generators
    zig build check-jit-tools # diff the Zig JIT generators against the Perl originals (needs perl; exists only when the JIT is on)
    zig build test            # installs, then runs the installed moar: --version and the nqp stage0 smoke test
    zig build hash-bench -- --sizes=4,64,65  # the string hash table microbenchmark against this build's engine (tools/bench/hash-bench.sh runs it for both)
    zig build uni-bench -- --runs=3 --sample=256  # the unicode lookup tables (property, sequence, codepoint name, property value) benchmark against this build's engine; tools/bench/uni-bench.nqp is its nqp twin, tools/bench/hash-ab.sh --ladder=uni runs both
    zig build strategy-test -Dnqp-prefix=<P>  # the hashstrategy op tests on <P>/bin/nqp-m (needs an nqp that maps the op)

Options (`zig build --help` lists them):

| Option | Default | Meaning |
|---|---|---|
| `-Doptimize=` | `fast` | zig's standard optimisation mode: `debug`, `safe`, `fast` or `small` (`debug` for a -g3 style build) |
| `-Dtarget=` | generic x86-64 linux | only glibc `x86_64-linux` is supported so far |
| `-Dcpu=` | `x86_64_v3` on x86_64, else `baseline` | the AVX2 class (Haswell, Zen and later); `-Dcpu=baseline` for a generic x86-64 build (gcc's default), `-Dcpu=native` for the host CPU. The Perl build's `--march` (default `x86-64-v3` with `--cc=zig`) is the same knob |
| `-Djit=` | `true` on x86_64 | build the x86-64 JIT (DynASM via the zig-built minilua, tables from the Zig generators) |
| `-Dstatic=` | `false` | build `libmoar.a` instead of `libmoar.so` |
| `-Dmimalloc=` | `true`; `false` under `-Dasan` | use the bundled mimalloc |
| `-Dzstd=` | `true` | link the system libzstd for heap snapshot format 3 |
| `-Dnqp-stage0=` | `../src/vm/moar/stage0` | where `zig build test` finds nqp's stage0 bytecode |
| `-Dnqp-prefix=` | unset | prefix of an installed MoarVM and nqp (`<P>/bin/nqp-m`) for `zig build strategy-test`; when given, `zig build test` runs that step too |
| `-Dstrip=` | `true` unless `-Doptimize=debug` | strip symbols from libmoar's C objects and the Zig object; `false` keeps them for `perf report`/`perf annotate` (the generated code is the same) and keeps the debug info (DWARF 4, file and line) of the C and Zig objects, which valgrind's reports use |
| `-Dlto=` | `true` unless `-Doptimize=debug` | full link-time optimisation of libmoar together with the Zig object (`lto = .full` on both), so the LTO link binds the hash engine's exports locally and inlines the small ones (iteration); the lookup exports are still called directly; `false` links about three times faster (see "Hash engine") |
| `-Dhash-stats=` | `false` | diagnostic build with the hash engine's statistics compiled in (see "Statistics"); keeps debug info and forces `-Dstrip=false` |
| `-Duni-swiss=` | `false` | compile the Unicode hash tables' Swiss set (strategy 1 of `MVM_uni_hash_build_strategy`) into libmoar; no internal site uses it, so the shipped build leaves it out and strategy 1 throws; the uni benchmark needs it, unit tests always have it |
| `-Dgc-debug=` | `0` | `MVM_GC_DEBUG` 0..3 for the C sources and translate-c; 1 and up compile in the GC debug checks, the per-collection log (`$MVM_GC_LOG`) and the RSS pin (`$MVM_GC_DEBUG_RSS`) (see "Garbage collector") |
| `-Dnursery-size=` | `16777216` | `MVM_NURSERY_SIZE`, the maximum nursery size in bytes; small values stress the collector |
| `-Dzig-impl=` | `true` | compile the Zig implementations from the `[zig]` section of `build/sources.list` instead of the C files they replace |
| `-Dzig-gc=` | `true` | also compile the Zig garbage collector from the `[zig-gc]` section; `false` keeps `src/gc` in C while the other Zig implementations stay Zig (the control of every GC comparison); needs `-Dzig-impl=true`, and giving it with `-Dzig-impl=false` is a configure error (see "Garbage collector") |
| `-Dzig-reprs=` | `true` with the Zig collector | which Zig REPRs of the `[zig-reprs]` section of `build/sources.list` to compile instead of the C files they replace. Three forms: `true`, every line of the section; `false`, none, so those REPRs stay C while the collector and the other Zig implementations stay Zig; or REPR names separated by commas (`-Dzig-reprs=VMArray,P6int`), which builds the named REPRs in Zig and leaves the others C. It defaults to `false` when `-Dzig-impl` or `-Dzig-gc` is `false`, and anything but `false` with either of them off is a configure error: the Zig REPRs call the Zig collector directly. The section holds `VMArray`, `P6int`, `P6num`, `P6str` and `P6opaque`; see "REPRs" below for the names, the errors and the controls of a comparison |
| `-Ddebug-helpers=` | `false` | compile the debugger helpers of the Zig implementations. There is one: libmoar exports `MVM_dump_p6opaque(tc, obj)`, which prints a P6opaque object to stderr, when `-Dzig-reprs` selects P6opaque; where P6opaque is C the option adds nothing, since the zig build defines no `DEBUG_HELPERS` for the C files. The Perl build's `--debug` passes it to the zig build (see "The dump and `-Ddebug-helpers`") |
| `-Dasan=` | `false` | AddressSanitizer build: every C file is compiled with `-fsanitize=address -fno-omit-frame-pointer -g` and libmoar, `moar` and the test binaries link the shared runtime of `-Dasan-runtime`; turns mimalloc off (`-Dmimalloc=true` with it is a configure error), forces `-Dstrip=false`, keeps frame pointers; the Zig code is not instrumented; refused with `-Dstatic=true` (see "Memory checkers") |
| `-Dasan-runtime=` | the system clang's `libclang_rt.asan.so` | absolute path of the shared AddressSanitizer runtime for `-Dasan`: zig ships none. The default is what `clang -print-file-name=libclang_rt.asan.so` prints (then `libclang_rt.asan-<arch>.so`); giving it without `-Dasan` is a configure error |
| `-Dconfig-h=` | unset | path to an existing `gen/config.h` (the Perl build's `src/gen/config.h`) to build the Zig implementations against; only `zig build zig-objects` is supported with it |

Always pass an absolute `--prefix`: it is baked into the binary's RUNPATH,
into `nqp::backendconfig` and into `share/pkgconfig/moar.pc`. A relative
`--prefix` (or none) gives a relative RUNPATH entry (see "Zig 0.17" below).
The RUNPATH is `$ORIGIN/../lib` followed by `<prefix>/lib`.

## How it maps to the Perl build

| Perl build | zig build |
|---|---|
| `build/probe.pm` compiler probes | constants for clang plus a per-OS table in `build/zig/platform.zig` |
| `build/config.h.in` expanded by Configure.pl | same template rendered by zig's ConfigHeader step (`build/zig/config.zig`) |
| `build/config.c.in` | rendered by `build/zig/config.zig` into the zig cache |
| object lists in `build/Makefile.in` | `build/sources.list`, read by both Configure.pl and `build/zig/sources.zig` |
| `build/setup.pm` third-party rules, dyncall's `./configure` | `build/zig/thirdparty.zig` |
| `make install` | `zig build install` (`build/zig/install.zig`) |

## Coexisting with the Perl build in one checkout

`perl Configure.pl` writes `src/gen/config.h` and `src/gen/config.c` next to
the sources. Because `src/moar.h` includes `"gen/config.h"` with a quote
include, that file would shadow the header the zig build generates, so
`zig build` refuses to run while it exists and tells you to remove it:

    rm -f src/gen/config.h src/gen/config.c src/gen/config.o

Going the other way needs nothing: the zig build writes only under
`.zig-cache/` and the install prefix, and `perl Configure.pl` recreates its
files. Both builds compile the same `build/sources.list`.
The one exception to the refuse-to-run rule is `-Dconfig-h=src/gen/config.h`,
which tells `zig build zig-objects` to translate the Zig implementations
against the Perl build's own `config.h` (see "Zig implementations").

## JIT code generation

The Perl build runs three generators for the JIT; the zig build has
equivalents that need no Perl:

| Perl build | zig build |
|---|---|
| `3rdparty/dynasm/minilua` + `dynasm.lua` on `src/jit/x64/emit.dasc` | the same, with `minilua` built by zig (`build/zig/jit.zig`); output byte-identical |
| `tools/expr-template-compiler.pl` | `tools/zig/expr_template_compiler.zig`; output identical from line 2 |
| `tools/tiler-table-generator.pl` | `tools/zig/tiler_table_generator.zig`; identical after renumbering rulesets canonically (the Perl tool's numbering follows Perl hash order and differs between runs; `tools/canonicalize-tile-table.pl` applies the same renumbering to a Perl output) |

The generated `core_templates.h` and `tile_pattern.h` live in the zig cache
and are put on the include path ahead of `src/`, so Perl-generated copies
under `src/jit/` are ignored. `zig build test` additionally runs an nqp loop
with `MVM_SPESH_NODELAY=1 MVM_SPESH_BLOCKING=1 MVM_JIT_EXPR_ENABLE=1` which
exercises both JIT paths (the test asserts the program's result, not that
frames were compiled). That run is skipped when nqp's stage0 directory is
absent or with `-Djit=false`. `check-jit-tools` exists only when the JIT is on.

## Zig implementations

Parts of the VM are being ported to Zig, one C file at a time
(`traces/llm/specs/2026-11-02-zig-port-step0-design.md`). The
`[zig]` section of `build/sources.list` lists each Zig file and the C
files it replaces:

    [zig]
    src/zig/platform/time.zig: src/platform/posix/time.c
    src/zig/core/intcache.zig: src/core/intcache.c

All Zig files compile into one object, `moar_zig.o`, whose root is
`src/zig/root.zig`. They see the C API through `src/zig/moar.zig`, which
imports the translate-c output of `src/zig/moar_c.h` (a wrapper around
`src/moar.h` that neutralises C11 `_Atomic`, which Zig cannot express), and
which defines Zig equivalents of the macros translate-c cannot handle:
`stable`, `repr`, `objectBody`, `isConcrete`, `assignRef`, `root`/`rootN`.
`zig build unit-test` checks the translated struct layouts against the C
compiler and runs the shim tests against a real instance. The test binaries
linked against libmoar are compiled by LLVM in every mode: with
`-Doptimize=debug` Zig 0.17 would pick its self-hosted x86_64 backend, which
writes an extern thread-local of a shared library (libmoar's
`MVM_running_threads_context`) at the wrong address. The object
`moar_zig.o` is compiled by LLVM in every mode too
(`build/zig/zigimpl.zig`, `cfix-open-bugs.md` OB232). The self-hosted
backend's debug info refers to every function the object only declares,
glibc's `__assert_single_arg` among them (translate-c's `assert`), so the
Debug object left that symbol undefined in `libmoar.so` and gcc's link of a
Perl `--debug --zig` build's `moar` refused it. A definition does not fix
it: that backend does not make an export hidden, so libmoar would export a
name of glibc's. In Debug the object's three modules (the translated C,
`moar`, the root) are compiled without stack probes (`stack_check =
false`): LLVM's Debug code calls `__zig_probe_stack`, which is in Zig's
compiler-rt and not in gcc's link. The self-hosted backend emitted no
probes either, so a Debug build is checked as it was; the other modes keep
their default, and the fast object is byte for byte what it was.

The translation is done by the `translate_c` package
(`codeberg.org/ziglang/translate-c`, branch `zig-0.17.x`, pinned in
`build.zig.zon`), not by the compiler. The first build fetches it over the
network, once: the archive lands in the global cache
(`ZIG_GLOBAL_CACHE_DIR`, by default `~/.cache/zig`) and is unpacked into
`zig-pkg/` in the checkout (`--pkg-dir` or `ZIG_LOCAL_PKG_DIR` moves it);
later builds, including fresh checkouts on the same machine, work offline.
With no network and no cached package the build stops with a fetch error;
pre-seed `zig-pkg/` or the global cache from a machine that has it.

The C files stay in the tree and are still compiled with
`-Dzig-impl=false`. The Perl build gets the same object from

    perl Configure.pl --zig=/usr/bin/zig && make

which runs `zig build zig-objects -Dconfig-h=src/gen/config.h ...` from the
Makefile (the Zig code is then translated against the Perl build's
`config.h`). `--zig` is independent of `--cc=zig`, which selects zig as the
C compiler. `--zig-lto` (with `--zig` and `--cc=zig`) is the Perl build's
`-Dlto`: it adds `-flto` to the C compile and link flags and `-Dlto=true`
to the `zig build zig-objects` call. It is on by default when both are
given and `--debug` is not; `--no-zig-lto` turns it off. With any other
compiler it stays off (the Makefile passes `-Dlto=false`, because gcc
cannot link the LLVM bitcode object), and asking for it explicitly is
refused.

## Hash engine

The five hash tables of `src/core/` (`str_hash_table.c`, `ptr_hash_table.c`,
`fixkey_hash_table.c`, `index_hash_table.c`, `uni_hash_table.c`) have Zig
implementations under `src/zig/core/hash/`, one `[zig]` line each
(`str_exports.zig: src/core/str_hash_table.c` and so on). They share one
engine: `table.zig` (the policy layer, `Table(Spec)`, which owns the control
block, grows, migrates between tiers and publishes new blocks under the C
engine's safepoint discipline), `tier.zig` (tier sets) and the four tiers in
`tiers/`:

| Tier | Storage | Used by |
|---|---|---|
| `small.zig` | a flat array of entries in insertion order, each tagged with the top byte of its cached hash and found by a vector compare of the tags, up to `max_capacity` entries | the string table's first rung |
| `robinhood.zig` | the open-addressing Robin Hood table the C files implement today, with the same growth and probe-limit rules | the final rung of the default string ladder (set 0), and of the pointer, fixkey, index and Unicode tables |
| `swiss.zig` | Swiss-style 16-slot groups with a metadata byte per slot | the LOOKUP strategy (set 1) and the Unicode tables' Swiss set |
| `ordered.zig` | a dense entry array with a side index | the APPEND strategy (set 2) |

The strategy-to-tier mapping is in `docs/hash-strategies.md`.

A table is built on a *tier set*, a ladder of rungs with the entry count at
which each takes over. The string table (`str.zig`) builds on `standard`:
Small from 0 entries, Robin Hood from `small_threshold` entries, where
`small_threshold` is 64 (`str.zig`; chosen from a histogram of final table
sizes over the rakudo build and spectest, in which 99.7 percent of non-empty
tables hold at most 64 entries). The insert that takes a table past 64
migrates it into a Robin Hood block in one step. `large_only` (Robin Hood
from 0) is defined for a future pre-allocate-big hint and is not used yet.
The pointer, fixkey and index tables each use a single unsalted
Robin Hood rung (`only_rung` in `ptr.zig`, `fixkey.zig`, `index.zig`). The
Unicode table has two sets: `only_rung` (unsalted Robin Hood, the default)
and `swiss_rung` (Swiss groups, with the cached 32-bit hash widened to 64
bits), selected with `MVM_uni_hash_build_strategy` (strategy 0 or 1; 2 is
refused). Every internal Unicode site stays on the default; the table of
assignments is in `docs/hash-strategies.md`, "Internal tables".

The headers switch on `MVM_ZIG_IMPL`, which `config.h` defines to 1 when the
Zig implementations are built (`zig build` unless `-Dzig-impl=false`;
`perl Configure.pl --zig=PATH`) and leaves undefined otherwise. Under the
define `src/core/*_hash_table.h` declare the control structs incomplete and
`src/core/*_hash_table_funcs.h` declare the functions `extern` instead of
defining them inline, and the exports in `src/zig/core/hash/*_exports.zig`
provide them under the C names (plus `MVM_round_up_log_base2`). Without the
define the C files compile as before.

The exports are separate functions in libmoar, so without LTO every call
from the C code (the `MVMHash` REPR, the interpreter, spesh) is a call
through the PLT that the C compiler cannot inline. `-Dlto` (`--zig-lto`
with `--cc=zig` in the Perl build), on by default outside Debug builds,
links libmoar and the Zig object with
full LTO and gives the exports protected visibility: they stay in libmoar's
dynamic symbol table (`nm -D`), so the microbenchmark and anything else
outside libmoar still link against them, but calls from inside libmoar bind
to them locally (default-visibility symbols are interposable, and LTO keeps
calling them through the PLT). With that binding the LTO link inlines the
iteration exports (`next`, `current_nocheck`) into their callers. In one
set of interleaved runs, a Robin Hood iterate at the nqp level took
0.96-0.98 of the plain C engine's time with `-Dlto` and 1.06-1.07 without
it (1.03-1.04 against a C build that also uses LTO, inside the spread). The
lookup and delete exports are one large function each, so LTO mostly calls
them directly rather than inlining them: no PLT, but still a call. Lookup
and delete still run in 0.90-0.93 of the plain C engine's time under
`-Dlto` (0.95-0.98 of an LTO-built C engine).
`tools/check-lto-binding.sh <libmoar.so>` shows the binding: PLT calls to
`MVM_str_hash_*` (0 under LTO) and the call sites left of
`MVM_str_hash_fetch_nocheck`. Without `-Dlto` the exports have default
visibility and the link is unchanged. LTO also speeds up the C side (with
the C engine, the hash operations at the nqp level run in 0.94-0.96 of
their time without it). The link takes about three times as long (about a
minute against 20 seconds for `zig build install`); `-Dlto=false` buys that
time back, and Debug builds leave it off. It is on by default so that the
LTO path (protected exports, bitcode object) is the one every build
exercises rather than an option that drifts untested. gcc builds cannot
use it, because gcc cannot link the Zig object's LLVM bitcode. So
`--zig-lto` requires both `--zig=PATH` and `--cc=zig`; Configure.pl leaves
it off otherwise and refuses an explicit `--zig-lto`, naming the missing
one.

Two benchmarks compare the engines, both run by `tools/bench/hash-bench.sh`,
which writes `traces/llm/bench/hash-<date>.md` with the raw TSVs beside it:

    tools/bench/hash-bench.sh                       # the C-API microbenchmark, both engines
    tools/bench/hash-bench.sh --raku-c=$PC/bin/raku --raku-zig=$PZ/bin/raku
                                                    # plus tools/bench/hash-bench.raku on a Raku built on each engine

The microbenchmark is `zig build hash-bench` (sizes 4 to 1048576 around the
threshold, insert, lookup hit and miss, delete, iterate, the N-th insert at
the threshold, bytes allocated); the Raku script does the same on a `Hash`
and reports the peak-RSS delta. The script removes the Perl build's
`src/gen/config.{h,c,o}` before it starts.

Measured on 2026-11-02 after the tuning campaign (the full tables with
their spreads, and what each change did, are in
`traces/llm/plans/2026-11-02-zig-hash-tuning.md`, "Results"; the engine as
first written is measured in `2026-11-02-zig-hash-engine.md`). The
scoreboard is the nqp-level harness `tools/bench/hash-bench.nqp`
(`hash-bench.sh --nqp`), read from interleaved runs on the same binaries,
Zig time over C time, both engines built the same way: with LTO (the
default) and with `-Dlto=false`, from the same interleaved rounds after
LTO became the default (the per-cell tables are in
`traces/llm/bench/tuning-lto-default-nqp.md`):

| Operation | Small, LTO | Small, no LTO | Robin Hood, LTO | Robin Hood, no LTO |
|---|---|---|---|---|
| insert | 0.36-0.44 | 0.39-0.46 | 0.75-1.03 | 0.77-1.05 |
| lookup hit | 0.75-0.92 | 0.84-1.07 | 0.95-1.03 | 0.99-1.08 |
| lookup miss | 0.74-0.93 | 0.78-1.13 | 0.96-0.98 | 1.02-1.03 |
| delete | 0.74-0.95 | 0.75-1.05 | 0.95-0.97 | 0.97-0.99 |
| iterate | 0.56-0.65 | 0.64-0.72 | 1.02-1.04 | 1.03-1.07 |
| N-th insert | 0.24-0.62 | 0.26-0.70 | 1.06-1.16 | 1.00-1.10 |

Small is 16-64 entries, Robin Hood 65-16384 (N-th insert 128-16384; the
Robin Hood N-th insert ranges sit inside the C's own spread). Without LTO
five cells miss the 5 percent line in that run: the Small lookup miss at
63 and 64 entries (1.10 and 1.13), insert at 1024 (1.05) and the N-th
insert at 128 and 256 (1.10 and 1.09); with LTO every cell passes. Re-measured on the final bake-off branch (`traces/llm/bench/bakeoff-final-nqp.md`), the figures hold except that the N-th insert at 128 and 256 entries reads 1.07-1.12 with spreads no longer overlapping the C engine's (a tighter C side; unchanged against the branch base). Against a C engine built without LTO the default Zig
build reads lower still (Robin Hood lookups and delete 0.90-0.97, iterate
0.95-0.98).

The Small tier allocates 0.29-0.30 of the C engine's block. The insert that
migrates a table from Small to Robin Hood, the 65th, costs 0.54 of the C
engine's own resize at its 97th insert (about 1050 against 1940 ns). The
migration builds the Robin Hood block at the size the C engine uses for 65
entries (128 slots) and moves the entries in without looking them up, so
the Zig engine, like the C, then resizes at the 97th insert, at the C's
cost.

What the tuning changed: the Small tier's scan returns a plain index, loads
the entry base once and compares an 8-byte key in one load. The Robin Hood
tier does the same key test and moves 16-byte entries inline instead of
byte by byte. Each string-table export runs the whole lookup in one
function, with the cached hash read inline as the C header does. The
policy layer reads the tier, set and stale bytes in one load and switches
on the tier directly for the standard tier set. The migration is sized and
filled as above. Two further attempts did not move their targets and were
reverted: an extra cached-hash test in key equality, and forcing the Small
scan inline at every capacity.

Still above the line at the nqp level: a Small lookup miss at 63 entries
(1.08: a miss scans all 64 tags, and the few false tag matches reach the
out-of-line string compare), and the N-th insert into a Robin Hood table
of 128 and 256 entries (1.13 and 1.11, about 3.5 ns on an insert into a
cold table; no single cause was found). A miss at 64 entries passes only
marginally (1.05). At the C API (`zig build hash-bench`), where every Zig
call crosses from the benchmark into libmoar while the C is inlined into
the benchmark, Small lookups at 63-64 entries cost 1.09-1.13 of the C time,
a Small delete there 1.23, Robin Hood lookups up to 1.10 and a Robin Hood
iterate 1.32-1.33 (two calls per element).

At the Raku level (a `Hash` on a rakudo built on each engine, eleven
invocations each, both engines the default LTO build) the operations run
in 0.73-1.04 of the C engine's time, except the 65th insert, which costs
2.84 times the C engine's ordinary insert there (4.29 before the tuning),
and four insert and lookup cells (insert at 63, 256 and 65536 entries,
lookup hit at 65) that read 1.18-1.52 because they are bimodal between
invocations on both engines: a spesh timing race in the benchmark loop,
which blocking spesh removes (the Zig engine then reads about 0.72 at 63)
and which builds without LTO did not hit in six reps. The rakudo spectest
passes on both engines with no new failure; in six interleaved runs on the
default builds the Zig engine's wall time is 0.99 of the C's and its peak
RSS 0.98 (the campaign's own sequential runs had read 0.89 with session
drift and RSS 3 percent above). Against the build a `--cc=zig` user gets
without LTO (C engine, `-Dlto=false`), the default Zig build's spectest
wall time is 0.975 and its peak RSS 0.973, six interleaved runs, the two
ranges disjoint (medians 4:55 against 5:03).

Observable changes with the Zig engine:

- Iteration order of a hash in the Small tier is reverse insertion order,
  perturbed by deletes: a delete moves the last entry into the hole, so
  that entry is then visited where the deleted one was. A hash is in the
  Small tier while it has never held more than 64 entries and was not
  built for more; one presized above 64, or one that grew past 64 and
  shrank, stays in Robin Hood (migration is upward only).
- Hash creation and growth no longer consume the user-visible RNG (the
  Robin Hood salt comes from the engine's own generator, `rng.zig`).
- `HASH_DEBUG_ITER` is unavailable (`#error` at compile time).
- Some operations are still slower than with the C engine, by the
  measured ratios above.

### Strategies

`MVMHashStrategy` (`str_hash_table.h`) names the string table's layout
strategies: `MVM_HASH_STRATEGY_DEFAULT` (0, the Small then Robin Hood
ladder above), `MVM_HASH_STRATEGY_LOOKUP` (1, `tiers/swiss.zig`) and
`MVM_HASH_STRATEGY_APPEND` (2, `tiers/ordered.zig`), selected with
`MVM_str_hash_build_strategy`, `nqp::hashstrategy(%h, $strategy, $size)`
or, process-wide as a diagnostic, the `MVM_HASH_STRATEGY` environment
variable. docs/hash-strategies.md describes each one, what it won and gave
up in the hash layout bake-off, and how to select it. The `hashstrategy`
op sits before the spesh ops in `src/core/oplist`, so only spesh op
numbers moved when it was added. Its tests, `tools/bench/t/strategy.nqp`
(TAP), need an nqp built with the mapping (nqp branch
`zig-hash-strategies`): `zig build strategy-test -Dnqp-prefix=<P>` runs
them on `<P>/bin/nqp-m` with `LD_LIBRARY_PATH=<P>/lib`, and `zig build
test` runs them too when `-Dnqp-prefix` is given.

### Statistics

The `stats_test.zig` tests skip unless `-Dhash-stats` is given, so run `zig build unit-test` and `zig build test` both with and without it.

`-Dhash-stats=true` compiles the hash engine's counting hooks in
(`core/hash/stats.zig`); in a normal build they are comptime no-ops. It is a
diagnostic build for finding out how the engine's own tables are used, it
exists only in the zig build, and it adds `-g` to the C objects and forces
`-Dstrip=false` so the sites in the dump can be resolved against the debug
info. The flag reaches `stats.zig` through the `zig_options` module that
every root reaching it is given (the engine object, the unit-test roots
and the bench).

Set `MVM_HASH_STATS=<dir>` and the process writes `<dir>/<pid>.tsv` at
exit (an `atexit` handler; the directory is created if missing, a failure
prints one line to stderr). Counters are kept per thread and merged at the
dump, so the hot path has no atomics; cycles are `rdtsc` on x86_64. A site
is a call site of an exported table constructor, interned by return
address (at most 255, then `other`). What is counted, per site: operations
(build, insert, overwrite, fetch hit and miss, delete hit and miss,
iterator start and step, copy, grow, migrate, demolish) with their cycles,
fetches binned by the table's entry count at the fetch (hit and miss apart),
the size requested at build and the maximum item count at demolish (the latter
by set and rung), both bucketed as `<=4, 16, 32, 64, 65, 128, 256, 1024,
16384` and more. Probe lengths are not measured: `stats.probe` and the
`probe` row of the dump format exist, but no engine hook calls them, so a
dump carries no `probe` rows and cycles per fetch stand in for probe depth.

The file is TSV; header lines start with `#`: `cmdline`, `pid`, `tsc_hz`
(calibrated from the first counted use to the dump), `total_cycles` and
`libmoar` (the path from `dladdr`). Rows: `site<TAB>id<TAB>offset_hex`
(offset from libmoar's load base), `op<TAB>site<TAB>op<TAB>count<TAB>cycles`,
`probe<TAB>site<TAB>hit|miss<TAB>count<TAB>sum_len<TAB>max_len` (defined, never written),
`build<TAB>site<TAB>bucket<TAB>count` and
`demolish<TAB>site<TAB>set<TAB>rung<TAB>bucket<TAB>count`, where a bucket is
an index into the ladder above (9 is "more").
`fetch<TAB>site<TAB>hit|miss<TAB>bucket<TAB>count<TAB>cycles` bins the fetches by the
table's entry count at the fetch (their sum is the `fetch_hit`/`fetch_miss` op row; zero rows are omitted).

`tools/bench/hash-stats.pl DIR --lib=PATH/libmoar.so [--census] [--tsv=OUT.tsv]`
merges every `*.tsv` in `DIR` into a markdown report. It resolves each site
offset (minus one, the call instruction) with `addr2line` (retried with
`llvm-addr2line`, which reads this build's DWARF where GNU addr2line does
not), maps it to the census label (s1 ... p2 of the bake-off census) through
a built-in survey table keyed by file, function and, for the sites inside
`MVM_vm_create_instance`, line, and prints per site the op counts, cycles,
cycles per op, share of hash cycles and of `total_cycles`, and the build and
demolish histograms, then `## Hash share` per program. Unmapped sites print
as `function@file:line`, site 255 as `other`; `grow` and `migrate` cycles
are inside `insert`'s and stay out of the shares. Files of processes that
built no table are counted apart. The table is meant for this branch and
needs updating when the C sources move.

## Garbage collector

Every C file of `src/gc/` has a Zig port under `src/zig/gc/`, one
`[zig-gc]` line each, behind the same C symbols. The ports are faithful: the same
nursery and promotion rule, gen2 size classes and page layout, root sets
and their walk order, write barrier, stop-the-world orchestration with work
stealing, finalization and object ids, and the same atomic operations at the
same sites (`traces/llm/specs/2026-11-04-zig-gc-port-design.md`; the
evidence is in the plan's "Acceptance",
`traces/llm/plans/2026-11-04-zig-gc-port.md`). With `-Dzig-gc=false` the
C collector is compiled with the rest of the Zig implementations (the Zig
hash engine among them): that build is the control every GC comparison is
judged against, and it is built from the tree. With `-Dzig-gc=false` the
`gc-test` root is not registered, and `src/zig/root.zig` imports the
`gc/` files only under `@import("zig_options").zig_gc`. With
`-Dzig-impl=false` everything is C. The Perl build (`--zig=PATH`) always
takes `[zig-gc]` with `[zig]`.

| C file | Zig file | What it holds |
|---|---|---|
| `worklist.c` | `worklist.zig` | the mark worklist: create, the slow-path grow, presize, destroy; `items`, `alloc` and the presize count are 64-bit (upstream e9dee2a3e), in both implementations |
| `allocation.c` | `allocation.zig` | nursery bump allocation and the object, type object, STable and frame allocators |
| `gen2.c` | `gen2.zig` | the gen2 size-class allocator: bins, pages, free lists, overflows, transfer between threads |
| `roots.c` | `roots.zig` | permanent, instance, thread, temporary, gen2 and frame roots, and their heap snapshot variant |
| `collect.c` | `collect.zig` | the copying collector, the work passing between threads, freeing of the nursery, gen2 and STables |
| `wb.c` | `wb.zig` | the write barrier's slow path |
| `objectid.c` | `objectid.zig` | object ids |
| `finalize.c` | `finalize.zig` | finalizer queues and the finalize handler |
| `debug.c` | `debug.zig` | the region finder and the per-collection log writer; always built, but its exports exist only at `-Dgc-debug` 1 and up (a `comptime` gate, like the C `#if`) |
| `orchestrate.c` | `orchestrate.zig` | the stop-the-world protocol, coordinator election, work stealing, the full-collection decision, global destruction |

The inline fast paths in the headers (`MVM_gc_allocate`, the
`MVM_gc_worklist_add` macros, `MVM_gc_write_barrier` and `MVM_ASSIGN_REF`,
the temp-root push and pop) stay C inlines for their C callers; the Zig
ports call the slow paths they call, and for the temp-root push and pop
the Zig allocators use `moar.root` (`TempRoot`), a Zig inline mirroring
the same `roots.h` code (Ruling R6). Shared helpers: `src/zig/moar.zig` has `assignRef` (the
`MVM_ASSIGN_REF` macro with its `MVM_GC_DEBUG` checks, through
`assertNotFromspace`), `worklistAdd` (the `MVM_gc_worklist_add` statement
macro, which translate-c cannot express, with its debug checks), `root`
(the `MVMROOT` macro, with the temp-root push and pop written out in Zig
from `roots.h` so that they inline into the Zig callers as the C inlines
do; the translate-c copies are separate functions) and `trycas`;
`src/zig/gc/atomic.zig` has `load`, `store`, `add`, `incr`, `decr`, `cas`
and `fence`, all sequentially consistent like the C11 operations behind
`MVM_load` and friends (translate-c cannot use those), each call site
commented with the C macro and line it replaces, and `loadStatus`,
`storeStatus` and `casStatus`, the same operations on `tc->gc_status` as a
typed `GcStatus`. `add`, `incr` and `decr` take only `usize`-wide slots,
as the C's `AO_t`.

The native rewrite (`traces/llm/specs/2026-11-09-zig-native-gc-design.md`)
gave every port Zig shapes without changing a decision; "Native shapes"
below describes them for a reader of the code. Unit
tests: `src/zig/gc/test/`, run by `zig build unit-test` in the
libmoar-linked `gc-test` binary (they boot a VM), plus `atomic_test.zig`
on the host. Some tests apply only at one debug level and skip at the other,
so run `zig build unit-test` with and without `-Dgc-debug=1`.

Two build options feed the C `#define`s, which carry `#ifndef` guards for
this, and reach the Zig side through translate-c (`c.MVM_GC_DEBUG`,
`c.MVM_NURSERY_SIZE`), so the two sides cannot disagree:

| Option | Default | Meaning |
|---|---|---|
| `-Dgc-debug=` | `0` | `MVM_GC_DEBUG` (`src/gc/debug.h`). 0: no checks, and the release code path. 1: checks on reference assignments and worklist adds (`MVM_ASSERT_NOT_FROMSPACE`, the gen2 free-list check, `MVM_CHECK_CALLER_CHAIN`), plus the per-collection log and the RSS pin below. 2: also checks on every object register access (slow). 3: also a collection on every nursery allocation, and each collected thread's from-space filled with `0xef` once its uncopied objects are freed. In Zig each level is a `comptime` block, so nothing of it is compiled at 0. A debug level changes `MVMThreadContext`'s layout (`in_spesh` and the log counters exist only under it), so compare only builds of the same level |
| `-Dnursery-size=` | `16777216` | `MVM_NURSERY_SIZE`, the maximum nursery in bytes; small values stress the collector (the stress builds use 524288) |

### Native shapes

The switch. `-Dzig-gc` (default `true`, needs `-Dzig-impl=true`) chooses
the collector. With `true` the `[zig-gc]` section of `build/sources.list`
is applied: each C file of `src/gc/` is replaced by its Zig file in
`src/zig/gc/`. With `false` the section is not applied and `src/gc/` is
compiled as C, with everything else unchanged (the Zig hash engine and the
other Zig implementations stay). Both builds export the same symbol set, so the
choice is invisible to every caller, and the `false` build is the control
the oracle, the A/B and the suites compare against. `src/zig/root.zig`
imports `gc/` only when the option is on, and the `gc-test` unit-test root
exists only then.

Typed pointers. The ports do not pass translate-c's `[*c]T` around.
`src/zig/gc/view.zig` names the non-null single-item pointers they use
instead: `Tc`, `Instance`, `Col` (a collectable), `ColSlot` (the address of
a collectable slot, `*?*MVMCollectable`, which is what a worklist entry and a
temp root hold), `Object`, `STable`, `Frame`, `Worklist`, `Gen2` and
`Thread`. Where the C allows NULL the Zig type says so with `?`, and the
C pointer is checked or unwrapped at the one place it enters Zig.

Flag and status views. `flags1` and `flags2` of `MVMCollectable` are read
and written through `packed struct(u8)` views (`view.flags2(col).second_gen
= true`, `view.flags1(col).stable`), and `tc->gc_status` through the packed
word `GcStatus` (a `Status` and a `Suspend` field, the latter named
`suspend_state` because `suspend` is a Zig keyword, and non-exhaustive
because the C compares the masked bits without range-checking them, so a
word with bit 3 alone reads as the C reads it instead of being illegal
behaviour at the `@bitCast`). The status types live in `atomic.zig`,
whose host tests cannot import the C headers, and `view.zig` re-exports them;
`atomic.loadStatus`, `storeStatus` and `casStatus` are the typed atomics on
it. Every bit and value is asserted at comptime against the C constants, so
a header change fails the build. `view.kind(col)` gives the kind of a
collectable in the C's test order (type object, STable, frame, object), and
`asCol`, `asObject`, `asStable` and `asFrame` are the only pointer casts
between a collectable and what it heads; at `-Dgc-debug=1` and up
`asStable` and `asFrame` panic when the flag that justifies the view is
clear.

The wrapper pattern. Each ported function is a `pub fn` with Zig types
(`worklist.create(tc: Tc, include_gen2: bool) Worklist`), and its
`MVM_gc_...` symbol is a separate `callconv(.c)` function named
`<name>Export` with the translate-c types the C callers see, which
converts its arguments, calls the Zig function and converts the result
back (a `?*anyopaque` where the C returns NULL, as `objectid.useAllocation`).
The `@export`s sit at the end of each file, with `.protected` visibility
under `-Dlto`, and the exported set equals the C collector's (2850 names in
libmoar either way).

Zig-to-Zig calls. Inside the collector the files call each other's Zig
functions directly (`orchestrate` calls `collect.collect` and
`finalize.walkQueues`, `allocation` calls `orchestrate.enterFromAllocator`,
`wb` calls `roots.gen2Add`), not the C symbols, so the compiler sees and
can inline across them. The C header inlines the collector itself depends
on are written out in Zig for the same reason: the temp-root push and pop
(`moar.root` and its `TempRoot` handle, `roots.h`'s
`MVM_gc_root_temp_push`/`_pop`) and the one `wb.h` fast path the collector
calls, `MVM_gc_write_barrier_no_update_referenced` (`wb.noUpdateReferenced`,
a `pub inline fn`); translate-c's copy of a header inline is
an ordinary out-of-line function, which the before-profile found on the
allocation path.

Comptime root tables. The single-field instance and thread-context roots
of `roots.c` are comptime tables in `roots.zig` (`instance_roots`,
`thread_roots`) of a slot getter, the heap-snapshot description string and,
for thread roots, a condition; `inline for` walks them, so the generated
code is the C's sequence of adds. The order is the C's: it fixes the
marking order and with it the to-space layout the oracle compares. The
loops and subsystem calls the C interleaves with the single fields stay
between table segments, joined with `++`.

Slices. Where the C walks a pointer and a count, the ports take a slice
of it once (`gen2.sizeClasses`, `roots.gen2List`, `roots.rootSlots`,
`orchestrate.workList`, the from-space bytes in `collect`) and iterate with
`for`, keeping the C's index order and its unsigned arithmetic; the
allocations behind them are still `MVM_malloc`/`MVM_realloc`.

The work passing. `collect.zig`'s `WorkToPass` holds the per-target
chunks as an `std.ArrayList(ThreadWork)` over `moar.mvm_allocator`, the
`std.mem.Allocator` whose `alloc`, `remap` and `free` are `MVM_malloc`,
`MVM_realloc` and `MVM_free`. It grows one entry at a time
(`ensureTotalCapacityPrecise(len + 1)`), so the sequence of allocator calls
and sizes is the C's `realloc` of `target_work` by one `ThreadWork`.

The fence. `atomic.fence()` is `MVM_barrier()`, a sequentially consistent
full fence. Zig has no `@fence`, so it emits what clang emits for
`atomic_thread_fence(memory_order_seq_cst)`: on x86-64 the identity locked
read-modify-write `lock orl $0, -64(%rsp)`, which orders like `mfence` but
costs less (the faithful port's `mfence` at the forwarder-publishing site
of `processWorklist` was about 15 percent of its profiled gap); `dmb ish`
on ARM64, `fence rw,rw` on RISC-V, a seq_cst read-modify-write of a private
word elsewhere. Every other atomic site keeps its operation, its `.seq_cst`
ordering and a comment naming the C macro and line it replaces.

Call-boundary parity. Where the C build calls a collector function out of
line, the Zig build calls it out of line too, and where the C inlines, the
Zig inlines: the comparison is with the C `-syms` build's disassembly under
its own LTO, not with the C source's file boundaries. Under `-Dlto` LLVM
sees across the Zig files and would otherwise inline a slow path the C
keeps out of line (with `gen2Add` and `addToQueue` inlined into it,
`allocateObject` was 786 bytes against the C allocator's 384; without
them it is 369), so the rule is held with `noinline` on the definition,
not at the call site. Six definitions carry it: `roots.gen2Add`,
`finalize.addToQueue`, `worklist.addSlow`, `worklist.create`,
`worklist.presizeFor` and `finalize.walkQueues`; each allocates or grows a
buffer, or walks the threads, and the C build calls each out of line.
`tools/bench/gc/call-boundary.sh LIBDIR` checks the shape on an unstripped
build (`-Dstrip=false`): it reads the disassembly of `LIBDIR/libmoar.so`
and exits 0 only if each audited callee is reached by a `call` from each
of its expected callers (the table is in the script; the audit behind it is
`traces/llm/bench/cb-audit.md`), 1 when a call is missing and 2 when a
symbol is absent (a stripped build). It is not part of `zig build test`.

### Per-collection log

At `-Dgc-debug=1` and up, `MVM_GC_LOG=<file>` opens `<file>` for append at
instance creation and the collector writes one line per thread per
collection, flushed:

    seq=N tid=N full=0|1 coord=0|1 from=N next=N promoted=N since_full=N gen2_freed=N stables_freed=N finalizing=N

`seq` is the instance's GC sequence number, `tid` the thread the line is
for, `full` whether the run collected gen2 too, `coord=1` marks the thread
that started the run (`thread_to_blame_for_gc`), `from` and `next` the
nursery sizes of this run and the next, `promoted` the bytes that thread
promoted to gen2 in the run, `since_full` the instance's promoted bytes
since the last full run, `gen2_freed` the gen2 bytes freed (the bin slot
size for a binned object, the object's size for an oversized one),
`stables_freed` the STables freed and `finalizing` the length of the
finalization queue. The coordinator writes the lines of every thread it
collected for; a thread destroyed during a run is logged just before it is
destroyed. `stables_freed` lands on the coordinator's line of the run that
frees them. Nothing is logged at global destruction, which frees outside any
run. The two counters are reset after each line.

`MVM_GC_DEBUG_RSS=<bytes>` pins the resident-set size that the
full-collection decision reads (`is_full_collection`) to that value, so the
decision depends only on the promoted bytes and is the same from run to run.
Both variables exist only at `-Dgc-debug=1` and up.

### Fidelity oracle, stress and A/B

The machinery is in `tools/bench/gc/` (its `README.md`; every script takes
`--help`). Variants are libmoar builds in their own prefixes, run through
`LD_LIBRARY_PATH=<prefix>/lib` with one installed nqp and rakudo.

- Oracle: build both collectors at `-Dgc-debug=1` (the campaign's C side is
  commit 96d049123, the C collector with the Zig hash engine), then
  `tools/bench/gc/oracle.sh --base=<C prefix> --head=<Zig prefix> --volume=100000 [--bad-packages] [--tier=1|2] --out=<dir>`.
  It runs `crc-sequential.raku` three times per side with
  `MVM_SPESH_DISABLE=1 RAKUDO_NO_PRECOMPILATION=1` and the log on, checks
  the format, that each side is repeatable, and then that base and head are
  identical. Tier 1 leaves the RSS read real and drops the `full=` and
  `gen2_freed=` fields before comparing; tier 2 pins it at 100 MiB and
  compares every field. It compares every thread's lines, in order; this
  workload has only `tid=1`. The rakudo it runs defaults to the in-tree
  `rakudo-m`; `--rakudo=` or `$RAKUDO` overrides it. Exit codes: 0 the logs
  are identical, 1 base and head differ, 2 a side is not repeatable, 3 a log
  is malformed or empty, 4 a run failed or the prefix paths differ in
  length, 64 usage. `prove tools/bench/t/gc-oracle.t` tests the script and
  reports the file as skipped when `/tmp/claude-1000/gc-c-oracle` is
  missing, so run it with that prefix present when the result matters.
- Stress: both collectors at `-Dgc-debug=1 -Dnursery-size=524288`; nqp's
  and rakudo's `make test` and `crc-getter.raku --volume=100000` under each
  must give the same results.
- A/B: default builds,
  `tools/bench/gc/ab.sh --base=<prefix>/lib --head=<prefix>/lib --rounds=7 --runs=5 --volume=100000 [--bad-packages] --out=<dir>`
  on the user's `crc-getter.raku`, interleaved, with `summary.md` holding
  the round medians and the head/base ratios for wall and peak RSS;
  `--head2=<prefix>/lib` adds a third side (the native campaign measured
  the C control, the faithful port and the native rewrite in one run). The
  rakudo spectest A/B is the main performance gate.

The two prefixes of a pair must have paths of the same length, and both
scripts refuse a pair that does not (exit 4): the install prefix is baked
into libmoar's config strings, so its length changes the size of objects
allocated at startup and shifts every later collection (a longer head
prefix showed 56 more promoted bytes at `seq=2`). The campaign used
`/tmp/claude-1000/gc-c-oracle` and `/tmp/claude-1000/gc-z-oracle`, and the
same pattern for `-stress` and `-base`.

Recipes the campaign used, for a maintainer repeating the comparison:

- Prefixes: check out the C side (96d049123, or whatever commit the
  comparison is against) and `zig build install --prefix <P> [-Dgc-debug=1]
  [-Dnursery-size=524288]`, then the same from the Zig side with a prefix
  of equal length. Each prefix needs an nqp and rakudo installed against it
  (`perl Configure.pl --prefix=<P>` in nqp and rakudo, then `make install`),
  or one pair built against a path of that length and reached through
  `LD_LIBRARY_PATH`, which is what the scripts do. NativeCall tests need
  `RAKULIB` to include rakudo's `lib`.
- Spectest A/B: in rakudo, with `LD_LIBRARY_PATH=<P>/lib`, remove `.precomp`
  and run `TEST_JOBS=24 python3 <MoarVM>/tools/bench/timev.py <out>.time make -o
  spectest_update spectest`, alternating prefixes, three runs each, medians
  compared; the rule is wall within base's spread or within 1 percent, RSS
  within spread, and no new failures. Do not shim the harness.
- The machine has no swap: cap anything that may grow with
  `systemd-run --user --scope -q -p MemoryMax=24G <cmd>` or `ulimit -v`.
- A consumer compiled against the installed headers must use the same
  `MVM_GC_DEBUG` value as the libmoar it loads, since the debug level
  changes `MVMThreadContext` and `MVMInstance`.
- `zig build test -Dzig-impl=false` is the all-C control; it must stay green.

### Zig notes from the ports

#### Zig 0.16

These were found while porting on 0.16 and still hold on 0.17.

- There is no `@fence`. `atomic.fence()` emits what clang emits for
  `atomic_thread_fence(memory_order_seq_cst)`: on x86-64 the identity
  locked read-modify-write `lock orl $0, -64(%rsp)` (`(%esp)` on 32-bit
  x86), which the port first wrote as `mfence`, a costlier full barrier
  (the native campaign's profile); `dmb ish` on ARM64, `fence rw,rw` on
  RISC-V; each with a memory clobber; and a seq_cst read-modify-write of a
  private word on other targets.
- An array field reached through a translated `[*c]` pointer must not be
  indexed as `p.*.arr[i]`: through a `[*c]S`, that indexes whole arrays
  (elements of type `[N]T`) past the field, and it compiles silently when the
  element is a scalar or a pointer. Write `p[0].arr[i]`, or go through a
  `*S` pointer. A pointer field (`tc.*.gc_work[i]`) is not affected.
- `MVMDebugServerData` has bit-fields, which translate-c leaves opaque;
  `orchestrate.zig` mirrors it as an `extern struct`, and the layout probe
  test checks its size and the offsets of the fields the port touches
  against the C compiler at both debug levels.

#### Zig 0.17

- `std.builtin` became `std.lang`. The optimisation mode is
  `std.lang.Optimize`, with modes `debug`, `safe`, `fast` and `small`
  (`-Doptimize=fast`); the legacy `Release*`/`Debug` spellings are
  deprecated until 0.18. The `config` entry of `nqp::backendconfig` keeps the
  legacy spelling `-Doptimize=ReleaseFast` on purpose, so that the string's
  length, and so libmoar's allocation pattern, stays identical to the build
  on the previous Zig; see `legacyOptimizeName` in `build/zig/config.zig`.
- The array repeat `[_]T{v} ** n` is gone for runtime values; write
  `@as([n]T, @splat(v))`.
- Renames: `@intFromEnum` is `@backingInt`, `@intFromFloat` is `@trunc`,
  `builtin.cpu` is `builtin.target.cpu`, `std.debug.runtime_safety` is
  `std.lang.Optimize.runtimeSafety(builtin.optimize)`, `std.fmt.allocPrint`
  is `Allocator.print`, and the bit-set types moved under `std.bit_set`
  (e.g. `bit_set.Dynamic`).
- `b.build_root` is gone: the build reads its own files through `b.root` (a
  `std.Build.Cache.Path`) with the helpers in `build/zig/root_files.zig`. The
  configure phase is cached and re-runs only when a registered input changes
  (`b.dependOnFileContents` and friends), so any new configure-time read must
  be registered there; the version string's inputs, `build/sources.list`,
  `build/config.c.in` and `src/zig/root.zig` are.
- The install prefix is known only at make time (`b.install_prefix` is gone):
  `config.c` and `moar.pc` are rendered with a `@MOAR_PREFIX@` placeholder
  and filled by the host tool `build/zig/fill_prefix.zig`. Always pass an
  absolute `--prefix`: without one, 0.17's default prefix `zig-out` is
  relative to the build root and so is the RUNPATH entry `zig-out/lib`
  (a relative `--prefix` likewise), while `config.c` still gets the absolute
  path; the binary still finds its sibling library through `$ORIGIN/../lib`.
  `DESTDIR` without `--prefix` installs under `/usr`.
- `std.Build.Step.TranslateC` is deprecated; the translation comes from the
  `translate_c` package (see "Zig implementations" above).

## REPRs

A REPR (a 6model representation: the vtable `MVMREPROps` of
`src/6model/6model.h` and the functions behind it) can be written in Zig
behind the same C symbols and struct layouts. The first is VMArray
(`traces/llm/specs/2026-11-16-zig-vmarray-repr-design.md`; evidence in
`traces/llm/plans/2026-11-16-zig-vmarray-repr.md`, "Outcome"). The three
native box REPRs followed, P6int, P6num and P6str
(`traces/llm/specs/2026-12-04-zig-p6-family-reprs-design.md`; evidence in
`traces/llm/plans/2026-12-04-zig-p6-family-reprs.md`, "Outcome"); see "The
P6 family" below. P6opaque, the REPR of every ordinary class, came fifth
(`traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md` and its Errata;
evidence in `traces/llm/plans/2026-12-11-zig-p6opaque-repr.md`, "Outcome");
see "P6opaque" below. The pieces:

| file | what it holds |
|---|---|
| `src/zig/6model/repr.zig` | `Ops(R)`, the vtable builder, `dumpOps`, and `ZigReprOps`, the type of the marker `MVM_zig_repr_ops` (one field per `[zig-reprs]` line); nothing else REPR-specific |
| `src/zig/6model/reprs/VMArray.zig` | the array's declaration, its one allocator, the table and the ten exports of `VMArray.h`; no logic |
| `src/zig/6model/reprs/vmarray/*.zig` | the array: `kinds.zig` (the slot kinds and `dispatch`), `storage.zig`, `elements.zig`, `mark.zig`, `serial.zig`, `spesh.zig`; export-free, so the tests can link them beside libmoar |
| `src/zig/6model/reprs/P6int.zig`, `P6num.zig`, `P6str.zig` | per REPR: its allocator (P6str has none), the address of its table and the exports of its header; no logic |
| `src/zig/6model/reprs/p6/*.zig` | the family: `int.zig`, `num.zig` and `str.zig` (each REPR's functions, declaration and table) and `shared.zig` (what two or three of them have in common); export-free |
| `src/zig/6model/reprs/P6opaque.zig` | the allocator of the REPR data, the address of the table, `MVMP6opaque_initialize` and the six other functions `P6opaque.h` declares; in its header comment the REPR data's conventions, its owners and the table of where it is NULL; no logic |
| `src/zig/6model/reprs/p6opaque/*.zig` | the REPR: `layout.zig`, `compose.zig`, `serial.zig`, `body.zig`, `attrs.zig`, `box.zig`, `delegate.zig`, `spesh.zig`, the declaration and table in `table.zig`, and `dump.zig` (analysed only with `-Ddebug-helpers`); export-free but for `dump.zig`'s one symbol |
| `src/zig/6model/test/` | the `repr-test` root of `zig build unit-test` |

### The switch

`build/sources.list` has a `[zig-reprs]` section, the same line grammar as
`[zig]`, one REPR per line:

    [zig-reprs]
    src/zig/6model/reprs/VMArray.zig: src/6model/reprs/VMArray.c
    src/zig/6model/reprs/P6int.zig: src/6model/reprs/P6int.c
    src/zig/6model/reprs/P6num.zig: src/6model/reprs/P6num.c
    src/zig/6model/reprs/P6str.zig: src/6model/reprs/P6str.c
    src/zig/6model/reprs/P6opaque.zig: src/6model/reprs/P6opaque.c

A line's **name** is the base name of its Zig file without `.zig`
(`VMArray`, `P6int`, `P6num`, `P6str`, `P6opaque`). `-Dzig-reprs` selects
lines:

| value | selects | what is built |
|---|---|---|
| not given | every line when `-Dzig-impl` and `-Dzig-gc` are both on (the default), none otherwise | |
| `true` | every line | all five REPRs in Zig |
| `false` | no line | all five in C; the collector and the `[zig]` files stay Zig |
| `NAME[,NAME...]` | the lines named | those REPRs in Zig, the others in C: `-Dzig-reprs=VMArray` is the Zig array beside the four other REPRs in C, `-Dzig-reprs=VMArray,P6int` adds the Zig P6int, `-Dzig-reprs=VMArray,P6int,P6num,P6str` is every REPR but P6opaque in Zig (the control of P6opaque), `-Dzig-reprs=P6opaque` the Zig P6opaque beside the C array and box REPRs |

For a selected line the C file is left out of the C sources and
`src/zig/root.zig` imports the Zig one; for a line not selected the C file
is compiled and the Zig one is never compiled. The build hands the selected
names to the Zig code as `zig_options.zig_reprs` (a `[]const []const u8`),
and `root.zig` has one line per REPR:

```zig
    // One line per [zig-reprs] line of build/sources.list, in this form
    // (the build looks for the line of every selected REPR).
    if (reprSelected("VMArray")) _ = @import("6model/reprs/VMArray.zig");
    if (reprSelected("P6int")) _ = @import("6model/reprs/P6int.zig");
    if (reprSelected("P6num")) _ = @import("6model/reprs/P6num.zig");
    if (reprSelected("P6str")) _ = @import("6model/reprs/P6str.zig");
    if (reprSelected("P6opaque")) _ = @import("6model/reprs/P6opaque.zig");
```

`reprSelected` is evaluated at compile time, so the file of a REPR that is
not selected is not compiled: none of its declarations is analysed and
nothing of it reaches the object. It is still parsed, as every file an
`@import` names is, so an error Zig finds in the file alone, without
analysing a declaration (a syntax error, or an unused local variable),
stops the build for every value of the switch (`-Dzig-reprs=false`
included), while a type error in it shows only in a build that selects it.
A file that an `@import` names must also exist, in a branch that is taken
or not: a test file that imports a REPR file not yet written does not
build, whatever the selection. The exported symbol set is the same
for every value of the switch (3,050 names at the default options, the
marker below among them; 3,051 with `-Ddebug-helpers=true` where P6opaque is
Zig, 3,052 with `-Dgc-debug=1`).

**The marker.** `root.zig` also exports `MVM_zig_repr_ops`, a
`repr.ZigReprOps`: an extern struct of one optional table pointer per
`[zig-reprs]` line, each field named as its line. An entry is the address
of the library's Zig table of that REPR (each REPR's top file names it
`ops_table`) where the build selected the REPR, and null where the REPR is
C. It is exported, with default visibility (under `-Dlto` too), in every
build with the Zig implementations, whatever the selection
(`-Dzig-reprs=false` exports five nulls). An entry reads its REPR's file
only under `reprSelected`, as the import lines do, and `root.zig` refuses to
compile a selected REPR that has no field in `ZigReprOps`. Nothing in the VM
reads the marker and no C header declares it. It is there for the tests:
a test linked against the library compares the Zig functions with the
library's, and has to know whether the library's table is the C's or the
Zig one; with every REPR ported both dump alike, behave alike, and the
library is stripped. `expectLinkedTableAsSelected(repr_name, linked_table)`
(`src/zig/6model/test/p6_support.zig`) asserts that the linked table is
the marker's entry where the build selected the REPR, and that the entry is
null where it did not; the table tests of the five REPRs call it
(`p6opaque_test.zig`, and `repr_ops_test.zig` for VMArray and the P6
family). It also tells which REPRs a built library has in Zig:
`traces/llm/bench/po-raw/evidence/marker.py <prefix>/lib/libmoar.so` prints
one line, such as `VMArray Zig, P6int Zig, P6num Zig, P6str Zig, P6opaque C`.

The errors, all at configure time (`zig build` stops before it compiles
anything; the names are the Zig errors in `build/zig/options.zig` and
`build/zig/sources.zig`):

| error | when | message |
|---|---|---|
| `ZigReprsNeedsZigGc` | `true`, a list of names or the empty value (`-Dzig-reprs=`) with `-Dzig-impl=false` or `-Dzig-gc=false`: the collector is checked before the value is split into names (`false` is always accepted) | `-Dzig-reprs needs -Dzig-impl=true and -Dzig-gc=true (the Zig REPRs call the Zig collector)` |
| `ZigReprsEmptyName` | with the Zig collector, an empty name in the list: `-Dzig-reprs=`, `-Dzig-reprs=VMArray,`, `-Dzig-reprs=,P6int` | `-Dzig-reprs has an empty REPR name; give true, false, or REPR names separated by commas (-Dzig-reprs=VMArray)` |
| `ZigReprsUnknownName` | a name that matches no line; names are compared exactly, so `vmarray` and a name with a space after the comma are unknown | `-Dzig-reprs: no [zig-reprs] line of build/sources.list is named 'Nope' (known names: VMArray, P6int, P6num, P6str, P6opaque)` |
| `ZigReprsDuplicateName` | `build/sources.list` itself has two `[zig-reprs]` lines with one name (the same base name in two directories), whatever the switch says | `build/sources.list: more than one [zig-reprs] line is named 'X' (<file>, <file>); -Dzig-reprs selects a line by that name, so each needs its own` |
| (no error name) | a selected line whose import line is missing from `root.zig`, or is commented out, or has other text on it | three lines, shown below the table |

The last one as the build prints it (after `error: `, as every message in
the table; the line it wants on a line of its own, after four spaces):

    error: src/zig/root.zig does not have the line
        if (reprSelected("X")) _ = @import("6model/reprs/X.zig");
    add it so the REPR's exports are emitted when -Dzig-reprs selects it

A name given twice in the list (`-Dzig-reprs=VMArray,VMArray`) is accepted
and selects the line once.

**The control of a comparison** is the same commit built with the list that
leaves out the REPR under test. `-Dzig-reprs=false` is the control for the
array (everything in the section is C). For the P6 family the control is
`-Dzig-reprs=VMArray` and the head `-Dzig-reprs=VMArray,P6int,P6num,P6str`
(the default was that list until P6opaque's line was committed; it is not
any more), so that a difference between head and control is the family's
and not the array's or P6opaque's; and `-Dzig-reprs=VMArray,P6num` and its
like find which REPR of the family a difference belongs to. For P6opaque
the control is `-Dzig-reprs=VMArray,P6int,P6num,P6str` and the head
`-Dzig-reprs=VMArray,P6int,P6num,P6str,P6opaque`, which is the default;
the P6opaque campaign named its prefixes `po-c-*` and `po-o-*`
(`traces/llm/bench/po-prefixes.md`). Check which side is which by the
marker, not by the name of the prefix.

### Fidelity to the C array

The Zig array does what `VMArray.c` does: the same results, the same
exception messages byte for byte, the same order of checks, the same state
after a throw, and a NULL fault no earlier than the C's first dereference
of that pointer (`traces/llm/bench/va-kind-differences.md`). Where the C
has been fixed, the Zig follows the fixed C: the VMArray fixes of
`traces/llm/bench/cfix-mirror.md` (a splice of an array into itself gives
the splice from a clone; growth that would wrap near 2**64 elements, a
splice from a non-VMArray source, into or out of a kind without storage or
between kinds whose registers would be reinterpreted, `read_buf`/`write_buf`
past the elements or at wrapping offsets, `write_buf` on a kind without
storage and recomposing a type to another element kind are refused with the
C's messages; a rejected `pop` or `unshift` leaves the array as it was),
and the fixes of `traces/llm/bench/ob-fixes.md`, made in C and Zig
together:

- an array of integers narrower than 8 bits is refused at compose
  (`MVMArray: Cannot compose an array of 4-bit integers, element types
  need at least 8 bits`), and so is a serialized type naming one; the six
  kinds without storage (`U4` ... `I1`) still have their constants and
  their `default:` arms, but no array of them can exist;
- a type object as the source of a splice or a slice is refused;
- a rejected `push` or `bind_pos` leaves the array as it was;
- `write_buf` grows by whole elements;
- deserialize checks the element count before it allocates;
- a hole popped or shifted from an object array is `VMNull`, as from
  `at_pos`;
- growth never exposes a slot the array did not write or zero.

The one deliberate difference, the allocator rule below (where the C asks
its allocator for zero bytes for a kind without storage, the Zig array
keeps `slots` NULL), can no longer be observed, since no such array can be
made.

The gap that was left at first compose (`cfix-open-bugs.md` OB11) is
closed, in C and Zig together (`traces/llm/bench/pb-vmarray.md`). #2081
refuses a second compose to another element kind; a type made with
`nqp::newtype`, given arrays, and only then composed for the first time
to `str` or a native kind used to reinterpret the arrays' object slots.
Now an array type knows that it has been used, by the byte
`type_has_been_used` of its STable, which is set

- by the array's `allocate` (a function of the REPR's own in both
  languages; it sets the byte and calls `MVM_gc_allocate_object`), which
  covers an array allocated while its STable is still a stub read from a
  file;
- where a fast allocation of the type is emitted: the `create` arm of the
  REPR's `spesh`, and `src/spesh/args.c` for the slurpy array of a
  language;
- when the type's REPR data is read from a file.

A first compose of a type in use, to a kind other than object, is refused
(`MVMArray: Type <name> is already in use and cannot be composed with
another element kind`, `<anon>` for a type without a debug name; until
2026-12-07 the text was "... already has instances and cannot be composed
...", and it was aligned with P6int's and P6num's on the owner's word), after
the refusal of an element type narrower than 8 bits, and the type stays
as it was. A first compose to an object array, and any first compose of a
type nothing has used, are accepted as before. The deserializer allocates
arrays of `BOOTArray`, `BOOTIntArray` and `BOOTStrArray` with the
collector's function directly; that stays right, since `BOOTArray` has
arrays from VM startup and the other two have an element type from VM
startup, so #2081's rule holds for them.

An array type that takes its kind from an element type (an integer, num
or string type) marks that type's STable as used, at compose and when the
array type is read from a file (the array's row of OB39), so that a P6int
or P6num type nothing had composed cannot be given another width after an
array type was laid out from it; `BOOTInt`, `BOOTNum` and `BOOTStr` are
marked at VM startup for that reason. An element type that gives object
slots is not marked: nothing is laid out from it.

`tools/bench/repr/diff.sh` of the C array (`-Dzig-reprs=false`) against
the Zig one exits 0 (no differing line). Its list of lines undefined in C
(`undefined-lines.txt`) is empty since the self-splice fixes.

### How a REPR declares itself

A REPR is a Zig struct type whose public declarations are named after the
fields of `MVMREPROps`; the nested tables (`attr_funcs`, `box_funcs`,
`pos_funcs`, `ass_funcs`) are nested struct types named after theirs. From
`VMArray.zig`:

```zig
const VMArray = struct {
    pub const name = "VMArray";
    pub const ID = c.MVM_REPR_ID_VMArray;
    pub const type_object_for = Ser.typeObjectFor(&table);
    /// Notes that the type has an array, then allocates one.
    pub const allocate = serial.allocate;
    pub const copy_to = E.copyTo;
    pub const pos_funcs = struct {
        pub const at_pos = E.atPos;
        pub const bind_pos = E.bindPos;
        // ... the other sixteen positional slots ...
    };
    pub const elems = E.elems;
    // ... get_storage_spec, serialize ... describe_refs ...
};

/// The array's vtable, with static storage as the C's `VMArray_this_repr`.
const table: c.MVMREPROps = repr.Ops(VMArray);
```

A slot is a Zig function with the C calling convention whose type is
exactly the field's (`fn (...) callconv(.c) ...`), or a pointer to a C
function (`&c.MVM_gc_allocate_object`), or `null`. `name` is a string,
`ID` an integer. Declarations that are not `pub` are ignored, so the struct
may keep helpers. The table refers to itself through `type_object_for`
(`MVM_gc_allocate_stable` needs it), which works because `table` is a
container-level constant. The file then returns `&table` from its
`*_initialize` and exports whatever the C header declares, each checked
against the header's signature:

```zig
comptime {
    for (exports) |e| {
        if (@TypeOf(e[1].*) != @TypeOf(@field(c, e[0])))
            @compileError("VMArray.zig: " ++ e[0] ++ " does not have the header's signature");
        @export(e[1], .{ .name = e[0], .visibility = visibility });
    }
}
```

### What the builder fills in

`repr.Ops(R)` walks `@typeInfo(c.MVMREPROps)` (the C header's field list,
not a copy) and gives each leaf field, in this order: `R`'s declaration of
that name; else the `MVM_REPR_DEFAULT_*` function the C macros of
`src/6model/reprs.h` put there, from the one hand-written table
`default_functions` in `repr.zig`; else null. A REPR that declares only the
required slots gets the table C would write as

```c
{ typeObjectFor, MVM_gc_allocate_object, NULL /* initialize */,
  NULL /* copy_to */, MVM_REPR_DEFAULT_ATTR_FUNCS,
  MVM_REPR_DEFAULT_BOX_FUNCS, MVM_REPR_DEFAULT_POS_FUNCS,
  MVM_REPR_DEFAULT_ASS_FUNCS, MVM_REPR_DEFAULT_ELEMS, getStorageSpec,
  NULL, ... /* change_type .. gc_free_repr_data */, compose, NULL /* spesh */,
  "Minimal", 99, NULL /* unmanaged_size */, NULL /* describe_refs */ }
```

Inside a nested table only the declared slots change; the others keep
their defaults (P6int declares four of the nine box slots and gets
`MVM_REPR_DEFAULT_SET_NUM` and the rest for the other five). Declaring
`null` empties a slot that has a default, as P6opaque.c's
`ass_funcs.get_value_storage_spec` is NULL in C.

`declError(R)` stops the build when `R` is not a struct type, when a public
declaration names no field (`"<R>: unknown REPR function
'pos_funcs.pussh'"`) or has the wrong type (`"'allocate' has the wrong
type; the field is ..."`), or when one of the required `name`, `ID`,
`type_object_for`, `allocate`, `get_storage_spec`, `compose` is missing; a
required function slot may not be null either (a null `name` or `ID` is
reported as the wrong type): a misspelt hook never silently becomes a
default.

`repr.dumpOps` prints a table one leaf per line (`pos_funcs.push\tdefault`;
the classes are `own`, `default`, `null`). `repr-test` compares the linked
library's array table with the dump recorded from the C table
(`src/zig/6model/test/vmarray_vtable_c.tsv`), and the declarations P6int and
MVMCode would make with the C tables of those REPRs
(`traces/llm/bench/va-mechanism-check.md`). `p6opaque_test.zig` compares
the Zig P6opaque table with `p6opaque_vtable_c.tsv` after applying
`p6opaque_vtable_intended.tsv`, the rows the Zig differs in by design
(`spesh null` until the hook was ported; empty since).

### The slot kinds, and how to add one

The array's per-kind facts are one table in `vmarray/kinds.zig`, an entry
per `MVM_ARRAY_*` constant that has storage:

```zig
pub const kinds = [_]KindInfo{
    entry(.{
        .kind = .obj,
        .Elem = [*c]c.MVMObject,
        .member = "o",
        .reg = "o",
        .reg_kinds = &reg_obj,
        .stack_reg_kinds = &reg_obj,
        .wire = "ref",
    }),
    // ... the other ten ...
    entry(.{
        .kind = .u8,
        .Elem = c.MVMuint8,
        .member = "u8",
        .reg = "u64",
        .reg_kinds = &reg_uint,
        .stack_reg_kinds = &reg_int,
        .wire = "int",
    }),
};
```

The fields: the kind, the element type, the `body.slots` union member, the
`MVMRegister` member the value travels in, the register kinds `at_pos` and
`bind_pos` accept, those `push`/`pop`/`shift`/`unshift` accept, and the
serialization reader/writer suffix. `entry` (comptime only) derives the
rest: `reg_kind`, `elem_size`, the reader and writer names, `holds_refs`.
Every operation is written once, generic over `comptime k: Kind`, and
reached through the one runtime switch:

```zig
pub inline fn dispatch(slot_type: u8, comptime f: anytype, args: anytype, comptime otherwise: anytype) ReturnOf(f) {
    switch (slot_type) {
        inline 0...kinds.len - 1 => |v| return @call(.auto, f, .{@as(Kind, @fromBackingInt(@intCast(v)))} ++ args),
        else => if (comptime @typeInfo(@TypeOf(otherwise)) == .@"fn") {
            return @call(.auto, otherwise, .{slot_type} ++ args);
        } else switch (comptime @as(Otherwise, otherwise)) {
            .throw => |message| {
                // ... a compile error if `message` contains '%' (it is the
                // printf format of the throw, with no arguments) ...
                c.MVM_exception_throw_adhoc(args[0], message.ptr);
            },
            .abort => std.c.abort(),
            .nothing => {
                if (ReturnOf(f) != void) @compileError("dispatch: .nothing needs f to return void");
                return;
            },
        },
    }
}
```

`otherwise` says at each call site what the C's `default:` arm does for the
six kinds without storage (`U4` ... `I1`, listed once in `unstored`). Those
arms are unreachable since compose refuses element types narrower than 8
bits. They stay, so that the dispatch stays total.

Adding a stored kind. The stored kinds must be a dense prefix of the
`MVM_ARRAY_*` values: `dispatch`'s arm is `inline 0...kinds.len - 1`, the
comptime check requires `kinds[i]` to have the value `i` ("entries out of
value order") and every kind without storage to lie above them ("an
unstored kind overlaps a stored one"). Today the twelve stored kinds are 0
to 11 and the six without storage 12 to 17 (`VMArray.h`, `MVM_ARRAY_U4` 12
... `MVM_ARRAY_I1` 17). So a new stored kind cannot take the next free
value, 18; it goes in as 12 and the six move up by one. In order:

1. `src/6model/reprs/VMArray.h`: define the new constant as 12, renumber
   `MVM_ARRAY_U4` ... `MVM_ARRAY_I1` to 13 ... 18, and add the union member
   to `MVMArrayBody.slots` (before `any`). The header is shared, so the C
   array (`VMArray.c`, which a build compiles when its `-Dzig-reprs`
   selection leaves `VMArray` out) needs the new kind's arm in each of its
   switches too, or the C array and the Zig array part.
2. `vmarray/kinds.zig`: the new tag in `enum Kind` with value 12, and an
   `entry(.{ ... })` row as the thirteenth row of `kinds`. `unstored` names
   the six by their constants, so it follows the renumbering by itself.
   Every `dispatch` gets the new arm by itself.
3. A reference kind (one the collector must mark) needs more than the row.
   `holds_refs` is computed in `entry` as `kind == .obj or kind == .str`,
   so widen it there (the write barrier, the mark, the heap snapshot and
   `bindPosKind`'s refusal follow it). And these places name OBJ or STR, or
   treat every pointer kind other than OBJ as STR, so each needs a decision
   for the new kind:
   - `elements.zig` `readElem`: only `.obj` turns an out-of-range index or
     a NULL slot into VMNull; any other kind reads NULL.
   - `elements.zig` `kindMessage`: a pointer kind other than `.obj` is
     worded "string" in the register-kind errors.
   - `elements.zig` `elemSpec`: a pointer kind other than `.obj` gets the
     STR storage spec.
   - `elements.zig` `copyElements`: the block copy is refused by constant
     (`MVM_ARRAY_STR` always, `MVM_ARRAY_OBJ` into a gen2 target), so a new
     reference kind would be block-copied past the write barrier.
   - `serial.zig` `specToReprData`: see step 4.
   A number kind needs none of these: its row is all there is.
4. Creating it: an integer or num kind needs nothing more, because
   `serial.zig`'s `specToReprData` finds the kind for a storage spec by
   walking the table (`setInt`/`setNum` compare each row's `Elem` width and
   signedness); a kind of another sort needs a branch there for the storage
   spec that creates it.

What depends on the numeric values, so check it after renumbering: the
serialized form does not (`serialize_repr_data` writes only the element
type; the slot type is recomputed on load); the C readers that name the
constants (`MultiDimArray.c`, `debugserver.c`, `strings/ops.c`, `io/*.c`,
`Decoder.c`, `reprconv.c`, `loadbytecode.c`; `va-adoption-audit.md` lists
the ones that touch the body) use them by name and pick up new values on a
rebuild, but `debugserver.c`'s switches over the kinds need a case for the
new one, and `MultiDimArray.c`, which uses the same constants for its own
slots, switches over them too (decide whether it gets the kind); and the two
messages that print a slot type (`"... but %u is not MVM_ARRAY_STR"`,
`"... array type %u is not MVM_ARRAY_OBJ"`) print the renumbered values
for the six. The comptime block after the table then checks each row
against the header (union member type, register member, serializer names,
value order), so a row that does not match fails the build. The tests that
pin twelve kinds and the six at 12 ... 17 (`vmarray_storage_test.zig`) and
pick an element type per kind (`vmarray_elements_test.zig` `elemType`,
`sample`) change with it.

### The allocator, and how to change it

`VMArray.zig` names the one allocator of everything the array owns outside
the GC heap (the slots and the REPR data):

```zig
/// Changing the array's allocator is a change to this line.
const allocator: std.mem.Allocator = moar.mvm_allocator;

/// The slot storage over `allocator`.
const S = storage.Storage(struct {
    pub fn get() std.mem.Allocator {
        return allocator;
    }
});
```

`Storage(Source)` takes the allocator at compile time (the tests give it
`std.testing.allocator` or a length-agnostic tracking allocator), so the
REPR's calls go to it directly with no runtime field. There is no
`MVM_malloc`/`MVM_realloc`/`MVM_free` call under `src/zig/6model/reprs/`; a
zero length is never requested, and an array without storage has
`slots.any == NULL`.

The constraint on a replacement: outside C code (I/O, the decoder,
normalization, the string encoders) hands arrays buffers it got from
`MVM_malloc`, with an `ssize` that can misstate their size, and frees or
replaces the slots itself (`traces/llm/bench/va-adoption-audit.md`). So the
allocator must accept a pointer from `MVM_malloc` and ignore the length it
is given back on `free` and `remap`, which is why `storage.zig` calls the
raw vtable functions (`rawAlloc`, `rawRemap`, `rawFree`) rather than
`Allocator.free`/`realloc`. Any allocator that is backed by `MVM_malloc`
qualifies; a length-sensitive one (an arena, a size-class pool, a
nursery-lifetime allocator) needs those adoption sites changed first.

### The P6 family: P6int, P6num and P6str

The three native box REPRs (`src/6model/reprs/P6int.c`, `P6num.c`,
`P6str.c`: the integer, the floating-point and the string box, which are
also what a native attribute of a P6opaque class and a native member of a
CStruct are read and written through) are one port. Each does what its C
file does. Every place where the widths of one REPR, or two of the three
REPRs, differ in the C is listed in `traces/llm/bench/p6-differences.md`
(C1 to C9, D1 to D15), each entry with its state: fixed, kept by the
owner's ruling, or open for a later campaign. What is kept is named in the
code where it is kept. Defects of shared C that the port met are in
`traces/llm/bench/cfix-open-bugs.md` (OB28 to OB45), fixed or open.

**Bugs are not ported.** The port was first written to do what the C did
"including what looks like an accident". Since 2026-12-07 that holds only
for what the owner ruled worth keeping: the entries ruled bugs were fixed
in the C files and in the Zig files together, a C commit and then a Zig
commit per root cause, so the control `-Dzig-reprs=VMArray` and the
default build still print the same lines
(`traces/llm/bench/pb-evidence.md`). What both now do:

- `compose` of P6int and of P6num reads `bits` and `unsigned` at 64 bits,
  maps a C type code to its width, checks the width (P6int 1, 2, 4, 8, 16,
  32, 64; P6num 32, 64) and only then stores the width, the signedness (0
  or 1: any non-zero `unsigned` means unsigned) and the storage spec. A
  compose that throws leaves the type as it was. The message prints the
  value that was given (`MVMP6int: Unsupported int size (65544bit)`).
- `deserialize_repr_data` reads and checks before it allocates the REPR
  data, so a read that throws leaks nothing, and P6num's accepts 32 and 64
  and says `Unsupported num size`.
- A P6int or P6num type has its REPR data from the moment it is stubbed
  (since 2026-12-07, `cfix-open-bugs.md` OB44). The deserializer first
  stubs an STable (`deserialize_stable_size`, with the reader at the
  STable's serialized REPR data) and reads the rest of it later. A stub
  had no REPR data and answered the default storage spec, 64 bits, and
  P6opaque laid a class read from the same file out from that answer: 8
  bytes for an attribute of an 8-bit type, where a mixin type composed
  later in the process got 1. Now `deserialize_stable_size` of P6int and
  of P6num reads the REPR data when the STable has none, with the reads,
  the checks and the messages of `deserialize_repr_data`;
  `deserialize_repr_data` later reads the same integers into the same
  block; and `gc_free_repr_data` clears the STable's pointer, because the
  deserializer frees a repossessed STable's REPR data through it and goes
  on with the STable. The format of serialized data is unchanged. The
  default spec is answered only by an STable without REPR data: a
  repossessed one between that free and its `deserialize_repr_data`
  (`cfix-open-bugs.md` OB38), and a stub whose serialized REPR data was
  refused. The type counts as composed and as used from the stub on.
- A type that is composed, or that has been used, refuses a compose to
  another width or signedness; a compose that says what the type already
  is changes nothing. The refusal has two texts (since 2026-12-07; before,
  the first stood for both). A type that is composed, whether or not it has
  also been used, says `MVMP6int: Type <name> is already composed with
  another width or signedness`, `MVMP6num: Type <name> is already composed
  with another width`. A type that was never composed and is in use says
  `MVMP6int: Type <name> is already in use and cannot be composed with
  another width or signedness`, `MVMP6num: Type <name> is already in use
  and cannot be composed with another width`. `<name>` is `<anon>` for a
  type without a debug name. "Composed" is a byte of the REPR data, set by a
  compose with the REPR's key (`integer`, `float`) and by the deserializer.
  "Used" is the byte `type_has_been_used` of the STable, set by the
  `allocate` of P6int and P6num (a function of the REPR's own now,
  `shared.allocate`: it sets the byte and calls `MVM_gc_allocate_object`),
  by their box rewrites in `spesh`, by their deserializer (at the stub
  already), by P6opaque
  when it lays an attribute out inline from the type, and by an array type
  that takes its element kind from the type (the comment on the byte in
  `src/6model/6model.h` lists every setter). The refusal is not airtight
  between threads (`cfix-open-bugs.md` OB37).
- P6str has a `describe_refs`: a heap snapshot names the string of a box
  ("Boxed string").
- In P6opaque an integer attribute of 1, 2 or 4 bits has one byte of its
  own (`attribute_storage_bytes` in `P6opaque.c`, `attributeStorageBytes`
  in the Zig port's `p6opaque/layout.zig`); before, it had none and its byte
  was the next attribute's first byte, or the first byte after the object.
  (P6opaque was C in every build when this was fixed; it is Zig by default
  now, and both lay the attribute out alike.)

Kept by the owner's ruling of 2026-12-06 (C2, C5, C7, D2, D6, D8, D10 of
`p6-differences.md`), for example: `integer` without `bits` resets P6int
to 64 bits while `float` without `bits` leaves P6num alone, and the signed
functions sign-extend an unsigned type's value.

**The files.** The top file of a REPR (`reprs/P6int.zig`) holds no logic:
the allocator of its REPR data, the address of its table, its
`*_initialize` and the exports of its header. The functions, the
declaration and the table are in `reprs/p6/int.zig`, `num.zig` and
`str.zig`, which export nothing, so `repr-test` links them beside libmoar
and calls them directly.

**One body per operation, over the width.** P6int.c repeats a four-armed
`switch (repr_data->bits)` in `copy_to` and its four box functions, P6num.c
a two-armed one in three functions. Here each REPR states its stored widths
once:

```zig
/// The four widths a box is stored in, widest first as the C's switches
/// list them.
pub const stored_widths = [_]Width{
    .{ .bits = 64, .signed = "i64", .unsigned = "u64" },
    .{ .bits = 32, .signed = "i32", .unsigned = "u32" },
    .{ .bits = 16, .signed = "i16", .unsigned = "u16" },
    .{ .bits = 8, .signed = "i8", .unsigned = "u8" },
};

/// Which `bits` is stored in which width: 64, 32 and 16 in their own, and
/// every other value in 8 bits, the C's `default:` arm.
pub const storage = .{
    .exact = stored_widths[0..3],
    .otherwise = stored_widths[3],
};
```

(the strings are the names of the members of the body's union in
`P6int.h`; a comptime block checks each row against the header). Each
operation is one function generic over a row, and `shared.byWidth` is the
one runtime switch: `byWidth(void, storage, bits, storeArm, .{ signedness,
data, value })` expands to

```zig
if (bits == 64) return storeArm(<the 64-bit row>, signedness, data, value);
if (bits == 32) return storeArm(<the 32-bit row>, signedness, data, value);
if (bits == 16) return storeArm(<the 16-bit row>, signedness, data, value);
return storeArm(<the 8-bit row>, signedness, data, value);
```

with each arm inlined. P6num's table has two rows (`n64`, `n32`), 32 bits
exact and everything else stored as 64. P6int's spesh hook has one body for
its two box rewrites and one for its four unbox rewrites.

**The shared pieces** (`reprs/p6/shared.zig`). A piece is there only where
the C text of two or three of the REPRs is the same up to a type or a
constant. Each is generic at compile time over the REPR's own types, adds
no runtime parameter and no indirection, and a piece that returns a
function generates one function per REPR, which the REPR puts in its
declaration. How each is used:

| piece | what a REPR writes | used by |
|---|---|---|
| `typeObjectFor` | `pub const type_object_for = shared.typeObjectFor(&table, Instance, Hooks.newReprData);` in the declaration; `null` as the last argument for a REPR without REPR data | all three (P6str with `null`) |
| `deserializeStableSize` | `pub const deserializeStableSize = shared.deserializeStableSize(Instance);`: the object's size and nothing else | P6str (P6int and P6num have their own in `TypeHooks`, over the REPR's allocator: it also reads the REPR data of a stub) |
| `ReprDataStore` | `const Data = shared.ReprDataStore(Source, ReprData);`, then `Data.create()`, `Data.destroy(repr_data)` and the slot function `Data.gcFreeReprData`, over the allocator the top file names | P6int, P6num |
| `storageSpecGetter` | `pub const getStorageSpec = shared.storageSpecGetter(ReprData, &default_storage_spec);` | P6int, P6num (P6str has one static spec) |
| `byWidth` | the switch above, with the REPR's `storage` | P6int, P6num |
| `bitsOfCTypeCode`, `isOneOf`, `integer_widths` | in `compose` and `deserialize_repr_data`, with the REPR's own list of C type codes and of accepted widths | P6int, P6num |
| `boxDeserializer`, `boxSerializer` | `pub const deserialize = shared.boxDeserializer(c.MVM_serialization_read_int, setter(.signed));` | P6int, P6num (P6str stores through the write barrier itself) |
| `valueAt`, `reprDataOf`, `valueOffset` | the C's `((Body *)data)->value` with no alignment assumed, `(Data *)st->REPR_data`, and the offset of the value in an object | all three (`reprDataOf`: P6int, P6num) |
| `lowerToDirectRead` | the unbox rewrite into `sp_get_*` with the value's offset | all three, each under its own condition |
| `boxIntoNewObject` | the box rewrite into `sp_fastcreate` and a bind | P6num, P6str (P6int's is one `sp_fastbox_*` instruction and stays its own) |
| `exportSymbols` | `comptime { shared.exportSymbols("P6str.zig", exports, @import("zig_options").lto); }` in the top file, `exports` being its list of `.{ "MVMP6str_set_str", &str.setStr }` pairs: one `@export` per symbol, each checked against the header's declaration | all three |
| `allocate`, `noteTypeUsed` | `pub const allocate = shared.allocate;` in the declaration (the type is noted as used, then `MVM_gc_allocate_object`); `shared.noteTypeUsed(st)` in the box rewrite and in the deserializer | P6int, P6num (P6str's slot is the collector's function: nothing of a P6str type can be recomposed) |
| `isSettled`, `nameForRefusal` | in `compose`: whether the type is composed or used, and the name the refusal prints (`<anon>` without a debug name) | P6int, P6num |

The header comment of `shared.zig` has the same table with what each REPR
passes. Where two of the three differ in the C, each keeps its own code:
P6num's `compose` leaves the width alone where P6int's resets it; P6str
has a mark, a write barrier on every store and no REPR data. (Two
differences this paragraph used to name are gone since 2026-12-07:
P6num's deserializer accepted the integer widths, and its unbox rewrite
fired for a width of 0, which no type can have any more.)

**Pointers.** The `data` pointer of a box function may point into the body
of another object, at whatever offset that object's layout gives, so the
value is read and written unaligned and only the bytes of the width are
touched. `root` is NULL in the serializers' getter calls and the
meta-object is NULL at boot; neither is dereferenced. The one function that
takes `data` as aligned is P6str's `gcMark`, because the collector's
worklist holds aligned slot addresses.

**The allocator.** `P6int.zig` and `P6num.zig` each name one allocator of
their REPR data (`moar.mvm_allocator`), as `VMArray.zig` does for the
array; the unit tests build the same declaration over
`std.testing.allocator`. P6str allocates nothing outside the collector's
heap.

**The evidence** is the same kind as the array's: `repr-test`
(`p6int_test.zig`, `p6num_test.zig`, `p6str_test.zig`, each table against
the recorded C dump `p6*_vtable_c.tsv`); the differential programs of
`tools/bench/repr/` (`diff.sh --programs=p6`), with the spesh census that
holds the three spesh hooks to the C's rewrites; the serialization
cross-read; and the gates of the plan's Outcome, against the control
`-Dzig-reprs=VMArray`. What the port cost beside the array is in
`traces/llm/bench/p6-cost.md`.

### P6opaque

P6opaque (`src/6model/reprs/P6opaque.c` behind `P6opaque.h`) is the REPR
of every nqp and Raku class without a `repr` trait, of every mixin and of
every container type such as `Scalar`. An object is a header, the pointer
to a replaced body (set when a mixin changes the object's type), then the
attributes of every class of the type: a reference each, or the body of a
native type (P6int, P6num, P6str, P6bigint) flattened into the object. The
REPR also forwards boxing and positional and associative access to chosen
attributes, and its specialiser hook rewrites the attribute, box and
delegate instructions into fixed-offset `sp_p6o*` forms. The port is all of
it: the functions, the hook and the debugger's dump. Its `[zig-reprs]` line
is in the default selection since the commit after the gate (`555370bb3`).

**The C was fixed first.** Before any Zig an interlude fixed in C every
detected bug the port would copy or depend on, one commit per root cause,
each with a unit row that failed first (`traces/llm/bench/po-interlude.md`;
`cfix-open-bugs.md` OB201 to OB239). Among them: the reader of the REPR
data refuses a name map with a null class key or a null attribute name, a
box slot that compose would not make and a flattened type that is not
inlined; three specialiser-only ops appended to `src/core/oplist`
(`sp_fastbox_bu`, `sp_fastbox_bu_ic`, `sp_p6oget_bu`) box a uint into a
big-integer box target, and read it back, as unsigned; an unbound delegate is
auto-vivified; the value of a container and the specialiser's big-integer
ops read through a replaced body (OB67, M10); a repossession of another
size over a stub that has objects is refused (OB81). What the port found
later was fixed in the C and in the Zig alike, or registered on the
owner's ruling, and never copied: the hooks lowered the `decont_*` of a
container type into a read of the type's own box target (OB225, fixed in
the C hooks, the P6 family's Zig hooks and `optimize.c`); four defects of
the C's dump (OB228 to OB231); the box/unbox elimination removed a box that
would throw (OB233 (a)); P6bigint leaked the big integer a body held and
could tear a read of a body (OB234, OB237, OB238); the serializer leaked
its writer on a throw (OB235). The final review's fix waves found four
more, all fixed in the C (`cfix-open-bugs.md`; `po-evidence.md` 6.5 to
6.7): MVMContinuation's table had NULL in its `elems` slot, so `elems` of
a continuation called through a null pointer (OB240, `d66b807a7`); a
repossession called `change_type` without testing the slot, which 46 of
the 47 tables leave NULL (OB241, `ea0aff227`); it cleared the object
before `change_type` could refuse the row, leaving a zeroed body (OB242,
`335804518`; the remainder, an object cleared by its row and found
cleared when the load stops before its turn, is registered as open); and
it cleared a type object in the slot as if it were an object (OB243,
`e35468d15`). The same waves raised the oldest serialization format read
to the one this MoarVM writes, `MIN_VERSION` 24, on the author's ruling
(`52b1f16cd`), and removed the version tests it made dead. The C at which
the port was compared, which passed the KB rows, the suites and the
spectest against the campaign's base, is the C reference `e35468d15`
(the seventh run, `po-interlude.md` section 4).

**The files** (`src/zig/6model/reprs/p6opaque/`):

| file | holds |
|---|---|
| `layout.zig` | the three structs of `P6opaque.h` as translate-c gives them, with comptime asserts of their layouts and of 64-bit pointers; `Cursor`, the one layout step (align, then advance by `attributeStorageBytes`) of compose's two passes, `deserialize_stable_size` and the reader, each site keeping its own checks; the walkers of the name map and of the `-1`-terminated slot lists; `tryGetSlot`, the name lookup of the attribute functions and the hook; `freeBlock` |
| `compose.zig` | `compose` and its refusals |
| `serial.zig` | `deserialize_stable_size`, the reader and the writer of the REPR data, `serialize`, `deserialize` |
| `body.zig` | `type_object_for`, `allocate`, `initialize`, `copy_to`, the collector's four hooks, the replaced body, `change_type` |
| `attrs.zig` | the attribute functions, and the offset functions of `P6opaque.h` |
| `box.zig` | the box functions, the storage spec, `MVM_p6opaque_box_keeps_value`, `MVM_p6opaque_get_bigint_offset` |
| `delegate.zig` | the positional and associative delegate functions, `MVM_P6opaque_at_pos` |
| `spesh.zig` | the specialiser hook |
| `table.zig` | the declaration and the table (`Repr(Source)`); not in the top file, so that the tests build the table that ships |
| `dump.zig` | `MVM_dump_p6opaque`, below |

**The REPR data** is the C's struct with the C's conventions, which its
other readers go by (the header's inline readers, the specialiser,
deoptimisation, serialization.c, the interpreter's `sp_p6o*` ops): the
name map ends with a NULL class key, the slot lists with -1, -1 is "no
slot", `unbox_slots` has `MVM_REPR_MAX_COUNT` entries with 0xFFFF for
none. Compose and the reader do not agree on which fields are NULL and
which are allocated and empty; the Zig keeps NULL exactly where the C has
it on each path, from the table "Where the REPR data is NULL" in the header
of `P6opaque.zig`, written from the C before the code. `gc_free_repr_data`
frees and does not clear `st->REPR_data`, as the C. Where the C checks for
missing REPR data the Zig checks too, with the C's answer; where the C
dereferences it unchecked the Zig unwraps it with the panic `P6opaque
<function>: no REPR data`.

**Allocation.** `P6opaque.zig` names one allocator, `moar.mvm_allocator`;
the zeroed blocks the C makes with `MVM_calloc` (the REPR data, compose's
tables, a replaced body) come from `moar.allocZeroed`, and a replaced body
that is replaced again is freed with `moar.freeAtSafepoint`. That is
correct only because both are the VM's allocator: an allocator of another
kind behind `P6opaque.zig`'s line would free blocks it did not allocate.
Before one is tried, the zeroed allocations have to go through it too, and
the exchange in serialization.c and `MVM_free_at_safepoint` have to free
with it (`traces/llm/bench/po-port.md`, section 7).

**The hook** (`spesh.zig`) is the C's, arm by arm, with one body where the
C repeats an arm per kind. Every comment it writes is the C's text byte for
byte, format and argument (the census compares them line by line), so an
unsigned value is printed with the C's `%ld` (2**63 reads
-9223372036854775808) and the default arm says "P6Opaque". It leaves the
`decont_*` of a type with a container spec to the container's fetch
(`decontIsAFetch`, as the C hooks do since OB225's fix through
`MVM_6model_container_decont_is_a_fetch`). The arms for a big integer as a
uint box target cannot be reached by a program (compose never makes the
slot and the reader refuses it); unit rows hold their decisions, and a
twin test on made-up instructions compares the Zig hook with the linked
C one.

**The tests** (`src/zig/6model/test/p6opaque_test.zig`). Every older test
runs twice: on the Zig table the test binary builds from `table.zig` and on
the table the linked library has. The twin tests compose one protocol of
types (every attribute kind, single and multiple inheritance, every box
target, the delegates, narrow natives between wider ones) on both sides and
compare the REPR data field by field, NULL-ness included; each side's
serialized row byte for byte, and what each side reads from its own row;
and, as text transcripts per side, the attribute, box and delegate
functions, `copy_to`, `serialize`, `deserialize`, `change_type` and a
collection that moves an object (`P6OPAQUE_TEST_TRANSCRIPTS=1` prints the
transcripts). Throwing paths run in a forked child. In the control
selection the linked table is the C's, so the Zig functions were compared
with the C before the Zig P6opaque first booted; the table test holds the
linked table to the selection through the marker. Beside them: the table
test against the recorded C dump, the four default `pos_funcs` slots by
address, and the layout test: every field of the three structs against
the probes of `layout_probe.c`, with a count of the fields of
`MVMP6opaqueREPRData`, so that a field added to the header without a probe
fails it.

#### The dump and `-Ddebug-helpers`

`dump.zig` is the port of the C's `DEBUG_HELPERS` dump:
`MVM_dump_p6opaque(tc, obj)` prints an object to stderr in the shape of a
constructor call (``Type.new(#`(from Class) $!a=..., ...)``), a nested
P6opaque object the same way and one met before as `<already seen>`. It is
for a debugger: nothing in the VM calls it and no header declares it.

- `-Ddebug-helpers=true` (default `false`) is a field of the `zig_options`
  module of the object and of the test roots. `root.zig` imports the file
  with
  `if (zig_options.debug_helpers and reprSelected("P6opaque")) _ = @import("6model/reprs/p6opaque/dump.zig");`.
  The selection is in it because `P6opaque.c` defines the same symbol
  under `DEBUG_HELPERS`, which a Perl `--debug` build defines for the C
  files: where P6opaque is C the C's dump is the one, and the Zig object
  must not export a second. So the option adds exactly one exported symbol
  where P6opaque is Zig and none where it is C; the zig build defines no
  `DEBUG_HELPERS`.
- `perl Configure.pl --debug --zig=<zig>` adds `-Ddebug-helpers=true` to
  the Makefile's `ZIG_BUILD_FLAGS`, so a Perl debug build has a dump in
  either language.
- In gdb, on a build with debug info (a Perl `--debug` build, a zig build
  with `-Doptimize=debug` or `-Dstrip=false`): `call MVM_dump_p6opaque(tc,
  obj)`, as for the C's dump. On a build without it (a zig build strips the
  object by default) gdb does not know what the function returns and refuses
  the plain call ("has unknown return type; cast the call to its declared
  return type"): `call (void)MVM_dump_p6opaque(tc, obj)`. The plain call
  failed on the Perl `--debug --zig` build too while the Debug object was
  made by Zig's own backend, whose debug info describes `void` as an
  unspecified type; it is made by LLVM since OB232's fix (see "Zig
  implementations").
- It prints through the C library's `fprintf` with the C's format strings.
  The four tests of `dump_tests` in `p6opaque_test.zig`, compiled only with
  the option, hold the text byte for byte to what the C prints, as checked
  under gdb on a Perl `--debug` build (`traces/llm/bench/po-dump.md`); run
  them with `zig build unit-test -Ddebug-helpers=true`. The list of objects
  already seen is one for the process, as in the C, and private to the
  file.

**The evidence** (`traces/llm/bench/po-evidence.md`, section 5, the gate's
second pass, at `817a08d33`, the C reference then), against the control
`-Dzig-reprs=VMArray,P6int,P6num,P6str` on the same tree: `diff.sh
--programs=all` and `--programs=p6opaque` on the four settings exit 0 with
the spesh census equal line for line; the same 3,050 exported names; the
unit tests in four selections and on `-Doptimize=safe`; the collector
oracle; nqp's and Rakudo's `make test` with the control's verdicts; six
spectest runs whose failing-file lists are byte-identical; the
full-cleanup runs; a Perl `--zig` build; AddressSanitizer on the control
without a report; valgrind on the safe head without an invalid access. The
cost, with no bar: user-space instructions per kind 0.98 to 1.04 of the
control's (object attributes equal, native reads 0.5 to 2 % fewer,
auto-vivification up to 3.8 % more with the specialiser); over eight
layouts a side no kind's time interval excludes 1 (the means 0.966 to
1.032), and the largest resident set is within 0.4 % in every kind but
one, where the head's is 1.5 % smaller. Section 7 runs the gate's rows
again at the final tree `d248b4d82` (library C `e35468d15`), after the fix
waves: the prefixes, the collector oracle, nqp's and Rakudo's `make test`,
four spectest runs, the full-cleanup runs, a Perl `--zig` build and
AddressSanitizer on both sides, the head for the first time; every row
passes, and neither side has an ASan report.

### Adding the next REPR

In order:

1. Fix the C first. Read the C file end to end and probe every suspect on
   the C build. A detected bug is fixed in the C (and in the same commit in
   any Zig REPR that has the same code), or registered when the owner rules
   so; it is never copied into the port on purpose. A defect found later,
   while porting, is handled the same way: recorded, ruled on, fixed in the
   C and the Zig alike, never reproduced in the Zig meanwhile.
2. Name the C reference, and name it again after every change to the
   library's C. The C reference is the commit the port is compared with:
   its KB rows, nqp's and Rakudo's `make test` and the spectest at the
   latest roast show no new failure against the campaign's base. Every
   later commit that changes the library's C (a fix found by a review, a
   ruling, the gate's ASan row) is followed by that run again before the
   port is compared again, since both sides of the gate compile the shared
   C. P6opaque's ran five times (`po-interlude.md`, section 4).
3. Record what the C REPR does before any Zig exists: differential programs
   under `tools/bench/repr/` whose output is repeatable on the C build, the
   spesh census of each program that a hook rewrites, layout probes, and
   the C table as `dumpOps` prints it
   (`src/zig/6model/test/<name>_vtable_c.tsv`), taken from a build in which
   the REPR is still C. Once the `[zig-reprs]` line exists that is a build
   whose selection leaves the REPR out.
4. Write the conventions the C keeps on its data into the header of the
   REPR's top file before the code: the sentinels, the owners of each
   block, and per field and per path (compose, the reader, the exchange)
   whether it is NULL. Then follow the table, and have the tests compare
   the NULL-ness of every pointer field with the C's. P6opaque's table is in
   `P6opaque.zig`.
5. Write the tests before the code, as twin tests: each case runs through
   the Zig functions (the table the test binary builds) and through the
   table the linked library has, in one process, and the two answers are
   compared; a case that throws runs in a forked child (`childRun`). In the
   control selection the linked table is the C's, so the Zig is compared
   with the C before it boots. The table test calls
   `expectLinkedTableAsSelected` (see "The marker"): without it a twin test
   in a selection that has the REPR in Zig compares the Zig with itself and
   passes.
6. Write `src/zig/6model/reprs/<Name>.zig` with the allocator (if the REPR
   owns memory outside the collector's heap), `pub const ops_table`, its
   `*_initialize` and its exports (`shared.exportSymbols`, or the loop of
   `VMArray.zig`). Put the functions, the declaration struct and the
   `repr.Ops` table in an export-free directory or file beside it
   (`p6opaque/table.zig`, `p6/int.zig`), never in the top file: a test
   cannot import the top file, whose exported symbols the linked library
   defines too, and the table test and the twin tests need the table that
   ships, not a copy of its declaration.
7. A hook writes its comments in the C's text byte for byte, format,
   argument and order (the census compares the instructions and the
   comments line by line); what the C prints oddly is printed the same
   (`%ld` of an unsigned value, "P6Opaque"). An arm no program reaches gets
   unit rows on its decision.
8. Add the import to the block in `src/zig/root.zig`, exactly in this form
   on a line of its own (the build compares the trimmed line):

   ```zig
       if (reprSelected("<Name>")) _ = @import("6model/reprs/<Name>.zig");
   ```

   a field `<Name>` in `repr.ZigReprOps` (`src/zig/6model/repr.zig`), and
   the entry in `root.zig`'s `zig_repr_ops`, in the form of the others
   (`.<Name> = if (reprSelected("<Name>")) @import("6model/reprs/<Name>.zig").ops_table else null`);
   `root.zig` does not compile a selected REPR without its field. Commit
   these. The line in the `[zig-reprs]` section of `build/sources.list`,

       src/zig/6model/reprs/<Name>.zig: src/6model/reprs/<Name>.c

   is held back: it stays in the working tree, in no commit, until the
   gate has passed, and is then committed alone. With the root lines
   committed and no `[zig-reprs]` line, a default build and a Perl `--zig`
   build of every commit before the gate keep the REPR in C, and the commit
   that adds the line has exactly the tree the gate measured. Commit every
   other change by naming its paths, check before each commit and each
   measured build that `git diff --stat` shows that one line and nothing
   else, and name every build "`<commit>` + the held-back line" in its
   record. `<Name>` is the Zig file's base name and is what `-Dzig-reprs`
   knows the REPR by, so it must differ from every other line's. Without the
   root line, a build that selects the REPR stops at configure time with the
   message above.
9. The layouts stay in the C headers. Pin what the Zig relies on: member
   types at compile time, as `vmarray/kinds.zig` checks that each `slots`
   union member points at its row's element type and `p6/int.zig` checks
   its width table against the union of `P6int.h`; sizes and offsets
   against the C compiler's layout, as the `repr-test` tests compare
   `@sizeOf`/`@offsetOf` with the probe functions of
   `src/zig/test/layout_probe.c`, compiled by the C compiler. A probe
   measures alignment with `offsetof`, not with `moar.h`'s `ALIGNOF`
   (`cfix-open-bugs.md` OB35), and an offset the JIT hard-codes is probed
   as the JIT reads it (`offsetof(MVMP6opaque, body.replaced)`, not the
   offset within the body).
10. Compare: the control is the list without the new REPR
    (`-Dzig-reprs=VMArray,P6int,P6num,P6str,P6opaque` against the default
    once a sixth REPR exists), same commit, `tools/bench/repr/diff.sh` on
    every setting, the unit tests in every selection and under
    `-Doptimize=safe -Dstrip=false`, and the rows of the P6opaque gate
    (`traces/llm/specs/2026-12-11-zig-p6opaque-repr-design.md`, 4.1).

What else the P6opaque port met:

- **Zig loads every file an `@import` names, in a branch that is taken or
  not.** A test commit that imports a file the next commit adds does not
  build, whatever the selection (`781b57a8d` of P6opaque is red as a
  commit). The other way round, a file that nothing imports yet is not
  analysed at all: a commit that adds it builds without having checked it.
  Order the commits so that each one builds and has run its tests, or say
  in the record which one does not.
- **Keep the object's build shape** (`build/zig/zigimpl.zig`, OB232):
  `use_llvm = true` in every mode, for the object as for the test roots,
  and `stack_check = false` for the object's modules in Debug. Without them
  a Perl `--debug --zig` build's `moar` does not link (see "Zig
  implementations").
- **Two project rulings (2026-12-16).** The hand-enabled expression JIT
  (`MVM_JIT_EXPR_ENABLE`, `src/jit/*.expr`) needs no attention: no check is
  run under it, and a finding only under it is out of scope
  (`cfix-open-bugs.md` OB239). 32-bit support is dropped: new and touched
  code is for 64-bit pointers only and says so at compile time
  (`p6opaque/layout.zig`, the `_Static_assert` in `P6bigint.h`), and where
  dropping 32-bit changes a bytecode shape, matching the C's shape is
  waived.

## Memory checkers

### AddressSanitizer: `-Dasan`

    zig build install --prefix /abs/path/to/prefix -Dasan=true
    ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1 /abs/path/to/prefix/bin/moar ...

**What it builds.** Every C file of libmoar, of the bundled libraries (libuv, libtommath, dyncall,
sha1, cmp) and of `moar` is compiled with `-fsanitize=address -fno-omit-frame-pointer -g`
(`thirdparty.asan_cflags`), on top of the flags and the optimisation mode of the build asked for
(`-O3` by default, the only mode it was run in). mimalloc is left out, because
AddressSanitizer has to own `malloc`: `-Dmimalloc=true` with `-Dasan` is a configure error. Symbols
and frame pointers are kept in the C objects and in the Zig object (`-Dstrip` is forced to `false`),
so a report names function, file and line, and the runtime's unwinder can walk through Zig frames.
Link-time optimisation stays as `-Dlto` says. `-Dasan` with `-Dstatic=true` is refused: it was not
tried.

**Where the runtime comes from.** Zig 0.17.1 instruments C (its clang is 22.1.8) but ships no
AddressSanitizer runtime (`lib/zig` has `libtsan` and `ubsan_rt.zig` only): `zig cc
-fsanitize=address` compiles, and its link ends with `undefined symbol: __asan_init` and the other
`__asan_*` names. The build therefore links a shared runtime from outside zig,
`-Dasan-runtime=<absolute path>`, by default the system clang's: what `clang
-print-file-name=libclang_rt.asan.so` prints, then `libclang_rt.asan-<arch>.so` (the older layout).
The path has to name an existing file; the configure step refuses anything else.
The instrumented objects check the runtime's interface version when they start
(`__asan_version_mismatch_check_v8`); clang 23.1.5's runtime, the one this was run with, exports
that name. gcc 16's `libasan.so.8` exports it too and a `moar` linked with it starts, but six unit
tests of the collector that start a thread die inside that runtime (`AddressSanitizer failed to
deallocate 0x40000 (262144) bytes`), so use a clang's.

The runtime must be the first library an executable names, or it refuses to start (`ASan runtime
does not come first in initial library list`). `moar` and the libmoar-linked test and benchmark
binaries link it before libmoar. Its directory is the last entry of their RUNPATH, behind
`$ORIGIN/../lib` and `<prefix>/lib`, so that a runtime in a system directory does not bring that
directory's `libmoar.so` in ahead of the build's.

**What it watches, and what it does not.**

- Watched: every load and store of the instrumented C (MoarVM's own C files, the bundled
  libraries, `main.c`) against the heap blocks of `malloc`, `calloc`, `realloc` and `free`, which
  the runtime replaces for the whole process, the C stack frames and the C globals; `memcpy`,
  `memmove` and `memset` called from that C (the compiler turns them into `__asan_memcpy` and its
  siblings); the C library's string functions that libmoar imports (`strcmp`, `strcpy`, `strncpy`,
  `strchr`, `strdup`, `memchr`, `memmem` and others), which the runtime intercepts. A segmentation
  fault anywhere in the process is reported with its stack.
- Heap blocks the Zig code allocates come from the same `malloc`, so they have red zones and
  stay in quarantine after `free`: the C is caught when it touches one wrongly.
- Not watched: **the Zig code's own loads and stores.** The Zig object (the hash engine, the
  collector, the Zig REPRs, the shims) is compiled by zig without instrumentation, and its
  `memcpy`, `memmove`, `memset` and `strlen` are the copies zig links into libmoar (local symbols
  there), not the runtime's. With the default REPRs an overrun inside `VMArray`, `P6int`,
  `P6num`, `P6str` or `P6opaque` is seen only if it ends in a segmentation fault or if C later
  touches the damage; `-Dzig-reprs=false` puts those REPRs back in C, where they are watched
  (the P6opaque gate ran AddressSanitizer on its control, where P6opaque is C, and valgrind on
  its head). `strlen`
  called from C is zig's copy too, so an overread by `strlen` itself is not reported. The same
  holds for C's `memcmp`: the compiler turns it into `bcmp`, zig's `bcmp` is a local symbol of
  libmoar too, and libmoar has no `memcmp` symbol at all, so an overread by a `memcmp` in the C
  (string comparison, the bytecode reader, the callsite interning, libuv) is not reported.
- Not watched: memory MoarVM hands out from blocks of its own. The nursery is one large block
  and each generation-2 size class is carved from pages, so an overrun from one object into its
  neighbour stays inside a valid block and is not reported; neither is a read of a dead object
  whose page is still mapped. The call-stack regions (the `work` and `env` registers of frames
  and the argument buffers of stack frames) and the specialiser's region allocator
  (`src/core/regionalloc.c`) are carved from large blocks in the same way, so a register index
  out of range in the interpreter is not reported either. The C has no poisoning hooks for these (`src/memdebug.h` holds
  valgrind macros nothing uses). An overrun past the end of such a block, or of anything
  allocated on its own with `MVM_malloc` (REPR data, a VMArray's slots, a P6opaque's replaced
  body, strings' storage), is reported.
- Not watched: machine code the JIT emits, and the assembly of dyncall.

**Options at run time.** The runtime reads `ASAN_OPTIONS`. The ones the port's runs used:

| Option | Why |
|---|---|
| `detect_leaks=0` | leak detection is on by default and reports at exit; the unit tests keep blocks of their own, and the suites have not been triaged under it |
| `allocator_may_return_null=1` | by default the runtime aborts on an allocation it cannot serve; with this `malloc` returns NULL and MoarVM's own "Memory allocation failed" is what the caller sees (tests of refused sizes expect it) |
| `exitcode=66` | a process the runtime stops exits with 1 by default, which is also what an uncaught nqp exception gives |
| `log_path=<dir>/report` | each report goes to `<dir>/report.<pid>` instead of standard error, which a test may capture or close |

`zig build test -Dasan=true` builds and runs the unit tests against the instrumented libmoar; with
the first two options in the environment its result is that of the default build, without them
three of the four libmoar-linked roots fail: on leak reports for blocks the tests themselves keep
(among them four tests that fork a child and check its exit status), and on one test that expects
MoarVM's message for a refused allocation. Zig keeps a passing test run in its cache and does not
look at `ASAN_OPTIONS`: after a pass, the same step with other options prints the cached result.

**nqp and Rakudo.** Both compile their runners with the `cflags` of `nqp::backendconfig` and link
them with `zig cc` and its `ldflags`. Under `-Dasan` `cflags` has the three flags, `ldflags` starts
with the runtime's path and `ldrpath` ends with the runtime's directory, so configuring nqp with
`--with-moar=<prefix>/bin/moar --prefix=<prefix>` and Rakudo with `--with-nqp=<prefix>/bin/nqp
--prefix=<prefix>` gives runners that are instrumented and start. A runner built against another
prefix cannot map an AddressSanitizer libmoar through `LD_LIBRARY_PATH`: it is not linked with the
runtime, and the runtime refuses to start. A runner built against one AddressSanitizer prefix
can map the libmoar of another one that way. A relocatable runner would not find the runtime (the
relocatable `ldrpath` does not carry the runtime's directory, which is not on the loader's default
path); `--relocatable` is not supported by the port.

Under the instrument one file of Rakudo's `make test` fails in most runs with a segmentation
fault in `run_handler`: `t/02-rakudo/26-channel-closed-promise-race.t` (OB56 of the open bugs
register, in the C the port shares with upstream; the ordinary builds pass it). It is the second
known failing file there, beside `t/04-nativecall/02-simple-args.t`.

### valgrind

Valgrind (memcheck) watches every load and store of the process, the Zig code and the JIT's machine
code included, so it is the instrument for the Zig side: where AddressSanitizer sees only a
segmentation fault in Zig code, or nothing, valgrind names the access. It needs a build whose
`malloc` is the C library's, with symbols and debug info:

    zig build install --prefix /abs/path/to/prefix -Dmimalloc=false -Dstrip=false
    valgrind --error-exitcode=99 --num-callers=40 --smc-check=all-non-file --partial-loads-ok=no \
        --suppressions=traces/llm/bench/kb-valgrind-raw/kbv.supp \
        /abs/path/to/prefix/bin/nqp-m program.nqp

**The build.** `-Dmimalloc=false`: valgrind replaces the C library's `malloc`; mimalloc's heap
would be a few large blocks to it. `-Dstrip=false`: symbols and debug info (DWARF 4) stay in the C
objects and in the Zig object, so a report names function, file and line for both, inlined frames
included. Nothing else is needed: the default optimisation (`-O3`, `-Dcpu=x86_64_v3`, LTO, the JIT)
runs under valgrind 3.22 without an instruction it cannot decode, and frame pointers are not needed
(valgrind unwinds with the call frame information; a frame of JIT code shows as one `???` line and
the stack goes on below it). LTO gives static functions that it keeps out of line a numbered name
(`initialize.3080`), which differs from build to build; a suppression names such a function with a
trailing `*`.

**The options.**

| Option | Why |
|---|---|
| `--error-exitcode=99` | an exit status no nqp or Rakudo program gives by itself. A process that dies of a signal ends with the signal's status (139), after valgrind's report of the fault. A wild write that breaks valgrind's own heap ends with valgrind's assertion (`m_mallocfree.c ... bszB_lo == bszB_hi`), no error summary and exit 1, like an nqp exception: look at the output, or add `--exit-on-first-error=yes` |
| `--num-callers=40` | a stack from the interpreter down through the collector is deeper than the default 12 |
| `--smc-check=all-non-file` | the JIT writes machine code into anonymous memory |
| `--partial-loads-ok=no` | by default valgrind lets an aligned load pass when only its first bytes are inside a block (8 bytes read from a block of 4) and marks the rest undefined; AddressSanitizer reports such a load, and with this option valgrind does too. No report came from it on programs without a defect (nqp's suite on both REPR selections) |
| `--suppressions=.../kbv.supp` | one entry: `realloc` of 0 bytes in the specialiser's `merge_graph` (`src/spesh/inline.c`), reported on nearly every program in which a frame is inlined; the file says why it is harmless with glibc |
| `--exit-on-first-error=yes` | for a wild write (a `memset` of a huge range): without it valgrind reports every word until its own heap bookkeeping breaks |
| `--leak-check=full` with the runner's `--full-cleanup` | a leak check: `moar` ends without freeing its heap unless `--full-cleanup` is given |

**The specialiser.** Under valgrind the threads run one at a time and a short program is fifty to
seventy times slower (`nqp-m -e 'say(1)'` 25 ms against 1.5 s), so the specialiser's thread comes
late: a short program can end before its hot code is specialised or compiled by the JIT, and a
defect that needs the JIT does not show. With `MVM_SPESH_BLOCKING=1` the program waits for the
specialiser and the run is the same every time. `MVM_JIT_DISABLE=1` and `MVM_SPESH_DISABLE=1` take
the JIT and the specialiser out when a report is to be narrowed down.

**What it watches, and what it does not.**

- Watched: every load and store of the process, in C, in Zig (the collector, the hash engine, the
  Zig REPRs, zig's own `memcpy` and `memset`), in the JIT's machine code and in the C library,
  against the blocks of `malloc`, `calloc`, `realloc` and `free`; the use of a value that was
  never written (in a branch, as an address, in a system call); a `realloc` of 0 bytes; and,
  with the two options above, blocks that are never freed.
- Not watched: memory MoarVM hands out from blocks of its own, as with AddressSanitizer. The
  nursery is one block and generation 2 is pages: an overrun from one object into the next, or a
  read of a dead object, stays inside a live block (`src/memdebug.h` has valgrind's pool macros
  defined empty, and nothing uses them). The same holds for the call stack's regions and the
  specialiser's region allocator.
- Not watched: an access that is inside a valid block under a wrong layout; the bounds of
  arrays on the C stack and of globals (memcheck has no red zones there); races between threads
  (memcheck is not a race detector, and it changes the timing); overlapping source and
  destination of a `memcpy` inside libmoar (its `memcpy`, `memmove`, `memset` and `bcmp` are zig's
  own, local symbols, not the C library's that valgrind replaces with checking ones; their loads
  and stores are still watched).

**Where it runs.** On the machine the port is developed on valgrind 3.25.1 stops before any
program starts: the dynamic linker of the installed glibc is stripped and the configured debuginfod
server does not have its debug symbols (`A must-be-redirected function whose name matches the
pattern: memcmp in an object with soname matching: ld-linux-x86-64.so.2 was not found`). The runs
are therefore made in a container whose distribution ships the symbols (Ubuntu 24.04: glibc 2.39
with `libc6-dbg`, valgrind 3.22; `Containerfile.kbv-ubuntu2404`), without network, with the host's
zig (one static executable and its library directory) mounted read-only. The scripts are in
`traces/llm/bench/kb-valgrind-raw/`, each with its manual in its header:

    kbv-build.sh kbv-zz <commit>                       # export the commit, build the prefix in the container
    kbv-build.sh kbv-c4 <commit> -Dzig-reprs=false     # the same with the REPRs in C
    kbv-nqp.sh kbv-zz                                  # nqp built in the container against the prefix
    KBV_RAKUDO=HEAD kbv-nqp.sh kbv-zz                  # nqp, then Rakudo
    KBV_ENV="MVM_SPESH_BLOCKING=1" KBV_MOUNTS=/dir kbv-run.sh kbv-zz nqp-m /dir/program.nqp
                                                       # the program under valgrind (the command line above)
    kbv-suite.sh kbv-zz nqp-kbv-zz                     # nqp's test files under valgrind, one job

`kbv-run.sh` exits with the program's status, 99 when valgrind reported an error, the signal's
status after a fault. `kbv-build.sh` builds from `git archive` of the commit (and of the submodules
under `3rdparty/` at the commits it records), never from the working tree; it removes the prefix
first, so `kbv-nqp.sh` is run again after it. The container has no network: the `translate_c`
package is copied from the checkout's `zig-pkg/`. A runner built on the host does not start in the
container (it is linked against the host's newer glibc), which is why nqp is built there too.

Rakudo is built the same way (`KBV_RAKUDO=<commit> kbv-nqp.sh kbv-zz`, nqp then Rakudo, about five
minutes) and runs under valgrind: `kbv-run.sh kbv-zz raku -e 'say 1'` takes 4.7 s against 0.13 s
plain, and `raku --full-cleanup` under `--leak-check=full` frees every block. `KBV_SUITE_PROJECT=rakudo
kbv-suite.sh kbv-zz OUT t/04-nativecall` runs Rakudo's files named (prove's `--ignore-exit`, as
Rakudo's `t/harness5`; a report is then in the logs only); `t/04-nativecall` with one more file took
16 minutes.

The record is `traces/llm/bench/kb-valgrind.md`: every report AddressSanitizer gives for the
reproductions of the repossession defects valgrind gives too, and four rows more on the default
build, where the access is in a Zig REPR; OB23 named inside zig's `memset` under the Zig
`VMArray`; nqp's suite on both REPR selections without a report. Timings there (a start, a
reproduction, the suite) are for planning a run.

## Not yet supported

Any OS other than linux, any CPU other than x86_64, system libuv/libtommath/libffi, MSVC, coverage
builds, sanitizers other than AddressSanitizer (`-Dasan`), an AddressSanitizer build of the static
library, `--relocatable`.

Not planned (project rulings of 2026-12-16): a 32-bit target (the Zig P6opaque and P6bigint's body
helpers assert 64-bit pointers at compile time), and work on the hand-enabled expression JIT
(`MVM_JIT_EXPR_ENABLE`): `zig build test` still runs its one loop with it, but a defect seen only
under it is out of scope (`cfix-open-bugs.md` OB239).
