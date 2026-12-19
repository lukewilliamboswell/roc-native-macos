---
title: Collect the AppKit-free logic in host/core and compile it alone
area: host-refactor
kind: refactor
size: M
depends_on: ["Move the host's Swift files into directories by concern", "Read the host's ROC_* variables once, into one Settings value", "Unit-test the Swift host in the check gate", "Check host state machines with Quint models in the gate"]
needs_roc_signals_release: no
touches: [host/core/ (new), host/app/Model.swift, host/app/Boot.swift, host/window/Keys.swift, host/effects/Files.swift, host/effects/Http.swift, host/driver/Spec.swift, host/workers/Workers.swift, host/tests/, models/handle_table.qnt, scripts/build.roc, scripts/src/Build.roc, docs/architecture.adoc, docs/contributing.adoc, docs/conventions.adoc]
---

A contributor can test the host's decoding and bookkeeping without a window, and the compiler stops that code from reaching AppKit. Today 29 of the host's 34 files import AppKit, and the code that needs none of it is spread among them: the command reader sits with the node tree (`host/Model.swift:7-46`), the key tables with the key monitor (`host/Keys.swift:9-125`), the handle table with the open panel (`host/Files.swift:61-170`). The host also writes little-endian bytes in five ways: `put32`, `put64` and `putStr` (`host/Boot.swift:213-224`), `Bytes` (`host/Files.swift:558`), `Array.append(u32:)` (`host/Http.swift:373`), `Host.appendStr` (`host/Keys.swift:184`) and `encodeStr` (`host/Workers.swift:911`), with the same loop written out again at `host/Host.swift:441`, `host/Effects.swift:23` and `host/Simulated.swift:88`.

## Host work

These move to `host/core/`, one file each under the name of its type, with their code unchanged:

- `Reader`, and one `Wire` writer that the five families above become. The bytes written are the same.
- `Keymap` and the key tables.
- `Declarations`, the decoder of the boot sections (`host/Boot.swift:10-41`).
- `HttpRequest` and `HttpFailure`, the request's decoding and the payloads of its answers (`host/Http.swift`, above line 103).
- `SpecSteps.Line` and the splitting, escaping and unescaping of a step's fields (`host/Spec.swift:20-66`).
- `HandleTable`, once "Give the host's handle table a kind for each resource" has given a slot a kind and a small protocol in place of the closed `Held` enum (`host/Workers.swift:368`). The table then names neither a file nor a builder and moves as it is. If this issue lands first, the table stays in `host/effects/Files.swift` and that issue moves it. The table is a value its owner holds: the page's, or one worker instance's. It reads nothing from the thread and asks the runtime nothing, so it is the same type when an instance runs on a coroutine; finding the running instance's table is `WorkerContext.current`'s work, outside core.
- `PrepKey` (`host/Workers.swift:772-780`).
- `Settings`, already there.

Code in core imports Foundation, and uses the generated glue for `RocBoxU64`. It stops through `fatal`, which stays in `host/abi/Runtime.swift` because it shows an alert.

The build proves the boundary twice. A pure function in `scripts/src/Build.roc` reads each core file's `import` lines and fails in one sentence on any module but Foundation. Then `swiftc -typecheck` compiles `host/core/*.swift` with `host/RocGlue.swift`, the generated `host/roc_swift_abi.h` as its bridging header and a shim of about ten lines, `host/tests/CoreShim.swift`, that supplies `fatal` and an empty `RocHosted`. A core file that names `Host`, `Node` or any view fails there. So does one that names a function of the Zig runtime, because the typecheck is given the generated header alone and not `host/bridging.h`. Compiling and linking `Reader` and `Keymap` this way with a test `main` took 1.2 seconds, so the step costs the build about that.

`PortDeclaration` and the JSON reader in `host/Ports.swift` are pure too and are left where they are: "Take roc-signals engine 0.10.0 and own the platform's services" deletes that file.

Three more things stay out, each for a later issue. `Node` holds its `NSView` (`host/Model.swift:60-184`). `Scene.parse` calls `Host.color`, which answers an `NSColor` (`host/Drawing.swift:34-110`). The look grammar in `host/Views.swift` builds `NSColor` and `NSFont` values as it parses.

One Swift module remains. A second module for core would need `-emit-module`, a second archive member list and `public` on everything, and it would change `libhost.a`'s symbols; the typecheck gives the same guarantee for one extra compiler run.

## Modelling

Quint: `HandleTable` is the one state machine among the moved types, and its model is `models/handle_table.qnt`, written in "Check host state machines with Quint models in the gate" and validated from captures, because a worker instance's table is used off the main thread. "Give the host's handle table a kind for each resource" extends it with kinds and `update`. This issue changes none of the table's transitions and none of the places they are recorded, so the model changes only in the path its header comment names. `host/tests/HandleTableModelTests.swift` then compiles against `host/core/` and the shim alone, which is the proof that the table needs nothing from the page or a worker.

The other moved types are functions of their input and have no model.

roc-star: `tests/star/scripts/correctness.roc`, from "Check pure Roc with roc-star correctness and performance suites", gains a target for the import check in `scripts/src/Build.roc`; until that issue lands the check has `expect`s only. Over generated source text, the check passes exactly when every `import` line names Foundation, and a comment or a string that contains the word `import` does not trip it. No performance suite.

## Tests

No spec or dump changes; the wire writer's bytes are covered by every spec that sends an event. `host/tests/` gains the cases "Unit-test the Swift host in the check gate" lists for `Reader`, `Declarations` and `SpecSteps`, now against files that compile without the host, and adds: `Wire` round trips through `Reader` for each width and for strings with multi-byte characters; `Keymap` for the key codes and the modifier masks of a `Ui.shortcut`; `HttpRequest` for a request with no headers, one with a body and a truncated one, which stops with `command stream truncated`.

## Documentation

- `docs/architecture.adoc`, "Host structure" (explanation): rule 5 loses its mark, and "The directories" gains the `host/core/` row with the list above.
- `docs/contributing.adoc`, "Change the host" (how-to): where pure code goes and what the build's two checks report. "Build the platform" lists the typecheck among the Host step's parts.
- `docs/conventions.adoc`, "Where things go" (reference): the line for `host/core/`.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes.

## Open questions

- Whether `fatal` should be split so that core owns the sentence and the exit, and the app adds the alert through a hook. I recommend leaving it whole: the shim is ten lines, and a hook would be a second way to fail.

## References

- `roc-native-windows/docs/architecture.adoc`, "Standing rules": "New pure logic lands in a workspace crate, never in the `cdylib`." `roc-native-windows/host/crates/host-handles` and `roc-native-windows/models/host_handles.qnt` are the precedent for the table and its model.
- `roc-native-windows/models/README.md`, "Models and crates": one model, one crate, one property test.
- "Unit-test the Swift host in the check gate" (tooling): the runner, the child-process rule for `fatal`, `host/tests/`.
