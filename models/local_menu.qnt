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
    // Whether one menu serves every element, as it does for the rows of a list.
    shared: bool,
    // The element whose menu opened last and did not close, and those whose
    // menus AppKit did not close. It can open the next menu before it closes
    // the one before.
    opened: int, tracking: Set[int],
    // The elements whose menus have their items, and those items.
    filled: Set[int], native: Set[int],
    // Those that were ever in them. AppKit can still send one of them.
    held: Set[int],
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
      val made = if (home(target).in(s.filled)) Set(target) else Set()
      { ...s, items: s.items.put(target, { element: home(target), enabled: true }),
        native: s.native.union(made), held: s.held.union(made) }
    }
    else if (change == "remove-element") {
      { ...without(s, s.itemsOf(target)), mounted: s.mounted.exclude(Set(target)),
        opened: if (s.opened == target) nobody else s.opened, tracking: s.tracking.exclude(Set(target)),
        filled: s.filled.exclude(Set(target)) }
    }
    else s

  // A menu gets its items. The menu that is open keeps its own, and every other one gives them up.
  pure def fill(s: State, element: int): State =
    if (element.in(s.filled) or (s.shared and s.opened != nobody)) s else {
      val filled = s.filled.intersect(Set(s.opened)).union(Set(element))
      { ...s, filled: filled, native: s.items.keys().filter(i => s.items.get(i).element.in(filled)),
        held: s.held.filter(i => home(i).in(filled)).union(s.itemsOf(element)) }
    }

  action start(shared) = state' = {
    mounted: elements, items: ids.mapBy(i => { element: home(i), enabled: true }), shared: shared,
    opened: nobody, tracking: Set(), filled: Set(), native: Set(), held: Set(),
    chosen: nobody, sent: Set(), refused: Set(),
  }
  action init = { nondet shared = Set(true, false).oneOf() start(shared) }

  action open(element) = all {
    element.in(state.mounted), not(element.in(state.tracking)), state.shared implies state.opened == nobody,
    state' = { ...fill(clear(state), element), opened: element, tracking: state.tracking.union(Set(element)) },
  }

  // AppKit can ask what is in a menu without opening it.
  action ask(element) = all { element.in(state.mounted), state' = fill(clear(state), element) }

  action close(element) = all {
    element.in(state.tracking),
    state' = { ...clear(state), tracking: state.tracking.exclude(Set(element)), opened: if (state.opened == element) nobody else state.opened },
  }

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
    nondet element = elements.oneOf()
    close(element),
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
  val invOnlyFilledMenusAreBuilt = state.native == state.items.keys().filter(i => state.items.get(i).element.in(state.filled))
  val invOpenMenuHasItsItems = state.opened != nobody implies state.opened.in(state.mounted.intersect(state.filled).intersect(state.tracking))
  // The one that is open or was last, and the one that AppKit asked about since.
  val invFewMenusAreBuilt = state.filled.size() <= if (state.shared) 1 else 2
  val allInvariants = and { invEachChoiceEnds, invNoEventForGoneItem, invOnlyFilledMenusAreBuilt, invOpenMenuHasItsItems, invFewMenusAreBuilt }

  run itemLeavesDuringTheChoiceTest = start(false).then(open(0)).then(turn("remove-item", 0, 0))
    .expect(state.refused == Set(0) and state.sent == Set() and state.opened == 0 and allInvariants)
  run elementLeavesDuringTheChoiceTest = start(false).then(open(0)).then(turn("remove-element", 0, 0))
    .expect(state.refused == Set(0) and state.opened == nobody and allInvariants)
  run itemIsDisabledAfterTheChoiceTest = start(false).then(open(0)).then(turn("disable", 0, 0))
    .expect(state.sent == Set(0) and allInvariants)
    .then(turn("nothing", 0, 0)).expect(state.refused == Set(0) and allInvariants)
  run otherMenuIsAskedAboutWhileOneIsOpenTest = start(false).then(open(0)).then(ask(1)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and state.opened == 0 and allInvariants)
  run otherRowIsAskedAboutWhileTheMenuIsOpenTest = start(true).then(open(0)).then(ask(1)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and state.filled == Set(0) and allInvariants)
  run nextMenuOpensBeforeTheFirstClosesTest = start(false).then(open(0)).then(ask(1)).then(open(1)).then(close(0)).then(turn("nothing", 0, 1))
    .expect(state.sent == Set(1) and state.opened == 1 and allInvariants)
  run nextMenuOpensAfterTheFirstClosedTest = start(false).then(open(0)).then(close(0)).then(ask(1)).then(open(1)).then(turn("nothing", 0, 1))
    .expect(state.sent == Set(1) and state.opened == 1 and state.filled == Set(1) and allInvariants)
  run closedMenuIsAskedAboutBeforeTheChoiceTest = start(false).then(open(0)).then(close(0)).then(ask(0)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and state.filled == Set(0) and allInvariants)
  run choiceComesAfterTheMenuClosedTest = start(false).then(open(0)).then(close(0)).then(turn("nothing", 0, 0))
    .expect(state.sent == Set(0) and allInvariants)
}

module local_menu {
  import local_menu_rules(ELEMENT_COUNT = 3, ITEM_COUNT = 6).*
}
