// A quit and the jobs that save, in host/app/QuitWait.swift,
// host/app/WindowLifecycle.swift and host/effects/WorkService.swift. A job
// saves when its task says that a quit lets it finish. The page is on the main
// thread, so what it does in one turn is one step here. A cancelled job that
// `on_cancel: Finish` lets finish still saves, and the host waits for it. Here a
// cancel ends the job.
module quit_saves {
  type Handler = Leaves | Stays | Saves
  type Turn = Nothing | Next | QuitNow | CancelQuit
  // What follows when no job saves any more: ask the page, end, or end only if
  // nothing is unsaved, because the page was asked before.
  type Mode = Decide | Decided | Asked
  type Quit = Quiet | Waiting(Mode) | Ended
  type State = {
    asked: int,
    // The jobs that save, and the others.
    saving: Set[int], others: Set[int],
    // Those that the person gave up for this quit.
    givenUp: Set[int],
    quit: Quit, told: bool,
    // Something is not saved, and whether a window is open.
    guard: bool, window: bool
  }
  var state: State
  pure val most = 6

  pure def awaited(s: State): Set[int] = s.saving.exclude(s.givenUp)
  pure def waits(s: State): bool = match s.quit { Waiting(_) => true | _ => false }
  pure def quiet(s: State): State = { ...s, quit: Quiet, told: false, givenUp: Set() }
  pure def ended(s: State): State = { ...s, quit: Ended, told: false }
  pure def began(s: State): State = { ...s, asked: s.asked + 1, saving: s.saving.union(Set(s.asked + 1)) }

  // The close handler hears of the quit when something is not saved.
  pure def decide(s: State, handler: Handler): State =
    if (not(s.guard)) ended(s) else match handler {
      Leaves => ended(s)
      | Stays => quiet(s)
      | Saves => { ...began(s), quit: Waiting(Asked), told: false }
    }

  // Go on when nothing is awaited.
  pure def goOn(s: State, handler: Handler): State =
    if (awaited(s) != Set()) s else match s.quit {
      Waiting(mode) => match mode {
        Decide => decide(s, handler)
        | Decided => ended(s)
        | Asked => if (s.guard) quiet(s) else ended(s)
      }
      | _ => s
    }

  pure def quitNow(s: State): State =
    { ...s, quit: Waiting(Decided), told: s.told and waits(s) }

  action init = state' = {
    asked: 0, saving: Set(), others: Set(), givenUp: Set(), quit: Quiet, told: false,
    guard: false, window: true
  }

  // The page asks for a job, in a turn of its own.
  action begin(saves) = all {
    state.quit != Ended, state.asked < most,
    state' = if (saves) began(state) else { ...state, asked: state.asked + 1, others: state.others.union(Set(state.asked + 1)) },
  }

  action setGuard(on) = all { state.quit != Ended, state.guard != on, state' = { ...state, guard: on } }

  // The page has a turn in which this job is over.
  action over(id, turn, on, handler) = all {
    state.quit != Ended, id.in(state.saving.union(state.others)),
    turn != Next or state.asked < most, handler != Saves or state.asked + 1 < most,
    turn != CancelQuit or state.window,
    val done = { ...state, saving: state.saving.exclude(Set(id)), others: state.others.exclude(Set(id)),
      givenUp: state.givenUp.exclude(Set(id)), guard: on }
    state' = goOn(match turn {
      Nothing => done
      | Next => began(done)
      | QuitNow => quitNow(done)
      | CancelQuit => if (waits(done)) quiet(done) else done
    }, handler),
  }

  // The job answers or dies, and the page has its turn for that.
  action end(id, dies, turn, on, handler) = over(id, turn, on, handler)

  // The page cancels a job in a turn for something else. An autosave cancels the
  // last one in the turn that begins the next.
  action cancel(id, turn, on, handler) = over(id, turn, on, handler)

  action quit(handler) = all {
    state.quit == Quiet, state.window, handler != Saves or state.asked < most,
    state' = goOn({ ...state, quit: Waiting(Decide) }, handler),
  }

  // The last window has closed, so there is nothing to come back to.
  action closeWindow = all {
    state.quit != Ended, state.window,
    state' = goOn(quitNow({ ...state, window: false }), Leaves),
  }

  // Two seconds have passed.
  action tell = all { waits(state), not(state.told), state' = { ...state, told: true } }

  action pressCancel = all { waits(state), state.told, state.window, state' = quiet(state) }

  action pressQuitAnyway(handler) = all {
    waits(state), state.told, handler != Saves or state.asked < most,
    state' = goOn({ ...state, givenUp: state.saving }, handler),
  }

  action step = {
    nondet id = 1.to(most).oneOf()
    nondet dies = Set(true, false).oneOf()
    nondet on = Set(true, false).oneOf()
    nondet turn = Set(Nothing, Next, QuitNow, CancelQuit).oneOf()
    nondet handler = Set(Leaves, Stays, Saves).oneOf()
    // An early end leaves nothing to look at.
    val late = state.asked >= 3
    any {
      begin(on), setGuard(on), tell, pressCancel, pressQuitAnyway(handler),
      all { late or turn != QuitNow, end(id, dies, turn, on, handler) },
      all { late or turn != QuitNow and waits(state), cancel(id, turn, on, handler) },
      all { late and state.saving != Set(), quit(handler) },
      all { late and state.saving != Set(), closeWindow },
    }
  }

  // The app ends while a job saves only if the person said so. Only
  // `pressQuitAnyway` gives a job up.
  val invNothingLost = state.quit == Ended implies awaited(state) == Set()
  // A quit waits for a job that saves and for nothing else, so it ends or is
  // given back when that is over.
  val invWaitsForSaves = waits(state) implies awaited(state) != Set()
  // A person can end each wait that lasts.
  val invStaysOnlyWithWindow = state.quit == Quiet implies state.window
  val invGivenUpOnlyInQuit = state.quit == Quiet implies state.givenUp == Set()
  val allInvariants = all { invNothingLost, invWaitsForSaves, invStaysOnlyWithWindow, invGivenUpOnlyInQuit }

  run saveInTheTurnOfTheAnswerTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, false, Next, true, Leaves)).expect(state.quit == Waiting(Decide))
    .then(end(2, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  run aDeadJobLetsThePageDecideTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Nothing, true, Stays)).expect(state.quit == Quiet)
  run anAutosaveReplacesTheLastTest = init.then(begin(true)).then(quit(Leaves))
    .then(cancel(1, Next, true, Leaves)).expect(state.quit == Waiting(Decide))
    .then(end(2, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  run anotherJobHoldsNothingTest = init.then(begin(false)).then(quit(Leaves)).expect(state.quit == Ended)
  run theHandlerSavesOnAFullDiskTest = init.then(setGuard(true)).then(quit(Saves)).expect(state.quit == Waiting(Asked))
    .then(end(1, false, Nothing, true, Saves)).expect(state.quit == Quiet)
  run theLastWindowClosesTest = init.then(begin(true)).then(closeWindow).expect(state.quit == Waiting(Decided))
    .then(tell).then(end(1, false, Next, true, Stays)).then(pressQuitAnyway(Stays))
    .expect(state.quit == Ended and state.givenUp == Set(2))
}
