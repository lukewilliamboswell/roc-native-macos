// One program that a job starts: `ProcessLife` in host/core/ProcessLife.swift, and
// `ChildProcess` and `ProcessWatch` in host/workers. macOS keeps the number of a program
// that has ended until the host takes its end, and then gives it to another program. The
// job, the watch and a quit act at any time. It checks:
// - no signal goes to a number that macOS has taken back;
// - a program that is closed has ended with what it started, and so has one that is there
//   when the app exits, also when the quit began between its start and the host's list;
// - the end is taken once, after the close, and what a job hears of it stays the same.
// A signal to a group misses a process that is being forked, so the host repeats it.
module cmd_process {
  type Leader = Nothing | Runs | Waits | Taken
  type Exit = Unknown | Ended | Killed

  type State = {
    // The system's: the program, how it ended, whether it forks now and will end after
    // that, and whether something it started runs.
    leader: Leader, end: Exit, forks: bool, doomed: bool, helper: bool,
    // The host's.
    listed: bool, told: Exit, closed: bool, ending: bool, quitting: bool, quitEnds: bool, gone: bool,
    // A signal went to a number that was free.
    strayed: bool
  }
  var state: State

  // The host's signal, and what it does when macOS answers that nobody is left.
  pure def signalled(s: State): State = {
    val noneIsLeft = s.leader != Runs and not(s.helper)
    val over = noneIsLeft and s.told != Unknown
    val dies = s.leader == Runs and not(s.forks)
    {
      ...s, helper: false, strayed: s.strayed or s.leader == Taken, ending: not(over),
      doomed: s.doomed or (s.leader == Runs and s.forks),
      leader: if (dies) Waits else if (over and s.closed) Taken else s.leader,
      end: if (dies) Killed else s.end
    }
  }

  action init = state' = {
    leader: Nothing, end: Unknown, forks: false, doomed: false, helper: false, listed: false, told: Unknown,
    closed: false, ending: false, quitting: false, quitEnds: false, gone: false, strayed: false
  }

  // posix_spawn has returned, and the host has yet to put it in its list. Nothing starts
  // once the app quits.
  action spawn = all { state.leader == Nothing and not(state.quitting), state' = { ...state, leader: Runs } }

  action list = all {
    state.leader != Nothing and not(state.listed) and not(state.gone),
    val s = { ...state, listed: true }
    state' = if (state.quitting) signalled(s) else s
  }

  action envExits = all { state.leader == Runs and not(state.forks), state' = { ...state, leader: Waits, end: Ended } }
  action envForks = all { state.leader == Runs and not(state.forks) and not(state.helper), state' = { ...state, forks: true } }
  action envForked = all {
    state.forks,
    state' = {
      ...state, forks: false, helper: true, doomed: false,
      leader: if (state.doomed) Waits else state.leader, end: if (state.doomed) Killed else state.end
    }
  }

  // The watch sees the end, and looks again while the group is ending.
  action find = all {
    state.listed and state.leader == Waits and (state.told == Unknown or state.ending) and not(state.gone),
    val s = { ...state, told: state.end }
    state' = if (state.ending) signalled(s) else s
  }

  action kill = all { state.listed and not(state.closed) and not(state.gone), state' = signalled(state) }

  action close = all {
    state.listed and not(state.closed) and not(state.gone),
    state' = signalled({ ...state, closed: true })
  }

  action quit = all { not(state.quitting), state' = { ...state, quitting: true } }

  // The quit waits until no start is under way, and ends what is in the list.
  action quitEnd = all {
    state.quitting and not(state.quitEnds) and (state.leader == Nothing or state.listed),
    val s = { ...state, quitEnds: true }
    state' = if (state.listed and state.leader != Taken) signalled(s) else s
  }

  // The app exits when nothing is ending. The host waits for that for a second.
  action exit = all { state.quitEnds and not(state.ending) and not(state.gone), state' = { ...state, gone: true } }

  action step = any { spawn, list, envExits, envForks, envForked, find, kill, close, quit, quitEnd, exit }

  val isOver = state.leader != Runs and not(state.helper)
  val invNoStraySignal = not(state.strayed)
  val invTakenAfterClose = state.leader == Taken implies state.closed
  val invCloseEnds = state.closed implies (state.ending or (state.leader == Taken and isOver))
  val invLooksAgain = (state.ending and state.leader != Runs) implies state.leader == Waits
  val invExitEnds = state.gone implies isOver
  val invToldIsTrue = state.told != Unknown implies state.told == state.end
  val allInvariants = and { invNoStraySignal, invTakenAfterClose, invCloseEnds, invLooksAgain, invExitEnds, invToldIsTrue }

  run endedBeforeTheListTest = init.then(spawn).then(envExits).then(list).then(find)
    .expect(state.told == Ended and state.leader == Waits and allInvariants)
    .then(close).expect(state.leader == Taken and allInvariants)
  run closedWhileItRunsTest = init.then(spawn).then(list).then(envForks).then(envForked).then(close)
    .expect(state.leader == Waits and not(state.helper) and allInvariants)
    .then(find).expect(state.leader == Taken and state.told == Killed and allInvariants)
  run closedWhileItForksTest = init.then(spawn).then(list).then(envForks).then(close).then(envForked)
    .expect(state.leader == Waits and state.helper and allInvariants)
    .then(find).expect(state.leader == Waits and not(state.helper) and state.ending)
    .then(find).expect(state.leader == Taken and allInvariants)
  run quitBeforeTheListTest = init.then(spawn).then(quit).expect(state.leader == Runs)
    .then(list).expect(state.leader == Waits and state.end == Killed and allInvariants)
    .then(quitEnd).then(find).then(exit).expect(allInvariants)
  run whatItStartedEndsWithItTest = init.then(spawn).then(list).then(envForks).then(envForked).then(envExits).then(find)
    .expect(state.helper).then(close).then(find).expect(state.leader == Taken and allInvariants)
  run quitAfterTheEndTest = init.then(spawn).then(list).then(envExits).then(find).then(close).then(quit).then(quitEnd).then(exit).expect(allInvariants)
}
