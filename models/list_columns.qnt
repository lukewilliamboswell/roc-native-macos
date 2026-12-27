module list_columns_rules {
  type Width = { key: int, min: int, max: int, points: int }
  type Layout = { shown: List[int], widths: List[Width] }
  type Archive = None | Saved(Layout)
  type Sort = Unsorted | Sorted({ key: int, ascending: bool })
  type Cell = { rowKey: int, colKey: int, value: str, locked: bool }
  type Draft = {
    rowKey: int, colKey: int, draft: str, baseline: str, session: int,
  }
  type Editor = Idle | Editing(Draft)
  type HeldWrite = NoWrite | Held(str)
  type Ending = {
    edit: Draft, visible: str, expected: str, committed: bool, cancelled: bool, deleted: bool,
  }
  type Edits = {
    rows: List[int], cells: List[Cell], editor: Editor, heldWrite: HeldWrite,
    nextSession: int, originRow: int, originColumn: int, endings: List[Ending],
  }
  type Columns = {
    schema: int, declared: List[int], shown: List[int], widths: List[Width],
    cells: List[int], saved: Archive, restored: bool,
    sortableKeys: List[int], arrow: Sort, sortAttr: Sort, pending: Sort, requests: int, reported: List[Sort],
    edits: Edits,
  }
  var state: Columns

  pure def declared(schema) =
    if (schema == 0) List(0, 1, 2)
    else if (schema == 1) List(1, 2, 3)
    else List(3, 0, 2)

  pure def clamp(w, points) =
    if (points < w.min) w.min else if (points > w.max) w.max else points

  pure def defaults(schema, key) =
    { key: key, min: 40 + 5 * key, max: if (schema == 1) 100 else 180, points: 80 + 5 * key }

  pure def savedOrder(saved) = match saved {
    | None => List()
    | Saved(layout) => layout.shown
  }
  pure def hasId(ids, key) = ids.indices().exists(i => ids[i] == key)
  pure def knownOnly(shown, ids) = shown.foldl(List(), (out, key) =>
    if (hasId(ids, key)) out.append(key) else out)
  pure def restoredOrder(saved, ids) = {
    val kept = knownOnly(savedOrder(saved), ids)
    ids.foldl(kept, (out, key) => if (hasId(kept, key)) out else out.append(key))
  }
  pure def restoredWidth(saved, w) = match saved {
    | None => w
    | Saved(layout) => layout.widths.foldl(w, (out, old) =>
        if (old.key == w.key) { ...w, points: clamp(w, old.points) } else out)
  }

  pure def cellIndices(ids, shown) = shown.foldl(List(), (out, key) =>
    out.append(ids.indices().fold(-1, (index, i) => if (ids[i] == key) i else index)))

  pure def editingTable(ids: List[int]): Edits = {
    val rows = List(0, 1)
    val cells = rows.foldl(List(), (out, row) =>
      ids.foldl(out, (acc, key) => acc.append({
        rowKey: row, colKey: key, value: "original", locked: false
      })))
    { rows: rows, cells: cells, editor: Idle, heldWrite: NoWrite,
      nextSession: 0, originRow: -1, originColumn: -1, endings: List() }
  }

  pure def opened(schema: int, saved: Archive): Columns = {
    val ids = declared(schema)
    val shown = restoredOrder(saved, ids)
    val widths = ids.foldl(List(), (out, key) => out.append(restoredWidth(saved, defaults(schema, key))))
    { schema: schema, declared: ids, shown: shown, widths: widths,
      cells: cellIndices(ids, shown), saved: saved, restored: true,
      sortableKeys: ids.foldl(List(), (out, key) => if (key == 1) out else out.append(key)),
      arrow: Unsorted, sortAttr: Unsorted, pending: Unsorted, requests: 0, reported: List(), edits: editingTable(ids) }
  }

  action init = state' = opened(0, None)
  action reorder(from, destination) = all {
    state.pending == Unsorted,
    val key = state.shown[from]
    val rest = state.shown.slice(0, from).concat(state.shown.slice(from + 1, 3))
    val shown = rest.slice(0, destination).append(key).concat(rest.slice(destination, 2))
    state' = { ...state, shown: shown, cells: cellIndices(state.declared, shown), restored: false },
  }
  action resize(index, points) = all {
    state.pending == Unsorted,
    val key = state.shown[index]
    val widths = state.widths.foldl(List(), (out, w) =>
      out.append(if (w.key == key) { ...w, points: clamp(w, points) } else w))
    state' = { ...state, widths: widths, restored: false },
  }
  action save = all {
    state.pending == Unsorted,
    state' = { ...state, saved: Saved({ shown: state.shown, widths: state.widths }), restored: false },
  }
  action restore = redeclare(state.schema)
  action redeclare(schema) = all {
    state.pending == Unsorted,
    state.edits.editor == Idle,
    state' = { ...opened(schema, state.saved), requests: state.requests, reported: state.reported },
  }

  pure def requestsAscending(order, key) = match order {
    | Unsorted => true
    | Sorted(current) => current.key != key or not(current.ascending)
  }

  // A header choice waits to be delivered. AppKit changes its arrow and calls
  // the host in one synchronous step, so the transient arrow is unobservable.
  action pressHeader(key) = all {
    state.pending == Unsorted,
    hasId(state.sortableKeys, key),
    state' = { ...state, pending: Sorted({ key: key, ascending: requestsAscending(state.arrow, key) }), requests: state.requests + 1 },
  }

  // A press on a header is input after the edit, so the edit ends first.
  action reportSort = all {
    state.pending != Unsorted,
    val edits = if (state.edits.editor == Idle) state.edits else finishEdit(state.edits, false, false)
    state' = { ...state, edits: edits, arrow: state.sortAttr, pending: Unsorted, reported: state.reported.append(state.pending) },
  }

  action engineSort(key, ascending) = all {
    state.pending == Unsorted,
    key == -1 or hasId(state.sortableKeys, key),
    val order = if (key == -1) Unsorted else Sorted({ key: key, ascending: ascending })
    state' = { ...state, sortAttr: order, arrow: order },
  }

  pure def sameCell(c, r, k) = c.rowKey == r and c.colKey == k
  pure def hasCell(edits, r, k) = edits.cells.indices().exists(i => sameCell(edits.cells[i], r, k))
  pure def liveDraft(edits, r, k) = match edits.editor {
    | Idle => false
    | Editing(edit) => sameCell(edit, r, k)
  }
  pure def draftOf(edits) = match edits.editor {
    | Idle => { rowKey: -1, colKey: -1, draft: "", baseline: "", session: -1 }
    | Editing(edit) => edit
  }
  pure def cellAt(edits, r, k) = edits.cells.foldl(
    { rowKey: r, colKey: k, value: "", locked: true }, (out, cell) =>
    if (sameCell(cell, r, k)) cell else out)

  action beginEdit(editRow, editColumn) = all {
    state.edits.editor == Idle,
    state.pending == Unsorted,
    not(cellAt(state.edits, editRow, editColumn).locked),
    val cell = cellAt(state.edits, editRow, editColumn)
    val edit = { rowKey: editRow, colKey: editColumn, draft: cell.value, baseline: cell.value, session: state.edits.nextSession }
    state' = { ...state, edits: { ...state.edits, editor: Editing(edit), nextSession: edit.session + 1,
      originRow: editRow, originColumn: editColumn } },
  }
  action typeDraft(text) = all {
    state.edits.editor != Idle,
    val edit = draftOf(state.edits)
    state' = { ...state, edits: { ...state.edits, editor: Editing({ ...edit, draft: text }) } },
  }
  pure def writeCell(edits, r, k, value) = edits.cells.foldl(List(), (out, cell) =>
    out.append(if (sameCell(cell, r, k)) { ...cell, value: value } else cell))

  action engineWritesValue(editRow, editColumn, text) = all {
    hasCell(state.edits, editRow, editColumn),
    val editing = liveDraft(state.edits, editRow, editColumn)
    state' = { ...state, edits: if (editing) { ...state.edits, heldWrite: Held(text) }
      else { ...state.edits, cells: writeCell(state.edits, editRow, editColumn, text) } },
  }

  pure def finishEdit(edits: Edits, cancelled: bool, deleted: bool): Edits = {
    val edit = draftOf(edits)
    val visible = match edits.heldWrite {
      | NoWrite => edit.baseline
      | Held(value) => value
    }
    val cells = writeCell(edits, edit.rowKey, edit.colKey, visible)
    val changed = edit.draft != edit.baseline
    val ending = { edit: edit, visible: cellAt({ ...edits, cells: cells }, edit.rowKey, edit.colKey).value,
      expected: visible, committed: changed and not(cancelled) and not(deleted),
      cancelled: cancelled, deleted: deleted }
    { ...edits, editor: Idle, heldWrite: NoWrite, cells: cells, endings: edits.endings.append(ending) }
  }

  action commit = all {
    state.edits.editor != Idle,
    state' = { ...state, edits: finishEdit(state.edits, false, false) },
  }
  action cancel = all {
    state.edits.editor != Idle,
    state' = { ...state, edits: finishEdit(state.edits, true, false) },
  }
  action rowLeavesWindow = all {
    commit,
  }
  action reload = all {
    state.edits.editor != Idle,
    state' = { ...state, edits: finishEdit(state.edits, false, false) },
  }
  action engineLocksCell(editRow, editColumn) = all {
    hasCell(state.edits, editRow, editColumn),
    val edits = if (liveDraft(state.edits, editRow, editColumn)) finishEdit(state.edits, false, false) else state.edits
    val cells = edits.cells.foldl(List(), (out, cell) =>
      out.append(if (sameCell(cell, editRow, editColumn)) { ...cell, locked: true } else cell))
    state' = { ...state, edits: { ...edits, cells: cells } },
  }
  action engineMovesRow = all {
    state.edits.rows.length() == 2,
    state' = { ...state, edits: { ...state.edits, rows: List(state.edits.rows[1], state.edits.rows[0]) } },
  }
  action engineRemovesRow(editRow) = all {
    hasId(state.edits.rows, editRow),
    val edits = if (draftOf(state.edits).rowKey == editRow) finishEdit(state.edits, true, true) else state.edits
    val rows = edits.rows.foldl(List(), (out, row) => if (row == editRow) out else out.append(row))
    val cells = edits.cells.foldl(List(), (out, cell) => if (cell.rowKey == editRow) out else out.append(cell))
    state' = { ...state, edits: { ...edits, rows: rows, cells: cells } },
  }

  action step = any {
    reportSort,
    nondet key = Set(0, 1, 2, 3).oneOf()
    pressHeader(key),
    nondet sortKey = Set(-1, 0, 1, 2, 3).oneOf()
    nondet ascending = Set(true, false).oneOf()
    engineSort(sortKey, ascending),
    nondet from = Set(0, 1, 2).oneOf()
    nondet destination = Set(0, 1, 2).oneOf()
    reorder(from, destination),
    nondet index = Set(0, 1, 2).oneOf()
    nondet points = Set(20, 65, 115, 200).oneOf()
    resize(index, points),
    save, restore,
    nondet schema = Set(0, 1, 2).oneOf()
    redeclare(schema),
    nondet editRow = Set(0, 1).oneOf()
    nondet editColumn = Set(0, 1, 2, 3).oneOf()
    beginEdit(editRow, editColumn),
    nondet text = Set("original", "changed", "updated", "").oneOf()
    typeDraft(text),
    nondet editRow = Set(0, 1).oneOf()
    nondet editColumn = Set(0, 1, 2, 3).oneOf()
    nondet text = Set("original", "changed", "updated", "").oneOf()
    engineWritesValue(editRow, editColumn, text),
    nondet editRow = Set(0, 1).oneOf()
    nondet editColumn = Set(0, 1, 2, 3).oneOf()
    engineLocksCell(editRow, editColumn),
    nondet editRow = Set(0, 1).oneOf()
    engineRemovesRow(editRow),
    engineMovesRow,
    commit, cancel, rowLeavesWindow, reload,
  }

  val invPermutation = state.shown.length() == state.declared.length()
    and state.shown.indices().forall(i => state.shown.indices().forall(j => i == j or state.shown[i] != state.shown[j]))
    and state.shown.indices().forall(i => hasId(state.declared, state.shown[i]))
  val invCellFollowsKey = state.shown.indices().forall(i => state.declared[state.cells[i]] == state.shown[i])
  val invWidthInBounds = state.widths.indices().forall(i =>
    state.widths[i].points >= state.widths[i].min and state.widths[i].points <= state.widths[i].max)
  val invRestoreKnownOnly = not(state.restored) or {
    val savedIds = savedOrder(state.saved)
    val retained = knownOnly(savedIds, state.declared)
    val appended = state.declared.foldl(List(), (out, key) =>
      if (hasId(savedIds, key)) out else out.append(key))
    state.shown.slice(0, retained.length()) == retained
      and state.shown.slice(retained.length(), state.shown.length()) == appended
  }
  val invArrowIsEngine = state.arrow == state.sortAttr
  val invNoEcho = state.reported.length() + (if (state.pending == Unsorted) 0 else 1) == state.requests
  val invSortNamesColumn = match state.sortAttr {
    | Unsorted => true
    | Sorted(order) => hasId(state.sortableKeys, order.key)
  }
  val invEditorOnLiveCell = match state.edits.editor {
    | Idle => state.edits.heldWrite == NoWrite
    | Editing(edit) =>
      hasId(state.edits.rows, edit.rowKey) and hasId(state.declared, edit.colKey) and
      not(cellAt(state.edits, edit.rowKey, edit.colKey).locked)
  }
  val invEditorFollowsKeys = match state.edits.editor {
    | Idle => true
    | Editing(edit) => edit.rowKey == state.edits.originRow and edit.colKey == state.edits.originColumn
  }
  val invOneEnding = {
    val endings = state.edits.endings
    endings.indices().forall(i =>
      endings[i].edit.session == i and (not(endings[i].committed) or
        not(endings[i].cancelled or endings[i].deleted))) and
    endings.length() + (if (state.edits.editor == Idle) 0 else 1) == state.edits.nextSession
  }
  val invCommitOnlyIfChanged = state.edits.endings.indices().forall(i =>
    val entry = state.edits.endings[i]
    not(entry.committed) or entry.edit.draft != entry.edit.baseline)
  val invHeldWriteShown = state.edits.endings.indices().forall(i =>
    state.edits.endings[i].visible == state.edits.endings[i].expected)

  val allInvariants = and {
    invPermutation, invCellFollowsKey, invWidthInBounds, invRestoreKnownOnly,
    invArrowIsEngine, invNoEcho, invSortNamesColumn,
    invEditorOnLiveCell, invEditorFollowsKeys, invOneEnding, invCommitOnlyIfChanged, invHeldWriteShown,
  }

  run reorderThenResizeTest = init.then(reorder(2, 0)).then(resize(0, 200))
    .expect(state.shown == List(2, 0, 1) and state.widths[2].points == 180 and allInvariants)
  run restoreAfterColumnRemovedTest = init.then(reorder(2, 0)).then(reorder(1, 0)).then(resize(1, 200))
    .then(save).then(redeclare(1))
    .expect(state.shown == List(2, 1, 3) and state.widths[1].points == 100 and allInvariants)

  run pressTwiceReversesTest = init.then(pressHeader(0)).then(reportSort).then(engineSort(0, true))
    .then(pressHeader(0)).then(reportSort).then(engineSort(0, false))
    .expect(state.arrow == Sorted({ key: 0, ascending: false }) and
      state.reported == List(Sorted({ key: 0, ascending: true }), Sorted({ key: 0, ascending: false })) and allInvariants)

  run appRefusesSortTest = init.then(engineSort(2, true)).then(pressHeader(0)).then(reportSort)
    .expect(state.arrow == Sorted({ key: 2, ascending: true }) and
      state.reported == List(Sorted({ key: 0, ascending: true })) and allInvariants)

  run reorderColumnWhileEditingTest = init.then(beginEdit(0, 0)).then(typeDraft("new"))
    .then(reorder(0, 2)).then(engineMovesRow)
    .expect(state.shown[2] == 0 and state.edits.rows[1] == 0 and
      draftOf(state.edits).draft == "new" and allInvariants)
    .then(commit).expect(state.edits.endings[0].committed and allInvariants)

  run sortEndsTheEditTest = init.then(beginEdit(0, 0)).then(typeDraft("new")).then(pressHeader(0)).then(reportSort)
    .expect(state.edits.endings.length() == 1 and state.edits.endings[0].committed and
      state.edits.editor == Idle and allInvariants)

  run rowScrollsOutWhileEditingTest = init.then(beginEdit(0, 0)).then(typeDraft("new"))
    .then(rowLeavesWindow)
    .expect(state.edits.endings[0].committed and state.edits.editor == Idle and allInvariants)

  run rowDeletedWhileEditingTest = init.then(beginEdit(0, 0)).then(typeDraft("new"))
    .then(engineRemovesRow(0))
    .expect(not(state.edits.endings[0].committed) and state.edits.editor == Idle and allInvariants)

  run engineWritesDuringEditTest = init.then(beginEdit(0, 0)).then(typeDraft("new"))
    .then(engineWritesValue(0, 0, "latest"))
    .expect(draftOf(state.edits).draft == "new" and cellAt(state.edits, 0, 0).value == "original")
    .then(commit)
    .expect(state.edits.endings[0].committed and cellAt(state.edits, 0, 0).value == "latest" and allInvariants)

  run escapeSendsNothingTest = init.then(beginEdit(0, 0)).then(typeDraft("new"))
    .then(engineWritesValue(0, 0, "latest")).then(cancel)
    .expect(not(state.edits.endings[0].committed) and cellAt(state.edits, 0, 0).value == "latest" and allInvariants)
}
