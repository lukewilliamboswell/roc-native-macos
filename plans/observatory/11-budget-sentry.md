---
title: Judge each layout pass with a budget sentry
area: observatory
kind: feature
size: M
depends_on: ["Count the host's native work and record it per layout pass", "Add --observe to macos.roc dev, run and test", "Emit signpost intervals so Instruments shows turns and frames", "Check pure Roc with roc-star correctness and performance suites", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/Work.swift, host/core/Settings.swift, host/window/Views.swift, host/window/WindowHost.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, host/tests/WorkTests.swift, cli/App.roc, cli/Observing.roc, tests/star/tool-args/correctness.roc, docs/observatory.adoc, docs/checking.adoc, docs/captures.adoc, docs/tool.adoc]
---

An author running `roc macos.roc dev` is told when one change costs far more
native work than it should: a line on standard error names the layout pass,
the counter that ran away and the elements that changed. A capture holds the
same findings beside each pass, so nobody has to read every row to find the
bad one. Today nothing watches. A change that rebuilds a thousand views for
one edited label is found by feel, or by a spec an author thought to write.

## Host work

The sentry judges each `WindowHost.sync` from facts the host already has
when the pass ends: the native work counters it moved, the number of nodes
the batch changed, and its duration. It flags a sync when either holds:

- Any judged counter exceeds `max(256, 16 * changedNodes)` (including
  `changedNodes == 0` on a `relayout`-only pass, which gets the 256 floor).
  The judged counters are the ones a change causes: `view-create`,
  `view-remove`, `attr-apply`, `refresh`, `arrange`, `fitting-size`,
  `window-resize`, `list-reload`, `list-row-reload` and `row-materialize`.
  `roc-turn`, `command-bytes` and `display-forced` are not judged.
- The sync took more than 16 ms (`16_000_000` ns), one frame at 60 Hz.

Both limits are the Windows ones. The mount's sync (`is_mount == 1`) is
skipped, since building the window is out of proportion by design. When
multiple judged counters exceed the allowance in one sync, each writes its
own `per-node` `findings` row (and a `slow` row if `> 16 ms`), while the
stderr rate-limiter prints at most one line per second naming the worst
offending counter and holding back the rest.

```sql
CREATE TABLE findings (
    id INTEGER PRIMARY KEY,
    sync_id INTEGER NOT NULL REFERENCES syncs (id),
    kind TEXT NOT NULL CHECK (kind IN ('per-node', 'slow', 'whole-redraw', 'paint-in-sync')),
    op TEXT NOT NULL,
    value INTEGER NOT NULL,
    per_node INTEGER NOT NULL
);
```

The sentry is a setting of the one switch, `sentry`, in
`ROC_HOST_OBSERVE` and in the tool's `--observe`. It adds no variable.
With it, every sync is judged, and when a capture records each finding is
a `findings` row: `sync_id`, `kind` (`'per-node'` or `'slow'`), `op`,
`value`, and the allowance in `per_node`. The table keeps the Windows
`CHECK` on `kind`, whose other two values (`'whole-redraw'`,
`'paint-in-sync'`) describe Win32 painting and are never written here.
`syncs.sql` lists findings with their passes unchanged, and the exit summary
gains a `sentry` line with the count and the worst pass.

A sentry with no capture file is `ROC_HOST_OBSERVE=sentry,to=none`.
`to=none` (`NoFile`) was introduced in `15-signposts-instruments.md`: the
record points run, and the host opens no file, starts no writer thread and
allocates no buffer. `to=none` without any non-file sink (`sentry` or
`signposts`) fails with `NothingToRecord`, and `to=none` combined with
`lossless` or `max=N` fails with `NothingToKeep`. The settings combine as
they read:

| Value | Capture | Findings |
|---|---|---|
| `1` | yes | none; no sync is judged |
| `sentry` | yes | `findings` rows, and lines on standard error |
| `sentry,to=none` | no | lines on standard error |

In the tool, `Settings` in `cli/Observing.roc` gains `sentry` (alongside
the `detail`, `pressure`, `max_mib`, `sample_rate`, `detail_buffer`,
`signposts`, and `to` fields from earlier issues):

```roc
Observing := [].{
	Sentry : [Unjudged, Judged]

	Settings := {
		detail : Detail ?? Standard,
		pressure : Pressure ?? Drop,
		max_mib : U32 ?? 2048,
		sample_rate : U32 ?? 64,
		detail_buffer : [DefaultForDetail, MiB(U32)] ?? DefaultForDetail,
		signposts : [NoSignposts, Signposts] ?? NoSignposts,
		sentry : Sentry ?? Unjudged,
		to : [DefaultPath, At(Str), NoFile] ?? DefaultPath,
	}

	ParseError : [
		UnknownSetting(Str),
		ConflictingSetting(Str),
		InvalidLimit(Str),
		EmptyPath,
		EmptySettings,
		## `to=none` with neither `sentry` nor `signposts`.
		NothingToRecord,
		## `lossless` or `max=N` with `to=none`.
		NothingToKeep,
	]
}
```

`macos.roc dev` passes `ROC_HOST_OBSERVE=sentry,to=none` to the app unless
the author passed `--observe` or `ROC_HOST_OBSERVE` is already set in the
environment, so a session under `dev` is judged and writes nothing. `dev
--observe` records and judges (setting `sentry` alongside `--observe`'s
settings, or omitting `sentry` if `--observe` only asked for a capture
without `sentry`). The sentry prints at most one line a second, and the next
line says how many it held back:

```
roc-native-macos: budget: sync 412 changed 1 node, attr-apply 1,204 (allowed 256), 31.2 ms
  ui-vstack/ui-list/ui-row/ui-text
```

A shipped app and a spec run leave it off, because a spec asserts its own
bounds. Off, it costs one branch per sync. The judgement itself is a pure
function of three numbers and a counter block, with no AppKit in it, so it
sits in `host/core/Work.swift` beside the counters.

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
- `docs/checking.adoc` gains "Watch a running app's budget" (how-to),
  with the two rules and their limits.
- Release notes: "`macos.roc dev` reports a layout pass whose native work
  is out of proportion to its change."

## Examples

No example should trip the sentry, so none shows a finding, and no app's
code changes. The finding the how-to reads comes from the failing case in
`bench/rows`, a harness. Nothing is added to a README.

## Decisions

- **Start with Windows sentry limits (`max(256, 16 * changed)`, `16 ms`)**: Use the Windows thresholds as the initial floor across AppKit views, raising a limit only for a specific counter if a healthy example capture hits a false positive.
- **Enable `sentry,to=none` by default in `macos.roc dev`**: Enable the sentry automatically during `dev` (unless overridden by `--observe` or `ROC_HOST_OBSERVE`), since healthy passes emit zero lines and the check costs one branch per sync.

## Acceptance Criteria

- [ ] `host/core/Work.swift` implements pure `judge` (`max(256, 16 * changedNodes)` per judged counter and `> 16 ms` duration, skipping `is_mount == 1`) and 1-second stderr rate limiting; `host/tests/WorkTests.swift` verifies `judge` and rate-limiting counts.
- [ ] `cli/Observing.roc`, `tests/star/tool-args/correctness.roc`, `cli/App.roc`, and `host/core/Settings.swift` support `sentry` (`Unjudged`/`Judged`) and default `dev` to `sentry,to=none` when neither `--observe` nor `ROC_HOST_OBSERVE` is set.
- [ ] Captures write `findings` rows (`per-node`, `slow`), `syncs.sql` lists them, and `ObserveSummary` adds the `sentry` exit summary line.
- [ ] `bench/rows` spec triggers a `per-node` `attr-apply` finding under both `sentry,to=<path>` (1 `findings` row, 0 in Counter) and `sentry,to=none` (stderr `budget:` line, no file created).
- [ ] `docs/tool.adoc`, `docs/observatory.adoc`, `docs/captures.adoc`, and `docs/checking.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/work.rs` (`sentry`: `PER_NODE`, `FLOOR`,
  `FRAME_US`, `QUIET_US`, `judged`, `judge`); `docs/contributing.adoc`
  ("Watch a running app's budget"); `host/src/observe/schema.sql`
  (`findings`); `observatory/queries/syncs.sql`.
- This repository: `host/window/Views.swift` (`sync`), `cli/App.roc`
  (`dev_run`).
