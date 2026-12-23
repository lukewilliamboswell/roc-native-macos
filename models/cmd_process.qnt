// One program that a job starts: `ProcessLife` in host/core/ProcessLife.swift, and
// `ChildProcess` and `ProcessWatch` in host/workers. macOS keeps the number of a program
// that has ended until the host takes its end, and then gives it to another program. The
// job, the watch and a quit act at any time. It checks:
// - no signal goes to a number that macOS has taken back;
// - a program that is closed has ended with what it started, and so has one that is there
//   when the app exits, also when the quit began between its start and the host's list;
// - the end is taken once, after the close, and what a job hears of it stays the same.
module cmd_process {
  type Leader = Nothing | Runs | Waits | Taken
  type Exit = Unknown | Ended | Killed

  type State = {
    // The system's: the program, how it ended, and whether something it started runs.
    leader: Leader, end: Exit, helper: bool,
    // The host's.
    listed: bool, told: Exit, closed: bool, quitting: bool, gone: bool,
    // A signal went to a number that was free.
    strayed: bool
  }
  var state: State

  pure def signalled(s: State): State = {
    ...s, helper: false, strayed: s.strayed or s.leader == Taken,
    leader: if (s.leader == Runs) Waits else s.leader,
    end: if (s.leader == Runs) Killed else s.end
  }

  action init = state' = {
    leader: Nothing, end: Unknown, helper: false, listed: false, told: Unknown, closed: false, quitting: false, gone: false, strayed: false
  }

  // posix_spawn has returned, and the host has yet to put it in its list. Nothing starts
  // once the app quits.
  action spawn = all { state.leader == Nothing and not(state.quitting), state' = { ...state, leader: Runs } }

  action list = all {
    state.leader != Nothing and not(state.listed) and not(state.gone),
    val s = { ...state, listed: true }
    state' = if (state.quitting) signalled(s) else s
  }

  action envExits = all { state.leader == Runs, state' = { ...state, leader: Waits, end: Ended } }
  action envStartsHelper = all { state.leader == Runs and not(state.helper), state' = { ...state, helper: true } }

  // The watch sees the end, and leaves the number to a program that is not closed.
  action find = all {
    state.listed and state.leader == Waits and state.told == Unknown and not(state.gone),
    state' = { ...state, told: state.end, leader: if (state.closed) Taken else Waits }
  }

  action kill = all { state.listed and not(state.closed) and not(state.gone), state' = signalled(state) }

  action close = all {
    state.listed and not(state.closed) and not(state.gone),
    val s = signalled({ ...state, closed: true })
    state' = if (state.told != Unknown) { ...s, leader: Taken } else s
  }

  action quit = all { not(state.quitting), state' = { ...state, quitting: true } }

  // The quit waits until no start is under way, ends what is in the list and exits.
  action exit = all {
    state.quitting and not(state.gone) and (state.leader == Nothing or state.listed),
    val s = { ...state, gone: true }
    state' = if (state.listed and state.leader != Taken) signalled(s) else s
  }

  action step = any { spawn, list, envExits, envStartsHelper, find, kill, close, quit, exit }

  val invNoStraySignal = not(state.strayed)
  val invTakenAfterClose = state.leader == Taken implies state.closed
  val invNoneIsLeft = (state.closed and state.told != Unknown) implies state.leader == Taken
  val invCloseEnds = state.closed implies (state.leader != Runs and not(state.helper))
  val invExitEnds = state.gone implies (state.leader != Runs and not(state.helper))
  val invToldIsTrue = state.told != Unknown implies state.told == state.end
  val allInvariants = and { invNoStraySignal, invTakenAfterClose, invNoneIsLeft, invCloseEnds, invExitEnds, invToldIsTrue }

  run endedBeforeTheListTest = init.then(spawn).then(envExits).then(list).then(find)
    .expect(state.told == Ended and state.leader == Waits and allInvariants)
    .then(close).expect(state.leader == Taken and allInvariants)
  run closedWhileItRunsTest = init.then(spawn).then(list).then(envStartsHelper).then(close)
    .expect(state.leader == Waits and not(state.helper) and allInvariants)
    .then(find).expect(state.leader == Taken and state.told == Killed and allInvariants)
  run quitBeforeTheListTest = init.then(spawn).then(quit).expect(state.leader == Runs)
    .then(list).expect(state.leader == Waits and state.end == Killed and allInvariants)
    .then(exit).expect(allInvariants)
  run whatItStartedEndsWithItTest = init.then(spawn).then(list).then(envStartsHelper).then(envExits).then(find)
    .expect(state.helper).then(close).expect(not(state.helper) and allInvariants)
  run quitAfterTheEndTest = init.then(spawn).then(list).then(envExits).then(find).then(close).then(quit).then(exit).expect(allInvariants)
}
