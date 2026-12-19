// HandleTable in host/effects/Files.swift. One instance's slots, with tokens
// represented as (zero-based index, generation) and held values as integers.
module handle_table_rules {
  const CAPACITY: int
  const VALUES: Set[int]

  type Slot = { generation: int, value: int }
  type Token = (int, int)
  type Reply =
    | Initialized
    | Minted(int)
    | Routed(bool)
    | Resolved(int)
    | Updated(bool)
    | Drained(List[Token])

  var slots: List[Slot]
  // Record the generation Roc released until the next drain. Retired slots
  // still resolve and can be updated while the host applies the turn.
  var retired: int -> int
  var liveCount: int
  var reply: Reply

  val indexes = 0.to(CAPACITY - 1)
  val occupied = indexes.filter(index => slots[index].value != 0)

  def resolve(index, generation) =
    if (slots[index].generation == generation) slots[index].value else 0

  action init = all {
    slots' = indexes.fold(List(), (list, _) => list.append({ generation: 0, value: 0 })),
    retired' = Map(),
    liveCount' = 0,
    reply' = Initialized,
  }

  action mint(value) = {
    val index = indexes.exclude(occupied).fold(CAPACITY, (lowest, candidate) =>
      if (candidate < lowest) candidate else lowest)
    all {
      value.in(VALUES),
      slots' = if (index == CAPACITY) slots
        else slots.replaceAt(index, { generation: slots[index].generation + 1, value: value }),
      retired' = retired,
      liveCount' = if (index == CAPACITY) liveCount else liveCount + 1,
      reply' = Minted(if (index == CAPACITY) -1 else index),
    }
  }

  // -1 is an address outside this table. An inside address must still have
  // a live Roc box; offering a vacant or retired slot is host corruption.
  action route(index) = all {
    index == -1 or (index.in(occupied) and not(index.in(retired.keys()))),
    slots' = slots,
    retired' = if (index == -1) retired else retired.put(index, slots[index].generation),
    liveCount' = liveCount,
    reply' = Routed(index != -1),
  }

  action held(index, generation) = all {
    slots' = slots,
    retired' = retired,
    liveCount' = liveCount,
    reply' = Resolved(resolve(index, generation)),
  }

  action update(index, generation, value) = {
    val found = resolve(index, generation) != 0
    all {
      value.in(VALUES),
      slots' = if (found) slots.replaceAt(index, { ...slots[index], value: value }) else slots,
      retired' = retired,
      liveCount' = liveCount,
      reply' = Updated(found),
    }
  }

  action drainReleased = all {
    slots' = retired.keys().fold(slots, (list, index) =>
      list.replaceAt(index, { ...list[index], value: 0 })),
    retired' = Map(),
    liveCount' = liveCount - retired.keys().size(),
    reply' = Drained(0.range(CAPACITY).foldl(List(), (released, index) =>
      if (index.in(retired.keys())) released.append((index, retired.get(index))) else released)),
  }

  action step = any {
    nondet value = VALUES.oneOf()
    mint(value),
    nondet index = occupied.exclude(retired.keys()).union(Set(-1)).oneOf()
    route(index),
    nondet index = indexes.oneOf()
    nondet generation = 0.to(slots[index].generation).oneOf()
    held(index, generation),
    nondet index = indexes.oneOf()
    nondet generation = 0.to(slots[index].generation).oneOf()
    nondet value = VALUES.oneOf()
    update(index, generation, value),
    drainReleased,
  }

  val invLiveCountMatches = liveCount == occupied.size()
  val invStaleTokenNeverResolves = indexes.forall(index =>
    0.to(slots[index].generation).forall(generation =>
      (generation != slots[index].generation or not(index.in(occupied)))
        implies resolve(index, generation) == 0))
  val invRetiredKeptUntilDrain = retired.keys().forall(index =>
    resolve(index, retired.get(index)) != 0)
  val invNoReuseBeforeDrain = retired.keys().forall(index =>
    slots[index].generation == retired.get(index))
  val invCapacityRespected = slots.length() == CAPACITY and
    0 <= liveCount and liveCount <= CAPACITY

  val allInvariants = and {
    invLiveCountMatches,
    invStaleTokenNeverResolves,
    invRetiredKeptUntilDrain,
    invNoReuseBeforeDrain,
    invCapacityRespected,
  }
}

module handle_table {
  import handle_table_rules(CAPACITY = 3, VALUES = Set(1, 2, 3)).*

  run fullTableTest = init
    .then(mint(1)).then(mint(2)).then(mint(3))
    .then(mint(1)).expect(reply == Minted(-1))
    .then(route(0)).expect(reply == Routed(true))
    .then(mint(1)).expect(reply == Minted(-1))
    .then(drainReleased).expect(reply == Drained(List((0, 1))))
    .then(mint(1)).expect(reply == Minted(0) and liveCount == 3 and allInvariants)

  run staleAfterReuseTest = init
    .then(mint(1)).expect(reply == Minted(0))
    .then(route(0)).then(held(0, 1)).expect(reply == Resolved(1))
    .then(drainReleased).expect(reply == Drained(List((0, 1))))
    .then(mint(2)).expect(reply == Minted(0))
    .then(held(0, 1)).expect(reply == Resolved(0))
    .then(update(0, 1, 3)).expect(reply == Updated(false))
    .then(held(0, 2)).expect(reply == Resolved(2) and allInvariants)
}
