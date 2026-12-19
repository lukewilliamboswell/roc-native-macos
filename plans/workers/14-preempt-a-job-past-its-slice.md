---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig, host/zig/include/zl.h, host/zig/build.zig.zon, host/Workers.swift, host/Runtime.swift, glue/SwiftGlue.roc, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/workers, tests/apps/workers, examples/checksum, docs/architecture-services.adoc, docs/contributing.adoc, docs/ui.adoc]
---

Once this lands, jobs that only compute share the executors with every
other job: a job that has run for 10 ms gives way, so a woken job runs
within about a slice however many jobs are computing. zio's scheduler
never takes a thread from a job. In the first spike, with a computing job
on each of 7 executors, none of 7 woken jobs ran for the whole window
that was measured. A second spike built preemption in its bench host on
one arm64 Mac: with a 10 ms slice no probe starved and a wake was
answered in 2 ms at the median and 12.8 ms at the 95th percentile. With
computing jobs of 2 s each, a short job's median wait fell from 0.95 s to
1.6 ms, and the computing jobs finished as many rounds as before. Windows
shares its worker threads with 10 ms slices
(roc-native-windows `host/crates/host-scheduler/src/scheduler.rs:66`).

Preemption has run only in that bench host, whose host code is Zig. It
has not run in the real host and has not run on Intel. Both are this
issue's work, and "What is not yet known" below says what each needs.

This issue has no author-facing API.

## Host work

### Behaviour

- The slice is 10 ms, counted from when an executor last began or resumed
  the job. The watcher's tick is 1 ms, so a job is taken off its thread
  between 10 and 12 ms after it began.
- A job is preempted at the end of its slice only if another job is ready
  and no executor is idle. A job alone on a free machine is never
  interrupted.
- A preempted job stays runnable and keeps its instance. It joins the
  back of the ready queue, behind every job woken while it ran, and
  resumes on whichever executor takes it.
- A woken job goes ahead of preempted ones, but after eight woken jobs in
  a row a preempted one runs (Windows' `IO_BURST`,
  `host/src/effects/preempt.rs:65`). A woken job that uses a whole slice
  is then treated as a computing job.
- A job is switched out only while it is executing Roc code, or at the
  boundary where Roc calls the host. It is never switched out inside
  `roc_alloc`, a hosted function, the runtime or the setup of a guarded
  call, and never while an operation on one of its handles is in flight.
- A preparation is preempted as a task is. The page is never preempted: it
  runs on the main thread, which is no executor.
- A stop of a preempted job needs no signal. The job is not running, and
  it unwinds when it is next switched in.
- Timeouts are unchanged. They count wall time, so time spent ready counts.

Three parts of this are the plan and were not built or measured by the
spike. Its watcher preempts whether or not anything waits, which cost a
computing job 0.4% of its throughput. It has no bound on how long woken
jobs run ahead of preempted ones; zio's tick budget is what limits a
batch there. It preempts at the tick and never at a wake, so the wait
under full load is bounded by the slice: preempting the longest-running
job at the moment another is woken would shorten it, and is not part of
this issue. The first two are built here and measured by the benches
below.

An instance is still in one place at a time, which is why the `AGENTS.md`
invariant that "Let a worker job wait without holding a pool slot"
rewrites already says an instance may resume on another thread "at the end
of a slice".

What Roc may be doing when it is switched out is anything: a reference
count half updated, a list half built. That is safe because nothing else
touches the instance until it is switched back in. The spike compared
each job's allocation list, bytes and counts before every yield and after
every resume, and none changed across several hundred thousand
preemptions.

### The mechanism

There are two tiers, as on Windows.

The first is cooperative and costs a load and a branch. When a job's
slice ends the watcher sets a flag, `want`, and the job yields at its
next `roc_alloc` or `roc_realloc` called from Roc, or on its return from
a hosted call. The allocation path measured 24.2 ns a pair without the
flag and 24.4 ns with it. Alone, this tier never reaches a job that
neither allocates nor calls the host: with it alone the spike's 7 probes
all starved.

The second tier is a signal, for the job the first did not reach.

The watcher is one thread. Each executor has a slot that holds the job it
is running and a counter the runtime raises at every start and resume, so
a job's own path reads no clock. Every tick the watcher reads the slots.
A job seen in the same run for a slice gets `want` set. If it is still in
that run a tick later, the watcher sends the executor's thread `SIGUSR2`
with `pthread_kill`. Between ticks it sleeps with `mach_wait_until`. When
no executor has had a job for 8 ticks it sleeps until a job starts, and
then it costs nothing; while any job runs it uses 0.6% of one core.

The handler is installed with `sigaction`, `SA_SIGINFO` and `SA_NODEFER`,
an empty mask, and no alternate stack. It reads the interrupted program
counter from its context and returns at once in four cases:

- no job is running on this thread;
- the job's `want` is not set, which spares a job that has just started
  from a signal meant for the one before it;
- host code is running, or no guarded call is;
- the interrupted instruction is not in Roc's own code. That covers the
  few instructions between Roc's call and the host raising its flag,
  libSystem routines Roc calls directly, and another signal's handler.

A refused signal is sent again at the next tick. In the spike's hardest
run, with a signal to every executor every tick, 251,036 of 319,919
signals were refused for host code and 55,179 for the program counter,
and every answer was right.

Otherwise the handler marks host code as running and yields the coroutine
from inside the signal's frame. The kernel pushed that frame on the job's
own stack, below the red zone, and it holds every general, vector and
status register. zio's switch saves only the registers a called function
must keep; the frame holds the rest. `SA_NODEFER` and the empty mask let
the thread go on to run other jobs with that frame left behind.

When the job is resumed on the thread that took the signal, the handler
returns and the kernel restores every register. On any other thread the
kernel refuses that return and ends the process, which is how the spike's
first run died (exit 133). So a job that finds itself on another thread
keeps the address of the first frame, sends itself the signal, and that
second handler copies the first frame's saved registers over its own and
returns. Under work stealing this is the usual path: 98,308 of 99,714
preemptions in one run resumed on another thread. A job stopped while it
was away unwinds from inside the handler with `_longjmp` when it is next
resumed, as it would from a wait.

One signal a purpose: `SIGUSR1` stops a job ("Stop a worker job that
never allocates or calls the host") and `SIGUSR2` preempts one. "Host
code is running" is that issue's `inRoc` word, read the other way round,
so both handlers rest on one word kept at the boundary.

Checked in the spike at 200 times the real rate. Across at least 10,000
preemptions a job, floating-point and `Dec` arithmetic gave the same
digests as an unpreempted run, and a loop holding patterns in 32 vector
registers, 23 general registers and the 128 bytes below the stack pointer
found none disturbed. Jobs allocating at every step leaked nothing. No
signal interrupted a context switch with a job named, because the
executor's slot is cleared before a switch and set after it: 79,460 of
85,143 signals in that run found no job and were refused.

### What the mechanism needs

- `yieldBehind` in the maintainer's zio fork. zio's own `yield()` returns
  without switching when the executor's queue is empty, and a yield
  through its loop puts the task back ahead of what other threads woke:
  with either, a probe still starved and the median wake was 24 ms. The
  spike's patch adds 59 lines (`zio-preempt.patch` beside the spike's
  report): a yield mode that queues the task at the back of the shared
  overflow queue and marks the executor's tick as spent, so the loop
  polls timers and woken tasks first. It is not a cancellation point. The
  patch applies to the fork's head (`594a656`, branch `zig-0.17.1`), and
  the bench passed once on that head. Its `yieldThroughLoop` was for a
  comparison and is dropped. The pin in `host/zig/build.zig.zon` moves to
  the fork's commit that carries it.
- Every coroutine stack committed whole. "Let a worker job wait without
  holding a pool slot" already commits a stack when it reserves it; that
  is now a requirement. The kernel pushes the signal's frame on the job's
  stack, and where that lands on memory a fault-grown stack has not
  reached, the kernel ends the process (exit 132 with a gap of 1,024
  bytes or less, in the spike's bench 14). zio's growth handler is never
  asked. Committed whole, the same signal at the same place returns.
- The range of Roc's code, found once at startup. A dev build puts it in
  a segment of its own, `__ROC_TEXT,__text`. An LLVM build puts it in
  `__TEXT,__text` after the host archive's last function, in the bench
  and in today's `examples/workers` binary alike. Roc promises neither
  layout. The host therefore checks at startup that its Roc entry points
  fall inside the range it found, and if they do not it stops with one
  sentence: "roc host: could not find the app's code, so worker jobs
  cannot be preempted safely". The bench marked the end of its own code
  with a function linked last. How the real host marks the end of
  `libhost.a`'s code in an LLVM build is settled when it is built, and
  the startup check is what catches a wrong answer.
- The flag in the executor's slot. The spike's watcher set `want`
  through the job it read from the slot, and its jobs lived for the whole
  run. Here a job can end while the watcher holds its address, so `want`
  is a word of the slot, tagged with the run counter.

Catalog. `_pthread_kill` and `_sigaction` are the runtime's already. New
in libSystem: `_mach_wait_until` and `_mach_timebase_info`, with xnu's
open source as evidence, and `_getsectiondata` and
`__dyld_get_image_header`, for the range. `dyld(3)` documents the second.
This machine's `getsectbyname(3)` does not list `getsectiondata`, so its
evidence has to come from Apple's open-source cctools; if none is
admissible, the range is read from the image's load commands by the
host's own code.

### What is not yet known

The real host. Nothing of this is in `host/`. The case the host-code flag
exists for is a Swift hosted function, or Swift's `roc_alloc`,
interrupted mid-call, and the spike exercised the flag only around Zig.
"Stop a worker job that never allocates or calls the host" puts the word
around every function Roc calls; this issue's acceptance is the spike's
hard cases passing in the real host with those functions in Swift.

Intel. Nothing has run on x86_64. By the spike's reasoning the same
mechanism works there, since the kernel skips the red zone, aligns the
frame and saves the vector state in it. Two things have to be checked on
an Intel Mac before it is trusted: the frame is larger with AVX and
AVX-512 state, and the second signal's copy assumes both frames have one
layout, which a thread that has used AVX-512 and one that has not may not
share. Until an Intel Mac has passed the `preempt` scenario, an Intel
build runs the cooperative tier alone. A job that allocates or calls the
host is still preempted at its slice. A job that only computes is never
preempted, so with one on every executor a woken job waits until one of
them ends; the manual says so, and the `wake` gate check is skipped
there.

Not audited. The handler reads the running job and zio reads its own
thread-local inside the yield; both ran without trouble and neither was
checked as safe in a signal handler beyond that. FPCR and FPSR were not
among the registers the spike's canary held. A signal landing inside
zio's stack-growth handler was not tried and cannot happen here, because
a stack committed whole never grows. Thread Sanitizer has not run with
preemption on, and nobody has looked at a crash report or a backtrace of
a job that is inside the handler.

One cost is known and stays. While Roc is inside a libSystem routine it
called itself, a large `memmove` for one, the signal is refused by the
program counter and tried again each tick, so that slice is longer by
the length of the call.

### Debugging

A debugger stops on every signal by default, which here is every
preemption. The contributor chapter gains one line: in lldb, run
`process handle SIGUSR2 -s false -p true` (and the same for `SIGUSR1`)
before continuing.

### A poll in compiled code

If Roc's compiler emitted a poll at loop back-edges and calls, a job
would yield at a known point and the signal tier could be retired. A
proposal for one is drafted for the Roc team and has not been sent. This
plan does not depend on it.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains
preemption, taking the transition the spike added to its model
(`spike/models/worker_wait.qnt`) and validated against a preempted run.

State. A job's phase gains `Preempted(how)`, with `how` either `Slice`
(the cooperative tier) or `Signal`. Each executor's slot has `want`. For
the two refinements the spike did not build, the ready queue marks each
entry woken or preempted and counts the woken jobs resumed in a row.

Actions:

- `sliceDue(j, t)`: the watcher sets `want` for the job in executor
  `t`'s slot;
- `preempt(j, how, live, t)`: the job leaves executor `t`. It is allowed
  only for a job running on `t` with no operation on a handle in flight.
  It changes the job's phase and frees the thread and touches nothing
  else: the handle slots, a stop request and the events stay as they
  were. `live` is the job's allocation count, carried in the record;
- `resume(j, t)`, as for a woken job, with no wake needed.

Invariants:

- `invPreemptedIsReady`: a job is ready exactly when it is preempted, has
  no operation in flight and may be resumed without a wake;
- `invNoLostWake`, extended: a preempted job that cannot be resumed
  counts as stuck;
- `invOneThreadOneJob`, unchanged, now across preemptions: `preempt`
  frees the thread and `resume` needs a free one;
- `invEndedLeavesNothing`, extended: a preempted job still owns its
  handles, and a stop asked while it is away is still delivered;
- `invSignalOnlyInRoc`: a `preempt` by `Signal` takes a job only at depth
  "in Roc", in the terms of the stop's model;
- `invLateSliceHarmless`: a `sliceDue` for a job that has since parked,
  ended or been switched out changes nothing;
- `invPreemptNeedsReady`: no job is preempted while the ready queue is
  empty or an executor is idle;
- `invReadyOrder`: a preempted job is passed by at most eight woken ones.

The last two check the refinements, and no capture of the spike bears on
them.

Witness runs: `preemptBySliceThenResumeTest`,
`preemptBySignalResumesOnAnotherThreadTest`,
`preemptRefusedWhileOperationInFlightTest`, `preemptedJobStoppedTest`,
`lateSliceDueTest`, `wokenJobRunsWithinASliceTest`,
`idleExecutorMeansNoPreemptTest`, `eightWokenThenOnePreemptedTest`.

What the host records: `sliceDue` on the watcher, and `preempt` and
`resume` on the executor. The slice is the crossing that is split:
`sliceDue` is posted and `preempt` is delivered. `preempt` is recorded
after the slot is cleared and before the coroutine yields, and nothing
more is recorded for that job until its `resume`. Inside the signal's
handler the record must be one that is safe there, a store into memory
reserved up front; the spike's was. The watcher never waits: it sets a
word and sends a signal.

The spike validated one such capture: 5,685 lines from a small run on
two executors, with 2,645 preemptions (2,499 by the signal), 10 resumes
on another thread and 5 jobs stopped while preempted, accepted whole in
3 chunks and 11.9 s. Three changed logs were each rejected at the changed
line: a resume removed, a preempt recorded by a thread that was not the
job's, and a preempt put between a `use` and its `useEnd`. Captures here
come from the spec below and from the `preempt` scenario's small case.
The model cannot find the two defects the spike found by running, the
refused return on another thread and the signal at a stack's edge; the
host tests below hold those.

From Windows, as precedent: the slice, the late interrupt and
`invNothingOwnedAtSwitch` of
`roc-native-windows/models/worker_preempt.qnt`.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs
as cases and a walk that mixes spinning, allocating and waiting jobs.

roc-star. None: this issue has no Roc.

## Tests

A spec in `tests/apps/workers` with `(worker-pool 1)`: two `spin` jobs of
a fixed count and one `nap` of 50 ms are sent together; the nap answers
while `(expect-workers :running 2)` still holds, and both spinners then
answer.

Host tests, in the real host with Swift's hosted functions and
allocator:

- with one more spinning job than executors, every job's counter has
  advanced after 100 ms;
- a job preempted a thousand times computes the same answer as one never
  preempted;
- a job that allocates in a tight loop under a signal every tick ends
  with its heap intact;
- a preempted job that is then cancelled answers `Stopped` and leaves no
  handle;
- the startup check: with a range that leaves out the entry points, the
  host stops with its sentence.

The `preempt` scenario joins `bench/workers/`, with the spike's phases
`numbers`, `canary`, `churn`, `switch`, `stop` and `edge`, run with a
preemption every 50 µs. In the gate, small, by count: every `_wrong`
count is 0, the job's allocations are unchanged across every preemption,
nothing is live or leaked at the end, and the `edge` case returns on a
stack committed whole.

Expected numbers. These are the spike's: one arm64 Mac (Mac14,2, M2, 8
cores, macOS 26.3.1), its standalone bench host, medians of three runs,
7 executors, a 10 ms slice. They are the benches' baselines. The real
host is expected to match them, and has not been measured.

| Bench | Measure | Unpreempted | 10 ms slice |
|---|---|---:|---:|
| `wake`, a spinner on every executor | probes never answered | 7 of 7 | 0 |
| | wake to running, median | none | 1.9 ms |
| | wake to running, 95th percentile | none | 12.8 ms |
| | worst | none | 19 ms |
| `mixed`, computing jobs of 2 s | short job's wait, median | 0.95 s | 1.6 ms |
| | short jobs started, of 20,000 | 5,544 | 20,000 |
| | waiters' worst lateness | 2.4 s | 75 ms |
| | waiter wakes in 20 s | 77,881 | 1,743,123 |
| | computing rounds finished | 112 | 112 |
| `mixed`, computing jobs of 20 ms | short job's wait, median | 1.2 ms | 0.95 ms |
| `preempt` | a computing job's lost throughput | | 0.4% (1.8% at 1 ms) |
| | a signal taken and returned | | 1.55 µs |
| | the yield and back, nothing else to run | | 0.15 µs |
| | watcher, any job running | | 0.6% of a core |
| | watcher, no job running | | 0 |
| `alloc` | allocate and free | 24.2 ns | 24.4 ns |
| `park` | yield and back | 93 ns | 103 ns |

In the gate, from `wake`: no probe goes unanswered. Everything else in
the table is reported and gates nothing. The 95th percentile under full
load is the slice plus the two ticks it takes to flag and then signal,
so a figure far above 12 ms on the reference machine means a tier is not
working.

Acceptance:

- the `preempt` scenario's counts and the host tests above pass in the
  real host on arm64;
- `wake` has no unanswered probe there;
- the two refinements are built, with `mixed` showing a computing job
  alone on a free machine is never preempted;
- an Intel build runs the cooperative tier alone until an Intel Mac has
  passed the `preempt` scenario, the `canary` phase with AVX state
  included.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Slices": the behaviour above, why a job is switched out only in Roc
  code, and a Mermaid state diagram that adds "ready, preempted" to the
  job's states, the two tiers, the handler's four refusals, the second
  signal, and what an Intel build does.
- `docs/ui.adoc`, "Workers", "What a job may do" (reference): a job that
  computes for long shares the workers; it gives way after 10 ms when
  another job is ready, and an app does nothing to arrange it.
- `docs/contributing.adoc` (how-to), where a contributor runs the host
  under a debugger: the lldb line that passes `SIGUSR1` and `SIGUSR2`
  through.
- Release notes: "Jobs that compute share the workers in 10 ms slices.
  The host handles `SIGUSR2`."

## Examples

Checksum (`examples/checksum`): hash a folder of large files and run Check
Signature at the same time. The hashing jobs fill the executors, and the
lines of `codesign` keep arriving because the job that reads them is given
a slice. No code is added to Checksum for this issue. One Checksum spec
shows it, a long hash that does not hold up Check Signature, and the spec
in `tests/apps/workers` holds the measurement.

## Open questions

- 10 ms and a burst of eight are Windows' numbers. Recommendation: start
  with them and let the `mixed` bench argue for others. The spike's 1 ms
  slice answered a wake in 0.23 ms at the median for 1.8% of a computing
  job's throughput and 3.3% of a core for the watcher.
- Should the watcher sleep a whole slice while no job has been on an
  executor for more than a tick? It ticks 1,000 times a second today
  whenever any job runs, even jobs of a few microseconds.
  Recommendation: yes, if the energy cost shows; the spike counted
  wakeups and did not measure power.
- Preempt at a wake as well as at the tick? Recommendation: not in this
  issue; measure the slice-bounded wait in real apps first.

## References

- The spike: `plans/spike/worker-coroutines.md`, "Preemption" (the three
  candidates, the hard cases, benches 2, 4, 5, 12, 13 and 14, the zio
  patch and "What failed, and what was not reached"), and "The strongest
  reason against" for the starvation.
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
  yields" (lines 25-43); `host/crates/host-scheduler/src/scheduler.rs:66`
  (`DEFAULT_SLICE_QUANTUM`); `host/src/effects/preempt.rs:65`, `:3062`;
  `models/worker_preempt.qnt`.
- `dyld(3)` and `sigaction(2)`, this system's manual pages.
