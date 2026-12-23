---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig (new), host/zig/src/preempt_test.c (new), tests/switch/ (new), tests/tool/roc_code.py (new), host/zig/src/stop.zig, host/zig/src/timers.zig, host/zig/src/wait.zig, host/zig/src/coro.zig, host/zig/src/test.c, host/zig/include/zl.h, host/workers/WorkerThread.swift, host/workers/WorkerSchedule.swift, models/worker_preempt.qnt (new), models/worker_pool.qnt, host/tests/, scripts/build.roc, bench/app/, host/observe/, observatory/queries/, tests/apps/workers/, examples/checksum/, docs/architecture-services.adoc, docs/checking.adoc, docs/services.adoc]
---

Once this lands, jobs that only compute share the executors with every
other job. A job that has run for 10 ms gives way when another job is ready and
no executor is free. zio's scheduler never takes a thread from a job. In the
first spike, with a computing job on each of 7 executors, none of 7 woken jobs
ran at all. Windows shares its worker threads with 10 ms slices
(roc-native-windows `host/crates/host-scheduler/src/scheduler.rs:66`).

A second spike built preemption in its bench host on one arm64 Mac. Every woken
job ran within about a slice, and the computing jobs finished as many rounds as
before. That spike left a frame of the kernel on the job's stack. This plan does
not. The first two steps below have been built, and two of the three checks of the third.
Their tests pass on arm64, with C jobs and with Roc's.
The rest of the design has been reviewed and has not been built.

There is no author-facing API (`Worker.TaskProps` is unchanged).

## Why no kernel frame stays on a job's stack

When the kernel cannot write a signal's frame, it ends the process with SIGILL
and runs no handler. The stop's signal did that in the stress test `stops` of
`host/zig/src/test.c`: in 7 of 121 runs with the frame on the job's stack, and in
none of 60 with `SA_ONSTACK` (`host/zig/src/stop.zig`). The cause is not known.
Frames that pile up, a stack pointer between two stacks, a stack given back, a
stack that is not committed and committed pages that nothing has touched have been
ruled out. Sixty runs without a failure are no proof, so the test of the switch
runs far more switches than that.

The design below takes the signal on the executor's own signal stack, as the stop
does, and the handler always returns.

## Behaviour

- The slice is 10 ms, counted from when an executor last began or resumed the
  job.
- A job is preempted at the end of its slice only if another job is ready and
  every executor is busy. A job alone is never interrupted.
- A job is switched out only where its next instruction is in Roc's own code
  (`isRoc` in `host/zig/src/stop.zig`). There is no host frame above the guard
  then, so no lock is held and no operation on a handle is in flight. Anywhere
  else the signal is refused and sent again after 1, 2, 4 and then every 8 ms.
- A preempted job stays ready to run and keeps its instance and its place in the
  pool. It goes to the back of the shared queue (`yieldBehind`) and goes on where
  it was, on whichever executor takes it.
- A preparation is preempted as a task is. The page never is: it runs on the main
  thread, which is no executor.
- A stop of a preempted job needs no signal. The job jumps to its guard when it is
  next switched in.
- Timeouts count wall time, as before, so time spent ready counts.

The wait of a woken job is bounded, and no job starves. zio has no single queue. A
job woken by code on an executor goes into that executor's ring, ahead of the
shared queue. An executor also takes jobs from the shared queue into its ring in
batches, and a job in the ring of a busy executor stays there until that
executor's own job gives way. So the expected bound is the number of runnable jobs
divided by the executors, in slices, and one or two slices more. The bench `spin`
judges it.

What Roc may be doing when it is switched out is anything: a reference count half
updated, a list half built. That is safe because nothing else touches the instance
until it is switched back in.

## The switch

`SIGUSR1` serves both a stop and a slice. The handler decides by state, a stop
first.

1. The timer thread sends the signal. The handler runs on the executor's signal
   stack. When the slice is over and the job may be switched out, it copies the
   interrupted registers, vectors included, into the `Task`. It makes a routine of
   the host the next instruction, sets the stack pointer below the red zone, and
   returns.
2. The routine is ordinary Zig on the job's stack. It records `preempt`, leaves the
   executor (`offThread`), calls `yieldBehind`, comes back (`onThread`) and records
   `resume`. If the job was stopped meanwhile, it jumps to the guard.
3. Otherwise it runs one instruction that no processor has (`udf` on arm64, `ud2` on
   x86_64), with the address of the copy in the register of the first argument. The
   handler of that trap, `SIGILL`, copies the registers over its own context and
   returns. Roc goes on at the exact instruction.

The last step is a trap because ordinary code cannot restore every register and
also jump. The context belongs to the thread that returns through it, so the
kernel has no reason to refuse it, as it did in the spike when a frame
moved to another thread.

**Why not a signal that the thread sends to itself.** The job goes on from the
handler, so a `pthread_kill` that brought it there would never return. That is safe
only if the function holds no lock, and we know no public document that says so. With
the trap, only the routine is left behind, which is ours and holds nothing. A signal
that comes between `onThread` and the trap interrupts our own code and is refused, as
in any host code.

**Why not a breakpoint.** lldb stops at each `brk` and cannot be told to let one pass:
its setting `ignored-exceptions` refuses `EXC_BREAKPOINT`, and `continue` stops at
the same place again. An app whose jobs give way could not be debugged. For `udf`,
`settings set platform.plugin.darwin.ignored-exceptions EXC_BAD_INSTRUCTION` and
`process handle SIGILL -s false -n false -p true` let the app run. While they are set,
a real fault of this kind ends the app with the host's report and does not stop in
lldb.

**Every other trap stays a crash.** The handler knows its instruction by its address,
and passes any other one to the handler that was there before: the report of
`crash.zig`, or the system's. The app then ends as today. On arm64 a compiler's own
trap is a breakpoint and never comes here. On x86_64 it is a `ud2` too, and the address
tells them apart.

Rules of the switch:

- **Nothing waits between `onThread` and the trap**, so the thread is still the job's.
- **A stop that comes in that window** is refused, because it finds host code, and is
  sent again after 10 ms.
- **A signal can end the app while a job gives way.** The report puts back the default
  action of every signal that it handles, so a trap in the same moment on another thread
  can be what ends the process. The report has been written by then and names the first.
- **No job gives way** in a program with Roc's interpreter, under `roc main.roc` or on an
  Intel Mac (`mayGiveWay` in `host/zig/src/stop.zig`). Jobs run there as today, without
  slices: one that computes keeps its thread until it ends or waits. No signal is sent for
  a slice.
- **The handler refuses** when `want` does not name this run, when nothing is ready
  any more, when the next instruction is not Roc's, and when less than 64 KiB of the
  stack is left. The first recording in Swift can go through the runtime, `malloc`
  and lazy binding, and a job's stack is 64 MiB, so the limit costs nothing.
- **The pause does not free the job's place.** `WorkerThread.parked` and `resumed`
  take every kind but `ZL_PARK_YIELD` for a wait. A slice has a kind of its own,
  `ZL_PARK_SLICE`, which they treat as a yield. If they did not, the pool would
  start another job in its place, and `isAtRest` and `(advance-time …)` would take
  a computing job for one at rest. The time away is not booked as waiting. It gets
  a span of its own, because the job was ready.
- **Only the thread and vector state is copied**, never the exception state or the
  signal mask. On arm64 x18 stays the thread's own, because the system owns it and we know no
  document that says each thread has the same in it. On x86_64 the copy has the size that both contexts have, and the
  routine is entered with the stack pointer as after a call (aligned to 16, less 8)
  and the direction flag clear.

Every word that Roc keeps below its stack pointer must be within the red zone. Until
now an interrupted job was always thrown away, so nothing has relied on that yet. The
third step below checks it in the compiled code.

## When the timer looks

The timer thread, which already interrupts stopped jobs (`pursue` in
`host/zig/src/timers.zig`), judges the slices as well. There is no thread that
ticks. It looks only while a job is ready and every executor is busy, and then
sleeps until the oldest run is 10 ms old.

Each executor's slot has `since`, a run number and `want`. `onThread` writes `since`
before the run number. The timer reads the run number before and after `since`, or a
new job could be given the old one's time. `want` holds a run number, so a late
signal finds another number and does nothing.

**Publish first, then look, on both sides.** A wake-up adds to `ready` and then reads
`busy`. `onThread` adds to `busy` and then reads `ready`. All four are sequentially
consistent, and whichever side sees both conditions tells the timer. If only the
wake-up looked, it could see one executor free and say nothing. That executor could then take
another job, every executor would be busy, and the ready job would wait for ever.
`Task.stop` and `onThread` already work in this way.

**`prepare` and `forget` give way too.** Refusing there would be no simpler: the handler
would need a new mark from Swift, and a `prepare!` that loads and sorts much data is the
job that computes longest, so everything behind it would wait. By reading, both calls are
safe to park. `prepare`, and the `forget` that comes before it, are called from the same
Swift function as `work`, which parks today. The other `forget` is a short function of its
own. Each empties `held` before the call, so no access to it is open. No lock and no
autorelease pool is held, and what the call writes to is a local variable.

**One state for each task decides when it is counted.** A task is running, waiting or
ready, in one atomic word. Only the change from waiting to ready adds to `ready`, and
only the change from ready to running subtracts. A spawn, a yield and a preemption
make the task ready themselves. Two raises, or a raise between a task's look and its
sleep, then count once. A count that is one too high would interrupt a job that is
alone again and again, and one that is too low would starve a job.

An unwound call never returns through the frames of Roc's run-mode shim, so a stopped
job leaves its code image held until the app quits. A preempted job that goes on does
not. This work leaves the rest as it is.

## Left out until a count asks for it

- **A cooperative yield at an allocation.** It would park a Swift frame of
  `roc_alloc`, which the rules for parked frames forbid. A job that allocates most of
  the time refuses many signals, so refusals are counted for each job. If a computing
  job in the bench `spin` holds its executor for more than two slices because of
  refusals, add the yield, in a frame of C or Zig.
- **A bound on woken jobs that run ahead of preempted ones** (Windows' `IO_BURST`).
  It needs a second queue in the zio fork. Add it if `spin` shows a preempted job
  that is passed by more than the bound above allows.
- **A poll in compiled code.** If Roc's compiler emitted one at loop back-edges and
  calls, a job would yield at a known point and no signal would be needed. A proposal
  is drafted for the Roc team and has not been sent.

## Steps

Each step decides whether the next one is worth taking.

1. **The switch, with C jobs**, in `host/zig/src/preempt_test.c`. Built. Jobs with chosen
   instructions are switched far more often than once a slice. The test checks the
   registers and the vector state, a switch to another thread, a stop while away, a
   stack with too little room, a signal in host code, stops at any point of the switch,
   and a trap that is not the switch's.
2. **Real Roc code, interrupted and continued**, on arm64, in `tests/switch`. Built. A
   routine run builds it for development. `test-host -- --bench` builds it as an app ships
   (`--opt=speed --specialize=no`), and with the interpreter. The answer of each job, which
   counts every byte that it made, its allocations and its bytes are those of a call that
   nothing interrupts. The jobs compute, allocate in a tight loop, recurse 10,000 calls
   deep, sort, fill dictionaries, read numbers from text and call boxed functions. Each
   also goes on on another thread 20 times by force, and one crashes after it gave way.
3. **What the switch relies on**, each with the check that holds it. The first two are
   built.
   - *No code that can be interrupted uses thread-local storage or keeps a word below the
     red zone.* `tests/tool/roc_code.py` reads the machine code of each program that the
     stage `matrix` builds: all of the section where Roc's code is, so also its builtins
     and what the compiler adds. It asks that the same search finds thread-locals in the
     host's code. A call into the system that is not known to be harmless, a line that cannot
     be read and an instruction that the disassembler does not know are faults too, and each
     run first finds a known example of every form. An address below the stack pointer that is
     first made in another register is not seen. Every compiled program for arm64 passes. The
     interpreter does use thread-local storage. Under `roc main.roc` the frames of the run
     shim are below the generated code, and may hold as much.
   - *No hosted function calls back into Roc.* Otherwise Roc's code could be interrupted
     above a host frame that holds a lock. `Build.park_check` lets only `RocGlueWorkers.o`
     import the four entries of a worker, and only `WorkerThread.o` the functions around
     them. A call that begins inside another ends the app (`WorkerThread.enter`).
   - *Swift's frames below `prepare` and `forget` may be parked.* These two calls have never
     been, because no effect may wait in them. A slice in them is allowed, see below. A host
     test of step 4 has a job give way inside each and go on on another thread, in the plain
     build.
4. **Slices in the timer thread**: the slots, the state of each task, `ready`, `busy`,
   the search for generated code, the counts, and the model.
5. **Fewer executors.** The pool starts `2 * limit + 2` today, because a woken job that
   computes keeps its executor. With so many, all of them are seldom busy, and the spec
   and the bench would show no preemption. No job keeps one past its slice any more, so
   `limit + 1` should be enough. `WorkerSchedule.executors` and the rule for the last
   executor in `models/worker_pool.qnt` change together.
6. **The spec and the bench**, then the docs and the example.

## Modelling

Quint, in a model of its own, `models/worker_preempt.qnt`. The main thread never hears
of a preemption, because the job stays running for the pool. So `worker_pool.qnt`
changes only for the number of executors.

State: for each executor its slot (the job, the run number, `want`), for
each task its state and whether a stop was asked, and `ready`, `busy` and whether the
timer was told. Publishing and looking are separate steps of each side, and so are a
task's look and its sleep. A test seldom hits these orders of events, which is why the
model covers them.

Invariants:

- `invReadyJobIsSeen`: when a job is ready and every executor is busy, and no side
  still has its look to come, the timer has been told;
- `invReadyIsCounted`: `ready` is the number of tasks whose state is ready;
- `invAloneIsLeft`: no job is switched out while nothing else is ready;
- `invLateSignalHarmless`: a signal for a run that has ended changes nothing. The test of
  the switch cannot show this, because a job that gives way too early goes on as well as
  any other;
- `invRestoreOwnRegisters`: a thread restores only the registers of the job that it
  runs, and each copy is restored once or dropped by a stop;
- `invStopArrives`: a stop asked at any point, also while the job is away or between
  steps 2 and 3, is delivered;
- `invOneThreadOneJob`, across preemptions;
- `invPlaceKept`: a preempted job keeps its place in the pool.

Witness runs: `raiseWhileLastExecutorIsTakenTest`, `raisedTwiceCountsOnceTest`,
`raisedBetweenLookAndSleepTest`, `lateSliceTest`, `stoppedBeforeTrapTest`,
`stoppedWhileAwayTest`, `resumedOnAnotherThreadTest`, `aloneIsNotPreemptedTest`.

The host records `preempt` and `resume` in ordinary code on the job's stack, never in
the handler. It also records each change of `ready` and each `want`: without them a
capture says little about the two rules in "When the timer looks". Captures of the
spec below are checked against the model with `Trace.roc`. A changed log must be
refused at the changed line: a `resume` removed, a `preempt` by a thread that is not
the job's, and a `ready` counted twice.

As precedent: `roc-native-windows/models/worker_preempt.qnt`.

roc-star: none, because this has no Roc.

## Tests

A spec in `tests/apps/workers` with `(worker-pool 1)`: a computing job for each
executor and one `nap` are sent together. The nap answers while the others still
compute, and then they answer. `(expect-workers :preempted N)` is a bound of at least N, because
a number depends on time. Zero is exact, and a second spec holds it for a job that
runs alone.

Host tests, in the real host with Swift's hosted functions and allocator:

- with more computing jobs than executors, every job makes progress;
- a job that allocates in a tight loop and is preempted often ends with its heap
  intact;
- a preempted job that is then cancelled answers `Stopped` and leaves no handle;
- a preempted job keeps its place: the pool starts no other job for it, and
  `isAtRest` is false.

Steps 1 and 2 stay as tests of the switch, small enough for the smoke run. Thread
Sanitizer holds signals back, and neither sanitizer knows zio's stack switches. So the
tests of the switch run in plain builds, as the stop's do. The state word, `ready`
and `busy` are tested under Thread Sanitizer without signals.

**The bench.** A scenario `spin` in `bench/app` runs 4, 16 and 64 computing jobs of a
fixed count beside one that waits and answers. It is `linear`. The short job answers
while the others still compute.

**What the recordings lack.** `worker_jobs.slices` is always zero, and `worker_slices`
and `preempt_ticker` are unavailable. This fills the first two: how often each job was
preempted and refused, and how long it was ready. `preempt_ticker` goes, because
nothing ticks; the wake-ups of the timer thread for slices take its place. `workers`
shows them for each task.

## Open check: Intel

Nothing of this has run on `x86_64`. A thread that has used AVX-512 has a larger
context than one that has not, so the copy must handle both. Roc's code may never have
anything alive in those registers. Check the processor level that Roc builds for: if it
has no AVX-512, copying the state that both sizes have is enough. Only CI's
`macos-15-intel` runner can show it, and CI runs only for a pushed branch. The work can
land with this check open. This file and its row stay until the tests of the switch have
passed there. If they fail, the fault is fixed here.

The Roc jobs of step 2 do fail under Rosetta, which is no Intel Mac. The trap works there,
and jobs went on 186 times. Then the process ended with SIGILL at the first instruction of
the system's `_sigtramp`, called from Roc's code. The host's own report ran, so the system
had written that signal's frame. The cause is not known. On Intel the copy also takes the
segment registers and the reserved words of the vector state, which arm64 does not have.

No job gives way on Intel until these tests have passed on a real Intel Mac. The tests of
the switch check that. With `anyway` as its second argument, `switch-dev` in `build/zig`
runs the switch there all the same. Two runs tell the most if it fails: one that puts only
the general registers back, and one that asks once for each switch. The scan of the machine
code leaves out Intel programs, and still takes some text between their functions for code.
Fix that before the switch is turned on.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a section "Slices" with the
  behaviour, the three steps of the switch, the refusals, the two rules of "When the timer
  looks" and a state diagram.
- `docs/services.adoc`, "What a job may do" (reference): a job that computes for long
  shares the workers in 10 ms slices when another job is ready. In an app that runs with
  `roc main.roc` or the interpreter, and on Intel, it keeps its thread.
- `docs/checking.adoc` (how-to): the lldb command for `SIGUSR1` also covers slices, the
  two commands for the trap from "The switch", and why
  the tests of the switch skip the sanitizers.
- Release notes: "Jobs that compute share the workers in 10 ms slices."

## Examples

Checksum (`examples/checksum/`): hash a folder of large files and run Check Signature at
the same time. The hashing jobs fill the executors, and the lines of `codesign` keep
arriving. No code is added to Checksum. One Checksum spec shows it, and the specs in
`tests/apps/workers/` hold the counts.

## Performance

- **What can grow:** Computing jobs, woken jobs and preemptions a second. A job alone must never be preempted, and the timer must not wake for slices while nothing is ready.
- **Record:** The specs of `tests/apps/workers` above, and the scenario `spin` in `bench/app` with 4, 16 and 64 computing jobs. `bench/waits`, whose waits and stops must cost no more than before.
- **Expected cost:** About one preemption a slice for each executor, and only while another job is ready. One signal and one trap for each preemption. A job's allocations are unchanged. No page turns or commands. A wake-up costs one atomic change and one read more, and takes the timer's lock only when every executor is busy.
- **Look for:** Signals that are refused again and again for one job. A preemption with nothing ready. A timer that wakes while a job is alone. A woken job that waits longer than the bound.
- **Queries:** `growth`, `workers` (preemptions, refusals and time spent ready of each task), `resources` (`wakeups`, `threads_os`), `transitions` (`preempt`, `resume`, `ready`, `want`) and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] No job is parked with a kernel's frame on its stack.
- [ ] The switch passes with C jobs, and with real Roc code in a dev build and in a speed build, on arm64.
- [ ] The three conditions of step 3 hold, each by its check.
- [ ] Both sides publish first and then look, and each task has one state that decides when it is counted. `models/worker_preempt.qnt` holds both, with the invariants and witnesses above, and captures of the specs are accepted.
- [ ] A preempted job keeps its place in the pool, and its time away is recorded as ready and not as waiting.
- [ ] Under `roc main.roc`, in an interpreter and on Intel no job gives way, and the manual says so.
- [ ] The pool starts no more executors than preemption needs, and `threads_os` shows the saving.
- [ ] `host/interfaces.json` and the pin of zio are unchanged.
- [ ] The recordings count each job's preemptions and refusals, and `workers` shows none with nothing else ready.
- [ ] The specs, the scenario `spin`, the host tests and the Checksum spec pass, and the docs are in step.
- [ ] The tests of the switch pass on `macos-15-intel`. Until then this file and its row stay.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`, "Preemption", and "The strongest reason
  against" for the starvation.
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never yields";
  `host/crates/host-scheduler/src/scheduler.rs:66` (`DEFAULT_SLICE_QUANTUM`);
  `host/src/effects/preempt.rs:65`; `models/worker_preempt.qnt`.
- `sigaction(2)` and `sigaltstack(2)`, this system's manual pages.
