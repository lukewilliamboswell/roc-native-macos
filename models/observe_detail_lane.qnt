// The detail pool beside the summary buffer. A model chunk fits two
// records. Concrete replay uses half-chunk frames to match that boundary.
module observe_detail_lane_rules {
  type Pressure = Drop | Wait
  const PRESSURE: Set[bool]
  const CAPACITY: int
  const BATCH_CHUNKS: int
  const THREADS: Set[int]
  const BLOCKS: Set[int]

  type Owner = Free | Producer(int) | Queued | Writer
  type Row = { id: int, thread: int, family: int, kind: int, block: int, mayWait: bool }
  type Chunk = { owner: Owner, rows: List[Row] }
  type State = {
    started: bool, closed: bool, pressure: Pressure, exited: Set[int],
    chunks: List[Chunk], current: int -> int, queued: List[int], writing: List[int],
    waiting: int -> Row, requests: List[Row], committed: List[Row], abandoned: List[Row],
    drops: List[Row], pendingDrops: List[Row], writingDrops: List[Row],
    blocks: int -> int, freed: Set[int],
    summary: List[int], writingSummary: List[int], committedSummary: List[int],
    summaryProduced: int, writingOrder: List[(int, int)], priorityRaised: bool
  }
  var state: State

  action init = state' = {
    started: false, closed: false, pressure: Drop, exited: Set(),
    chunks: List(), current: Map(), queued: List(), writing: List(),
    waiting: Map(), requests: List(), committed: List(), abandoned: List(),
    drops: List(), pendingDrops: List(), writingDrops: List(),
    blocks: Map(), freed: Set(),
    summary: List(), writingSummary: List(), committedSummary: List(),
    summaryProduced: 0, writingOrder: List(), priorityRaised: false
  }

  action start(shouldWait) = all {
    not(state.started), shouldWait.in(PRESSURE),
    state' = { ...state, started: true, pressure: if (shouldWait) Wait else Drop },
  }

  pure def running(s: State): bool = s.started and not(s.closed)
  pure def available(s: State, thread: int): bool =
    running(s) and not(thread.in(s.exited.union(s.waiting.keys())))
  // Abstract the stable address predicate to two classes of block.
  pure def sampled(block: int): bool = block % 2 == 0
  pure def vacant(s: State): Set[int] =
    s.chunks.indices().filter(i => s.chunks[i].owner == Free)
  pure def fits(s: State, thread: int): bool =
    if (thread.in(s.current.keys())) s.chunks[s.current.get(thread)].rows.length() < 2
    else false
  pure def room(s: State, thread: int): bool =
    fits(s, thread) or vacant(s).size() > 0 or s.chunks.length() < CAPACITY
  pure def waits(s: State, row: Row): bool =
    s.pressure == Wait and row.mayWait and not(room(s, row.thread))

  pure def frame(s: State, thread: int, kind: int, block: int, mayWait: bool): Row = {
    id: s.requests.length() + 1, thread: thread,
    family: if (kind == 2) 1 else 0, kind: kind, block: block, mayWait: mayWait
  }

  pure def setOwner(s: State, i: int, owner: Owner): State = {
    ...s, chunks: s.chunks.replaceAt(i, { ...s.chunks[i], owner: owner })
  }
  pure def detach(s: State, thread: int): State =
    if (not(thread.in(s.current.keys()))) s else {
      val i = s.current.get(thread)
      { ...setOwner(s, i, Queued), queued: s.queued.append(i),
        current: s.current.keys().exclude(Set(thread)).mapBy(t => s.current.get(t)) }
    }

  // Growth and assignment occur under the same pool lock.
  pure def growPool(s: State): State = {
    ...s, chunks: s.chunks.append({ owner: Free, rows: List() })
  }
  pure def claim(s: State, thread: int): State = {
    val grown = if (vacant(s).size() > 0) s else growPool(s)
    val i = grown.chunks.indices().fold(grown.chunks.length(), (first, n) =>
      if (n < first and grown.chunks[n].owner == Free) n else first)
    { ...setOwner(grown, i, Producer(thread)), current: grown.current.put(thread, i) }
  }
  pure def writeRow(s: State, row: Row): State = {
    val ready = if (fits(s, row.thread)) s else claim(detach(s, row.thread), row.thread)
    val i = ready.current.get(row.thread)
    val chunk = ready.chunks[i]
    val written = { ...ready, chunks: ready.chunks.replaceAt(i, { ...chunk, rows: chunk.rows.append(row) }) }
    // In Wait mode the last slot must stay available to the writer even
    // when every producer with a current chunk goes idle.
    if (written.pressure == Wait and written.current.keys().size() == CAPACITY)
      detach(written, row.thread)
    else written
  }

  pure def admit(s: State, row: Row): State =
    if (room(s, row.thread)) writeRow(s, row)
    else {
      val detached = detach(s, row.thread)
      if (waits(s, row))
        { ...detached, waiting: detached.waiting.put(row.thread, row) }
      else
        { ...detached, drops: detached.drops.append(row), pendingDrops: detached.pendingDrops.append(row) }
    }
  pure def submit(s: State, row: Row): State =
    admit({ ...s, requests: s.requests.append(row) }, row)

  action noteAlloc(thread, block, mayWait) = all {
    available(state, thread), not(block.in(state.blocks.keys())),
    val row = frame(state, thread, 0, block, mayWait)
    val s = { ...state, blocks: state.blocks.put(block, if (sampled(block)) row.id else 0) }
    state' = if (sampled(block)) submit(s, row) else s,
  }

  action noteFree(thread, block, mayWait) = all {
    available(state, thread), block.in(state.blocks.keys()), not(block.in(state.freed)),
    // Other threads cannot free an address before its allocator returns.
    not(state.waiting.keys().exists(t => state.waiting.get(t).kind == 0 and state.waiting.get(t).block == block)),
    val s = { ...state, freed: state.freed.union(Set(block)) }
    state' = if (sampled(block)) submit(s, frame(state, thread, 1, block, mayWait)) else s,
  }

  action noteCommand(thread, mayWait) = {
    val row = frame(state, thread, 2, 0, mayWait)
    all { available(state, thread), not(waits(state, row)), state' = submit(state, row) }
  }

  action swapChunk(thread) = all {
    available(state, thread), thread.in(state.current.keys()),
    state' = detach(state, thread),
  }

  action waitForChunk(thread) = {
    val row = frame(state, thread, 2, 0, true)
    all { available(state, thread), waits(state, row), state' = submit(state, row) }
  }

  action threadExit(thread) = all {
    available(state, thread),
    val s = detach(state, thread)
    state' = { ...s, exited: s.exited.union(Set(thread)) },
  }

  action noteSummary = all {
    running(state),
    val id = state.summaryProduced + 1
    state' = { ...state, summary: state.summary.append(id), summaryProduced: id },
  }

  pure def hasBatch(s: State): bool =
    s.writing.length() + s.writingSummary.length() + s.writingDrops.length() > 0
  pure def pending(s: State): bool =
    s.queued.length() + s.summary.length() + s.pendingDrops.length() > 0
  pure def pressure(s: State): bool = s.queued.length() > BATCH_CHUNKS

  action raisePriority = all {
    pressure(state), not(state.priorityRaised),
    state' = { ...state, priorityRaised: true },
  }

  action takeBatch = all {
    not(hasBatch(state)), pending(state), not(pressure(state)) or state.priorityRaised,
    val count = if (state.queued.length() > BATCH_CHUNKS) BATCH_CHUNKS else state.queued.length()
    val batch = state.queued.slice(0, count)
    val summaryFirst = state.summary.foldl(List(), (order, id) => order.append((0, id)))
    val order = batch.foldl(summaryFirst, (order, i) => order.append((1, i)))
    val s = batch.foldl(state, (s, i) => setOwner(s, i, Writer))
    state' = { ...s, writing: batch, queued: state.queued.slice(count, state.queued.length()),
      writingSummary: state.summary, summary: List(), writingOrder: order,
      writingDrops: state.pendingDrops, pendingDrops: List(), priorityRaised: false },
  }

  pure def rows(s: State, chunks: List[int]): List[Row] =
    chunks.foldl(List(), (out, i) => out.concat(s.chunks[i].rows))
  pure def clear(s: State, i: int): State =
    { ...s, chunks: s.chunks.replaceAt(i, { owner: Free, rows: List() }) }

  action commit = all {
    hasBatch(state),
    // Waiters whose slots were returned race to claim them. The bounded
    // driver keeps at most one pending waiter across commits.
    val s = state.writing.foldl(state, (s, i) => clear(s, i))
    val ready = state.waiting.keys().fold(s, (pool, t) =>
      if (room(pool, t)) {
        ...writeRow(pool, state.waiting.get(t)),
        waiting: pool.waiting.keys().exclude(Set(t)).mapBy(thread => state.waiting.get(thread))
      } else pool)
    state' = { ...ready, writing: List(), writingDrops: List(), writingOrder: List(),
      committed: state.committed.concat(rows(state, state.writing)),
      committedSummary: state.committedSummary.concat(state.writingSummary), writingSummary: List() },
  }

  action stop = all {
    running(state),
    val s = state.current.keys().fold(state, (s, t) => detach(s, t))
    val abandoned = state.waiting.keys().fold(List(), (out, t) => out.append(state.waiting.get(t)))
    state' = { ...s, closed: true, waiting: Map(), abandoned: abandoned },
  }

  action done = all { state.closed, not(hasBatch(state)), not(pending(state)), state' = state }

  // Quint retries every combination of picks when an action is disabled, so
  // test its guard before making the picks that the guard does not use.
  action step = any {
    nondet p = PRESSURE.oneOf()
    start(p),
    nondet thread = THREADS.oneOf()
    all {
      available(state, thread),
      { nondet block = BLOCKS.oneOf()
        all {
          not(block.in(state.blocks.keys())),
          { nondet mayWait = Set(false, true).oneOf()
            all { state.waiting.keys().size() == 0 or not(mayWait), noteAlloc(thread, block, mayWait) } },
        } },
    },
    nondet thread = THREADS.oneOf()
    all {
      available(state, thread),
      { nondet block = BLOCKS.oneOf()
        all {
          block.in(state.blocks.keys()), not(block.in(state.freed)),
          { nondet mayWait = Set(false, true).oneOf()
            all { state.waiting.keys().size() == 0 or not(mayWait), noteFree(thread, block, mayWait) } },
        } },
    },
    nondet thread = THREADS.oneOf()
    all {
      available(state, thread),
      { nondet mayWait = Set(false, true).oneOf()
        noteCommand(thread, mayWait) },
    },
    nondet thread = THREADS.oneOf()
    all { state.waiting.keys().size() == 0, waitForChunk(thread) },
    nondet thread = THREADS.oneOf()
    swapChunk(thread),
    nondet thread = THREADS.oneOf()
    all { state.requests.length() >= 5, threadExit(thread) },
    noteSummary,
    raisePriority,
    all { state.requests.length() >= 4 or state.closed or state.waiting.keys().size() > 0, takeBatch },
    commit,
    all { state.requests.length() >= 6 or state.waiting.keys().size() > 0, stop },
    done,
  }

  val liveRows = rows(state, state.queued.concat(state.writing))
    .concat(state.current.keys().fold(List(), (out, t) => out.concat(state.chunks[state.current.get(t)].rows)))
    .concat(state.committed)
  val recordedOrDropped = liveRows.concat(state.drops)
  val accounted = recordedOrDropped.concat(state.abandoned)
    .concat(state.waiting.keys().fold(List(), (out, t) => out.append(state.waiting.get(t))))
  val summaryRows = state.committedSummary.concat(state.writingSummary).concat(state.summary)
  val allInvariants = and {
    state.chunks.length() <= CAPACITY,
    state.current.keys().forall(t => state.current.get(t).in(state.chunks.indices())),
    state.queued.indices().forall(i => state.queued[i].in(state.chunks.indices())),
    state.writing.indices().forall(i => state.writing[i].in(state.chunks.indices())),
    state.queued.length() == state.queued.indices().map(i => state.queued[i]).size(),
    state.writing.length() <= BATCH_CHUNKS,
    state.writing.length() == state.writing.indices().map(i => state.writing[i]).size(),
    state.chunks.indices().forall(i => {
      val chunk = state.chunks[i]
      val owners = state.current.keys().filter(t => state.current.get(t) == i)
      val queued = state.queued.indices().exists(j => state.queued[j] == i)
      val writing = state.writing.indices().exists(j => state.writing[j] == i)
      chunk.rows.length() <= 2 and match chunk.owner {
        | Free => owners == Set() and not(queued or writing) and chunk.rows.length() == 0
        | Producer(t) => owners == Set(t) and not(queued or writing) and chunk.rows.length() > 0
          and chunk.rows.indices().forall(j => chunk.rows[j].thread == t)
        | Queued => owners == Set() and queued and not(writing) and chunk.rows.length() > 0
        | Writer => owners == Set() and not(queued) and writing and chunk.rows.length() > 0
      }
    }),
    accounted.length() == state.requests.length(),
    accounted.indices().map(i => accounted[i]) == state.requests.indices().map(i => state.requests[i]),
    state.exited.intersect(state.current.keys()) == Set(),
    state.pressure == Wait implies state.current.keys().size() < CAPACITY,
    state.waiting.keys().intersect(state.current.keys()) == Set(),
    state.waiting.keys().forall(t => state.pressure == Wait and state.waiting.get(t).mayWait),
    state.waiting.keys().size() > 0 implies running(state),
    state.waiting.keys().size() > 0 implies (
      state.chunks.length() == CAPACITY and vacant(state).size() == 0 and
      state.queued.length() + state.writing.length() > 0
    ),
    // A stopped recorder wakes waiters without admitting the pending row.
    state.closed implies state.current.keys() == Set(),
    state.drops.indices().forall(i => state.pressure == Drop or not(state.drops[i].mayWait)),
    state.blocks.keys().forall(b =>
      sampled(b) == state.requests.indices().exists(i =>
        state.requests[i].kind == 0 and state.requests[i].block == b and state.requests[i].id == state.blocks.get(b))),
    state.freed.forall(b =>
      sampled(b) == state.requests.indices().exists(i => state.requests[i].kind == 1 and state.requests[i].block == b)),
    liveRows.indices().forall(i => {
      val row = liveRows[i]
      row.kind == 1 implies (
        sampled(row.block) and
        recordedOrDropped.indices().exists(j => {
          val allocation = recordedOrDropped[j]
          allocation.kind == 0 and allocation.id == state.blocks.get(row.block) and allocation.id < row.id
        })
      )
    }),
    state.writingOrder.length() == state.writingSummary.length() + state.writing.length(),
    state.writingOrder.indices().forall(i =>
      if (i < state.writingSummary.length()) state.writingOrder[i] == (0, state.writingSummary[i])
      else state.writingOrder[i] == (1, state.writing[i - state.writingSummary.length()])),
    summaryRows.length() == state.summaryProduced,
    summaryRows.indices().forall(i => summaryRows[i] == i + 1),
  }
}

module observe_detail_lane_backlog {
  import observe_detail_lane_rules(PRESSURE = Set(false), CAPACITY = 3, BATCH_CHUNKS = 2,
    THREADS = Set(1, 2), BLOCKS = Set(1, 2)).*

  run backlogRaisesPriorityTest = init.then(start(false))
    .then(noteCommand(1, false)).then(swapChunk(1))
    .then(noteCommand(1, false)).then(swapChunk(1))
    .then(noteCommand(1, false)).then(swapChunk(1))
    .then(noteSummary).then(raisePriority).then(takeBatch)
    .expect(state.writing.length() == 2 and state.queued.length() == 1
      and state.writingSummary == List(1) and allInvariants)
}

module observe_detail_lane {
  import observe_detail_lane_rules(PRESSURE = Set(false, true), CAPACITY = 2, BATCH_CHUNKS = 64,
    THREADS = Set(1, 2, 3), BLOCKS = Set(1, 2, 3, 4, 5, 6)).*
  import observe_detail_lane_backlog.backlogRaisesPriorityTest

  action fill = noteAlloc(1, 2, true).then(noteAlloc(1, 1, true))
    .then(noteFree(1, 1, true)).then(noteCommand(1, true))
    .then(noteCommand(2, true)).then(noteCommand(2, true))

  run poolFullDropsDetailOnlyTest = init.then(start(false)).then(fill).then(noteSummary)
    .then(noteFree(1, 2, true)).then(noteCommand(1, false)).then(takeBatch).then(commit)
    .expect(state.drops.foldl(List(), (counts, row) => counts.append((row.thread, row.family))) == List((1, 0), (1, 1))
      and state.committedSummary == List(1) and state.committed.length() == 2 and allInvariants)

  action fillWait = noteAlloc(1, 2, true).then(noteCommand(1, true)).then(noteCommand(2, false))

  run poolFullWaitsThenChunkReturnsTest = init.then(start(true)).then(fillWait)
    .then(waitForChunk(1)).then(noteCommand(2, false)).then(takeBatch).then(commit)
    .expect(state.drops.length() == 1 and state.drops[0].thread == 2 and
      state.waiting.keys() == Set() and state.current.keys() == Set(1) and allInvariants)
    .then(threadExit(1)).then(takeBatch).then(commit)
    .expect(state.committed.length() == 4 and allInvariants)

  run stopWithThreadsWaitingForChunksTest = init.then(start(true)).then(fillWait)
    .then(waitForChunk(1)).then(waitForChunk(2)).then(takeBatch).then(stop).then(commit)
    .expect(state.waiting.keys() == Set() and state.abandoned.length() == 2
      and state.committed.length() == 3 and state.drops == List() and allInvariants)

  run moreProducersThanChunksTest = init.then(start(true))
    .then(noteCommand(1, true)).then(noteCommand(2, false)).then(waitForChunk(3))
    .expect(state.current.keys() == Set(1) and state.waiting.keys() == Set(3)
      and state.queued.length() == 1 and allInvariants)
    .then(takeBatch).then(commit)
    .expect(state.current.keys() == Set(1) and state.waiting.keys() == Set()
      and state.queued.length() == 1 and allInvariants)
    .then(takeBatch).then(commit).then(threadExit(1)).then(takeBatch).then(commit)
    .expect(state.committed.foldl(List(), (threads, row) => threads.append(row.thread)) == List(2, 3, 1)
      and state.drops == List() and allInvariants)

  run workerExitsMidChunkTest = init.then(start(false)).then(noteAlloc(2, 2, true))
    .then(threadExit(2)).then(takeBatch).then(commit)
    .expect(state.current.keys() == Set() and state.exited == Set(2) and
      state.committed.length() == 1 and state.committed[0].thread == 2 and allInvariants)
}
