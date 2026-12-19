// -*- mode: Bluespec; -*-

/**
 * Formal model of a worker job that waits: the bench host of the spike,
 * `spike/bench/host/src/core.zig`. One model, one file of the host.
 *
 * Vocabulary: a job is one guarded call of `roc_job` (`runJob`). On the
 * `coro` engine it is a coroutine that a pool of executor threads runs; on
 * the `thread` engine it has a thread of its own. A hosted function that
 * waits parks the job (`beforePark`, `afterResume`). A timer or a socket is a
 * handle: a slot of the typed heap (`mint`, `begin`, `end`, `retire`,
 * `destroy`), named by a token of slot and generation. A stop is a flag and
 * a cancel (`stop`); a stopped job's heap is discarded and its ledger
 * released (`discardHeap`, `retireAll`).
 *
 * The actions are the lines of the host's transition log (`BENCH_TRACE`):
 * `submit admit park preempt wake resume mint use use_end refuse drop
 * release stop_requested stopped faulted finished`. Each takes what its line
 * carries, so `trace_to_run.py` turns a log into one run of this model and
 * `quint test` says whether the model allows it.
 *
 * Scope:
 * - A job has one stack, so at most one operation in flight (`op`), and it
 *   is parked with exactly one cause (`Parked(c)`).
 * - A gate is sticky (a zio `Event`, a flag under a mutex on the baseline):
 *   a wake before the park is kept (`gateOpen`). The model has one gate a
 *   job, so a gate shared by a herd is a wake for each of its jobs.
 * - A wait that the event loop ends (sleep, timer, socket, close, connect,
 *   queue) needs no wake in the model: the log has no line for the event,
 *   so the resume is its own evidence.
 * - A job that holds its thread past its time slice is preempted: it leaves
 *   the thread at an allocation or on leaving a hosted call (`Slice`), or a
 *   signal interrupts it in Roc's own code (`Signal`). It is then ready: it
 *   waits for a thread and for nothing else, and a resume puts it on one.
 *   Preemption changes the phase and the thread only. The log carries the
 *   allocation count at the preempt, and no other of the job's state.
 * - `mint` takes the lowest free slot of the job's table and the next
 *   generation, as the host does.
 * - Roc's references are not modelled: a `drop` is the last one going. So
 *   the model cannot say that Roc never drops a box twice; the host stops
 *   the process if it does ("a handle was released twice").
 * - The heap is the count of live allocations. The log has no line for an
 *   allocation: `finished` carries the count that was left, and `alloc` and
 *   `free` are steps of the simulation only.
 */
module worker_wait {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// `slots_per_job`: the handles one job may hold (BENCH_SLOTS, 8).
  pure val SLOTS: int = 8

  /// No thread, no slot, no job.
  pure val NONE: int = -1

  /// The simulation's jobs and executor threads. A log may name any.
  pure val SIM_JOBS: Set[int] = Set(0, 1, 2)
  pure val SIM_THREADS: Set[int] = Set(1, 2)
  /// A thread that runs no job: the harness.
  pure val HARNESS: int = 0
  /// The most live allocations the simulation gives a job.
  pure val SIM_HEAP: int = 2

  /// `Cause`: why a job is parked.
  type Cause =
    | Sleep
    | Gate
    | Timer
    | Socket
    | Swap
    | Queue
    | Close
    | Connect

  /// How a job was preempted: it saw the flag itself, or a signal took it.
  type How =
    | Slice
    | Signal

  /// `Kind`: what a handle is.
  type Kind =
    | KTimer
    | KSocket

  type Phase =
    | Idle
    | Submitted
    | Running
    | Parked(Cause)
    // Taken off its thread at the end of its time slice: runnable.
    | Preempted(How)
    // `stopped` or `faulted` was logged; `finished` is next.
    | Ending
    | Finished

  /// `Outcome`.
  type Outcome =
    | Pending
    | Done
    | Stopped
    | Faulted

  /// A slot's word: free, live, or retired (dropped) and not yet destroyed.
  type SlotState =
    | Free
    | Live
    | Dropped

  type JobRec = {
    phase: Phase,
    // The thread the job runs on, `NONE` while it does not run.
    on: int,
    outcome: Outcome,
    // `Job.stop`, and the cancel or kick that follows the flag.
    stopReq: bool,
    kick: bool,
    // The job's gate is open: a wake was delivered and not yet taken.
    gateOpen: bool,
    // Ghost: a wake was logged for the job and no resume has taken it.
    owed: bool,
    // The slot an operation in flight is counted on, or `NONE`.
    op: int,
    // Live allocations.
    heap: int,
    // Ghost: the job was taken off its thread while it could run, so it
    // waits for a thread and for nothing else.
    ready: bool,
  }

  type SlotRec = {
    st: SlotState,
    gen: int,
    kind: Kind,
    // Ghost: how many times the resource behind the slot was destroyed.
    releases: int,
  }

  pure val NEW_JOB: JobRec = {
    phase: Idle, on: NONE, outcome: Pending, stopReq: false, kick: false,
    gateOpen: false, owed: false, op: NONE, heap: 0, ready: false,
  }

  pure val NEW_SLOT: SlotRec = { st: Free, gen: 0, kind: KTimer, releases: 0 }

  pure val CAUSES: Set[Cause] = Set(Sleep, Gate, Timer, Socket, Swap, Queue, Close, Connect)

  // =========================================================================
  // 2. State Variables
  // =========================================================================

  /// Every job index ever submitted. A finished index is submitted again as
  /// a new job (the benches reuse indexes across phases).
  var job: int -> JobRec
  /// Every slot ever minted, by its index in the typed heap.
  var slot: int -> SlotRec
  /// The engine's side: the threads that run a job now, and which.
  var running: int -> int

  // =========================================================================
  // 3. Helpers
  // =========================================================================

  def jobOf(j: int): JobRec = if (job.keys().contains(j)) job.get(j) else NEW_JOB
  def slotOf(s: int): SlotRec = if (slot.keys().contains(s)) slot.get(s) else NEW_SLOT
  /// The job thread `t` runs, or `NONE`.
  def onThread(t: int): int = if (running.keys().contains(t)) running.get(t) else NONE

  pure def without(m: int -> int, k: int): int -> int =
    m.keys().exclude(Set(k)).mapBy(x => m.get(x))

  /// A job's table: `slots_per_job` consecutive slots.
  pure def ownerOf(s: int): int = s / SLOTS
  pure def slotsOf(j: int): Set[int] = (j * SLOTS).to(j * SLOTS + SLOTS - 1)

  /// The slot `mint` takes: the first of the table whose word is zero.
  def lowestFree(j: int): int = {
    val free = slotsOf(j).filter(s => slotOf(s).st == Free)
    if (free == Set()) NONE else free.fold(j * SLOTS + SLOTS, (a, b) => if (b < a) b else a)
  }

  pure def needsWake(c: Cause): bool = c == Gate or c == Swap

  pure def isParked(p: Phase): bool = match p {
    | Parked(_) => true
    | _ => false
  }

  pure def isPreempted(p: Phase): bool = match p {
    | Preempted(_) => true
    | _ => false
  }

  /// The job has a thread: it runs, or it is ending.
  pure def hasThread(p: Phase): bool = p == Running or p == Ending

  pure def ended(p: Phase): bool = p == Ending or p == Finished

  /// A job off its thread that may go on: the event loop ends its wait, its
  /// gate is open, or a stop was delivered; and a preempted job always.
  def resumable(j: int): bool = match jobOf(j).phase {
    | Parked(c) => not(needsWake(c)) or jobOf(j).gateOpen or jobOf(j).kick
    | Preempted(_) => true
    | _ => false
  }

  /// The resume takes the gate with it (`take`).
  def takesGate(j: int): bool = match jobOf(j).phase {
    | Parked(c) => needsWake(c) and jobOf(j).gateOpen
    | _ => false
  }

  /// What a hosted function may park on: a timer or a socket wait is an
  /// operation on a handle of that kind, a close is of a socket the job
  /// dropped, and the others hold no handle.
  def parkAllowed(j: int, c: Cause): bool = {
    val r = jobOf(j)
    match c {
      | Timer => r.op != NONE and slotOf(r.op).kind == KTimer
      | Socket => r.op != NONE and slotOf(r.op).kind == KSocket
      | Close => r.op == NONE and slotsOf(j).exists(s => slotOf(s).st == Dropped and slotOf(s).kind == KSocket)
      | _ => r.op == NONE
    }
  }

  /// The token names a live handle of the job: what `begin` accepts.
  def tokenLive(j: int, s: int, g: int): bool =
    s >= 0 and ownerOf(s) == j and slotOf(s).st == Live and slotOf(s).gen == g

  /// The job holds nothing: every slot of its table is free.
  def tableFree(j: int): bool = slotsOf(j).forall(s => slotOf(s).st == Free)

  // =========================================================================
  // 4. Actions
  // =========================================================================

  action init: bool = all {
    job' = Map(),
    slot' = Map(),
    running' = Map(),
  }

  /// `submit`: a new job at index `j`, with a gate of its own.
  action submit(j: int): bool = all {
    jobOf(j).phase == Idle or jobOf(j).phase == Finished,
    job' = job.put(j, { ...NEW_JOB, phase: Submitted }),
    slot' = slot,
    running' = running,
  }

  /// `admit`: the job starts on thread `t` (`runJob`).
  action admit(j: int, t: int): bool = all {
    jobOf(j).phase == Submitted,
    onThread(t) == NONE,
    job' = job.put(j, { ...jobOf(j), phase: Running, on: t }),
    running' = running.put(t, j),
    slot' = slot,
  }

  /// `park`: a hosted function is about to wait (`beforePark`), logged by
  /// the job's own thread `t`, which it leaves.
  action park(j: int, c: Cause, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    parkAllowed(j, c),
    job' = job.put(j, { ...jobOf(j), phase: Parked(c), on: NONE }),
    running' = running.without(t),
    slot' = slot,
  }

  /// `preempt`: the job leaves its thread at the end of its time slice,
  /// logged by that thread `t`. Only a job that runs, between its
  /// operations. Nothing changes but the phase and the thread; `live` is the
  /// allocation count the log carries, which the job keeps.
  action preempt(j: int, how: How, live: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).op == NONE,
    job' = job.put(j, { ...jobOf(j), phase: Preempted(how), on: NONE, heap: live, ready: true }),
    running' = running.without(t),
    slot' = slot,
  }

  /// `wake`: a gate is about to be opened for the job. Sticky: it is kept
  /// when the job is not parked yet.
  action wake(j: int): bool = all {
    jobOf(j).phase != Idle,
    job' = job.put(j, { ...jobOf(j), gateOpen: true, owed: true }),
    slot' = slot,
    running' = running,
  }

  /// `resume`: the job runs again, on thread `t` (`afterResume`).
  action resume(j: int, t: int): bool = all {
    resumable(j),
    onThread(t) == NONE,
    job' = job.put(j, {
      ...jobOf(j), phase: Running, on: t,
      gateOpen: if (takesGate(j)) false else jobOf(j).gateOpen,
      owed: if (takesGate(j)) false else jobOf(j).owed,
      ready: false,
    }),
    running' = running.put(t, j),
    slot' = slot,
  }

  /// `stop_requested`: the flag, then the cancel that reaches a parked job
  /// (`stop`). A running job sees the flag at its next host call.
  action stopRequest(j: int): bool = all {
    jobOf(j).phase != Idle,
    job' = job.put(j, { ...jobOf(j), stopReq: true, kick: true }),
    slot' = slot,
    running' = running,
  }

  /// `mint`: the job's next handle, the lowest free slot of its table with
  /// the next generation.
  action mint(j: int, s: int, g: int, k: Kind, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).op == NONE,
    s >= 0,
    s == lowestFree(j),
    g == slotOf(s).gen + 1,
    slot' = slot.put(s, { ...slotOf(s), st: Live, gen: g, kind: k }),
    job' = job,
    running' = running,
  }

  /// `use`: an operation begins on a live handle of the job (`begin`).
  action use(j: int, s: int, g: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).op == NONE,
    tokenLive(j, s, g),
    job' = job.put(j, { ...jobOf(j), op: s }),
    slot' = slot,
    running' = running,
  }

  /// `use_end`: the operation is over (`end`).
  action useEnd(j: int, s: int, g: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    s >= 0,
    jobOf(j).op == s,
    slotOf(s).gen == g,
    job' = job.put(j, { ...jobOf(j), op: NONE }),
    slot' = slot,
    running' = running,
  }

  /// `refuse`: the host refused a token that names no live handle of the
  /// job: stale, foreign or already dropped.
  action refuse(j: int, s: int, g: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).op == NONE,
    not(tokenLive(j, s, g)),
    job' = job,
    slot' = slot,
    running' = running,
  }

  /// `drop`: the last reference to a handle went (`retire`), on thread `t`:
  /// the job's own (Roc's `roc_dealloc`, or its ledger as it unwinds),
  /// between its operations; or one that runs no job while the owner is
  /// parked (the ledger from outside), whatever operation is in flight.
  action drop(j: int, s: int, g: int, t: int): bool = all {
    tokenLive(j, s, g),
    or {
      jobOf(j).phase == Running and jobOf(j).on == t and jobOf(j).op == NONE,
      isParked(jobOf(j).phase) and onThread(t) == NONE,
    },
    slot' = slot.put(s, { ...slotOf(s), st: Dropped }),
    job' = job,
    running' = running,
  }

  /// `release`: the resource is destroyed (`destroy`). Never while an
  /// operation is in flight on it, and never by a thread that runs another
  /// job.
  action release(j: int, s: int, g: int, t: int): bool = all {
    s >= 0,
    ownerOf(s) == j,
    slotOf(s).st == Dropped,
    slotOf(s).gen == g,
    jobOf(j).op != s,
    or {
      jobOf(j).phase == Running and jobOf(j).on == t,
      onThread(t) == NONE,
    },
    slot' = slot.put(s, { ...slotOf(s), st: Free, releases: slotOf(s).releases + 1 }),
    job' = job,
    running' = running,
  }

  /// `stopped`: the call unwound because of a stop, its heap was discarded
  /// and its ledger released.
  action stopped(j: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).stopReq,
    jobOf(j).op == NONE,
    tableFree(j),
    job' = job.put(j, { ...jobOf(j), phase: Ending, outcome: Stopped, heap: 0 }),
    slot' = slot,
    running' = running,
  }

  /// `faulted`: the call unwound with a fault of its own (past the cap of
  /// its table, a connection refused), with the same clean-up.
  action faulted(j: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    jobOf(j).op == NONE,
    tableFree(j),
    job' = job.put(j, { ...jobOf(j), phase: Ending, outcome: Faulted, heap: 0 }),
    slot' = slot,
    running' = running,
  }

  /// `finished`: the job is over and leaves its thread; `live` is the count
  /// of allocations it left, as the log carries it.
  action finished(j: int, live: int, t: int): bool = all {
    hasThread(jobOf(j).phase),
    jobOf(j).on == t,
    job' = job.put(j, {
      ...jobOf(j), phase: Finished, on: NONE, heap: live,
      outcome: if (jobOf(j).outcome == Pending) Done else jobOf(j).outcome,
    }),
    running' = running.without(t),
    slot' = slot,
  }

  /// Roc allocates and frees (`roc_alloc`, `roc_dealloc`). Not in the log.
  action alloc(j: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).heap < SIM_HEAP,
    job' = job.put(j, { ...jobOf(j), heap: jobOf(j).heap + 1 }),
    slot' = slot,
    running' = running,
  }

  action free(j: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).heap > 0,
    job' = job.put(j, { ...jobOf(j), heap: jobOf(j).heap - 1 }),
    slot' = slot,
    running' = running,
  }

  /// The slots the simulation tries for a job: the ones it holds, when it
  /// holds any, so that a drop, a release or a use is often a step.
  def slotsFor(j: int): Set[int] = {
    val held = slotsOf(j).filter(s => slotOf(s).st != Free)
    if (held == Set()) slotsOf(j) else held
  }

  /// The job's life. A job that returns has freed what it allocated and
  /// dropped every box it held (what Roc's reference counting promises; the
  /// logs check it), so `finished` of a job that was not unwound is taken
  /// only then.
  action lifeStep(j: int, t: int): bool = any {
    submit(j),
    admit(j, t),
    stopped(j, jobOf(j).on),
    faulted(j, jobOf(j).on),
    all {
      jobOf(j).phase == Ending or (jobOf(j).heap == 0 and jobOf(j).op == NONE and tableFree(j)),
      finished(j, jobOf(j).heap, jobOf(j).on),
    },
  }

  /// Waiting, preemption, waking and stopping.
  action waitStep(j: int, t: int, c: Cause, how: How): bool = any {
    park(j, c, jobOf(j).on),
    preempt(j, how, jobOf(j).heap, jobOf(j).on),
    wake(j),
    resume(j, t),
    stopRequest(j),
  }

  /// Handles: the job's own steps, and the ledger and the destroy run from
  /// a thread that runs no job.
  action handleStep(j: int, s: int, g: int, k: Kind): bool = any {
    mint(j, lowestFree(j), slotOf(lowestFree(j)).gen + 1, k, jobOf(j).on),
    use(j, s, slotOf(s).gen, jobOf(j).on),
    useEnd(j, jobOf(j).op, slotOf(jobOf(j).op).gen, jobOf(j).on),
    park(j, if (slotOf(jobOf(j).op).kind == KTimer) Timer else Socket, jobOf(j).on),
    refuse(j, s, g, jobOf(j).on),
    drop(j, s, slotOf(s).gen, jobOf(j).on),
    drop(j, s, slotOf(s).gen, HARNESS),
    release(j, s, slotOf(s).gen, jobOf(j).on),
    release(j, s, slotOf(s).gen, HARNESS),
  }

  action heapStep(j: int): bool = any {
    alloc(j),
    free(j),
  }

  /// The simulation's step.
  action step: bool = {
    nondet j = oneOf(SIM_JOBS)
    nondet t = oneOf(SIM_THREADS)
    nondet c = oneOf(CAUSES)
    nondet k = oneOf(Set(KTimer, KSocket))
    nondet s = oneOf(slotsFor(j))
    nondet g = oneOf(1.to(3))
    nondet how = oneOf(Set(Slice, Signal))
    any {
      lifeStep(j, t),
      waitStep(j, t, c, how),
      handleStep(j, s, g, k),
      handleStep(j, s, g, k),
      heapStep(j),
    }
  }

  // -------------------------------------------------------------------------
  // Broken variants, for the tests that show the invariants have teeth. None
  // is part of `step`.
  // -------------------------------------------------------------------------

  /// A gate that is not sticky: a wake of a job that is not parked is lost.
  action bugWakeLossy(j: int): bool = all {
    jobOf(j).phase != Idle,
    job' = job.put(j, { ...jobOf(j), gateOpen: isParked(jobOf(j).phase), owed: true }),
    slot' = slot,
    running' = running,
  }

  /// A stop that sets the flag and wakes nobody.
  action bugStopNoKick(j: int): bool = all {
    jobOf(j).phase != Idle,
    job' = job.put(j, { ...jobOf(j), stopReq: true }),
    slot' = slot,
    running' = running,
  }

  /// A park that keeps the thread.
  action bugParkKeepsThread(j: int, c: Cause): bool = all {
    jobOf(j).phase == Running,
    job' = job.put(j, { ...jobOf(j), phase: Parked(c), on: NONE }),
    slot' = slot,
    running' = running,
  }

  /// A preempt that keeps the thread.
  action bugPreemptKeepsThread(j: int): bool = all {
    jobOf(j).phase == Running,
    job' = job.put(j, { ...jobOf(j), phase: Preempted(Signal), on: NONE, ready: true }),
    slot' = slot,
    running' = running,
  }

  /// A preempt that takes a handle of the job with it: the slot is free
  /// again and its resource was never destroyed.
  action bugPreemptDropsHandle(j: int, s: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    tokenLive(j, s, slotOf(s).gen),
    job' = job.put(j, { ...jobOf(j), phase: Preempted(Signal), on: NONE, ready: true }),
    slot' = slot.put(s, { ...slotOf(s), st: Free }),
    running' = running.without(t),
  }

  /// A preempt that leaves the job waiting at its gate, for a wake nobody
  /// owes it.
  action bugPreemptWaitsAtGate(j: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    job' = job.put(j, { ...jobOf(j), phase: Parked(Gate), on: NONE, ready: true }),
    slot' = slot,
    running' = running.without(t),
  }

  /// A preempt in the middle of an operation on a handle.
  action bugPreemptUnderOperation(j: int, t: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).on == t,
    job' = job.put(j, { ...jobOf(j), phase: Preempted(Signal), on: NONE, ready: true }),
    slot' = slot,
    running' = running.without(t),
  }

  /// A resume that does not ask whether the thread is free.
  action bugResumeOnBusyThread(j: int, t: int): bool = all {
    resumable(j),
    job' = job.put(j, { ...jobOf(j), phase: Running, on: t }),
    running' = running.put(t, j),
    slot' = slot,
  }

  /// A destroy that does not ask whether the slot was destroyed already.
  action bugReleaseAgain(s: int): bool = all {
    slot' = slot.put(s, { ...slotOf(s), st: Free, releases: slotOf(s).releases + 1 }),
    job' = job,
    running' = running,
  }

  /// A destroy that does not wait for the operation in flight.
  action bugReleaseUnderOp(s: int): bool = all {
    slotOf(s).st == Dropped,
    slot' = slot.put(s, { ...slotOf(s), st: Free, releases: slotOf(s).releases + 1 }),
    job' = job,
    running' = running,
  }

  /// A stop that skips the ledger.
  action bugStoppedNoLedger(j: int): bool = all {
    jobOf(j).phase == Running,
    jobOf(j).stopReq,
    job' = job.put(j, { ...jobOf(j), phase: Ending, outcome: Stopped }),
    slot' = slot,
    running' = running,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  val jobs: Set[int] = job.keys()

  /// A parked job holds no thread: it names none, and no thread names a job
  /// that is not running. The same for a job that is waiting to start or
  /// is over.
  val invParkedHoldsNoThread: bool = and {
    jobs.forall(j => not(hasThread(job.get(j).phase)) implies job.get(j).on == NONE),
    running.keys().forall(t => hasThread(jobOf(running.get(t)).phase)),
  }

  /// A job's stack is on at most one thread, and a thread runs at most one
  /// job: the job's side and the engine's side name each other. Two threads
  /// that named one job would both have to be its `on`.
  val invOneThreadOneJob: bool = and {
    running.keys().forall(t => jobOf(running.get(t)).on == t),
    jobs.forall(j => hasThread(job.get(j).phase) implies onThread(job.get(j).on) == j),
  }

  /// A resource is released exactly once: each generation of a slot was
  /// destroyed once when the slot is free, and not yet when it is not.
  val invReleasedOnce: bool = slot.keys().forall(s => {
    val r = slot.get(s)
    and {
      r.gen >= 1,
      r.releases == (if (r.st == Free) r.gen else r.gen - 1),
    }
  })

  /// A resource is never used after its release: an operation in flight is
  /// on a slot of its own job that is not destroyed, and only a job that is
  /// running or parked has one.
  val invNoUseAfterRelease: bool = jobs.forall(j => {
    val r = job.get(j)
    r.op != NONE implies and {
      ownerOf(r.op) == j,
      slotOf(r.op).st != Free,
      r.phase == Running or isParked(r.phase),
    }
  })

  /// A preempted job is ready and only waits for a thread: it has no
  /// operation in flight, it may be resumed with no wake, and no job is
  /// called ready that is not preempted.
  val invPreemptedIsReady: bool = jobs.forall(j => {
    val r = job.get(j)
    and {
      r.ready iff isPreempted(r.phase),
      r.ready implies (r.op == NONE and resumable(j)),
    }
  })

  /// A stopped job, and a finished one, leaves no handle and no heap: a slot
  /// that is not free belongs to a job that is running or parked, and a job
  /// that is over, or not started, has no allocation and no operation.
  val invEndedLeavesNothing: bool = and {
    slot.keys().forall(s => slot.get(s).st != Free implies {
      val p = jobOf(ownerOf(s)).phase
      p == Running or isParked(p) or isPreempted(p)
    }),
    jobs.forall(j => {
      val r = job.get(j)
      (ended(r.phase) or r.phase == Submitted) implies (r.heap == 0 and r.op == NONE)
    }),
  }

  /// The jobs that would wait for ever: off their thread, with a wake
  /// delivered, a stop requested or preempted while they could run, and
  /// not resumable.
  val stuck: Set[int] = jobs.filter(j => and {
    isParked(job.get(j).phase) or isPreempted(job.get(j).phase),
    job.get(j).owed or job.get(j).stopReq or job.get(j).ready,
    not(resumable(j)),
  })

  /// No wake is lost: a wake that was delivered and not taken still holds
  /// the gate open, a stop that was requested was delivered, and so no
  /// parked job is stuck.
  val invNoLostWake: bool = and {
    jobs.forall(j => {
      val r = job.get(j)
      r.phase != Finished implies and {
        r.owed implies r.gateOpen,
        r.stopReq implies r.kick,
      }
    }),
    stuck == Set(),
  }

  /// One outcome, said once: a job has one exactly when it is over.
  val invOneOutcome: bool = jobs.forall(j => {
    val r = job.get(j)
    and {
      ended(r.phase) iff r.outcome != Pending,
      r.outcome == Stopped implies r.stopReq,
    }
  })

  val allInvariants: bool = and {
    invParkedHoldsNoThread,
    invOneThreadOneJob,
    invReleasedOnce,
    invNoUseAfterRelease,
    invPreemptedIsReady,
    invEndedLeavesNothing,
    invNoLostWake,
    invOneOutcome,
  }

  /// The end of a log, as far as a log that stops early can say: no job is
  /// parked with a wake delivered or a stop requested, and none is preempted
  /// with a stop requested.
  val settled: bool = jobs.forall(j => {
    val r = job.get(j)
    and {
      isParked(r.phase) implies not(r.owed or r.gateOpen or r.stopReq),
      isPreempted(r.phase) implies not(r.stopReq),
    }
  })

  /// The end of a whole run: every job is over, every resource is released
  /// and no thread runs a job.
  val quiescent: bool = and {
    jobs.forall(j => job.get(j).phase == Finished),
    slot.keys().forall(s => slot.get(s).st == Free),
    running.keys() == Set(),
  }

  // =========================================================================
  // 6. Witness Tests
  // =========================================================================

  /// A job sleeps and resumes on another thread, while its first thread
  /// runs another job.
  run parkFreesThreadTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .expect(onThread(1) == NONE and jobOf(0).on == NONE and allInvariants)
      .then(admit(1, 1))
      .then(resume(0, 2))
      .expect(onThread(2) == 0 and onThread(1) == 1 and allInvariants)
      .then(finished(0, 0, 2))
      .then(finished(1, 0, 1))
      .expect(quiescent and jobOf(0).outcome == Done and allInvariants)

  /// The hard order: the wake is before the park. The gate keeps it, and
  /// the resume takes it.
  run wakeBeforeParkTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(wake(0))
      .expect(jobOf(0).gateOpen and jobOf(0).phase == Running and allInvariants)
      .then(park(0, Gate, 1))
      .expect(resumable(0) and not(settled) and allInvariants)
      .then(resume(0, 2))
      .expect(not(jobOf(0).gateOpen) and not(jobOf(0).owed) and allInvariants)
      .then(park(0, Gate, 2))
      .expect(not(resumable(0)) and settled and allInvariants)
      .then(wake(0))
      .then(resume(0, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and allInvariants)

  /// The hard order: a parked job is stopped. It holds two timers and waits
  /// on the first; it resumes, ends its operation, releases its ledger and
  /// only then says it stopped.
  run parkedJobStoppedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(mint(0, 1, 1, KTimer, 1))
      .then(alloc(0))
      .then(use(0, 0, 1, 1))
      .then(park(0, Timer, 1))
      .expect(settled and allInvariants)
      .then(stopRequest(0))
      .expect(not(settled) and resumable(0) and allInvariants)
      .then(resume(0, 2))
      .then(useEnd(0, 0, 1, 2))
      .then(drop(0, 0, 1, 2))
      .then(release(0, 0, 1, 2))
      .then(drop(0, 1, 1, 2))
      .then(release(0, 1, 1, 2))
      .then(stopped(0, 2))
      .expect(jobOf(0).heap == 0 and allInvariants)
      .then(finished(0, 0, 2))
      .expect(quiescent and jobOf(0).outcome == Stopped and slotOf(0).releases == 1 and slotOf(1).releases == 1 and allInvariants)

  /// A job at its gate that is stopped: the stop ends the wait, with no
  /// wake.
  run stopEndsGateWaitTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Gate, 1))
      .expect(not(resumable(0)) and settled and allInvariants)
      .then(stopRequest(0))
      .expect(resumable(0) and allInvariants)
      .then(resume(0, 2))
      .then(stopped(0, 2))
      .then(finished(0, 0, 2))
      .expect(quiescent and jobOf(0).outcome == Stopped and allInvariants)

  /// The hard order: the last reference is dropped, from outside, while an
  /// operation on that handle is parked. The release waits for the
  /// operation to end, and is the job's.
  run dropWhileOperationParkedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(mint(0, 1, 1, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .then(park(0, Timer, 1))
      .then(drop(0, 0, 1, HARNESS))
      .then(drop(0, 1, 1, HARNESS))
      .then(release(0, 1, 1, HARNESS))
      .expect(slotOf(0).st == Dropped and slotOf(1).st == Free and jobOf(0).op == 0 and allInvariants)
      .then(stopRequest(0))
      .then(resume(0, 1))
      .then(useEnd(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(stopped(0, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and slotOf(0).releases == 1 and allInvariants)

  /// A token of a released handle is refused, also after its slot was
  /// minted again; the new generation's token is taken.
  run staleTokenRefusedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(refuse(0, 0, 1, 1))
      .then(mint(0, 0, 2, KTimer, 1))
      .then(refuse(0, 0, 1, 1))
      .then(use(0, 0, 2, 1))
      .then(park(0, Timer, 1))
      .then(resume(0, 1))
      .then(useEnd(0, 0, 2, 1))
      .then(drop(0, 0, 2, 1))
      .then(release(0, 0, 2, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and slotOf(0).releases == 2 and allInvariants)

  /// On a coroutine a socket's close parks the job between the drop and the
  /// release.
  run socketCloseParksTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Connect, 1))
      .then(resume(0, 1))
      .then(mint(0, 0, 1, KSocket, 1))
      .then(use(0, 0, 1, 1))
      .then(park(0, Socket, 1))
      .then(resume(0, 2))
      .then(useEnd(0, 0, 1, 2))
      .then(drop(0, 0, 1, 2))
      .then(park(0, Close, 2))
      .expect(slotOf(0).st == Dropped and allInvariants)
      .then(resume(0, 1))
      .then(release(0, 0, 1, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and allInvariants)

  /// A job that fills its table and faults: the ledger is released before
  /// the fault is said.
  run capFaultTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(SLOTS.reps(i => mint(0, i, 1, KTimer, 1)))
      .expect(lowestFree(0) == NONE and allInvariants)
      .then(SLOTS.reps(i => drop(0, i, 1, 1).then(release(0, i, 1, 1))))
      .then(faulted(0, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and jobOf(0).outcome == Faulted and allInvariants)

  /// A job stopped before it starts never runs Roc, and an index is used
  /// again once its job is over: a new job, with nothing of the old one.
  run stopBeforeStartThenReuseTest =
    init
      .then(submit(0))
      .then(stopRequest(0))
      .then(wake(0))
      .then(admit(0, 1))
      .then(stopped(0, 1))
      .then(finished(0, 0, 1))
      .expect(jobOf(0).outcome == Stopped and allInvariants)
      .then(submit(0))
      .expect(not(jobOf(0).stopReq) and not(jobOf(0).gateOpen) and jobOf(0).outcome == Pending and allInvariants)
      .then(admit(0, 2))
      .then(finished(0, 0, 2))
      .expect(quiescent and jobOf(0).outcome == Done and allInvariants)

  /// Two jobs swap: each parks, then opens the other's gate. The last one
  /// waits for a wake that the harness owes it.
  run swapTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(admit(1, 2))
      .then(park(1, Gate, 2))
      .then(park(0, Swap, 1))
      .then(wake(1))
      .then(resume(1, 2))
      .then(park(1, Swap, 2))
      .then(wake(0))
      .then(resume(0, 1))
      .then(finished(0, 0, 1))
      .expect(not(resumable(1)) and settled and not(quiescent) and allInvariants)

  /// A job is preempted by a signal and resumes on another thread, with its
  /// handle, its allocations and its open gate as they were.
  run preemptResumesOnAnotherThreadTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(alloc(0))
      .then(wake(0))
      .then(preempt(0, Signal, 1, 1))
      .expect(jobOf(0).phase == Preempted(Signal) and jobOf(0).on == NONE and onThread(1) == NONE and resumable(0) and settled and allInvariants)
      .then(resume(0, 2))
      .expect(onThread(2) == 0 and slotOf(0).st == Live and jobOf(0).heap == 1 and jobOf(0).gateOpen and not(jobOf(0).ready) and allInvariants)
      .then(park(0, Gate, 2))
      .then(resume(0, 1))
      .then(free(0))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and jobOf(0).outcome == Done and allInvariants)

  /// A preempted job is stopped: it resumes, releases its ledger and says
  /// it stopped, as a parked sleeper does.
  run preemptStopResumeStoppedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(preempt(0, Slice, 2, 1))
      .then(stopRequest(0))
      .expect(not(settled) and resumable(0) and allInvariants)
      .then(resume(0, 2))
      .then(drop(0, 0, 1, 2))
      .then(release(0, 0, 1, 2))
      .then(stopped(0, 2))
      .then(finished(0, 0, 2))
      .expect(quiescent and jobOf(0).outcome == Stopped and slotOf(0).releases == 1 and allInvariants)

  /// A preempt between the mint of a handle and its use: the token is live
  /// when the job goes on, on whatever thread.
  run preemptBetweenMintAndUseTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(preempt(0, Signal, 0, 1))
      .expect(slotOf(0).st == Live and slotOf(0).gen == 1 and allInvariants)
      .then(resume(0, 2))
      .then(use(0, 0, 1, 2))
      .then(park(0, Timer, 2))
      .then(resume(0, 1))
      .then(useEnd(0, 0, 1, 1))
      .then(preempt(0, Slice, 0, 1))
      .then(resume(0, 1))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and slotOf(0).releases == 1 and allInvariants)

  /// Two jobs that never wait share one thread by preemption.
  run twoJobsAlternateByPreemptionTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(preempt(0, Signal, 0, 1))
      .then(admit(1, 1))
      .expect(onThread(1) == 1 and jobOf(0).ready and allInvariants)
      .then(preempt(1, Signal, 0, 1))
      .expect(running.keys() == Set() and stuck == Set() and allInvariants)
      .then(resume(0, 1))
      .then(preempt(0, Slice, 0, 1))
      .then(resume(1, 1))
      .then(finished(1, 0, 1))
      .then(resume(0, 1))
      .then(finished(0, 0, 1))
      .expect(quiescent and allInvariants)

  // -------------------------------------------------------------------------
  // What the model refuses. `A.then(B).fail()` holds when every step before
  // the last is taken and the last is not a step of the model.
  // -------------------------------------------------------------------------

  /// A resume without a wake: a job at its gate stays there.
  run resumeWithoutWakeRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Gate, 1))
      .then(resume(0, 2))
      .fail()

  /// A release, twice.
  run doubleReleaseRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .fail()

  /// A drop, twice.
  run doubleDropRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, 1))
      .then(drop(0, 0, 1, 1))
      .fail()

  /// A use after the release, by the old token.
  run useAfterReleaseRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .then(mint(0, 0, 2, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .fail()

  /// A release while the operation on the handle is in flight.
  run releaseUnderOperationRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .then(park(0, Timer, 1))
      .then(drop(0, 0, 1, HARNESS))
      .then(release(0, 0, 1, HARNESS))
      .fail()

  /// A job on a thread that runs another.
  run resumeOnBusyThreadRejectedTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .then(admit(1, 1))
      .then(resume(0, 1))
      .fail()

  /// A step of a job logged by a thread it is not on.
  run stepOnAnotherThreadRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .then(resume(0, 2))
      .then(mint(0, 0, 1, KTimer, 1))
      .fail()

  /// A stop said before the ledger is released.
  run stoppedBeforeLedgerRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(stopRequest(0))
      .then(stopped(0, 1))
      .fail()

  /// A stop said with no stop requested.
  run stoppedUnaskedRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(stopped(0, 1))
      .fail()

  /// A mint past the cap of the table.
  run mintPastCapRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(SLOTS.reps(i => mint(0, i, 1, KTimer, 1)))
      .then(mint(0, 8, 1, KTimer, 1))
      .fail()

  /// The ledger run from outside while the job runs.
  run dropFromOutsideWhileRunningRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, HARNESS))
      .fail()

  /// A wait on a timer with no operation on a timer.
  run timerParkWithoutOperationRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(park(0, Timer, 1))
      .fail()

  /// An index submitted again while its job is alive.
  run submitOfLiveIndexRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .then(submit(0))
      .fail()

  /// A preempt in the middle of an operation on a handle.
  run preemptWithOperationInFlightRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .then(preempt(0, Signal, 0, 1))
      .fail()

  /// A preempt of a job that is parked.
  run preemptOfParkedJobRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .then(preempt(0, Slice, 0, 1))
      .fail()

  /// A preempt logged by another thread than the job's.
  run preemptOnAnotherThreadRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(preempt(0, Signal, 0, 2))
      .fail()

  /// A preempted job put on a thread that runs another.
  run resumeOfPreemptedOnBusyThreadRejectedTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(preempt(0, Signal, 0, 1))
      .then(admit(1, 1))
      .then(resume(0, 1))
      .fail()

  /// A preempt of a job that said it stopped.
  run preemptOfEndingJobRejectedTest =
    init
      .then(submit(0))
      .then(stopRequest(0))
      .then(admit(0, 1))
      .then(stopped(0, 1))
      .then(preempt(0, Slice, 0, 1))
      .fail()

  /// A step of a job that is preempted: it does nothing until it resumes.
  run stepWhilePreemptedRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(preempt(0, Signal, 0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .fail()

  /// A preempt of a job that is preempted already.
  run preemptTwiceRejectedTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(preempt(0, Signal, 0, 1))
      .then(preempt(0, Signal, 0, 1))
      .fail()

  // -------------------------------------------------------------------------
  // The invariants have teeth: each broken variant reaches a state one of
  // them rejects.
  // -------------------------------------------------------------------------

  run lostWakeIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(bugWakeLossy(0))
      .expect(not(invNoLostWake))
      .then(park(0, Gate, 1))
      .expect(stuck == Set(0) and not(invNoLostWake) and not(settled))

  run lostStopIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(park(0, Gate, 1))
      .then(bugStopNoKick(0))
      .expect(stuck == Set(0) and not(invNoLostWake) and not(settled))

  run parkKeepingThreadIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(bugParkKeepsThread(0, Sleep))
      .expect(not(invParkedHoldsNoThread) and not(invOneThreadOneJob))

  run twoJobsOnOneThreadIsCaughtTest =
    init
      .then(submit(0))
      .then(submit(1))
      .then(admit(0, 1))
      .then(park(0, Sleep, 1))
      .then(admit(1, 1))
      .then(bugResumeOnBusyThread(0, 1))
      .expect(not(invOneThreadOneJob))

  run doubleReleaseIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(drop(0, 0, 1, 1))
      .then(release(0, 0, 1, 1))
      .expect(invReleasedOnce)
      .then(bugReleaseAgain(0))
      .expect(not(invReleasedOnce))

  run releaseUnderOperationIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .then(park(0, Timer, 1))
      .then(drop(0, 0, 1, HARNESS))
      .then(bugReleaseUnderOp(0))
      .expect(not(invNoUseAfterRelease))

  run stopWithoutLedgerIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(alloc(0))
      .then(stopRequest(0))
      .then(bugStoppedNoLedger(0))
      .expect(not(invEndedLeavesNothing))

  run leakAtFinishIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(finished(0, 3, 1))
      .expect(not(invEndedLeavesNothing))

  run preemptKeepingThreadIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(bugPreemptKeepsThread(0))
      .expect(not(invParkedHoldsNoThread) and not(invOneThreadOneJob))

  run preemptDroppingHandleIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .expect(invReleasedOnce)
      .then(bugPreemptDropsHandle(0, 0, 1))
      .expect(not(invReleasedOnce))

  run preemptThatWaitsForWakeIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(bugPreemptWaitsAtGate(0, 1))
      .expect(stuck == Set(0) and not(invPreemptedIsReady) and not(invNoLostWake))

  run preemptUnderOperationIsCaughtTest =
    init
      .then(submit(0))
      .then(admit(0, 1))
      .then(mint(0, 0, 1, KTimer, 1))
      .then(use(0, 0, 1, 1))
      .then(bugPreemptUnderOperation(0, 1))
      .expect(not(invPreemptedIsReady) and not(invNoUseAfterRelease))
}
