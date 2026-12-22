---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig (new), host/zig/include/zl.h, host/zig/build.zig, host/zig/build.zig.zon, host/bridging.h, host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/workers/WorkerContext.swift, host/abi/Runtime.swift, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/app/, host/observe/, observatory/queries/, tests/apps/workers/, examples/checksum/, docs/architecture-services.adoc, docs/checking.adoc, docs/services.adoc, .github/workflows/]
---

Once this lands, jobs that only compute share the executors with every
other job: a job that has run for 10 ms gives way, so a woken job runs
within about a slice however many jobs are computing. zio's scheduler
never takes a thread from a job. In the first spike, with a computing job
on each of 7 executors, none of 7 woken jobs ran at all. A second spike built
preemption in its bench host on one arm64 Mac: every woken job ran within
about a slice, and the computing jobs finished as many rounds as before. Windows
shares its worker threads with 10 ms slices
(roc-native-windows `host/crates/host-scheduler/src/scheduler.rs:66`).

Preemption has run only in that bench host, whose host code is Zig. It
has not run in the real host and has not run on Intel. Both are this
issue's work, and "What is not yet known" below says what each needs.

This issue has no author-facing API (`Worker.TaskProps` is unchanged).
The host boundary between Swift, Zig, and Roc stays explicit:

```c
// host/zig/include/zl.h (checked by Zig comptime and Build.defined_for_zig)
uint8_t zl_preempt_init(uint64_t roc_text_start, uint64_t roc_text_end,
                        uint64_t slice_ms, uint64_t tick_us);
void zl_preempt_yield_if_wanted(void);
uint64_t zl_preempt_stat(uint32_t which);
```

## First: a signal's frame on a job's stack

This plan parks a job with the frame of a signal on the job's own stack. That
frame cannot be relied on yet. When the kernel cannot write one, it ends the
process with SIGILL and runs no handler. The stop's signal did that in the stress
test `stops` of `host/zig/src/test.c`: in 7 of 121 runs with the frame on the
job's stack, and in none of 60 with `SA_ONSTACK` (`host/zig/src/stop.zig`). The
test's stacks are 1 MiB, and its jobs use very little of them. Why the kernel
could not write the frame is not known.

Ruled out so far:

- **Frames that pile up**, by a recording of each signal's stack pointer. In a run
  that crashed, no thread had more than two frames at once.
- **A stack pointer between two stacks**, by reading. zio changes it in one
  instruction, and both stacks are mapped and writable before and after. A parked
  task cannot be woken until its context is saved and the thread is off its
  stack (`switchContext`, `processCleanup`).
- **A stack that was given back**, by reading. zio releases it after the switch
  away, and only its shrink pass unmaps stacks, the first time after 60 seconds.
  The runs were shorter. A review looked for a path to a freed stack and found
  none.
- **A stack that is not committed**, by reading. The host commits each one in full
  before a job gets it.
- **Committed pages that nothing has touched**, by a C program. About 70,000 signals
  were the first to land in their page, and none ended a process.

Before anything else here, do one of these:

- find the cause and remove it, and show it with runs of `stops` that have the
  frame on the job's stack; or
- park a job without a frame of the kernel on its stack. The handler runs on the
  executor's own stack for signals and only makes a routine of the host the job's
  next instruction, as the stop does with its jump. That routine saves the
  registers on the job's stack and yields. It needs no second signal to resume on
  another thread.

The rest of this plan describes the first way. With the second, "The mechanism"
changes.

## Host work

### Behaviour

- The slice is 10 ms (`slice_ms = 10`), counted from when an executor last
  began or resumed the job. The watcher's tick is 1 ms (`tick_us = 1000`),
  so a job is taken off its thread between 10 and 12 ms after it began.
- A job is preempted at the end of its slice only if another job is ready
  and no executor is idle. A job alone on a free machine is never
  interrupted.
- A preempted job stays runnable and keeps its instance. It joins the
  back of the ready queue, behind every job woken while it ran (`yieldBehind`),
  and resumes on whichever executor takes it.
- A woken job goes ahead of preempted ones, but after eight woken jobs in
  a row a preempted one runs (Windows' `IO_BURST`,
  `host/src/effects/preempt.rs:65`). A woken job that uses a whole slice
  is then treated as a computing job.
- A job is switched out only while its interrupted instruction is in Roc's own code, or at the cooperative
  boundary where Roc enters/exits `roc_alloc`, `roc_realloc`, or a
  hosted call. It is never switched out inside `roc_alloc`, a Swift/Zig
  hosted function, the runtime, or the setup of a guarded call, and never
  while an operation on one of its handles is pinned in flight
  (`inFlight > 0`).
- A preparation (`prepare!`) is preempted as a task is. The page is
  never preempted: it runs on `@MainActor` (main thread, which is no
  executor).
- A stop of a preempted job needs no signal. The job is not running, and
  it unwinds via `_longjmp` to its guard when it is next switched in.
- Timeouts are unchanged. They count wall time, so time spent ready
  counts.

Three parts of this are the plan and were not built or measured by the
spike. Its watcher preempts whether or not anything waits, which a computing
job alone on a free machine should not pay for. It has no bound on how long woken
jobs run ahead of preempted ones; zio's tick budget is what limits a
batch there. It preempts at the tick and never at a wake, so the wait
under full load is bounded by the slice. The first two are built here
and counted in the recordings below.

An instance is still in one place at a time, which is why the `AGENTS.md`
invariant already says an instance may resume on another thread "at the
end of a slice". `WorkerThread.o` remains in `Build.beneath_roc`, keeping
zero Swift locks, autorelease pools, exclusive accesses, or thread
identity reads across Roc calls (`Build.park_check`).

What Roc may be doing when it is switched out is anything: a reference
count half updated, a list half built. That is safe because nothing else
touches the instance until it is switched back in. The spike compared
each job's allocation list, bytes and counts before every yield and after
every resume, and none changed across several hundred thousand
preemptions.

### The mechanism

There are two tiers, as on Windows.

The first is cooperative (`zl_preempt_yield_if_wanted`) and costs a load
and a branch. When a job's slice ends the watcher sets a flag, `want`, in
the executor's slot, and the job yields via `yieldBehind` at its next
`roc_alloc` or `roc_realloc` called from Roc, or on its return from a
hosted call (assuming no operation pin is held). Alone, this tier never
reaches a job that neither allocates nor calls the host: with it alone
the spike's 7 probes all starved.

The second tier is a signal, for the job the first did not reach.

The watcher is one thread (`host/zig/src/preempt.zig`). Each executor has
a slot that holds the job it is running, a run counter bumped at every
start and resume, and `want` tagged with the run counter so a job's own
path reads no clock and a finished job never races a stale pointer. Every
tick (`1 ms`) the watcher reads the slots. A job seen in the same run
for a slice gets `want` set if another job is ready and no executor is
idle. If it is still in that run a tick later, the watcher sends the
executor's thread `SIGUSR2` with `pthread_kill`. Between ticks it sleeps
with `mach_wait_until`. When no executor has had a job for 8 ticks it
sleeps on an event until a job starts, so it never wakes an idle app.

The handler is installed with `sigaction`, `SA_SIGINFO | SA_NODEFER`, an
empty mask, and no `SA_ONSTACK`. It is strictly async-signal-safe (zero
Swift, Foundation, `malloc`, locks, or `Observe.transition` calls inside
the handler) and returns at once in four cases:

1. `zl_current() == NULL` (no job is running on this thread);
2. the executor slot's `want` is not set for the current run counter,
   sparing a job that just started from a delayed signal;
3. an operation pin is held;
4. the interrupted `pc` is outside Roc's own code (`isRoc` in
   `host/zig/src/stop.zig`). That covers the host, libSystem routines that Roc
   calls directly like `memmove`, and another signal's handler. No flag says
   "in Roc": a `pc` there has no host frame above the guard.

A refused signal is retried at the next tick. In the spike's hardest
run, with a signal to every executor every tick, 251,036 of 319,919
signals were refused for host code and 55,179 for `pc`, and every answer
was right.

Otherwise the handler calls `yieldBehind` from inside
the signal's frame on the job's own stack (below the 128-byte red zone).
Because `SA_NODEFER` and the empty mask leave `SIGUSR2` unblocked, the
executor runs other jobs with that frame parked on the stack.

When the job is resumed on the thread that took the signal, the handler
returns, and the kernel restores all general,
vector, and status registers. On any other thread the kernel refuses
`_sigtramp` return (exit `133`), so a job resuming on another thread
records the first `ucontext_t`/`mcontext_t` pointer, raises `SIGUSR2` on
the new thread, and the second handler copies the first frame's saved
registers over its own before returning. Under work stealing this is the
common path (98,308 of 99,714 preemptions in one run). A job stopped
while away unwinds from inside the handler via `_longjmp` to its guard
without returning to Roc.

An unwound call never returns through the frames of Roc's run-mode shim. In a
hot-reload session the shim holds the code image that it calls for the length of
the call, so each stopped or crashed job leaves its image held, and a replaced
image then stays in memory until the app quits. Stops at an allocation do the
same. An image is a few megabytes and `macos dev` is the only place, so this
work leaves it, unless saving the frame for a switch also gives a way to return
through the shim.

One signal a purpose: `SIGUSR1` stops a job and `SIGUSR2` preempts one. The
timer thread already interrupts stopped jobs (`pursue` in
`host/zig/src/timers.zig`), so it can be the watcher as well.

### What the mechanism needs

- `yieldBehind` in `lukewilliamboswell/zio` (`main`, commit `de166562`,
  included in the `c1c5371a019260a585064ac2c143aaeb080caef4` pin in
  `host/zig/build.zig.zon` inherited from "Build the Zig worker runtime
  on zio into libhost.a"): queues the task at the back of the shared
  overflow queue and marks the executor's tick spent so timers and woken
  tasks run first (not a cancellation point). No fork branch change or
  patch application is required here, and `host/zig/build.zig` keeps
  `bundle_compiler_rt = false`, `strip = true`, `link_libc = true`, and
  `ReleaseSafe`.
- Every coroutine stack committed whole (`64 MiB`), never fault-grown.
  Pushing a signal frame onto an uncommitted fault-grown page kills the
  process with `SIGILL` (exit `132` near the edge in the spike). The spike saw
  no such end on stacks committed whole, but the stop's signal did (see "First:
  a signal's frame on a job's stack").
- The ranges of Roc's own code, which `host/zig/src/stop.zig` finds at startup.
  They need a build whose host is in `__TEXT,__host` (`Build.host_section`), or
  a dev build. If neither is there, `fatal` says that jobs cannot be preempted.
- The `want` word in the executor's slot, tagged with the run counter.

Catalog. `_pthread_kill` and `_sigaction` are already in `host/interfaces.json`.
New in `libSystem`: `_mach_wait_until` and `_mach_timebase_info` (evidence:
`apple-oss-distributions/xnu`).

### What is not yet known

The real host. The spike ran preemption in its Zig bench host (`roc_alloc`
was Zig). This issue verifies the check of `pc` around Swift's
`roc_alloc`, `roc_dealloc`, `roc_realloc`, and hosted functions in the
real host under tight allocation-plus-signal stress.

Intel (`x86_64-macos`). Nothing has run on `x86_64`. A host test must show
whether AVX / AVX-512 lazy-state differences across threads break the
second-signal `ucontext` copy. CI has an Intel runner, `macos-15-intel`, so
the signal tier's host tests, vector state included, run there as they do
on `macos-15`. This plan is finished when they pass on both. CI runs only
for a pushed branch, so the work can land before that, with the Intel run
listed in this file as its one open check. Until then an `x86_64` build runs
the cooperative tier alone (`want` checked at `roc_alloc`,
`roc_realloc`, and hosted call returns). If the tests fail there, the
fault is fixed in this plan. The cooperative tier alone isn't an answer for
Intel, because a job that computes without allocating would never give way.

Also note: `Observation` / `Observe.transition` records `preempt` outside
the signal handler (or via a lock-free pre-reserved trace slot) so the
signal handler itself never takes any lock. Sanitizer scoping: `SIGUSR2`
signal-handler and `zio` stack-switch tests are explicitly excluded from
`-sanitize=thread` and `-sanitize=address` runs, because calling
`yieldBehind` and switching stacks from a signal handler breaks TSan's
`in_signal_handler` tracking and ASan lacks `zio` stack-switch
annotations; those tests run in plain builds while cooperative-tier
(`zl_preempt_yield_if_wanted`) and lock/queue tests run under TSan. This
sanitizer boundary and crash-report behaviour under `SIGUSR2` are
documented alongside lldb setup.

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
3 chunks. Three changed logs were each rejected at the changed
line: a resume removed, a preempt recorded by a thread that was not the
job's, and a preempt put between a `use` and its `useEnd`. Captures here
come from the spec below.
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

Sanitizer scoping: `SIGUSR2` signal-handler and `zio` stack-switch tests
run in plain builds and are explicitly excluded from `-sanitize=thread`
and `-sanitize=address` runs (switching stacks via `yieldBehind` from a
signal handler breaks TSan's `in_signal_handler` tracking, and ASan lacks
`zio` stack-switch annotations). Cooperative-tier
(`zl_preempt_yield_if_wanted`) tests and lock/queue tests continue to run
under TSan.

**Below AppKit.** The spike's phases become cases of the host tests and of
`zig build test`, in plain builds, with a preemption far more often than a
slice: the registers and vector state after a switch, a stop while away, a
signal at the edge of a stack, and a computing job on every executor while
others wake. They need chosen instructions and C jobs, which no app gives.
They check counts: no wrong answer, the job's allocations unchanged across
every preemption, nothing live at the end, and no woken job left unanswered.

**The bench.** A scenario `spin` in `bench/app` runs 4, 16 and 64 computing
jobs of a fixed count beside one that waits and answers. It is `linear`. The
short job answers while the others still compute.

**What the recordings lack.** `worker_jobs.slices` is
always zero, and `worker_slices` and `preempt_ticker` are unavailable.
This issue fills them: how often each job was preempted, and by which tier,
and how often the watcher ticked. The handler counts in the executor's slot,
and the executor adds that to the job after the switch. `workers` shows the
preemptions of each task, and those made with nothing else ready, which must
be zero. `(expect-workers :preempted N)` is a spec's bound, at zero for a job
that runs alone.

Acceptance:

- the host tests above pass in the real host on arm64;
- the two refinements are built, and a capture of one computing job alone
  shows no preemption;
- the signal tier's host tests, vector state included, pass on CI's
  `macos-15-intel` runner, and the Intel build then has both tiers.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Slices": behaviour, the check of `pc` and `yieldBehind`, Mermaid state diagram
  adding `ready, preempted`, the two tiers, the handler's four refusals
  and the second signal.
- `docs/services.adoc`, "Workers" > "What a job may do" (reference): a
  job that computes for long shares the workers in 10 ms slices when
  another job is ready, on Apple silicon and Intel alike.
- `docs/checking.adoc` (how-to): the lldb command that passes `SIGUSR1` through
  gains `SIGUSR2`, and why
  `SIGUSR2` signal-handler / `zio` stack-switch tests run in plain builds
  while cooperative-tier (`zl_preempt_yield_if_wanted`) and lock/queue
  tests run under TSan.
- Release notes: "Jobs that compute share the workers in 10 ms slices.
  The host handles `SIGUSR2`."

## Examples

Checksum (`examples/checksum/`): hash a folder of large files and run Check
Signature at the same time. The hashing jobs fill the executors, and the
lines of `codesign` keep arriving because the job that reads them is given
a slice. No code is added to Checksum for this issue. One Checksum spec
shows it, a long hash that does not hold up Check Signature, and the spec
in `tests/apps/workers/` holds the counts.

## Decisions

- **Exclude `SIGUSR2` signal-handler and `zio` stack-switch tests from TSan and ASan**:
  Calling `yieldBehind` and switching stacks from a signal handler breaks
  TSan's `in_signal_handler` tracking, and ASan lacks `zio` stack-switch
  annotations. Run signal-tier and stack-switch preemption tests in plain
  builds while running cooperative-tier (`zl_preempt_yield_if_wanted`)
  and lock/queue tests under TSan.
- **Start with 10 ms slices, 1 ms watcher ticks, and an `IO_BURST` of 8**:
  Adopt Windows' proven parameters, and adjust them only when a capture shows a
  reason.
- **Keep the watcher polling at 1 ms while any job runs**: Sleep the
  watcher when no executor has run a job for 8 ticks (`0` idle CPU),
  deferring slice-long watcher sleeping unless energy profiles show a
  need.
- **Preempt only at ticks, not synchronously on wake**: Bounding wake
  wait by the 10 ms slice keeps the fast path free of cross-thread
  interrupts on every `zl_event_set`.

## Performance

- **What can grow:** Computing jobs, woken jobs and preemptions a second. A job alone must never be preempted, and the watcher must not wake while no job runs.
- **Record:** The `spin` and `nap` spec of `tests/apps/workers`, and the scenario `spin` in `bench/app` with 4, 16 and 64 computing jobs. `bench/waits`, whose waits and stops must cost no more than before.
- **Expected cost:** About one preemption a slice for each executor, and only while another job is ready. A job's allocations are unchanged by preemption. No page turns or commands. The cooperative check is a load and a branch.
- **Look for:** A watcher that ticks while every job is parked. Signals sent again every tick to a job that stays in host code. A preemption with nothing ready to run.
- **Queries:** `growth`, `workers` (preemptions of each task), `resources` (`wakeups`), `transitions` (`sliceDue`, `preempt`, `resume`) and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] The cause of the failed signal frames is found and removed, or no job is parked with a kernel's frame on its stack. 120 runs of `stops`, with this plan's signals added, end without SIGILL.
- [ ] The pool starts no more executors than preemption needs. It starts `2 * limit + 2` today, because a woken job that computes keeps its executor, and the rest leave room for others that wake. With preemption no job keeps one past its slice, so `limit + 1` may be enough. `WorkerSchedule.executors` and the model's rule for the last executor change together, and `threads_os` shows the saving.
- [ ] `host/zig/build.zig.zon` retains the pinned `lukewilliamboswell/zio` `main` commit `c1c5371a019260a585064ac2c143aaeb080caef4` (with `yieldBehind` merged at `de166562`), `host/zig/build.zig` keeps `bundle_compiler_rt = false`, `strip = true`, `link_libc = true`, and `ReleaseSafe`, and every coroutine stack is committed whole at 64 MiB.
- [ ] `host/zig/src/preempt.zig` has the cooperative `want` tier (at `roc_alloc`, `roc_realloc` and the return of a hosted function) and the `SIGUSR2` tier (four handler checks, second-signal register restore on cross-thread resume, `IO_BURST = 8`, idle-executor skip), and uses `isRoc` of `stop.zig`.
- [ ] The signal tier's host tests, vector state included, pass on `macos-15` and on `macos-15-intel`, and both builds have both tiers. The work can land with the Intel run open. This file and its row stay until it has passed.
- [ ] `host/interfaces.json` adds `_mach_wait_until` and `_mach_timebase_info` with `xnu` provenance.
- [ ] `models/worker_pool.qnt` (with `Preempted(how)`, `sliceDue`, `preempt`, `resume`, all 8 invariants, and 8 witnesses) passes `quint test` and `quint run --mbt`; `host/tests/WorkerPoolModelTests.swift` runs `SIGUSR2` signal-handler and `zio` stack-switch tests in plain builds (excluded from `-sanitize=thread` and `-sanitize=address`) while cooperative-tier (`zl_preempt_yield_if_wanted`) and lock/queue tests pass under TSan; `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/`.
- [ ] The recordings count each job's preemptions and the watcher's ticks, and `workers` shows none with nothing else ready.
- [ ] The `spin` scenario of `bench/app`, all real-host preemption tests, `examples/checksum/` Check Signature spec, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`, "Preemption" (the three
  candidates, the hard cases, the zio patch and "What failed, and what was not reached"), and "The strongest
  reason against" for the starvation.
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
  yields" (lines 25-43); `host/crates/host-scheduler/src/scheduler.rs:66`
  (`DEFAULT_SLICE_QUANTUM`); `host/src/effects/preempt.rs:65`, `:3062`;
  `models/worker_preempt.qnt`.
- `dyld(3)` and `sigaction(2)`, this system's manual pages.
