// The files that a person drags out of the app, in host/effects/DragOut.swift and
// host/effects/FileService.swift. Whoever took a drag asks for its file, and
// waits. The page is on the main thread, so what it does in one turn is one step
// here. The writes run elsewhere, and end here in the order in which they began.
module file_drag_out {
  type State = {
    asked: int,
    // The places that the page has a handle of, answered or not.
    kept: Set[int],
    // Those that wait for the page, and those whose file is being written.
    held: Set[int], writing: List[int],
    // What each receiver heard.
    saved: Set[int], failed: Set[int],
    // Each second answer of the page, which nobody waits for.
    late: int,
    source: bool, page: bool
  }
  var state: State
  pure val most = 5

  pure def writes(s: State): Set[int] = s.writing.indices().map(i => s.writing[i])
  // Quitting waits for these.
  pure def open(s: State): Set[int] = s.held.union(writes(s))

  action init = state' = {
    asked: 0, kept: Set(), held: Set(), writing: List(), saved: Set(), failed: Set(), late: 0,
    source: true, page: true
  }

  // The source of the drag may have left meanwhile, or the page with it.
  action ask = all {
    state.asked < most,
    val id = state.asked + 1
    state' = if (state.source and state.page) { ...state, asked: id, kept: state.kept.union(Set(id)), held: state.held.union(Set(id)) }
      else { ...state, asked: id, failed: state.failed.union(Set(id)) },
  }

  // The page answers with a file or without one.
  action answer(id, made) = all {
    state.page, id.in(state.kept),
    val rest = { ...state, held: state.held.exclude(Set(id)) }
    state' = if (not(id.in(state.held))) { ...state, late: state.late + 1 }
      else if (made) { ...rest, writing: state.writing.append(id) }
      else { ...rest, failed: state.failed.union(Set(id)) },
  }

  // The page lets go of the place.
  action forget(id) = all {
    state.page, id.in(state.kept),
    state' = { ...state, kept: state.kept.exclude(Set(id)), held: state.held.exclude(Set(id)),
      failed: if (id.in(state.held)) state.failed.union(Set(id)) else state.failed },
  }

  // The write ends. It fails when the name is taken.
  action written(taken) = all {
    state.writing.length() > 0,
    val id = state.writing.head()
    val rest = { ...state, writing: state.writing.tail() }
    state' = if (taken) { ...rest, failed: state.failed.union(Set(id)) } else { ...rest, saved: state.saved.union(Set(id)) },
  }

  action removeSource = all { state.source, state.page, state' = { ...state, source: false } }

  // A reload. What is being written goes on.
  action leave = all {
    state.page,
    state' = { ...state, page: false, kept: Set(), held: Set(), failed: state.failed.union(state.held) },
  }

  action step = {
    nondet id = 1.to(most).oneOf()
    nondet made = Set(true, false).oneOf()
    nondet taken = Set(true, false).oneOf()
    any {
      ask, answer(id, made), all { state.late < 3, forget(id) }, written(taken),
      all { state.asked >= 2, removeSource }, all { state.asked >= 3, leave },
    }
  }

  // Each receiver hears once, or still waits for the page or for a write.
  val invEachIsOneThing = and {
    open(state).union(state.saved).union(state.failed) == 1.to(state.asked),
    state.held.size() + state.writing.length() + state.saved.size() + state.failed.size() == state.asked,
  }
  // Nobody waits for a page that has gone.
  val invNobodyWaitsForNoPage = not(state.page) implies state.held == Set()
  val invHeldIsKept = state.held.subseteq(state.kept)
  val allInvariants = all { invEachIsOneThing, invNobodyWaitsForNoPage, invHeldIsKept }

  run aFileIsMadeTest = init.then(ask).then(answer(1, true)).then(written(false))
    .expect(state.saved == Set(1) and open(state) == Set())
  run aSecondAnswerIsLateTest = init.then(ask).then(answer(1, true)).then(answer(1, false))
    .expect(state.late == 1 and state.failed == Set())
  run aForgottenPlaceHasNoFileTest = init.then(ask).then(forget(1)).expect(state.failed == Set(1))
  run aNameIsTakenTest = init.then(ask).then(ask).then(answer(2, true)).then(answer(1, true))
    .then(written(true)).then(written(false)).expect(state.failed == Set(2) and state.saved == Set(1))
  run aReloadEndsTheWaitAndNoWriteTest = init.then(ask).then(ask).then(answer(1, true)).then(leave)
    .expect(state.failed == Set(2)).then(written(false)).expect(state.saved == Set(1))
  run theSourceLeavesTest = init.then(removeSource).then(ask).expect(state.failed == Set(1))
}
