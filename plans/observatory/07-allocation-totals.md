---
title: Record Roc allocations per turn and worker job in a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Runtime.swift, host/Workers.swift, host/Simulated.swift, host/Host.swift, host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, docs/observatory.adoc, docs/captures.adoc, docs/specs.adoc]
---

An author sees which handler allocates: every turn's row carries its
allocator calls and bytes, each worker job has its own totals by size class,
and the capture tracks the live Roc heap. Today the host counts the page's
allocator calls only while a spec runs (`host/Runtime.swift:50`), as four
running totals a `metrics` step prints (`host/Simulated.swift:162-165`). A
worker job's heap is not counted (`host/Runtime.swift:32-38`), and an app
run by hand counts nothing.

## Host work

The count has one home. `pageHeap` (`host/Runtime.swift:39-46`) grows from
four fields to a tally with allocs, reallocs, frees, bytes allocated, bytes
released, and calls by the new block's size class: up to 64 B, 1 KiB,
64 KiB, 1 MiB, and larger. It counts when a spec runs or a capture records;
otherwise `roc_alloc` still pays one test of a constant. The spec metrics
(`allocations`, `reallocations`, `deallocations`, `allocated_bytes`) read
the same tally, so `expect-allocations-at-most` and a capture can never
disagree.

Bytes released need a block's size at `roc_dealloc` and `roc_realloc`, which
Roc does not pass. On the main thread the host asks `malloc_size`, which the
catalog already owns, and uses the same figure at allocation so the live
heap balances. A worker instance already keeps each block's size in its link
header (`host/Workers.swift:80-83`), and its `WorkerContext` gains the same
tally beside `liveBytes` and `liveCount` (`host/Workers.swift:99-100`).

The records, at every detail level:

- `alloc_totals`: one row per thread and turn, written when the turn ends in
  `Host.timed`. A worker thread writes its job's row when the guarded call
  returns (`host/Workers.swift:516`), with the job's id as `turn_id`, as on
  Windows. Calls outside a turn or job, such as teardown, are a row with
  `turn_id = 0`.
- `turns.alloc_bytes` and `alloc_calls`, and the allocation columns of
  `ticks` (`alloc_bytes`, `alloc_calls`, `free_calls`, `live_bytes`,
  `peak_live_bytes`), which earlier issues wrote as 0.
- `arena_released`: when a worker discards its instance
  (`host/Workers.swift:611`), its whole heap goes at once
  (`host/Workers.swift:201-210`). One row records the job, the bytes and the
  block count, and the live heap drops by that much, so no free rows are
  made up. This is the same event the Windows table records, so its
  `measurement_status` row is `complete` here.

The live heap is the main thread's net bytes plus each worker's. A worker
adds its net change to the shared figure when a job ends, under the
recorder's lock, so the allocator's hot path on a worker thread touches only
memory that thread owns. The exit summary's `memory` line gains the peak
Roc heap.

`ROC_POISON` (`host/Runtime.swift:54`) is unchanged. `metadata` records
`poison = 1` when it is set, because filling every block slows allocation
and the capture should say so.

## Modelling

Quint: none. The tally is counters. A thread adds to its own, and the one
shared figure, the live heap, changes under the recorder's lock when a job
ends. The properties that matter are arithmetic, and a host unit test
checks them over generated sequences of calls: the live heap is never
negative, it returns to its starting value once every block is freed or
its instance discarded, and the size classes sum to the calls.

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

## Open questions

- Count usable bytes (`malloc_size`) or requested bytes on the main thread?
  Usable bytes make the live heap balance; requested bytes are what the spec
  metric `allocated_bytes` reports today (`host/Runtime.swift:27`).
  Recommendation: `allocated_bytes` is requested bytes everywhere, in the
  spec metric, in `turns` and in `alloc_totals`, which is also what
  roc-star's `requested_bytes` counts. `released_bytes` and the live heap
  use usable bytes on the main thread, and the manual states both.

## References

- Windows precedent: `host/src/observe/mod.rs` (`note_alloc`, `AllocTally`,
  `note_arena_released`, the live heap); `host/src/abi.rs` (the allocator's
  calls); `docs/observatory.adoc` ("Read allocations");
  `observatory/queries/allocations.sql`.
- This repository: `docs/apps.adoc` today ("Allocations"), `docs/architecture.adoc`
  ("Instances, heaps and threads").
- `malloc_size(3)`, the evidence the catalog already records for
  `_malloc_size` (`host/interfaces.json`).
