---
title: Add the Swift concurrency runtime to the linker catalog
area: host-refactor
kind: tooling
size: S
depends_on: []
needs_roc_signals_release: no
touches: [host/interfaces.json, host/PROVENANCE.md, docs/conventions.adoc, docs/architecture-build.adoc]
---

The page's side of the host can use Swift concurrency: the main actor, tasks, `async` functions and the run-time isolation checks of the Swift 6 language mode. Today the catalog has no entry for the library they live in, so the build's audit stops on the first such symbol: `host/interfaces.json` lists 15 libraries, and `libswift_Concurrency` and `libswiftSynchronization` are not among them. Every host object already carries the autolink directives `-lswift_Concurrency` and `-lswiftSynchronization`, which the compiler writes whether or not the code uses them.

Worker jobs do not need this issue. They run on coroutines of the Zig runtime ("Build the Zig worker runtime on zio into libhost.a"), no job is a Swift task and no worker is an actor, so the row for a serial executor on its own thread, about 22 symbols, is gone from the table below. What is left is for the main thread: the checks that stop the engine being called off it, and tasks for the page's requests that wait on the network, a file or a timer.

## Host work

No Swift changes. The catalog gains two libraries, each a reviewed entry with its evidence.

`/usr/lib/swift/libswift_Concurrency.dylib`. Evidence for the library, all in swiftlang/swift: `stdlib/public/Concurrency/CMakeLists.txt` declares it (`add_swift_target_library(swift_Concurrency … IS_STDLIB`), and the top-level `CMakeLists.txt` sets `SWIFT_DARWIN_STDLIB_INSTALL_NAME_DIR` to `/usr/lib/swift`, "the directory of the install_name for standard library dylibs", which is the rule `libswiftCore`'s entry already rests on. The host's deployment target is macOS 15 (`scripts/src/Build.roc:54`), and the system has shipped this library since macOS 12.

`/usr/lib/swift/libswiftSynchronization.dylib`, for `Mutex` and `Atomic`. Evidence: `stdlib/public/Synchronization/CMakeLists.txt` in the same repository; the module needs macOS 15, which is the host's floor.

One rule of evidence needs stating in `host/PROVENANCE.md`, because it differs from the libraries already there. The `_Concurrency` module's declarations are mangled under the module name `Swift`, so the demangler prints `Swift.MainActor` and `Swift.ContinuousClock` exactly as it prints `Swift.Array`. The mangled name therefore does not say which of the two libraries exports a symbol. The directory of the declaration does: a declaration under `stdlib/public/Concurrency` is `libswift_Concurrency`'s and one under `stdlib/public/core` is `libswiftCore`'s. Each entry's evidence names the file.

The symbols join as the code that needs them lands, never ahead of it, so that the audit keeps naming anything unplanned. To size the edit I compiled sketches of the designs the later issues propose, with the host's flags and the pinned Xcode 26.3, and listed what the catalog lacks:

| For | Symbols | Examples, with the declaration's file under `stdlib/public/Concurrency` |
|---|---|---|
| Run-time isolation checks (Swift 6 mode) | 6 | `swift_task_isCurrentExecutor`, `swift_task_reportUnexpectedExecutor` (`Actor.cpp`, declared in `include/swift/Runtime/Concurrency.h`); `MainActor.shared`, `MainActor`'s metadata accessor and its `Actor` witness table (`MainActor.swift`); the dispatch thunk of `Actor.unownedExecutor` (`Actor.swift`) |
| `MainActor.assumeIsolated` | 1 more | `swift_task_getMainExecutor` (`include/swift/Runtime/Concurrency.h`) |
| Tasks and `await` | about 20 | `swift_task_create`, `swift_task_switch`, `swift_task_alloc`, `swift_task_dealloc`; `Task.cancel()`, `Task.isCancelled`, `Task.value`, `Task.checkCancellation()`, `Task.yield()`, `TaskPriority` (`Task.swift`, `TaskCancellation.swift`); `withTaskCancellationHandler` |
| `Task.sleep` on a clock | about 14 | `ContinuousClock`, its `Instant` and their conformances (`ContinuousClock.swift`); the `Clock` protocol's thunks (`Clock.swift`) |
| A checked continuation, for the spec driver's wait | 3 | `withCheckedContinuation` and its async function pointer, `CheckedContinuation.resume(returning:)` (`CheckedContinuation.swift`) |
| `AsyncThrowingStream` | 12 | `makeStream`, `Continuation.yield`, `Continuation.finish(throwing:)`, `onTermination`, `Iterator.next(isolation:)` and their descriptors (`AsyncThrowingStream.swift`) |
| `Mutex` and `Atomic`, for state a callback thread and the main thread share | 3 | their nominal type descriptors and `_Cell`'s (`stdlib/public/Synchronization`) |
| `libswiftCore`, alongside | about 13 | `protocol descriptor for Swift.Error`, `type metadata for Swift.Never` and `()`, `swift_unownedRetain` and its pair, `_typeName(_:qualified:)` |

That is about 60 symbols in the two new libraries and about 13 more in `libswiftCore`, counted on `arm64`. The six of the run-time checks were the same six on `x86_64`; I did not compile the rest for Intel. Every one is a declaration in `swiftlang/swift`, which the provenance rules admit, so none of this is blocked on evidence. Any symbol exported for only one architecture on macOS 15 carries `"only": ["arm64-macos"]` or `"only": ["x86_64-macos"]` after checking both `arm64mac` and `x64mac` builds in the audit.

This issue itself adds the two libraries and the 12 symbols needed by "Adopt Swift 6 mode and the main actor as the page's threading model":

- `libswift_Concurrency` (7): `swift_task_isCurrentExecutor`, `swift_task_reportUnexpectedExecutor`, `swift_task_getMainExecutor`, `MainActor.shared`, `MainActor` metadata accessor, `MainActor : Actor` conformance/witness table, and `Actor.unownedExecutor` dispatch thunk.
- `libswiftSynchronization` (3): nominal type descriptors for `Mutex`, `Atomic`, and `_Cell`.
- `libswiftCore` (2): `protocol descriptor for Swift.Error` and `_typeName(_:qualified:)`, which `MainActor.assumeIsolated` uses when reporting an unexpected executor.

Each later issue adds its own rows in its own pull request: tasks and clocks in "Replace the hand-placed main-queue hops with main-actor tasks" and "Move each service's state into its handler, and make a request one task", the continuation in "Have the spec driver wait for the host to settle, not for a fixed time", and the stream in "Run an HTTP request as one task over a stream of transport events".

### Failure rules and thread safety

`LinkInputs.check` refuses any catalog entry with a missing `install_name`, missing or empty `evidence`, or duplicate symbol name across libraries. `scripts/build.roc` fails the build with one sentence naming the target and missing symbol if `libhost.a` references an uncatalogued symbol or an `only` entry mismatches its target.

`Mutex` compiles to an unfair lock (`os_unfair_lock`), so Swift frames beneath Roc on a worker coroutine must never hold a `Mutex` across a call into Roc (rule 13, enforced by `Build.park_check` over `_os_unfair_lock_lock`). On an audio render thread, callers must use `withLockIfAvailable` rather than blocking `withLock`.

## Modelling

Quint: no state machine; the catalog is data.

roc-star: `scripts/link_inputs.roc` and `scripts/src/LinkInputs.roc` do not change, since a library with a new install name is a row like any other. When `tests/star/scripts/correctness.roc` (from "Check pure Roc with roc-star correctness and performance suites") covers the stub writer, include install names with an underscore after `libswift` (such as `/usr/lib/swift/libswift_Concurrency.dylib`) and check that generated TAPI stubs contain both `arm64-macos` and `x86_64-macos` targets, exact symbol lists, and deterministic output across symbol permutations.

## Tests

The `scripts` stage regenerates the stubs and checks `LinkInputs` `expect`s, and the `matrix` stage links every example against them. Because `libhost.a` uses no new concurrency symbols yet, building the host before and after this change must produce byte-identical `libhost.a` files (`blueprint run build -- host --reproduce`), proving the stubs are not an input to the host build and unused symbols cause no harm beyond an expected `unused` warning until the Swift 6 PR links them.

## Documentation

- `host/PROVENANCE.md`, "Where the catalog's facts come from": the rule about the `Swift` module name vs `stdlib/public/Concurrency` and `stdlib/public/Synchronization` directory evidence.
- `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" (explanation): the two libraries and why the directory of a declaration, not its mangled module, says which exports it.
- `docs/conventions.adoc`, "Constraints to build with" (reference): which concurrency constructs have their symbols in the catalog, and that a new one is a catalog edit in the pull request that first uses it.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: the catalog is data and no app's code changes.

## Acceptance Criteria

- [ ] `host/interfaces.json` adds `/usr/lib/swift/libswift_Concurrency.dylib` (7 symbols) and `/usr/lib/swift/libswiftSynchronization.dylib` (3 symbols), plus the 2 `libswiftCore` symbols (`Swift.Error` protocol descriptor and `_typeName(_:qualified:)`), each with `swiftlang/swift` source file evidence.
- [ ] `host/PROVENANCE.md` documents the declaration-directory rule distinguishing `libswift_Concurrency` and `libswiftSynchronization` symbols mangled under `Swift` from `libswiftCore`.
- [ ] `LinkInputs.check` accepts the updated catalog and `scripts/link_inputs.roc` generates valid TAPI `.tbd` stubs for `arm64-macos` and `x86_64-macos`.
- [ ] `blueprint run build -- host --reproduce` produces byte-identical `libhost.a` archives for both `arm64mac` and `x64mac`, and `blueprint run check` passes (`pins`, `scripts`, `build`, `matrix`, `bundle`).
- [ ] `docs/architecture-build.adoc` and `docs/conventions.adoc` are updated and `blueprint run docs` builds without broken links or warnings.

## References

- swiftlang/swift, branch `release/6.2`: `stdlib/public/Concurrency/CMakeLists.txt:230`, `CMakeLists.txt:581`, `include/swift/Runtime/Concurrency.h:979`, `:1005`, `:1052`, `stdlib/public/Concurrency/MainActor.swift:20-21`, `stdlib/public/Synchronization/CMakeLists.txt`.
- `host/PROVENANCE.md`; `host/interfaces.json`, the `libswiftCore`, `libswiftFoundation` and `libswiftDispatch` entries, whose evidence already cites the host's autolink directives.
- Swift's ABI mangling, `docs/ABI/Mangling.rst`, for the `Sc` substitutions of the concurrency module.
