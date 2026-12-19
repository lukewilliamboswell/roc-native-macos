---
title: Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE
area: observatory
kind: feature
size: L
depends_on: ["Link the system's SQLite and add its functions to the linker catalog", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/Observe.swift (new), host/ObserveWriter.swift (new), host/ObserveSchema.swift (new), host/Host.swift, host/App.swift, host/Runtime.swift, host/Files.swift, host/Workers.swift, host/tests/ObserveWriterModelTests.swift (new), models/observe_writer.qnt (new), host/interfaces.json, scripts/check_all.roc, docs/observatory.adoc (new), docs/captures.adoc (new), docs/index.adoc, docs/tool.adoc, docs/architecture.adoc, docs/contributing.adoc]
---

An author who starts an app with `ROC_HOST_OBSERVE=1` gets a SQLite file
that lists every unit of main-thread work and every Roc turn inside it: the
turn's kind, the node and handler that took the event, how long it took and
how many command bytes came back. The same file is the host's one record of
the transitions its state machines make, which "Validate logs of real host
runs against the Quint models" checks, and `ROC_HOST_OBSERVE=lossless`
keeps every one of them under load by making the host wait for the writer.
Today a turn leaves one line on standard error under `ROC_TRACE=1`, which
names no handler (`host/Host.swift:223`), and the phase times `ROC_BENCH=1`
keeps in memory until a spec's `(stats)` step prints percentiles
(`host/Bench.swift:221`). Neither can be queried after the run, and the two
turns that carry files bypass both (`host/Files.swift:260`,
`host/Workers.swift:1070`).

## Host work

### One switch

The host reads its settings once, in `Main.main` (`host/App.swift:126`),
before the window exists. `ROC_HOST_OBSERVE` is the only variable the
recorder has. Its value is `1` for the defaults, or settings separated by
commas:

| Setting | Meaning | Default |
|---|---|---|
| `summary`, `standard` | the detail level | `standard` |
| `lossless` | a full buffer makes the producer wait for the writer, and nothing is dropped | off: drop, count, and say so in the capture |
| `max=N` | stop the capture at N MiB | 2,048 |
| `to=PATH` | the file, or an existing directory to name a file in. It comes last, so a path may hold commas | the default path |

`ROC_HOST_OBSERVE=lossless,to=build/a.db` is a whole request. The app's own
command line takes the same value as `--host-observe[=SETTINGS]`, which
wins over the environment. Later issues add settings to this list (`full`,
`sample=N`, `buffer=N`, `sentry`, `signposts`, and `to=none` for a run
that needs the record points and no file) and no variable of their own. An
unknown setting is a fatal error in one sentence that lists the settings.

Windows spells this as `ROC_HOST_OBSERVE=1|PATH`, `ROC_HOST_OBSERVE_DETAIL`
and four `--host-observe-*` flags. The name is kept and the rest is folded
into its value, so the tool, the gate, the bench harnesses and the host's
unit tests all ask for a mode the same way.

The default path is
`~/Library/Application Support/<bundle identifier>/observatory/<UTC time>-<process id>.db`,
with the process name in place of the identifier for a bare binary. In a
sandboxed app that resolves inside the container. The host never overwrites
a file: it creates a new one or does not record. It prints
`roc-native-macos: observatory recording to PATH (standard)` on standard
error. When the file cannot be created, a plain run says why in one
sentence and runs unrecorded, and a `lossless` run stops with that
sentence, because whoever asked for a complete record must not get a run
without one. The same rule covers the two checks "Link the system's SQLite
and add its functions to the linker catalog" makes of the system's
library: a build without thread safety, and a volume that cannot hold a
write-ahead log.

### The schema

The capture has every table of the Windows schema, version 3
(`host/src/observe/schema.sql` there), with the same columns, so the shared
queries run against a macOS capture. This issue fills `metadata`, `threads`,
`ticks`, `turns`, `logs`, `gaps`, `measurement_status` and
`recorder_health`. Every other family gets a `measurement_status` row:
`not_recorded` for one a later issue fills, `unavailable` for one macOS will
never have (`messages`, `preempt_ticker`, `worker_slices`, `worker_budget`).
`metadata` gains `platform = macos`, `pressure` (`drop` or `wait`) and
`sqlite_version`, the version of the system's library that wrote the
file, and `clock_source` is `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`. The main
thread's `threads` row is named `ui`, as on Windows.

One table is new, for transitions:

```sql
CREATE TABLE transitions (
    seq INTEGER PRIMARY KEY,   -- one sequence for the whole process
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    at_ns INTEGER NOT NULL,    -- for a reader; order is seq alone
    turn_id INTEGER NOT NULL,  -- the turn or job running on that thread, or 0
    kind TEXT NOT NULL CHECK (kind IN ('step', 'snapshot')),
    model TEXT NOT NULL,       -- the model's file name, such as handle_table
    instance TEXT NOT NULL,    -- such as page or worker-2
    action TEXT NOT NULL,      -- the model's action name; '' for a snapshot
    args TEXT NOT NULL         -- integers separated by spaces; a Bool is 0 or 1
);
```

Model, instance and action names are fixed strings in the host. Arguments
are integers, so the family adds no text of the app's or the user's to a
capture.

### Ticks, turns and logs

Every time is nanoseconds since the session began. Ids come from one
counter, so a tick and a turn never share one.

- A tick is one main-thread operation: the mount (`Host.start`), or one
  `Host.send` with the queued turns it drains (`host/Host.swift:154-182`).
  Its `kind` is `deliver`, or `other` for the mount. Its phase columns are
  the time in engine calls (`turn_ns`), in applying commands (`apply_ns`) and
  in `Host.sync` (`sync_ns`, `layout_ns`). `paint_ns` is 0, because AppKit
  draws after the operation returns.
- A turn is one engine call, recorded in `Host.timed`
  (`host/Host.swift:216`). `kind` is `mount`, `event`, `files`,
  `effect-answer` when the node is `EngineInstance.effectNode`
  (`host/Engine.swift:15`; the handler is then the effect's id), `opportunity`
  for an opportunity delivery (`host/Host.swift:438-444`) or `private` for
  the startup acknowledgement (`host/Host.swift:437`). The row holds `node`,
  `handler`, `payload_bytes`, `command_bytes` and `coalesced` (1 when a later
  turn lays the window out, `host/Host.swift:170`). The two file turns move
  into `timed` so they are recorded like any other.
- `roc_dbg`, `roc_expect_failed` and `roc_crashed`
  (`host/Runtime.swift:83-103`) each add a `logs` row and still print.

If "Report turns, layout and effects to observers through one probe" has
landed, the recorder is one observer of that probe and adds no call sites
for ticks and turns.

### Transitions

`Observe.transition(model, instance, action, args)` records one step of a
state machine that has a model, and `Observe.snapshot(model, instance,
state)` records the machine's whole state as a flat list of integers, the
model's constants first, in the order the model's `restore` action
defines. The host writes a snapshot when
an instance first records and after every 200 of its transitions, which is
the window "Validate logs of real host runs against the Quint models"
checks at a time. Transitions are recorded at `standard` detail and above.

The rules that make the sequence trustworthy:

- A transition is recorded at the point it takes effect, by the thread that
  makes it. State one thread owns is recorded on that thread. State a lock
  guards is recorded while the lock is held.
- The sequence number is taken and the record appended inside the
  recorder's one lock, so the buffer's order is the sequence's order and
  there are no gaps to fill later.
- Record, then publish. A thread records a transition before anything
  another thread can see of it leaves the thread. A worker records
  `workerPosted` and then hops to the main thread, which records
  `workerReplied`. What crosses threads is always two transitions.
- A transition carries the turn running on its thread, or the job on a
  worker's, in `turn_id`. A step the model refuses is one join away from
  the handler that was running.

This issue adds the family, the two calls and the settings. It instruments
no machine: the handle table is first, in "Validate logs of real host runs
against the Quint models", and each later issue instruments the machine
its own model covers. The validator there reads the table with the
`sqlite3` program, so the table's columns are the contract between the two
issues. For a person, "Ship the observatory query pack and read a capture
with macos.roc observe" carries `transitions.sql`.

### The buffer and the writer

A record is encoded as length-prefixed little-endian bytes into an 8 MiB
buffer the host allocates raw. It is appended under one `os_unfair_lock`,
because records arrive from worker threads as well as the main thread. A
thread named `roc-observe`, at utility quality of service, wakes every
50 ms or when a producer signals it. It takes the lock only to swap the
buffer for an empty one, then writes what it took in one transaction of
prepared inserts with no lock held. The library is the system's SQLite,
so its version and its defaults are Apple's, and the writer sets every
pragma it relies on: `journal_mode = WAL`, `synchronous = NORMAL` and
`checkpoint_fullfsync = OFF`, which Apple's build on macOS 26 turns on. A
capture has
to outlive the app's own crash, which any setting gives, and need not
outlive a power cut. The connection is the writer thread's alone and is
opened with `SQLITE_OPEN_NOMUTEX`. Apple's build reads a double-quoted
name that matches no column as a string, and Swift cannot call the
function that turns that off, so no statement the writer holds contains a
double quote: names are bare, strings take single quotes and every value
is bound. Another program can read a capture while the app writes it,
since the write-ahead log lets a reader in beside the writer. The capture
uses no feature newer than the schema's `WITHOUT ROWID` tables, so any
SQLite from 3.8.2 on reads it, whichever macOS wrote it.
With recording off, a record point costs one load of a byte that is set
before the first turn.

### A full buffer: drop or wait

One function appends, and it has one branch for a full buffer.

Without `lossless` the record is dropped and counted against its family.
The writer turns each count into a `gaps` row, and the family's
`measurement_status` is `partial` with the number lost. A dropped record
still takes its sequence number, so a `gaps` row holds the first and last
`seq` it stands for, and the validator can tell a drop after `stopped_seq`
from one in the middle of a run. The app never waits.

With `lossless` the producer signals the writer, lets go of the recorder's
lock and waits on a condition until a swap has made room, then appends.
This applies to every family the detail level records. A capture that kept
its transitions and lost the turns they join to would answer half a
question, and one rule in the writer is one thing to model. The detail
level is how a person bounds the slowdown.

The frame callback is not in this group. `FrameLink.fire` (`host/Drawing.swift:1256-1268`) runs on the main thread, so under `lossless` it waits as any main-thread producer does: a frame is late, never half-recorded, and the host adds no skip that exists only while recording.

Some code must never wait, with or without the setting:

| Where | What it does |
|---|---|
| The audio render callback | It never calls the recorder. What a model or a query needs from it goes into a fixed ring that thread alone writes, with one store and no lock, and a thread that may wait drains the ring and records. The record's place in the sequence is when it was drained, so a model treats it as posted. A full ring is a counted drop even under `lossless`, and the capture says so. |
| A signal handler | It records nothing and takes no lock. It sets a flag, and the thread that sees the flag records the transition. The host installs no signal handler today. |
| The writer and the sampler threads | They never take the waiting path. A record they produce that finds no room is dropped and counted. |

A capture recorded with `lossless` says `pressure = wait` in `metadata`,
and every query's `evidence_reason` repeats it, because its timings
include the waits.

A waiting producer cannot deadlock with the writer:

- The writer needs one lock to make room, the recorder's, and a waiting
  producer has let go of it. The writer takes no lock of the host's, calls
  no AppKit and never hops to the main thread, so nothing a producer holds
  can stop a swap.
- A producer may wait while it holds one of the host's locks, since state a
  lock guards is recorded inside it. Other threads that want that lock
  queue behind it, and they are released when the swap is. The recorder
  never takes a host lock, so the order is always host lock, then
  recorder's lock, and no cycle exists.
- The wait ends for three reasons: a swap, the end of the session, or a
  writer that failed. A writer that cannot write (a full disk) sets
  `recorder_failed`, wakes every waiter and turns later records into
  counted drops, so a broken disk slows nothing for ever.

### Ending

`applicationWillTerminate` (`host/App.swift:68`) marks the session as
stopping and wakes every waiter. From then on no producer waits: a record
that finds room is kept and one that does not is counted, and `metadata`
holds `stopped_seq`, the last sequence number before the mark. The main
thread then waits for the writer to drain, write `recorder_health`, each
family's status, `final_state = complete` and `clean_shutdown = 1`, and
prints the path.

`fatal` (`host/Runtime.swift:117`) does the same wake, gives the writer at
most 2 seconds and leaves `final_state = app_crashed`. Waiters return
without recording, so no thread is left blocked while the process exits. A
killed process leaves every committed batch readable, and validation
checks whole windows only. A reload (`host/App.swift:76`) keeps the session
open across the new `Host` and writes a `logs` notice. Past the `max`
setting the capture stops with `final_state = output_limit`, which in a
`lossless` run is a fatal error.

Write the recorder in the raw-pointer style `WorkerContext` uses
(`host/Workers.swift:92`), which keeps the Swift runtime symbols it needs
few. One the build's audit names joins the catalog with its evidence.

### What joins the catalog

Three symbols, and no library. `_clock_gettime_nsec_np` joins
`/usr/lib/libSystem.B.dylib`; its evidence is its manual page in
apple-oss-distributions' Libc (`gen/clock_gettime.3`). `_mkdir` joins the
same library, for the capture's directory; its evidence is POSIX.1 and
`man 2 mkdir`, as `_unlink`'s is today.
`_NSSearchPathForDirectoriesInDomains` joins Foundation; its evidence is
its page in Apple's documentation. The fifteen SQLite functions the writer
calls are already there, from "Link the system's SQLite and add its
functions to the linker catalog".

### Cost

None of this is measured. It is read-only research, and the figures are
reasoned from the design.

| | Without `lossless` | With `lossless` |
|---|---|---|
| A transition, buffer has room | one uncontended lock, one clock read and about 48 bytes copied: on the order of 100 ns | the same |
| A transition, buffer full | one counter increment; the record is lost | a wait for the writer's swap, microseconds when the writer is idle, and up to the time of one transaction when it is behind |
| Sustained rate | the producer's | the writer's. The Windows writer commits about 300,000 rows a second |

A run of 20,000 transitions puts about 1 MiB through an 8 MiB buffer, so no
producer waits on their account in either mode. In the file they are about
65 bytes a row with names as text, 1.3 MiB, plus 100 snapshots, and the
empty schema is about 100 KiB: under 2 MiB in all.

## Modelling

Quint: `models/observe_writer.qnt` models the recorder's one buffer against
its one writer. Its state is the records waiting (the model's buffer holds
3, the host's 8 MiB), the drops counted per family, the rows committed with
their sequence numbers, the session's phase (`Off`, `Recording`,
`Stopping`, `Final`), `finalState`, the set of producers waiting, and one
host lock with its holder. The producers are `ui`, two workers and one
thread that must not wait. `PRESSURE` is a constant, `Drop` or `Wait`. The
actions carry the host's names: `record(thread, family)`, `waitForRoom`,
`wake`, `takeHostLock`, `releaseHostLock`, `swap`, `commit`, `stop`,
`crash`, `writerFailed`, `waitExpired`, `finalize`, `outputLimit` and
`reload`. The invariants:

- every record produced is waiting, committed or counted as dropped;
- under `Wait`, while the phase is `Recording` and the writer has not
  failed, a record from a thread that may wait is never dropped. The only
  drops are from the thread that must not wait, and each is counted;
- under `Drop`, `record` is enabled in every `Recording` state, so no
  producer waits;
- committed sequence numbers increase by one with no gap, and a waiting
  producer's record is committed after every record appended before it;
- whenever a producer waits, `swap`, `stop`, `crash` or `writerFailed` is
  enabled, and each of them empties the waiting set. The writer is never in
  the waiting set and never holds the host lock;
- a family that dropped a record never has the status `complete`, and its
  drops are `gaps` rows before the phase is `Final`;
- nothing is committed after `Final`;
- `clean_shutdown = 1` only with `finalState` `complete`, and a crash
  always ends `app_crashed` with every committed batch intact.

Witness runs worth keeping: `fullBufferLeavesGapTest`,
`producerWaitsThenSwapTest`, `waiterHoldsHostLockTest` (a second producer
queues on the host lock behind a waiter, and both finish),
`crashWithProducersWaitingTest`, `stopWithProducersWaitingTest`,
`writerFailsWithProducersWaitingTest`, `noWaitThreadDropsUnderWaitTest`
and `crashBehindWriterTest`.

`host/tests/ObserveWriterModelTests.swift` replays the model's traces
against the real buffer and writer, with the SQLite calls behind a sink the
test replaces, and restates the witnesses on real threads. This model is
replay only. The recorder cannot be its own witness, since a record of its
transitions would need the buffer they describe, so its threaded cases run
under Thread Sanitizer once "Run the host's unit tests under Thread
Sanitizer and Address Sanitizer" lands.

roc-star: none in this issue, which adds no Roc. A capture and a
performance suite measure the same code from two sides, and the manual
says how they relate. A `Bench.workload` runs one pure function of an app's
`logic/` package at several sizes and bounds its growth. A turn row times
one engine call in a running app: that function, the engine's graph work
around it and the commands it emits. A workload bounded `Linear` in the
rows therefore predicts that the same handler's turn, recorded at two list
sizes, grows no faster. A turn that grows faster than its workload points
at the engine's share or at the view, which the suite never ran.

## Tests

The `examples` stage of `blueprint run check` runs the counter's `increment`
spec with `ROC_HOST_OBSERVE=lossless,to=<scratch path>` and reads the
capture with the `sqlite3` shell: `final_state` is `complete`, `pressure` is
`wait`, there is 1 `mount` turn and 4 `event` turns, and `gaps` is empty. A
second run against the same path must stop with the one sentence. Both are
driven specs, so the gate needs no display interaction and no network.

The host unit tests cover what a spec cannot reach. Three threads record
20,000 synthetic transitions through a buffer shrunk to 4 KiB, once in each
mode: under `lossless` every sequence number from 1 to 20,000 is committed
in order, and without it the committed rows plus the `gaps` counts make
20,000. Other cases cover a crash and a stop with producers waiting, a
writer that fails, and each setting's parsing. One case asserts that the
schema's text and every statement the writer prepares hold no double
quote. The test program links the system's library, so on the gate's
`macos-15` runner these cases run against the oldest SQLite the host
supports.

## Documentation

The chapter names are those of "Organise the manual into one chapter per
purpose and check it in the gate".

- `docs/observatory.adoc`, "Record and read performance", is new (how-to,
  for an app author) and sits where that issue's map puts it. This issue
  writes its opening, which says what a capture is and what it never
  holds, and three sections. "Record a session" is written against
  Contacts (`examples/contacts`): import `tests/fixtures/directory.vcf`,
  start the app with `ROC_HOST_OBSERVE=1`, type a search, select a person,
  quit, and read the slowest turns with one `sqlite3` query. "Check that a
  capture is complete" reads `final_state`, the family statuses and
  `gaps`. "Compare a turn with a performance suite" gives the relation
  under Modelling. Its commands are the ones the gate's counter check
  runs, with Contacts in place of the counter.
- `docs/captures.adoc`, "The capture reference", is new (reference): one
  section a table family, each column and its unit, the values of
  `final_state` and `measurement_status`, and what a capture holds of the
  app: no event payloads, typed text, file names, URLs or bodies, and the
  app's own `dbg` text and the paths of the executable and the capture.
  It says what a reader needs: any SQLite from 3.8.2 on, whichever macOS
  wrote the file.
- `docs/tool.adoc`, "Environment variables" (reference), gains
  `ROC_HOST_OBSERVE` with the settings table, the default path, that the
  host never overwrites a file and that a capture stops at 2,048 MiB.
- `docs/architecture.adoc` gains "The recorder" (explanation): its buffer,
  its thread, the two rules for a full buffer, the code that never waits,
  why a waiter cannot deadlock, what each ending leaves in the file, and
  what `lossless` costs. Two Mermaid diagrams carry what prose does badly.
  A flowchart shows the threads that record, the one buffer, the writer
  and the file, with the audio ring and its draining thread beside them. A
  state diagram shows the session's phases (`Off`, `Recording`, `Stopping`,
  `Final`) and which endings lead to which `final_state`.
- `docs/contributing.adoc` gains "Record a transition" (how-to): where the
  call goes, the rule "record, then publish", and how to write a snapshot.
- Release notes: "Record what an app does with `ROC_HOST_OBSERVE=1`: every
  turn and unit of main-thread work, in a SQLite file.
  `ROC_HOST_OBSERVE=lossless` keeps every record by slowing the app."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to, with its
10,000-card fixture `tests/fixtures/directory.vcf`, because how long a
keystroke takes over a long list is a question its author would ask. No
app's code changes: recording is a property of the host, so there is no
new code for a reader to learn from, and nothing is added to a README.
Contacts' row in `docs/examples.adoc` links the how-to. `lossless` is a
contributor's setting and appears in no example.

## Open questions

- Does `lossless` cover every family, or transitions alone? Transitions
  alone would let an author's turns be dropped while a model's steps are
  kept, at less slowdown. Recommendation: every family the detail level
  records. It is one rule, and a refused transition then always has its
  turn.
- `~/Library/Application Support` or `~/Library/Logs` for the default
  directory? Recommendation: Application Support, which
  `NSSearchPathForDirectoriesInDomains` names and the sandbox redirects.

## References

- Windows precedent: `docs/observatory.adoc`; `host/src/observe/mod.rs`,
  `config.rs`, `buffer.rs`, `writer.rs`, `packet.rs`, `schema.sql`;
  `host/src/window/recording.rs` (ticks and turns). Windows has no
  transitions family and no waiting mode.
- "Validate logs of real host runs against the Quint models" (the
  converter and the first instrumented machine); "Report turns, layout and
  effects to observers through one probe".
- https://quint.sh/docs/model-based-testing
- https://www.sqlite.org/wal.html
- https://www.sqlite.org/formatchng.html and
  https://www.sqlite.org/withoutrowid.html (what a reader of the file may
  assume), https://www.sqlite.org/pragma.html (`checkpoint_fullfsync`)
- https://developer.apple.com/documentation/foundation/nssearchpathfordirectoriesindomains(_:_:_:)
- https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.3
