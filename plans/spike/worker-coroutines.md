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

**Reproducibility.** `blueprint-0.13.0 run build -- host --reproduce` builds each target's host twice, Swift and Zig, in two directories and requires identical bytes. It passed: `the x64mac host is reproducible: both builds are sha256 2ec00636…` (arm64mac is checked first, and the task goes on only when it passes; its line scrolled out of what I kept). The second Zig build there is served from Zig's cache, so separately `libzl.a` was built twice for arm64 with `host/zig/.zig-cache` removed in between: both are sha256 `0edfa322…`. Later, the `zig build-lib` command alone was run with empty local and global caches and gave the same `0edfa322…` again (see "The Zig archive as a linker input"). Not tried: another checkout path, another machine. The Zig build strips symbols; an unstripped one was not examined for embedded paths.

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
Machine and run: `machine=Mac14,2 chip=Apple_M2 macos=26.3.1(25D771280a) cores=8 performance_cores=4 memory_gib=16 repeat=5 open_files_soft=1048576 threads_per_task=4096 date=2026-12-19T05:42Z`.

Each cell is the median over the repeats, with the p95 in brackets when the repeats differ (with five repeats the p95 is the largest). `status=failed` is a run that ended without a result line.

**1 Waiting at scale** (`BENCH=crawl`)

| key | coro-ws n=1000 | coro-pinned n=1000 | thread n=1000 | coro-ws n=10000 | coro-pinned n=10000 | thread n=10000 | coro-ws n=100000 | coro-ws socket n=1000 | thread socket n=1000 | coro-ws socket n=7000 | coro-ws socket nofile=256 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| submitted | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 1,000 |
| waiting | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 122 |
| limit | none | none | none | none | none | threads | none | none | none | none | open_files |
| ramp_ms | 5.97 (6.08) | 5.69 (5.77) | 9.23 (9.83) | 48.3 (50.0) | 40.2 (44.6) | 35.8 (36.2) | 480 (496) | 52.4 (53.7) | 51.1 (53.2) | 179 (191) | 57.8 (91.9) |
| kib_per_waiter | 21.6 (21.6) | 21.0 (21.6) | 32.6 | 21.3 (21.3) | 20.7 (21.3) | 32.6 (32.6) | 21.2 | 21.9 (22.1) | 32.5 (33.1) | 21.4 (22.0) | 54.6 (59.3) |
| footprint_mib | 24.6 (24.8) | 24.5 (24.5) | 33.6 (33.6) | 211 (211) | 211 (211) | 132 (135) | 2,076 (2,076) | 25.3 (25.5) | 34.0 (34.0) | 154 (154) | 10.3 (10.5) |
| virtual_gib | 8.02 (8.15) | 8.02 (8.02) | 62.5 | 78.7 (78.7) | 78.7 (78.7) | 256 | 783 (783) | 8.18 (8.19) | 62.5 | 55.3 (55.4) | 2.64 (2.66) |
| stack_used_bytes | 816 | 816 | 0 | 816 | 816 | 0 | 816 | 5,088 | 0 | 5,088 | 5,088 |
| herd_p50_ms | 1.59 (2.23) | 1.65 (1.94) | 22.1 (22.4) | 8.38 (10.1) | 3.24 (4.06) | 48.3 (55.1) | 45.6 (63.3) | 5.5 (5.67) | 10.0 (10.2) | 41.6 (50.8) | 2.02 (3.01) |
| herd_p95_ms | 1.85 (2.6) | 1.96 (2.16) | 35.9 (44.6) | 11.2 (14.4) | 4.03 (5.41) | 141 (174) | 69.5 (82.8) | 9.63 (10.0) | 20.2 (28.2) | 68.9 (130) | 2.72 (3.26) |
| herd_all_ms | 1.9 (2.65) | 2.01 (2.24) | 41.2 (47.2) | 11.4 (14.8) | 4.2 (5.55) | 161 (188) | 70.7 (83.9) | 10.0 (10.6) | 25.5 (30.8) | 70.8 (131) | 2.88 (3.37) |
| moved_thread | 272 (514) | 0 | 0 | 7,158 (7,620) | 0 | 0 | 85,187 (85,715) | 769 (784) | 0 | 2,994 (3,807) | 89 (627) |
| cancel_all_ms | 0.607 (0.83) | 0.657 (0.945) | 41.9 (42.4) | 5.85 (6.84) | 2.05 (2.1) | 212 (224) | 29.4 (38.1) | 3.95 (4.14) | 34.4 (36.3) | 30.0 (34.0) | 1.24 (2.17) |
| stopped | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 122 |
| nofile | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 256 |
| connect_failures | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1,674 (1,692) |
| connect_error | none | none | none | none | none | none | none | none | none | none | ProcessFdQuotaExceeded |
| fds_left | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| herd_tick_worst_us | 3,988 (4,004) | 3,980 (4,025) | 15,815 (30,322) | 4,769 (6,714) | 3,987 (4,001) | 100,659 (189,765) | 4,002 (7,016) | 3,993 (4,002) | 8,350 (9,999) | 3,998 (4,380) | 3,996 (6,013) |
| live_resources | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

**2 Wake latency under load (3: the heartbeat's tick_ keys)** (`BENCH=wake`)

| key | coro-ws executors=7 | coro-ws executors=8 | coro-ws executors=14 | coro-pinned executors=14 | thread |
|---|---:|---:|---:|---:|---:|
| idle_p50_us | 12.1 (15) | 14.3 (16.3) | 15 (16.2) | 2.62 (3.12) | 9.5 (11.2) |
| idle_p95_us | 27 (27.3) | 26.2 (26.9) | 26.6 (28.5) | 5.12 (10.5) | 17.8 (20.1) |
| loaded_p50_us | 0 | 4.04 (4.54) | 5.12 (5.42) | 5.62 (6.38) | 4.12 (4.42) |
| loaded_p95_us | 0 | 91.3 (137) | 14.4 (70.4) | 4,484 (4,974) | 11.8 (24.4) |
| loaded_worst_us | 0 | 1,714 (3,774) | 555 (5,038) | 6,078 (11,669) | 2,912 (6,390) |
| probes | 7 | 8 | 14 | 14 | 7 |
| starved_probes | 7 | 0 | 0 | 7 | 0 |
| starved_wakes | 196 | 0 | 0 | 98 | 0 |
| spinners_stopped_ms | 0.75 (0.763) | 0.748 (0.761) | 0.724 (0.749) | 0.736 (0.764) | 0.719 (0.792) |
| signal_unwinds | 7 | 7 | 7 | 7 | 7 |
| loaded_tick_p95_us | 6,247 (9,080) | 3,958 (9,032) | 930 (4,628) | 7,033 (7,712) | 3,423 (3,965) |
| loaded_tick_worst_us | 10,986 (15,903) | 3,958 (9,032) | 930 (4,628) | 10,860 (11,555) | 3,423 (3,965) |
| herd_size | 10,000 | 10,000 | 10,000 | 10,000 | 1,000 |
| herd_probe_us | 10,067 (10,794) | 10,899 (15,852) | 14,697 (15,121) | 20,576 (22,566) | 10,408 (16,540) |
| herd_all_ms | 10.1 (10.8) | 10.9 (15.9) | 14.7 (15.1) | 20.6 (22.6) | 35.6 (52.4) |
| tick_idle_p95_us | 4,018 (6,801) | 4,014 (4,020) | 4,016 (4,019) | 4,004 (4,019) | 4,004 (4,006) |

**4 Park and resume** (`BENCH=park`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| yield_round_trip_ns | 95.0 (102) | 98.5 (99.9) | 488 (510) |
| yield_moved_thread | 0 (1) | 0 | 0 |
| swap_ns | 68.9 (70.5) | 2,151 (2,265) | 1,880 (1,970) |
| swaps_per_s | 14,520,791 (14,930,782) | 464,991 (482,813) | 531,775 (584,322) |
| swap_moved_thread | 1 | 0 | 0 |

**5 The allocation path** (`BENCH=alloc`)

| key | coro-ws by-thread | coro-ws by-coroutine | thread |
|---|---:|---:|---:|
| find_by_thread_ns | 1.35 (2.24) | 1.22 (2.86) | 1.02 (2.18) |
| find_coroutine_ns | 1.99 (3.45) | 1.32 (2.09) | 0 |
| find_task_local_ns | 1.69 (2.89) | 1.43 (1.96) | 0 |
| alloc_free_pair_ns | 24.6 (25.0) | 24.6 (25.5) | 27.8 (28.2) |
| realloc_ns | 6,094 (7,815) | 6,038 (7,453) | 5,197 (6,023) |
| roc_box_pair_ns | 24.2 (24.5) | 24.6 (24.7) | 23.8 (24.3) |
| roc_list_ms | 9.34 (16.6) | 9.59 (9.87) | 9.33 (9.57) |
| roc_list_items_per_s | 21,422,260 (21,536,929) | 20,865,573 (21,208,532) | 21,432,972 (21,623,569) |

**6 Typed-heap churn** (`BENCH=handles`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| mint_drop_per_s | 5,633,936 (5,909,041) | 5,685,132 (5,753,907) | 5,659,209 (5,682,791) |
| timer_close_avg_ns | 193 (210) | 189 (199) | 195 (198) |
| timer_close_worst_ns | 4,005,666 (12,808,625) | 3,070,208 (8,603,541) | 4,176,875 (7,980,334) |
| held_ok | 2,000 | 2,000 | 2,000 |
| dropped_on_other_thread | 101 (115) | 0 | 0 |
| socket_ok | 2,000 | 2,000 | 2,000 |
| socket_close_avg_us | 32.4 (54.3) | 29.0 (58.2) | 9.94 (18.7) |
| socket_close_worst_us | 2,903 (3,678) | 565 (1,121) | 145 (1,335) |
| generation_refused | 2,000 | 2,000 | 2,000 |
| generation_ok | 1 | 1 | 1 |
| early_drop_refused | 2,000 | 2,000 | 2,000 |
| box_to_host_ok | 2,000 | 2,000 | 2,000 |
| box_to_host_refused | 0 | 0 | 0 |
| cap | 8 | 8 | 8 |
| past_cap_faulted | 100 | 100 | 100 |
| at_cap_done | 100 | 100 | 100 |
| minted | 1,413,600 | 1,413,600 | 1,413,600 |
| released | 1,413,600 | 1,413,600 | 1,413,600 |
| fds_left | 0 | 0 | 0 |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**7 Stop** (`BENCH=stop`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| n | 10,000 | 10,000 | 1,000 |
| handles_held | 40,000 | 40,000 | 4,000 |
| live_after_parked_stop | 0 | 0 | 0 |
| parked_p50_us | 62,498 (64,472) | 64,862 (69,386) | 17,667 (18,834) |
| parked_p95_us | 121,155 (125,892) | 122,147 (127,275) | 36,964 (37,931) |
| parked_all_ms | 132 (136) | 131 (134) | 39.3 (40.5) |
| allocating_p50_us | 0.959 (1.38) | 1.12 (1.21) | 0.875 (1.46) |
| allocating_worst_us | 8.46 (26.8) | 5.62 (11.1) | 18.5 (23.7) |
| spinning_p50_us | 73.0 (99.3) | 63.6 (92.1) | 87.5 (115) |
| spinning_worst_us | 88.8 (207) | 95.0 (121) | 121 (190) |
| signal_unwinds | 7 | 7 | 7 |
| jobs_after_signal_ok | 1 | 1 | 1 |
| outside_released_while_parked | 1,000 | 1,000 | 1,000 |
| outside_all_ms | 10.7 (11.9) | 11.1 (11.9) | 39.7 (42.4) |
| footprint_delta_mib | 251 (266) | 255 (272) | 37.6 (38.2) |
| fds_left | 0 | 0 | 0 |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**8 Job start and end** (`BENCH=startend`)

| key | coro-ws | thread |
|---|---:|---:|
| n | 20,000 | 2,000 |
| cold_jobs_per_s | 468,990 (627,167) | 17,577 (19,611) |
| warm_jobs_per_s | 872,986 (1,025,911) | 19,000 (19,216) |
| job_body_p50_us | 0.125 (0.166) | 0.125 |

**10 Streaming and backpressure** (`BENCH=stream`)

| key | coro-ws | thread |
|---|---:|---:|
| updates_per_s | 63,999 (63,999) | 63,999 (63,999) |
| queue_bound | 64 | 64 |
| queue_deepest | 64 | 64 |
| sender_parks | 49,353 (49,749) | 24,565 (26,288) |
| footprint_growth_kib | 624 (688) | 272 (288) |

**11 Crossing (stub)** (`BENCH=crossing`)

| key | stub |
|---|---:|
| status | stub |

**12 Mixed** (`BENCH=mixed`)

| key | coro-ws executors=7 | coro-ws executors=14 | thread |
|---|---:|---:|---:|
| seconds | 20 | 20 | 20 |
| waiters | 5,000 | 5,000 | 2,000 |
| waiter_wakes | 1,568,110 (1,602,322) | 1,765,900 (1,776,484) | 750,536 (753,910) |
| waiter_worst_late_ms | 91.1 (113) | 120 (136) | 27.7 (44.7) |
| cpu_jobs_done | 5,593 (5,632) | 5,804 (5,837) | 5,422 (12,580) |
| short_jobs | 20,000 (20,000) | 20,000 (20,000) | 19,984 (20,000) |
| short_unfinished | 1 (9) | 1 | 0 (1) |
| short_p50_us | 2,665 (2,706) | 11.3 (21.2) | 20.0 (21.8) |
| short_p95_us | 10,011 (10,528) | 2,018 (2,192) | 1,184 (1,868) |
| short_worst_ms | 56.5 (74.8) | 12.4 (17.9) | 10.6 (17.9) |
| footprint_growth_mib | 0.469 (1.19) | 0.563 (0.766) | 0.203 (0.219) |
| mixed_tick_p95_us | 6,007 (6,322) | 5,177 (5,323) | 5,818 (5,899) |
| mixed_tick_worst_us | 11,613 (18,266) | 10,369 (13,432) | 10,861 (13,006) |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**9 Stack** (`BENCH=stack`)

| key | coro-ws depth=1000 | thread depth=1000 | coro-ws depth=100000 | thread depth=100000 | coro-ws depth=400000 | thread depth=400000 | coro-ws depth=600000 (past 8 MiB) | thread depth=5000000 (past 64 MiB) | coro-ws 10000 x 64 MiB reserved |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| n | 20 | 20 | 20 | 20 | 20 | 20 |  |  | 10,000 |
| parked | 1 | 1 | 1 | 1 | 1 | 1 |  |  | 1 |
| reserve_kib | 8,192 | 65,536 | 8,192 | 65,536 | 8,192 | 65,536 |  |  | 65,536 |
| stack_used_bytes | 16,464 | 0 | 1,600,464 | 0 | 6,400,464 | 0 |  |  | 624 |
| bytes_per_frame | 16.5 | 0 | 16.0 | 0 | 16.0 | 0 |  |  | 62.4 |
| stack_committed_kib | 255 | 0 | 2,047 | 0 | 6,911 | 0 |  |  | 255 |
| kib_per_job | 56.0 (56.8) | 48.0 | 1,597 (1,597) | 1,597 (1,597) | 6,285 (6,288) | 6,285 (6,285) |  |  | 32.7 (32.7) |
| virtual_gib | 0.502 (0.627) | 1.25 | 0.502 (0.502) | 1.25 | 0.502 (0.509) | 1.25 |  |  | 628 (628) |
| status |  |  |  |  |  |  | failed | failed |  |
| exit |  |  |  |  |  |  | 134 | 138 |  |
| said |  |  |  |  |  |  | Coroutine_stack_overflow! |  |  |
<!-- bench-table:end -->

Reading notes. `herd_tick_worst_us` at 4,094 threads is 100 ms; at 10,000 coroutines 4.8 ms. Ping-pong between two jobs is 69 ns a switch under work stealing (the partner moves to the waker's thread) and about 2 µs pinned or on threads (a wake across threads each time). A short job starts and ends 873,000 times a second on a warm stack pool against 19,000 on a thread of its own. In bench 7 `footprint_delta_mib` stays at about 250 MiB after 10,000 jobs end: zio's pool keeps the stacks, with a retain target that decays as demand falls (`stack_pool.zig`); how long it holds them was not measured. Bench 10: the job parks when the page's queue of 64 is full (`queue_deepest=64`), and memory grows by 624 KiB. The socket rows: 7,000 sockets waited with the open-file limit raised; with the 256 a launched app starts with (`launchctl limit maxfiles`: 256 soft, unlimited hard), 122 jobs waited and the rest failed with `ProcessFdQuotaExceeded` (this bench spends two descriptors a connection, having both ends). Raising it is one `setrlimit(RLIMIT_NOFILE)` at start, up to `kern.maxfilesperproc` (61,440 here), with no privilege. Past 16,384 loopback connections the bench runs out of ephemeral ports (`AddressUnavailable`), which is the bench's own limit.

**Not done.** Bench 11 (crossing: answers of 1 KiB to 16 MiB from job to page, a handle moved page to job and back) is a stub that says what it would measure; it needs the page's side and belongs in the real host. Bench 3's stage C form (real page turn latency) is only the tick lines of stage C. Benches 1, 2 and 4 to 12 did not run in the real host. The final run of the mixed thread config overlapped a compile; its median of five is not affected.

## Trace validation

Done by a second agent inside this worktree (`spike/models/`); I read its `check.sh` and the output of its last full run, and checked the files it names. What follows is its result, with what I confirmed myself marked.

**Setup.** `npm install @informalsystems/quint@0.35.0` in `spike/models` (`quint --version` prints `0.35.0`; 42 MB of `node_modules`, ignored by a `.gitignore` there). No JVM was needed for `typecheck`, `test` or `run`; `quint verify` was not used. Quint's simulator runs a native evaluator it keeps in `~/.quint`, outside the worktree: it was already on this machine, so nothing was fetched, but on a clean machine Quint downloads it on first use.

**The trace.** With `BENCH_TRACE=<file>` the bench host records one line a transition, `seq action job cause arg thread`: `submit admit park wake resume mint use use_end refuse drop release stop_requested stopped faulted finished`. A record is one atomic add and a store into memory reserved up front, written to the file at exit, so nothing is dropped under load unless the reservation (8 million records) runs out, which it reports. The agent added three actions (`use`, `use_end`, `refuse`), the allocation count on `finished`, and wake lines in `scenarios/wake.zig`, then rebuilt `bench-ws` and `bench-pinned`; the trace points are a flag check when tracing is off. The bench table above was measured before that rebuild.

**The model.** `spike/models/worker_wait.qnt` (1,063 lines): each job's phase (idle, submitted, running, parked with its cause, ending, finished), thread, outcome and stop request; each slot free, live or dropped with its generation; which job each busy thread runs. One action a log line. Invariants, all in `allInvariants`: a parked job holds no thread (`invParkedHoldsNoThread`); a thread runs one job and a job is on one thread (`invOneThreadOneJob`); a resource is released once (`invReleasedOnce`); no use after release (`invNoUseAfterRelease`); a finished job leaves no handle and no allocation (`invEndedLeavesNothing`); no lost wake (`invNoLostWake`); one outcome a job (`invOneOutcome`).

**The check** (`spike/models/check.sh`, 12 min 11 s, `check: ok`; I read its output):

- `quint typecheck`: ok. `quint test`: 31 passing: 10 witness runs (among them wake before park, a parked job stopped, the last drop while the operation is parked), 13 runs that must be refused, 8 in which a deliberately broken action reaches a state an invariant rejects. `quint run --invariant=allInvariants --max-samples=5000 --max-steps=80`: no violation found.
- The logs, each validated twice: by the converter's own state machine (`trace_to_run.py`), and by `quint test` on the `run` the converter writes, `.then()` by `.then()`, with every invariant checked after every step.

| Log (benches 1, 2, 6, 7; 200 jobs unless said) | Lines | Converter | Quint |
|---|---:|---|---|
| crawl, coroutines / threads | 2,400 / 2,400 | accepted | whole log, 12.4 s / 12.2 s |
| crawl with sockets, coroutines / threads | 6,000 / 5,200 | accepted | whole log, 59.7 s / 54.3 s |
| wake, work stealing / pinned / threads | 1,367 each | accepted | whole log, 6.0 / 6.2 / 7.7 s |
| stop, coroutines / threads | 8,491 / 8,491 | accepted | whole log, 231 s / 219 s |
| handles, 40 jobs, 20 rounds, coroutines / threads | 4,841 / 4,761 | accepted | whole log, 24.0 s / 21.1 s |
| handles, 200 jobs, 2,000 rounds, coroutines / threads | 58,521 / 58,121 | accepted | not in this run |

  The agent reports that Quint validated the two full-size handles logs whole in an earlier manual run (46 of 46 and 45 of 45 chunks, about 320 s each); those logs were not kept and I did not see that run. `QUINT_FULL=1 check.sh` is the path for it and was not run.

- Teeth: six logs with one line changed (a wake removed, a release repeated, a step logged by another thread, a stop request removed, a use after the release, a job finishing with 3 allocations) were each rejected by the converter and by Quint at the same line.

**Rejected traces.** None of the real logs was rejected, on coroutines or on threads, so there is no case where code or model had to be judged wrong, and no rule was loosened to make a log pass (one was tightened: a job's own drop needs no operation in flight). The agent found the missing trace points by reading the code before it produced a log, so there is no before-and-after rejection for those. The hard orders do occur in the validated logs: in each stop log, 800 drops from outside the job, 200 of them with the operation in flight and released later after `use_end`; 400 stops of parked jobs; in the socket crawl, 200 parks for a close after the stop was requested; and all 5,504 `finished` lines carry zero allocations left.

**What this does not show.**

- A wake before its park never happened in any log (0 in all three wake logs); the sticky gate is exercised by the model's tests only.
- Sleep, timer, socket, close, connect and queue waits log no wake, so "no lost wake" is checked for gates, swaps and stops only.
- Allocations are a count at the end, not a trace.
- Lines are in the order the threads logged them, not a linearization. A use logged just after a racing drop from outside would be rejected though the host was right; it did not occur.
- Benches 4, 9 and 10 have wakes with no trace point (`park.zig`, `stack.zig`, `stream.zig`) and were not validated.
- The model is of the bench host. The real host's worker (`host/Workers.swift` with `host/zig/src/zl.zig`) logs nothing and was not validated; whether its existing observation path could carry these lines without dropping any under load was not looked at.

**Limits of `.then()`.** A flat chain passes at 60 steps and fails at 100 (the native evaluator's JSON reader: `recursion limit exceeded`; from about 2,000 Node's own stack). The converter writes a balanced tree of 16-step runs instead, which had no depth limit up to 32,000 steps. Memory is the real limit: one `quint test` keeps every state, about 5 KB a job or slot record a step (2,400 steps of 200 records: 2.5 GB; 2,000 steps of 1,000 records: out of memory), so a log is cut into chunks of 100 to 2,000 steps joined at seam states, and a corrupted seam is rejected at either end. Rate: about 200 steps a second with 200 jobs and no slots, about 35 with 800 slots. A Quint crash is reported as no verdict, never as a pass.

**Trace overhead on bench 1** (`BENCH=crawl BENCH_N=10000 BENCH_HOLD_MS=1000`, five runs each way, alternated, on a machine with a load average near 5): time to park all 10,000, 48.5 ms without and 48.5 ms with; all awake, 4.28 ms and 4.97 ms; cancel-all, 3.38 ms and 3.97 ms; memory a waiter, 20.69 KiB and 20.74 KiB. The trace of one run is 120,000 lines, 4.3 MB.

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

Machine and run: `machine=Mac14,2 chip=Apple_M2 macos=26.3.1(25D771280a) cores=8 performance_cores=4 memory_gib=16 repeat=3 date=2026-12-19T08:37Z`.

Each cell is the median over the repeats, with the p95 in brackets when the repeats differ (with five repeats the p95 is the largest). `status=failed` is a run that ended without a result line.

**2 Wake latency under load (3: the heartbeat's tick_ keys)** (`BENCH=wake`)

| key | coro-ws unpreempted | coro-ws executors=8 unpreempted | coro-ws slice=10ms | coro-ws slice=5ms | coro-ws slice=1ms | coro-pinned slice=10ms | coro-ws slice=10ms flag only | coro-ws slice=10ms zio's yield | coro-ws slice=10ms yield through loop | thread |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| idle_p50_us | 4.29 (4.83) | 3.75 (3.79) | 3.88 (3.96) | 3.88 (4.12) | 4.25 (9.38) | 2.92 (3.25) | 9.62 (14.9) | 13.3 (15.3) | 9.71 (12.6) | 10.2 (10.3) |
| idle_p95_us | 22.3 (24.2) | 19.5 (20.6) | 21.3 (23.0) | 19.1 (22.2) | 7.62 (19.2) | 6.83 (15.7) | 20.9 (25.1) | 24.6 (26.3) | 21.6 (24.1) | 18.4 (19.9) |
| loaded_p50_us | 0 | 4.79 (5.33) | 1,897 (2,120) | 1,585 (1,884) | 229 (238) | 8,756 (10,280) | 0 | 24,151 (24,608) | 24,601 (24,753) | 4.54 (4.62) |
| loaded_p95_us | 0 | 6.38 (87.6) | 12,766 (13,828) | 8,144 (8,317) | 1,712 (4,090) | 18,083 (22,079) | 0 | 35,994 (37,245) | 37,027 (37,067) | 9.88 (12.9) |
| loaded_worst_us | 0 | 166 (6,936) | 19,007 (26,032) | 18,606 (18,813) | 8,974 (10,310) | 33,161 (33,659) | 0 | 208,986 (241,867) | 193,973 (234,209) | 33.5 (123) |
| probes | 7 | 8 | 7 | 7 | 7 | 7 | 7 | 7 | 7 | 7 |
| starved_probes | 7 | 0 | 0 | 0 | 0 | 0 | 7 | 1 | 1 | 0 |
| starved_wakes | 196 | 0 | 0 | 0 | 0 | 0 | 196 | 28 | 28 | 0 |
| spinners_stopped_ms | 0.704 (0.705) | 0.698 (0.71) | 0.685 (0.694) | 0.687 (1.5) | 0.677 (1) | 0.694 (0.733) | 0.748 (1.35) | 0.698 (0.702) | 0.69 (0.697) | 0.765 (0.769) |
| signal_unwinds | 7 | 7 | 7 | 7 (7) | 6 (7) | 6 (7) | 7 | 6 (7) | 7 (7) | 7 |
| loaded_tick_p95_us | 7,125 (8,193) | 4,499 (6,743) | 8,152 (9,333) | 8,178 (8,879) | 6,217 (9,942) | 8,116 (8,340) | 3,952 (7,506) | 3,905 (3,983) | 3,843 (3,899) | 3,775 (3,920) |
| loaded_tick_worst_us | 10,439 (10,878) | 4,499 (6,743) | 9,894 (10,647) | 10,706 (10,921) | 6,217 (9,942) | 11,360 (11,543) | 10,382 (16,753) | 8,153 (9,100) | 5,295 (7,733) | 3,775 (3,920) |
| herd_size | 10,000 | 10,000 | 10,000 | 10,000 | 10,000 | 10,000 | 10,000 | 10,000 | 10,000 | 1,000 |
| herd_probe_us | 10,713 (11,906) | 12,376 (14,608) | 13,339 (13,970) | 14,999 (17,225) | 15,042 (15,924) | 20,497 (22,897) | 15,039 (15,872) | 15,446 (18,174) | 15,112 (15,186) | 13,350 (17,090) |
| herd_all_ms | 10.7 (11.9) | 12.4 (14.6) | 13.3 (14.0) | 15.0 (17.2) | 15.1 (15.9) | 20.5 (22.9) | 15.0 (15.9) | 15.4 (18.2) | 15.1 (15.2) | 37.2 (39.9) |
| tick_idle_p95_us | 3,955 (4,005) | 4,012 (4,018) | 4,006 (4,019) | 4,003 (4,005) | 4,007 (4,009) | 4,004 (4,007) | 4,015 (4,016) | 4,017 (4,019) | 4,006 (4,014) | 4,018 (4,020) |
| slice_ms | 0 | 0 | 10 | 5 | 1 | 10 | 10 | 10 | 10 | 0 |
| tick_us |  |  | 1,000 | 1,000 | 250 | 1,000 | 1,000 | 1,000 | 1,000 |  |
| preempted_signal |  |  | 448 (495) | 452 (517) | 571 (993) | 877 (919) | 0 | 2,457 (2,463) | 2,499 (2,513) |  |
| preempted_slice |  |  | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| preempt_moved_thread |  |  | 11 (15) | 9 (10) | 9 (17) | 0 | 0 | 0 | 0 |  |
| restored_by_second_signal |  |  | 11 (15) | 9 (10) | 9 (17) | 0 | 0 | 0 | 0 |  |
| refused_in_host |  |  | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| refused_pc |  |  | 1 (4) | 0 (1) | 1 (1) | 4 (4) | 0 | 0 | 0 |  |
| refused_not_wanted |  |  | 0 | 0 | 0 | 0 (1) | 0 | 0 | 0 |  |
| watcher_cpu_ms |  |  | 5 | 4 (4) | 6 (13) | 9 (9) | 9 (10) | 32 (32) | 31 (32) |  |

**12 Mixed** (`BENCH=mixed`)

| key | coro-ws unpreempted | coro-ws slice=10ms | coro-ws slice=5ms | coro-ws slice=1ms | thread |
|---|---:|---:|---:|---:|---:|
| seconds | 20 | 20 | 20 | 20 | 20 |
| waiters | 5,000 | 5,000 | 5,000 | 5,000 | 2,000 |
| waiter_wakes | 1,833,457 (1,844,505) | 1,825,220 (1,837,647) | 1,874,653 (1,893,176) | 1,956,584 (1,969,714) | 755,389 (757,664) |
| waiter_worst_late_ms | 33.6 (42.8) | 33.8 (39.3) | 45.2 (52.4) | 23.9 (25.1) | 22.8 (42.4) |
| cpu_jobs_done | 10,711 (10,896) | 9,978 (10,461) | 10,171 (10,882) | 8,360 (10,780) | 8,227 (10,742) |
| short_jobs | 20,000 | 20,000 | 20,000 | 20,000 | 20,000 (20,000) |
| short_unfinished | 2 (2) | 2 (2) | 3 (3) | 1 (2) | 0 (1) |
| short_p50_us | 1,234 (1,372) | 947 (1,014) | 749 (918) | 275 (285) | 17.5 (17.6) |
| short_p95_us | 4,080 (4,550) | 4,037 (4,041) | 3,132 (4,304) | 1,432 (1,514) | 951 (956) |
| short_worst_ms | 26.4 (29.0) | 24.3 (26.3) | 25.2 (31.9) | 8.83 (19.4) | 9.13 (11.6) |
| footprint_growth_mib | 0.203 (0.422) | 0.203 (0.219) | 0.172 (0.906) | 0.141 (0.156) | 0.219 (0.234) |
| mixed_tick_p95_us | 3,823 (4,013) | 3,957 (4,116) | 3,880 (4,961) | 3,950 (3,994) | 4,389 (4,469) |
| mixed_tick_worst_us | 6,801 (10,785) | 10,125 (11,027) | 10,500 (12,207) | 8,517 (21,346) | 9,650 (11,864) |
| live_resources | 0 | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 | 0 |
| slice_ms | 0 | 10 | 5 | 1 | 0 |
| tick_us |  | 1,000 | 1,000 | 250 |  |
| preempted_signal |  | 6,943 (7,240) | 11,435 (13,653) | 69,805 (74,067) |  |
| preempted_slice |  | 0 | 0 (1) | 0 (3) |  |
| preempt_moved_thread |  | 2,043 (2,200) | 3,445 (4,252) | 9,239 (9,383) |  |
| restored_by_second_signal |  | 2,043 (2,200) | 3,444 (4,251) | 9,239 (9,378) |  |
| refused_in_host |  | 0 (1) | 0 (1) | 0 (2) |  |
| refused_pc |  | 2 (3) | 6 (9) | 52 (72) |  |
| refused_not_wanted |  | 1 | 2 (4) | 14 (15) |  |
| watcher_cpu_ms |  | 98 (110) | 114 (127) | 528 (679) |  |

**12 Mixed, with CPU jobs of 2 s each (BENCH_SPIN_MS=2000)** (`BENCH=mixedlong`)

| key | coro-ws unpreempted | coro-ws executors=8 unpreempted | coro-ws slice=10ms | coro-ws slice=5ms | coro-ws slice=1ms | coro-pinned slice=10ms | thread |
|---|---:|---:|---:|---:|---:|---:|---:|
| seconds | 20 | 20 | 20 | 20 | 20 | 20 | 20 |
| waiters | 5,000 | 5,000 | 5,000 | 5,000 | 5,000 | 5,000 | 2,000 |
| waiter_wakes | 77,881 (79,265) | 322,387 (394,055) | 1,743,123 (1,754,472) | 1,814,132 (1,829,474) | 1,941,513 (1,941,814) | 1,581,744 (1,596,026) | 760,079 (761,049) |
| waiter_worst_late_ms | 2,387 (2,404) | 1,251 (2,340) | 75.0 (101) | 63.0 (85.7) | 50.3 (107) | 74.0 (77.2) | 14.7 (32.6) |
| cpu_jobs_done | 112 | 119 (119) | 112 (112) | 105 (112) | 112 (112) | 71 (74) | 105 (112) |
| short_jobs | 5,544 (5,703) | 20,000 | 20,000 | 20,000 | 20,000 | 20,000 | 20,000 (20,000) |
| short_unfinished | 256 | 1 (2) | 2 (8) | 3 (4) | 1 (1) | 10 (13) | 0 (1) |
| short_p50_us | 955,047 (977,027) | 6.42 (6.71) | 1,631 (1,700) | 1,386 (1,399) | 344 (380) | 3,858 (4,058) | 20.4 (20.7) |
| short_p95_us | 1,120,140 (1,139,871) | 124 (239) | 10,379 (11,181) | 7,500 (8,336) | 1,646 (1,931) | 35,708 (37,436) | 843 (935) |
| short_worst_ms | 2,182 (2,357) | 14.3 (1,175) | 53.2 (61.7) | 51.7 (57.4) | 41.9 (106) | 64.7 (65.4) | 8.72 (8.94) |
| footprint_growth_mib | 0.109 (0.484) | 0.297 (1.38) | 0.656 (0.906) | 0.453 (0.938) | 0.938 (1.08) | 0.109 (0.844) | 0.219 |
| mixed_tick_p95_us | 3,900 (3,953) | 3,991 (5,173) | 3,988 (5,932) | 4,777 (6,148) | 3,951 (5,307) | 3,774 (3,848) | 4,189 (4,460) |
| mixed_tick_worst_us | 17,684 (19,646) | 12,793 (148,717) | 18,912 (22,171) | 18,994 (20,968) | 11,956 (31,635) | 10,699 (15,749) | 9,438 (10,368) |
| live_resources | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| slice_ms | 0 | 0 | 10 | 5 | 1 | 10 | 0 |
| tick_us |  |  | 1,000 | 1,000 | 250 | 1,000 |  |
| preempted_signal |  |  | 10,679 (10,685) | 16,853 (17,657) | 79,873 (81,543) | 6,797 (7,157) |  |
| preempted_slice |  |  | 0 | 0 | 1 (2) | 0 |  |
| preempt_moved_thread |  |  | 3,960 (4,038) | 6,181 (6,303) | 10,367 (11,361) | 0 |  |
| restored_by_second_signal |  |  | 3,960 (4,038) | 6,178 (6,303) | 10,367 (11,359) | 0 |  |
| refused_in_host |  |  | 0 | 0 | 2 (2) | 0 |  |
| refused_pc |  |  | 2 (2) | 2 (8) | 65 (78) | 0 (1) |  |
| refused_not_wanted |  |  | 0 | 0 (1) | 6 (8) | 0 |  |
| watcher_cpu_ms |  |  | 125 (135) | 146 (162) | 693 (740) | 136 (162) |  |

**13 Preemption: the hard cases and what it costs** (`BENCH=preempt`)

| key | coro-ws slice=10ms | coro-ws slice=5ms | coro-ws slice=1ms | coro-pinned slice=10ms | coro-ws slice=10ms, woken from another thread | coro-ws 1 executor, 1 job | coro-ws 1 executor, 2 jobs | coro-ws slice=10ms flag only | thread |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| jobs | 9 | 9 | 9 | 9 | 9 | 1 | 2 | 9 | 9 |
| work_ms | 5,000 | 2,000 | 2,000 | 5,000 | 2,000 | 2,000 | 2,000 | 2,000 | 2,000 |
| storm_us | 50 | 50 | 50 | 50 | 50 | 50 | 50 | 50 | 0 |
| numbers_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| numbers_fewest_preempts | 10,804 (14,025) | 6,190 (7,688) | 5,621 (5,940) | 11,288 (12,189) | 4,229 (5,384) | 7,370 (7,707) | 10,830 (11,097) | 0 |  |
| numbers_preempts | 99,714 (127,780) | 56,608 (70,503) | 51,235 (53,964) | 138,896 (144,796) | 41,050 (51,244) | 7,370 (7,707) | 21,672 (22,215) | 0 |  |
| numbers_moved_thread | 98,308 (125,800) | 55,596 (69,235) | 50,260 (53,271) | 0 | 35,785 (44,188) | 0 | 0 | 0 |  |
| numbers_refused | 147 (154) | 116 (137) | 61 (94) | 240 (476) | 77 (105) | 0 (4) | 0 (1) | 0 |  |
| canary_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| canary_fewest_preempts | 11,546 (11,900) | 4,332 (4,648) | 4,627 (4,715) | 9,339 (9,744) | 4,238 (4,837) | 5,627 (6,123) | 5,350 (5,650) | 0 |  |
| canary_moved_thread | 103,771 (107,012) | 38,837 (41,622) | 41,913 (42,334) | 0 | 34,518 (38,542) | 0 | 0 | 0 |  |
| churn_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| churn_signals | 319,919 (339,580) | 138,697 (139,692) | 123,101 (125,585) | 505,540 (544,712) | 113,336 (119,889) | 21,409 (21,537) | 41,559 (42,374) | 161,875 (165,359) |  |
| churn_refused_in_host | 251,036 (265,390) | 108,200 (109,138) | 94,565 (97,359) | 204,705 (224,367) | 86,944 (91,674) | 15,880 (15,930) | 30,990 (31,549) | 126,568 (128,000) |  |
| churn_refused_pc | 55,179 (58,491) | 23,789 (24,010) | 20,964 (21,389) | 49,237 (53,746) | 19,470 (20,351) | 4,995 (5,084) | 9,701 (9,721) | 27,796 (28,285) |  |
| churn_preempted_signal | 11,134 (12,100) | 4,762 (4,774) | 4,221 (4,309) | 8,505 (9,770) | 3,683 (4,010) | 532 (614) | 1,054 (1,101) | 5,828 (5,847) |  |
| churn_preempted_at_alloc | 142,678 (147,480) | 60,178 (60,238) | 53,723 (55,098) | 118,532 (129,970) | 51,588 (54,066) | 9,252 (9,349) | 18,137 (18,644) | 67,958 (68,909) |  |
| switch_jobs | 1,028 | 1,028 | 1,028 | 1,028 | 1,028 | 1,004 | 1,004 | 1,028 |  |
| switch_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| switch_signals | 85,143 (92,126) | 89,864 (90,023) | 91,803 (92,736) | 63,288 (78,265) | 95,332 (97,724) | 15,002 (15,009) | 15,008 (15,015) | 95,465 (96,529) |  |
| switch_refused_no_job | 79,460 (84,663) | 82,047 (82,892) | 84,641 (85,300) | 59,468 (72,391) | 87,161 (87,806) | 14,165 (14,196) | 14,188 (14,214) | 87,754 (88,697) |  |
| switch_refused_in_host | 5,177 (6,730) | 6,227 (6,337) | 6,507 (6,773) | 3,194 (5,132) | 6,840 (7,444) | 701 (717) | 698 (716) | 6,987 (7,143) |  |
| stop_jobs | 21 | 21 | 21 | 21 | 21 | 3 | 3 | 21 |  |
| stop_handles_held | 84 | 84 | 84 | 84 | 84 | 12 | 12 | 40 (44) |  |
| stop_asked_while_away | 18 (19) | 18 (20) | 19 (19) | 17 (21) | 21 | 3 | 3 | 3 (4) |  |
| stop_unwound_at_resume | 20 | 20 (21) | 20 (21) | 20 (21) | 21 | 3 | 3 | 3 (4) |  |
| stop_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| stop_live_after | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| cpu_jobs | 7 | 7 | 7 | 7 | 7 | 1 | 1 | 7 | 7 |
| cpu_msteps_per_s_unpreempted | 4,954 (4,963) | 4,973 (4,983) | 4,917 (4,925) | 4,956 (4,957) | 4,975 (4,979) | 775 (782) | 782 (800) | 4,916 (4,918) | 4,948 (4,983) |
| cpu_msteps_per_s | 4,912 (4,934) | 4,942 (4,946) | 4,816 (4,829) | 4,415 (4,949) | 4,645 (4,683) | 814 (815) | 811 (814) | 4,916 (4,936) |  |
| cpu_lost_pct | 0.411 (1.03) | 0.821 (0.874) | 1.8 (2.47) | 0.133 (15.1) | 6.71 (7.3) | -5.08 (-4.16) | -3.79 (0.191) | -0.004 (1.8) |  |
| cpu_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| cpu_preempts | 3,044 (3,066) | 2,040 (2,068) | 9,030 (9,316) | 3,085 (3,093) | 1,208 (1,227) | 161 (161) | 159 (159) | 0 |  |
| cost_jobs | 1 | 1 | 1 | 1 | 1 | 1 | 2 | 1 |  |
| cost_preempts | 29,765 (30,076) | 11,524 (11,913) | 11,136 (11,331) | 28,495 (29,168) | 10,591 (10,780) | 11,089 (11,314) | 22,570 (22,617) | 0 |  |
| cost_wrong | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| preempt_cost_ns | 8,079 (8,584) | 6,150 (6,278) | 3,116 (3,343) | 1,096 (7,293) | 62,091 (63,309) | 6,551 (10,017) | 8,517 (8,823) | 0 |  |
| handler_yield_ns | 153 (156) | 152 (156) | 150 (150) | 141 (150) | 51,270 (51,298) | 145 (147) | 182,078 (186,298) | 0 |  |
| signal_round_trip_ns | 1,551 (1,573) | 1,556 (1,558) | 1,550 (1,562) | 1,572 (1,593) | 1,549 (1,594) | 1,582 (1,662) | 1,539 (1,581) | 1,548 (1,616) |  |
| watcher_ticks_per_s_busy | 917 (934) | 956 (966) | 3,588 (3,706) | 789 (939) | 931 (956) | 1,000 (1,000) | 1,000 (1,000) | 925 (934) |  |
| watcher_cpu_us_per_s_busy | 6,111 (6,112) | 8,385 (8,825) | 33,312 (35,441) | 4,611 (6,281) | 8,897 (9,392) | 2,376 (2,412) | 2,474 (2,483) | 2,873 (3,000) |  |
| watcher_ticks_per_s_idle | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| watcher_cpu_us_per_s_idle | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| watcher_ticks_per_s_waiters | 950 (957) | 951 (958) | 3,604 (3,635) | 972 (978) | 954 (956) | 958 (959) | 924 (965) | 953 (957) |  |
| watcher_cpu_us_per_s_waiters | 8,883 (9,794) | 8,657 (11,356) | 24,355 (28,212) | 9,642 (10,089) | 12,526 (12,694) | 10,692 (10,868) | 2,779 (10,669) | 9,947 (11,176) |  |
| waiters_preempted | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| preempt_moved_thread | 357,260 (386,313) | 154,996 (171,941) | 148,756 (154,014) | 0 | 129,393 (140,629) | 0 | 0 | 72,887 (73,088) |  |
| restored_by_second_signal | 216,293 (241,384) | 98,824 (112,739) | 96,255 (99,851) | 0 | 78,983 (92,459) | 0 | 0 | 5,654 (5,724) |  |
| preempt_state_changed | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |  |
| live_resources | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

**5 The allocation path** (`BENCH=alloc`)

| key | coro-ws unpreempted | coro-ws slice=10ms |
|---|---:|---:|
| find_by_thread_ns | 2.03 (2.08) | 1.5 (2.36) |
| find_coroutine_ns | 1.71 (1.84) | 1.99 (2.96) |
| find_task_local_ns | 1.8 (3.23) | 2.07 (2.23) |
| alloc_free_pair_ns | 24.2 (24.5) | 24.4 (29.1) |
| realloc_ns | 5,425 (5,630) | 5,306 (6,740) |
| roc_box_pair_ns | 23.7 (24.5) | 24.7 (24.9) |
| roc_list_ms | 9.26 (9.31) | 9.72 (10.9) |
| roc_list_items_per_s | 21,589,238 (21,858,819) | 20,583,719 (21,645,509) |
| slice_ms | 0 | 10 |

**4 Park and resume** (`BENCH=park`)

| key | coro-ws unpreempted | coro-ws slice=10ms |
|---|---:|---:|
| yield_round_trip_ns | 93.0 (104) | 103 (104) |
| yield_moved_thread | 0 | 0 |
| swap_ns | 68.3 (70.7) | 77.8 (80.4) |
| swaps_per_s | 14,643,902 (14,713,275) | 12,861,202 (13,009,399) |
| swap_moved_thread | 1 (3) | 1 |
| slice_ms | 0 | 10 |

**14 A signal at the edge of a stack (BENCH=preempt BENCH_CASE=edge)** (`BENCH=edge`)

| key | grown by fault, gap=256 | grown by fault, gap=1024 | grown by fault, gap=1200 | grown by fault, gap=4096 | committed whole, same place, gap=256 | committed whole, gap=256 above the reservation's end |
|---|---:|---:|---:|---:|---:|---:|
| edge_gap_bytes |  |  | 1,200 | 4,096 | 256 |  |
| commit_kib |  |  | 256 | 256 | 8,192 |  |
| edge_signal_returned |  |  | 1 | 1 | 1 |  |
| status | failed | failed |  |  |  | failed |
| exit | 132 | 132 |  |  |  | 132 |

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

## What is in the worktree

On the branch:

- Changed repository files: `host/Workers.swift` (a marked SPIKE section and the coroutine paths, all behind `ROC_SPIKE_CORO` and `ROC_SPIKE_WAIT_MS`), `scripts/build.roc` (the Zig step), `host/interfaces.json` (95 unreviewed entries). New: `host/zig/`.
- `spike/bench/` (stage A and the benches; results in `results/`), `spike/swift/` (stage B), `spike/real/` (stage C's app, `run.sh`, logs), `spike/coro-only/` (the symbol comparison), `spike/models/` (Quint), `spike/vendor/zio/` (zio v0.20.1, with the preemption patch applied: `spike/zio-preempt.patch`), `spike/zio-fork-scratch/` (a `git clone --shared` of the maintainer's fork at `594a656` with the same patch applied, for the check that it applies and builds; delete it freely), `spike/REPORT.md`, and `spike/REPORT.in.md`, `spike/parts/` and `spike/assemble.py`, which build it.
- Build outputs that must not be committed: `build/`, `platform/targets/`, the binaries under `spike/`, `spike/models/node_modules/`.
- Bypasses, said plainly: the catalog entries carry placeholder evidence; Swift reaches the Zig layer by `@_silgen_name` instead of a header; the linker inputs used are a local candidate (`build/spike-link-inputs`), not a release; no generated file was edited.
