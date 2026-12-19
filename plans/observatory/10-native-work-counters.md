---
title: Count the host's native work and record it per layout pass
area: observatory
kind: feature
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Collect the AppKit-free logic in host/core and compile it alone", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/Work.swift (new), host/tests/WorkTests.swift (new), host/window/Views.swift, host/window/WindowHost.swift, host/app/Host.swift, host/elements/Lists.swift, host/drawing/Drawing.swift, host/driver/Bench.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, docs/observatory.adoc, docs/architecture.adoc, docs/captures.adoc, docs/architecture-views.adoc, docs/extending.adoc, docs/conventions.adoc]
---

An author, or a contributor chasing a slow window, can see what the host did
for a change as well as how long it took: how many views it made, how many
attributes it applied, whether it measured the whole window and whether it
resized it. Today the host counts none of its own work. The engine's work
record counts what Roc did (`host/abi/Engine.swift`), and the one fact
about the host's side is a comment: measuring the window rebuilds a
constraint solver over every view and takes seconds at 10,000 views
(`host/window/Views.swift`).

## Host work

A new Foundation-only file, `host/core/Work.swift`, holds one counter per
kind of native work: a fixed-size inline `WorkCounters` value block indexed
by `WorkOp: Int, CaseIterable` whose cases carry each counter's canonical
name. Because it lives in `host/core/`, `scripts/build.roc` enforces zero
AppKit imports and unit tests drive it without a window. Counting is on in
every run. An increment is one integer add on the main thread, costing
negligible overhead next to AppKit calls. A snapshot is a value copy of the
`WorkCounters` block, and `WorkCounters.delta(from:to:)` returns the
element-wise difference (using saturating subtraction so counters never
underflow).

The first counters and where each is taken:

| Counter | Counts | Site |
|---|---|---|
| `roc-turn` | engine calls | `Host.timed` (`host/app/Host.swift`) |
| `command-bytes` | bytes of commands applied | `Host.apply` (`host/app/Host.swift`) |
| `view-create` | views made | `makeView` (`host/window/Views.swift`) |
| `view-remove` | views taken out of the window | `forget` (`host/app/Host.swift`) |
| `attr-apply` | attributes applied to a view | `applyAttr` (`host/window/Views.swift`) |
| `refresh` | owners brought up to date | `refresh` (`host/window/Views.swift`) |
| `arrange` | stacks arranged | `arrange` (`host/window/Views.swift`) |
| `layout-pass` | passes that ran AppKit layout | `WindowHost.sync` (`host/window/Views.swift`, `host/window/WindowHost.swift`) |
| `fitting-size` | constraint measurements | `WindowHost.sync`, `host/elements/Lists.swift` |
| `window-resize` | window content resizes | `WindowHost.sync`, `host/drawing/Drawing.swift` (`window-size`) |
| `list-reload`, `list-row-reload` | table reloads, whole and by row | `host/elements/Lists.swift` |
| `row-materialize` | deferred list rows built | `materialize` (`host/app/Host.swift`) |
| `display-forced` | displays the host forced | `Bench.end` (`host/driver/Bench.swift`) |

`roc-turn` and `command-bytes` are the Windows names for the same things.
The rest name AppKit work, where Windows names Win32 calls. A site that
turns out to matter later gets a counter in the same table.

```sql
CREATE TABLE sync_work (
    sync_id INTEGER NOT NULL REFERENCES syncs (id),
    op TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (sync_id, op)
) WITHOUT ROWID;
```

When a capture records, each `WindowHost.sync` writes the counters that
moved (`count > 0`) as `sync_work` rows at `summary` detail. A sync's span
runs from the end of the previous sync, so the work of applying its turns'
commands belongs to it. `syncs.sql` from the query pack then reports native
work per changed node with no change.

`native_calls`, the Windows table with one row per counted call and its
window handle, stays `unavailable`: the counts per sync answer the same
question here, and a row per `applyAttr` at 10,000 views would be the
capture's largest table for little gain.

The `ROC_BENCH` panel recounts every view by walking the window twice a
second (`host/driver/Bench.swift`). It reads the counters instead:
`max(0, Int64(viewCreate) - Int64(viewRemove))`.

## Modelling

Quint: none. A counter is an integer the main thread adds to, and a
snapshot is a copy. Nothing interleaves. `host/tests/WorkTests.swift`
checks the rules over generated increment sequences: `delta(from:to:)`
equals the work done between snapshots, and `delta` saturates cleanly at 0.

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
- `docs/extending.adoc` gains "Count a new kind of native work"
  (how-to).
- `docs/architecture.adoc` ("The directories") and `docs/conventions.adoc` ("Where things go") list `host/core/Work.swift`.
- Release notes: "A capture records the host's native work for each
  layout pass."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, and nothing is added to a README.

## Decisions

- **Always count in every run**: Increment the native work counters unconditionally on every run rather than gating behind a spec or capture flag. A conditional branch costs as much as the add itself, and specs that bound native work execute the exact same code paths as shipped builds.

## Acceptance Criteria

- [ ] `host/core/Work.swift` defines `WorkOp` (all 14 counters) and `WorkCounters` (Foundation-only, passing the `host/core/` import and `swiftc -typecheck` checks), and `Bench` (`host/driver/Bench.swift`) reads `view-create - view-remove` rather than walking views.
- [ ] All 14 counter call sites (`Host`, `WindowHost`, `Views`, `Lists`, `Drawing`, `Bench`) increment unconditionally, and captures write non-zero `sync_work` rows per `WindowHost.sync` at `summary` detail and above.
- [ ] `host/tests/WorkTests.swift` passes under `blueprint run check -- host-tests`, verifying snapshot deltas and saturation across generated increment sequences.
- [ ] `examples` and `bench` stages record Counter `increment` (zero `view-create` and `window-resize` after mount) and `bench/grid` `grid-60` (zero `layout-pass` on hover syncs), and run `syncs.sql` cleanly.
- [ ] `docs/captures.adoc`, `docs/observatory.adoc`, `docs/architecture-views.adoc`, `docs/architecture.adoc`, `docs/extending.adoc`, and `docs/conventions.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/work.rs` (`Op`, `Work`, `touch`);
  `host/src/window/recording.rs` (`sync_work` rows);
  `docs/spec-runner.adoc` ("Assert native work", the counter table);
  `observatory/queries/syncs.sql`.
- This repository: `bench/grid/README.adoc`, `docs/architecture-views.adoc`
  ("Layout").
