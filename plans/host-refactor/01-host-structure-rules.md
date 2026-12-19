---
title: Write the host's standing rules and layout into the architecture chapter
area: host-refactor
kind: docs
size: S
depends_on: []
needs_roc_signals_release: no
touches: [docs/architecture.adoc, docs/contributing.adoc, docs/conventions.adoc, AGENTS.md, six comments under host/]
---

A contributor adding a control, a window or an effect can read where its code goes and which rules a host change must keep. Today `docs/architecture.adoc` describes what the host does, feature by feature, and says nothing about how `host/` is organised: `Host` is one class of 29 stored properties (`host/Host.swift:23-73`) extended in 22 `extension Host` blocks across 20 files, 3,512 of the host's 12,803 Swift lines. `docs/contributing.adoc` has "Constraints to build with" for the compilers and nothing for the shape of a host change. The sibling platform has both, in "Host structure" (`roc-native-windows/docs/architecture.adoc`) and "Host crates" (`roc-native-windows/docs/contributing.adoc`).

## Host work

No Swift code changes; six comments are reworded, which changes no object. The rules below are the content of the new section; each is written as something a contributor does, with its reason.

1. A move is a commit of its own. Files change path and nothing else changes: no file is renamed, split or edited, the specs are unaltered, and every object under `build/host-<target>` has the same SHA-256 before and after. The one exception is a file that passes a closure to an Objective-C method taking a non-escaping block, whose object carries the length of its source path. Today that is `Drawing.o` alone.
2. A refactor changes no spec and no dump. A symbol the audit names is a decision made in the pull request that meets it, and the catalog is not fixed. If the construct is the clearest way to write the code and the symbol has admissible evidence, the symbol joins `host/interfaces.json` with that evidence in a reviewed edit. If the evidence is missing, the code uses another construct, and a comment names the symbol and says the evidence is what is missing. A construct is never chosen only to keep the catalog short.
3. Every host source has its own file name, whatever its directory, because `swiftc` names each object and each private declaration by the file's name.
4. The generated glue and the catalog stay at `host/`: `roc_swift_abi.h`, `RocGlue.swift`, `interfaces.json` and `PROVENANCE.md`. The glue task writes the first two there, and the linker-input fingerprint names the last two by path (`scripts/src/LinkInputs.roc:58`).
5. Code under `host/core/` imports Foundation, Synchronization and the generated glue and nothing else. Time, the environment and the screen arrive as values.
6. Every symbol Roc calls, and every symbol the host exports to Roc, is defined under `host/abi/` or in the generated glue. Nothing else spells a C signature.
7. The environment is read once, into `Settings`. No other file calls `getenv` or `ProcessInfo.processInfo.environment`.
8. One element kind, one file. Everything the host knows about `ui-NAME` is in that file, and nothing outside it tests for the name or for the view's class.
9. One service, one handler. A request that waits is one task, cancelled through the one table of requests, and every answer goes to the engine through one function.
10. A state machine that can interleave is a type a test can make without a window or an engine: a type under `host/core/` that takes decisions and starts nothing, or a service whose transport, clock and `answer` are passed in. It has one Quint model, the model's actions carry the names of the type's transitions, and one test in `host/tests/` drives the type through those names and asserts the model's invariants.
11. The page's side of the host uses Swift concurrency, in the Swift 6 language mode. A worker instance does not: it runs on a coroutine of the Zig runtime, under rule 13.
    1. The page's engine, the views and the services are `@MainActor`.
    2. A turn is synchronous. Nothing on the path from `Host.send` through `apply` to `answer` is `async`, so a turn has no suspension point. `Host.send` still queues an event that arrives while a batch is applied, because AppKit can call back synchronously and a menu or a modal dialog runs the run loop inside a turn.
    3. Work that waits is a task, started by `Host.post` or `Host.request` and nowhere else. Its body calls synchronous entry points, holds no engine state across an `await`, and checks for cancellation after each `await` before it answers.
    4. What crosses threads is `Sendable`. A `RocList` or a Roc box never is. Each `@unchecked Sendable` and `nonisolated(unsafe)` has a comment naming the lock or the single thread that makes it safe.
    5. Swift concurrency is not used where a stack that is not Swift's must be suspended, where code must stay on one stack, or where it must not allocate: a worker job, the guarded calls and everything Roc calls from inside one, the audio render callback, the frame callback, and AppKit calls that need their answer before they return. The architecture chapter lists them with the reason for each.
12. Shipping code never asks whether a spec is driving it or whether it is being measured. It reads a named setting, and the bench timings, the trace and the observatory attach through the probe.
13. A worker instance can leave its thread whenever it is in Roc: at a hosted call that waits, or at the end of a slice. Three rules follow, and the spike that settled the design saw each one broken (the roadmap repository's `spike-report.md`, "Stage B").
    1. A hosted function that waits is written in Zig, under `host/zig/`. No Swift function calls a function of the runtime that parks, so no Swift frame above Roc's is ever suspended.
    2. The runtime says which instance a thread is running. Swift asks it (`zl_current`) and stores the answer nowhere: no thread key, no thread dictionary, no cached `Thread.current` or `pthread_self`.
    3. The Swift below Roc's frames is the instance loop and its guarded call, in files of their own. Across the call into Roc that code holds no autorelease pool, no lock, no open exclusive access (an `inout` argument or a mutating call on a class's or a global's stored property whose body reaches Roc), and no address of a C thread-local such as `errno`'s.

Rules 1 to 4 and rule 6 hold when "Move the host's Swift files into directories by concern" lands, and rule 2 holds from this issue. Each of rules 5 and 7 to 13 is marked "from <issue title>" until the issue that makes it true lands, and that issue removes the mark. Rule 13 is true from "Let a worker job wait without holding a pool slot", which also rewrites the `AGENTS.md` invariant "Roc runs on the main thread, or on its own worker thread"; this issue does not word that invariant.

### What checks rule 13

Each failure in the spike was silent or appeared only when a job resumed on another thread, so the rule says for each part what catches a breach.

| Part | The build | A test | Review only |
|---|---|---|---|
| No Swift calls a function that parks | No Swift object imports a symbol on the runtime's list of parking functions (`nm -u` on each object) | | |
| The runtime names the instance | The instance files' objects import neither `_pthread_getspecific`, `_pthread_self` nor `_OBJC_CLASS_$_NSThread` | 2,000 coroutines yield and compare `zl_current()` with their own context after each resume | A value read from the thread and passed in from another file |
| No autorelease pool across Roc | The instance files' objects do not import `__objc_autoreleasePoolPush` | | A pool opened in another file and still open at the call |
| No lock across Roc | The instance files' objects do not import `_os_unfair_lock_lock`, which is also what `Mutex` compiles to | The pool's jobs resume on other threads in the workers' tests; an unfair lock unlocked on another thread ends the process | `NSLock`, `NSCondition` and `@synchronized`, which are Objective-C messages and leave no symbol |
| No open exclusive access across Roc | Nothing: correct code imports `swift_beginAccess` too | The same tests: an access open across a resume on another thread aborts | Paths the tests do not reach |
| No C thread-local's address | | | All of it |

The symbols in the build's column are measured: a file using each construct, compiled with the host's flags and the pinned Xcode 26.3, imports the symbol named, and a file that only mutates a class's properties around a call imports `swift_beginAccess` and none of the others. The build's check lands with "Build the Zig worker runtime on zio into libhost.a", over a list of instance files that is empty until the workers' issue fills it. It reads objects, so it sees a construct inlined from another file and misses one in a function the instance file only calls.

### The six comments that record a construct chosen to avoid a symbol

Six comments in the host say a construct was chosen to keep a symbol out of the catalog. The catalog can grow, so each was measured: the plain construct compiled with the host's flags and the pinned Xcode 26.3, and its undefined symbols compared with the catalog.

| Comment | The plain construct needs | Verdict |
|---|---|---|
| `host/Views.swift:94-95`, a stored `NSEdgeInsets` | 1 symbol, the nominal type descriptor for `CoreGraphics.CGFloat` | Stands, for want of evidence. The declaration is open source only up to the `swift-5.4-RELEASE` tag of swiftlang/swift (`stdlib/public/Darwin/CoreGraphics/CGFloat.swift.gyb:26`); nothing admissible says which library exports it on macOS 15. The comment is reworded to say that |
| `host/Frames.swift:51-52`, a stored layout priority | 7 symbols: 3 in `libswiftCore` (`Float`'s hashing) and 4 in `libswiftFoundation` (`Float`'s `NSNumber` bridge, declared in swift-corelibs-foundation `Sources/Foundation/NSNumber.swift:432`) | No longer a constraint. All seven have evidence of the kind the catalog already cites. The code stays until that file is next changed; the comment says it is a choice |
| `host/Bench.swift:33-35`, `Sample` as a class | 1 symbol, the type metadata for `Swift.Double`; the catalog already has it for `Int`, `Float`, `String`, `Bool` and three more | Falls. The symbol joins and `Sample` becomes a struct in "Report turns, layout and effects to observers through one probe", which rewrites that file |
| `host/Host.swift:522-523` and `host/Lists.swift:37-39`, a loop in place of `Dictionary.filter` | nothing with the pinned Swift 6.2.4; the comments describe Swift 6.3, which the build refuses | Not a constraint today. The loops cost nothing and stay; the comments name the compiler they are about, and the question returns when the pin moves, with symbols that are `libswiftCore`'s |
| `host/Drawing.swift:1470-1471`, `@inline(never)` on `applyDrawingAttr` | not measured: it depends on inlining across the whole host | Stays until "Give each element kind one file for its view, attributes and events" splits `applyAttr`, then it is measured |

So one of the six rests on missing evidence and stands. The others guarded a cost that is now known to be small, and none justifies a rule.

## Modelling

Quint: this issue adds no state machine. It writes rule 10, which says how every later one is modelled, and which follows "One model, one crate" in `roc-native-windows/docs/architecture.adoc`. The label each model carries, "replay only" or "validated from captures", is set by "Validate logs of real host runs against the Quint models": a machine with a participant off the main thread is validated from captures as well as replayed.

roc-star: no Roc changes, so no suite.

## Tests

None; the manual builds. The figures in rule 1 come from compiling a copy of the host at commit `02ce4f9` with the pinned Xcode 26.3. A flat copy reproduced the installed `platform/targets/arm64mac/libhost.a` byte for byte. Moving `Drawing.swift` alone changed `Drawing.o` alone, by 19 bytes, and moving any of the other 33 files changed nothing.

## Documentation

Note: pre-M1 #16 sections in `docs/contributing.adoc` move to `docs/extending.adoc` ("Change the host") and `docs/conventions.adoc` ("Where things go") in M1 #16 (`11-organise-the-manual.md`, governed by `plans/README.md`).

- `docs/architecture.adoc`, new section "Host structure" after "How it fits together" (explanation), with three subsections. "The directories" is a table of each directory under `host/` and what it owns; it starts as the layout the move creates, and each later refactor updates its row in its own pull request. "Standing rules" is the list above, each rule with its reason. "Where Swift concurrency is not used" is rule 11.5's list; "Adopt Swift 6 mode and the main actor as the page's threading model" fills it, and it links to the workers' section "Why a job is not an `async` function" for the worker's case.
- `docs/contributing.adoc` (post-#16: `docs/extending.adoc`), new section "Change the host" (how-to): find the directory, keep the rules, and run the object comparison a move's reviewer runs.
- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`), "Where things go" (reference): one line for each directory under `host/`, linking to the explanation.
- `AGENTS.md`: one line under "Where things go" that points at "Host structure". The invariants are not reworded here.
- No line in the release notes: an author sees no change.

## Examples

No home among the nine apps and no fixture: no code changes.

## Decisions

- **Put host rules in the manual with an `AGENTS.md` pointer**: Keep the full 13-rule specification and directory table in `docs/architecture.adoc` ("Host structure") and add a one-line pointer under "Where things go" in `AGENTS.md`, matching `AGENTS.md`'s existing rule that `docs/` holds the detail.

## Acceptance Criteria

- [ ] `docs/architecture.adoc` contains "Host structure" with "The directories", "Standing rules" (all 13 rules, marking rules 5 and 7–13 with `from <issue title>` until landed), and "Where Swift concurrency is not used".
- [ ] `docs/contributing.adoc` (post-#16: `docs/extending.adoc` and `docs/conventions.adoc`) documents "Change the host" and the host directory pointers under "Where things go", and `AGENTS.md` links to "Host structure".
- [ ] The six comments in `host/` (`Views.swift:94-95`, `Frames.swift:51-52`, `Bench.swift:33-35`, `Host.swift:522-523`, `Lists.swift:37-39`, `Drawing.swift:1470-1471`) are updated per the measured verdicts without changing object output.
- [ ] `blueprint run docs` and `blueprint run build -- host --reproduce` pass cleanly.

## References

- `roc-native-windows/docs/architecture.adoc`, "Host structure": "Standing rules", "The crates", "Host callbacks", "Models and their checks".
- `roc-native-windows/docs/contributing.adoc`, "Host crates"; `roc-native-windows/models/README.md`, "Write a model".
- The roadmap repository's `spike-report.md`, "Stage B": the table of what Swift may hold across a park.
- `docs/contributing.adoc`, "Constraints to build with" and "The pinned Xcode".
