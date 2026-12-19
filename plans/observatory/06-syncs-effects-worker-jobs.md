---
title: Record layout passes, effects and worker jobs in a capture
area: observatory
kind: feature
size: L
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [models/effect_records.qnt (new), host/tests/EffectRecordsModelTests.swift (new), host/Host.swift, host/Views.swift, host/Effects.swift, host/Http.swift, host/Files.swift, host/Workers.swift, host/Simulated.swift, host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, docs/observatory.adoc, docs/architecture.adoc, docs/captures.adoc]
---

An author traces a slow interaction from end to end in one capture: the turn
that handled the event, the effects that turn started, how long each waited
and ran, the turn that took each answer, and the layout pass that followed
with the number of nodes it changed. Today those facts are separate lines on
standard error under `ROC_TRACE=1`, with nothing that ties an effect to the
turn that asked for it (`host/Host.swift:365-372`, `host/Http.swift:133`,
`host/Workers.swift:906`). A layout pass leaves no record at all, and a
worker job's duration is taken from the wall clock, which a clock change
moves (`host/Workers.swift:794`, `host/Workers.swift:1014`).

## Host work

All of these records are taken on the main thread, which is where the
host's effect state already lives. Work on another thread carries its own
start and end times back with its result.

A sync is one call of `Host.sync` after a batch (`host/Views.swift:883`). A
pass that finds nothing dirty returns at once and is still recorded, with no
layout time, so a query can count the turns that took the cheap path. The
`syncs` row holds the turns
and command bytes since the last one, `changed` (nodes the batch created or
wrote), `structure` (nodes whose children changed, counted where
`markChildren` is called, `host/Views.swift:848`), `removed`, `full_sync` (1
when the pass got past its guard, ran AppKit layout and measured the window
with `fittingSize`, `host/Views.swift:884-924`), `is_mount` for the first
pass after a mount turn,
`arrange_ns` for refreshing the owners (`host/Views.swift:889-908`) and
`layout_ns` for AppKit's layout. `changed_paths` holds up to eight element
paths such as `ui-vstack/ui-hstack/ui-button`: names from the `Ui`
vocabulary and no text. `apply` counts these as it decodes the batch
(`host/Host.swift:242-433`). At `full` detail the same loop writes one
`commands` row per opcode a turn used, with its count and bytes.

An effect's life is a run of `effects` rows that share its id. `kind` is the
wire's effect kind number (`host/Effects.swift:12-46`).

| Event | Taken at |
|---|---|
| `requested`, with the turn that asked | `Host.effect` (`host/Effects.swift:8`) |
| `queued`, `started` | a worker job joining the queue and being posted (`host/Workers.swift:905`, `:980`); a file job (`host/Files.swift:320`) |
| `progress` | an HTTP progress sample delivered (`host/Http.swift:183`) |
| `completed`, with an outcome | the result arriving on the main thread (`host/Http.swift:170`, `host/Files.swift:338`, `host/Workers.swift:997`) |
| `delivered`, with the turn that took it | the answer's turn, whose handler is the effect's id |
| `cancelled` | `Host.cancelEffect` (`host/Effects.swift:54`) |
| `timed-out` | `host/Http.swift:164`, `host/Workers.swift:1103` |

An effect a spec holds (`host/Simulated.swift:64`) records `requested`, then
`delivered` when a step answers it. Effect rows are few and other rows are
matched against them, so they use the buffer nothing else can fill, as on
Windows.

A worker job writes one `worker_jobs` row when it ends: its task name, when
it was queued, started and ended, `wait` (`cpu` when it waited for a free
worker), `run_ns` measured on the worker thread around the guarded call
(`host/Workers.swift:516`), and `outcome`. The outcomes map from
`JobOutcome` and the pool's counters (`host/Workers.swift:406`, `:852`):
`ok`, `cancelled`, `timeout`, `failed` for a contract or resource fault,
`lost-crash` for a crash or a failed `expect`, `lost-memory` for
`out_of_memory`. The columns for Windows' scheduler (slices, restarts,
reserved bytes) are 0. The worker thread registers its `threads` row as
`roc-worker-N` when it starts. Job durations move from `Date()` to the
recorder's clock.

`spans` rows time work off the main thread: `effect-job` for an HTTP
transfer and a file job, `roc-work` for a worker job. `ticks.effects_started`
and `effects_completed` are filled. The exit summary gains its `sync`,
`slowest sync`, `effects` and `workers` lines.

## Modelling

Quint: `models/effect_records.qnt` models what the capture says about one
effect against what the host did with it. Its state is each effect's place
in the host (asked, queued, running, answered, cancelled, timed out,
delivered) and the list of rows recorded for it. The actions carry the
host's names: `effect`, `startWork`, `post`, `progressHttp`, `finishHttp`,
`complete`, `workerReplied`, `timedOut`, `cancelEffect`, `send` and
`teardownEffects`. It models the interleavings the host has: a cancel
against a result already hopping to the main thread, a timeout against a
completion, a reload with effects in flight. Its `step` calls each action
directly inside `any { … }`. The invariants:

- an effect's rows start with `requested`, and each later row follows the
  order in the table above;
- an effect has at most one of `completed`, `cancelled` and `timed-out`;
- `delivered` follows `completed` and names a turn recorded after it;
- a result that arrives after a cancel adds no row;
- every `worker_jobs` row belongs to an effect with a `requested` row.

Witness runs worth keeping: `cancelRacesCompletionTest`,
`timeoutThenLateReplyTest` and `reloadWithFlightsTest`.

This machine has participants off the main thread (the HTTP session's
delegate queue, the file queue, worker threads), so it is also validated
from real runs, as "Validate logs of real host runs against the Quint
models" asks:

1. The host records these transitions in the `transitions` family, by the
   model's action names. On the main thread: `effect`, `startWork`, `post`,
   `cancelEffect`, `timedOut`, `resultDelivered`, `send` and
   `teardownEffects`. On the thread that produced a result, before it hops:
   `resultPosted`.
2. The crossing is split. A result is `resultPosted` on the queue or
   worker thread and `resultDelivered` on the main thread, so a cancel that
   lands between the two is a trace the model allows or refuses. Each of
   those threads may wait under `lossless`.
3. The model's rules take their bounds as constants and define `restore`
   and `matches`. Arguments are the effect's id, its kind number and its
   outcome as a small integer.
4. Captures come from the `answer`, `closed-port` and `timeout-cancel`
   specs of the fixture `tests/apps/http`, the `cancel` and `crash` specs
   of the fixture `tests/apps/workers`, Checksum's specs, and a threaded
   case in `host/tests/`.

The author's rows (`effects`, `worker_jobs`) stay as they are. A
`worker_jobs` row is written once, when the job ends, which suits a person
and not a model, and the transitions beside it are written at each
instant. The host test,
`host/tests/EffectRecordsModelTests.swift`, drives the host's effect bookkeeping
through the same actions with the recorder writing to a list. If another
area models the effect lifecycle itself, these rows become observations in
that model and this file goes.

roc-star: none. This issue adds no Roc.

## Tests

The check reads captures of three example specs with the `sqlite3` shell.
The counter's `increment` has four syncs after the mount's, one per click.
The HTTP app's `answer` spec (`examples/http-fetch` today, `tests/apps/http`
once it moves), which stubs its response, shows one
effect with `requested` and `delivered` rows whose turns differ.
The workers app's `crash` spec (`examples/workers` today,
`tests/apps/workers` once it moves) shows a `worker_jobs` row with `lost-crash`
and no `gaps`. `effects.sql`, `syncs.sql` and `workers.sql` from the query
pack run against them. HTTP is stubbed and timers are held by the spec
runner, so no network or real clock is involved.

## Documentation

- `docs/captures.adoc` gains sections for `syncs`, `effects` and
  `worker_jobs` (reference). It says that a sync is one layout pass and
  that a worker job's task name is recorded.
- `docs/observatory.adoc` gains "Follow an effect from request to answer"
  (how-to), written against Checksum (`examples/checksum`): record the
  app, verify a large file, and read when the digest was asked for,
  started, completed and delivered.
- `docs/architecture.adoc`, "Effects and threads" (explanation), says
  where an effect's times are taken. A Mermaid sequence diagram shows one
  effect: asked for on the main thread, run on its queue or worker,
  posted, and delivered back on the main thread, with the transition
  recorded at each step.
- Release notes: "A capture records layout passes, each effect's life and
  each worker job."

## Examples

Checksum (`examples/checksum`), the app that verifies downloads and
replaces `examples/file-inspector`, is the subject of the how-to. No app's
code changes, and nothing is added to a README. If "Replace file-inspector
with Checksum, an app that verifies downloads" has not landed, this issue
ships the reference and the explanation, and the how-to is written when
both have.

## Open questions

- A worker job's `task` is the name the app gave it. Recommendation: record
  it, as Windows does, and say so under "Privacy": it is the app's
  structure, like a handler id.

## References

- Windows precedent: `host/src/window/recording.rs` (syncs, the command
  histogram, the `delivered` row); `host/src/effects.rs` and
  `host/src/effects/worker_coordinator.rs` (effect and job rows);
  `host/src/observe/packet.rs` (`EffectEvent`, `WorkerOutcome`);
  `observatory/queries/effects.sql`, `syncs.sql`, `workers.sql`.
- This repository: `docs/architecture.adoc` ("Effects and threads",
  "Workers").
