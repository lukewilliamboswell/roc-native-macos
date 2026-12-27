module split_panes_rules {
  type SplitState = {
    wants: str, actual: str, position: int, extent: int,
    minPrimary: int, minSecondary: int, expandedPosition: int, chosenIn: int,
    dragging: bool, saved: int, handled: bool,
    openings: int, mounted: bool, emitted: str, source: str,
  }
  var state: SplitState
  pure val collapsed = Set("expanded", "first", "second")
  pure def min(x, y) = if (x < y) x else y
  pure def max(x, y) = if (x > y) x else y
  pure def clamp(s, x) = {
    val fits = s.extent >= s.minPrimary + s.minSecondary
    val low = if (fits) s.minPrimary else 0
    val high = if (fits) s.extent - s.minSecondary else s.extent
    min(high, max(low, x))
  }
  // Where the person puts the divider, it stays. In another extent their position,
  // or else the app's, leaves the first pane its minimum when both don't fit.
  pure def expandedPlace(s) = {
    val least = min(s.minPrimary, s.extent)
    if (s.chosenIn == s.extent) clamp(s, s.expandedPosition)
    else min(max(least, s.extent - s.minSecondary), max(least, s.expandedPosition))
  }
  pure def visible(s, wanted) =
    if (wanted == "first") 0 else if (wanted == "second") s.extent else expandedPlace(s)

  action init = state' = {
    wants: "expanded", actual: "expanded", position: 0, extent: 600,
    minPrimary: 140, minSecondary: 180, expandedPosition: 0, chosenIn: -1,
    dragging: false, saved: -1, handled: false,
    openings: 0, mounted: false, emitted: "", source: "init",
  }
  action update(s, source) = state' = { ...s, source: source, emitted: "" }
  action beginDrag(handled) = all {
    state.mounted, not(state.dragging),
    update({ ...state, dragging: true, handled: handled }, "beginDrag"),
  }
  action dragTo(points) = all {
    state.dragging, not(state.handled) or state.extent >= state.minPrimary + state.minSecondary,
    // AppKit snaps to a minimum until the drag is far enough through it
    // to collapse. The sampled drag positions stay clear of that boundary.
    val end = state.extent - state.minSecondary
    val requested = if (state.handled and points < state.minPrimary / 2) "first"
           else if (state.handled and points > end + state.minSecondary / 2) "second"
           else "expanded"
    val position = if (requested == "expanded") clamp(state, points) else visible(state, requested)
    update({ ...state, actual: requested, position: position,
      expandedPosition: if (requested == "expanded") position else state.expandedPosition,
      chosenIn: if (requested == "expanded") state.extent else state.chosenIn }, "dragTo"),
  }
  action endDrag(accept) = all {
    state.dragging,
    val request = if (state.handled and state.actual != state.wants) state.actual else ""
    val wants = if (accept and request != "") request else state.wants
    state' = { ...state, dragging: false, wants: wants, actual: wants,
      position: visible(state, wants), source: "endDrag", emitted: request },
  }
  action engineSetCollapsed(wanted) = all {
    state.mounted,
    update({ ...state, wants: wanted, actual: wanted, position: visible(state, wanted) }, "engineSetCollapsed"),
  }
  action resize(extent) = all {
    state.mounted, not(state.dragging),
    val sized = { ...state, extent: extent }
    update({ ...sized, position: visible(sized, sized.actual) }, "resize"),
  }
  action restoreSaved(position) = all {
    not(state.mounted), state.saved < 0,
    update({ ...state, saved: position }, "restoreSaved"),
  }
  action finish = all {
    not(state.dragging),
    val positioned = if (state.mounted) state else {
      ...state, mounted: true, openings: if (state.saved < 0) 1 else 0,
      expandedPosition: if (state.saved < 0) 260 else state.saved,
    }
    update({ ...positioned, actual: positioned.wants, position: visible(positioned, positioned.wants) }, "finish"),
  }
  action step = any {
    finish,
    nondet saved = Set(200, 350).oneOf()
    restoreSaved(saved),
    nondet handled = Set(true, false).oneOf()
    beginDrag(handled),
    nondet points = Set(-30, 30, 100, 240, 460, 650).oneOf()
    dragTo(points),
    nondet accept = Set(true, false).oneOf()
    endDrag(accept),
    nondet wanted = collapsed.oneOf()
    engineSetCollapsed(wanted),
    nondet extent = Set(87, 260, 320, 460, 600, 800).oneOf()
    resize(extent),
  }

  val invActualIsEngine = state.dragging or state.actual == state.wants
  val invNoEcho = state.source == "endDrag" or state.emitted == ""
  val invUserCollapseNeedsHandler = state.handled or ((state.actual == state.wants or state.actual == "expanded") and state.emitted == "")
  val invPositionInBounds = not(state.mounted) or state.actual != "expanded" or state.position == clamp(state, state.position)
  val invOpeningOnce = state.openings <= 1 and (state.saved < 0 or state.openings == 0)
  val allInvariants = and {
    invActualIsEngine, invNoEcho, invUserCollapseNeedsHandler, invPositionInBounds, invOpeningOnce,
  }

  run dragPastMinimumCollapsesTest = init.then(finish).then(beginDrag(true)).then(dragTo(-30))
    .expect(state.actual == "first" and state.wants == "expanded" and allInvariants)
    .then(endDrag(true)).expect(state.wants == "first" and state.emitted == "first" and allInvariants)
  run appKeepsPaneOpenTest = init.then(finish).then(beginDrag(true)).then(dragTo(650))
    .then(endDrag(false)).expect(state.emitted == "second" and state.position == 260 and allInvariants)
  run collapseDuringDragTest = init.then(finish).then(beginDrag(true)).then(dragTo(240))
    .then(engineSetCollapsed("second")).expect(state.actual == "second" and allInvariants)
    .then(endDrag(false)).then(engineSetCollapsed("expanded"))
    .expect(state.position == 240 and state.emitted == "" and allInvariants)
  run resizeBelowMinimumsTest = init.then(restoreSaved(350)).then(finish).then(resize(87))
    .expect(state.position == 87 and allInvariants).then(resize(600)).then(finish)
    .expect(state.position == 350 and allInvariants)
  run firstPaneKeepsItsMinimumTest = init.then(finish).then(resize(260))
    .expect(state.position == 140 and allInvariants).then(resize(600))
    .expect(state.position == 260 and allInvariants)
  run dragInNarrowSplitStaysTest = init.then(finish).then(resize(260)).then(beginDrag(false)).then(dragTo(30))
    .then(endDrag(false)).expect(state.position == 30 and allInvariants)
    .then(engineSetCollapsed("first")).then(engineSetCollapsed("expanded")).expect(state.position == 30 and allInvariants)
    .then(resize(320)).expect(state.position == 140 and allInvariants)
    .then(resize(260)).expect(state.position == 30 and allInvariants)
}
