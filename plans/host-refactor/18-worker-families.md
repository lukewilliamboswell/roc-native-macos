---
title: Split Workers.swift so a hosted effect family is one file
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern", "Model the worker pool's placement, cancel and timeout in Quint", "Take roc-signals engine 0.10.0 and own the platform's services", "Build the Zig worker runtime on zio into libhost.a"]
needs_roc_signals_release: no
touches: [host/workers/ (Workers.swift becomes six files), host/abi/Runtime.swift, host/tests/JobFilesTests.swift (new), docs/architecture-services.adoc, docs/architecture.adoc, docs/contributing.adoc, docs/conventions.adoc]
---

A contributor adds a family of hosted effects for worker jobs (sockets, a database, child processes, a terminal) in a file of its own, and knows before writing it which half is Swift and which is Zig. Today everything about workers is `host/Workers.swift`, 1,166 lines. The seven hosted functions are the body of one enum, `RocHosted` (`host/Workers.swift:719-766`), and each calls a method of `WorkerThread`, which holds the file and builder operations next to its mailbox and its run loop (`host/Workers.swift:430-711`, the operations at `:650-711`). What a handle can name is a closed enum of files and builders (`Held`, `host/Workers.swift:368`). A fourth family would add its functions to that enum body, its operations to `WorkerThread` and its cases to `Held`.

The containment is sound and stays. A worker's Roc instance is used in one place at a time. The runtime symbols find the running instance's context in one function (`WorkerContext.current`, `host/Workers.swift:92-136`). A hosted function called anywhere but inside a job is a contract fault (`WorkerContext.job`). Only bytes and `FileEntry` values cross between instances.

## Host work

This issue lands after the engine upgrade, which changes the worker entry points, the fault classes and the framing of a job's answer in this file, and before "Let a worker job wait without holding a pool slot", which moves instances from threads onto coroutines. Splitting first means that issue rewrites one file, the instance loop's, and the build can check that file's object. The line numbers below are today's.

The file becomes six, each named for its type, with their code unchanged:

| File | Holds | From |
|---|---|---|
| `WorkFault.swift` | fault classes and their sentences | `:33-77` |
| `WorkerContext.swift` | an instance's context and the lookup of the running one | `:78-252` |
| `Builders.swift` | `TempFile`, `Builder` and the builder operations | `:253-376`, `:650-711` |
| `WorkerThread.swift` | the messages, the instance loop, its mailbox and the guarded call in `run` | `:377-649` |
| `HostedFiles.swift` | the seven hosted functions for files and builders | `:711-766` |
| `WorkPool.swift` | the pool as "Model the worker pool's placement, cancel and timeout in Quint" leaves it, and the main thread's side | `:767-1166` |

`WorkerThread.swift` is the file rule 13 of the standing rules is about: the Swift that is below Roc's frames when a job leaves its thread. After the split it holds the loop and the guarded call and nothing that takes a lock; `TempFile`'s unfair lock (`host/Workers.swift:262-301`) is in `Builders.swift`. The mailbox is an `NSCondition` that `take` releases before `run` is called (`host/Workers.swift:477-482`, `:499`), so it is not held across the call into Roc today; the workers' issue replaces it with an event of the runtime.

What stays in Swift, and where "which instance is running" is asked. Each instance's typed heap, the allocator symbols Roc calls (`host/abi/Runtime.swift`) and each instance's `HandleTable` are Swift's and are the instance's own, as the spike left them when it ran instances on coroutines. `WorkerContext.current` is the one function that answers which instance is running here, and after this split it is the one place the workers' issue changes: it reads the thread's key today (`host/Workers.swift:121`, set at `:492`, cleared at `:506`) and will ask the runtime (`zl_current`). The page's table and heap are not found through it.

### The seams that make a family one file

- `RocHosted` is declared once as an empty enum that conforms to the generated `RocHostedFunctions` (`host/RocGlue.swift:291`). Each family supplies its functions that do not wait in an `extension RocHosted` in its own file, `host/workers/Hosted<Family>.swift`. Swift accepts a conformance met by extensions in other files of the module, so `glue/SwiftGlue.roc` does not change here, and a function the glue declares that no family defines is still a compile error.
- A family's functions that wait are Zig, in `host/zig/src/<family>.zig`, written against the runtime's waits and the generated header's Roc types. The glue's list of hosted modules the runtime defines, which "Let a worker job wait without holding a pool slot" adds, keeps those functions out of `RocHostedFunctions`, so Swift cannot define one by mistake, and the build's check that no Swift object imports a parking function holds the other side.
- Work that is Swift's on behalf of a Zig function, such as starting a Network.framework receive, is a Swift function that returns before the park. It is defined in the family's Swift file and declared in `host/zig/include/zl.h` under "defined by the host", with the one call through the header that makes the compiler compare the two.
- A family's per-job state is a type the instance owns, reached as `context.pointee.thread.files` for the files and builders. `WorkerThread` holds one such value for each family and tells each when a job starts and ends (today `discard` and `closeOpened`, `host/Workers.swift:611`, `:636`). The file and builder operations move out of `WorkerThread` into the first of these, `JobFiles`.
- Every Swift hosted function starts with `WorkerContext.job("Name.effect!")`, which is already the single way in and the place a stop request is noticed.

So a family is one Swift file when none of its functions wait, as files and builders are today, and one Swift file and one Zig file when some do.

What a handle names is opened by "Give the host's handle table a kind for each resource", which gives a slot a kind and a `released()` method in place of the closed `Held` enum. A family's handles are then a kind it declares in its own file.

A Swift hosted function runs inside the instance that called it and must not touch main-actor state. It is a synchronous function, because Roc calls it for its return value from inside a guarded call, and it returns without waiting: a job is never switched out while one is on its stack ("Preempt a job that computes past its slice"), so it may take a lock or open an autorelease pool as long as both are closed when it returns. With "Adopt Swift 6 mode and the main actor as the page's threading model" in place the compiler rejects a hosted function that touches main-actor state.

This issue moves code and changes no mechanism: `WorkerThread` keeps its thread, its mailbox and its reply closure here.

## Modelling

Quint: a file split changes no state machine and adds no model. The pool's model is `models/worker_pool.qnt`, validated from captures, and this issue lands after the one that writes it so the split does not move code that issue is rewriting. The transitions it records (`startWork`, `pumpWork`, `workerBegan`, `workerPosted`, `workerReplied`, `cancelWork`, `expire`, `teardownWorkers`) keep their names and their threads; the split moves the lines that record them into `WorkPool.swift` and `WorkerThread.swift`.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. The specs of the fixture `tests/apps/workers`, of Mandelbrot (`examples/mandelbrot`) and of Checksum (`examples/checksum`) cover the pool and the hosted functions, and their captures must still validate against `models/worker_pool.qnt`. This is a move in the sense of the standing rules for five of the six files, and the reviewer compares objects the same way: `Workers.o` is replaced by six objects, so the comparison is of `nm -u` over the archive, which must list the same undefined symbols.

A unit case in `host/tests/JobFilesTests.swift` makes a `JobFiles` with no thread and no Roc instance and runs open, append, finish and size against a temporary directory.

The pull request states which of the symbols `Build.park_check` forbids in an instance file `WorkerThread.o` imports. The thread's own are expected: `NSThread`'s class, since the loop makes its thread (`host/Workers.swift:455`), and they go with the thread in the workers' issue. An unfair lock or an autorelease pool in that list would be a finding to fix here, so the workers' issue can add the file to `Build.beneath_roc` without first moving code out of it.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): the six files and the seams, and which half of a family is Swift and which Zig.
- `docs/architecture.adoc`, "Host structure", "The directories" (explanation): `host/workers/`.
- `docs/contributing.adoc`, new section "Add a hosted effect family" (how-to): the functions in the family's hosted module and `platform/main.roc`, regenerating the glue, the family's Swift file, its per-job state, the fault each failure raises, and a pointer to the workers' "Write a hosted function that waits" for the Zig half.
- `docs/conventions.adoc`, "Where things go" (reference): a family's two files.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture of its own: no app's code changes. The existing fixture `tests/apps/workers` and the specs of Mandelbrot (`examples/mandelbrot`) and Checksum (`examples/checksum`) are the check.

## Open questions

- Whether a family may add a thread of its own (a child's output pump). I recommend that this issue says no: something that must run beside a job is started by a Swift function that returns, runs on a dispatch queue or in a framework's callback, and wakes the job through an event of the runtime, which is the shape "Let a worker job wait without holding a pool slot" gives Network.framework.

## References

- `roc-native-windows/platform/`: `Hosted.roc`, `TcpHost.roc`, `SqliteHost.roc`, `CmdHost.roc`, `PtyHost.roc`, `StreamHost.roc`, `WaitHost.roc` and `JobInputHost.roc`, one hosted module a family, and `roc-native-windows/host/src/effects/` on the host's side.
- `docs/architecture.adoc`, "Workers" (today); `platform/main.roc:39-46`, the hosted table.
- The roadmap repository's `spike-report.md`, "Stage C": the typed heap, the allocator symbols and `HandleTable` unchanged with instances on coroutines.
- The worker drafts this unblocks: "Let a worker job wait without holding a pool slot", "Stream updates from a worker task to the page", and the TCP, SQLite, command and terminal families.
