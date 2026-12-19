#!/usr/bin/env python3
"""Turn a transition log of the bench host into a run of worker_wait.qnt.

    trace_to_run.py LOG [--out FILE.qnt] [--max-lines N] [--from-line K]
                        [--quiescent] [--every N] [--segment N] [--stats]

The log is what `BENCH_TRACE=<file>` writes (spike/bench/host/src/core.zig):

    seq action job cause arg thread

(`preempt` has cause `slice` or `signal` and the job's allocation count as
its arg.)

Two checks come of it.

1. The script's own: a plain state machine with the rules of the model,
   applied to every line. It prints the first line the rules reject, with the
   reason, and exits 1. It is what checks a log too long for Quint.

2. With --out, a Quint module whose `run traceTest` applies each logged
   action in order to worker_wait's state, checks `allInvariants` after each
   one and `settled` at the end (`quiescent` too with --quiescent, for a log
   of a whole run). `quint test FILE.qnt` fails at the first step the model
   does not allow. Each step is one line of the module, ending in the log's
   line, so the place Quint reports names the step.

--max-lines N keeps the first N lines (a prefix: the end is not checked).
--from-line K starts the Quint run at log line K, from the state the script
reached there, written out as the run's first action; and a run that stops
before the log's end checks that its last state is the script's. So a long
log is validated in chunks that agree with each other at every seam.

Thread ids become small numbers in order of appearance, a token becomes its
slot and its generation, and a job index stays as it is.
"""
import argparse
import os
import sys

SLOTS = 8  # BENCH_SLOTS, and SLOTS of worker_wait.qnt

CAUSES = {
    "sleep": "Sleep", "gate": "Gate", "timer": "Timer", "socket": "Socket",
    "swap": "Swap", "queue": "Queue", "close": "Close", "connect": "Connect",
}
KINDS = {"timer": "KTimer", "socket": "KSocket"}
HOWS = {"slice": "Slice", "signal": "Signal"}
NEEDS_WAKE = ("Gate", "Swap")


class Rejected(Exception):
    pass


def new_job():
    return {"phase": "Idle", "cause": None, "on": -1, "outcome": "Pending", "stopReq": False,
            "kick": False, "gateOpen": False, "owed": False, "op": -1, "heap": 0, "ready": False}


def new_slot():
    return {"st": "Free", "gen": 0, "kind": "KTimer", "releases": 0}


class Machine:
    """The rules of worker_wait.qnt, written again by hand."""

    def __init__(self):
        self.jobs = {}
        self.slots = {}
        self.running = {}
        self.stats = {}
        self.max_busy = 0

    def count(self, key, n=1):
        self.stats[key] = self.stats.get(key, 0) + n

    def job(self, j):
        return self.jobs.get(j) or new_job()

    def slot(self, s):
        return self.slots.get(s) or new_slot()

    def table_free(self, j):
        return all(self.slot(s)["st"] == "Free" for s in range(j * SLOTS, j * SLOTS + SLOTS))

    def lowest_free(self, j):
        for s in range(j * SLOTS, j * SLOTS + SLOTS):
            if self.slot(s)["st"] == "Free":
                return s
        return -1

    def token_live(self, j, s, g):
        return s >= 0 and s // SLOTS == j and self.slot(s)["st"] == "Live" and self.slot(s)["gen"] == g

    def need(self, ok, why):
        if not ok:
            raise Rejected(why)

    def own_thread(self, j, t, what):
        r = self.job(j)
        self.need(r["phase"] == "Running", f"{what} by job {j}, which is {describe(r)}, not running")
        self.need(r["on"] == t, f"{what} by job {j} on thread {t}, but the job runs on thread {r['on']}: its stack is on two threads")

    def put(self, j, **changes):
        r = dict(self.job(j))
        r.update(changes)
        self.jobs[j] = r

    def put_slot(self, s, **changes):
        r = dict(self.slot(s))
        r.update(changes)
        self.slots[s] = r

    # One method an action; each raises Rejected with the reason.

    def submit(self, j):
        r = self.job(j)
        self.need(r["phase"] in ("Idle", "Finished"), f"submit of job {j}, which is {describe(r)}: an index is used again only when its job is over")
        if r["phase"] == "Finished":
            self.count("index_reused")
        self.jobs[j] = dict(new_job(), phase="Submitted")

    def admit(self, j, t):
        r = self.job(j)
        self.need(r["phase"] == "Submitted", f"admit of job {j}, which is {describe(r)}, not submitted")
        self.need(t not in self.running, f"admit of job {j} on thread {t}, which runs job {self.running.get(t)}")
        self.put(j, phase="Running", on=t)
        self.running[t] = j

    def park(self, j, c, t):
        self.own_thread(j, t, f"park ({c})")
        r = self.job(j)
        if c in ("Timer", "Socket"):
            want = "KTimer" if c == "Timer" else "KSocket"
            self.need(r["op"] != -1, f"park of job {j} on a {c.lower()} with no operation in flight on a handle")
            self.need(self.slot(r["op"])["kind"] == want, f"park of job {j} on a {c.lower()}, but its operation is on a {self.slot(r['op'])['kind']}")
        else:
            self.need(r["op"] == -1, f"park of job {j} ({c}) with an operation in flight on slot {r['op']}")
            if c == "Close":
                closing = [s for s in range(j * SLOTS, j * SLOTS + SLOTS)
                           if self.slot(s)["st"] == "Dropped" and self.slot(s)["kind"] == "KSocket"]
                self.need(closing, f"park of job {j} to close a socket, but it has no dropped socket")
        if r["stopReq"]:
            self.count("park_after_stop_requested")
        if c in NEEDS_WAKE and r["gateOpen"]:
            self.count("wake_before_park")
        self.put(j, phase="Parked", cause=c, on=-1, parked_on=t)
        del self.running[t]

    def preempt(self, j, how, live, t):
        self.own_thread(j, t, f"preempt ({how})")
        r = self.job(j)
        self.need(r["op"] == -1, f"preempt of job {j} with an operation in flight on slot {r['op']}")
        self.count("preempt_" + how.lower())
        if r["stopReq"]:
            self.count("preempt_after_stop_requested")
        self.put(j, phase="Preempted", cause=how, on=-1, heap=live, ready=True, parked_on=t)
        del self.running[t]

    def wake(self, j):
        r = self.job(j)
        self.need(r["phase"] != "Idle", f"wake of job {j}, which was never submitted")
        if r["phase"] == "Finished":
            self.count("wake_of_finished_job")
        self.put(j, gateOpen=True, owed=True)

    def resume(self, j, t):
        r = self.job(j)
        self.need(r["phase"] in ("Parked", "Preempted"), f"resume of job {j}, which is {describe(r)}, neither parked nor preempted")
        was_preempted = r["phase"] == "Preempted"
        c = None if was_preempted else r["cause"]
        if c in NEEDS_WAKE:
            self.need(r["gateOpen"] or r["kick"], f"resume of job {j}, parked at its gate ({c}), with no wake logged and no stop requested")
        self.need(t not in self.running, f"resume of job {j} on thread {t}, which runs job {self.running.get(t)}: two jobs on one thread")
        takes = c in NEEDS_WAKE and r["gateOpen"]
        if was_preempted:
            self.count("resume_after_preempt")
            if t != r.get("parked_on"):
                self.count("resume_after_preempt_on_other_thread")
            if r["stopReq"]:
                self.count("resume_of_stopped_preempted_job")
        else:
            if r["stopReq"]:
                self.count("resume_of_stopped_parked_job")
            if t != r.get("parked_on"):
                self.count("resume_on_other_thread")
        self.put(j, phase="Running", cause=None, on=t, ready=False,
                 gateOpen=False if takes else r["gateOpen"], owed=False if takes else r["owed"])
        self.running[t] = j

    def stop_requested(self, j):
        r = self.job(j)
        self.need(r["phase"] != "Idle", f"stop of job {j}, which was never submitted")
        self.count("stop_while_" + r["phase"].lower())
        self.put(j, stopReq=True, kick=True)

    def mint(self, j, s, g, k, t):
        self.own_thread(j, t, "mint")
        r = self.job(j)
        self.need(r["op"] == -1, f"mint by job {j} with an operation in flight")
        self.need(s >= 0 and s // SLOTS == j, f"mint by job {j} of slot {s}, which is in the table of job {s // SLOTS}")
        self.need(s == self.lowest_free(j), f"mint by job {j} of slot {s}, but the lowest free slot of its table is {self.lowest_free(j)}")
        self.need(g == self.slot(s)["gen"] + 1, f"mint of slot {s} with generation {g}, after generation {self.slot(s)['gen']}")
        self.put_slot(s, st="Live", gen=g, kind=k)

    def use(self, j, s, g, t):
        self.own_thread(j, t, "use")
        r = self.job(j)
        self.need(r["op"] == -1, f"use by job {j} with an operation in flight on slot {r['op']}")
        self.need(self.token_live(j, s, g), f"use by job {j} of slot {s} generation {g}, which is {describe_slot(self.slot(s))}: a use of a handle that is not live")
        self.put(j, op=s)

    def use_end(self, j, s, g, t):
        self.own_thread(j, t, "use_end")
        r = self.job(j)
        self.need(s >= 0 and r["op"] == s, f"use_end by job {j} of slot {s}, but its operation in flight is on slot {r['op']}")
        self.need(self.slot(s)["gen"] == g, f"use_end of slot {s} generation {g}, which is at generation {self.slot(s)['gen']}")
        if self.slot(s)["st"] == "Dropped":
            self.count("operation_ended_on_dropped_handle")
        self.put(j, op=-1)

    def refuse(self, j, s, g, t):
        self.own_thread(j, t, "refuse")
        r = self.job(j)
        self.need(r["op"] == -1, f"refuse by job {j} with an operation in flight")
        self.need(not self.token_live(j, s, g), f"refuse of slot {s} generation {g}, which is a live handle of job {j}")

    def drop(self, j, s, g, t):
        self.need(self.token_live(j, s, g), f"drop of slot {s} generation {g} of job {j}, which is {describe_slot(self.slot(s))}: a second drop, or of a handle never minted")
        r = self.job(j)
        own = r["phase"] == "Running" and r["on"] == t
        outside = r["phase"] == "Parked" and t not in self.running
        self.need(own or outside, f"drop of a handle of job {j} ({describe(r)}) by thread {t}, which is neither the job's own nor a thread that runs no job while the job is parked")
        self.need(outside or r["op"] == -1, f"drop by job {j} itself with an operation in flight on slot {r['op']}")
        if outside:
            self.count("drop_from_outside")
        if r["op"] == s:
            self.count("drop_with_operation_in_flight")
        self.put_slot(s, st="Dropped")

    def release(self, j, s, g, t):
        sl = self.slot(s)
        self.need(s >= 0 and s // SLOTS == j, f"release of slot {s}, which is not in the table of job {j}")
        self.need(sl["st"] == "Dropped" and sl["gen"] == g, f"release of slot {s} generation {g}, which is {describe_slot(sl)}: a second release, or one with no drop")
        r = self.job(j)
        self.need(r["op"] != s, f"release of slot {s} while job {j} has an operation in flight on it")
        own = r["phase"] == "Running" and r["on"] == t
        self.need(own or t not in self.running, f"release of a handle of job {j} by thread {t}, which runs job {self.running.get(t)}")
        if not own:
            self.count("release_from_outside")
        self.put_slot(s, st="Free", releases=sl["releases"] + 1)

    def stopped(self, j, t):
        self.own_thread(j, t, "stopped")
        r = self.job(j)
        self.need(r["stopReq"], f"job {j} says it stopped, but no stop was requested")
        self.need(r["op"] == -1, f"job {j} says it stopped with an operation in flight")
        self.need(self.table_free(j), f"job {j} says it stopped and still holds a handle")
        self.put(j, phase="Ending", outcome="Stopped", heap=0)

    def faulted(self, j, t):
        self.own_thread(j, t, "faulted")
        r = self.job(j)
        self.need(r["op"] == -1, f"job {j} says it faulted with an operation in flight")
        self.need(self.table_free(j), f"job {j} says it faulted and still holds a handle")
        self.put(j, phase="Ending", outcome="Faulted", heap=0)

    def finished(self, j, live, t):
        r = self.job(j)
        self.need(r["phase"] in ("Running", "Ending"), f"finished of job {j}, which is {describe(r)}")
        self.need(r["on"] == t, f"finished of job {j} on thread {t}, but the job runs on thread {r['on']}")
        self.count("finished_" + (r["outcome"].lower() if r["outcome"] != "Pending" else "done"))
        self.put(j, phase="Finished", on=-1, heap=live, outcome="Done" if r["outcome"] == "Pending" else r["outcome"])
        del self.running[t]

    def invariants(self, j, s):
        """allInvariants, on what the step touched: job `j` and slot `s`."""
        r = self.job(j)
        on_thread = r["phase"] in ("Running", "Ending")
        self.need(on_thread or r["on"] == -1, f"invParkedHoldsNoThread: job {j} is {describe(r)} and holds thread {r['on']}")
        if on_thread:
            self.need(self.running.get(r["on"]) == j, f"invOneThreadOneJob: job {j} is on thread {r['on']}, which runs job {self.running.get(r['on'])}")
        if r["op"] != -1:
            self.need(self.slot(r["op"])["st"] != "Free", f"invNoUseAfterRelease: job {j} has an operation in flight on slot {r['op']}, which is released")
        if r["phase"] in ("Ending", "Finished", "Submitted"):
            self.need(r["heap"] == 0, f"invEndedLeavesNothing: job {j} is {describe(r)} and left {r['heap']} allocations")
            self.need(r["op"] == -1, f"invEndedLeavesNothing: job {j} is {describe(r)} with an operation in flight")
            self.need(self.table_free(j), f"invEndedLeavesNothing: job {j} is {describe(r)} and still holds a handle")
        if r["phase"] != "Finished":
            self.need(not r["owed"] or r["gateOpen"], f"invNoLostWake: a wake of job {j} was lost")
            self.need(not r["stopReq"] or r["kick"], f"invNoLostWake: a stop of job {j} was not delivered")
        self.need((r["phase"] in ("Ending", "Finished")) == (r["outcome"] != "Pending"), f"invOneOutcome: job {j} is {describe(r)} with outcome {r['outcome']}")
        self.need(r["ready"] == (r["phase"] == "Preempted"), f"invPreemptedIsReady: job {j} is {describe(r)} and ready is {r['ready']}")
        if r["phase"] == "Preempted":
            self.need(r["op"] == -1, f"invPreemptedIsReady: job {j} is preempted with an operation in flight")
        if s is not None and s in self.slots:
            sl = self.slots[s]
            self.need(sl["releases"] == (sl["gen"] if sl["st"] == "Free" else sl["gen"] - 1),
                      f"invReleasedOnce: slot {s} at generation {sl['gen']} was released {sl['releases']} times")
        self.max_busy = max(self.max_busy, len(self.running))

    def unsettled(self):
        return sorted(j for j, r in self.jobs.items()
                      if (r["phase"] == "Parked" and (r["owed"] or r["gateOpen"] or r["stopReq"]))
                      or (r["phase"] == "Preempted" and r["stopReq"]))

    def not_quiescent(self):
        out = [f"job {j} is {describe(r)}" for j, r in sorted(self.jobs.items()) if r["phase"] != "Finished"]
        out += [f"slot {s} of job {s // SLOTS} is {describe_slot(r)}" for s, r in sorted(self.slots.items()) if r["st"] != "Free"]
        out += [f"thread {t} runs job {j}" for t, j in sorted(self.running.items())]
        return out


def describe(r):
    if r["phase"] in ("Parked", "Preempted"):
        return f"{r['phase'].lower()} ({r['cause']})"
    return r["phase"].lower()


def describe_slot(r):
    return f"{r['st'].lower()} at generation {r['gen']}"


class Step:
    """One line of the log, with its thread and token made small."""

    def __init__(self, line_no, text, threads):
        self.line_no = line_no
        self.text = text
        fields = text.split()
        if len(fields) != 6:
            raise Rejected("not a line of the log: six fields are expected")
        self.seq, self.action, self.cause = int(fields[0]), fields[1], fields[3]
        self.job, self.arg, self.tid = int(fields[2]), int(fields[4]), int(fields[5])
        self.thread = threads.setdefault(self.tid, len(threads) + 1)
        self.slot = (self.arg & 0xFFFFFFFF) - 1
        self.gen = self.arg >> 32

    def quint(self):
        """The line as an action of worker_wait, whatever the rules say of it."""
        a, j, t, s, g = self.action, self.job, self.thread, self.slot, self.gen
        cause = CAUSES.get(self.cause, "Sleep")
        kind = KINDS.get(self.cause, "KTimer")
        how = HOWS.get(self.cause, "Slice")
        return {
            "preempt": f"preempt({j}, {how}, {self.arg}, {t})",
            "submit": f"submit({j})",
            "admit": f"admit({j}, {t})",
            "park": f"park({j}, {cause}, {t})",
            "wake": f"wake({j})",
            "resume": f"resume({j}, {t})",
            "stop_requested": f"stopRequest({j})",
            "mint": f"mint({j}, {s}, {g}, {kind}, {t})",
            "use": f"use({j}, {s}, {g}, {t})",
            "use_end": f"useEnd({j}, {s}, {g}, {t})",
            "refuse": f"refuse({j}, {s}, {g}, {t})",
            "drop": f"drop({j}, {s}, {g}, {t})",
            "release": f"release({j}, {s}, {g}, {t})",
            "stopped": f"stopped({j}, {t})",
            "faulted": f"faulted({j}, {t})",
            "finished": f"finished({j}, {self.arg}, {t})",
        }.get(a)

    def apply(self, m):
        """Apply the line to the machine, which rejects it or goes on."""
        a, j, t, s, g = self.action, self.job, self.thread, self.slot, self.gen
        touched = None
        if a == "submit":
            m.submit(j)
        elif a == "admit":
            m.need(self.arg == self.tid, "admit names another thread than the one that logged it")
            m.admit(j, t)
        elif a == "park":
            m.need(self.cause in CAUSES, f"park with cause {self.cause}")
            m.park(j, CAUSES[self.cause], t)
        elif a == "preempt":
            m.need(self.cause in HOWS, f"preempt with cause {self.cause}")
            m.preempt(j, HOWS[self.cause], self.arg, t)
        elif a == "wake":
            m.need(self.cause in ("gate", "swap"), f"wake with cause {self.cause}")
            m.wake(j)
        elif a == "resume":
            m.need(self.arg == self.tid, "resume names another thread than the one that logged it")
            m.resume(j, t)
        elif a == "stop_requested":
            m.stop_requested(j)
        elif a == "mint":
            m.need(self.cause in KINDS, f"mint of kind {self.cause}")
            m.mint(j, s, g, KINDS[self.cause], t)
            touched = s
        elif a == "use":
            m.use(j, s, g, t)
            touched = s
        elif a == "use_end":
            m.use_end(j, s, g, t)
            touched = s
        elif a == "refuse":
            m.refuse(j, s, g, t)
            touched = s
        elif a == "drop":
            m.drop(j, s, g, t)
            touched = s
        elif a == "release":
            m.release(j, s, g, t)
            touched = s
        elif a == "stopped":
            m.stopped(j, t)
        elif a == "faulted":
            m.faulted(j, t)
        elif a == "finished":
            m.finished(j, self.arg, t)
        else:
            raise Rejected(f"unknown action {a}")
        m.count(a)
        m.invariants(j, touched)


# ------------------------------------------------------------- Quint output

PHASES = ["Idle", "Submitted", "Running", "Parked", "Ending", "Finished", "Preempted"]
HOW_ORDER = ["Slice", "Signal"]
CAUSE_ORDER = ["Sleep", "Gate", "Timer", "Socket", "Swap", "Queue", "Close", "Connect"]
OUTCOMES = ["Pending", "Done", "Stopped", "Faulted"]
SLOT_STATES = ["Free", "Live", "Dropped"]
KIND_ORDER = ["KTimer", "KSocket"]
JOB_FIELDS, SLOT_FIELDS = 12, 5


def quint_state(m):
    """The machine's state as three flat lists of numbers: 12 a job, 5 a slot,
    2 a busy thread. `emit_list` writes each in short parts: Quint's type
    checker takes time that grows with the square of a literal's length (2000
    numbers in one list: 38 s; 6000 in lists of 32: 3 s), and a map of a
    thousand record literals took it 75 s."""
    jobs, slots, running = [], [], []
    for j, r in sorted(m.jobs.items()):
        cause = 0
        if r["phase"] == "Parked":
            cause = CAUSE_ORDER.index(r["cause"])
        elif r["phase"] == "Preempted":
            cause = HOW_ORDER.index(r["cause"])
        jobs += [j, PHASES.index(r["phase"]), cause, r["on"],
                 OUTCOMES.index(r["outcome"]), int(r["stopReq"]), int(r["kick"]), int(r["gateOpen"]), int(r["owed"]),
                 r["op"], r["heap"], int(r["ready"])]
    for s, r in sorted(m.slots.items()):
        slots += [s, SLOT_STATES.index(r["st"]), r["gen"], KIND_ORDER.index(r["kind"]), r["releases"]]
    for th, j in sorted(m.running.items()):
        running += [th, j]
    return jobs, slots, running


def emit_list(out, name, numbers, part=32):
    """`pure val name: List[int]`, as literals of at most `part` elements
    joined by `concat`, level upon level."""
    names, level = [], 0
    for at in range(0, len(numbers), part):
        piece = f"{name}_0_{at // part}"
        names.append(piece)
        out.append(f"  pure val {piece}: List[int] = List(" + ", ".join(str(n) for n in numbers[at:at + part]) + ")")
    while len(names) > part:
        level += 1
        grouped = []
        for at in range(0, len(names), part):
            piece = f"{name}_{level}_{at // part}"
            grouped.append(piece)
            out.append(f"  pure val {piece}: List[int] = List(" + ", ".join(names[at:at + part]) + ").foldl(List(), (a, b) => a.concat(b))")
        names = grouped
    if names:
        out.append(f"  pure val {name}: List[int] = List(" + ", ".join(names) + ").foldl(List(), (a, b) => a.concat(b))")
    else:
        out.append(f"  pure val {name}: List[int] = List()")


DECODER = """  // The state at a seam is written as flat lists of numbers and read back
  // here: 12 numbers a job, 5 a slot, 2 a busy thread, every field of the
  // model's records.
  pure def causeOf(n: int): Cause =
    if (n == 0) Sleep else if (n == 1) Gate else if (n == 2) Timer else if (n == 3) Socket
    else if (n == 4) Swap else if (n == 5) Queue else if (n == 6) Close else Connect
  pure def phaseOf(n: int, c: int): Phase =
    if (n == 0) Idle else if (n == 1) Submitted else if (n == 2) Running
    else if (n == 3) Parked(causeOf(c)) else if (n == 4) Ending else if (n == 5) Finished
    else Preempted(if (c == 0) Slice else Signal)
  pure def outcomeOf(n: int): Outcome =
    if (n == 0) Pending else if (n == 1) Done else if (n == 2) Stopped else Faulted
  pure def jobsOf(l: List[int]): int -> JobRec =
    range(0, l.length() / 12).foldl(Map(), (m, i) => m.put(l.nth(12 * i), {
      phase: phaseOf(l.nth(12 * i + 1), l.nth(12 * i + 2)), on: l.nth(12 * i + 3),
      outcome: outcomeOf(l.nth(12 * i + 4)), stopReq: l.nth(12 * i + 5) == 1, kick: l.nth(12 * i + 6) == 1,
      gateOpen: l.nth(12 * i + 7) == 1, owed: l.nth(12 * i + 8) == 1, op: l.nth(12 * i + 9), heap: l.nth(12 * i + 10),
      ready: l.nth(12 * i + 11) == 1,
    }))
  pure def slotsFrom(l: List[int]): int -> SlotRec =
    range(0, l.length() / 5).foldl(Map(), (m, i) => m.put(l.nth(5 * i), {
      st: if (l.nth(5 * i + 1) == 0) Free else if (l.nth(5 * i + 1) == 1) Live else Dropped,
      gen: l.nth(5 * i + 2), kind: if (l.nth(5 * i + 3) == 0) KTimer else KSocket, releases: l.nth(5 * i + 4),
    }))
  pure def runningOf(l: List[int]): int -> int =
    range(0, l.length() / 2).foldl(Map(), (m, i) => m.put(l.nth(2 * i), l.nth(2 * i + 1)))
"""


def write_quint(path, name, log, steps, start, end_state, whole, quiescent, every, segment):
    """`steps` is [(line_no, text, action)]; `start` the state to begin from
    (None: `init`); `end_state` the state the last step must leave (None: the
    log's end, where `settled` is checked)."""
    out = []
    out.append("// Generated by trace_to_run.py from " + log + ". Do not edit.")
    out.append(f"module {name} {{")
    out.append('  import worker_wait.* from "../worker_wait"')
    out.append("")
    if start is not None or end_state is not None:
        out.append(DECODER)
    if start is not None:
        out.append("  /// The state the script reached at the first line of this chunk.")
        emit_list(out, "START_JOBS", start[0])
        emit_list(out, "START_SLOTS", start[1])
        emit_list(out, "START_RUNNING", start[2])
        out.append("  action chunkStart: bool = all {")
        out.append("    job' = jobsOf(START_JOBS),")
        out.append("    slot' = slotsFrom(START_SLOTS),")
        out.append("    running' = runningOf(START_RUNNING),")
        out.append("  }")
        out.append("")
    if end_state is not None:
        out.append("  /// The state the script reached after the last line of this chunk.")
        emit_list(out, "END_JOBS", end_state[0])
        emit_list(out, "END_SLOTS", end_state[1])
        emit_list(out, "END_RUNNING", end_state[2])
        out.append("")
    # A balanced tree of short runs: `then` is associative, and one chain of
    # every step would nest as deep as the log is long.
    level, names = 0, []
    for at in range(0, len(steps), segment):
        part = steps[at:at + segment]
        seg = f"seg_0_{at // segment}"
        names.append(seg)
        out.append(f"  run {seg} =")
        for k, (line_no, text, action) in enumerate(part):
            check = ".expect(allInvariants)" if (at + k + 1) % every == 0 or at + k + 1 == len(steps) else ""
            body = f"{action}{check}"
            out.append(f"    {'' if k == 0 else '.then('}{body}{'' if k == 0 else ')'} // line {line_no}: {text}")
        out.append("")
    while len(names) > 1:
        level += 1
        grouped = []
        for at in range(0, len(names), segment):
            part = names[at:at + segment]
            seg = f"seg_{level}_{at // segment}"
            grouped.append(seg)
            out.append(f"  run {seg} = " + part[0] + "".join(f".then({p})" for p in part[1:]))
        out.append("")
        names = grouped
    last_line = steps[-1][0] if steps else 0
    if start is not None:
        out.append(f"  run startState = chunkStart.expect(allInvariants) // seam: the script's state before line {steps[0][0] if steps else 0} breaks allInvariants")
        out.append("")
    first = "init" if start is None else "startState"
    body = f"{first}.then({names[0]})" if names else first
    if end_state is not None:
        ending = "job == jobsOf(END_JOBS) and slot == slotsFrom(END_SLOTS) and running == runningOf(END_RUNNING)"
        said = f"seam: the model's state after line {last_line} is not the script's"
    elif not whole:
        ending = "true"
        said = "nothing is expected of the end of a part of a log"
    else:
        ending = "settled and quiescent" if quiescent else "settled"
        said = f"end: after line {last_line}, the last, the state is not {ending}"
    out.append("  run traceTest =")
    out.append(f"    {body} // {said}")
    out.append(f"      .expect({ending})")
    out.append("}")
    with open(path, "w") as f:
        f.write("\n".join(out) + "\n")


def run_quint(path, quint):
    """Run `quint test` on the module. Answers "passed", "rejected" (the model
    does not allow the run: the step is printed) or "no verdict" (Quint did
    not finish: never a pass and never a rejection)."""
    import re
    import subprocess
    import time
    began = time.time()
    done = subprocess.run(quint.split() + ["test", path, "--match", "^traceTest$"], capture_output=True, text=True)
    took = time.time() - began
    text = done.stdout + done.stderr
    if done.returncode == 0 and "1 passing" in text and "failed" not in text:
        return "passed", took
    error = re.search(r"Error \[(QNT\d+)\]: ([^\n]*)\n\s*at (\S+?):(\d+):(\d+)", text)
    if error and error.group(1) in ("QNT508", "QNT513", "QNT511") and os.path.abspath(error.group(3)) == os.path.abspath(path):
        with open(path) as f:
            line = f.read().split("\n")[int(error.group(4)) - 1]
        where = line.split(" // ", 1)
        why = error.group(2)
        if "Cannot continue" in why:
            why = "the action is not a step of the model (" + why + ")"
        elif "Expect condition" in why:
            why = "the state breaks what is expected of it there (" + why + ")"
        print(f"  QUINT REJECTED {where[1] if len(where) == 2 else line.strip()}")
        print(f"    at: {where[0].strip()}")
        print(f"    reason: {error.group(1)} {why}")
        return "rejected", took
    crash = re.search(r"FATAL ERROR[^\n]*|RangeError[^\n]*|Error \[QNT\d+\][^\n]*|error: [^\n]*", text)
    print(f"  QUINT GAVE NO VERDICT on {path} after {took:.1f} s: {crash.group(0).strip() if crash else 'exit ' + str(done.returncode)}")
    return "no verdict", took


def scan(lines):
    """Every line through the script's machine: the machine, the Quint action
    of each line (None: no such action), the count of job and slot records
    after each, and the first rejection."""
    m, threads = Machine(), {}
    actions, records, rejected, last_seq = [], [], None, None
    for line_no, text in enumerate(lines, 1):
        action = None
        try:
            step = Step(line_no, text, threads)
            action = step.quint()
            if action is None:
                raise Rejected(f"unknown action {step.action}")
            if not rejected:
                if last_seq is not None and step.seq != last_seq + 1:
                    raise Rejected(f"sequence number {step.seq} after {last_seq}: a line is missing")
                last_seq = step.seq
                step.apply(m)
        except Rejected as why:
            if not rejected:
                rejected = (line_no, text, str(why))
        actions.append(action)
        records.append(len(m.jobs) + len(m.slots))
    return m, threads, actions, records, rejected


def states_before(lines, stops):
    """The script's state before each line of `stops`, by replaying the log."""
    m, threads, out = Machine(), {}, {}
    for line_no, text in enumerate(lines, 1):
        if line_no in stops:
            out[line_no] = quint_state(m)
        if line_no >= max(stops, default=0):
            break
        Step(line_no, text, threads).apply(m)
    return out


# What one `quint test` holds is every state of its run: about 5 KB for each
# job or slot record of each step (measured: 2400 steps of 200 records, 2.5
# GB; 500 steps of 1000 records, 2.2 GB; 1000 of 1000, 4.1 GB; 2000 of 1000,
# out of Node's heap). So a chunk is steps times records within this.
BUDGET = 400_000
CHUNK_FLOOR, CHUNK_CAP = 100, 2000


def chunks_of(first, limit, records, size):
    """[(a, b)]: the chunks that cover lines first..limit."""
    out, a = [], first
    while a <= limit:
        if size:
            b = min(a + size - 1, limit)
        else:
            b = min(a + CHUNK_FLOOR - 1, limit)
            while b < limit and b - a + 1 < CHUNK_CAP and (b - a + 2) * records[b] <= BUDGET:
                b += 1
        out.append((a, b))
        a = b + 1
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("log")
    ap.add_argument("--out", help="write the Quint module here (with --chunk: FILE_001.qnt, FILE_002.qnt, ...)")
    ap.add_argument("--max-lines", type=int, default=0, help="the Quint run takes this many lines (0: to the end)")
    ap.add_argument("--from-line", type=int, default=1, help="the Quint run starts at this line, from the script's state")
    ap.add_argument("--chunk", default="", help="split the Quint run into chunks of this many lines, or `auto` (by what Quint's memory takes)")
    ap.add_argument("--quiescent", action="store_true", help="the log is of a whole run: every job is over at its end")
    ap.add_argument("--every", type=int, default=1, help="check allInvariants in Quint after every Nth step (1)")
    ap.add_argument("--segment", type=int, default=16, help="steps in one run of the generated module (16)")
    ap.add_argument("--stats", action="store_true", help="print what the log exercised")
    ap.add_argument("--force", action="store_true", help="write the module though the script rejects the log, for Quint's own verdict")
    ap.add_argument("--quint", nargs="?", const="npx quint", help="run `quint test` on what was written (the command; default `npx quint`)")
    args = ap.parse_args()

    with open(args.log) as f:
        lines = [line.rstrip("\n") for line in f if line.strip()]

    m, threads, actions, records, rejected = scan(lines)
    status, left = 0, []
    if rejected:
        print(f"REJECTED {args.log} line {rejected[0]}: {rejected[1]}")
        print(f"  reason: {rejected[2]}")
        status = 1
    else:
        unsettled = m.unsettled()
        left = m.not_quiescent()
        if unsettled:
            print(f"REJECTED {args.log} at its end: jobs {unsettled} are parked with a wake delivered or a stop requested")
            status = 1
        elif left and args.quiescent:
            print(f"REJECTED {args.log} at its end: {len(left)} things are left, the first: {left[0]}")
            status = 1
    if status == 0:
        summary = f"script: {len(lines)} lines accepted, {len(m.jobs)} job indexes, {len(m.slots)} slots, {len(threads)} threads, at most {m.max_busy} running at once"
        summary += "; settled" + (", quiescent" if not left else f", not quiescent ({len(left)} left)")
        print(f"ok {args.log}: {summary}")
    if args.stats:
        print("  " + " ".join(f"{k}={v}" for k, v in sorted(m.stats.items())))
    if not args.out or (status != 0 and not args.force):
        return status

    # The lines the Quint run takes. Of a log the script rejects, the run
    # goes a little past the rejected line and expects nothing of its end:
    # Quint is to reject the same step.
    first = args.from_line
    limit = min(len(lines), first + args.max_lines - 1) if args.max_lines else len(lines)
    if rejected:
        limit = min(limit, rejected[0] + 50)
    for line_no in range(first, limit + 1):
        if actions[line_no - 1] is None:
            limit = line_no - 1
            print(f"  line {line_no} is no action of the model: the Quint run stops before it")
            break
    size = 0 if args.chunk in ("", "auto") else int(args.chunk)
    if args.chunk:
        seam_limit = min(limit, rejected[0] - 1) if rejected else limit
        chunks = chunks_of(first, seam_limit, records, size) if seam_limit >= first else []
        if rejected:
            # The last chunk takes the rejected line and what follows it.
            if chunks:
                chunks[-1] = (chunks[-1][0], limit)
            else:
                chunks = [(first, limit)]
    else:
        chunks = [(first, limit)]
    # A chunk that ends before the log does, in a log the script accepts,
    # must leave the script's state: that is what joins it to the next.
    seams = {a for a, _ in chunks if a > 1}
    if not rejected:
        seams |= {b + 1 for _, b in chunks if b < len(lines)}
    states = states_before(lines, seams) if seams else {}

    stem = os.path.splitext(args.out)[0]
    many = bool(args.chunk)
    if many:
        import glob
        for old in glob.glob(stem + "_[0-9][0-9][0-9].qnt"):
            os.remove(old)
    written = []
    for k, (a, b) in enumerate(chunks, 1):
        path = f"{stem}_{k:03d}.qnt" if many else args.out
        name = os.path.splitext(os.path.basename(path))[0].replace("-", "_").replace(".", "_")
        steps = [(n, lines[n - 1], actions[n - 1]) for n in range(a, b + 1)]
        whole = b >= len(lines) and not rejected
        write_quint(path, name, os.path.basename(args.log), steps, states.get(a), states.get(b + 1),
                    whole, args.quiescent, max(args.every, 1), max(args.segment, 2))
        written.append((path, a, b))
    biggest = max((b - a + 1 for _, a, b in written), default=0)
    print(f"  wrote {len(written)} module{'s' if len(written) != 1 else ''} ({stem}{'_NNN' if many else ''}.qnt): lines {first} to {limit}, at most {biggest} steps in one")

    if args.quint:
        total, passed = 0.0, 0
        for path, a, b in written:
            verdict, took = run_quint(path, args.quint)
            total += took
            if verdict != "passed":
                rest = len(written) - passed - 1
                print(f"  quint: {verdict} in chunk {passed + 1} of {len(written)} (lines {a} to {b}), after {passed} passed" + (f"; {rest} not run" if rest else "") + f" ({total:.1f} s)")
                return 1
            passed += 1
        whole_log = first == 1 and limit == len(lines) and not rejected
        print(f"  quint: traceTest passed in {passed} of {len(written)} chunks, lines {first} to {limit}" + (" (the whole log)" if whole_log else " (a part of the log)") + f" ({total:.1f} s)")
    return status


if __name__ == "__main__":
    sys.exit(main())
