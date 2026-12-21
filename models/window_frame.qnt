// Each content axis follows the same rule. AppKit positions the frame separately.
module window_frame_rules {
  const MAX_POINTS: int

  type State = {
    fit: int, minSize: int, maxSize: int, room: int, contentSize: int, opening: int,
    mode: str, flexible: bool, mounted: bool, startupApplied: bool, startups: int, fitSynced: bool,
    minimized: bool, zoomed: bool, fullScreen: bool, fullScreenTransitionInFlight: bool,
    startupState: str, presentationStarted: bool, startupExpected: str, startupReport: str,
    lastReportedState: str, lastDelivered: str, pendingReports: List[str], duplicateReports: int,
    applying: bool, needsRefit: bool, fitWrites: int, fitWritesAtPresentation: int,
  }
  var state: State

  pure def greater(a: int, b: int): int = if (a > b) a else b
  pure def lesser(a: int, b: int): int = if (a < b) a else b
  pure def lower(s: State): int = lesser(s.room, greater(1, greater(s.minSize, lesser(s.fit, s.maxSize))))
  pure def upper(s: State): int = lesser(s.room, greater(lower(s), s.maxSize))
  pure def clamp(s: State, requested: int): int = lesser(upper(s), greater(lower(s), requested))

  pure def presented(s: State): str =
    if (s.minimized) "minimized" else if (s.fullScreen) "full-screen" else if (s.zoomed) "zoomed" else "normal"
  pure def canFit(s: State): bool = presented(s) == "normal" and not(s.fullScreenTransitionInFlight)
  pure def canZoom(s: State): bool = s.mode == "Size" or s.flexible

  pure def fitWindow(s: State): State = {
    val followsFit = s.mode == "FitContent" and not(s.flexible)
    val requested = if (followsFit) s.fit else greater(s.fit, s.contentSize)
    if (canFit(s)) { ...s, contentSize: clamp(s, requested), fitSynced: followsFit,
      fitWrites: s.fitWrites + 1, needsRefit: false }
    else { ...s, fitSynced: false }
  }

  pure def deliver(s: State, word: str): State = { ...s, lastDelivered: word,
    startupReport: if (s.startupReport == "") word else s.startupReport,
    duplicateReports: s.duplicateReports + (if (s.lastDelivered == word) 1 else 0),
  }

  pure def report(s: State): State = {
    val word = presented(s)
    if (not(s.presentationStarted) or s.fullScreenTransitionInFlight or word == s.lastReportedState) s
    else {
      val reported = { ...s, lastReportedState: word }
      if (s.applying or s.pendingReports.length() > 0) { ...reported, pendingReports: s.pendingReports.append(word) }
      else deliver(reported, word)
    }
  }

  pure def changed(old: State, updated: State): State = {
    val s = if (canFit(old) and not(canFit(updated)))
      { ...updated, fitWritesAtPresentation: updated.fitWrites, fitSynced: false }
    else if (not(canFit(old)) and canFit(updated)) { ...updated, needsRefit: true }
    else updated
    report(if (s.needsRefit and not(s.applying)) fitWindow(s) else s)
  }

  action init = state' = {
    fit: 1, minSize: 0, maxSize: MAX_POINTS, room: MAX_POINTS, contentSize: 1, opening: 1,
    mode: "FitContent", flexible: false, mounted: false, startupApplied: false, startups: 0, fitSynced: false,
    minimized: false, zoomed: false, fullScreen: false, fullScreenTransitionInFlight: false,
    startupState: "normal", presentationStarted: false, startupExpected: "", startupReport: "",
    lastReportedState: "", lastDelivered: "", pendingReports: List(), duplicateReports: 0,
    applying: false, needsRefit: false, fitWrites: 0, fitWritesAtPresentation: 0,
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
    state.startupApplied and not(state.applying),
    state' = fitWindow({ ...state, fit: nextFit, flexible: flex }),
  }
  action setLimits(lo, hi) = all {
    state.startupApplied and not(state.applying),
    state' = fitWindow({ ...state, minSize: lo, maxSize: hi }),
  }
  action userResize(requested) = all {
    state.startupApplied and not(state.minimized or state.fullScreen or state.fullScreenTransitionInFlight),
    state' = changed(state, { ...state, zoomed: false, contentSize: clamp(state, requested), fitSynced: false }),
  }
  action refit(nextRoom) = all {
    state.startupApplied and not(state.applying),
    state' = fitWindow({ ...state, room: nextRoom }),
  }
  action reload(newOpening) = all {
    state.startupApplied and not(state.applying) and state.pendingReports.length() == 0,
    state' = report({ ...state, opening: newOpening,
      contentSize: if (canFit(state)) clamp(state, state.contentSize) else state.contentSize,
      fitSynced: false, lastReportedState: "", lastDelivered: "",
    }),
  }
  action chooseStartupState(word) = all {
    state.mounted and not(state.presentationStarted),
    state' = { ...state, startupState: word },
  }
  action applyStartupState = all {
    state.startupApplied and not(state.presentationStarted),
    state' = changed(state, { ...state, presentationStarted: true,
      startupExpected: if (state.startupState == "zoomed" and not(canZoom(state))) "normal" else state.startupState,
      minimized: state.startupState == "minimized", zoomed: state.startupState == "zoomed" and canZoom(state),
      fullScreenTransitionInFlight: state.startupState == "full-screen",
    }),
  }
  val ready = state.presentationStarted and not(state.fullScreenTransitionInFlight)
  action userZoom = all {
    ready and not(state.minimized or state.fullScreen),
    state' = changed(state, { ...state, zoomed: not(state.zoomed) and canZoom(state) }),
  }
  action userMiniaturize = all {
    ready and not(state.minimized),
    state' = changed(state, { ...state, minimized: true }),
  }
  action userDeminiaturize = all {
    ready and state.minimized,
    state' = changed(state, { ...state, minimized: false }),
  }
  action toggleFullScreen = all {
    ready and not(state.minimized),
    state' = changed(state, { ...state, fullScreenTransitionInFlight: true }),
  }
  action windowDidEnterFullScreen = all {
    state.fullScreenTransitionInFlight and not(state.fullScreen),
    state' = changed(state, { ...state, fullScreen: true, fullScreenTransitionInFlight: false }),
  }
  action windowDidExitFullScreen = all {
    state.fullScreenTransitionInFlight and state.fullScreen,
    state' = changed(state, { ...state, fullScreen: false, fullScreenTransitionInFlight: false }),
  }
  action beginBatch = all {
    ready and not(state.applying),
    state' = { ...state, applying: true },
  }
  action endBatch = all {
    state.applying,
    state' = { ...(if (state.needsRefit) fitWindow(state) else state), applying: false },
  }
  action dispatchWindowState = all {
    not(state.applying) and state.pendingReports.length() > 0,
    state' = deliver({ ...state, pendingReports: state.pendingReports.tail() }, state.pendingReports[0]),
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
      nondet word = Set("normal", "minimized", "zoomed", "full-screen").oneOf()
      chooseStartupState(word)
    },
    applyStartupState,
    userZoom,
    userMiniaturize,
    userDeminiaturize,
    toggleFullScreen,
    windowDidEnterFullScreen,
    windowDidExitFullScreen,
    beginBatch,
    endBatch,
    dispatchWindowState,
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

  val invSizeWithinLimits = (canFit(state) and not(state.needsRefit)) implies
    (lower(state) <= state.contentSize and state.contentSize <= upper(state))
  val invMaximumNeverBelowMinimum = lower(state) <= upper(state)
  val invSizeFitsRoom = ((canFit(state) and not(state.needsRefit)) implies state.contentSize <= state.room)
    and upper(state) <= state.room
  val invStartupAppliedOnce = if (state.startupApplied) state.startups == 1 else state.startups == 0
  val invFitContentFollowsFit = state.fitSynced implies state.contentSize == clamp(state, state.fit)
  val invNoResizeWhileNotNormal = not(canFit(state)) implies state.fitWrites == state.fitWritesAtPresentation
  val invRefitOnReturnToNormal = (canFit(state) and not(state.applying)) implies not(state.needsRefit)
  val invReportedMatchesAtRest = ready and not(state.applying) and state.pendingReports.length() == 0 implies
    state.lastDelivered == presented(state)
  val invReportsOnlyChanges = state.duplicateReports == 0
  val invStartupStateReportedOnce = if (state.startupReport != "") state.startupReport == state.startupExpected
    else not(state.presentationStarted) or (state.fullScreenTransitionInFlight and state.startupState == "full-screen")
  val allInvariants = invSizeWithinLimits and invMaximumNeverBelowMinimum and invSizeFitsRoom
    and invStartupAppliedOnce and invFitContentFollowsFit and invNoResizeWhileNotNormal
    and invRefitOnReturnToNormal and invReportedMatchesAtRest and invReportsOnlyChanges and invStartupStateReportedOnce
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

  run opensZoomedThenContentGrowsTest = init.then(mountWindow(20, "Size", 80)).then(applyStartup)
    .then(chooseStartupState("zoomed")).then(applyStartupState).then(sync(60, false))
    .expect(state.startupReport == "zoomed" and state.contentSize == 20 and allInvariants)

  run fullScreenExitRefitsTest = init.then(mountWindow(20, "FitContent", 80)).then(applyStartup)
    .then(chooseStartupState("full-screen")).then(applyStartupState).then(sync(50, false))
    .expect(state.lastReportedState == "" and state.fitWrites == 0)
    .then(windowDidEnterFullScreen).then(toggleFullScreen).then(sync(60, false)).then(windowDidExitFullScreen)
    .expect(state.startupReport == "full-screen" and state.lastReportedState == "normal"
      and state.contentSize == 60 and state.fitWrites == 1 and allInvariants)

  run zoomedThenMinimizedThenRestoredTest = init.then(mountWindow(20, "Size", 80)).then(applyStartup)
    .then(applyStartupState).then(userZoom).then(userMiniaturize)
    .expect(state.lastDelivered == "minimized").then(userDeminiaturize)
    .expect(state.lastDelivered == "zoomed" and allInvariants)

  run zoomLeavesFitContentWindowTest = init.then(mountWindow(20, "FitContent", 80)).then(applyStartup)
    .then(applyStartupState).then(userZoom).then(sync(60, false))
    .expect(state.lastDelivered == "normal" and state.contentSize == 60 and allInvariants)

  run restoresAfterFitContentBecomesRigidTest = init.then(mountWindow(20, "FitContent", 80)).then(applyStartup)
    .then(sync(40, true)).then(applyStartupState).then(userZoom).then(sync(25, false)).then(userZoom)
    .expect(state.lastDelivered == "normal" and state.contentSize == 25 and allInvariants)

  run stateChangesDuringBatchTest = init.then(mountWindow(20, "Size", 80)).then(applyStartup)
    .then(applyStartupState).then(beginBatch).then(userZoom).then(userMiniaturize).then(userDeminiaturize)
    .expect(state.lastDelivered == "normal" and state.pendingReports == List("zoomed", "minimized", "zoomed"))
    .then(endBatch).then(dispatchWindowState).then(dispatchWindowState).then(dispatchWindowState)
    .expect(state.lastDelivered == "zoomed" and state.pendingReports == List() and allInvariants)
}
