---
title: Sample individual Roc allocations at full detail
area: observatory
kind: feature
size: M
depends_on: ["Record Roc allocations per turn and worker job in a capture", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Observe.swift, host/ObserveWriter.swift, host/ObserveSummary.swift, host/Runtime.swift, host/Workers.swift, host/App.swift, models/observe_detail_lane.qnt (new), host/tests/ObserveDetailLaneModelTests.swift (new), bench/alloc/ (new), docs/observatory.adoc, docs/captures.adoc, docs/tool.adoc, docs/architecture.adoc]
---

An author recording a short session at `full` detail can see which blocks a
turn or job allocated and never freed, and how many bytes a list's growth
copied, where the totals only say how much. Totals per turn cannot tell a
leak from churn. Nothing in the host records an individual allocation today:
`roc_alloc` adds to two counters and returns (`host/Runtime.swift:25-28`).

## Host work

At `full` detail each allocator call may write one `allocations` row: its
kind (`alloc`, `realloc`, `free`), address, prior address, bytes, prior
bytes and the turn or job it ran in.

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
rate is 64 by default. The setting `sample=N` of `ROC_HOST_OBSERVE` sets it,
and 1 records every call. `metadata` holds `alloc_sample_rate` and
`alloc_sample_always_bytes`. This is the Windows design unchanged, so
`allocations.sql` reads both platforms.

These rows need a second lane, because the 8 MiB buffer is for records that
must not be lost. Detail records go to 64 KiB chunks from a bounded pool.
Each thread that records keeps its own current chunk and writes into it
without a lock: the main thread's in a global, a worker's in its
`WorkerContext` (`host/Workers.swift:92`). Only swapping a full chunk for a
free one takes the pool's lock. The pool's cap is 16 MiB, or 256 MiB at
`full` detail, and the setting `buffer=N` sets it in MiB. Chunks are
allocated as a burst needs them and reused once written. When the pool is
full the record is dropped and counted against its thread and family, and
the table's `measurement_status` becomes `partial` with the number lost.

This issue adds three settings to the one variable and no variable or flag
of its own: `full`, `sample=N` and `buffer=N`, as in
`ROC_HOST_OBSERVE=full,sample=1` or `--observe=full,sample=1`.

Under `lossless` the pool follows the buffer's rule. A thread whose chunk
is full and that finds no free chunk queues its full chunk for the writer,
signals it and waits on the pool's condition until a chunk comes back. It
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
`metadata.deferred_indexes` says so.

The `commands` rows from "Record layout passes, effects and worker jobs in a
capture" move to this lane. When a detail table lost most of its rows, the
exit summary adds a `detail lost` line that names it and an `advice` line: a
sparser sample or a lower detail level.

## Modelling

Quint: `models/observe_detail_lane.qnt` models the chunk pool beside the
summary buffer. Its state is each chunk's owner (the free list, one thread,
the full queue or the writer), each thread's current chunk, the pool's
size against its cap, the drops per thread and family, and the set of
sampled blocks with the rows recorded for each. The actions carry the
host's names: `noteAlloc(thread, block)`, `noteFree(thread, block)`,
`swapChunk(thread)`, `waitForChunk(thread)`, `growPool`, `takeBatch`,
`commit`, `raisePriority`, `threadExit` and `stop`, with `PRESSURE` a
constant as in `models/observe_writer.qnt`. Its `step` calls each action
directly inside `any { … }`. The invariants:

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
- Release notes: "At `full` detail a capture samples individual
  allocations."

## Examples

Music (`examples/starter`) is the subject of the how-to. No app's code
changes, and nothing is added to a README. `bench/alloc` is a harness for
the recorder's cost and no example.

## References

- Windows precedent: `host/src/observe/mod.rs` (`sampled_weight`,
  `note_alloc_sampled`, `ALLOC_ALWAYS_BYTES`); `host/src/observe/buffer.rs`
  (the two lanes, 64 KiB chunks); `host/src/observe/writer.rs`
  (`BATCH_CHUNKS`, `PRESSURE`, `DEFERRED_INDEXES`);
  `host/src/observe/config.rs` (the defaults); `docs/observatory.adoc`
  ("What recording costs", "Read allocations").
- https://developer.apple.com/documentation/foundation/thread/qualityofservice
