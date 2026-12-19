---
title: Assert native work in a spec and record each measured step
area: observatory
kind: feature
size: M
depends_on: ["Count the host's native work and record it per layout pass", "Add --observe to macos.roc dev, run and test", "Check pure Roc with roc-star correctness and performance suites", "Locate every kind of control in a spec, and aim `choose` and `files` at one"]
needs_roc_signals_release: no
touches: [tests/star/spec-work/ (new), cli/Spec.roc, scripts/src/Spec.roc (copy), cli/SpecRun.roc, scripts/src/SpecRun.roc (copy), cli/Observe.roc, host/driver/Simulated.swift, host/driver/Spec.swift, host/core/Work.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, observatory/queries/spec_steps.sql, examples/counter/tests/specs/work.scm, examples/contacts/tests/specs/search-select.scm, bench/grid/tests/specs/, docs/observatory.adoc, docs/specs.adoc, docs/test.adoc, docs/captures.adoc]
---

An author pins what a step costs the host, in the spec that pins what it
costs Roc: `(expect-work (view-create = 0) (fitting-size <= 1))` after a
click fails when the click starts building views. Recorded with
`test --observe`, each measured step is a row in the capture with its
counters and its time. Today a spec bounds the engine's counters and the
page heap (`cli/Spec.roc`, `host/driver/Simulated.swift`) and
nothing on the host's side, so a host change that doubles the views a list
makes passes every spec.

## Proposed API

```scheme
(click (button "+"))
(expect-work (view-create = 0) (attr-apply <= 2) (window-resize = 0))
```

```roc
## Native work counters tracked by `host/core/Work.swift`.
WorkCounter : [
	RocTurn,
	CommandBytes,
	ViewCreate,
	ViewRemove,
	AttrApply,
	Refresh,
	Arrange,
	LayoutPass,
	FittingSize,
	WindowResize,
	ListReload,
	ListRowReload,
	RowMaterialize,
	DisplayForced,
]

## Comparison operator for a work assertion.
WorkBound : [AtMost, Exact, AtLeast]

## One `(COUNTER BOUND N)` clause inside `(expect-work ...)`.
WorkRule : { counter : WorkCounter, bound : WorkBound, limit : U64 }

## Parse a counter name; fails with `UnknownWorkCounter` listing valid names.
work_counter_from_str : Str -> Try(WorkCounter, [UnknownWorkCounter(Str)])

## Pure verdict over observed counter counts for one step.
judge_work : { rules : List(WorkRule), observed : List({ counter : WorkCounter, count : U64 }), step : Str, pos : Pos } -> List(Problem)
```

`(expect-work (COUNTER BOUND N) ...)` requires at least one clause (an empty
`(expect-work)` or negative/non-integer/overflowing `N` is a parse error with
the form's position) and checks the native work the previous acting step
caused, as on Windows. `BOUND` is `<=`, `=` or `>=`. `COUNTER` is a
name from the host's counter table, and an unknown one is a parse error that
lists the names. An `(await-work)` between the acting step and `expect-work`
extends the step, so the bound covers the work its effects did. Placed
immediately after mount, `(expect-work ...)` checks mount work; consecutive
`(expect-work ...)` expectations after one acting step check the same step's
counters. A failure lists every counter the step moved:

```
expected view-create = 0 for (click (button "+")), saw 12 (moved: view-create 12, attr-apply 40, layout-pass 1)
```

The existing `expect-metric-delta` family keeps the engine's counters and
its `(mark-metrics)` baseline. The two stay separate because the engine's
names come from roc-signals' work record and the host's from
`host/core/Work.swift`.

## Host work

The host reports and the tool judges, as for every expectation
(`host/driver/Spec.swift`). The host copies the counter block (`WorkCounters`)
each time it begins an acting step on the window (a click, a fill, a hover,
or mount at start). The `metrics` observation (`host/driver/Simulated.swift`)
gains one line per counter that moved since that copy, `|step NAME COUNT`.
An `await-work` step takes no copy, which is how it extends the step before
it. `expect-work` lowers to the `metrics` observation the other metric
expectations already use (`cli/Spec.roc`), so step numbers do not change,
and `Spec.judge_work` compares each bound with the lines. `cli/Spec.roc`
keeps the canonical counter list, and a gate check compares it against
`WorkOp.allCases` in `host/core/Work.swift` so a counter added on one side
fails the gate until the other has it. After editing `cli/Spec.roc` or
`cli/SpecRun.roc`, copy both to `scripts/src/` so they remain byte-identical.

When a capture records, the observation of a measured step also writes the
work report:

```sql
CREATE TABLE spec_steps (
    id INTEGER PRIMARY KEY,
    spec_file TEXT NOT NULL,
    test_name TEXT NOT NULL,
    step_text TEXT NOT NULL,
    line INTEGER NOT NULL,
    col INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    peak_rss_bytes INTEGER NOT NULL,
    expectation TEXT NOT NULL,
    passed INTEGER
);

CREATE TABLE spec_step_work (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (step_id, op)
) WITHOUT ROWID;

CREATE TABLE spec_step_spans (
    step_id INTEGER NOT NULL REFERENCES spec_steps (id),
    phase TEXT NOT NULL CHECK (phase IN ('engine', 'apply', 'layout')),
    duration_ns INTEGER NOT NULL,
    PRIMARY KEY (step_id, phase)
) WITHOUT ROWID;
```

- `spec_steps`: `passed` is nullable (`NULL` on macOS because `Spec.judge_work` runs in the tool after the app exits).
- `spec_step_work`: one row per counter the step moved.
- `spec_step_spans`: the step's time by phase (`'engine'`, `'apply'`, `'layout'`).

The mount is step `mount` at line 0. The host learns names and positions
from the lowered spec (`cli/Spec.roc`, `lower_measured`), escaping `\`, `\t`,
and `\n` via `Spec.escape` so multi-line steps never corrupt tab-delimited
fields: in a recording run the `metrics` step of an `expect-work` carries
the measured step's line, column and text and the bounds' text as fields, and
a setup line (`k = 0`) carries the spec's file and the test's name. A run
that does not record lowers as it does now.

`spec_steps.sql` (`SpecSteps` query tag in `cli/Observe.roc`) is written for
macOS: each step with its counters, time and memory. The Windows columns for
GDI and USER handles are 0.

## Modelling

Quint: none. The host copies a counter block when an acting step begins
and prints differences when asked, all on the main thread in step order.
Nothing interleaves.

roc-star: `tests/star/spec-work/correctness.roc` checks the `expect-work`
path of `cli/Spec.roc` over generated forms and generated observations. Its
properties: a rendered `expect-work` parses back to the same value; an
unknown counter or bound is an error with a position inside the form;
lowering keeps one line per step, with and without recording; and
`Spec.judge` passes exactly when every bound holds for the observed
counts, checked against a three-line reference, with a failure that names
every counter that moved. `tests/star/spec-work/perf.roc` holds two
workloads bounded `Linear`: parsing in the spec's length, and judging in
the number of bounds times the counters observed.

## Tests

`expect`s in `cli/Spec.roc` cover parsing each bound, the unknown-counter
error, lowering with and without recording, and judging with the failure
text above. `cli/Spec.roc` and `cli/SpecRun.roc` are copied to
`scripts/src/` after the change. The counter's `work` spec gains an
`expect-work` line, and `bench/grid`'s two specs gain
`(expect-work (layout-pass = 0))` after a hover, which states in the gate
the property its README claims. The check records the counter's spec and
asserts a `spec_steps` row per measured step. A spec drives the app, so
no device or network is needed.

## Documentation

- `docs/specs.adoc`, "Work metrics" (reference), gains `expect-work`: the
  counter table, the three bounds, how `await-work` extends a step and the
  failure text.
- `docs/test.adoc` gains "Assert native work" (how-to), written against
  Contacts' `search-select` spec: read what a capture showed, then pin it.
- `docs/captures.adoc` gains `spec_steps` and `spec_step_work`
  (reference).
- `docs/observatory.adoc` gains "Read the work report" (how-to).
- Release notes: "A spec can bound the host's native work with
  `expect-work`, and `test --observe` records each measured step."

## Examples

Contacts (`examples/contacts`) is the home. Its `search-select` spec gains
an `expect-work` line after the selection, with a comment above it. What a
reader learns from it: which counter a selection should move, why the
bound counts the rows in sight whatever the size of the book, and what to
change for a list of their own. Counter (`examples/counter`) gains
`tests/specs/work.scm`, the smallest spec that asserts work. Nothing is
added to a README.

## Decisions

- **Nullable `spec_steps.passed` column**: Because `Spec.judge_work` evaluates assertions in the tool after the app exits, the host records `expectation` text and `passed = NULL` rather than judging in-process.
- **Dedicated `expect-work` form**: Keep `expect-work` separate from `expect-metric-delta`, preserving cross-platform parity with Windows specs and keeping engine counter names separate from `WorkOp`.
- **Sequence after spec-grammar work**: Land `expect-work` parsing after `tooling/13-spec-locators-for-every-control.md` settles the M3 spec grammar changes.

## Acceptance Criteria

- [ ] `cli/Spec.roc` (copied byte-identical to `scripts/src/Spec.roc` and `cli/SpecRun.roc` to `scripts/src/SpecRun.roc`) parses `(expect-work (COUNTER BOUND N) ...)` (`<=`, `=`, `>=`), rejects empty `(expect-work)`, unknown counters, or negative/non-integer limits with positioned errors, and lowers step metadata escaped via `Spec.escape` when recording.
- [ ] `Spec.judge_work` passes when all bounds hold and formats failures naming the step, expected bound, observed count, and all moved counters; a gate check verifies `Spec.work_counter_names` matches `WorkOp.allCases` in `host/core/Work.swift`.
- [ ] Host snapshots `WorkCounters` at acting steps (excluding `await-work`), emits `|step NAME COUNT`, and writes `spec_steps` (`passed` nullable), `spec_step_work`, and `spec_step_spans` rows into captures; `observatory/queries/spec_steps.sql` (`SpecSteps` in `cli/Observe.roc`) runs cleanly under `dqs_dml off` / `dqs_ddl off`.
- [ ] `tests/star/spec-work/correctness.roc` and `tests/star/spec-work/perf.roc` (`max_growth: Linear`) pass under `blueprint run check -- star`.
- [ ] `expect` tests in `cli/Spec.roc` pass, `examples/counter/tests/specs/work.scm`, `examples/contacts/tests/specs/search-select.scm`, and `bench/grid/tests/specs/` include `(expect-work ...)` assertions, and `examples`/`bench` stages pass and record `spec_steps` rows.
- [ ] `docs/specs.adoc`, `docs/test.adoc`, `docs/captures.adoc`, and `docs/observatory.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `docs/spec-runner.adoc` ("Assert native work", "Read
  the work report"); `host/src/observe/schema.sql` (`spec_steps`,
  `spec_step_work`, `spec_step_spans`); `observatory/queries/spec_steps.sql`.
- This repository: `cli/Spec.roc` (`lower_measured`, `metric_names`,
  `judge`), `docs/specs.adoc` ("Work metrics", "Allocations").
