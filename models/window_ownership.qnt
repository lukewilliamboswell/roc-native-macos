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
  type State = {
    alerts: List[Slot], sequence: int, clicks: List[int], retired: bool, lastDelivery: int, syncPending: bool, sheet: PageSheets,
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
    alerts: empty, sequence: 0, clicks: List(0), retired: false, lastDelivery: 0, syncPending: false, sheet: initialSheets,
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
}
