// Registry and sample queue ownership in host/observe/ObserveSampler.swift.
module observe_threads_rules {
  const THREADS: Set[int]
  const CAPACITY: int
  type Sample = { at: int, threads: Set[int] }
  type State = {
    live: Set[int], exits: int -> int, exitQueue: Set[int], persistedExits: Set[int],
    clock: int, inFlight: List[Sample],
    queued: List[Sample], written: List[Sample], seen: List[Sample],
    dropped: int, cancelled: int, stopped: bool
  }
  var state: State

  action init = state' = {
    live: Set(), exits: Map(), exitQueue: Set(), persistedExits: Set(),
    clock: 0, inFlight: List(), queued: List(),
    written: List(), seen: List(), dropped: 0, cancelled: 0, stopped: false
  }

  action registerThread(thread) = all {
    not(state.stopped), not(thread.in(state.live)), not(thread.in(state.exits.keys())),
    state' = { ...state, live: state.live.union(Set(thread)), clock: state.clock + 1 },
  }

  action threadExit(thread) = all {
    thread.in(state.live),
    state' = { ...state, live: state.live.exclude(Set(thread)), clock: state.clock + 1,
               exits: state.exits.put(thread, state.clock + 1),
               exitQueue: if (state.stopped) state.exitQueue else state.exitQueue.union(Set(thread)) },
  }

  // All reads run under the registry lock. Enqueue may happen after exit.
  action sample = all {
    not(state.stopped), state.inFlight.length() == 0,
    val current = { at: state.clock + 1, threads: state.live }
    state' = { ...state, clock: current.at, inFlight: List(current), seen: state.seen.append(current) },
  }

  action queueSample = all {
    not(state.stopped), state.inFlight.length() == 1,
    state' = if (state.queued.length() == CAPACITY) {
      ...state, inFlight: List(), dropped: state.dropped + 1
    } else {
      ...state, inFlight: List(), queued: state.queued.concat(state.inFlight)
    },
  }

  action writeSamples = all {
    state.queued.length() > 0 or state.exitQueue.size() > 0,
    state' = { ...state, written: state.written.concat(state.queued), queued: List(),
               persistedExits: state.persistedExits.union(state.exitQueue), exitQueue: Set() },
  }

  action stop = all {
    not(state.stopped),
    state' = { ...state, stopped: true, cancelled: state.inFlight.length(), inFlight: List() },
  }

  action done = all {
    state.stopped,
    state' = state,
  }

  action step = any {
    nondet thread = THREADS.oneOf()
    registerThread(thread),
    nondet thread = THREADS.oneOf()
    threadExit(thread),
    sample,
    queueSample,
    writeSamples,
    all { state.seen.length() >= 2, stop },
    done,
  }

  val rows = state.written.concat(state.queued).concat(state.inFlight)
  val allInvariants = and {
    state.live.intersect(state.exits.keys()) == Set(),
    state.exitQueue.intersect(state.persistedExits) == Set(),
    state.exitQueue.union(state.persistedExits).subseteq(state.exits.keys()),
    state.inFlight.length() <= 1,
    state.queued.length() <= CAPACITY,
    state.seen.length() == rows.length() + state.dropped + state.cancelled,
    state.seen.indices().forall(i =>
      state.seen[i].threads.intersect(state.exits.keys()).forall(thread =>
        state.seen[i].at < state.exits.get(thread))),
    rows.indices().forall(i => if (i == 0) true else rows[i - 1].at < rows[i].at),
    state.stopped implies state.inFlight.length() == 0,
  }
}

module observe_threads {
  import observe_threads_rules(THREADS = Set(1, 2, 3), CAPACITY = 2).*

  run workerExitsDuringSampleTest = init.then(registerThread(1)).then(sample)
    .then(threadExit(1)).then(queueSample).then(sample).then(queueSample)
    .then(writeSamples).then(stop)
    .expect(state.written == List({ at: 2, threads: Set(1) }, { at: 4, threads: Set() })
      and state.exits.get(1) == 3 and state.persistedExits == Set(1) and allInvariants)

  run stopWithSampleInFlightTest = init.then(sample).then(stop)
    .expect(state.cancelled == 1 and state.written.length() == 0 and allInvariants)

  run fullSampleQueueDropsTest = init.then(sample).then(queueSample).then(sample).then(queueSample)
    .then(sample).then(queueSample).then(writeSamples).then(stop)
    .expect(state.written.length() == 2 and state.dropped == 1 and allInvariants)
}
