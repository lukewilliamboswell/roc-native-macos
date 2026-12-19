---
title: Sample individual Roc allocations at full detail
area: observatory
kind: feature
size: M
depends_on: ["Record Roc allocations per turn and worker job in a capture", "Add --observe to macos.roc dev, run and test", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, host/abi/Runtime.swift, host/workers/Workers.swift, host/app/App.swift, cli/Observing.roc, tests/star/tool-args/correctness.roc, models/observe_detail_lane.qnt (new), host/tests/ObserveDetailLaneModelTests.swift (new), bench/alloc/ (new), docs/observatory.adoc, docs/captures.adoc, docs/tool.adoc, docs/architecture.adoc, docs/conventions.adoc]
---

An author recording a short session at `full` detail can see which blocks a
turn or job allocated and never freed, and how many bytes a list's growth
copied, where the totals only say how much. Totals per turn cannot tell a
leak from churn. Nothing in the host records an individual allocation today:
`roc_alloc` adds to two counters and returns (`host/abi/Runtime.swift`).

## Host work

At `full` detail each allocator call may write one `allocations` row: its
kind (`alloc`, `realloc`, `free`), address, prior address, bytes, prior
bytes and the turn or job it ran in.

```sql
CREATE TABLE allocations (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    turn_id INTEGER NOT NULL,
    at_ns INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('alloc', 'realloc', 'free')),
    address INTEGER NOT NULL,
    prior_address INTEGER,
    bytes INTEGER NOT NULL,
    prior_bytes INTEGER,
    weight INTEGER NOT NULL,
    prior_weight INTEGER NOT NULL
);
```

A busy app makes millions of allocator calls a second, far more than a
writer keeps up with, so the rows are a sample. A block is in the sample
when a hash of its address falls under a threshold: the address shifted
right by 4, multiplied by `0x9e3779b97f4a7c15`, top 32 bits compared against
`2^32 / rate`. The same address always gives the same answer, so a block's
alloc, reallocs and free are all recorded or all skipped, and an alloc with
no later free is a survivor. Blocks of 64 KiB or more are always recorded.
`weight` is how many blocks a row stands for and `prior_weight` the same for
the block the call ends, so `SUM(weight * bytes)` estimates bytes allocated
and `SUM(weight * bytes - prior_weight * prior_bytes)` the live heap. The
rate is 64 by default. The setting `sample=N` of `ROC_HOST_OBSERVE` sets it
(`1 <= N <= 1_000_000`), and `1` records every call. `metadata` holds
`alloc_sample_rate` and `alloc_sample_always_bytes`. This is the Windows
design unchanged, so `allocations.sql` reads both platforms.

These rows need a second lane, because the 8 MiB buffer is for records that
must not be lost. Detail records go to 64 KiB chunks from a bounded pool.
Each thread that records keeps its own current chunk and writes into it
without a lock: the main thread's in a global, a worker's in its
`WorkerContext` (`host/workers/Workers.swift`). Only swapping a full chunk for
a free one takes the pool's lock. Under the Zig worker runtime (standing rule
13), `roc_alloc` / `roc_realloc` / `roc_dealloc` live outside `Build.beneath_roc`
and never call a parking `zl_*` function, so a coroutine never suspends on
another thread while swapping chunks. When a worker thread or instance ends
(`discardHeap`), any partially filled current chunk is flushed to the full
queue so sampled allocations are never stranded. The pool's cap is 16 MiB, or
256 MiB at `full` detail, and the setting `buffer=N` sets it in MiB
(`1 <= N <= 4096`). Chunks are allocated as a burst needs them and reused
once written. When the pool is full the record is dropped and counted
against its thread and family, and the table's `measurement_status` becomes
`partial` with the number lost.

This issue adds three settings to `ROC_HOST_OBSERVE` and `cli/Observing.roc`
(`Settings` gains `sample_rate : U32 ?? 64` and
`detail_buffer : [DefaultForDetail, MiB(U32)] ?? DefaultForDetail`, with
`tests/star/tool-args/correctness.roc` updated to round-trip both and reject
`sample=0`, `buffer=0`, `buffer=4097`, and duplicate keys via `InvalidLimit` /
`ConflictingSetting`): `full`, `sample=N` and `buffer=N`, as in
`ROC_HOST_OBSERVE=full,sample=1` or `--observe=full,sample=1`.

Under `lossless` the pool follows the buffer's rule. A thread whose chunk
is full and that finds no free chunk queues its full chunk for the writer,
signals it and waits on the pool's `NSCondition` until a chunk comes back. It
holds no chunk and no lock of the recorder's while it waits, and the
writer needs only the pool's lock to return one, so the argument that a
waiter cannot deadlock is the buffer's. The threads that must never wait
keep dropping and counting. With `full,lossless,sample=1` every allocator
call is recorded and the app runs at the writer's speed, which is the
point of the setting and a reason to keep such a run short.

The writer puts the summary buffer first in each transaction, then at most
4 MiB of chunks, so a backlog of allocations never delays a turn's row by
more than one batch. With more than 4 MiB waiting it raises its quality of
service from utility to user-initiated until it has caught up. The index
that matches an alloc to its free, `allocations_by_address`, is built when
the capture is finalized, because keeping it current per insert halved the
Windows writer's rate. A capture that ended in a crash skips it, and
`metadata.deferred_indexes` says `'pending'` instead of `'built'`.

The `commands` rows from "Record layout passes, effects and worker jobs in a
capture" move to this lane. When any detail table drops rows (`dropped > 0`),
the exit summary adds a `detail lost` line naming it; when drops exceed half
of produced detail rows (`dropped * 2 > produced`), an `advice` line
suggests a sparser `sample=N` or lower detail level.

## Modelling

Quint: `models/observe_detail_lane.qnt` (`module observe_detail_lane_rules`,
`const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`)
models the chunk pool beside the summary buffer. Its state is each chunk's
owner (the free list, one thread, the full queue or the writer), each thread's
current chunk, the pool's size against its cap, the drops per thread and
family, and the set of sampled blocks with the rows recorded for each. The
actions carry the host's names: `noteAlloc(thread, block)`,
`noteFree(thread, block)`, `swapChunk(thread)`, `waitForChunk(thread)`,
`growPool`, `takeBatch`, `commit`, `raisePriority`, `threadExit` and `stop`,
with `PRESSURE` a constant as in `models/observe_writer.qnt`. The invariants:

- a chunk has exactly one owner, and only its owner writes to it;
- the pool never exceeds its cap, and a full pool turns a record into a
  counted drop for its thread and family;
- a full pool never costs a summary record, and each batch takes the
  summary buffer before any chunk;
- a block is sampled at its free exactly when it was sampled at its
  allocation, so a recorded free has a recorded allocation unless a drop
  was counted between them;
- a thread that exits leaves its current chunk on the full queue;
- under `Wait`, no record from a thread that may wait is dropped, a
  waiting thread owns no chunk, and whenever a thread waits `takeBatch` or
  `stop` is enabled.

Witness runs worth keeping: `poolFullDropsDetailOnlyTest`,
`poolFullWaitsThenChunkReturnsTest`, `stopWithThreadsWaitingForChunksTest`,
`workerExitsMidChunkTest` and `backlogRaisesPriorityTest`. Like the
writer's model this one is replay only, since the recorder cannot record
its own transitions. The host test,
`host/tests/ObserveDetailLaneModelTests.swift`, drives the real pool through the
same actions on two threads. It also runs under Thread Sanitizer once "Run
the host's unit tests under Thread Sanitizer and Address Sanitizer" lands,
since the lock-free write into a thread's own chunk is the part a model
cannot see.

roc-star: none. This issue adds no Roc. The sample's estimate of bytes
allocated is in requested bytes, the unit of roc-star's `requested_bytes`.

## Tests

A new bench harness, `bench/alloc`, laid out as the others are with a spec
under `tests/specs/`, runs a worker task that allocates and frees in a loop
on every worker, recorded with `ROC_HOST_OBSERVE=full` and with `full,sample=1`, and once
with `full,lossless,sample=1` for a few seconds. Its `run.sh --smoke` joins the `bench`
stage and fails unless the default sample's capture has no `gaps` and its
live-heap estimate is within 10% of the `alloc_totals` figure. The full run
reports calls a second and rows written as diagnostics that never fail.
The Windows figures (8 million calls a second from 8 threads, nothing lost
at 1 in 64, an estimate within 3%) are the target and have not been
measured on macOS.

## Documentation

- `docs/tool.adoc`, "Environment variables" (reference): the settings
  table of `ROC_HOST_OBSERVE` gains `full`, `sample=N` and `buffer=N`.
- `docs/captures.adoc` gains `allocations` (reference): a row is a sample
  unless the rate is 1, and each row's weight.
- `docs/observatory.adoc` gains "Find the blocks that survive" (how-to),
  written against Music (`examples/starter`): record with
  `--observe=full`, queue a song, and list the blocks still live. It says
  `full` is for sessions of a few minutes and what a `detail lost` line
  means.
- `docs/architecture.adoc`, "The recorder" (explanation), gains the two
  lanes and the sample.
- `docs/conventions.adoc`, "The models" (reference): `models/observe_detail_lane.qnt`, replay only.
- Release notes: "At `full` detail a capture samples individual
  allocations."

## Examples

Music (`examples/starter`) is the subject of the how-to. No app's code
changes, and nothing is added to a README. `bench/alloc` is a harness for
the recorder's cost and no example.

## Acceptance Criteria

- [ ] `cli/Observing.roc`, `tests/star/tool-args/correctness.roc`, and `host/core/Settings.swift` support `full`, `sample=N` (`1 <= N <= 1_000_000`), and `buffer=N` (`1 <= N <= 4096`), rejecting `0`, overflow, or conflicting settings.
- [ ] At `full` detail, `host/abi/Runtime.swift`, `host/workers/Workers.swift`, and `host/observe/` record sampled `allocations` rows (100% for blocks >= 64 KiB, hash-sampled otherwise) into thread-local 64 KiB chunks from a bounded pool without locks on the fast write path or `zl_*` parks inside `roc_alloc`.
- [ ] Writer prioritizes the 8 MiB summary buffer over at most 4 MiB of detail chunks per commit, raises QoS to user-initiated past 4 MiB backlog, flushes partial worker chunks on thread/instance exit, builds `allocations_by_address` on clean shutdown, and reports `detail lost` / `advice` in `ObserveSummary`.
- [ ] `models/observe_detail_lane.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 5 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/ObserveDetailLaneModelTests.swift` passes under plain and TSan `blueprint run check -- host-tests`.
- [ ] `bench/alloc/run.sh --smoke` passes in `blueprint run check -- bench`, asserting zero `gaps` at default sampling and live-heap estimate within 10% of `alloc_totals`.
- [ ] `docs/tool.adoc`, `docs/captures.adoc`, `docs/observatory.adoc`, `docs/architecture.adoc`, and `docs/conventions.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/observe/mod.rs` (`sampled_weight`,
  `note_alloc_sampled`, `ALLOC_ALWAYS_BYTES`); `host/src/observe/buffer.rs`
  (the two lanes, 64 KiB chunks); `host/src/observe/writer.rs`
  (`BATCH_CHUNKS`, `PRESSURE`, `DEFERRED_INDEXES`);
  `host/src/observe/config.rs` (the defaults); `docs/observatory.adoc`
  ("What recording costs", "Read allocations").
- https://developer.apple.com/documentation/foundation/thread/qualityofservice
