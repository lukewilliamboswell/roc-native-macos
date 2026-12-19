---
title: Check host state machines with Quint models in the gate
area: tooling
kind: tooling
size: M
depends_on: ["Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [models/ (new), models/handle_table.qnt, models/package.json, models/package-lock.json, models/traces/, scripts/models.roc (new), scripts/check_all.roc, scripts/host_tests.roc, host/tests/HandleTableModelTests.swift, host/tests/ItfTrace.swift, Blueprint.roc, .github/workflows/ci.yml, .github/workflows/models.yml (new), docs/contributing.adoc, docs/architecture.adoc, docs/conventions.adoc, docs/architecture-services.adoc]
---

A contributor who changes how a job is cancelled or how a file handle is retired writes the change into a small model first. The gate explores thousands of interleavings of the model, writes a hundred of them out as traces, and drives the Swift code through each one step by step. Today the host's concurrent parts are described in comments and tested by whole-app specs. The worker pool's rules are a 32-line comment (`host/Workers.swift:1-32`) over a pool with a queue, slots, a job table and six counters (`host/Workers.swift:826-860`); a job that is cancelled while its answer is already on its way to the main thread is covered by whichever order a spec happened to produce. roc-native-macos has no models. The Windows host has 22 (`roc-native-windows/models/README.md`).

The host is checked against its models in both directions. This issue is the first: from the model to the code, by replaying traces the model generates. "Validate logs of real host runs against the Quint models" is the second: from the code to the model, by asking whether what the host did on real threads is something the model allows.

## How it is set up

Models live in `models/<name>.qnt`, one per state machine. `models/README.md` says in a few lines what the directory holds and how to run it, and links to the manual.

Quint is pinned at 0.35.0, the version Windows uses. It is an npm package, so the pin is `models/package.json` with `models/package-lock.json`, which records every dependency's integrity hash; `npm ci --prefix models` installs it into `models/node_modules/`, and the runner calls `models/node_modules/.bin/quint`. It needs Node 18 or later, which the `macos-15` runner has. `scripts/models.roc -- --quint PATH` runs another executable. The runner passes `--backend=typescript` to every command: Quint's default backend, `rust`, downloads a `quint_evaluator` binary into `~/.quint` the first time it runs, which the lock file does not cover.

`scripts/models.roc` is the runner, ported from `roc-native-windows/scripts/models.roc`. For each model it runs these steps and stops at the first that fails:

1. `quint parse models/<name>.qnt`
2. `quint typecheck models/<name>.qnt`
3. `quint test models/<name>.qnt`, which runs every witness, a deterministic `run …Test`
4. `quint run models/<name>.qnt --invariant=allInvariants --max-steps=40 --max-samples=2000 --seed=<seed> --mbt --n-traces=100 --out-itf=build/quint-traces/<name>/gen-{seq}.itf.json`

Step 4 does two jobs in one command. It checks the invariants over 2,000 random runs of 40 steps, and it writes 100 of those runs as traces in the Informal Trace Format. With `--mbt`, each state of a trace carries two more fields: `mbt::actionTaken`, the name of the action that led to it, and `mbt::nondetPicks`, the value each `nondet` choice took. When no invariant is violated Quint keeps the longest runs. `--n-traces` cannot exceed `--max-samples`, and `--max-samples` is always passed, because Quint's default for it drops to 1 when a seed is given.

Then the runner starts the host's test program with the argument `--traces build/quint-traces`, which replays every generated trace, and every trace committed under `models/traces/`, against the Swift code.

`blueprint run test-models` runs every model, or those named, with `--max-steps`, `--max-samples`, `--n-traces` and `--seed`. `check` gains a `models` stage after `host-tests` (`scripts/check_all.roc:130-142`). In `check` the seed is fixed, so a failure repeats on the next run. A scheduled workflow, `.github/workflows/models.yml`, runs the task each day with a random seed, 20,000 samples and 1,000 traces, and prints the seed. It is separate from `nightly.yml`, which reports whether the published release still builds on the day's Roc nightly. Windows keeps its models outside `check` and CI; here they are in the gate because the replay is what stops a model and the code from drifting apart, and that only works if it runs on every pull request. When Quint is not installed the stage fails with one sentence that names `npm ci --prefix models`.

The cost, measured with Quint 0.35.0 on an Apple silicon Mac against a three-action model of the handle table: step 4 took 2.7 seconds and wrote 100 traces of 41 states, 1.8 MB in all. Steps 1 to 3 took under a second each. Replaying 4,100 steps in the test program is method calls on one object.

## How a model is tied to the Swift code

- One model per state machine. Its header comment names the Swift type and file it describes.
- A model's sizes are constants. `models/<name>.qnt` holds `module <name>_rules`, with `const` declarations for its bounds, and `module <name>`, which imports the rules at small sizes for simulation and holds the witnesses. The same rules are imported at the host's real sizes when a log is validated.
- Each transition is one named action, called from `step` inside `any { … }`, with its arguments bound by `nondet` choices named as the parameters are. Actions carry the host's names: `HandleTable` has `mint`, `route`, `held`, `update` and `drainReleased` (`host/Files.swift:95-160`), and so does its model. A rename in one is a rename in the other.

```quint
action step = any {
  nondet index = indexes.oneOf()
  mint(index),
  nondet index = indexes.oneOf()
  route(index),
  drainReleased,
}
```

  A trace state then reads `"mbt::actionTaken": "mint"` and `"mbt::nondetPicks": { "index": Some(0) }`, with `None` for a choice the action did not make. A `lastAction` variable in the model, which an earlier version of this proposal used, is not needed.
- State is the host's fields that matter and nothing else. Safety rules are `val inv…` predicates joined in `allInvariants`.
- Each model has a host test, `host/tests/<Name>ModelTests.swift`, where `<Name>` is the model's file name in camel case: `models/handle_table.qnt` has `host/tests/HandleTableModelTests.swift`. It has three parts:
  - The driver. It reads each trace with the shared `host/tests/ItfTrace.swift`, a reader of ITF over `JSONSerialization` that strips the module qualifiers from variable names. For each state after the first it calls the Swift method named by `mbt::actionTaken` with the values in `mbt::nondetPicks`, then compares the type's observable state with the trace's. A step where they differ, or where the Swift code stops and the model went on, fails with the model, the trace file, the step number and both states.
  - The witnesses. Each `run …Test` in the model is restated as a case of the same name that calls the Swift methods in the same order and checks the same outcome. `quint test` writes its traces without the two `mbt` fields, so a witness cannot go through the driver.
  - A seeded random walk that picks enabled actions on the real type and checks the invariants, written in Swift, after each. It reaches sizes the simulation's small constants do not.
- A generated trace that the Swift code fails is copied to `models/traces/<name>/` with the fix, and replayed on every run from then on.

The driver needs the state machine to be a type a test can construct and step on one thread, with its threads and system calls behind it. That is what "Unit-test the Swift host in the check gate" asks of the host-refactor area. A model for a part that has not been separated ships with its witnesses and invariants first and gains its driver when the type can be driven.

A replay runs on one thread, in an order the model chose. It cannot show what real threads do under a real scheduler. For the state machines that have a participant on another thread, the second direction covers that.

## The first models

This issue writes one model end to end, to prove the runner, the stage and the driver: `models/handle_table.qnt` with `host/tests/HandleTableModelTests.swift`. `HandleTable` (`host/Files.swift:61-160`) is the one state machine a test can construct today with no refactor, so its driver works on the day the model lands.

| Model | Covers | Actions | Invariants |
|---|---|---|---|
| `models/handle_table.qnt` | one instance's `HandleTable`, with a capacity of 3 in simulation | `mint`, `route` (Roc frees a box), `held` (a token is resolved, by its owner or a stale holder), `update`, `drainReleased` | `invLiveCountMatches`; `invStaleTokenNeverResolves`; `invRetiredKeptUntilDrain`; `invNoReuseBeforeDrain`; `invCapacityRespected` |

Its witnesses: `fullTableTest`, a table filled to capacity, where the next `mint` answers nil until a `route` and a `drainReleased` have both run; and `staleAfterReuseTest`, a handle freed and its slot minted again within one turn, where the old token must not resolve.

The other models worth writing for the host as it stands each belong to the issue that changes that part, and each depends on this one:

| Model | Covers | Written by |
|---|---|---|
| `models/worker_pool.qnt` | `WorkPool`, `WorkerSlot`, `WorkJob` (`host/Workers.swift:782-860`): placement, cancel against a reply already on its way, a worker fault, timeout, teardown | "Model the worker pool's placement, cancel and timeout in Quint" (workers) |
| `models/http_transfer.qnt` | `HttpFlight` and the delegate hop (`host/Http.swift:106-206`, `host/Effects.swift:54-62`): one answer a request, none after a cancel or a teardown, the redirect and body limits | "Give HTTP typed failures and a per-request body bound" (network) |
| `models/turn_queue.qnt` | `Host.send`, `apply` and `drain` (`host/Host.swift:154-183`, `host/Host.swift:228-444`): events arriving while a batch is applied, the acknowledgement at the head of the queue, reload | "Split Host into the app's engine side and a WindowHost per window" (host-refactor) |
| `models/held_effects.qnt` | the spec runner's held effects and virtual clock (`host/Simulated.swift`) | "Fire due timers when a spec's clock advances, and run chosen effects live" |

The worker pool matters most: it is the one part with real threads and the most states. The other three are main-thread tables, and their models are small; they earn their place through the driver, which pins the Swift type to rules written once.

`quint verify`, bounded checking with a model checker, needs a JVM and stays a command a contributor runs by hand, as on Windows.

## Host work

None in the shipped host. The work is `host/tests/` and whatever seam a model's driver needs, which belongs to the host-refactor area.

## Modelling

Quint: this issue is the adoption, and it writes `models/handle_table.qnt` with its witnesses, invariants and host test. Each worker instance has a table of its own, touched on its worker thread (`host/Files.swift:57-60`), so the model is also validated from captures; "Validate logs of real host runs against the Quint models" adds that half. Other issues add a model or extend one and depend on this issue by title.

roc-star: none. `scripts/models.roc` is argument handling with `expect`s, as on Windows.

## Tests

The `models` stage. `quint test` runs the witnesses; `HandleTableModelTests.swift` replays 100 generated traces, restates both witnesses and runs the walk. One check of the mechanism: a case loads a trace whose third step names an action the table must refuse, and expects the driver to fail at step 3.

## Documentation

- `docs/contributing.adoc`: a new how-to, "Model the host's state machines", after "Testing the host": when a change needs a model (it adds or changes something that can interleave), how to write one (types and constants, state, helpers, actions, invariants, witnesses), the rule for `step` that makes a trace replayable, how to run the suite and one model, and how to read a replay failure. A Mermaid diagram shows the two directions: model to generated traces to the Swift type, and host run to capture to Quint. `docs/conventions.adoc`, "The check gate" lists the stage and "Blueprint tasks" the task.
- `docs/conventions.adoc`: a reference section, "The models", with one row a model: the Swift type and files it describes, its invariants, and whether it is replay only or validated from captures. `docs/architecture-services.adoc`, "Workers" and `docs/architecture.adoc`, "Effects and threads" link the row that states each rule.
- `models/README.md`: what the directory is, the one command, and a link to both sections. It holds no how-to.
- Release notes: none; nothing an app author sees changes.

## Examples

None, and no fixture. Models describe the host.

## Open questions

- `--mbt` is marked experimental in Quint 0.35.0's help. I'd use it: it is the mechanism Quint's own guide and its Rust driver library build on, and the pin holds its format still. The fallback, a `lastAction` variable written by every action, works with any version.
- Fixed or random seed in `check`. I'd fix it, for a gate that fails the same way twice, and let the scheduled run search.
- Node in the gate. `blueprint run check` would need Node on a contributor's Mac. I'd require it, as the gate requires `python3` and `zip` today (`Blueprint.roc`, the `Expect` list), and say so in "Check a pull request".

## References

- https://quint.sh/docs/model-based-testing (generating traces with `--mbt`, and trace validation as the reverse direction)
- https://github.com/informalsystems/quint-connect (Quint's driver library, for Rust only; there is none for Swift)
- `roc-native-windows/models/README.md`, `roc-native-windows/scripts/models.roc`, `roc-native-windows/Blueprint.roc:58` (`test-models`)
- `roc-native-windows/models/host_handles.qnt`, the nearest Windows model to the first one here
- https://www.npmjs.com/package/@informalsystems/quint/v/0.35.0
