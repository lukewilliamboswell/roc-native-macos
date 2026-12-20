module row_window_rules {
  type Window = { start: int, count: int }
  type RowState = {
    total: int, nextTotal: int, nextStart: int, windowed: bool,
    held: Window, asked: Window, visible: Window, rows: List[int], children: List[int],
    open: bool, changes: int, cleared: bool, pending: int, selected: int,
    selectedID: int, change: str, finished: bool, delivered: int, request: Window, previousAsked: Window, nextID: int
  }
  var state: RowState
  pure val empty = { start: 0, count: 0 }
  pure def min(a, b) = if (a < b) a else b
  pure def max(a, b) = if (a > b) a else b
  pure def clamp(interval, total) = {
    val first = min(interval.start, total)
    { start: first, count: min(interval.count, total - first) }
  }
  action init = state' = {
    total: 0, nextTotal: 0, nextStart: 0, windowed: false,
    held: empty, asked: empty, visible: empty, rows: List(), children: List(),
    open: false, changes: 0, cleared: false, pending: -1, selected: -1, selectedID: -1,
    change: "none", finished: false, delivered: -1, request: empty, previousAsked: empty, nextID: 1,
  }
  action update(s) = state' = { ...s, change: "none", finished: false, delivered: -1, request: empty, previousAsked: state.asked }

  action begin = all { not(state.open), update({ ...state, open: true, changes: 0, cleared: false }) }
  pure def insertAt(rows, at, id) = rows.slice(0, at).append(id).concat(rows.slice(at, rows.length()))
  pure def removeAt(rows, at) = rows.slice(0, at).concat(rows.slice(at + 1, rows.length()))
  pure def rowAt(rows, held, index) =
    if (index >= held.start and index < held.start + held.count) rows[index - held.start] else -1
  action inserted(at, amount) = all {
    state.open, at >= 0, at <= state.children.length(), amount > 0,
    val added = 0.to(amount - 1).fold(List(), (out, _) => out.append(state.nextID + out.length()))
    update({ ...state, nextID: state.nextID + amount, changes: state.changes + amount,
      children: state.children.slice(0, at).concat(added).concat(state.children.slice(at, state.children.length())) }),
  }
  action removed(at) = all {
    state.open, at >= 0, at < state.children.length(),
    update({ ...state, changes: state.changes + 1, children: removeAt(state.children, at) }),
  }
  action moved(from, destination) = all {
    state.open, from >= 0, from < state.children.length(), destination >= 0, destination < state.children.length(),
    update({ ...state, changes: state.changes + 1, children: insertAt(removeAt(state.children, from), destination, state.children[from]) }),
  }
  action cleared = all {
    state.open,
    update({ ...state, children: List(), cleared: true }),
  }
  action engineWindow(start) = all { state.open, update({ ...state, windowed: true, nextStart: start }) }
  action engineCount(total) = all { state.open, update({ ...state, nextTotal: total }) }
  action finish = all {
    state.open,
    val total = if (state.windowed) state.nextTotal else state.children.length()
    val start = if (state.windowed) state.nextStart else 0
    val count = state.children.length()
    val stale = state.windowed and start + count > total
    val held = clamp({ start: start, count: count }, total)
    val replacement = rowAt(state.children, held, state.selected)
    val changed = state.selectedID != -1 and state.selectedID != replacement
    val moved = if (changed) state.children.indices().fold(-1, (found, i) =>
      if (i < held.count and state.children[i] == state.selectedID) held.start + i else found) else -1
    val selected = if (moved != -1) moved
      else if (state.selected >= total or (changed and replacement != -1)) -1 else state.selected
    val loadedID = rowAt(state.children, held, selected)
    val selectedID = if (selected == -1) -1 else if (loadedID != -1) loadedID else state.selectedID
    val pending = if (count == 0 or stale or total < state.total or state.pending != selected) -1 else state.pending
    val arrives = pending >= held.start and pending < held.start + held.count
    val change = if (state.windowed)
      (if (total != state.total or stale) "reload" else "refresh")
      else if (state.cleared or state.changes > 64) "reload"
      else if (state.changes > 0) "patch" else "none"
    state' = { ...state, open: false, total: total, held: held, rows: state.children,
      asked: if (total != state.total) empty else state.asked,
      visible: clamp(state.visible, total), selected: selected, selectedID: selectedID,
      pending: if (arrives) -1 else pending,
      delivered: if (arrives) state.children[pending - held.start] else -1,
      request: empty, previousAsked: state.asked, change: change, finished: true },
  }

  action scroll(first) = all { not(state.open), update({ ...state, visible: clamp({ ...state.visible, start: first }, state.total) }) }
  action resize(count) = all { not(state.open), update({ ...state, visible: clamp({ ...state.visible, count: count }, state.total) }) }
  action selectPlaceholder(index) = all {
    not(state.open), state.windowed, state.rows.length() > 0, index >= 0, index < state.total,
    index < state.held.start or index >= state.held.start + state.held.count,
    update({ ...state, selected: index, selectedID: -1, pending: index }),
  }
  action selectLoaded(index) = {
    val id = rowAt(state.rows, state.held, index)
    all {
      not(state.open), state.windowed, id != -1,
      update({ ...state, selected: index, selectedID: id, pending: -1 }),
    }
  }
  action report = all {
    not(state.open),
    val shown = state.visible.count
    val first = state.visible.start
    val over = max(shown, 20)
    val end = state.held.start + state.held.count
    val near = (state.held.start > 0 and first < state.held.start + over / 2)
      or (end < state.total and first + shown > end - over / 2)
    val want = clamp({ start: max(first - over, 0), count: shown + 2 * over }, state.total)
    val canDraw = state.rows.length() > 0 or state.nextStart >= state.total
    val send = state.windowed and canDraw and shown > 0 and near and want != state.asked
    state' = { ...state, change: "none", finished: false, delivered: -1, previousAsked: state.asked,
      asked: if (send) want else state.asked, request: if (send) want else empty },
  }
  action step = any {
    begin,
    nondet at = 0.to(state.children.length()).oneOf()
    nondet amount = Set(1, 2, 65).oneOf()
    all { state.children.length() < 100, inserted(at, amount) },
    nondet at = state.children.indices().oneOf()
    removed(at),
    nondet from = state.children.indices().oneOf()
    nondet destination = state.children.indices().oneOf()
    moved(from, destination),
    cleared, finish, report,
    nondet first = Set(0, 12, 65, 90).oneOf()
    scroll(first),
    nondet count = Set(0, 8, 22).oneOf()
    resize(count),
    nondet start = Set(0, 40, 80).oneOf()
    engineWindow(start),
    nondet total = Set(0, 10, 65, 100, 200).oneOf()
    engineCount(total),
    nondet index = Set(0, 9, 70).oneOf()
    selectPlaceholder(index),
    nondet index = Set(0, 9, 70).oneOf()
    selectLoaded(index),
  }

  val invWindowInBounds = Set(state.held, state.asked).forall(w =>
    w.start >= 0 and w.count >= 0 and w.start + w.count <= state.total)
  val invVisibleInTable = state.visible.start >= 0 and state.visible.count >= 0 and
    state.visible.start + state.visible.count <= state.total
  val invOneRowOneNode = state.rows.foldl(Set(), (ids, id) => ids.union(Set(id))).size() == state.rows.length()
  val invOneRequestPerPass = state.request == empty or
    (state.request.count > 0 and state.request == state.asked and state.request != state.previousAsked)
  val invReloadOrPatch = not(state.finished) or
    (if (state.windowed) state.change == "reload" or state.change == "refresh"
     else if (state.changes > 64 or state.cleared) state.change == "reload"
     else if (state.changes > 0) state.change == "patch" else state.change == "none")
  val invPendingInTable = state.pending == -1 or
    (state.pending >= 0 and state.pending < state.total and state.delivered == -1)
  val invSelectionMatchesLoadedRow = {
    val loaded = rowAt(state.rows, state.held, state.selected)
    loaded == -1 or loaded == state.selectedID
  }
  val allInvariants = and {
    invWindowInBounds, invVisibleInTable, invOneRowOneNode, invOneRequestPerPass, invReloadOrPatch, invPendingInTable,
    invSelectionMatchesLoadedRow,
  }

  action mount = begin.then(engineWindow(0)).then(engineCount(200)).then(inserted(0, 65)).then(finish)
  run scrollPastWindowTest = init.then(mount).then(scroll(65)).then(resize(8)).then(report)
    .expect(state.request == { start: 45, count: 48 } and allInvariants)
    .then(report).expect(state.request == empty)
  run filterShrinksUnderScrollTest = init.then(mount).then(scroll(90)).then(resize(8))
    .then(selectPlaceholder(90)).then(begin).then(cleared).then(engineWindow(80)).then(engineCount(10)).then(finish)
    .expect(state.change == "reload" and state.pending == -1 and state.visible.count == 0 and allInvariants)
    .then(report).expect(state.request == empty)
    .then(scroll(0)).then(resize(8)).then(report).expect(state.request == { start: 0, count: 10 })
    .then(begin).then(engineWindow(0)).then(inserted(0, 10)).then(finish)
    .expect(state.held.count == 10 and allInvariants)
  run staleWindowAnswerTest = init.then(mount).then(scroll(65)).then(resize(8)).then(report)
    .then(scroll(115)).then(report)
    .expect(state.asked == { start: 95, count: 48 })
    .then(begin).then(engineWindow(45)).then(finish).then(report)
    .expect(state.request == empty and allInvariants)
  run bulkReloadTest = init.then(begin).then(inserted(0, 65)).then(finish)
    .expect(state.rows.length() == 65 and state.change == "reload" and allInvariants)
  run selectedRowThroughPlaceholderTest = init.then(mount).then(selectLoaded(0))
    .then(begin).then(engineWindow(200)).then(finish)
    .expect(state.selected == 0 and state.selectedID == 1)
    .then(begin).then(engineWindow(0)).then(finish)
    .expect(state.selected == 0 and state.selectedID == 1)
    .then(begin).then(engineWindow(200)).then(finish)
    .then(begin).then(removed(0)).then(inserted(0, 1)).then(engineWindow(0)).then(finish)
    .expect(state.selected == -1 and state.selectedID == -1 and state.delivered == -1 and allInvariants)
  run selectionFollowsMovedRowTest = init.then(mount).then(selectPlaceholder(65))
    .then(begin).then(engineWindow(65)).then(finish)
    .expect(state.delivered == 1 and state.selected == 65)
    .then(begin).then(moved(0, 1)).then(finish)
    .expect(state.selected == 66 and state.selectedID == 1 and state.delivered == -1 and allInvariants)
}
