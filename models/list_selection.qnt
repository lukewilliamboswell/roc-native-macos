module list_selection_rules {
  type Row = { key: int, wants: bool }
  type Table = { rows: List[Row], start: int, total: int }
  type Change = { key: int, kind: str }
  type Span = { low: int, high: int, clicked: int }
  type Selection = {
    held: Table, next: Table, highlight: int, pending: int, selected: int, activated: int,
    deselected: bool, quietEvents: int, stopped: bool, finished: bool, selectWasHeld: bool,
    mode: str, highlights: List[int], anchor: int, pendingRange: Span, rangeAsked: bool,
    changes: List[Change], proposed: List[int], replacement: bool,
    handlesSelectAll: bool, selectAllSent: bool
  }
  var state: Selection
  pure val noRange: Span = { low: -1, high: -1, clicked: -1 }
  pure val empty: Table = { rows: List(), start: 0, total: 0 }
  pure def at(table, index) =
    if (index >= table.start and index < table.total and index - table.start < table.rows.length())
      table.rows[index - table.start].key else -1
  pure def listSet(items) = items.foldl(Set(), (itemsSet, entry) => itemsSet.union(Set(entry)))
  pure def listFilter(items, keep) = items.foldl(List(), (out, entry) => if (keep(entry)) out.append(entry) else out)
  pure def listMap(items, transform) = items.foldl(List(), (out, entry) => out.append(transform(entry)))
  pure def rowIndexes(table) = table.rows.foldl({ index: table.start, indexes: List() }, (acc, _) =>
    { index: acc.index + 1, indexes: acc.indexes.append(acc.index) }).indexes
  pure def wanted(table) = listFilter(rowIndexes(table), i => i < table.total and table.rows[i - table.start].wants)
  pure def highlight(table) = wanted(table).foldl(-1, (_, index) => index)
  pure def change(table, index, kind) = { key: at(table, index), kind: kind }
  pure def min(a, b) = if (a < b) a else b
  pure def max(a, b) = if (a > b) a else b
  pure def span(anchor: int, clicked: int): Span =
    if (clicked >= anchor) { low: max(anchor, clicked - 9999), high: clicked, clicked: clicked }
    else { low: clicked, high: min(anchor, clicked + 9999), clicked: clicked }
  pure def holds(table, bounds) = at(table, bounds.low) >= 0 and at(table, bounds.high) >= 0
  pure def additions(table, bounds) = listFilter(rowIndexes(table),
    i => i >= bounds.low and i <= bounds.high and not(table.rows[i - table.start].wants))
  pure def diff(table, before, after) =
    listMap(listFilter(before, i => not(listSet(after).contains(i))), i => change(table, i, "removed"))
      .concat(listMap(listFilter(after, i => not(listSet(before).contains(i))), i => change(table, i, "added")))
  pure def clear(s: Selection): Selection = {
    ...s, selected: -1, activated: -1, deselected: false, quietEvents: 0, finished: false,
    selectWasHeld: true, changes: List(), proposed: s.highlights, replacement: false, selectAllSent: false
  }
  pure def sendRange(s: Selection, bounds: Span): Selection = {
    val added = additions(s.held, bounds)
    { ...s, changes: listMap(added, i => change(s.held, i, "added")),
      proposed: s.highlights.concat(added), pendingRange: noRange, rangeAsked: false }
  }
  pure def changeEvents(before, after, quiet) = if (before == after or quiet) 0 else 1

  action init = state' = {
    held: empty, next: empty, highlight: -1, pending: -1, selected: -1, activated: -1,
    deselected: false, quietEvents: 0, stopped: false, finished: true, selectWasHeld: true,
    mode: "one", highlights: List(), anchor: -1, pendingRange: noRange, rangeAsked: false,
    changes: List(), proposed: List(), replacement: false, handlesSelectAll: false, selectAllSent: false,
  }
  action update(s) = all {
    not(state.stopped),
    state' = clear(s)
  }

  action engineMany = all {
    state.mode == "one", update({ ...state, mode: "many", pending: -1, anchor: -1 })
  }
  action engineHandlesSelectAll = all {
    state.mode == "many", not(state.handlesSelectAll), update({ ...state, handlesSelectAll: true })
  }
  action userSelect(index) = {
    val key = at(state.held, index)
    val many = state.mode == "many"
    val replaced = index != state.highlight or many
    all {
      key != -1, not(state.stopped),
      state' = { ...clear(state), pending: -1, pendingRange: noRange, rangeAsked: false,
        anchor: if (many) index else -1, selected: if (replaced) key else -1,
        changes: if (replaced) List(change(state.held, index, "replaced")) else List(),
        proposed: if (replaced) List(index) else state.highlights, replacement: replaced },
    }
  }
  action userSelectPlaceholder(index) = all {
    index >= 0, index < state.held.total, at(state.held, index) == -1, not(state.stopped),
    state' = { ...clear(state), pending: index, anchor: -1, pendingRange: noRange, rangeAsked: false },
  }
  action userCommandClick(index) = all {
    state.mode == "many", not(state.stopped), at(state.held, index) != -1,
    val after = if (listSet(state.highlights).contains(index)) listFilter(state.highlights, i => i != index)
      else state.highlights.append(index)
    state' = { ...clear(state), pending: -1, pendingRange: noRange, rangeAsked: false, anchor: index,
      proposed: after, changes: if (after.length() == 0) List() else diff(state.held, state.highlights, after),
      deselected: after.length() == 0 },
  }
  action userShiftClick(index) = {
    val bounds = span(state.anchor, index)
    if (state.anchor == -1) {
      if (at(state.held, index) == -1) userSelectPlaceholder(index) else userSelect(index)
    } else all {
      state.mode == "many", not(state.stopped), index >= 0, index < state.held.total,
      val reply = { ...clear(state), pending: -1, pendingRange: bounds, rangeAsked: false }
      state' = if (holds(state.held, bounds)) sendRange(reply, bounds) else reply,
    }
  }
  action rangeAsksWindow = all {
    state.pendingRange.low >= 0, not(state.rangeAsked), not(state.stopped),
    state' = { ...clear(state), rangeAsked: true },
  }
  action userSelectAll = all {
    state.mode == "many", not(state.stopped),
    val reply = clear(state)
    state' = if (state.handlesSelectAll) {
      ...reply, pending: -1, pendingRange: noRange, rangeAsked: false, selectAllSent: true
    } else reply,
  }
  action userDeselect = all {
    not(state.stopped),
    state' = { ...clear(state), pending: -1, pendingRange: noRange, rangeAsked: false, anchor: -1,
      deselected: state.mode == "many" or state.highlight >= 0 },
  }
  action userActivate(index) = all {
    not(state.stopped), state' = { ...clear(state), activated: at(state.held, index) },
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
  action engineToggleSelected(key) = all {
    state.mode == "many",
    update({ ...state, next: { ...state.next, rows: listMap(state.next.rows, row =>
      if (row.key == key) { ...row, wants: not(row.wants) } else row) } }),
  }
  action windowDropsRows = all {
    state.next.rows.length() > 0,
    val start = state.next.start + 1
    update({ ...state, next: { ...state.next, start: start,
      rows: state.next.rows.slice(1, state.next.rows.length()) } }),
  }
  action reload = update({ ...state, next: state.held })

  action finish = all {
    not(state.stopped),
    val many = state.mode == "many"
    val tooMany = not(many) and wanted(state.next).length() > 1
    val shrank = state.next.total < state.held.total
    val index = if (shrank) -1 else state.pending
    val key = at(state.next, index)
    val atAnchor = at(state.next, state.anchor)
    val anchorHeld = atAnchor >= 0 and atAnchor == at(state.held, state.anchor)
    val replacedAnchor = atAnchor >= 0 and not(anchorHeld)
    val bounds = if (shrank or replacedAnchor) noRange else state.pendingRange
    val highlights = if (tooMany) List() else wanted(state.next)
    val reply = { ...clear(state), held: state.next, highlights: highlights, highlight: if (tooMany) -1 else highlight(state.next),
      pending: if (key != -1) -1 else index, selected: key, proposed: if (key == -1) highlights else List(index),
      changes: if (key == -1) List() else List(change(state.next, index, "replaced")), replacement: key != -1,
      stopped: tooMany, finished: true, anchor: if (many and key >= 0) index else if (anchorHeld) state.anchor else -1,
      pendingRange: bounds, rangeAsked: bounds != noRange and state.rangeAsked }
    state' = if (bounds != noRange and holds(state.next, bounds)) sendRange(reply, bounds) else reply,
  }
  action step = any {
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    userSelect(index),
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    userSelectPlaceholder(index),
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    userCommandClick(index),
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    all { state.mode == "many", index < state.held.total, userShiftClick(index) },
    rangeAsksWindow, userSelectAll, engineHandlesSelectAll, engineMany,
    userDeselect,
    nondet index = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    userActivate(index),
    nondet key = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    engineSetSelected(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineInsertRow(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineRemoveRow(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineToggleSelected(key),
    windowDropsRows,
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
  val invAtMostOne = state.stopped == (state.mode == "one" and wanted(state.held).length() > 1)
  val invEventsAreTheDifference = {
    val expected = if (state.replacement) listMap(state.proposed, i => change(state.held, i, "replaced"))
      else if (state.proposed.length() == 0) List()
      else diff(state.held, state.highlights, state.proposed)
    state.changes == expected and listSet(listMap(state.changes, c => c.key)).size() == state.changes.length()
  }
  val invAddedAtHeldRow = listSet(listFilter(state.changes, c => c.kind == "added"))
    .forall(c => listSet(listMap(state.held.rows, r => r.key)).contains(c.key))
  val invRangeBounded = state.pendingRange == noRange or all {
    state.pendingRange.high - state.pendingRange.low + 1 <= 10000,
    state.pendingRange.low <= state.pendingRange.clicked,
    state.pendingRange.clicked <= state.pendingRange.high,
  }
  val invAnchorHeld = state.anchor == -1 or at(state.held, state.anchor) >= 0
  val invSelectAllSelectsNothing = not(state.selectAllSent) or state.changes.length() == 0
    and state.highlights == wanted(state.held)
  val allInvariants = and {
    invHighlightIsEngine, invNoEcho, invSelectAtHeldRow, invPendingInTable, invAtMostOne,
    invEventsAreTheDifference, invAddedAtHeldRow, invRangeBounded, invAnchorHeld, invSelectAllSelectsNothing,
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

  run shiftPastWindowTest = init.then(mount).then(engineMany).then(userSelect(0)).then(userShiftClick(2))
    .expect(state.pendingRange == { low: 0, high: 2, clicked: 2 })
    .then(rangeAsksWindow).then(engineInsertRow(2)).then(finish)
    .expect(state.changes == List({ key: 1, kind: "added" }, { key: 2, kind: "added" }) and allInvariants)
  run commandClickRemovesTest = init.then(mount).then(engineMany).then(engineToggleSelected(1)).then(finish)
    .then(userCommandClick(0)).expect(state.changes == List({ key: 0, kind: "removed" }) and allInvariants)
  run selectAllIgnoredTest = init.then(mount).then(engineMany).then(userSelectAll)
    .expect(state.highlights == List(0) and not(state.selectAllSent) and allInvariants)
  run anchorScrolledAwayTest = init.then(mount).then(engineMany).then(userSelect(0))
    .then(windowDropsRows).then(finish).expect(state.anchor == -1)
    .then(userShiftClick(1)).expect(state.changes == List({ key: 1, kind: "replaced" }) and allInvariants)
  run reverseShiftClampedTest = init.then(engineMany).then(engineWindow(20000, 30000))
    .then(engineInsertRow(0)).then(finish).then(userSelect(20000)).then(userShiftClick(1))
    .expect(state.pendingRange == { low: 1, high: 10000, clicked: 1 } and allInvariants)

}
