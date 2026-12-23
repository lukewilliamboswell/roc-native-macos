// SqliteDatabase and SqliteRows in host/workers/SqliteDatabase.swift. One job
// at a time runs each action to its end. The table has two pieces of rows, and
// each row has the version of the table, so a piece shows which one it is of.
module sqlite_db {
  type Stream = { sees: int, left: int, held: bool }
  type State = {
    open: bool, transaction: str, version: int, saved: int,
    streams: List[Stream], answer: str, shown: int
  }
  var state: State

  pure val mostStreams = 3

  action init = state' = {
    open: true, transaction: "none", version: 1, saved: 1,
    streams: List(), answer: "ok", shown: 0
  }

  // What is left of each open statement goes to a file.
  pure def keepAll(s: State): State = {
    ...s, streams: s.streams.foldl(List(), (done, one) =>
      done.append({ sees: if (one.held) s.version else one.sees, left: one.left, held: false }))
  }

  pure def answered(s: State, answer: str): State = { ...s, answer: answer, shown: 0 }
  pure def refused(s: State): State = answered(s, if (s.open) "undone" else "closed")
  pure def runs(s: State): bool = s.open and s.transaction != "undone"

  action openStream = all {
    state.streams.length() < mostStreams,
    state' = if (runs(state)) {
      ...state, answer: "ok", shown: state.version,
      streams: state.streams.append({ sees: state.version, left: 1, held: true })
    } else refused(state),
  }

  action read(i) = all {
    i.in(state.streams.indices()),
    val one = state.streams[i]
    state' = if (one.left == 0) answered(state, "closed") else {
      ...state, answer: "ok", shown: if (one.held) state.version else one.sees,
      streams: state.streams.replaceAt(i, { ...one, left: 0, held: false })
    },
  }

  action drop(i) = all {
    i.in(state.streams.indices()),
    state' = { ...answered(state, "ok"), streams: state.streams.replaceAt(i, { ...state.streams[i], left: 0, held: false }) },
  }

  action write = state' = if (runs(state))
    { ...answered(keepAll(state), "ok"), version: state.version + 1 } else refused(state)

  // A write that fails and makes SQLite undo the transaction it is in.
  action failWrite = state' = if (not(runs(state))) refused(state)
    else if (state.transaction == "open")
      { ...answered(keepAll(state), "failed"), version: state.saved, transaction: "undone" }
    else answered(keepAll(state), "failed")

  action begin = state' = if (not(state.open)) refused(state)
    else if (state.transaction != "none") answered(state, "forbidden")
    else { ...answered(keepAll(state), "ok"), transaction: "open", saved: state.version }

  action commit = state' = if (not(state.open)) refused(state)
    else if (state.transaction == "open") { ...answered(state, "ok"), transaction: "none" }
    else { ...answered(state, "undone"), transaction: "none" }

  action rollback = state' = if (not(state.open)) refused(state)
    else if (state.transaction == "open")
      { ...answered(keepAll(state), "ok"), transaction: "none", version: state.saved }
    else { ...answered(state, "ok"), transaction: "none" }

  pure def endAll(s: State): State = {
    ...s, streams: s.streams.foldl(List(), (done, one) => done.append({ ...one, left: 0, held: false }))
  }

  action close = state' = { ...answered(endAll(state), "ok"), open: false, transaction: "none" }

  // The job answers with the database. One in a transaction loses the job, and
  // so the database.
  action leave = if (state.open and state.transaction == "none")
    state' = answered(endAll(state), "left")
    else state' = { ...answered(endAll(state), if (state.open) "refused" else "closed"), open: false, transaction: "none" }

  action step = any {
    openStream, write, failWrite, begin, commit, rollback, leave,
    nondet i = state.streams.indices().oneOf()
    read(i),
    nondet i = state.streams.indices().oneOf()
    drop(i),
    all { state.streams.length() == mostStreams, close },
  }

  // A statement that is halfway never meets another state of the table.
  val invRowsStay = state.streams.indices()
    .forall(i => state.streams[i].held implies state.streams[i].sees == state.version)
  val invStatementHasRows = state.streams.indices()
    .forall(i => state.streams[i].held implies state.streams[i].left > 0)
  val invUndoneKeepsNothing = state.transaction == "undone" implies state.version == state.saved
  val invClosedEndsAll = state.open or (state.transaction == "none" and
    state.streams.indices().forall(i => state.streams[i].left == 0))
  val invNoTransactionCrossesMove = state.answer == "left" implies (state.transaction == "none" and
    state.streams.indices().forall(i => state.streams[i].left == 0))
  val allInvariants = and { invRowsStay, invStatementHasRows, invUndoneKeepsNothing, invClosedEndsAll, invNoTransactionCrossesMove }

  run writeWhileReadingTest = init
    .then(openStream).then(write).then(openStream).then(read(0)).expect(state.shown == 1)
    .then(read(1)).expect(state.shown == 2 and allInvariants)

  run rowsOfAnUndoneTransactionStayTest = init
    .then(begin).then(write).then(openStream).then(rollback)
    .expect(state.version == 1)
    .then(read(0)).expect(state.shown == 2 and allInvariants)

  run nothingRunsAfterAnUndoTest = init
    .then(begin).then(write).then(failWrite).then(write)
    .expect(state.answer == "undone" and state.version == 1)
    .then(commit).expect(state.answer == "undone")
    .then(write).expect(state.answer == "ok" and state.version == 2 and allInvariants)

  run closeEndsStreamsTest = init
    .then(openStream).then(close).then(read(0))
    .expect(state.answer == "closed" and allInvariants)

  run aMoveEndsStreamsTest = init
    .then(openStream).then(leave).expect(state.answer == "left")
    .then(read(0)).expect(state.answer == "closed")
    .then(write).expect(state.answer == "ok" and state.open and allInvariants)

  run aTransactionDoesNotMoveTest = init
    .then(begin).then(leave).expect(state.answer == "refused")
    .then(write).expect(state.answer == "closed" and allInvariants)
}
