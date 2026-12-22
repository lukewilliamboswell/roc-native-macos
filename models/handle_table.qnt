// HandleTable in host/core/HandleTable.swift. Tokens are (index, generation, kind).
// `slots` holds the slots minted so far. The table hands out `freeSlots`,
// last in first out, before the next unused one, `fresh`.
// Each successful mint or replacement gives the slot a new resource identity.
module handle_table_rules {
  const CAPACITY: int
  val LIMITS = Map(1 -> CAPACITY, 2 -> 2)
  val VALUES = Set(1, 2, 3)

  type Slot = { generation: int, kind: int, value: int, resource: int }
  type Token = (int, int, int)
  type Reply =
    | Initialized
    | Minted(int)
    | Routed(bool)
    | Resolved(int)
    | Updated(bool)
    | Drained(List[Token])
    | Discarded

  var slots: List[Slot]
  var fresh: int
  var freeSlots: List[int]
  var retired: List[Token]
  var liveCount: int
  var releases: int -> int
  var reply: Reply

  val indexes = slots.indices()
  val kinds = LIMITS.keys()
  val occupied = indexes.filter(index => slots[index].resource != 0)
  val pending = retired.indices().map(i => retired[i]._1)

  pure def empty(generation) = { generation: generation, kind: 0, value: 0, resource: 0 }
  def tokenAt(index) = (index, slots[index].generation, slots[index].kind)
  def count(kind) = occupied.filter(index => slots[index].kind == kind).size()
  def resolve(token, kind) =
    if (token._1.in(occupied) and not(token._1.in(pending)))
      if (token == tokenAt(token._1) and token._3 == kind) slots[token._1].value else 0
    else 0

  action init = all {
    slots' = List(),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
    liveCount' = 0,
    releases' = Map(),
    reply' = Initialized,
  }

  def mintIndex(kind) =
    if (not(kind.in(kinds)) or count(kind) >= LIMITS.get(kind)) -1
    else if (freeSlots.length() > 0) freeSlots[freeSlots.length() - 1]
    else if (fresh < CAPACITY) fresh else -1
  def generationAt(index) = if (index < slots.length()) slots[index].generation else 0

  action mint(kind, value) = {
    val index = mintIndex(kind)
    val fits = index != -1
    val reused = fits and freeSlots.length() > 0
    all {
      kind.in(kinds),
      value.in(VALUES),
      slots' = if (fits)
        (if (index < slots.length()) slots else slots.append(empty(0)))
          .replaceAt(index, { generation: generationAt(index) + 1,
                              kind: kind, value: value, resource: releases.keys().size() + 1 })
        else slots,
      fresh' = if (fits and not(reused)) fresh + 1 else fresh,
      freeSlots' = if (reused) freeSlots.slice(0, freeSlots.length() - 1) else freeSlots,
      retired' = retired,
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
    liveCount' = liveCount,
    releases' = releases,
    reply' = Routed(index != -1),
  }

  action held(token, kind) = all {
    slots' = slots,
    fresh' = fresh,
    freeSlots' = freeSlots,
    retired' = retired,
    liveCount' = liveCount,
    releases' = releases,
    reply' = Resolved(resolve(token, kind)),
  }

  action update(token, kind, value) = {
    val found = resolve(token, kind) != 0
    val index = token._1
    all {
      value.in(VALUES),
      slots' = if (found) slots.replaceAt(index, { ...slots[index], value: value,
                                                    resource: releases.keys().size() + 1 }) else slots,
      fresh' = fresh,
      freeSlots' = freeSlots,
      retired' = retired,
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

  action drainReleased = all {
    slots' = clear(pending),
    fresh' = fresh,
    freeSlots' = retired.foldl(freeSlots, (free, token) => free.append(token._1)),
    retired' = List(),
    liveCount' = liveCount - retired.length(),
    releases' = markReleased(pending),
    reply' = Drained(retired),
  }

  action discard = all {
    slots' = clear(occupied),
    fresh' = 0,
    freeSlots' = List(),
    retired' = List(),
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
    liveCount' = liveCount,
    releases' = releases,
    reply' = reply,
  }

  def matches(state) = state == slots.foldl(List(CAPACITY, slots.length()), (flat, slot) =>
    flat.append(slot.generation).append(slot.kind))
    .append(fresh).append(freeSlots.length()).concat(freeSlots)
    .concat(retired.foldl(List(), (list, token) => list.append(token._1)))

  action restore(state) = {
    val used = state[1]
    val dataStart = 2 * used + 4
    val minted = state[dataStart - 2]
    val nFree = state[dataStart - 1]
    val free = state.slice(dataStart, dataStart + nFree)
    val queued = state.slice(dataStart + nFree, state.length())
    val restored = 0.range(used).foldl(List(), (list, i) => {
      val generation = state[2 * i + 2]
      val kind = state[2 * i + 3]
      list.append(if (kind == 0) empty(generation)
                  else { generation: generation, kind: kind, value: 1, resource: i + 1 })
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
        0 < restored[i].generation and restored[i].generation < 1099511627776 and
        (if (i.in(vacantSet)) restored[i].kind == 0 else restored[i].kind.in(kinds))),
      kinds.forall(kind => known.filter(i => restored[i].kind == kind).size() <= LIMITS.get(kind)),
      slots' = restored,
      fresh' = minted,
      freeSlots' = free,
      retired' = queued.foldl(List(), (list, i) =>
        list.append((i, restored[i].generation, restored[i].kind))),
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
    discard,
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

  val allInvariants = and {
    invLiveCountMatches,
    invStaleTokenNeverResolves,
    invWrongKindNeverResolves,
    invRetiredKeptUntilDrain,
    invNoReuseBeforeDrain,
    invReleasedOnce,
    invKindLimitRespected,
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
}
