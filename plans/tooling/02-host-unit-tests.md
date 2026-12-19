---
title: Unit-test the Swift host in the check gate
area: tooling
kind: tooling
size: M
depends_on: []
needs_roc_signals_release: no
touches: [host/tests/ (new), host/Main.swift (new), host/App.swift, host/Runtime.swift, scripts/host_tests.roc (new), scripts/src/Build.roc, scripts/check_all.roc, Blueprint.roc, .github/workflows/ci.yml, docs/contributing.adoc, docs/conventions.adoc]
---

A contributor who changes the handle table or the command reader runs `blueprint run check -- host-tests` and learns in under a minute whether its rules still hold, without building an app. Today the host has no test of its own: 12,803 lines of Swift in `host/` are exercised only through the examples' specs, which need a Roc app, a window and a full build for each case. A spec cannot reach a stale file handle, a full handle table, a truncated command or a worker that dies mid-job except by writing a Roc app that provokes it, and most of the host's `fatal` paths have no test at all. The repository's `tests/` holds one build-matrix fixture.

## Host work

### How the tests are built

The host has no Xcode project and no Swift package: `scripts/build.roc` compiles `host/*.swift` to objects with the pinned `swiftc` (`scripts/src/Build.roc:101-117`) and archives them. The tests follow that shape and add no project file.

- Test sources live in `host/tests/*.swift`. They are compiled with the host's own sources into one module, so a test reads `internal` declarations with no `@testable import`: `swiftc -target <this Mac> -Onone -g -parse-as-library -import-objc-header host/roc_swift_abi.h -o build/host-tests/runner <host sources> <test sources>`. `build/host-tests/` is ignored by `.gitignore` under `build/` and never committed.
- The host's `@main` (`host/App.swift:124-126`) moves to a file of its own, `host/Main.swift`, which the test build leaves out. The tests' entry is their own `@main`.
- The program is linked by `swiftc` against the Xcode SDK, as any Mac program is. A system library the host links, such as SQLite at `/usr/lib/libsqlite3.dylib`, is the same library in a test as in an app. It is never shipped and is no linker input of the platform, so the catalog and `host/PROVENANCE.md` do not apply to it; the `build` stage still links every example against the generated stubs.
- The ten entry points a Roc app defines (`roc_engine_init` and the rest, `host/roc_swift_abi.h:79-88`) are supplied by `host/tests/engine_stub.c`, where each one records its call into a bounded buffer (4,096 entries, reset before each case) and returns what the test set. The host's own exports (`roc_alloc`, `roc_task_*`) are the real ones.
- The same Xcode check that guards the host build runs first, so the tests never compile under another Swift.

The runner is about 60 lines in `host/tests/Runner.swift`: named cases, `PASS`/`FAIL` lines with the file and line of a failed check, and exit status 1 when any failed. It accepts four CLI modes:
- no arguments: runs every registered case in deterministic sorted order;
- `--list`: prints `<Suite>.<case>` one per line and exits 0;
- `--filter <substr>`: runs matching `<Suite>.<case>` names, failing with exit status 1 and a clear message if zero cases match;
- `--case <Suite>.<case>`: runs exactly one case in-process (used by child invocations for `fatal` cases, never spawning another child, which prevents fork recursion). Fails with exit status 1 if not found.

Where tests live, for this issue and every later one:

- `host/tests/<Subject>Tests.swift` holds the cases for one type or one concern: `HandleTableTests.swift`, `ReaderTests.swift`.
- `host/tests/<Name>ModelTests.swift` holds a Quint model's walk and replay, where `<Name>` is the model's file name in camel case: `models/handle_table.qnt` has `HandleTableModelTests.swift`.
- Each file declares one `enum` named as the file, with `static let cases: [Case]`. `scripts/host_tests.roc` discovers `host/tests/*.swift` sorted lexicographically, verifies no duplicate case or enum names, writes `build/host-tests/Cases.swift` naming every such enum deterministically, and compiles it with the rest, so two issues that each add a file never edit a shared list.
- Shared pieces are `Runner.swift`, `engine_stub.c` and, for traces, `ItfTrace.swift`. Recorded inputs sit under `host/tests/corpus/`.
- The directory is flat. The build compiles every `.swift` file in it.

A case that must end in `fatal` runs in a child: the runner starts itself with `--case <Suite>.<case>` under a 10-second timeout, captures standard error via a pipe, kills the child on timeout, and requires exit status 1 (rejecting exit 0 or signal termination such as `SIGABRT`/`SIGSEGV`) plus the `roc-native-macos:` sentence and expected message substring on standard error (`host/Runtime.swift:117-131`). Before running any test (both in parent and `--case` child runs), `host/tests/Runner.swift` initializes `Settings(alerts: false)` (or disables `fatal`'s alert toggle before `host-refactor/04` extracts `Settings`) so child-process `fatal` tests executing on the main thread never invoke `NSAlert().runModal()` without an initialized `NSApplication`.

### Script types and argument planning

`scripts/host_tests.roc` parses CLI arguments with a closed mode union and pure builder functions in `scripts/src/Build.roc`:

```roc
## What the host test runner was asked to do.
Mode : [RunAll, Filter(Str), ListOnly, TraceDir(Str)]

## Parse CLI flags passed after `--` to `scripts/host_tests.roc`.
parse_mode : List(Str) -> Try(Mode, [UnknownFlag(Str), MissingFilter, MissingTraceDir, UnexpectedArg(Str)])
```

`Build.host_test_args` takes `{ target : HostTarget, host_sources : List(Str), test_sources : List(Str), output : Str }` (record argument per style rules for >=3 inputs) and sorts source paths deterministically. `Build.cases_swift` takes sorted enum names and generates `build/host-tests/Cases.swift`, failing with `DuplicateSuiteName(Str)` if two files declare the same enum name.

### The first tests

These need no change to the code under test:

| Under test | Cases |
|---|---|
| `Reader` (`host/Model.swift:7-46`) | each width and a string round-trip; a short buffer stops with "command stream truncated" |
| `HandleTable` (`host/Files.swift:61-160`) | a minted token resolves; a slot's earlier token is stale once the slot is reused; the 65th `mint` answers nil (`host/Files.swift:47`); `route` answers false for an address outside the table and stops on one inside it that is not live; `drainReleased` answers each release once |
| `Declarations` (`host/Boot.swift:10`) | the section decoder against bytes from a recorded boot |
| `Template` (`host/Model.swift:187`) | holes and their kinds from a recorded template |
| `SpecSteps` (`host/Spec.swift:20-66`) | lines split into step number, verb and fields; `escape` and `unescape` round-trip a tab, a newline and a backslash |

These land with this issue, against the host as it stands, so nothing here waits for a refactor. Later tests need more, which the host-refactor area's issues provide: "Collect the AppKit-free logic in host/core and compile it alone", "Read the host's ROC_* variables once, into one Settings value" and "Split Host into the app's engine side and a WindowHost per window". What testing needs from them:

- decoding a batch into commands apart from applying them, where today one switch on `Host` does both (`host/Host.swift:228`);
- a `Host` that can be made without a Roc program and a window, so a test can apply commands to it and read `dumpWindow()`;
- the worker pool's bookkeeping (`WorkPool`, `host/Workers.swift:826-860`: its queue, slots, jobs and counters) as a type that takes decisions without starting a thread, with the threads behind it;
- the HTTP flight table and its limits (`host/Http.swift:27-33`, `host/Http.swift:106`) drivable with a transport the test supplies, which `HttpTransport` (`host/Http.swift:211`) already half provides;
- environment readings (`ROC_WORKERS`, `ROC_MAX_FILE_BYTES` and the rest) passed in at construction, where today they are read from the process at first use (`host/Workers.swift:832-840`).

### The stage

`scripts/host_tests.roc` builds and runs the program, and `check` gains a `host-tests` stage after `build` (`scripts/check_all.roc:130-142`), so CI on `macos-15` runs it for the runner's architecture. `Blueprint.roc` names it as a task.

## Modelling

Quint: none. This issue adds no state machine to the host; it builds the test program in which "Check host state machines with Quint models in the gate" replays its traces.

roc-star: none. The only Roc here is `scripts/host_tests.roc`, whose argument planning has `expect`s like `Build.swiftc_args`.

## Tests

The `host-tests` stage runs the Swift suite above, plus negative runner self-checks:
- a failing check runs in a child process and must exit 1 with its file and line;
- an unmatched `--filter` must exit 1 with a diagnostic sentence;
- a `fatal` case that exits 0 or crashes with a signal instead of calling `fatal` fails the child-process assertion.

`scripts/src/Build.roc` has top-level `expect`s (each with a `##` doc comment, checked in `scripts`) covering `Build.host_test_args` sorting/flags, `Build.cases_swift` generation, duplicate suite rejection, and `parse_mode` negative cases (`--filter` missing value, unknown flag). Nothing needs a network, a device, or a Roc app.

## Documentation

- Pre-M1 #16 (`docs/contributing.adoc`): add a new how-to, "Testing the host", after "Driving an app" (where tests live, the child-process rule for `fatal`, `--filter`/`--list`, and that host changes unreachable by specs need a unit test); add `host-tests` to "The check gate" and `test-host` to "Blueprint tasks".
- Post-M1 #16 (`plans/foundation/11-organise-the-manual.md`, governed by `plans/README.md`): "Testing the host" moves to `docs/checking.adoc`, and "The check gate" and "Blueprint tasks" move to `docs/conventions.adoc`.
- `docs/architecture.adoc`: nothing changes.
- Release notes: none; nothing an app author sees changes.

## Examples

None. No example changes.

## Decisions

- **Single `-Onone` compile vs incremental object linking**: Build `build/host-tests/runner` with one `-Onone -g` `swiftc` invocation over host and test sources. Only switch to caching precompiled host `.o` files if the single compile exceeds 60 seconds in CI.
- **Minimal `Runner.swift` vs XCTest / Swift Testing**: Use the ~60-line `Runner.swift` without `.xctest` bundles or package manifests. Cases are plain synchronous functions, so migrating later is mechanical if a feature is needed.
- **Disable AppKit alerts unconditionally in `Runner.swift`**: Initialize `Settings(alerts: false)` before running any test so main-thread child-process `fatal` tests write to stderr and `exit(1)` cleanly without ever calling `NSAlert().runModal()` in a process that never initialized `NSApplication`.

## Acceptance Criteria

- [ ] `host/Main.swift` holds `@main` for shipped apps and is excluded from `build/host-tests/runner`, while `host/tests/Runner.swift` provides `@main`, initializes `Settings(alerts: false)` before running any test (preventing `NSAlert().runModal()` without `NSApplication` in child `fatal` runs), `--list`, `--filter`, `--case`, and 10-second child timeouts for `fatal` tests.
- [ ] `host/tests/engine_stub.c` implements all ten `roc_engine_*` symbols (`host/roc_swift_abi.h:79-88`) with a bounded 4,096-entry call log reset between cases.
- [ ] `scripts/host_tests.roc` discovers `host/tests/*.swift`, generates deterministic `build/host-tests/Cases.swift`, verifies the pinned Xcode first, and compiles/runs with `-Onone -g`.
- [ ] Unit tests in `host/tests/` cover all cases listed for `Reader`, `HandleTable` (including stale token, 65th `mint` nil, `route` outside/dead, `drainReleased`), `Declarations`, `Template`, `SpecSteps`, and negative `Runner` self-checks (including child `fatal` stderr and exit-code checks).
- [ ] `expect` tests with `##` doc comments in `scripts/src/Build.roc` / `scripts/host_tests.roc` cover `parse_mode`, `host_test_args`, and `cases_swift` (including negative cases).
- [ ] `docs/contributing.adoc` (moving to `docs/checking.adoc` and `docs/conventions.adoc` in M1 #16) documents host testing, the `host-tests` gate stage, and the Blueprint task.
- [ ] `blueprint run check -- host-tests`, `blueprint run check -- scripts`, and `blueprint run check` pass on macOS with zero committed build artifacts under `build/`.

## References

- `roc-native-windows/docs/contributing.adoc`, "Check a pull request" and the host crates' tests under `roc-native-windows/host/tests/`
- `docs/contributing.adoc`, "The pinned Xcode" and "The check gate"
