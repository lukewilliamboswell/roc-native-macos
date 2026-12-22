// HandleTable in host/core/HandleTable.swift. Tokens are (index, generation, kind).
// `slots` holds the slots minted so far. The table hands out `freeSlots`,
// last in first out, before the next unused one, `fresh`.
// Each successful mint or replacement gives the slot a new resource identity.
// Kind 1 is a file, which waits for the end of the call. Kind 2 moves, so it
// closes at the job's next call. A second instance has a table of its own and
// shares the app's limit, so the model keeps what it holds and the app's count.
module handle_table_rules {
  const CAPACITY: int
  val LIMITS = Map(1 -> CAPACITY, 2 -> 2)
  // The app has no limit for files, so this one is above any table's.
  val APP_LIMITS = Map(1 -> 1000000, 2 -> 3)
  val MOVES = Set(2)
  val LIMITED = Set(2)
  val VALUES = Set(1, 2, 3)

  type Slot = { generation: int, kind: int, value: int, resource: int, inFlight: int }
  type Token = (int, int, int)
  type Reply =
    | Initialized
    | Minted(int)
    | Refused
    | Pinned(int)
    | Unpinned(bool)
    | Routed(bool)
    | Resolved(int)
    | Updated(bool)
    | Drained(List[Token])
    | Discarded
    | OtherMinted(bool)
    | OtherClosed

  var slots: List[Slot]
  var fresh: int
  var freeSlots: List[int]
  var retired: List[Token]
  var liveCount: int
  // What the app's second instance holds of each kind with a limit.
  var elsewhere: int -> int
  // The app's count of each kind with a limit.
  var opened: int -> int
  var releases: int -> int
  var reply: Reply

  val indexes = slots.indices()
  val kinds = LIMITS.keys()
  val occupied = indexes.filter(index => slots[index].resource != 0)
  val pending = retired.indices().map(i => retired[i]._1)

  pure def empty(generation) = { generation: generation, kind: 0, value: 0, resource: 0, inFlight: 0 }
  def tokenAt(index) = (index, slots[index].generation, slots[index].kind)
  def count(kind) = occupied.filter(index => slots[index].kind == kind).size()
  // What an operation finds. Roc can drop the box as it reads the token for a
  // call, so a dropped handle is found until it closes.
  def open(token, kind) =
    if (token._1.in(occupied))
      if (token == tokenAt(token._1) and token._3 == kind) slots[token._1].value else 0
    else 0
  def resolve(token, kind) = if (token._1.in(pending)) 0 else open(token, kind)

  action init = all {
    slots' = List(),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
    liveCount' = 0,
    elsewhere' = LIMITED.mapBy(_ => 0),
    opened' = LIMITED.mapBy(_ => 0),
    releases' = Map(),
    reply' = Initialized,
  }

  def mintIndex(kind) =
    if (not(kind.in(kinds)) or count(kind) >= LIMITS.get(kind)) -1
    else if (freeSlots.length() > 0) freeSlots[freeSlots.length() - 1]
    else if (fresh < CAPACITY) fresh else -1
  def generationAt(index) = if (index < slots.length()) slots[index].generation else 0

  def appHasRoom(kind) = not(kind.in(LIMITED)) or opened.get(kind) < APP_LIMITS.get(kind)
  def countOne(kind) = if (kind.in(LIMITED)) opened.setBy(kind, n => n + 1) else opened
  // The app's count after these slots close.
  def countWithout(affected) = affected.fold(opened, (counts, index) =>
    if (slots[index].kind.in(LIMITED)) counts.setBy(slots[index].kind, n => n - 1) else counts)

  action unchanged = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    elsewhere' = elsewhere,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
  }

  // The table has room, and the other instances have used up the app's limit.
  action mintRefused(kind) = all { mintIndex(kind) != -1, not(appHasRoom(kind)), unchanged, reply' = Refused }

  action otherChanges(kind, by) = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    elsewhere' = elsewhere.setBy(kind, n => n + by),
    opened' = opened.setBy(kind, n => n + by),
    liveCount' = liveCount,
    releases' = releases,
  }

  // The second instance opens a handle, if its own limit and the app's allow.
  action otherMints(kind) = {
    val fits = elsewhere.get(kind) < LIMITS.get(kind) and appHasRoom(kind)
    all { otherChanges(kind, if (fits) 1 else 0), reply' = OtherMinted(fits) }
  }

  action otherCloses(kind) = all { elsewhere.get(kind) > 0, otherChanges(kind, -1), reply' = OtherClosed }

  def inFlight(index) = slots[index].inFlight

  // An operation keeps its resource open until it ends.
  action pin(token, kind) = {
    val found = open(token, kind)
    all {
      slots' = if (found == 0) slots else slots.replaceAt(token._1, { ...slots[token._1], inFlight: inFlight(token._1) + 1 }),
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
      elsewhere' = elsewhere,
      opened' = opened,
      liveCount' = liveCount,
      releases' = releases,
      reply' = Pinned(found),
    }
  }

  def closesAtUnpin(index) = inFlight(index) == 1 and index.in(pending) and slots[index].kind.in(MOVES)

  // The last operation closes what Roc dropped meanwhile. A file still waits
  // for the end of the call.
  action unpin(index) = {
    val closes = closesAtUnpin(index)
    all {
      index.in(occupied) and inFlight(index) > 0,
      slots' = if (closes) clear(Set(index)) else slots.replaceAt(index, { ...slots[index], inFlight: inFlight(index) - 1 }),
      fresh' = fresh,
      freeSlots' = if (closes) freeSlots.append(index) else freeSlots,
      retired' = if (closes) retired.select(token => token._1 != index) else retired,
      elsewhere' = elsewhere,
      opened' = if (closes) countWithout(Set(index)) else opened,
      liveCount' = if (closes) liveCount - 1 else liveCount,
      releases' = if (closes) markReleased(Set(index)) else releases,
      reply' = Unpinned(closes),
    }
  }

  action mint(kind, value) = {
    val index = mintIndex(kind)
    val fits = index != -1
    val reused = fits and freeSlots.length() > 0
    all {
      kind.in(kinds),
      not(fits) or appHasRoom(kind),
      value.in(VALUES),
      slots' = if (fits)
        (if (index < slots.length()) slots else slots.append(empty(0)))
          .replaceAt(index, { generation: generationAt(index) + 1,
                              kind: kind, value: value, resource: releases.keys().size() + 1, inFlight: 0 })
        else slots,
      fresh' = if (fits and not(reused)) fresh + 1 else fresh,
      freeSlots' = if (reused) freeSlots.slice(0, freeSlots.length() - 1) else freeSlots,
      retired' = retired,
      elsewhere' = elsewhere,
      opened' = if (fits) countOne(kind) else opened,
      liveCount' = if (fits) liveCount + 1 else liveCount,
      releases' = if (fits) releases.put(releases.keys().size() + 1, 0) else releases,
      reply' = Minted(index),
    }
  }

  // -1 is outside the table. An inside address must point to a live box.
  action route(index) = all {
    index == -1 or (index.in(occupied) and not(index.in(pending))),
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = if (index == -1) retired else retired.append(tokenAt(index)),
    elsewhere' = elsewhere,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = Routed(index != -1),
  }

  action held(token, kind) = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    elsewhere' = elsewhere,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = Resolved(resolve(token, kind)),
  }

  action update(token, kind, value) = {
    val found = resolve(token, kind) != 0
    val index = token._1
    all {
      value.in(VALUES),
      not(found) or inFlight(index) == 0,
      slots' = if (found) slots.replaceAt(index, { ...slots[index], value: value,
                                                    resource: releases.keys().size() + 1 }) else slots,
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
      elsewhere' = elsewhere,
      opened' = opened,
      liveCount' = liveCount,
      releases' = if (found)
        releases.put(releases.keys().size() + 1, 0)
          .put(slots[index].resource, releases.get(slots[index].resource) + 1)
        else releases,
      reply' = Updated(found),
    }
  }

  def clear(affected) = affected.fold(slots, (list, index) =>
    list.replaceAt(index, empty(list[index].generation)))
  def markReleased(affected) = affected.fold(releases, (calls, index) =>
    calls.put(slots[index].resource, calls.get(slots[index].resource) + 1))

  // Release the retired slots that are ready, in the order that Roc dropped them.
  action releaseRetired(ready: int => bool): bool = {
    val gone = retired.select(token => ready(token._1))
    all {
      slots' = clear(pending.filter(ready)),
      fresh' = fresh,
      freeSlots' = gone.foldl(freeSlots, (free, token) => free.append(token._1)),
      retired' = retired.select(token => not(ready(token._1))),
      elsewhere' = elsewhere,
      opened' = countWithout(pending.filter(ready)),
      liveCount' = liveCount - gone.length(),
      releases' = markReleased(pending.filter(ready)),
      reply' = Drained(gone),
    }
  }

  def idle(index) = inFlight(index) == 0
  def closable(index) = idle(index) and slots[index].kind.in(MOVES)

  // The call returned, and no operation outlives it.
  action drainReleased = all { indexes.forall(index => idle(index)), releaseRetired(_ => true) }
  // The job calls the host, or an operation has just ended.
  action closeDropped = releaseRetired(index => closable(index))

  action discard = all {
    slots' = clear(occupied),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
    elsewhere' = elsewhere,
    opened' = countWithout(occupied),
    liveCount' = 0,
    releases' = markReleased(occupied),
    reply' = Discarded,
  }

  // Capture checks use the same transitions as replay, with unit payloads.
  // Snapshot state projects out the payload and historical release counts.
  pure def ints(token) = List(token._1, token._2, token._3)
  pure def bit(on) = if (on) 1 else 0

  action capture_mint(args) = {
    val kind = args[0]
    val index = mintIndex(kind)
    all {
      args == List(kind, index, if (index == -1) 0 else generationAt(index) + 1),
      mint(kind, 1),
    }
  }

  // A capture has one table, so what the second instance holds is unknown.
  action capture_mintRefused(args) = all {
    args[0].in(MOVES) and mintIndex(args[0]) != -1,
    unchanged,
    reply' = Refused,
  }

  action capture_pin(args) = {
    val token = (args[0], args[1], args[2])
    all { args[4] == bit(open(token, args[3]) != 0), pin(token, args[3]) }
  }

  action capture_unpin(args) = all {
    args[0].in(occupied) and args == ints(tokenAt(args[0])).append(bit(closesAtUnpin(args[0]))),
    unpin(args[0]),
  }

  // The host records this only when something closed.
  action capture_closeDropped(args) = {
    val gone = retired.select(token => closable(token._1))
    all { gone.length() > 0, args == gone.foldl(List(), (flat, token) => flat.concat(ints(token))), closeDropped }
  }

  action capture_route(args) = {
    val index = args[0]
    all {
      args == (if (index == -1) List(-1, 0, 0) else
        if (index.in(occupied)) ints(tokenAt(index)) else List()),
      route(index),
    }
  }

  action capture_held(args) = {
    val token = (args[0], args[1], args[2])
    all {
      args[3].in(kinds),
      args[4] == bit(resolve(token, args[3]) != 0),
      held(token, args[3]),
    }
  }

  action capture_update(args) = {
    val token = (args[0], args[1], args[2])
    val found = resolve(token, args[3]) != 0
    all {
      args[3].in(kinds),
      args[4] == bit(found),
      if (args[5] == 1) all { found, update(token, args[3], 1) }
      else all { args[5] == 0, slots' = slots, fresh' = fresh, freeSlots' = freeSlots, retired' = retired,
                 elsewhere' = elsewhere,
                 opened' = opened,
                 liveCount' = liveCount, releases' = releases, reply' = Updated(found) },
    }
  }

  action capture_drainReleased(args) = all {
    args == retired.foldl(List(), (flat, token) => flat.concat(ints(token))),
    drainReleased,
  }

  action capture_releaseUnsent(args) = {
    val index = args[0]
    all {
      index.in(occupied) and not(index.in(pending)),
      args == (if (index.in(occupied)) ints(tokenAt(index)) else List()),
      slots' = clear(Set(index)),
      fresh' = fresh,
      freeSlots' = freeSlots.append(index),
      retired' = retired,
      elsewhere' = elsewhere,
      opened' = countWithout(Set(index)),
      liveCount' = liveCount - 1,
      releases' = markReleased(Set(index)),
      reply' = reply,
    }
  }

  action capture_discard(args) = all { args == List(), discard }

  // Force the final recorded action through the left side of then so an
  // unclosed window still reports a disabled action at its own source line.
  action checkpoint = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    elsewhere' = elsewhere,
    opened' = opened,
    liveCount' = liveCount,
    releases' = releases,
    reply' = reply,
  }

  def matches(state) = state == slots.foldl(List(CAPACITY, slots.length()), (flat, slot) =>
    flat.append(slot.generation).append(slot.kind).append(slot.inFlight))
    .append(fresh).append(freeSlots.length()).concat(freeSlots)
    .concat(retired.foldl(List(), (list, token) => list.append(token._1)))

  action restore(state) = {
    val used = state[1]
    val dataStart = 3 * used + 4
    val minted = state[dataStart - 2]
    val nFree = state[dataStart - 1]
    val free = state.slice(dataStart, dataStart + nFree)
    val queued = state.slice(dataStart + nFree, state.length())
    val restored = 0.range(used).foldl(List(), (list, i) => {
      val generation = state[3 * i + 2]
      val kind = state[3 * i + 3]
      list.append(if (kind == 0) empty(generation)
                  else { generation: generation, kind: kind, value: 1, resource: i + 1, inFlight: state[3 * i + 4] })
    })
    val known = restored.indices()
    val freeSet = free.indices().map(i => free[i])
    val vacantSet = freeSet.union(known.filter(i => i >= minted))
    val queuedSet = queued.indices().map(i => queued[i])
    all {
      state[0] == CAPACITY,
      0 <= minted and minted <= used and used <= CAPACITY,
      freeSet.size() == nFree and queuedSet.size() == queued.length(),
      freeSet.forall(i => 0 <= i and i < minted),
      queuedSet.subseteq(known.exclude(vacantSet)),
      known.forall(i =>
        0 < restored[i].generation and restored[i].generation < 1099511627776 and state[3 * i + 4] >= 0 and
        (if (i.in(vacantSet)) restored[i].kind == 0 and state[3 * i + 4] == 0 else restored[i].kind.in(kinds))),
      kinds.forall(kind => known.filter(i => restored[i].kind == kind).size() <= LIMITS.get(kind)),
      slots' = restored,
      fresh' = minted,
      freeSlots' = free,
      retired' = queued.foldl(List(), (list, i) =>
        list.append((i, restored[i].generation, restored[i].kind))),
      elsewhere' = LIMITED.mapBy(_ => 0),
      opened' = LIMITED.mapBy(kind => known.filter(i => restored[i].kind == kind).size()),
      liveCount' = minted - nFree,
      releases' = known.fold(Map(), (calls, i) => calls.put(i + 1, bit(i.in(vacantSet)))),
      reply' = Initialized,
    }
  }

  val tokens = indexes.fold(Set(), (seen, index) =>
    0.to(slots[index].generation).fold(seen, (atIndex, generation) =>
      atIndex.union(kinds.map(kind => (index, generation, kind)))))

  action step = any {
    nondet kind = kinds.oneOf()
    nondet value = VALUES.oneOf()
    mint(kind, value),
    nondet index = occupied.exclude(pending).union(Set(-1)).oneOf()
    route(index),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    held(token, kind),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    nondet value = VALUES.oneOf()
    update(token, kind, value),
    drainReleased,
    closeDropped,
    discard,
    nondet kind = kinds.oneOf()
    mintRefused(kind),
    nondet kind = LIMITED.oneOf()
    otherMints(kind),
    nondet kind = LIMITED.oneOf()
    otherCloses(kind),
    nondet token = tokens.oneOf()
    nondet kind = kinds.oneOf()
    all { open(token, kind) == 0 or inFlight(token._1) < 2, pin(token, kind) },
    nondet index = occupied.filter(i => inFlight(i) > 0).oneOf()
    unpin(index),
  }

  val invLiveCountMatches = liveCount == occupied.size()
  val invStaleTokenNeverResolves = tokens.forall(token => kinds.forall(kind =>
    (token._2 != slots[token._1].generation or not(token._1.in(occupied)))
      implies resolve(token, kind) == 0))
  val invWrongKindNeverResolves = tokens.forall(token => kinds.forall(kind =>
    (token._3 != kind or token._3 != slots[token._1].kind) implies resolve(token, kind) == 0))
  val invRetiredKeptUntilDrain = pending.forall(index =>
    index.in(occupied) and releases.get(slots[index].resource) == 0 and
    resolve(tokenAt(index), slots[index].kind) == 0)
  val invNoReuseBeforeDrain = retired.indices().forall(i =>
    retired[i] == tokenAt(retired[i]._1) and
    not(retired[i]._1.in(freeSlots.indices().map(j => freeSlots[j]))))
  val invReleasedOnce = releases.keys().forall(resource =>
    releases.get(resource) == (if (occupied.exists(index => slots[index].resource == resource)) 0 else 1))
  val invKindLimitRespected = kinds.forall(kind => count(kind) <= LIMITS.get(kind))
  val invCapacityRespected =
    fresh <= slots.length() and slots.length() <= CAPACITY and
    0 <= liveCount and liveCount + freeSlots.length() == fresh
  val invFreeListConsistent =
    freeSlots.indices().map(i => freeSlots[i]).size() == freeSlots.length() and
    freeSlots.indices().forall(i =>
      0 <= freeSlots[i] and freeSlots[i] < fresh and not(freeSlots[i].in(occupied))) and
    occupied.forall(index => index < fresh)
  val invAppCountIsWhatTablesHold = LIMITED.forall(kind => opened.get(kind) == count(kind) + elsewhere.get(kind))
  val invAppLimitRespected = LIMITED.forall(kind => count(kind) + elsewhere.get(kind) <= APP_LIMITS.get(kind))
  // No operation finds a handle that closed.
  val invStaleTokenRefused = tokens.forall(token => kinds.forall(kind =>
    open(token, kind) != 0 implies token == tokenAt(token._1) and releases.get(slots[token._1].resource) == 0))
  // An operation holds a resource that is still open, whatever Roc dropped.
  val invNoCloseUnderOperation = indexes.forall(index =>
    inFlight(index) >= 0 and (inFlight(index) > 0 implies
      index.in(occupied) and releases.get(slots[index].resource) == 0))
  // After a close, what is left is a file or has an operation in flight.
  val invDroppedClosesByNextCall = match reply {
    | Drained(_) => pending.forall(index => not(closable(index)))
    | _ => true
  }

  val allInvariants = and {
    invLiveCountMatches,
    invStaleTokenNeverResolves,
    invWrongKindNeverResolves,
    invRetiredKeptUntilDrain,
    invNoReuseBeforeDrain,
    invReleasedOnce,
    invKindLimitRespected,
    invAppCountIsWhatTablesHold,
    invAppLimitRespected,
    invStaleTokenRefused,
    invNoCloseUnderOperation,
    invDroppedClosesByNextCall,
    invCapacityRespected,
    invFreeListConsistent,
  }
}

module handle_table {
  import handle_table_rules(CAPACITY = 3).*

  run fullTableTest = init
    .then(mint(1, 1)).then(mint(1, 2)).then(mint(1, 3))
    .then(mint(1, 1)).expect(reply == Minted(-1))
    .then(route(0)).expect(reply == Routed(true))
    .then(mint(1, 1)).expect(reply == Minted(-1))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))))
    .then(mint(1, 1)).expect(reply == Minted(0) and liveCount == 3 and allInvariants)

  run staleAfterReuseTest = init
    .then(mint(1, 1)).expect(reply == Minted(0))
    .then(route(0)).then(held((0, 1, 1), 1)).expect(reply == Resolved(0) and invRetiredKeptUntilDrain)
    .then(update((0, 1, 1), 1, 3)).expect(reply == Updated(false))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))))
    .then(mint(1, 2)).expect(reply == Minted(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(0))
    .then(update((0, 1, 1), 1, 3)).expect(reply == Updated(false))
    .then(held((0, 2, 1), 1)).expect(reply == Resolved(2) and allInvariants)

  run wrongKindTest = init
    .then(mint(1, 1))
    .then(held((0, 1, 1), 2)).expect(reply == Resolved(0))
    .then(update((0, 1, 1), 2, 3)).expect(reply == Updated(false))
    .then(held((0, 1, 2), 2)).expect(reply == Resolved(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(1) and allInvariants)

  run kindLimitTest = init
    .then(mint(2, 1)).then(mint(2, 2))
    .then(mint(2, 3)).expect(reply == Minted(-1))
    .then(mint(1, 3)).expect(reply == Minted(2) and allInvariants)

  run discardTest = init
    .then(mint(1, 1)).then(mint(2, 2))
    .then(route(0)).then(discard)
    .expect(reply == Discarded and liveCount == 0 and releases == Map(1 -> 1, 2 -> 1))
    .then(drainReleased).expect(reply == Drained(List()))
    .then(mint(1, 3)).expect(reply == Minted(0))
    .then(held((0, 1, 1), 1)).expect(reply == Resolved(0) and allInvariants)

  run dropMidJobClosesAtNextCallTest = init
    .then(mint(1, 1)).then(mint(2, 2))
    .then(route(0)).then(route(1))
    .then(closeDropped).expect(reply == Drained(List((1, 1, 2))) and liveCount == 1)
    .then(held((1, 1, 2), 2)).expect(reply == Resolved(0))
    .then(drainReleased).expect(reply == Drained(List((0, 1, 1))) and allInvariants)

  run stopBetweenDropAndNextCallClosesOnceTest = init
    .then(mint(2, 1)).then(pin((0, 1, 2), 2)).then(route(0))
    .then(discard).expect(releases == Map(1 -> 1) and liveCount == 0)
    .then(closeDropped).expect(reply == Drained(List()) and releases == Map(1 -> 1) and allInvariants)

  run appLimitSharedTest = init
    .then(otherMints(2)).then(otherMints(2)).expect(reply == OtherMinted(true))
    .then(mint(2, 1)).expect(reply == Minted(0))
    .then(mintRefused(2)).expect(reply == Refused)
    .then(mint(1, 1)).expect(reply == Minted(1))
    .then(otherCloses(2)).then(mint(2, 2)).expect(reply == Minted(2))
    .then(otherMints(2)).expect(reply == OtherMinted(false) and allInvariants)

  // A drop closes at the next call, and gives its place to the other instance.
  run dropLetsOtherInstanceOpenTest = init
    .then(mint(2, 1)).then(mint(2, 2)).then(otherMints(2))
    .then(route(0)).then(otherMints(2)).expect(reply == OtherMinted(false))
    .then(closeDropped).then(otherMints(2)).expect(reply == OtherMinted(true) and allInvariants)

  // Roc's last use of a box is the read of the token for the call, so the drop
  // comes before the call's operation, which still finds the resource.
  run dropBeforeTheCallThatUsesItTest = init
    .then(mint(2, 1)).then(mint(2, 2))
    .then(route(0)).then(route(1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(1))
    .then(closeDropped).expect(reply == Drained(List((1, 1, 2))) and releases == Map(1 -> 0, 2 -> 1))
    .then(unpin(0)).expect(reply == Unpinned(true) and releases == Map(1 -> 1, 2 -> 1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(0) and allInvariants)

  run dropWhileOperationInFlightTest = init
    .then(mint(2, 1))
    .then(pin((0, 1, 2), 2)).expect(reply == Pinned(1))
    .then(route(0))
    .then(closeDropped).expect(reply == Drained(List()) and releases == Map(1 -> 0))
    .then(unpin(0)).expect(reply == Unpinned(true) and releases == Map(1 -> 1) and allInvariants)
}
