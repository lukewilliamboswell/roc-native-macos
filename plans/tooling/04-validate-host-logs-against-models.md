---
title: Validate logs of real host runs against the Quint models
area: tooling
kind: tooling
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE"]
needs_roc_signals_release: no
touches: [host/core/HandleTable.swift, host/workers/Workers.swift, host/effects/Files.swift, host/effects/Http.swift, host/drawing/Drawing.swift, host/audio/AudioAnalysis.swift, host/tests/, models/handle_table.qnt, scripts/src/Trace.roc (new), scripts/models.roc, scripts/check_all.roc, tests/star/scripts/, Blueprint.roc, .github/workflows/models.yml, docs/checking.adoc, docs/architecture.adoc, docs/captures.adoc, docs/observatory.adoc, docs/conventions.adoc]
---

When the host runs with real threads, in a spec, a bench or a test under Thread Sanitizer, its capture holds every transition its state machines made, and the gate asks Quint whether that sequence is one the model allows. A sequence the model refuses means the code does something the model forbids: either a bug or a model that is wrong, and the report names the transition and the turn it happened in. Today nothing connects a real run to a rule. "Check host state machines with Quint models in the gate" replays traces the model chose on one thread, which cannot reach the schedules that worker threads, dispatch queues and delegate callbacks produce.

The host's log is the observatory's capture. This issue adds no recorder, no file format and no switch of its own. It owns three things: which machines record their transitions, the converter from a capture's transitions to Quint runs, and the validator's verdict. Quint's guide calls this trace validation and has no how-to for it yet; the checking below was tried against Quint 0.35.0 with a small model of the handle table.

## What the observatory's capture provides

The writer, the schema and the switch belong to that area, and "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" now defines them. This issue uses them as they are written there:

- `ROC_HOST_OBSERVE=lossless,to=PATH`. `lossless` is one setting in the value of the recorder's one variable: a producer that finds the buffer full waits for the writer, and nothing is dropped. `metadata` then says `pressure = wait`.
- One table, `transitions`: `seq`, `thread_id`, `at_ns`, `turn_id`, `kind` (`step` or `snapshot`), `model`, `instance`, `action` and `args`, which are integers separated by spaces with a Bool as 0 or 1. Its columns are the contract between the two issues.
- Two calls, `Observe.transition(model, instance, action, args)` and `Observe.snapshot(model, instance, state)`, recorded at `standard` detail and above. With recording off a call costs a load of one byte.
- Each family's `measurement_status`, the `gaps` rows, and `metadata.stopped_seq`, the last sequence number before the session began to stop.

A contributor asks the tool the same way: "Add --observe to macos.roc dev, run and test" spells it `--observe=lossless`.

A `gaps` row holds the first and last `seq` it stands for, so a drop after `stopped_seq` can be told from one in the middle of a run.

Arguments are integers, so a model that needs a name maps it to a small integer, and transitions add no text of the app's or the user's to a capture.

## Host work

### Where a transition is recorded

A model's trace is one sequence and the host has several threads, so the rules for call sites are what make a capture trustworthy. The observatory's issue states them for the recorder, and each instrumented machine follows them:

- A transition is recorded at the point it takes effect, by the thread that makes it. State one thread owns is recorded on that thread, before it does anything else to the machine: `WorkPool` is `@MainActor` state (`host/workers/Workers.swift`), and a `HandleTable` belongs to one instance and its thread (`host/core/HandleTable.swift`). State a lock or `Mutex` guards is recorded while the lock is held.
- Because `host/core/` is AppKit-free (`06-core-without-appkit.md`), `HandleTable` calls an injected/global AppKit-free transition hook (or `Observe` sits in `host/core/` importing Foundation/C only) so `swiftc -typecheck` of `host/core/*.swift` remains intact.
- The sequence number is taken and the record appended inside the recorder's one lock, so the order of `seq` is the order things happened in.
- Record, then publish. What crosses threads is two transitions, never one: a worker records `workerPosted` and then hops to `@MainActor`, which records `workerReplied` when the hop runs. The model has both actions, so every order the scheduler produces between them is a trace the model either allows or refuses.
- Order comes from `seq` alone. `at_ns` is for a person reading.
- Instances are separate traces. Each pair of model and instance is validated on its own against a model of one instance: the page's handle table and each worker's are different traces of `handle_table`.
- A snapshot is recorded when an instance first records and after every 200 of its steps. It is a list of integers with the model's constants first, such as the table's capacity (`64` in M2/M3, `4096` after M5 `files/01`), in the order the model's `restore` action defines.

### What the host cannot record

Two kinds of step have no thread that could record them at the point they take effect.

**A step another program takes.** A file is renamed, edited or deleted between two of the host's steps, a volume is ejected, a peer closes a socket. The host learns of it only when one of its own actions looks. So the capture holds no record for the step, and the converter never searches for one. The action that looks carries what it found:

- The host records what it found as an argument of its own action, such as `replaceCheck(replace, changed)` or `readPosted(job, found)`. It records the finding, which is finer than the answer Roc gets: a stamp that differs and a volume that is gone are two findings even where both answer `Unreadable`.
- The model's action takes the finding as a parameter and is enabled for every finding another program could have caused there. It first brings the environment's part of the state into agreement with the finding, through one pure function, here called `observed`, and then takes the host's step from that state. `observed` makes only changes that some `env…` action makes.
- A finding no other program could have caused leaves the action disabled, and the check refuses the capture at that row. That is a finding about the host: it read something the model says cannot be on disk.
- The environment's state in the model is no finer than what the host's findings tell apart. If two causes give one finding and the host's later steps differ between them, the host records the finer finding; if the host cannot tell them apart, the model merges them.

The `env…` actions stay in the model and in `step`. Simulation uses them, and a witness needs them for the one thing a finding cannot say: a change the host never looks at, such as an edit between a check and a swap. No capture can show that step under any scheme, so nothing is lost by not searching for it. Each observing action gets a pair of witnesses that end in the same state, one with the `env…` step written out and one with the finding alone, which holds `observed` to the `env…` actions.

In replay the same argument is the driver's instruction. Before it calls the host's function, the driver makes its temporary directory agree with the environment's part of the trace's next state, and afterwards it checks that the host found what the trace says. An `env…` step in a generated trace is that arranging and no call.

I tried the shape in Quint 0.35.0 on a toy save-back with `envEditInPlace` and `replaceCheck(changed)`: the two witnesses agree; a run with no `env…` step in which the host found a change and then failed is accepted; one in which it found a change and swapped anyway is refused; and the check-to-swap gap is still a witness.

A bounded search for unrecorded steps between records was the alternative. It would accept a capture whenever some hidden steps explain it, so a refusal would depend on the bound and on which hidden steps the model offers, and a step the host took wrongly could be explained away by a change nobody made. With findings as arguments, every row is applied exactly and a refusal names a row.

**A transition that fires when a count reaches zero.** A descriptor closes when its last owner lets go, on whichever thread that is. No thread owns the count and no lock guards it, so the rule above gives it nowhere to be recorded, and it is in no snapshot. It is not recorded:

- Each owner's release is already an action of the thread that owns that owner: a table retires a slot on its instance's thread, a job finishes on the thread that delivers it. The thread records the release and then lets go. The model keeps owners by name and closes the descriptor in whichever step removes the last one. Removing two different owners commutes, so the order their records land in does not matter.
- A thread that gives an owner to another thread records that before it hands it over, as any crossing is recorded.
- The release carries no "I was the last" argument. The decrement and the recorder's sequence number are two steps, so two releasers' records can land in the other order, and the capture would show a close with an owner left.
- The close itself is checked two other ways. The replay test asserts the descriptor is open before the step the trace says closes it and closed after. In a capture, a close that came early shows as a finding the model does not allow: a read through an owner that still exists finds the descriptor gone.
- A snapshot holds only what its recording thread owns, so `restore` derives each owner set from the entries and jobs the snapshot lists.

A draft that wants the close as a transition of its own puts the owners behind a lock and records each change while holding it. Then it is state a lock guards, and the first rule covers it. Taking the sequence number "inside" an atomic decrement is that same lock under another name.

### Lossless recording on each kind of thread

`observatory/02` decides what each thread does when the buffer is full, and checks in `models/observe_writer.qnt` that a waiting producer is always released. What it means for a model's author:

- The main thread, a worker thread, the file queue (`host/effects/Files.swift`) and the HTTP delegate queue (`host/effects/Http.swift`) may wait. The window stalls or a job takes longer, and a timeout may then fire that would not have.
- The frame callback runs on the main thread (`host/drawing/Drawing.swift:1256-1268`). It waits before it begins a frame, so a frame is late and never half-drawn.
- The audio render callback (`host/audio/AudioAnalysis.swift:318`) must never wait and never calls the recorder. What a model needs from it goes into a ring that thread alone writes, and a thread that may wait drains the ring and records. The record's place in the sequence is when it was drained, so the model has that step as a posted action. A full ring is a counted drop even under `lossless`, which makes the family `partial`, and the validator then refuses the capture. Nothing is lost silently.
- The host installs no signal handler. One that arrives later sets a flag, and the thread that sees the flag records.
- A producer that waits while holding one of the host's locks stalls every thread that wants that lock. It cannot deadlock with the writer: the writer takes only the recorder's lock, which a waiting producer has let go of, and it takes no lock of the host's and waits for no thread.

A record takes about 48 bytes, so the 8 MiB buffer holds about 170,000 transitions between two wakes of the writer. A spec run comes nowhere near that, so in the gate `lossless` adds virtually zero cost; stress benches fill it and slow down cleanly.

### What is recorded first

This issue instruments `HandleTable` (`host/core/HandleTable.swift`): `mint`, `route`, `held`, `update`, `drainReleased`, and `discard` (with slot index, generation, and kind from `04-handle-kinds.md`), for the page's table and each worker instance's. That is six call sites in one type that prove the family, converter, and gate stage.

Each other machine is instrumented by the issue that owns its model. The ones that need it have a participant on another thread or queue:

| Model | Why real runs matter | Transitions to record |
|---|---|---|
| `models/worker_pool.qnt` | worker threads reply while the main thread cancels, times out or tears down | `startWork`, `pumpWork` with the slot it chose, `workerBegan`, `workerPosted`, `workerReplied` with its outcome, `cancelWork` with the state it found, `expire`, `teardownWorkers` |
| `models/worker_wait.qnt` | a job parks and is woken from another thread | `park`, `wake`, `resume`, `stop` requested and `stop` observed |
| `models/handle_table.qnt` | Roc frees boxes at any point in a call; a job's files cross to the page | this issue |
| `models/http_transfer.qnt` | a completion already hopping from the session's queue against a cancel | optional; `finishHttp` posted and delivered |

A machine whose every transition happens on the main thread gains little: the replay of generated traces already drives the same code in every order the model has. `turn_queue`, `held_effects` and the models of menus, lists and windows are in that group and record nothing.

## Checking a capture

`scripts/models.roc -- validate CAPTURE…` checks captures, and `scripts/src/Trace.roc` is the pure converter:

```roc
Row : { seq : U64, turn_id : U64, kind : [Step, Snapshot], model : Str, instance : Str, action : Str, args : List(I64) }

TraceError : [
	EmptyCapture,
	IncompleteCapture({ status : Str, lost : U64 }),
	MissingInitialSnapshot({ model : Str, instance : Str, seq : U64 }),
	NonMonotonicSeq({ prev : U64, got : U64 }),
	MalformedArgs({ seq : U64, raw : Str }),
	UnknownAction({ model : Str, action : Str, seq : U64 }),
	EmptyWindow({ model : Str, instance : Str, seq : U64 }),
]

convert : {
	rows : List(Row),
	status : [Complete, Partial(U64), SummaryOnly, Missing],
	stopped_seq : [Unbounded, At(U64)],
	crash_mode : [Strict, AllowTruncated],
	window_size : U64,
} -> Try(List({ file_name : Str, source : Str }), TraceError)
```

The runner reads a capture with `/usr/bin/sqlite3` (checking subprocess exit code and malformed output): one query for `measurement_status` and `metadata.stopped_seq`, and one for `transitions` ordered by `(model, instance, seq)`. `Trace` turns those rows into Quint modules, taking constants from the head of an instance's first snapshot. It needs no knowledge of any model because rows already carry the model's action names.

First, the verdict on the input:
- Refuse any capture whose `transitions` status is `Partial(lost)`, `SummaryOnly`, or `Missing` in one sentence naming the capture and lost count (`IncompleteCapture`).
- A capture taken without `lossless` is valid input when `status` is `Complete`.
- A drop counted strictly after `stopped_seq` is session shutdown rather than mid-run loss: `Trace` truncates the trace at `stopped_seq`.
- A capture that ended in a crash (`final_state = app_crashed`) is refused unless `--truncated` (`AllowTruncated`) is passed, which validates only complete snapshot-bounded windows (dropping any trailing unclosed window after the last snapshot).

For each `(model, instance)` pair, `Trace` enforces strictly increasing `seq`, requires a `Snapshot` row before the first `Step`, and cuts windows of at most `window_size` (`200`) steps, writing each window as one Quint `run`:

```quint
module handle_table_page_0003 {
  import handle_table_rules(CAPACITY = 64).* from "../../models/handle_table"

  run window3Test = restore([64, 1, 0, 3, 0, 0, 2 /* … */])
    .then(mint(7))          // seq 41
    .then(route(7))         // seq 42
    .then(drainReleased)    // seq 44
    .expect(matches([64, 1, 1, 3, 0, 0, 2 /* … */]))
}
```

`quint test --backend=typescript` then runs every window. `a.then(b)` fails when `b` is not enabled after `a`, printing `Error [QNT513]: Cannot continue in 'then' because the highlighted expression evaluated to false` with line and action. The runner maps that line back to `seq` and prints context from the capture: the preceding 10 transitions, thread id, and via `turn_id` the turn/job kind, node, and handler. The closing `.expect(matches(...))` compares the model's state with the host's next snapshot, catching state divergence even when every step was enabled.

An action missing from the model stops the check in one sentence naming the model, action, and `seq` (`UnknownAction`). The runner also prints per-action counts so unreached actions stand out.

Each validated model defines `action restore(state)` and `def matches(state)` beside its rules, keeping `nondet` choices deterministic via recorded arguments and `observed` findings ("What the host cannot record"). The search-based fallback (`quint run` on a state-only list) is documented in `models/README.md` for manual debugging only and never used in the gate.

Cutting windows at `200` steps avoids Node's default stack overflow in Quint 0.35.0 (`2,000` chained steps overflow Node; `1,200` pass).

### What waiting changes

Any trace the host produces under `lossless` must be allowed by the model, so validation stays sound (`Partial` never turns into a false pass). Because waiting slows producers and serializes tight races, benches run twice: uninstrumented for timing and `lossless` for validation. Captures without `lossless` are also validated whenever `measurement_status` is `Complete`, and TSan builds (`tooling/05`) are validated too.

### What it needs on a machine

`/usr/bin/sqlite3` (added to `Blueprint.roc`'s `Expect` list), Node, and Quint (`0.35.0` via `models/package-lock.json`). The host test binary writes real captures using the vendored system SQLite stubs (`observatory/01`).

### Cost

Reading 200,000 rows via `/usr/bin/sqlite3` takes ~0.2 s. Validation cost in Quint 0.35.0 with `--backend=typescript` on Apple silicon (64-slot handle table):

| Transitions | Time |
|---|---|
| 2,000 (10 windows of 200) | 8.0 s |
| 20,000 (100 windows of 200) | 72 s |
| 20,000 (20 windows of 1,000) | 76 s |

`Trace` splits output into files of at most 2,000 transitions so `scripts/models.roc` can run Quint across files in parallel.

### What runs where

In `check`, the `models` stage validates (capped at 2,000 transitions per model, keeping whole windows from the start of each instance and reporting skipped counts):

- Captures from the host test binary's threaded cases (plain and TSan builds);
- Captures from `examples` specs exercising each machine: `handle_table` from Checksum (`examples/checksum`), Music (`examples/starter`), and `tests/apps/files`; `worker_pool` from Mandelbrot (`examples/mandelbrot`) and `tests/apps/workers` (including the crashing-job spec).

Every runner requests captures with `ROC_HOST_OBSERVE=lossless,to=PATH` via `SpecRun.Run.env` (`cli/SpecRun.roc:26`). Once `observatory/17-gate-check-captures.md` lands, both checks share the single capture per spec.

The daily `models.yml` workflow validates full spec captures without the 2,000-transition cap plus each bench harness's `lossless` capture. `scripts/models.roc -- validate --from-seq N --windows K` inspects slices of multi-hundred-thousand-row stress captures by hand.

## Modelling

Quint: `models/handle_table.qnt` gains `restore` and `matches`, importing `handle_table_rules` at the snapshot capacity. `models/observe_writer.qnt` remains replay-only because the recorder cannot record itself.

roc-star: `tests/star/scripts/correctness.roc` tests `Trace.convert`: valid captures convert deterministically; every transition of an instance appears once in `seq` order inside its snapshot window; instances never mix in one window; any status other than `Complete` returns `Err(IncompleteCapture(...))`; missing initial snapshot, unknown action, non-monotonic `seq`, and malformed args return typed errors without crashing. `tests/star/scripts/perf.roc` checks `Trace.convert` is `Linear` in row count.

### The rule for other areas' Modelling sections

Every model keeps `host/tests/<Name>ModelTests.swift` replay and witnesses (`tooling/03`). A model with off-main-thread participants (worker thread/coroutine, dispatch/delegate queue, render callback, child process exit) also specifies:

1. recorded transitions by action name, integer/boolean arguments, and recording thread;
2. split `Posted` / `Delivered` crossings, and ring handoffs for non-blocking threads;
3. bound constants with `restore` and `matches`;
4. capture sources (`examples/`, `tests/apps/`, `host/tests/`, `bench/`);
5. environment-observing actions recording finer findings while keeping `env...` actions for simulation and paired witnesses;
6. zero-refcount closes derived by owner sets rather than recorded as a standalone transition.

Main-thread-only models state "replay only: every transition is on the main thread".

## Tests

- A threaded test case in `host/tests/` mints and retires handles across the page table and two worker tables while recording, and `models` validates its capture.
- Corruption checks on copies modified with `sqlite3`: a `route` for an unminted slot fails at its exact `seq`; a tampered snapshot generation fails at the closing `expect(matches(...))`; a `Partial` family fails before conversion.
- A threaded finding test (added when `files` adds `env...` actions to `handle_table`) edits a file between reads without recording the edit and validates via `readPosted` findings.
- `Trace.roc` `expect`s cover integer/bool args, snapshots, multi-model filtering, `stopped_seq` truncation, `--truncated` crash mode, and unknown actions.
- `tests/apps/files` specs record captures in `examples` and pass validation.

## Documentation

- `docs/checking.adoc`, "Model the host's state machines" (how-to): add "Validate a model from real runs" covering which models need it, instrumentation rules, split crossings, `env...` findings, `restore`/`matches`, `validate` usage, failure diagnostics, manual search fallback, and the 2,000-transition gate cap.
- `docs/architecture.adoc`, "Effects and threads" (explanation): "record where it takes effect" rule and a Mermaid sequence diagram of `workerPosted` / `workerReplied`.
- `docs/conventions.adoc`, "The models" (reference): mark each model `replay only` or `validated from captures`.
- `docs/captures.adoc` and `docs/observatory.adoc`: document the `transitions` table's purpose and link to `docs/checking.adoc`.
- Release notes: none.

## Examples

No app changes. Checksum (`examples/checksum`), Music (`examples/starter`), Mandelbrot (`examples/mandelbrot`), `tests/apps/files`, and `tests/apps/workers` supply captures from their specs.

## Decisions

- **Keep `--backend=typescript` in both `check` and `models.yml`**: Do not switch automation to Quint's `rust` backend because it downloads an unpinned `quint_evaluator` binary into `~/.quint` outside `models/package-lock.json`.
- **Cap `check` validation at 2,000 transitions per model**: Keep `2,000` transitions (`10` windows of `200`, ~8 s per model) in the PR gate and run full uncapped captures in the daily `models.yml` workflow.

## Acceptance Criteria

- [ ] `scripts/src/Trace.roc` parses captures cleanly, enforces `Complete` status, monotonic `seq`, initial snapshots, `stopped_seq` boundaries, and 200-step `.then()` windows, and returns typed `TraceError`s without crashing.
- [ ] `scripts/models.roc -- validate` uses Quint `0.35.0` `--backend=typescript`, maps `QNT513` failures back to `seq` and `turn_id`, and runs in `blueprint run check -- models` (2,000-transition cap) and `models.yml` (uncapped).
- [ ] `host/core/HandleTable.swift` records `mint`, `route`, `held`, `update`, `drainReleased`, and `discard` via AppKit-free `Observe` hooks (`swiftc -typecheck` of `host/core/` stays green), and `models/handle_table.qnt` defines `restore` and `matches`.
- [ ] `tests/star/scripts/{correctness,perf}.roc` (`max_growth: Linear`), `Trace.roc` `expect`s, threaded capture tests, `sqlite3`-corrupted negative capture tests, and spec capture validations pass.
- [ ] `docs/checking.adoc`, `docs/architecture.adoc`, `docs/conventions.adoc`, `docs/captures.adoc`, and `docs/observatory.adoc` are updated; `blueprint run check` passes.

## References

- https://quint.sh/docs/model-based-testing
- Quint 0.35.0 `then`, `expect`, and `fail` (`builtin.qnt`)
- "Check host state machines with Quint models in the gate"; "Model the worker pool's placement, cancel and timeout in Quint"; "Let a worker job wait without holding a pool slot"
- "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE"; "Add --observe to macos.roc dev, run and test"; "Check every example's capture in the gate"
- `roc-native-windows/models/README.md` (Windows replays canvas witnesses only and does not validate captures)
