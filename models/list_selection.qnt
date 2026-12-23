module list_selection_rules {
  type Row = { key: int, wants: bool, kind: str }
  // `order` is the engine's name for the order of all the rows.
  type Table = { rows: List[Row], start: int, total: int, order: int }
  type Change = { key: int, kind: str }
  // One event to the list, by place. The rows need not be held.
  type Event = { kind: str, added: Set[int], removed: Set[int], order: int }
  type Selection = {
    held: Table, next: Table, highlight: int, pending: int, selected: int, activated: int,
    deselected: bool, quietEvents: int, stopped: bool, finished: bool, selectWasHeld: bool,
    mode: str, highlights: List[int], anchor: int, event: Event,
    changes: List[Change],
    handlesSelectAll: bool, selectAllSent: bool,
    floatsPolicy: str, floating: int, scrollRow: int,
    // The app's selected places outside the held rows, and the places the last
    // gesture would select in a table that held every row.
    away: Set[int], wished: Set[int],
    // What the list believes, by place: the rows it knows about, those it
    // expects to be selected, those it has held, and the headings among them.
    seen: Set[int], believed: Set[int], observed: Set[int], blocked: Set[int],
    // The number of selected rows the app last sent, and the numbers that the
    // last gesture can lead to.
    count: int, fewest: int, most: int,
    // The numbers the app has yet to send, one for each gesture, oldest first.
    // The list can't see them. An app that asks a worker answers late.
    owed: List[int],
    // The turn of a gesture goes on. The app has yet to answer it.
    asking: bool,
    // Headings the list never saw, which it believes to be selected rows. An
    // app leaves them out of Select All.
    quiet: Set[int]
  }
  var state: Selection
  pure val noEvent: Event = { kind: "", added: Set(), removed: Set(), order: -1 }
  pure val empty: Table = { rows: List(), start: 0, total: 0, order: 1 }
  pure def at(table, index) =
    if (index >= table.start and index < table.total and index - table.start < table.rows.length())
      table.rows[index - table.start].key else -1
  pure def kindAt(table, index) =
    if (at(table, index) == -1) "item" else table.rows[index - table.start].kind
  pure def listSet(items) = items.foldl(Set(), (itemsSet, entry) => itemsSet.union(Set(entry)))
  pure def listFilter(items, keep) = items.foldl(List(), (out, entry) => if (keep(entry)) out.append(entry) else out)
  pure def listMap(items, transform) = items.foldl(List(), (out, entry) => out.append(transform(entry)))
  pure def rowIndexes(table) = table.rows.foldl({ index: table.start, indexes: List() }, (acc, _) =>
    { index: acc.index + 1, indexes: acc.indexes.append(acc.index) }).indexes
  pure def wanted(table) = listFilter(rowIndexes(table),
    i => i < table.total and kindAt(table, i) == "item" and table.rows[i - table.start].wants)
  // This model's tables are windowed, so Auto scrolls with the rows.
  pure def floated(table, policy, top) = listFilter(rowIndexes(table),
    i => policy == "floating" and i <= top and kindAt(table, i) == "section")
    .foldl(-1, (_, index) => index)
  pure def highlight(table) = wanted(table).foldl(-1, (_, index) => index)
  pure def change(table, index, kind) = { key: at(table, index), kind: kind }
  pure def min(a, b) = if (a < b) a else b
  pure def max(a, b) = if (a > b) a else b
  pure def lowest(places) = places.fold(-1, (found, i) => if (found == -1) i else min(found, i))
  pure def highest(places) = places.fold(-1, (found, i) => max(found, i))
  pure def app(s: Selection): Set[int] = s.away.union(listSet(s.highlights))
  pure def placeOf(table, key) = listFilter(rowIndexes(table), i => at(table, i) == key).foldl(-1, (_, i) => i)
  pure def places(table: Table): Set[int] = 0.to(table.total - 1)
  pure def heldPlaces(table: Table): Set[int] = listSet(rowIndexes(table)).filter(i => i < table.total)
  pure def headings(table: Table): Set[int] = heldPlaces(table).filter(i => kindAt(table, i) == "section")

  // AppKit's rules, for a table that holds every row. A block is the selected
  // rows around a place, and runs across the headings.
  pure def gaps(everywhere: Set[int], chosen: Set[int], blocked: Set[int]): Set[int] = everywhere.exclude(chosen).exclude(blocked)
  pure def unbroken(gap: Set[int], a: int, b: int): bool = not(gap.exists(i => i > min(a, b) and i < max(a, b)))
  pure def block(everywhere: Set[int], chosen: Set[int], blocked: Set[int], place: int): Set[int] =
    if (not(chosen.contains(place))) Set()
    else chosen.filter(i => unbroken(gaps(everywhere, chosen, blocked), i, place))
  pure def shiftClicked(everywhere: Set[int], chosen: Set[int], blocked: Set[int], anchor: int, row: int): Set[int] =
    chosen.exclude(block(everywhere, chosen, blocked, anchor)).exclude(block(everywhere, chosen, blocked, row))
      .union(min(anchor, row).to(max(anchor, row)).exclude(blocked))

  // The rules for a table that holds every row, each said in its own way.
  pure def nearest(options: Set[int], place: int, direction: int): int =
    if (direction > 0) lowest(options.filter(i => i > place)) else highest(options.filter(i => i < place))
  pure def farEnd(rows: Set[int], start: int): int =
    if (rows == Set() or lowest(rows) == highest(rows)) start
    else if (start == lowest(rows)) highest(rows) else lowest(rows)
  pure def shiftArrowed(everywhere: Set[int], chosen: Set[int], blocked: Set[int], start: int, direction: int): Set[int] = {
    val rows = block(everywhere, chosen, blocked, start)
    val target = nearest(everywhere.exclude(blocked), farEnd(rows, start), direction)
    val within = rows != Set() and start != lowest(rows) and start != highest(rows)
    if (within or target == -1) chosen
    else chosen.exclude(rows).union(min(start, target).to(max(start, target)).exclude(blocked)
      .filter(i => i != start or chosen.contains(start)))
  }
  pure def reachedEnd(everywhere: Set[int], chosen: Set[int], blocked: Set[int], start: int, direction: int): Set[int] = {
    val rows = block(everywhere, chosen, blocked, start).union(Set(start))
    everywhere.exclude(blocked).filter(i => if (direction > 0) i >= lowest(rows) else i <= highest(rows))
  }
  // Rows an accessibility client can't read stay with one it could read.
  pure def announced(app: Set[int], shown: Set[int], rows: Set[int]): Set[int] =
    if (shown.exists(i => rows.contains(i))) app.exclude(shown).union(rows) else rows

  pure def allows(s: Selection, count: int): bool = s.fewest <= count and count <= s.most
  // A number that fits when the turn of a gesture ends is the answer.
  pure def settled(s: Selection): Selection = if (allows(s, s.count)) { ...s, fewest: s.count, most: s.count } else s

  // A held row that says something else than the list expects.
  pure def surprises(s: Selection): bool = {
    val told = heldPlaces(s.held).intersect(s.seen).exclude(headings(s.held))
    s.believed.intersect(told) != listSet(s.highlights).intersect(told)
  }
  // A range can then only start at a row that is held and selected.
  pure def forgetOthers(s: Selection): Selection = { ...s, believed: Set(), seen: Set(), fewest: s.count, most: s.count, quiet: Set(),
    anchor: if (listSet(s.highlights).contains(s.anchor)) s.anchor else -1 }
  // Take what the held rows say.
  pure def observe(s: Selection): Selection = {
    val held = heldPlaces(s.held)
    val base = if (surprises(s)) forgetOthers(s) else s
    { ...base, believed: base.believed.exclude(held).union(listSet(s.highlights)), seen: base.seen.union(held),
      quiet: base.quiet.exclude(held), observed: s.observed.union(held), blocked: s.blocked.exclude(held).union(headings(s.held)) }
  }
  // Take the number of rows the app says it has selected.
  pure def counted(s: Selection, count: int): Selection = {
    val base = { ...s, count: count, fewest: count, most: count }
    if (count == s.count) s else if (allows(s, count)) base else forgetOthers(base)
  }
  // Expect the app to agree with what it is asked for.
  pure def expect_(s: Selection, kind: str, added: Set[int], removed: Set[int]): Selection =
    if (s.mode == "one") s
    else if (kind == "replaced") { ...s, believed: added, quiet: s.quiet.intersect(added), seen: places(s.held),
      fewest: added.intersect(s.observed).size(), most: added.size() }
    else {
      val after = s.believed.union(added).exclude(removed)
      val grows = after.size() - s.believed.size()
      { ...s, believed: after, quiet: s.quiet.intersect(after), seen: s.seen.union(added).union(removed),
        fewest: max(0, s.fewest + grows - added.exclude(s.believed).exclude(s.observed.intersect(s.seen)).size()
          - removed.exclude(s.believed).exclude(s.seen).size()),
        most: max(0, s.most + grows + removed.intersect(s.believed).exclude(s.observed).size()) }
    }

  // The list sees both ends of the block. If not it asks for the rows there first.
  pure def whole(s: Selection, place: int): bool = {
    val gap = gaps(places(s.held), s.believed, s.blocked)
    not(s.believed.contains(place)) or
      gap.filter(i => unbroken(gap, i, place)).forall(i => s.seen.contains(i))
  }
  pure def believedBlock(s: Selection, place: int): Set[int] = block(places(s.held), s.believed, s.blocked, place)
  pure def blockStart(s: Selection, rows: Set[int]): int = lowest(block(places(s.held), rows, s.blocked, highest(rows)))
  pure def lastBlock(s: Selection): int = blockStart(s, s.believed)
  pure def selectable(s: Selection): Set[int] = places(s.held).exclude(s.blocked)
  pure def nextFrom(s: Selection, place: int, direction: int): int =
    if (direction > 0) lowest(selectable(s).filter(i => i > place)) else highest(selectable(s).filter(i => i < place))
  pure def edge(s: Selection, direction: int): int = if (direction > 0) highest(selectable(s)) else lowest(selectable(s))
  // The end of the anchor's block that an arrow moves.
  pure def ends(s: Selection, start: int, direction: int): { anchor: int, lead: int } = {
    val rows = believedBlock(s, start)
    if (rows == Set()) { anchor: start, lead: start }
    else if (start == lowest(rows)) { anchor: start, lead: highest(rows) }
    else if (start == highest(rows)) { anchor: start, lead: lowest(rows) }
    else if (direction > 0) { anchor: lowest(rows), lead: highest(rows) }
    else { anchor: highest(rows), lead: lowest(rows) }
  }

  // What an app that obeys the event holds next.
  pure def obeyed(s: Selection): Set[int] = asked(s).exclude(s.quiet)
  pure def asked(s: Selection): Set[int] = {
    if (s.deselected) Set()
    else if (s.selectAllSent) selectable(s)
    else if (s.event.kind == "replaced") s.event.added
    else if (s.event.kind == "changed") app(s).exclude(s.event.removed).union(s.event.added)
    else if (s.changes.length() == 1) {
      val place = placeOf(s.held, s.changes[0].key)
      val kind = s.changes[0].kind
      if (kind == "replaced") Set(place) else if (kind == "added") app(s).union(Set(place)) else app(s).exclude(Set(place))
    }
    else app(s)
  }
  pure def sent(s: Selection): bool = s.changes.length() > 0 or s.event != noEvent or s.deselected or s.selectAllSent
  // The app obeyed the last event where the list can't look.
  pure def clear(s: Selection): Selection = {
    val away = obeyed(s).exclude(heldPlaces(s.held))
    { ...s, selected: -1, activated: -1, deselected: false, quietEvents: 0, finished: false,
      asking: s.asking or sent(s),
      owed: if (s.mode == "one" or obeyed(s) == app(s)) s.owed else s.owed.append(obeyed(s).size()),
      selectWasHeld: true, changes: List(), event: noEvent, selectAllSent: false,
      away: away, wished: away.union(listSet(s.highlights)) }
  }
  // The turn of a gesture has ended. The list looks at the rows before others
  // take their place.
  pure def turnEnds(s: Selection): Selection = { ...observe(settled(s)), asking: false }
  // Any other turn ends the one before it.
  pure def begin(s: Selection): Selection = turnEnds(clear(s))
  pure def later(s: Selection): Selection = if (s.mode == "many") begin(s) else clear(s)
  // One held row answers for itself. Other rows go to the list as one event.
  pure def send(s: Selection, kind: str, added: Set[int], removed: Set[int], anchor: int, wished: Set[int]): Selection = {
    val named = added.union(removed)
    val place = highest(named)
    val word = if (kind == "replaced") kind else if (added.contains(place)) "added" else "removed"
    val reply = { ...expect_(s, kind, added, removed), pending: -1, anchor: anchor, wished: wished }
    if (named == Set()) reply
    else if (named.size() > 1) { ...reply, event: { kind: kind, added: added, removed: removed, order: s.held.order } }
    else if (at(s.held, place) != -1) { ...reply, changes: List(change(s.held, place, word)),
      selected: if (word == "replaced") at(s.held, place) else -1 }
    else if (kind == "replaced") { ...s, pending: place, anchor: -1, wished: app(s) }
    else { ...reply, event: { kind: kind, added: added, removed: removed, order: s.held.order } }
  }
  pure def press(s: Selection, index: int): Selection =
    if (s.blocked.contains(index)) { ...s, pending: -1 } else send(s, "replaced", Set(index), Set(), index, Set(index))
  pure def changeEvents(before, after, quiet) = if (before == after or quiet) 0 else 1

  action initWithPolicy(policy) = state' = {
    held: empty, next: empty, highlight: -1, pending: -1, selected: -1, activated: -1,
    deselected: false, quietEvents: 0, stopped: false, finished: true, selectWasHeld: true,
    mode: "one", highlights: List(), anchor: -1, event: noEvent,
    changes: List(), handlesSelectAll: false, selectAllSent: false,
    floatsPolicy: policy, floating: -1, scrollRow: -1, away: Set(), wished: Set(), seen: Set(), believed: Set(), observed: Set(), blocked: Set(),
    count: 0, fewest: 0, most: 0, owed: List(), asking: false, quiet: Set(),
  }
  action init = initWithPolicy("auto")
  action update(s) = all {
    not(state.stopped),
    state' = clear(s)
  }

  action engineMany = all {
    state.mode == "one", not(state.stopped),
    state' = { ...clear(state), asking: false, mode: "many", pending: -1, anchor: -1 },
  }
  action engineHandlesSelectAll = all {
    state.mode == "many", not(state.handlesSelectAll), not(state.stopped),
    state' = { ...later(state), handlesSelectAll: true },
  }
  action userSelect(index) = {
    val key = at(state.held, index)
    val base = begin(state)
    all {
      key != -1, not(state.stopped),
      state' = if (kindAt(state.held, index) == "section") base
      else if (state.mode == "many") press(base, index)
      else if (index != state.highlight) { ...press(base, index), anchor: -1 }
      else { ...base, pending: -1, wished: Set(index) },
    }
  }
  // A plain drag means these rows and no others. AppKit reports it at the
  // release, and a row on the way can have become a heading by then.
  action userDrag(index, last) = {
    val base = begin(state)
    val dragged = min(index, last).to(max(index, last)).exclude(base.blocked)
    all {
      state.mode == "many", not(state.stopped), index != last, dragged.contains(index),
      dragged.intersect(base.quiet) == Set(),
      index < state.held.total, last < state.held.total,
      state' = send(base, "replaced", dragged, Set(), index, dragged),
    }
  }
  action userSelectPlaceholder(index) = all {
    index >= 0, index < state.held.total, at(state.held, index) == -1, not(state.stopped),
    state' = press(begin(state), index),
  }
  action userCommandClick(index) = {
    val base = begin(state)
    val rest = base.believed.exclude(Set(index))
    val above = lowest(rest.filter(i => i > index))
    all {
      state.mode == "many", not(state.stopped), at(state.held, index) != -1,
      state' = if (kindAt(state.held, index) == "section") base
      else if (app(base).contains(index))
        send(base, "changed", Set(), Set(index), if (above != -1) above else highest(rest), app(base).exclude(Set(index)))
      else send(base, "changed", Set(index), Set(), index, app(base).union(Set(index))),
    }
  }
  action userShiftClick(index) = {
    val base = begin(state)
    val chosen = base.believed
    val blocked = base.blocked
    val start = if (base.anchor != -1) base.anchor
      else if (base.seen != places(base.held)) -1
      else if (chosen != Set()) lastBlock(base) else edge(base, -1)
    all {
      state.mode == "many", not(state.stopped), index >= 0, index < state.held.total, not(base.quiet.contains(index)),
      state' = if (kindAt(state.held, index) == "section") base
      else if (start == -1) press(base, index)
      else {
        val covered = min(start, index).to(max(start, index)).exclude(blocked)
        val gone = believedBlock(base, start).union(believedBlock(base, index)).exclude(covered)
        send(base, "changed", covered.exclude(listSet(base.highlights)), gone, start,
          shiftClicked(places(base.held), app(base), blocked.union(base.quiet), start, index))
      },
      // The list asks for these rows and goes on when they arrive.
      start == -1 or kindAt(state.held, index) == "section" or and {
        base.seen.contains(start), base.seen.contains(index), whole(base, start), whole(base, index) },
    }
  }
  action userShiftArrow(direction) = {
    val base = begin(state)
    val start = if (base.anchor != -1) base.anchor else lastBlock(base)
    val end = ends(base, start, direction)
    val target = if (start == -1) (if (base.seen == places(base.held)) edge(base, -direction) else -1)
      else nextFrom(base, end.lead, direction)
    val shrinks = start != -1 and end.lead != end.anchor and (direction > 0) == (end.lead < end.anchor)
    val arrowed = if (start == -1) app(base).union(Set(target))
      else shiftArrowed(places(base.held), app(base), base.blocked.union(base.quiet), start, direction)
    all {
      state.mode == "many", not(state.stopped), start == -1 or whole(base, start),
      state' = if (start != -1 and end.anchor != start) { ...base, pending: -1, anchor: end.anchor }
      else if (target == -1) { ...base, pending: -1 }
      else if (shrinks) send(base, "changed", Set(), Set(end.lead), start, arrowed)
      else send(base, "changed", Set(target), Set(), if (start == -1) target else start, arrowed),
      not(base.quiet.contains(end.lead)), target == -1 or shrinks or at(state.held, target) != -1,
    }
  }
  // Shift and Option reach the end of the list, and Option alone its last row.
  action userOptionShift(direction) = {
    val base = begin(state)
    val start = if (base.anchor != -1) base.anchor else lastBlock(base)
    val rows = believedBlock(base, start)
    val from = if (rows == Set()) start else if (direction > 0) lowest(rows) else highest(rows)
    val last = edge(base, direction)
    val covered = min(from, last).to(max(from, last)).exclude(base.blocked)
    all {
      state.mode == "many", not(state.stopped), start == -1 or whole(base, start),
      state' = if (start == -1 or last == -1) { ...base, pending: -1 }
        else send(base, "replaced", covered, Set(), start,
          reachedEnd(places(base.held), app(base), base.blocked.union(base.quiet), start, direction)),
    }
  }
  action userArrow(direction) = {
    val base = begin(state)
    val start = if (base.anchor != -1) base.anchor else lastBlock(base)
    val lead = ends(base, start, direction).lead
    val target = if (start == -1) edge(base, -direction) else nextFrom(base, lead, direction)
    val row = if (target == -1) (if (start == -1) -1 else lead) else target
    all {
      state.mode == "many", not(state.stopped), row == -1 or at(state.held, row) != -1,
      row == -1 or kindAt(state.held, row) == "item",
      state' = if (row == -1) { ...base, pending: -1 } else press(base, row),
    }
  }
  // An accessibility client adds to the rows it reads or takes some out. If
  // none of those it read stays, it names a new selection.
  action userAccessibility(rows) = {
    val base = begin(state)
    val shown = listSet(base.highlights)
    val added = rows.exclude(shown)
    val removed = shown.exclude(rows)
    val wished = announced(app(base), shown, rows)
    val left = base.believed.union(added).exclude(removed).intersect(heldPlaces(base.held))
    all {
      state.mode == "many", not(state.stopped), rows != shown,
      rows.subseteq(heldPlaces(state.held).exclude(headings(state.held))),
      state' = if (rows == Set())
        { ...expect_(base, "replaced", Set(), Set()), pending: -1, anchor: -1, deselected: true, wished: wished }
      else if (removed == shown) send(base, "replaced", rows, Set(), blockStart(base, rows), wished)
      else send(base, "changed", added, removed, blockStart(base, if (added != Set()) added else left), wished),
    }
  }
  action userSelectAll = userSelectAllBut(Set())
  action userSelectAllBut(rows) = all {
    state.mode == "many", not(state.stopped),
    val reply = begin(state)
    val asked = expect_(reply, "replaced", selectable(reply), Set())
    all {
      rows.subseteq(selectable(reply).exclude(reply.observed).exclude(Set(state.held.total - 1))),
      rows == Set() or state.handlesSelectAll,
      state' = if (state.handlesSelectAll) {
        ...asked, pending: -1, selectAllSent: true, quiet: rows, wished: selectable(reply).exclude(rows)
      } else reply,
    }
  }
  action userDeselect = all {
    not(state.stopped),
    state' = { ...expect_(later(state), "replaced", Set(), Set()),
      pending: -1, anchor: -1, deselected: true, wished: Set() },
  }
  // The app changes rows the list doesn't hold, without a gesture. Only the
  // number of them can tell. plans/collections/16-selection-ranges.md owns the
  // swap for as many others, which stays unseen.
  action engineChangesAway(rows) = {
    val base = begin(state)
    val chosen = rows.union(listSet(base.highlights))
    all {
      state.mode == "many", not(state.stopped), rows != base.away, base.owed.length() == 0,
      rows.subseteq(places(state.held).exclude(heldPlaces(state.held)).exclude(base.blocked)),
      chosen.size() != base.count,
      state' = { ...observe(counted(base, chosen.size())), away: rows, wished: chosen, finished: true },
    }
  }
  // The app leaves its selection as it was. A held row says so, except for a
  // gesture that changes none. plans/collections/16-selection-ranges.md owns
  // that one.
  action engineRefuses = {
    val kept = { ...state, event: noEvent, changes: List(), selected: -1, deselected: false, selectAllSent: false }
    all {
      state.mode == "many", not(state.stopped), obeyed(state) != app(state), surprises(kept),
      state' = { ...turnEnds(kept), wished: app(state), activated: -1, quietEvents: 0, selectWasHeld: true, finished: false },
    }
  }
  action engineSelectsAway(index) = engineChangesAway(clear(state).away.union(Set(index)))
  action userActivate(index) = all {
    not(state.stopped),
    state' = { ...later(state), activated: if (kindAt(state.held, index) == "section") -1 else at(state.held, index) },
  }
  // The app does what the last gesture asked, and draws it with the next table.
  action engineObeys = {
    val chosen = obeyed(state)
    update({ ...state, next: { ...state.next,
      rows: rowIndexes(state.next).foldl(List(), (out, i) => out.append(
        { ...state.next.rows[i - state.next.start], wants: chosen.contains(i) and kindAt(state.next, i) == "item" })) } })
  }
  action engineSetSelected(key) = update({ ...state, next: { ...state.next,
    rows: state.next.rows.foldl(List(), (out, row) => out.append({ ...row, wants: row.key == key })) } })
  // A sort, an insertion elsewhere or a new table gives the rows new places.
  action engineReorders = update({ ...state, next: { ...state.next, order: state.next.order + 1,
    rows: state.next.rows.foldl(List(), (out, row) => List(row).concat(out)) } })
  action engineSetKind(key) = all {
    state.next.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(key),
    update({ ...state, next: { ...state.next, rows: listMap(state.next.rows, row =>
      if (row.key != key) row else { ...row, kind: if (row.kind == "section") "item" else "section" }) } }),
  }
  action engineInsertRow(key) = all {
    not(state.next.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(key)),
    state.next.rows.length() + state.next.start < state.next.total,
    update({ ...state, next: { ...state.next, rows: state.next.rows.append({ key: key, wants: false, kind: "item" }) } }),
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
  action scroll(index) = all {
    index >= 0, index < state.held.total, not(state.stopped),
    state' = { ...later(state), scrollRow: index, floating: floated(state.held, state.floatsPolicy, index) },
  }
  action reload = all { not(state.stopped), state' = { ...later(state), next: state.held } }

  action finish = finishWith(state.owed.length() + 1)
  // The rows show at once what the user did, and the app has sent the numbers
  // for only the oldest gestures.
  action finishLate(sent) = all { sent <= clear(state).owed.length(), clear(state).owed.length() > 0, finishWith(sent) }
  action finishWith(sent) = all {
    not(state.stopped),
    val many = state.mode == "many"
    val tooMany = not(many) and wanted(state.next).length() > 1
    val shrank = state.next.total < state.held.total
    // Positions mean other rows in a new order.
    val reordered = state.next.order != state.held.order
    val samePlaces = not(reordered) and state.next.total == state.held.total
    val index = if (shrank or reordered) -1 else state.pending
    val arrived = at(state.next, index)
    val key = if (kindAt(state.next, index) == "section") -1 else arrived
    val atAnchor = at(state.next, state.anchor)
    val wasAnchor = at(state.held, state.anchor)
    val highlights = if (tooMany) List() else wanted(state.next)
    val base = clear(state)
    val held = heldPlaces(state.next)
    // The app keeps its selection. In a new order the rows have other places.
    val kept = if (reordered) app(base).map(i => state.held.total - 1 - i) else app(base)
    val away = if (not(many) and highlights.length() > 0) Set()
      else kept.filter(i => i >= 0 and i < state.next.total).exclude(held)
    val shown = away.union(listSet(highlights))
    val done = sent >= base.owed.length()
    val count = if (not(many)) state.count else if (done) shown.size() else if (sent == 0) state.count else base.owed[sent - 1]
    val owed = if (done) List() else base.owed.slice(sent, base.owed.length())
    // The app answers a gesture in its turn, with the window as it was. A key at
    // another place in the same order is another row, and says nothing of this one.
    val answered: Table = { ...state.held, rows: listMap(rowIndexes(state.held), i => {
      val row = state.held.rows[i - state.held.start]
      val place = placeOf(state.next, row.key)
      if (place == -1 or (samePlaces and place != i)) row else state.next.rows[place - state.next.start]
    }) }
    val turn = if (many and base.asking) turnEnds(counted({ ...base, held: answered, highlights: wanted(answered) }, count)) else base
    // The anchor keeps its place while its row is outside the window.
    val anchorKept = turn.anchor >= 0 and (if (atAnchor == -1) samePlaces
      else kindAt(state.next, turn.anchor) == "item" and (atAnchor == wasAnchor or (wasAnchor == -1 and samePlaces)))
    val arriving = { ...turn, asking: false, owed: owed, held: state.next, highlights: highlights }
    val fresh = { ...arriving, seen: Set(), believed: Set(), observed: Set(), blocked: Set(), quiet: Set(), count: count, fewest: count, most: count }
    val before = if (many and samePlaces) arriving else fresh
    val looked = if (many) observe(counted(before, count)) else before
    val anchor = if (samePlaces and looked.anchor == -1) -1 else if (not(anchorKept)) -1
      else if (samePlaces or listSet(highlights).contains(turn.anchor)) turn.anchor else -1
    val told = if (key == -1 or not(many)) looked else expect_(looked, "replaced", Set(index), Set())
    state' = { ...told, away: away, wished: if (key == -1) shown else Set(index),
        highlight: if (tooMany) -1 else highlight(state.next),
        pending: if (arrived != -1) -1 else index, selected: key,
        changes: if (key == -1) List() else List(change(state.next, index, "replaced")),
        stopped: tooMany, finished: true, anchor: if (many and key >= 0) index else anchor,
        floating: floated(state.next, state.floatsPolicy, state.scrollRow) },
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
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    nondet last = Set(0, 1, 2, 3, 4, 5).oneOf()
    userDrag(index, last),
    nondet direction = Set(-1, 1).oneOf()
    userShiftArrow(direction),
    nondet direction = Set(-1, 1).oneOf()
    userOptionShift(direction),
    nondet direction = Set(-1, 1).oneOf()
    userArrow(direction),
    nondet rows = Set(0, 1, 2, 3, 4, 5).powerset().oneOf()
    userAccessibility(rows),
    nondet rows = Set(0, 1, 2, 3, 4, 5).powerset().oneOf()
    engineChangesAway(rows),
    nondet index = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineSelectsAway(index),
    userSelectAll,
    nondet rows = Set(1, 2, 3, 4).powerset().oneOf()
    userSelectAllBut(rows),
    engineHandlesSelectAll, engineMany, engineReorders,
    userDeselect,
    nondet index = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    userActivate(index),
    nondet key = Set(-1, 0, 1, 2, 3, 4, 5).oneOf()
    engineSetSelected(key),
    nondet key = Set(0, 1, 2, 3, 4, 5).oneOf()
    engineSetKind(key),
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
    nondet index = Set(0, 1, 2, 3).oneOf()
    scroll(index),
    reload, finish, engineRefuses, engineObeys,
    nondet sent = Set(0, 1, 2).oneOf()
    finishLate(sent),
  }

  val invHighlightIsEngine = not(state.finished) or state.stopped or state.highlight == highlight(state.held)
  val invNoEcho = state.quietEvents == 0
  val invSelectAtHeldRow = state.selected == -1 or (state.selectWasHeld
    and state.held.rows.foldl(Set(), (ids, row) => ids.union(Set(row.key))).contains(state.selected))
  val invPendingInTable = state.pending == -1 or (state.pending >= 0 and state.pending < state.held.total
    and (not(state.finished) or at(state.held, state.pending) == -1))
  val invAtMostOne = state.stopped == (state.mode == "one" and wanted(state.held).length() > 1)
  // The event says each row once, and nothing that is so already, except where
  // the list never saw the row.
  val invEventsAreTheDifference = if (state.event != noEvent) all {
    state.changes.length() == 0,
    state.event.added.intersect(state.event.removed) == Set(),
    state.event.added.union(state.event.removed).intersect(headings(state.held)) == Set(),
    if (state.event.kind == "changed") state.event.added.intersect(listSet(state.highlights)) == Set()
      and state.event.removed.intersect(state.observed).subseteq(app(state))
    else state.event.kind == "replaced" and state.event.removed == Set(),
  } else state.changes.length() <= 1
  val invAddedAtHeldRow = listSet(listFilter(state.changes, c => c.kind == "added"))
    .forall(c => listSet(listMap(state.held.rows, r => r.key)).contains(c.key))
  val invRangeBounded = state.event.added.union(state.event.removed).subseteq(places(state.held))
  // A gesture between a write and its batch still names the order on screen.
  val invRangeOrderIsDrawn = state.event == noEvent or
    (state.event.order == state.held.order and state.event.order <= state.next.order)
  val invAnchorIsItem = state.anchor == -1 or (state.anchor < state.held.total and
    (at(state.held, state.anchor) == -1 or kindAt(state.held, state.anchor) == "item"))
  // After each gesture the app has selected what AppKit would show if the
  // table held every row.
  val invAppFollowsGesture = state.stopped or obeyed(state) == state.wished
  val invSectionNeverHighlighted = listSet(state.highlights).forall(i => kindAt(state.held, i) == "item")
  val invNoSelectAtSection = listSet(state.changes).forall(c =>
    not(listSet(listFilter(state.held.rows, row => row.kind == "section")).exists(row => row.key == c.key)))
  val invActivateAtItem = state.activated == -1 or
    listSet(state.held.rows).exists(row => row.key == state.activated and row.kind == "item")
  val invFloatingIsHeld = state.floating == -1 or
    (at(state.held, state.floating) >= 0 and kindAt(state.held, state.floating) == "section")
  val invPlaceholderIsItem = 0.to(state.held.total - 1).exclude(listSet(rowIndexes(state.held)))
    .forall(i => kindAt(state.held, i) == "item")
  val invSelectAllSelectsNothing = not(state.selectAllSent) or state.changes.length() == 0
    and state.highlights == wanted(state.held)
  // Once the app has sent its answers, the list believes nothing that is false.
  val answeredAll = state.mode == "many" and state.finished and state.owed.length() == 0 and state.changes.length() == 0
  val invBeliefIsTrue = not(answeredAll)
    or state.believed.exclude(state.blocked).exclude(state.quiet) == app(state).intersect(state.seen).exclude(state.blocked)
  // A range starts at a row that is selected. The list can't tell a heading it
  // never saw.
  val invAnchorIsSelected = not(answeredAll) or state.anchor == -1 or app(state).union(state.quiet).contains(state.anchor)
  val allInvariants = and {
    invBeliefIsTrue, invAnchorIsSelected,
    invHighlightIsEngine, invNoEcho, invSelectAtHeldRow, invPendingInTable, invAtMostOne,
    invEventsAreTheDifference, invAddedAtHeldRow, invRangeBounded, invRangeOrderIsDrawn, invAnchorIsItem, invSelectAllSelectsNothing,
    invAppFollowsGesture, invSectionNeverHighlighted, invNoSelectAtSection, invActivateAtItem, invFloatingIsHeld, invPlaceholderIsItem,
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
    .expect(state.event == { kind: "changed", added: Set(1, 2), removed: Set(), order: 1 }
      and state.changes.length() == 0 and state.held.rows.length() == 2 and allInvariants)
    .then(engineInsertRow(2)).then(finish).expect(state.event == noEvent and state.changes.length() == 0)
  run rangeAfterReorderTest = init.then(mount).then(engineMany).then(engineReorders).then(finish)
    .then(userSelect(0)).expect(state.changes == List({ key: 1, kind: "replaced" })).then(engineObeys).then(finish)
    .then(engineReorders).then(userShiftClick(3))
    .expect(state.event.order == 2 and state.next.order == 3 and allInvariants)
  run shorterRangeTest = init.then(mount).then(engineMany).then(userSelect(0)).then(engineObeys).then(finish).then(userShiftClick(3))
    .then(engineObeys).then(finish).then(userShiftClick(2)).expect(state.changes.length() == 0 and state.event.removed == Set(3) and state.wished == Set(0, 1, 2) and allInvariants)
  run rangeAcrossTheAnchorTest = init.then(mount).then(engineInsertRow(2)).then(engineInsertRow(3)).then(engineMany).then(userSelect(1)).then(engineSetSelected(1)).then(finish)
    .then(userShiftClick(3)).then(engineObeys).then(finish).then(userShiftClick(0)).expect(state.event.added.contains(0) and state.event.removed == Set(2, 3) and state.wished == Set(0, 1) and allInvariants)
  run shiftArrowGoesBackTest = init.then(mount).then(engineMany).then(userSelect(0)).then(userShiftClick(3))
    .then(engineToggleSelected(1)).then(finish).then(userShiftArrow(-1)).expect(state.event.removed == Set(3) and state.wished == Set(0, 1, 2) and allInvariants)
  run shiftArrowKeepsAwayTest = init.then(mount).then(engineMany).then(userSelect(0)).then(finish)
    .then(engineSelectsAway(3)).then(userShiftArrow(1)).expect(state.wished == Set(0, 1, 3) and allInvariants)
  // No held row changes, so only the number tells.
  run appClearsOnlyOutOfSightTest = init.then(mount).then(engineMany).then(userSelect(0)).then(engineObeys).then(finish)
    .then(userShiftClick(3)).then(engineObeys).then(finish).then(userCommandClick(1)).then(engineObeys).then(finish)
    .then(userCommandClick(0)).then(engineObeys).then(finish).expect(state.believed == Set(2, 3))
    .then(engineChangesAway(Set())).expect(state.believed == Set() and state.seen == Set(0, 1) and allInvariants)
  // As many rows are selected as before, so only a held row tells.
  run heldRowContradictsTest = init.then(mount).then(engineMany).then(userSelect(1)).then(engineSetSelected(1)).then(finish)
    .then(userShiftClick(3)).then(finish).then(engineSetSelected(0)).then(finish)
    .expect(state.count == 3 and state.believed == Set(0) and state.seen == Set(0, 1) and allInvariants)
  // The second answer has no new number. The app then keeps fewer rows by itself.
  run selectAllTwiceTest = init.then(engineMany).then(engineHandlesSelectAll).then(engineWindow(0, 6))
    .then(engineInsertRow(0)).then(engineInsertRow(1)).then(finish)
    .then(userSelectAllBut(Set(3))).then(engineObeys).then(finish).then(userSelectAllBut(Set(3))).then(engineObeys).then(finish)
    .expect(state.count == 5 and state.believed == 0.to(5))
    .then(engineChangesAway(Set(4, 5))).expect(state.believed == Set(0, 1) and allInvariants)
  // An app that asks a worker once for all the waiting gestures sends only the
  // last number, and the anchor stays. One that sends each in turn costs the
  // user the anchor, and leaves no false belief.
  run lateAnswers = init.then(engineMany).then(engineWindow(0, 6)).then(engineInsertRow(0)).then(engineInsertRow(1))
    .then(engineInsertRow(2)).then(engineInsertRow(3)).then(engineInsertRow(4)).then(engineInsertRow(5)).then(finish)
    .then(userSelect(0)).then(engineObeys).then(finish).then(windowDropsRows).then(finish)
    .then(userShiftClick(3)).then(engineObeys).then(finishLate(0)).then(userShiftClick(5)).then(engineObeys).then(finishLate(0))
    .then(userShiftClick(3)).then(engineObeys).then(finishLate(0))
  run onlyTheLastAnswerTest = lateAnswers.then(finish).expect(state.anchor == 0 and state.count == 4 and allInvariants)
  run eachAnswerTest = lateAnswers.then(finishLate(1)).then(finishLate(1)).then(finish)
    .expect(state.anchor == -1 and state.believed == 1.to(3) and allInvariants)
  run accessibilityKeepsAwayTest = init.then(mount).then(engineMany).then(engineSelectsAway(3))
    .then(userAccessibility(Set(0, 1))).expect(state.anchor == 1 and state.wished == Set(0, 1, 3) and allInvariants)
  run accessibilityStartsAgainTest = init.then(mount).then(engineMany).then(engineSelectsAway(3))
    .then(userAccessibility(Set(1))).expect(state.wished == Set(1) and allInvariants)
    .then(userAccessibility(Set())).expect(state.deselected and state.wished == Set() and allInvariants)
  run appClearsOutOfSightTest = init.then(mount).then(engineMany).then(userSelect(0)).then(userShiftClick(3))
    .then(engineSetSelected(-1)).then(windowDropsRows).then(finish).then(engineChangesAway(Set()))
    .expect(state.anchor == -1 and state.believed == Set() and state.seen == Set(1) and allInvariants)
    .then(userShiftClick(1)).expect(state.changes == List({ key: 1, kind: "replaced" }) and allInvariants)
  // The anchor is in sight when the app clears its selection.
  run appClearsTheAnchorTest = init.then(mount).then(engineMany).then(userSelect(0)).then(engineObeys).then(finish)
    .expect(state.anchor == 0).then(engineSetSelected(-1)).then(finish).expect(state.anchor == -1 and allInvariants)
  // The app refuses row 1, and draws nothing. The next window lacks that row.
  run refusedBeforeAJumpTest = init.then(engineMany).then(engineWindow(0, 6)).then(engineInsertRow(0)).then(engineInsertRow(1)).then(finish)
    .then(userSelect(0)).then(engineObeys).then(finish).then(userSelect(1)).expect(state.anchor == 1)
    .then(engineRemoveRow(0)).then(engineRemoveRow(1)).then(engineWindow(3, 6)).then(engineInsertRow(3)).then(engineInsertRow(4)).then(finish)
    .expect(state.count == 1 and state.anchor == -1 and state.believed == Set(0) and allInvariants)
    .then(userShiftClick(4)).expect(state.changes == List({ key: 4, kind: "replaced" }) and allInvariants)
  run commandClickRemovesTest = init.then(mount).then(engineMany).then(engineToggleSelected(1)).then(finish)
    .then(userCommandClick(0)).expect(state.changes == List({ key: 0, kind: "removed" }) and allInvariants)
  run dragReplacesRowsOutsideTheWindowTest = init.then(mount).then(engineMany)
    .then(engineSelectsAway(2)).then(engineSelectsAway(3)).then(userDrag(1, 0))
    .expect(state.event == { kind: "replaced", added: Set(0, 1), removed: Set(), order: 1 }
      and state.anchor == 1 and state.wished == Set(0, 1) and allInvariants)
  run toggleKeepsRowsOutsideTheWindowTest = init.then(mount).then(engineMany).then(engineSelectsAway(3))
    .then(userCommandClick(0)).expect(state.changes == List({ key: 0, kind: "removed" })
      and not(state.deselected) and state.wished == Set(3) and allInvariants)
  run clickBelowClearsEverythingTest = init.then(mount).then(windowDropsRows).then(finish)
    .expect(state.highlight == -1 and state.away == Set(0))
    .then(userDeselect).expect(state.deselected and state.wished == Set() and allInvariants)
  run selectAllIgnoredTest = init.then(mount).then(engineMany).then(userSelectAll)
    .expect(state.highlights == List(0) and not(state.selectAllSent) and allInvariants)
  run anchorScrolledAwayTest = init.then(mount).then(engineMany).then(userSelect(0))
    .then(windowDropsRows).then(finish).expect(state.anchor == 0)
    .then(userShiftClick(1)).expect(state.event.added == Set(0, 1) and allInvariants)
    .then(engineReorders).then(finish).expect(state.anchor == -1 and state.away != Set())
  run reverseRangeTest = init.then(engineMany).then(engineWindow(20, 30))
    .then(engineInsertRow(0)).then(finish).then(userSelect(20)).then(engineObeys).then(finish).then(userShiftClick(1))
    .expect(state.event.added == 1.to(19) and allInvariants)

  run selectedRowBecomesSectionTest = init.then(mount).then(engineMany).then(userSelect(0))
    .then(engineSetKind(0)).then(finish)
    .expect(state.highlight == -1 and state.anchor == -1 and state.changes.length() == 0 and allInvariants)
    .then(userSelect(0)).expect(state.changes.length() == 0 and allInvariants)
    .then(userActivate(0)).expect(state.activated == -1 and allInvariants)
    .then(userActivate(1)).expect(state.activated == 1 and allInvariants)

  run headerLeavesWindowTest = initWithPolicy("floating").then(engineWindow(0, 96))
    .then(engineInsertRow(0)).then(engineSetKind(0)).then(engineInsertRow(1)).then(finish)
    .then(scroll(12)).expect(state.floating == 0 and allInvariants)
    .then(windowDropsRows).then(finish).expect(state.floating == -1 and allInvariants)
}
