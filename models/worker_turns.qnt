// Which jobs have a thread (host/zig/src/turns.zig). A job that starts or wakes
// gets a slice soon. One that is not done by then has a thread only while it is
// among the LIMIT oldest of its kind. Every action is one step under the timer's
// lock. The switch itself, and a late signal, are the test's of preempt.zig.
//
// LIMIT threads are for the jobs past their slice, and one more for first slices.
// The runtime has LIMIT + 1 others: a job in a long call of the host cannot give
// way, so it is lent one of them, as is a job that was stopped and has not ended.
// One is never lent. A job that wakes needs it to get into the queue.
module worker_turns_machine {
  const LIMIT: int
  pure val JOBS = 1.to(6)
  // "first" and "past" have a thread, "queued" and "aside" wait for one. "asleep"
  // waits in a hosted function, and "leaving" was stopped on its thread.
  type Job = { at: str, age: int, ticket: int, lent: bool, asked: bool }
  // How many waited for a first slice when it came, and how many got one since.
  type Wait = { before: int, since: int }

  var jobs: int -> Job
  var waits: int -> Wait
  var arrival: int
  // A first slice was given while one of the oldest had no thread and there was room.
  var passedOver: bool

  pure def at(js: int -> Job, place: str): Set[int] = js.keys().filter(j => js.get(j).at == place)
  pure def held(js: int -> Job, place: str): Set[int] = at(js, place).filter(j => not(js.get(j).lent))
  pure def onThreads(js: int -> Job): Set[int] = held(js, "first").union(held(js, "past")).union(held(js, "leaving"))
  pure def lent(js: int -> Job): Set[int] = js.keys().filter(j => js.get(j).lent)
  pure def soonest(js: int -> Job, ids: Set[int]): int =
    ids.filter(j => ids.forall(k => js.get(j).ticket <= js.get(k).ticket)).getOnlyElement()
  pure def eldest(js: int -> Job, ids: Set[int]): int =
    ids.filter(j => ids.forall(k => js.get(j).age <= js.get(k).age)).getOnlyElement()
  // Those of the jobs past their slice that should have a thread.
  pure def oldest(js: int -> Job): Set[int] = {
    val those = held(js, "past").union(at(js, "aside"))
    those.filter(j => those.filter(k => js.get(k).age < js.get(j).age).size() < LIMIT)
  }

  // Give the free threads out, and ask those to give way that should not have one.
  pure def dealt(js: int -> Job): int -> Job = {
    val given = 1.to(LIMIT + 1).fold(js, (acc, _) => {
      val queue = at(acc, "queued")
      val back = at(acc, "aside").intersect(oldest(acc))
      val room = held(acc, "past").size() < LIMIT and back != Set()
      if (onThreads(acc).size() > LIMIT) acc
      else if (room) acc.setBy(eldest(acc, back), j => { ...j, at: "past" })
      else if (queue != Set()) acc.setBy(soonest(acc, queue), j => { ...j, at: "first" })
      else acc
    })
    given.keys().mapBy(j => { ...given.get(j), asked: given.get(j).at == "past" and not(given.get(j).lent) and not(j.in(oldest(given))) })
  }

  pure def skips(before: int -> Job, after: int -> Job): bool =
    at(before, "queued") != at(after, "queued") and at(after, "aside") != Set() and held(after, "past").size() < LIMIT

  action become(js) = {
    val after = dealt(js)
    val granted = at(js, "queued").exclude(at(after, "queued")).size()
    all {
      jobs' = after, arrival' = arrival, passedOver' = (passedOver or skips(js, after)),
      waits' = waits.keys().mapBy(j => { ...waits.get(j), since: waits.get(j).since + granted }),
    }
  }
  // It waits for a first slice, behind all that came before it.
  action enters(js, j, age) = {
    val entered = js.put(j, { at: "queued", age: age, ticket: arrival, lent: false, asked: false })
    val after = dealt(entered)
    val granted = at(entered, "queued").exclude(at(after, "queued")).size()
    all {
      jobs' = after, arrival' = arrival + 1, passedOver' = (passedOver or skips(entered, after)),
      waits' = waits.keys().mapBy(k => { ...waits.get(k), since: waits.get(k).since + granted })
        .put(j, { before: at(js, "queued").size(), since: granted }),
    }
  }

  action init = all { jobs' = Map(), waits' = Map(), arrival' = 1, passedOver' = false }
  action start(j) = all { not(j.in(jobs.keys())), enters(jobs, j, arrival) }
  action sleeps(j) = all {
    j.in(jobs.keys()), jobs.get(j).at.in(Set("first", "past")),
    become(jobs.setBy(j, job => { ...job, at: "asleep", lent: false })),
  }
  // Also at the end of a wait that a stop ended, whose job only unwinds.
  action wakes(j) = all { j.in(jobs.keys()), jobs.get(j).at == "asleep", enters(jobs, j, jobs.get(j).age) }
  action passes(j) = all {
    j.in(jobs.keys()), jobs.get(j).at == "first", become(jobs.setBy(j, job => { ...job, at: "past" })),
  }
  action givesWay(j) = all {
    j.in(jobs.keys()), jobs.get(j).at == "past", jobs.get(j).asked or jobs.get(j).lent,
    become(jobs.setBy(j, job => { ...job, at: "aside", lent: false })),
  }
  // It was asked for a whole slice, and never was in Roc's code.
  action stuck(j) = all {
    j.in(jobs.keys()), jobs.get(j).asked, lent(jobs).size() < LIMIT, become(jobs.setBy(j, job => { ...job, lent: true })),
  }
  action ends(j) = all {
    j.in(jobs.keys()), jobs.get(j).at.in(Set("first", "past", "leaving")), become(jobs.setBy(j, job => { ...job, at: "over", lent: false })),
  }
  // A job without a thread unwinds at once, on one that nobody is lent. One with a
  // thread is interrupted, and has a lent one until then if there is one.
  action stop(j) = all {
    j.in(jobs.keys()), not(jobs.get(j).at.in(Set("over", "leaving"))),
    become(jobs.setBy(j, job =>
      if (job.at.in(Set("queued", "aside", "asleep"))) { ...job, at: "over" }
      else { ...job, at: "leaving", lent: job.lent or lent(jobs).size() < LIMIT })),
  }

  action step = {
    nondet j = oneOf(JOBS)
    // Few end, or the queues would stay short.
    nondet end = oneOf(1.to(8))
    any {
      start(j), sleeps(j), wakes(j), passes(j), givesWay(j), stuck(j),
      all { end == 1 or jobs.keys().contains(j) and jobs.get(j).at == "leaving", ends(j) }, all { end == 1, stop(j) },
    }
  }

  val queue = at(jobs, "queued")
  val aside = at(jobs, "aside")
  val asked = jobs.keys().filter(j => jobs.get(j).asked)

  // No more jobs compute than there are threads for it, and one thread is never lent.
  val invThreads = onThreads(jobs).size() <= LIMIT + 1 and lent(jobs).size() <= LIMIT
  // While a job waits for its first slice no thread is idle, and one gives first
  // slices, or is about to: a job was asked to give way, or was stopped.
  val invFirstSlices = queue != Set() implies and {
    onThreads(jobs).size() == LIMIT + 1,
    held(jobs, "first") != Set() or asked != Set() or held(jobs, "leaving") != Set(),
  }
  // First slices come in the order in which the jobs came. So the wait of each
  // depends only on those before it.
  val invInOrder = and {
    queue.forall(j => held(jobs, "first").forall(k => jobs.get(k).ticket < jobs.get(j).ticket)),
    queue.forall(j => waits.get(j).since <= waits.get(j).before),
  }
  // Past their slice, the oldest have the threads. Only one that was just asked to
  // give way, or was stopped, still has another's. One that comes back from a long
  // call of the host can find two first slices in its place. It waits for
  // one, and no other first slice comes before it.
  val invOldestRun = not(passedOver) and (aside == Set() or asked != Set() or held(jobs, "leaving") != Set() or and {
    held(jobs, "past").subseteq(oldest(jobs)),
    held(jobs, "past").size() == LIMIT or held(jobs, "first").size() > 1,
  })
  // The oldest of them is never asked, and nobody is while there is room for all.
  val invOldestIsLeft = asked.intersect(oldest(jobs)) == Set()
  val invAloneIsLeft = held(jobs, "past").union(aside).size() <= LIMIT implies asked == Set()
  val allInvariants = and { invThreads, invFirstSlices, invInOrder, invOldestRun, invOldestIsLeft, invAloneIsLeft }
}

module worker_turns {
  // A Mac with two cores has one place, and so two threads that compute.
  import worker_turns_machine(LIMIT = 1) as one
  import worker_turns_machine(LIMIT = 2).*

  // Three long jobs and a short one. It gets its slice while the oldest compute.
  run shortJobPassesLongOnesTest = init.then(start(1)).then(start(2)).then(start(3)).then(passes(1)).then(passes(2))
    .then(passes(3)).expect(asked == Set(3) and allInvariants)
    .then(start(4)).expect(queue == Set(4) and allInvariants)
    .then(givesWay(3)).expect(jobs.get(4).at == "first" and aside == Set(3) and allInvariants)
    .then(ends(4)).expect(held(jobs, "past") == Set(1, 2) and aside == Set(3))
    .then(ends(1)).expect(held(jobs, "past") == Set(2, 3) and allInvariants)

  run twoLongJobsAreLeftAloneTest = init.then(start(1)).then(start(2)).then(passes(2)).then(passes(1))
    .expect(asked == Set() and held(jobs, "past") == Set(1, 2) and allInvariants)

  // An older job wakes. The youngest makes room for it once its slice is over.
  run wokenOldJobTakesItsPlaceTest = init.then(start(1)).then(sleeps(1)).then(start(2)).then(start(3)).then(passes(2)).then(passes(3))
    .then(wakes(1)).expect(jobs.get(1).at == "first").then(passes(1))
    .expect(asked == Set(3) and allInvariants)

  // One that wakes again and again waits behind a job that came before.
  run wakesTakeTheirTurnTest = init.then(start(1)).then(start(2)).then(start(3)).then(start(4))
    .then(sleeps(1)).then(start(5)).then(wakes(1)).expect(queue == Set(5, 1))
    .then(sleeps(2)).expect(jobs.get(5).at == "first" and queue == Set(1) and allInvariants)

  run longHostCallLendsAThreadTest = init.then(start(1)).then(start(2)).then(start(3)).then(passes(3)).then(passes(2)).then(passes(1))
    .then(start(4)).then(stuck(3)).expect(jobs.get(4).at == "first" and allInvariants)
    .then(givesWay(3)).expect(aside == Set(3) and allInvariants)

  run stoppedInEachPlaceTest = init.then(start(1)).then(start(2)).then(start(3)).then(passes(1)).then(passes(2)).then(passes(3)).then(givesWay(3))
    .then(start(4)).then(start(5)).then(stop(5)).then(stop(3)).expect(queue == Set() and aside == Set() and allInvariants)
    .then(stop(1)).expect(jobs.get(1).lent and allInvariants).then(ends(1)).expect(lent(jobs) == Set() and allInvariants)

  // With two cores the oldest computes on, and the others get their slice beside it.
  run oneLongJobAndShortOnesTest = one::init.then(one::start(1)).then(one::passes(1)).then(one::start(2)).then(one::start(3))
    .expect(one::jobs.get(2).at == "first" and one::queue == Set(3) and one::allInvariants)
    .then(one::passes(2)).expect(one::asked == Set(2)).then(one::givesWay(2))
    .expect(one::jobs.get(3).at == "first" and one::jobs.get(1).at == "past" and one::allInvariants)
}
