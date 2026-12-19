// A spec runs on the main actor. An answer may synchronously issue or
// cancel another effect before the next answer in this step.
module held_effects {
  type Effect = { id: int, kind: str, issuedAt: int, ms: int, state: str, answers: int }
  type State = { clock: int, effects: List[Effect], live: str, delivered: List[int],
    advancing: bool, initialCount: int }

  var state: State

  action start(mode) = state' = {
    clock: 0, effects: List(), live: mode, delivered: List(),
    advancing: false, initialCount: 0,
  }

  action init = {
    nondet mode = Set("None", "All", "HttpOnly", "TimeOnly").oneOf()
    start(mode)
  }

  pure def goesLive(mode: str, kind: str): bool =
    mode == "All" or (mode == "HttpOnly" and kind == "http") or
    (mode == "TimeOnly" and kind != "http")

  pure def holdAt(s: State, kind: str, ms: int): State =
    if (goesLive(s.live, kind) and kind != "http") s
    else { ...s, effects: s.effects.append({
      id: s.effects.length() + 1, kind: kind, issuedAt: s.clock, ms: ms,
      state: if (goesLive(s.live, kind)) "live" else "pending", answers: 0,
    }) }

  pure def cancelAt(s: State, id: int): State =
    if (id > 0 and id <= s.effects.length() and s.effects[id - 1].state == "pending")
      { ...s, effects: s.effects.replaceAt(id - 1, { ...s.effects[id - 1], state: "cancelled" }) }
    else s

  pure def answer(s: State, i: int): State = {
    val e = s.effects[i]
    val after = if (e.kind == "interval") "pending" else "answered"
    { ...s, delivered: s.delivered.append(e.id),
      effects: s.effects.replaceAt(i, { ...e, state: after, answers: e.answers + 1 }) }
  }

  pure def begin(s: State, advancing: bool): State =
    { ...s, advancing: advancing, delivered: List(), initialCount: s.effects.length() }

  pure def due(e: Effect, now: int): bool =
    e.state == "pending" and e.issuedAt + e.ms <= now and
      (e.kind == "timer" or (e.kind == "http" and e.ms > 0))

  action hold(kind, delay) = state' = holdAt(begin(state, false), kind, delay)

  action cancelHeld(id) = state' = cancelAt(begin(state, false), id)

  action advanceTime(delta, issue, cancel) = {
    val after = { ...begin(state, true), clock: state.clock + delta }
    val snapshot = 0.range(state.effects.length()).foldl(
      List(), (ready, i) => if (due(state.effects[i], after.clock)) ready.append(i) else ready
    )
    state' = snapshot.foldl(after, (s, i) =>
      if (s.effects[i].state != "pending") s
      else {
        val answered = answer(s, i)
        if (s.delivered.length() == 0) {
          val afterIssue = if (issue) holdAt(answered, "timer", 0) else answered
          cancelAt(afterIssue, cancel)
        } else answered
      }
    )
  }

  action fireTimer(period) = {
    val after = begin(state, false)
    state' = 0.range(state.effects.length()).foldl(after, (s, i) => {
      val e = state.effects[i]
      if (s.delivered.length() == 0 and e.kind == "timer" and e.ms == period and e.state == "pending")
        answer(s, i)
      else s
    })
  }

  action tickInterval(period) = state' = 0.range(state.effects.length()).foldl(
    begin(state, false), (s, i) => {
      val e = state.effects[i]
      if (e.kind == "interval" and e.ms == period and e.state == "pending") answer(s, i)
      else s
    }
  )

  // A replay supplies a staged answer for HTTP before using runEffect.
  action runEffect(number) = {
    val after = begin(state, false)
    val e = state.effects[number - 1]
    state' = if (e.kind != "interval" and e.state == "pending") answer(after, number - 1) else after
  }

  action step = any {
    nondet kind = Set("http", "timer", "interval").oneOf()
    nondet delay = Set(0, 1, 2, 5).oneOf()
    all { kind != "interval" or delay > 0, hold(kind, delay) },
    nondet id = 1.to(state.effects.length() + 1).oneOf()
    cancelHeld(id),
    nondet delta = Set(0, 1, 2, 5).oneOf()
    nondet issue = Bool.oneOf()
    nondet cancel = 0.to(state.effects.length()).oneOf()
    advanceTime(delta, issue, cancel),
    nondet period = Set(0, 1, 2, 5).oneOf()
    fireTimer(period),
    nondet interval = Set(1, 2, 5).oneOf()
    tickInterval(interval),
    nondet number = 1.to(state.effects.length()).oneOf()
    runEffect(number),
  }

  val invFiresInIssueOrder = state.delivered.indices().forall(i =>
    i == 0 or state.delivered[i - 1] < state.delivered[i])
  val invNeverFiresEarly = state.advancing implies state.delivered.indices().forall(i => {
    val e = state.effects[state.delivered[i] - 1]
    e.issuedAt + e.ms <= state.clock and
      (e.kind == "timer" or (e.kind == "http" and e.ms > 0))
  })
  val invIssuedDuringDeliveryWaits =
    state.advancing implies state.delivered.indices().forall(i => state.delivered[i] <= state.initialCount)
  val invLiveKindNeverHeld =
    state.effects.indices().forall(i => {
      val e = state.effects[i]
      goesLive(state.live, e.kind) implies (e.kind == "http" and e.state == "live" and e.answers == 0)
    })
  val invOneAnswerPerEffect =
    state.effects.indices().forall(i => state.effects[i].kind == "interval" or state.effects[i].answers <= 1)

  val allInvariants = and {
    invFiresInIssueOrder, invNeverFiresEarly, invIssuedDuringDeliveryWaits,
    invLiveKindNeverHeld, invOneAnswerPerEffect,
  }

  run liveHttpReservesNumberTest = start("HttpOnly")
    .then(hold("http", 2)).then(hold("timer", 2)).then(advanceTime(2, false, 0))
    .expect(state.delivered == List(2) and state.effects[0].state == "live" and allInvariants)

  run zeroMsTimerDuringAdvanceTest = start("None")
    .then(hold("timer", 1)).then(advanceTime(1, true, 0))
    .expect(state.delivered == List(1) and state.effects[1].state == "pending" and allInvariants)
    .then(advanceTime(0, false, 0))
    .expect(state.delivered == List(2) and allInvariants)

  run cancelLaterDueTimerTest = start("None")
    .then(hold("timer", 1)).then(hold("timer", 1)).then(advanceTime(1, false, 2))
    .expect(state.delivered == List(1) and state.effects[1].state == "cancelled" and allInvariants)

  run timeoutAndTimerSameInstantTest = start("None")
    .then(hold("http", 2)).then(hold("timer", 2)).then(advanceTime(2, false, 0))
    .expect(state.delivered == List(1, 2) and allInvariants)
}
