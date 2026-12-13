#!/usr/bin/env python3
"""The spesh census of a differential program: which instructions the
specialiser left or produced for box, unbox, decont and attribute access in
the program's own routines.

Usage: spesh-census.py SPESH_LOG PROGRAM_FILE [--ops=p6opaque] > CENSUS

SPESH_LOG is what a run with MVM_SPESH_LOG=<file> (and MVM_SPESH_BLOCKING=1)
wrote. PROGRAM_FILE is the program's file name (p6int-diff.nqp): a routine
belongs to the program when the log gives that file for it, or when its name
starts with `census_` (the loops the nqp programs compile from text at run
time, one copy per type, are named census_<type>_<operation>; their file is
the compiler's, not the program's).

The log holds, per specialisation, the routine before and after. Only the
"After:" graph is read. For each specialisation of a routine of the program,
in the order of the log, the census prints one line per instruction of
interest:

    <routine> #<n>: <instruction> <operands>[ # <comment>][ # not rewritten, type <name>]

  <routine>  the routine's name for a census_ routine, else <name>@<line>
             (`<block>` for a routine without a name);
  <n>        1 for the routine's first specialisation in the log, 2 for the
             second, and so on;
  <operands> as the log prints them (registers, literals, spesh slot
             numbers), blanks squeezed;
  <comment>  what the REPR's spesh hook wrote on an instruction it rewrote
             ("box_i into a i64", "unbox_n from a n64"), without the log's
             running number;
  not rewritten, type <name>
             on a box_*, unbox_* or decont_* that is still the general
             instruction: the type the specialiser knew for its type operand
             (the third operand of a box, the second of an unbox or decont),
             from the graph's facts, or `not known`. This is the line that
             says a hook was asked and left the instruction alone.

A specialisation without any such instruction prints `<routine> #<n>: (none)`.
Instructions of interest: box_*, unbox_*, decont_*, sp_fastbox_*,
sp_fastcreate, sp_get_*, sp_bind_*, the getattr and bindattr forms and
sp_p6oget_*, sp_p6obind_*. With --ops=p6opaque, for the P6opaque programs,
also const_i64, const_n64 and const_s (P6opaque's hook folds the unbox of a
known value into a constant), sp_getvc_o and sp_getvt_o (its getattr of an
auto-vivifying attribute in a type that is not a mixin), and any other
instruction, whatever its name, that carries one of two comments of
P6opaque's hook: "reprop <op> unsupported in P6Opaque <type>" (the hook was
asked about an op it has no arm for: elems, atpos_*, atkey_*, existskey and
the like, left as they are) and "unboxed literal string" (the unbox of a
known string box, folded into sp_getspeshslot). Without the option the
output is what it was before the option existed.

Nothing printed is an address: a type is named by the debug name the program
gave it. tools/bench/repr/diff.sh --programs=p6 makes one census per run of
the spesh setting and requires the censuses of a side to be equal and the
base's equal to the head's; --programs=p6opaque the same with --ops=p6opaque.
"""
import re
import sys

INTERESTING = re.compile(
    r"^(?:(?:box|unbox|decont)_[iuns]"
    r"|sp_fastbox_\w+|sp_fastcreate|sp_get_\w+|sp_bind_\w+"
    r"|(?:get|bind)attrs?_[iunso]|sp_p6o(?:get|bind)\w*)$"
)
# What --ops=p6opaque adds to INTERESTING.
P6OPAQUE_CONSTANTS = re.compile(r"^(?:const_(?:i64|n64|s)|sp_getv[ct]_o)$")
# With --ops=p6opaque an instruction of any name is kept when one of its
# comments is one of these two of P6opaque's hook: the default arm's
# ("reprop %s unsupported in P6Opaque %s") and the string fold's.
P6OPAQUE_HOOK_COMMENT = re.compile(r"unsupported in P6Opaque |^unboxed literal string$")
# Operand that carries the type, by position, of the general instructions.
TYPE_OPERAND = {"box": 2, "unbox": 1, "decont": 1}
GENERAL = re.compile(r"^(box|unbox|decont)_[iuns]$")
SPECIALIZATION = re.compile(r"^Specialization of '(.*)' \(cuid: .*\)$")
SPESH_OF = re.compile(r"^Spesh of '(.*)' \(cuid: .*, file: (.*):(-?\d+)\)$")
INSTRUCTION = re.compile(r"^      ([A-Za-z_][A-Za-z0-9_]*)\s*(.*)$")
COMMENT_LINE = re.compile(r"^      # \[\d+\] (.*)$")
TRAILING_COMMENT = re.compile(r"^(.*?)  # \[\d+\] (.*)$")
FACT = re.compile(r"^\s*(r\d+\(\d+\)): ")
FACT_TYPE = re.compile(r"\(type: (.*)\)$")
REGISTER = re.compile(r"r\d+\(\d+\)")


def squeeze(text):
    return re.sub(r"\s+", " ", text).strip()


def main():
    arguments = sys.argv[1:]
    keep_p6opaque_instructions = False
    if len(arguments) == 3 and arguments[2] == "--ops=p6opaque":
        keep_p6opaque_instructions = True
        arguments = arguments[:2]
    if len(arguments) != 2:
        sys.stderr.write("usage: spesh-census.py SPESH_LOG PROGRAM_FILE [--ops=p6opaque]\n")
        return 64
    log_path, program_file = arguments[0], arguments[1]
    specialization_counts = {}
    # state: None outside an After graph; "head" on the line after "After:";
    # "graph" in the instructions; "facts" in the facts.
    state = None
    routine_key = None
    pending_comments = []
    # Each entry: [instruction, operands, comments, type_register or None]
    entries = []
    fact_types = {}

    def flush():
        if routine_key is None:
            return
        count = specialization_counts.get(routine_key, 0) + 1
        specialization_counts[routine_key] = count
        prefix = "%s #%d: " % (routine_key, count)
        if not entries:
            print(prefix + "(none)")
        for instruction, operands, comments, type_register in entries:
            line = prefix + instruction + (" " + operands if operands else "")
            for comment in comments:
                line += " # " + comment
            if type_register is not None:
                line += " # not rewritten, type " + fact_types.get(type_register, "not known")
            print(line)

    with open(log_path, encoding="utf-8", errors="replace") as log:
        for raw_line in log:
            line = raw_line.rstrip("\n")
            if state is None:
                if line == "After:":
                    state = "head"
                continue
            if state == "head":
                match = SPESH_OF.match(line)
                routine_key = None
                entries = []
                fact_types = {}
                pending_comments = []
                if match:
                    name, file_name, line_number = match.group(1), match.group(2), match.group(3)
                    if name.startswith("census_"):
                        routine_key = name
                    elif file_name.endswith(program_file):
                        routine_key = "%s@%s" % (name or "<block>", line_number)
                state = "graph"
                continue
            if line.startswith("Specialization took") or line == "========" or SPECIALIZATION.match(line):
                flush()
                state = None
                routine_key = None
                continue
            if routine_key is None:
                continue
            if state == "graph":
                if line == "Facts:":
                    state = "facts"
                    continue
                comment_match = COMMENT_LINE.match(line)
                if comment_match:
                    pending_comments.append(squeeze(comment_match.group(1)))
                    continue
                instruction_match = INSTRUCTION.match(line)
                if not instruction_match:
                    continue
                instruction, rest = instruction_match.group(1), instruction_match.group(2)
                comments = pending_comments
                pending_comments = []
                interesting = bool(INTERESTING.match(instruction)
                                   or (keep_p6opaque_instructions and P6OPAQUE_CONSTANTS.match(instruction)))
                if not interesting and not keep_p6opaque_instructions:
                    continue
                trailing = TRAILING_COMMENT.match(rest)
                if trailing:
                    rest = trailing.group(1)
                    comments = comments + [squeeze(trailing.group(2))]
                if not interesting and not any(P6OPAQUE_HOOK_COMMENT.search(comment) for comment in comments):
                    continue
                operands = squeeze(rest)
                type_register = None
                general = GENERAL.match(instruction)
                if general:
                    registers = REGISTER.findall(operands)
                    position = TYPE_OPERAND[general.group(1)]
                    type_register = registers[position] if position < len(registers) else "none"
                entries.append([instruction, operands, comments, type_register])
            elif state == "facts":
                fact_match = FACT.match(line)
                if fact_match:
                    type_match = FACT_TYPE.search(line)
                    if type_match:
                        fact_types[fact_match.group(1)] = type_match.group(1)
    if state is not None:
        flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
