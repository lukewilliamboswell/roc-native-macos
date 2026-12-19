---
title: Check every example's capture in the gate
area: observatory
kind: tooling
size: M
depends_on: ["Add --observe to macos.roc dev, run and test", "Judge each layout pass with a budget sentry", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [scripts/check_all.roc, scripts/src/CaptureCheck.roc (new), observatory/queries/gate.sql (new), tests/star/capture-check/ (new), Blueprint.roc, .github/workflows/ci.yml, docs/checking.adoc, docs/conventions.adoc]
---

A contributor who breaks the recorder, or makes an example do native work
out of proportion to a change, learns it from `blueprint run check`. Every
example's specs are recorded as they run, and each capture must be whole
and free of findings. Today the gate runs every example's specs
(`scripts/check_all.roc:320-350`) and knows nothing of a capture, so a
recorder that loses rows, or an example whose every keystroke rebuilds its
list, passes. The Windows platform checks all its example recordings in CI
with `scripts/check_observatory.py`.

## Host work

None in the host. The stages that run specs (`examples`, `bench`, and the
fixture apps under `tests/apps/<name>`) pass each spec run
`ROC_HOST_OBSERVE=lossless,to=<a fresh path under build/observatory/>`,
through the `env` field of `SpecRun.Run` (`cli/SpecRun.roc`), cleaning
`build/observatory/` at the start of the run so stale files never linger.

Each spec is recorded once and the capture is read twice: by this check,
and by the `models` stage of "Validate logs of real host runs against the
Quint models", which reads the `transitions` family of the same file. The
gate records with `lossless` so that neither reader meets a dropped
record. A spec run puts far less than 8 MiB through the buffer, so the
setting costs the gate nothing in practice and is a guarantee when a
runner is slow. After a spec
passes, the stage runs one query file, `observatory/queries/gate.sql`,
against its capture with `/usr/bin/sqlite3 -readonly -cmd ".dbconfig
dqs_dml off" -cmd ".dbconfig dqs_ddl off"`. Any non-zero exit code or SQL
error fails immediately, and the file returns one row per broken rule and
nothing for a healthy capture. `scripts/src/CaptureCheck.roc` turns the
rows into the stage's problems, one sentence each, naming the example, the
spec and the capture's path:

```roc
CaptureCheck := [].{
	WorkerOutcome : [LostCrash, LostMemory, Failed, Timeout, Cancelled]

	RuleViolation := { rule : Str, detail : Str }

	ExpectedOutcome := { outcome : WorkerOutcome, count : U64 }

	SpecMetadata : { example : Str, spec : Str, capture_path : Str }

	## Parse `; capture: <outcome> <count>` annotations from a spec file.
	## Rejects unknown outcomes or zero/non-integer/overflowing counts.
	parse_expectations : Str -> Try(List(ExpectedOutcome), [BadCaptureComment({ line : U64, text : Str })])

	## Judge query rule rows against expected outcomes; fails if any
	## expectation was unmet or any unexpected rule violated.
	judge_capture : { meta : SpecMetadata, violations : List(RuleViolation), expected : List(ExpectedOutcome) } -> List(Str)

	## Verify exact 1:1 correspondence between ran specs and capture paths.
	verify_capture_set : { ran : List(Str), found : List(Str) } -> List(Str)
}
```

The rules, which follow the Windows checker's:

- the file exists and is non-empty;
- `PRAGMA quick_check` answers exactly `ok` and `PRAGMA foreign_key_check` is empty;
- `final_state` is `'complete'` and `clean_shutdown` is `1`;
- `recorder_health` shows no failed writer, no output limit and no omitted
  events, `gaps` is empty, and `pressure` is `'wait'`;
- the families every run has (`ticks`, `turns`, `syncs`, `findings`, `logs`)
  are `'complete'`, and no family is `'partial'`;
- there is at least one `mount` turn and one `mount` sync;
- `logs` holds no `crashed` and no `expect_failed`;
- `findings` holds no `per-node` finding.

Two Windows rules change. A lost worker fails the Windows check; here
the workers app has a spec that crashes a job on purpose
(`examples/workers/tests/specs/crash.scm`, or
`tests/apps/workers/tests/specs/crash.scm` once Mandelbrot replaces it in
M4), so a spec may list the outcomes it expects in a comment the check
reads, `; capture: lost-crash 1`, and any other lost job fails (while a
malformed `; capture:` comment fails parsing with its line number). Windows
fails a capture whose work assertion did not pass; here the tool judges
assertions and has already failed the spec.

Time never fails the gate. The stage prints the five slowest syncs across
all captures and the count of `slow` findings as a report, because a shared
CI runner's timings say little.

Every capture a spec is expected to leave must exist, and no other may:
the check walks the specs it ran and never globs the directory loosely,
verifying exact 1:1 correspondence via `CaptureCheck.verify_capture_set` so
an old good capture cannot stand in for a missing one. A `(demo …)` spec
is skipped by `SpecRun.tests!` and has no capture.

Recording every spec costs time, and the stage reports the total it
added. It adds no switch to turn recording off: a local run is narrowed
with `EXAMPLES=`, as today (`scripts/check_all.roc`).

## Modelling

Quint: none. The check reads finished files. The recorder's own state
machine is `models/observe_writer.qnt`, and this stage is the check that
the real writer reaches the model's `Final` state with nothing dropped in
every example.

roc-star: `tests/star/capture-check/correctness.roc` checks
`scripts/src/CaptureCheck.roc` over generated lists of rule rows and
generated expectation comments. Its properties: no rows and no expectation
give no problem; every row gives exactly one problem that names its rule;
an expected outcome removes exactly the rows it names and nothing else; an
expectation the capture did not meet is itself a problem; and the set of
specs with a capture must equal the set that ran.
`tests/star/capture-check/perf.roc` bounds the judgement as `Linear` in the
rows.

This stage is also where a suite and a capture are held to each other. For
each example with a `logic/` package and a roc-star performance suite, the
stage prints the suite's allocation count for a workload beside the
capture's `alloc_calls` for the turn that runs it, as a report. The
difference is the engine's share, and a change in it between two commits
is worth a look.

## Tests

The stage is its own test for a healthy tree. The rules are tested against
captures built to break each one: a small Roc script writes them with the
`sqlite3` shell from the schema, one per rule, and the check must name
exactly that rule for each. No device, network or system service is
involved, since every capture comes from a driven spec.

## Documentation

- `docs/conventions.adoc`, "The check gate" (reference), says the
  `examples` and `bench` stages record and check every spec, and lists the
  rules and the `; capture:` comment. It says a new example's specs are
  recorded with no extra step, and that timings are reported and never
  fail.
- `docs/checking.adoc` gains "Read a failed capture check" (how-to):
  the line the gate prints, opening the capture it names, and the query
  to run first.
- Release notes: "The gate records every example's specs and checks each
  capture."

## Examples

Every example is covered, as on Windows: each spec of each of the nine
apps, each fixture under `tests/apps/` and each bench harness leaves a
capture, and each is checked. No app's code changes. The examples become
the recorder's test bed, so an example that is a realistic app with
effects, worker jobs and a surface tests more of the recorder than a
fixture would.

## Decisions

- **Record inside `examples` and `bench` stages**: Pass `ROC_HOST_OBSERVE=lossless,to=...` directly during the `examples` and `bench` stages rather than adding a separate `observatory` stage that would run every spec twice; `models` reads the `transitions` table from the same capture files.
- **Report `slow` findings without failing the gate**: Print `slow` findings and the 5 slowest syncs as a diagnostic report rather than failing CI on shared-runner wall-clock noise; `expect-work` bounds and bench harnesses catch structural regressions deterministically.

## Acceptance Criteria

- [ ] `scripts/check_all.roc` cleans `build/observatory/` before running, passes `ROC_HOST_OBSERVE=lossless,to=...` via `SpecRun.Run.env` for every non-demo spec in `examples`, `tests/apps/`, and `bench`, and invokes `observatory/queries/gate.sql` via `sqlite3 -readonly` with `dqs_dml off` and `dqs_ddl off`.
- [ ] `scripts/src/CaptureCheck.roc` implements `parse_expectations`, `judge_capture`, and `verify_capture_set`, rejecting malformed `; capture:` comments, missing/extra captures, unmet expectations, or violated `gate.sql` rules.
- [ ] Synthetic tests generate captures violating each `gate.sql` rule (corrupted DB / `quick_check`, foreign key mismatch, incomplete `final_state`, `gaps`, `partial` family, missing mount turn/sync, unexpected `crashed`/`expect_failed` log, `per-node` finding, unexpected lost worker) and verify `CaptureCheck` names each exact rule.
- [ ] `tests/star/capture-check/correctness.roc` and `tests/star/capture-check/perf.roc` (`max_growth: Linear`) pass under `blueprint run check -- star`.
- [ ] `blueprint run check` runs cleanly end-to-end (recording and verifying every example, fixture, and bench capture), and prints the 5 slowest syncs, `slow` finding counts, and suite-vs-capture allocation comparisons.
- [ ] `docs/conventions.adoc` and `docs/checking.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `scripts/check_observatory.py` (`REQUIRED`, `inspect`,
  `verify`); `.github/workflows/ci.yml` (the step that runs it);
  `docs/observatory.adoc` ("Check all example recordings").
- This repository: `scripts/check_all.roc` (`examples!`, `bench!`),
  `cli/SpecRun.roc`, `docs/conventions.adoc` ("The check gate").
- https://www.sqlite.org/pragma.html#pragma_quick_check
