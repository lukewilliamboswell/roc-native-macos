// The engine's children have unique node IDs. AppKit's two space
// identifiers may repeat. The event target can outlive its engine node.
// The last child is the search field. Find gives it the keyboard, and it has
// it no longer when it leaves or its toolbar hides.
module toolbar_items_rules {
  const KEY_COUNT: int
  const CHILD_COUNT: int

  pure val ids = 0.to(CHILD_COUNT - 1)
  pure val keyIds = 0.to(KEY_COUNT - 1)
  pure val search = CHILD_COUNT - 1
  pure def identifier(id: int): int =
    if (id < KEY_COUNT) id else if (id == search) -3 else if (id % 2 == 0) -1 else -2

  type State = {
    children: List[int], items: List[int], mounted: bool, hidden: bool,
    hasSheet: bool, showToolbar: bool, retired: bool, held: Set[int],
    disabled: Set[int], attempt: int, sent: List[int], finding: bool,
  }
  var state: State

  pure def clear(s: State): State = { ...s, attempt: -1, sent: List() }
  pure def projectItems(children: List[int]): List[int] =
    children.foldl(List(), (out, id) => out.append(identifier(id)))
  pure def project(s: State, children: List[int]): State =
    { ...clear(s), children: children, items: projectItems(children), finding: s.finding and children.member(search) }
  pure def member(xs: List[int], id: int): bool = xs.indices().exists(i => xs[i] == id)
  pure def without(xs: List[int], id: int): List[int] =
    xs.foldl(List(), (out, x) => if (x == id) out else out.append(x))
  pure def insertBefore(xs: List[int], id: int, before: int): List[int] =
    if (before == -1) xs.append(id)
    else xs.foldl(List(), (out, x) => if (x == before) out.append(id).append(x) else out.append(x))

  action init = state' = {
    children: List(), items: List(), mounted: false, hidden: false, hasSheet: false,
    showToolbar: false, retired: false, held: Set(), disabled: Set(), attempt: -1, sent: List(), finding: false,
  }

  action mountToolbar = all {
    not(state.mounted), not(state.retired),
    state' = { ...clear(state), mounted: true, hidden: false, showToolbar: true },
  }

  action insertChild(id, before) = all {
    state.mounted, not(state.children.member(id)),
    before == -1 or state.children.member(before),
    state' = {
      ...project(state, insertBefore(state.children, id, before)),
      held: if (id.in(keyIds)) state.held.union(Set(id)) else state.held,
    },
  }

  action moveChild(id, before) = all {
    state.children.member(id), id != before,
    before == -1 or state.children.member(before),
    state' = project(state, insertBefore(without(state.children, id), id, before)),
  }

  action removeChild(id) = all {
    state.children.member(id),
    state' = { ...project(state, without(state.children, id)), disabled: state.disabled.exclude(Set(id)) },
  }

  action removeToolbar = all {
    state.mounted,
    state' = { ...project(state, List()), mounted: false, hidden: false, showToolbar: false, disabled: Set() },
  }

  action toggleToolbarShown = all {
    state.showToolbar,
    state' = { ...clear(state), hidden: not(state.hidden), finding: false },
  }

  action setEnabled(id) = all {
    id.in(keyIds), state.children.member(id),
    state' = { ...clear(state), disabled: if (id.in(state.disabled)) state.disabled.exclude(Set(id)) else state.disabled.union(Set(id)) },
  }

  action toggleSheet = all {
    not(state.retired),
    state' = { ...clear(state), hasSheet: not(state.hasSheet) },
  }

  // Edit > Find… shows a hidden toolbar. Under a sheet it is not there.
  action find = all {
    not(state.retired),
    state' = if (state.children.member(search) and not(state.hasSheet)) { ...clear(state), hidden: false, finding: true } else clear(state),
  }

  pure def canSend(s: State, id: int): bool =
    s.mounted and not(s.hidden) and not(s.hasSheet) and not(s.retired)
      and s.children.member(id) and not(id.in(s.disabled)) and id.in(keyIds)

  action itemPressed(id) = all {
    id.in(state.held),
    state' = { ...clear(state), attempt: id, sent: if (canSend(state, id)) List(id) else List() },
  }

  action retire = all {
    not(state.retired),
    state' = { ...project(state, List()), mounted: false, hidden: false, showToolbar: false,
      retired: true, disabled: Set(), hasSheet: false },
  }

  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    mountToolbar,
    nondet id = ids.oneOf()
    all {
      state.mounted, not(state.children.member(id)),
      { nondet before = (-1).to(CHILD_COUNT - 1).oneOf()
        insertChild(id, before) },
    },
    nondet id = ids.oneOf()
    all {
      state.children.member(id),
      { nondet before = (-1).to(CHILD_COUNT - 1).oneOf()
        moveChild(id, before) },
    },
    nondet id = ids.oneOf()
    removeChild(id),
    removeToolbar,
    toggleToolbarShown,
    nondet id = keyIds.oneOf()
    setEnabled(id),
    toggleSheet,
    find,
    nondet id = keyIds.oneOf()
    itemPressed(id),
    nondet chance = 0.to(15).oneOf()
    all { chance == 0, state.held != Set(), retire },
  }

  val invItemsMatchChildren = state.items == projectItems(state.children)
  val invKeysUnique = keyIds.forall(id => state.items.foldl(0, (n, x) => if (x == id) n + 1 else n) <= 1)
  val invHidingKeepsItems = state.hidden implies (state.mounted and state.items == projectItems(state.children))
  // Stated without `canSend`, so that a fault in it shows.
  val isLive = state.attempt.in(keyIds) and state.items.member(state.attempt) and state.mounted
    and not(state.retired or state.hidden or state.hasSheet or state.attempt.in(state.disabled))
  val invNoEventForGoneItem = state.sent == (if (isLive) List(state.attempt) else List())
  val invFindingIsSeen = state.finding implies (state.mounted and not(state.hidden) and state.items.member(-3))
  val invShowToolbarOnlyWithToolbar = state.showToolbar == state.mounted
  val invNothingAfterRetire = state.retired implies
    (not(state.mounted) and state.children == List() and state.items == List() and state.sent == List())
  val allInvariants = and {
    invItemsMatchChildren, invKeysUnique, invHidingKeepsItems, invNoEventForGoneItem,
    invShowToolbarOnlyWithToolbar, invNothingAfterRetire, invFindingIsSeen,
  }

  run childMovedAcrossASpaceTest = init.then(mountToolbar)
    .then(insertChild(0, -1)).then(insertChild(KEY_COUNT, -1)).then(insertChild(1, -1))
    .then(moveChild(1, 0)).expect(state.items == List(1, 0, identifier(KEY_COUNT)) and allInvariants)

  run toolbarRemovedWhileHiddenTest = init.then(mountToolbar).then(insertChild(0, -1))
    .then(toggleToolbarShown).expect(state.hidden and state.items == List(0))
    .then(removeToolbar).then(itemPressed(0)).expect(state.sent == List() and allInvariants)

  run reloadBuildsTheToolbarAgainTest = init.then(mountToolbar).then(insertChild(0, -1))
    .then(retire).then(itemPressed(0)).expect(state.sent == List())
    .then(init).then(mountToolbar).then(insertChild(0, -1)).then(itemPressed(0))
    .expect(state.sent == List(0) and allInvariants)

  run lastChildRemovedTest = init.then(mountToolbar).then(insertChild(0, -1))
    .then(removeChild(0)).then(itemPressed(0))
    .expect(state.mounted and state.items == List() and state.sent == List() and allInvariants)

  run findWhileToolbarHiddenTest = init.then(mountToolbar).then(insertChild(search, -1)).then(toggleToolbarShown)
    .then(toggleSheet).then(find).expect(state.hidden and not(state.finding))
    .then(toggleSheet).then(find).expect(not(state.hidden) and state.finding and allInvariants)
    .then(toggleToolbarShown).expect(state.hidden and not(state.finding) and allInvariants)

  run fieldRemovedWhileFocusedTest = init.then(mountToolbar).then(insertChild(0, -1)).then(insertChild(search, -1))
    .then(find).then(moveChild(0, -1)).expect(state.items == List(-3, 0) and state.finding)
    .then(removeChild(search)).expect(not(state.finding) and allInvariants)
    .then(find).expect(not(state.finding) and allInvariants)
}

module toolbar_items {
  import toolbar_items_rules(KEY_COUNT = 4, CHILD_COUNT = 9).*
}
