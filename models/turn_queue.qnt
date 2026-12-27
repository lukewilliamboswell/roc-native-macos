// Host turns and the Foundation-only queue in host/core/TurnQueue.swift.
module turn_queue {
  type Event = (int, int, List[int])
  type Reply = Run | Queued | Deferred | Dropped | Drained(Event) | Empty | Done
  type Phase = Idle | Starting | Applying | Draining | Stepping

  // Phase follows the host's call sequence. Arrivals and acknowledgements
  // track the expected order independently from the queue. Woken means that
  // the host has posted a drain which has not run yet. A step is something
  // that the host does in the order of the input, such as closing an alert. It
  // is no turn, and it can start turns, which come before the events behind it.
  // Collecting means that answers of services share a turn, which has not ended.
  // The host can return to its loop's pass meanwhile, and the end of that pass
  // settles it.
  // `waits` has the gestures whose rows have not loaded. Each holds its window:
  // what came later for that window stays behind it, and all else passes.
  // `giving` means that AppKit has a key which waited. The last `behind` events
  // of the queue came after that key, and stay there until it has done.
  // `given` has the answers that the turn gave to its own requests. They come right
  // after it, before all that waits and can run.
  // A step puts its events at `place`, and has put `placed` there.
  var state: {
    applying: bool, collecting: bool, performing: bool, queued: List[Event], retired: bool, reply: Reply,
    phase: Phase, arrivals: List[Event], acknowledgements: int, woken: bool,
    given: List[Event], waits: Set[Event], giving: bool, behind: List[Event], place: int, placed: int, overtook: bool
  }

  pure val ack = (4294967295, 0, List(254))
  pure val first = (1, 1, List(10))
  pure val second = (1, 2, List(20))
  pure val third = (2, 0, List())
  pure val followUp = (4294967295, 1, List())
  pure val ordinary = Set(first, second, third)
  // Answers of two requests.
  pure val answerA = (4294967295, 7, List(32))
  pure val answerB = (4294967295, 8, List(32))
  pure val answers = Set(answerA, answerB)
  // Steps in the first window and in the second.
  pure val gestureA = (4294967295, 2, List())
  pure val gestureB = (4294967295, 3, List())
  pure val gestures = Set(gestureA, gestureB)
  pure val key = (4294967295, 4, List())

  // No window means that no gesture holds it.
  pure def windowOf(event: Event): int =
    if (event._1 == 1 or event == gestureA or event == key) 1
    else if (event._1 == 2 or event == gestureB) 2 else 0
  pure def holdsIn(events: List[Event], waits: Set[Event], end: int, window: int): bool =
    window != 0 and 0.to(end - 1).exists(i => events[i].in(waits) and windowOf(events[i]) == window)
  pure def comesBefore(events: List[Event], end: int, event: Event): bool =
    windowOf(event) != 0 and 0.to(end - 1).exists(i => windowOf(events[i]) == windowOf(event))
  pure def insertAt(events: List[Event], place: int, event: Event): List[Event] =
    events.slice(0, place).append(event).concat(events.slice(place, events.length()))
  pure def removeAt(events: List[Event], place: int): List[Event] =
    events.slice(0, place).concat(events.slice(place + 1, events.length()))

  action init = state' = {
    applying: false, collecting: false, performing: false, queued: List(), retired: false, reply: Done,
    phase: Idle, arrivals: List(), acknowledgements: 0, woken: false,
    given: List(), waits: Set(), giving: false, behind: List(), place: 0, placed: 0, overtook: false
  }

  // The events that came before the key which runs now, or that it sent.
  def ahead = state.queued.length() - state.behind.length()
  // The first that no gesture holds.
  def runnable = 0.range(ahead).foldl(ahead, (found, i) =>
    if (found < ahead or state.queued[i].in(state.waits)
      or holdsIn(state.queued, state.waits, i, windowOf(state.queued[i]))) found else i)
  def keyWaits = state.giving and runnable < ahead and state.queued[runnable] == key
  // The end of what is older than an event that comes now.
  def older = if (state.performing) state.place + state.placed else ahead
  def mustWait(window) = or {
    state.applying,
    holdsIn(state.queued, state.waits, older, window),
    if (state.performing) state.placed > 0 else runnable < ahead,
  }
  def added(place, event) = {
    ...state, queued: state.queued.insertAt(place, event),
    arrivals: state.arrivals.insertAt(place - state.acknowledgements, event),
    waits: if (event.in(gestures)) state.waits.union(Set(event)) else state.waits
  }
  def startsStep = gestures.union(Set(key)).exists(event => state.reply == Drained(event))
  def startsAnswer = answers.exists(event => state.reply == Drained(event))

  // An event can arrive at any time: from a run loop inside a turn, or from
  // the layout between two turns. The host drains at once unless it applies.
  // It first settles what answers share.
  action send(event) = all {
    state.phase != Starting, not(state.collecting),
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (mustWait(windowOf(event))) {
        ...added(if (state.applying) ahead else older, event), reply: Queued,
        placed: if (state.performing and not(state.applying)) state.placed + 1 else state.placed,
        phase: if (state.phase == Idle) Draining else state.phase
      }
      else { ...state, reply: Run, phase: Starting, overtook: comesBefore(state.queued, older, event) },
  }

  // An event whose callback AppKit has to leave before the turn runs.
  action enqueue(event) = all {
    not(state.retired), state.phase != Starting,
    not(event.in(gestures) and state.queued.indices().exists(i => state.queued[i] == event)),
    // A press inside a key ends that one first.
    event == key implies not(state.giving) and not(state.performing),
    state' = { ...added(ahead, event), reply: Done, woken: true },
  }

  // What a step asks for comes where the step was.
  action place(event) = all {
    state.phase == Stepping, not(state.retired),
    not(event.in(gestures) and state.queued.indices().exists(i => state.queued[i] == event)),
    state' = { ...added(older, event), reply: Done, placed: state.placed + 1 },
  }

  // The row has come, or no request loads it any more. The host posts a drain.
  action release(gesture) = all {
    gesture.in(state.waits), not(state.performing), state.phase != Starting,
    state' = { ...state, reply: Done, waits: state.waits.exclude(Set(gesture)), woken: true },
  }

  // AppKit gets the key as if the person pressed it now.
  action beginKey = all {
    not(state.retired), state.phase == Starting, state.reply == Drained(key),
    state' = { ...state, reply: Done, giving: true, phase: Draining,
      behind: state.queued.slice(state.place, state.queued.length()) },
  }

  // It has run all that the key asked for, or a run loop inside the key reports
  // another press.
  action endKey = all {
    state.giving, state.phase == Idle or state.phase == Draining, not(state.collecting),
    state' = { ...state, reply: Done, giving: false, behind: List(), phase: Draining },
  }

  // The host drains older events, then asks again.
  action sendDirect = all {
    state.phase != Starting, not(state.collecting),
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (mustWait(0)) {
        ...state, reply: Deferred, phase: if (state.phase == Idle) Draining else state.phase
      }
      else { ...state, reply: Run, phase: Starting },
  }

  // An answer joins those before it. Its handler runs, and nothing is drawn.
  action collect = all {
    not(state.retired), state.phase == Starting, startsAnswer,
    state' = { ...state, reply: Done, collecting: true, phase: Draining },
  }

  // The turn that the answers share ends. Its one batch is applied next.
  action settle = all {
    state.collecting, state.phase == Idle or state.phase == Draining,
    state' = { ...state, reply: Done, collecting: false, phase: if (state.retired) Idle else Starting },
  }

  action beginApply = all {
    not(state.retired), state.phase == Starting, not(startsAnswer), not(startsStep),
    state' = { ...state, reply: Done, applying: true, phase: Applying },
  }

  // The turn asked for something that is already done.
  action answerNext(event) = all {
    state.applying, not(state.retired), state.acknowledgements == 0,
    state' = { ...state, reply: Done, given: state.given.append(event) },
  }

  def putGiven(place) = {
    ...state,
    queued: state.queued.slice(0, place).concat(state.given).concat(state.queued.slice(place, state.queued.length())),
    arrivals: state.arrivals.slice(0, place).concat(state.given).concat(state.arrivals.slice(place, state.arrivals.length())),
    placed: if (state.performing) state.placed + state.given.length() else state.placed,
  }

  action endApply = all {
    state.applying,
    state' = { ...(if (state.given == List()) state else putGiven(if (state.performing) state.place else runnable)),
      reply: Done, applying: false, given: List(),
      phase: if (state.performing) Stepping else if (state.retired) Idle else Draining },
  }

  action beginStep = all {
    not(state.retired), state.phase == Starting, or { state.reply == Drained(followUp), gestures.exists(event => state.reply == Drained(event)) },
    state' = { ...state, reply: Done, performing: true, placed: 0, phase: Stepping },
  }

  action endStep = all {
    state.phase == Stepping,
    state' = { ...state, reply: Done, performing: false,
      phase: if (state.retired) Idle else Draining },
  }

  action acknowledge = all {
    state.phase == Draining or state.retired, state.waits == Set(),
    state' = if (state.retired) { ...state, reply: Done } else {
      ...state, reply: Done, queued: List(ack).concat(state.queued),
      acknowledgements: state.acknowledgements + 1
    },
  }

  // The host drains after every turn, when a posted drain runs, and before it
  // handles another press. During a turn nothing runs. While answers share a
  // turn, only another answer may follow.
  action drain = all {
    state.phase != Starting,
    state.collecting implies state.retired or runnable == ahead or keyWaits or state.queued[runnable].in(answers),
    state' = if (state.applying or state.performing) { ...state, reply: Empty }
      else if (state.retired or runnable == ahead or keyWaits) {
        ...state, reply: Empty, phase: Idle, woken: false
      } else {
        ...state, reply: Drained(state.queued[runnable]), queued: state.queued.removeAt(runnable), place: runnable,
        overtook: comesBefore(state.queued, runnable, state.queued[runnable]),
        phase: Starting, arrivals: if (state.acknowledgements == 0) state.arrivals.removeAt(runnable) else state.arrivals,
        acknowledgements: if (state.acknowledgements > 0) state.acknowledgements - 1 else 0
      },
  }

  def others(events: List[Event], node: int): List[Event] =
    events.foldl(List(), (kept, event) => if (event._1 == node) kept else kept.append(event))

  // A batch removed the node, whose id another node can now have.
  action forget(node) = all {
    state.applying,
    state' = { ...state, reply: Done, queued: others(state.queued, node),
      arrivals: others(state.arrivals, node), behind: others(state.behind, node),
      place: others(state.queued.slice(0, state.place), node).length(),
      placed: others(state.queued.slice(state.place, state.place + state.placed), node).length() },
  }

  action retire = state' = {
    ...state, reply: Done, retired: true, queued: List(), arrivals: List(),
    acknowledgements: 0, woken: false, given: List(), waits: Set(), giving: false, behind: List(), place: 0, placed: 0,
    overtook: false, phase: if (state.applying or state.performing) state.phase else Idle
  }

  action step = any {
    nondet event = ordinary.oneOf()
    send(event),
    nondet event = ordinary.union(answers).union(Set(followUp)).oneOf()
    enqueue(event),
    nondet event = answers.oneOf()
    answerNext(event),
    nondet event = gestures.union(Set(key)).oneOf()
    enqueue(event),
    nondet event = ordinary.union(gestures).oneOf()
    place(event),
    nondet gesture = gestures.oneOf()
    release(gesture),
    beginKey,
    endKey,
    collect,
    settle,
    sendDirect,
    beginApply,
    endApply,
    beginStep,
    endStep,
    acknowledge,
    drain,
    nondet node = Set(1, 2).oneOf()
    forget(node),
    retire,
  }

  val invOneTurnAtATime = and {
    state.applying == (state.phase == Applying),
    state.applying implies state.reply != Run,
  }
  // Nothing that could run waits when a turn starts, and what waits is for
  // another window.
  val invNothingOvertakes = and {
    not(state.overtook),
    state.reply == Run implies if (state.performing) state.placed == 0 else runnable == ahead,
  }
  // While AppKit has a key, what came after it stays as it was.
  val invKeyComesAlone = and {
    not(state.giving) implies state.behind == List(),
    state.queued.slice(ahead, state.queued.length()) == state.behind,
  }
  val invQueuedInArrivalOrder =
    state.queued.slice(state.acknowledgements, state.queued.length()) == state.arrivals
  val invAcknowledgeFirst =
    state.queued.slice(0, state.acknowledgements) ==
      0.range(state.acknowledgements).foldl(List(), (events, _) => events.append(ack))
  val invNoTurnAfterRetire =
    state.retired implies
      state.reply != Run and state.reply != Queued and state.reply != Deferred
        and state.queued.length() == 0
  // Only a gesture without its row keeps an event, and only of its window.
  val invQueuedWillRun =
    (state.phase == Idle and not(state.woken) and not(state.giving)) implies
      state.queued.indices().forall(i => state.queued[i].in(state.waits)
        or holdsIn(state.queued, state.waits, i, windowOf(state.queued[i])))
  // The engine stops the app when an event comes between two answers and the
  // end of the turn that they share.
  val invAnswersSettleFirst = state.collecting implies and {
    not(state.applying), state.reply != Run, state.reply != Deferred,
    state.phase == Starting implies startsAnswer,
  }
  val invGivenInTheTurn = not(state.applying) implies state.given == List()
  val allInvariants = and {
    invGivenInTheTurn,
    invOneTurnAtATime, invNothingOvertakes, invQueuedInArrivalOrder, invAcknowledgeFirst,
    invNoTurnAfterRetire, invQueuedWillRun, invAnswersSettleFirst, invKeyComesAlone,
  }

  run oneTurnAtATimeTest = init
    .then(send(first)).then(beginApply).then(sendDirect)
    .expect(state.reply == Deferred and invOneTurnAtATime)
    .then(endApply).then(drain)
    .expect(state.reply == Empty and invQueuedWillRun)

  run queuedInArrivalOrderTest = init
    .then(send(first)).then(beginApply).then(send(second)).then(send(third)).then(endApply)
    .then(drain).expect(state.reply == Drained(second))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(third))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Empty and invQueuedWillRun)

  run nothingOvertakesTest = init
    .then(enqueue(first)).expect(state.phase == Idle and state.woken)
    .then(send(second)).expect(state.reply == Queued)
    .then(sendDirect).expect(state.reply == Deferred)
    .then(drain).expect(state.reply == Drained(first))
    .then(beginApply).then(endApply)
    .then(send(third)).expect(state.reply == Queued)
    .then(drain).expect(state.reply == Drained(second))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(third))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Empty)
    .then(sendDirect).expect(state.reply == Run)

  // A menu, a drag or a modal panel can run its own loop inside a turn.
  run nestedLoopRunsNothingTest = init
    .then(send(first)).then(beginApply).then(send(second))
    .then(drain).expect(state.reply == Empty and state.applying and state.queued == List(second))
    .then(send(third)).expect(state.reply == Queued)
    .then(drain).expect(state.reply == Empty and state.queued == List(second, third))
    .then(endApply).then(drain).expect(state.reply == Drained(second))

  // What a step sends takes the place of the step, each turn at once.
  run stepKeepsItsPlaceTest = init
    .then(enqueue(followUp)).then(enqueue(third))
    .then(drain).expect(state.reply == Drained(followUp))
    .then(beginStep).then(send(first)).expect(state.reply == Run)
    .then(beginApply).then(send(second)).expect(state.reply == Queued)
    .then(endApply).then(drain).expect(state.reply == Empty and state.phase == Stepping)
    .then(send(first)).expect(state.reply == Run)
    .then(beginApply).then(endApply).then(endStep)
    .then(send(first)).expect(state.reply == Queued)
    .then(drain).expect(state.reply == Drained(third))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(second))

  // A click between answers has its turn after those before it and before those
  // after it.
  run clickDuringAnswersTest = init
    .then(enqueue(answerA)).then(drain).expect(state.reply == Drained(answerA)).then(collect)
    .then(enqueue(first)).then(enqueue(answerB)).then(settle).then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(first) and invAnswersSettleFirst)
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(answerB)).then(collect)
    .then(drain).expect(state.reply == Empty and state.collecting)
    .then(settle).then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Empty and invQueuedWillRun)

  // Command-X and then Command-Z, while the app was busy: the answer of the
  // copy removes the rows before Undo runs.
  run answersOfTheTurnComeFirstTest = init
    .then(enqueue(gestureB)).then(enqueue(third)).then(send(first)).then(beginApply)
    .then(send(second)).then(answerNext(answerA)).then(answerNext(answerB)).then(endApply)
    .expect(state.queued == List(gestureB, third, answerA, answerB, second) and invQueuedInArrivalOrder)
    .then(drain).expect(state.reply == Drained(answerA)).then(collect)
    .then(drain).expect(state.reply == Drained(answerB)).then(collect)
    .then(settle).then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(second))

  run answersShareATurnTest = init
    .then(enqueue(answerA)).then(enqueue(answerB))
    .then(drain).then(collect).then(drain).expect(state.reply == Drained(answerB)).then(collect)
    .then(settle).then(beginApply).then(endApply)
    .then(send(first)).expect(state.reply == Run)

  // The answer that brings the row passes the click which waits for it. A turn
  // that answers share neither moves the click nor lets a later one pass.
  run answersPassAGestureTest = init
    .then(enqueue(gestureA)).then(drain).expect(state.reply == Empty)
    .then(send(first)).expect(state.reply == Queued)
    .then(send(third)).expect(state.reply == Run).then(beginApply).then(endApply)
    .then(enqueue(answerA)).then(enqueue(answerB))
    .then(drain).expect(state.reply == Drained(answerA)).then(collect)
    .then(drain).expect(state.reply == Drained(answerB)).then(collect)
    .then(settle).then(beginApply).then(release(gestureA))
    .expect(state.queued == List(gestureA, first)).then(endApply)
    .then(drain).expect(state.reply == Drained(gestureA)).then(beginStep).then(endStep)
    .then(drain).expect(state.reply == Drained(first) and invNothingOvertakes)

  // Tab, then a letter: Tab moves the focus and hears what that starts, and
  // only then is the letter pressed.
  run keyActsAsIfPressedNowTest = init
    .then(enqueue(gestureA)).then(enqueue(key)).then(enqueue(key)).then(release(gestureA))
    .then(drain).then(beginStep).then(endStep)
    .then(drain).expect(state.reply == Drained(key)).then(beginKey)
    .then(send(first)).expect(state.reply == Run).then(beginApply).then(endApply)
    .then(enqueue(second)).then(send(first)).expect(state.reply == Queued)
    .then(drain).expect(state.reply == Drained(second)).then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(first)).then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Empty and state.queued == List(key)).then(endKey)
    .then(drain).expect(state.reply == Drained(key))

  run removedNodeForgottenTest = init
    .then(send(first)).then(beginApply).then(send(second)).then(send(third)).then(forget(1))
    .expect(state.queued == List(third) and invQueuedInArrivalOrder)
    .then(endApply).then(drain).expect(state.reply == Drained(third))

  run acknowledgeFirstTest = init
    .then(send(first)).then(beginApply).then(send(second)).then(endApply).then(acknowledge)
    .then(drain).expect(state.reply == Drained(ack))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(second))

  run noTurnAfterRetireTest = init
    .then(send(first)).then(beginApply).then(send(second)).then(retire)
    .then(send(third)).expect(state.reply == Dropped)
    .then(sendDirect).expect(state.reply == Dropped)
    .then(endApply).then(acknowledge).then(drain)
    .expect(state.reply == Empty and invNoTurnAfterRetire)

  run drainedAfterMountTest = init
    .then(sendDirect).then(beginApply).then(endApply).then(acknowledge)
    .expect(state.phase == Draining and state.queued == List(ack))
    .then(send(first)).expect(state.reply == Queued)
    .then(drain).expect(state.reply == Drained(ack))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(first))
}
