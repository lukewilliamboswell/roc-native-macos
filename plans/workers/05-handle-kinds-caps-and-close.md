---
title: Give a job's handles kinds, caps and a close when the job ends
area: workers
kind: refactor
size: M
depends_on: ["Give the host's handle table a kind for each resource", "Let a worker job wait without holding a pool slot", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/core/HandleTable.swift, host/effects/Files.swift, host/workers/WorkerContext.swift, host/workers/Builders.swift, host/workers/WorkerThread.swift, host/workers/WorkPool.swift, host/abi/Runtime.swift, host/app/Boot.swift, host/interfaces.json, scripts/src/Build.roc, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, bench/app/, host/observe/, observatory/queries/, tests/apps/workers/, examples/contacts/, docs/architecture.adoc, docs/extending.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

A resource a job opens belongs to the host, in a typed heap. Roc holds a
box with a token in it, the host keeps the socket or the process, and the
last drop of the box reaches the host through `roc_dealloc`, which is how
the host learns to release it. Files work this way today
(`host/core/HandleTable.swift`, `host/abi/Runtime.swift`), and it is Windows'
rule (roc-native-windows `docs/architecture.adoc:219`, "What a job opens
belongs to the host"). Once this lands the same heap holds a child
process, a socket or a database for a job. The drop closes it while the
job still runs, each kind is capped for one job and for the whole app, and
a ledger closes what a stop, a fault or quitting leaves undropped. `Cmd`,
`Pty`, `Tcp` and `Sqlite` each need this before they open anything.

"Give the host's handle table a kind for each resource" puts the kind in
the token, gives each kind a limit for one instance, and calls a held
value's `released()` when its slot is drained. That is enough for a handle
on the page. Three things remain for a job, and they are this issue.
Today a slot Roc dropped is freed only after the job's call returns
(`host/workers/WorkerThread.swift`), so a job that runs for an hour keeps
every socket it ever opened. There is no count across instances, since
each instance has its own table (`host/core/HandleTable.swift`). And a
lookup that finds nothing is a contract fault (`host/workers/Builders.swift`),
which is right for a file and wrong for a connection the peer closed.

This issue has no author-facing API.

## Host work

The rule. Roc's reference counting is the way a resource is released. A
hosted function mints a slot of the resource's kind and gives Roc the
slot's address as a `Box(U64)` in the table's reserved virtual range. Roc
counts references to it as to any box and frees the address with
`roc_dealloc`. The host sees that the address is in a handle table and
retires the slot where it would otherwise free memory (`host/abi/Runtime.swift`,
`host/core/HandleTable.swift`). No Roc code calls a close function, so Roc
cannot close a resource twice or use one after its close: a token Roc
still holds is a slot still live.

Every other close is the exception. The job was stopped, it faulted, or
the app quit before Roc dropped the box. For those the host keeps a ledger
of what each job holds and closes it itself.

Windows states the same rule and enforces it with one process-wide heap,
an owner ledger for each attempt and a reaper thread that destroys what
was retired (roc-native-windows `host/crates/host-handles`,
`ledger::OwnerLedger`; the `roc_dealloc` hook in `host/src/abi.rs`). Two
of its sentences are adopted here word for word in meaning: destruction
never blocks, and a stopped job leaves nothing behind.

Where the table lives. Each instance has its own table and its own heap,
and only its instance touches them (`host/core/HandleTable.swift`). That
stays true on coroutines, because an instance runs in one place at a
time. The spike ran the Swift `HandleTable` unchanged with 10,000
instances on 7 executors, including the stop, where the cancelled job
wakes and discards its own table (`host/workers/WorkerThread.swift`). So
the table needs no lock, a drop may run on another thread than the mint
(101 of 2,000 did in the spike, each released once), and there is no
reaper thread and no retire stack: the table is its own ledger.
`roc_dealloc` finds the table by asking `WorkerContext.current` (which
reads `zl_current()`) rather than a thread-local key. The page's table
(`Host.pageHandles`, renamed from `fileHandles` by "Give the host's handle table a kind for each resource") is untouched
by any of this: the main thread is no executor, so `roc_dealloc` there
still reaches `Host.pageHandles`.

The protocol. Foundation's `HeldResource` protocol (`host/core/HandleTable.swift`)
is renamed to `HostResource` with `close()` (updating `FileEntry`,
`TempFile`/`Builder`, `HandleTable`, `models/handle_table.qnt`, and
`HandleTableModelTests.swift`):

```swift
protocol HostResource: AnyObject {
    static var kind: HandleKind { get }
    /// Give the resource back to the system. Called once, when no
    /// operation is in flight on it. Must not block its thread.
    func close()
}
struct HandleKind { let number: UInt8, perJob: Int, perApp: Int, sending: Sending }
enum Sending { case copies, moves }
```

The kind numbers match `docs/wire-numbers.adoc` (`foundation/06-wire-numbers.md`):
`1` file/builder (`file`), `24` TCP connection (`tcp`), `80` audio stream
(`audio`), `81` audio decoder (`audio_decode`), `82` HID device (`hid`),
`83` Cmd/Pty process (`cmd_pty`), `84` SQLite database (`sqlite`), `85`
serial port (`serial`, `media/13`), and `86` raster/image (`raster`,
`media/05`).

App-wide caps. `HandleTable.mint` also refuses when the app holds `perApp`
of the kind. The app-wide counts live inside `Synchronization.Mutex<State>`
(permitted by `Build.core_import_check` alongside `Foundation`, keeping
no `AppKit` import so the `host/core/` typecheck stays intact) rather
than a raw inline `os_unfair_lock`, avoiding Swift value-type copy and
exclusivity undefined behaviour when tables are accessed from different
executors. A refused mint is the effect's own "too many" error
(`TooManyProcesses`, `TooManyConnections`, `TooManyDatabases`,
`TooManySessions`). It is never a fault, because running out is something
an app handles. Files keep their `resource_limit` fault
(`host/workers/HostedFiles.swift`).

The drop. Roc drops the last reference while the job runs, and
`roc_dealloc` retires the slot (`slot.state` transitions from `live` to
`retired`) without freeing memory. File slots still wait for the end of
the call, because the answer names them. A slot of any other kind is
closed and freed at the job's next hosted call, so a long job gives a
dropped connection back while it runs. `close()` is not called inside
`roc_dealloc` itself, which runs in the middle of Roc's own code.

An operation pins its slot. Roc drops a value at its last use, so a job
that reads the token out of its box and then waits has usually dropped the
box before the wait begins: in the spike's first stop bench, four handles
were minted and released before the job parked. Today's rule, that the
caller holds the box for the length of the call, is kept by the engine's
Roc code and not by the host, and a wait that lasts seconds must not rest
on it. So each slot tracks an explicit atomic/instance-owned state
(`live`, `retired`, and `inFlight` operation count). A hosted function
pins the slot (`inFlight += 1`) before it starts an operation and unpins
it (`inFlight -= 1`) when the operation ends. A `roc_dealloc` drop that
arrives in between only marks the slot `retired`, and `close()` + slot
reuse run when `inFlight` drops to `0` at unpin. A hosted function that is
given the `Box(U64)` itself holds the reference for the call and needs
no pin. Either way the resource closes once, when the operation ends, and
a token whose slot has been released is refused by its 40-bit generation
(`token >> 24`). The spike ran both shapes and the refusal: 1,000 of
1,000 parked operations had their handle dropped mid-wait and closed
afterwards, 2,000 of 2,000 calls that took the box held it, and 2,000 of
2,000 stale tokens were refused.

The exceptions, which the ledger covers. Each calls `close()` on what Roc
had not dropped, exactly once:

- the job's call returns, and the table is drained
  (`host/workers/WorkerThread.swift`);
- the job is stopped, faults or crashes, and `discard()` closes what its
  table held (`host/workers/WorkerThread.swift`);
- the app quits, and `teardownWorkers` (`host/workers/WorkPool.swift`)
  closes what every job holds before the process exits.

`close()` must not block its thread, since it runs during an unwind and at
quit. A child process is sent `SIGKILL` and reaped later, and a
Network.framework connection is cancelled. A descriptor watched by a
Dispatch source is closed by cancelling the source, whose cancellation
handler closes it. No resource registers a descriptor with the runtime's
event loop, since closing one there parks the job.

Open files. A launched app starts with a soft `RLIMIT_NOFILE` of 256, and
in the spike 122 of 1,000 jobs that each held a socket got one before the
rest failed. The host raises the limit once at start, in
`host/app/Boot.swift`, with `getrlimit` and `setrlimit(RLIMIT_NOFILE)` to
the lesser of `OPEN_MAX` (`10240`) and the hard limit `rlim_max`, which
is what `setrlimit(2)` requires on macOS (`RLIM_INFINITY` fails with
`EINVAL`). No privilege is needed.

Lookup. For a kind whose `sending` is `moves`, a token that resolves to
nothing (`0`, wrong kind, out-of-range slot, stale generation, or retired
slot) means the handle was closed or moved, and the hosted function
answers its `Closed` code. That is a state an app sees, so it is never a
fatal error. A file's stale token stays a contract fault.

Waiting. A resource that can wait names its events (per "Let a worker job
wait without holding a pool slot"), and the hosted function that waits on
it calls `zl_event_wait`. A resource never owns a thread.

Sending. `sending` records whether a handle sent in a message copies
access (a file) or moves (everything else). This issue stores the fact
and refuses a `moves` handle in a job's answer with a contract fault.
"Send a process or connection between the page and a job" lifts the
refusal.

Catalog: `_getrlimit` and `_setrlimit` join `libSystem` in
`host/interfaces.json`, with `getrlimit(2)` as evidence.

## Modelling

Quint, validated from captures. `models/handle_table.qnt`, which the
foundation issue writes for one table, grows to two tables that share an
app-wide cap and a job that may finish, be stopped or fault while it holds
resources. The slot half of the spike's model
(`spike/models/worker_wait.qnt`: `mint`, `use`, `useEnd`, `refuse`,
`drop`, `release`) is its starting point, and held over 1,413,600 handles
in the spike's logs.

New state: the app-wide count of the kind, each table's owner (a job and
its phase), each slot's operations in flight, and whether a slot's kind
closes mid-job. New actions: `use` and `useEnd` (the pin), `refuse` (a
stale token), `hostedCall` (closes and frees retired slots of a kind that
is not a file and has no operation in flight), `callReturns`, `stop` and
`fault` (both end in `discard`), `teardown`, and `mintRefused`.

New invariants:

- `invClosedOnce`: every resource is closed exactly once across the three
  ways, and never twice when a stop arrives between a drop and the next
  hosted call;
- `invDroppedClosesByNextCall`: after `hostedCall`, no retired slot of a
  mid-job kind still holds its resource;
- `invNoCloseUnderOperation`: a resource is never closed while an
  operation is in flight on it, and is closed when the last one ends if
  its box was dropped meanwhile;
- `invNoUseAfterRelease`: a token whose slot was released is refused;
- `invAnswerRule`: a file slot Roc dropped still resolves until the call
  returns;
- `invAppCapCountsLive`: the app-wide count equals the live resources of
  the kind in every table, at every step;
- `invNoLeakAtQuiescence`: with no job running, the app-wide count is
  zero;
- `invClosedAnswersClosed`: a moving kind's dead token resolves to
  nothing and never to another resource.

Witness runs: `dropMidJobClosesAtNextCallTest`,
`stopBetweenDropAndNextCallClosesOnceTest`, `faultClosesEverythingTest`,
`appCapSharedByTwoJobsTest`, `capFreedByDropLetsOtherJobOpenTest`,
`dropWhileOperationParkedTest`, `staleTokenRefusedTest`.

What the host records, through `Observe.transition("handle_table", ...)`:
`mint`, `use`, `useEnd`, `refuse`, `drop` and `release` for a job's table
on the executor running the job, and the same for `pageHandles` on
`@MainActor`, plus `hostedCall`, `callReturns`, `stop`, `fault` and
`teardown`. No record is made when the app-wide count reaches zero; the
model derives it. The crossing between threads is the instance's move,
which `models/worker_pool.qnt` records, so this model has none to split.
`Observe.snapshot` writes the model bounds (`CAPACITY`, `PER_APP_CAP`,
`JOBS`) first for `restore` and `matches`, and `scripts/src/Trace.roc`
validates captures in 200-step `.then()` windows (`ROC_HOST_OBSERVE=lossless`).
Captures come from the builder spec in `tests/apps/workers/`, and
from Contacts' specs once the database handle lands.

From Windows, as precedent: `roc-native-windows/models/host_handles.qnt`
supplies `invDestroyedOnce`, `invCapCountsLiveAndRetired`,
`invNoLeakAtQuiescence` and the answer rule. Its ledger is the table
itself here, and its retire stack and reaper have no counterpart, because
only a table's own instance touches it. Its `Moved` state and
`invExclusiveOneHolder` arrive with "Send a process or connection between
the page and a job".

Host test. `host/tests/HandleTableModelTests.swift` extends the foundation
issue's test of the real `HandleTable` with a counting test resource of a
second kind: it replays traces the model generates, restates the seven
runs as cases, and runs a seeded random walk over two
tables with every invariant checked after each step
(roc-native-windows `host-handles/tests/model.rs`).

roc-star. None: this issue has no Roc.

## Tests

The specs of the examples that move files pass unchanged. A spec in
`tests/apps/workers` stops a job that holds an open builder and checks its
temporary file is gone. The first job-held kind brings its own specs: one
each for the per-job cap, the app cap, a drop mid-job, and a job stopped
while it holds one.

**The bench.** The scenario `handles` in `bench/app` opens, drops and keeps
handles in 8, 32 and 128 jobs. It is `linear`, and after its last step no
handle of a job is open.

**What the recordings lack.** "Stream updates from a worker task to the page"
adds `handles_live` to each sample. This issue splits it by kind
(`handle_samples`: sample, kind, open) and adds the process's open
descriptors (`fds_open`), so the caps can be judged from any capture.
`resources` shows both, and a spec bounds them with
`(expect-handles KIND N)`.

**Below AppKit.** A stale token, a drop while an operation is in flight and
the caps under several threads are cases of the host's model test, which
sanitizers also run. They need no bench.

A host test opens 1,000 descriptors after start, which fails at 256
without the raised limit.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "What a job opens belongs to the host": the rule (a box in Roc, the
  resource in the host, the last drop through `roc_dealloc`), the pin,
  the exceptions the ledger covers, the two caps, the `Closed` answer,
  and a table of job-held kinds linking to `docs/wire-numbers.adoc`.
  `docs/architecture.adoc`, "Boot and lifecycle" gains the raised
  open-file limit.
- `docs/extending.adoc` (how-to): "Add a kind of resource a job can hold":
  conform to `HostResource`, take a number in `docs/wire-numbers.adoc`,
  pin in each operation, add the row, add its cap specs.
- `docs/captures.adoc` and `docs/specs.adoc` (reference): the counts of open
  handles and `expect-handles`.
- `docs/wire-numbers.adoc` (reference): confirm `1`, `24`, `80..86` kinds (adding `85` serial and `86` raster).
- Release notes: nothing, since no behaviour changes for an app.

## Examples

Contacts (`examples/contacts/`): its open database is the handle a job
takes and gives back, which arrives with the network area's SQLite
issues. Music's waveform scan ("Let a worker job read a sound file's
decoded samples") is the other app that depends on this issue. This issue
itself ships with the fixture alone, the builder spec of
`tests/apps/workers/`.

## Decisions

- **Standardize on `HostResource.close()`**: Rename `HeldResource.released()`
  from `foundation/04-handle-kinds.md` to `HostResource.close()`, updating
  `HandleTable.swift`, `FileEntry`, `models/handle_table.qnt`, and
  `HandleTableModelTests.swift` so every worker resource uses one name.
- **Standardize `HandleTable`'s lock on `Synchronization.Mutex<State>`**:
  Guard the app-wide kind counts in `host/core/HandleTable.swift` with
  `Synchronization.Mutex<State>` (permitted by `Build.core_import_check`
  alongside `Foundation`) instead of a raw inline `os_unfair_lock`,
  avoiding Swift value-type copy and exclusivity undefined behaviour.
- **Keep per-job slot capacity at 64**: Keep `64` slots per worker
  instance (`file.cap = 64`), matching Windows' default cap until an app
  requires more, while enforcing `perApp` caps across instances.

## Performance

- **What can grow:** Handles a job opens and drops, resources held across the app, and jobs holding them. Mint, drop and pin must be constant time, whatever the other instances hold.
- **Record:** The builder spec of `tests/apps/workers` and the specs of the first job-held kind. The scenario `handles` in `bench/app` with 8, 32 and 128 jobs.
- **Expected cost:** No allocation in `roc_dealloc`. One short lock of the app-wide count for each mint and release. A dropped non-file resource closes by the job's next hosted call, and a job's end costs what it still holds. No work moves to the main thread for a job's handles. Nothing live or leaked at the end is a bound.
- **Look for:** Counting the app's handles by walking every table. A slot kept to the end of a long job. A `close()` that waits.
- **Queries:** `growth`, `workers`, `allocations`, `resources` (open handles by kind, open descriptors) and `transitions` (`mint`, `release`, `hostedCall`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `HostResource` (`kind`, `close()`), per-kind `perJob`/`perApp` caps (guarded by `Synchronization.Mutex<State>` across executors, with `Synchronization` permitted by `Build.core_import_check` alongside `Foundation`), `live`/`retired`/`inFlight` pin-during-wait state, mid-job retirement at the next hosted call, and `discard()`/`teardownWorkers()` cleanup are implemented in `host/core/HandleTable.swift` and `host/workers/`.
- [ ] `HandleKind` wire numbers match `docs/wire-numbers.adoc` (`1` file, `24` tcp, `80..86` audio/hid/cmd_pty/sqlite/serial/raster); `moves` kinds answer `Closed` on stale/missing tokens and fault if returned before `workers/11` lands; `host/app/Boot.swift` raises `RLIMIT_NOFILE` to `min(OPEN_MAX, rlim_max)`.
- [ ] `host/interfaces.json` adds `_getrlimit` and `_setrlimit` under `libSystem` with `getrlimit(2)` provenance.
- [ ] `models/handle_table.qnt` (all 8 new invariants, 7 witnesses, `restore`/`matches`) passes `quint test` and `quint run --mbt`, `host/tests/HandleTableModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/`.
- [ ] The recordings count open handles by kind and open descriptors. The `handles` scenario of `bench/app`, the 1,000-descriptor host test, and the builder-stop spec in `tests/apps/workers/` pass; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  "The typed heap".
- "Give the host's handle table a kind for each resource" (the
  `foundation` area).
- roc-native-windows `host/crates/host-handles/src/slot.rs` (`KindSpec`,
  `Sharing`, `Destroy`), `ledger.rs`; `models/host_handles.qnt`;
  `docs/architecture.adoc`, "What a job opens belongs to the host";
  `docs/allocations.adoc`, "Handle kind numbers".
- `docs/architecture.adoc`, "Files" and "Containment" (this repository).
