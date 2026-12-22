---
title: Split Workers.swift so a hosted effect family is one file
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern", "Model the worker pool's placement, cancel and timeout in Quint", "Take roc-signals engine 0.10.0 and own the platform's services", "Build the Zig worker runtime on zio into libhost.a"]
needs_roc_signals_release: no
touches: [host/workers/ (Workers.swift becomes six files), host/abi/Runtime.swift, host/tests/JobFilesTests.swift (new), docs/architecture-services.adoc, docs/architecture.adoc, docs/extending.adoc, docs/conventions.adoc]
---

A contributor adds a family of hosted effects for worker jobs (sockets, a database, child processes, a terminal) in a file of its own, and knows before writing it which half is Swift and which is Zig. Today everything about workers is `host/workers/Workers.swift` (over 1,100 lines). The seven hosted functions are the body of one enum, `RocHosted` (`host/workers/Workers.swift`), and each calls a method of `WorkerThread`, which holds the file and builder operations next to its mailbox and its run loop. What a handle can name is a `HeldResource` / `HandleKind` (`foundation/04-handle-kinds.md`). A fourth family would add its functions to that enum body and its operations to `WorkerThread`.

The containment is sound and stays. A worker's Roc instance is used in one place at a time. The runtime symbols find the running instance's context in one function (`WorkerContext.current` in `host/workers/Workers.swift`). A hosted function called anywhere but inside a job is a contract fault (`WorkerContext.job`). Only bytes and `FileEntry` values cross between instances.

## Host work

This issue lands after the engine upgrade, which changes the worker entry points, the fault classes and the framing of a job's answer in this file, and before "Let a worker job wait without holding a pool slot", which moves instances from threads onto coroutines. Splitting first means that issue rewrites one file, the instance loop's, and the build can check that file's object. The line numbers below are today's.

The file (`host/workers/Workers.swift`) becomes six under `host/workers/`, each named for its type, with their logic unchanged:

| File (`host/workers/`) | Holds | From |
|---|---|---|
| `WorkFault.swift` | fault classes (`1..8`) and their sentences | `WorkFault` definitions |
| `WorkerContext.swift` | an instance's context and `WorkerContext.current` lookup | context and allocation hooks |
| `Builders.swift` | `TempFile`, `Builder`, and the builder operations | builder types and `JobFiles` |
| `WorkerThread.swift` | the messages, the instance loop, its mailbox and the guarded call in `run` | `WorkerThread` |
| `HostedFiles.swift` | the seven hosted functions for files and builders (`extension RocHosted`) | `RocHosted` file methods |
| `WorkPool.swift` | the `WorkPool` as "Model the worker pool's placement, cancel and timeout in Quint" leaves it, and `WorkService` / `@MainActor` coordination | `WorkPool` and `Host` worker methods |

`WorkerThread.swift` is the file rule 13 of the standing rules (`docs/architecture.adoc`, "Host structure") is about: the Swift that is below Roc's frames when a job leaves its thread. After the split it holds the loop and the guarded call and nothing that takes a lock; `TempFile`'s unfair lock is in `Builders.swift`. The mailbox is an `NSCondition` that `take` releases before `run` is called, so it is not held across the call into Roc today; the workers' issue replaces it with an event of the runtime.

What stays in Swift, and where "which instance is running" is asked. Each instance's typed heap, the allocator symbols Roc calls (`host/abi/Runtime.swift`) and each instance's `HandleTable` (`host/core/HandleTable.swift`) are Swift's and are the instance's own, as the spike left them when it ran instances on coroutines. `WorkerContext.current` is the one function that answers which instance is running here, and after this split it is the one place the workers' issue changes: it reads the thread's key today and will ask `zl_current()` via `host/bridging.h`. The page's table and heap (`Host.pageHandles`) are not found through it.

### The seams that make a family one file

- `RocHosted` is declared once as an empty enum that conforms to the generated `RocHostedFunctions` (`host/RocGlueWorkers.swift`, split from `host/RocGlueCore.swift` in `security/01`). Each family supplies its functions that do not wait in an `extension RocHosted` in its own file, `host/workers/Hosted<Family>.swift`. Swift accepts a conformance met by extensions in other files of the module, so `glue/SwiftGlue.roc` does not change here, and a function the glue declares that no family defines is still a compile error.
- A family's functions that wait are Zig, in `host/zig/src/<family>.zig`, written against the runtime's waits and `host/roc_swift_abi.h`'s Roc types. The glue's list of hosted modules the runtime defines, which "Let a worker job wait without holding a pool slot" adds, keeps those functions out of `RocHostedFunctions`, so Swift cannot define one by mistake, and `Build.park_check` (`scripts/src/Build.roc`) verifies no Swift object imports a parking function.
- Work that is Swift's on behalf of a Zig function, such as starting a Network.framework receive, is a Swift function that returns before the park. It is defined with `@_cdecl("zl_host_...")` in the family's Swift file, declared in `host/zig/include/zl.h`, and paired with the header call verified by `Build.defined_for_zig`.
- A family's per-job state is a type the instance owns, reached as `context.pointee.thread.files` for the files and builders. `WorkerThread` holds one such value for each family and tells each when a job starts and ends (`discard` and `closeOpened`). The file and builder operations move out of `WorkerThread` into the first of these, `JobFiles`.
- Every Swift hosted function starts with `WorkerContext.job("Name.effect!")`, which is already the single way in and the place a stop request is noticed.

So a family is one Swift file when none of its functions wait, as files and builders are today, and one Swift file and one Zig file when some do.

What a handle names is already opened by "Give the host's handle table a kind for each resource", which gives `HandleTable` slots a `HandleKind` (`UInt8`) and `HeldResource`. A family's handles declare their kind and resource type in the family's file.

A Swift hosted function runs inside the instance that called it and must not touch `@MainActor` state. It is a synchronous function, because Roc calls it for its return value from inside a guarded call, and it returns without waiting: a job is never switched out while one is on its stack ("Preempt a job that computes past its slice"), so it may take a lock or open an autorelease pool as long as both are closed when it returns. With Swift 6 mode and `@MainActor` on the page side, the compiler rejects a hosted function that touches main-actor state.

This issue moves code and changes no mechanism: `WorkerThread` keeps its thread, its mailbox and its reply closure here.

## Modelling

Quint: a file split changes no state machine and adds no model. The pool's model is `models/worker_pool.qnt`, validated from captures, and this issue lands after the one that writes it so the split does not move code that issue is rewriting. A capture has the main thread's transitions alone (`submit`, `pump`, `answered`, `forgot`, `cancel`, `timedOut`, `overran`, `release`, `teardown`). `WorkerSchedule` records them, so the split does not touch them.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The specs of the fixture `tests/apps/workers/`, of Mandelbrot (`examples/mandelbrot/`) and of Checksum (`examples/checksum/`) cover the pool and the hosted functions, and their captures must still validate against `models/worker_pool.qnt` via `scripts/src/Trace.roc`. This is a move in the sense of the standing rules for five of the six files, and the reviewer compares objects the same way: `Workers.o` is replaced by six objects, so the comparison of `nm -u` over the archive (`blueprint run build -- host --reproduce`) must list the same undefined symbols.

A unit case in `host/tests/JobFilesTests.swift` makes a `JobFiles` with no thread and no Roc instance and runs `open`, `append`, `finish`, and `size` against a temporary directory (including error cases on missing/escaped paths), running in plain, ASan, and TSan builds.

The pull request states which of the symbols `Build.park_check` checks in `WorkerThread.o`. `NSThread`'s class symbol is expected while `WorkerThread` still spawns a thread, and leaves when "Let a worker job wait without holding a pool slot" moves instances onto coroutines. An unfair lock (`_os_unfair_lock_lock`) or an autorelease pool (`__objc_autoreleasePoolPush`) in `WorkerThread.o` is a finding to fix here, so the waiting issue can add `WorkerThread.o` to `Build.beneath_roc` without moving code out of it.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): the six files under `host/workers/` and the seams, and which half of a family is Swift and which Zig.
- `docs/architecture.adoc`, "Host structure" > "The directories" (explanation): `host/workers/` contents.
- `docs/extending.adoc`, new section "Add a hosted effect family" (how-to): the functions in the family's hosted module and `platform/main.roc`, regenerating the glue (`blueprint run build -- glue`), the family's Swift file, its per-job state, the fault each failure raises, and a link to "Write a hosted function that waits" for the Zig half.
- `docs/conventions.adoc`, "Where things go" (reference): a family's Swift and Zig files.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture of its own: no app's code changes. The existing fixture `tests/apps/workers/` and the specs of Mandelbrot (`examples/mandelbrot/`) and Checksum (`examples/checksum/`) are the check.

## Decisions

- **Forbid per-family background threads**: A hosted effect family may not spawn a dedicated thread (such as a child output pump thread). Any asynchronous work beside a job is started by a Swift helper that returns before parking, runs on a Dispatch queue or framework callback, and wakes the job through a runtime event (`zl_event_set`).

## Performance

- **What can grow:** Jobs and hosted file calls in a job. This moves code, so no cost may change at any size.
- **Record:** The specs of `tests/apps/workers/`, Mandelbrot and Checksum, and the worker scenarios in `bench/app` at their three sizes, captured before and after.
- **Expected cost:** Jobs, turns, command bytes and allocations for each job and for the page are identical. An idle pool still wakes no thread. `JobFilesTests` is the only addition to a smoke run, and the pull request states its time.
- **Look for:** A new indirection or an allocation on each hosted call where `JobFiles` moved out of the thread, and per-job state made again for a family a job never uses.
- **Queries:** `workers`, `allocations` and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `host/workers/Workers.swift` is split cleanly into `WorkFault.swift`, `WorkerContext.swift`, `Builders.swift`, `WorkerThread.swift`, `HostedFiles.swift`, and `WorkPool.swift` under `host/workers/`, with unique filenames and zero edits to `Workers.swift`'s wire or pool behavior.
- [ ] `WorkerThread.o` imports zero `_os_unfair_lock_lock` and zero `__objc_autoreleasePoolPush` symbols (`nm -u`), ready for `Build.beneath_roc`, and `nm -u` over `libhost.a` matches the pre-split undefined symbol set.
- [ ] `host/tests/JobFilesTests.swift` tests `JobFiles` (`open`, `append`, `finish`, `size`, and error cases) without a thread or Roc instance, passing in plain, ASan, and TSan builds.
- [ ] `models/worker_pool.qnt` capture validation still passes on `tests/apps/workers/`, `examples/mandelbrot/`, and `examples/checksum/` without spec or dump regressions.
- [ ] `docs/architecture.adoc`, `docs/architecture-services.adoc`, `docs/extending.adoc`, and `docs/conventions.adoc` are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows/platform/`: `Hosted.roc`, `TcpHost.roc`, `SqliteHost.roc`, `CmdHost.roc`, `PtyHost.roc`, `StreamHost.roc`, `WaitHost.roc` and `JobInputHost.roc`, one hosted module a family, and `roc-native-windows/host/src/effects/` on the host's side.
- `docs/architecture.adoc`, "Workers" (today); `platform/main.roc:39-46`, the hosted table.
- The roadmap repository's `spike-report.md`, "Stage C": the typed heap, the allocator symbols and `HandleTable` unchanged with instances on coroutines.
- The worker drafts this unblocks: "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", and the TCP, SQLite, command and terminal families.
