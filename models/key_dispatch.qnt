// Three focused ancestors and four representative chords.
module key_dispatch_rules {
  const NODE_COUNT: int
  const CHORD_COUNT: int
  const MENU_COUNT: int

  pure val nodes = 0.to(NODE_COUNT - 1)
  pure val chords = 0.to(CHORD_COUNT - 1)
  pure val menuIds = 0.to(MENU_COUNT - 1)
  // Command-N, Command-Q, Space, Escape.
  pure val command = Set(0, 1)
  pure val quit = 1
  pure val escape = 3
  // Primary window, modal surface, foreign window, blocked owner.
  pure val surfaces = 0.to(3)

  type Binding = { node: int, chord: int, prevent: bool }
  type MenuItem = { id: int, chord: int, enabled: bool, hidden: bool }
  type Receipt = { phase: str, id: int }
  type State = {
    elements: int -> Binding, document: List[Binding], menu: List[MenuItem],
    focused: int, inText: bool, surface: int,
    chord: int, down: bool, driven: bool, received: List[Receipt],
    prevented: bool, taken: bool, appKit: bool,
  }
  var state: State

  action init = state' = {
    elements: Map(), document: List(),
    menu: List(1, 0, 2, 3).foldl(List(), (items, id) => items.append(menuItem(id, id, true, false))),
    focused: 0, inText: false, surface: 0,
    chord: -1, down: false, driven: false, received: List(),
    prevented: false, taken: false, appKit: false,
  }

  pure def clear(s: State): State = {
    ...s, chord: -1, down: false, driven: false, received: List(),
    prevented: false, taken: false, appKit: false,
  }

  pure def elementHears(s: State, id: int): bool =
    if (id.in(s.elements.keys())) s.elements.get(id).chord == s.chord and id >= s.focused else false

  pure def menuItem(id: int, chord: int, active: bool, hidden: bool): MenuItem =
    { id: id, chord: chord, enabled: active, hidden: hidden }

  pure def menuAllowed(s: State): bool =
    s.down and (not(s.inText) or s.chord.in(command))
      and not(s.surface == 1 and s.chord == escape)

  pure def matches(s: State, entry: MenuItem): bool =
    entry.chord == s.chord and entry.enabled and not(entry.hidden) and not(s.driven and entry.id == quit)

  pure def matchingMenu(s: State): List[MenuItem] =
    if (menuAllowed(s)) s.menu.foldl(List(), (out, entry) => if (matches(s, entry)) out.append(entry) else out)
    else List()

  pure def hearInElements(s: State): List[Binding] =
    0.range(NODE_COUNT).foldl(List(), (out, id) =>
      if (elementHears(s, id)) out.append(s.elements.get(id)) else out)

  // Command shortcuts run in the monitor. The responder chain offers
  // only unhandled key-downs to plain shortcuts. A text view types Space.
  pure def hearInDocument(s: State): List[Binding] =
    if (s.chord.in(command) or (s.down and not(s.inText and s.chord == 2)))
      s.document.foldl(List(), (out, b) => if (b.chord == s.chord) out.append(b) else out)
    else List()

  pure def runKeymap(s: State, phase: str, binding: Binding): State = {
    ...s, received: List({ phase: phase, id: binding.node }),
    prevented: binding.prevent, appKit: not(binding.prevent),
  }

  pure def dispatch(old: State, chord: int, down: bool, driven: bool): State = {
    val s = { ...clear(old), chord: chord, down: down, driven: driven }
    val elements = hearInElements(s)
    val document = hearInDocument(s)
    val menu = matchingMenu(s)
    if (s.surface >= 2) { ...s, appKit: true }
    else if (elements.length() > 0) runKeymap(s, "element", elements[0])
    else if (menu.length() > 0) { ...s, received: List({ phase: "menu", id: menu[0].id }), taken: true }
    else if (document.length() > 0) runKeymap(s, "document", document[document.length() - 1])
    else { ...s, appKit: true }
  }

  action key(chord, down) = state' = dispatch(state, chord, down, false)
  action press(chord) = state' = dispatch(state, chord, true, true)
  action setKeymap(node, chord, prevent) = {
    val s = clear(state)
    state' = { ...s, elements: s.elements.put(node, { node: node, chord: chord, prevent: prevent }) }
  }
  action listen(node, chord, prevent) = {
    val s = clear(state)
    all {
      not(s.document.indices().exists(i => s.document[i].node == node)),
      state' = { ...s, document: s.document.append({ node: node, chord: chord, prevent: prevent }) },
    }
  }
  action forget(node) = {
    val s = clear(state)
    state' = { ...s, elements: s.elements.keys().exclude(Set(node)).mapBy(id => s.elements.get(id)),
               document: s.document.foldl(List(), (out, b) => if (b.node != node) out.append(b) else out) }
  }
  action focus(node, inText, surface) = {
    val s = clear(state)
    state' = { ...s, focused: node, inText: inText, surface: surface }
  }
  action insertItem(id, chord) = all {
    not(state.menu.indices().exists(i => state.menu[i].id == id)),
    state' = { ...clear(state), menu: state.menu.append(menuItem(id, chord, true, false)) },
  }
  action removeItem(id) = all {
    id != quit, state.menu.indices().exists(i => state.menu[i].id == id),
    state' = { ...clear(state), menu: state.menu.foldl(List(), (out, entry) =>
      if (entry.id != id) out.append(entry) else out) },
  }
  action setItemAttr(id, chord, active, hidden) = all {
    id != quit or chord == quit,
    state.menu.indices().exists(i => state.menu[i].id == id),
    state' = { ...clear(state), menu: state.menu.foldl(List(), (out, entry) =>
      out.append(if (entry.id == id) menuItem(id, chord, active, hidden) else entry)) },
  }

  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    nondet chord = chords.oneOf()
    nondet down = Bool.oneOf()
    key(chord, down),
    nondet chord = chords.oneOf()
    press(chord),
    nondet node = nodes.oneOf()
    nondet chord = chords.oneOf()
    nondet prevent = Bool.oneOf()
    setKeymap(node, chord, prevent),
    nondet node = nodes.oneOf()
    all {
      not(state.document.indices().exists(i => state.document[i].node == node)),
      { nondet chord = chords.oneOf()
        nondet prevent = Bool.oneOf()
        listen(node, chord, prevent) },
    },
    nondet node = nodes.oneOf()
    forget(node),
    nondet node = nodes.oneOf()
    nondet inText = Bool.oneOf()
    nondet surface = surfaces.oneOf()
    focus(node, inText, surface),
    nondet id = menuIds.oneOf()
    all {
      not(state.menu.indices().exists(i => state.menu[i].id == id)),
      { nondet chord = chords.oneOf()
        insertItem(id, chord) },
    },
    nondet id = menuIds.oneOf()
    removeItem(id),
    nondet id = menuIds.oneOf()
    all {
      state.menu.indices().exists(i => state.menu[i].id == id),
      { nondet chord = chords.oneOf()
        all {
          id != quit or chord == quit,
          { nondet active = Bool.oneOf()
            nondet hidden = Bool.oneOf()
            setItemAttr(id, chord, active, hidden) },
        } },
    },
  }

  val menuRan = state.received.indices().filter(i => state.received[i].phase == "menu").size() > 0
  val documentRan = state.received.indices().filter(i => state.received[i].phase == "document").size() > 0
  val invAtMostOneHandler = state.received.length() <= 1
  val invOneOutcome = state.chord >= 0 implies
    Set("prevented", "taken", "appkit").filter(outcome =>
      if (outcome == "prevented") state.prevented else if (outcome == "taken") state.taken else state.appKit).size() == 1
  val invMenuItemOnce = menuRan implies
    state.received.indices().filter(i => state.received[i].phase == "menu").size() == 1 and not(state.appKit)
  val invFocusedKeymapFirst = (state.chord >= 0 and state.surface < 2 and
    nodes.exists(id => elementHears(state, id))) implies not(menuRan or documentRan)
  val invMenuBeforeDocument = documentRan implies matchingMenu(state) == List()
  val invMenuNeverTakesTypedText = (state.inText and not(state.chord.in(command))) implies not(menuRan)
  val invNothingAfterForget = state.received.indices().forall(i => {
    val r = state.received[i]
    if (r.phase == "element") r.id.in(state.elements.keys())
    else if (r.phase == "document") state.document.indices().exists(j => state.document[j].node == r.id)
    else true
  })
  val invPressSkipsSystemItems = (state.driven and menuRan) implies state.received[0].id != quit
  val invPressChoosesFirstEnabled =
    (state.driven and state.chord >= 0 and state.surface < 2 and not(nodes.exists(id => elementHears(state, id))))
      implies {
        val eligible = state.menu.indices().filter(index => {
          val entry = state.menu[index]
          entry.id != quit and entry.chord == state.chord and entry.enabled and not(entry.hidden)
        })
        if (not(menuAllowed(state)) or eligible == Set()) not(menuRan)
        else eligible.exists(index =>
          state.received == List({ phase: "menu", id: state.menu[index].id })
            and eligible.forall(other => index <= other))
      }
  val invForeignOrBlockedWindowUntouched =
    ((state.chord >= 0 and state.surface >= 2) implies (state.appKit and state.received.length() == 0))
      and ((state.surface == 1 and state.chord == escape) implies not(menuRan))

  val allInvariants = and {
    invAtMostOneHandler, invOneOutcome, invMenuItemOnce, invFocusedKeymapFirst,
    invMenuBeforeDocument, invMenuNeverTakesTypedText, invNothingAfterForget,
    invPressSkipsSystemItems, invPressChoosesFirstEnabled, invForeignOrBlockedWindowUntouched,
  }

  run shortcutShadowedByMenuItemTest = init.then(listen(0, 0, true)).then(key(0, true))
    .expect(menuRan and allInvariants)
  run disabledItemLetsShortcutHearTest = init.then(listen(0, 0, true)).then(setItemAttr(0, 0, false, false))
    .then(key(0, true)).expect(documentRan and state.prevented and allInvariants)
  run focusedKeymapBeatsMenuItemTest = init.then(setKeymap(1, 0, true)).then(setKeymap(0, 0, true))
    .then(key(0, true)).expect(state.received == List({ phase: "element", id: 0 }) and allInvariants)
  run unclaimedEscapeReachesShortcutTest = init.then(focus(0, false, 1)).then(listen(1, escape, true))
    .then(press(escape)).expect(documentRan and state.prevented and allInvariants)
    .then(key(escape, false)).expect(state.appKit and not(documentRan) and allInvariants)
  run spaceInTextFieldIsTypedTest = init.then(focus(0, true, 0)).then(listen(1, 2, true)).then(key(2, true))
    .expect(state.appKit and not(menuRan) and not(documentRan) and allInvariants)
  run keptDefaultReachesAppKitTest = init.then(setKeymap(0, 0, false)).then(listen(0, 0, true)).then(key(0, true))
    .expect(state.appKit and state.received == List({ phase: "element", id: 0 }) and allInvariants)
  run pressSkipsQuitTest = init.then(listen(0, quit, true)).then(press(quit))
    .expect(documentRan and allInvariants)
  run pressChoosesFirstEnabledTest = init.then(insertItem(4, 0)).then(insertItem(5, 0)).then(press(0))
    .expect(state.received == List({ phase: "menu", id: 0 }) and allInvariants)
    .then(setItemAttr(0, 0, false, false)).then(press(0))
    .expect(state.received == List({ phase: "menu", id: 4 }) and allInvariants)
    .then(removeItem(4)).then(press(0))
    .expect(state.received == List({ phase: "menu", id: 5 }) and allInvariants)
    .then(setItemAttr(5, quit, true, false)).then(press(quit))
    .expect(state.received == List({ phase: "menu", id: 5 }) and allInvariants)
  run systemPanelPassesThroughUntouchedTest = init.then(focus(0, false, 2)).then(listen(0, quit, true))
    .then(key(quit, true)).expect(state.appKit and state.received.length() == 0 and allInvariants)
  run sheetCancelBypassesMenuBarTest = init.then(focus(0, false, 1)).then(key(escape, true))
    .expect(state.appKit and not(menuRan) and not(documentRan) and allInvariants)
}

module key_dispatch {
  import key_dispatch_rules(NODE_COUNT = 3, CHORD_COUNT = 4, MENU_COUNT = 7).*
}
