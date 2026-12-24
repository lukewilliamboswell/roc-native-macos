// A quit and the jobs that save, in host/app/QuitWait.swift,
// host/app/WindowLifecycle.swift and host/effects/WorkService.swift. A job
// saves when its task says that a quit lets it finish. The page is on the main
// thread, so what it does in one turn is one step here. A cancelled job that
// `on_cancel: Finish` lets finish still saves, and the host waits for it. Here a
// cancel ends the job.
module quit_saves {
  // `Asks` puts up a question, and answers later.
  type Handler = Leaves | Stays | Saves | Asks
  // `Again` asks for the same save as the one that failed. `Shows` puts up an alert
  // because of the failure, which says nothing to the host.
  type Turn = Nothing | Next | Again | Shows | QuitNow | CancelQuit
  // What follows when no job saves any more: ask the page, end, or end only if
  // nothing is unsaved, because the page was asked before. With `Question` the
  // page's question is up, and nothing is awaited. With `Staying` the quit is given back
  // when the person has heard what failed.
  type Mode = Decide | Decided | Asked | Question | Staying
  type Quit = Quiet | Waiting(Mode) | Ended
  type State = {
    asked: int,
    // The jobs that save, and the others.
    saving: Set[int], others: Set[int],
    // Those of them whose file is on its way to the disk. Here such a job waits for it.
    // One that is cancelled or runs out of time leaves its file behind, which is not
    // modelled: a quit waits for the file and tells nothing of it.
    stores: Set[int],
    // Those that the person gave up for this quit.
    givenUp: Set[int],
    // Jobs that were asked for because the same save failed, until they save.
    again: Set[int],
    quit: Quit, told: bool,
    // The failures on the host's list, and those that its alert tells of now.
    untold: Set[int], telling: Set[int],
    // The alert offers no choice.
    onlyOK: bool,
    // What failed in a quit and nobody heard of. The host doesn't know this set. It
    // follows from what happened, and not from what the host noted.
    unheard: Set[int],
    // The page began a save after its question.
    answered: bool,
    // Something is not saved, whether a window is open, and whether the page hides it.
    guard: bool, window: bool, hidden: bool
  }
  var state: State
  pure val most = 6

  pure def awaited(s: State): Set[int] = s.saving.exclude(s.givenUp)
  pure def quits(s: State): bool = match s.quit { Waiting(_) => true | _ => false }
  pure def isAsking(s: State): bool = s.quit == Waiting(Question)
  pure def waits(s: State): bool = quits(s) and not(isAsking(s))
  pure def tells(s: State): bool = s.telling != Set()
  // Without a quit, what fails is the page's to show, also a save that still runs.
  pure def quiet(s: State): State = { ...s, quit: Quiet, told: false, givenUp: Set(), answered: false,
    unheard: s.unheard.exclude(s.saving) }
  // The app stays open. The person hears first what failed.
  pure def giveBack(s: State): State =
    if (s.untold == Set()) quiet(s)
    else { ...s, quit: Waiting(Staying), told: false, telling: s.untold, onlyOK: true }
  pure def ended(s: State): State = { ...s, quit: Ended, told: false }
  pure def began(s: State): State =
    { ...s, asked: s.asked + 1, saving: s.saving.union(Set(s.asked + 1)), answered: s.answered or isAsking(s) }

  // The close handler hears of the quit when something is not saved.
  pure def decide(s: State, handler: Handler): State =
    if (not(s.guard)) ended(s) else match handler {
      Leaves => ended(s)
      | Stays => quiet(s)
      | Saves => { ...began(s), quit: Waiting(Asked), told: false }
      // Nobody sees a question in a hidden window.
      | Asks => if (s.hidden) quiet(s) else { ...s, quit: Waiting(Question), told: false, answered: false }
    }

  // Someone who can stay is told at once. Without a window, that is when everything
  // else has ended.
  pure def report(s: State): State =
    if (waits(s) and not(tells(s)) and (s.window or awaited(s) == Set()))
      { ...s, telling: s.untold, told: s.told and s.untold == Set(), onlyOK: not(s.window) or s.quit == Waiting(Staying) }
    else s

  // Go on when nothing is awaited and nothing is left to tell.
  pure def goOn(before: State, handler: Handler): State = {
    val s = report(before)
    if (tells(s)) s else if (s.quit == Waiting(Staying)) quiet(s) else if (awaited(s) != Set()) s else match s.quit {
      Waiting(mode) => match mode {
        Decide => decide(s, handler)
        | Decided => ended(s)
        | Asked => if (s.guard) quiet(s) else ended(s)
        | _ => s
      }
      | _ => s
    }
  }

  pure def quitNow(s: State): State =
    { ...s, quit: Waiting(Decided), told: s.told and waits(s) }

  action init = state' = {
    asked: 0, saving: Set(), others: Set(), stores: Set(), givenUp: Set(), again: Set(), quit: Quiet, told: false,
    untold: Set(), telling: Set(), onlyOK: false, unheard: Set(), answered: false, guard: false, window: true, hidden: false
  }

  // The page asks for a job, in a turn of its own.
  action begin(saves) = all {
    state.quit != Ended, state.asked < most,
    state' = if (saves) began(state) else { ...state, asked: state.asked + 1, others: state.others.union(Set(state.asked + 1)) },
  }

  action setGuard(on) = all { state.quit != Ended, state.guard != on, state' = { ...state, guard: on } }

  action hide(on) = all {
    state.quit != Ended, state.window, state.hidden != on, not(isAsking(state)), state' = { ...state, hidden: on },
  }

  // A job that saves asks for its file to be stored, before a quit or during one.
  action storeBegins(id) = all {
    state.quit != Ended, id.in(awaited(state)), not(id.in(state.stores)),
    state' = { ...state, stores: state.stores.union(Set(id)) },
  }

  // The disk didn't take it. Nobody is told, because the job can still save in another
  // way. If it doesn't, its end says so.
  action storeFails(id) = all {
    state.quit != Ended, id.in(state.stores),
    state' = { ...state, stores: state.stores.exclude(Set(id)) },
  }

  // The page has a turn in which this job is over.
  action over(id, fails, turn, on, handler) = all {
    state.quit != Ended, id.in(state.saving.union(state.others)), not(id.in(state.stores)),
    not(turn.in(Set(Next, Again))) or state.asked < most,
    not(handler == Saves) or state.asked + 1 < most,
    turn != CancelQuit or state.window,
    turn != Again or fails and id.in(state.saving),
    turn != Shows or fails and id.in(awaited(state)) and quits(state) and state.window,
    val done = { ...state, saving: state.saving.exclude(Set(id)), others: state.others.exclude(Set(id)),
      givenUp: state.givenUp.exclude(Set(id)), again: state.again.exclude(Set(id)), guard: on }
    val turned = match turn {
      Next => began(done)
      | Again => { ...began(done), again: done.again.union(Set(done.asked + 1)) }
      | QuitNow => quitNow(done)
      | CancelQuit => if (quits(done)) giveBack(done) else done
      | _ => done
    }
    // Nobody hears of it unless the page takes it over. Without a quit, the answer is
    // the page's to show.
    val counts = fails and id.in(awaited(state)) and quits(turned) and turn != CancelQuit
    // A save that is asked again owes what the first one owed. If the page gives the quit
    // back in this turn, the saves that still run owe nothing more.
    val rest = turned.unheard.exclude(Set(id))
    val unheard = if (turn == Again and (counts or id.in(turned.unheard))) rest.union(Set(state.asked + 1))
      else if (counts) turned.unheard.union(Set(id))
      else rest
    val noted = if (counts and turn != Again) turned.untold.union(Set(id)) else turned.untold
    state' = goOn({ ...turned, untold: noted, unheard: unheard }, handler),
  }

  // The job answers or dies, and the page has its turn for that. A job that dies
  // or answers with an error didn't save.
  action end(id, dies, turn, on, handler) = over(id, dies, turn, on, handler)

  // The page cancels a job in a turn for something else. An autosave cancels the
  // last one in the turn that begins the next. If the job made up for one that
  // failed, that one still did.
  action cancel(id, turn, on, handler) = all {
    not(turn.in(Set(Again, Shows))),
    over(id, id.in(state.again), turn, on, handler),
  }

  action quit(handler) = all {
    state.quit == Quiet, state.window, handler != Saves or state.asked < most,
    state' = goOn({ ...state, quit: Waiting(Decide) }, handler),
  }

  // The page takes its question away, and the quit has its answer.
  action answer(turn, on) = all {
    isAsking(state), turn.in(Set(Nothing, Next, QuitNow, CancelQuit)), turn != Next or state.asked < most,
    val done = { ...state, guard: on }
    state' = match turn {
      QuitNow => goOn(quitNow(done), Leaves)
      | CancelQuit => giveBack(done)
      | Next => goOn({ ...began(done), quit: Waiting(Asked) }, Leaves)
      | _ => if (done.answered) goOn({ ...done, quit: Waiting(Asked) }, Leaves) else giveBack(done)
    },
  }

  // The last window has closed, so there is nothing to come back to.
  action closeWindow = all {
    state.quit != Ended, state.window, not(isAsking(state)),
    state' = goOn(quitNow({ ...state, window: false }), Leaves),
  }

  // Two seconds have passed.
  action tell = all { waits(state), not(state.told), not(tells(state)), state' = { ...state, told: true } }

  pure def heard(s: State): State =
    { ...s, untold: s.untold.exclude(s.telling), unheard: s.unheard.exclude(s.telling), telling: Set() }

  action pressCancel = all { waits(state), state.told or tells(state), state.window, not(tells(state) and state.onlyOK), state' = giveBack(heard(state)) }

  action pressQuitAnyway(handler) = all {
    waits(state), state.told or tells(state), handler != Saves or state.asked < most,
    // The quit still waits for the others. A save that is given up owes nothing more.
    val given = if (tells(state)) heard(state)
      else { ...state, givenUp: state.saving, unheard: state.unheard.exclude(state.saving) }
    // The page's answer was to save, and the person gave that up. So nothing is asked again.
    state' = goOn({ ...given, quit: if (state.quit == Waiting(Asked)) Waiting(Decided) else state.quit }, handler),
  }

  action step = {
    nondet id = 1.to(most).oneOf()
    nondet dies = Set(true, false).oneOf()
    nondet on = Set(true, false).oneOf()
    nondet turn = Set(Nothing, Next, Again, Shows, QuitNow, CancelQuit).oneOf()
    nondet handler = Set(Leaves, Stays, Saves, Asks).oneOf()
    // An early end leaves nothing to look at.
    val late = state.asked >= 3
    any {
      begin(on), storeBegins(id), storeFails(id), setGuard(on), hide(on), tell, pressCancel, pressQuitAnyway(handler), answer(turn, on),
      all { late or turn != QuitNow, end(id, dies, turn, on, handler) },
      all { late or turn != QuitNow and quits(state), cancel(id, turn, on, handler) },
      all { late and state.saving != Set(), quit(handler) },
      all { late and state.saving != Set(), closeWindow },
    }
  }

  // The app ends while a job saves only if the person said so. Only
  // `pressQuitAnyway` gives a job up.
  val invNothingLost = state.quit == Ended implies awaited(state) == Set()
  // The app never ends with a failure that nobody was told, and a quit is never given
  // back with one.
  val invFailureIsTold = state.quit.in(Set(Ended, Quiet)) implies state.unheard == Set()
  val invListIsOfOneQuit = state.quit == Quiet implies state.untold == Set() and state.telling == Set()
  // A quit waits for a job that saves or for a person's answer, and for nothing
  // else, so it ends or is given back when that is over.
  val invWaitsForSaves = waits(state) implies awaited(state) != Set() or tells(state)
  // A person can end each wait that lasts.
  val invStaysOnlyWithWindow = state.quit == Quiet implies state.window
  val invGivenUpOnlyInQuit = state.quit == Quiet implies state.givenUp == Set()
  val allInvariants = all { invNothingLost, invFailureIsTold, invListIsOfOneQuit, invWaitsForSaves, invStaysOnlyWithWindow, invGivenUpOnlyInQuit }

  run saveInTheTurnOfTheAnswerTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, false, Next, true, Leaves)).expect(state.quit == Waiting(Decide))
    .then(end(2, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  run aSaveThatFailsIsToldTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Nothing, true, Stays)).expect(tells(state))
    .then(pressQuitAnyway(Stays)).expect(state.quit == Quiet)
  run aStoreThatFailsIsToldByItsJobTest = init.then(begin(true)).then(storeBegins(1)).then(quit(Leaves))
    .then(storeFails(1)).expect(waits(state) and not(tells(state)))
    .then(end(1, true, Nothing, false, Leaves)).expect(state.telling == Set(1))
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Ended)
  run aJobSavesInAnotherWayTest = init.then(begin(true)).then(quit(Leaves)).then(storeBegins(1)).then(storeFails(1))
    .then(end(1, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  run thePagesAlertTellsNobodyTest = init.then(begin(true)).then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Nothing, false, Leaves)).then(end(2, true, Shows, false, Leaves))
    .then(pressQuitAnyway(Leaves)).expect(state.telling == Set(2))
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Ended)
  run thePageTakesItOverTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, true, CancelQuit, false, Leaves)).expect(state.quit == Quiet)
  run aLaterCancelTellsFirstTest = init.then(begin(true)).then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Nothing, false, Leaves)).then(end(2, false, CancelQuit, false, Leaves))
    .expect(state.quit == Waiting(Staying) and state.onlyOK)
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Quiet)
  run askedAgainAndSavedTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Again, false, Leaves)).expect(waits(state) and not(tells(state)))
    .then(end(2, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  // The page cancels the quit at the end of another job, while the save that it asked for
  // again runs. That one is then the page's to show, unless another quit waits for it.
  run cancelledWhileAskedAgainTest = init.then(begin(true)).then(setGuard(true)).then(begin(false)).then(begin(false)).then(quit(Stays))
    .then(end(1, true, Again, false, Leaves)).then(end(3, true, CancelQuit, false, Asks))
    .expect(state.quit == Quiet and state.saving == Set(4) and state.unheard == Set())
    .then(end(4, true, Nothing, false, Leaves)).expect(state.quit == Quiet and not(tells(state)))
  run cancelledWhileAskedAgainAndQuitTest = init.then(begin(true)).then(begin(false)).then(quit(Leaves))
    .then(end(1, true, Again, false, Leaves)).then(end(2, false, CancelQuit, false, Leaves))
    .then(quit(Leaves)).expect(waits(state) and not(tells(state)))
    .then(end(3, true, Nothing, false, Leaves)).expect(state.telling == Set(3))
  // The page cancels the quit and the save in one turn. It takes that failure over, and the
  // person hears only of the other one.
  run cancelledWithTheQuitTest = init.then(begin(true)).then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Again, false, Leaves)).then(end(2, true, Nothing, false, Leaves)).expect(state.telling == Set(2))
    .then(cancel(3, CancelQuit, false, Leaves)).expect(state.quit == Waiting(Staying) and state.telling == Set(2))
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Quiet)
  run askedAgainAndCancelledTest = init.then(begin(true)).then(quit(Leaves))
    .then(end(1, true, Again, false, Leaves))
    .then(cancel(2, Nothing, false, Leaves)).expect(tells(state))
  run aFailureDuringTheQuestionTest = init.then(setGuard(true)).then(quit(Asks)).then(begin(true))
    .then(end(1, true, Nothing, false, Leaves)).expect(isAsking(state))
    .then(answer(Nothing, false)).expect(tells(state))
  run givingBackTheQuestionTellsTest = init.then(setGuard(true)).then(quit(Asks)).then(begin(true))
    .then(end(1, true, Nothing, false, Leaves)).then(answer(CancelQuit, false)).expect(tells(state))
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Quiet)
    .then(quit(Leaves)).expect(state.quit == Ended)
  run aFailureWithoutAWindowWaitsForTheRestTest = init.then(begin(true)).then(begin(true)).then(closeWindow)
    .then(end(1, true, Nothing, false, Leaves)).expect(not(tells(state)))
    .then(end(2, false, Nothing, false, Leaves)).expect(tells(state))
    .then(pressQuitAnyway(Leaves)).expect(state.quit == Ended)
  run anAutosaveReplacesTheLastTest = init.then(begin(true)).then(quit(Leaves))
    .then(cancel(1, Next, true, Leaves)).expect(state.quit == Waiting(Decide))
    .then(end(2, false, Nothing, false, Leaves)).expect(state.quit == Ended)
  run anotherJobHoldsNothingTest = init.then(begin(false)).then(quit(Leaves)).expect(state.quit == Ended)
  run theHandlerSavesOnAFullDiskTest = init.then(setGuard(true)).then(quit(Saves)).expect(state.quit == Waiting(Asked))
    .then(end(1, false, Nothing, true, Saves)).expect(state.quit == Quiet)
  run givingUpTheAnswerQuitsTest = init.then(setGuard(true)).then(quit(Saves))
    .then(end(1, true, Nothing, true, Stays)).expect(tells(state))
    .then(pressQuitAnyway(Stays)).expect(state.quit == Ended)
  run theLastWindowClosesTest = init.then(begin(true)).then(closeWindow).expect(state.quit == Waiting(Decided))
    .then(tell).then(end(1, false, Next, true, Stays)).then(pressQuitAnyway(Stays))
    .expect(state.quit == Ended and state.givenUp == Set(2))
}
