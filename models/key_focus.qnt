// The window's raw key loop can lag the mounted tree until the next sync.
module key_focus_rules {
  pure val views = Set(1, 2, 3, 4)
  pure val parents = Set(1, 2)
  pure val window = 0

  type View = { id: int, parent: int, enabled: bool }
  type Recovery = { active: bool, opener: int, following: List[int] }
  type State = {
    mounted: List[View], loop: List[int], responder: int, fallback: int,
    recovery: Recovery, sheet: Recovery, pendingRefs: List[int],
    dirty: bool, last: str, previous: int, wanted: int, lastRef: int, recovering: bool
  }

  pure val empty = { active: false, opener: window, following: List() }
  pure val initial: State = {
    mounted: List(), loop: List(), responder: window, fallback: window,
    recovery: empty, sheet: empty, pendingRefs: List(),
    dirty: false, last: "", previous: window, wanted: window, lastRef: -1, recovering: false,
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

  pure def change(s: State, removed: Set[int], tree: List[View]): State = {
    val saved = if (not(s.sheet.active) and not(s.recovery.active) and removed.contains(s.responder))
      recover(s, removed) else s.recovery
    { ...s, mounted: tree, recovery: saved, dirty: true, last: "change",
      fallback: first(if (s.sheet.active) s.sheet.following else saved.following) }
  }

  pure def layout(s: State): State = {
    val ids = eligible(s.mounted)
    val restored = restore(s.recovery, ids, s.responder)
    val result = s.pendingRefs.foldl(restored, (current, ref) =>
      if (ref == window or live(ids, ref)) ref else current)
    val lastRef = s.pendingRefs.foldl(-1, (prior, ref) =>
      if (ref == window or live(ids, ref)) ref else prior)
    val actual = if (s.sheet.active) s.responder else result
    { ...s, loop: ids, responder: actual, dirty: false, last: "sync",
      fallback: first(s.sheet.following), recovery: empty, pendingRefs: List(),
      wanted: if (live(ids, s.recovery.opener)) s.recovery.opener
        else first(keep(s.recovery.following, id => live(ids, id))),
      lastRef: lastRef, recovering: s.recovery.active }
  }
}

module key_focus {
  import key_focus_rules.*

  var state: State

  action init = state' = initial
  action mount(view, parent) = all {
    not(state.mounted.indices().exists(i => state.mounted[i].id == view)),
    state' = { ...state, mounted: state.mounted.append({ id: view, parent: parent, enabled: true }),
      dirty: true, last: "mount", previous: state.responder },
  }
  action forget(subtree) =
    state' = change(state,
      state.mounted.foldl(Set(), (ids, v) => if (subtree == 0 or v.parent == subtree) ids.union(Set(v.id)) else ids),
      keep(state.mounted, v => subtree != 0 and v.parent != subtree))
  action removeRow(row) =
    state' = change(state, Set(row), keep(state.mounted, v => v.id != row))
  action setEnabled(view, on) = all {
    state.mounted.indices().exists(i => state.mounted[i].id == view),
    state' = change(state, if (on) Set() else Set(view),
      state.mounted.foldl(List(), (out, v) => out.append(if (v.id == view) { ...v, enabled: on } else v))),
  }
  action applyAttr(view) = all {
    state.mounted.indices().exists(i => state.mounted[i].id == view),
    state' = { ...state, last: "attribute", previous: state.responder },
  }
  action sync = state' = layout(state)
  action tab = all {
    not(state.sheet.active), not(state.dirty),
    state' = { ...state, last: "tab", responder:
      if (live(state.loop, state.responder) and state.loop.length() == 1) state.responder
      else if (live(state.loop, state.responder)) first(round(state.loop, state.responder))
      else first(state.loop) },
  }
  action backTab = all {
    not(state.sheet.active), not(state.dirty),
    val backward = state.loop.foldl(List(), (out, id) => List(id).concat(out))
    state' = { ...state, last: "backTab", responder:
      if (live(backward, state.responder) and backward.length() == 1) state.responder
      else if (live(backward, state.responder)) first(round(backward, state.responder))
      else first(backward) },
  }
  action refFocus(view) = all {
    state.pendingRefs.length() < 4,
    state' = { ...state, last: "request", pendingRefs: state.pendingRefs.append(view) },
  }
  action refBlur = all {
    state.pendingRefs.length() < 4,
    state' = { ...state, last: "request", pendingRefs: state.pendingRefs.append(window) },
  }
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
    state' = { ...state, last: "end", sheet: empty, fallback: window,
      responder: restore(state.sheet, ids, state.responder),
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
    nondet view = views.oneOf()
    refFocus(view),
    refBlur,
    beginSheet,
    endSheet,
    nondet row = views.oneOf()
    removeRow(row),
  }

  val invResponderMounted = (state.last == "sync" and not(state.sheet.active)) implies
    state.responder == window or live(eligible(state.mounted), state.responder)
  val invLoopMatchesTree = not(state.dirty) implies state.loop == eligible(state.mounted)
  val invNoFocusTheft = (state.last == "mount" or state.last == "attribute") implies state.responder == state.previous
  val invFallbackIsNext = (state.last == "sync" and state.recovering and state.lastRef == -1) implies
    state.responder == state.wanted
  val invSheetReturns = (state.last == "end") implies state.responder == state.wanted
  val invRefAfterLayout = (state.last == "sync" and not(state.sheet.active) and state.lastRef >= 0) implies
    state.responder == state.lastRef and state.pendingRefs.length() == 0
  val allInvariants = and {
    invResponderMounted, invLoopMatchesTree, invNoFocusTheft, invFallbackIsNext, invSheetReturns, invRefAfterLayout,
  }

  run removeFocusedRowTest = init.then(mount(1, 1)).then(mount(2, 1)).then(mount(3, 2))
    .then(refFocus(1)).then(sync).then(removeRow(1)).then(sync).expect(state.responder == 2)

  run removeLastRowTest = init.then(mount(1, 1)).then(mount(2, 2))
    .then(refFocus(1)).then(sync).then(removeRow(1)).then(sync).expect(state.responder == 2)

  run switchTabsTest = init.then(mount(1, 1)).then(sync).then(forget(1)).then(mount(2, 2))
    .then(sync).expect(state.loop == List(2))

  run openerRemovedUnderSheetTest = init.then(mount(1, 1)).then(mount(2, 2)).then(mount(3, 2))
    .then(refFocus(1)).then(sync).then(beginSheet).then(removeRow(1)).then(removeRow(2))
    .then(sync).expect(state.responder == 1).then(endSheet).expect(state.responder == 3)

  run focusMountedSameTurnTest = init.then(mount(1, 1)).then(refFocus(1)).then(sync)
    .expect(state.responder == 1)

  run forgetWholeTreeTest = init.then(mount(1, 1)).then(mount(2, 2)).then(refFocus(1))
    .then(sync).then(forget(0)).then(sync).expect(state.responder == window and state.loop == List())
}
