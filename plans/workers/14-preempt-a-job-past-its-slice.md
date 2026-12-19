---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig, host/Workers.swift, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/workers, tests/apps/workers, examples/checksum, docs/architecture-services.adoc, docs/ui.adoc]
---

Once this lands, jobs that only compute share the executors with every
other job: a job that has run for 10 ms gives way when another is ready,
so a woken job runs within about a slice however many jobs are computing.
zio's scheduler never takes a thread from a job. In the spike, with a
computing job on each of 7 executors, none of 7 woken jobs ran for the
whole 500 ms that was measured, where a thread for each job answered in
4 µs. In its 20 s mixed run the worst late wake was 91 ms and a short
job's median time from start to end was 2.7 ms, against 28 ms and 20 µs on
threads. Windows shares its worker threads with 10 ms slices
(roc-native-windows `host/crates/host-scheduler/src/scheduler.rs:66`).

This issue has no author-facing API.

## Host work

### Behaviour

- The slice is 10 ms, counted from when an executor last began to run the
  job.
- A job is preempted at the end of its slice only if another job is ready
  and no executor is idle. A job alone on a free machine is never
  interrupted.
- A preempted job stays runnable and keeps its instance. It joins the back
  of the ready queue and resumes on whichever executor takes it.
- A woken job goes ahead of preempted ones, but after eight woken jobs in
  a row a preempted one runs (Windows' `IO_BURST`,
  `host/src/effects/preempt.rs:65`). A woken job that uses a whole slice
  is then treated as a computing job.
- A job is switched out only while it is executing Roc code, with nothing
  of the host's on its stack above Roc's frames: never inside `roc_alloc`,
  a hosted function, the runtime or the setup of a guarded call. A slice
  that ends there is taken at the return to Roc.
- A preparation is preempted as a task is. The page is never preempted: it
  runs on the main thread, which is no executor.
- A stop of a preempted job needs no signal. The job is not running, and
  it unwinds when it is next switched in.
- Timeouts are unchanged. They count wall time, so time spent ready counts.

An instance is still in one place at a time, which is why the `AGENTS.md`
invariant that "Let a worker job wait without holding a pool slot"
rewrites already says an instance may resume on another thread "at the end
of a slice".

What Roc may be doing when it is switched out is anything: a reference
count half updated, a list half built. That is safe because nothing else
touches the instance until it is switched back in.

### Mechanism: waiting on its spike

The maintainer's outline is a watcher thread on a high-resolution timer
that makes a job past its slice yield. A second spike is building it.
Nothing above and no other issue depends on how it is done. The spike has
these to answer:

- How the executor is interrupted and where the job's registers are kept
  while it is switched out: all of them, since the job stops between two
  arbitrary instructions and may resume on another thread.
- Whether a coroutine can be switched out from inside a signal handler and
  resumed on another thread, or whether the handler must redirect the job
  to a yield it then makes itself.
- The test for "executing Roc code", and whether it is the `inRoc` word of
  "Stop a worker job that never allocates or calls the host".
- One signal for stop and preempt, or two.
- Which timer gives about 1 ms of resolution, and that the watcher sleeps
  when no job is ready and waiting.
- What zio must expose for a yield forced from outside, and so what the
  fork changes.
- What it costs a job that is preempted, and one that is not.
- Intel.
- Which symbols join `host/interfaces.json`.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains
preemption. State: the ready queue with each entry woken or preempted, the
run of woken jobs resumed in a row, each executor's slice clock as "due"
or not, and each job's depth from the stop's model.

Actions: `sliceDue(t)` (the watcher finds executor `t`'s job past its
slice with a job ready), `preempt(j, t)` (the job leaves the executor),
`deferToReturn(j)` (the slice ended in host code), and the existing
`resume(j, t)`.

Invariants:

- `invPreemptOnlyInRoc`: `preempt` takes a job only at depth "in Roc";
- `invNothingOwnedAtSwitch`: a preempted job holds no lock and no host
  frame;
- `invPreemptNeedsReady`: no job is preempted while the ready queue is
  empty or an executor is idle;
- `invOneThreadOneJob`, unchanged, now across preemptions;
- `invReadyOrder`: ready jobs run first in, first out within their kind,
  and a preempted job is passed by at most eight woken ones;
- `invLateSliceHarmless`: a `sliceDue` for a job that has since parked,
  ended or been switched out changes nothing;
- `invDeferredTaken`: a slice deferred in host code is taken at that
  job's next return to Roc.

Witness runs: `spinnersShareOneExecutorTest`,
`wokenJobRunsWithinASliceTest`, `sliceEndsInHostedCallTest`,
`lateSliceDueTest`, `preemptedJobStoppedTest`,
`idleExecutorMeansNoPreemptTest`, `eightWokenThenOnePreemptedTest`.

What the host records: `sliceDue` on the watcher thread, and `preempt`
and `resume` on the executor. The crossing that is split is the slice:
`sliceDue` is posted and `preempt` is delivered. The watcher never waits:
it sets a word and, if the mechanism uses one, sends a signal. Captures
come from the spec below and from the `wake` bench with as many spinning
jobs as executors, at 20 jobs.

From Windows, as precedent: the slice, the late interrupt and
`invNothingOwnedAtSwitch` of
`roc-native-windows/models/worker_preempt.qnt`.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs
as cases and a walk that mixes spinning, allocating and waiting jobs.

roc-star. None: this issue has no Roc.

## Tests

A spec in `tests/apps/workers` with `(worker-pool 1)`: two `spin` jobs of
a fixed count and one `nap` of 50 ms are sent together; the nap answers
while `(expect-workers :running 2)` still holds, and both spinners then
answer.

Host tests: with one more spinning job than executors, every job's counter
has advanced after 100 ms; a job preempted a thousand times computes the
same answer as one never preempted; a job that allocates in a tight loop
under preemption ends with its heap intact.

Benches, in `bench/workers/`:

- `wake`, with a spinning job on every executor. In the gate, by count:
  no probe goes unanswered (`starved_probes=0`; the spike had 7 of 7).
  Reported: the delay from a wake to the job running. The target is under
  15 ms at the 95th percentile, a slice and a margin.
- `mixed`, 20 s of 5,000 waiters, computing jobs and short jobs.
  Reported: the worst late wake (target under 30 ms; 91 ms in the spike),
  a short job's median from start to end (target under 1 ms; 2.7 ms), and
  computing jobs finished, which must stay within 5% of the spike's 5,593.
- `park`: the cost of one preemption beside the 69 ns of a voluntary
  switch.

Acceptance is the gate's count and the three targets on the reference
machine of the spike's table.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Slices": the behaviour above, why a job is switched out only in Roc
  code, and a Mermaid state diagram that adds "ready, preempted" to the
  job's states. The paragraph on the mechanism is written from its spike.
- `docs/ui.adoc`, "Workers", "What a job may do" (reference): a job that
  computes for long shares the workers; it gives way after 10 ms when
  another job is ready, and an app does nothing to arrange it.
- Release notes: "Jobs that compute share the workers in 10 ms slices."

## Examples

Checksum (`examples/checksum`): hash a folder of large files and run Check
Signature at the same time. The hashing jobs fill the executors, and the
lines of `codesign` keep arriving because the job that reads them is given
a slice. No code is added to Checksum for this issue. One Checksum spec
shows it, a long hash that does not hold up Check Signature, and the spec
in `tests/apps/workers` holds the measurement.

## Open questions

- 10 ms and a burst of eight are Windows' numbers. Recommendation: start
  with them and let the `mixed` bench argue for others.
- If the mechanism's spike fails on one architecture, ship cooperative
  scheduling there, as Windows does on ARM64
  (roc-native-windows `docs/architecture.adoc:35`)? Recommendation: yes,
  with the `wake` gate check skipped on that architecture and the manual
  saying so.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  "The strongest reason against", benches 2 and 12.
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
  yields" (lines 25-43); `host/crates/host-scheduler/src/scheduler.rs:66`
  (`DEFAULT_SLICE_QUANTUM`); `host/src/effects/preempt.rs:65`, `:3062`;
  `models/worker_preempt.qnt`.
