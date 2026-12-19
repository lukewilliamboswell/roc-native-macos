---
title: Count the host's native work and record it per layout pass
area: observatory
kind: feature
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Work.swift (new), host/Views.swift, host/Host.swift, host/Lists.swift, host/Drawing.swift, host/Bench.swift, host/Observe.swift, host/ObserveWriter.swift, docs/observatory.adoc, docs/architecture.adoc, docs/captures.adoc, docs/architecture-views.adoc, docs/contributing.adoc]
---

An author, or a contributor chasing a slow window, can see what the host did
for a change as well as how long it took: how many views it made, how many
attributes it applied, whether it measured the whole window and whether it
resized it. Today the host counts none of its own work. The engine's work
record counts what Roc did (`host/Engine.swift:19-22`), and the one fact
about the host's side is a comment: measuring the window rebuilds a
constraint solver over every view and takes seconds at 10,000 views
(`host/Views.swift:879-882`).

## Host work

A new file, `host/Work.swift`, holds one counter per kind of native work: a
fixed block of integers in raw memory, indexed by an enum whose cases carry
the counter's name. Counting is on in every run. An increment is one add at
a known address on the main thread, against the microseconds each AppKit
call costs. A snapshot is a copy of the block, and the work of a span is the
difference of two snapshots.

The first counters and where each is taken:

| Counter | Counts | Site |
|---|---|---|
| `roc-turn` | engine calls | `Host.timed` (`host/Host.swift:216`) |
| `command-bytes` | bytes of commands applied | `Host.apply` (`host/Host.swift:228`) |
| `view-create` | views made | `makeView` (`host/Views.swift:191`) |
| `view-remove` | views taken out of the window | `forget` (`host/Host.swift:508`) |
| `attr-apply` | attributes applied to a view | `applyAttr` (`host/Views.swift:326`) |
| `refresh` | owners brought up to date | `refresh` (`host/Views.swift:961`) |
| `arrange` | stacks arranged | `arrange` (`host/Views.swift:991`) |
| `layout-pass` | passes that ran AppKit layout | `sync` (`host/Views.swift:913`) |
| `fitting-size` | constraint measurements | `host/Views.swift:918`, `host/Lists.swift:275` |
| `window-resize` | window content resizes | `host/Views.swift:924`, `host/Drawing.swift:1408` |
| `list-reload`, `list-row-reload` | table reloads, whole and by row | `host/Lists.swift:214`, `:227`, `:246` |
| `row-materialize` | deferred list rows built | `materialize` (`host/Host.swift:486`) |
| `display-forced` | displays the host forced | `Bench.end` (`host/Bench.swift:90`) |

`roc-turn` and `command-bytes` are the Windows names for the same things.
The rest name AppKit work, where Windows names Win32 calls. A site that
turns out to matter later gets a counter in the same table.

When a capture records, each sync writes the counters it moved as
`sync_work` rows (`sync_id`, `op`, `count`), at `summary` detail. A sync's
span runs from the end of the previous one, so the work of applying its
turns' commands belongs to it. `syncs.sql` from the query pack then reports
native work per changed node with no change.

`native_calls`, the Windows table with one row per counted call and its
window handle, stays `unavailable`: the counts per sync answer the same
question here, and a row per `applyAttr` at 10,000 views would be the
capture's largest table for little gain.

The `ROC_BENCH` panel recounts every view by walking the window twice a
second (`host/Bench.swift:153-161`). It reads the counters instead:
`view-create` less `view-remove`.

## Modelling

Quint: none. A counter is an integer the main thread adds to, and a
snapshot is a copy. Nothing interleaves. A host unit test checks the one
rule with any content: the difference of two snapshots is the work done
between them, for generated sequences of increments.

roc-star: none. This issue adds no Roc. The counters are the host's half
of what a suite's `Bench.workload` measures for the Roc half: a workload
bounds how a function grows, and the counters show whether the host's work
for the resulting change grows with the change or with the window.

## Tests

The check records two specs and reads `sync_work` with `sqlite3`. The
counter's `increment` shows no `view-create` and no `window-resize` after
the mount's sync. `bench/grid`'s `grid-60` spec, three hovers over 3,600
cells, shows syncs with no `layout-pass`, which is the property that harness
exists to keep (`bench/grid/README.adoc`). Both are driven specs.

## Documentation

- `docs/captures.adoc` gains `sync_work` and the table of counters
  (reference).
- `docs/observatory.adoc` gains "See what the host did for a change"
  (how-to), written against Contacts (`examples/contacts`) with its
  10,000-card fixture: after typing a search, read the `syncs` query and
  see that the pass made views for the rows in sight and none for the
  rest.
- `docs/architecture-views.adoc`, "Layout" (explanation), names the
  counters that mark the cheap and the expensive path through `sync`.
- `docs/contributing.adoc` gains "Count a new kind of native work"
  (how-to).
- Release notes: "A capture records the host's native work for each
  layout pass."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, and nothing is added to a README.

## Open questions

- Count in every run, or only while a spec or capture is on? Recommendation:
  every run, as Windows does. A branch per site costs as much as the add,
  and a spec that asserts work then runs the same code a shipped app does.

## References

- Windows precedent: `host/src/work.rs` (`Op`, `Work`, `touch`);
  `host/src/window/recording.rs` (`sync_work` rows);
  `docs/spec-runner.adoc` ("Assert native work", the counter table);
  `observatory/queries/syncs.sql`.
- This repository: `bench/grid/README.adoc`, `docs/architecture.adoc`
  ("Layout").
