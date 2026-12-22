---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig (new), host/zig/include/zl.h, host/zig/build.zig, host/zig/build.zig.zon, host/bridging.h, host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/workers/WorkerContext.swift, host/abi/Runtime.swift, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/workers/, tests/apps/workers/, examples/checksum/, docs/architecture-services.adoc, docs/checking.adoc, docs/services.adoc]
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

This issue has no author-facing API (`Worker.TaskProps` is unchanged).
The host boundary between Swift, Zig, and Roc stays explicit:

```c
// host/zig/include/zl.h (checked by Zig comptime and Build.defined_for_zig)
uint8_t zl_preempt_init(uint64_t roc_text_start, uint64_t roc_text_end,
                        uint64_t slice_ms, uint64_t tick_us);
void zl_preempt_yield_if_wanted(void);
uint64_t zl_preempt_stat(uint32_t which);
```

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
- A job is switched out only while `inRoc == 1`, or at the cooperative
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
spike. Its watcher preempts whether or not anything waits, which cost a
computing job 0.4% of its throughput. It has no bound on how long woken
jobs run ahead of preempted ones; zio's tick budget is what limits a
batch there. It preempts at the tick and never at a wake, so the wait
under full load is bounded by the slice. The first two are built here
and measured by the benches below.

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
hosted call (after `inRoc` is cleared and before it returns to Roc,
assuming no operation pin is held). The allocation path measured 24.2 ns
a pair without the flag and 24.4 ns with it. Alone, this tier never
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
sleeps on an event until a job starts, costing zero CPU while idle; while
any job runs it uses ~0.6% of one core.

The handler is installed with `sigaction`, `SA_SIGINFO | SA_NODEFER`, an
empty mask, and no `SA_ONSTACK`. It is strictly async-signal-safe (zero
Swift, Foundation, `malloc`, locks, or `Observe.transition` calls inside
the handler) and returns at once in four cases:

1. `zl_current() == NULL` (no job is running on this thread);
2. the executor slot's `want` is not set for the current run counter,
   sparing a job that just started from a delayed signal;
3. `inRoc == 0`, `guardActive == 0`, or an operation pin is held;
4. the interrupted `pc` from `ucontext_t` is outside
   `[rocTextStart, rocTextEnd)` (covering instructions between Roc's call
   and `inRoc = 0`, libSystem routines Roc calls directly like `memmove`,
   and another signal's handler).

A refused signal is retried at the next tick. In the spike's hardest
run, with a signal to every executor every tick, 251,036 of 319,919
signals were refused for host code and 55,179 for `pc`, and every answer
was right.

Otherwise the handler clears `inRoc` and calls `yieldBehind` from inside
the signal's frame on the job's own stack (below the 128-byte red zone).
Because `SA_NODEFER` and the empty mask leave `SIGUSR2` unblocked, the
executor runs other jobs with that frame parked on the stack.

When the job is resumed on the thread that took the signal, the handler
sets `inRoc = 1` and returns, and the kernel restores all general,
vector, and status registers. On any other thread the kernel refuses
`_sigtramp` return (exit `133`), so a job resuming on another thread
records the first `ucontext_t`/`mcontext_t` pointer, raises `SIGUSR2` on
the new thread, and the second handler copies the first frame's saved
registers over its own before returning. Under work stealing this is the
common path (98,308 of 99,714 preemptions in one run). A job stopped
while away unwinds from inside the handler via `_longjmp` to its guard
without returning to Roc.

One signal a purpose: `SIGUSR1` stops a job ("Stop a worker job that
never allocates or calls the host") and `SIGUSR2` preempts one. Both
handlers read `inRoc` in `WorkerContext`, which is managed strictly in
**C/Zig trampolines** (`host/roc_swift_abi.h` and `host/zig/`) wrapping
`roc_alloc`, `roc_dealloc`, `roc_realloc`, runtime hooks, and hosted
calls with `atomic_signal_fence(memory_order_release)` and
`atomic_signal_fence(memory_order_acquire)` (aligned with `workers/02`),
never inside Swift wrappers where `-O` can reorder stores across ARC
releases or stack-protector epilogues.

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
  process with `SIGILL` (exit `132` within 1,024 bytes of the edge in bench
  14); committed whole, signals succeed up to the 64 MiB stack guard.
- The range `[rocTextStart, rocTextEnd)` verified at startup in
  `host/app/Boot.swift` (established from day one in `workers/02` and
  reused here). A dev build puts Roc code in `__ROC_TEXT,__text`;
  an LLVM build puts it in `__TEXT,__text` after `libhost.a`'s last
  function. At startup, `zl_preempt_init` checks that the Roc entry
  point pointers fall inside the detected range and fails via `fatal`
  with `"roc host: could not find the app's code, so worker jobs cannot
  be preempted safely"` if not.
- The `want` word in the executor's slot, tagged with the run counter.

Catalog. `_pthread_kill` and `_sigaction` are already in `host/interfaces.json`.
New in `libSystem`: `_mach_wait_until` and `_mach_timebase_info` (evidence:
`apple-oss-distributions/xnu`), and `_getsectiondata` and `__dyld_get_image_header`
(`dyld(3)` and `apple-oss-distributions/cctools`, or reading Mach-O load
commands directly from the host's own code if `getsectiondata` lacks
admissible evidence).

### What is not yet known

The real host. The spike ran preemption in its Zig bench host (`roc_alloc`
was Zig). This issue verifies the `inRoc` guard around Swift's
`roc_alloc`, `roc_dealloc`, `roc_realloc`, and hosted functions in the
real host under tight allocation-plus-signal stress.

Intel (`x86_64-macos`). Nothing has run on `x86_64`. Before enabling the
signal tier on Intel, `canary` must verify whether AVX / AVX-512
lazy-state differences across threads break the second-signal `ucontext`
copy. Until an Intel Mac passes the `preempt` scenario, `x86_64` builds
run the cooperative tier alone (`want` checked at `roc_alloc`,
`roc_realloc`, and hosted call returns); `docs/services.adoc` documents
this, and the `wake` gate check for signal-tier preemption is skipped on
`x86_64`.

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

Sanitizer scoping: `SIGUSR2` signal-handler and `zio` stack-switch tests
run in plain builds and are explicitly excluded from `-sanitize=thread`
and `-sanitize=address` runs (switching stacks via `yieldBehind` from a
signal handler breaks TSan's `in_signal_handler` tracking, and ASan lacks
`zio` stack-switch annotations). Cooperative-tier
(`zl_preempt_yield_if_wanted`) tests and lock/queue tests continue to run
under TSan.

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
  "Slices": behaviour, `inRoc` and `yieldBehind`, Mermaid state diagram
  adding `ready, preempted`, the two tiers, the handler's four refusals,
  the second signal, and Intel cooperative-only fallback.
- `docs/services.adoc`, "Workers" > "What a job may do" (reference): a
  job that computes for long shares the workers in 10 ms slices when
  another job is ready (and notes Intel cooperative fallback until
  validated).
- `docs/checking.adoc` (how-to): the lldb command passing `SIGUSR1` and
  `SIGUSR2` through (`process handle SIGUSR2 -s false -p true`), and why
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
in `tests/apps/workers/` holds the measurement.

## Decisions

- **Manage `inRoc` strictly in C/Zig trampolines with `atomic_signal_fence`**:
  Keep `inRoc` transitions inside the C/Zig trampolines (`host/roc_swift_abi.h`
  and `host/zig/`) with `atomic_signal_fence(memory_order_release)` and
  `memory_order_acquire` (aligned with `workers/02`), never inside Swift
  wrappers where `-O` can reorder stores and stack-protector epilogues.
- **Exclude `SIGUSR2` signal-handler and `zio` stack-switch tests from TSan and ASan**:
  Calling `yieldBehind` and switching stacks from a signal handler breaks
  TSan's `in_signal_handler` tracking, and ASan lacks `zio` stack-switch
  annotations. Run signal-tier and stack-switch preemption tests in plain
  builds while running cooperative-tier (`zl_preempt_yield_if_wanted`)
  and lock/queue tests under TSan.
- **Start with 10 ms slices, 1 ms watcher ticks, and an `IO_BURST` of 8**:
  Adopt Windows' proven parameters (`0.4%` throughput cost, `0.6%` core
  watcher cost in the spike) and adjust only if `bench/workers/` `mixed`
  runs justify tuning.
- **Keep the watcher polling at 1 ms while any job runs**: Sleep the
  watcher when no executor has run a job for 8 ticks (`0` idle CPU),
  deferring slice-long watcher sleeping unless energy profiles show a
  need.
- **Preempt only at ticks, not synchronously on wake**: Bounding wake
  wait by the 10 ms slice keeps the fast path free of cross-thread
  interrupts on every `zl_event_set`.

## Performance

- **What can grow:** Computing jobs, woken jobs and preemptions a second. A job alone must never be preempted, and the watcher must not wake while no job runs.
- **Record:** The `spin` and `nap` spec of `tests/apps/workers`, and a scenario in `bench/app` with 1, 8 and 64 computing jobs beside short ones.
- **Expected cost:** About one preemption a slice for each executor, and only while another job is ready. A job's allocations are unchanged by preemption. No page turns or commands. The cooperative check is a load and a branch.
- **Look for:** A watcher that ticks while every job is parked. Signals sent again every tick to a job that stays in host code. A preemption with nothing ready to run.
- **Queries:** `workers`, `transitions` (`sliceDue`, `preempt`, `resume`) and `compare`. `worker_jobs.slices` is zero and `preempt_ticker` is unavailable on macOS today: fill them, so preemptions and watcher ticks are counted.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `host/zig/build.zig.zon` retains the pinned `lukewilliamboswell/zio` `main` commit `c1c5371a019260a585064ac2c143aaeb080caef4` (with `yieldBehind` merged at `de166562`), `host/zig/build.zig` keeps `bundle_compiler_rt = false`, `strip = true`, `link_libc = true`, and `ReleaseSafe`, and every coroutine stack is committed whole at 64 MiB.
- [ ] `host/zig/src/preempt.zig`, `host/zig/include/zl.h`, `host/abi/Runtime.swift`, and `glue/SwiftGlue.roc` keep `inRoc` strictly in C/Zig trampolines with `atomic_signal_fence(memory_order_release/acquire)` (aligned with `workers/02`) and implement the cooperative `want` tier (`zl_preempt_yield_if_wanted` at `roc_alloc`/`roc_realloc`/hosted return) and `SIGUSR2` signal tier (4 handler checks, `[rocTextStart, rocTextEnd)` verified at startup, second-signal register restore on cross-thread resume, `IO_BURST = 8`, idle-executor skip), while `x86_64` runs the cooperative tier until Intel `preempt` `canary` passes.
- [ ] `host/interfaces.json` adds `_mach_wait_until`, `_mach_timebase_info`, and `_getsectiondata`/`__dyld_get_image_header` (or Mach-O load-command reader, if not already added in `workers/02`) with `xnu`/`dyld`/`cctools` provenance.
- [ ] `models/worker_pool.qnt` (with `Preempted(how)`, `sliceDue`, `preempt`, `resume`, all 8 invariants, and 8 witnesses) passes `quint test` and `quint run --mbt`; `host/tests/WorkerPoolModelTests.swift` runs `SIGUSR2` signal-handler and `zio` stack-switch tests in plain builds (excluded from `-sanitize=thread` and `-sanitize=address`) while cooperative-tier (`zl_preempt_yield_if_wanted`) and lock/queue tests pass under TSan; `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/` and the `preempt` scenario.
- [ ] `bench/workers/run.sh --smoke` (`preempt` phases `numbers`, `canary`, `churn`, `switch`, `stop`, `edge`, and `wake` with zero starved probes on arm64), all real-host preemption tests, `examples/checksum/` Check Signature spec, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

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
