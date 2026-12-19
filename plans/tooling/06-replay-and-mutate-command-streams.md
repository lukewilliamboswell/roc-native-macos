---
title: Replay recorded command streams in the host's tests, and mutate them
area: tooling
kind: tooling
size: M
depends_on: ["Unit-test the Swift host in the check gate", "Split Host into the app's engine side and a WindowHost per window"]
needs_roc_signals_release: no
touches: [host/Host.swift, host/Model.swift, host/Spec.swift, host/tests/, host/tests/corpus/ (new), scripts/host_tests.roc, scripts/check_all.roc, scripts/src/SpecRun.roc, docs/contributing.adoc, docs/architecture.adoc]
---

The host's tests apply the command batches a real app sent, with no Roc program in the process, and check the window that results. They then damage those batches thousands of ways and check that the host either applies each one or stops with a sentence. Today a batch is decoded and applied by one switch over 31 opcodes (`host/Host.swift:228`), which only a running app can feed. A truncated buffer stops with "command stream truncated" (`host/Model.swift:7-46`) and an unknown node with "command names unknown node" (`host/Host.swift:462-465`), but an index read from the stream is used unchecked in places, such as the hole index at `host/Host.swift:397-404`, where a bad value is a Swift array trap with no sentence. The repository's rule is that an unknown command is a fatal error with a clear message, and nothing tests it.

The engine is in the same process and is trusted, so this tests that rule and a mismatch between releases. It is not a security boundary.

## Host work

A spec run can keep the batches the host was handed. The request is a setup line in `ROC_SPEC`, the variable that already carries a run's steps and setup (`cli/Spec.roc:188-196`, `host/Spec.swift:97-117`): `0<TAB>wire-corpus<TAB><dir>` makes the host write every batch to `<dir>/<sequence>.bin`, on the main thread, before applying it. The gate's scripts add the line; no variable is new and no spec form is, since an author has no use for it. The Windows host records the same way with a variable of its own (`roc-native-windows/host/src/wire.rs:88-101`) and keeps its corpus in `roc-native-windows/host/fuzz/corpus/wire_commands`.

`blueprint run examples -- --update` records one spec of each of four apps into `host/tests/corpus/<app>/<spec>/`, with the spec's final dump beside the batches: Counter (`examples/counter`, the small case), To-Do (`examples/todos`, list rows and templates), and the fixtures `tests/apps/builders` (every control, the gallery's cases) and `tests/apps/files` (files and saves, the file inspector's cases). The check fails when a committed corpus differs from a fresh recording, as it does for a spec's recorded dump.

Two tests use the corpus.

Replay: for each recorded run, a `Host` made without a Roc program applies the batches in order, and `dumpWindow()` (`host/Dump.swift:14`) must equal the recorded dump. This is the first test of the views that needs no compiler.

Mutation: a seeded generator takes a recorded batch and makes one change: cut it short, flip a byte, replace an opcode, set a node id or an index to a boundary value, or splice in part of another batch. For each of 2,000 mutations a run, the host must apply the batch or stop through `fatal` with a `roc-native-macos:` sentence. A trap, a hang past two seconds or a sanitizer report fails the test, which prints the seed and writes the batch to `build/host-tests/failures/`. A failure that is fixed keeps its batch under `host/tests/corpus/regressions/`. The seed is fixed in `check`; `scripts/host_tests.roc -- --seed N --mutations N` runs more.

libFuzzer is not available for this: the pinned Xcode's `swiftc` refuses `-sanitize=fuzzer` for macOS.

The replay needs a `Host` that can be made with no Roc program, which "Split Host into the app's engine side and a WindowHost per window" provides with the engine stub. The mutation test also wants a decoder that turns a batch into commands and answers a failure as a value, which no issue provides yet. Until one does, each mutation runs in a child process so that `fatal` can be observed, and the count is a few hundred a run in place of 2,000.

Each trap the mutations find becomes a checked read with a sentence. No new system symbol.

## Modelling

Quint: none. Decoding a batch is a function of its bytes and the node table, with nothing that interleaves; `models/turn_queue.qnt`, which "Split Host into the app's engine side and a WindowHost per window" writes, covers when batches are applied.

roc-star: none in this repository. The encoder is roc-signals' engine, and its suites belong there.

## Tests

The replay and mutation tests above, in the `host-tests` stage and under both sanitizers once "Run the host's unit tests under Thread Sanitizer and Address Sanitizer" lands. They need no network, device or window server beyond what the specs already use.

## Documentation

- `docs/contributing.adoc`, "Testing the host" (how-to): how to record a corpus, how to reproduce a failure from its seed, and when an app joins the corpus.
- `docs/architecture.adoc`, the command stream (explanation): every malformed command ends in a sentence, and the test that holds it.
- Release notes: none.

## Examples

No app changes. The corpus is recorded from the specs of Counter and To-Do as they are, and from the fixtures `tests/apps/builders` and `tests/apps/files`.

## Open questions

- Whether worker instances' traffic is recorded too. A worker has no views; its traffic is jobs and answers as bytes. I'd leave it out until the pool has tests of its own.

## References

- `roc-native-windows/docs/contributing.adoc`, the oracle and fuzz-smoke sections
- `roc-native-windows/host/src/oracle/` (`smoke.rs`, `shrink.rs`)
