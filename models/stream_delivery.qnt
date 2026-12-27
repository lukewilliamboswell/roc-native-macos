// StreamQueue in host/workers/StreamQueue.swift, with the job that sends and the
// page that reads. The job's steps run on a worker and the others on the main
// actor. Updates are numbered from 0. Every update has the same size here, and two
// of them are all the bytes that fit. A capture has updates of any size, so its rules
// count updates and bytes.
module stream_queue {
  type Load = { count: int, bytes: int }

  // One update always fits.
  pure def fits(most: int, mostBytes: int, unread: Load, wanted: int): bool =
    unread.count == 0 or (unread.count < most and unread.bytes + wanted <= mostBytes)
  pure def add(a: Load, b: Load): Load = { count: a.count + b.count, bytes: a.bytes + b.bytes }
}

// The recorded steps of one stream. The recording has no row for a single update,
// so each step says what is queued by then.
module stream_delivery_rules {
  import stream_queue.*
  const MOST: int
  const MOST_BYTES: int

  // `reading` has the frames that the page took, oldest first, until its turn with
  // each has ended. `wanted` is the size of the update that the job waits with, or -1.
  type Native = { queued: Load, reading: List[Load], wanted: int, closed: bool }
  var native: Native

  pure def encode(n: Native): List[int] = n.reading.foldl(
    List(MOST, MOST_BYTES, n.queued.count, n.queued.bytes, n.wanted, if (n.closed) 1 else 0),
    (flat, frame) => flat.append(frame.count).append(frame.bytes))
  action restore(data) = all {
    data[0] == MOST, data[1] == MOST_BYTES,
    native' = { queued: { count: data[2], bytes: data[3] }, wanted: data[4], closed: data[5] == 1,
      reading: range(0, (data.length() - 6) / 2).foldl(List(), (frames, i) =>
        frames.append({ count: data[6 + 2 * i], bytes: data[7 + 2 * i] })) },
  }
  def matches(data) = encode(native) == data

  pure def total(n: Native): Load = n.reading.foldl(n.queued, add)
  pure def bounded(n: Native): bool =
    total(n).count <= 1 or (total(n).count <= MOST and total(n).bytes <= MOST_BYTES)
  // The job can have queued more since the last step, unless it waits or the
  // page has closed the stream.
  pure def grew(n: Native, count: int, bytes: int): bool = and {
    count >= n.queued.count, bytes >= n.queued.bytes,
    (n.wanted >= 0 or n.closed or count == n.queued.count) implies
      (count == n.queued.count and bytes == n.queued.bytes),
    bounded({ ...n, queued: { count: count, bytes: bytes } }),
  }
  pure def queued(n: Native, count: int, bytes: int): Native =
    { ...n, queued: { count: count, bytes: bytes } }

  action capture_full(args) = {
    val now = queued(native, args[1], args[2])
    all { native.wanted < 0, not(native.closed), args[0] >= 0, grew(native, args[1], args[2]),
      not(fits(MOST, MOST_BYTES, total(now), args[0])), native' = { ...now, wanted: args[0] } }
  }
  action capture_take(args) = {
    val now = queued(native, args[0], args[1])
    all { args[0] > 0, grew(native, args[0], args[1]),
      native' = { ...now, queued: { count: 0, bytes: 0 }, reading: now.reading.append(now.queued) } }
  }
  // The turn with the oldest frame has ended. The job is woken exactly when the update that it waits with fits.
  action capture_finishReading(args) = {
    val rest = { ...queued(native, args[0], args[1]), reading: native.reading.tail() }
    val hasRoom = rest.wanted >= 0 and fits(MOST, MOST_BYTES, total(rest), rest.wanted)
    all { native.reading.length() > 0, grew(native, args[0], args[1]), (args[2] == 1) == hasRoom,
      native' = if (hasRoom) { ...rest, wanted: -1 } else rest }
  }
  action capture_close(args) = all { args == List(), not(native.closed),
    native' = { ...native, queued: { count: 0, bytes: 0 }, closed: true } }
  action checkpoint = all { bounded(native), native' = native }
}

module stream_delivery {
  import stream_queue.*
  import stream_delivery_rules(MOST = 256, MOST_BYTES = 65536) as recorded

  // Unread updates before the job waits, their size, and all that the job sends.
  pure val MOST = 2
  pure val SIZE = 32768
  pure val LAST = 5

  type State = {
    // The page took each frame of `reading`, and its turn with it has yet to end.
    // Other turns can come between two of them.
    queued: List[int], reading: List[List[int]], wanted: bool, room: bool, closed: bool,
    // "running", "waiting", "finished" or "stopped".
    job: str, sent: int,
    // A take is on its way to the main actor.
    taking: bool,
    page: List[int], ended: bool,
  }
  var state: State

  action init = state' = {
    queued: List(), reading: List(), wanted: false, room: false, closed: false,
    job: "running", sent: 0, taking: false, page: List(), ended: false,
  }

  pure def unread(s: State): int = s.reading.foldl(s.queued.length(), (n, frame) => n + frame.length())
  pure def hasRoom(s: State): bool =
    fits(256, 65536, { count: unread(s), bytes: unread(s) * SIZE }, SIZE)

  // The job offers its next update. It keeps one that does not fit, and waits.
  action offer = all {
    state.job == "running", state.sent < LAST,
    state' = if (hasRoom(state)) {
        ...state, queued: state.queued.append(state.sent), sent: state.sent + 1, wanted: false,
        taking: state.taking or state.queued.length() == 0,
      } else { ...state, wanted: true, job: "waiting" },
  }
  action resume = all {
    state.job == "waiting", state.room,
    state' = { ...state, room: false, job: "running" },
  }
  action finish = all { state.job == "running", state' = { ...state, job: "finished" } }

  pure def taken(s: State): State = {
    ...s, queued: List(), page: s.page.concat(s.queued),
    reading: if (s.queued.length() > 0) s.reading.append(s.queued) else s.reading,
  }
  // An answer can have taken the updates already.
  action take = all { state.taking, state' = { ...taken(state), taking: false } }
  action finishReading = all {
    state.reading.length() > 0,
    {
      val rest = { ...state, reading: state.reading.tail() }
      state' = if (state.wanted and hasRoom(rest)) { ...rest, wanted: false, room: true } else rest
    },
  }
  // The job's answer reaches the main actor, with what is still unread before it.
  action end = all {
    state.job == "finished", not(state.closed), not(state.ended),
    state' = { ...taken(state), ended: true },
  }
  // The page still wants the answer, and gets what the job sent before its time
  // was over. The stop also ends the job's wait.
  action timeout = all {
    not(state.closed), not(state.ended), state.job != "finished",
    state' = { ...taken(state), closed: true, ended: true, job: "stopped" },
  }
  // A cancel or teardown: nobody wants the rest.
  action close = all {
    not(state.closed), not(state.ended),
    state' = { ...state, closed: true, queued: List(), job: "stopped" },
  }

  // An end is rare, so that a random run has many steps before it.
  action step = any {
    offer, resume, take, finishReading, end,
    nondet chance = 1.to(12).oneOf()
    all { chance == 1, any { finish, timeout, close } },
  }

  val invBounded = unread(state) <= MOST
  val invInOrder = state.page.indices().forall(i => state.page[i] == i)
  val invNoneLost = not(state.closed) implies
    state.page.length() + state.queued.length() == state.sent
  val invEndLast = state.ended implies
    (state.page.length() == state.sent and state.queued.length() == 0)
  // Whoever has to act next has been told.
  val invNoLostTake = state.queued.length() > 0 implies state.taking
  val invNoLostWake = state.job == "waiting" implies (state.room or (state.wanted and unread(state) > 0))
  val invNothingAfterClose = state.closed implies state.queued.length() == 0
  val allInvariants = and {
    invBounded, invInOrder, invNoneLost, invEndLast, invNoLostTake, invNoLostWake,
    invNothingAfterClose,
  }

  run pacedUpdatesThenEndTest = init
    .then(offer).then(take).then(finishReading)
    .then(offer).then(take).then(finishReading)
    .then(finish).then(end)
    .expect(state.page == List(0, 1) and state.ended and allInvariants)

  run manyUpdatesOneTurnTest = init
    .then(offer).then(offer).then(take)
    .expect(state.reading == List(List(0, 1)) and state.page == List(0, 1) and allInvariants)

  run slowPageMakesProducerWaitTest = init
    .then(offer).then(offer).then(offer).then(take)
    .expect(state.job == "waiting" and not(state.room) and allInvariants)
    .then(finishReading)
    .expect(state.room and allInvariants)
    .then(resume).then(offer).then(take)
    .expect(state.page == List(0, 1, 2) and allInvariants)

  // The queue fills again while the page reads, so the end of that turn makes no
  // room, and the end of the next one must.
  run fullBehindReadingTest = init
    .then(offer).then(take).then(offer).then(offer)
    .expect(state.job == "waiting" and allInvariants)
    .then(finishReading)
    .expect(state.room and state.queued == List(1) and allInvariants)

  // A run loop inside the first turn takes a second frame, and an input's turn comes
  // between the two. The end of the first makes room for one update and not for two.
  run framesInTwoTurnsTest = init
    .then(offer).then(take).then(offer).then(take).then(finishReading)
    .expect(state.reading == List(List(1)) and allInvariants)
    .then(offer).then(offer)
    .expect(state.job == "waiting" and not(state.room) and allInvariants)
    .then(finishReading)
    .expect(state.room and allInvariants)

  run endBehindUnreadFrameTest = init
    .then(offer).then(take).then(offer).then(finish).then(end)
    .expect(state.reading == List(List(0), List(1)) and state.page == List(0, 1) and state.ended and allInvariants)

  run timeoutBringsUnreadTest = init
    .then(offer).then(offer).then(offer).then(timeout).then(take)
    .expect(state.page == List(0, 1) and state.ended and state.job == "stopped" and allInvariants)

  run endBringsUnreadTest = init
    .then(offer).then(offer).then(finish).then(end).then(take)
    .expect(state.page == List(0, 1) and state.ended and allInvariants)

  run closeStopsWaitingJobTest = init
    .then(offer).then(offer).then(offer).then(close).then(take)
    .expect(state.job == "stopped" and state.page == List() and allInvariants)

  run captureTest = recorded::restore(List(256, 65536, 0, 0, -1, 0))
    .then(recorded::capture_take(List(1, 40000)))
    .then(recorded::capture_full(List(30000, 1, 20000)))
    .then(recorded::capture_finishReading(List(1, 20000, 1)))
    .then(recorded::capture_take(List(2, 50000)))
    .expect(recorded::matches(List(256, 65536, 0, 0, -1, 0, 2, 50000)))
    .then(recorded::capture_take(List(1, 10000)))
    .then(recorded::capture_full(List(6000, 0, 0)))
    .then(recorded::capture_finishReading(List(0, 0, 1)))
    .expect(recorded::matches(List(256, 65536, 0, 0, -1, 0, 1, 10000)))
    .then(recorded::capture_close(List())).then(recorded::checkpoint)
}
