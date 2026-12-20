module list_selection_rules {
  type Row = { key: int, wants: bool }
  type Table = { rows: List[Row], start: int, total: int }
  type Selection = {
    held: Table, next: Table, highlight: int, pending: int, selected: int, activated: int,
    deselected: bool, quietEvents: int, stopped: bool, finished: bool, selectWasHeld: bool
  }
  var state: Selection
  pure val empty: Table = { rows: List(), start: 0, total: 0 }
  pure def at(table, index) =
    if (index >= table.start and index < table.total and index - table.start < table.rows.length())
      table.rows[index - table.start].key else -1
  pure def wanted(table) = table.rows.indices().filter(i => i + table.start < table.total and table.rows[i].wants)
    .map(i => i + table.start)
  pure def highlight(table) = wanted(table).fold(-1, (_, index) => index)
  pure def changeEvents(before, after, quiet) = if (before == after or quiet) 0 else 1

  action init = state' = {
    held: empty, next: empty, highlight: -1, pending: -1, selected: -1, activated: -1,
    deselected: false, quietEvents: 0, stopped: false, finished: true, selectWasHeld: true,
  }
  action update(s) = all {
    not(state.stopped),
    state' = { ...s, selected: -1, activated: -1, deselected: false, quietEvents: 0, finished: false, selectWasHeld: true },
  }
  action userSelect(index) = {
    val key = at(state.held, index)
    all {
      key != -1, not(state.stopped),
      state' = { ...state, pending: -1, selected: if (index == state.highlight) -1 else key, activated: -1, deselected: false,
        quietEvents: changeEvents(index, state.highlight, true), finished: false, selectWasHeld: key != -1 },
    }
  }
  action userSelectPlaceholder(index) = all {
    index >= 0, index < state.held.total, at(state.held, index) == -1,
    not(state.stopped),
    state' = { ...state, pending: index, selected: -1, activated: -1, deselected: false,
      quietEvents: changeEvents(index, state.highlight, true), finished: false, selectWasHeld: true },
  }
  action userDeselect = all {
    not(state.stopped),
    state' = { ...state, pending: -1, selected: -1, activated: -1, deselected: state.highlight >= 0,
      quietEvents: changeEvents(-1, state.highlight, true), finished: false, selectWasHeld: true },
  }
  action userActivate(index) = all {
    not(state.stopped),
    state' = { ...state, selected: -1, activated: at(state.held, index), deselected: false,
      quietEvents: 0, finished: false, selectWasHeld: true },
  }
  action engineSetSelected(key) = update({ ...state, next: { ...state.next,
    rows: state.next.rows.foldl(List(), (out, row) => out.append({ ...row, wants: row.key == key })) } })
  action engineInsertRow(key) = all {
    not(state.next.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(key)),
    state.next.rows.length() + state.next.start < state.next.total,
    update({ ...state, next: { ...state.next, rows: state.next.rows.append({ key: key, wants: false }) } }),
  }
  action engineRemoveRow(key) = all {
    state.next.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(key),
    update({ ...state, next: { ...state.next, rows: state.next.rows.foldl(List(), (out, row) => if (row.key == key) out else out.append(row)) } }),
  }
  action engineWindow(start, total) = all {
    start >= 0, start <= total,
    update({ ...state, next: { ...state.next, start: start, total: total,
      rows: state.next.rows.slice(0, min(total - start, state.next.rows.length())) } }),
  }
  action reload = all {
    not(state.stopped),
    state' = { ...state, next: state.held, selected: -1, activated: -1,
      deselected: false, quietEvents: 0, finished: false, selectWasHeld: true },
  }
  pure def min(a, b) = if (a < b) a else b

  action finish = all {
    not(state.stopped),
    val tooMany = wanted(state.next).size() > 1
    val index = if (state.next.total < state.held.total) -1 else state.pending
    val key = at(state.next, index)
    val nextHighlight = if (tooMany) -1 else highlight(state.next)
    state' = { ...state, held: state.next, highlight: nextHighlight,
      pending: if (key != -1) -1 else index, selected: key, activated: -1, deselected: false,
      quietEvents: changeEvents(state.highlight, nextHighlight, true), stopped: tooMany, finished: true, selectWasHeld: key == -1 or at(state.next, index) == key },
  }
  action step = any {
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    userSelect(index),
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    userSelectPlaceholder(index),
    userDeselect,
    nondet index = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    userActivate(index),
    nondet key = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    engineSetSelected(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineInsertRow(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineRemoveRow(key),
    nondet start = Set(0, 1, 2, 3).oneOf()
    nondet total = Set(0, 2, 4, 6).oneOf()
    engineWindow(start, total),
    reload, finish,
  }

  val invHighlightIsEngine = not(state.finished) or state.stopped or state.highlight == highlight(state.held)
  val invNoEcho = state.quietEvents == 0
  val invSelectAtHeldRow = state.selected == -1 or (state.selectWasHeld
    and state.held.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(state.selected))
  val invPendingInTable = state.pending == -1 or (state.pending >= 0 and state.pending < state.held.total
    and (not(state.finished) or at(state.held, state.pending) == -1))
  val invAtMostOne = state.stopped == (wanted(state.held).size() > 1)
  val allInvariants = and {
    invHighlightIsEngine, invNoEcho, invSelectAtHeldRow, invPendingInTable, invAtMostOne,
  }

  action mount = engineWindow(0, 4).then(engineInsertRow(0)).then(engineInsertRow(1))
    .then(engineSetSelected(0)).then(finish)

  run selectThenFilterTest = init.then(mount).then(userSelect(1)).expect(state.selected == 1)
    .then(engineSetSelected(1)).then(finish).expect(state.highlight == 1)
    .then(engineRemoveRow(1)).then(engineInsertRow(2)).then(finish)
    .expect(state.highlight == -1 and state.selected == -1 and allInvariants)
  run selectPlaceholderThenWindowTest = init.then(mount).then(userSelectPlaceholder(2))
    .expect(state.pending == 2 and state.highlight == 0 and state.selected == -1)
    .then(engineWindow(2, 4)).then(engineRemoveRow(0)).then(engineRemoveRow(1))
    .then(engineInsertRow(2)).then(engineInsertRow(3)).then(finish)
    .expect(state.selected == 2 and state.highlight == -1 and state.pending == -1 and allInvariants)
  run reselectCancelsPlaceholderTest = init.then(mount).then(userSelectPlaceholder(2))
    .then(userSelect(0)).expect(state.pending == -1 and state.highlight == 0 and state.selected == -1)
    .then(engineInsertRow(2)).then(finish)
    .expect(state.pending == -1 and state.highlight == 0 and state.selected == -1 and allInvariants)
  run appRefusesSelectTest = init.then(mount).then(userSelect(1))
    .expect(state.selected == 1 and state.highlight == 0 and allInvariants)
    .then(reload).then(finish).expect(state.highlight == 0 and state.selected == -1)
  run deleteSelectedRowTest = init.then(mount).then(engineRemoveRow(0)).then(engineWindow(0, 3)).then(finish)
    .expect(state.highlight == -1 and state.selected == -1 and allInvariants)

  action conflictingSelection = update({ ...state, next: { ...state.next,
    rows: state.next.rows.foldl(List(), (out, row) => out.append({ ...row, wants: true })) } })
  run conflictingSelectionTest = init.then(mount).then(conflictingSelection).then(finish)
    .expect(state.stopped and allInvariants)
}
