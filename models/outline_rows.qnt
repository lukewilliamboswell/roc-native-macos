module outline_rows_rules {
  type Row = { key: int, depth: int, disclosure: str, selected: bool }
  type Request = { key: int, word: str }
  type Outline = {
    rows: List[Row], pending: List[Row], index: int -> List[Row],
    open: Set[int], asked: List[Request], highlight: Set[int],
    beforeRequest: List[Row], openBeforeRequest: Set[int], userAction: bool,
  }
  var state: Outline

  pure def rowKeys(rows) = rows.indices().map(i => rows[i].key)
  pure def openKeys(rows) = rows.indices().filter(i => rows[i].disclosure == "expanded").map(i => rows[i].key)
  pure def selectedKeys(rows) = rows.indices().filter(i => rows[i].selected).map(i => rows[i].key)
  pure def entry(rows, key) = rows.indices().fold(-1, (found, i) => if (rows[i].key == key) i else found)
  pure def depthsWellFormed(rows) = rows.indices().forall(i =>
    if (i == 0) rows[i].depth == 0 else 0 <= rows[i].depth and rows[i].depth <= rows[i - 1].depth + 1)
  pure def children(index, key) = if (key.in(index.keys())) index.get(key) else List()
  pure def removeAt(rows, at) = rows.slice(0, at).concat(rows.slice(at + 1, rows.length()))
  pure def insertAt(rows, at, row) = rows.slice(0, at).append(row).concat(rows.slice(at, rows.length()))

  pure def buildIndex(rows: List[Row]): int -> List[Row] = {
    val result = rows.foldl({ ancestors: List(), index: Map() }, (acc, row) => {
      val ancestors = acc.ancestors.slice(0, row.depth)
      val parent = if (row.depth == 0) -1 else ancestors[row.depth - 1]
      { ancestors: ancestors.append(row.key), index: acc.index.put(parent, children(acc.index, parent).append(row)) }
    })
    result.index
  }

  pure def preorder(index: int -> List[Row], count: int): List[Row] = {
    val result = 0.range(count).foldl({ left: children(index, -1), visited: List() }, (acc, _) => {
      if (acc.left.length() == 0) acc else {
        val first = acc.left[0]
        { left: children(index, first.key).concat(acc.left.slice(1, acc.left.length())),
          visited: acc.visited.append(first) }
      }
    })
    result.visited
  }

  pure def childrenOfExpanded(rows, index) = rows.indices().forall(i =>
    rows[i].disclosure == "expanded" or children(index, rows[i].key) == List())

  action init = state' = {
    rows: List(), pending: List(), index: Map(), open: Set(), asked: List(), highlight: Set(),
    beforeRequest: List(), openBeforeRequest: Set(), userAction: false,
  }

  action request(key, from, word) = {
    val i = entry(state.rows, key)
    all {
      state.pending == state.rows,
      if (i == -1) false else state.rows[i].disclosure == from,
      state' = { ...state, userAction: true, beforeRequest: state.rows, openBeforeRequest: state.open,
        asked: state.asked.append({ key: key, word: word }) },
    }
  }
  action userExpand(key) = request(key, "collapsed", "expand")
  action userCollapse(key) = request(key, "expanded", "collapse")
  action arrowRight(key) = all { key.in(state.highlight), userExpand(key) }
  action arrowLeft(key) = all { key.in(state.highlight), userCollapse(key) }

  action engineSetDisclosure(key, disclosure) = {
    val i = entry(state.pending, key)
    all {
      i >= 0,
      state' = { ...state, userAction: false,
        pending: state.pending.replaceAt(i, { ...state.pending[i], disclosure: disclosure }) },
    }
  }
  action engineInsertRow(key, at, depth, disclosure, selected) = all {
    not(key.in(rowKeys(state.pending))),
    0 <= at and at <= state.pending.length(),
    state' = { ...state, userAction: false,
      pending: insertAt(state.pending, at, { key: key, depth: depth, disclosure: disclosure, selected: selected }) },
  }
  action engineRemoveRow(key) = {
    val i = entry(state.pending, key)
    all {
      i >= 0,
      state' = { ...state, userAction: false, pending: removeAt(state.pending, i) },
    }
  }
  action engineMoveRow(key, at, depth) = {
    val i = entry(state.pending, key)
    all {
      i >= 0, 0 <= at and at < state.pending.length(), i != at,
      state' = { ...state, userAction: false,
        pending: insertAt(removeAt(state.pending, i), at, { ...state.pending[i], depth: depth }) },
    }
  }
  action finish = all {
    depthsWellFormed(state.pending),
    if (depthsWellFormed(state.pending)) childrenOfExpanded(state.pending, buildIndex(state.pending)) else false,
    selectedKeys(state.pending).size() <= 1,
    state' = { ...state, userAction: false, rows: state.pending, index: buildIndex(state.pending),
      open: openKeys(state.pending), highlight: selectedKeys(state.pending), asked: List() },
  }

  action step = {
    nondet key = Set(1, 2, 3, 4).oneOf()
    nondet at = Set(0, 1, 2, 3).oneOf()
    nondet depth = Set(0, 1, 2).oneOf()
    nondet disclosure = Set("leaf", "collapsed", "expanded").oneOf()
    nondet selected = Set(true, false).oneOf()
    any {
      userExpand(key), userCollapse(key), arrowRight(key), arrowLeft(key),
      engineSetDisclosure(key, disclosure), engineInsertRow(key, at, depth, disclosure, selected),
      engineRemoveRow(key), engineMoveRow(key, at, depth), finish,
    }
  }

  val invDepthsWellFormed = depthsWellFormed(state.rows)
  val invIndexIsRows = preorder(state.index, state.rows.length()) == state.rows
  val invOpenIsEngine = state.open == openKeys(state.rows)
  val invUserNeverOpens = not(state.userAction) or (state.rows == state.beforeRequest and state.open == state.openBeforeRequest)
  val invCollapsedHasNoChildren = childrenOfExpanded(state.rows, state.index)
  val invNoDanglingHighlight = state.highlight.subseteq(rowKeys(state.rows))
  val allInvariants = and {
    invDepthsWellFormed, invIndexIsRows, invOpenIsEngine, invUserNeverOpens,
    invCollapsedHasNoChildren, invNoDanglingHighlight,
  }

  run expandThenCollapseParentTest = init.then(engineInsertRow(1, 0, 0, "collapsed", false)).then(finish)
    .then(userExpand(1)).expect(state.open == Set() and state.asked == List({ key: 1, word: "expand" }))
    .then(engineSetDisclosure(1, "expanded")).then(engineInsertRow(2, 1, 1, "leaf", true)).then(finish)
    .expect(state.open == Set(1) and state.highlight == Set(2))
    .then(userCollapse(1)).then(engineRemoveRow(2)).then(engineSetDisclosure(1, "collapsed")).then(finish)
    .expect(state.rows.length() == 1 and state.open == Set() and state.highlight == Set() and allInvariants)

  run removeExpandedSubtreeTest = init
    .then(engineInsertRow(1, 0, 0, "expanded", false)).then(engineInsertRow(2, 1, 1, "expanded", true))
    .then(engineInsertRow(3, 2, 2, "leaf", false)).then(finish)
    .then(engineRemoveRow(1)).then(engineRemoveRow(2)).then(engineRemoveRow(3)).then(finish)
    .expect(state.rows == List() and state.open == Set() and state.highlight == Set() and allInvariants)

  run appRefusesExpandTest = init.then(engineInsertRow(1, 0, 0, "collapsed", false)).then(finish)
    .then(userExpand(1)).then(finish)
    .expect(state.open == Set() and state.rows[0].disclosure == "collapsed" and allInvariants)

  run leftRightKeysTest = init.then(engineInsertRow(1, 0, 0, "collapsed", true)).then(finish)
    .then(arrowRight(1)).then(engineSetDisclosure(1, "expanded")).then(finish)
    .then(arrowLeft(1)).expect(state.open == Set(1) and state.asked == List({ key: 1, word: "collapse" }))
    .then(engineSetDisclosure(1, "collapsed")).then(finish)
    .expect(state.open == Set() and state.highlight == Set(1) and allInvariants)

  run rowsArriveBeforeDisclosureTest = init.then(engineInsertRow(1, 0, 0, "collapsed", false)).then(finish)
    .then(engineInsertRow(2, 1, 1, "leaf", false)).then(engineSetDisclosure(1, "expanded")).then(finish)
    .expect(state.open == Set(1) and rowKeys(state.rows) == Set(1, 2) and allInvariants)
    .then(engineRemoveRow(2)).then(engineSetDisclosure(1, "collapsed")).then(finish)
    .then(engineSetDisclosure(1, "expanded")).then(engineInsertRow(2, 1, 1, "leaf", false)).then(finish)
    .expect(state.open == Set(1) and rowKeys(state.rows) == Set(1, 2) and allInvariants)
}

module outline_rows {
  import outline_rows_rules.*
}
