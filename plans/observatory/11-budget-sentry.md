---
title: Judge each layout pass with a budget sentry
area: observatory
kind: feature
size: M
depends_on: ["Count the host's native work and record it per layout pass", "Add --observe to macos.roc dev, run and test", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Work.swift, host/Views.swift, host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, cli/App.roc, docs/observatory.adoc, docs/contributing.adoc, docs/captures.adoc, docs/tool.adoc, cli/Observing.roc]
---

An author running `roc macos.roc dev` is told when one change costs far more
native work than it should: a line on standard error names the layout pass,
the counter that ran away and the elements that changed. A capture holds the
same findings beside each pass, so nobody has to read every row to find the
bad one. Today nothing watches. A change that rebuilds a thousand views for
one edited label is found by feel, or by a spec an author thought to write.

## Host work

The sentry judges a sync from facts the host already has when the pass
ends: the native work counters it moved, the number of nodes the batch
changed, and its duration. It names a sync when one of these holds:

- A counter exceeds the greater of 256 and 16 times the changed nodes. The
  judged counters are the ones a change causes: `view-create`,
  `view-remove`, `attr-apply`, `refresh`, `arrange`, `fitting-size`,
  `window-resize`, `list-reload`, `list-row-reload` and `row-materialize`.
  `roc-turn`, `command-bytes` and `display-forced` are not judged.
- The sync took more than 16 ms, one frame at 60 Hz.

Both limits are the Windows ones. The mount's sync is skipped, since
building the window is out of proportion by design.

The sentry is a setting of the one switch, `sentry`, in
`ROC_HOST_OBSERVE` and in the tool's `--observe`. It adds no variable.
With it, every sync is judged, and when a capture records each finding is
a `findings` row: `sync_id`, `kind` (`per-node` or `slow`), `op`,
`value`, and the allowance in `per_node`. The table keeps the Windows
`CHECK` on `kind`, whose other two values (`whole-redraw`, `paint-in-sync`)
describe Win32 painting and are never written here. `syncs.sql` lists
findings with their passes unchanged, and the exit summary gains a `sentry`
line with the count and the worst pass.

A sentry with no capture file is `ROC_HOST_OBSERVE=sentry,to=none`.
`to=none` is new here: the record points run, and the host opens no file,
starts no writer thread and allocates no buffer. `to=none` with nothing
that needs the record points (`sentry` here, `signposts` later) is a fatal
error in one sentence, and so is `to=none` with `lossless`, since there is
nothing to keep. The settings combine as they read:

| Value | Capture | Findings |
|---|---|---|
| `1` | yes | none; no sync is judged |
| `sentry` | yes | `findings` rows, and lines on standard error |
| `sentry,to=none` | no | lines on standard error |

In the tool, `Settings` in `cli/Observing.roc` gains two closed choices
and `parse` two reasons:

```roc
Settings : {
	detail : [Summary, Standard, Full],
	pressure : [Drop, Wait],
	## Whether each layout pass is judged.
	sentry : [Unjudged, Judged],
	## Where the capture goes. `NoFile` is `to=none`.
	to : [DefaultPath, At(Str), NoFile],
}

parse : Str -> Try(Settings, [
	UnknownSetting(Str),
	PathNotLast,
	EmptyPath,
	## `to=none` with no setting that uses the record points.
	NothingToRecord,
	## `lossless` with `to=none`.
	NothingToKeep,
])
```

`macos.roc dev` passes `--observe=sentry,to=none` to the app unless the
author gave `--observe` or set the variable, so a session under `dev` is
judged and writes nothing. `dev --observe` records and judges. The sentry
prints at most one line a second, and the next line says how many it held
back:

```
roc-native-macos: budget: sync 412 changed 1 node, attr-apply 1,204 (allowed 256), 31.2 ms
  ui-vstack/ui-list/ui-row/ui-text
```

A shipped app and a spec run leave it off, because a spec asserts its own
bounds. Off, it costs one branch per sync. The judgement itself is a pure
function of three numbers and a counter block, with no AppKit in it, so it
sits in `host/Work.swift` beside the counters.

The host judges here, where the style guide would have Roc judge and the
host report facts. The sentry runs inside the host on every pass of a live
app with no tool attached, and its limits are constants of the host, so it
stays in Swift as it stays in Rust on Windows. A spec's own bounds are
still judged by the tool.

## Modelling

Quint: none. `judge` is a pure function of a counter block and three
numbers. The line limiter holds two values, the time of the last line and
the count held back, and only the main thread touches them. Host unit
tests cover both: `judge` over generated counter blocks against the two
rules, and the limiter over generated times (at most one line a second,
and the held count it prints equals the findings it held).

roc-star: the suite `tests/star/tool-args/correctness.roc`, which "Add
--observe to macos.roc dev, run and test" starts, gains the two new
choices in its generator of `Settings`, so its round trip (any `Settings`
written as text parses back to itself) covers them, and two properties:
text with `to=none` and neither `sentry` nor `signposts` is
`NothingToRecord`, and text with `to=none` and `lossless` is
`NothingToKeep`, whatever else it holds. No performance suite: the text is
a handful of words.

## Tests

`bench/rows` gains a spec whose one step rewrites every row in sight,
recorded with `ROC_HOST_OBSERVE=sentry,to=<scratch path>`. The same spec
runs once more with `sentry,to=none`: the `budget:` line is on standard
error and no file exists. The check asserts with `sqlite3` that the
capture has exactly one `per-node` finding naming `attr-apply`, and that
the counter's capture has none. A contrived window like that belongs in a
bench harness and in no example. Findings in the examples' own captures
are the business of "Check every example's capture in the gate".

## Documentation

- `docs/tool.adoc` (reference): "Environment variables" gains the `sentry`
  setting and `to=none` in the table of `ROC_HOST_OBSERVE`, and "Commands"
  says `dev` judges every layout pass.
- `docs/observatory.adoc` gains "Read the sentry's findings" (how-to):
  what a `budget:` line means, how to find its pass in a capture, and that
  a healthy app prints none. It is written against Contacts
  (`examples/contacts`), which stays silent while a person searches.
- `docs/captures.adoc` gains `findings` (reference).
- `docs/contributing.adoc` gains "Watch a running app's budget" (how-to),
  with the two rules and their limits.
- Release notes: "`macos.roc dev` reports a layout pass whose native work
  is out of proportion to its change."

## Examples

No example should trip the sentry, so none shows a finding, and no app's
code changes. The finding the how-to reads comes from the failing case in
`bench/rows`, a harness. Nothing is added to a README.

## Open questions

- Is 256 the right floor for AppKit? The Windows floor was set for Win32
  calls, and one changed stack here refreshes every child it arranges.
  Recommendation: start with the Windows limits, record every example and
  bench harness, and raise a limit only for a counter that is named on a
  capture a person judges healthy.
- Should `dev` turn the sentry on by default? Recommendation: yes, as on
  Windows. It is silent on a healthy app and costs a branch.

## References

- Windows precedent: `host/src/work.rs` (`sentry`: `PER_NODE`, `FLOOR`,
  `FRAME_US`, `QUIET_US`, `judged`, `judge`); `docs/contributing.adoc`
  ("Watch a running app's budget"); `host/src/observe/schema.sql`
  (`findings`); `observatory/queries/syncs.sql`.
- This repository: `host/Views.swift:883` (`sync`), `cli/App.roc:267-272`
  (the environment `dev` passes).
