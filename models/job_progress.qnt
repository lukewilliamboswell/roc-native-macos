// ProgressSlot in host/core/ProgressSlot.swift and ProgressReports in
// host/effects/ProgressReports.swift, for one request. Its job runs on a worker
// and says how far it has come. The other steps run on the main actor. Reports are
// numbered from 1, and time counts parts of the interval.
//
// With a held clock only `advance` moves the time. It takes what is due, moves the
// clock, which wakes the job, and gives what it took. The job can go on in between.
// A request whose time is over in that step ends after it, and the page's own timers
// can cancel it before that.
//
// What reaches the page has a turn, and AnswerTurns in host/core/AnswerTurns.swift says
// who shares it. A turn has 1 for a report, 2 for the answer of this request and 3 for
// that of another job. Those that come in one pass of the main queue can share one. A
// spec limits a turn to one answer, or a step would depend on when a worker was ready.
module job_progress {
  pure val EVERY = 4
  pure val DEADLINE = 14
  pure val LAST = 6
  pure val OTHERS = 2

  type Report = { n: int, at: int, final: bool }
  type State = {
    held: bool, limited: bool, now: int,
    // The newest report that the main thread has not read, or 0.
    unread: int, closed: bool,
    // The main thread has yet to hear of it.
    told: bool,
    // When the page gets it, or -1, and when the page last got one, or -1.
    due: int, last: int,
    // "running", "sleeping", "finished" or "stopped", and when a sleep ends.
    job: str, wake: int, made: int,
    // The newest report that the slot took.
    kept: int,
    // A step of the held clock has moved it and has yet to give this. 0 is nothing.
    stepping: bool, taken: int, timesOut: bool,
    page: List[Report], ended: bool, cancelled: bool,
    // The turn that is open, those that have ended, and how many other jobs answered.
    turn: List[int], turns: List[List[int]], others: int,
  }
  var state: State

  action start(held, limited) = state' = {
    held: held, limited: limited, now: 0, unread: 0, closed: false, told: false, due: -1, last: -1,
    job: "running", wake: 0, made: 0, kept: 0, stepping: false, taken: 0, timesOut: false,
    page: List(), ended: false, cancelled: false,
    turn: List(), turns: List(), others: 0,
  }
  action init = {
    nondet held = Set(false, true).oneOf()
    nondet limited = Set(false, true).oneOf()
    start(held, limited)
  }
  // The clock has moved, and what was due then has yet to come.
  def moving = state.stepping or state.timesOut

  // These come together. A turn that ends with the pass of the main queue stays open.
  pure def shared(s: State, answers: List[int], passes: bool): State =
    if (answers == List()) s
    else if (passes and not(s.limited)) { ...s, turn: s.turn.concat(answers) }
    else { ...s, turn: List(), turns: s.turns.append(s.turn.concat(answers)) }
  // The pass ends with its last job, and before a timer fires.
  pure def passed(s: State): State =
    if (s.turn == List()) s else { ...s, turn: List(), turns: s.turns.append(s.turn) }
  action passEnds = all { state.turn != List(), state' = passed(state) }
  action other = all {
    not(moving), state.others < OTHERS,
    state' = { ...shared(state, List(3), true), others: state.others + 1 },
  }

  // The job, on its worker. It goes on after a cancel, and nothing comes of that.
  action report = all {
    state.job == "running", state.made < LAST,
    val n = state.made + 1
    state' = if (state.closed) { ...state, made: n }
      else { ...state, made: n, kept: n, unread: n, told: state.told or state.unread == 0 },
  }
  action sleep = all {
    state.job == "running",
    state' = { ...state, job: "sleeping", wake: state.now + EVERY },
  }
  action finish = all { state.job == "running", state' = { ...state, job: "finished" } }

  // The main actor hears of a report. The next one is due an interval after the last.
  action hear = all {
    not(moving), state.told,
    state' = {
      ...state, told: false,
      due: if (state.unread == 0 or state.ended or state.due >= 0) state.due
        else if (state.last >= 0 and state.last + EVERY > state.now) state.last + EVERY
        else state.now + EVERY,
    },
  }

  pure def given(s: State, n: int, final: bool): State =
    if (n == 0) s else { ...s, page: s.page.append({ n: n, at: s.now, final: final }) }
  // The end of the request brings what is unread, and closes the slot in one step.
  pure def over(s: State, passes: bool): State = {
    ...shared(given(s, s.unread, true), if (s.unread > 0) List(1, 2) else List(2), passes),
    unread: 0, closed: true, due: -1, ended: true,
  }

  // The answer. A spec can hold it, so it comes at any time after the job's end.
  action end = all {
    not(moving), not(state.ended), state.job == "finished",
    state' = over(state, true),
  }
  action cancel = all {
    not(state.stepping), not(state.ended),
    state' = { ...state, unread: 0, closed: true, due: -1, ended: true, cancelled: true },
  }

  // The Mac's own clock, with the timer of the reports and that of the job's time.
  pure def woken(s: State): State =
    if (s.job == "sleeping" and s.wake <= s.now) { ...s, job: "running" } else s
  action pass = all {
    not(state.held), state.now < DEADLINE + EVERY,
    state' = woken({ ...state, now: state.now + 1 }),
  }
  action fire = all {
    not(state.held), state.turn == List(), state.due >= 0, state.now >= state.due,
    state' = { ...shared(given(state, state.unread, false), List(1), false), unread: 0, due: -1, last: state.now },
  }
  action timeOut = all {
    not(state.held), state.turn == List(), not(state.ended), state.now >= DEADLINE, state.job != "finished",
    state' = { ...over(state, false), job: "stopped" },
  }

  // A step of the held clock waits until the job rests and the main actor has heard
  // of all that it did.
  action advance(by) = all {
    state.held, not(moving), state.turn == List(), state.job != "running", not(state.told),
    state.now < DEADLINE + EVERY,
    val now = state.now + by
    val timesOut = not(state.ended) and state.job != "finished" and now >= DEADLINE
    val takes = (state.due >= 0 and state.due <= now) or timesOut
    state' = woken({
      ...state, now: now, stepping: true, timesOut: timesOut,
      taken: if (takes) state.unread else 0,
      unread: if (takes) 0 else state.unread,
      due: if (takes) -1 else state.due,
      closed: state.closed or timesOut,
    }),
  }
  action give = all {
    state.stepping,
    state' = {
      ...shared(given(state, state.taken, state.timesOut), if (state.taken > 0) List(1) else List(), false),
      taken: 0, stepping: false,
      last: if (state.taken > 0 and not(state.timesOut)) state.now else state.last,
    },
  }
  // The page has the last report, and may have cancelled the request since.
  action expire = all {
    not(state.stepping), state.timesOut,
    state' = {
      ...if (state.ended) state else over(state, false), timesOut: false, job: "stopped",
    },
  }

  // An end is rare, so that a random run has many steps before it.
  action step = any {
    report, sleep, hear, pass, fire, give, expire, end, passEnds,
    nondet by = 1.to(6).oneOf()
    advance(by),
    nondet chance = 1.to(8).oneOf()
    all { chance == 1, any { finish, cancel, other } },
    timeOut,
  }

  val invInOrder = state.page.indices().forall(i => i == 0 or state.page[i - 1].n < state.page[i].n)
  val invApart = state.page.indices().forall(i =>
    i == 0 or state.page[i].final or state.page[i].at - state.page[i - 1].at >= EVERY)
  // The page has the last report by the time that it has the answer.
  val invLastArrives = (state.ended and not(state.cancelled) and state.kept > 0) implies
    (state.page.length() > 0 and state.page[state.page.length() - 1].n == state.kept)
  // Whoever has to act next has been told, and no timer runs for nothing.
  val invNoneStuck = state.unread > 0 implies (state.told or state.due >= 0)
  val invNoIdleTimer = state.due >= 0 implies state.unread > 0
  val invNothingAfterEnd = state.ended implies
    (state.closed and state.unread == 0 and state.due == -1)
  // Every step of the held clock gives at most one, so their number follows the steps.
  val invOneAStep = state.held implies state.page.indices().forall(i =>
    i == 0 or state.page[i].final or state.page[i - 1].at < state.page[i].at)
  // Whatever comes in the same pass, a spec sees each request's answer in a turn that
  // has at most the last report beside it.
  val invAnswersApart = state.limited implies and {
    state.turn == List(),
    state.turns.indices().forall(i =>
      Set(List(1), List(2), List(1, 2), List(3)).contains(state.turns[i])),
  }
  // Every report and answer has a turn, and no turn is empty.
  val invEachHasATurn = and {
    state.turns.indices().forall(i => state.turns[i] != List()),
    state.turns.append(state.turn).foldl(0, (n, t) => n + t.length()) == state.page.length()
      + state.others + (if (state.ended and not(state.cancelled)) 1 else 0),
  }
  val allInvariants = and {
    invInOrder, invApart, invLastArrives, invNoneStuck, invNoIdleTimer, invNothingAfterEnd,
    invOneAStep, invAnswersApart, invEachHasATurn,
  }

  pure def seen(s: State): List[int] = s.page.foldl(List(), (ns, r) => ns.append(r.n))

  run manyReportsGiveTheNewestTest = start(false, true)
    .then(report).then(hear).then(report).then(report)
    .then(4.reps(_ => pass)).then(fire)
    .expect(seen(state) == List(3) and allInvariants)

  // The main thread gives one late, so the next is not due before a whole interval.
  run lateReportDelaysTheNextTest = start(false, true)
    .then(report).then(hear).then(7.reps(_ => pass)).then(fire)
    .then(report).then(hear)
    .expect(state.due == 7 + EVERY and allInvariants)

  run lastComesBeforeTheAnswerTest = start(false, true)
    .then(report).then(hear).then(4.reps(_ => pass)).then(fire)
    .then(report).then(finish).then(end).then(hear)
    .expect(seen(state) == List(1, 2) and state.ended and state.due == -1 and allInvariants)

  run cancelDropsTheUnreadTest = start(false, true)
    .then(report).then(hear).then(cancel).then(report)
    .expect(seen(state) == List() and not(state.told) and allInvariants)

  // The job wakes in the step and reports again, before the page has the first or after.
  run wokenJobCannotReplaceTest = start(true, true)
    .then(report).then(hear).then(sleep).then(advance(4)).then(report).then(give)
    .expect(seen(state) == List(1) and allInvariants)
    .then(hear).then(sleep).then(advance(4)).then(give)
    .expect(seen(state) == List(1, 2) and allInvariants)

  // It wakes and its time is over in the same step.
  run wokenJobTimesOutTest = start(true, true)
    .then(sleep).then(advance(4)).then(give).then(sleep).then(advance(4)).then(give)
    .then(report).then(hear).then(sleep).then(advance(6)).then(report).then(give).then(expire)
    .expect(seen(state) == List(1) and state.ended and state.kept == 1 and allInvariants)

  // The answer is held, and the report of a job that has ended is still given.
  run heldAnswerKeepsItsReportTest = start(true, true)
    .then(report).then(finish).then(hear).then(advance(4)).then(give)
    .expect(seen(state) == List(1) and not(state.ended) and allInvariants)
    .then(end)
    .expect(seen(state) == List(1) and state.ended and allInvariants)

  // Many intervals in one step give one report.
  run longStepGivesOneTest = start(true, true)
    .then(report).then(finish).then(hear).then(advance(6)).then(give)
    .expect(state.page.length() == 1 and allInvariants)

  // A timer of the page cancels the request that has its last report.
  run cancelBeforeTheTimeoutTest = start(true, true)
    .then(report).then(hear).then(sleep).then(advance(6)).then(give).then(sleep).then(advance(6)).then(give)
    .then(report).then(hear).then(sleep).then(advance(4)).then(give).then(cancel).then(expire)
    .expect(seen(state) == List(1, 2) and state.turns == List(List(1), List(1)) and allInvariants)

  // The answers of two jobs come in one pass, each with its report in a spec.
  run answersOfAPassInASpecTest = start(false, true)
    .then(report).then(finish).then(end).then(other).then(other)
    .expect(state.turns == List(List(1, 2), List(3), List(3)) and allInvariants)
  run answersOfAPassInAnAppTest = start(false, false)
    .then(other).then(report).then(finish).then(end).then(other).then(passEnds)
    .expect(state.turns == List(List(3, 1, 2, 3)) and allInvariants)
}
