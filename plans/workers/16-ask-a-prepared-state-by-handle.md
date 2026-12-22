---
title: Ask a prepared state by handle, without encoding its input again
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, host/core/HandleTable.swift, host/core/PrepKey.swift, host/effects/WorkService.swift, host/workers/WorkPool.swift, host/observe/, observatory/queries/, cli/Spec.roc, scripts/src/Spec.roc, bench/app/, tests/apps/workers/, tests/star/services/, docs/background.adoc, docs/services.adoc, docs/architecture-services.adoc]
---

Once this lands, an app can keep any data in a worker and ask it questions,
and neither keeping it nor asking costs the UI thread more than what it says. Today each question to
a prepared task encodes the preparation's whole input again
(`PreparedTask.request` in `platform/Worker.roc`), the host copies those
bytes, and it hashes them to find the worker that kept the state
(`host/core/PrepKey.swift`). A `File` crosses as a handle and costs nothing.
Data the page holds costs its full size, on the main thread, for every
question.

**Large data never starts on the page.** A handle alone would only move the
cost: the page would still encode the whole value once, in one turn. So what
the page hands over says where the data is, and a worker builds the state from
it. It is a `File`, a path in a database, or a request to make, with whatever
small settings go with it. The page needs the rows it shows, and it gets those
by asking. Contacts already works so: its book is a `File` that a worker wrote,
and the search and sort data are built from it in the worker.

## Proposed API

The page hands the input over once and gets a handle. It asks over the
handle. An input encodes to at most 64 KiB, beside its files.

```roc
## An input the host keeps. Workers that lack its state prepare it from
## there. The host lets it and its states go when the last copy is dropped.
Kept(init) :: { handle : EngineHost.HostHandle }

## Hand a preparation's input to the host.
keep : Preparation(init, state, error), init -> Engine.Ask(Kept(init), [NotGranted, TooDeep, NanKeys, TooManyFiles, TooLarge({ limit : U64 }), TooManyKept({ limit : U64 })])

## A question names what the preparation was given: the input itself, or
## one the host keeps.
Question(init, input) : { init : [Value(init), Kept(Kept(init))], input : input }
```

An app keeps `Kept(init)` in a cell and asks over it. When the data
changes it sends the edits with each question, as `docs/background.adoc`
describes, or keeps a new value and drops the old one.

`Value(init)` stays for a small key, such as a folder and a sort order. It is
encoded with each question, so it has the same limit and the same answer.

`TooLarge` comes with a sentence that says what to do: name the data and let
`prepare!` load it. A long text that a person types starts on the page, and it
arrives as edits ("Update a prepared state without preparing it again"), never
as one value for each question.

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
- An input over the limit answers `TooLarge`, and nothing is kept.
- **The bench.** A scenario `kept` in `bench/app` keeps a name for 1,000,
  10,000 and 100,000 rows that `prepare!` makes, asks for a page of them,
  asks again and drops it. The page's part of `keep` and of each question is
  `constant`.

**What the recordings lack.** `expect-workers` has no count of preparations.
This issue adds `:prepared`, the preparations that ran, and shows it for each
task in `workers`, from the preparations `worker_jobs` already times. It also
adds the bytes of each request to `effects`, so a page that sends too much is
seen in any capture. The message of the `health` query points to this plan's
advice.

## Documentation

- `docs/background.adoc`, "Keep the data in the worker" (how-to): name the data,
  load it in `prepare!`, keep the handle.
- `docs/services.adoc`, "Workers" (reference): `keep` and `Kept`.
- `docs/architecture-services.adoc`, "Workers" (explanation): where a kept
  input lives and when it goes.
- Release notes: "Ask a prepared worker without sending its input again."

## Examples

The `Lab` tab of `tests/apps/workers`. Contacts moves to it with "Update a
prepared state without preparing it again".

## Performance

- **What can grow:** The rows a kept input names, the questions asked of it and the inputs kept. A question's cost on the page must not depend on the input.
- **Record:** The `Lab` spec of `tests/apps/workers`, and the scenario `kept` in `bench/app` with 1,000, 10,000 and 100,000 rows.
- **Expected cost:** `keep` encodes at most 64 KiB once, whatever the state holds. Each question has the same command bytes, page allocations and host hashing at all three sizes, bounded by `expect-work` and `expect-allocated-bytes-at-most`. One preparation for each worker that holds the state, and none after a drop.
- **Look for:** A question that still encodes the input. An app that makes the data on the page only to name it. A copy of the kept bytes for each job order. States or bytes held after the last copy is dropped.
- **Queries:** `growth`, `turns`, `workers` (preparations and their allocations), `effects` (request bytes), `allocations` and `resources`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] Keeping an input and asking about it cost the main thread the same at
  1,000 and at 100,000 rows. No path encodes the data itself on the page.
- [ ] A spec can bound the preparations, and a capture shows the bytes of each
  request.
- [ ] Dropping the last copy lets the input and every state made from it
  go. Quitting and reloading do too.
- [ ] The answer equals the one over the value, including a preparation
  that fails.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
