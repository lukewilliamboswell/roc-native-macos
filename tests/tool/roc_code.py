"""Check the machine code that a job can be switched out of.

A job can give way before any instruction of `__TEXT,__text` and go on on
another thread (host/zig/src/preempt.zig). So no code there may use storage that
belongs to a thread, or keep a word further below the stack pointer than the red
zone. The host's code is in `__TEXT,__host`, and is not looked at.

An address below the stack pointer that is made in another register first is
not seen. A program with Roc's interpreter is left out, because no job gives way
in one.

    roc_code.py PROGRAM...
"""

import re
import subprocess
import sys

RED_ZONE = 128
# As in host/zig/src/stop.zig.
INTERPRETER = "_roc_entrypoint_from_image"
SECTION = re.compile(r"sectname (\S+)\s+segname (\S+)\s+addr (0x\w+)\s+size (0x\w+)")
LINE = re.compile(r"^\s*(\w+):\s+(\S+)\s*(.*)$")
# arm64: `[sp, #-0x90]` is a word below the stack pointer. `[sp, #-0x90]!` moves
# the pointer there. x86_64: `-0x90(%rsp)`.
BELOW = re.compile(r"\[sp, #-(0x[0-9a-f]+|\d+)\](?!!)|-(0x[0-9a-f]+)\(%rsp\)")
# arm64 asks a register for the thread's storage, x86_64 a segment.
OWN = re.compile(r"^x\d+, TPIDR|^%[gf]s:0x[0-9a-f]+, %r\w+$", re.IGNORECASE)
# Constants and tables that compilers put among the code.
DATA = re.compile(r"___anon_|^LCPI|^l_switch\.table|^lJTI")
PAGE = re.compile(r"^(x\d+), .*?(0x[0-9a-f]+)")
BASE = re.compile(r"\[?(x\d+)(?:, #(0x[0-9a-f]+|\d+))?\]?$")
RELATIVE = re.compile(r"\(%rip\).*?(0x[0-9a-f]+)")


def output(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def faults(sections, listing):
    """What a program's code may not do, one line for each place, and how many
    instructions were read."""
    local = [(start, start + size) for name, _, start, size in sections if name.startswith("__thread_")]
    pages, function, found, count = {}, "", [], 0
    for line in listing.splitlines():
        if line.endswith(">:"):
            function, pages = line.split("<", 1)[1][:-2], {}
            continue
        match = LINE.match(line)
        if not match or DATA.search(function):
            continue
        count += 1
        at, name, rest = match.groups()
        below = BELOW.search(rest)
        if below and int(below[1] or below[2], 0) > RED_ZONE:
            found.append(f"{function} at 0x{at} keeps a word below the red zone: {name} {rest}")
        target = None
        if name == "adrp" and (page := PAGE.match(rest)):
            pages[page[1]] = int(page[2], 16)
            continue
        if name in ("add", "ldr") and "," in rest and (base := BASE.search(rest.split(", ", 1)[1].split(" ;")[0])) and base[1] in pages:
            target = pages[base[1]] + int(base[2] or "0", 0)
        elif relative := RELATIVE.search(rest):
            target = int(relative[1], 16)
        if name in ("mrs", "movq") and OWN.search(rest):
            found.append(f"{function} at 0x{at} asks for the thread's storage: {name} {rest}")
        elif target is not None and any(start <= target < end for start, end in local):
            found.append(f"{function} at 0x{at} uses a thread-local: {name} {rest}")
    return found, count


def check(program):
    if INTERPRETER in output("nm", "-j", program).split():
        print(f"{program}: an interpreter, in which no job gives way")
        return []
    sections = [(n, s, int(a, 16), int(z, 16)) for n, s, a, z in SECTION.findall(output("otool", "-l", program))]
    listing = lambda name: faults(sections, output("objdump", "--disassemble", "--no-show-raw-insn", f"--section={name}", program))
    found, count = listing("__text")
    if count == 0:
        return [f"{program}: no code was read"]
    # The host's own code has some, which shows that they are recognised.
    known = [fault for fault in listing("__host")[0] if "thread-local" in fault]
    if not known:
        return [f"{program}: no thread-local was found in the host's code either, so the search is wrong"]
    print(f"{program}: {count} instructions, {len(known)} thread-locals in the host's code and {len(found)} faults in Roc's")
    return [f"{program}: {fault}" for fault in found]


if __name__ == "__main__":
    problems = [problem for program in sys.argv[1:] for problem in check(program)]
    print("\n".join(problems[:20]), file=sys.stderr)
    sys.exit(bool(problems) or len(sys.argv) < 2)
