// The ownership and accounting rules in host/observe/ObserveWriter.swift.
// A record here occupies one slot. The host bounds a buffer in bytes.
module observe_writer_rules {
  const CAPACITY: int
  const PRODUCERS: Set[int]
  const FAMILIES: Set[int]

  // (sequence, family), (thread, family). Thread 3 must never wait.
  type Row = (int, int)
  type Producer = (int, int)
  type Phase = Off | Recording | Stopping | Final
  type FinalState = Open | Complete | AppCrashed | OutputLimit | RecorderFailed
  type Pressure = Drop | Wait
  // Path and summary fields track claims by the writer or caller.
  // The output queue delivers those claims independently.
  type State = {
    phase: Phase, finalState: FinalState, pressure: Pressure,
    active: List[Row], draining: List[Row], committed: List[Row],
    gaps: List[Row], drainingGaps: List[Row], writtenGaps: List[Row],
    lost: List[Row], rejectedAfterFailure: List[int], recordingDrops: Set[int],
    waiting: Set[Producer], ready: Set[Producer], lockOwner: int,
    sequence: int, stoppedSequence: int, produced: int, abandoned: int,
    waits: int, timedOut: bool,
    quitting: bool, noticed: bool, gaveUp: bool, crashed: bool,
    publishing: bool, publicationUnconfirmed: bool, pathPrinted: bool, summaries: int
  }
  var state: State

  action init = state' = {
    phase: Off, finalState: Open, pressure: Drop,
    active: List(), draining: List(), committed: List(),
    gaps: List(), drainingGaps: List(), writtenGaps: List(),
    lost: List(), rejectedAfterFailure: List(), recordingDrops: Set(),
    waiting: Set(), ready: Set(), lockOwner: -1,
    sequence: 0, stoppedSequence: 0, produced: 0, abandoned: 0, waits: 0, timedOut: false,
    quitting: false, noticed: false, gaveUp: false, crashed: false,
    publishing: false, publicationUnconfirmed: false, pathPrinted: false, summaries: 0
  }

  action start(shouldWait) = all {
    state.phase == Off,
    state' = { ...state, phase: Recording, pressure: if (shouldWait) Wait else Drop },
  }

  pure def full(s: State): bool = s.active.length() == CAPACITY
  pure def canWait(s: State, thread: int): bool =
    s.phase == Recording and s.pressure == Wait and thread != 3
  pure def mustWait(s: State, thread: int): bool = full(s) and canWait(s, thread)
  pure def busy(s: State, thread: int): bool =
    s.waiting.union(s.ready).exists(p => p._1 == thread)

  pure def submit(s: State, thread: int, family: int): State = {
    val seq = s.sequence + 1
    val row = (seq, family)
    if (s.finalState == RecorderFailed) {
      ...s, rejectedAfterFailure: s.rejectedAfterFailure.append(family)
    } else if (s.finalState == AppCrashed or s.finalState == OutputLimit or s.phase == Final) {
      ...s, abandoned: s.abandoned + 1
    } else if (full(s)) {
      ...s, sequence: seq, gaps: s.gaps.append(row),
      recordingDrops: if (s.phase == Recording) s.recordingDrops.union(Set(thread)) else s.recordingDrops
    } else {
      ...s, sequence: seq, active: s.active.append(row)
    }
  }

  action record(thread, family) = all {
    state.phase == Recording or state.phase == Stopping or state.finalState == RecorderFailed,
    not(busy(state, thread)),
    not(mustWait(state, thread)),
    state' = submit({ ...state, produced: state.produced + 1 }, thread, family),
  }

  action waitForRoom(thread, family) = all {
    not(busy(state, thread)),
    mustWait(state, thread),
    state' = {
      ...state, waiting: state.waiting.union(Set((thread, family))),
      produced: state.produced + 1, waits: state.waits + 1
    },
  }

  action wake(producer) = all {
    producer.in(state.ready),
    val s = { ...state, ready: state.ready.exclude(Set(producer)) }
    state' = if (mustWait(s, producer._1)) { ...s, waiting: s.waiting.union(Set(producer)) }
             else submit(s, producer._1, producer._2),
  }

  action takeHostLock(thread) = all {
    state.phase == Recording, thread != 3, state.lockOwner == -1, not(busy(state, thread)),
    state' = { ...state, lockOwner: thread },
  }

  action releaseHostLock = all {
    state.lockOwner != -1, not(busy(state, state.lockOwner)),
    state' = { ...state, lockOwner: -1 },
  }

  pure def broadcast(s: State): State = {
    ...s, waiting: Set(), ready: s.waiting.union(s.ready)
  }
  pure def pending(s: State): bool = s.active.length() + s.gaps.length() > 0
  pure def writing(s: State): bool = s.draining.length() + s.drainingGaps.length() > 0

  action swap = all {
    not(writing(state)), pending(state),
    state' = broadcast({
      ...state, draining: state.active, drainingGaps: state.gaps, active: List(), gaps: List()
    }),
  }

  action commit = all {
    writing(state),
    state' = {
      ...state, committed: state.committed.concat(state.draining),
      writtenGaps: state.writtenGaps.concat(state.drainingGaps),
      draining: List(), drainingGaps: List()
    },
  }

  action stop = all {
    state.phase == Recording,
    state' = broadcast({
      ...state, phase: Stopping, finalState: Complete, stoppedSequence: state.sequence, quitting: true
    }),
  }

  action crash = all {
    state.phase == Recording or (state.phase == Stopping and state.finalState == Complete),
    state' = broadcast({
      ...state, phase: Stopping, finalState: AppCrashed, crashed: true, quitting: false, pathPrinted: true,
      stoppedSequence: if (state.phase == Recording) state.sequence else state.stoppedSequence
    }),
  }

  action writerFailed = all {
    writing(state),
    state' = broadcast({
      ...state, phase: Final, finalState: RecorderFailed,
      stoppedSequence: if (state.phase == Recording) state.sequence else state.stoppedSequence,
      lost: state.active.concat(state.draining).concat(state.gaps).concat(state.drainingGaps),
      active: List(), draining: List(), gaps: List(), drainingGaps: List()
    }),
  }

  // These deadlines belong to the caller. Neither requires a step by
  // the writer. Even an outstanding COMMIT cannot extend the wait.
  action stillWriting = all {
    state.quitting, not(state.noticed),
    state' = { ...state, noticed: true },
  }

  action giveUp = all {
    state.quitting, state.noticed, not(state.publishing),
    state' = {
      ...state, quitting: false, gaveUp: true, pathPrinted: true,
      finalState: if (state.finalState == Complete) RecorderFailed else state.finalState
    },
  }

  // Final means the data buffers are sealed. Readback can still block
  // here, and a deadline during readback still takes giveUp.
  action beginPublication = all {
    state.phase == Final, state.finalState == Complete, not(state.pathPrinted), not(state.publishing),
    state' = { ...state, publishing: true },
  }

  // SQLite can commit before returning control to the writer. The caller
  // reports uncertainty at its deadline and leaves the verdict to SQLite.
  action publicationUnknown = all {
    state.quitting, state.noticed, state.publishing,
    state' = { ...state, quitting: false, publicationUnconfirmed: true, pathPrinted: true },
  }

  pure def claimSummary(s: State): State =
    { ...s, quitting: false, pathPrinted: true, summaries: s.summaries + 1 }

  action finishPublication = all {
    state.publishing,
    val s = { ...state, publishing: false }
    state' = if (s.pathPrinted) s else claimSummary(s),
  }

  action publicationFailed = all {
    state.publishing,
    state' = { ...state, publishing: false, finalState: RecorderFailed },
  }

  action summarize = all {
    state.phase == Final, state.finalState != Complete, not(state.pathPrinted),
    state' = claimSummary(state),
  }

  // Fair clock ticks suffice. No fairness assumption about SQLite is needed.
  temporal quitReturns =
    (stillWriting.weakFair(state) and giveUp.weakFair(state) and publicationUnknown.weakFair(state))
    implies always(state.quitting implies eventually(not(state.quitting)))

  action waitExpired = all {
    state.phase == Stopping, state.finalState == AppCrashed, writing(state), not(state.timedOut),
    state' = { ...state, timedOut: true },
  }

  action finalize = all {
    state.phase == Stopping, not(pending(state)), not(writing(state)), state.ready == Set(),
    state' = { ...state, phase: Final },
  }

  // A successful transaction finds the file above its limit. Accepted
  // rows still in the other buffer become gaps and only gaps are drained.
  action outputLimit = all {
    not(writing(state)), state.committed.length() + state.writtenGaps.length() > 0,
    state.phase == Recording or (state.phase == Stopping and state.finalState == Complete),
    state' = broadcast({
      ...state, phase: Stopping, finalState: OutputLimit,
      stoppedSequence: if (state.phase == Recording) state.sequence else state.stoppedSequence,
      gaps: state.gaps.concat(state.active), active: List()
    }),
  }

  action reload = all {
    state.phase == Recording,
    state' = state,
  }

  action done = all {
    state.phase == Final, state.pathPrinted,
    state' = state,
  }

  // Let a burst exercise both buffers before a random shutdown. The
  // witness runs also choose shutdown and swap after smaller bursts.
  val afterBurst = state.sequence >= 2 * CAPACITY or state.waiting.size() > 0
  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    nondet shouldWait = Set(true, false).oneOf()
    start(shouldWait),
    nondet thread = PRODUCERS.oneOf()
    all {
      state.phase == Recording or state.phase == Stopping or state.finalState == RecorderFailed,
      not(busy(state, thread)), not(mustWait(state, thread)),
      { nondet family = FAMILIES.oneOf()
        record(thread, family) },
    },
    nondet thread = PRODUCERS.oneOf()
    all {
      not(busy(state, thread)), mustWait(state, thread),
      { nondet family = FAMILIES.oneOf()
        waitForRoom(thread, family) },
    },
    nondet producer = state.ready.oneOf()
    wake(producer),
    nondet thread = PRODUCERS.oneOf()
    takeHostLock(thread),
    releaseHostLock,
    all { full(state) or state.phase == Stopping or afterBurst, swap },
    commit,
    all { afterBurst, stop },
    all { afterBurst, crash },
    all { afterBurst, writerFailed },
    waitExpired,
    stillWriting,
    giveUp,
    beginPublication,
    publicationUnknown,
    finishPublication,
    publicationFailed,
    summarize,
    finalize,
    outputLimit,
    reload,
    done,
  }

  val allRows = state.active.concat(state.draining).concat(state.committed)
    .concat(state.gaps).concat(state.drainingGaps).concat(state.writtenGaps).concat(state.lost)
  val allGaps = state.gaps.concat(state.drainingGaps).concat(state.writtenGaps).concat(state.lost)
  val dropsByFamily = 0.range(5).foldl(List(), (counts, family) => counts.append(
    allGaps.foldl(0, (count, row) => count + (if (row._2 == family) 1 else 0)) +
    state.rejectedAfterFailure.foldl(0, (count, familyId) => count + (if (familyId == family) 1 else 0))
  ))
  val cleanShutdown = state.phase == Final and state.finalState == Complete and
    state.pathPrinted and not(state.publishing)
  val publicationDeadlineResolved = state.publicationUnconfirmed and cleanShutdown
  pure def ordered(rows: List[Row]): bool = rows.indices().forall(i =>
    if (i == 0) true else rows[i - 1]._1 < rows[i]._1)
  val allInvariants = and {
    state.active.length() <= CAPACITY, state.draining.length() <= CAPACITY,
    allRows.length() == state.sequence,
    allRows.indices().map(i => allRows[i]._1) == 1.range(state.sequence + 1).indices().map(i => i + 1),
    state.produced == (state.sequence + state.waiting.size() + state.ready.size() +
                       state.abandoned + state.rejectedAfterFailure.length()),
    ordered(state.committed.concat(state.draining).concat(state.active)),
    state.waiting.intersect(state.ready) == Set(),
    state.waiting.forall(p => canWait(state, p._1)),
    state.pressure == Wait implies state.recordingDrops.subseteq(Set(3)),
    state.waiting.size() > 0 implies (pending(state) or writing(state)),
    state.waiting.size() > 0 implies state.phase == Recording,
    state.phase == Final implies (not(writing(state)) and not(pending(state))),
    (state.phase == Final and state.finalState != RecorderFailed) implies
      allGaps.length() == state.writtenGaps.length(),
    cleanShutdown implies state.finalState == Complete,
    (state.timedOut and state.finalState != RecorderFailed) implies state.finalState == AppCrashed,
    state.stoppedSequence <= state.sequence,
    state.summaries <= 1,
    state.summaries > 0 implies (state.phase == Final and state.pathPrinted and not(state.publishing)),
    state.crashed implies (state.pathPrinted and state.summaries == 0),
    state.gaveUp implies (state.finalState != Complete and state.pathPrinted and state.summaries == 0),
    state.publishing implies (state.phase == Final and state.finalState == Complete and
      (state.quitting or state.publicationUnconfirmed)),
    state.publicationUnconfirmed implies (state.phase == Final and state.noticed and state.pathPrinted
      and not(state.gaveUp) and state.summaries == 0
      and (state.finalState == Complete or state.finalState == RecorderFailed)),
    state.pathPrinted implies not(state.quitting),
  }
}

module observe_writer {
  import observe_writer_rules(CAPACITY = 3, PRODUCERS = Set(0, 1, 2, 3), FAMILIES = Set(0, 1, 2, 3, 4)).*

  action fill = record(0, 4).then(record(1, 1)).then(record(2, 2))

  run slowWriterAtQuitTest = init.then(start(false)).then(fill).then(swap)
    .then(stop).then(stillWriting).then(commit).then(finalize)
    .then(beginPublication).then(finishPublication)
    .expect(cleanShutdown and state.noticed and state.summaries == 1 and allInvariants)

  run quitDeadlineTest = init.then(start(true)).then(fill).then(swap)
    .then(stop).then(stillWriting).then(giveUp)
    .expect(not(state.quitting) and state.pathPrinted and allInvariants)
    .then(commit).then(finalize)
    .expect(state.summaries == 0 and not(cleanShutdown) and allInvariants)

  run readbackDeadlineTest = init.then(start(false)).then(stop).then(finalize)
    .then(stillWriting).then(giveUp)
    .expect(state.finalState == RecorderFailed and not(state.quitting) and allInvariants)

  run publicationDeadlineTest = init.then(start(false)).then(stop).then(finalize)
    .then(beginPublication).then(stillWriting).then(publicationUnknown)
    .expect(state.publishing and not(state.quitting) and allInvariants)
    .then(finishPublication)
    .expect(publicationDeadlineResolved and allInvariants)

  run fullBufferLeavesGapTest = init.then(start(false)).then(fill).then(record(1, 3))
    .then(swap).then(commit).then(stop).then(finalize).then(beginPublication).then(finishPublication)
    .expect(state.committed == List((1, 4), (2, 1), (3, 2))
      and state.writtenGaps == List((4, 3)) and dropsByFamily[3] == 1 and cleanShutdown and allInvariants)

  run producerWaitsThenSwapTest = init.then(start(true)).then(fill).then(waitForRoom(0, 4))
    .expect(state.waiting == Set((0, 4)) and state.sequence == 3)
    .then(swap).then(wake((0, 4))).then(commit).then(swap).then(commit)
    .expect(state.committed == List((1, 4), (2, 1), (3, 2), (4, 4)) and allInvariants)

  run waiterHoldsHostLockTest = init.then(start(true)).then(fill)
    .then(takeHostLock(0)).then(waitForRoom(0, 2))
    .expect(state.lockOwner == 0 and busy(state, 0))
    .then(swap).then(wake((0, 2))).then(releaseHostLock)
    .then(takeHostLock(1)).then(record(1, 4)).then(releaseHostLock)
    .then(commit).then(swap).then(commit)
    .expect(state.lockOwner == -1 and state.committed.length() == 5 and allInvariants)

  run crashWithProducersWaitingTest = init.then(start(true)).then(fill)
    .then(waitForRoom(0, 4)).then(waitForRoom(1, 1)).then(crash)
    .expect(state.waiting == Set() and state.ready.size() == 2)
    .then(wake((1, 1))).then(wake((0, 4))).then(swap).then(commit).then(finalize)
    .expect(state.abandoned == 2 and state.finalState == AppCrashed and not(cleanShutdown) and allInvariants)

  run stopWithProducersWaitingTest = init.then(start(true)).then(fill)
    .then(waitForRoom(0, 4)).then(waitForRoom(1, 1)).then(stop)
    .then(wake((1, 1))).then(swap).then(wake((0, 4))).then(commit).then(swap).then(commit).then(finalize)
    .then(beginPublication).then(finishPublication)
    .expect(state.stoppedSequence == 3 and state.writtenGaps == List((4, 1))
      and state.committed[3] == (5, 4) and cleanShutdown and allInvariants)

  run writerFailsWithProducersWaitingTest = init.then(start(true)).then(fill).then(swap)
    .then(fill).then(waitForRoom(0, 4)).then(waitForRoom(1, 1)).then(writerFailed)
    .then(wake((0, 4))).then(wake((1, 1)))
    .expect(state.waiting == Set() and state.finalState == RecorderFailed
      and dropsByFamily == List(0, 3, 2, 0, 3) and not(cleanShutdown) and allInvariants)

  run noWaitThreadDropsUnderWaitTest = init.then(start(true)).then(fill).then(record(3, 1))
    .then(swap).then(commit).then(stop).then(finalize)
    .expect(state.waiting == Set() and state.writtenGaps == List((4, 1)) and allInvariants)

  run crashBehindWriterTest = init.then(start(true)).then(fill).then(swap).then(commit)
    .then(record(2, 0)).then(swap).then(crash).then(waitExpired)
    .expect(state.timedOut and state.committed.length() == 3)
    .then(commit).then(finalize)
    .expect(state.committed.length() == 4 and state.finalState == AppCrashed and not(cleanShutdown) and allInvariants)
}
