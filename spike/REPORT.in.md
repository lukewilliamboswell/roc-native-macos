# Spike: worker jobs parked on zio coroutines

Branch `spike/worker-coroutines`, base `1b4142f`; paths that begin `spike/` are on it. zio is not copied onto the branch: `spike/vendor/zio` is upstream `c0a6b587` with `spike/zio-preempt.patch` applied. `git merge-base --is-ancestor 02ce4f9 HEAD` says 02ce4f9 is already an ancestor of this base (the branch is ahead of `integration`, not behind it), so no fast-forward was needed and none was made.

Machine: Mac14,2 (Apple M2, 8 cores: 4 performance, 16 GB), macOS 26.3.1 (25D771280a), Xcode 26.3 / Swift 6.2.4 (the pin), Zig 0.17.1, Roc 0.1.0, zio v0.20.1 (c0a6b58, cloned to `spike/vendor/zio`).

## The answer

Yes. A Roc 0.1.0 worker job parks on a zio coroutine and resumes, on the same thread or another, standalone and in the real host. Standalone, 10,000 jobs wait at once at 21.3 KiB each (100,000 and 300,000 also ran; the first limit is memory). In the real host, the spike copy of `examples/workers` held 10,000 jobs waiting in a hosted call on 15 threads at about 26 KiB each, with the page's 16 ms tick under 1 ms late (p95) while they waited; all 10,000 answered. Today's design on the same app stopped at the process's 4,096 threads: 4,088 jobs answered and the other 5,912 never ran, with no error.

What it costs:

1. A Zig toolchain in the host's build, zio vendored, and 93 more libSystem symbols in the linker catalog (95 entries with the Intel spellings). 80 of the 93 come from Zig's standard library, not from zio.
2. A cooperative scheduler. A job that computes without calling the host keeps its executor thread. This is the strongest reason against, below.
3. Rules for Swift on a parked stack that only review keeps today (stage B), or a move of the waiting hosted functions and the instance loop into Zig.
4. Page-side work the worker side no longer hides: 10,000 answers arriving together stalled the main thread for 7.4 s, because the pool's per-answer work is linear in the number of instances and each answer is its own turn.

**The strongest reason against.** zio never preempts. With every executor running a CPU-bound Roc job, no parked job that was woken ran until a CPU job ended: in bench 2 all 7 probes went unanswered for the whole 500 ms window, where threads answered in 4 µs (p50). With one executor more than CPU jobs, work stealing answered in 4 µs (p50) and 91 µs (p95); pinned scheduling still starved every waiter parked on a busy executor (7 of 14), however many executors were free. In the 20 s mixed run the worst late wake was 91 ms (120 ms with 14 executors) against 28 ms on threads, and a short job's median start-to-end was 2.7 ms with 7 executors against 20 µs on threads. The Windows sibling answers this with 10 ms preemptive slices (its architecture chapter; I did not verify `preempt.rs` line by line); zio has no such thing, and I did not build one in this spike (a second spike did, standalone: "Preemption" below). The design therefore has to keep CPU-bound jobs from filling the executors that waiters wake on (a bound on CPU jobs below the executor count, or CPU jobs on threads of their own), or add preemption, which this spike does not prove.

Second, the dependency: zio is 15 months old, pre-1.0, and effectively one author's work (1,922 of 2,041 commits), on a compiler that is itself pre-1.0.

## Stage A: Roc on a coroutine, standalone

**Built.** `spike/bench/`: a Roc 0.1.0 platform (`platform/main.roc`, `platform/Host.roc`), Roc job bodies (`jobs/main.roc`, 27 kinds), and a Zig host (`host/src/core.zig`, about 1,300 lines, with `host/src/shim.c` for the `_setjmp` trampoline) that runs each job on a zio coroutine (`zio.Runtime`, work stealing or pinned, chosen at build time) or, as the baseline, on a thread of its own with a 64 MiB stack. The hosted functions that wait are a sleep, a gate (a `zio.Event`), a timer handle's wait, a socket read (zio's kqueue readiness against a loopback listener) and a bounded queue. The controller is the main thread, which is no executor, as the AppKit main thread would be.

**Commands.**

```
spike/bench/build.sh                      # bench-ws (work stealing), bench-pinned
BENCH=crawl BENCH_N=10000 spike/bench/bench-ws
BENCH=crawl BENCH_N=10000 BENCH_ENGINE=thread spike/bench/bench-ws
spike/bench/run.sh                        # every bench, five repeats, the table below
spike/bench/run.sh --smoke                # every bench once, small
```

**What mattered in the output.**

- 10,000 waiters, work stealing: `submitted=10000 waiting=10000 limit=none`, 21.3 KiB each, 48 ms to park them all, all awake 11.4 ms after the herd time (p95 of one waiter 11.2 ms), 7,158 resumed on another thread than they parked on, all 10,000 stopped 5.9 ms after cancel-all, `live_resources=0 leaked_allocs=0 fds_left=0`.
- 100,000 waiters: 21.2 KiB each (2,076 MiB), 480 ms to park, all awake in 71 ms, cancel-all 29 ms. 300,000 (one run): 6,221 MiB, 2,349 GiB of address space, all awake in 1.86 s. Nothing refused; the first limit is physical memory at about 21 KiB a waiter. I did not run it to failure.
- The baseline: `submitted=4094 refused=5906 limit=threads` at 32.6 KiB each (`kern.num_taskthreads` is 4096), all awake in 161 ms, cancel-all 212 ms, and the 16 ms heartbeat's worst gap during the herd 100 ms (190 ms at worst) against 4.8 ms for coroutines.
- Stack. A parked job had used 816 bytes of stack (5,088 in a socket read); one 16 KiB page is resident. Roc's recursion in the test (`1 + sink!(left - 1, total)`) takes 16 bytes a frame. zio commits 256 KiB (an `mprotect`, no memory) and grows by a SIGBUS/SIGSEGV handler on an alternate stack, 1.5 times at a step. 400,000 frames (6.4 MB) ran in an 8 MiB reservation. 600,000 ended the process: `Coroutine stack overflow!`, SIGABRT (exit 134); the thread baseline past 64 MiB died of SIGBUS (exit 138) with no message. Neither is recoverable. zio refuses the last growth step when 1.5 times does not fit, so about 84% of an 8 MiB reservation is reachable (6,911 KiB committed at the overflow; 52,607 KiB of 65,552 with a 64 MiB reservation). Committing the whole reservation at the start (`BENCH_COMMIT_KIB=8192`) avoids both the handler and the shortfall and cost no memory (6,272 KiB a job at 400,000 frames, against 6,285 grown by the handler).
- 10,000 reservations of 64 MiB, the size a worker thread has today: 628 GiB of address space, 32.7 KiB resident a job, no refusal.
- The stop signal on a coroutine stack. A job that never yields is reached by `pthread_kill(thread, SIGUSR1)`; the handler checks the thread's job, its stop flag, that a guarded call is running and that no host code is, then `_longjmp`s. 7 of 7 spinning jobs unwound, 73 µs median from the request, and the executors ran jobs afterwards. A `_setjmp` taken on one thread and `_longjmp`ed on another, on the coroutine's stack, works: every one of the 10,000 cancelled waiters unwound that way, most after moving thread.
- Finding the job with `BENCH_CHECK=1`: at every allocation and hosted call the thread's key and the coroutine's task-local named the same job, through 10,000 jobs and 7,503 thread changes.
- Intel: `zig build -Dtarget=x86_64-macos.15.0` builds the same code (and stage C's `libhost.a` for `x64mac`). Not run.
- Thread Sanitizer: the bench host compiles with `-Dtsan=true`; zio registers each coroutine as a TSan fiber (`src/coro/tsan.zig`) and the archive then needs 64 `__tsan_*` symbols. Roc's linker supplies no TSan runtime, so it was not linked or run. zio has no AddressSanitizer fiber annotations (none found in `src`).

## Stage B: Swift on the same stack

**Built.** `spike/swift/`: `Hazards.swift` (13 tests) under a small Zig host (`host/src/main.zig`), so the stack is zio coroutine entry (Zig) → `hz_guarded_swift` (C) → Swift → `roc_job` (Roc) → `host_sleep` (Zig) → suspend. Each test runs in a process of its own, in both scheduling modes. A thread that is no executor wakes the parked job, which makes it change thread reliably under work stealing (a timer alone almost never moved a lone job). The final link is the system's (`swiftc`), with the Roc app's object taken from `roc build --keep-temp`; nothing here is a platform linker input.

**Commands.** `spike/swift/run.sh` (builds, then runs; output kept in `spike/swift/results.txt`).

| Hazard | Pinned | Migrating (work stealing) |
|---|---|---|
| Swift → Roc → hosted → park, an object and a `defer` alive | safe: the object is released and the `defer` runs | safe: the same, after a move |
| `Thread.current`, `threadDictionary`, `pthread_self` | unchanged | all three differ after the park; anything cached is stale |
| A C `__thread` variable's address held across the park | correct | the compiler reuses the address from before the park: the code reads the other thread's slot, silently |
| An autorelease pool open across the park | one job: the object is released at the pop | the pop on the other thread releases nothing: the object leaks, silently (5 of 5 runs) |
| Two jobs on one thread, pools open across parks, popped out of order | `objc: Invalid or prematurely-freed autorelease pool`, SIGABRT | the same |
| `os_unfair_lock` held across the park | one job: fine | the unlock on the other thread ends the process (SIGKILL, exit 137) |
| `os_unfair_lock` held by a parked job, taken by another job on its thread | the process is ended (exit 137) | the same |
| A modify access to a class property open across the park (`swift_beginAccess`) | fine, also with two jobs' accesses begun and ended out of order on one thread | SIGABRT at the end of the access |
| Stopped while parked, the jump point below the Swift frame | the `defer` does not run and the object leaks | the same |
| Stopped inside Roc, the jump point above the Swift frame (the real host's shape) | the `defer` runs, the object is released | the same |
| Swift recursion 40,000 deep, and a 2 MiB C frame (stack probe), past the committed stack | fine | fine |

So: plain Swift frames, ARC and `defer` are safe either way. Thread identity, C thread-locals and open exclusive accesses are safe pinned and unsafe migrating. An autorelease pool or an unfair lock held across a park is never safe, because pinning does not stop two jobs interleaving on one thread. An unwind over a Swift frame is never safe unless the frame holds nothing, which is the rule `host/Workers.swift` already states for its hosted functions.

Should waiting hosted functions be written in Zig? Stage C parked Swift frames (`WorkerThread.main`, `run`, the hosted function) under work stealing, 10,000 at once, and nothing broke, because those frames hold no pool, lock or open access at the park. That is kept by review alone, and the failures above are silent or appear only when a job moves. Writing the waits in Zig (Roc → Zig → park) removes the hosted function's Swift frame; removing `main` and `run` from beneath Roc means moving the instance loop to Zig, which the spike did not do.

## Stage C: in the real host

**Built.**

- `host/zig/` (new): `src/zl.zig`, 12 C functions over `zio.Runtime` (`zl_start`, `zl_spawn`, `zl_cancel`, `zl_drop`, `zl_sleep`, `zl_event_new/free/set/reset/wait`, `zl_stat`, `zl_pinned`), built for each target into `libhost.a` beside the Swift objects.
- `host/Workers.swift`: with `ROC_SPIKE_CORO=1` a worker instance's loop runs on a coroutine instead of a `Thread`; its mailbox waits at a zio event; the thread's `workerKey` is cleared at each park and set again on resume; `stop()` also cancels the coroutine. `ROC_SPIKE_WAIT_MS=N` makes `open!` (a job's `Files.build!`) wait N ms: on a coroutine it parks, on a thread it blocks and polls the stop flag every 10 ms (the baseline). Swift calls the Zig functions by symbol (`@_silgen_name`); no header was added.
- `scripts/build.roc`, `host/interfaces.json`: below.
- `spike/real/app/src/main.roc`: `examples/workers` with three marked changes (the batch button sends `batch` jobs, `squares` and `late` call `Files.build!`, and `max_inflight` is raised from the engine's default of 32). No example in `examples/` was changed.

No generated file was edited: the glue and the engine facades are untouched. A new `sleep!` could not be the waiting effect, because a hosted function reaches an app only through the engine's `File` and `Builder` methods, and the engine is roc-signals' package. The spike makes an existing hosted function wait instead, which is the shape `Tcp.read!` would have.

**Commands.**

```
blueprint-0.13.0 run link-inputs -- build build/spike-link-inputs
blueprint-0.13.0 run build -- --platform --link-inputs build/spike-link-inputs
roc build spike/real/app/src/main.roc --opt=speed --output=spike/real/app/workers-spike-10000
BIN=$PWD/spike/real/app/workers-spike-10000 POOL=10000 STEPS='(choose "Lab") (click (button "Run 24 jobs")) (wait 5000) (expect-workers :running 10000 :queued 0) (await-work) (expect-workers :answered 10000 :lost 0 :running 0)' spike/real/run.sh coro 10000
EXAMPLES=workers ROC_SPIKE_CORO=1 blueprint-0.13.0 run examples
```

The toolchain: `roc-stable` is not on PATH and the installed `blueprint` is 0.16.0-rc.1, which fails on this repository's 0.13.0 platform; `blueprint-0.13.0` (also installed) fetched `roc-stable` and built everything. `blueprint run check` was not run.

**What mattered in the output.**

| Real app, jobs waiting in `open!` | Coroutines | Threads (today) |
|---|---:|---:|
| 3,000 waiting: threads in the process | 15 | 3,008 |
| 3,000 waiting: resident memory (`ps`) | 161 MiB, about 25 KiB a job | 188 MiB, about 34 KiB a job |
| 10,000 waiting: threads | 15 | 4,096, then no more |
| 10,000 waiting: resident memory | 343 MiB, about 26 KiB a job | not reached |
| 10,000: answered | 10,000, 0 lost | 4,088; 5,912 never ran (`worker jobs … still in flight after 30 s`) |
| Page tick while they wait (16 ms timer, p95 late) | 0.7 to 1.8 ms (3,000), 0.4 to 0.9 ms (10,000) | 0.7 to 1.9 ms (3,000) |
| Main thread's worst gap sending the batch | 245 ms (3,000), 1.15 s (10,000) | 248 ms (3,000) |
| Main thread's worst gap when the answers arrive | 1.7 s (3,000), 7.4 to 8.7 s (10,000) | answers arrive spread over the 10 ms polls; no single gap seen |

- Stop of a parked job: the timed job (300 ms timeout) parked in a 5,000 ms wait is stopped and answered `Timeout` (`stopped 1, timed-out 1, lost 0`, the page shows "No answer: timed out"), on coroutines and on threads. Leaving the Lab while 3,000 jobs were parked stopped all 3,000 within the second (`3000 stopped, 0 lost`), and the next batch of 3,000 ran on fresh instances.
- Stop of a running job: the same timed job with no wait (it spins) is stopped at its next allocation, as today. The real host has no path to a job that neither allocates nor calls the host; stage A shows the signal works on a coroutine stack, and stage C did not add it.
- Existing specs: all six of `examples/workers` (cancel, crash, draw, file, policies, quit) pass with `ROC_SPIKE_CORO=1`, and for cancel, crash, file and policies, run by hand, the observations are byte-identical to the thread run. The other examples' specs were not run under coroutines. (`EXAMPLES=workers blueprint run examples` ends "failed" in both modes for an unrelated reason: its run-through-`roc` check names `counter`, which the filter excluded.)
- Per-thread `WorkerContext` and the Roc heap when jobs outnumber threads: both are already per instance; only the key that finds them is per thread. The key now means "the instance running on this thread now": cleared before a park, set after a resume, in Swift at the two park sites. With 10,000 instances on 7 executors and resumes on other threads, no allocation went to the wrong heap (every job answered; a wrong heap would corrupt a list). It is a convention at each park site, not a guarantee: see the typed heap section.
- The pool is not built for thousands: `freeSlot`, `holder` and `workerReplied` scan every slot, and each answer is a main-thread turn of its own. That is where the gaps in the table come from; they are the page's cost, equal on threads when sending.

**Every change `scripts/build.roc` needed.**

1. After `swiftc`, a step `zig build -Doptimize=ReleaseFast -Dtarget=<aarch64|x86_64>-macos.15.0 --prefix <dir>/zig` in `host/zig`, the target chosen from the Swift target, and a copy of `libzl.a` into the objects directory.
2. `libtool`'s inputs take `.a` as well as `.o` (it merges an archive's members).

Needed and not done:

3. The host fingerprint must cover `host/zig/**`, the Zig version and zio's commit. Seen: after `build.zig` changed, the build said `libhost.a is current` and reused the stale archive.
4. `Blueprint.roc`'s `Expect` must name `zig`, and the build must stop on any Zig but a pinned one, as it does for Xcode. CI's setup must install it.
5. zio must be vendored or fetched by hash (`build.zig.zon`); the spike points at `spike/vendor/zio`.
6. A new linker-input release for the catalog change.

And one trap: Zig's bundled `compiler_rt` defines `_cos`, `_sin`, `_exp2`, `_log10`, `_memcpy`, `___stack_chk_fail` and more. With `bundle_compiler_rt = true` the audit reported those catalog symbols as no longer referenced: the whole host would have used Zig's in place of libSystem's. The spike sets it to `false`, which costs two symbols (`___divti3`, `_exp`).

**Reproducibility.** {{REPRO}}

**Catalog symbols the Zig objects reference that the catalog lacked** (arm64: 93; the audit then passes with 640 symbols, 642 on Intel). All are in libSystem. Each entry on the spike carries the placeholder evidence "SPIKE, unreviewed"; the evidence each would need is its public man page or its apple-oss-distributions source, as the catalog's rules ask:

- Sockets and name lookup (man 2, man 3; xnu `bsd/kern/syscalls.master`, Libinfo): `accept bind connect getsockname getsockopt setsockopt listen recv recvfrom recvmsg send sendto sendmsg sendfile shutdown socket socketpair getaddrinfo freeaddrinfo if_nametoindex`.
- Readiness and time (man 2): `kqueue kevent poll nanosleep clock_gettime clock_getres sched_yield`.
- Files (man 2; Libc): `open fcntl ioctl isatty lseek pwrite preadv pwritev readv writev fsync fdatasync ftruncate flock fstat fstatat` (`fstat$INODE64`, `fstatat$INODE64` on Intel) `fchmod fchmodat fchown fchownat faccessat futimens utimensat linkat symlinkat readlinkat renameat renameatx_np unlinkat mkdirat chdir fchdir getcwd pipe fcopyfile`.
- Processes and signals (man 2, man 3): `posix_spawn`, seven `posix_spawn_file_actions_*`, four `posix_spawnattr_*`, `wait4 waitpid kill raise sigaction sigaltstack`.
- Threads (man 3 pthread; libpthread): `pthread_create pthread_join pthread_detach pthread_self pthread_kill pthread_attr_init pthread_attr_destroy pthread_attr_setstacksize pthread_attr_setguardsize`.
- Private or compiler names, the hard ones to evidence: `___getdirentries64` (a system call wrapper with no man page; xnu `syscalls.master`), `___ulock_wait2` (xnu `bsd/sys/ulock.h`; `___ulock_wait` and `___ulock_wake` are already catalogued for Roc's run shims), `___divti3` (compiler-rt's 128-bit divide, in libSystem's libcompiler_rt), `_exp` (libm).

The host calls almost none of these. They are referenced because Zig 0.17's standard library carries its whole `std.Io` implementation into any object that touches it: a layer that uses `zio.coro` alone (`spike/coro-only`, built to compare) still needs 80 of them; the whole runtime adds 13 (`kqueue kevent recv recvfrom send sendto getsockopt pthread_join sched_yield waitpid fchownat fdatasync exp`). The archive is 432 KiB for arm64.

## The typed heap

The bench host has the design's shape: one reserved address range of 16-byte boxes (a refcount word and a token), Zig owns `roc_alloc`, `roc_realloc` and `roc_dealloc`, and a `roc_dealloc` of an address in the range is the last drop of a handle. Each job owns a run of slots; a token is a generation and a slot index; a slot's atomic word holds live, retired and the count of operations in flight, and whoever moves it to "retired, no operation" closes the resource, once.

**The release fires.** After 1,413,600 handles minted across bench 6, `minted=released` and `live_resources=0`, on coroutines (both modes) and threads. After 10,000 crawl jobs each holding a socket, `live_resources=0 fds_left=0`.

**Finding the job when jobs outnumber threads.** Three ways, timed in a loop with the loop's own cost taken off: the thread's key, set at job start and after every resume, 1.0 to 1.4 ns; the coroutine itself (`Coroutine.getCurrent()`), 1.3 to 2.0 ns; zio's task-local, 1.4 to 1.7 ns. An allocate-and-free pair is 24.6 ns, so the lookup is at most 8% of it, and Roc cannot tell the difference: a box allocated and dropped is 24.2 ns by thread key and 24.6 ns by coroutine, and a list of 200,000 strings builds at 21.4 million items a second by either and on plain threads. A handle needs no lookup: `roc_dealloc` knows it by address.

**The hard orders.**

- The last reference dropped while an operation on that resource is parked. Roc drops a value at its last use, so a job that reads a token out of a box and then waits has already dropped the box unless it uses the box afterwards: in the first version of the stop bench the trace showed four handles minted and released before the job parked. Two shapes are safe and both were tested: the operation pins the slot, so a drop during it only marks the slot and the resource closes when the operation ends (1,000 of 1,000 parked jobs had their handles released from the controller's thread mid-wait, `outside_released_while_parked=1000`, then were stopped; nothing left), and the hosted function takes the box itself and holds the reference for the wait (2,000 of 2,000, none refused). A token whose box was already dropped is refused (2,000 of 2,000). The platform's present rule, "a token is read from a `Box(U64)` the caller holds for the length of the call", is kept by the engine's code, not by the host; a wait that lasts seconds should not rest on it.
- A parked job stopped. 10,000 parked jobs, each holding four timers and a list of a thousand strings: `handles_held=40000`, then `live_after_parked_stop=0`, `leaked_allocs=0`, all gone in 132 ms (13 µs a job; threads: 39 µs a job at 1,000).
- A drop on another thread than the mint. 101 of 2,000 held handles under work stealing (0 pinned), all released once.
- A token after its slot was reused. Refused 2,000 of 2,000 by generation; each job's answer was the expected 10.
- At a kind's cap (8 a job here). 100 of 100 jobs one past the cap faulted and left nothing; 100 of 100 at the cap ran.

**Own thread, or a retire stack and a reaper?** Neither was needed. With coroutines "the instance's own thread" becomes "the instance's own coroutine": the instance still runs in one place at a time, so a table only its instance touches stays correct without atomics, and stage C ran the Swift `HandleTable` unchanged that way, including the stop, where the cancelled coroutine wakes and discards its own table. The bench's atomic slot word is what lets a second thread release a parked job's handle; the Windows shape is needed only if the design wants that (a stop that does not wake the job, or a handle that changes owner). One thing did force a wait inside the release: a socket zio has registered must be closed through zio, which parks the job inside `roc_dealloc` (32 µs on average, 2.9 ms at worst, against 10 µs for a plain `close` on threads). A resource the host closes without blocking, such as a Network.framework connection's `cancel()`, has no such step.

**Stage C: who owns the typed heap and the allocator symbols.** They stayed in Swift and worked. What should move to Zig is the one thing that became fragile: "which instance is running here". In stage C, Swift clears and sets the thread's key at each park site by hand; a park site that forgot would send the next allocation to another instance's heap, with no error. The scheduler should set it, in one place, on every switch in, and Swift's `roc_alloc` should ask it. The allocator symbols and the tables can stay in Swift. The page's table is unaffected either way: the page runs on the main thread, which is no executor, never parks and never has the key set, so `WorkerContext.current` is still nil there and `roc_dealloc` still routes to `fileHandles`. Moving the symbols to Zig would only add a call back into Swift for the page's range.

## Benches

`spike/bench/run.sh` runs them all (`--smoke` once each, small); each is one scenario under `spike/bench/host/src/scenarios/`, parameters from the environment (documented at the head of each file), one `result` line a run; `spike/bench/results/table.py` writes the table. Every job body is Roc except two in bench 5 (the lookups and the allocator symbols alone, where Roc would add only its own cost). Every bench has the baseline beside it: `thread`, one thread a job with a 64 MiB stack and a waiter that blocks it. All of these are standalone; stage C's numbers are in its own table above. The benches report and do not gate.

Bench 3 (the main thread's heartbeat) is the `tick_` keys of every line: a 16 ms tick on a thread of its own. Its timer is 3 to 4 ms late even when idle in this environment (`tick_idle_p95_us`), so read the tick figures against that floor.

<!-- bench-table:begin -->
<!-- bench-table:end -->

Reading notes. `herd_tick_worst_us` at 4,094 threads is 100 ms; at 10,000 coroutines 4.8 ms. Ping-pong between two jobs is 69 ns a switch under work stealing (the partner moves to the waker's thread) and about 2 µs pinned or on threads (a wake across threads each time). A short job starts and ends 873,000 times a second on a warm stack pool against 19,000 on a thread of its own. In bench 7 `footprint_delta_mib` stays at about 250 MiB after 10,000 jobs end: zio's pool keeps the stacks, with a retain target that decays as demand falls (`stack_pool.zig`); how long it holds them was not measured. Bench 10: the job parks when the page's queue of 64 is full (`queue_deepest=64`), and memory grows by 624 KiB. The socket rows: 7,000 sockets waited with the open-file limit raised; with the 256 a launched app starts with (`launchctl limit maxfiles`: 256 soft, unlimited hard), 122 jobs waited and the rest failed with `ProcessFdQuotaExceeded` (this bench spends two descriptors a connection, having both ends). Raising it is one `setrlimit(RLIMIT_NOFILE)` at start, up to `kern.maxfilesperproc` (61,440 here), with no privilege. Past 16,384 loopback connections the bench runs out of ephemeral ports (`AddressUnavailable`), which is the bench's own limit.

**Not done.** Bench 11 (crossing: answers of 1 KiB to 16 MiB from job to page, a handle moved page to job and back) is a stub that says what it would measure; it needs the page's side and belongs in the real host. Bench 3's stage C form (real page turn latency) is only the tick lines of stage C. Benches 1, 2 and 4 to 12 did not run in the real host. The final run of the mixed thread config overlapped a compile; its median of five is not affected.

## Trace validation

{{QUINT}}

## Also asked

**Which zio layer.** The whole `zio.Runtime`, used only to park: executors, timers, `Event`, cancellation, work stealing and the stack pool are what the host would otherwise write (the piece the Windows host has as its scheduler). `zio.coro` alone saves 13 catalog symbols of 93 and leaves all of that to write. For the network, do not use zio's sockets: zio has no TLS, Zig's own TLS client reads root certificates from two keychain files (`std/crypto/Certificate/Bundle/macos.zig`) and knows nothing of the system's trust settings, revocation or a user's added roots. Network.framework composes with coroutines as the drafts plan it: the hosted function starts the receive and parks at an event, and the completion handler, on its dispatch queue, sets the event. Setting an event from a thread that is no executor is exactly how stage C's main thread wakes an instance. Then the system keeps TLS and trust, the open-file question is Network.framework's, and no release has to park.

**Stop.** A parked job: `requestCancel` makes its wait return, the hosted function sees the stop flag and `_longjmp`s to the guard, the heap is discarded and the ledger released (bench 7, and stage C's timed job). A job that never yields: the signal and `_longjmp`, which works on a coroutine stack (stage A), provided the handler refuses while host code runs; the real host does not have it today.

**Sanitizers, debuggers, crash reports.** TSan compiles and was not run (above); ASan is not annotated. `lldb` could not be driven from this session (`run` printed nothing for 60 s; I stopped the `debugserver` it left). Not tested, by reasoning only: a parked coroutine is not a thread, so `bt all`, `sample` and a crash report show only the jobs running at that instant; and a stack that grows by a fault will stop a debugger at each growth unless the stack is committed at the start. A stack overflow prints zio's message and aborts; the crash report's frame is the handler on its alternate stack.

**Intel.** The Zig layer and the bench cross-compile for `x86_64-macos`, and the audit passes for `x64mac`. Nothing was run on Intel.

**Depending on zio.** First commit 2025-09-18, v0.1.0 2025-10-05, v0.20.1 2026-11-12: a minor release every two to six weeks, 2,041 commits, MIT, no dependencies, minimum Zig 0.17.0. The host would use the runtime, the coroutine switch and stacks, the kqueue loop, `Event` and timers, behind 12 C functions; its files, sockets, DNS and process code is linked and unused. Two defects met in a day's use: the growth shortfall above, and a retained pool that holds 250 MiB after a burst. Replacing it means supplying those 12 functions: a context switch for two architectures, stacks with guards, executors with run queues and wakes across threads, timers and cancellation.

**Two alternatives.** *A switch in the glue's C header, no Zig.* `_setjmp`/`_longjmp` cannot start a stack and `swapcontext` is deprecated on macOS (the leads say arm64's `makecontext` zeroes the stack and `setcontext` makes a system call a switch; I did not verify either), so this is hand-written assembly for two architectures plus everything else zio's runtime gives: it removes the Zig toolchain and most of the 93 symbols and replaces 12 functions with a scheduler the project owns. Not built, no numbers. *A thread a waiter, with Swift concurrency.* Swift's `async` functions are stackless: they can suspend Swift's own `async` frames and nothing else. A Roc job is a synchronous call, and when it calls a hosted function Roc's frames are on the thread's stack, so the hosted function cannot `await`; it can only block its thread, and the cooperative pool's threads must not be blocked, so each waiter needs a thread of its own. That is the baseline here: 4,094 waiters and no more (4,088 in the real app, the rest lost without an error), 32.6 KiB and a 64 MiB reservation each, 161 ms to wake them all with the main thread's tick 100 ms late, 212 ms to cancel them, 19,000 job starts a second; against 10,000 and beyond at 21.3 KiB, 11 ms, 4.8 ms, 5.9 ms and 873,000.

**Leads from the workers research.** Confirmed here: the 4,096th thread is refused (4,094 job threads beside the main and heartbeat threads; `kern.num_taskthreads` 4096), matching the earlier Swift prototype's 4,089 waiters, and a thread waiter costs 32.6 KiB standalone and about 34 KiB in the real host (the prototype's 34 to 38); a launched app starts with 256 open files (`launchctl limit maxfiles`); Swift's exclusivity tracking is per thread (an access begun on one thread and ended on another aborts; interleaved accesses of two jobs on one thread do not); the stack probe (`____chkstk_darwin`) works on a coroutine stack past the committed region (a 2 MiB C frame, stage B); a `_setjmp` buffer is usable from another thread of the process (10,000 cross-thread unwinds). Not verified: that Windows resumes a fiber only on its owner thread, and the cost of arm64's `makecontext` and `setcontext`.

## What worked, what failed, what was not reached

**Worked.** Roc 0.1.0 frames parked and resumed on zio coroutines, with a timer, a gate, a socket read and a bounded queue, on the same thread and on another. 10,000 waiters standalone and in the real app; 100,000 and 300,000 standalone. Stop of a parked job, of an allocating job and (standalone) of a never-yielding job by signal. The typed heap's release at the last drop, in every hard order tried, ending at zero. The Zig layer inside `libhost.a` for both architectures, through the repository's own build and audit. The six specs of `examples/workers` on coroutines. A Quint model whose every invariant held over the logs of benches 1, 2, 6 and 7 on both engines.

**Failed, or found wanting.** Woken waiters starve behind CPU jobs that fill the executors (always when pinned and on a busy executor). The page stalls for seconds when thousands of answers arrive together. Today's host loses jobs silently past 4,096 threads. zio stops growing a stack at about 84% of its reservation. A zio-registered socket's release parks. Zig's bundled `compiler_rt` would have replaced libSystem's maths for the whole host. The host fingerprint ignored the Zig sources. A spec's `(worker-pool N)` stops at 64 and the engine's `max_inflight` at 32 by default, so thousands of jobs needed `ROC_WORKERS` and a changed app.

**Not reached.** Preemption, or any other cure for the starvation (since done, standalone: "Preemption" below). Pinned scheduling in the real host (work stealing only). The signal stop in the real host. A real `sleep!` hosted effect through the engine and the glue. Waiting hosted functions or the instance loop written in Zig. Benches in the real host, and bench 11 at all. TSan and ASan runs, a debugger session, a crash report read. Anything run on Intel. `blueprint run check`. Trace validation of the real host, and of benches 4, 9 and 10. The other examples' specs under coroutines.

## The Zig archive as a linker input

Added after the first hand-back, on the coordinator's request: the plain facts for a design in which libraries are built with Zig into the platform's linker inputs. Each was checked on `host/zig` as built here (arm64, Zig 0.17.1, zio v0.20.1).

**It compiles and archives; it links nothing.** `zig build --verbose --verbose-link` shows two steps for the library: one `zig build-lib … -Mroot=src/zl.zig … -Mzio=…/zio.zig -lc --name zl -static -fno-compiler-rt`, and one `zig ar` of the single object it makes (`zl_zcu.o`). There is no C source in `host/zig`. `-lc` (the module's `link_libc`) makes Zig's standard library call libSystem's functions by name; in a static build it links no library. `scripts/build.roc` then merges that archive with the Swift objects by `libtool -static -D`. To check that no library file is read, I ran that `zig build-lib` command alone, with empty local and global caches, inside `sandbox-exec` with reads denied for every path ending `.tbd` or `.dylib` and every path under a `.framework`, an `SDKs` directory, the Command Line Tools or Xcode: it succeeded, and the archive is byte-identical to the build's (sha256 `0edfa322…`, 432,504 bytes). The control: under the same rule, `zig build-exe` of an empty program for the same target fails with `failed to parse tbd: PermissionDenied … lib/libc/darwin/libSystem.tbd`, so the rule bites and an executable does read Zig's bundled stub where the archive does not. One thing follows for the build: `zig build` first compiles and links its own build runner, a native executable on the build machine, and that link does read the bundled stub; it is a tool and never an input, and calling `zig build-lib` directly, as the check did, avoids it.

**What the archive imports.** `nm -u` on `libzl.a`: 122 undefined symbols, all libSystem's.

- 29 are already in `host/interfaces.json` at the base commit, all under libSystem: `__error __ulock_wait __ulock_wake _NSGetExecutablePath _tlv_bootstrap abort arc4random_buf bzero close$NOCANCEL free malloc malloc_size memcpy memmove memset mmap mprotect munmap openat os_unfair_lock_lock os_unfair_lock_trylock os_unfair_lock_unlock posix_memalign pread pthread_threadid_np realloc realpath$DARWIN_EXTSN strlen write`.
- 93 are lacking. By evidence class (my classification from the standards as I know them, not checked against the catalog's existing entries one by one):
  - ISO C, 2: `exp raise`.
  - POSIX (IEEE 1003.1), 75: `accept bind chdir clock_getres clock_gettime connect faccessat fchdir fchmod fchmodat fchown fchownat fcntl fdatasync freeaddrinfo fstat fstatat fsync ftruncate futimens getaddrinfo getcwd getsockname getsockopt if_nametoindex isatty kill linkat listen lseek mkdirat nanosleep open pipe poll posix_spawn posix_spawn_file_actions_addclose posix_spawn_file_actions_adddup2 posix_spawn_file_actions_destroy posix_spawn_file_actions_init posix_spawnattr_destroy posix_spawnattr_init posix_spawnattr_setflags posix_spawnattr_setpgroup pthread_attr_destroy pthread_attr_init pthread_attr_setguardsize pthread_attr_setstacksize pthread_create pthread_detach pthread_join pthread_kill pthread_self pwrite readlinkat readv recv recvfrom recvmsg renameat sched_yield send sendmsg sendto setsockopt shutdown sigaction sigaltstack socket socketpair symlinkat unlinkat utimensat waitpid writev`. On Intel two of these are spelled `fstat$INODE64` and `fstatat$INODE64`.
  - Apple open source to be identified, 16: BSD and Darwin calls in xnu (`flock ioctl kevent kqueue preadv pwritev sendfile wait4 renameatx_np`, and the private `__getdirentries64` and `__ulock_wait2`); the Darwin `posix_spawn` extensions (`posix_spawn_file_actions_addchdir_np`, `…_addfchdir_np`, `…_addinherit_np`; xnu's libsyscall); `fcopyfile` (the copyfile project); and `__divti3`, which is LLVM's compiler-rt as libSystem ships it, so its source is LLVM's rather than an apple-oss-distributions project. I named these sources from memory and did not open the repositories.
- The host calls few of them: most are there because Zig 0.17's standard library carries its whole `std.Io` implementation into any object that uses it (the `zio.coro`-only build still needs 80 of the 93).

**What it adds to an app.** `examples/workers` built by Roc 0.1.0 against this host, and against the same Swift objects with the Zig layer replaced by twelve empty functions:

| | with the Zig layer | without | added |
|---|---:|---:|---:|
| `libhost.a`, arm64 | 3,892,184 | 3,460,848 | 431,336 bytes |
| the app, `--opt=dev` | 14,807,072 | 14,488,192 | 318,880 bytes (311 KiB) |
| the app, `--opt=size` | 3,630,448 | 3,305,952 | 324,496 bytes (317 KiB) |

The addition does not depend on the app or its optimisation, because the whole object is linked: `__TEXT` grows by 294,912 bytes. The Intel archive of the layer is 423,824 bytes; no Intel app was built. One more thing the object carries: 262,208 bytes of zero-filled thread-local storage (`__thread_bss`; I did not find which variable). Whether each thread that touches a thread-local then holds that much resident was not measured; the bench's 21 KiB a waiter is a per-job figure and says nothing about it.

## Preemption

{{PREEMPT}}

## What is in the worktree

On the branch:

- Changed repository files: `host/Workers.swift` (a marked SPIKE section and the coroutine paths, all behind `ROC_SPIKE_CORO` and `ROC_SPIKE_WAIT_MS`), `scripts/build.roc` (the Zig step), `host/interfaces.json` (95 unreviewed entries). New: `host/zig/`.
- `spike/bench/` (stage A and the benches; results in `results/`), `spike/swift/` (stage B), `spike/real/` (stage C's app, `run.sh`, logs), `spike/coro-only/` (the symbol comparison), `spike/models/` (Quint), `spike/vendor/zio/` (zio v0.20.1, with the preemption patch applied: `spike/zio-preempt.patch`), `spike/zio-fork-scratch/` (a `git clone --shared` of the maintainer's fork at `594a656` with the same patch applied, for the check that it applies and builds; delete it freely), `spike/REPORT.md`, and `spike/REPORT.in.md`, `spike/parts/` and `spike/assemble.py`, which build it.
- Build outputs that must not be committed: `build/`, `platform/targets/`, the binaries under `spike/`, `spike/models/node_modules/`.
- Bypasses, said plainly: the catalog entries carry placeholder evidence; Swift reaches the Zig layer by `@_silgen_name` instead of a header; the linker inputs used are a local candidate (`build/spike-link-inputs`), not a release; no generated file was edited.
