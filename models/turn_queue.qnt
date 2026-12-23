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
  var state: {
    applying: bool, performing: bool, queued: List[Event], retired: bool, reply: Reply,
    phase: Phase, arrivals: List[Event], acknowledgements: int, woken: bool
  }

  pure val ack = (4294967295, 0, List(254))
  pure val first = (1, 1, List(10))
  pure val second = (1, 2, List(20))
  pure val third = (2, 0, List())
  pure val followUp = (4294967295, 1, List())
  pure val ordinary = Set(first, second, third)

  action init = state' = {
    applying: false, performing: false, queued: List(), retired: false, reply: Done,
    phase: Idle, arrivals: List(), acknowledgements: 0, woken: false
  }

  def mustWait = state.applying or (not(state.performing) and state.queued.length() > 0)

  // An event can arrive at any time: from a run loop inside a turn, or from
  // the layout between two turns. The host drains at once unless it applies.
  action send(event) = all {
    state.phase != Starting,
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (mustWait) {
        ...state, reply: Queued, queued: state.queued.append(event),
        arrivals: state.arrivals.append(event),
        phase: if (state.phase == Idle) Draining else state.phase
      }
      else { ...state, reply: Run, phase: Starting },
  }

  // An event whose callback AppKit has to leave before the turn runs.
  action enqueue(event) = all {
    not(state.retired), state.phase != Starting,
    state' = { ...state, reply: Done, queued: state.queued.append(event),
      arrivals: state.arrivals.append(event), woken: true },
  }

  // The host drains older events, then asks again.
  action sendDirect = all {
    state.phase != Starting,
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (mustWait) {
        ...state, reply: Deferred, phase: if (state.phase == Idle) Draining else state.phase
      }
      else { ...state, reply: Run, phase: Starting },
  }

  action beginApply = all {
    not(state.retired), state.phase == Starting,
    state' = { ...state, reply: Done, applying: true, phase: Applying },
  }

  action endApply = all {
    state.applying,
    state' = { ...state, reply: Done, applying: false,
      phase: if (state.performing) Stepping else if (state.retired) Idle else Draining },
  }

  action beginStep = all {
    not(state.retired), state.phase == Starting, state.reply == Drained(followUp),
    state' = { ...state, reply: Done, performing: true, phase: Stepping },
  }

  action endStep = all {
    state.phase == Stepping,
    state' = { ...state, reply: Done, performing: false,
      phase: if (state.retired) Idle else Draining },
  }

  action acknowledge = all {
    state.phase == Draining or state.retired,
    state' = if (state.retired) { ...state, reply: Done } else {
      ...state, reply: Done, queued: List(ack).concat(state.queued),
      acknowledgements: state.acknowledgements + 1
    },
  }

  // The host drains after every turn, when a posted drain runs, and before it
  // handles another press. During a turn nothing runs.
  action drain = all {
    state.phase != Starting,
    state' = if (state.applying or state.performing) { ...state, reply: Empty }
      else if (state.retired or state.queued.length() == 0) {
        ...state, reply: Empty, phase: Idle, woken: false
      } else {
        ...state, reply: Drained(state.queued[0]), queued: state.queued.tail(),
        phase: Starting, arrivals: if (state.acknowledgements == 0) state.arrivals.tail() else state.arrivals,
        acknowledgements: if (state.acknowledgements > 0) state.acknowledgements - 1 else 0
      },
  }

  def others(events, node) =
    events.foldl(List(), (kept, event) => if (event._1 == node) kept else kept.append(event))

  // A batch removed the node, whose id another node can now have.
  action forget(node) = all {
    state.applying,
    state' = { ...state, reply: Done, queued: others(state.queued, node),
      arrivals: others(state.arrivals, node) },
  }

  action retire = state' = {
    ...state, reply: Done, retired: true, queued: List(), arrivals: List(),
    acknowledgements: 0, woken: false, phase: if (state.applying or state.performing) state.phase else Idle
  }

  action step = any {
    nondet event = ordinary.oneOf()
    send(event),
    nondet event = ordinary.union(Set(followUp)).oneOf()
    enqueue(event),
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
  val invNothingOvertakes = state.reply == Run implies (state.performing or state.queued.length() == 0)
  val invQueuedInArrivalOrder =
    state.queued.slice(state.acknowledgements, state.queued.length()) == state.arrivals
  val invAcknowledgeFirst =
    state.queued.slice(0, state.acknowledgements) ==
      0.range(state.acknowledgements).foldl(List(), (events, _) => events.append(ack))
  val invNoTurnAfterRetire =
    state.retired implies
      state.reply != Run and state.reply != Queued and state.reply != Deferred
        and state.queued.length() == 0
  val invQueuedWillRun =
    (state.phase == Idle and not(state.woken)) implies state.queued.length() == 0
  val allInvariants = and {
    invOneTurnAtATime, invNothingOvertakes, invQueuedInArrivalOrder, invAcknowledgeFirst,
    invNoTurnAfterRetire, invQueuedWillRun,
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
