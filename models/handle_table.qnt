// HandleTable in host/core/HandleTable.swift. Tokens are (index, generation, kind).
// Each successful mint or replacement gives the slot a new resource identity.
module handle_table_rules {
  const CAPACITY: int
  const LIMITS: int -> int
  const VALUES: Set[int]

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
  var freeSlots: List[int]
  var retired: List[Token]
  var liveCount: int
  var releases: int -> int
  var reply: Reply

  val indexes = 0.to(CAPACITY - 1)
  val kinds = LIMITS.keys()
  val occupied = indexes.filter(index => slots[index].resource != 0)
  val pending = retired.indices().map(i => retired[i]._1)
  val vacant = 0.range(CAPACITY).foldl(List(), (list, i) => list.append(CAPACITY - 1 - i))

  pure def empty(generation) = { generation: generation, kind: 0, value: 0, resource: 0 }
  def tokenAt(index) = (index, slots[index].generation, slots[index].kind)
  def count(kind) = occupied.filter(index => slots[index].kind == kind).size()
  def resolve(token, kind) =
    if (token._1.in(occupied) and not(token._1.in(pending)))
      if (token == tokenAt(token._1) and token._3 == kind) slots[token._1].value else 0
    else 0

  action init = all {
    slots' = 0.range(CAPACITY).foldl(List(), (list, _) => list.append(empty(0))),
    freeSlots' = vacant,
    retired' = List(),
    liveCount' = 0,
    releases' = Map(),
    reply' = Initialized,
  }

  action mint(kind, value) = {
    val fits = freeSlots.length() > 0 and count(kind) < LIMITS.get(kind)
    val index = if (fits) freeSlots[freeSlots.length() - 1] else -1
    all {
      kind.in(kinds),
      value.in(VALUES),
      slots' = if (fits)
        slots.replaceAt(index, { generation: slots[index].generation + 1,
                                 kind: kind, value: value, resource: releases.keys().size() + 1 })
        else slots,
      freeSlots' = if (fits) freeSlots.slice(0, freeSlots.length() - 1) else freeSlots,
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
    freeSlots' = freeSlots,
    retired' = if (index == -1) retired else retired.append(tokenAt(index)),
    liveCount' = liveCount,
    releases' = releases,
    reply' = Routed(index != -1),
  }

  action held(token, kind) = all {
    slots' = slots,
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
    freeSlots' = retired.foldl(freeSlots, (free, token) => free.append(token._1)),
    retired' = List(),
    liveCount' = liveCount - retired.length(),
    releases' = markReleased(pending),
    reply' = Drained(retired),
  }

  action discard = all {
    slots' = clear(occupied),
    freeSlots' = vacant,
    retired' = List(),
    liveCount' = 0,
    releases' = markReleased(occupied),
    reply' = Discarded,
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
  val invCapacityRespected = slots.length() == CAPACITY and
    0 <= liveCount and liveCount <= CAPACITY and liveCount + freeSlots.length() == CAPACITY

  val allInvariants = and {
    invLiveCountMatches,
    invStaleTokenNeverResolves,
    invWrongKindNeverResolves,
    invRetiredKeptUntilDrain,
    invNoReuseBeforeDrain,
    invReleasedOnce,
    invKindLimitRespected,
    invCapacityRespected,
  }
}

module handle_table {
  import handle_table_rules(CAPACITY = 3, LIMITS = Map(1 -> 64, 2 -> 2), VALUES = Set(1, 2, 3)).*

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
