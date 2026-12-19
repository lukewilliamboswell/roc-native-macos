// Host turns and the Foundation-only queue in host/core/TurnQueue.swift.
module turn_queue {
  type Event = (int, int, List[int])
  type Reply = Run | Queued | Deferred | Dropped | Drained(Event) | Empty | Done
  type Phase = Idle | Starting | Applying | Draining | DirectStarting | DirectApplying

  // Phase follows the host's call sequence. Arrivals and acknowledgements
  // track the expected order independently from the queue.
  var state: {
    applying: bool, queued: List[Event], retired: bool, reply: Reply,
    phase: Phase, arrivals: List[Event], acknowledgements: int, directCompleted: bool
  }

  pure val ack = (4294967295, 0, List(254))
  pure val first = (1, 1, List(10))
  pure val second = (1, 2, List(20))
  pure val third = (2, 0, List())
  pure val ordinary = Set(first, second, third)

  action init = state' = {
    applying: false, queued: List(), retired: false, reply: Done,
    phase: Idle, arrivals: List(), acknowledgements: 0, directCompleted: false
  }

  action send(event) = all {
    state.retired or state.applying or state.phase == Idle,
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (state.applying) {
        ...state, reply: Queued, queued: state.queued.append(event),
        arrivals: state.arrivals.append(event)
      }
      else { ...state, reply: Run, phase: Starting, directCompleted: false },
  }

  action sendDirect = all {
    state.retired or state.applying or state.phase == Idle,
    state' = if (state.retired) { ...state, reply: Dropped }
      else if (state.applying) { ...state, reply: Deferred }
      else { ...state, reply: Run, phase: DirectStarting, directCompleted: false },
  }

  action beginApply = all {
    not(state.retired),
    state.phase == Starting or state.phase == DirectStarting,
    state' = { ...state, reply: Done, applying: true,
      phase: if (state.phase == Starting) Applying else DirectApplying },
  }

  action endApply = all {
    state.applying,
    state' = { ...state, reply: Done, applying: false,
      phase: if (state.phase == Applying and not(state.retired)) Draining else Idle,
      directCompleted: state.phase == DirectApplying and not(state.retired) },
  }

  action acknowledge = all {
    state.phase == Draining or state.directCompleted or state.retired,
    state' = if (state.retired) { ...state, reply: Done } else {
      ...state, reply: Done, queued: List(ack).concat(state.queued),
      acknowledgements: state.acknowledgements + 1
    },
  }

  // The host drains after send. After a direct turn it leaves the queue
  // for a subsequent turn driven by send.
  action drain = all {
    state.retired or state.phase == Draining,
    state' = if (state.retired or state.queued.length() == 0) {
      ...state, reply: Empty, phase: if (state.applying) state.phase else Idle
    } else {
      ...state, reply: Drained(state.queued[0]), queued: state.queued.tail(),
      phase: Starting, arrivals: if (state.acknowledgements == 0) state.arrivals.tail() else state.arrivals,
      acknowledgements: if (state.acknowledgements > 0) state.acknowledgements - 1 else 0
    },
  }

  action retire = state' = {
    ...state, reply: Done, retired: true, queued: List(), arrivals: List(),
    acknowledgements: 0, directCompleted: false, phase: if (state.applying) state.phase else Idle
  }

  action step = any {
    nondet event = ordinary.oneOf()
    send(event),
    sendDirect,
    beginApply,
    endApply,
    acknowledge,
    drain,
    retire,
  }

  val invOneTurnAtATime = and {
    state.applying == (state.phase == Applying or state.phase == DirectApplying),
    state.applying implies state.reply != Run,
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
  val invQueueEmptyWhenIdle =
    (state.phase == Idle and not(state.directCompleted)) implies state.queued.length() == 0
  val allInvariants = and {
    invOneTurnAtATime, invQueuedInArrivalOrder, invAcknowledgeFirst,
    invNoTurnAfterRetire, invQueueEmptyWhenIdle,
  }

  run oneTurnAtATimeTest = init
    .then(send(first)).then(beginApply).then(sendDirect)
    .expect(state.reply == Deferred and invOneTurnAtATime)
    .then(endApply).then(drain)
    .expect(state.reply == Empty and invQueueEmptyWhenIdle)

  run queuedInArrivalOrderTest = init
    .then(send(first)).then(beginApply).then(send(second)).then(send(third)).then(endApply)
    .then(drain).expect(state.reply == Drained(second))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(third))
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Empty and invQueueEmptyWhenIdle)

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

  run strandedAfterMountTest = init
    .then(sendDirect).then(beginApply).then(endApply).then(acknowledge)
    .expect(state.phase == Idle and state.directCompleted and state.queued == List(ack))
    .then(send(first)).expect(state.reply == Run)
    .then(beginApply).then(endApply)
    .then(drain).expect(state.reply == Drained(ack))
}
