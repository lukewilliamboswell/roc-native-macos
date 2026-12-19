---
title: Assert native work in a spec and record each measured step
area: observatory
kind: feature
size: M
depends_on: ["Count the host's native work and record it per layout pass", "Add --observe to macos.roc dev, run and test", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [tests/star/spec-work/ (new), cli/Spec.roc, scripts/src/Spec.roc (copy), cli/SpecRun.roc, scripts/src/SpecRun.roc (copy), host/Simulated.swift, host/Spec.swift, host/Observe.swift, host/ObserveWriter.swift, observatory/queries/spec_steps.sql, examples/counter/tests/specs/work.scm, examples/contacts/tests/specs/search-select.scm, bench/grid/tests/specs/, docs/observatory.adoc, docs/specs.adoc, docs/test.adoc, docs/captures.adoc]
---

An author pins what a step costs the host, in the spec that pins what it
costs Roc: `(expect-work (view-create = 0) (fitting-size <= 1))` after a
click fails when the click starts building views. Recorded with
`test --observe`, each measured step is a row in the capture with its
counters and its time. Today a spec bounds the engine's counters and the
page heap (`cli/Spec.roc:821-824`, `host/Simulated.swift:151-165`) and
nothing on the host's side, so a host change that doubles the views a list
makes passes every spec.

## Proposed API

```scheme
(click (button "+"))
(expect-work (view-create = 0) (attr-apply <= 2) (window-resize = 0))
```

`(expect-work (COUNTER BOUND N) ...)` checks the native work the previous
step caused, as on Windows. `BOUND` is `<=`, `=` or `>=`. `COUNTER` is a
name from the host's counter table, and an unknown one is a parse error that
lists the names. An `(await-work)` between the step and the `expect-work`
extends the step, so the bound covers the work its effects did. A failure
lists every counter the step moved:

```
expected view-create = 0 for (click (button "+")), saw 12 (moved: view-create 12, attr-apply 40, layout-pass 1)
```

The existing `expect-metric-delta` family keeps the engine's counters and
its `(mark-metrics)` baseline. The two stay separate because the engine's
names come from roc-signals' work record and the host's from
`host/Work.swift`.

## Host work

The host reports and the tool judges, as for every expectation
(`host/Spec.swift:20-27`). The host copies the counter block each time it
begins a step that acts on the window (a click, a fill, a hover), which
costs one small copy on the main thread. The `metrics` observation
(`host/Simulated.swift:151`) gains one line per counter that moved since
that copy, `|step NAME COUNT`. An `await-work` step takes no copy, which is
how it extends the step before it. `expect-work` lowers to the `metrics`
observation the other metric expectations already use
(`cli/Spec.roc:1105-1110`), so step numbers do not change, and `Spec.judge`
compares each bound with the lines. `cli/Spec.roc` keeps the list of counter
names, and the check compares it with the host's table, so a counter added
on one side fails the gate until the other has it.

When a capture records, the observation of a measured step also writes the
work report:

- a `spec_steps` row: the spec file and test name, the step's text and
  position, its start and end on the recorder's clock, the peak resident
  size, and the bounds as written in `expectation`;
- `spec_step_work` rows, one per counter the step moved;
- `spec_step_spans` rows, the step's time by phase (engine, apply, layout).

The mount is step `mount` at line 0. The host learns names and positions
from the lowered spec, which today carries neither
(`cli/Spec.roc:187-192`): in a recording run the `metrics` step of an
`expect-work` carries the measured step's line, column and text and the
bounds' text as fields, and a setup line carries the spec's file and the
test's name. A run that does not record lowers as it does now.

`spec_steps.sql` is written for macOS: each step with its counters, time and
memory. The Windows columns for GDI and USER handles are 0.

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

## Open questions

- Who records the verdict? The Windows host judges `expect-work` itself and
  writes `passed`. Here the tool judges after the app has exited, and the
  host cannot know. Recommendation: the host records facts and the bound's
  text, and the macOS schema lets `passed` be NULL. The tool prints the
  verdict, as it does for every other expectation.
- `expect-work` as on Windows, or native counters as more names for
  `expect-metric-delta`? One family is less to learn. Recommendation:
  `expect-work`, so a spec line reads the same on both platforms and the
  engine's counter names stay the engine's.
- This issue changes the spec grammar, which the `tooling` area's work on
  the spec runner also changes. Recommendation: land this after that area's
  grammar changes, or fold the `expect-work` parsing into them and keep the
  counters and the work report here.

## References

- Windows precedent: `docs/spec-runner.adoc` ("Assert native work", "Read
  the work report"); `host/src/observe/schema.sql` (`spec_steps`,
  `spec_step_work`, `spec_step_spans`); `observatory/queries/spec_steps.sql`.
- This repository: `cli/Spec.roc` (`lower_measured`, `metric_names`,
  `judge`), `docs/apps.adoc` today ("Work metrics", "Allocations").
