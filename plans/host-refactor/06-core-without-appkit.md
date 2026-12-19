---
title: Collect the AppKit-free logic in host/core and compile it alone
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern", "Read the host's ROC_* variables once, into one Settings value", "Give the host's handle table a kind for each resource", "Unit-test the Swift host in the check gate", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/core/ (new), host/app/Host.swift, host/app/Model.swift, host/app/Boot.swift, host/window/Keys.swift, host/effects/Effects.swift, host/effects/Files.swift, host/effects/Http.swift, host/driver/Spec.swift, host/driver/Simulated.swift, host/workers/Workers.swift, host/tests/, models/handle_table.qnt, scripts/build.roc, scripts/src/Build.roc, docs/architecture.adoc, docs/contributing.adoc, docs/extending.adoc, docs/conventions.adoc]
---

A contributor can test the host's decoding and bookkeeping without a window, and the compiler stops that code from reaching AppKit. Today 29 of the host's 34 files import AppKit, and the code that needs none of it is spread among them: the command reader sits with the node tree (`host/app/Model.swift:7-46`), the key tables with the key monitor (`host/window/Keys.swift:9-125`), the handle table with the open panel (`host/effects/Files.swift:61-170`). The host also writes little-endian bytes in five ways: `put32`, `put64` and `putStr` (`host/app/Boot.swift:213-224`), `Bytes` (`host/effects/Files.swift:558`), `Array.append(u32:)` (`host/effects/Http.swift:373`), `Host.appendStr` (`host/window/Keys.swift:184`) and `encodeStr` (`host/workers/Workers.swift:911`), with the same loop written out again at `host/app/Host.swift:441`, `host/effects/Effects.swift:23` and `host/driver/Simulated.swift:88`.

## Host work

These move to `host/core/`, one file each under the name of its type, with their code unchanged except for the consolidated `Wire` writer and bounds safety in `Reader`:

- `Reader` (`host/core/Reader.swift`), guarding `Reader.raw(_ n: Int)` against overflow (`guard n >= 0, n <= bytes.count - at else { fatal("command stream truncated") }`), using a zero-copy `ArraySlice<UInt8>` (`bytes[at..<(at + n)]`) passed directly to `String(decoding:as:)` in `Reader.str()` instead of allocating an intermediate `[UInt8]` via `raw(_:)`, and one `Wire` writer (`host/core/Wire.swift`: `putU16`, `putU32`, `putU64`, `putI64`, `putStr` with `u32` UTF-8 byte count) that replaces the five ad-hoc writers and three shift loops above with identical wire bytes.
- `Keymap` and the key tables (`host/core/Keymap.swift`).
- `Declarations` (`host/core/Declarations.swift`), the decoder of the boot sections (`host/app/Boot.swift:10-41`), rejecting unknown section tags or truncated streams via `fatal`.
- `HttpRequest` and `HttpFailure` (`host/core/HttpRequest.swift`, `host/core/HttpFailure.swift`), the request's decoding and failure payloads (`host/effects/Http.swift`, above line 103).
- `SpecSteps.Line` and the splitting, escaping and unescaping of a step's fields (`host/core/SpecSteps.swift`, from `host/driver/Spec.swift:20-66`).
- `HandleTable` (`host/core/HandleTable.swift`), once "Give the host's handle table a kind for each resource" has given a slot a kind and `HeldResource` in place of the closed `Held` enum (`host/workers/Workers.swift:368`). The table then names neither a file nor a builder and moves as it is.
- `PrepKey` (`host/core/PrepKey.swift`, from `host/workers/Workers.swift:772-780`).
- `Settings`, already in `host/core/Settings.swift`.

Code in `host/core/` imports `Foundation` and `Synchronization` only (the latter needed for `Mutex<State>` in pure core types once Swift 6 lands), and uses the generated glue for `RocBoxU64`. It stops through `fatal`, which stays whole in `host/abi/Runtime.swift` because it shows an alert; `host/tests/CoreShim.swift` supplies a 10-line test `fatal` and an empty `RocHosted` for the standalone typecheck rather than splitting `fatal` into a separate hook.

The build proves the boundary twice. A pure function `Build.core_import_check` in `scripts/src/Build.roc` reads each file in `host/core/*.swift`, ignores comments (`//`, `/* ... */`) and string literals, and fails in one sentence naming the file and module on any `import` other than `Foundation` or `Synchronization`. Then `swiftc -typecheck` compiles `host/core/*.swift` with `host/RocGlue.swift`, `host/tests/CoreShim.swift`, and the generated `host/roc_swift_abi.h` alone as its bridging header (never `host/bridging.h` from "Build the Zig worker runtime on zio into libhost.a"). Once M2 adopts Swift 6 (`host-refactor/08`), `scripts/build.roc` passes `-swift-version 6 -warnings-as-errors` to this standalone `host/core/*.swift` `swiftc -typecheck` invocation as well so `host/core/` stays checked under the same strict concurrency and warning rules as the full host. A core file that names `Host`, `Node`, any view, or any `zl_*` Zig runtime symbol fails at compile time. Compiling and linking `Reader` and `Keymap` this way with a test `main` took 1.2 seconds, so the step adds about that to the build.

`PortDeclaration` and the JSON reader in `host/effects/Ports.swift` are pure too and are left where they are: "Take roc-signals engine 0.10.0 and own the platform's services" deletes that file.

Three more things stay out, each for a later issue. `Node` holds its `NSView` (`host/app/Model.swift:60-184`). `Scene.parse` calls `Host.color`, which answers an `NSColor` (`host/drawing/Drawing.swift:34-110`). The look grammar in `host/window/Views.swift` builds `NSColor` and `NSFont` values as it parses.

One Swift module remains. A second module for core would need `-emit-module`, a second archive member list and `public` on everything, and it would change `libhost.a`'s symbols; the typecheck gives the same guarantee for one extra compiler run.

## Modelling

Quint: `HandleTable` is the one state machine among the moved types, and its model is `models/handle_table.qnt`, written in "Check host state machines with Quint models in the gate" and validated from captures, because a worker instance's table is used off the main thread. "Give the host's handle table a kind for each resource" extends it with kinds and `update`. This issue changes none of the table's transitions and none of the places they are recorded, so the model changes only in the path its header comment names. `host/tests/HandleTableModelTests.swift` then compiles against `host/core/` and the shim alone, which is the proof that the table needs nothing from the page or a worker.

The other moved types are functions of their input and have no model.

roc-star: `tests/star/scripts/correctness.roc`, from "Check pure Roc with roc-star correctness and performance suites", gains a target for the import check in `scripts/src/Build.roc`; until that issue lands the check has `expect`s only. Over generated source text, the check passes exactly when every `import` line names `Foundation` or `Synchronization`, and a comment or a string that contains the word `import` does not trip it. No performance suite.

## Tests

No spec or dump changes; the wire writer's bytes are covered by every spec that sends an event. `host/tests/` gains the cases "Unit-test the Swift host in the check gate" lists for `Reader`, `Declarations` and `SpecSteps`, now against files that compile without the host, and adds: `Wire` round trips through `Reader` for each width and for strings with multi-byte characters; `Keymap` for the key codes and the modifier masks of a `Ui.shortcut`; `HttpRequest` for a request with no headers, one with a body and a truncated one, which stops with `command stream truncated`.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): rule 5 loses its mark, and "The directories" gains the `host/core/` row with the list above.
- `docs/extending.adoc`, "Change the host" (how-to): where pure code goes and what the build's two checks report.
- `docs/contributing.adoc`, "Build the platform" (how-to): lists the core `-typecheck` step among the Host step's parts.
- `docs/conventions.adoc`, "Where things go" (reference): the line for `host/core/`.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes.

## Decisions

- **Allow `Synchronization` alongside `Foundation` in `host/core/`**: Admitting `import Synchronization` in `Build.core_import_check` lets pure core types use `Mutex<State>` and `Atomic` without pulling in AppKit or C concurrency wrappers.
- **Zero-copy `Reader.str()` via `ArraySlice<UInt8>`**: Slicing `bytes[at..<(at + n)]` directly into `String(decoding:as:)` avoids an intermediate `[UInt8]` allocation on every decoded wire string.
- **Match host compiler flags in standalone core typecheck**: Passing `-swift-version 6 -warnings-as-errors` to `swiftc -typecheck` once M2 enables Swift 6 keeps `host/core/` under the same strict concurrency and deprecation checks as `libhost.a`.

## Acceptance Criteria

- [ ] `Reader`, `Wire`, `Keymap`, `Declarations`, `HttpRequest`, `HttpFailure`, `SpecSteps.Line`, `HandleTable`, `PrepKey`, and `Settings` live in `host/core/` importing `Foundation` and `Synchronization` only, with all five ad-hoc byte writers replaced by `Wire`, `Reader.raw(_:)` guarded against integer overflow, and `Reader.str()` decoding `ArraySlice<UInt8>` (`bytes[at..<(at + n)]`) directly via `String(decoding:as:)` without an intermediate `[UInt8]` copy.
- [ ] `Build.core_import_check` (with `expect`s and `tests/star/scripts/correctness.roc` property checks) admits only `Foundation` and `Synchronization` while ignoring comments and strings, and `scripts/build.roc` runs `swiftc -typecheck` on `host/core/*.swift` with `host/RocGlue.swift`, `host/roc_swift_abi.h`, and `host/tests/CoreShim.swift` (passing `-swift-version 6 -warnings-as-errors` once M2 enables Swift 6).
- [ ] `host/tests/HandleTableModelTests.swift`, `ReaderTests.swift`, `WireTests.swift`, `KeymapTests.swift`, and `HttpRequestTests.swift` compile and pass against `host/core/` (including truncated stream, multi-byte UTF-8, and empty-header cases).
- [ ] `blueprint run check` (including `scripts`, `build`, `host-tests`, `models`, `examples`) and `blueprint run docs` pass with no spec or dump changes.
- [ ] `docs/architecture.adoc`, `docs/extending.adoc`, `docs/contributing.adoc`, and `docs/conventions.adoc` are updated.

## References

- `roc-native-windows/docs/architecture.adoc`, "Standing rules": "New pure logic lands in a workspace crate, never in the `cdylib`." `roc-native-windows/host/crates/host-handles` and `roc-native-windows/models/host_handles.qnt` are the precedent for the table and its model.
- `roc-native-windows/models/README.md`, "Models and crates": one model, one crate, one property test.
- "Unit-test the Swift host in the check gate" (tooling): the runner, the child-process rule for `fatal`, `host/tests/`.
