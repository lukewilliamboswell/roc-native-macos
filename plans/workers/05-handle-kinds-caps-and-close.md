---
title: Give a job's handles kinds, caps and a close when the job ends
area: workers
kind: refactor
size: M
depends_on: ["Give the host's handle table a kind for each resource", "Let a worker job wait without holding a pool slot", "Check host state machines with Quint models in the gate", "Validate logs of real host runs against the Quint models", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Files.swift, host/Workers.swift, host/Runtime.swift, host/Boot.swift, host/interfaces.json, models/handle_table.qnt, host/tests/HandleTableModelTests.swift, bench/workers, tests/apps/workers, examples/contacts, docs/architecture.adoc, docs/contributing.adoc, docs/architecture-services.adoc]
---

A resource a job opens belongs to the host, in a typed heap. Roc holds a
box with a token in it, the host keeps the socket or the process, and the
last drop of the box reaches the host through `roc_dealloc`, which is how
the host learns to release it. Files work this way today
(`host/Files.swift:44-175`, `host/Runtime.swift:56-66`), and it is Windows'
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
(`host/Workers.swift:644`, called at `:573`), so a job that runs for an
hour keeps every socket it ever opened. There is no count across
instances, since each instance has its own table (`host/Files.swift:57`).
And a lookup that finds nothing is a contract fault
(`host/Workers.swift:563`), which is right for a file and wrong for a
connection the peer closed.

This issue has no author-facing API.

## Host work

The rule. Roc's reference counting is the way a resource is released. A
hosted function mints a slot of the resource's kind and gives Roc the
slot's address as a `Box(U64)`. Roc counts references to it as to any box
and frees the address with `roc_dealloc`. The host sees that the address
is in a handle table and retires the slot where it would otherwise free
memory (`host/Runtime.swift:56-66`, `host/Files.swift:49-55`). No Roc code
calls a close function, so Roc cannot close a resource twice or use one
after its close: a token Roc still holds is a slot still live.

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
and only its instance touches them (`host/Files.swift:57-60`). That stays
true on coroutines, because an instance runs in one place at a time. The
spike ran the Swift `HandleTable` unchanged with 10,000 instances on 7
executors, including the stop, where the cancelled job wakes and discards
its own table (`host/Workers.swift:611`). So the table needs no lock, a
drop may run on another thread than the mint (101 of 2,000 did in the
spike, each released once), and there is no reaper thread and no retire
stack: the table is its own ledger. `roc_dealloc` finds the table by
asking the runtime which instance the thread is running, where it asks
the thread's key today (`host/Runtime.swift:59`). The page's table is
untouched by any of this: the main thread is no executor, so
`roc_dealloc` there still reaches `fileHandles`.

The protocol. Foundation's protocol for a held value gains what a job's
resource must say about itself:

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

`close()` is foundation's `released()` under the name this area's drafts
use; one of the two names goes when both issues have landed. The kind
numbers are Windows' (`docs/allocations.adoc`, "Handle kind numbers"): 24 a
connection, 40 a process, 84 a database, 85 a terminal session. They are
recorded in the chapter "Record the platform's wire numbers in one chapter
of the manual" adds.

App-wide caps. `HandleTable.mint` also refuses when the app holds `perApp`
of the kind. The app-wide counts are one array under an `os_unfair_lock`,
which the host already uses (`host/AudioAnalysis.swift:91`), because
tables are used from different executors. A refused mint is the effect's own
"too many" error (`TooManyProcesses`, `TooManyConnections`). It is never a
fault, because running out is something an app handles. Files keep their
`resource_limit` fault (`host/Workers.swift:734`).

The drop. Roc drops the last reference while the job runs, and
`roc_dealloc` retires the slot as today (`host/Workers.swift:173`). File
slots still wait for the end of the call, because the answer names them
(`host/Workers.swift:557`). A slot of any other kind is closed and freed
at the job's next hosted call, so a long job gives a dropped connection
back while it runs. `close()` is not called inside `roc_dealloc` itself,
which runs in the middle of Roc's own code.

An operation pins its slot. Roc drops a value at its last use, so a job
that reads the token out of its box and then waits has usually dropped the
box before the wait begins: in the spike's first stop bench, four handles
were minted and released before the job parked. Today's rule, that the
caller holds the box for the length of the call, is kept by the engine's
Roc code and not by the host, and a wait that lasts seconds must not rest
on it. So each slot counts the operations in flight on it. A hosted
function pins the slot before it starts an operation and unpins it when
the operation ends. A drop that arrives in between only marks the slot,
and the resource closes at the unpin. A hosted function that is given the
`Box(U64)` itself holds the reference for the call and needs no pin.
Either way the resource closes once, when the operation ends, and a token
whose slot has been released is refused by its generation. The spike ran
both shapes and the refusal: 1,000 of 1,000 parked operations had their
handle dropped mid-wait and closed afterwards, 2,000 of 2,000 calls that
took the box held it, and 2,000 of 2,000 stale tokens were refused.

The exceptions, which the ledger covers. Each calls `close()` on what Roc
had not dropped, exactly once:

- the job's call returns, and the table is drained
  (`host/Workers.swift:644`);
- the job is stopped, faults or crashes, and `discard()` closes what its
  table held (`host/Workers.swift:611`);
- the app quits, and `teardownWorkers` (`host/Workers.swift:1156`) closes
  what every job holds before the process exits.

`close()` must not block its thread, since it runs during an unwind and at
quit. A child process is sent `SIGKILL` and reaped later, and a
Network.framework connection is cancelled. A descriptor watched by a Dispatch source is closed by
cancelling the source, whose cancellation handler closes it. No resource
registers a descriptor with the runtime's event loop, since closing one
there parks the job (2.9 ms at worst in the spike).

Open files. A launched app starts with 256 open files, and in the spike
122 of 1,000 jobs that each held a socket got one before the rest failed.
The host raises the limit once at start, in `host/Boot.swift`, with
`getrlimit` and `setrlimit(RLIMIT_NOFILE)` to the lesser of `OPEN_MAX` and
the hard limit, which is what `setrlimit(2)` says to pass. No privilege is
needed. With the limit raised 7,000 jobs held a socket each.

Lookup. For a kind whose `sending` is `moves`, a token that resolves to
nothing means the handle was closed or moved, and the hosted function
answers its `Closed` code. That is a state an app sees, so it is never a
fatal error. A file's stale token stays a contract fault.

Waiting. A resource that can wait names its events (`WaitFor` in "Let a
worker job wait without holding a pool slot"), and the hosted function
that waits on it calls that issue's wait call. A resource never owns a
thread.

Sending. `sending` records whether a handle sent in a message copies
access (a file) or moves (everything else). This issue stores the fact
and refuses a `moves` handle in a job's answer with a contract fault.
"Send a process or connection between the page and a job" lifts the
refusal.

Catalog: `_getrlimit` and `_setrlimit` join libSystem, with
`getrlimit(2)` as evidence.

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

What the host records, through `Observe.transition`: `mint`, `use`,
`useEnd`, `refuse`, `drop` and `release` for a job's table on the executor
running the job, and the same for the page's table on the main thread. No
record is made when the app-wide count reaches zero; the model derives
it. The crossing between threads is the instance's move, which
`models/worker_pool.qnt` records, so this model has none to split.
Captures come from the builder spec below, from Contacts' specs once the
database handle lands, and from the `handles` bench at 40 jobs. The
spike's checker ran about 35 steps a second with 800 slots, so a capture
keeps to a few hundred slots.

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

The `handles` and `alloc` scenarios join `bench/workers/`. In the gate,
small, by count: `minted` equals `released`, nothing live or leaked at
the end, every stale token refused, every job one past a cap faulted.
Reported: mints and drops a second (5.6 million in the spike), the cost
of finding the running instance beside an allocation (1.3 to 2.0 ns
beside 24.6 ns).

A host test opens 1,000 descriptors after start, which fails at 256
without the raised limit.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a new section "What
  a job opens belongs to the host": the rule (a box in Roc, the resource
  in the host, the last drop through `roc_dealloc`), the pin, the
  exceptions the ledger covers, the two caps, the `Closed` answer, and a
  table of job-held kinds that later issues add a row to. `docs/architecture.adoc`, "Boot and
  lifecycle" gains the raised open-file limit.
- `docs/contributing.adoc` (how-to): "Add a kind of resource a job can
  hold": conform to `HostResource`, take a number, pin in each operation,
  add the row, add its cap specs.
- Release notes: nothing, since no behaviour changes for an app.

## Examples

Contacts (`examples/contacts`): its open database is the handle a job
takes and gives back, which arrives with the network area's SQLite
issues. Music's waveform scan ("Let a worker job read a sound file's
decoded samples") is the other app that depends on this issue. This issue
itself ships with the fixture alone, the builder spec of
`tests/apps/workers`, because it is the layer under `Cmd`, `Tcp` and
`Sqlite` and has no screen.

## Open questions

- One name: `close()` or `released()`? Recommendation: `close()`, since
  for a process or a socket the call does something to the system.
- Raise the 64 slots of an instance to 256, which is Windows'
  files-per-job cap? Recommendation: keep 64 until an app needs more.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  "The typed heap" and bench 6.
- "Give the host's handle table a kind for each resource" (the
  `foundation` area).
- roc-native-windows `host/crates/host-handles/src/slot.rs` (`KindSpec`,
  `Sharing`, `Destroy`), `ledger.rs`; `models/host_handles.qnt`;
  `docs/architecture.adoc`, "What a job opens belongs to the host";
  `docs/allocations.adoc`, "Handle kind numbers".
- `docs/architecture.adoc`, "Files" and "Containment" (this repository).
