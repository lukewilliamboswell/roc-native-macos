// ObserveRunLoop in host/observe/ObserveRunLoop.swift, replayed on the main
// actor without Core Foundation. One model time unit is 50 microseconds.
module run_loop_passes_rules {
  const EVENTS: int
  const DEPTH: int

  type Loop = { nested: bool, resumesOuterPass: bool, parent: int, entered: int, parentSuspended: int }
  type Pass = { start: int, end: int, owner: int, hostTime: int, recorded: bool }
  type Tick = { at: int, end: int, owner: int, parent: int, suspendedAtStart: int, suspended: int }
  type Input = {
    id: int, received: int, eventAt: int, turn: int, sync: int, painted: int, pending: bool, queued: bool,
    claimed: bool, deferrals: int,
  }
  type State = {
    now: int, stopped: bool, loops: List[Loop], openTicks: List[int], dispatches: List[int],
    start: int, owner: int, latestOwner: int, suspended: int, woke: bool, dispatched: bool, holdsTurn: bool,
    passes: List[Pass], ticks: List[Tick], inputs: List[Input],
  }
  var state: State

  action init = state' = {
    now: 0, stopped: false, loops: List(), openTicks: List(), dispatches: List(), start: -1, owner: 0, latestOwner: 0, suspended: 0,
    woke: false, dispatched: false, holdsTurn: false, passes: List(), ticks: List(), inputs: List(),
  }
  val ids = 1.to(EVENTS)
  val now = state.now + 1

  pure def open(s: State, at: int, woke: bool): State =
    { ...s, start: at, woke: woke, dispatched: false, holdsTurn: false }

  pure def close(s: State, at: int, waiting: bool, stopping: bool): State = {
    val hostTime = if (s.start >= 0) ownedTime(s.start, at, s.owner, s.ticks) else 0
    val pass = { start: s.start, end: at, owner: s.owner, hostTime: hostTime, recorded: s.holdsTurn or at - s.start > 2 }
    { ...s, start: -1, woke: false, dispatched: false, holdsTurn: false,
      passes: if (s.start >= 0) s.passes.append(pass) else s.passes,
      inputs: s.inputs.foldl(List(), (out, i) =>
        if (stopping and not(i.claimed)) out else out.append(
          if (i.pending and (stopping or (not(i.queued) and (i.deferrals == 0 or i.turn >= 0))))
            { ...i, pending: false, painted: if (waiting and i.sync >= 0) at else -1 } else i)),
    }
  }

  action change(s) = all { not(state.stopped), state' = { ...s, now: now } }
  pure def dispatchingHere(s: State): bool =
    if (s.dispatches.length() == 0) false else s.dispatches[s.dispatches.length() - 1] == s.owner
  action entry = {
    val nested = state.loops.length() > 0 or state.openTicks.length() > 0 or dispatchingHere(state)
    val loop = { nested: nested, resumesOuterPass: nested and state.start >= 0, parent: state.owner,
      entered: now, parentSuspended: state.suspended }
    val closed = if (nested) close(state, now, false, false) else state
    val s = if (nested) { ...closed, owner: closed.latestOwner + 1, latestOwner: closed.latestOwner + 1, suspended: 0 } else closed
    all {
      state.loops.length() < DEPTH,
      change({ ...s, loops: s.loops.append(loop), woke: s.woke or (not(nested) and s.dispatched) }),
    }
  }
  action afterWaiting = change(open(close(state, now, false, false), now, true))
  action beforeTimers = change(if (state.woke) { ...state, woke: false }
    else open(close(state, now, false, false), now, false))
  pure def ownsOpenTick(s: State): bool =
    s.openTicks.indices().exists(j => s.ticks[s.openTicks[j]].owner == s.owner)
  action beforeWaiting = all {
    not(ownsOpenTick(state)),
    change(close(state, now, true, false)),
  }
  action exit = {
    val last = state.loops.length() - 1
    all {
      last >= 0,
      val loop = state.loops[last]
      val popped = { ...state, loops: state.loops.slice(0, last) }
      val s = if (loop.nested) { ...close(popped, now, false, false), owner: loop.parent,
        suspended: loop.parentSuspended + now - loop.entered } else popped
      all {
        not(loop.nested and ownsOpenTick(state)),
        change(if (loop.resumesOuterPass) open(s, now, false) else s),
      },
    }
  }

  pure def activePass(s: State, at: int): State = if (s.start >= 0) s else open(s, at, false)

  action dispatch = {
    val s = if (not(dispatchingHere(state)) and state.dispatched) close(state, now, false, false) else state
    val active = activePass(s, now)
    all {
      state.dispatches.length() < DEPTH,
      change({ ...active, dispatched: true, dispatches: active.dispatches.append(active.owner) }),
    }
  }
  action finishDispatch = all {
    state.dispatches.length() > 0,
    change({ ...state, dispatches: state.dispatches.slice(0, state.dispatches.length() - 1) }),
  }

  pure def tick(s: State, at: int, end: int): State = {
    val active = activePass(s, at)
    { ...active, ticks: active.ticks.append({ at: at, end: end, owner: active.owner, parent: active.start, suspendedAtStart: s.suspended, suspended: 0 }) }
  }
  action fire = all {
    state.openTicks.length() < DEPTH,
    change(tick({ ...state, openTicks: state.openTicks.append(state.ticks.length()) }, now, -1)),
  }
  action finishTick = {
    val last = state.openTicks.length() - 1
    all {
      last >= 0,
      val i = state.openTicks[last]
      val t = state.ticks[i]
      all {
        t.owner == state.owner,
        change({ ...state, openTicks: state.openTicks.slice(0, last),
          ticks: state.ticks.replaceAt(i, { ...t, end: now, suspended: state.suspended - t.suspendedAtStart }) }),
      },
    }
  }
  pure def known(s: State, id: int): bool = s.inputs.indices().exists(j => s.inputs[j].id == id)

  pure def input(s: State, id: int, at: int, queued: bool, deferred: bool): State = {
    { ...s, inputs: if (not(known(s, id))) s.inputs.append({
        id: id, received: at, eventAt: 0, turn: -1, sync: -1, painted: -1, pending: true, queued: queued,
        claimed: not(deferred), deferrals: if (deferred) 1 else 0,
      }) else s.inputs.foldl(List(), (out, i) => out.append(
        if (i.id != id or not(i.pending)) i
        else if (deferred) { ...i, deferrals: i.deferrals + 1 }
        else { ...i, queued: i.queued or queued, claimed: true })) }
  }
  action send(id) = change(input(tick(state, now, now), id, now, false, false))
  action queue(id) = change(input(if (known(state, id)) state else activePass(state, now), id, now, true, false))
  action reserve(id) = all {
    not(state.inputs.indices().exists(j => state.inputs[j].id == id and state.inputs[j].deferrals >= 2)),
    change(input(if (known(state, id)) state else activePass(state, now), id, now, false, true)),
  }
  action claim(id) = all {
    state.inputs.indices().exists(j => state.inputs[j].id == id and state.inputs[j].deferrals > 0),
    change({ ...state, inputs: state.inputs.foldl(List(), (out, i) => out.append(
      if (i.id == id and i.pending) { ...i, claimed: true } else i)) }),
  }
  action release(id) = all {
    state.inputs.indices().exists(j => state.inputs[j].id == id and state.inputs[j].deferrals > 0),
    change({ ...state, inputs: state.inputs.foldl(List(), (out, i) =>
      if (i.id != id) out.append(i)
      else if (i.deferrals == 1 and not(i.claimed)) out
      else out.append({ ...i, deferrals: i.deferrals - 1 })) }),
  }
  action engineEnded(id) = {
    val s = activePass(state, now)
    all {
      not(s.inputs.indices().exists(j => s.inputs[j].id == id and not(s.inputs[j].claimed))),
      change({ ...s, holdsTurn: true, inputs: s.inputs.foldl(List(), (out, i) => out.append(
        if (i.id == id and i.pending)
          { ...i, queued: false, turn: if (i.turn < 0) now else i.turn } else i)) }),
    }
  }
  action sync(id) = change({ ...state, inputs: state.inputs.foldl(List(), (out, i) => out.append(
    if (i.id == id and i.pending and i.turn >= 0 and i.sync < 0) { ...i, sync: now } else i)) })
  action stop = state' = if (state.stopped) state else
    { ...close(state, now, false, true), now: now, stopped: true, loops: List() }

  // Every action but stop needs a running recorder (see change). Testing that
  // once avoids computing each disabled action's state for the rest of a run.
  // Quint names the action it took only for a branch of any.
  action step = if (state.stopped) any { stop } else any {
    entry,
    afterWaiting,
    beforeTimers,
    beforeWaiting,
    exit,
    fire,
    finishTick,
    dispatch,
    finishDispatch,
    nondet event = ids.oneOf()
    send(event),
    nondet event = ids.oneOf()
    queue(event),
    nondet event = ids.oneOf()
    reserve(event),
    nondet event = ids.oneOf()
    claim(event),
    nondet event = ids.oneOf()
    release(event),
    nondet event = ids.oneOf()
    engineEnded(event),
    nondet event = ids.oneOf()
    sync(event),
    stop,
  }

  pure def ownedTime(start: int, end: int, owner: int, ticks: List[Tick]): int =
    start.range(end).foldl(0, (total, at) =>
      if (ticks.indices().exists(i => {
        val t = ticks[i]
        t.owner == owner and t.at <= at and (t.end < 0 or t.end > at)
      })) total + 1 else total)
  val belongsToInnermost = state.start >= 0 implies
    (state.owner == 0 or state.loops.indices().exists(i => state.loops[i].nested))
  val tickStartsInOnePass = state.ticks.indices().forall(i => {
    val t = state.ticks[i]
    (state.start == t.parent and state.owner == t.owner) or
      state.passes.indices().filter(j => {
        val p = state.passes[j]
        p.start == t.parent and p.owner == t.owner and p.start <= t.at and t.at <= p.end
      }).size() == 1
  })
  val passesDoNotOverlap = state.passes.indices().forall(i =>
    if (i == 0) true else state.passes[i - 1].end <= state.passes[i].start)
  val inputTimesInOrder = state.inputs.indices().forall(j => {
    val i = state.inputs[j]
    i.eventAt <= i.received and
      (i.turn >= 0 implies i.received <= i.turn) and
      (i.sync >= 0 implies i.turn >= 0 and i.turn <= i.sync) and
      (i.painted >= 0 implies i.sync >= 0 and i.sync <= i.painted)
  })
  val oncePerEvent = ids.forall(id => state.inputs.indices().filter(i => state.inputs[i].id == id).size() <= 1)
  val stopsAtQuit = state.stopped implies state.start < 0 and state.loops == List() and
    state.passes.indices().forall(i => state.passes[i].end <= state.now) and
    state.inputs.indices().forall(i => not(state.inputs[i].pending))
  val completedTicksFitOwnedSegments = state.ticks.indices().forall(i => {
    val t = state.ticks[i]
    if (t.end < 0) true else {
      val active = state.passes.foldl(0, (total, p) =>
        if (p.owner == t.owner)
          total + overlap(t.at, t.end, p.start, p.end) else total)
      val openSegment = if (state.start >= 0 and state.owner == t.owner)
        overlap(t.at, t.end, state.start, state.now) else 0
      t.suspended >= 0 and active + openSegment == t.end - t.at - t.suspended
    }
  })
  pure def overlap(a: int, b: int, c: int, d: int): int = {
    val start = if (a > c) a else c
    val end = if (b < d) b else d
    if (end > start) end - start else 0
  }
  val allInvariants = belongsToInnermost and tickStartsInOnePass and passesDoNotOverlap and
    inputTimesInOrder and oncePerEvent and stopsAtQuit and completedTicksFitOwnedSegments and
    state.passes.indices().forall(i => {
      val p = state.passes[i]
      0 <= p.hostTime and p.hostTime <= p.end - p.start
    })
}

module run_loop_passes {
  import run_loop_passes_rules(EVENTS = 3, DEPTH = 3).*

  run modalPanelInsidePassTest = init.then(entry).then(afterWaiting)
    .then(exit).then(fire).then(send(1)).then(engineEnded(1)).then(sync(1)).then(entry)
    .then(beforeTimers).then(send(2)).then(engineEnded(2)).then(sync(2)).then(beforeWaiting)
    .then(exit).then(send(1)).then(engineEnded(1)).then(finishTick).then(beforeWaiting)
    .expect(state.passes.foldl(List(), (out, p) => out.append(p.owner)) == List(0, 1, 0) and
      state.inputs[0].painted == -1 and state.inputs[1].painted == 13 and allInvariants)

  run busyLoopWithoutSleepTest = init.then(entry).then(beforeTimers)
    .then(send(1)).then(engineEnded(1)).then(sync(1)).then(beforeTimers)
    .then(fire).then(send(2)).then(engineEnded(2)).then(sync(2)).then(finishTick).then(beforeWaiting)
    .expect(state.passes.foldl(List(), (out, p) => out.append(p.start)) == List(2, 6) and
      state.inputs[0].painted == -1 and state.inputs[1].painted == 12 and allInvariants)

  run nativeDispatchBetweenRootInvocationsTest = init.then(entry).then(afterWaiting).then(exit)
    .then(dispatch).then(send(1)).then(engineEnded(1)).then(sync(1)).then(finishDispatch)
    .then(entry).then(beforeTimers).then(exit).then(entry).then(beforeTimers).then(beforeWaiting)
    .expect(state.passes.length() == 1 and state.passes[0].start == 2 and
      state.inputs[0].painted == 14 and allInvariants)

  run followingDispatchClosesPreviousInputTest = init.then(beforeTimers)
    .then(dispatch).then(send(1)).then(engineEnded(1)).then(sync(1)).then(finishDispatch)
    .then(entry).then(beforeTimers).then(exit).then(dispatch)
    .then(send(2)).then(engineEnded(2)).then(sync(2)).then(finishDispatch)
    .then(entry).then(beforeTimers).then(beforeWaiting)
    .expect(state.passes.length() == 2 and state.inputs[0].painted == -1 and
      state.inputs[1].painted == 17 and allInvariants)

  run queuedInputAfterNestedExitTest = init.then(beforeTimers).then(fire)
    .then(send(1)).then(engineEnded(1)).then(entry)
    .then(beforeTimers).then(queue(2)).then(exit).then(engineEnded(2)).then(sync(2))
    .then(finishTick).then(beforeWaiting)
    .expect(state.inputs[0].turn == 4 and state.inputs[0].painted == -1 and
      state.inputs[1].turn == 9 and state.inputs[1].painted == 12 and allInvariants)

  run outerTickBetweenSiblingLoopsTest = init.then(beforeTimers).then(fire).then(engineEnded(1))
    .then(entry).then(beforeTimers).then(fire).then(engineEnded(2)).then(finishTick).then(exit)
    .then(engineEnded(1)).then(entry).then(beforeTimers).then(fire).then(engineEnded(2))
    .then(finishTick).then(exit).then(engineEnded(1)).then(finishTick).then(beforeWaiting)
    .expect(state.passes.foldl(List(), (out, p) => out.append(p.owner)) == List(0, 1, 0, 2, 0) and
      state.passes.foldl(List(), (out, p) => out.append(p.hostTime)) == List(2, 2, 2, 2, 2) and
      state.ticks[0].suspended == 10 and allInvariants)

  run deferredInputDeliveryAndCancellationTest = init.then(beforeTimers)
    .then(reserve(1)).then(reserve(2)).then(beforeWaiting).then(release(2))
    .then(claim(1)).then(engineEnded(1)).then(sync(1)).then(release(1)).then(beforeWaiting)
    .expect(state.inputs.length() == 1 and state.inputs[0].received == 2 and
      state.inputs[0].painted == 10 and allInvariants)

  run quitInsidePassTest = init.then(entry).then(afterWaiting)
    .then(send(1)).then(engineEnded(1)).then(sync(1)).then(stop).then(stop)
    .expect(state.passes.foldl(List(), (out, p) => out.append(p.end)) == List(6) and state.inputs[0].painted == -1 and allInvariants)
}
