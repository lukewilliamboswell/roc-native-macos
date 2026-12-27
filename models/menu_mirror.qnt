// Each bar contributes a submenu to File. Its children model an ordered
// Engine.each group. The old native items can still be offered during tracking.
module menu_mirror_rules {
  const BAR_COUNT: int
  const ITEM_COUNT: int

  pure val bars = 0.to(BAR_COUNT - 1)
  pure val ids = 0.to(ITEM_COUNT - 1)
  pure val closeWindow = -1

  type Item = { parent: int, title: str, enabled: bool, checked: bool }
  type Attr = { title: str, enabled: bool, checked: bool }
  type Event = { item: int, kind: str, value: str }
  type State = {
    mounted: List[int], active: int, file: List[int], tree: int -> List[int],
    items: int -> Item, native: int -> Attr, children: int -> List[int],
    dirty: Set[int], projectionDirty: bool, held: Set[int], tracking: Set[int], hasSheet: bool,
    retired: bool, attempt: int, validated: bool, sent: List[Event],
  }
  var state: State

  pure def newest(stack: List[int]): int =
    if (stack.length() == 0) -1 else stack[stack.length() - 1]

  pure def clear(s: State): State = { ...s, attempt: -1, validated: false, sent: List() }
  pure def attrs(itemId: Item): Attr = { title: itemId.title, enabled: itemId.enabled, checked: itemId.checked }
  pure def without(xs: List[int], itemId: int): List[int] =
    xs.foldl(List(), (out, id) => if (id != itemId) out.append(id) else out)

  pure def allowed(s: State, itemId: int): bool =
    if (itemId.in(s.items.keys())) {
      val node = s.items.get(itemId)
      node.enabled and node.parent == s.active and not(s.hasSheet) and not(s.retired)
    } else false

  action init = state' = {
    mounted: List(), active: -1, file: List(closeWindow), tree: Map(),
    items: Map(), native: Map(), children: Map(),
    dirty: Set(), projectionDirty: false, held: Set(), tracking: Set(), hasSheet: false, retired: false,
    attempt: -1, validated: false, sent: List(),
  }

  action mountBar(bar) = all {
    not(state.retired), not(bar.in(state.tree.keys())),
    state' = { ...clear(state), mounted: state.mounted.append(bar), active: bar, projectionDirty: true,
      tree: state.tree.put(bar, List()), children: state.children.put(bar, List()) },
  }

  action insertItem(bar, itemId) = all {
    not(state.retired), bar.in(state.tree.keys()),
    if (itemId.in(state.items.keys())) state.items.get(itemId).parent == bar else true,
    val node = if (itemId.in(state.items.keys())) state.items.get(itemId)
      else { parent: bar, title: "Original", enabled: true, checked: false }
    state' = { ...clear(state), tree: state.tree.put(bar, without(state.tree.get(bar), itemId).append(itemId)),
      items: state.items.put(itemId, node), native: state.native.put(itemId, attrs(node)),
      dirty: state.dirty.union(Set(bar)), held: state.held.union(Set(itemId)) },
  }

  action removeItem(itemId) = all {
    itemId.in(state.items.keys()),
    val bar = state.items.get(itemId).parent
    val remaining = state.items.keys().exclude(Set(itemId))
    state' = { ...clear(state), tree: state.tree.put(bar, without(state.tree.get(bar), itemId)),
      items: remaining.mapBy(id => state.items.get(id)), native: remaining.mapBy(id => state.native.get(id)),
      dirty: state.dirty.union(Set(bar)) },
  }

  action setItemAttr(itemId, renamed, isEnabled, checked) = all {
    itemId.in(state.items.keys()),
    val node = { ...state.items.get(itemId), title: if (renamed) "Renamed" else "Original",
      enabled: isEnabled, checked: checked }
    state' = { ...clear(state), items: state.items.put(itemId, node), native: state.native.put(itemId, attrs(node)) },
  }

  action rebuildMarked =
    state' = { ...clear(state), children: state.children.keys().mapBy(bar =>
      if (bar.in(state.dirty)) state.tree.get(bar) else state.children.get(bar)),
      file: if (state.active == -1) List(closeWindow) else List(state.active, closeWindow),
      dirty: Set(), projectionDirty: false }

  action forget(bar) = all {
    bar.in(state.tree.keys()), state.tree.get(bar) == List(),
    not(bar.in(state.dirty)), not(bar.in(state.tracking)),
    val survivors = state.tree.keys().exclude(Set(bar))
    val stack = without(state.mounted, bar)
    state' = { ...clear(state), mounted: stack, active: newest(stack),
      projectionDirty: state.projectionDirty or bar == state.active,
      tree: survivors.mapBy(id => state.tree.get(id)), children: survivors.mapBy(id => state.children.get(id)) },
  }

  action beginTracking(bar) = all {
    bar.in(state.tree.keys()), state.file == List(bar, closeWindow),
    state' = { ...clear(state), tracking: state.tracking.union(Set(bar)) },
  }

  action endTracking(bar) = all {
    bar.in(state.tracking),
    state' = { ...clear(state), tracking: state.tracking.exclude(Set(bar)) },
  }

  action validateMenuItem(itemId) = all {
    itemId.in(state.held),
    state' = { ...clear(state), attempt: itemId, validated: allowed(state, itemId) },
  }

  action itemChosen(itemId) = all {
    itemId.in(state.held),
    state' = { ...clear(state), attempt: itemId, sent:
      if (allowed(state, itemId)) List({ item: itemId, kind: "change", value: if (state.items.get(itemId).checked) "false" else "true" }) else List() },
  }

  action attachSheet = all {
    not(state.retired), not(state.hasSheet),
    state' = { ...clear(state), hasSheet: true },
  }
  action endSheet = all {
    state.hasSheet,
    state' = { ...clear(state), hasSheet: false },
  }

  action retire = all {
    not(state.retired),
    state' = { ...clear(state), retired: true, mounted: List(), active: -1, file: List(closeWindow),
      tree: Map(), items: Map(), native: Map(), children: Map(), tracking: Set(), dirty: Set(), projectionDirty: false },
  }

  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    nondet bar = bars.oneOf()
    mountBar(bar),
    nondet bar = bars.oneOf()
    nondet itemId = ids.oneOf()
    insertItem(bar, itemId),
    nondet itemId = ids.oneOf()
    removeItem(itemId),
    nondet itemId = ids.oneOf()
    all {
      itemId.in(state.items.keys()),
      { nondet renamed = Bool.oneOf()
        nondet isEnabled = Bool.oneOf()
        nondet checked = Bool.oneOf()
        setItemAttr(itemId, renamed, isEnabled, checked) },
    },
    all { state.dirty != Set() or state.projectionDirty, rebuildMarked },
    nondet bar = bars.oneOf()
    forget(bar),
    nondet bar = bars.oneOf()
    beginTracking(bar),
    nondet bar = bars.oneOf()
    endTracking(bar),
    nondet itemId = ids.oneOf()
    validateMenuItem(itemId),
    nondet itemId = ids.oneOf()
    itemChosen(itemId),
    attachSheet,
    endSheet,
    nondet chance = 0.to(15).oneOf()
    all { chance == 0, state.tracking != Set(), state.held != Set(), retire },
  }

  val invMirrorMatchesTree = state.tree.keys().exclude(state.dirty).forall(bar =>
    state.children.get(bar) == state.tree.get(bar)) and state.native.keys() == state.items.keys()
  val invNewestBarShown = state.active == newest(state.mounted)
    and (not(state.projectionDirty) implies
      state.file == (if (state.active == -1) List(closeWindow) else List(state.active, closeWindow)))
  val invStandardItemsStay = state.file == List(closeWindow) or bars.exists(bar => state.file == List(bar, closeWindow))
  val invNoEventForGoneItem = state.sent.indices().forall(i => state.sent[i].item.in(state.items.keys()))
  val invNoEventWhileDisabled = state.sent.indices().forall(i => state.items.get(state.sent[i].item).enabled)
  val invNoChoiceUnderSheet = state.hasSheet implies (state.sent == List() and not(state.validated))
  val invCheckFollowsEngine = state.items.keys().forall(itemId => state.native.get(itemId) == attrs(state.items.get(itemId)))
    and state.sent.indices().forall(i => state.sent[i].kind == "change"
      and state.sent[i].value == (if (state.items.get(state.sent[i].item).checked) "false" else "true"))
  val invNothingAfterRetire = state.retired implies
    (state.file == List(closeWindow) and state.native.keys() == Set() and state.tracking == Set()
      and state.sent == List() and not(state.validated))
  val allInvariants = and {
    invMirrorMatchesTree, invNewestBarShown, invStandardItemsStay, invNoEventForGoneItem,
    invNoEventWhileDisabled, invNoChoiceUnderSheet, invCheckFollowsEngine, invNothingAfterRetire,
  }

  action openWithItem = init.then(mountBar(0)).then(insertItem(0, 0)).then(rebuildMarked).then(beginTracking(0))

  run itemRemovedWhileMenuOpenTest = openWithItem.then(removeItem(0))
    .expect(state.children.get(0) == List(0))
    .then(validateMenuItem(0)).expect(not(state.validated))
    .then(itemChosen(0)).expect(state.sent == List() and allInvariants)
    .then(rebuildMarked).expect(state.children.get(0) == List() and allInvariants)

  run itemDisabledWhileMenuOpenTest = openWithItem.then(setItemAttr(0, true, false, true))
    .then(validateMenuItem(0)).expect(not(state.validated))
    .then(itemChosen(0)).expect(state.sent == List() and allInvariants)
    .then(setItemAttr(0, false, true, true)).then(itemChosen(0))
    .expect(state.sent == List({ item: 0, kind: "change", value: "false" }) and allInvariants)

  run secondBarMountsThenGoesTest = openWithItem.then(endTracking(0)).then(mountBar(1)).then(rebuildMarked)
    .expect(state.file == List(1, closeWindow))
    .then(itemChosen(0)).expect(state.sent == List())
    .then(forget(1)).then(rebuildMarked).expect(state.file == List(0, closeWindow))
    .then(itemChosen(0)).expect(state.sent == List({ item: 0, kind: "change", value: "true" }) and allInvariants)

  run eachItemsReorderedTest = openWithItem.then(insertItem(0, 1)).then(rebuildMarked)
    .then(insertItem(0, 0)).then(rebuildMarked).expect(state.children.get(0) == List(1, 0) and allInvariants)

  run reloadWhileMenuOpenTest = openWithItem.then(retire).then(validateMenuItem(0))
    .expect(not(state.validated) and allInvariants)
    .then(itemChosen(0)).expect(state.sent == List() and allInvariants)

  run choiceUnderSheetRefusedTest = openWithItem.then(validateMenuItem(0)).expect(state.validated)
    .then(attachSheet).then(validateMenuItem(0)).expect(not(state.validated))
    .then(itemChosen(0)).expect(state.sent == List() and allInvariants)
    .then(endSheet).then(itemChosen(0)).expect(state.sent == List({ item: 0, kind: "change", value: "true" }) and allInvariants)
}

module menu_mirror {
  import menu_mirror_rules(BAR_COUNT = 2, ITEM_COUNT = 4).*
}
