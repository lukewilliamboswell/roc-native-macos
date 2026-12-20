// Each content axis follows the same rule. AppKit positions the frame separately.
module window_frame_rules {
  const MAX_POINTS: int

  type State = {
    fit: int, minSize: int, maxSize: int, room: int, contentSize: int, opening: int,
    mode: str, flexible: bool, mounted: bool, startupApplied: bool, startups: int, fitSynced: bool,
  }
  var state: State

  pure def greater(a: int, b: int): int = if (a > b) a else b
  pure def lesser(a: int, b: int): int = if (a < b) a else b
  pure def lower(s: State): int = lesser(s.room, greater(1, greater(s.minSize, lesser(s.fit, s.maxSize))))
  pure def upper(s: State): int = lesser(s.room, greater(lower(s), s.maxSize))
  pure def clamp(s: State, requested: int): int = lesser(upper(s), greater(lower(s), requested))

  pure def fitWindow(s: State): State = {
    val followsFit = s.mode == "FitContent" and not(s.flexible)
    val requested = if (followsFit) s.fit else greater(s.fit, s.contentSize)
    { ...s, contentSize: clamp(s, requested), fitSynced: followsFit }
  }

  action init = state' = {
    fit: 1, minSize: 0, maxSize: MAX_POINTS, room: MAX_POINTS, contentSize: 1, opening: 1,
    mode: "FitContent", flexible: false, mounted: false, startupApplied: false, startups: 0, fitSynced: false,
  }
  action mountWindow(opening, mode, room) = all {
    not(state.mounted),
    state' = { ...state, opening: opening, mode: mode, room: room, mounted: true },
  }
  action applyStartup = all {
    state.mounted and not(state.startupApplied),
    state' = { ...state,
      contentSize: clamp(state, if (state.mode == "Size") state.opening else state.fit),
      startupApplied: true, startups: state.startups + 1, fitSynced: state.mode == "FitContent",
    },
  }
  action sync(nextFit, flex) = all {
    state.startupApplied,
    state' = fitWindow({ ...state, fit: nextFit, flexible: flex }),
  }
  action setLimits(lo, hi) = all {
    state.startupApplied,
    state' = fitWindow({ ...state, minSize: lo, maxSize: hi }),
  }
  action userResize(requested) = all {
    state.startupApplied,
    state' = { ...state, contentSize: clamp(state, requested), fitSynced: false },
  }
  action refit(nextRoom) = all {
    state.startupApplied,
    state' = fitWindow({ ...state, room: nextRoom }),
  }
  action reload(newOpening) = all {
    state.startupApplied,
    state' = { ...state, opening: newOpening, contentSize: clamp(state, state.contentSize), fitSynced: false },
  }

  val points = 1.to(MAX_POINTS)
  action step = any {
    {
      nondet opening = points.oneOf()
      nondet mode = Set("FitContent", "Size").oneOf()
      nondet room = points.oneOf()
      mountWindow(opening, mode, room)
    },
    applyStartup,
    {
      nondet nextFit = points.oneOf()
      nondet flex = Set(true, false).oneOf()
      sync(nextFit, flex)
    },
    {
      nondet lo = 0.to(MAX_POINTS).oneOf()
      nondet hi = points.oneOf()
      setLimits(lo, hi)
    },
    {
      nondet requested = points.oneOf()
      userResize(requested)
    },
    {
      nondet nextRoom = points.oneOf()
      refit(nextRoom)
    },
    {
      nondet newOpening = points.oneOf()
      reload(newOpening)
    },
  }

  val invSizeWithinLimits = lower(state) <= state.contentSize and state.contentSize <= upper(state)
  val invMaximumNeverBelowMinimum = lower(state) <= upper(state)
  val invSizeFitsRoom = state.contentSize <= state.room and upper(state) <= state.room
  val invStartupAppliedOnce = if (state.startupApplied) state.startups == 1 else state.startups == 0
  val invFitContentFollowsFit = state.fitSynced implies state.contentSize == clamp(state, state.fit)
  val allInvariants = invSizeWithinLimits and invMaximumNeverBelowMinimum and invSizeFitsRoom
    and invStartupAppliedOnce and invFitContentFollowsFit
}

module window_frame {
  import window_frame_rules(MAX_POINTS = 80).*

  run contentOutgrowsMaximumTest = init.then(mountWindow(40, "Size", 80)).then(applyStartup)
    .then(setLimits(0, 50)).then(sync(60, false))
    .expect(state.contentSize == 50 and state.fit == 60 and allInvariants)

  run minimumAboveMaximumTest = init.then(mountWindow(40, "Size", 80)).then(applyStartup)
    .then(setLimits(60, 50))
    .expect(state.contentSize == 60 and upper(state) == 60 and allInvariants)

  run limitTightensUnderOpenWindowTest = init.then(mountWindow(60, "Size", 80)).then(applyStartup)
    .then(setLimits(0, 40))
    .expect(state.contentSize == 40 and allInvariants)

  run smallScreenClampsStartupSizeTest = init.then(mountWindow(60, "Size", 30)).then(applyStartup)
    .expect(state.contentSize == 30 and allInvariants)

  run reloadKeepsUserSizeTest = init.then(mountWindow(40, "Size", 80)).then(applyStartup)
    .then(userResize(55)).then(reload(75))
    .expect(state.contentSize == 55 and state.startups == 1 and allInvariants)
}
