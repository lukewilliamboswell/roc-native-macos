---
title: Stop a worker job that never allocates or calls the host
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot", "Build the Zig worker runtime on zio into libhost.a", "Model the worker pool's placement, cancel and timeout in Quint", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/include/zl.h, host/zig/src/stop.zig (new), host/app/Boot.swift, host/workers/WorkerContext.swift, host/workers/WorkerThread.swift, host/workers/WorkPool.swift, host/abi/Runtime.swift, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueWorkers.swift, host/bridging.h, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/app/, tests/apps/workers/, examples/mandelbrot/, docs/architecture-services.adoc, docs/services.adoc]
---

Once this lands, `timeout: Ms(n)` and `on_cancel: Stop` end any job within
about 20 ms, whatever its code is doing. Today the stop flag is read only
when the job allocates or calls a hosted function
(`host/workers/WorkerContext.swift`), so a loop that does neither runs on.
Its slot has already left the pool (`host/workers/WorkPool.swift`), but it
keeps a core busy and its heap allocated until the app quits, and every
later cancel or timeout of such a job adds another. Today's architecture
chapter records this as a known cost. On coroutines the cost is worse: a
job that spins holds one of the few executors every other job shares.

This issue has no author-facing API. `Worker.TaskProps` keeps its fields:

```roc
TaskProps(input, output, error) := {
	name : Str,
	run! : input => Try(output, error),
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	on_dispose : [Stop, Keep] ?? Stop,
	on_cancel : [Stop, Finish] ?? Stop,
	memory_limit : MemoryLimit ?? Unlimited,
}
```

## Host work

Windows stops such a job with a ticker thread that interrupts the worker
(roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
yields"). Here a signal sent to the executor that runs the job does it.
The spike ran this on coroutine stacks, standalone: 7 of 7 spinning jobs
unwound, and the executors ran jobs afterwards. The real host does not have it yet.

A stop takes one of three paths, by where the job is:

- Parked in a wait. The wait returns `1` ("stopped") and the hosted
  function unwinds, as "Let a worker job wait without holding a pool slot"
  describes. No signal is involved.
- Running, and it allocates or calls the host. It sees the stop flag on
  entry or return, as today.
- Running, and it does neither. This issue.

`host/zig/include/zl.h` declares the Zig helper interface (`stop.zig`):

```c
// Install the SIGUSR1 handler once at runtime startup
// (SA_SIGINFO | SA_RESTART | SA_NODEFER) with the startup-verified Roc text range.
void zl_stop_init(uint64_t roc_text_start, uint64_t roc_text_end);

// Send SIGUSR1 to the executor thread currently running `task`, if any.
// Safe to call from @MainActor; a thread migration between lookup and signal
// leaves the target executor's check returning harmlessly.
void zl_stop_signal(zl_task *task);
```

`WorkerThread.stopFlag` is migrated from non-atomic reads and writes to
atomic storage declared as plain `uint8_t *` in `host/zig/include/zl.h`
(never C11 `_Atomic uint8_t *`, which Swift's Clang importer cannot
import). C and Zig access it through `__atomic_load_n` and
`__atomic_store_n` builtins (async-signal-safe in the `SIGUSR1` handler),
and Swift accesses it through `Synchronization.Atomic<UInt8>` or inline C
atomic helpers, with explicit memory ordering (`release` on `@MainActor`
when requesting stop, `acquire` on the executor when checking stop, and
atomic load in the `SIGUSR1` handler).

`@MainActor` stores `1` into the job's atomic stop flag, calls
`zl_cancel(task)` (waking any parked wait) and `zl_stop_signal(task)`
via `pthread_kill(thread, SIGUSR1)`. One handler is installed at startup
with `sigaction`, `SA_SIGINFO | SA_RESTART | SA_NODEFER`, and no
`SA_ONSTACK` (running on the job's own 64 MiB committed-whole stack).
`host/app/Boot.swift` determines and verifies `[rocTextStart, rocTextEnd)`
at startup (dev builds place Roc code in `__ROC_TEXT,__text`; LLVM builds
place it in `__TEXT,__text` after `libhost.a`) and passes the verified
bounds to `zl_stop_init` from day one rather than deferring the PC check
to `workers/14`. The handler runs on the executor and unwinds via
`_longjmp(ctx.guard, 1)` only when all five checks hold:

1. `zl_current()` names a live worker instance on this thread;
2. that instance's atomic `stopFlag` is set;
3. a guarded call is active (`guardActive == 1`);
4. the instance is executing Roc code (`inRoc == 1`);
5. the interrupted `pc` from `ucontext_t` falls inside
   `[rocTextStart, rocTextEnd)`.

Checking `[rocTextStart, rocTextEnd)` from day one prevents `_longjmp`
from firing out of Swift epilogues, stack-canary checks, or `libSystem`
calls such as `memcpy` and `memmove` that Roc calls directly. Otherwise
the handler returns without touching any state. Because `SA_NODEFER`
leaves `SIGUSR1` unblocked and `_longjmp` does not restore signal masks,
subsequent stops on that executor still deliver. Inside the signal
handler, zero Swift, Foundation, `malloc`, lock, or `Observe.transition`
calls run; only plain/atomic loads and `_longjmp` are async-signal-safe.

A job may move between the lookup and `pthread_kill`. The signal then
lands on an executor running another job or none, the handler sees
`stopFlag == 0` or `zl_current() == NULL` and returns, and nothing is
harmed. While a stopped job has not reported its unwind, `@MainActor`
looks it up and signals again every 10 ms. Executors live as long as the
process, so `pthread_kill` never targets an exited thread.

"Executing Roc code" is an atomic word in the instance's context,
`inRoc`, managed strictly in **C/Zig trampolines** (`host/roc_swift_abi.h`
and `host/zig/`), never inside Swift wrappers (where `-O` can reorder
stores across ARC releases and stack-protector epilogues):

- The generated `roc_guarded_<symbol>` trampoline in `host/roc_swift_abi.h`
  sets `inRoc = 1` with `atomic_signal_fence(memory_order_release)`
  (emitted via `__atomic_signal_fence(__ATOMIC_RELEASE)` in
  `host/roc_swift_abi.h` so `zig translate-c` stays free of
  `<stdatomic.h>`) immediately before calling the Roc symbol, and clears
  `inRoc = 0` with `atomic_signal_fence(memory_order_acquire)` on return.
- `roc_alloc`, `roc_dealloc`, `roc_realloc`, `roc_dbg`,
  `roc_expect_failed`, and `roc_crashed` stay exported from
  `host/abi/Runtime.swift` and dispatch through its nullable BSS
  `workerHooks` table (`security/01`), so `Grants.none` binaries never
  statically reference `host/zig/` (`zl_zcu.o`). The C/Zig `inRoc`
  trampolines for those hooks sit behind `workerHooks` and are installed
  only by `roc_grant_register_workers`; because `Runtime.o` lies outside
  `[rocTextStart, rocTextEnd)`, the PC bounds check already refuses any
  `SIGUSR1` arriving during `Runtime.swift`'s hook check or return
  instruction. Each exported `roc_task_*` function (generated by
  `glue/SwiftGlue.roc` into `host/RocGlueWorkers.swift` and
  `host/roc_swift_abi.h`) and each Zig hosted function is referenced only
  by worker apps, so their C/Zig trampolines stay in `host/zig/` and
  `host/roc_swift_abi.h`. On entry, each trampoline clears `inRoc = 0`
  followed by `__atomic_signal_fence(__ATOMIC_ACQUIRE)` before invoking
  the Swift or Zig body; on exit, after the inner body returns, the
  trampoline checks the atomic `stopFlag` via `__atomic_load_n` and sets
  `inRoc = 1` preceded by `__atomic_signal_fence(__ATOMIC_RELEASE)` as
  its last act before returning to Roc. `WorkerThread.swift` remains free
  of locks and autorelease pools (`Build.park_check`).

Reading the atomic `stopFlag` in the C/Zig trampoline on the way back to
Roc closes the gap where a stop arrives during a hosted call and the job
never calls the host again.

Unwinding from the handler is safe because when `inRoc == 1` and `pc` is
inside `[rocTextStart, rocTextEnd)`, every frame between `_setjmp` and
the signal frame is Roc's (which owns only instance-heap allocations
freed on discard), with zero Swift frames, stack-canary epilogues,
`libSystem` frames, pools, locks, or exclusive accesses (`Build.beneath_roc`).
`_setjmp` and `_longjmp` across threads on coroutine stacks work
identically after migration (verified for 10,000 cross-thread unwinds in
the spike).

"Preempt a job that computes past its slice" also interrupts a job with
`inRoc == 1` and `pc` in `[rocTextStart, rocTextEnd)`, using `SIGUSR2`.
A stop requested for a currently preempted job sends no signal: it
unwinds at `_longjmp` as soon as it is resumed.

Catalog: `_pthread_kill` and `_sigaction` are already in
`host/interfaces.json` from "Build the Zig worker runtime on zio into
libhost.a". Discovering `[rocTextStart, rocTextEnd)` at startup adds
`_getsectiondata` and `__dyld_get_image_header` (with `dyld(3)` and
`apple-oss-distributions/cctools` evidence, or reads Mach-O load commands
directly from the host's own image if `getsectiondata` lacks admissible
evidence), which `workers/14` then reuses.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains the stop of
a running job. State: each job's stop flag and its depth (in Roc, or in
the host), and the signals in flight.

Actions: `stopRequest(j)`, `signal(j, t)` (the main thread sends to the
executor it looked up), `interrupt(t)` (the handler runs on executor `t`,
which by then may run `j`, another job or none), `enterHost(j)` and
`leaveHost(j)` (the boundary, with the flag read on the way back),
`resend(j)`, and `stopped(j, t, by)` with `by` a wait, a check or the
signal.

Invariants:

- `invUnwindOnlyInRoc`: `interrupt` unwinds only a job whose depth is "in
  Roc" and whose flag is set;
- `invNothingOwnedAtUnwind`: at the unwind the job holds no lock and no
  host frame;
- `invSignalElsewhereHarmless`: an `interrupt` on an executor that runs
  another job or none changes nothing;
- `invNoLostStop`: while a job's flag is set and it has not ended, a
  signal is in flight, a resend is due, or the job is on a path that reads
  the flag;
- `invOneOutcome`: a stop and a finish that race give the engine one
  result;
- `invHeapFreedOnce`.

Witness runs: `stopInRocTest`, `stopDuringHostedCallTest`,
`jobMovesBeforeSignalLandsTest`, `signalLandsOnAnotherJobTest`,
`finishRacesStopTest`, `signalAfterFinishTest`.

What the host records, through `Observe.transition("worker_pool", ...)`:
`stopRequest` and `signal` on `@MainActor`, and `stopped(j, t, by)` with
`by` (`0` = wait, `1` = check, `2` = signal) on the executor where the job
lands at its guard. The signal handler itself records nothing so it stays
async-signal-safe; an `interrupt` that returns leaves no record and the
model needs none. The stop is the crossing that is split: `stopRequest`
is posted and `stopped` is delivered. `scripts/src/Trace.roc` validates
captures under `ROC_HOST_OBSERVE=lossless` from the three specs below.

From Windows, as precedent: the depth protocol, the late interrupt
(`enterRocLowerThenRecheckAndLateApcTest`) and `invNothingOwnedAtSwitch`
of `roc-native-windows/models/worker_preempt.qnt`.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs
as cases against real executors, with jobs that are C functions (one
spins, one allocates in a loop, one sits in a hosted call), and a walk
that sends stops at random points.

roc-star. None: this issue has no Roc.

## Tests

`tests/apps/workers` holds a task whose `run!` loops without allocating,
and a spec for each way of ending it:

- cancelled: `(click (button "Cancel"))`, `(await-work)`, then
  `(expect-workers :stopped 1 :live 0)`;
- timed out: the result is `Timeout` and the same counts hold;
- stopped inside `file.contents!()` on a 64 MiB fixture: the app keeps
  running and the file's descriptor is closed.

`(await-work)` waits for stopped instances to end as well as for answers,
so a spec fails if a job is still spinning after 30 seconds.

Host tests: as many spinning jobs as executors all unwind and the
executors then run a job each; a job that allocates in a tight loop is
signalled a million times and its heap is intact when it ends; a signal
arriving with `pc` outside `[rocTextStart, rocTextEnd)` (such as inside
`memcpy`/`memmove` or a Swift epilogue) is refused without unwinding.

Sanitizer scoping: `SIGUSR1` signal-handler `_longjmp` tests are excluded
from both `-sanitize=thread` and `-sanitize=address` runs, because TSan's
`in_signal_handler` nesting count breaks when `_longjmp` unwinds out of a
signal handler and ASan lacks `zio` coroutine stack-switch annotations
(matching `host-refactor/19` and `workers/14`). Those signal-unwind tests
run in plain builds, while cooperative-stop, atomic `stopFlag`, lock, and
queue tests run under TSan and ASan.

**The bench.** A scenario `stop` in `bench/app` starts 8, 32 and 128 jobs,
half of them spinning and half waiting, and stops them all. The step is
`linear`. A second round then runs a job for each worker, which shows that
no executor was lost.

**Below AppKit.** A signal that lands at a chosen instruction, a million of
them, and a check of the instance's heap afterwards cannot come from an app.
They stay host tests with C jobs, and `zig build test` holds the handler's
own cases. No other bench is needed.

Unknown, and what settles it: whether the handler's five checks and
C/Zig `inRoc` trampolines hold up in the real host, where `roc_alloc` is
Swift. The spike's handler ran against a Zig allocator. The million-signal
test above settles it.

## Documentation

- `docs/architecture-services.adoc`, "Workers" > "Containment" (explanation):
  replace item 4 ("A stop never interrupts the host") with the three
  paths of a stop, `SIGUSR1`, the `[rocTextStart, rocTextEnd)` PC check,
  C/Zig `inRoc` trampolines with `atomic_signal_fence`, atomic `stopFlag`,
  and why `SIGUSR1` `_longjmp` tests are excluded from TSan and ASan.
- `docs/services.adoc`, "Workers" (reference): a stop takes effect within
  about 20 ms, even in a loop that never allocates.
- Release notes: "A cancelled or timed-out job now stops even when it
  never allocates. The host handles `SIGUSR1`."

## Examples

Mandelbrot (`examples/mandelbrot/`). Its bands compute into a preallocated
buffer, so their inner loop never allocates, and every pan or zoom cancels
the bands in flight. With this issue a pan at the highest detail frees its
executors within about 20 ms; without it each cancelled band would spin to
its end. The band's loop carries a comment that says it never calls the
host and that a cancel stops it all the same, which is what a reader
adapting it needs to know. The spinning, crashing and timing-out tasks of
today's tests live in `tests/apps/workers/`.

## Decisions

- **Use `SIGUSR1` for stop and `SIGUSR2` for preemption**: Reserve `SIGUSR1`
  for `zl_stop_signal` (installed with `SA_SIGINFO | SA_RESTART | SA_NODEFER`
  and no alternate stack) and `SIGUSR2` for slice preemption. External
  `SIGUSR1` arrivals are harmless because the handler checks `zl_current()`,
  atomic `stopFlag`, `guardActive`, `inRoc`, and `pc` in
  `[rocTextStart, rocTextEnd)` before unwinding.
- **Require the `[rocTextStart, rocTextEnd)` PC check in `SIGUSR1` from day one**:
  Do not defer the PC bounds check to `workers/14`; checking `pc` from
  `ucontext_t` immediately prevents `_longjmp` out of Swift epilogues,
  stack-canary checks, or `libSystem` routines (`memcpy`, `memmove`).
- **Manage `inRoc` strictly in C/Zig trampolines while preserving `Grants.none` dead-stripping**:
  Keep `roc_alloc`, `roc_dealloc`, `roc_realloc`, `roc_dbg`,
  `roc_expect_failed`, and `roc_crashed` exported from
  `host/abi/Runtime.swift` dispatching through its nullable BSS
  `workerHooks` table (`security/01`), placing their C/Zig `inRoc`
  trampolines behind `workerHooks` (installed only by
  `roc_grant_register_workers`) so `Grants.none` binaries never
  statically reference `host/zig/` (`zl_zcu.o`). `Runtime.o` lies outside
  `[rocTextStart, rocTextEnd)`, so the PC bounds check refuses any
  `SIGUSR1` arriving during `Runtime.swift`'s hook check or return
  instruction. Keep `roc_task_*` and Zig hosted trampolines in
  `host/zig/` and `host/roc_swift_abi.h`, using
  `__atomic_signal_fence(__ATOMIC_RELEASE)` / `__ATOMIC_ACQUIRE` and
  never Swift wrappers where `-O` can reorder stores across ARC releases
  or stack-protector epilogues.
- **Migrate `WorkerThread.stopFlag` to Clang-importable atomic storage**:
  Declare plain `uint8_t *` in `host/zig/include/zl.h` (never C11
  `_Atomic uint8_t *`, which Swift's Clang importer cannot import), using
  `__atomic_load_n` / `__atomic_store_n` builtins in C and Zig and
  `Synchronization.Atomic<UInt8>` or inline C atomic helpers in Swift
  with explicit memory ordering across `@MainActor`, executor
  trampolines, and the `SIGUSR1` handler.
- **Exclude `SIGUSR1` `_longjmp` tests from both `-sanitize=thread` and `-sanitize=address`**:
  TSan's `in_signal_handler` nesting count breaks on `_longjmp` out of a
  signal handler and ASan lacks `zio` coroutine stack-switch annotations
  (matching `host-refactor/19` and `workers/14`), so run `SIGUSR1`
  signal-handler `_longjmp` tests in plain builds while running
  cooperative-stop, atomic `stopFlag`, lock, and queue tests under TSan
  and ASan.

## Performance

- **What can grow:** Jobs stopped at once, spinning jobs, and cancels a second. The time to stop one job must not depend on how many others run, wait or are queued.
- **Record:** The cancel, timeout and stopped-in-a-read specs of `tests/apps/workers`. The scenario `stop` in `bench/app` with 8, 32 and 128 jobs.
- **Expected cost:** One outcome for each stopped job, and `:live 0` as a spec bound. One signal for a running job, repeated only while it has not unwound, and none once it has. The trampolines add a few atomic accesses to each allocation and hosted call, so a job's `alloc_calls` and `alloc_bytes` do not change. No page turn or command is added.
- **Look for:** The 10 ms resend timer still running after the last job unwound. The boundary stores slowing a job that allocates in a tight loop. A stopped job's heap or descriptor that is not released.
- **Queries:** `growth`, `workers`, `effects` (cancel to end of job), `transitions` (`stopRequest`, `signal`, `stopped`), `allocations` and `compare` on an allocating job.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `host/zig/src/stop.zig`, `host/zig/include/zl.h` (`zl_stop_init(roc_text_start, roc_text_end)`, `zl_stop_signal`, plain `uint8_t *` with zero C11 `_Atomic` in Clang-imported headers), `host/app/Boot.swift`, `glue/SwiftGlue.roc` (`host/RocGlueCore.swift`, `host/RocGlueWorkers.swift`, `host/roc_swift_abi.h`), and `host/abi/Runtime.swift` keep `roc_alloc`/`roc_dealloc`/`roc_realloc`/`roc_dbg`/`roc_expect_failed`/`roc_crashed` dispatching via `Runtime.swift`'s nullable BSS `workerHooks` table (preserving `Grants.none` dead-stripping of `zl_zcu.o`, with `Runtime.o` outside `[rocTextStart, rocTextEnd)`), put their C/Zig `inRoc` trampolines behind `workerHooks` and `roc_task_*` trampolines in `host/zig/` with `__atomic_signal_fence`, access `WorkerThread.stopFlag` via `__atomic_load_n`/`__atomic_store_n` and `Synchronization.Atomic<UInt8>` / inline C helpers, and pass `Build.park_check`.
- [ ] `SIGUSR1` unwinds spinning Roc jobs via `_longjmp` on coroutine stacks only when all five handler checks hold (including `pc` in `[rocTextStart, rocTextEnd)` from day one), preventing `_longjmp` out of Swift epilogues, `Runtime.o`, stack-canary checks, or `libSystem` (`memcpy`/`memmove`), and returns resources cleanly across cross-thread resumes.
- [ ] `models/worker_pool.qnt` (with `inRoc`, `signal`, `interrupt`, all 6 invariants, and 6 witnesses) passes `quint test` and `quint run --mbt`, `host/tests/WorkerPoolModelTests.swift` runs `SIGUSR1` `_longjmp` tests in plain builds (excluded from both `-sanitize=thread` and `-sanitize=address`) while running cooperative-stop, lock, and queue tests under TSan and ASan, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/`.
- [ ] The million-signal tight-allocation host test, PC-outside-Roc refusal test, all-executors spinner host test, the `stop` scenario of `bench/app`, `tests/apps/workers/` specs, and `examples/mandelbrot/` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stage A ("The stop signal on a coroutine stack"), bench 7 and "Stop".
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
  yields"; `host/src/effects/preempt.rs`; `models/worker_preempt.qnt`.
- `sigaction(2)` and `pthread_kill(2)`, this system's manual pages.
