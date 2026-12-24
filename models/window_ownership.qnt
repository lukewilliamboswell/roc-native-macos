// WindowHost's alert lifetimes and the normal AppKit sheet queue.
// A critical alert can interrupt a sheet in AppKit. The queue here covers
// ordinary alerts; ending either kind uses the same presentation identity.
module window_ownership_rules {
  const MAX_ALERTS: int
  const WINDOW_COUNT: int
  const MAX_WINDOWS: int

  type Slot = { owner: int, id: int, phase: str, submitted: bool, pending: bool }
  type Sheet = { owner: int, id: int, phase: str, submitted: bool }
  type End = { owner: int, sheet: int }
  type PageSheets = {
    sheets: List[Sheet], mounted: Set[int], live: Set[int], sequence: int,
    pending: Set[int], lastCancel: int, lastKey: int, keyOwner: int, keySheet: int,
    syncPending: bool, ends: List[End],
  }
  type QuitState = {
    mounted: Set[int], edited: Set[int], dots: Set[int], handlers: Set[int], covered: Set[int],
    guardOn: bool, key: int, pending: int, holding: bool, saving: bool, applying: bool,
    queued: List[int], dispatched: int, decision: str, target: int, exited: bool,
    // The window that the held quit has asked, the last one that it was to ask, and
    // those that the person has answered for. `passes` when the page let the quit go on,
    // and `acted` when the person did something since the last question.
    asked: int, last: int, answered: Set[int], passes: bool, acted: bool,
    // The windows with changes that ended without an answer.
    lost: Set[int],
    holds: int, allowed: int, refused: int, autoRefused: bool,
  }

  val initialQuit = {
    mounted: windows, edited: Set(), dots: Set(), handlers: windows, covered: Set(),
    guardOn: false, key: 1, pending: 0, holding: false, saving: false, applying: false,
    queued: List(), dispatched: 0, decision: "", target: 0, exited: false, asked: 0, last: 0, answered: Set(), passes: false, acted: false, lost: Set(),
    holds: 0, allowed: 0, refused: 0, autoRefused: false,
  }

  // A window without a close handler can't ask, so its changes hold nothing.
  pure def unanswered(q: QuitState): Set[int] =
    q.edited.intersect(q.mounted).intersect(q.handlers).exclude(q.answered)

  pure def replyToTerminate(q: QuitState, allow: bool): QuitState = {
    val reply = if (q.holding) 1 else 0
    { ...q, pending: 0, holding: false, asked: 0, last: 0, answered: Set(), passes: false, acted: false,
      lost: if (allow) unanswered(q) else q.lost,
      allowed: q.allowed + (if (allow) reply else 0), refused: q.refused + (if (allow) 0 else reply),
      mounted: if (allow) Set() else q.mounted, covered: if (allow) Set() else q.covered,
      queued: if (allow) List() else q.queued, exited: q.exited or allow }
  }

  pure def canDispatch(q: QuitState, owner: int): bool =
    not(q.exited) and q.mounted.contains(owner) and q.handlers.contains(owner) and not(q.covered.contains(owner))

  pure def windowShouldClose(q: QuitState, owner: int): QuitState =
    if (q.exited or not(q.mounted.contains(owner)) or q.covered.contains(owner)) q
    else if (not(q.handlers.contains(owner))) { ...q, mounted: q.mounted.exclude(Set(owner)) }
    else if (q.applying) { ...q, queued: q.queued.append(owner) }
    else { ...q, dispatched: owner }

  pure def applicationShouldTerminate(q: QuitState): QuitState = {
    val asksForGuard = q.guardOn and not(q.passes) and q.last == 0 and
      q.edited.intersect(q.mounted).exclude(q.answered).size() == 0
    val eligible = if (asksForGuard) q.mounted.intersect(q.handlers) else unanswered(q)
    val first = eligible.fold(0, (best, id) => if (best == 0 or id < best) id else best)
    val target = if (eligible.contains(q.key)) q.key else first
    val forgets = { ...q, last: 0, answered: Set(), passes: false, acted: false, decision: "cancel" }
    if (q.exited) { ...q, decision: "now" }
    else if (q.holding) { ...q, decision: "cancel" }
    else if (target == 0)
      if (q.guardOn and q.last != 0 and not(q.passes)) forgets else { ...replyToTerminate(q, true), decision: "now" }
    else if (q.covered.contains(target)) forgets
    else { ...q, last: target, acted: false, pending: target, holding: true, holds: q.holds + 1, decision: "later", target: target }
  }

  pure def dispatchCloseRequest(q: QuitState): QuitState = {
    val owner = q.pending
    if (owner == 0 or q.exited) q
    else if (canDispatch(q, owner)) { ...q, pending: 0, dispatched: owner, asked: owner }
    else replyToTerminate(q, false)
  }

  // The window that was asked has closed or has its answer. The same reply is still
  // outstanding, and it goes to the next window or to AppKit.
  pure def decideAgain(q: QuitState): QuitState = {
    val decided = applicationShouldTerminate({ ...q, holding: false, asked: 0 })
    if (decided.decision == "later") { ...decided, holds: q.holds }
    else { ...replyToTerminate(q, decided.decision == "now"), decision: decided.decision, autoRefused: decided.decision == "cancel" }
  }

  // The page lets the quit go on. In the turn of what the person did in a window, that
  // answers for this window. A later one, with 0, answers for nothing. If the person did
  // nothing since the question, to ask again could go on for ever.
  pure def goOn(q: QuitState, owner: int): QuitState = {
    val a = { ...q, answered: q.answered.union(q.mounted.intersect(Set(owner))), passes: true,
      acted: q.acted or q.mounted.contains(owner) }
    if (unanswered(a).size() == 0) { ...replyToTerminate(a, true), decision: "now" }
    else if (a.holding and not(a.acted) and unanswered(a).contains(a.last)) { ...replyToTerminate(a, false), decision: "cancel" }
    else if (a.holding) decideAgain({ ...a, pending: 0 })
    else applicationShouldTerminate(a)
  }

  pure def turnSettles(q: QuitState): QuitState =
    if (q.applying or q.exited) q
    else if (q.mounted.size() == 0) replyToTerminate(q, true)
    else if (q.holding and q.pending == 0 and q.queued.length() == 0 and q.covered.size() == 0 and not(q.saving))
      if (not(q.mounted.contains(q.asked))) decideAgain(q) else { ...replyToTerminate(q, false), autoRefused: true }
    else q

  pure def change(q0: QuitState, op: str, owner: int): QuitState = {
    val q = { ...q0, dispatched: 0, decision: "", target: 0, autoRefused: false }
    if (op == "quit") applicationShouldTerminate(q)
    else if (q.exited) q
    else if (op == "close") windowShouldClose(q, owner)
    else if (op == "guard") { ...q, guardOn: owner != 0 }
    else if (op == "handler") { ...q, handlers: q.handlers.exclude(Set(owner)) }
    else if (op == "edited") { ...q, answered: if (q.edited.contains(owner)) q.answered else q.answered.exclude(Set(owner)), edited: q.edited.union(Set(owner)), dots: q.dots.union(Set(owner)) }
    else if (op == "type" and q.mounted.contains(owner))
      { ...q, acted: true, answered: q.answered.exclude(Set(owner)), edited: q.edited.union(Set(owner)), dots: q.dots.union(Set(owner)) }
    else if (op == "key") { ...q, key: owner }
    else if (op == "unmount") { ...q, mounted: q.mounted.exclude(Set(owner)), covered: q.covered.exclude(Set(owner)) }
    else if (op == "cover" and q.mounted.contains(owner)) { ...q, covered: q.covered.union(Set(owner)) }
    else if (op == "uncover") { ...q, covered: q.covered.exclude(Set(owner)) }
    else if (op == "ask") dispatchCloseRequest(q)
    else if (op == "save") { ...q, saving: true }
    else if (op == "saved") { ...q, saving: false }
    else if (op == "cancel") replyToTerminate(q, false)
    else if (op == "reload") { ...replyToTerminate(q, false), guardOn: false }
    else if (op == "continueQuit") goOn(q, owner)
    else if (op == "quitAnyway" and q.holding and q.pending == 0 and q.mounted.contains(q.last)) { ...q, answered: q.answered.union(Set(q.last)), passes: true }
    else if (op.in(Set("fatal", "specEnd"))) { ...replyToTerminate(q, true), lost: Set(), decision: "now" }
    else if (op == "begin") { ...q, applying: true }
    else if (op == "end") { ...q, applying: false }
    else if (op == "drain" and not(q.applying) and q.queued.length() > 0) {
      val queuedOwner = q.queued[0]
      { ...q, queued: q.queued.tail(), dispatched: if (canDispatch(q, queuedOwner)) queuedOwner else 0 }
    }
    else if (op == "settle") turnSettles(q)
    else q
  }

  action changeQuit(op, owner) = state' = { ...state, quit: change(state.quit, op, owner) }

  val invLegacyLastWindowEndsApp = and {
    state.quit.exited implies state.quit.mounted.size() == 0,
    not(state.quit.applying) implies (turnSettles(state.quit).exited == (state.quit.mounted.size() == 0)),
  }
  val invNoDispatchAfterExit = state.quit.exited implies state.quit.dispatched == 0
  val invNoCloseRequestUnderSheet = state.quit.dispatched == 0 or not(state.quit.covered.contains(state.quit.dispatched))
  val invQuitHeldOnlyWithGuardAndHandler = state.quit.decision == "later" implies
    ((state.quit.guardOn or state.quit.edited.contains(state.quit.target)) and state.quit.handlers.contains(state.quit.target) and state.quit.holding)
  val invLegacyQuitRoutesToEditedWindow =
    (state.quit.decision == "later" and state.quit.edited.intersect(state.quit.mounted).size() > 0)
      implies state.quit.edited.contains(state.quit.target)
  val invEditedDotMatchesWindow = state.quit.edited == state.quit.dots
  val invLegacyTerminateReplyBalanced = state.quit.holds == state.quit.allowed + state.quit.refused +
      (if (state.quit.holding) 1 else 0) and (state.quit.autoRefused implies not(state.quit.saving))
  // Only a fatal error and the end of a spec go past a window with changes.
  val invNoEditGoesUnanswered = state.quit.lost == Set()
  val invForcedQuitNeverHeld = Set("fatal", "specEnd").forall(op => {
    val forced = change(state.quit, op, 0)
    forced.exited and not(forced.holding)
  })

  // The top-level table shares the trace with the presentation and quit
  // models above and below, which also exercise their single-window races.
  type OwnedWindow = {
    declaration: int, windowID: int, generation: int, edited: bool, sheet: bool, alert: bool,
    // The person entered something in the sheet.
    typed: bool,
    // `hidden` is what the page asks for, and `shown` whether the window is on the
    // screen, in the Dock or behind a tab. A window under a sheet hides after it.
    hidden: bool, shown: bool,
  }
  type WindowEvent = { kind: str, windowID: int, generation: int }
  type Teardown = { windowID: int, kind: str }
  type Ownership = {
    mode: str, initialMode: str, modeAccepted: bool, mounted: List[OwnedWindow],
    sequence: int, mainWindow: int, activated: int, lastMain: int, settled: bool, exited: bool,
    queued: List[WindowEvent], attempted: WindowEvent, delivered: WindowEvent,
    teardown: List[Teardown], dirtyWindows: Set[int], dirtyBeforeSync: Set[int], measured: List[int],
    guardOn: bool, terminationPending: bool, pendingAsk: WindowEvent,
    // The window that the held quit has asked, the last one that it was to ask, and
    // those that the person has answered for. `passes` when the page let the quit go on,
    // and `acted` when the person did something since the last question.
    asked: int, last: int, answered: Set[int], passes: bool, acted: bool,
    // The windows with changes that ended without an answer.
    lost: Set[int],
    decision: str, target: int, holds: int, allowed: int, refused: int,
  }

  val modes = Set("Bare", "SingleWindow", "MultiWindow")
  val declarations = 1.to(MAX_WINDOWS)
  val noEvent = { kind: "", windowID: 0, generation: 0 }
  val initialOwnership: Ownership = {
    mode: "", initialMode: "", modeAccepted: true, mounted: List(), sequence: 0,
    mainWindow: 0, activated: 0, lastMain: 0, settled: false, exited: false,
    queued: List(), attempted: noEvent, delivered: noEvent,
    teardown: List(), dirtyWindows: Set(), dirtyBeforeSync: Set(), measured: List(),
    guardOn: false, terminationPending: false, pendingAsk: noEvent,
    asked: 0, last: 0, answered: Set(), passes: false, acted: false, lost: Set(), decision: "", target: 0, holds: 0, allowed: 0, refused: 0,
  }
  val ownership = state.ownership
  val nextOwnership = { ...ownership, attempted: noEvent, delivered: noEvent, decision: "", target: 0 }
  val liveDeclarations = ownership.mounted.foldl(Set(), (ids, w) => ids.union(Set(w.declaration)))
  val canChangeWindows = ownership.mode != "" and not(ownership.exited)

  pure def owned(o: Ownership, declaration: int): OwnedWindow =
    o.mounted.select(w => w.declaration == declaration)[0]

  pure def event(w: OwnedWindow, kind: str): WindowEvent =
    { kind: kind, windowID: w.windowID, generation: w.generation }

  pure def sameWindow(w: OwnedWindow, e: WindowEvent): bool =
    w.windowID == e.windowID and w.generation == e.generation

  // A sheet waits while its window is hidden, so it covers nothing then.
  pure def covered(w: OwnedWindow): bool = w.shown and (w.sheet or w.alert)

  pure def follow(w: OwnedWindow): OwnedWindow = { ...w, shown: not(w.hidden) or covered(w) }

  // The window that the person sees next, when the main one goes.
  pure def firstShown(windows: List[OwnedWindow]): int = {
    val shown = windows.select(w => w.shown)
    if (shown.length() == 0) 0 else shown[0].windowID
  }

  pure def liveEvent(o: Ownership, e: WindowEvent): bool =
    o.mounted.select(w => sameWindow(w, e) and
      (e.kind != "close-request" or not(covered(w)))).length() > 0

  pure def mount(o: Ownership, declaration: int): Ownership = {
    val id = o.sequence + 1
    val w = { declaration: declaration, windowID: id, generation: id, edited: false, sheet: false, alert: false, typed: false, hidden: false, shown: true }
    { ...o, sequence: id, mounted: o.mounted.append(w),
      mainWindow: if (o.mainWindow == 0) id else o.mainWindow,
      settled: false, dirtyWindows: o.dirtyWindows.union(Set(id)) }
  }

  pure def remove(o: Ownership, w: OwnedWindow): Ownership = {
    val id = w.windowID
    val remaining = o.mounted.select(other => other.windowID != id)
    val endedAlert = if (w.alert) o.teardown.append({ windowID: id, kind: "alert" }) else o.teardown
    val endedSheet = if (w.sheet) endedAlert.append({ windowID: id, kind: "sheet" }) else endedAlert
    { ...o, mounted: remaining, settled: false, dirtyWindows: o.dirtyWindows.exclude(Set(id)),
      activated: if (o.activated == id) 0 else o.activated,
      lastMain: if (o.lastMain == id) 0 else o.lastMain,
      mainWindow: if (o.mainWindow != id) o.mainWindow else firstShown(remaining),
      teardown: endedSheet.append({ windowID: id, kind: "window" }) }
  }

  // The content of a bare root has no close handler.
  pure def unansweredWindows(o: Ownership): List[OwnedWindow] =
    o.mounted.select(w => o.mode != "Bare" and w.edited and not(o.answered.contains(w.windowID)) or w.typed)

  pure def reply(o: Ownership, allow: bool): Ownership = {
    val count = if (o.terminationPending) 1 else 0
    val remaining = if (allow) o.mounted.foldl(o, remove) else o
    { ...remaining, terminationPending: false, pendingAsk: noEvent, asked: 0, last: 0, answered: Set(), passes: false, acted: false,
      lost: if (allow) unansweredWindows(o).foldl(Set(), (ids, w) => ids.union(Set(w.windowID))) else o.lost,
      allowed: o.allowed + (if (allow) count else 0), refused: o.refused + (if (allow) 0 else count),
      queued: if (allow) List() else o.queued, exited: allow, settled: allow or o.settled }
  }

  action updateOwnership(o: Ownership): bool =
    state' = { ...state, ownership: o }

  // One batch and its sync: the window follows the page, and one that leaves the
  // screen is no longer the main one.
  action updateWindow(changed: OwnedWindow): bool = {
    val w = follow(changed)
    val now = ownership.mounted.foldl(List(), (items, current) => items.append(if (current.windowID == w.windowID) w else current))
    val activated = if (not(w.shown) and ownership.activated == w.windowID) 0 else ownership.activated
    val lastMain = if (not(w.shown) and ownership.lastMain == w.windowID) 0 else ownership.lastMain
    updateOwnership({ ...nextOwnership, mounted: now, activated: activated, lastMain: lastMain,
      mainWindow: if (lastMain == 0) firstShown(now) else lastMain })
  }

  action startWindows(mode) = all {
    ownership.mode == "",
    val first = mount({ ...nextOwnership, mode: mode, initialMode: mode }, 1)
    updateOwnership(if (mode == "MultiWindow") mount(first, 2) else first),
  }

  action selectMode(mode) = all {
    canChangeWindows,
    updateOwnership({ ...nextOwnership, modeAccepted: ownership.mode == mode }),
  }

  action mountWindow(declaration) = all {
    canChangeWindows, ownership.mode == "MultiWindow", not(liveDeclarations.contains(declaration)),
    updateOwnership(mount(nextOwnership, declaration)),
  }

  action unmountWindow(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    updateOwnership(remove(nextOwnership, owned(ownership, declaration))),
  }

  action windowDidBecomeMain(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration), owned(ownership, declaration).shown,
    val w = owned(ownership, declaration)
    val queued = if (ownership.activated == w.windowID) ownership.queued
      else ownership.queued.append(event(w, "activate"))
    updateOwnership({ ...nextOwnership, mainWindow: w.windowID, activated: w.windowID, lastMain: w.windowID, queued: queued }),
  }

  // Another app comes to the front, or another window. The main window stays the one
  // that commands are for.
  action resignMain(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val w = owned(ownership, declaration)
    updateOwnership({ ...nextOwnership, activated: if (ownership.activated == w.windowID) 0 else ownership.activated }),
  }

  action close(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration), owned(ownership, declaration).shown,
    val w = owned(ownership, declaration)
    updateOwnership(if (covered(w)) nextOwnership
      else if (ownership.mode == "Bare") remove(nextOwnership, w)
      else { ...nextOwnership, queued: ownership.queued.append(event(w, "close-request")) }),
  }

  action queueNewTab(declaration, correctGeneration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val e = event(owned(ownership, declaration), "new-tab")
    val queued = if (correctGeneration) e else { ...e, generation: e.generation + 1 }
    updateOwnership({ ...nextOwnership, queued: ownership.queued.append(queued) }),
  }

  action dispatchWindowEvent = all {
    canChangeWindows, ownership.queued.length() > 0,
    val e = ownership.queued[0]
    updateOwnership({ ...nextOwnership, queued: ownership.queued.tail(), attempted: e,
      delivered: if (liveEvent(ownership, e)) e else noEvent }),
  }

  action dispatchActivate = all {
    ownership.queued.length() > 0, ownership.queued[0].kind == "activate", dispatchWindowEvent,
  }

  action setWindowEdited(declaration, edited) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val w = owned(ownership, declaration)
    updateOwnership({ ...nextOwnership,
      answered: if (edited and not(w.edited)) ownership.answered.exclude(Set(w.windowID)) else ownership.answered,
      mounted: ownership.mounted.foldl(List(), (ws, o) => ws.append(if (o.windowID == w.windowID) { ...o, edited: edited } else o)) }),
  }

  action setWindowHidden(declaration, hidden) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    updateWindow({ ...owned(ownership, declaration), hidden: hidden }),
  }

  action sheet(declaration, show) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val w = owned(ownership, declaration)
    updateWindow({ ...w, sheet: show, typed: show and w.typed }),
  }

  action typeInSheet(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val w = owned(ownership, declaration)
    all { w.sheet, w.shown, not(w.alert), updateWindow({ ...w, typed: true }) },
  }

  action alert(declaration, show) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    updateWindow({ ...owned(ownership, declaration), alert: show }),
  }

  action dirtyWindow(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val id = owned(ownership, declaration).windowID
    updateOwnership({ ...nextOwnership, dirtyWindows: ownership.dirtyWindows.union(Set(id)) }),
  }

  action syncWindows = all {
    canChangeWindows,
    val measured = ownership.mounted.select(w => w.shown and ownership.dirtyWindows.contains(w.windowID)).foldl(List(), (ids, w) => ids.append(w.windowID))
    val waiting = ownership.mounted.select(w => not(w.shown)).foldl(Set(), (ids, w) => ids.union(Set(w.windowID)))
    updateOwnership({ ...nextOwnership, dirtyBeforeSync: ownership.dirtyWindows.exclude(waiting), measured: measured,
      dirtyWindows: ownership.dirtyWindows.intersect(waiting) }),
  }

  action guardQuit(guarded) = all {
    canChangeWindows, updateOwnership({ ...nextOwnership, guardOn: guarded }),
  }

  pure def decideQuit(o: Ownership): Ownership = {
    val edited = o.mounted.select(w => w.edited and not(o.answered.contains(w.windowID)))
    val asksForGuard = o.guardOn and not(o.passes) and o.last == 0 and edited.length() == 0
    val eligible = if (o.mode == "Bare") List() else if (asksForGuard) o.mounted else edited
    val main = eligible.select(w => w.windowID == o.mainWindow)
    val typed = o.mounted.select(w => w.typed)
    val mainTyped = typed.select(w => w.windowID == o.mainWindow)
    val forgets = { ...o, last: 0, answered: Set(), passes: false, acted: false, decision: "cancel" }
      if (o.terminationPending) { ...o, decision: "cancel" }
      // The window with what the person entered comes to the front, guarded or not.
      else if (typed.length() > 0)
        { ...forgets, target: if (mainTyped.length() > 0) mainTyped[0].windowID else typed[0].windowID }
      else if (eligible.length() == 0)
        if (o.guardOn and o.last != 0 and not(o.passes)) forgets else { ...reply(o, true), decision: "now" }
      else {
        val w = if (main.length() > 0) main[0] else eligible[0]
        if (covered(w)) { ...forgets, target: w.windowID }
        else { ...o, last: w.windowID, acted: false, terminationPending: true, pendingAsk: event(w, "close-request"),
          decision: "later", target: w.windowID, holds: o.holds + 1 }
      }
  }

  action quit = all { canChangeWindows, updateOwnership(decideQuit(nextOwnership)) }

  // The window that was asked has closed or has its answer. The same reply is still
  // outstanding, and it goes to the next window or to AppKit.
  pure def decideWindowsAgain(o: Ownership): Ownership = {
    val decided = decideQuit({ ...o, terminationPending: false, asked: 0 })
    if (decided.decision == "later") { ...decided, holds: o.holds }
    else { ...reply(o, decided.decision == "now"), decision: decided.decision, target: decided.target }
  }

  action dispatchQuit = all {
    canChangeWindows, ownership.pendingAsk != noEvent,
    val e = ownership.pendingAsk
    updateOwnership({ ...(if (liveEvent(ownership, e)) nextOwnership else reply(nextOwnership, false)),
      attempted: e, delivered: if (liveEvent(ownership, e)) e else noEvent, pendingAsk: noEvent,
      asked: if (liveEvent(ownership, e)) e.windowID else 0 }),
  }

  action cancelQuit = all {
    canChangeWindows, ownership.terminationPending,
    updateOwnership(reply(nextOwnership, false)),
  }

  pure def goOnWith(o: Ownership, ids: Set[int]): Ownership = {
    val a = { ...o, answered: o.answered.union(ids), passes: true, acted: o.acted or ids != Set() }
    val repeats = a.mounted.select(w => w.windowID == a.last and w.edited and not(a.answered.contains(w.windowID))).length() > 0
    if (unansweredWindows(a).length() == 0) { ...reply(a, true), decision: "now" }
    else if (a.terminationPending and not(a.acted) and repeats) { ...reply(a, false), decision: "cancel" }
    else if (a.terminationPending) decideWindowsAgain({ ...a, pendingAsk: noEvent })
    else decideQuit(a)
  }

  // The page lets the quit go on in the turn of what the person did in this window.
  action continueQuit(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    updateOwnership(goOnWith(nextOwnership, Set(owned(ownership, declaration).windowID))),
  }

  // It does so later, such as when a file has been written.
  action continueLater = all {
    canChangeWindows, ownership.mounted.length() > 0, updateOwnership(goOnWith(nextOwnership, Set())),
  }

  // The person quits although what the asked window saves is lost.
  action quitAnyway = all {
    canChangeWindows, ownership.terminationPending, ownership.pendingAsk == noEvent,
    ownership.mounted.select(w => w.windowID == ownership.last).length() > 0,
    updateOwnership({ ...nextOwnership, answered: ownership.answered.union(Set(ownership.last)), passes: true }),
  }

  // The person changes something in the window, and the page marks it as edited.
  action editWindow(declaration) = all {
    canChangeWindows, liveDeclarations.contains(declaration),
    val id = owned(ownership, declaration).windowID
    updateOwnership({ ...nextOwnership, acted: true, answered: ownership.answered.exclude(Set(id)),
      mounted: ownership.mounted.foldl(List(), (ws, w) => ws.append(if (w.windowID == id) { ...w, edited: true } else w)) }),
  }

  action settleWindows = all {
    canChangeWindows,
    val o = nextOwnership
    val asked = o.mounted.select(w => w.windowID == o.asked)
    // A question in a window that stays hidden is seen by nobody, so it holds no quit.
    val blocked = asked.select(covered).length() > 0
    val result = if (o.mounted.length() == 0) reply(o, true)
      else if (o.terminationPending and o.pendingAsk == noEvent and o.queued.length() == 0 and not(blocked))
        if (asked.length() == 0) decideWindowsAgain(o) else reply(o, false)
      else o
    updateOwnership({ ...result, settled: true }),
  }

  action reload = all {
    canChangeWindows, ownership.mounted.length() > 0,
    val closed = ownership.mounted.foldl(nextOwnership, remove)
    // AppKit callbacks already posted before retirement can arrive late.
    val reopened = ownership.mounted.foldl(reply(closed, false), (o, w) => mount(o, w.declaration))
    updateOwnership({ ...reopened, guardOn: false }),
  }

  val invModeNeverChanges = ownership.mode == ownership.initialMode
  val invWindowIDsMonotonic = ownership.mounted.length() <= MAX_WINDOWS and
    ownership.mounted.indices().forall(i => {
      val w = ownership.mounted[i]
      w.windowID > 0 and w.windowID <= ownership.sequence and
        ownership.mounted.indices().forall(j => i < j implies w.windowID < ownership.mounted[j].windowID)
    })
  val invLastWindowEndsApp = ownership.settled implies
    (ownership.exited == (ownership.mounted.length() == 0))
  val invMainIsLive = if (firstShown(ownership.mounted) == 0) ownership.mainWindow == 0
    else ownership.mounted.select(w => w.windowID == ownership.mainWindow and w.shown).length() == 1
  val invShownFollowsPage = ownership.mounted.indices().forall(i => {
    val w = ownership.mounted[i]
    and { not(w.hidden) implies w.shown, (w.hidden and w.shown) implies (w.sheet or w.alert) }
  })
  // A delivery is checked against the table at that step, before further
  // changes to membership or modal state.
  val invEventsReachLiveWindowsOnly = ownership.delivered == noEvent or
    (ownership.delivered == ownership.attempted and liveEvent(ownership, ownership.delivered))
  val invSheetsFollowOwner = ownership.teardown.indices().forall(i =>
    ownership.teardown[i].kind == "window" implies ownership.teardown.indices().forall(j =>
      i < j implies ownership.teardown[i].windowID != ownership.teardown[j].windowID))
  val invOnlyDirtyWindowsMeasured = ownership.measured.foldl(Set(), (ids, id) => ids.union(Set(id))) ==
    ownership.dirtyBeforeSync
  val invQuitRoutesToEditedWindow =
    (ownership.decision == "later" and ownership.mounted.select(w => w.edited).length() > 0)
      implies ownership.mounted.select(w => w.windowID == ownership.target and w.edited).length() == 1
  // An answer lasts, so a quit ends after one for each window that has changes.
  val invAnsweredWindowIsNotAsked = ownership.pendingAsk == noEvent or not(ownership.answered.contains(ownership.pendingAsk.windowID))
  val invNoWindowEndsUnanswered = ownership.lost == Set()
  val invTerminateReplyBalanced = ownership.holds == ownership.allowed + ownership.refused +
    (if (ownership.terminationPending) 1 else 0)

  type State = {
    alerts: List[Slot], sequence: int, clicks: List[int], retired: bool, lastDelivery: int, syncPending: bool, sheet: PageSheets, quit: QuitState,
    ownership: Ownership,
  }
  var state: State

  val slots = 0.to(MAX_ALERTS - 1)
  val windows = 1.to(WINDOW_COUNT)
  val emptySlot = { owner: 0, id: 0, phase: "", submitted: false, pending: false }
  val empty = slots.fold(List(), (list, _) => list.append(emptySlot))
  val mounted = slots.filter(i => state.alerts[i].owner != 0)

  pure def waiting(owner: int, id: int): Slot =
    { ...emptySlot, owner: owner, id: id, phase: "Waiting" }
  pure def onScreen(alerts: List[Slot], owner: int): Set[int] =
    alerts.indices().filter(i => alerts[i].owner == owner and alerts[i].phase == "OnScreen")

  // Closing the visible sheet exposes the oldest submitted sheet on that owner.
  pure def promote(alerts: List[Slot], owner: int): List[Slot] = {
    val queued = alerts.indices().filter(i => alerts[i].owner == owner and
      alerts[i].phase == "Waiting" and alerts[i].submitted)
    val nextSheet = queued.fold(-1, (best, i) =>
      if (best == -1) i else if (alerts[i].id < alerts[best].id) i else best)
    if (nextSheet == -1 or onScreen(alerts, owner).size() > 0) alerts
    else alerts.replaceAt(nextSheet, { ...alerts[nextSheet], phase: "OnScreen" })
  }

  val emptySheet = { owner: 0, id: 0, phase: "Retired", submitted: false }
  val noSheets = slots.fold(List(), (list, _) => list.append(emptySheet))
  val initialSheets = {
    sheets: noSheets, mounted: Set(), live: windows, sequence: 0,
    pending: Set(), lastCancel: 0, lastKey: 0, keyOwner: 0, keySheet: 0,
    syncPending: false, ends: List(),
  }

  action init = state' = {
    alerts: empty, sequence: 0, clicks: List(0), retired: false, lastDelivery: 0, syncPending: false, sheet: initialSheets, quit: initialQuit,
    ownership: initialOwnership,
  }

  action mountAlert(alert, owner) = all {
    not(state.retired),
    state.alerts[alert].owner == 0,
    state.sheet.live.contains(owner),
    state' = { ...state, alerts: state.alerts.replaceAt(alert, waiting(owner, state.sequence + 1)),
      sequence: state.sequence + 1, clicks: state.clicks.append(0), lastDelivery: 0, syncPending: true },
  }

  action chooseButton(alert, presentation) = {
    val entry = state.alerts[alert]
    val live = entry.id == presentation and entry.phase == "OnScreen"
    val updated = { ...entry, phase: "Answered", pending: true }
    state' = { ...state, alerts: if (live) promote(state.alerts.replaceAt(alert, updated), entry.owner)
      else state.alerts, lastDelivery: 0 }
  }

  action dispatchAnswer(alert, presentation) = {
    val entry = state.alerts[alert]
    val live = entry.id == presentation and entry.pending
    state' = { ...state,
      alerts: if (live) state.alerts.replaceAt(alert, { ...entry, pending: false }) else state.alerts,
      clicks: if (live) state.clicks.replaceAt(presentation, state.clicks[presentation] + 1) else state.clicks,
      lastDelivery: if (live) presentation else 0,
      syncPending: state.syncPending or live,
    }
  }

  action unmountAlert(alert) = all {
    alert.in(mounted),
    state' = { ...state, alerts: promote(state.alerts.replaceAt(alert, emptySlot), state.alerts[alert].owner),
      lastDelivery: 0, syncPending: true },
  }

  action retire = {
    val sheets = 1.range(WINDOW_COUNT + 1).foldl(state.sheet, (p, owner) =>
      if (p.live.contains(owner)) closeOwner(p, owner) else p)
    all {
      not(state.retired),
      state' = { ...state, alerts: empty, retired: true, lastDelivery: 0, syncPending: false,
        sheet: { ...sheets, syncPending: false } },
    }
  }

  pure def presentAgain(s: State, alert: int): State =
    { ...s, alerts: s.alerts.replaceAt(alert, waiting(s.alerts[alert].owner, s.sequence + 1)),
      sequence: s.sequence + 1, clicks: s.clicks.append(0) }

  pure def presentAlert(entry: Slot): Slot =
    if (entry.phase == "Waiting") { ...entry, submitted: true } else entry

  // A completed batch leaves its sync phase even if a sheet failed to submit.
  // Schedule sync from tree changes and dispatched answers, independently of
  // the presentation records that the at-rest invariant checks.
  action finishSync(result: State): bool = all {
    state.syncPending,
    state' = { ...result, lastDelivery: 0, syncPending: false },
  }

  action sync = {
    val ready = 1.range(WINDOW_COUNT + 1).foldl(state, (s, owner) =>
      1.range(state.sequence + 1).foldl(s, (result, id) => {
        val answered = mounted.filter(i => state.alerts[i].owner == owner and state.alerts[i].id == id and
          state.alerts[i].phase == "Answered" and not(state.alerts[i].pending))
        answered.fold(result, (r, i) => presentAgain(r, i))
      }))
    val submitted = ready.alerts.foldl(List(), (list, entry) => list.append(presentAlert(entry)))
    finishSync({ ...ready, alerts: windows.fold(submitted, promote) })
  }

  pure def active(p: PageSheets, owner: int): int =
    p.sheets.indices().fold(0, (first, i) => {
      val sheet = p.sheets[i]
      if (sheet.owner != owner or not(sheet.submitted)) first
      else if (first == 0 or sheet.id < first) sheet.id else first
    })

  pure def promoteSheets(p: PageSheets): PageSheets = {
    val sheets = p.sheets.foldl(List(), (acc, sheet) =>
      acc.append(if (sheet.id == 0) sheet else {
        ...sheet, phase: if (active(p, sheet.owner) == sheet.id) "Attached" else "Waiting"
      }))
    { ...p, sheets: sheets, keySheet: active(p, p.keyOwner), lastKey: 0, lastCancel: 0 }
  }

  pure def removeSheet(p: PageSheets, slot: int): PageSheets = {
    val sheet = p.sheets[slot]
    promoteSheets({ ...p, sheets: p.sheets.replaceAt(slot, emptySheet),
      mounted: p.mounted.exclude(Set(slot)), syncPending: true,
      ends: p.ends.append({ owner: sheet.owner, sheet: sheet.id }) })
  }

  pure def closeOwner(p: PageSheets, owner: int): PageSheets = {
    val removed = 0.range(p.sequence).foldl(p, (r, index) => {
      val id = p.sequence - index
      val slots = r.mounted.filter(slot => r.sheets[slot].owner == owner and r.sheets[slot].id == id)
      slots.fold(r, removeSheet)
    })
    promoteSheets({ ...removed, live: p.live.exclude(Set(owner)), ends: removed.ends.append({ owner: owner, sheet: 0 }),
      keyOwner: if (p.keyOwner == owner) 0 else p.keyOwner })
  }

  action mountSheet(slot, owner) = {
    val p = state.sheet
    all {
      p.live.contains(owner),
      not(p.mounted.contains(slot)),
      state' = { ...state, sheet: { ...p, mounted: p.mounted.union(Set(slot)), syncPending: true,
        sequence: p.sequence + 1, lastCancel: 0,
        sheets: p.sheets.replaceAt(slot, { owner: owner, id: p.sequence + 1, phase: "Waiting", submitted: false }) } },
    }
  }

  action beginSheet = {
    val p = state.sheet
    val submitted = p.sheets.foldl(List(), (acc, sheet) => acc.append(
      if (sheet.id == 0) sheet else { ...sheet, submitted: true }))
    all {
      p.syncPending,
      state' = { ...state, sheet: promoteSheets({ ...p, sheets: submitted, syncPending: false }) },
    }
  }

  action cancelOperation(owner, id) = {
    val p = state.sheet
    val pending = if (id > 0 and active(p, owner) == id) p.pending.union(Set(id)) else p.pending
    state' = { ...state, sheet: { ...p, pending: pending, lastCancel: 0 } }
  }

  action dispatchCancel(id) = {
    val p = state.sheet
    val live = p.pending.contains(id) and p.mounted.exists(i => p.sheets[i].id == id)
    state' = { ...state, sheet: { ...p, pending: p.pending.exclude(Set(id)), lastCancel: if (live) id else 0 } }
  }

  action unmountSheet(slot) = all {
    state.sheet.mounted.contains(slot),
    state' = { ...state, sheet: removeSheet(state.sheet, slot) },
  }

  action unmountOwner(owner) = all {
    state.sheet.live.contains(owner),
    state' = { ...state, lastDelivery: 0, sheet: closeOwner(state.sheet, owner),
      alerts: state.alerts.foldl(List(), (acc, entry) => acc.append(if (entry.owner == owner) emptySlot else entry)) },
  }

  action keyDown(owner, target) = {
    val p = state.sheet
    val keySheet = active(p, owner)
    all {
      p.live.contains(owner),
      state' = { ...state, sheet: { ...p, keyOwner: owner, keySheet: keySheet,
        lastKey: if (target == keySheet) target + 1 else 0 } },
    }
  }

  action step = any {
    nondet mode = modes.oneOf()
    startWindows(mode),
    nondet mode = modes.oneOf()
    selectMode(mode),
    nondet declaration = declarations.exclude(liveDeclarations).oneOf()
    mountWindow(declaration),
    nondet declaration = liveDeclarations.oneOf()
    unmountWindow(declaration),
    nondet declaration = liveDeclarations.oneOf()
    windowDidBecomeMain(declaration),
    nondet declaration = liveDeclarations.oneOf()
    resignMain(declaration),
    nondet declaration = liveDeclarations.oneOf()
    close(declaration),
    nondet declaration = liveDeclarations.oneOf()
    nondet correctGeneration = Bool.oneOf()
    queueNewTab(declaration, correctGeneration),
    dispatchActivate, dispatchWindowEvent,
    nondet declaration = liveDeclarations.oneOf()
    nondet edited = Bool.oneOf()
    setWindowEdited(declaration, edited),
    nondet declaration = liveDeclarations.oneOf()
    nondet hidden = Bool.oneOf()
    setWindowHidden(declaration, hidden),
    nondet declaration = liveDeclarations.oneOf()
    nondet show = Bool.oneOf()
    sheet(declaration, show),
    nondet declaration = liveDeclarations.oneOf()
    typeInSheet(declaration),
    nondet declaration = liveDeclarations.oneOf()
    nondet show = Bool.oneOf()
    alert(declaration, show),
    nondet declaration = liveDeclarations.oneOf()
    dirtyWindow(declaration),
    syncWindows,
    nondet guarded = Bool.oneOf()
    guardQuit(guarded),
    // Explore guarded quits after windows have had a chance to change.
    all { ownership.guardOn, quit },
    dispatchQuit, cancelQuit, continueLater, quitAnyway,
    nondet declaration = liveDeclarations.oneOf()
    continueQuit(declaration),
    nondet declaration = liveDeclarations.oneOf()
    editWindow(declaration),
    settleWindows, reload,
    nondet op = Set("quit", "continueQuit", "quitAnyway", "type", "close", "guard", "handler", "edited", "key", "unmount", "cover", "uncover",
      "ask", "save", "saved", "cancel", "reload", "fatal", "specEnd", "begin", "end", "drain", "settle").oneOf()
    nondet owner = 0.to(WINDOW_COUNT).oneOf()
    all { not(state.quit.exited), changeQuit(op, owner) },
    nondet alert = slots.oneOf()
    nondet owner = windows.oneOf()
    mountAlert(alert, owner),
    sync,
    nondet alert = slots.oneOf()
    nondet presentation = Set(state.alerts[alert].id).oneOf()
    chooseButton(alert, presentation),
    nondet alert = slots.oneOf()
    nondet presentation = Set(state.alerts[alert].id).oneOf()
    dispatchAnswer(alert, presentation),
    nondet alert = slots.oneOf()
    nondet presentation = 0.to(state.sequence).oneOf()
    chooseButton(alert, presentation),
    nondet alert = slots.oneOf()
    nondet presentation = 0.to(state.sequence).oneOf()
    dispatchAnswer(alert, presentation),
    nondet alert = slots.oneOf()
    unmountAlert(alert),
    nondet slot = slots.oneOf()
    nondet owner = state.sheet.live.oneOf()
    mountSheet(slot, owner),
    beginSheet,
    nondet owner = state.sheet.live.oneOf()
    nondet id = Set(active(state.sheet, owner)).oneOf()
    cancelOperation(owner, id),
    nondet id = state.sheet.pending.oneOf()
    dispatchCancel(id),
    nondet slot = state.sheet.mounted.oneOf()
    unmountSheet(slot),
    nondet owner = state.sheet.live.oneOf()
    all { state.sheet.sequence >= 2, unmountOwner(owner) },
    nondet owner = state.sheet.live.oneOf()
    nondet target = Set(0, active(state.sheet, owner)).oneOf()
    keyDown(owner, target),
    all { state.sequence >= 3, retire },
  }

  val invOneAnswerPerPresentation = state.clicks.indices().forall(i => state.clicks[i] <= 1)
  val invNoAnswerAfterUnmount = state.lastDelivery == 0 or
    (not(state.retired) and mounted.exists(i => state.alerts[i].id == state.lastDelivery and
      state.alerts[i].phase == "Answered"))
  val invOneSheetShownPerWindow = windows.forall(owner => {
    val shown = onScreen(state.alerts, owner)
    val queued = mounted.filter(i => state.alerts[i].owner == owner and state.alerts[i].phase == "Waiting" and
      state.alerts[i].submitted)
    shown.size() <= 1 and (queued.size() > 0 implies shown.size() == 1) and
      shown.forall(front => queued.forall(i => state.alerts[front].id < state.alerts[i].id))
  })
  val invNoOrphanedAlert = slots.forall(i => state.alerts[i].phase == "OnScreen" implies
    (not(state.retired) and state.alerts[i].owner.in(windows)))
  val atRest = not(state.syncPending) and mounted.forall(i => not(state.alerts[i].pending))
  val invAlertMatchesTreeAtRest = atRest implies slots.forall(i =>
    i.in(mounted) == (state.alerts[i].submitted and state.alerts[i].phase.in(Set("Waiting", "OnScreen"))))
  val invNoOrphanedSheet = state.sheet.sheets.indices().forall(i =>
    state.sheet.sheets[i].phase == "Attached" implies state.sheet.live.contains(state.sheet.sheets[i].owner))
  val invSheetEndsBeforeOwnerCloses = state.sheet.ends.indices().forall(i =>
    state.sheet.ends[i].sheet == 0 implies
      state.sheet.ends.indices().forall(j => j > i implies state.sheet.ends[i].owner != state.sheet.ends[j].owner))
  val invOneAttachedSheetPerWindow = state.sheet.live.forall(owner => {
    val attached = state.sheet.mounted.filter(i => state.sheet.sheets[i].owner == owner and
      state.sheet.sheets[i].phase == "Attached")
    attached.size() <= 1 and attached.forall(i => state.sheet.sheets[i].id == active(state.sheet, owner))
  })
  val invKeysStayInKeyWindow = state.sheet.lastKey == 0 or
    (state.sheet.live.contains(state.sheet.keyOwner) and state.sheet.lastKey == state.sheet.keySheet + 1)
  val invNoCancelAfterUnmount = state.sheet.lastCancel == 0 or
    state.sheet.mounted.exists(i => state.sheet.sheets[i].id == state.sheet.lastCancel)
  val invShownMatchesTreeAtRest = invAlertMatchesTreeAtRest and (not(state.sheet.syncPending) implies slots.forall(i =>
    state.sheet.mounted.contains(i) == (state.sheet.sheets[i].submitted and
      state.sheet.sheets[i].phase.in(Set("Waiting", "Attached")))))
  val allInvariants = and {
    invOneAnswerPerPresentation, invNoAnswerAfterUnmount, invOneSheetShownPerWindow,
    invNoOrphanedAlert, invShownMatchesTreeAtRest,
    invNoOrphanedSheet, invSheetEndsBeforeOwnerCloses, invOneAttachedSheetPerWindow,
    invKeysStayInKeyWindow, invNoCancelAfterUnmount,
    invLegacyLastWindowEndsApp, invNoDispatchAfterExit, invNoCloseRequestUnderSheet, invQuitHeldOnlyWithGuardAndHandler,
    invLegacyQuitRoutesToEditedWindow, invEditedDotMatchesWindow, invLegacyTerminateReplyBalanced, invForcedQuitNeverHeld, invNoEditGoesUnanswered,
    invModeNeverChanges, invWindowIDsMonotonic, invLastWindowEndsApp, invMainIsLive, invShownFollowsPage, invEventsReachLiveWindowsOnly,
    invSheetsFollowOwner, invOnlyDirtyWindowsMeasured, invQuitRoutesToEditedWindow, invAnsweredWindowIsNotAsked, invNoWindowEndsUnanswered, invTerminateReplyBalanced,
  }
}

module window_ownership {
  import window_ownership_rules(MAX_ALERTS = 3, WINDOW_COUNT = 2, MAX_WINDOWS = 3).*

  run twoWindowsDeclineThenAcceptTest = init.then(startWindows("MultiWindow"))
    .then(selectMode("SingleWindow")).expect(not(ownership.modeAccepted) and invModeNeverChanges)
    .then(close(2)).then(dispatchWindowEvent).then(settleWindows)
    .expect(liveDeclarations == Set(1, 2) and not(ownership.exited))
    .then(close(2)).then(dispatchWindowEvent).expect(ownership.delivered.windowID == 2)
    .then(unmountWindow(2)).then(settleWindows)
    .expect(allInvariants and liveDeclarations == Set(1) and not(ownership.exited))

  run closingLastWindowEndsAppTest = init.then(startWindows("MultiWindow"))
    .then(windowDidBecomeMain(2)).then(dispatchActivate).then(unmountWindow(1))
    .then(close(2)).then(dispatchWindowEvent).then(unmountWindow(2)).expect(not(ownership.exited))
    .then(settleWindows).expect(allInvariants and ownership.exited and ownership.mainWindow == 0)

  run windowRemovedWithCloseQueuedTest = init.then(startWindows("MultiWindow"))
    .then(close(2)).then(windowDidBecomeMain(2)).then(queueNewTab(2, true))
    .then(sheet(2, true)).then(alert(2, true)).then(unmountWindow(2)).then(mountWindow(2))
    .then(dispatchWindowEvent).expect(ownership.delivered == noEvent)
    .then(dispatchActivate).expect(ownership.delivered == noEvent)
    .then(dispatchWindowEvent).expect(ownership.delivered == noEvent)
    .then(queueNewTab(2, false)).then(dispatchWindowEvent).expect(ownership.delivered == noEvent)
    .then(queueNewTab(2, true)).then(dispatchWindowEvent)
    .expect(allInvariants and ownership.delivered.windowID == 3 and ownership.mainWindow == 1
      and ownership.teardown == List({ windowID: 2, kind: "alert" }, { windowID: 2, kind: "sheet" }, { windowID: 2, kind: "window" }))

  run heldQuitGoesToEditedWindowTest = init.then(startWindows("MultiWindow"))
    .then(windowDidBecomeMain(1)).then(dispatchActivate)
    .then(setWindowEdited(2, true)).then(guardQuit(true)).then(quit)
    .expect(ownership.target == 2 and ownership.decision == "later" and ownership.terminationPending)
    .then(dispatchQuit).expect(ownership.delivered.windowID == 2)
    .then(continueQuit(2))
    .expect(allInvariants and ownership.exited and ownership.holds == 1 and ownership.allowed == 1)

  run unrelatedSheetDoesNotHoldQuitTest = init.then(startWindows("MultiWindow"))
    .then(sheet(1, true)).then(setWindowEdited(2, true)).then(guardQuit(true)).then(quit)
    .then(dispatchQuit).then(settleWindows)
    .expect(allInvariants and ownership.refused == 1 and not(ownership.terminationPending))

  run untouchedSheetDoesNotStopQuitTest = init.then(startWindows("MultiWindow"))
    .then(sheet(1, true)).then(quit).expect(allInvariants and ownership.exited and ownership.decision == "now")

  run typedSheetKeepsAppTest = init.then(startWindows("MultiWindow"))
    .then(sheet(2, true)).then(typeInSheet(2)).then(quit)
    .expect(allInvariants and ownership.decision == "cancel" and ownership.target == 2 and not(ownership.exited))
    .then(sheet(2, false)).then(quit).expect(allInvariants and ownership.exited)

  run typedSheetEndsHeldQuitTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(guardQuit(true)).then(quit).then(dispatchQuit)
    .then(sheet(2, true)).then(typeInSheet(2)).then(unmountWindow(1)).then(settleWindows)
    .expect(allInvariants and ownership.refused == 1 and ownership.target == 2 and not(ownership.exited))

  run quitAsksEachChangedWindowTest = init.then(startWindows("MultiWindow")).then(mountWindow(3))
    .then(setWindowEdited(1, true)).then(setWindowEdited(2, true)).then(guardQuit(true)).then(quit)
    .then(dispatchQuit).expect(ownership.delivered.windowID == 1)
    .then(unmountWindow(1)).then(settleWindows)
    .expect(ownership.decision == "later" and ownership.target == 2 and ownership.holds == 1)
    .then(dispatchQuit).expect(ownership.delivered.windowID == 2)
    .then(unmountWindow(2)).then(guardQuit(false)).then(settleWindows)
    .expect(allInvariants and ownership.exited and ownership.holds == 1 and ownership.allowed == 1)

  run quitAsksAWindowThatOpenedMeanwhileTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(quit).then(dispatchQuit)
    .then(unmountWindow(1)).then(mountWindow(1)).then(setWindowEdited(1, true)).then(settleWindows)
    .expect(allInvariants and ownership.decision == "later" and ownership.target == 3)
    .then(dispatchQuit).then(continueQuit(1)).expect(allInvariants and ownership.exited and ownership.allowed == 1)

  run anAnswerIsForOneWindowTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(setWindowEdited(2, true)).then(quit).then(dispatchQuit)
    .then(continueQuit(1)).expect(ownership.decision == "later" and ownership.target == 2 and ownership.answered == Set(1))
    .then(dispatchQuit).then(cancelQuit).expect(ownership.answered == Set())
    .then(quit).expect(allInvariants and ownership.target == 1)

  run whatComesLaterTakesTheAnswerBackTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(setWindowEdited(2, true)).then(quit).then(dispatchQuit)
    .then(continueQuit(1)).then(editWindow(1)).then(dispatchQuit).then(continueQuit(2))
    .expect(allInvariants and ownership.decision == "later" and ownership.target == 1 and not(ownership.exited))

  run aPressInAnotherWindowAsksAgainTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(quit).then(dispatchQuit).then(continueQuit(2))
    .expect(allInvariants and ownership.decision == "later" and ownership.target == 1 and ownership.holds == 1)

  run markedAgainIsAskedAgainTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(setWindowEdited(2, true)).then(quit).then(dispatchQuit)
    .then(continueQuit(1)).then(setWindowEdited(1, false)).then(setWindowEdited(1, true)).then(dispatchQuit)
    .then(continueQuit(2)).expect(allInvariants and ownership.target == 1 and not(ownership.exited))

  run typedDuringTheSaveIsAskedAgainTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(quit).then(dispatchQuit).then(editWindow(1)).then(continueLater)
    .expect(allInvariants and ownership.decision == "later" and ownership.target == 1 and ownership.holds == 1)

  run aLaterCommandAnswersNothingTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(quit).then(dispatchQuit).then(continueLater)
    .expect(allInvariants and ownership.decision == "cancel" and ownership.refused == 1 and not(ownership.exited))

  run typedAfterQuitAnywayIsAskedAgainTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(quit).then(dispatchQuit).then(quitAnyway).then(editWindow(1)).then(continueLater)
    .expect(allInvariants and ownership.target == 1 and not(ownership.exited))
    .then(dispatchQuit).then(quitAnyway).then(continueLater).expect(allInvariants and ownership.exited)

  run withoutAQuitItAnswersForItsWindowTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(setWindowEdited(2, true)).then(continueQuit(1))
    .expect(ownership.decision == "later" and ownership.target == 2)
    .then(dispatchQuit).then(continueQuit(2)).expect(allInvariants and ownership.exited)

  run quitStaysWithoutAnotherChangedWindowTest = init.then(startWindows("MultiWindow"))
    .then(setWindowEdited(1, true)).then(guardQuit(true)).then(quit).then(dispatchQuit)
    .then(unmountWindow(1)).then(settleWindows)
    .expect(allInvariants and ownership.refused == 1 and not(ownership.exited))

  run hiddenWindowIsNotMainTest = init.then(startWindows("MultiWindow"))
    .then(windowDidBecomeMain(1)).then(setWindowHidden(1, true)).expect(ownership.mainWindow == 2 and ownership.activated == 0)
    .then(setWindowHidden(2, true)).then(settleWindows).expect(allInvariants and ownership.mainWindow == 0 and not(ownership.exited))
    .then(setWindowHidden(1, false)).expect(allInvariants and ownership.mainWindow == 1)

  run commandsFromAnotherAppTest = init.then(startWindows("MultiWindow"))
    .then(windowDidBecomeMain(2)).then(resignMain(2)).expect(allInvariants and ownership.mainWindow == 2 and ownership.activated == 0)
    .then(setWindowHidden(2, true)).expect(allInvariants and ownership.mainWindow == 1)
    .then(setWindowHidden(2, false)).expect(allInvariants and ownership.mainWindow == 1)

  run hidingWaitsForSheetTest = init.then(startWindows("MultiWindow"))
    .then(sheet(1, true)).then(setWindowHidden(1, true)).expect(owned(ownership, 1).shown)
    .then(sheet(1, false)).expect(allInvariants and not(owned(ownership, 1).shown))
    .then(sheet(1, true)).expect(allInvariants and not(owned(ownership, 1).shown))

  run hiddenWindowIsMeasuredOnReturnTest = init.then(startWindows("MultiWindow")).then(syncWindows)
    .then(setWindowHidden(1, true)).then(dirtyWindow(1)).then(syncWindows).expect(ownership.measured == List())
    .then(setWindowHidden(1, false)).then(syncWindows).expect(allInvariants and ownership.measured == List(1))

  run questionOfHiddenWindowEndsQuitTest = init.then(startWindows("MultiWindow"))
    .then(setWindowHidden(1, true)).then(setWindowEdited(1, true)).then(guardQuit(true)).then(quit).then(dispatchQuit)
    .expect(ownership.delivered.windowID == 1)
    .then(alert(1, true)).then(settleWindows)
    .expect(allInvariants and ownership.refused == 1 and not(ownership.terminationPending))

  run questionShowsHiddenWindowTest = init.then(startWindows("MultiWindow"))
    .then(setWindowHidden(1, true)).then(setWindowEdited(1, true)).then(guardQuit(true)).then(quit).then(dispatchQuit)
    .then(setWindowHidden(1, false)).then(alert(1, true)).then(settleWindows)
    .expect(allInvariants and ownership.terminationPending)
    .then(continueQuit(1)).expect(allInvariants and ownership.exited and ownership.allowed == 1)

  run windowOpensDuringCloseTurnTest = init.then(startWindows("MultiWindow"))
    .then(syncWindows).then(unmountWindow(2)).then(close(1)).then(dispatchWindowEvent)
    .then(unmountWindow(1)).expect(ownership.mounted.length() == 0 and not(ownership.exited))
    .then(mountWindow(3)).then(syncWindows).then(settleWindows)
    .expect(allInvariants and liveDeclarations == Set(3) and ownership.measured == List(3) and not(ownership.exited))

  run reloadReopensDeclaredWindowsTest = init.then(startWindows("MultiWindow"))
    .then(mountWindow(3)).then(windowDidBecomeMain(3)).then(setWindowEdited(3, true))
    .then(guardQuit(true)).then(quit).then(reload)
    .expect(ownership.mainWindow == 4 and ownership.refused == 1 and not(ownership.terminationPending))
    .then(dispatchActivate).then(syncWindows).then(settleWindows)
    .expect(allInvariants and liveDeclarations == Set(1, 2, 3) and ownership.sequence == 6
      and ownership.delivered == noEvent and ownership.measured == List(4, 5, 6))

  run answerThenDismissTest = init.then(mountAlert(0, 1)).then(sync)
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1)).then(unmountAlert(0))
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1)).then(sync)
    .expect(atRest and allInvariants and state.clicks == List(0, 1) and mounted == Set())

  run dismissedByStateWhileUpTest = init.then(mountAlert(0, 1)).then(sync)
    .then(unmountAlert(0)).then(chooseButton(0, 1)).then(dispatchAnswer(0, 1)).then(sync)
    .expect(atRest and allInvariants and state.clicks == List(0, 0))

  run handlerLeavesPresentedTest = init.then(mountAlert(0, 1)).then(sync)
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1)).then(sync)
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1))
    .expect(atRest and allInvariants and state.clicks == List(0, 1, 0) and state.alerts[0].phase == "OnScreen")

  run twoAlertsQueueTest = init.then(mountAlert(0, 1)).then(mountAlert(1, 1)).then(sync)
    .expect(atRest and allInvariants and state.alerts[1].phase == "Waiting" and state.alerts[1].submitted)
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1)).then(unmountAlert(0)).then(sync)
    .expect(atRest and allInvariants and state.alerts[1].phase == "OnScreen")

  run answerRacesUnmountTest = init.then(mountAlert(0, 2)).then(sync)
    .then(chooseButton(0, 1)).then(unmountAlert(0)).then(mountAlert(0, 2)).then(sync)
    .then(dispatchAnswer(0, 1)).then(retire).then(chooseButton(0, 2)).then(dispatchAnswer(0, 2))
    .expect(atRest and allInvariants and state.clicks == List(0, 0, 0) and mounted == Set())

  run stalledSubmissionTest = init.then(mountAlert(0, 1))
    .expect(not(atRest) and invShownMatchesTreeAtRest)
    .then(finishSync(state)).expect(atRest and not(invShownMatchesTreeAtRest))

  run stalledReopeningTest = init.then(mountAlert(0, 1)).then(sync)
    .then(chooseButton(0, 1)).then(dispatchAnswer(0, 1))
    .expect(not(atRest) and invShownMatchesTreeAtRest)
    .then(finishSync(state)).expect(atRest and not(invShownMatchesTreeAtRest))
  run presentCancelDismissTest = init.then(mountSheet(0, 1)).then(beginSheet)
    .then(cancelOperation(1, 1)).then(dispatchCancel(1)).expect(state.sheet.lastCancel == 1)
    .then(unmountSheet(0)).then(beginSheet).expect(allInvariants and state.sheet.mounted == Set())

  run secondSheetWaitsTest = init.then(mountSheet(0, 1)).then(mountSheet(1, 1)).then(beginSheet)
    .expect(state.sheet.sheets[1].phase == "Waiting")
    .then(unmountSheet(0)).expect(allInvariants and state.sheet.sheets[1].phase == "Attached")

  run ownerRemovedUnderSheetTest = init.then(mountSheet(0, 1)).then(beginSheet)
    .then(unmountOwner(1)).expect(allInvariants and
      state.sheet.ends == List({ owner: 1, sheet: 1 }, { owner: 1, sheet: 0 }))

  run cancelRacesDismissTest = init.then(mountSheet(0, 1)).then(beginSheet)
    .then(cancelOperation(1, 1)).then(unmountSheet(0)).then(mountSheet(0, 1)).then(beginSheet)
    .then(dispatchCancel(1)).expect(allInvariants and state.sheet.lastCancel == 0)

  run shortcutSilentUnderSheetTest = init.then(mountSheet(0, 1)).then(beginSheet)
    .then(keyDown(1, 0)).expect(allInvariants and state.sheet.lastKey == 0)
    .then(keyDown(1, 1)).expect(allInvariants and state.sheet.lastKey == 2)

  run closeDeclinedThenAcceptedTest = init.then(changeQuit("close", 1)).then(changeQuit("settle", 0))
    .expect(state.quit.mounted.contains(1) and not(state.quit.exited))
    .then(changeQuit("close", 1)).expect(state.quit.dispatched == 1)
    .then(changeQuit("unmount", 1)).then(changeQuit("unmount", 2)).then(changeQuit("settle", 0))
    .expect(allInvariants and state.quit.exited)

  run closeWithoutHandlerEndsAppTest = init.then(changeQuit("unmount", 2)).then(changeQuit("handler", 1))
    .then(changeQuit("close", 1)).then(changeQuit("settle", 0)).expect(allInvariants and state.quit.exited)

  run guardedQuitAsksThenQuitsTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("ask", 0)).expect(state.quit.dispatched == 1)
    .then(changeQuit("unmount", 1)).then(changeQuit("unmount", 2)).then(changeQuit("settle", 0))
    .expect(allInvariants and state.quit.allowed == 1)

  run guardedQuitCancelRepliesFalseTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("ask", 0)).then(changeQuit("cancel", 0)).then(changeQuit("cancel", 0))
    .expect(allInvariants and state.quit.refused == 1 and not(state.quit.exited))

  run asyncSaveOnQuitWaitsThenQuitsTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("ask", 0)).then(changeQuit("cover", 1)).then(changeQuit("settle", 0))
    .then(changeQuit("uncover", 1)).then(changeQuit("save", 0)).then(changeQuit("settle", 0))
    .expect(state.quit.holding and state.quit.refused == 0)
    .then(changeQuit("saved", 0)).then(changeQuit("continueQuit", 0))
    .expect(allInvariants and state.quit.allowed == 1 and state.quit.refused == 0 and state.quit.exited)

  run guardedQuitRoutesToEditedWindowTest = init.then(changeQuit("guard", 1)).then(changeQuit("edited", 2))
    .then(changeQuit("quit", 0)).then(changeQuit("ask", 0)).expect(allInvariants and state.quit.dispatched == 2)

  run guardWithNoHandlerQuitsTest = init.then(changeQuit("guard", 1)).then(changeQuit("handler", 1))
    .then(changeQuit("handler", 2)).then(changeQuit("quit", 0)).expect(allInvariants and state.quit.decision == "now")

  run secondQuitUnderAlertTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("ask", 0)).then(changeQuit("cover", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("close", 1)).then(changeQuit("settle", 0))
    .expect(allInvariants and state.quit.holds == 1 and state.quit.holding and state.quit.dispatched == 0)

  run continueAfterHeldQuitTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("continueQuit", 0)).then(changeQuit("ask", 0))
    .expect(allInvariants and state.quit.exited and state.quit.allowed == 1)

  run closeArrivesDuringBatchTest = init.then(changeQuit("begin", 0)).then(changeQuit("close", 1))
    .expect(state.quit.queued == List(1) and state.quit.dispatched == 0)
    .then(changeQuit("end", 0)).then(changeQuit("drain", 0))
    .expect(allInvariants and state.quit.dispatched == 1)
}
