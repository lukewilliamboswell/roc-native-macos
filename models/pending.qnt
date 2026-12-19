// Pending in host/core/Pending.swift. Each action runs on the main actor.
// The mask matches WorkSet. A wait on posted work ignores outside requests.
module pending {
  pure val posted = 1
  pure val requests = 2
  pure val both = 3

  type State = {
    posts: int, jobs: int, masks: List[int], waiting: Set[int],
    ready: Set[int], cancelled: Set[int], returned: List[int], retired: bool
  }
  var state: State

  action init = state' = {
    posts: 0, jobs: 0, masks: List(), waiting: Set(),
    ready: Set(), cancelled: Set(), returned: List(), retired: false
  }

  pure def settled(s: State, mask: int): bool =
    (mask == requests or s.posts == 0) and (mask == posted or s.jobs == 0)

  // Removal is synchronous. A resume step observes one of the claimed
  // continuations, in any order, before posting another batch of work.
  pure def claim(s: State, winners: Set[int], cancelled: bool): State = {
    ...s, waiting: s.waiting.exclude(winners), ready: s.ready.union(winners),
    cancelled: if (cancelled) s.cancelled.union(winners) else s.cancelled
  }

  action begin(kind) = all {
    not(state.retired), state.ready.size() == 0,
    state' = if (kind == posted) { ...state, posts: state.posts + 1 }
      else { ...state, jobs: state.jobs + 1 },
  }

  action end(kind) = {
    val after = if (kind == posted) { ...state, posts: state.posts - 1 }
      else { ...state, jobs: state.jobs - 1 }
    all {
      after.posts >= 0, after.jobs >= 0,
      state' = claim(after, after.waiting.filter(id => settled(after, after.masks[id])), false),
    }
  }

  // In a single main-actor turn the last completion can claim waiters,
  // then new work of the same kind can start before their tasks get CPU
  // time. Once they check again the same logical waiters must be suspended.
  action endThenBegin(kind) = all {
    not(state.retired),
    if (kind == posted) state.posts == 1 else state.jobs == 1,
    state.waiting.exists(id => state.masks[id] == kind or state.masks[id] == both),
    state' = state,
  }

  action wait(id, kinds) = all {
    not(state.retired), id == state.masks.length(), not(settled(state, kinds)),
    state' = { ...state, waiting: state.waiting.union(Set(id)), masks: state.masks.append(kinds) },
  }

  // Cancelling after completion or a second cancellation cannot claim it twice.
  action cancelWaiter(id) = all {
    id.in(state.masks.indices()),
    state' = claim(state, state.waiting.intersect(Set(id)), true),
  }

  action cancelAllWaiters = state' = claim({ ...state, retired: true }, state.waiting, true)

  action resume(id) = all {
    id.in(state.ready),
    state' = { ...state, ready: state.ready.exclude(Set(id)), returned: state.returned.append(id) },
  }

  action step = any {
    nondet kind = Set(posted, requests).oneOf()
    begin(kind),
    nondet kind = Set(posted, requests).oneOf()
    end(kind),
    nondet kind = Set(posted, requests).oneOf()
    endThenBegin(kind),
    nondet id = Set(state.masks.length()).oneOf()
    nondet kinds = Set(posted, requests, both).oneOf()
    wait(id, kinds),
    nondet id = state.masks.indices().oneOf()
    cancelWaiter(id),
    nondet id = state.ready.oneOf()
    resume(id),
    all { state.retired or state.waiting.size() >= 2, cancelAllWaiters },
  }

  val invNeverNegative = state.posts >= 0 and state.jobs >= 0
  val invResumeOnlyAtZero = state.ready.exclude(state.cancelled)
    .forall(id => settled(state, state.masks[id]))
  val invResumeAtMostOnce = {
    val done = state.returned.indices().map(i => state.returned[i])
    and {
      state.waiting.union(state.ready).union(done) == state.masks.indices(),
      state.waiting.size() + state.ready.size() + state.returned.length() == state.masks.length(),
      state.cancelled.subseteq(state.ready.union(done)),
      state.retired implies state.waiting.size() == 0,
    }
  }
  val invPostedDoesNotHoldRequests =
    state.waiting.forall(id => state.masks[id] != posted or state.posts > 0)
  val allInvariants = and {
    invNeverNegative, invResumeOnlyAtZero, invResumeAtMostOnce,
    invPostedDoesNotHoldRequests,
  }

  // For a finite burst of work, cleanup (including cancellation) must
  // eventually balance every start. Simulation checks the safety rules above.
  temporal everyBeginEnds = and {
    always(state.posts > 0 implies eventually(state.posts == 0)),
    always(state.jobs > 0 implies eventually(state.jobs == 0)),
  }

  run cancelledRequestEndsTest = init
    .then(begin(requests)).then(wait(0, both)).then(end(requests)).then(resume(0))
    .expect(state.jobs == 0 and state.returned == List(0) and allInvariants)

  run cancelledWaiterResumesOnceTest = init
    .then(begin(requests)).then(wait(0, requests)).then(cancelWaiter(0))
    .then(end(requests)).then(cancelAllWaiters).then(resume(0)).then(cancelWaiter(0))
    .expect(state.cancelled == Set(0) and state.returned == List(0) and allInvariants)

  run twoWaitersTest = init
    .then(begin(requests)).then(begin(posted)).then(wait(0, posted)).then(wait(1, both))
    .then(end(posted)).then(resume(0))
    .expect(state.waiting == Set(1) and state.jobs == 1 and allInvariants)
    .then(end(requests)).then(resume(1))
    .expect(state.returned == List(0, 1) and allInvariants)

  run bodyPostsMoreTest = init
    .then(begin(posted)).then(wait(0, posted)).then(begin(posted)).then(end(posted))
    .expect(state.waiting == Set(0) and state.ready == Set())
    .then(endThenBegin(posted))
    .expect(state.waiting == Set(0) and state.ready == Set())
    .then(end(posted)).then(resume(0))
    .expect(state.returned == List(0) and allInvariants)
}
