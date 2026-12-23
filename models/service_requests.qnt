// Requests in host/core/Requests.swift and TurnQueue, protocol 26.
// External producers post in FIFO order. The main actor accepts a frame
// into TurnQueue while it is applying a batch, and a turn drains that queue.
module service_requests_machine {
  const IDS: int
  const POSTED_BOUND: int

  // A slot is vacant (0), in flight (1), or closed (2). Kind 1 stands
  // for an HTTP request with progress enabled, and kind 4 is a subscription.
  type Slot = { phase: int, epoch: int, kind: int }
  type Frame = { id: int, epoch: int, kind: int, serial: int,
    terminal: bool, tag: int, nhandles: int }
  type State = {
    slots: List[Slot], epoch: int, serial: int, closed: bool,
    posted: List[Frame], samples: List[Frame], queued: List[Frame], held: int,
    ledger: List[{ number: int, id: int, kind: int, denied: bool }],
    log: List[Frame], cancelled: List[(int, int)], teardownAt: int,
  }
  var state: State

  pure val kinds = Set(1, 2, 3, 4, 8, 11)
  val ids = 1.to(IDS)
  pure def updates(kind: int): bool = kind == 1 or kind == 4
  pure def slot(s: State, id: int): Slot = s.slots[id - 1]
  pure def active(s: State, id: int): bool = slot(s, id).phase == 1
  pure def current(s: State, f: Frame): bool =
    not(s.closed) and active(s, f.id) and slot(s, f.id).epoch == f.epoch
  pure def belongs(f: Frame, epoch: int): bool = f.epoch == epoch
  pure def keep(fs: List[Frame], pred: (Frame) => bool): List[Frame] =
    fs.foldl(List(), (out, f) => if (pred(f)) out.append(f) else out)
  pure def every(fs: List[Frame], pred: (Frame) => bool): bool =
    fs.indices().forall(i => pred(fs[i]))
  pure def handles(fs: List[Frame]): int = fs.foldl(0, (count, f) => count + f.nhandles)

  action init = state' = {
    slots: 0.range(IDS).foldl(List(), (slots, _) => slots.append({ phase: 0, epoch: 0, kind: 0 })),
    epoch: 0, serial: 0, closed: false, posted: List(), samples: List(), queued: List(),
    held: 0, ledger: List(), log: List(), cancelled: List(), teardownAt: -1
  }

  // In a spec, every holdable request has one ordinal, whether it was
  // denied or admitted. Commands and real worker jobs take no number.
  pure def numbered(kind: int): bool = kind == 1 or kind == 3 or kind == 4
  pure def start(s: State, id: int, kind: int, denied: bool): State = {
    ...s, epoch: s.epoch + 1,
    ledger: if (numbered(kind)) s.ledger.append({
      number: s.ledger.length() + 1, id: id, kind: kind, denied: denied
    }) else s.ledger,
    slots: s.slots.replaceAt(id - 1, { phase: 1, epoch: s.epoch + 1, kind: kind })
  }
  action effect(id, kind) = all {
    not(state.closed) and not(active(state, id)),
    state' = start(state, id, kind, false),
  }

  // A refusal posts a final answer for exactly this use of the id.
  // No transfer exists for this request, so it cannot post progress.
  action deny(id, kind) = all {
    kind == 1 and not(state.closed) and not(active(state, id)),
    state.posted.length() < POSTED_BOUND,
    val begun = start(state, id, kind, true)
    val f = { id: id, epoch: begun.epoch, kind: kind, serial: state.serial + 1,
      terminal: true, tag: 253, nhandles: 0 }
    state' = { ...begun, serial: f.serial, posted: state.posted.append(f) },
  }
  pure def awaitingDenial(s: State, epoch: int): bool =
    not(every(s.posted.concat(s.queued), f => f.epoch != epoch or f.tag != 253))

  pure def close(s: State, id: int): State = {
    val old = slot(s, id)
    val dropped = keep(s.queued, f => belongs(f, old.epoch))
    {
      ...s, slots: s.slots.replaceAt(id - 1, { ...old, phase: 2 }),
      queued: keep(s.queued, f => not(belongs(f, old.epoch))),
      samples: keep(s.samples, f => not(belongs(f, old.epoch))),
      held: s.held - handles(dropped)
    }
  }
  pure def cancel(s: State, id: int): State =
    if (active(s, id)) {
      ...close(s, id),
      cancelled: s.cancelled.append((slot(s, id).epoch, s.log.length()))
    } else s
  action cancelEffect(id) = state' = cancel(state, id)

  action teardownEffects = all {
    not(state.closed),
    val ended = 0.range(IDS).foldl(state, (s, i) => cancel(s, i + 1))
    state' = { ...ended, closed: true, teardownAt: state.log.length() },
  }

  def frame(id: int, terminal: bool, tag: int, nhandles: int): Frame = {
    id: id, epoch: slot(state, id).epoch, kind: slot(state, id).kind,
    serial: state.serial + 1, terminal: terminal, tag: tag, nhandles: nhandles
  }
  pure def enqueue(s: State, f: Frame): State =
    if (current(s, f)) {
      ...s, queued: s.queued.append(f), held: s.held + f.nhandles
    } else s

  action emit(f) = state' = enqueue({ ...state, serial: f.serial }, f)
  action post(f) = all {
    state.posted.length() < POSTED_BOUND,
    state' = { ...state, serial: f.serial, posted: state.posted.append(f) },
  }
  pure def unsample(s: State, epoch: int): State = {
    ...s, samples: keep(s.samples, f => not(belongs(f, epoch)))
  }

  pure def receiveFrame(s: State, f: Frame): State =
    if (f.tag == 26 and current(s, f)) {
      // Reports delivered by the delegate replace an earlier report until
      // the progress timer samples the latest one.
      val replaced = unsample(s, f.epoch)
      { ...replaced, samples: replaced.samples.append(f) }
    } else enqueue(if (f.tag == 1) unsample(s, f.epoch) else s, f)

  action receive(tag) = all {
    state.posted.length() > 0,
    {
      val f = state.posted[0]
      all {
        f.tag == tag,
        state' = receiveFrame({ ...state, posted: state.posted.tail() }, f),
      }
    },
  }

  action fire(id) = {
    val kind = slot(state, id).kind
    all {
      active(state, id) and (kind == 3 or kind == 4),
      emit(frame(id, kind == 3, 5, 0)),
    }
  }
  action expireHttp(id) = all {
    active(state, id) and slot(state, id).kind == 1,
    not(awaitingDenial(state, slot(state, id).epoch)),
    val f = frame(id, true, 7, 0)
    state' = enqueue(unsample({ ...state, serial: f.serial }, f.epoch), f),
  }
  action deliverHandles(id, terminal, nhandles) = all {
    active(state, id) and (terminal or updates(slot(state, id).kind)),
    not(awaitingDenial(state, slot(state, id).epoch)),
    every(state.posted.concat(state.samples), f => f.epoch != slot(state, id).epoch),
    emit(frame(id, terminal, 16, nhandles)),
  }

  // A producer can post even after cancellation or reuse. Its captured
  // identity is required for replay of crossings from a real run.
  action postCrossing(id, epoch, kind, terminal, tag, nhandles) = {
    val latest = slot(state, id)
    all {
      not(awaitingDenial(state, epoch)),
      epoch > 0 and (epoch < latest.epoch or (epoch == latest.epoch and kind == latest.kind)),
      post({ ...frame(id, terminal, tag, nhandles), epoch: epoch, kind: kind }),
    }
  }
  action progressHttpPosted(id, epoch) = postCrossing(id, epoch, 1, false, 26, 0)
  action finishHttpPosted(id, epoch) = postCrossing(id, epoch, 1, true, 1, 0)
  action deliverWorkPosted(id, epoch, nhandles) = postCrossing(id, epoch, 8, true, 10, nhandles)
  action storageAnswerPosted(id) = all {
    active(state, id) and slot(state, id).kind == 2,
    post(frame(id, true, 3, 0)),
  }

  // The delivered halves run on the main actor. Only a current request
  // can mint handles and enter TurnQueue.
  action progressHttp(id) = {
    val samples = keep(state.samples, f => f.id == id)
    all {
      samples.length() == 1,
      val f = samples[0]
      state' = enqueue(unsample(state, f.epoch), f),
    }
  }
  action finishHttp = receive(1)
  action deliverWork = receive(10)
  action progressHttpDelivered = receive(26)
  action finishHttpDelivered = finishHttp
  action deliverWorkDelivered = deliverWork
  action storageAnswer = receive(3)
  action denialDelivered = receive(253)

  // A turn can return CANCEL and SERVICE_FX for the same id before
  // the host drains queued frames. Zero means the turn returns no commands.
  pure def deliver(s: State, f: Frame): State =
    if (current(s, f)) {
      val answered = { ...s, log: s.log.append(f) }
      if (f.terminal) close(answered, f.id) else answered
    } else s

  action turn(id, kind) = all {
    id == 0 or not(state.closed),
    val afterBatch = if (id == 0) state else start(cancel(state, id), id, kind, false)
    state' = afterBatch.queued.foldl({ ...afterBatch, queued: List(), held: 0 }, deliver),
  }

  // The queued answers share a turn. Every handler runs before the commands do.
  // The first handler can cancel a request, also one whose answer the group
  // has already taken. That answer changes nothing in the engine, and the
  // host doesn't record it as delivered. Zero means that nothing is cancelled.
  action group(id) = all {
    not(state.closed) and state.queued.length() > 0,
    id == 0 or (active(state, id) and state.queued[0].id != id),
    val rest = { ...state, queued: List(), held: 0 }
    state' = state.queued.foldl(if (id == 0) rest else cancel(rest, id), deliver),
  }

  action step = any {
    nondet id = ids.union(Set(0)).oneOf()
    group(id),
    nondet id = ids.oneOf()
    nondet kind = kinds.oneOf()
    effect(id, kind),
    nondet id = ids.oneOf()
    deny(id, 1),
    denialDelivered,
    nondet id = ids.oneOf()
    cancelEffect(id),
    teardownEffects,
    nondet id = ids.oneOf()
    fire(id),
    nondet id = ids.oneOf()
    nondet epoch = Set(slot(state, id).epoch).oneOf()
    progressHttpPosted(id, epoch),
    progressHttpDelivered,
    nondet id = ids.oneOf()
    progressHttp(id),
    nondet id = ids.oneOf()
    nondet epoch = Set(slot(state, id).epoch).oneOf()
    finishHttpPosted(id, epoch),
    finishHttpDelivered,
    nondet id = ids.oneOf()
    expireHttp(id),
    nondet id = ids.oneOf()
    nondet epoch = Set(slot(state, id).epoch).oneOf()
    nondet nhandles = Set(0, 1, 2).oneOf()
    deliverWorkPosted(id, epoch, nhandles),
    deliverWorkDelivered,
    nondet id = ids.oneOf()
    storageAnswerPosted(id),
    storageAnswer,
    nondet id = ids.oneOf()
    nondet terminal = Set(false, true).oneOf()
    nondet nhandles = Set(1, 2).oneOf()
    deliverHandles(id, terminal, nhandles),
    nondet id = ids.union(Set(0)).oneOf()
    nondet kind = kinds.oneOf()
    turn(id, kind),
  }

  val invNoAnswerAfterCancel = state.cancelled.indices().forall(i => {
    val c = state.cancelled[i]
    every(state.log.slice(c._2, state.log.length()), f => f.epoch != c._1)
  })
  val invNoAnswerAfterTeardown = state.closed implies
    state.slots.indices().forall(i => state.slots[i].phase != 1) and
    state.queued.length() == 0 and state.log.length() == state.teardownAt
  val invFinalEndsRequest = state.log.indices().forall(i =>
    state.log[i].terminal implies
      every(state.log.slice(i + 1, state.log.length()), f => f.epoch != state.log[i].epoch))
  val invUpdatesAllowed = every(state.log, f => f.terminal or updates(f.kind))
  val invNoAnswerAfterReuse = state.log.indices().forall(i =>
    every(state.log.slice(i + 1, state.log.length()), f =>
      f.id == state.log[i].id implies f.epoch >= state.log[i].epoch))
  val invNoHandleLeak = state.held == handles(state.queued) and
    every(state.queued, f => current(state, f))
  val invOrdered = state.log.indices().forall(i =>
    every(state.log.slice(i + 1, state.log.length()), f =>
      f.epoch == state.log[i].epoch implies f.serial > state.log[i].serial))
  val invLedger = state.ledger.indices().forall(i =>
    state.ledger[i].number == i + 1 and numbered(state.ledger[i].kind) and
    (state.ledger[i].denied implies state.ledger[i].kind == 1))
  val allInvariants = and {
    invLedger,
    invNoAnswerAfterCancel, invNoAnswerAfterTeardown, invFinalEndsRequest,
    invUpdatesAllowed, invNoAnswerAfterReuse, invNoHandleLeak, invOrdered,
    state.posted.length() <= POSTED_BOUND,
  }

  // Capture snapshot layout: bounds first, then the use and frame counters
  // and the closed bit, three integers per slot, and the length-prefixed
  // posted frames, sampled reports and turn queue. A frame uses (id, use, kind, serial, terminal, tag, nhandles).
  // The engine log, ledger and cancellation history belong to the replay window.
  pure def bit(n: bool): int = if (n) 1 else 0
  pure def encodeFrames(fs: List[Frame]): List[int] =
    fs.foldl(List(fs.length()), (out, f) => out.concat(
      List(f.id, f.epoch, f.kind, f.serial, bit(f.terminal), f.tag, f.nhandles)))
  pure def decodeFrames(data: List[int], startAt: int): List[Frame] =
    0.range(data[startAt]).foldl(List(), (fs, i) => {
      val p = startAt + 1 + i * 7
      fs.append({ id: data[p], epoch: data[p + 1], kind: data[p + 2],
        serial: data[p + 3], terminal: data[p + 4] == 1,
        tag: data[p + 5], nhandles: data[p + 6] })
    })
  val snapshot = state.slots.foldl(
    List(IDS, POSTED_BOUND, state.epoch, state.serial, bit(state.closed)),
    (out, r) => out.concat(List(r.phase, r.epoch, r.kind)))
    .concat(encodeFrames(state.posted)).concat(encodeFrames(state.samples))
    .concat(encodeFrames(state.queued))
  def matches(data) = snapshot == data
  action restore(data) = {
    val p = 5 + IDS * 3
    all {
      data.length() >= p + 3 and data[0] == IDS and data[1] == POSTED_BOUND,
      {
        val posted = decodeFrames(data, p)
        val samples = decodeFrames(data, p + 1 + posted.length() * 7)
        val queued = decodeFrames(data, p + 2 + (posted.length() + samples.length()) * 7)
        all {
          data.length() == p + 3 + (posted.length() + samples.length() + queued.length()) * 7,
          state' = {
            slots: 0.range(IDS).foldl(List(), (slots, i) => {
              val j = 5 + i * 3
              slots.append({ phase: data[j], epoch: data[j + 1], kind: data[j + 2] })
            }),
            epoch: data[2], serial: data[3], closed: data[4] == 1,
            posted: posted, samples: samples, queued: queued, held: handles(queued),
            ledger: List(), log: List(), cancelled: List(), teardownAt: if (data[4] == 1) 0 else -1
          },
        }
      },
    }
  }
}

// A real refusal has its own short trace. Keep the wire id and use in
// every step, while projecting that single flight onto model slot 1.
// The snapshot holds both bounds, id, use and the preceding ledger length
// (-1 outside a spec). No URLs or response bytes enter the capture.
module service_requests_rules {
  const IDS: int
  const POSTED_BOUND: int
  import service_requests_machine(IDS = IDS, POSTED_BOUND = POSTED_BOUND) as requests
  var origin: List[int]
  // Native windows track one live use. Producer rows may arrive after a
  // cancellation, but a turn must still name the same live generation.
  // The denial projection keeps its original five-integer snapshot.
  var nativeState: List[int]
  pure val phases = 0.to(5)
  pure val bits = Set(0, 1)
  pure def denial(data) = data.length() == 5
  pure def validNative(data) = all {
    data.length() == 9,
    data[4] >= 0 and data[4] <= 65535,
    bits.contains(data[5]),
    phases.contains(data[6]),
    bits.contains(data[7]) and bits.contains(data[8]),
    data[6] != 0 or (data[7] == 0 and data[8] == 0),
  }

  action restore(data) = all {
    data[0] == IDS and IDS == 1 and data[1] == POSTED_BOUND and POSTED_BOUND == 1,
    data[2] >= 0 and data[2] <= 4294967295 and data[3] > 0,
    if (denial(data)) data[4] >= -1 else validNative(data),
    origin' = data.slice(0, if (denial(data)) 5 else 6),
    nativeState' = if (denial(data)) List() else data.slice(6, 9),
    requests::init,
  }
  def isDenial = denial(origin)
  def matches(data) =
    if (isDenial) origin == data and requests::allInvariants
    else origin.concat(nativeState) == data
  action sameDenial = all { origin' = origin, nativeState' = nativeState }
  action sameNative = all { origin' = origin, requests::state' = requests::state }
  def identity = origin.slice(2, 4)

  action capture_deny(args) = all {
    isDenial,
    args == List(origin[2], 1, origin[3], origin[4] + 1),
    requests::state.epoch == 0,
    requests::deny(1, 1), sameDenial,
  }
  action capture_denialDelivered(args) = all {
    isDenial,
    args == List(origin[2], origin[3], 253),
    requests::active(requests::state, 1),
    requests::denialDelivered, sameDenial,
  }
  action capture_turn(args) = all {
    isDenial, args == identity,
    requests::state.queued.length() == 1,
    requests::turn(0, 1), sameDenial,
  }

  action capture_effect(args) = all {
    not(isDenial), args == identity, nativeState[0] == 0,
    nativeState' = List(1, 0, 0), sameNative,
  }
  action closeNative(args, phase) = all {
    not(isDenial), args == identity, nativeState[0] == 1,
    nativeState' = nativeState.replaceAt(0, phase), sameNative,
  }
  action capture_cancelEffect(args) =
    if (isDenial) all {
      args == identity,
      requests::active(requests::state, 1),
      requests::cancelEffect(1), sameDenial,
    } else closeNative(args, 3)
  action capture_teardownEffects(args) = closeNative(args, 4)

  action posted(args, kinds, progress) = all {
    not(isDenial), args == identity, kinds.contains(origin[4]),
    Set(1, 3, 4, 5).contains(nativeState[0]),
    progress implies origin[5] == 1,
    progress or nativeState[1] == 0,
    nativeState' = nativeState.replaceAt(if (progress) 2 else 1, 1),
    sameNative,
  }
  action capture_progressHttpPosted(args) = posted(args, Set(1), true)
  action capture_finishHttpPosted(args) = posted(args, Set(1), false)
  action capture_deliverWorkPosted(args) = posted(args, Set(8), false)
  action capture_fileAnswerPosted(args) = posted(args, Set(11, 13), false)
  action capture_storageAnswerPosted(args) = posted(args, Set(2, 17), false)

  action delivered(args, needsPost) = all {
    not(isDenial), nativeState[0] == 1,
    args.length() == 7 and args.slice(0, 2) == identity and args.slice(5, 7) == identity,
    args[2] >= 0 and args[2] <= 65535 and bits.contains(args[3]) and args[4] >= 0,
    args[3] == 1 or origin[5] == 1,
    needsPost implies nativeState[1] == 1,
    nativeState' = if (args[3] == 0) nativeState
      else nativeState.replaceAt(0, if (args[2] == 7) 5 else 2),
    sameNative,
  }
  action capture_progressHttp(args) = all {
    origin[4] == 1 and args[2] == 26 and args[3] == 0,
    delivered(args, false),
  }
  action capture_finishHttp(args) = all {
    origin[4] == 1 and Set(1, 2, 253).contains(args[2]) and args[3] == 1,
    delivered(args, false),
  }
  action capture_expireHttp(args) = all {
    origin[4] == 1 and args[2] == 7 and args[3] == 1,
    delivered(args, false),
  }
  action capture_deliverWork(args) = all {
    origin[4] == 8 and Set(7, 10, 11).contains(args[2]) and args[3] == 1,
    delivered(args, args[2] != 7),
  }
  action capture_fileAnswer(args) = all {
    Set(11, 13, 14).contains(origin[4]) and Set(13, 16, 17, 18, 19).contains(args[2]) and args[3] == 1,
    delivered(args, Set(16, 17, 18).contains(args[2])),
  }
  action capture_storageAnswer(args) = all {
    Set(2, 17).contains(origin[4]) and Set(3, 4).contains(args[2]) and args[3] == 1,
    delivered(args, true),
  }
  action capture_fire(args) = all {
    Set(3, 4).contains(origin[4]) and args[2] == 5 and args[3] == (if (origin[4] == 3) 1 else 0),
    delivered(args, false),
  }
  action capture_answer(args) = all {
    not(Set(1, 2, 3, 4, 8, 11, 13, 14, 17).contains(origin[4])),
    delivered(args, false),
  }

  action checkpoint =
    if (isDenial) all {
      requests::allInvariants,
      requests::state.epoch == 1,
      not(requests::active(requests::state, 1)),
      requests::state.log.length() + requests::state.cancelled.length() == 1,
      requests::state' = requests::state,
      sameDenial,
    } else all {
      nativeState[0] > 0,
      nativeState' = nativeState,
      sameNative,
    }
}

module service_requests {
  import service_requests_machine(IDS = 3, POSTED_BOUND = 4).*

  import service_requests_rules(IDS = 1, POSTED_BOUND = 1) as nativeTrace

  run nativeWorkerCaptureTest = nativeTrace::restore(List(1, 1, 7, 2, 8, 0, 0, 0, 0))
    .then(nativeTrace::capture_effect(List(7, 2)))
    .then(nativeTrace::capture_deliverWorkPosted(List(7, 2)))
    .expect(nativeTrace::matches(List(1, 1, 7, 2, 8, 0, 1, 1, 0)))
    .then(nativeTrace::capture_deliverWork(List(7, 2, 10, 1, 2, 7, 2)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 2, 8, 0, 2, 1, 0)))

  run lateFileProducerCaptureTest = nativeTrace::restore(List(1, 1, 7, 2, 11, 0, 1, 0, 0))
    .then(nativeTrace::capture_cancelEffect(List(7, 2)))
    .then(nativeTrace::capture_fileAnswerPosted(List(7, 2)))
    .then(nativeTrace::checkpoint)
    .expect(nativeTrace::matches(List(1, 1, 7, 2, 11, 0, 3, 1, 0)))

  run cancelBeforeDenialDeliveredTest = init
    .then(deny(1, 1)).then(cancelEffect(1)).then(effect(1, 1))
    .then(denialDelivered).then(turn(0, 1))
    .expect(state.log == List() and active(state, 1) and
      state.ledger[0].denied and state.ledger[1].number == 2 and
      not(state.ledger[1].denied) and allInvariants)

  run denialDeliveredTest = init
    .then(deny(2, 1)).then(denialDelivered).then(turn(0, 1))
    .expect(state.log.length() == 1 and state.log[0].tag == 253 and
      not(active(state, 2)) and allInvariants)

  run progressCancelDropTest = init
    .then(effect(1, 1)).then(progressHttpPosted(1, 1)).then(progressHttpDelivered)
    .then(progressHttpPosted(1, 1)).then(progressHttpDelivered).then(progressHttp(1))
    .then(turn(0, 1)).then(cancelEffect(1)).then(effect(1, 1)).then(finishHttpPosted(1, 1))
    .then(finishHttpDelivered).then(turn(0, 1))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.tag)) == List(26) and state.log[0].serial == 2 and allInvariants)

  run cancelledInItsGroupTest = init
    .then(effect(1, 3)).then(effect(2, 8)).then(effect(3, 3))
    .then(fire(1)).then(deliverWorkPosted(2, 2, 2)).then(deliverWork).then(fire(3))
    .then(group(2))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.id)) == List(1, 3) and
      ids.forall(id => not(active(state, id))) and state.held == 0 and allInvariants)

  run intervalTickCancelTest = init
    .then(effect(1, 4)).then(fire(1)).then(fire(1)).then(turn(0, 1))
    .then(fire(1)).then(turn(1, 3))
    .expect(state.log.foldl(List(), (out, f) => out.append(f.serial)) == List(1, 2)
      and slot(state, 1) == { phase: 1, epoch: 2, kind: 3 } and allInvariants)

  // Requests compares the posted ticket's epoch with the active flight
  // before the storage answer can enter the page's turn queue.
  run storageCancelReuseTest = init
    .then(effect(1, 2)).then(storageAnswerPosted(1)).then(cancelEffect(1))
    .then(effect(1, 2)).then(storageAnswerPosted(1)).then(storageAnswer)
    .then(storageAnswer).then(turn(0, 1))
    .expect(state.log.length() == 1 and state.log[0].epoch == 2 and allInvariants)

  run jobFilesRaceCancelTest = init
    .then(effect(1, 8)).then(deliverWorkPosted(1, 1, 2)).then(deliverWorkDelivered)
    .expect(state.held == 2)
    .then(cancelEffect(1)).expect(state.held == 0)
    .then(deliverWorkPosted(1, 1, 2)).then(deliverWorkDelivered)
    .then(turn(0, 1)).expect(state.log == List() and state.held == 0 and allInvariants)

  run teardownMixedInFlightTest = init
    .then(effect(1, 3)).then(effect(2, 4)).then(effect(3, 1))
    .then(fire(1)).then(deliverHandles(2, false, 2)).then(progressHttpPosted(3, 3))
    .then(teardownEffects).then(progressHttpDelivered).then(turn(0, 1))
    .expect(state.closed and state.log == List() and state.held == 0 and allInvariants)

  run snapshotRoundTripTest = {
    val data = List(3, 4, 2, 3, 0, 1, 1, 1, 1, 2, 4, 0, 0, 0,
      1, 1, 1, 1, 2, 1, 1, 0,
      1, 1, 1, 1, 1, 0, 26, 0,
      1, 2, 2, 4, 3, 0, 16, 2)
    restore(data).expect(matches(data) and allInvariants)
      .then(finishHttpDelivered).then(turn(0, 1))
      .expect(state.samples == List() and state.log.length() == 2 and allInvariants)
  }
}
