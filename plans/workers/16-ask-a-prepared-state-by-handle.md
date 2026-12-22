---
title: Ask a prepared state by handle, without encoding its input again
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, host/core/HandleTable.swift, host/core/PrepKey.swift, host/effects/WorkService.swift, host/workers/JobFiles.swift, tests/apps/workers/, tests/star/services/, docs/background.adoc, docs/services.adoc, docs/architecture-services.adoc]
---

Once this lands, an app can keep any data in a worker and ask it questions,
and a question costs the UI thread only the question. Today each question to
a prepared task encodes the preparation's whole input again
(`PreparedTask.request` in `platform/Worker.roc`), the host copies those
bytes, and it hashes them to find the worker that kept the state
(`host/core/PrepKey.swift`). A `File` crosses as a handle and costs nothing.
Data the page holds costs its full size, on the main thread, for every
question, so the manual has to tell authors to use a file.

## Proposed API

The page hands the input over once and gets a handle. It asks over the
handle.

```roc
## An input the host keeps. Workers that lack its state prepare it from
## there. The host lets it and its states go when the last copy is dropped.
Kept(init) :: { handle : EngineHost.HostHandle }

## Hand a preparation's input to the host.
keep : Preparation(init, state, error), init -> Engine.Ask(Kept(init), [NotGranted, TooDeep, NanKeys, TooManyFiles, TooManyKept({ limit : U64 })])

## A question names what the preparation was given: the input itself, or
## one the host keeps.
Question(init, input) : { init : [Value(init), Kept(Kept(init))], input : input }
```

An app keeps `Kept(init)` in a cell and asks over it. When the data
changes it sends the edits with each question, as `docs/background.adoc`
describes, or keeps a new value and drops the old one.

A digest computed once was the other choice. It saves the hash and not the
encoding or the copy, because a worker without the state still needs the
input, and only the page would have it.

## Host work

- A handle of a new kind names the encoded input and its files, held by the
  page's `HandleTable`. The kind has its own cap and takes a number in
  `docs/wire-numbers.adoc`.
- A work request can name such a handle in place of its input's bytes.
  `PrepKey` is then the preparation's name and the token, so finding the
  state's holder does not depend on the input's size.
- `JobOrder` shares the encoded bytes with the worker that has to prepare
  them. They are immutable, so no copy is made on the main thread.
- Dropping the handle releases the states made from it. That path exists for
  files (`WorkerSchedule.release`).

## Modelling

`models/worker_pool.qnt` already has a key whose file the page releases.
Nothing changes in the pool's rules. `models/handle_table.qnt` gains the
kind's cap.

## Tests

- `tests/apps/workers` keeps a list, asks it two questions and drops it.
  `expect-workers` shows one preparation for both questions and none after.
- roc-star: a question over a kept input gives the same answer as one over
  the value, for arbitrary inputs.
- Canary: the bytes of a request over a kept input are the same number at
  1,000 rows and at 10,000.

## Documentation

- `docs/background.adoc`, "Keep the data in the worker" (how-to): replace
  the advice to use only a `File` or a short key.
- `docs/services.adoc`, "Workers" (reference): `keep` and `Kept`.
- `docs/architecture-services.adoc`, "Workers" (explanation): where a kept
  input lives and when it goes.
- Release notes: "Ask a prepared worker without sending its input again."

## Examples

The `Lab` tab of `tests/apps/workers`. Contacts keys its preparation by a
`File` and does not need this.

## Performance

- **What can grow:** The kept input's rows and bytes, the questions asked of it and the inputs kept. A question's cost on the page must not depend on the input.
- **Record:** The `Lab` spec of `tests/apps/workers`, and a scenario in `bench/app` with questions over a kept input of 1,000, 10,000 and 100,000 rows.
- **Expected cost:** `keep` encodes the input once, on the main thread, linear in its size. After it, each question has the same command bytes, page allocations and host hashing at all three sizes, bounded by `expect-work` and `expect-allocated-bytes-at-most`. One preparation for each worker that holds the state, and none after a drop.
- **Look for:** A question that still encodes the value. A copy of the kept bytes for each job order. States or bytes held after the last copy is dropped.
- **Queries:** `turns`, `workers` (`prepare_alloc_calls` shows each preparation), `effects`, `allocations` and `resources`. `expect-workers` has no count of preparations, so add one.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] A question over a kept input encodes, copies and hashes only the
  question on the main thread, which the canary shows by its bytes.
- [ ] Dropping the last copy lets the input and every state made from it
  go. Quitting and reloading do too.
- [ ] The answer equals the one over the value, including a preparation
  that fails.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
