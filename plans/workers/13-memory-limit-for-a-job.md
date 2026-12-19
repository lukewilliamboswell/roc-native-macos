---
title: Stop a job that outgrows its `memory_limit`
area: workers
kind: feature
size: S
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, host/Workers.swift, tests/star/services, tests/apps/workers, examples/checksum, docs/ui.adoc, docs/architecture-services.adoc]
---

Once this lands a task can say how much memory one of its jobs may use,
and a job that passes the figure is stopped with `Lost(OutOfMemory)` while
the app and its other jobs carry on. Today a job's heap is bounded only by
the machine: `allocate` reports `outOfMemory` when `posix_memalign` fails
(`host/Workers.swift:150`), which on macOS is long after the system has
begun compressing and swapping. The host already counts every instance's
live bytes (`host/Workers.swift:99`, `:163`), so the check costs one
comparison per allocation.

## Proposed API

One field on `Worker.TaskProps`, and the same on `PreparedTaskProps` and
`StreamProps`, with Windows' name and shape:

```roc
TaskProps(input, output, error) := {
	name : Str,
	run! : input => Try(output, error),
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	on_dispose : [Stop, Keep] ?? Stop,
	on_cancel : [Stop, Finish] ?? Stop,
	## The most memory one job may hold: its Roc heap and the bytes the
	## host holds for it. A job that passes it is stopped and answers
	## `Lost(OutOfMemory)`. `Mib(0)` and values above 1,048,576 are
	## contract errors.
	memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
}

thumbnail = Worker.task({ name: "example.org/photos/thumbnail", run!: scale!, memory_limit: Mib(512) })
```

Windows also has `memory_expect`, `Worker.capacity` and
`with_worker_budget`. They steer its scheduler, which admits jobs against a
memory budget and evicts and re-runs them. This host has no such scheduler
and this issue does not add one, so the three are left out.

## Host work

`platform/WorkerRuntime.roc` appends the limit in MiB to a job's request,
as Windows' `request_payload` does. `startWork` reads it into `WorkJob`
and `JobOrder` (`host/Workers.swift:871`, `:394`). The instance sets
`WorkerContext.limitBytes` before the call. `allocate` and `reallocate`
compare `liveBytes` plus the bytes the job's builders hold against it and
call `fault(.outOfMemory, …)` when a request would pass it
(`host/Workers.swift:225`). The fault unwinds the call, the instance is
discarded, and the page gets `Lost(OutOfMemory)` through the path a real
allocation failure takes today.

For a prepared task the limit covers the prepared state and the job
together, since both live in the instance's heap; a preparation that
passes the limit is lost and built again for the next job.

The check runs inside the job's call. No symbol joins the catalog.

## Modelling

Quint. No model: the check is one comparison in the job's own allocation,
and its outcome is a fault the pool model already covers as a lost
worker (`lostWorkerIsReplacedTest` in `models/worker_pool.qnt`).

roc-star. `tests/star/services/correctness.roc` gains a target for the
props check: for any `memory_limit`, building a task succeeds exactly for
`Unlimited` and `Mib(n)` with `n` from 1 to 1,048,576, and the request
bytes carry `n` (0 for `Unlimited`) where the test's mirror of the host
parser reads it. No performance suite: the encoder adds four bytes.

## Tests

Specs in `tests/apps/workers`: a task with `memory_limit: Mib(8)` that
builds a 64 MiB list shows `Lost(OutOfMemory)`, with
`(expect-workers :lost 1)`, and a second job of another task then answers;
the same task under `Mib(128)` answers; a prepared task whose state alone
passes the limit shows the same loss on its first job. A host test checks
that a builder's bytes count toward the limit.

## Documentation

- `docs/ui.adoc`, "Workers" (reference): `memory_limit` in the task props table: what
  it counts, the default, and `Lost(OutOfMemory)`.
- `docs/architecture-services.adoc`, "Workers", "Containment" (explanation): the limit beside the
  output bound, and that it is checked on allocation.
- Release notes: "`memory_limit` bounds the memory of one worker job."

## Examples

Checksum (`examples/checksum`) reads files of any size a person drops on it. Its hashing task
sets `memory_limit: Mib(256)`, so a mistake that reads a whole file into
memory shows as a lost job in development instead of a Mac that starts to
swap. The line carries a comment that says so. No screen is added for
it.

## Open questions

- Should a default limit apply when a task gives none, such as half of
  physical memory? Recommendation: no default; `Unlimited` means what it
  says, as on Windows.

## References

- roc-native-windows `platform/Worker.roc` (`TaskProps`,
  `checked_memory_mib`), `platform/WorkerRuntime.roc` (`request_payload`);
  `docs/architecture.adoc`, "Workers and streaming tasks".
- `docs/architecture.adoc`, "Containment" (this repository).
