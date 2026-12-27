module row_window_rules {
  type Window = { start: int, count: int }
  type ItemBinding = { item: int, index: int, node: int }
  type RowState = {
    presenter: str, perLine: int, topLine: int, shownLines: int, itemOwner: Set[ItemBinding],
    total: int, nextTotal: int, nextStart: int, windowed: bool,
    held: Window, asked: Window, visible: Window, rows: List[int], children: List[int],
    open: bool, changes: int, cleared: bool, pending: int, change: str, finished: bool, delivered: int, request: Window, previousAsked: Window, nextID: int
  }
  var state: RowState
  pure val empty = { start: 0, count: 0 }
  pure def min(a, b) = if (a < b) a else b
  pure def max(a, b) = if (a > b) a else b
  pure def clamp(interval, total) = {
    val first = min(interval.start, total)
    { start: first, count: min(interval.count, total - first) }
  }
  pure def within(inner, outer) =
    inner.start >= outer.start and inner.start + inner.count <= outer.start + outer.count
  pure def visibleTiles(top, lines, perLine, total) = clamp({ start: top * perLine, count: lines * perLine }, total)
  pure def keepVisible(owners, visible) = owners.filter(b => b.index >= visible.start and b.index < visible.start + visible.count)
  action init = state' = {
    presenter: "Table", perLine: 1, topLine: 0, shownLines: 0, itemOwner: Set(),
    total: 0, nextTotal: 0, nextStart: 0, windowed: false,
    held: empty, asked: empty, visible: empty, rows: List(), children: List(),
    open: false, changes: 0, cleared: false, pending: -1,
    change: "none", finished: false, delivered: -1, request: empty, previousAsked: empty, nextID: 1,
  }
  action update(s) = state' = { ...s, change: "none", finished: false, delivered: -1, request: empty, previousAsked: state.asked }

  action useTiles = all {
    not(state.open), state.presenter == "Table", state.total == 0, not(state.windowed),
    update({ ...state, presenter: "Tiles", topLine: 0, shownLines: 0 }),
  }
  action begin = all { not(state.open), update({ ...state, open: true, changes: 0, cleared: false }) }
  pure def insertAt(rows, at, id) = rows.slice(0, at).append(id).concat(rows.slice(at, rows.length()))
  pure def removeAt(rows, at) = rows.slice(0, at).concat(rows.slice(at + 1, rows.length()))
  pure def rowAt(rows, held, index) =
    if (index >= held.start and index < held.start + held.count) rows[index - held.start] else -1
  pure def hasRow(rows, id) = rows.indices().exists(i => rows[i] == id)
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
    val pending = if (stale or total < state.total) -1 else state.pending
    val arrives = pending >= held.start and pending < held.start + held.count
    // Rows that were held and still are stay in the table, and others come and go around them.
    val kept = state.rows.slice(0, state.held.count).select(row => hasRow(state.children, row)).length() > 0
    val change = if (state.windowed)
      (if (stale) "reload" else if (total == state.total) "refresh" else if (kept) "resize" else "reload")
      else if (state.cleared or state.changes > 64 or (state.presenter == "Tiles" and state.changes > 0)) "reload"
      else if (state.changes > 0) "patch" else "none"
    val visible = if (state.presenter == "Tiles") visibleTiles(state.topLine, state.shownLines, state.perLine, total)
      else clamp(state.visible, total)
    val owners = if (change == "reload" or change == "resize") Set() else keepVisible(state.itemOwner, visible)
      .filter(b => rowAt(state.children, held, b.index) == b.node)
    state' = { ...state, open: false, total: total, held: held, rows: state.children, itemOwner: owners,
      // Keep an unanswered request. Forget one whose answer other rows have replaced.
      asked: if (total != state.total or (within(state.asked, state.held) and not(within(state.asked, held)))) empty
        else state.asked,
      visible: visible,
      pending: if (arrives) -1 else pending,
      delivered: if (arrives) state.children[pending - held.start] else -1,
      request: empty, previousAsked: state.asked, change: change, finished: true },
  }

  action tileGeometry(top, lines, columns) = all {
    not(state.open), state.presenter == "Tiles",
    val visible = visibleTiles(top, lines, columns, state.total)
    update({ ...state, topLine: top, shownLines: lines, perLine: columns, visible: visible,
      itemOwner: keepVisible(state.itemOwner, visible) }),
  }
  action scroll(first) = if (state.presenter == "Tiles") tileGeometry(first / state.perLine, state.shownLines, state.perLine)
    else all { not(state.open), update({ ...state, visible: clamp({ ...state.visible, start: first }, state.total) }) }
  action resize(count) = if (state.presenter == "Tiles") tileGeometry(state.topLine, count, state.perLine)
    else all { not(state.open), update({ ...state, visible: clamp({ ...state.visible, count: count }, state.total) }) }
  // Equal 20-point tiles with a 4-point gap and 4-point side insets.
  action resizeWidth(width) = tileGeometry(state.topLine, state.shownLines, max(1, (width - 8 + 4) / 24))
  action recycle(slot, index) = all {
    not(state.open), state.presenter == "Tiles",
    index >= state.visible.start, index < state.visible.start + state.visible.count,
    val node = rowAt(state.rows, state.held, index)
    val others = state.itemOwner.filter(b => b.item != slot and b.node != node)
    update({ ...state, itemOwner: if (node < 0) others else others.union(Set({ item: slot, index: index, node: node })) }),
  }
  pure def holdsRow(window: Window, row: int): bool = row >= window.start and row < window.start + window.count
  // A gesture that waits for its row holds back the next one.
  action selectPlaceholder(index) = all {
    not(state.open), state.pending == -1, state.windowed, index >= 0, index < state.total,
    index < state.held.start or index >= state.held.start + state.held.count,
    update({ ...state, pending: index }),
  }
  action selectLoaded(index) = {
    val id = rowAt(state.rows, state.held, index)
    all {
      not(state.open), state.pending == -1, state.windowed, id != -1,
      update({ ...state, pending: -1 }),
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
    val from = max(first - over, 0)
    val want = clamp({ start: from, count: first + shown + over - from }, state.total)
    val canDraw = state.rows.length() > 0 or state.nextStart >= state.total
    val send = state.windowed and canDraw and shown > 0 and near and want != state.asked
    // The row of a waiting click stays in what the list asks for, because a
    // newer request takes the place of the one that loads it.
    val aside = state.pending != -1 and not(send and holdsRow(want, state.pending))
    val around = clamp({ start: max(state.pending - 20, 0), count: 41 }, state.total)
    val request = if (not(aside)) (if (send) want else empty)
      else if (holdsRow(state.asked, state.pending)) empty else around
    state' = { ...state, change: "none", finished: false, delivered: -1, previousAsked: state.asked,
      asked: if (request == empty) state.asked else request, request: request },
  }
  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    begin, useTiles,
    nondet at = 0.to(state.children.length()).oneOf()
    nondet amount = Set(1, 2, 65).oneOf()
    all { state.children.length() < 100, inserted(at, amount) },
    nondet at = state.children.indices().oneOf()
    removed(at),
    all {
      state.open,
      { nondet from = state.children.indices().oneOf()
        nondet destination = state.children.indices().oneOf()
        moved(from, destination) },
    },
    cleared, finish, report,
    nondet first = Set(0, 12, 65, 90).oneOf()
    scroll(first),
    nondet count = Set(0, 8, 22).oneOf()
    resize(count),
    nondet width = Set(9, 28, 76, 148).oneOf()
    resizeWidth(width),
    all {
      not(state.open), state.presenter == "Tiles",
      { nondet slot = Set(0, 1, 2).oneOf()
        nondet index = Set(0, 1, 9, 70).oneOf()
        recycle(slot, index) },
    },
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
  // What the list asks for has an overscan on both sides of the rows in sight,
  // of 20 rows or of as many as are in sight, and nothing beyond it.
  val invOneOverscanEachSide = state.request == empty or state.pending != -1 or {
    val first = state.visible.start
    val last = first + state.visible.count
    val over = max(state.visible.count, 20)
    val end = state.request.start + state.request.count
    and {
      state.request.start <= max(first - 20, 0), state.request.start >= first - over,
      end >= min(last + 20, state.total), end <= last + over,
    }
  }
  val invReloadOrPatch = not(state.finished) or
    (if (state.windowed) state.change == "reload" or state.change == "resize" or state.change == "refresh"
     else if (state.changes > 64 or state.cleared or (state.presenter == "Tiles" and state.changes > 0)) state.change == "reload"
     else if (state.changes > 0) state.change == "patch" else state.change == "none")
  val invPendingInTable = state.pending == -1 or
    (state.pending >= 0 and state.pending < state.total and state.delivered == -1)
  val invVisibleFromGeometry = state.presenter == "Table" or (
    state.perLine >= 1 and state.visible == visibleTiles(state.topLine, state.shownLines, state.perLine, state.total)
    and (state.visible.start == state.total or state.visible.start % state.perLine == 0)
    and (state.visible.start + state.visible.count == state.total or state.visible.count % state.perLine == 0))
  val invOneViewOneItem = state.itemOwner.forall(a => state.itemOwner.forall(b =>
    a == b or (a.item != b.item and a.node != b.node))) and state.itemOwner.forall(b =>
    b.node == rowAt(state.rows, state.held, b.index))
  val allInvariants = and {
    invVisibleFromGeometry, invOneViewOneItem, invWindowInBounds, invVisibleInTable, invOneRowOneNode, invOneRequestPerPass, invOneOverscanEachSide, invReloadOrPatch, invPendingInTable,
  }

  action mount = begin.then(engineWindow(0)).then(engineCount(200)).then(inserted(0, 65)).then(finish)
  run scrollPastWindowTest = init.then(mount).then(scroll(65)).then(resize(8)).then(report)
    .expect(state.request == { start: 45, count: 48 } and allInvariants)
    .then(report).expect(state.request == empty)
  run firstRequestAtTheTopTest = init.then(begin).then(engineWindow(0)).then(engineCount(200)).then(inserted(0, 16)).then(finish)
    .then(resize(8)).then(report).expect(state.request == { start: 0, count: 28 } and allInvariants)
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
  run replacedAnswerTest = init.then(mount).then(scroll(115)).then(resize(8)).then(report)
    .expect(state.request == { start: 95, count: 48 })
    .then(begin).then(engineWindow(80)).then(finish).then(report)
    .expect(state.request == empty and allInvariants)
    .then(begin).then(engineWindow(45)).then(finish).then(report)
    .expect(state.request == { start: 95, count: 48 } and allInvariants)
    .then(report).expect(state.request == empty and allInvariants)
  run rowAddedInWindowTest = init.then(mount).then(begin).then(engineCount(201)).then(inserted(0, 1)).then(finish)
    .expect(state.change == "resize" and state.held.count == 66 and allInvariants)
  run otherRowsReloadTest = init.then(mount).then(begin).then(cleared).then(engineCount(100)).then(inserted(0, 30)).then(finish)
    .expect(state.change == "reload" and allInvariants)
  run bulkReloadTest = init.then(begin).then(inserted(0, 65)).then(finish)
    .expect(state.rows.length() == 65 and state.change == "reload" and allInvariants)
  run widenChangesWindowTest = init.then(useTiles).then(mount).then(resize(4)).then(scroll(24))
    .then(report).expect(state.request == empty).then(resizeWidth(148)).then(report)
    .expect(state.perLine == 6 and state.visible == { start: 144, count: 24 }
      and state.request == { start: 120, count: 72 } and allInvariants)
  run recycleWhileWindowMovesTest = init.then(useTiles).then(mount).then(resize(4)).then(scroll(64))
    .then(recycle(0, 64)).then(recycle(0, 65)).expect(state.itemOwner == Set())
    .then(begin).then(cleared).then(engineWindow(60)).then(inserted(0, 30)).then(finish)
    .then(recycle(0, 65)).then(recycle(1, 65))
    .expect(state.itemOwner == Set({ item: 1, index: 65, node: 71 }) and allInvariants)
}
