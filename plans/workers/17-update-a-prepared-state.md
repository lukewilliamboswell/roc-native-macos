---
title: Update a prepared state without preparing it again
area: workers
kind: feature
size: L
depends_on: ["Model the worker pool's placement, cancel and timeout in Quint", "Ask a prepared state by handle, without encoding its input again", "Keep a `File` between launches"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, platform/WorkerWire.roc, host/core/WorkerSchedule.swift, host/effects/WorkService.swift, host/workers/WorkerThread.swift, host/workers/WorkPool.swift, models/worker_pool.qnt, host/tests/, tests/apps/workers/, tests/star/services/, bench/app/, docs/background.adoc, docs/services.adoc, docs/architecture-services.adoc]
---

This plan waits for an app that edits a document in a worker, and is not built
before that app is. No app is made up for it. "Save changes back to a file the
user opened" waits for an app that edits documents too. An app whose data is records
keeps them in SQLite, as Contacts does, and needs none of this.

Once this lands, an app can keep a document in a worker, edit it there and
ask about it, and an edit costs the edit. Today a prepared state cannot
change. The page sends every edit made since the last save with every
question, and each save prepares the whole document again from its new file.
A question that is cancelled while it runs stops the worker and loses the
state, so an app has to know to write `on_cancel: Finish`.

## The idea

An edit is data, not a job. The host adds it to a log beside the kept input,
on the main thread, in the order the page made it. The version is the number
of edits made. A state in a worker is the input with a known number of
edits applied, and it can be built again at any time:

    state at version n = prepare(input), then edits 1 to n in order

So no job owns the only copy of an edit. A worker that is replaced, stopped
or timed out loses work and never an edit.

## First step: prove the in-place `apply`

The API rests on one claim: an edit applied to a held state allocates the same
at every size of data. The form of the worker's box decides it.

**The form.** The box holds two functions made over the state: one takes the
edits and answers the next pair, and one reads the state for a question. The
state itself is never in a box of its own, and no one function does both.

```roc
Held := { edit : (List(edit) -> Held), read : ({} -> answer) }
```

This is a sketch; `answer` stands for what a task makes of the state. The
worker's entry takes `edit` out of the box, drops the rest and calls it, so
that function is the only owner of the state when it writes.

**The counts.** One edit after a first one, in a small program with Roc 0.1.0,
`--opt=dev` and `--specialize=no`, as allocations / bytes. The list holds
records, and the tree is the text of `ui/text-edits`:

| What the box holds | List of 1,000 | List of 100,000 | Tree of 10 KB | Tree of 1 MB |
|---|---|---|---|---|
| Two functions | 3 / 248 | 3 / 248 | 4 / 808 | 4 / 808 |
| One function that edits and reads | 2 / 136 | 2 / 136 | 3 / 688 | 3 / 688 |
| The state | 3 / 111,416 | 3 / 13,683,256 | 4 / 1,344 | 6 / 4,800 |

A question before the edit adds nothing to the first row. Sixteen edits in one
call are 3 / 248 for a list and 19 / 9,328 for a tree, at every size.

Two functions are also constant with `--specialize=yes`, and in both settings
of nightly-2026-12-21-7b8f42a. One function is not: that nightly copies the
list in it with `--specialize=no`, 3,200,040 bytes at 100,000 records. So the
cheaper form would break with a later compiler. `UPSTREAM_COMPILER_BUGS.md` has
the reproducer, under `generic-closure-write`.

The profile an app ships with, `--opt=speed --specialize=no`, gives the same
figures as the table in every case.

**What is left of this step.** Build the worker's entry in this form, and
capture it with the scenario `edits` in `bench/app` at 1,000, 10,000 and
100,000 items in `--opt=dev`. `alloc_calls` and `alloc_bytes` for one edit must
be the same at all three, also when a question comes between two edits. If an
edit grows, find the cause and fix it before anything is built on it. These
counts are enough to start `ui/text-edits`, and its capture is taken with it.

## Proposed API

```roc
## A preparation whose state takes edits. `apply` is pure and total: refuse a
## bad edit on the page, before making it.
Worker.editable : {
	name : Str,
	prepare! : init => Try(state, error),
	apply : state, edit -> state,
	limit : U64,
	timeout_ms : U64,
} -> Editable(init, edit, state, error)

## Make one edit. The host has it when this turn's commands have run.
Worker.edit : Kept(init, edit), edit -> Engine.Command

## The input now holds every edit up to `through`, as after a save. The host
## drops those edits and keeps the state it has. The input is what `keep`
## takes, at most 64 KiB beside its files: after a save, the new `File`.
Worker.rebase : Kept(init, edit), { input : init, through : U64 } -> Engine.Command

## Ask at the latest version, or only if the version is still the one named.
Question(init, edit, input) : { kept : Kept(init, edit), at : [Latest, Exactly(U64)], input : input }

ask : EditableTask(..), Question(..) -> Engine.Ask({ version : U64, value : output }, [Superseded({ latest : U64 }), TooManyEdits({ accepted : U64 }), PrepareTimedOut, ..])
```

- `Latest` means the latest version when the question starts to run, not when
  it was asked. The host judges `Exactly` at the same moment.
- The version in an answer is the one the worker computed it from. A paged
  list's page takes its `version` from there.
- A selection of a range hands the list's version back. The app asks with
  `Exactly(version)`. If the data has changed, the answer is `Superseded`
  and nothing runs, so no other rows are ever selected.
- `Kept` is the handle of `workers/16`. Dropping the last copy drops the
  input, the log and every state made from them.

## What the host does

- When a question starts, the host fixes its version and gives the worker the
  edits its state lacks. The worker applies them, then runs the task. Jobs
  over one `Kept` run one at a time in the order asked, so no question needs a
  version older than its holder's.
- An edit and a question made in one turn keep that order: the question sees
  the edit. A spec pins it.
- Applying is a worker entry of its own. It takes the box and all the missing
  edits, and returns a new box. Today's entry keeps the state to box it again
  after the call, and the task's closure captures it, so `apply` would have to
  copy. The box therefore has the form that "First step" gives.
- The state's key is the `Kept` handle alone. The host holds the input's
  files for it, so an app that drops the old `File` after a save does not
  lose the state.
- A worker without the state prepares the input and applies the log. This is
  the same path after replacement, a fault, a timeout and a stopped job.
- The log holds encoded edits on the host. A question names the handle and a
  version, so the page's cost does not depend on the log.

**What bounds the log.** `rebase` empties it, and an app rebases after each
save. If saves fail, it grows with the edits the user makes, and a rebuild
costs that many `apply` calls. The host bounds the log by the number of edits, which bounds
a rebuild, and by its bytes, 4 MiB for one input. After it refuses one edit
it refuses every later one until a rebase, so the log never has a gap.
A question at `Latest` then answers `TooManyEdits` with the last version
accepted, because the page has made edits that it would not see. A question at
`Exactly(accepted)` still runs. A save is a question, so without this the app
could never save and never rebase. The app saves with `Exactly(accepted)`,
rebases through it, and makes the later edits again. The page still has them.

**What a rebase may name.** `through` is a version some answer gave. One older
than the last rebase is ignored, because saves can finish out of order. One
newer than the log is a contract error. A held state older than `through` is
dropped and prepared from the new input.

**How long a rebuild may take.** Preparing and applying do not count against
the question's timeout. If they did, a rebuild longer than that would be
stopped and begun again by every question, and none would be answered. The
preparation has its own `timeout_ms`, and `PrepareTimedOut` says it passed.

**What cannot be rebuilt.** Every version from the last rebase on can be. If
the input itself cannot be read any more, the preparation's own error is the
answer, as for a first question. If `apply` crashes, each question answers
that fault, because building the state again would crash again. No question
is ever answered from an older version in silence.

**Cancelling.** For a task over a prepared state the default becomes `Finish`.
A cancelled question that waits never starts. One that is running completes,
its answer is dropped and the state stays. With `Stop`, typing faster than a
rebuild would cancel each rebuild and never get an answer. A long question
that is cancelled holds its worker until it ends or times out, and later
questions wait behind it, so the chapter advises a timeout or `Stop` for a
task that can run long. `Stop` frees the worker at once, and the state is built again when it
is next needed. A stopped call cannot leave its state behind, because the
heap it was changing is not consistent.

**Saving.** A save is a question whose answer holds a `File` and its version.
The page keeps the file (`files/14`), then rebases with that version. Edits
made during the save have higher versions and stay in the log. If the write
fails, the page does not rebase and nothing is lost.

Nothing of the document is encoded on the page, at a save or at any other
time. The rebase names the file. The worker that wrote it already holds the
state it describes and keeps it, so it does not read its own file back.

**What the page may still send that is large.** An edit is what a person did:
a character typed, a contact changed, a selection deleted. Two edits can be
long, a paste and a selection of very many separate clicks. Each is encoded
once, when it is made, up to the byte limit of the log, and no question sends
it again. A paste of more than that is a file, not an edit.

## Modelling

The log is a pure value of its own in `host/core`: the input, the base version
and the edits. The pool keeps only the version each holder has.
`models/worker_pool.qnt` gains both. Actions: `edit`, `rebase`, `ask`, and the existing
replacement, fault, timeout and stop.

- `invAnswerAtNamedVersion`: an answer comes from the state at the version it
  names, with every edit up to it applied once and in order.
- `invSeesEarlierEdits`: that version is no older than the last edit made
  before the question.
- `invEditNeverLost`: each accepted edit is in the input or in the log, and
  the log has no gap.
- Witnesses: an edit whose holder is replaced before the next question, a
  stop during a question, a save with an edit made while it ran, an `Exactly`
  question that a new edit supersedes, a refused edit followed by a save at
  `Exactly(accepted)` and its rebase,
  and a rebuild that times out.

## Tests

- `tests/apps/workers`: edit a kept list, evict its holder, ask, and see the
  edit. `expect-workers` shows one preparation for ten edits and questions.
- roc-star: for any input, edits, rebases and losses of the state, an answer
  equals the one from a plain fold of the edits.
- **The bench.** A scenario `edits` in `bench/app` at 1,000, 10,000 and 100,000
  records. An edit, a question and a rebase are each `constant`, on the page
  and in the worker's job, and `expect-workers :prepared 1` holds to the end.
  A second spec does the same with 16, 128 and 1,024 edits in the log.
- The app: roc-star checks that preparing a saved document gives the document
  that was saved, which `rebase` relies on.

## Documentation

- `docs/background.adoc`, "Keep the data in the worker" (how-to): edits,
  saving and rebasing replace the advice to send edits with a question and to
  set `on_cancel: Finish`.
- `docs/services.adoc`, "Workers" (reference), and
  `docs/architecture-services.adoc`, "Workers" (explanation).
- Release notes: "Edit data kept in a worker without sending it again."

## Examples

The app that this plan waits for. Its edits, versions and saves use `edit`,
`Exactly` and `rebase`.

## Open question

`apply` cannot fail, so an edit that only the worker can judge, such as a name
that must be unique, needs a question first and an `Exactly` check after it.
A fallible `apply` would make the version depend on the worker. This plan
leaves it out.

## Performance

- **What can grow:** Records in the state, edits in the log and questions asked. An edit's cost and a question's cost on the page must depend on neither.
- **Record:** The edit specs of `tests/apps/workers`, a capture of the app, and the two specs of the scenario `edits` in `bench/app`.
- **Expected cost:** An edit is one command of the edit's size and no job. A question applies only the edits its holder lacks, and applying one allocates the same at every size of data. A preparation and a full replay happen only after a state is lost. Command bytes and allocation counts are bounds.
- **Look for:** `apply` copying a list it could write in place; compare both `--specialize` settings. The log copied for each question. A worker that reads back the file it has just written.
- **Queries:** `growth`, `workers` (`alloc_calls`, `alloc_bytes`, `prepare_alloc_calls`), `turns`, `allocations` and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance criteria

- [ ] The counts of "First step" were shown before the API was built.
- [ ] An edit, a question and a rebase cost the page the same bytes at 1,000
  and at 100,000 records, and with 16 and 1,024 edits in the log.
- [ ] An edit whose worker is replaced, stopped or timed out is in the next
  answer. The model shows it and a spec does.
- [ ] Applying one edit allocates the same at 1,000 and at 100,000 records.
- [ ] A save does not prepare the state again, also after the app drops the
  file it saved before.
- [ ] A question for a version that has passed answers `Superseded`.
- [ ] The app sets no `on_cancel` and sends no list of edits.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.
