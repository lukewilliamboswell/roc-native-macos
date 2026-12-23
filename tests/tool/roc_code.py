"""Check the machine code that a job can be switched out of.

A job can give way before any instruction of the section with Roc's code and go
on on another thread (host/zig/src/preempt.zig). So no code there may use storage
that belongs to a thread, ask a function of the system for it, or keep a word
further below the stack pointer than the red zone. The host's code is in
`__TEXT,__host` and is not looked at.

What cannot be read is a fault too: a line of an unknown form, an instruction that
the disassembler does not know, and a call into what was taken for constants. An
address below the stack pointer that is made in another register first is not seen,
nor is a thread-local whose page comes from another function. Programs in which no job
gives way are left out: those with Roc's interpreter, and those for Intel.

    roc_code.py [PROGRAM...]

Each run first asks for a fault in every form that it must find.
"""

import re
import subprocess
import sys

RED_ZONE = 128
# A job's stack (`WorkerRuntime.stackBytes`). A constant can look like a word further below.
STACK = 64 << 20
# As in host/zig/src/stop.zig.
INTERPRETER = "_roc_entrypoint_from_image"
SECTION = re.compile(r"sectname (\S+)\s+segname (\S+)\s+addr (0x\w+)\s+size (0x\w+)")
LINE = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")
# What objdump writes between the instructions.
OTHER = re.compile(r"^$|^\s*\.\.\.$|^Disassembly of section |:\s+file format ")
UNKNOWN = ("<unknown>", "(bad)")
# arm64: `[sp, #-0x90]` is a word below the stack pointer. `[sp, #-0x90]!` moves
# the pointer there. x86_64: `-0x90(%rsp)`, or with an index `-0x90(%rsp,%rax)`.
BELOW = re.compile(r"\[sp, #-(0x[0-9a-f]+|\d+)\](?!!)|-(0x[0-9a-f]+)\(%rsp[,)]")
# arm64 asks a register for the thread's storage, x86_64 a segment.
OWN = re.compile(r"\bTPIDR|%[gf]s:", re.IGNORECASE)
# Constants and tables that compilers put among the code.
DATA = re.compile(r"^l_*anon_\d+$|^lCPI\d+_\d+$|^LCPI\d+_\d+$|^l_switch\.table\.|^lJTI\d+_\d+$|^LJTI\d+_\d+$|^ltmp\d+$|^l_crypto\.blake3\.msg_schedule$")
PAGE = re.compile(r"^(x\d+), .*?(0x[0-9a-f]+)")
BASE = re.compile(r"\[?(x\d+)(?:, #(0x[0-9a-f]+|\d+))?\]?$")
RELATIVE = re.compile(r"\(%rip\).*?(0x[0-9a-f]+)")
JUMP = re.compile(r"^(b|b\.\w+|bl|cbn?z|tbn?z|callq?|j\w+)$")
TARGET = re.compile(r"0x([0-9a-f]+)(?: <[^>]*>)?$")
THROUGH = re.compile(r"^br |^jmpq? +\*")
# After one of these the words are constants, unless something jumps to one.
ENDS = re.compile(r"^(b|br|ret|retq|brk|udf|jmpq?|ud2|hlt)$")
# What Roc's code may call in the system: functions of their arguments alone.
PURE = set("memcpy memmove memset memcmp bzero".split()) | {
    name + kind
    for name in "acos asin atan atan2 ceil cos exp exp2 floor fma fmod log log10 log2 pow round sin tan trunc".split()
    for kind in ("", "f")
}


def output(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def faults(listing, local=(), text=(), names=None, host=()):
    """What a program's code may not do, one line for each place, how many
    instructions were read and how many words were taken for constants.

    `local` is where thread-locals are, `text` where the code of `listing` is, and
    `host` where the host's is. `names` has the function of the system behind each
    address outside them that leads to one."""
    names = names or {}
    within = lambda ranges, at: any(start <= at < end for start, end in ranges)
    constants, found, skipped, functions = [], [], 0, []
    function = ""
    # A long line has its comment on the next one.
    for line in re.sub(r"\n\s+(?=## 0x)", " ", listing).splitlines():
        if line.endswith(">:"):
            at, function = line[:-2].split(" <", 1)
            if DATA.search(function):
                constants.append([int(at, 16), int(at, 16)])
            else:
                functions.append((function, []))
            continue
        match = LINE.match(line)
        if not match:
            if not OTHER.search(line):
                found.append(f"{function} has a line that cannot be read: {line}")
            continue
        at, name, rest = int(match[1], 16), match[2], match[3]
        if DATA.search(function):
            constants[-1][1] = at + 1
            skipped += 1
            continue
        to = JUMP.match(name) and TARGET.search(rest.split(" ;")[0])
        functions[-1][1].append((at, name, rest, int(to[1], 16) if to else None))

    count = 0
    for function, lines in functions:
        code = follow(lines)
        # Only a jump through a register can lead to code that was not found.
        hidden = any(at in code and THROUGH.match(f"{name} {rest}") for at, name, rest, _ in lines)
        pages = {}
        for at, name, rest, to in lines:
            place = f"{function} at 0x{at:x}"
            if at not in code and not hidden:
                skipped += 1
                continue
            if name in UNKNOWN:
                if at in code:
                    found.append(f"{place} has an instruction that cannot be read")
                else:
                    skipped += 1
                continue
            count += 1
            below = BELOW.search(rest)
            if below and int(below[1] or below[2], 0) > RED_ZONE and (at in code or int(below[1] or below[2], 0) < STACK):
                found.append(f"{place} keeps a word below the red zone: {name} {rest}")
            if OWN.search(rest):
                found.append(f"{place} asks for the thread's storage: {name} {rest}")
            target = to
            if to is not None:
                if at in code and within(constants, to):
                    found.append(f"{place} goes to 0x{to:x}, which was taken for a constant")
                elif at in code and not within(text, to) and not within(host, to) and to not in names:
                    found.append(f"{place} goes to 0x{to:x}, which nothing names: {name} {rest}")
            elif name == "adrp" and (page := PAGE.match(rest)):
                pages[page[1]] = int(page[2], 16)
            elif name in ("add", "ldr") and "," in rest and (base := BASE.search(rest.split(", ", 1)[1].split(" ;")[0])) and base[1] in pages:
                target = pages[base[1]] + int(base[2] or "0", 0)
            elif relative := RELATIVE.search(rest):
                target = int(relative[1], 16)
            if target is not None and within(local, target):
                found.append(f"{place} uses a thread-local: {name} {rest}")
            if target in names and names[target].lstrip("_") not in PURE:
                found.append(f"{place} uses {names[target]}, which may answer with what belongs to the thread: {name} {rest}")
    return found, count, skipped


def follow(lines):
    """The addresses that a function gets to from its start. The jumps through a
    register, as in a table of cases, are not followed."""
    after = {line[0]: next_line[0] for line, next_line in zip(lines, lines[1:])}
    of = {at: (name, to) for at, name, _, to in lines}
    code, open_at = set(), [lines[0][0]] if lines else []
    while open_at:
        at = open_at.pop()
        if at in code or at not in of:
            continue
        code.add(at)
        name, to = of[at]
        if to is not None and not name.startswith(("bl", "call")):
            open_at.append(to)
        if not ENDS.match(name) and at in after:
            open_at.append(after[at])
    return code


# Every form that must be found, and code beside it that is right.
KNOWN = [
    ("below the red zone", "stur x8, [sp, #-0x90]"),
    ("below the red zone", "movq %rax, -0x90(%rsp)"),
    ("below the red zone", "movq %rax, -0x90(%rsp,%rcx,8)"),
    ("thread's storage", "mrs x8, TPIDRRO_EL0"),
    ("thread's storage", "mrs x8, TPIDR_EL0"),
    ("thread's storage", "movq %gs:0x0, %rax"),
    ("thread's storage", "addq %fs:0x8, %rax"),
    ("uses a thread-local", "adrp x0, 0x5000 <_a>\nadd x0, x0, #0x10"),
    ("uses a thread-local", "adrp x0, 0x5000 <_a>\nldr x8, [x0, #0x10]"),
    ("uses a thread-local", "leaq 0x10(%rip), %rdi ## 0x5010 <_a>"),
    ("uses _pthread_self", "bl 0x6000 <_a>"),
    ("uses _pthread_self", "callq 0x6000 <_a>"),
    ("uses _pthread_self", "b 0x6000 <_a>"),
    ("uses _pthread_self", "adrp x8, 0x7000 <_a>\nldr x8, [x8, #0x8]"),
    ("which nothing names", "bl 0x9000 <_a>"),
    ("cannot be read", "<unknown>"),
    ("cannot be read", "(bad)"),
    ("cannot be read", "b.eq 0x1008 <_a+0x8>\nret\n<unknown>"),
    ("taken for a constant", "bl 0x2000 <lCPI0_0>"),
    ("below the red zone", "jmpq *%rax\nmovq %rax, -0x90(%rsp)"),
    ("", "jmpq *%rax\ndecl -0x6600001(%rsp,%rsi,8)"),
    ("", "stp x29, x30, [sp, #-0x90]!\nstur x8, [sp, #-0x80]\nmovq %rax, -0x80(%rsp)"),
    ("", "adrp x0, 0x4000 <_a>\nldr x8, [x0, #0x10]\nbl 0x6010 <_a>\nbl 0x8000 <_a>\nret\n<unknown>"),
]


def missed():
    """The forms that `faults` does not tell as it should."""
    wrong = []
    for says, code in KNOWN:
        body = "".join(f"{0x1000 + 4 * index:x}:\t{line}\n" for index, line in enumerate(code.split("\n")))
        listing = f"0000000000001000 <_roc>:\n{body}\n0000000000002000 <lCPI0_0>:\n2000:\t<unknown>\n"
        found, _, _ = faults(listing, local=[(0x5000, 0x5100)], text=[(0x1000, 0x2010)], host=[(0x8000, 0x8100)],
                             names={0x6000: "_pthread_self", 0x7008: "_pthread_self", 0x6010: "_memcpy"})
        if len(found) != bool(says) or says and says not in found[0]:
            wrong.append(f"the search does not work for {code!r}: {found or 'nothing found'}")
    if not faults("0000000000001000 <_roc>:\nsomething else\n")[0]:
        wrong.append("a line that cannot be read is passed over")
    return wrong


def leads_to(program):
    """The name of what the system's functions are called through, by address."""
    names = {int(at, 16): name for at, name in re.findall(r"^(0x\w+)\s+\d+ (\S+)$", output("otool", "-Iv", program), re.MULTILINE)}
    # A development build calls the system through branches of its own.
    listing = output("objdump", "--disassemble", "--no-show-raw-insn", "--section=__roc_tramp", program)
    for at, name, rest in (match.groups() for match in map(LINE.match, listing.splitlines()) if match):
        to = TARGET.search(rest)
        if name in ("b", "jmp", "jmpq") and to and int(to[1], 16) in names:
            names[int(at, 16)] = names[int(to[1], 16)]
    return names


def check(program):
    if INTERPRETER in output("nm", "-j", program).split():
        print(f"{program}: an interpreter, in which no job gives way")
        return []
    if output("lipo", "-archs", program).split() != ["arm64"]:
        print(f"{program}: not for arm64, so no job gives way")
        return []
    sections = [(n, s, int(a, 16), int(a, 16) + int(z, 16)) for n, s, a, z in SECTION.findall(output("otool", "-l", program))]
    where = lambda *wanted: [(start, end) for name, segment, start, end in sections if (segment, name) in wanted]
    code, host = where(("__TEXT", "__text"), ("__ROC_TEXT", "__text")), where(("__TEXT", "__host"))
    facts = {"local": [(start, end) for name, _, start, end in sections if name.startswith("__thread_")], "names": leads_to(program), "host": host}
    listing = lambda name, text: faults(output("objdump", "--disassemble", "--no-show-raw-insn", f"--section={name}", program), text=text, **facts)
    # `objdump` takes the section of every segment that has one.
    found, count, skipped = listing("__text", code)
    if len(code) != 1 or not count:
        return [f"{program}: {len(code)} sections could hold Roc's code, and {count} instructions of it were read"]
    # The host's own code has some, which shows that they are recognised here.
    known = [fault for fault in listing("__host", host + code)[0] if "uses a thread-local" in fault]
    if not known:
        return [f"{program}: no thread-local was found in the host's code either, so the search is wrong"]
    print(f"{program}: {count} instructions, {skipped} words of constants, {len(known)} thread-locals in the host's code and {len(found)} faults in Roc's")
    return [f"{program}: {fault}" for fault in found]


if __name__ == "__main__":
    problems = missed() or [problem for program in sys.argv[1:] for problem in check(program)]
    print("\n".join(problems[:20]), file=sys.stderr)
    sys.exit(bool(problems))
