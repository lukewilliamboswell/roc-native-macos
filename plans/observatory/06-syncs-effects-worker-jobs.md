---
title: Record layout passes, effects and worker jobs in a capture
area: observatory
kind: feature
size: L
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models", "Take roc-signals engine 0.10.0 and own the platform's services", "Split Host into the app's engine side and a WindowHost per window"]
needs_roc_signals_release: no
touches: [models/effect_records.qnt (new), host/tests/EffectRecordsModelTests.swift (new), host/app/Host.swift, host/window/WindowHost.swift, host/window/Views.swift, host/effects/Effects.swift, host/effects/Http.swift, host/effects/Files.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, docs/observatory.adoc, docs/architecture.adoc, docs/captures.adoc, docs/conventions.adoc]
---

An author traces a slow interaction from end to end in one capture: the turn
that handled the event, the effects that turn started, how long each waited
and ran, the turn that took each answer, and the layout pass that followed
with the number of nodes it changed. Today those facts are separate lines on
standard error under `ROC_TRACE=1`, with nothing that ties an effect to the
turn that asked for it (`host/app/Host.swift`, `host/effects/Http.swift`,
`host/workers/Workers.swift`). A layout pass leaves no record at all, and a
worker job's duration is taken from the wall clock, which a clock change
moves (`host/workers/Workers.swift`).

## Host work

All of these records are taken on the main thread, which is where the
host's effect state already lives. Work on another thread carries its own
start and end times (`HostClock.now()` / `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`)
back with its result.

A sync is one call of `WindowHost.sync` after a batch (`host/window/Views.swift`,
`host/window/WindowHost.swift`). A pass that finds nothing dirty returns at
once and is still recorded, with no layout time, so a query can count the
turns that took the cheap path. The `syncs` row holds `window_id`, the turns
and command bytes since the last one, `changed` (nodes the batch created or
wrote), `structure` (nodes whose children changed, counted where
`markChildren` is called), `removed`, `full_sync` (`1` when the pass got
past its guard, ran AppKit layout and measured the window with `fittingSize`),
`is_mount` for the first pass after a mount turn, `arrange_ns` for
refreshing the owners and `layout_ns` for AppKit's layout. `changed_paths`
holds up to eight element paths such as `ui-vstack/ui-hstack/ui-button`:
names from the `Ui` vocabulary alone, capped at 8 paths and never carrying
user text or labels. `apply` counts these as it decodes the batch
(`host/app/Host.swift`). At `full` detail the same loop writes one
`commands` row per opcode a turn used, with its count and bytes.

```sql
CREATE TABLE syncs (
    id INTEGER PRIMARY KEY,
    tick_id INTEGER NOT NULL REFERENCES ticks (id),
    window_id INTEGER NOT NULL,
    at_ns INTEGER NOT NULL,
    turns INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    changed INTEGER NOT NULL,
    structure INTEGER NOT NULL,
    removed INTEGER NOT NULL,
    full_sync INTEGER NOT NULL CHECK (full_sync IN (0, 1)),
    is_mount INTEGER NOT NULL CHECK (is_mount IN (0, 1)),
    arrange_ns INTEGER NOT NULL,
    layout_ns INTEGER NOT NULL,
    changed_paths TEXT NOT NULL
);

CREATE TABLE commands (
    turn_id INTEGER NOT NULL REFERENCES turns (id),
    opcode INTEGER NOT NULL,
    count INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    PRIMARY KEY (turn_id, opcode)
) WITHOUT ROWID;

CREATE TABLE effects (
    id INTEGER PRIMARY KEY,
    effect_id INTEGER NOT NULL,
    kind INTEGER NOT NULL,
    event TEXT NOT NULL CHECK (event IN ('requested', 'queued', 'started', 'progress', 'completed', 'delivered', 'cancelled', 'timed-out')),
    at_ns INTEGER NOT NULL,
    turn_id INTEGER NOT NULL,
    outcome INTEGER
);

CREATE TABLE worker_jobs (
    id INTEGER PRIMARY KEY,
    effect_id INTEGER NOT NULL,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    task TEXT NOT NULL,
    queued_ns INTEGER NOT NULL,
    started_ns INTEGER NOT NULL,
    ended_ns INTEGER NOT NULL,
    wait_reason TEXT NOT NULL,
    run_ns INTEGER NOT NULL,
    outcome TEXT NOT NULL CHECK (outcome IN ('ok', 'cancelled', 'timeout', 'failed', 'lost-crash', 'lost-memory')),
    slices INTEGER NOT NULL,
    restarts INTEGER NOT NULL,
    reserved_bytes INTEGER NOT NULL
);

CREATE TABLE spans (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    kind TEXT NOT NULL CHECK (kind IN ('effect-job', 'roc-work')),
    effect_id INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL
);
```

An effect's life is a run of `effects` rows that share its `effect_id`. `kind`
is the wire's `u16` `SERVICE_FX` service kind (`host/effects/Effects.swift`,
protocol 26; or `host/core/Requests.swift` once service handlers split).

| Event | Taken at |
|---|---|
| `requested`, with the turn that asked | `Host.effect` (`SERVICE_FX`, `host/effects/Effects.swift`) |
| `queued`, `started` | a worker job joining the queue and being posted (`host/workers/Workers.swift`); a file job (`host/effects/Files.swift`) |
| `progress` | an HTTP progress sample delivered (`host/effects/Http.swift`, non-final envelope `terminal = 0`) |
| `completed`, with an outcome | the result arriving on the main thread (`Http.swift`, `Files.swift`, `Workers.swift`) |
| `delivered`, with the turn that took it | the answer's turn (`Host.timed`), whose `handler` is `effect_id` |
| `cancelled` | `Host.cancelEffect` (`host/effects/Effects.swift`) |
| `timed-out` | `Http.swift`, `Workers.swift` |

An effect a spec holds (`host/driver/Simulated.swift`) records `requested`, then
`delivered` when a step answers it. Effect rows go through the summary 8 MiB
buffer (never the detail allocation lane), so they are never displaced by
sampled allocations and wait cleanly under `lossless`.

A worker job writes one `worker_jobs` row when it ends (on the main thread
in `workerReplied` / `cancelWork` / `timedOut` using timestamps collected on
the worker outside Roc frames): its task name (truncated at 128 UTF-8 bytes
if needed), `queued_ns`, `started_ns`, `ended_ns`, `wait_reason` (`'cpu'` when
it waited for a free worker, `''` otherwise), `run_ns` measured on the worker
around the guarded call, and `outcome`. Outcome mapping covers all 8 protocol-26
`WorkFault` classes: `1` `Contract`, `2` `ResourceLimit`, `6` `Unavailable`,
`7` `Executor`, and `8` `Internal` map to `'failed'`; `3` `OutOfMemory` maps to
`'lost-memory'`; `4` `AppCrash` and `5` `ExpectFailed` map to `'lost-crash'`;
stop maps to `'cancelled'`; timeout maps to `'timeout'`; clean completion maps to
`'ok'`. The columns for Windows' scheduler (`slices`,
`restarts`, `reserved_bytes`) are 0. The worker thread registers its `threads`
row as `roc-worker-N` when it starts. Job durations move from `Date()` to the
recorder's monotonic clock.

`spans` rows time work off the main thread: `effect-job` for an HTTP
transfer and a file job, `roc-work` for a worker job. `ticks.effects_started`
and `ticks.effects_completed` are filled. The exit summary gains its `sync`,
`slowest sync`, `effects` and `workers` lines.

## Modelling

Quint: `models/effect_records.qnt` (`module effect_records_rules`, `const`
bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`)
models what the capture says about one effect against what the host did with
it. Its state is each effect's place in the host (asked, queued, running,
answered, cancelled, timed out, delivered) and the list of rows recorded for
it. The actions carry the host's names: `effect`, `startWork`, `post`,
`progressHttp`, `finishHttp`, `complete`, `workerReplied`, `timedOut`,
`cancelEffect`, `send` and `teardownEffects`. It models the interleavings the
host has: a cancel against a result already hopping to the main thread, a
timeout against a completion, a reload with effects in flight. The invariants:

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
   and `matches`. Arguments are integers: the effect's `id`, its `u16` service
   kind, and its outcome code (`0` ok, `1` cancelled, `2` timeout, `3` failed,
   `4` lost-crash, `5` lost-memory).
4. Captures come from the `answer`, `closed-port` and `timeout-cancel`
   specs of `tests/apps/http` (or `examples/http-fetch` if before M4 split),
   the `cancel` and `crash` specs of `tests/apps/workers` (or `examples/workers`
   before M4 split), Checksum/file-inspector specs, and a threaded case in
   `host/tests/`.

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
- `docs/conventions.adoc`, "The models" (reference): `models/effect_records.qnt`, validated from captures.
- Release notes: "A capture records layout passes, each effect's life and
  each worker job."

## Examples

Checksum (`examples/checksum`), the app that verifies downloads and
replaces `examples/file-inspector`, is the subject of the how-to. No app's
code changes, and nothing is added to a README. If "Replace file-inspector
with Checksum, an app that verifies downloads" has not landed, this issue
ships the reference and the explanation, and the how-to is written when
both have.

## Decisions

- **Record `worker_jobs.task` name**: Record the app author's task name (truncated at 128 UTF-8 bytes), matching Windows, and state under capture privacy in `docs/captures.adoc` that it reflects app structure like a handler ID rather than user input.

## Acceptance Criteria

- [ ] `WindowHost.sync` (`host/window/WindowHost.swift`, `host/window/Views.swift`) records `syncs` rows (including no-op passes with `full_sync = 0`, `changed_paths` capped at 8 `Ui` element paths) and `commands` rows at `full` detail.
- [ ] `effects`, `worker_jobs`, `spans`, and `ticks.{effects_started, effects_completed}` record all `SERVICE_FX` / `SERVICE_CMD` lifecycles, mapping all 8 protocol-26 `WorkFault` classes to `worker_jobs.outcome` and computing job durations with `HostClock.now()` rather than `Date()`.
- [ ] `ObserveSummary` adds `sync`, `slowest sync`, `effects`, and `workers` exit summary lines.
- [ ] `models/effect_records.qnt` passes `quint parse`, `quint typecheck`, `quint test` (`cancelRacesCompletionTest`, `timeoutThenLateReplyTest`, `reloadWithFlightsTest`), and `quint run --invariant=allInvariants --mbt`; `host/tests/EffectRecordsModelTests.swift` replays traces and `blueprint run check -- models` validates real run captures.
- [ ] `examples` stage verifies Counter `increment` has 4 post-mount syncs, HTTP `answer` records `requested` + `delivered` on distinct turns, Workers `crash` records `lost-crash` with empty `gaps`, and `effects.sql`, `syncs.sql`, and `workers.sql` succeed.
- [ ] `docs/captures.adoc`, `docs/observatory.adoc`, `docs/architecture.adoc`, and `docs/conventions.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/window/recording.rs` (syncs, the command
  histogram, the `delivered` row); `host/src/effects.rs` and
  `host/src/effects/worker_coordinator.rs` (effect and job rows);
  `host/src/observe/packet.rs` (`EffectEvent`, `WorkerOutcome`);
  `observatory/queries/effects.sql`, `syncs.sql`, `workers.sql`.
- This repository: `docs/architecture.adoc` ("Effects and threads",
  "Workers").
