// The panels that ask a person for files, in host/effects/FileService.swift. A
// request (Files.pick_files) waits for the panel its window is showing. A panel
// can end in the turn that closes its window or cancels its request. Saves wait
// in the same queue.
module file_panels {
  pure val windows = Set(1, 2)
  pure val asks = 1.to(4)
  // The panel of a file button is for no request.
  pure val button = 0

  type State = {
    open: Set[int],
    // The requests without a panel, in the order in which they were asked.
    waiting: List[int],
    // The request of each window's panel.
    shown: int -> int,
    // The requests whose files are being opened, one after another.
    opening: List[int],
    cancelled: Set[int],
    answers: int -> List[str],
  }
  var state: State
  // The window of each request.
  var homes: int -> int

  pure def listed(ids: List[int]): Set[int] = ids.indices().map(i => ids[i])
  pure def without(ids: List[int], id: int): List[int] = ids.select(other => other != id)
  pure def answered(s: State, id: int, what: str): State =
    if (id == button) s else { ...s, answers: s.answers.setBy(id, old => old.append(what)) }
  pure def closed(s: State, window: int): State =
    { ...s, shown: s.shown.keys().exclude(Set(window)).mapBy(w => s.shown.get(w)) }

  // Each request, in order, gets the window that has no panel yet.
  pure def shownNext(s: State, where: int -> int): State =
    s.waiting.foldl(s, (now, id) =>
      if (where.get(id).in(now.shown.keys())) now
      else { ...now, waiting: now.waiting.without(id), shown: now.shown.put(where.get(id), id) })

  action become(changed, where) = all { state' = changed.shownNext(where), homes' = where }

  action init = all {
    state' = { open: windows, waiting: [], shown: Map(), opening: [], cancelled: Set(), answers: Map() },
    homes' = Map(),
  }

  action ask(window) = {
    val id = state.answers.keys().size() + 1
    all {
      window.in(state.open), id.in(asks),
      become({ ...state, waiting: state.waiting.append(id), answers: state.answers.put(id, []) }, homes.put(id, window)),
    }
  }

  // A person can't reach a button under a panel.
  action press(window) = all {
    window.in(state.open), not(window.in(state.shown.keys())),
    become({ ...state, shown: state.shown.put(window, button) }, homes),
  }

  action choose(window) = all {
    window.in(state.shown.keys()), state.shown.get(window) != button,
    become({ ...state.closed(window), opening: state.opening.append(state.shown.get(window)) }, homes),
  }

  action pressCancel(window) = all {
    window.in(state.shown.keys()),
    become(state.closed(window).answered(state.shown.get(window), "canceled"), homes),
  }

  // The files are open, whatever became of the window.
  action opened = all {
    state.opening != [],
    become({ ...state, opening: state.opening.tail() }.answered(state.opening.head(), "picked"), homes),
  }

  // The app no longer waits for a request, wherever it is.
  action cancel(id) = all {
    id.in(state.answers.keys()), not(id.in(state.cancelled)), state.answers.get(id) == [],
    become({
      ...state, waiting: state.waiting.without(id), opening: state.opening.without(id), cancelled: state.cancelled.union(Set(id)),
      shown: state.shown.keys().filter(w => state.shown.get(w) != id).mapBy(w => state.shown.get(w)),
    }, homes),
  }

  // The app ends with its last window. A request that waits goes to the other one.
  action close(window) = all {
    state.open == windows, window.in(windows),
    val rest = state.closed(window)
    val after = if (window.in(state.shown.keys())) rest.answered(state.shown.get(window), "canceled") else rest
    become({ ...after, open: state.open.exclude(Set(window)) }, homes.keys().mapBy(id => if (homes.get(id) == window) 3 - window else homes.get(id))),
  }

  action step = any {
    nondet window = windows.oneOf()
    any { ask(window), press(window), choose(window), pressCancel(window), close(window) },
    opened,
    nondet id = asks.oneOf()
    cancel(id),
  }

  val panels = state.shown.keys().map(w => state.shown.get(w)).exclude(Set(button))
  val invPanelsAreOverWindows = state.shown.keys().subseteq(state.open)
  // A request is in one place, and leaves it with one answer or by its cancellation.
  val invOneEndPerAsk = state.answers.keys().forall(id => {
    val count = (if (id.in(state.waiting.listed())) 1 else 0) + (if (id.in(panels)) 1 else 0)
      + (if (id.in(state.opening.listed())) 1 else 0) + (if (id.in(state.cancelled)) 1 else 0) + state.answers.get(id).length()
    count == 1
  })
  val invQueueOrder = state.waiting.indices().forall(i => i == 0 or state.waiting[i - 1] < state.waiting[i])
  val invIdleMeansEmpty = state.waiting.listed().forall(id => homes.get(id).in(state.shown.keys()))
  val allInvariants = and { invPanelsAreOverWindows, invOneEndPerAsk, invQueueOrder, invIdleMeansEmpty }

  run cancelWhileShownTest = init.then(ask(1)).then(ask(1)).then(cancel(1))
    .expect(state.shown == Map(1 -> 2) and state.answers.get(1) == [] and allInvariants)
  run cancelWhileWaitingTest = init.then(ask(1)).then(ask(1)).then(cancel(2)).then(pressCancel(1))
    .expect(state.shown == Map() and state.answers == Map(1 -> ["canceled"], 2 -> []) and allInvariants)
  run cancelWhileOpeningTest = init.then(ask(1)).then(choose(1)).then(cancel(1))
    .expect(state.opening == [] and state.answers.get(1) == [] and allInvariants)
  run askBehindAButtonTest = init.then(press(1)).then(ask(1)).expect(state.waiting == [1])
    .then(pressCancel(1)).expect(state.shown == Map(1 -> 1) and allInvariants)
  run closeWithAQueueTest = init.then(ask(1)).then(ask(1)).then(close(1))
    .expect(state.answers.get(1) == ["canceled"] and state.shown == Map(2 -> 2) and allInvariants)
  run closeWhileOpeningTest = init.then(ask(1)).then(choose(1)).then(close(1)).then(opened)
    .expect(state.answers.get(1) == ["picked"] and allInvariants)
}
