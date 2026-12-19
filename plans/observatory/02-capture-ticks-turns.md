---
title: Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE
area: observatory
kind: feature
size: L
depends_on: ["Link the system's SQLite and add its functions to the linker catalog", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Read the host's ROC_* variables once, into one Settings value", "Split Host into the app's engine side and a WindowHost per window", "Take roc-signals engine 0.10.0 and own the platform's services"]
needs_roc_signals_release: no
touches: [host/observe/Observe.swift (new), host/observe/ObserveWriter.swift (new), host/observe/ObserveSchema.swift (new), host/core/Settings.swift, host/app/Main.swift, host/app/Host.swift, host/app/App.swift, host/window/WindowHost.swift, host/abi/Runtime.swift, host/abi/Engine.swift, host/effects/Files.swift, host/workers/Workers.swift, host/drawing/Drawing.swift, host/tests/ObserveWriterModelTests.swift (new), host/tests/SettingsTests.swift, models/observe_writer.qnt (new), host/interfaces.json, scripts/check_all.roc, docs/observatory.adoc (new), docs/captures.adoc (new), docs/tool.adoc, docs/architecture.adoc, docs/extending.adoc, docs/conventions.adoc]
---

An author who starts an app with `ROC_HOST_OBSERVE=1` gets a SQLite file
that lists every unit of main-thread work and every Roc turn inside it: the
turn's kind, the node and handler that took the event, how long it took and
how many command bytes came back. The same file is the host's one record of
the transitions its state machines make, which "Validate logs of real host
runs against the Quint models" checks, and `ROC_HOST_OBSERVE=lossless`
keeps every one of them under load by making the host wait for the writer.
Today a turn leaves one line on standard error under `ROC_TRACE=1`, which
names no handler (`host/app/Host.swift`), and the phase times `ROC_BENCH=1`
keeps in memory until a spec's `(stats)` step prints percentiles
(`host/driver/Bench.swift`). Neither can be queried after the run, and the
handles-carrying turns (`EngineInstance.handles`) bypass both until unified here.

## Host work

### One switch

`Settings` (`host/core/Settings.swift`) reads all `ROC_*` variables once in
`Main.main` (`host/app/Main.swift`), before any window exists. In a Developer ID
`.app` bundle lacking `RocDevelopmentVariables` (locked per `security/03`),
`Settings` ignores `ROC_HOST_OBSERVE` and `--host-observe` so an external
launcher cannot force a trace or redirect writes. `ROC_HOST_OBSERVE` is the
only variable the recorder has. Its value is empty (off), `1` (the defaults),
or settings separated by commas:

| Setting | Meaning | Default |
|---|---|---|
| `summary`, `standard` | the detail level | `standard` |
| `lossless` | a full buffer makes the producer wait for the writer, and nothing is dropped | off: drop, count, and say so in the capture |
| `max=N` | stop the capture at `N` MiB (`1 <= N <= 1_048_576`) | 2,048 |
| `to=PATH` | the file, or an existing directory to name a file in. It comes last, so `PATH` consumes the rest of the value verbatim and may hold commas | the default path |

`ROC_HOST_OBSERVE=lossless,to=build/a.db` is a whole request. The app's own
command line takes `--host-observe` (equivalent to `1`) or
`--host-observe=SETTINGS`, which overrides the environment. Later issues add
settings to this list (`full`, `sample=N`, `buffer=N`, `sentry`, `signposts`,
and `to=none` for a run that needs the record points and no file) and no
variable of their own. Parsing rejects unknown settings, conflicting detail
levels (`summary,standard`), duplicate keys (`max=10,max=20`), `max=0` or
non-numeric/out-of-range `max=N`, empty `--host-observe=`, and empty `to=`
with a fatal one-sentence error listing the valid settings.

Windows spells this as `ROC_HOST_OBSERVE=1|PATH`, `ROC_HOST_OBSERVE_DETAIL`
and four `--host-observe-*` flags. The name is kept and the rest is folded
into its value, so the tool, the gate, the bench harnesses and the host's
unit tests all ask for a mode the same way.

The default path is
`~/Library/Application Support/<bundle identifier>/observatory/<UTC time>-<process id>.db`,
with the process name in place of the identifier for a bare binary. In a
sandboxed app that resolves inside the container. The host never overwrites
a file and never follows a symlink: it opens the target path (or
`<dir>/<UTC>-<pid>.db` when `to=PATH` names an existing directory) exclusively
with `openat` (`O_CREAT | O_EXCL | O_NOFOLLOW | O_RDWR`, mode `0600`), closes
the descriptor, and opens it with `sqlite3_open_v2`
(`SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX`). If `to=PATH` is a symlink,
already exists, or has a nonexistent parent directory, exclusive creation
fails (unlinking any empty created file if WAL setup fails). On failure, the
host prints one sentence to standard error; a plain run runs unrecorded, and a
`lossless` run stops fatally with that sentence, because whoever asked for a
complete record must not get a run without one. The same rule covers the two
checks from `01-link-system-sqlite.md`: a build without thread safety
(`sqlite3_threadsafe() == 0`), and a volume that cannot hold a write-ahead log
(`PRAGMA journal_mode = WAL` != `wal`). When recording starts, the host prints
`roc-native-macos: observatory recording to PATH (DETAIL)` on standard error.

### The schema

The capture has every table of the Windows schema, version 3
(`schema_version = 3`), with the same columns, so the shared
queries run against a macOS capture. This issue fills `metadata`, `threads`,
`ticks`, `turns`, `logs`, `gaps`, `measurement_status` and
`recorder_health`. Every other family gets a `measurement_status` row:
`not_recorded` for one a later issue fills, `unavailable` for one macOS will
never have (`messages`, `preempt_ticker`, `worker_slices`, `worker_budget`,
`native_calls`).
`metadata` gains `platform = 'macos'`, `schema_version = 3`, `pressure`
(`'drop'` or `'wait'`), `sqlite_version`, `clock_source =
'clock_gettime_nsec_np(CLOCK_UPTIME_RAW)'`, `stopped_seq`, `final_state`, and
`clean_shutdown`. The main thread's `threads` row is named `ui`, as on Windows.

Core tables follow the Windows schema (with `metadata`, `measurement_status`,
`recorder_health`, and `gaps` summary tables `WITHOUT ROWID`, requiring
SQLite 3.8.2+):

```sql
CREATE TABLE metadata (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
) WITHOUT ROWID;

CREATE TABLE threads (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    role TEXT NOT NULL,
    started_ns INTEGER NOT NULL,
    exited_ns INTEGER
);

CREATE TABLE ticks (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    window_id INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('deliver', 'paint', 'poll', 'other')),
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    turn_ns INTEGER NOT NULL,
    apply_ns INTEGER NOT NULL,
    sync_ns INTEGER NOT NULL,
    layout_ns INTEGER NOT NULL,
    paint_ns INTEGER NOT NULL,
    effects_started INTEGER NOT NULL,
    effects_completed INTEGER NOT NULL,
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL,
    free_calls INTEGER NOT NULL,
    live_bytes INTEGER NOT NULL,
    peak_live_bytes INTEGER NOT NULL
);

CREATE TABLE turns (
    id INTEGER PRIMARY KEY,
    tick_id INTEGER NOT NULL REFERENCES ticks (id),
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    kind TEXT NOT NULL CHECK (kind IN ('mount', 'event', 'handles', 'effect-answer', 'opportunity', 'private')),
    node INTEGER NOT NULL,
    handler INTEGER NOT NULL,
    start_ns INTEGER NOT NULL,
    end_ns INTEGER NOT NULL,
    engine_ns INTEGER NOT NULL,
    apply_ns INTEGER NOT NULL,
    payload_bytes INTEGER NOT NULL,
    command_bytes INTEGER NOT NULL,
    coalesced INTEGER NOT NULL CHECK (coalesced IN (0, 1)),
    alloc_bytes INTEGER NOT NULL,
    alloc_calls INTEGER NOT NULL
);

CREATE TABLE logs (
    id INTEGER PRIMARY KEY,
    thread_id INTEGER NOT NULL REFERENCES threads (id),
    turn_id INTEGER NOT NULL,
    at_ns INTEGER NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('dbg', 'expect_failed', 'crashed', 'notice')),
    message TEXT NOT NULL
);

CREATE TABLE gaps (
    seq_start INTEGER PRIMARY KEY,
    seq_end INTEGER NOT NULL,
    family TEXT NOT NULL,
    dropped INTEGER NOT NULL
) WITHOUT ROWID;

CREATE TABLE measurement_status (
    family TEXT PRIMARY KEY,
    status TEXT NOT NULL CHECK (status IN ('complete', 'partial', 'not_recorded', 'unavailable')),
    dropped INTEGER NOT NULL,
    reason TEXT NOT NULL
) WITHOUT ROWID;

CREATE TABLE recorder_health (
    key TEXT PRIMARY KEY,
    value INTEGER NOT NULL
) WITHOUT ROWID;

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
are integers, so the `transitions` family adds no text of the app's or the
user's to a capture. Log messages (`roc_dbg`, `roc_expect_failed`,
`roc_crashed`) are truncated at a 16 KiB UTF-8 scalar boundary with a
`... [truncated]` suffix so no single record can approach the 8 MiB buffer.

### Ticks, turns and logs

Every time is nanoseconds since the session began (`clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`).
Ids come from one atomic/monotonic counter, so a tick and a turn never share one.

- A tick is one main-thread operation: the mount (`Host.start`), or one
  `Host.send` with the queued turns it drains (`host/app/Host.swift` and
  `TurnQueue` in `host/core/TurnQueue.swift`).
  Its `kind` is `deliver`, or `other` for the mount. Its phase columns are
  the time in engine calls (`turn_ns`), in applying commands (`apply_ns`) and
  in `WindowHost.sync` (`sync_ns`, `layout_ns`), attributed to its `WindowHost`
  id (`0` for mount/app-level). `paint_ns` is 0, because AppKit
  draws after the operation returns.
- A turn is one engine call, recorded in `Host.timed` (`host/app/Host.swift`).
  `kind` is `mount`, `event`, `handles` (for `EngineInstance.handles`),
  `effect-answer` when the node is `EngineInstance.effectNode`
  (`host/abi/Engine.swift`; the handler is then the effect's `id`), `opportunity`
  for an opportunity delivery, or `private` for the startup acknowledgement.
  The row holds `node`, `handler`, `payload_bytes`, `command_bytes` and
  `coalesced` (`1` when a later turn in the same tick lays the window out).
  `handles`-carrying turns (`deliverFiles`, `deliverWork`) go through
  `Host.timed` so every engine call is recorded uniformly.
- `roc_dbg`, `roc_expect_failed` and `roc_crashed`
  (`host/abi/Runtime.swift`) each add a `logs` row and still print.

When "Report turns, layout and effects to observers through one probe" (`host-refactor/12`)
lands, the recorder attaches as a `Probe` observer (`host/core/Probe.swift`) and
shares `HostClock.now()` (`clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`), removing
duplicate timing call sites.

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

Records are encoded as length-prefixed little-endian binary frames (capped at
64 KiB per record so no single record can exceed the buffer capacity) into two
preallocated 8 MiB raw buffers (active + draining). Appending and waiting share
one `pthread_mutex_t` paired with a `pthread_cond_t` (heap-allocated once for
address stability and destroyed on teardown), because records arrive from worker
threads as well as the main thread and a single mutex + condition variable
eliminates the lost-wakeup window that arises between releasing a separate
`os_unfair_lock` and entering `NSCondition.wait`. A thread named `roc-observe`
runs at `.utility` quality of service in default drop mode, and elevates to
`.userInitiated` QoS under `lossless` so the main UI thread (`.userInteractive`)
and `.userInitiated` workers never suffer priority inversion while waiting on a
buffer swap. It wakes every 50 ms (`pthread_cond_timedwait`) or when a producer
signals the condition variable (`pthread_cond_signal`), takes the mutex only to
swap the active and draining buffer pointers in O(1) and broadcast
(`pthread_cond_broadcast`) to waiting producers, then writes the draining buffer
in one `BEGIN`/`COMMIT` transaction of prepared inserts with no lock held.
The library is the system's SQLite, so its version and its defaults are Apple's,
and the writer sets every pragma it relies on: `journal_mode = WAL`,
`synchronous = NORMAL`, `busy_timeout = 250`, and `checkpoint_fullfsync = OFF`,
which Apple's build on macOS 26 turns on. A capture has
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

With `lossless` the producer signals the writer (`pthread_cond_signal`) while
still holding `ObserveWriter`'s `pthread_mutex_t` and loops in
`pthread_cond_wait(&cond, &mutex)` until a swap has made room (or the session
stops or fails), then appends before unlocking. Holding the single mutex across
the buffer-full check, signal, and atomic unlock-and-sleep inside
`pthread_cond_wait` closes the lost-wakeup race completely.
This applies to every family the detail level records. A capture that kept
its transitions and lost the turns they join to would answer half a
question, and one rule in the writer is one thing to model. The detail
level is how a person bounds the slowdown.

The frame callback is not in this group. `FrameLink.fire` (`host/drawing/Drawing.swift`) runs on the main thread, so under `lossless` it waits as any main-thread producer does: a frame is late, never half-recorded, and the host adds no skip that exists only while recording.

Some code must never wait, with or without the setting:

| Where | What it does |
|---|---|
| The audio render callback | It never calls the recorder, never allocates, and never takes a lock. What a model or a query needs from it goes into a preallocated 4,096-slot lock-free SPSC ring written only by the render thread with acquire/release atomic indices, and a non-realtime thread drains the ring and records. The record's place in the sequence is when it was drained, so a model treats it as posted. A full ring increments an atomic drop counter even under `lossless`, and the capture marks the family `partial` with a `gaps` row. |
| A signal handler | It records nothing and takes no lock. It sets a flag, and the thread that sees the flag records the transition. The host installs no signal handler today. |
| The writer and the sampler threads | They never take the waiting path. A record they produce that finds no room is dropped and counted. |

A capture recorded with `lossless` says `pressure = 'wait'` in `metadata`,
and every query's `evidence_reason` repeats it, because its timings
include the waits.

A waiting producer cannot deadlock with the writer:

- The writer needs one lock to make room, `ObserveWriter`'s `pthread_mutex_t`,
  which `pthread_cond_wait` releases atomically while a producer waits. The
  writer takes no lock of the host's, calls no AppKit and never hops to the main
  thread, so nothing a producer holds can stop a swap. Under `lossless`,
  `roc-observe` runs at `.userInitiated` QoS (instead of `.utility`) with a
  standard `pthread_mutex_t` and `pthread_cond_t` (using default attributes and
  no `pthread_mutexattr_*` calls) so a low-priority writer cannot stall
  `.userInteractive` UI or `.userInitiated` worker threads holding a host lock.
- A producer may wait while it holds one of the host's locks, since state a
  lock guards is recorded inside it. Other threads that want that lock
  queue behind it, and they are released when the swap is. The recorder
  never takes a host lock, so the order is always host lock, then
  recorder's mutex, and no cycle exists. No producer ever holds `ObserveWriter`'s
  mutex across SQLite I/O, AppKit calls, or Roc calls.
- Worker coroutine safety (standing rule 13): `Observe` calls are never invoked
  while holding a Swift lock across a Roc call or Zig park; `Observe`'s own
  `pthread_mutex_t`/`pthread_cond_t` is never held across a coroutine yield.
- The wait ends for three reasons: a swap, the end of the session, or a
  writer that failed. A writer that cannot write (`SQLITE_FULL`, `SQLITE_IOERR`,
  or `SQLITE_READONLY`) sets `recorder_failed`, wakes every waiter, logs the
  SQLite error once on stderr, and turns later records into counted drops, so a
  broken disk slows nothing indefinitely.

### Ending

`applicationWillTerminate` (`host/app/App.swift`) marks the session as
stopping and wakes every waiter. From then on no producer waits: a record
that finds room is kept and one that does not is counted, and `metadata`
holds `stopped_seq`, the last sequence number before the mark. The main
thread then waits for the writer to drain, write `recorder_health`, each
family's status, `final_state = 'complete'` and `clean_shutdown = 1`, and
prints the path.

`fatal` (`host/abi/Runtime.swift`) does the same wake, gives the writer at
most 2 seconds and leaves `final_state = 'app_crashed'`. Waiters return
without recording, so no thread is left blocked while the process exits. A
killed process leaves every committed batch readable, and validation
checks whole windows only. A reload (`host/app/App.swift`) keeps the session
open across the new `Host` and writes a `logs` notice. After each commit the
writer checks database file size (`PRAGMA page_count; PRAGMA page_size` or
`stat`); past `max` MiB the capture stops with `final_state = 'output_limit'`
and wakes all waiters, which in a `lossless` run is a fatal one-sentence error.

Write the recorder in the raw-pointer style `WorkerContext` uses
(`host/workers/Workers.swift`), which keeps the Swift runtime symbols it needs
few. One the build's audit names joins the catalog with its evidence.

### What joins the catalog

Standard POSIX/Foundation symbols, and no library:

- `_clock_gettime_nsec_np` in `/usr/lib/libSystem.B.dylib` (apple-oss-distributions/Libc, `gen/clock_gettime.3`).
- `_mkdir` in `/usr/lib/libSystem.B.dylib` (POSIX.1, `man 2 mkdir`).
- `_pthread_mutex_init`, `_pthread_mutex_destroy`, `_pthread_mutex_lock`, `_pthread_mutex_unlock`, `_pthread_cond_init`, `_pthread_cond_destroy`, `_pthread_cond_wait`, `_pthread_cond_timedwait`, `_pthread_cond_signal`, `_pthread_cond_broadcast` in `/usr/lib/libSystem.B.dylib` (POSIX.1, `man 3 pthread_mutex_init` / `pthread_cond_init`).
- `_NSSearchPathForDirectoriesInDomains` in Foundation (Apple documentation for `NSSearchPathForDirectoriesInDomains`).

`_openat`, `_close`, and `_unlink` are already in `host/interfaces.json`, and the seventeen SQLite functions are already there from `01-link-system-sqlite.md`.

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

Quint: `models/observe_writer.qnt` (`module observe_writer_rules` with `const`
bounds imported by `module observe_writer`, `step = any { nondet ... }`
matching `--mbt` without `lastAction`, and predicates in `allInvariants`)
models the recorder's one buffer against its one writer. Its state is the
records waiting (the model's buffer holds 3, the host's 8 MiB), the drops
counted per family, the rows committed with their sequence numbers, the
session's phase (`Off`, `Recording`, `Stopping`, `Final`), `finalState`, the
set of producers waiting, and one host lock with its holder. The producers
are `ui`, two workers and one thread that must not wait. `PRESSURE` is a
constant, `Drop` or `Wait`. The actions carry the host's names:
`record(thread, family)`, `waitForRoom`, `wake`, `takeHostLock`,
`releaseHostLock`, `swap`, `commit`, `stop`, `crash`, `writerFailed`,
`waitExpired`, `finalize`, `outputLimit` and `reload`. The invariants:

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
mode (running under both plain and Thread Sanitizer `host-tests` builds):
under `lossless` every sequence number from 1 to 20,000 is committed
in order, and without it the committed rows plus the `gaps` counts make
20,000. Other cases cover a crash and a stop with producers waiting, a
writer that fails (`SQLITE_FULL` / simulated disk full), a record exceeding the
64 KiB cap (and 16 KiB UTF-8 safe `logs` truncation), exclusive file creation
refusing symlinks and existing files, `max=N` `output_limit` stopping cleanly
(and failing fatally under `lossless`), Developer ID locking ignoring
`ROC_HOST_OBSERVE` and `--host-observe`, and every setting's valid and invalid
parses in `SettingsTests.swift`. One case asserts that the
schema's text and every statement the writer prepares hold no double
quote. The test program links `/usr/lib/libsqlite3.dylib`, so on the gate's
`macos-15` runner these cases run against the oldest SQLite the host
supports.

## Documentation

The chapter names follow the 37-chapter manual map (`foundation/11`).

- `docs/observatory.adoc`, "Record and read performance", is new (how-to,
  for an app author, `:form: how-to`, `:audience: author`) and sits where the
  map puts it. This issue writes its opening, which says what a capture is and
  what it never holds, and three sections. "Record a session" is written against
  Contacts (`examples/contacts`): import `tests/fixtures/directory.vcf`,
  start the app with `ROC_HOST_OBSERVE=1`, type a search, select a person,
  quit, and read the slowest turns with one `sqlite3` query. "Check that a
  capture is complete" reads `final_state`, the family statuses and
  `gaps`. "Compare a turn with a performance suite" gives the relation
  under Modelling. Its commands match the gate's counter check, with Contacts in
  place of the counter.
- `docs/captures.adoc`, "The capture reference", is new (`:form: reference`,
  `:audience: author`): one section per table family, each column and its unit,
  the values of `final_state` and `measurement_status`, and what a capture holds
  of the app (no event payloads, typed text, file names, URLs or bodies;
  the app's own `dbg` text truncated at 16 KiB and the paths of the executable
  and the capture). It states that any SQLite 3.8.2+ reads the file, whichever
  macOS wrote it.
- `docs/tool.adoc`, "Environment variables" (reference), gains
  `ROC_HOST_OBSERVE` with the settings table, `--host-observe[=SETTINGS]`, the
  default path, symlink/overwrite refusal, Developer ID lock behavior, and the
  2,048 MiB default `max` limit.
- `docs/architecture.adoc` gains "The recorder" (explanation) and updates
  "The directories" for `host/observe/`: its double buffer, its thread
  (`.utility` by default, `.userInitiated` under `lossless`), its single
  `pthread_mutex_t` + `pthread_cond_t` lock/priority-inversion discipline, the
  two rules for a full buffer, the code that never waits (and the 4,096-slot
  audio SPSC ring), why a waiter cannot deadlock, what each ending leaves in
  the file, and what `lossless` costs. Two Mermaid diagrams show the threads,
  buffers, writer, audio ring, and the session's `Off -> Recording -> Stopping
  -> Final` state machine.
- `docs/extending.adoc` gains "Record a transition" (how-to): where the
  call goes, the rule "record, then publish", and how to write a snapshot.
- `docs/conventions.adoc` updates "Where things go" (`host/observe/`) and "The
  models" (`models/observe_writer.qnt`, replay only).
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

## Decisions

- **`lossless` covers every recorded family**: Under `lossless`, every family active at the configured detail level waits when the buffer is full rather than transitions alone. One rule governs all producers (except non-waiting threads like the audio render callback), keeping turns and transitions joined without partial captures.
- **Single standard `pthread_mutex_t` + `pthread_cond_t` in `ObserveWriter`, with `.userInitiated` QoS under `lossless`**: Splitting locking across `os_unfair_lock` and `NSCondition` leaves a lost-wakeup window between releasing the lock and entering `wait`. One standard `pthread_mutex_t` + `pthread_cond_t` (default attributes, requiring no `pthread_mutexattr_*` catalog symbols) closes that window atomically, and raising `roc-observe` from `.utility` to `.userInitiated` QoS in `lossless` mode prevents priority inversion when UI or worker threads wait for a swap.
- **Default directory in `Application Support`**: Unspecified paths default to `~/Library/Application Support/<bundle identifier>/observatory/<UTC>-<pid>.db` via `NSSearchPathForDirectoriesInDomains`, which macOS App Sandbox containers redirect automatically.

## Acceptance Criteria

- [ ] `Settings` (`host/core/Settings.swift`) parses `ROC_HOST_OBSERVE` and `--host-observe[=SETTINGS]` once in `Main.main` (`host/app/Main.swift`), rejects invalid/conflicting/duplicate settings and out-of-range `max=N` (`0` or `> 1_048_576`) or empty `to=` with one-sentence fatal errors, and ignores both switches when locked in a Developer ID bundle lacking `RocDevelopmentVariables`.
- [ ] `host/observe/Observe.swift`, `ObserveWriter.swift`, and `ObserveSchema.swift` implement the 8 MiB double-buffered raw writer on `roc-observe` (`.utility` QoS by default, `.userInitiated` QoS under `lossless`), WAL pragmas (`journal_mode=WAL`, `synchronous=NORMAL`, `busy_timeout=250`, `checkpoint_fullfsync=OFF`), exclusive non-symlink file creation (`openat` `O_CREAT | O_EXCL | O_NOFOLLOW`), 64 KiB max record / 16 KiB UTF-8 safe `logs` truncation, single `pthread_mutex_t` + `pthread_cond_t` synchronization for `lossless` backpressure (zero lost-wakeup window), and `recorder_failed` wake-and-drop recovery on disk full.
- [ ] Capture DB matches Windows schema v3 (`metadata`, `threads`, `ticks`, `turns`, `logs`, `gaps`, `measurement_status`, `recorder_health`) plus `transitions`, with zero double quotes in any prepared SQL statement, and passes `PRAGMA quick_check` and `PRAGMA foreign_key_check`.
- [ ] `models/observe_writer.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 8 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/ObserveWriterModelTests.swift` replays generated traces and passes multi-threaded 20,000-record tests under both plain and TSan `blueprint run check -- host-tests`.
- [ ] `examples` stage runs Counter's `increment` spec with `ROC_HOST_OBSERVE=lossless,to=...`, verifies `final_state = 'complete'`, `pressure = 'wait'`, 1 `mount` + 4 `event` turns, and empty `gaps`, and verifies a second run to the same path stops with a single-sentence error.
- [ ] `host/interfaces.json` adds `_clock_gettime_nsec_np`, `_mkdir`, `_pthread_mutex_{init,destroy,lock,unlock}`, `_pthread_cond_{init,destroy,wait,timedwait,signal,broadcast}` (without `pthread_mutexattr_*`), and `_NSSearchPathForDirectoriesInDomains` with admissible evidence, `blueprint run build -- host --reproduce` passes for both targets, and `docs/observatory.adoc`, `docs/captures.adoc`, `docs/tool.adoc`, `docs/architecture.adoc`, `docs/extending.adoc`, `docs/conventions.adoc` pass `blueprint run check -- manual` and `blueprint run docs`.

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
