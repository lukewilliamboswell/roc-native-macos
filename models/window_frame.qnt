// Model one frame axis, with an optional second screen to its right.
module window_frame_rules {
  const MAX_POINTS: int

  type SavedFrame = { position: int, size: int }

  type State = {
    fit: int, minSize: int, maxSize: int, room: int, contentSize: int, opening: int,
    mode: str, flexible: bool, mounted: bool, startupApplied: bool, startups: int, fitSynced: bool,
    minimized: bool, zoomed: bool, fullScreen: bool, fullScreenTransitionInFlight: bool,
    startupState: str, presentationStarted: bool, startupExpected: str, startupReport: str,
    lastReportedState: str, lastDelivered: str, pendingReports: List[str], duplicateReports: int,
    applying: bool, needsRefit: bool, fitWrites: int, fitWritesAtPresentation: int,
    frameName: str, otherFrameName: str, savedFrames: str -> SavedFrame,
    position: int, attachedScreens: Set[int], restoredFromSavedFrame: bool, sizeIsChosen: bool, heldSize: int,
    justRestored: bool, usedStartup: bool, driven: bool, defaultsWrites: int,
  }
  var state: State

  pure def greater(a: int, b: int): int = if (a > b) a else b
  pure def lesser(a: int, b: int): int = if (a < b) a else b
  pure def lower(s: State): int = lesser(s.room, greater(1, greater(s.minSize, lesser(s.fit, s.maxSize))))
  pure def upper(s: State): int = lesser(s.room, greater(lower(s), s.maxSize))
  pure def clamp(s: State, requested: int): int = lesser(upper(s), greater(lower(s), requested))

  pure def held(s: State): bool = s.heldSize != -1
  pure def placed(s: State, saved: SavedFrame): State = {
    val adjustedSize = clamp(s, saved.size)
    val center = saved.position + saved.size / 2
    val second = MAX_POINTS * 2
    val start = if (second.in(s.attachedScreens) and center * 2 > s.room + second) second else 0
    { ...s, position: greater(start, lesser(saved.position, start + s.room - adjustedSize)),
      contentSize: adjustedSize, restoredFromSavedFrame: true, justRestored: true,
      sizeIsChosen: s.sizeIsChosen or adjustedSize != clamp(s, s.fit),
      fitSynced: false, usedStartup: false }
  }

  pure def restore(s: State): State =
    if (s.frameName.in(s.savedFrames.keys())) placed(s, s.savedFrames.get(s.frameName)) else s

  pure def presented(s: State): str =
    if (s.minimized) "minimized" else if (s.fullScreen) "full-screen" else if (s.zoomed) "zoomed" else "normal"
  pure def canFit(s: State): bool = presented(s) == "normal" and not(s.fullScreenTransitionInFlight)
  pure def canZoom(s: State): bool = s.mode == "Size" or s.sizeIsChosen or s.flexible or s.restoredFromSavedFrame

  pure def fitWindow(s: State): State = {
    val followsFit = s.mode == "FitContent" and not(s.flexible) and not(s.sizeIsChosen)
    val requested = if (followsFit) s.fit else greater(s.fit, s.contentSize)
    if (canFit(s) and held(s)) { ...s, needsRefit: true }
    else if (canFit(s)) { ...s, contentSize: clamp(s, requested), fitSynced: followsFit,
      fitWrites: s.fitWrites + 1, needsRefit: false, justRestored: false }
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
      { ...updated, fitWritesAtPresentation: updated.fitWrites, fitSynced: false, justRestored: false }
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
    frameName: "", otherFrameName: "", savedFrames: Map(), position: 0,
    attachedScreens: Set(0, MAX_POINTS * 2), restoredFromSavedFrame: false, sizeIsChosen: false, heldSize: -1,
    justRestored: false, usedStartup: false, driven: true, defaultsWrites: 0,
  }
  action mountWindow(opening, mode, room) = all {
    not(state.mounted),
    state' = { ...state, opening: opening, mode: mode, room: room, mounted: true },
  }
  action restoreFrame(name, driven) = all {
    state.mounted and not(state.startupApplied) and state.frameName == "",
    name != "" and name != state.otherFrameName,
    state' = restore({ ...state, frameName: name, driven: driven }),
  }
  action tryOpenOther(name) = all {
    state.mounted and state.otherFrameName == "",
    state' = { ...state, otherFrameName: if (name == state.frameName) "" else name },
  }
  action saveFrame(position) = all {
    state.startupApplied and canFit(state) and state.frameName != "",
    state' = { ...state, position: position, justRestored: false,
      savedFrames: state.savedFrames.put(state.frameName, { position: position, size: state.contentSize }),
      defaultsWrites: state.defaultsWrites + (if (state.driven) 0 else 1) },
  }
  action detachScreen = all {
    (MAX_POINTS * 2).in(state.attachedScreens),
    val detached = { ...state, attachedScreens: Set(0) }
    state' = if (state.justRestored) placed(detached, { position: state.position, size: state.contentSize }) else detached,
  }
  action applyStartup = all {
    state.mounted and not(state.startupApplied),
    state' = if (state.restoredFromSavedFrame) { ...state, startupApplied: true, startups: state.startups + 1 }
      else { ...state,
        contentSize: clamp(state, if (state.mode == "Size") state.opening else state.fit),
        startupApplied: true, startups: state.startups + 1, fitSynced: state.mode == "FitContent", usedStartup: true,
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
  // The person tiles the window, or another app sizes it for them.
  action tile(requested) = all {
    state.startupApplied and canFit(state) and not(held(state)) and not(state.applying),
    state' = { ...state, contentSize: clamp(state, requested), sizeIsChosen: true, fitSynced: false, justRestored: false },
  }
  // macOS sizes the window for other displays, before the host refits it.
  action displaysResize(requested) = all {
    state.startupApplied and canFit(state) and not(held(state)) and not(state.applying),
    state' = { ...state, contentSize: clamp(state, requested), fitSynced: false, justRestored: false },
  }
  // One step of a drag. The person holds the edge until releaseEdge.
  action userResize(requested) = all {
    state.startupApplied and not(state.minimized or state.fullScreen or state.fullScreenTransitionInFlight),
    val given = clamp(state, requested)
    state' = changed(state, { ...state, zoomed: false, contentSize: given, heldSize: given, sizeIsChosen: true,
      fitSynced: false, justRestored: false }),
  }
  action releaseEdge = all {
    held(state),
    val released = { ...state, heldSize: -1 }
    state' = if (state.needsRefit and not(state.applying)) fitWindow(released) else released,
  }
  action refit(nextRoom) = all {
    state.startupApplied and not(state.applying),
    state' = fitWindow({ ...state, room: nextRoom }),
  }
  action reload(newOpening) = all {
    state.startupApplied and not(state.applying) and not(held(state)) and state.pendingReports.length() == 0,
    (state.frameName == "" or canFit(state)),
    val retired = { ...state, frameName: "", restoredFromSavedFrame: false, justRestored: false }
    val mounted = { ...retired, opening: newOpening,
      frameName: if (state.frameName == state.otherFrameName) "" else state.frameName,
      contentSize: if (canFit(state)) clamp(state, state.contentSize) else state.contentSize,
      fitSynced: false, lastReportedState: "", lastDelivered: "",
    }
    state' = report(restore(mounted)),
  }
  action chooseStartupState(word) = all {
    state.mounted and not(state.presentationStarted),
    state' = { ...state, startupState: word },
  }
  action applyStartupState = all {
    state.startupApplied and not(held(state)) and not(state.presentationStarted),
    state' = changed(state, { ...state, presentationStarted: true,
      startupExpected: if (state.startupState == "zoomed" and not(canZoom(state))) "normal" else state.startupState,
      minimized: state.startupState == "minimized", zoomed: state.startupState == "zoomed" and canZoom(state),
      fullScreenTransitionInFlight: state.startupState == "full-screen",
    }),
  }
  val ready = state.presentationStarted and not(state.fullScreenTransitionInFlight)
  action userZoom = all {
    ready and not(held(state)) and not(state.minimized or state.fullScreen),
    state' = changed(state, { ...state, zoomed: not(state.zoomed) and canZoom(state) }),
  }
  action userMiniaturize = all {
    ready and not(held(state)) and not(state.minimized),
    state' = changed(state, { ...state, minimized: true }),
  }
  action userDeminiaturize = all {
    ready and state.minimized,
    state' = changed(state, { ...state, minimized: false }),
  }
  action toggleFullScreen = all {
    ready and not(held(state)) and not(state.minimized),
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
  // Quint retries every combination of picks when an action is disabled, so
  // test the guard before choosing from more than one set.
  action step = any {
    all {
      not(state.mounted),
      {
        nondet opening = points.oneOf()
        nondet mode = Set("FitContent", "Size").oneOf()
        nondet room = points.oneOf()
        mountWindow(opening, mode, room)
      },
    },
    {
      nondet name = Set("main", "detail").oneOf()
      nondet driven = Set(true, false).oneOf()
      restoreFrame(name, driven)
    },
    {
      nondet name = Set("main", "detail").oneOf()
      tryOpenOther(name)
    },
    {
      nondet position = 0.to(MAX_POINTS * 3).oneOf()
      saveFrame(position)
    },
    detachScreen,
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
    all {
      state.startupApplied and not(state.applying),
      {
        nondet nextFit = points.oneOf()
        nondet flex = Set(true, false).oneOf()
        sync(nextFit, flex)
      },
    },
    all {
      state.startupApplied and not(state.applying),
      {
        nondet lo = 0.to(MAX_POINTS).oneOf()
        nondet hi = points.oneOf()
        setLimits(lo, hi)
      },
    },
    {
      nondet requested = points.oneOf()
      userResize(requested)
    },
    releaseEdge,
    {
      nondet requested = points.oneOf()
      tile(requested)
    },
    {
      nondet requested = points.oneOf()
      displaysResize(requested)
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
  val invChosenSizeHolds = state.sizeIsChosen implies not(state.fitSynced)
  val invNoResizeWhileHeld = held(state) implies state.contentSize == state.heldSize
  val invNoResizeWhileNotNormal = not(canFit(state)) implies state.fitWrites == state.fitWritesAtPresentation
  val invRefitOnReturnToNormal = (canFit(state) and not(state.applying) and not(held(state))) implies not(state.needsRefit)
  val invReportedMatchesAtRest = ready and not(state.applying) and state.pendingReports.length() == 0 implies
    state.lastDelivered == presented(state)
  val invReportsOnlyChanges = state.duplicateReports == 0
  val invStartupStateReportedOnce = if (state.startupReport != "") state.startupReport == state.startupExpected
    else not(state.presentationStarted) or (state.fullScreenTransitionInFlight and state.startupState == "full-screen")
  val invRestoredFrameOnScreen = state.justRestored implies state.attachedScreens.exists(start =>
    start <= state.position and state.position + state.contentSize <= start + state.room)
  val invRestoredSizeWithinLimits = state.justRestored implies
    (lower(state) <= state.contentSize and state.contentSize <= upper(state))
  val invSavedFrameWinsOverStartup = state.restoredFromSavedFrame implies not(state.usedStartup)
  val invOneWindowPerName = state.frameName != "" implies state.frameName != state.otherFrameName
  val invDrivenRunNeverWritesDefaults = state.driven implies state.defaultsWrites == 0
  val allInvariants = invSizeWithinLimits and invMaximumNeverBelowMinimum and invSizeFitsRoom
    and invStartupAppliedOnce and invFitContentFollowsFit and invChosenSizeHolds and invNoResizeWhileHeld and invNoResizeWhileNotNormal
    and invRefitOnReturnToNormal and invReportedMatchesAtRest and invReportsOnlyChanges and invStartupStateReportedOnce
    and invRestoredFrameOnScreen and invRestoredSizeWithinLimits and invSavedFrameWinsOverStartup
    and invOneWindowPerName and invDrivenRunNeverWritesDefaults
}

module window_frame {
  import window_frame_rules(MAX_POINTS = 80).*

  run firstLaunchUsesStartupTest = init.then(mountWindow(40, "Size", 80)).then(restoreFrame("main", true))
    .then(applyStartup).expect(state.usedStartup and state.contentSize == 40 and allInvariants)

  run secondLaunchRestoresTest = init.then(mountWindow(40, "FitContent", 80)).then(restoreFrame("main", true))
    .then(applyStartup).then(userResize(55)).then(releaseEdge).then(saveFrame(20)).then(reload(75)).then(sync(1, false))
    .expect(state.restoredFromSavedFrame and state.contentSize == 55 and state.position == 20 and allInvariants)

  run savedOnDetachedScreenOpensOnScreenTest = init.then(mountWindow(40, "Size", 80)).then(restoreFrame("main", true))
    .then(applyStartup).then(saveFrame(180)).then(detachScreen).then(reload(75))
    .expect(state.restoredFromSavedFrame and state.position == 40 and state.contentSize == 40 and allInvariants)

  run savedSmallerThanContentGrowsTest = init.then(mountWindow(40, "Size", 80)).then(restoreFrame("main", true))
    .then(applyStartup).then(saveFrame(15)).then(sync(55, false)).then(reload(75))
    .expect(state.restoredFromSavedFrame and state.contentSize == 55 and allInvariants)

  run reloadRestoresTest = init.then(mountWindow(40, "Size", 80)).then(restoreFrame("main", true))
    .then(applyStartup).then(tryOpenOther("main")).then(userResize(52)).then(releaseEdge).then(saveFrame(23)).then(reload(75))
    .expect(state.frameName == "main" and state.otherFrameName == "" and state.contentSize == 52
      and state.position == 23 and state.defaultsWrites == 0 and allInvariants)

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
    .then(userResize(55)).then(releaseEdge).then(reload(75))
    .expect(state.contentSize == 55 and state.startups == 1 and allInvariants)

  run draggedWindowKeepsItsSizeTest = init.then(mountWindow(20, "FitContent", 80)).then(applyStartup)
    .then(sync(30, false)).expect(state.contentSize == 30)
    .then(userResize(50)).then(sync(25, false)).expect(state.contentSize == 50)
    .then(userResize(45)).then(sync(60, false)).expect(state.contentSize == 45 and state.needsRefit)
    .then(releaseEdge).expect(state.contentSize == 60)
    .then(sync(20, false)).expect(state.contentSize == 60 and allInvariants)

  run tiledWindowKeepsItsSizeTest = init.then(mountWindow(20, "FitContent", 80)).then(applyStartup)
    .then(displaysResize(50)).then(refit(80)).expect(state.contentSize == state.fit)
    .then(tile(50)).then(sync(30, false)).expect(state.contentSize == 50)
    .then(sync(60, false)).then(sync(20, false)).expect(state.contentSize == 60 and allInvariants)

  run movedWindowStillFitsTest = init.then(mountWindow(20, "FitContent", 80)).then(restoreFrame("main", true))
    .then(applyStartup).then(sync(30, false)).then(saveFrame(20)).then(reload(75)).then(sync(25, false))
    .expect(state.restoredFromSavedFrame and state.contentSize == 25 and allInvariants)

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
