---
title: Validate logs of real host runs against the Quint models
area: tooling
kind: tooling
size: M
depends_on: ["Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE"]
needs_roc_signals_release: no
touches: [host/Files.swift, host/tests/, models/handle_table.qnt, scripts/src/Trace.roc (new), scripts/models.roc, scripts/check_all.roc, tests/star/scripts/, Blueprint.roc, .github/workflows/models.yml, docs/contributing.adoc, docs/architecture.adoc, docs/observatory.adoc, docs/conventions.adoc]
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

- A transition is recorded at the point it takes effect, by the thread that makes it. State one thread owns is recorded on that thread, before it does anything else to the machine: `WorkPool` is main-thread state (`host/Workers.swift:824-825`), and a handle table belongs to one instance and its thread (`host/Files.swift:57-60`). State a lock guards is recorded while the lock is held.
- The sequence number is taken and the record appended inside the recorder's one lock, so the order of `seq` is the order things happened in.
- Record, then publish. What crosses threads is two transitions, never one: a worker records `workerPosted` and then hops, and the main thread records `workerReplied` when the hop runs. The model has both actions, so every order the scheduler produces between them is a trace the model either allows or refuses.
- Order comes from `seq` alone. `at_ns` is for a person reading.
- Instances are separate traces. Each pair of model and instance is validated on its own against a model of one instance: the page's handle table and each worker's are different traces of `handle_table`.
- A snapshot is recorded when an instance first records and after every 200 of its steps. It is a list of integers with the model's constants first, such as the table's capacity of 64 (`host/Files.swift:47`), in the order the model's `restore` action defines.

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

The observatory's issue decides what each thread does when the buffer is full, and checks in `models/observe_writer.qnt` that a waiting producer is always released. What it means for a model's author:

- The main thread, a worker thread, the file queue (`host/Files.swift:219`) and the HTTP delegate queue (`host/Http.swift:238`) may wait. The window stalls or a job takes longer, and a timeout may then fire that would not have.
- The frame callback runs on the main thread (`host/Drawing.swift:1264`). It waits before it begins a frame, so a frame is late and never half-drawn.
- The audio render callback (`host/AudioAnalysis.swift:318`) must never wait and never calls the recorder. What a model needs from it goes into a ring that thread alone writes, and a thread that may wait drains the ring and records. The record's place in the sequence is when it was drained, so the model has that step as a posted action. A full ring is a counted drop even under `lossless`, which makes the family `partial`, and the validator then refuses the capture. Nothing is lost silently.
- The host installs no signal handler. One that arrives later sets a flag, and the thread that sees the flag records.
- A producer that waits while holding one of the host's locks stalls every thread that wants that lock. It cannot deadlock with the writer: the writer takes only the recorder's lock, which a waiting producer has let go of, and it takes no lock of the host's and waits for no thread.

That draft reckons a record at about 48 bytes, so the 8 MiB buffer holds about 170,000 transitions between two wakes of the writer. A spec run comes nowhere near that, so in the gate `lossless` is a guarantee that costs nothing. The stress benches do fill it, and there the host slows down.

### What is recorded first

This issue instruments `HandleTable`: `mint`, `route`, `held`, `update` and `drainReleased` (`host/Files.swift:95-160`), with the slot's index and generation, for the page's table and each worker instance's. That is five call sites in one type that needs no refactor, and it proves the family, the converter and the stage.

Each other machine is instrumented by the issue that owns its model. The ones that need it have a participant on another thread or queue:

| Model | Why real runs matter | Transitions to record |
|---|---|---|
| `models/worker_pool.qnt` | worker threads reply while the main thread cancels, times out or tears down | `startWork`, `pumpWork` with the slot it chose, `workerBegan`, `workerPosted`, `workerReplied` with its outcome, `cancelWork` with the state it found, `expire`, `teardownWorkers` |
| `models/worker_wait.qnt` | a job parks and is woken from another thread | `park`, `wake`, `resume`, `stop` requested and `stop` observed |
| `models/handle_table.qnt` | Roc frees boxes at any point in a call; a job's files cross to the page | this issue |
| `models/http_transfer.qnt` | a completion already hopping from the session's queue against a cancel | optional; `finishHttp` posted and delivered |

A machine whose every transition happens on the main thread gains little: the replay of generated traces already drives the same code in every order the model has. `turn_queue`, `held_effects` and the models of menus, lists and windows are in that group and record nothing.

## Checking a capture

`scripts/models.roc -- validate CAPTURE…` checks captures, and `scripts/src/Trace.roc` is the converter, a pure module. The runner reads a capture with the `sqlite3` program: one query for the family's status and one for a model's rows, ordered by instance and `seq`. `Trace` turns those rows into Quint modules, taking the constants from the head of an instance's first snapshot. It needs no knowledge of any model, because the rows already speak the model's names.

First the verdict on the input. The validator refuses a capture whose `transitions` family is not `complete`, in one sentence that names the capture and how many rows were lost. A `summary` capture records no transitions and is refused the same way. A capture taken without `lossless` is valid input when nothing was dropped. A drop counted after `stopped_seq` is the session ending and no refusal: the trace ends at `stopped_seq`. A capture that ended in a crash is refused unless `--truncated` is passed, which checks the windows that are whole.

For each model and instance the converter cuts the rows into windows at the snapshots and writes each window as one `run`:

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

`quint test` then runs every window. `a.then(b)` fails when `b` is not enabled after `a`, so the first transition the model does not allow fails the run, and Quint prints `Error [QNT513]: Cannot continue in 'then' because the highlighted expression evaluated to false` with the generated file's line and the action. The runner maps that line back to `seq` and reads the rest from the same capture: the ten transitions before it, the thread, and through `turn_id` the turn or job it happened in, with that turn's kind, node and handler. The closing `expect` compares the model's state with the host's next snapshot, so a window also fails when every step was allowed and the host's state is still not the model's.

A transition whose action the model lacks stops the check with one sentence: the host records a transition the model has no rule for. The check also prints, for each model, how often each action appeared, so an action no real run reaches is visible.

Each validated model defines two things beside its rules: `action restore(state)`, which sets every variable from the list, and `def matches(state)`, which compares.

This form needs the capture to determine every step: each `nondet` choice of an action is an argument the host records, and a step another program took is a finding in the action that observed it ("What the host cannot record"). That is a rule for writing these models, and it keeps the check exact, with no search. The other form, for a log that records states without every choice, puts the events in a list, steps an index through it with whichever action fits, and asks `quint run` to violate the invariant "the trace is never fully consumed"; a violation is then the proof that the trace is possible. It works in Quint 0.35.0: a 2,000-event log was shown possible in 37 seconds, and a log with one impossible event ended with "No violation found". An unlucky random search prints the same line for a possible trace, so that outcome proves nothing once a step leaves the model a choice. It is documented in `models/README.md` as a way to investigate by hand, and no model in the gate depends on it.

Windows are needed for a second reason. One `run` of 2,000 chained steps overflows Node's default stack in Quint 0.35.0, and 1,200 pass. The converter cuts windows of 200 steps, far under the limit.

### What waiting changes

Any trace the host produced must be allowed by the model, however the run was slowed, so validation stays sound: a refusal is a true finding with or without the mode. What is lost is reach. A producer that waits, and more so one that waits holding a lock, runs the threads more nearly one after another, so the tight races are seen less often. The capture's timings are also no longer the app's.

So the benches run two ways. Their timing runs record nothing, as now. A second run of the same bench with `lossless` supplies the capture to validate. A third source costs nothing to try: a capture taken without `lossless` is validated when its family came out `complete`, and those are the runs whose schedule recording disturbed least. The Thread Sanitizer build disturbs the schedule in its own way and is validated too.

### What it needs on a machine

The `sqlite3` program, which macOS ships as `/usr/bin/sqlite3`; `Blueprint.roc`'s `Expect` list gains it, as the observatory's gate check needs it too. Node and Quint, as the `models` stage already needs. The host test program records a real capture with the SQLite the platform vendors and builds into its linker inputs, which the observatory area's draft adds, so a test writes with the same library an app ships with.

### Cost

Reading is negligible: the `sqlite3` program returns 200,000 transition rows from a scratch capture in 0.2 seconds. The time is Quint's, measured with 0.35.0 and `--backend=typescript` on an Apple silicon Mac, against a handle table of 64 slots:

| Transitions | Time |
|---|---|
| 2,000, in 10 windows of 200 | 8.0 s |
| 20,000, in 100 windows of 200 | 72 s |
| 20,000, in 20 windows of 1,000 | 76 s |

That is about 3.6 ms a transition whatever the window size, and nearly all of it is Quint parsing and checking the generated source: the ten windows of the first row evaluate in 0.8 seconds of the 8.0. The converter writes one file for each 2,000 transitions so the runner can check files in separate processes at once; that was not measured. What a transition costs the host to record was not measured either.

### What runs where

In `check`, the `models` stage validates, for each instrumented model:

- the capture of the host test program's threaded cases, from the plain build and from the Thread Sanitizer build once "Run the host's unit tests under Thread Sanitizer and Address Sanitizer" lands;
- the captures of the `examples` stage's runs of the specs that use the machine: for `handle_table`, those of Checksum (`examples/checksum`), Music (`examples/starter`) and the fixture `tests/apps/files`; for the pool, those of Mandelbrot (`examples/mandelbrot`) and the fixture `tests/apps/workers`, which keeps the spec that crashes a job.

The gate, the spec runs, the bench harnesses and the host's tests all ask for a capture the same way: `ROC_HOST_OBSERVE=lossless,to=PATH`, the variable behind `--observe`, passed through the `env` field `SpecRun.Run` already has (`cli/SpecRun.roc:26`). Once the observatory's "Check every example's capture in the gate" lands, both checks read the one capture each spec leaves.

Each model is capped at 2,000 transitions in the gate, about 8 seconds; the converter keeps whole windows from the start of each instance and says how many it left out.

The daily `models.yml` workflow validates every spec's capture in full, and each bench harness's `lossless` run.

By hand, and in whatever the worker spike adds to `bench/`: the stress benches, whose captures run to hundreds of thousands of transitions. `scripts/models.roc -- validate --from-seq N --windows K` checks a part of one.

## Modelling

Quint: no new model. `models/handle_table.qnt` gains `restore` and `matches`, and its rules module is imported at the capacity the capture's snapshots name. The recorder's own model, `models/observe_writer.qnt`, is the observatory's and is replay only, since the recorder cannot record itself. The convention every other area follows is below.

roc-star: `tests/star/scripts/correctness.roc` gains a target for `Trace`. For any rows, they are converted or refused with the sequence number of the bad row, and never crash; every transition of an instance appears exactly once in the output, in sequence order, in the window its snapshot opens; rows of two instances never share a window; a status other than `complete` is always refused. `tests/star/scripts/perf.roc` gains a workload: converting is `Linear` in the rows.

### The rule for other areas' Modelling sections

Every model keeps what "Check host state machines with Quint models in the gate" asks: `host/tests/<Name>ModelTests.swift`, which replays the generated traces and restates the witnesses.

A model also gets trace validation when its state machine has a participant off the main thread: a worker thread, a dispatch or delegate queue, a render callback, a child process's exit. Its Modelling section then says these things:

1. the transitions the host records, by action name, with integer and boolean arguments, and the thread each is recorded on;
2. which crossing is split into a posted and a delivered action, and what a thread that must never wait hands off;
3. that the model's rules take their bounds as constants and define `restore` and `matches`;
4. which real runs supply captures: named specs, a threaded case in `host/tests/`, a bench;
5. for each step another program can take, which host action observes it and what finding that action records. The model keeps its `env…` actions for simulation and witnesses, no capture holds one, and the observing action is enabled for every finding the environment could cause;
6. that no transition is recorded for a count reaching zero. Each owner's release is recorded by the thread that owns that owner, and the model derives the close.

No area adds a recorder, a variable or a reader. Transitions go to the capture's `transitions` family, the converter is `scripts/src/Trace.roc`, and the trace reader for replay is `host/tests/ItfTrace.swift`. A main-thread model says "replay only: every transition is on the main thread".

## Tests

- A threaded case in `host/tests/` mints and frees handles in the page's table and two worker tables while recording, and the stage validates its capture.
- Checks of the mechanism, each on a copy of that capture changed with the `sqlite3` program: a `route` that names a slot never minted must be refused at that sequence number; a snapshot with one generation changed must fail at its window's `expect`; a family marked `partial` must be refused before any conversion.
- `host/tests/` has one case for a finding: a file is edited between two reads of the threaded case's own, the capture holds no row for the edit, and it validates because `readPosted` carries what it found. This lands with the first model that has an `env…` action, which is the files area's extension of `handle_table`.
- `Trace.roc` has `expect`s for each argument kind, a snapshot row, rows of another model (left out) and an unknown action (refused).
- The `files` spec of `tests/apps/files`, the fixture that takes over the file inspector's cases, is recorded in the `examples` stage and its capture validates.

## Documentation

- `docs/contributing.adoc`, "Model the host's state machines" (how-to): a part "Validate a model from real runs": which models need it and the four things to say; how to instrument a machine (where a transition is recorded, splitting a crossing, a thread that must never wait, a step another program takes, a count that reaches zero); `restore` and `matches`; running `validate` on a capture; reading a refusal; the search form for use by hand; what the gate validates and its cap.
- `docs/architecture.adoc`, "Effects and threads" (explanation): the rule that a transition is recorded where it takes effect, with a Mermaid sequence diagram of one crossing, a worker's `workerPosted` and the main thread's `workerReplied`. `docs/conventions.adoc`, "The models" (reference) marks each model replay only or validated from captures.
- `docs/observatory.adoc`: one paragraph that the transitions tables exist for the platform's own checks, with a link to the contributor's section. That area writes the rest of the chapter.
- Release notes: none.

## Examples

No app changes. Checksum (`examples/checksum`), Music (`examples/starter`) and Mandelbrot (`examples/mandelbrot`) supply captures from the specs they have, and so do the fixtures `tests/apps/files` and `tests/apps/workers`.

## Open questions

- Whether to use Quint's Rust backend for validation outside the gate. It is the default and likely faster, and it downloads an evaluator binary on first use. I'd keep `typescript` in `check` for the pin and try `rust` in the daily run.
- The gate's cap of 2,000 transitions a model. I'd start there and raise it if the stage stays under a minute with three models.

## References

- https://quint.sh/docs/model-based-testing (trace validation described as the reverse of model-based testing; no how-to yet)
- Quint 0.35.0's built-in operators `then`, `expect` and `fail` (`builtin.qnt` in the npm package)
- "Check host state machines with Quint models in the gate"; "Model the worker pool's placement, cancel and timeout in Quint" and "Let a worker job wait without holding a pool slot" (workers)
- "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Sample individual Roc allocations at full detail" (per-thread chunks), "Add --observe to macos.roc dev, run and test" and "Check every example's capture in the gate" (observatory)
- roc-native-windows has no counterpart: its runner replays two canvas witnesses against the Rust host (`roc-native-windows/models/README.md`, "Replay the canvas witnesses against the host") and validates no captures.
