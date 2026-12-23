---
title: Preempt a job that computes past its slice
area: workers
kind: feature
size: L
depends_on: ["Let a worker job wait without holding a pool slot", "Stop a worker job that never allocates or calls the host", "Build the Zig worker runtime on zio into libhost.a", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/src/preempt.zig (new), host/zig/src/preempt_test.c (new), tests/switch/ (new), tests/tool/roc_code.py (new), host/zig/src/stop.zig, host/zig/src/timers.zig, host/zig/src/wait.zig, host/zig/src/coro.zig, host/zig/src/test.c, host/zig/include/zl.h, host/workers/WorkerThread.swift, host/workers/WorkerSchedule.swift, host/zig/src/turns.zig (new), host/workers/WaitBoard.swift, models/worker_turns.qnt (new), models/worker_pool.qnt, tests/apps/worker-waits/, host/tests/, scripts/build.roc, bench/app/, host/observe/, observatory/queries/, tests/apps/workers/, docs/architecture-services.adoc, docs/checking.adoc, docs/services.adoc]
---

Once this lands, a short job answers soon although long ones fill the pool. Each job
gets a slice of 10 ms soon after it starts or wakes. One that is not done by then gives
way, and from then on the oldest such jobs have the threads.

Today a full pool starts nothing, so a short job waits until a long one ends. zio's
scheduler never takes a thread from a job either. In the first spike, with a computing job
on each of 7 executors, none of 7 woken jobs ran at all. Windows shares its worker threads
with 10 ms slices (roc-native-windows `host/crates/host-scheduler/src/scheduler.rs:66`).

A second spike built preemption in its bench host on one arm64 Mac. Every woken
job ran within about a slice, and the computing jobs finished as many rounds as
before. That spike left a frame of the kernel on the job's stack. This plan does
not. The first two steps below have been built, and two of the three checks of the third.
Their tests pass on arm64, with C jobs and with Roc's.
The rest of the design has been reviewed and has not been built.

There is no author-facing API (`Worker.TaskProps` is unchanged).

## Why no kernel frame stays on a job's stack

When the kernel cannot write a signal's frame, it ends the process with SIGILL
and runs no handler. The stop's signal did that in the stress test `stops` of
`host/zig/src/test.c`: in 7 of 121 runs with the frame on the job's stack, and in
none of 60 with `SA_ONSTACK` (`host/zig/src/stop.zig`). The cause is not known.
Frames that pile up, a stack pointer between two stacks, a stack given back, a
stack that is not committed and committed pages that nothing has touched have been
ruled out. Sixty runs without a failure are no proof, so the test of the switch
runs far more switches than that.

The design below takes the signal on the executor's own signal stack, as the stop
does, and the handler always returns.

## Behaviour

"Limit" is the size of the pool: the cores but one, from 1 to 8.

- **One line.** A job takes its place in line when the page asks for it, and keeps that place
  while it waits in the pool. It takes a new one at the end of the line whenever it wakes from
  a wait. The line gives first slices of up to 10 ms, in order. So a job that wakes again and
  again, such as one that reads a file in small pieces, passes nobody who came before.
- **After the first slice** a job has a thread only while it is among the oldest of its kind, as
  many as the limit. Its age is its first place in line. These jobs are never interrupted. The
  others give way, also when nobody waits for the thread at that moment, which leaves a core to
  the page. They take over in the order of their age.
- **Threads.** `limit + 1` jobs compute at most. The oldest have all but one of these
  threads, and first slices have what is left, always at least one. A Mac with two cores has
  a limit of 1. There the oldest job computes on one thread, and first slices come one after
  another on the other.
- **Starts.** Jobs start in the order in which they were asked for. Below the limit a waiting
  job starts at once, as today. At the limit one more starts only when no job is in its first
  slice since its start. So a queue of short jobs starts nothing extra, and nothing starts
  when nothing waits.
- **Prepared states.** A job whose state a busy worker holds waits for that worker, as today.
  A later job whose state is held by an idle worker no longer starts before an earlier one.
  Otherwise a run of such jobs could keep the earlier one waiting for good. The later
  job's state is kept: the earlier one takes over a worker whose state no job waits for, the
  longest idle first, and gets a new worker if there is none.
- **`forget`** of a state that is let go runs the app's code, so it is in line like any job.
  Its place, and its age, are those of the moment when the pool asked for it. After its slice its
  worker leaves its place in the pool, so a long one holds up no job and no start.
- **Long jobs alone.** Up to the limit they are never interrupted. Above it each is
  interrupted once after its first slice and once for each older job that wakes and computes past
  its slice. The same goes for an older job that waited in the pool for its prepared state. They
  end in about the order in which they came, as today.
- A job is switched out only where its next instruction is in Roc's own code
  (`isRoc` in `host/zig/src/stop.zig`). There is no host frame above the guard
  then, so no lock is held and no operation on a handle is in flight. Anywhere
  else the signal is refused and sent again after 1, 2, 4 and then every 8 ms.
- **A long call of the host**, such as a long SQLite statement, cannot give way. When such
  a job has been asked for a whole slice, it no longer counts as one of the `limit + 1`, and
  another gets a thread. The runtime has `limit` threads for that and for stopped jobs that
  have not ended. When all are used, first slices wait for one of these calls to end.
- A job that gave way keeps its instance, its worker and what it prepared. Neither is given
  to another job. It is not at rest, and the time is not booked as waiting.
- A preparation gives way as a task does. The page never does: it runs on the main thread,
  which is no executor.
- **Stop, cancel and timeout.** A job without a thread needs no signal and no turn. It
  unwinds at once. A timeout counts from the request on the clock of the waits, as today,
  so it includes the time in the pool, in line and past its slice, and is not the time on a thread.
- **Quit.** `on_quit: Finish` waits for the request, not for a thread, so it waits for a job
  that gave way as for any other.

**The bound.** Nobody in line is passed by a job that came later. While a job still waits in
the pool, one that was asked for before it is in line or in its first slice, or the main thread
has a turn due that starts the next. So the wait for a first slice is at most, for each job
that was asked for or woke before it and has not had its slice:

- its slice of 10 ms, and the time until it gives way. That is up to one more slice for a job in
  a long call of the host, which then no longer counts. It is as long as the call when all
  threads that can be lent are;
- above the limit, one turn of the main thread for its start. A job that woke later can take
  the free thread in that time, and then its slice is added.

A start also waits while the stopped jobs that have not ended, and the jobs in their first
slice, are `2 * limit + 1` together. A job whose prepared state another holds waits for that one
to end, which can itself be past its slice, and later jobs can have their first slices
meanwhile. A job past its slice waits only for older ones, so it starves only if as many as the
limit never end. Those hold up the long jobs behind them today too, but no longer the short
ones.

**How this rule was chosen.** Plain sharing in turns of 10 ms was simulated first, with 7
places, 31 jobs of 1 s and then 8 of 10 ms. The short ones answered in 1.0 s where today's
pool takes 4.0 s. But the first long one answered after 3.4 s in place of 1.0 s, because all
of them ran at once. A cap of 14 started jobs brought the wait back, to 3.6 s. With a first
slice for each and then the oldest first, the short ones answered in 0.3 s and the first long
one after 1.0 s.

**What limits the instances.** Every request in flight can have one, so the app's
`max_inflight`, 32 unless it sets one, is the limit, and there is no number of ours. Before
its job has allocated anything, a coroutine with its stack costs about 33 KiB of memory and
64 MiB of address space (`plans/spike/worker-coroutines.md`). The host's own records of the
instance come on top, and the bench measures the sum. A job adds what it takes
in its first slice, and its `memory_limit` bounds that. The case left is an app that raises
`max_inflight` far and sends long jobs that take much memory in their first 10 ms.

What Roc may be doing when it is switched out is anything: a reference count half
updated, a list half built. That is safe because nothing else touches the instance
until it is switched back in.

## The switch

`SIGUSR1` serves both a stop and a slice. The handler decides by state, a stop
first.

1. The timer thread sends the signal. The handler runs on the executor's signal
   stack. When the slice is over and the job may be switched out, it copies the
   interrupted registers, vectors included, into the `Task`. It makes a routine of
   the host the next instruction, sets the stack pointer below the red zone, and
   returns.
2. The routine is ordinary Zig on the job's stack. It records `preempt`, leaves the
   executor (`offThread`), waits for its turn, comes back (`onThread`) and records
   `resume`. If the job was stopped meanwhile, it jumps to the guard.
3. Otherwise it runs one instruction that no processor has (`udf` on arm64, `ud2` on
   x86_64), with the address of the copy in the register of the first argument. The
   handler of that trap, `SIGILL`, copies the registers over its own context and
   returns. Roc goes on at the exact instruction.

The last step is a trap because ordinary code cannot restore every register and
also jump. The context belongs to the thread that returns through it, so the
kernel has no reason to refuse it, as it did in the spike when a frame
moved to another thread.

**Why not a signal that the thread sends to itself.** The job goes on from the
handler, so a `pthread_kill` that brought it there would never return. That is safe
only if the function holds no lock, and we know no public document that says so. With
the trap, only the routine is left behind, which is ours and holds nothing. A signal
that comes between `onThread` and the trap interrupts our own code and is refused, as
in any host code.

**Why not a breakpoint.** lldb stops at each `brk` and cannot be told to let one pass:
its setting `ignored-exceptions` refuses `EXC_BREAKPOINT`, and `continue` stops at
the same place again. An app whose jobs give way could not be debugged. For `udf`,
`settings set platform.plugin.darwin.ignored-exceptions EXC_BAD_INSTRUCTION` and
`process handle SIGILL -s false -n false -p true` let the app run. While they are set,
a real fault of this kind ends the app with the host's report and does not stop in
lldb.

**Every other trap stays a crash.** The handler knows its instruction by its address,
and passes any other one to the handler that was there before: the report of
`crash.zig`, or the system's. The app then ends as today. On arm64 a compiler's own
trap is a breakpoint and never comes here. On x86_64 it is a `ud2` too, and the address
tells them apart.

Rules of the switch:

- **Nothing waits between `onThread` and the trap**, so the thread is still the job's.
- **A stop that comes in that window** is refused, because it finds host code, and is
  sent again after 10 ms.
- **A signal can end the app while a job gives way.** The report puts back the default
  action of every signal that it handles, so a trap in the same moment on another thread
  can be what ends the process. The report has been written by then and names the first.
- **No job gives way** in a program with Roc's interpreter, under `roc main.roc` or on an
  Intel Mac (`mayGiveWay` in `host/zig/src/stop.zig`). Jobs run there as today, without
  slices: one that computes keeps its thread until it ends or waits. No signal is sent for
  a slice.
- **The handler refuses** when `want` does not name this run, when the next instruction is
  not Roc's, and when less than 64 KiB of the
  stack is left. The first recording in Swift can go through the runtime, `malloc`
  and lazy binding, and a job's stack is 64 MiB, so the limit costs nothing.
- **A slice is no wait.** `WorkerThread.parked` and `resumed` take every kind but
  `ZL_PARK_YIELD` for a wait. A slice has a kind of its own, `ZL_PARK_SLICE`. If they took it
  for a wait, `isAtRest` and `(advance-time …)` would take a computing job for one at rest.
  The time away gets a span of its own.
- **Only the thread and vector state is copied**, never the exception state or the
  signal mask. On arm64 x18 stays the thread's own, because the system owns it and we know no
  document that says each thread has the same in it. On x86_64 the copy has the size that both contexts have, and the
  routine is entered with the stack pointer as after a call (aligned to 16, less 8)
  and the direction flag clear.

Every word that Roc keeps below its stack pointer must be within the red zone. Until
now an interrupted job was always thrown away, so nothing has relied on that yet. The
third step below checks it in the compiled code.

## Who has a thread

`host/zig/src/turns.zig` decides it, and `models/worker_turns.qnt` is its model. zio has no
order by age, so a job without a thread waits on a signal of its own (`coro.Signal`), as in
any other wait. A job asks for its turn when it starts, when it wakes and when it gives way.

- **The place comes from outside.** One counter gives the places. The main thread takes one when
  the page asks for a job or a state is let go, and the order carries it to the worker. Whoever
  ends a wait takes one for the job that wakes.
- **One lock.** The turns are under the lock of the timer thread, which the start and the
  end of most waits take already. So no count is read apart from what it counts, and no wake-up
  can come between a look and a sleep.
- **No walk over the jobs.** The line and the jobs past their slice are
  two heaps, in the order of place and of age. A turn costs a few steps in one. A stop takes
  its job out by its place. Only the jobs on threads are looked at one by one, and there are
  `2 * limit + 1` at most.
- **A job is put in line by whoever wakes or starts it**, under the lock, and its coroutine
  goes on only when it has its turn. If it had to run first to ask for one, zio could leave it
  in the queue of a thread whose job computes, for up to 20 ms. The one that frees a thread also
  wakes the next job, which that thread then takes. When a job that computes on wakes another
  and a thread is free, the timer thread sends the wake-up, through the queue that all threads
  share.
- **A free executor.** Of the `2 * limit + 2` executors `limit + 1` compute and `limit` are for
  long calls of the host and for stopped jobs. The last one is given to nobody. A stopped job
  without a thread unwinds there.
- **The timer** has an entry for each first slice. When it is over, the job counts as past its
  slice. If more than the limit are past theirs, the youngest on a thread is asked to give
  way. `want` holds the number of its run, so a late signal finds another and does nothing.
  A slice ends by the clock of the waits (`timers.clock`), as a sleep and a timeout do. Only
  the repeats of a refused signal go by the Mac's own, as those of a stop do.
  Nobody is asked while all have room, and the timer does not wake for the jobs past their
  slice.
- **The pool hears** that a job is past its slice as it hears of a wait: `WaitBoard` has one
  entry for each job, and sends a message only while a job waits to start. A state that is let
  go has an entry too.
- **Each note carries the number of its run.** A run begins with each order and each wake. The
  order carries its number, and a wake adds one. The pool takes the number from the note,
  because the board keeps only the newest note of each worker. The timer thread says "past", and
  the job says that it waits, so the two can come in either order. The pool takes "past" only
  for the run that it knows and while that run does not wait. Otherwise a job that sleeps would
  count as one that computes, and `advance-time` would wait for it, or the slice of a new run
  would count as over and one job more would start.
- **A job that woke is reported at once**, and not when it has a thread. Otherwise it would
  look as if it still waited, and a spec's clock could move.
- **Where no job gives way** (Intel, `roc main.roc`, the interpreter) the same line gives the
  threads, but a job keeps its thread until it waits or ends. `2 * limit + 1` compute at most,
  and the last executor is given to nobody. So jobs that wake can never fill every thread. Any
  more of them wait in line, where today they take the last thread too.
  Below the limit a job starts as today. Above it no more than one job starts, when none is
  still in its first run and all that compute leave a thread free. A job that naps once and
  then computes would otherwise let the next one start, again and again. This takes the place of the
  rule of four resumes, and a waiting job still starts while others wake again and again.
  What stays is that jobs that never end can hold all the threads that there are to give. Only
  giving way can end that.

**The page comes first.** `limit + 1` threads can now want every core. A plain new thread has
the default quality of service, whoever starts it, and zio sets no other. That is below the
main thread of an app, which is user-interactive, so the page gets a core when both want one.
The pool stays at the default class: utility would slow down work that someone waits for. The
lock of the turns is an `os_unfair_lock`, whose holder the system raises when the main thread
waits for it. A host test asks for the class inside a job and on the main thread, so that a
new zio cannot change it unnoticed.

**`prepare` and `forget` give way too.** Refusing there would be no simpler: the handler
would need a new mark from Swift, and a `prepare!` that loads and sorts much data is the
job that computes longest, so everything behind it would wait. By reading, both calls are
safe to park. `prepare`, and the `forget` that comes before it, are called from the same
Swift function as `work`, which parks today. The other `forget` is a short function of its
own. Each empties `held` before the call, so no access to it is open. No lock and no
autorelease pool is held, and what the call writes to is a local variable.

An unwound call never returns through the frames of Roc's run-mode shim, so a stopped
job leaves its code image held until the app quits. A preempted job that goes on does
not. This work leaves the rest as it is.

## Left out until a count asks for it

- **A cooperative yield at an allocation.** It would park a Swift frame of
  `roc_alloc`, which the rules for parked frames forbid. A job that allocates most of
  the time refuses many signals, so refusals are counted for each job. If a computing
  job in a capture has many of them (`refusals` in `workers`), so that it holds its thread for
  more than two slices, add the yield, in a frame of C or Zig.
- **A poll in compiled code.** If Roc's compiler emitted one at loop back-edges and
  calls, a job would yield at a known point and no signal would be needed. A proposal
  is drafted for the Roc team and has not been sent.

## Steps

Each step decides whether the next one is worth taking.

1. **The switch, with C jobs**, in `host/zig/src/preempt_test.c`. Built. Jobs with chosen
   instructions are switched far more often than once a slice. The test checks the
   registers and the vector state, a switch to another thread, a stop while away, a
   stack with too little room, a signal in host code, stops at any point of the switch,
   and a trap that is not the switch's.
2. **Real Roc code, interrupted and continued**, on arm64, in `tests/switch`. Built. A
   routine run builds it for development. `test-host -- --bench` builds it as an app ships
   (`--opt=speed --specialize=no`), and with the interpreter. The answer of each job, which
   counts every byte that it made, its allocations and its bytes are those of a call that
   nothing interrupts. The jobs compute, allocate in a tight loop, recurse 10,000 calls
   deep, sort, fill dictionaries, read numbers from text and call boxed functions. Each
   also goes on on another thread 20 times by force, and one crashes after it gave way.
3. **What the switch relies on**, each with the check that holds it. The first two are
   built.
   - *No code that can be interrupted uses thread-local storage or keeps a word below the
     red zone.* `tests/tool/roc_code.py` reads the machine code of each program that the
     stage `matrix` builds: all of the section where Roc's code is, so also its builtins
     and what the compiler adds. It asks that the same search finds thread-locals in the
     host's code. A call into the system that is not known to be harmless, a line that cannot
     be read and an instruction that the disassembler does not know are faults too, and each
     run first finds a known example of every form. An address below the stack pointer that is
     first made in another register is not seen. Every compiled program for arm64 passes. The
     interpreter does use thread-local storage. Under `roc main.roc` the frames of the run
     shim are below the generated code, and may hold as much.
   - *No hosted function calls back into Roc.* Otherwise Roc's code could be interrupted
     above a host frame that holds a lock. `Build.park_check` lets only `RocGlueWorkers.o`
     import the four entries of a worker, and only `WorkerThread.o` the functions around
     them. A call that begins inside another ends the app (`WorkerThread.enter`).
   - *Swift's frames below `prepare` and `forget` may be parked.* These two calls have never
     been, because no effect may wait in them. A slice in them is allowed, see below. A host
     test of step 4 has a job give way inside each and go on on another thread, in the plain
     build.
   - *No job gives way where these do not hold.* `mayGiveWay` in `host/zig/src/stop.zig`
     refuses. Built, with a test that runs each case.
4. **The turns**: `turns.zig`, the timer's entries, the lent threads and the host tests of
   `prepare` and `forget`. The pool does not change yet.
5. **The start rule**, in `WorkerSchedule` and `worker_pool.qnt`, with the message from
   `WaitBoard`. The number of executors stays, for the reasons under "A free executor".
6. **The spec and the bench**, then the docs and the example.

## Modelling

**`worker_turns.qnt`** has the whole line: the jobs in the pool, those that woke and the
states that are let go, with the notes that the main thread has not read. It has a limit of 1
and of 2, each with slices and without. Its invariants:

- `invInOrder`: nobody in line is passed by one with a later place;
- `invPoolWaitsForEarlier`: a job waits in the pool only for one that was asked for before it and
  has not had its first slice, for a turn of the main thread that is due, or for stopped jobs.
  Without slices it can also wait for one above the limit;
- `invFewStart`: no more jobs than the limit are in their first slice since their start;
- `invFirstSlices`: while a job is in line all threads compute, and with slices
  one of them gives a first slice or is about to;
- `invSeenAgrees`: once the pool has read its notes it is right about each job;
- `invOldestRun`: past their slice, the oldest have the threads. One case is left: a job
  that comes back from a long call of the host can find two first slices in its place. It
  waits for one to end, and no other first slice comes before it;
- `invOldestIsLeft` and `invAloneIsLeft`: no job among the oldest is asked to give way, and
  none is while all have room;
- `invThreads`: no more compute than there are threads for, and one executor is given to nobody.

**`worker_pool.qnt`** has the rules for prepared states, stops and answers. It gets the start
rule, with slices and without, and jobs start strictly in order. A worker's wait and its run are
in its entry, so a state that is let go has them too. The timer's judgement that a job is past its
slice and its note are two steps, so every other step can come between them. New invariants:

- `invPlaceKept`: a job that gave way keeps its worker, and with it the instance;
- `invWaitsForAFirstSlice`: whatever runs, a waiting job waits only for a first slice, for the
  holder of its state or for stopped workers, and without slices for one above the limit;
- `invStartsLeaveAThread`: without slices each start leaves a thread free, and no more than one
  job above the limit;
- `invWaitsAgree` now also holds for the run and for a job past its slice.

Witness runs show a note that comes after its job began to wait, after it woke and after the
worker took another job. With today's start rule `longJobsHoldNothingUpTest` and
`wokenJobsHoldNothingUpTest` fail. In the turns, order
and age are measured apart from the rule that they judge. Each of eight faults put into
the turns on purpose broke at least one invariant, and each of five in the pool failed a
witness.

A search found one more rule. A job past its slice counts for no place, but when so many jobs
wait already that the next one is counted, it counts again. So the pool also shrinks when a job
begins to wait.

The switch and a late signal stay with the tests of `preempt.zig`. A model would have to
assume what they show.

The host records `preempt` and `resume` in ordinary code on the job's stack, never in
the handler. It also records each turn that is asked for and given. Captures of the
spec below are checked against both models with `Trace.roc`. A changed log must be
refused at the changed line: a `resume` removed, a `preempt` by a thread that is not
the job's, and a first slice given out of order.

As precedent: `roc-native-windows/models/worker_preempt.qnt`.

roc-star: none, because this has no Roc.

## Tests

**A spec ends a slice by its own clock.** In a spec the clock of the waits stands still until
`(advance-time …)`. A slice ends by that clock, so a job that computes in a spec stays in its
first slice, however slow the Mac is. No count that a spec holds today changes, and none is
loosened. The host's code behind the clock is the same in the app.

`(advance-time …)` first waits until every job waits or has ended, so today no spec can let
time pass while a job computes, and `(await-work)` waits for that job too. Both steps get
`:computing N`, where N counts the jobs that have started and neither ended nor wait. A job in the
pool's queue does not count. Both wait for one state, in which nothing can change
until the clock moves or a job that computes ends. In one look:

- no slice and no wait is due by the clock, and no job is asked to give way;
- each started job is on a thread in its slice or past it, waits for a turn that cannot be given
  now, or waits in a hosted function;
- the main thread has read the board and no pump is queued. No worker starts or
  leaves. No job waits that may start;
- what `isAtRest` asks today of claims, handles that close and updates.

`await-work :computing N` waits for this state with N jobs. `advance-time MS :computing N` does the
same, moves the clock, and waits for this state again, now with any number: the end of a slice can
start another job. The next `(await-work :computing N)` checks the number, so a spec has one
before each exact count. A step that has waited for 30 seconds fails and names the jobs.
`advance-time` also fails when one of the N jobs that it counted ends by itself before the step
does, because N was then true only by luck. This also lets a spec reach the timeout of a job that computes without
`(live-effects time)`.

What it costs, and what a spec cannot show:

- The N jobs must be sure to compute still. That takes jobs without an end, which the spec
  cancels. With a job that only takes long, the count would depend on the Mac.
- Such a job uses a core for real until its cancel, for a few milliseconds a step.
- It must only compute. One that sends updates, or frees what another looks for, never lets the
  rest settle.
- When one jump passes both a slice and a timeout, `:preempted` can be 0 or 1. The spec of a
  timeout moves the clock in two jumps, or does not state the number.
- A job in a long call of the host cannot give way, so the step waits for the call to end.
  A thread is lent after a whole slice by the same clock, so none is in a spec. That is
  left to the host tests, as is the real timer.

The specs, in `tests/apps/worker-waits` with `(worker-pool 1)`:

- *Step by step.* Two endless jobs and then a short one are sent. With `:computing 1` the first
  runs and the rest are queued. After 10 ms the second starts too, so 2 compute. After 10 more
  the short one passes it, and answers while both still compute. Each step has its exact
  `:started`, `:running` and `:queued`, and `:preempted` is 1.
- *A job alone* is never preempted, however far the clock moves.
- *A timeout* of a job that computes, and one of a job that waits for its turn.

An app that runs on the real clock, or a spec with `(live-effects time)`, has counts that
depend on time once a job takes longer than 10 ms. `policies` is the only such test. Its two
jobs fit its pool of two, so its counts stay too.

**The order of answers.** The manual promises answers in the order in which they arrive, and
no more. On a pool of two or more they have never come in the order of the requests. The specs
hold them in that order themselves. Only an app that was run on one place can have relied on
it, and the release notes say so.

Host tests, in the real host with Swift's hosted functions and allocator:

- in `prepare`, in the `forget` before it and in the `forget` of an eviction a job gives way
  and goes on on another thread, by force. The prepared state then answers as without a
  slice, and after the eviction the heap is empty. A stop while it is away in `prepare` ends as
  `Stopped`, leaves no state, and the next job gets a new instance. An effect that waits is
  still refused there afterwards, and later allocations are booked to the new thread;
- a job that waits for its turn, in either queue, stops at once and meets its timeout;
- a job that allocates in a tight loop and is preempted often ends with its heap
  intact;
- a preempted job that is then cancelled answers `Stopped` and leaves no handle;
- a preempted job keeps its worker, and `isAtRest` is false;
- a job has a lower quality of service than the main thread;
- with the clock held no slice ends, and by the real clock one does;
- two jobs in long calls of the host on a pool of one do not hold up a third.

Steps 1 and 2 stay as tests of the switch, small enough for the smoke run. Thread
Sanitizer holds signals back, and neither sanitizer knows zio's stack switches. So the
tests of the switch run in plain builds, as the stop's do. The turns are tested under
Thread Sanitizer without signals.

**The bench.** A scenario `behind` in `bench/app`: six jobs without an end are asked for
in a pool for two, and then 8, 32 and 128 short ones. A slice ends by the spec's
clock, so the spec counts slices and not time. Every short job answers once five slices are over,
whatever their number, while all six long ones still compute. The number of workers and of
switches is the same at each size, and an input that comes meanwhile costs the page no
more. With the old start rule it fails, because no third job starts.

Its counts also bound the switches of long jobs: none for as many as the limit, and one for each
other. The random walk in `turns.zig` has the wakes too. How long an input waited for its
turn is read from the captures by the queries `input_latency` and `turns`, against the targets
that `targets` holds already. There is no table of times.

**What the recordings get.** `worker_jobs` has `gave_way`, how often a job gave way
after a slice, `refusals`, how often it was asked once more because it was in a call of
the host, and `ready_ns`, how long it could have run and had no thread. `slices` counts its
stretches, which was always zero. `workers` shows them for each job and each task. The
`roc-work` spans have each stretch already, with its thread and times, so
`worker_slices` stays unavailable and the manual says where to look. `preempt_ticker` goes,
because nothing ticks. Each step of the line is a transition of `worker_turns`, with the
whole state every 100 steps, and `test-models -- validate` replays them through the model.

## Open check: Intel

Nothing of this has run on `x86_64`. A thread that has used AVX-512 has a larger
context than one that has not, so the copy must handle both. Roc's code may never have
anything alive in those registers. Check the processor level that Roc builds for: if it
has no AVX-512, copying the state that both sizes have is enough. Only CI's
`macos-15-intel` runner can show it, and CI runs only for a pushed branch. The work can
land with this check open. This file and its row stay until the tests of the switch have
passed there. If they fail, the fault is fixed here.

The Roc jobs of step 2 do fail under Rosetta, which is no Intel Mac. The trap works there,
and jobs went on 186 times. Then the process ended with SIGILL at the first instruction of
the system's `_sigtramp`, called from Roc's code. The host's own report ran, so the system
had written that signal's frame. The cause is not known. On Intel the copy also takes the
segment registers and the reserved words of the vector state, which arm64 does not have.

No job gives way on Intel until these tests have passed on a real Intel Mac. The tests of
the switch check that. With `anyway` as its second argument, `switch-dev` in `build/zig`
runs the switch there all the same. Two runs tell the most if it fails: one that puts only
the general registers back, and one that asks once for each switch. The scan of the machine
code leaves out Intel programs, and still takes some text between their functions for code.
Fix that before the switch is turned on.

The specs `slices`, `slice-alone` and `slice-timeout` of `tests/apps/worker-waits` and the
bench `behind` need slices, so they fail where no job gives way. They pass on Intel once the
switch is on there. Until then the Intel run of CI fails at them, which is right: the
promise that they check does not hold there yet.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): a section "Slices" with the
  behaviour, the three steps of the switch, the refusals, who has a thread, what an instance
  costs and a state diagram.
- `docs/services.adoc`, "What a job may do" (reference): a job that computes for long
  gives way after 10 ms when others wait for a thread. In an app that runs with
  `roc main.roc` or the interpreter, and on Intel, it keeps its thread.
- `docs/specs.adoc` (reference): `:computing N` of `advance-time` and `await-work`, and that a
  slice ends by the spec's clock, in "Worker jobs and time".
- `docs/checking.adoc` (how-to): the lldb command for `SIGUSR1` also covers slices, the
  two commands for the trap from "The switch", and why
  the tests of the switch skip the sanitizers.
- Release notes: "A short job no longer waits for long ones. On a pool of one, answers can come in
  another order than the requests."

## Examples

None. No example has long worker jobs beside short ones. Checksum digests a drop in one
request to the host's file service, so its files take no thread of the pool, and Check
Signature comes with "Run programs with Cmd". The specs `slices`, `slice-alone` and
`slice-timeout` of `tests/apps/worker-waits` show the rule and hold the counts.

## Performance

- **What can grow:** Long jobs, jobs that wait to start, and jobs that wake often. A turn must cost a few steps in a heap whatever their number, and a long job alone no switch.
- **Record:** The specs above in `tests/apps/worker-waits`, and the scenario `behind` in `bench/app`. `bench/waits`, whose waits and stops must cost no more than before.
- **Expected cost:** One entry of the timer for each start and each wake-up that computes for 10 ms. One switch for each job above the limit, with one signal and one trap. A message to the main thread for each job that is past its slice while others wait to start, and one extra instance for each of those that then start. A job's allocations are unchanged. No page turns or commands.
- **Look for:** Signals that are refused again and again for one job. A switch while all have room. A timer that wakes for a job past its slice. A short job that waits for more slices than the bound gives.
- **Queries:** `growth`, `workers` (preemptions, refusals and time without a thread of each task), `resources` (`wakeups`, `threads_os`), `transitions` (`asked`, `gave`, `given` and `lend` of `worker_turns`), `spans` (`roc-work`, each stretch of a job) and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] No job is parked with a kernel's frame on its stack.
- [ ] The switch passes with C jobs, and with real Roc code in a dev build and in a speed build, on arm64.
- [ ] The three conditions of step 3 hold, each by its check.
- [ ] `models/worker_turns.qnt` and `models/worker_pool.qnt` hold the rules with the invariants above, and captures of the specs are accepted.
- [ ] A waiting job gets its first slice within the bound that "Behaviour" gives, which depends only on the jobs before it, also on a pool of one. The bench `behind` shows it, and fails with today's start rule.
- [ ] Where no job gives way, jobs that wake never fill every thread.
- [ ] The oldest long jobs keep their threads, and long jobs answer in about today's order.
- [ ] A preempted job keeps its instance, and its time away is recorded as ready and not as waiting.
- [ ] Under `roc main.roc`, in an interpreter and on Intel no job gives way, and the manual says so.
- [ ] No more than `limit + 1` jobs compute at once, apart from long calls of the host.
- [ ] `host/interfaces.json` and the pin of zio are unchanged.
- [ ] The recordings count each job's preemptions and refusals, and `workers` shows none while all have room.
- [ ] The `roc-work` spans of a job that gave way have each of its stretches with its thread. `worker_slices` stays unavailable, and `docs/captures.adoc` says so.
- [ ] No assertion of a spec that is there today is loosened, and a spec shows the rule step by step with exact counts.
- [ ] Jobs have a lower quality of service than the main thread, and with a full pool the page meets its targets.
- [ ] The specs, the scenarios and the host tests pass, and the docs are in step.
- [ ] The tests of the switch pass on `macos-15-intel`. Until then this file and its row stay.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`, "Preemption", and "The strongest reason
  against" for the starvation.
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never yields";
  `host/crates/host-scheduler/src/scheduler.rs:66` (`DEFAULT_SLICE_QUANTUM`);
  `host/src/effects/preempt.rs:65`; `models/worker_preempt.qnt`.
- `sigaction(2)` and `sigaltstack(2)`, this system's manual pages.
