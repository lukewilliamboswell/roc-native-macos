module list_columns_rules {
  type Width = { key: int, min: int, max: int, points: int }
  type Layout = { shown: List[int], widths: List[Width] }
  type Archive = None | Saved(Layout)
  type Columns = {
    schema: int, declared: List[int], shown: List[int], widths: List[Width],
    cells: List[int], saved: Archive, restored: bool,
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

  pure def opened(schema: int, saved: Archive): Columns = {
    val ids = declared(schema)
    val shown = restoredOrder(saved, ids)
    val widths = ids.foldl(List(), (out, key) => out.append(restoredWidth(saved, defaults(schema, key))))
    { schema: schema, declared: ids, shown: shown, widths: widths,
      cells: cellIndices(ids, shown), saved: saved, restored: true }
  }

  action init = state' = opened(0, None)
  action reorder(from, destination) = all {
    val key = state.shown[from]
    val rest = state.shown.slice(0, from).concat(state.shown.slice(from + 1, 3))
    val shown = rest.slice(0, destination).append(key).concat(rest.slice(destination, 2))
    state' = { ...state, shown: shown, cells: cellIndices(state.declared, shown), restored: false },
  }
  action resize(index, points) = {
    val key = state.shown[index]
    val widths = state.widths.foldl(List(), (out, w) =>
      out.append(if (w.key == key) { ...w, points: clamp(w, points) } else w))
    state' = { ...state, widths: widths, restored: false }
  }
  action save = state' = { ...state, saved: Saved({ shown: state.shown, widths: state.widths }), restored: false }
  action restore = state' = opened(state.schema, state.saved)
  action redeclare(schema) = state' = opened(schema, state.saved)

  action step = any {
    nondet from = Set(0, 1, 2).oneOf()
    nondet destination = Set(0, 1, 2).oneOf()
    reorder(from, destination),
    nondet index = Set(0, 1, 2).oneOf()
    nondet points = Set(20, 65, 115, 200).oneOf()
    resize(index, points),
    save, restore,
    nondet schema = Set(0, 1, 2).oneOf()
    redeclare(schema),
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
  val allInvariants = and { invPermutation, invCellFollowsKey, invWidthInBounds, invRestoreKnownOnly }

  run reorderThenResizeTest = init.then(reorder(2, 0)).then(resize(0, 200))
    .expect(state.shown == List(2, 0, 1) and state.widths[2].points == 180 and allInvariants)
  run restoreAfterColumnRemovedTest = init.then(reorder(2, 0)).then(reorder(1, 0)).then(resize(1, 200))
    .then(save).then(redeclare(1))
    .expect(state.shown == List(2, 1, 3) and state.widths[1].points == 100 and allInvariants)
}
