---
title: Stop a job that outgrows its `memory_limit`
area: workers
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, host/workers/WorkerContext.swift, host/workers/Builders.swift, host/workers/WorkPool.swift, host/observe/, observatory/queries/, bench/app/, host/tests/WorkerMemoryTests.swift (new), tests/star/services/, tests/apps/workers/, examples/checksum/, docs/services.adoc, docs/architecture-services.adoc]
---

Once this lands a task can say how much memory one of its jobs may use,
and a job that passes the figure is stopped with `Lost(OutOfMemory)` while
the app and its other jobs carry on. Today a job's heap is bounded only by
the machine: `allocate` reports `outOfMemory` when
`posix_memalign` fails (`host/workers/WorkerContext.swift`), which on macOS is long after the system has
begun compressing and swapping. The host already counts every instance's
live bytes (`host/workers/WorkerContext.swift`), so the check costs one
comparison per allocation.

## Proposed API

One field on `Worker.TaskProps` and `PreparedTaskProps` (and on
`StreamProps` once "Stream updates from a worker task to the page" lands),
with Windows' name and shape:

```roc
MemoryLimit : [Unlimited, Mib(U32)]

TaskProps(input, output, error) := {
	name : Str,
	run! : input => Try(output, error),
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	on_dispose : [Stop, Keep] ?? Stop,
	on_cancel : [Stop, Finish] ?? Stop,
	## The most memory one job may hold: its Roc heap and the bytes the
	## host holds for it. A job that passes it is stopped and answers
	## `Lost(OutOfMemory)`. `Mib(0)` and values above `1_048_576` are
	## contract errors.
	memory_limit : MemoryLimit ?? Unlimited,
}

thumbnail : Worker.Task(File, Bytes, ResizeError)
thumbnail = Worker.task({ name: "example.org/photos/thumbnail", run!: scale!, memory_limit: Mib(512) })
```

Windows also has `memory_expect`, `Worker.capacity` and
`with_worker_budget`. They steer its scheduler, which admits jobs against a
memory budget and evicts and re-runs them. This host has no such scheduler
and this issue does not add one, so the three are left out.

## Host work

`platform/WorkerRuntime.roc` validates `memory_limit` in a pure helper
`checked_memory_mib : MemoryLimit -> Try(U32, [InvalidMemoryLimit])`
(returning `0` for `Unlimited`, `n` for `1 <= n <= 1_048_576`, and `Err`
for `Mib(0)` or `n > 1_048_576`, which turns into `Lost(Contract)` before
the request enters the host) and appends the `u32` limit in MiB to a
job's request, as Windows' `request_payload` does. `startWork` reads it
into `WorkJob` and `JobOrder` (`host/workers/WorkPool.swift`), rejecting
non-zero values above `1_048_576` at decode with `fatal`.

The instance computes `limitBytes = mib == 0 ? UInt64.max : UInt64(mib) << 20`
using 64-bit arithmetic so large limits (up to 1 TiB) never overflow 32
bits, and sets `WorkerContext.limitBytes` before the call. `allocate`,
`reallocate`, and temp-builder appends check `limitBytes` before growing:

- For `allocate(size)`: compute `liveBytes + builderBytes + size` using
  overflow-checked `UInt64` addition; an overflow or sum `> limitBytes`
  calls `fault(.outOfMemory, ...)` (`WorkFault` class `3`).
- For `reallocate(oldSize, newSize)`: subtract `oldSize` from `liveBytes`
  first (or add only `newSize - oldSize` when `newSize > oldSize`) so
  growing an existing buffer does not double-count `oldSize`, and shrink
  reallocations always stay within the limit.
- Zero-byte allocations still return a non-null aligned pointer without
  raising the count past the limit.

The fault unwinds the call, the instance is discarded, its temporary
builders are deleted, and the page gets `Lost(OutOfMemory)` through the
path a real allocation failure takes today.

For a prepared task the limit covers the prepared state and the job
together, since both live in the instance's heap; a preparation that
passes the limit is lost (`invStoppedSlotLeftPool` in
`models/worker_pool.qnt`) and built again for the next job.

The check runs inside the job's call. No symbol joins `host/interfaces.json`.

## Modelling

Quint: no model. The check is an arithmetic bound inside the job's own
allocation, and its outcome is a fault the pool model already covers as a
lost worker (`lostWorkerIsReplacedTest` in `models/worker_pool.qnt`).

roc-star: `tests/star/services/correctness.roc` gains a target for
`checked_memory_mib` and request encoding: for any `MemoryLimit`, building
a task succeeds exactly for `Unlimited` and `Mib(n)` with `n` from `1` to
`1_048_576`, rejects `Mib(0)` and `n > 1_048_576` with
`Err(InvalidMemoryLimit)`, and the request bytes carry `n` (`0` for
`Unlimited`) where the test's mirror of the host parser reads it. No
performance suite: the encoder adds four bytes.

## Tests

- `expect`s beside `WorkerRuntime.roc` check `Mib(0)`, `Mib(1)`,
  `Mib(1_048_576)`, `Mib(1_048_577)`, and `Unlimited`.
- Specs in `tests/apps/workers/`: a task with `memory_limit: Mib(8)` that
  builds a 64 MiB list shows `Lost(OutOfMemory)` with
  `(expect-workers :lost 1)`, and a second job of another task then
  answers; the same task under `Mib(128)` answers; a prepared task whose
  state alone passes the limit shows `Lost(OutOfMemory)` on its first job
  and recovers on the next job.
- `host/tests/WorkerMemoryTests.swift` checks that a builder's bytes count
  toward `limitBytes`, that `reallocate` does not double-count `oldSize`,
  and that `UInt64` overflow triggers `outOfMemory` without wrapping.

**What the recordings lack.** An author cannot choose a limit without knowing
what a job uses. The instance keeps the most live bytes a job has had, its
heap and its builders together, and a prepared state is counted apart. They
fill `worker_jobs.peak_bytes` and `retained_bytes`, which are zero today.
`workers` shows the largest peak of each task beside its limit, and
`(expect-workers :peak-mib-at-most N)` bounds it in a spec. The peak is one
comparison where the live count grows, on the same path as the limit's check.

**The bench.** A scenario `memory` in `bench/app` runs a job that allocates
1,000, 10,000 and 100,000 blocks under a limit. It is `linear`.

## Documentation

- `docs/services.adoc`, "Workers" (reference): `memory_limit` in the task
  props table: what it counts, the `Unlimited` default, valid `Mib` range
  (`1..1_048_576`), and `Lost(OutOfMemory)` / `Lost(Contract)`.
- `docs/architecture-services.adoc`, "Workers" > "Containment"
  (explanation): the limit beside the output bound, checked on allocation,
  reallocation, and builder growth.
- Release notes: "`memory_limit` bounds the memory of one worker job."

## Examples

Checksum (`examples/checksum`) reads files of any size a person drops on
it. Its hashing task sets `memory_limit: Mib(256)`, so a mistake that
reads a whole file into memory shows as a lost job in development instead
of a Mac that starts to swap. The line carries a comment that says so. No
screen is added for it.

## Decisions

- **No implicit default memory limit**: Keep `Unlimited` as the default
  when a task omits `memory_limit`, matching Windows. Picking an
  arbitrary fraction of physical memory would break legitimate
  memory-heavy tasks without warning.

## Performance

- **What can grow:** Allocations in a job, its live bytes and its builder bytes. The check must be constant time however many blocks are live.
- **Record:** The memory specs of `tests/apps/workers`, a capture of Checksum, and the scenario `memory` in `bench/app`.
- **Expected cost:** Two comparisons for each allocation, for the limit and the peak, and no allocation added: a job's `alloc_calls` and `alloc_bytes` are as before. The request is four bytes longer. A job over the limit costs its unwind and the release of its blocks, and `:lost 1` is the spec bound.
- **Look for:** Adding up the live blocks at each check. Builder files left after the fault. A prepared state rebuilt by every job because the limit sits just under it.
- **Queries:** `growth`, `workers` (the peak beside the limit), `allocations`, `resources` and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Worker.TaskProps` and `PreparedTaskProps` expose `memory_limit : MemoryLimit ?? Unlimited`, and `WorkerRuntime.checked_memory_mib` accepts `Unlimited` and `Mib(1)..Mib(1_048_576)` while rejecting `Mib(0)` and `Mib(1_048_577+)` as contract errors.
- [ ] `host/workers/` decodes the limit into 64-bit `limitBytes`, enforces it on `allocate`, `reallocate` (without double-counting `oldSize`), and temp-builder writes with overflow-safe `UInt64` arithmetic, and unwinds via `fault(.outOfMemory, ...)` leaving zero leaked heap or builder allocations.
- [ ] Prepared tasks enforce `memory_limit` over combined prepared state + job heap and rebuild cleanly on a subsequent job after `Lost(OutOfMemory)`.
- [ ] `tests/star/services/correctness.roc`, `WorkerRuntime.roc` `expect`s, `host/tests/WorkerMemoryTests.swift`, and `tests/apps/workers/` specs pass; `examples/checksum/` sets `memory_limit: Mib(256)`.
- [ ] A capture gives each job's peak live bytes, `workers` shows it beside the limit, and a spec can bound it.
- [ ] `docs/services.adoc`, `docs/captures.adoc`, `docs/specs.adoc` and `docs/architecture-services.adoc` are updated, and `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/Worker.roc` (`TaskProps`,
  `checked_memory_mib`), `platform/WorkerRuntime.roc` (`request_payload`);
  `docs/architecture.adoc`, "Workers and streaming tasks".
- `docs/architecture.adoc`, "Containment" (this repository).
