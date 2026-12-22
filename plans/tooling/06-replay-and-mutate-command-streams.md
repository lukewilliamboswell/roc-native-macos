---
title: Replay recorded command streams in the host's tests, and mutate them
area: tooling
kind: tooling
size: M
depends_on: ["Unit-test the Swift host in the check gate", "Split Host into the app's engine side and a WindowHost per window", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [host/app/Host.swift, host/app/Model.swift, host/core/Reader.swift, host/observe/ObserveSchema.swift, host/observe/ObserveRecords.swift, host/window/WindowHost.swift, host/driver/Spec.swift, host/driver/Dump.swift, host/tests/, scripts/host_tests.roc, scripts/check_all.roc, observatory/queries/health.sql, docs/captures.adoc, docs/tool.adoc, docs/checking.adoc, docs/architecture.adoc]
---

The host's tests apply the command batches a real app sent, with no Roc program in the process, and check the window that results. They then damage those batches thousands of ways and check that the host either applies each one or stops with a sentence. Today `Host.apply` decodes protocol `26` command streams (`host/app/Host.swift`), where a truncated buffer stops with `"command stream truncated"` (`host/core/Reader.swift`) and an unknown node with `"command names unknown node"`, while several indices read from the stream remain unchecked (such as hole indices, where an out-of-range index causes a Swift array trap with no sentence). Repository rules require unknown or malformed commands to fail through `fatal` with a clear sentence, never a trap.

The engine lives in the same process and is trusted, so these tests check that invariant and version-mismatch handling rather than an untrusted security boundary.

## Host work

**The batches come from captures.** The recorder already sees each batch, because it counts its bytes for the turn. At `full` detail, a spec run also keeps the bytes: a table `command_batches` with the turn, the batch's place in it and the bytes as a blob, and a row with the window's dump at the end of each spec. A recording outside a spec never keeps them, because they hold what a person sees. `health` shows their share of the file. So there is no second format, no setup line and no directory of recordings.

The `host-tests` stage records one spec of each of four apps this way: Counter (`examples/counter`, small tree), To-Do (`examples/todos`, list rows and templates), `tests/apps/builders` (every control), and `tests/apps/files` (files and saves). The captures are results of the stage, kept in `build/` while the inputs are the same, and nothing is committed. A test that compared a fresh recording with a committed one would only say that an app or the engine had changed, which the apps' own specs say better.

Two test suites run against these captures under `host-tests` (plain, ASan, and TSan). They read them with the SQLite that the host links.

For replay, a `Host` initialized with the engine stub (`HostSplitTests`) applies the recorded batches in order, and `WindowHost.dumpWindow()` (`host/driver/Dump.swift`) must match the dump in the same capture verbatim.

For mutation, a seeded mutator takes a recorded batch and applies a single change: truncating at an arbitrary byte, flipping a byte, replacing an opcode (including legacy opcodes `13, 15, 16, 17, 19, 20, 27` and unknown opcodes `>= 34`), setting a node id, template id, `SERVICE_FX` / `SERVICE_CMD` kind, handle token, or hole index to boundary values (`0`, `0xFFFF_FFFF`, `Int.max`), invalid UTF-8 sequences in strings, or splicing bytes from another batch. Because `fatal` terminates the process, each mutated batch runs in a child process (with a 2-second timeout and `ASAN_OPTIONS=abort_on_error=1` / `TSAN_OPTIONS=halt_on_error=1`) and must either exit `0` or exit `1` with stderr starting with `roc-native-macos:`. Any signal trap (`SIGTRAP`, `SIGILL`, `SIGSEGV`, `SIGABRT`), sanitizer error, or hang past 2 seconds fails the test and prints the seed and the damaged command. Once fixed, that command joins `host/tests/MalformedCommandTests.swift` as a short case of its own, written with the test's own encoder, which says what is wrong with it. The seed is fixed in `check`; `scripts/host_tests.roc -- --seed N --mutations N` runs larger campaigns (defaulting to a fast child-process batch in `check` until a non-fatal decoder value path exists).

`libFuzzer` is unavailable because the pinned Xcode `swiftc` rejects `-sanitize=fuzzer` for macOS.

Every trap uncovered by mutation becomes a bounds-checked read in `Reader.swift` / `Host.swift` calling `fatal` (such as validating hole indices, template existence, UTF-8 validity where required, and length bounds before allocation). No new system symbol joins `host/interfaces.json`.

## Modelling

Quint: none. Decoding a command batch is a deterministic `@MainActor` function of its bytes and node table, with nothing interleaving; `models/turn_queue.qnt` (`host-refactor/09`) models when batches are applied.

roc-star: none in this repository. The encoder is roc-signals' engine, which carries its own suites.

## Tests

The replay tests, the malformed command cases, and seeded mutation campaign run in `blueprint run check -- host-tests`, including under ASan and TSan (`tooling/05`). No network, device, or window interaction is needed beyond what specs already use.

## Documentation

- `docs/checking.adoc`, "Testing the host" (how-to): how to reproduce a mutation failure from its seed and add its case. `docs/captures.adoc` (reference): `command_batches` and the dump of a spec, and `docs/tool.adoc`: what `full` adds for a spec.
- `docs/architecture.adoc`, "Effects and threads" / command stream (explanation): every malformed command ends in a `fatal` sentence rather than a trap, and how the replay and mutation tests enforce it.
- Release notes: none.

## Examples

No app changes. The captures are of specs of Counter, To-Do, `tests/apps/builders`, and `tests/apps/files`.

## Decisions

- **Keep worker-instance traffic out of the replay**: Worker instances carry job payloads and service answers rather than UI command streams, and `tests/star/services/` plus `ServiceRequestsModelTests` already fuzz and model worker wire framing.

- **Keep the batches in the capture**: A directory of batches with committed dumps would be a second recorder with its own baselines.

## Performance

- **What can grow:** Commands and bytes in a batch, batches in a capture and mutations in a run. In an app, the new checks must be constant for each index and linear in the bytes read.
- **Record:** The Counter and To-Do specs and the row scenarios in `bench/app` at their three sizes, captured before and after the decoder checks. No new bench.
- **Expected cost:** Turns, commands, views and allocations in an app are unchanged, and each command is still decoded once. Below `full` detail and outside a spec, no batch is kept or copied. At `full` each is copied once, by the writer's queue. The pull request states what replay and mutation add to the gate and a smoke run, in particular the child processes.
- **Look for:** A string validated twice or copied to be checked, a bounds check that scans a table, a child process for each mutation at a count that slows every run, and a batch copied on the main thread before it is queued.
- **Queries:** `turns` (`apply_ns`), `allocations` and `compare`. Read the step times the check prints.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] A capture of a spec at `full` detail has every batch and the final dump, one of a run outside a spec has neither, and the stage records Counter, To-Do, `tests/apps/builders`, and `tests/apps/files`.
- [ ] `host/tests/` replays every recorded batch without Roc and verifies `dumpWindow()` matches the dump of the same capture. No recording is committed.
- [ ] The seeded mutation test (plus `host/tests/MalformedCommandTests.swift`) verifies every mutated batch either succeeds or exits `1` with a `roc-native-macos:` `fatal` sentence (never trapping, hanging >2 s, or tripping ASan/TSan), and unchecked reads in `Host.swift` / `Reader.swift` are replaced with bounds-checked `fatal` diagnostics.
- [ ] `docs/checking.adoc`, `docs/architecture.adoc` and `docs/captures.adoc` are updated; `blueprint run check` passes.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- `roc-native-windows/docs/contributing.adoc` (oracle and fuzz-smoke sections)
- `roc-native-windows/host/src/oracle/` (`smoke.rs`, `shrink.rs`)
