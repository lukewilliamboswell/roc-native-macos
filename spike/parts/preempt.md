A second, short spike after the maintainer's decision: coroutines on zio are adopted, and the starvation is to be cured by a watcher thread on a timer that interrupts an executor whose job has run past its slice. Everything here is standalone, in the bench host (`spike/bench`), on arm64; nothing was put into the real host, and nothing ran on Intel.

### The answer

**It can be made safe on arm64, and it was: a Roc job that never calls the host is taken off its thread at the end of a slice, woken waiters and other jobs run, and it resumes, on the same thread or another, and finishes with the same answer.** The way that works is the second of the three candidates: the watcher sends the executor's thread a signal, the handler checks that it interrupted Roc's own code, and yields the coroutine from inside the handler; when the job is resumed the handler returns, and the kernel's return from the signal puts back every register. One thing had to be added that I did not expect: the kernel refuses that return on any thread but the one that took the signal, so a job that moved takes a second signal on its new thread and returns through that one, with the first frame's registers copied over it.

What it needs, all found by running it:

- **A zio patch of 59 lines** (`spike/zio-preempt.patch`): a yield that queues the task behind what was woken while it ran. zio's own `yield()` does nothing at all for a preempted job (below).
- **Every coroutine stack committed whole up front**, not grown by fault. The signal frame is pushed on the job's own stack, and when it lands on memory the stack has not grown into, the kernel ends the process (exit 132, bench 14). Committing 8 MiB costs no memory until it is touched (first report, bench 9).
- **The handler's four refusals**: no job on this thread, the watcher did not ask, host code is running, or the interrupted instruction is not Roc's. The first, third and fourth each stopped a wrong yield tens of thousands of times in one run. The second only spares a job that has just started from a signal meant for the one before it, about a hundred times a run.

What it gives (medians of three runs; the table is below):

- Bench 2, every executor running a job that never yields: without preemption all 7 probes go unanswered for the whole window. With a 10 ms slice none starve, and a wake is answered within 2 ms at the median and 12.8 ms at p95; with a 1 ms slice, 0.23 ms and 1.7 ms. Threads answer in 5 µs, because the eighth core is free for them.
- Bench 12 with CPU jobs of 2 s each: unpreempted, a short job waits 0.95 s at the median and the waiters run up to 2.4 s late. With a 10 ms slice a short job waits 1.6 ms, the waiters' worst lateness is 75 ms, they wake 22 times as often, and the CPU jobs finish as many rounds as before.
- A CPU-bound job loses 0.4% of its throughput at a 10 ms slice and 1.8% at 1 ms, both within the noise between repeats. One preemption costs the job a few microseconds (1 to 9 µs by a coarse measure; 1.55 µs for the signal and 0.15 µs for the yield, measured directly).
- With no job running the watcher sleeps and costs nothing. While any job runs it ticks 1,000 times a second and uses 0.6% of one core.

### What carries over from Windows

Read first: `host/src/effects/preempt.rs` and "Stopping a job that never yields" in `docs/architecture.adoc` of roc-native-windows.

| Windows | here |
|---|---|
| A ticker thread; `want` set on the job when its slice ends | Carries over: the watcher, and `want`. |
| The depth protocol: host code raises a depth, the interrupt is refused while it is raised, and leaving host code re-checks `want` and yields there (tail delivery) | Carries over as it is: `in_host`, and the check in `roc_alloc`, `roc_realloc` and on return from a hosted call. It is the cheap first tier here. |
| The interrupted instruction must be inside the app's image (`ip_in_image`) | Carries over, and matters more here: the range is Roc's own code alone, which is `__ROC_TEXT,__text` in a dev build and the tail of `__TEXT,__text` after the host's last function in an LLVM build. |
| Tier 1: a special user APC whose routine switches fibers inside the APC; the kernel restores the whole interrupted context when the routine returns | The same shape with a signal in place of the APC. macOS has no APC. |
| Tier 3 (x64): suspend the thread, read its context, redirect it to a trampoline | Does not carry over to arm64 (the first candidate below). Mach has the same calls (`thread_suspend`, `thread_get_state`, `thread_set_state`) and the same problem at the resume. |
| Jobs stay on their owner thread | Does not hold under zio's work stealing: a preempted job is taken by whichever executor is free. Hence the second signal. It does hold in zio's pinned mode. |
| `DEFAULT_SLICE_MS = 10`, `TICKER_RETRY_MS = 1`, a refused interrupt retried a tick later, counters of every refusal | Carry over as the defaults here: slice 10 ms, tick 1 ms, retry at the next tick. |
| `IO_BURST = 8`: woken jobs run ahead of paused CPU jobs, bounded | The same intent, done in zio by queueing the preempted task behind what was woken (`yieldBehind`). No bound was built. |
| A slice ends only when another job is waiting on the same thread | Not built: the watcher preempts whether or not anything waits. It costs little (below), and a waker cannot cheaply know what an executor on another thread has queued. |
| ARM64 defaults to cooperative | Not needed here: the signal path is the arm64 path. |

### The three candidates

| candidate | arm64 | x86_64, by the same reasoning (not run) | needs from zio |
|---|---|---|---|
| **A.** Redirect the interrupted program counter to a trampoline that saves every register and calls the scheduler (Go) | **Not as it stands; not built.** Saving is easy; the return is not. After restoring every register the trampoline must still jump to the interrupted instruction, and on arm64 a jump takes its target from a register (`br xN`, or `ret` through x30). Go reserves a register that is dead at every preemption point; nothing promises one in LLVM's code or Roc's, and x16 and x17 are only dead at calls. x18 is reserved by the platform, so compiled code should leave it alone, but the same rule says programs must not use it, and I did not find out whether the kernel keeps it across an interrupt or whether Roc's dev backend avoids it; if both hold, A could jump through it. Without that, the one complete restore user code can ask for is the kernel's return from a signal, which is candidate B, and a thunk written for each preemption would need writable, executable memory, which a hardened app does not get without the JIT entitlement. | Works in principle: push the resume address below the 128-byte red zone, save and restore the vector state with XSAVE and XRSTOR, and `ret`. More assembly than B, sized by CPU feature, for no gain over B. | A yield callable from the trampoline, as B. |
| **B.** Switch away inside the handler, return from the signal after the resume | **Yes, built.** The kernel pushes the frame below the stack pointer and restores general, vector and status registers on return. On the thread that took the signal, returns in any order work. On another thread the return is refused, so the job takes a second signal there and returns through that frame with the first one's registers copied in. | The same: the kernel skips the red zone, aligns the frame and saves the vector state in it. Two things to check on an Intel Mac before trusting it: the frame is larger with AVX and AVX-512 state, and the second-signal copy assumes both frames have the same layout, which a thread that has used AVX-512 and one that has not may not share. | `yieldBehind` (the patch). Stacks committed whole (a setting). Nothing in zio's switch itself: it saves the callee-saved registers, and the signal frame holds the rest. |
| **C.** A flag the next `roc_alloc` or hosted call acts on | **Yes, built, as the first tier.** Free on the hot path (a load and a branch; bench 5 is unchanged). It never catches a job that neither allocates nor calls the host: bench 2 with the flag alone starves exactly as with no preemption. | The same. | A yield; `yieldBehind` for the same reason as B. |

### What was built

In `spike/bench/host/src/core.zig` ("preemption"), `shim.c`, `canary.S`, `scenarios/preempt.zig`, and the zio patch.

- **The watcher** is one thread. Each executor has a slot holding the job it runs and a counter bumped at every start and resume, so a job's hot path reads no clock. Every tick (a quarter of the slice, at most 1 ms) the watcher scans the slots. A job seen in the same run for a slice gets `want` set; if it is still the same run a tick later, the watcher sends the executor's thread `SIGUSR2` with `pthread_kill`. With no job on any executor for 8 ticks it sleeps on a gate, and the next job to start wakes it.
- **The handler** is installed with `SA_SIGINFO | SA_NODEFER`, an empty mask, and not on the alternate stack. It reads the interrupted program counter from the context and refuses unless a job runs on this thread, `want` is set, a guarded call is running, no host code is, and the program counter is inside Roc's code. Otherwise it marks host code as running and yields the coroutine there, inside the signal frame. `SA_NODEFER` and the empty mask are what let the thread go on to run other jobs: it owes the kernel nothing for the frame it left behind.
- **The resume.** On the same thread the handler returns and the kernel restores the context. On another thread the job stores the first frame's address, sends itself the signal, and that handler copies the first frame's saved registers over its own and returns. A job that was stopped while away unwinds from inside the handler with `_longjmp`, as from any wait.
- **`zio.yieldBehind()`** (the patch) marks the executor's tick as spent, so its loop polls timers, I/O and the tasks other threads woke before it picks again, and queues the preempted task at the back of the shared overflow queue, behind them.
- **Stacks** are committed whole for every preempted run (`BENCH_COMMIT_KIB=8192`).

### The hard cases

Each was run, with the count that shows it was exercised. `BENCH=preempt`, medians of three runs of the `coro-ws slice=10ms` column unless said; the phases preempt every 50 µs (`BENCH_STORM_US`), 200 times the real rate.

| case | what ran | what it showed |
|---|---|---|
| Interrupted inside `roc_alloc`, `roc_dealloc` or any host code | `churn`: 9 Roc jobs allocating at every step, and a signal to every executor every tick whether wanted or not (`BENCH_BLIND`) | Of 319,919 signals, 251,036 were refused because host code was running and 55,179 because the interrupted instruction was not Roc's (the instructions between Roc's call and the flag, libSystem, `_sigtramp`, a nested signal's own handler). 11,134 yielded from the handler, and 142,678 times the job yielded at the allocation itself, the first tier. Every answer right, nothing leaked. In the ordinary mode a refusal is retried a tick later (`numbers_refused`). |
| Floating-point and vector registers | `numbers`: 9 Roc jobs iterating the logistic map in `F64` and in `Dec`, a bit of each folded into a digest at every step | Each job was preempted at least 10,719 times in the least of the three runs, 99,714 times in all in the median run, and all 9 digests equal the one computed with preemption paused, in every run and every column. |
| Every register and the red zone | `canary` (`canary.S`, the one body that is not Roc): a leaf loop holding patterns in v0 to v31 (both halves), 23 general registers and the 128 bytes below the stack pointer, 103 checks an iteration | At least 10,188 preemptions a job, no check failed. The kernel pushes its frame below the red zone. On arm64 the stack pointer is 16-byte aligned at every instruction, so alignment is not at risk here; on x86_64 it is the kernel that aligns the frame. FPCR and FPSR are not in the canary. |
| A preempted job that moves thread before it resumes | Every phase, under work stealing | The first run died here: exit 133, a `brk` at `_sigtramp+76` with `roc_job` as the caller. The kernel refuses the return from a signal on a thread other than the one that took it (I did not check why against xnu's source; returns on the same thread in any order are accepted). With the second signal: 98,308 of the 99,714 preemptions of `numbers` resumed on another thread, 216,293 second-signal restores in one run, every answer right. The column "woken from another thread" forces it another way; pinned never moves. |
| A preempted job that is then stopped | `stop`: 21 spinning Roc jobs, each holding four timers and a list of 1,000 strings across the loop (84 handles live), each asked to stop when it is seen off its thread | 18 of 21 were away when asked. A job stopped while away, or preempted after it was asked, unwinds from inside the handler when it is next resumed (`_longjmp` out of the signal frame, on whichever thread that is): 20 of 21 ended that way, the rest by the stop signal of bench 7. All 21 end stopped; 0 handles and 0 allocations are left. |
| A signal during a context switch, or while the executor is idle | `switch`: 28 jobs that yield 300,000 times each and 1,000 that sleep, a signal to every executor every tick, then 300 ms with nothing running | Of 85,143 signals, 79,460 found no job on the thread and were refused: the thread's job is cleared before every switch and set after it, so a switch is never interrupted with a job named. 5,177 found host code. All 1,028 jobs finished; a signal interrupting the event loop's wait did no harm. |
| The stack at its edge | Bench 14: one signal with the stack pointer a few hundred bytes above the lowest byte the stack has grown to | With stacks grown by fault the process dies with exit 132 when the gap is 1,024 bytes or less and survives at 1,200: the kernel cannot push its frame onto memory that is not there yet, zio's growth handler is never asked, and the kernel sends SIGILL. At the same place on a stack committed whole, it works. Committed whole, the only place left is the last kilobyte of the 8 MiB, which is a stack overflow either way. |
| A job that never allocates, with the flag alone | Column "flag only" | Never preempted (`numbers_fewest_preempts=0`); bench 2 starves 7 of 7. The signal tier is what cures the starvation. |
| Between operations on handles | The small run that is logged: 4 jobs that wait on a timer, then compute for a few milliseconds, 8 times over | Preempted 241 times in one run, never between a `use` and its `use_end` (the model's check, below), every job done. |
| What the job owns across a preemption | Every preemption compares the job's allocation list, bytes and counts before the yield and after the resume | `preempt_state_changed=0`. |
| What the timer costs when nothing needs preempting | The watcher's own CPU time, read from its thread | No job running: it sleeps, 0 ticks and 0 µs a second. 200 jobs that wake every millisecond and never hold a thread for a slice: 950 ticks and 8.9 ms of CPU a second, none preempted. |

### Benches

`spike/bench/run-preempt.sh` runs them (three repeats; five for benches 4 and 5) into `results/preempt.txt` and `results/preempt-table.md`; `run.sh`'s results and table are untouched. Benches 13, 5, 4 and 14 are from the final build. Benches 2 and 12 are from the build before three late changes that do not touch their timing (the check of what a job owns, the dev build's segment, and `yieldBehind` made no cancellation point); one run of each on the final build agreed (bench 2: no probe starved, p95 13.2 ms; bench 12 with 2 s jobs: short jobs 1.7 ms at the median, waiters at worst 64 ms late). The unpreempted and thread columns were rerun in the same session, so compare within this table. I ran nothing else while a bench ran, but other work on the machine was not mine to stop, and the throughput and cost rows of bench 13 move by a few percent between repeats.

{{PREEMPT_TABLE}}

Reading notes.

- **Bench 2.** The latency under load is the wait for the next executor to be preempted. All seven jobs start together, so the watcher flags them in the same tick and their slices stay in step: the p95 is the slice plus the two ticks it takes to flag and then signal, and the median depends on where the probes fall in that cycle (1.0 to 2.1 ms in the table's three runs, 0.02 ms in others). Pinned, a woken job can only run on its own executor, so it waits for that one's slice (8.8 ms median). Threads answer in 5 µs, and so do coroutines with an eighth executor: preemption bounds the wait by the slice, it does not make it a few microseconds.
- **zio's own yield does not work for this.** With `zio.yield()`, and with a yield that always reaches the run loop, the median is 24 ms, the worst over 190 ms, and one probe in seven still starves, although the jobs are preempted five times as often. `yield()` returns without switching when the executor's own queue is empty, and through the loop the task goes back on the executor's own queue, ahead of what other threads woke. `yieldBehind` is what makes the preemption worth anything.
- **Bench 12 as it was** (CPU jobs of 20 ms) changes little: an executor comes free every few milliseconds anyway. A short job's median wait goes from 1.2 ms to 0.95, 0.75 and 0.28 ms at 10, 5 and 1 ms.
- **Bench 12 with CPU jobs of 2 s** is the case preemption is for. Unpreempted, 5,544 of 20,000 short jobs are even started and 256 are still waiting at the end; with a slice every one runs. The CPU jobs finish the same 112 rounds, so the waiters and short jobs are served from time the CPU jobs do not miss.
- **One more executor than CPU jobs, without preemption** (the earlier answer) serves short jobs in 6 µs, but 5,000 waiters share the one free executor: they wake a fifth as often as with a 10 ms slice and run up to 1.3 s late.
- **Cost to a CPU job.** 0.4% of throughput at 10 ms, 0.8% at 5 ms, 1.8% at 1 ms, with 7 jobs on 7 executors and nothing else to run; repeats differ by a percent or two, so only the 1 ms figure stands clear of the noise. `preempt_cost_ns` is the time a job loses when it is preempted every 50 µs, over the number of preemptions: 1 to 9 µs across the columns. It is the difference of two runs of seconds and no finer than a few microseconds, so the columns' differences mean nothing. Measured directly, a signal to oneself and back with a handler that refuses is 1.55 µs, and the yield through the run loop and back, with nothing else to run, is 0.15 µs. A job that has to change thread waits for that thread too (62 µs in the column where the watcher wakes it, which is a tick).
- **Cost of the watcher.** One tick is 6 to 10 µs of its own CPU (two clock reads, a sleep, and here a read of its own CPU time for the measurement): 0.6% of a core at a 1 ms tick, 3.3% at the 250 µs tick a 1 ms slice gets. It ticks whenever any job is on an executor, even jobs that run for microseconds.
- **Cost of the hooks.** The allocation path is unchanged (24.2 and 24.4 ns a pair). A park and resume is about 10 ns dearer (93 to 103 ns for a yield and back, 68 to 78 ns for a swap), the price of keeping the executor's slot.

### Trace validation

`spike/models/worker_wait.qnt` has the preempt transition. A job has a new phase, `Preempted(Slice)` or `Preempted(Signal)`, and the action `preempt(j, how, live, t)` is allowed only for a job that runs on the logging thread `t` with no operation on a handle in flight. It changes the phase and the thread and nothing else: the slots, the stop request and the gate are untouched, and `live` is the allocation count the log line carries. The invariants asked for:

- **runnable**: `invPreemptedIsReady`, a job is ready exactly when it is preempted, and a ready job has no operation in flight and may be resumed with no wake; `invNoLostWake` counts a preempted job that cannot be resumed as stuck.
- **holds no thread**: `preempt` clears the job's thread and frees it, and `resume` needs a free thread; the existing one-job-a-thread invariant covers the rest.
- **loses no state**: the handles a preempted job holds still belong to it (`invEndedLeavesNothing` counts it as an owner), and a stop requested while it is away is still delivered. The allocation count is carried, not observed twice: the log has it once, at the preempt. The second observation is in the host (`preempt_state_changed`, above).

The host logs `seq preempt <job> slice|signal <live allocations> <thread>` after it has cleared the job from the thread and before the coroutine yields, then nothing for that job until its ordinary `resume`.

What ran (`./check.sh`, which now records the preempted run itself):

- The model: typecheck clean, 46 tests passing (15 of them new for preemption: witnesses of a preempt and resume on each path, refused steps, and invariants caught on broken states), and the simulation of 5,000 runs of 80 steps found no violation of any invariant.
- The preempted run's log, `traces/preempt-coro.log`, 5,685 lines from `BENCH=preempt BENCH_CASE=small` on two executors: 2,645 preemptions (2,499 by the signal, 146 at an allocation), 10 resumed on another thread, 5 jobs stopped while preempted and resumed only to unwind, 56 timers minted and released, 32 waits on a handle. **Accepted whole by the script's own machine and by Quint** (3 chunks, 11.9 s), settled and quiescent at the end.
- Every other log again (benches 1, 2, 6 and 7, both engines): the 11 recorded ones and the hand-written preemption log through Quint whole, the two full-size handle logs through the script only. All accepted.
- Mutations, each rejected by the script and by Quint at the same line: the six of the first report, and three new ones on the hand-written log and on the real one (a resume removed, so the job goes on while preempted; a preempt logged by another thread than the job's; a preempt put between a `use` and its `use_end`).
- `check: ok` (kept in `spike/models/check-preempt.log`).

No real log was rejected, so the model found nothing wrong in the host, and the host nothing wrong in the model. Two things the model could not have found, because it does not model them, were found by running: the refused return from a signal on another thread, and the signal at the stack's edge. The first full run of `check.sh` did report two failures, both the script's own: a `grep -q` on a pipe under `pipefail` called a passing simulation failed, and the third mutation needs a `use` line, which the first preempted log did not have. The script reads from a here-string now, and the small run gained jobs that wait on a timer between stretches of computing.

### The zio patch, and the fork

`spike/zio-preempt.patch` is `git -C spike/vendor/zio diff` against `c0a6b587` (v0.20.1): 114 lines, 59 added and one changed, in `src/runtime.zig`, `src/task.zig` and `src/zio.zig`. What the fork would take is small:

- `AnyTask.YieldMode` gains `.reschedule_behind`, and `Executor.TaskCleanup` the matching arm: after the context is saved, the task is pushed on `run_queue.overflow` instead of the executor's ring.
- `zio.yieldBehind()`: set `tick_expired` on the current executor, then `yieldFrom(exec, .reschedule_behind, .no_cancel)`. It is not a cancellation point: the task did not ask to wait, so a cancel that arrives while it is queued stays pending.
- `zio.yieldThroughLoop()` is in the patch only for the comparison column of bench 2 and can be dropped.

No bound was built on how long woken tasks may run ahead of preempted ones (the Windows `IO_BURST`); zio's tick budget is what limits a batch today.

**Against the fork's head.** `git apply --check` passes on the maintainer's fork at `594a656` (branch `zig-0.17.1`), tried in a scratch clone (`git clone --shared` into `spike/zio-fork-scratch`; the fork's own directory was only read, and its uncommitted four-line change to `src/ev/loop.zig` is not in the clone). The bench host then built against that patched head with no change of its own, and `BENCH=preempt` at a 10 ms slice passed on it (`bench-forkhead`: every `_wrong` key 0, 71,236 second-signal restores, `preempt_state_changed=0`). One run is not a measurement, so no figure in the table is from the head.

What the head changes that this relies on:

- Nothing the patch touches moved: `tick_expired`, `run_queue.overflow`, `TaskCleanup`, `processCleanup`, `YieldMode` and `yieldFrom` are all there at the head, though `runtime.zig` and `task.zig` changed by 271 and 165 lines between the two commits.
- `0130f1b` "coro: let stack growth commit up to the guard page (#957)" fixes a finding of the first report (zio stopped growing a stack at about 84% of its reservation). Checked: 480,000 frames (7.68 MB of 8 MiB) abort on `c0a6b587` and pass on the head.
- `27907ac` "signal: make the Unix signal handler async-signal-safe (#946)" rewrites zio's own signal watching (`src/signal.zig`). The preempt handler is installed with `sigaction` directly and does not go through it; the two meet only if the host also asks zio to watch `SIGUSR2`.
- `594a656` (stale cancellation when re-adding a completion) and `732606d` (`debug_io` blocks the thread): the preempt path does no I/O and, with `.no_cancel`, takes no part in cancellation. Nothing relied on.
- `b0efa2b` "Io: track cancel protection as a mode next to the shield count (#923)" changed the yield's cancel handling; `.no_cancel` still exists and the patched head compiles.

### Commands

```
cd spike/bench
./build.sh                                   # bench-ws, bench-pinned
./run-preempt.sh                             # every row of the table, about 40 minutes
BENCH=preempt BENCH_SLICE_MS=10 BENCH_COMMIT_KIB=8192 BENCH_WORK_MS=5000 ./bench-ws
BENCH=wake    BENCH_SLICE_MS=10 BENCH_COMMIT_KIB=8192 ./bench-ws
BENCH=mixed   BENCH_SLICE_MS=10 BENCH_COMMIT_KIB=8192 BENCH_SPIN_MS=2000 ./bench-ws
BENCH=preempt BENCH_CASE=edge BENCH_SLICE_MS=10 BENCH_GAP=256 ./bench-ws; echo $?     # 132
cd ../models && ./check.sh                   # records and validates every log, the preempted run among them; 13 minutes
git -C spike/vendor/zio diff                 # the patch, spike/zio-preempt.patch
```

Settings: `BENCH_SLICE_MS` (or `BENCH_SLICE_US`) turns preemption on; `BENCH_TICK_US`; `BENCH_PREEMPT=1` is the flag alone; `BENCH_PREEMPT_YIELD` picks the yield (3 `yieldBehind`, 1 through the loop, 0 zio's own, 2 parked and woken by the watcher, which forces a thread change); `BENCH_BLIND=1` signals every executor every tick.

### What failed, and what was not reached

**Failed on the way, and how it was settled.**

- Returning from the signal frame on another thread: the process died (exit 133). Settled with the second signal. This is now the common path under work stealing, not a corner: `yieldBehind` queues the task where any executor takes it, so nearly every preemption changes thread.
- A signal while the stack pointer is within about a kilobyte of memory a fault-grown stack has not reached: the process dies (exit 132). Settled by committing stacks whole; not solved for stacks that grow.
- zio's `yield()` and a yield through the loop: preempted jobs came straight back and a probe still starved. Settled with the patch.
- The first `stop` phase held no handles: Roc drops a value at its last use, so the job had to read each timer and string after the loop. A bench mistake, fixed in the job.

**Found wanting, and not fixed.**

- Wake latency under full CPU load is bounded by the slice, not by microseconds: 12.8 ms at p95 with a 10 ms slice, where a thread answers in 10 µs. The watcher could preempt at the wake instead of at the tick (when a job is woken and every executor has run its job for longer than some minimum, flag the oldest at once). Not built.
- The watcher ticks 1,000 times a second whenever any job is on an executor, 0.6 to 1.2% of a core, even when every job runs for microseconds. It could sleep a whole slice while no job has been seen for more than a tick. Not built.
- The check that the interrupted instruction is Roc's rests on where the linker puts Roc's code. An LLVM build (`--opt=speed`, `--opt=size`) has it in `__TEXT,__text` after the host archive's last function, in the bench and in the real `examples/workers` binary alike (1,077 Roc procedures after the host's last symbol, by `nm`). A dev build (`--opt=dev`) has it in a segment of its own, `__ROC_TEXT,__text`, which makes the check exact. The bench finds whichever the program has (`roc_code=segment` or `after_host` in the result line), and a dev build of the same jobs passed the whole scenario once (`bench-ws-dev`: every `_wrong` key 0, 81,349 second-signal restores). Nothing in Roc promises either layout, so the host must check at startup that its entry points fall inside the range it found, and stop if not; the bench does.
- The watcher sets `want` through the job it read from the executor's slot. The bench's jobs live in one array for the whole run; a real host must keep the flag in the executor's slot, or keep the job alive while the watcher can see it.
- The handler reads the thread's job with `pthread_getspecific` and zio reads its own thread-local inside the yield. Both ran without trouble on threads that had already used them; neither was audited as safe in a signal handler beyond that.
- While Roc is inside libSystem with the host flag down (a large `memmove` from Roc's own code, for one), the signal is refused by the program counter and retried each tick: the slice stretches by the length of that call.
- Under lldb I passed the signal through with `process handle SIGUSR2 -s false -p true`; a debugger left to stop on it would stop at every preemption.

**Not reached.**

- Anything in the real host: `host/Workers.swift` and `host/zig` have no watcher, no handler and no `in_host` flag around the Swift hosted functions. Swift code interrupted mid-call is the case the flag exists for, and it was only exercised here with the Zig bench host.
- x86_64, at all: the reasoning in the table above is untested.
- FPCR and FPSR across a preemption. Thread Sanitizer. A crash report or backtrace of a job that is inside a preempt handler.
- A preempt signal landing inside zio's own stack-growth handler (it would be refused by the program counter; with stacks committed whole that handler never runs).
- Preempting at the wake, a longer watcher sleep, a bound on how long woken jobs run ahead, slices that end only when something waits.
- Energy: the watcher's wakeups were counted, not measured for power.

### If it had not been safe

No case defeated it on arm64, so this is the cost of the fallback for wherever it is not trusted (x86_64 until it is run): the flag at allocations and hosted calls, plus more executors than admitted CPU jobs.

- The flag alone preempts a job that allocates or calls the host, at the slice, for nothing (`churn_preempted_at_alloc`). A job that only computes is never preempted: bench 2 starves 7 of 7 and the `numbers` jobs are preempted 0 times.
- An extra executor answers a wake in 5 µs and serves short jobs in 6 µs, but only while CPU jobs are fewer than executors, and the host cannot know which jobs those are: a job does not say that it will compute for two seconds. With 7 such jobs on 8 executors, 5,000 waiters wake a fifth as often as with preemption and run up to 1.3 s late (bench 12, 2 s jobs).
