---
title: Record Roc allocations per turn and worker job in a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Unit-test the Swift host in the check gate", "Read the host's ROC_* variables once, into one Settings value"]
needs_roc_signals_release: no
touches: [host/abi/Runtime.swift, host/workers/Workers.swift, host/driver/Simulated.swift, host/app/Host.swift, host/core/Settings.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, host/tests/AllocationTallyTests.swift (new), docs/observatory.adoc, docs/captures.adoc, docs/specs.adoc]
---

An author sees which handler allocates: every turn's row carries its
allocator calls and bytes, each worker job has its own totals by size class,
and the capture tracks the live Roc heap. Today the host counts the page's
allocator calls only while a spec runs (`host/abi/Runtime.swift`), as four
running totals a `metrics` step prints (`host/driver/Simulated.swift`). A
worker job's heap is not counted (`host/abi/Runtime.swift`), and an app
run by hand counts nothing.

## Host work

The count has one home. `pageHeap` (`host/abi/Runtime.swift`) grows from
four fields to an `AllocTally` struct with `allocs`, `reallocs`, `frees`,
`allocatedBytes` (requested), `releasedBytes` (usable), and five size-class
counters (`<= 64 B`, `<= 1 KiB`, `<= 64 KiB`, `<= 1 MiB`, `> 1 MiB`) indexed by
the requested block size (`size == 0` counts in the `<= 64 B` class and
allocates `max(size, 1)`). `Settings.countAllocations` (`host/core/Settings.swift`)
is enabled once at boot whenever a spec or capture runs; otherwise `roc_alloc`
pays one load of that immutable flag. The spec metrics
(`allocations`, `reallocations`, `deallocations`, `allocated_bytes`) read
the same tally, so `expect-allocations-at-most` and a capture can never
disagree.

Bytes released need a block's size at `roc_dealloc` and `roc_realloc`, which
Roc does not pass. On the main thread `roc_alloc` records `malloc_size(out)`
into `liveBytes` while adding requested `size` to `allocatedBytes`;
`roc_realloc` reads `oldUsable = malloc_size(ptr)` before `realloc`, then adds
requested `size` to `allocatedBytes`, `oldUsable` to `releasedBytes`, and
`malloc_size(next) - oldUsable` to `liveBytes` (clamped at 0 against signed
underflow). `roc_dealloc` adds `malloc_size(ptr)` to `releasedBytes` and
subtracts it from `liveBytes` (clamped at 0). A worker instance already keeps
each block's requested size in its link header (`host/workers/Workers.swift`),
and its `WorkerContext` keeps its own `AllocTally` beside `liveBytes` and
`liveCount` (`roc_alloc` / `roc_realloc` / `roc_dealloc` on a worker touch
only that instance's memory with zero locks and zero `Observe` calls,
preserving standing rule 13 across Zig coroutine parks).

The records, at every detail level:

```sql
CREATE TABLE alloc_totals (
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    turn_id INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    realloc_calls INTEGER NOT NULL,
    free_calls INTEGER NOT NULL,
    allocated_bytes INTEGER NOT NULL,
    released_bytes INTEGER NOT NULL,
    c_64 INTEGER NOT NULL,
    c_1k INTEGER NOT NULL,
    c_64k INTEGER NOT NULL,
    c_1m INTEGER NOT NULL,
    c_large INTEGER NOT NULL,
    PRIMARY KEY (thread_id, turn_id)
) WITHOUT ROWID;

CREATE TABLE arena_released (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    job_id INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    blocks INTEGER NOT NULL
);
```

- `alloc_totals`: one row per thread and turn, emitted when the turn ends in
  `Host.timed`. A worker thread emits its job's row when the guarded call
  returns or unwinds (`host/workers/Workers.swift`), outside Roc frames, with
  the job's id as `turn_id`, as on Windows. Calls outside a turn or job, such
  as teardown, are recorded with `turn_id = 0`.
- `turns.alloc_bytes` and `alloc_calls`, and the allocation columns of
  `ticks` (`alloc_bytes`, `alloc_calls`, `free_calls`, `live_bytes`,
  `peak_live_bytes`), which `02-capture-ticks-turns.md` initialized to 0.
- `arena_released`: when a worker discards its instance (`discardHeap`), its
  whole heap goes at once. One row records the job, the bytes and the
  block count, and the shared live heap drops by that much (clamped at 0),
  so no per-block free rows are fabricated. `arena_released`'s
  `measurement_status` row becomes `complete` here.

The shared live heap (`roc_live_bytes`, `roc_peak_bytes`) is the main
thread's net usable bytes plus each worker's net bytes. A worker adds its
delta to the shared figure when a job ends or its arena is discarded, under
the recorder's lock (never inside `roc_alloc`), so the allocator's hot path
on a worker thread touches only instance-owned memory. The exit summary's
`memory` line gains the peak Roc heap (`roc_peak_bytes`).

`ROC_POISON` (`host/abi/Runtime.swift`, read into `Settings.poisonAllocations`)
is unchanged. `metadata` records `poison = '1'` when set, because filling
every block slows allocation and the capture should say so.

## Modelling

Quint: none. The tally consists of per-instance counters updated on the owning
thread/coroutine, and the shared live-heap delta updates under the recorder's
lock outside Roc calls. The properties that matter are arithmetic, and
`host/tests/AllocationTallyTests.swift` checks them over generated call
sequences (including `size == 0`, `realloc` growth/shrink, and worker arena
discard): the live heap is never negative, it returns to its starting value
once every block is freed or its instance discarded, and the five size
classes sum to `alloc_calls + realloc_calls`.

roc-star: none added, since this issue adds no Roc. It is where a capture
and a suite must agree. roc-star's `Star.Stats` counts `allocs`,
`reallocs`, `deallocs` and `requested_bytes` for one pure function. A
turn's row counts the same calls through `roc_alloc` for the whole turn,
and `allocated_bytes` here is requested bytes too, so the two are in one
unit. For a handler whose work is one function of the app's `logic/`
package, the turn's calls are the suite's count for the same input plus the
engine's share, and the engine's share does not grow with the input. The
check below holds the platform to that.

## Tests

The counter's `work` spec already bounds a click's allocations at 22
(`examples/counter/tests/specs/work.scm`). The check records it and asserts
with `sqlite3` that the first event turn's `alloc_calls` equals what
`test --metrics` printed for that step, and that summing `alloc_totals` for
the `ui` thread over the turn gives the same number. The workers app
(`examples/workers` today, `tests/apps/workers` once it moves) gives a job row with a non-zero total and an `arena_released` row after its
`crash` spec. `allocations.sql` from the query pack runs against both.
`bench/rows`' two specs, at 2,000 and 200,000 rows, are recorded and their
selection turns must allocate the same number of blocks, which is the
agreement with a suite stated as a gate check.

## Documentation

- `docs/observatory.adoc` gains "Find which handler allocates" (how-to),
  written against Music (`examples/starter`): record a song being queued
  and read the `allocations` query beside the figure the app's
  performance suite gives for the same queue. "Compare a turn with a
  performance suite" gains the paragraph above with the two definitions
  of bytes.
- `docs/captures.adoc` gains `alloc_totals` (reference): `allocated_bytes`
  is what Roc asked for, and the live heap is what the allocator gave.
- `docs/specs.adoc`, "Allocations" (reference), says the spec metrics and
  a capture share one count, and that a capture also counts worker jobs.
- Release notes: "A capture records Roc allocations per turn and per
  worker job."

## Examples

Music (`examples/starter`, the player `macos.roc init` writes) is the
subject of the how-to: it has a `logic/` package with a performance suite,
so it is the app where a suite's count and a capture's count meet. No
app's code changes, and nothing is added to a README.

## Decisions

- **Requested vs usable byte accounting**: `allocated_bytes` counts requested bytes everywhere (spec metrics, `turns`, `alloc_totals`, matching `roc-star`'s `requested_bytes`). `released_bytes` and the live heap (`live_bytes`, `peak_live_bytes`) use usable bytes (`malloc_size` on the main thread, link-header sizes on worker arenas) so allocator rounding never causes live-heap drift.

## Acceptance Criteria

- [ ] `pageHeap` (`host/abi/Runtime.swift`) and `WorkerContext` (`host/workers/Workers.swift`) share `AllocTally` tracking allocs, reallocs, frees, requested `allocated_bytes`, usable `released_bytes`, and the 5 size classes (`<= 64 B`, `<= 1 KiB`, `<= 64 KiB`, `<= 1 MiB`, `> 1 MiB`), with zero locks or `Observe` calls inside `roc_alloc` / `roc_realloc` / `roc_dealloc`.
- [ ] Captures record `alloc_totals`, `arena_released`, `turns.{alloc_bytes, alloc_calls}`, `ticks.{alloc_bytes, alloc_calls, free_calls, live_bytes, peak_live_bytes}`, `metadata.poison`, and peak Roc heap in the exit summary.
- [ ] `host/tests/AllocationTallyTests.swift` passes under `blueprint run check -- host-tests` (plain, ASan, and TSan), verifying zero live-heap drift across `alloc(0)`, `realloc` shrink/grow, `free`, and worker `discardHeap`.
- [ ] `examples` stage verifies Counter `work.scm` turn `alloc_calls` matches `test --metrics`, `examples/workers` `crash.scm` produces `arena_released`, `allocations.sql` runs cleanly, and `bench/rows` selection turns at 2,000 and 200,000 rows allocate the same number of blocks.
- [ ] `docs/observatory.adoc`, `docs/captures.adoc`, and `docs/specs.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/observe/mod.rs` (`note_alloc`, `AllocTally`,
  `note_arena_released`, the live heap); `host/src/abi.rs` (the allocator's
  calls); `docs/observatory.adoc` ("Read allocations");
  `observatory/queries/allocations.sql`.
- This repository: `docs/specs.adoc` ("Allocations"), `docs/architecture.adoc`
  ("Instances, heaps and threads").
- `malloc_size(3)`, the evidence the catalog already records for
  `_malloc_size` (`host/interfaces.json`).
