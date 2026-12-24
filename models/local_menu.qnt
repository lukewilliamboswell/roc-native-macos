// The menu of an element or a button gets its items when it opens. The page
// can change while it is open, and in the turn during which a person chooses.
module local_menu_rules {
  const ELEMENT_COUNT: int
  const ITEM_COUNT: int

  pure val elements = 0.to(ELEMENT_COUNT - 1)
  pure val ids = 0.to(ITEM_COUNT - 1)
  pure val nobody = -1

  type State = {
    mounted: Set[int], items: int -> { element: int, enabled: bool },
    // The element whose menu opened last, and the items that AppKit has for it.
    opened: int, native: Set[int],
    // Those that were ever in it. AppKit can still send one of them.
    held: Set[int], tracking: bool,
    // What came of the choice in the last step.
    chosen: int, sent: Set[int], refused: Set[int],
  }
  var state: State

  // Each element starts with the items that share its remainder.
  pure def home(itemId: int): int = itemId % ELEMENT_COUNT
  pure def clear(s: State): State = { ...s, chosen: nobody, sent: Set(), refused: Set() }
  pure def itemsOf(s: State, element: int): Set[int] =
    s.items.keys().filter(i => s.items.get(i).element == element)
  pure def available(s: State, itemId: int): bool =
    itemId.in(s.items.keys()) and itemId.in(s.native) and s.items.get(itemId).enabled

  pure def without(s: State, gone: Set[int]): State =
    { ...s, items: s.items.keys().exclude(gone).mapBy(i => s.items.get(i)), native: s.native.exclude(gone) }
  pure def withEnabled(s: State, itemId: int, on: bool): State =
    if (itemId.in(s.items.keys())) { ...s, items: s.items.set(itemId, { ...s.items.get(itemId), enabled: on }) } else s

  // What a turn of the page does to an item, or to an element.
  pure def changed(s: State, change: str, target: int): State =
    if (change == "remove-item") without(s, Set(target))
    else if (change == "disable") withEnabled(s, target, false)
    else if (change == "enable") withEnabled(s, target, true)
    else if (change == "add-item" and not(target.in(s.items.keys())) and home(target).in(s.mounted)) {
      val made = if (home(target) == s.opened) Set(target) else Set()
      { ...s, items: s.items.put(target, { element: home(target), enabled: true }),
        native: s.native.union(made), held: s.held.union(made) }
    }
    else if (change == "remove-element") {
      { ...without(s, s.itemsOf(target)), mounted: s.mounted.exclude(Set(target)),
        opened: if (s.opened == target) nobody else s.opened, tracking: s.tracking and s.opened != target }
    }
    else s

  action init = state' = {
    mounted: elements, items: ids.mapBy(i => { element: home(i), enabled: true }),
    opened: nobody, native: Set(), held: Set(), tracking: false,
    chosen: nobody, sent: Set(), refused: Set(),
  }

  action open(element) = all {
    not(state.tracking), element.in(state.mounted),
    state' = { ...clear(state), opened: element, native: state.itemsOf(element), tracking: true,
      held: if (state.opened == element) state.held.union(state.itemsOf(element)) else state.itemsOf(element) },
  }

  // AppKit can ask what is in a menu without opening it. A menu that is open keeps its items.
  action ask(element) = all {
    element.in(state.mounted),
    state' = if (state.tracking) clear(state) else { ...clear(state), opened: element, native: state.itemsOf(element),
      held: if (state.opened == element) state.held.union(state.itemsOf(element)) else state.itemsOf(element) },
  }

  action close = all { state.tracking, state' = { ...clear(state), tracking: false } }

  // The page has a turn. If the person chooses during it, the choice waits
  // for the next one, and is judged then by whether its item is still there.
  action turn(change, target, choice) = {
    val asked = choice != nobody and available(state, choice)
    val after = changed(clear(state), change, target)
    state' = { ...after, chosen: choice,
      sent: if (asked and choice.in(after.items.keys())) Set(choice) else Set(),
      refused: if (choice != nobody and not(asked and choice.in(after.items.keys()))) Set(choice) else Set() }
  }

  action step = any {
    nondet element = elements.oneOf()
    open(element),
    nondet element = elements.oneOf()
    ask(element),
    close,
    nondet target = ids.oneOf()
    nondet change = Set("nothing", "remove-item", "add-item", "disable", "enable").oneOf()
    nondet choice = state.held.union(Set(nobody)).oneOf()
    turn(change, target, choice),
    nondet target = elements.oneOf()
    nondet choice = state.held.union(Set(nobody)).oneOf()
    all { target.in(state.mounted), turn("remove-element", target, choice) },
  }

  // A choice is never lost without a word, and never comes to both.
  val invEachChoiceEnds = (state.chosen == nobody) implies (state.sent.union(state.refused) == Set())
    and (state.chosen != nobody) implies (state.sent.union(state.refused) == Set(state.chosen) and state.sent.intersect(state.refused) == Set())
  val invNoEventForGoneItem = state.sent.forall(i => i.in(state.items.keys()))
  val invClosedMenuIsUnbuilt = state.native == (if (state.opened == nobody) Set() else state.itemsOf(state.opened))
  val invOpenMenuHasItsElement = state.tracking implies state.opened.in(state.mounted)
  val allInvariants = and { invEachChoiceEnds, invNoEventForGoneItem, invClosedMenuIsUnbuilt, invOpenMenuHasItsElement }

  run itemLeavesDuringTheChoiceTest = init.then(open(0)).then(turn("remove-item", 0, 0))
    .expect(state.refused == Set(0) and state.sent == Set() and state.tracking and allInvariants)
  run elementLeavesDuringTheChoiceTest = init.then(open(0)).then(turn("remove-element", 0, 0))
    .expect(state.refused == Set(0) and not(state.tracking) and allInvariants)
  run itemIsDisabledAfterTheChoiceTest = init.then(open(0)).then(turn("disable", 0, 0))
    .expect(state.sent == Set(0) and allInvariants)
    .then(turn("nothing", 0, 0)).expect(state.refused == Set(0) and allInvariants)
  run otherMenuIsAskedAboutWhileOneIsOpenTest = init.then(open(0)).then(ask(1)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and state.opened == 0 and allInvariants)
  run closedMenuIsAskedAboutBeforeTheChoiceTest = init.then(open(0)).then(close).then(ask(0)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and state.opened == 0 and allInvariants)
  run choiceComesAfterTheMenuClosedTest = init.then(open(0)).then(close).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and allInvariants)
}

module local_menu {
  import local_menu_rules(ELEMENT_COUNT = 2, ITEM_COUNT = 4).*
}
