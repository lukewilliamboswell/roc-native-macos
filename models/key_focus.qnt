// The window's raw key loop can lag the mounted tree until the next sync.
module key_focus_rules {
  pure val views = Set(1, 2, 3, 4)
  pure val parents = Set(1, 2)
  pure val window = 0
  pure val names = Set(1, 2, 3, 4)

  type View = { id: int, slot: int, parent: int, enabled: bool }
  type Recovery = { active: bool, opener: int, following: List[int] }
  type Ref = { op: str, target: int }
  type RefStep = { ref: Ref, before: int, after: int }
  type RefResult = { responder: int, selected: bool, applied: bool, steps: List[RefStep] }
  type State = {
    mounted: List[View], loop: List[int], responder: int, fallback: int,
    recovery: Recovery, sheet: Recovery, pendingRefs: List[Ref],
    names: int -> int, selected: bool, issued: List[Ref], refSteps: List[RefStep],
    nextId: int, dirty: bool, last: str, previous: int, wanted: int, restoredFrom: Recovery,
    // `recovered`: nobody chose the control that has the focus. `takenBy` got the last key.
    recovered: bool, chosen: int, takenBy: int
  }

  pure val empty = { active: false, opener: window, following: List() }
  pure val initial: State = {
    mounted: List(), loop: List(), responder: window, fallback: window,
    recovery: empty, sheet: empty, pendingRefs: List(),
    names: Map(), selected: false, issued: List(), refSteps: List(),
    nextId: 1, dirty: false, last: "", previous: window, wanted: window, restoredFrom: empty,
    recovered: false, chosen: window, takenBy: window,
  }

  pure def viewId(s: State, slot: int): int =
    s.mounted.foldl(window, (id, view) => if (view.slot == slot) view.id else id)

  pure def registered(s: State, view: int): Set[int] = s.names.keys().filter(n => s.names.get(n) == view)

  pure def named(s: State, view: int, name: int): State = {
    val other = s.names.keys().exclude(registered(s, view))
    val kept = other.fold(Map(), (entries, n) => entries.put(n, s.names.get(n)))
    { ...s, last: "name", names: if (name == 0) kept else kept.put(name, view) }
  }

  pure def first(views: List[int]): int = if (views.length() == 0) window else views[0]
  pure def keep(items, pred) = items.foldl(List(), (out, entry) => if (pred(entry)) out.append(entry) else out)
  pure def eligible(tree: List[View]): List[int] =
    tree.foldl(List(), (ids, v) => if (v.enabled) ids.append(v.id) else ids)
  pure def live(ids: List[int], view: int): bool = ids.indices().exists(i => ids[i] == view)
  pure def round(ids: List[int], old: int): List[int] =
    ids.indices().fold(List(), (out, i) =>
      if (ids[i] != old) out else ids.slice(i + 1, ids.length()).concat(ids.slice(0, i)))
  pure def recover(s: State, removed: Set[int]): Recovery = {
    val current = s.responder
    val raw = keep(s.loop, id => live(eligible(s.mounted), id))
    val following = if (live(raw, current)) round(raw, current) else raw
    { active: true, opener: current, following: keep(following, id => not(removed.contains(id))) }
  }
  pure def restore(snapshot: Recovery, ids: List[int], current: int): int =
    if (not(snapshot.active)) current
    else if (live(ids, snapshot.opener)) snapshot.opener
    else first(keep(snapshot.following, id => live(ids, id)))
  pure def recovers(snapshot: Recovery, ids: List[int]): bool = snapshot.active and not(live(ids, snapshot.opener))
  // The person or the app says that this control is to have the keys.
  pure def choose(s: State): State = { ...s, recovered: false, chosen: s.responder }

  pure def change(s: State, removed: Set[int], tree: List[View]): State = {
    val saved = if (not(s.sheet.active) and not(s.recovery.active) and removed.contains(s.responder))
      recover(s, removed) else s.recovery
    val surviving = tree.foldl(Set(), (ids, view) => ids.union(Set(view.id)))
    val names = s.names.keys().fold(Map(), (entries, name) =>
      if (surviving.contains(s.names.get(name))) entries.put(name, s.names.get(name)) else entries)
    { ...s, mounted: tree, names: names, recovery: saved, dirty: true, last: "change",
      fallback: first(if (s.sheet.active) s.sheet.following else saved.following) }
  }

  pure def nextRef(s: State, ids: List[int], out: RefResult, ref: Ref): RefResult = {
    val view = ref.target
    val available = not(s.sheet.active) and live(ids, view)
    val applies = available and (ref.op != "blur" or view == out.responder)
    val after = if (not(applies)) out.responder else if (ref.op == "blur") window else view
    { responder: after,
      selected: (applies and ref.op == "select") or (after == out.responder and out.selected),
      applied: applies or out.applied,
      steps: out.steps.append({ ref: ref, before: out.responder, after: after }) }
  }

  pure def layout(s: State): State = {
    val ids = eligible(s.mounted)
    val restored = if (s.sheet.active) s.responder else restore(s.recovery, ids, s.responder)
    val start: RefResult = { responder: restored, selected: s.selected and restored == s.responder,
      applied: false, steps: List() }
    val result = s.pendingRefs.foldl(start, (out, ref) => nextRef(s, ids, out, ref))
    val after = { ...s, loop: ids, responder: result.responder, selected: result.selected, dirty: false, last: "sync",
      fallback: first(s.sheet.following), recovery: empty, pendingRefs: List(),
      issued: s.pendingRefs, refSteps: result.steps, wanted: restored,
      restoredFrom: s.recovery, recovered: s.recovered or (not(s.sheet.active) and recovers(s.recovery, ids)) }
    if (result.applied) choose(after) else after
  }
}

module key_focus {
  import key_focus_rules.*

  var state: State

  action init = state' = initial
  action mount(view, parent) = all {
    viewId(state, view) == window,
    // A reused slot represents a different mounted node.
    state' = { ...state, mounted: state.mounted.append({ id: state.nextId, slot: view, parent: parent, enabled: true }),
      nextId: state.nextId + 1, dirty: true, last: "mount", previous: state.responder },
  }
  action forget(subtree) =
    state' = change(state,
      state.mounted.foldl(Set(), (ids, v) => if (subtree == 0 or v.parent == subtree) ids.union(Set(v.id)) else ids),
      keep(state.mounted, v => subtree != 0 and v.parent != subtree))
  action removeRow(row) = {
    val id = viewId(state, row)
    state' = change(state, if (id == window) Set() else Set(id), keep(state.mounted, v => v.slot != row))
  }
  action setEnabled(view, on) = {
    val id = viewId(state, view)
    all {
      id != window,
      state' = change(state, if (on) Set() else Set(id),
        state.mounted.foldl(List(), (out, v) => out.append(if (v.id == id) { ...v, enabled: on } else v))),
    }
  }
  action applyAttr(view) = all {
    viewId(state, view) != window,
    state' = { ...state, last: "attribute", previous: state.responder },
  }
  action sync = state' = layout(state)
  pure def tabTarget(loop, current) =
    if (live(loop, current) and loop.length() == 1) current
    else if (live(loop, current)) first(round(loop, current))
    else first(loop)

  action tab = all {
    not(state.sheet.active), not(state.dirty),
    val after = tabTarget(state.loop, state.responder)
    state' = { ...state, last: "tab", responder: after, selected: state.selected and after == state.responder,
      recovered: false, chosen: after },
  }
  action backTab = all {
    not(state.sheet.active), not(state.dirty),
    val backward = state.loop.foldl(List(), (out, id) => List(id).concat(out))
    val after = tabTarget(backward, state.responder)
    state' = { ...state, last: "backTab", responder: after, selected: state.selected and after == state.responder,
      recovered: false, chosen: after },
  }
  // The person typed it before the focus last moved because a control had gone.
  action oldKey = all {
    not(state.sheet.active),
    state' = { ...state, last: "oldKey", takenBy: if (state.recovered) window else state.responder },
  }
  action oldTab = all {
    not(state.sheet.active), state.recovered, state.responder != window,
    state' = { ...choose(state), last: "oldTab", previous: state.responder },
  }
  action newKey = all {
    not(state.sheet.active),
    state' = { ...choose(state), last: "newKey", takenBy: state.responder },
  }
  action nameView(view, name) = {
    val id = viewId(state, view)
    all {
      id != window,
      registered(state, id).size() == 0,
      not(state.names.keys().contains(name)),
      state' = named(state, id, name),
    }
  }
  action renameView(view, name) = {
    val id = viewId(state, view)
    all {
      registered(state, id).size() > 0,
      not(state.names.keys().contains(name)),
      state' = named(state, id, name),
    }
  }
  action request(op, name) = all {
    state.pendingRefs.length() < 4,
    // The engine sends the node identity when it issues the request.
    val target = if (state.names.keys().contains(name)) state.names.get(name) else window
    state' = { ...state, last: "request", previous: state.responder,
      pendingRefs: state.pendingRefs.append({ op: op, target: target }) },
  }
  action refFocus(name) = request("focus", name)
  action refBlur(name) = request("blur", name)
  action refSelect(name) = request("select", name)
  action beginSheet = all {
    not(state.sheet.active),
    val snapshot = if (state.recovery.active) state.recovery
      else if (state.responder != window) recover(state, Set())
      else { ...empty, active: true }
    state' = { ...state, last: "begin", sheet: snapshot, recovery: empty, fallback: first(snapshot.following) },
  }
  action endSheet = all {
    state.sheet.active,
    val ids = eligible(state.mounted)
    val after = restore(state.sheet, ids, state.responder)
    state' = { ...state, last: "end", sheet: empty, fallback: window,
      responder: after, selected: state.selected and after == state.responder,
      recovered: state.recovered or recovers(state.sheet, ids),
      wanted: if (live(ids, state.sheet.opener)) state.sheet.opener
        else first(keep(state.sheet.following, id => live(ids, id))) },
  }

  action step = any {
    nondet view = views.oneOf()
    nondet parent = parents.oneOf()
    mount(view, parent),
    nondet subtree = parents.union(Set(0)).oneOf()
    forget(subtree),
    sync,
    nondet view = views.oneOf()
    nondet on = Set(true, false).oneOf()
    setEnabled(view, on),
    nondet view = views.oneOf()
    applyAttr(view),
    tab,
    backTab,
    oldKey,
    oldTab,
    newKey,
    nondet view = views.oneOf()
    nondet name = names.oneOf()
    nameView(view, name),
    nondet view = views.oneOf()
    nondet name = names.union(Set(0)).oneOf()
    renameView(view, name),
    nondet name = names.union(Set(5)).oneOf()
    refFocus(name),
    nondet name = names.oneOf()
    refBlur(name),
    nondet name = names.oneOf()
    refSelect(name),
    beginSheet,
    endSheet,
    nondet row = views.oneOf()
    removeRow(row),
  }

  val invResponderMounted = (state.last == "sync" and not(state.sheet.active)) implies
    state.responder == window or live(eligible(state.mounted), state.responder)
  val invLoopMatchesTree = not(state.dirty) implies state.loop == eligible(state.mounted)
  val invNoFocusTheft = (state.last == "mount" or state.last == "attribute") implies state.responder == state.previous
  val invFallbackIsNext = (state.last == "sync" and state.restoredFrom.active) implies {
    val saved = state.restoredFrom
    val available = saved.following.indices().filter(i => live(state.loop, saved.following[i]))
    if (live(state.loop, saved.opener)) state.wanted == saved.opener
    else if (available.size() == 0) state.wanted == window
    else available.exists(i => state.wanted == saved.following[i] and available.forall(j => i <= j))
  }
  val invSheetReturns = (state.last == "end") implies state.responder == state.wanted
  val invRefsAfterSync =
    (state.last == "request" implies state.responder == state.previous) and
    ((state.last == "sync") implies and {
      state.pendingRefs.length() == 0,
      state.issued.indices() == state.refSteps.indices(),
      state.issued.indices().forall(i => state.refSteps[i].ref == state.issued[i]),
      state.refSteps.indices().forall(i =>
        state.refSteps[i].before == (if (i == 0) state.wanted else state.refSteps[i - 1].after)),
      state.responder == (if (state.refSteps.length() == 0) state.wanted
        else state.refSteps[state.refSteps.length() - 1].after),
    })
  val invStaleRefIsNoop = state.last == "sync" implies
    state.refSteps.indices().forall(i => {
      val step = state.refSteps[i]
      val view = step.ref.target
      val stale = state.sheet.active or not(live(state.loop, view)) or
        (step.ref.op == "blur" and step.before != view)
      step.after == (if (stale) step.before else if (step.ref.op == "blur") window else view)
    })
  val invNamesReleased = state.names.keys().forall(name =>
    state.mounted.indices().exists(i => state.mounted[i].id == state.names.get(name)))
  val invOldKeyNeedsChoice = state.last == "oldKey" implies state.takenBy == window or state.takenBy == state.chosen
  val invNewKeyArrives = state.last == "newKey" implies state.takenBy == state.responder
  val invTabStaysOnRecovered = state.last == "oldTab" implies state.responder == state.previous
  val allInvariants = and {
    invResponderMounted, invLoopMatchesTree, invNoFocusTheft, invFallbackIsNext, invSheetReturns,
    invRefsAfterSync, invStaleRefIsNoop, invNamesReleased,
    invOldKeyNeedsChoice, invNewKeyArrives, invTabStaysOnRecovered,
  }

  run removeFocusedRowTest = init.then(mount(1, 1)).then(mount(2, 1)).then(mount(3, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(sync).then(removeRow(1)).then(sync).expect(state.responder == 2)

  run removeLastRowTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(sync).then(removeRow(1)).then(sync).expect(state.responder == 2)

  run switchTabsTest = init.then(mount(1, 1)).then(sync).then(forget(1)).then(mount(2, 2))
    .then(sync).expect(state.loop == List(2))

  run openerRemovedUnderSheetTest = init.then(mount(1, 1)).then(mount(2, 2)).then(mount(3, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(sync).then(beginSheet).then(removeRow(1)).then(removeRow(2))
    .then(sync).expect(state.responder == 1).then(endSheet).expect(state.responder == 3)

  run focusMountedSameTurnTest = init.then(mount(1, 1)).then(nameView(1, 1)).then(refFocus(1)).then(sync)
    .expect(state.responder == 1)

  run forgetWholeTreeTest = init.then(mount(1, 1)).then(mount(2, 2)).then(nameView(1, 1)).then(refFocus(1))
    .then(sync).then(forget(0)).then(sync).expect(state.responder == window and state.loop == List())

  run focusAfterAddTest = init.then(mount(1, 1)).then(nameView(1, 1)).then(sync)
    .then(mount(2, 2)).then(refFocus(1)).expect(state.responder == window)
    .then(sync).expect(state.responder == 1 and state.loop == List(1, 2))

  run focusThenForgetTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(sync)
    .then(refFocus(1)).then(removeRow(1)).then(sync)
    .expect(state.responder == 2 and not(state.names.keys().contains(1)))

  run twoRefsOneTurnTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(nameView(2, 2)).then(refFocus(1)).then(refSelect(2))
    .then(sync).expect(state.responder == 2 and state.selected)
    .then(refFocus(1)).then(setEnabled(1, false)).then(sync)
    .expect(state.responder == 2 and state.selected)

  run focusKeepsIssuedTargetTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(renameView(1, 2)).then(nameView(2, 1))
    .then(sync).expect(all { state.responder == 1, state.names.get(1) == 2 })

  run focusSkipsReplacedTargetTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(nameView(2, 2)).then(refSelect(2)).then(sync)
    .then(refFocus(1)).then(removeRow(1)).expect(not(state.names.keys().contains(1)))
    .then(mount(1, 1)).then(nameView(1, 1)).then(sync)
    .expect(all { state.responder == 2, state.selected, state.names.get(1) == 3 })
    .then(refFocus(1)).then(sync).expect(state.responder == 3 and not(state.selected))

  run focusReissuedAfterRenameTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(refFocus(1)).then(renameView(1, 2))
    .then(nameView(2, 1)).then(refSelect(1)).then(renameView(2, 0))
    .then(sync).expect(state.responder == 2 and state.selected)

  run oldKeyMissesRecoveredTest = init.then(mount(1, 1)).then(mount(2, 2)).then(nameView(1, 1)).then(refFocus(1))
    .then(sync).then(oldKey).expect(state.takenBy == 1).then(removeRow(1)).then(sync)
    .then(oldKey).expect(state.responder == 2 and state.takenBy == window)
    .then(beginSheet).then(endSheet).then(oldKey).expect(state.takenBy == window)
    .then(newKey).expect(state.takenBy == 2).then(oldKey).expect(state.takenBy == 2)

  run focusAfterRecoveryTest = init.then(mount(1, 1)).then(mount(2, 2)).then(nameView(1, 1)).then(refFocus(1))
    .then(sync).then(removeRow(1)).then(mount(3, 1)).then(nameView(3, 3)).then(refFocus(3)).then(sync)
    .then(oldKey).expect(state.takenBy == 3)

  run oldTabChoosesTest = init.then(mount(1, 1)).then(mount(2, 2)).then(nameView(1, 1)).then(refFocus(1))
    .then(sync).then(removeRow(1)).then(sync).then(oldTab).then(oldKey).expect(state.takenBy == 2)

  run missingNameStaysUnresolvedTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(nameView(1, 1)).then(refSelect(1)).then(sync)
    .then(refFocus(2)).then(nameView(2, 2)).then(sync)
    .expect(state.responder == 1 and state.selected)
}
