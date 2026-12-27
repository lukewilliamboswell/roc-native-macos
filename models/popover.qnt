module popover_rules {
  const maxDismissals: int
  type PopoverState = {
    presentationAttr: str, showing: bool, anchorMounted: bool,
    anchorInWindow: bool, contentMounted: bool, contentParent: str,
    alive: bool, dismissDispatched: bool, dismissalCount: int,
    awaitingAnswer: bool, driven: bool, settled: bool,
  }

  var state: PopoverState

  pure def shouldHold(s) = s.alive and s.presentationAttr == "presented" and s.contentMounted
  pure def shouldShow(s) = shouldHold(s) and s.anchorMounted and s.anchorInWindow and not(s.driven)

  action start(driven) = state' = {
    presentationAttr: "dismissed", showing: false, anchorMounted: false,
    anchorInWindow: false, contentMounted: false, contentParent: "none",
    alive: true, dismissDispatched: false, dismissalCount: 0,
    awaitingAnswer: false, driven: driven, settled: true,
  }
  action init = {
    nondet driven = Bool.oneOf()
    start(driven)
  }
  action update(s) = state' = { ...s, dismissDispatched: false }
  action applyPresentation(presentation) = all {
    state.alive,
    update({ ...state, presentationAttr: presentation, settled: false }),
  }
  action mountAnchor = all {
    state.alive,
    update({ ...state, anchorMounted: true, anchorInWindow: true, settled: false }),
  }
  action unmountAnchor = all {
    state.alive,
    update({ ...state, anchorMounted: false, anchorInWindow: false, settled: false }),
  }
  action detachAnchorFromWindow = all {
    state.alive, state.anchorMounted,
    update({ ...state, anchorInWindow: false, settled: false }),
  }
  action mountContent = all {
    state.alive,
    update({ ...state, contentMounted: true, settled: false }),
  }
  action unmountContent = all {
    state.alive,
    update({ ...state, contentMounted: false, settled: false }),
  }
  action batchEnds = update({ ...state, settled: true, showing: shouldShow(state),
    contentParent: if (shouldHold(state)) "holder" else "none",
    awaitingAnswer: state.awaitingAnswer and shouldHold(state) and (not(state.showing) or shouldShow(state)) })
  action popoverShouldClose = {
    val dispatch = state.alive and state.presentationAttr == "presented"
      and state.contentParent == "holder" and not(state.awaitingAnswer)
      and (state.driven or (state.showing and state.anchorInWindow))
      and state.dismissalCount < maxDismissals
    state' = { ...state, dismissDispatched: dispatch,
      dismissalCount: state.dismissalCount + (if (dispatch) 1 else 0),
      awaitingAnswer: state.awaitingAnswer or dispatch }
  }
  action engineCloses = all {
    state.awaitingAnswer,
    update({ ...state, presentationAttr: "dismissed", awaitingAnswer: false, settled: false }),
  }
  action engineIgnores = all {
    state.awaitingAnswer,
    update({ ...state, awaitingAnswer: false }),
  }
  action removeNode = update({ ...state, alive: false, showing: false,
    awaitingAnswer: false, contentParent: "none", settled: true })
  action reload = removeNode
  action closeWindow = removeNode

  action step = any {
    nondet presentation = Set("presented", "dismissed").oneOf()
    applyPresentation(presentation),
    mountAnchor, unmountAnchor, detachAnchorFromWindow,
    mountContent, unmountContent, batchEnds,
    popoverShouldClose, engineCloses, engineIgnores, removeNode, reload, closeWindow,
  }
  val invShowingFollowsPresentation = not(state.settled) or state.showing == shouldShow(state)
  val invOneDismissPerRequest = state.dismissalCount <= maxDismissals
    and (not(state.dismissDispatched) or (state.alive and state.awaitingAnswer))
  val invNothingAfterRemoval = state.alive or (not(state.showing) and not(state.dismissDispatched))
  val invContentHasOneParent = not(state.settled)
    or state.contentParent == (if (shouldHold(state)) "holder" else "none")
  val allInvariants = and {
    invShowingFollowsPresentation, invOneDismissPerRequest, invNothingAfterRemoval, invContentHasOneParent,
  }

  action openReady = mountAnchor.then(mountContent).then(applyPresentation("presented")).then(batchEnds)
  run openDismissCloseTest = start(false).then(openReady).expect(state.showing)
    .then(popoverShouldClose).expect(state.dismissDispatched)
    .then(popoverShouldClose).expect(not(state.dismissDispatched) and state.dismissalCount == 1)
    .then(engineCloses).then(batchEnds).expect(not(state.showing) and allInvariants)
  run ignoredDismissStaysOpenTest = start(false).then(openReady)
    .then(popoverShouldClose).then(engineIgnores).then(batchEnds).expect(state.showing and allInvariants)
  run openBeforeContentTest = start(false).then(mountAnchor).then(applyPresentation("presented"))
    .then(batchEnds).expect(not(state.showing)).then(mountContent)
    .then(batchEnds).expect(state.showing and allInvariants)
  run anchorRemovedWhileOpenTest = start(false).then(openReady).then(unmountAnchor)
    .then(batchEnds).expect(not(state.showing) and state.dismissalCount == 0 and allInvariants)
  run anchorDetachedWhileOpenTest = start(false).then(openReady).then(detachAnchorFromWindow)
    .then(batchEnds).expect(not(state.showing) and state.dismissalCount == 0 and allInvariants)
  run reloadWhileOpenTest = start(false).then(openReady).then(reload)
    .then(popoverShouldClose).expect(not(state.showing) and not(state.dismissDispatched) and allInvariants)
  run drivenNeverShowsTest = start(true).then(openReady)
    .expect(not(state.showing) and state.contentParent == "holder" and allInvariants)
}

module popover {
  import popover_rules(maxDismissals = 100).*
}
