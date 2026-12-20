// WindowHost's alert lifetimes and the normal AppKit sheet queue.
// A critical alert can interrupt a sheet in AppKit. The queue here covers
// ordinary alerts; ending either kind uses the same presentation identity.
module window_ownership_rules {
  const MAX_ALERTS: int
  const WINDOW_COUNT: int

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
    holds: int, allowed: int, refused: int, autoRefused: bool,
  }

  val initialQuit = {
    mounted: windows, edited: Set(), dots: Set(), handlers: windows, covered: Set(),
    guardOn: false, key: 1, pending: 0, holding: false, saving: false, applying: false,
    queued: List(), dispatched: 0, decision: "", target: 0, exited: false,
    holds: 0, allowed: 0, refused: 0, autoRefused: false,
  }

  pure def replyToTerminate(q: QuitState, allow: bool): QuitState = {
    val reply = if (q.holding) 1 else 0
    { ...q, pending: 0, holding: false,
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
    val edited = q.edited.intersect(q.mounted)
    val eligible = (if (edited.size() == 0) q.mounted else edited).intersect(q.handlers)
    val first = eligible.fold(0, (best, id) => if (best == 0 or id < best) id else best)
    val target = if (eligible.contains(q.key)) q.key else first
    if (q.exited) { ...q, decision: "now" }
    else if (q.holding) { ...q, decision: "cancel" }
    else if (not(q.guardOn) or target == 0) { ...replyToTerminate(q, true), decision: "now" }
    else if (q.covered.contains(target)) { ...q, decision: "cancel" }
    else { ...q, pending: target, holding: true, holds: q.holds + 1, decision: "later", target: target }
  }

  pure def dispatchCloseRequest(q: QuitState): QuitState = {
    val owner = q.pending
    if (owner == 0 or q.exited) q
    else if (canDispatch(q, owner)) { ...q, pending: 0, dispatched: owner }
    else replyToTerminate(q, false)
  }

  pure def turnSettles(q: QuitState): QuitState =
    if (q.applying or q.exited) q
    else if (q.mounted.size() == 0) replyToTerminate(q, true)
    else if (q.holding and q.pending == 0 and q.queued.length() == 0 and q.covered.size() == 0 and not(q.saving))
      { ...replyToTerminate(q, false), autoRefused: true }
    else q

  pure def change(q0: QuitState, op: str, owner: int): QuitState = {
    val q = { ...q0, dispatched: 0, decision: "", target: 0, autoRefused: false }
    if (op == "quit") applicationShouldTerminate(q)
    else if (q.exited) q
    else if (op == "close") windowShouldClose(q, owner)
    else if (op == "guard") { ...q, guardOn: owner != 0 }
    else if (op == "handler") { ...q, handlers: q.handlers.exclude(Set(owner)) }
    else if (op == "edited") { ...q, edited: q.edited.union(Set(owner)), dots: q.dots.union(Set(owner)) }
    else if (op == "key") { ...q, key: owner }
    else if (op == "unmount") { ...q, mounted: q.mounted.exclude(Set(owner)), covered: q.covered.exclude(Set(owner)) }
    else if (op == "cover" and q.mounted.contains(owner)) { ...q, covered: q.covered.union(Set(owner)) }
    else if (op == "uncover") { ...q, covered: q.covered.exclude(Set(owner)) }
    else if (op == "ask") dispatchCloseRequest(q)
    else if (op == "save") { ...q, saving: true }
    else if (op == "saved") { ...q, saving: false }
    else if (op == "cancel") replyToTerminate(q, false)
    else if (op == "reload") { ...replyToTerminate(q, false), guardOn: false }
    else if (op.in(Set("quitNow", "fatal", "specEnd"))) { ...replyToTerminate(q, true), decision: "now" }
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

  val invLastWindowEndsApp = and {
    state.quit.exited implies state.quit.mounted.size() == 0,
    not(state.quit.applying) implies (turnSettles(state.quit).exited == (state.quit.mounted.size() == 0)),
  }
  val invNoDispatchAfterExit = state.quit.exited implies state.quit.dispatched == 0
  val invNoCloseRequestUnderSheet = state.quit.dispatched == 0 or not(state.quit.covered.contains(state.quit.dispatched))
  val invQuitHeldOnlyWithGuardAndHandler = state.quit.decision == "later" implies
    (state.quit.guardOn and state.quit.handlers.contains(state.quit.target) and state.quit.holding)
  val invQuitRoutesToEditedWindow =
    (state.quit.decision == "later" and state.quit.edited.intersect(state.quit.mounted).size() > 0)
      implies state.quit.edited.contains(state.quit.target)
  val invEditedDotMatchesWindow = state.quit.edited == state.quit.dots
  val invTerminateReplyBalanced = state.quit.holds == state.quit.allowed + state.quit.refused +
      (if (state.quit.holding) 1 else 0) and (state.quit.autoRefused implies not(state.quit.saving))
  val invForcedQuitNeverHeld = Set("quitNow", "fatal", "specEnd").forall(op => {
    val forced = change(state.quit, op, 0)
    forced.exited and not(forced.holding)
  })

  type State = {
    alerts: List[Slot], sequence: int, clicks: List[int], retired: bool, lastDelivery: int, syncPending: bool, sheet: PageSheets, quit: QuitState,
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
    nondet op = Set("quit", "quitNow", "close", "guard", "handler", "edited", "key", "unmount", "cover", "uncover",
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
    invLastWindowEndsApp, invNoDispatchAfterExit, invNoCloseRequestUnderSheet, invQuitHeldOnlyWithGuardAndHandler,
    invQuitRoutesToEditedWindow, invEditedDotMatchesWindow, invTerminateReplyBalanced, invForcedQuitNeverHeld,
  }
}

module window_ownership {
  import window_ownership_rules(MAX_ALERTS = 3, WINDOW_COUNT = 2).*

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
    .then(changeQuit("saved", 0)).then(changeQuit("quitNow", 0))
    .expect(allInvariants and state.quit.allowed == 1 and state.quit.refused == 0 and state.quit.exited)

  run guardedQuitRoutesToEditedWindowTest = init.then(changeQuit("guard", 1)).then(changeQuit("edited", 2))
    .then(changeQuit("quit", 0)).then(changeQuit("ask", 0)).expect(allInvariants and state.quit.dispatched == 2)

  run guardWithNoHandlerQuitsTest = init.then(changeQuit("guard", 1)).then(changeQuit("handler", 1))
    .then(changeQuit("handler", 2)).then(changeQuit("quit", 0)).expect(allInvariants and state.quit.decision == "now")

  run secondQuitUnderAlertTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("ask", 0)).then(changeQuit("cover", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("close", 1)).then(changeQuit("settle", 0))
    .expect(allInvariants and state.quit.holds == 1 and state.quit.holding and state.quit.dispatched == 0)

  run quitNowAfterHeldQuitTest = init.then(changeQuit("guard", 1)).then(changeQuit("quit", 0))
    .then(changeQuit("quitNow", 0)).then(changeQuit("ask", 0))
    .expect(allInvariants and state.quit.exited and state.quit.allowed == 1)

  run closeArrivesDuringBatchTest = init.then(changeQuit("begin", 0)).then(changeQuit("close", 1))
    .expect(state.quit.queued == List(1) and state.quit.dispatched == 0)
    .then(changeQuit("end", 0)).then(changeQuit("drain", 0))
    .expect(allInvariants and state.quit.dispatched == 1)
}
