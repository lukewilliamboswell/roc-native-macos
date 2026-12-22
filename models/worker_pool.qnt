// The worker pool. WorkerSchedule in host/core/WorkerSchedule.swift is the
// part named Pool: it runs on the main actor and returns commands. The rest
// is what it cannot see, a thread for each worker and the answers they posted.
// A worker's step and the main actor's can come in any order.
//
// The limit is state, as it is in Swift. Quint's TypeScript backend mixes up
// two instances of a nested module that differ in a constant, and captures
// checked together can have pools of different sizes.
module worker_pool_machine {
  // A job without a worker is waiting. Key 0 is a job without a preparation.
  type Job = { key: int, finish: bool, finishing: bool, worker: int }
  type Worker = { job: int, key: int, forgetting: bool }
  // Mode is "work", "prepare" or "ask" for a job, or "start", "forget", "stop".
  type Command = { mode: str, worker: int, job: int }
  type Counts = { started: int, answered: int, lost: int, stopped: int, timedOut: int, dropped: int }
  type Pool = {
    limit: int, jobs: int -> Job, queue: List[int], workers: int -> Worker,
    idle: List[int], holders: List[int], revoked: Set[int],
    counts: Counts, closed: bool, out: Set[Command],
  }

  pure def fresh(limit: int): Pool = {
    limit: limit, jobs: Map(), queue: List(), workers: Map(), idle: List(), holders: List(), revoked: Set(),
    counts: { started: 0, answered: 0, lost: 0, stopped: 0, timedOut: 0, dropped: 0 },
    closed: false, out: Set(),
  }

  pure def mapRemove(entries, key) = entries.keys().exclude(Set(key)).mapBy(k => entries.get(k))
  pure def without(list: List[int], n: int): List[int] = list.select(x => x != n)
  pure def isWaiting(p: Pool, j: int): bool = p.jobs.keys().contains(j) and p.jobs.get(j).worker == 0
  pure def holdersOf(p: Pool, key: int): Set[int] =
    p.workers.keys().filter(w => key != 0 and p.workers.get(w).key == key)
  pure def wanted(p: Pool, key: int): bool =
    p.queue.indices().exists(i => p.jobs.get(p.queue[i]).key == key)
  pure def emit(p: Pool, mode: str, w: int, j: int): Pool =
    { ...p, out: p.out.union(Set({ mode: mode, worker: w, job: j })) }
  // A key is forgotten with its last job and holder.
  pure def tidy(p: Pool): Pool =
    { ...p, revoked: p.revoked.filter(key => wanted(p, key) or holdersOf(p, key).size() > 0) }

  pure def give(p: Pool, w: int, j: int, mode: str): Pool = {
    val before = p.workers.get(w)
    val key = if (mode == "prepare") p.jobs.get(j).key else before.key
    emit({
      ...p, jobs: p.jobs.setBy(j, job => { ...job, worker: w }), queue: without(p.queue, j),
      workers: p.workers.set(w, { ...before, job: j, key: key }),
      idle: without(p.idle, w), holders: without(p.holders, w),
    }, mode, w, j)
  }

  // First each job whose state an idle worker holds, in order.
  pure def askAll(p: Pool): Pool = p.queue.foldl(p, (q, j) => {
    val able = holdersOf(q, q.jobs.get(j).key).filter(w => q.workers.get(w).job == 0)
    able.fold(q, (r, w) => give(r, w, j, "ask"))
  })
  // Then the oldest job whose state no worker holds, on a free worker.
  pure def placeNext(p: Pool): Pool = {
    val ready = p.queue.select(j => holdersOf(p, p.jobs.get(j).key) == Set())
    if (ready.length() == 0) p
    else {
      val j = ready[0]
      val mode = if (p.jobs.get(j).key == 0) "work" else "prepare"
      if (p.idle.length() > 0) give(p, p.idle[p.idle.length() - 1], j, mode)
      else if (p.workers.keys().size() < p.limit) {
        val w = p.counts.started + 1
        val more = { ...p, counts: { ...p.counts, started: w },
          workers: p.workers.put(w, { job: 0, key: 0, forgetting: false }) }
        give(emit(more, "start", w, 0), w, j, mode)
      }
      else if (p.workers.keys().exists(w => p.workers.get(w).forgetting)) p
      else if (p.holders.length() > 0) give(p, p.holders[0], j, mode)
      else p
    }
  }
  pure def pumped(p: Pool): Pool = tidy(p.queue.foldl(askAll(p), (q, _) => placeNext(q)))

  pure def submitted(p: Pool, j: int, key: int, finish: bool): Pool = {
    ...p, jobs: p.jobs.put(j, { key: key, finish: finish, finishing: false, worker: 0 }),
    queue: p.queue.append(j),
  }
  pure def evict(p: Pool, w: int): Pool = tidy(emit({
    ...p, holders: without(p.holders, w),
    workers: p.workers.set(w, { job: 0, key: 0, forgetting: true }),
  }, "forget", w, 0))

  pure def replied(p: Pool, j: int, w: int, held: bool, lost: bool): Pool = {
    val finishing = p.jobs.get(j).finishing
    val key = if (held) p.workers.get(w).key else 0
    val counts = { ...p.counts,
      lost: p.counts.lost + (if (lost) 1 else 0),
      answered: p.counts.answered + (if (lost or finishing) 0 else 1),
      dropped: p.counts.dropped + (if (finishing) 1 else 0) }
    val done = { ...p, counts: counts, jobs: p.jobs.mapRemove(j),
      workers: p.workers.set(w, { job: 0, key: key, forgetting: false }) }
    if (key == 0) tidy({ ...done, idle: done.idle.append(w) })
    else if (key.in(done.revoked) and not(wanted(done, key))) evict(done, w)
    else { ...done, holders: done.holders.append(w) }
  }
  pure def letGo(p: Pool, w: int): Pool = {
    ...p, idle: p.idle.append(w), workers: p.workers.setBy(w, worker => { ...worker, forgetting: false })
  }

  // An idle worker lets a released state go once no job waits for it.
  pure def settled(p: Pool, key: int): Pool = {
    val idle = holdersOf(p, key).filter(w => p.workers.get(w).job == 0)
    if (key.in(p.revoked) and not(wanted(p, key))) idle.fold(p, evict) else p
  }
  pure def dequeue(p: Pool, j: int): Pool =
    tidy(settled({ ...p, jobs: p.jobs.mapRemove(j), queue: without(p.queue, j) }, p.jobs.get(j).key))
  pure def stop(p: Pool, j: int): Pool = {
    val w = p.jobs.get(j).worker
    tidy(emit({ ...p, jobs: p.jobs.mapRemove(j), workers: p.workers.mapRemove(w),
      counts: { ...p.counts, stopped: p.counts.stopped + 1 } }, "stop", w, j))
  }
  pure def cancelled(p: Pool, j: int): Pool =
    if (isWaiting(p, j)) dequeue(p, j)
    else if (p.jobs.get(j).finish) { ...p, jobs: p.jobs.setBy(j, job => { ...job, finishing: true }) }
    else stop(p, j)
  pure def expired(p: Pool, j: int): Pool = {
    val counted = { ...p, counts: { ...p.counts, timedOut: p.counts.timedOut + 1 } }
    if (isWaiting(p, j)) dequeue(counted, j) else stop(counted, j)
  }
  pure def released(p: Pool, key: int): Pool =
    tidy(settled({ ...p, revoked: p.revoked.union(Set(key)) }, key))
  pure def tornDown(p: Pool): Pool = {
    ...fresh(p.limit), counts: p.counts, closed: true,
    out: p.workers.keys().map(w => { mode: "stop", worker: w, job: p.workers.get(w).job }),
  }

  // A worker's thread: idle (0), with an order it has not taken (1), running
  // it (2), done with it (3), or with its answer posted (4).
  type Thread = { phase: int, mode: str, job: int, holds: int, lost: bool, stop: bool, gone: bool }

  var pool: Pool
  var threads: int -> Thread
  // What became of each job, for the invariants: how often the engine was
  // answered, and which jobs the page had already cancelled or timed out.
  var answers: int -> int
  var revokedJobs: Set[int]
  var wrong: Set[str]
  // A transition that can make a job placeable, with no pump since.
  var pumpDue: bool

  action open(limit) = all {
    pool' = fresh(limit), threads' = Map(), answers' = Map(), revokedJobs' = Set(), wrong' = Set(), pumpDue' = false,
  }

  // The host carries the commands out before anything else happens.
  pure def carryOut(ts: int -> Thread, out: Set[Command]): int -> Thread = {
    val started = out.filter(c => c.mode == "start").fold(ts, (acc, c) => acc.put(c.worker,
      { phase: 0, mode: "", job: 0, holds: 0, lost: false, stop: false, gone: false }))
    out.filter(c => c.mode != "start").fold(started, (acc, c) => {
      val t = acc.get(c.worker)
      acc.set(c.worker, if (c.mode == "stop") { ...t, stop: true }
        else { ...t, phase: 1, mode: c.mode, job: c.job })
    })
  }
  action main(after, due) = all {
    pool' = after, pumpDue' = due, threads' = carryOut(threads, after.out),
  }
  val current = { ...pool, out: Set() }
  action quiet = all { answers' = answers, revokedJobs' = revokedJobs, wrong' = wrong }
  action finishJob(j) = all {
    answers' = answers, wrong' = wrong, revokedJobs' = revokedJobs.union(Set(j)),
  }

  action submit(j, key, finish) = all {
    not(pool.closed), not(key.in(pool.revoked)), not(j.in(answers.keys())),
    main(submitted(current, j, key, finish), true),
    answers' = answers.put(j, 0), revokedJobs' = revokedJobs, wrong' = wrong,
  }
  action pump = all { not(pool.closed), main(pumped(current), false), quiet }
  action cancel(j) = all {
    j.in(pool.jobs.keys()), not(pool.jobs.get(j).finishing),
    main(cancelled(current, j), true), finishJob(j),
  }
  action timedOut(j) = all {
    j.in(pool.jobs.keys()), not(pool.jobs.get(j).finishing),
    main(expired(current, j), true),
    // The timeout is its one answer.
    answers' = answers.setBy(j, n => n + 1), wrong' = wrong, revokedJobs' = revokedJobs.union(Set(j)),
  }
  action overran(j) = all {
    j.in(pool.jobs.keys()), pool.jobs.get(j).finishing,
    main(stop(current, j), true), quiet,
  }
  action release(key) = all {
    not(key.in(pool.revoked)), wanted(pool, key) or holdersOf(pool, key).size() > 0,
    main(released(current, key), true), quiet,
  }
  action teardown = all { not(pool.closed), main(tornDown(current), false), quiet }

  // The main actor takes a posted answer. The worker may have been stopped
  // since, or its job cancelled.
  action deliver(w) = all {
    w.in(threads.keys()), threads.get(w).phase == 4,
    {
      val t = threads.get(w)
      val inPool = w.in(pool.workers.keys())
      val after = if (not(inPool)) current
        else if (t.mode == "forget") letGo(current, w)
        else replied(current, t.job, w, t.holds != 0, t.lost)
      val sent = inPool and t.mode != "forget" and not(pool.jobs.get(t.job).finishing)
      val rested = if (t.gone) threads.mapRemove(w) else threads.set(w, { ...t, phase: 0, mode: "", job: 0, lost: false })
      all {
        pool' = after, pumpDue' = (pumpDue or inPool), threads' = carryOut(rested, after.out),
        answers' = if (sent) answers.setBy(t.job, n => n + 1) else answers,
        wrong' = if (sent and t.job.in(revokedJobs)) wrong.union(Set("cancelled")) else wrong,
        revokedJobs' = revokedJobs,
      }
    },
  }

  // The worker's own thread.
  action worker(w, phase, after) = all {
    w.in(threads.keys()), threads.get(w).phase == phase,
    threads' = threads.set(w, after), pool' = pool, pumpDue' = pumpDue, quiet,
  }
  action admit(w) = all { w.in(threads.keys()), not(threads.get(w).stop),
    worker(w, 1, { ...threads.get(w), phase: 2 }) }
  action finished(w) = {
    val t = threads.get(w)
    val holds = if (t.mode == "forget") 0
      else if (t.mode == "prepare") (if (t.job.in(pool.jobs.keys())) pool.jobs.get(t.job).key else 0)
      else t.holds
    all { w.in(threads.keys()), worker(w, 2, { ...t, phase: 3, holds: holds }) }
  }
  // Any fault, also of a preparation, discards the instance and its state.
  action faulted(w) = all { w.in(threads.keys()),
    worker(w, 2, { ...threads.get(w), phase: 3, holds: 0, lost: true }) }
  action postAnswer(w) = all { w.in(threads.keys()), worker(w, 3, { ...threads.get(w), phase: 4 }) }
  // A stopped worker unwinds at its next allocation, or sees the stop before
  // it takes an order. An answer it had posted still arrives.
  action retired(w) = {
    val t = threads.get(w)
    all {
      w.in(threads.keys()), t.stop, not(t.gone),
      threads' = if (t.phase == 4) threads.set(w, { ...t, gone: true }) else threads.mapRemove(w),
      pool' = pool, pumpDue' = pumpDue, quiet,
    }
  }

  val waiting = pool.queue.indices().map(i => pool.queue[i])
  val busy = pool.workers.keys().filter(w => pool.workers.get(w).job != 0)
  val invOneOutcome = answers.keys().forall(j => answers.get(j) <= 1)
  val invNoAnswerAfterCancel = wrong == Set()
  val invSlots = pool.workers.keys().size() <= pool.limit
  val invPlacesAgree = and {
    waiting == pool.jobs.keys().filter(j => isWaiting(pool, j)),
    waiting.size() == pool.queue.length(),
    busy.map(w => pool.workers.get(w).job) == pool.jobs.keys().exclude(waiting),
    busy.forall(w => pool.jobs.get(pool.workers.get(w).job).worker == w),
  }
  // Each worker is in one place, and no two hold one state.
  val invWorkersAgree = {
    val idle = pool.idle.indices().map(i => pool.idle[i])
    val holders = pool.holders.indices().map(i => pool.holders[i])
    and {
      idle.size() == pool.idle.length(), holders.size() == pool.holders.length(),
      idle == pool.workers.keys().filter(w => pool.workers.get(w) == { job: 0, key: 0, forgetting: false }),
      holders == pool.workers.keys().filter(w => pool.workers.get(w).job == 0 and pool.workers.get(w).key != 0),
      pool.workers.keys().forall(w => pool.workers.get(w).key == 0 or holdersOf(pool, pool.workers.get(w).key) == Set(w)),
      pool.workers.keys().forall(w => pool.workers.get(w).forgetting implies pool.workers.get(w).job == 0),
    }
  }
  // What the pool believes a resting worker holds is what it holds.
  val invHeldState = pool.holders.indices().forall(i =>
    threads.get(pool.holders[i]).holds == pool.workers.get(pool.holders[i]).key)
  // Nothing keeps a state whose file the page released but a job for it.
  val invReleasedStateGoes = pool.holders.indices().forall(i => {
    val key = pool.workers.get(pool.holders[i]).key
    key.in(pool.revoked) implies wanted(pool, key)
  })
  val invStoppedWorkerLeftPool = threads.keys().forall(w =>
    threads.get(w).stop iff not(w.in(pool.workers.keys())))
  // After a pump each waiting job waits for a worker that will come free.
  val invNoStarvedQueue = pumpDue or pool.closed or waiting.forall(j => {
    val holders = holdersOf(pool, pool.jobs.get(j).key)
    if (holders != Set()) holders.subseteq(busy)
    else pool.idle.length() == 0 and pool.workers.keys().size() == pool.limit
      and (pool.workers.keys().exists(w => pool.workers.get(w).forgetting) or busy == pool.workers.keys())
  })
  val invNothingAfterTeardown = pool.closed implies
    pool.jobs.keys() == Set() and pool.workers.keys() == Set() and pool.queue == List()
  val invCountersAgree = pool.closed or pool.counts.started == pool.workers.keys().size() + pool.counts.stopped
  val allInvariants = and {
    invOneOutcome, invNoAnswerAfterCancel, invSlots, invPlacesAgree, invWorkersAgree, invHeldState,
    invReleasedStateGoes, invStoppedWorkerLeftPool, invNoStarvedQueue, invNothingAfterTeardown, invCountersAgree,
  }
}

// One pool of a real run. The capture has the main actor's transitions, in
// the order it made them, and a snapshot now and then. A worker's side of a
// job is in the job's own effect_records and service_requests traces.
module worker_pool_rules {
  const LIMIT: int
  import worker_pool_machine as machine
  var native: machine::Pool

  pure def bit(b: bool): int = if (b) 1 else 0
  pure def ordered(ids: Set[int]): List[int] =
    ids.fold(List(), (out, id) => out.select(x => x < id).append(id).concat(out.select(x => x > id)))
  pure def counted(list: List[int]): List[int] = List(list.length()).concat(list)
  pure def encode(p: machine::Pool): List[int] = {
    val c = p.counts
    val start = List(p.limit, c.started, c.answered, c.lost, c.stopped, c.timedOut, c.dropped, p.jobs.keys().size())
    val jobs = ordered(p.jobs.keys()).foldl(start,
      (out, j) => { val job = p.jobs.get(j)
        out.concat(List(j, job.key, bit(job.finish), bit(job.finishing), job.worker)) })
    ordered(p.workers.keys()).foldl(jobs.append(p.workers.keys().size()),
      (out, w) => { val worker = p.workers.get(w)
        out.concat(List(w, worker.job, worker.key, bit(worker.forgetting))) })
      .concat(counted(p.idle)).concat(counted(p.holders)).concat(counted(ordered(p.revoked)))
  }
  pure def decode(data: List[int]): machine::Pool = {
    val jobsEnd = 8 + data[7] * 5
    val workersEnd = jobsEnd + 1 + data[jobsEnd] * 4
    val holdersAt = workersEnd + 1 + data[workersEnd]
    val revokedAt = holdersAt + 1 + data[holdersAt]
    val jobs = 0.range(data[7]).foldl(Map(), (acc, i) => { val p = 8 + i * 5
      acc.put(data[p], { key: data[p + 1], finish: data[p + 2] == 1, finishing: data[p + 3] == 1, worker: data[p + 4] }) })
    { ...machine::fresh(data[0]), jobs: jobs,
      // A job is numbered as it is submitted, so this is their order.
      queue: ordered(jobs.keys().filter(j => jobs.get(j).worker == 0)),
      workers: 0.range(data[jobsEnd]).foldl(Map(), (acc, i) => { val p = jobsEnd + 1 + i * 4
        acc.put(data[p], { job: data[p + 1], key: data[p + 2], forgetting: data[p + 3] == 1 }) }),
      idle: data.slice(workersEnd + 1, holdersAt), holders: data.slice(holdersAt + 1, revokedAt),
      revoked: data.slice(revokedAt + 1, data.length()).foldl(Set(), (s, key) => s.union(Set(key))),
      counts: { started: data[1], answered: data[2], lost: data[3], stopped: data[4],
        timedOut: data[5], dropped: data[6] } }
  }

  action restore(data) = all { data[0] == LIMIT, native' = decode(data), machine::open(LIMIT) }
  def matches(data) = encode(native) == data
  action become(after) = all {
    native' = { ...after, out: Set() }, machine::pool' = machine::pool, machine::threads' = machine::threads,
    machine::pumpDue' = machine::pumpDue, machine::quiet,
  }
  def running(j) = native.jobs.keys().contains(j) and not(machine::isWaiting(native, j))
  def live(j) = native.jobs.keys().contains(j) and not(native.jobs.get(j).finishing)
  action capture_submit(args) = all {
    not(native.jobs.keys().contains(args[0])), become(machine::submitted(native, args[0], args[1], args[2] == 1)),
  }
  action capture_pump(args) = all { args == List(), not(native.closed), become(machine::pumped(native)) }
  action capture_answered(args) = all {
    running(args[0]), native.jobs.get(args[0]).worker == args[1],
    become(machine::replied(native, args[0], args[1], args[2] == 1, args[3] == 1)),
  }
  action capture_forgot(args) = all { native.workers.get(args[0]).forgetting, become(machine::letGo(native, args[0])) }
  action capture_cancel(args) = all { live(args[0]), become(machine::cancelled(native, args[0])) }
  action capture_timedOut(args) = all { live(args[0]), become(machine::expired(native, args[0])) }
  action capture_overran(args) = all {
    running(args[0]), native.jobs.get(args[0]).finishing, become(machine::stop(native, args[0])),
  }
  action capture_release(args) = become(machine::released(native, args[0]))
  action capture_teardown(args) = all { args == List(), not(native.closed), become(machine::tornDown(native)) }
  action checkpoint = all { native.workers.keys().size() <= native.limit, become(native) }
}

module worker_pool {
  import worker_pool_machine.*
  import worker_pool_rules(LIMIT = 2) as recorded

  pure val JOBS = 6
  action init = open(2)
  // Ids are never reused, so the next one is always the next number.
  val nextJob = answers.keys().size() + 1

  // A pump with nothing new to place changes nothing, so leave those out.
  action step = any {
    all { nextJob <= JOBS, nondet key = Set(0, 0, 1, 2).oneOf() nondet finish = Set(true, false).oneOf()
      submit(nextJob, key, finish) },
    all { pumpDue, pump },
    all { pool.jobs.keys() != Set(), nondet j = pool.jobs.keys().oneOf() cancel(j) },
    all { pool.jobs.keys() != Set(), nondet j = pool.jobs.keys().oneOf() timedOut(j) },
    all { pool.jobs.keys() != Set(), nondet j = pool.jobs.keys().oneOf() overran(j) },
    nondet key = Set(1, 2).oneOf() release(key),
    all { nextJob > 3, teardown },
    all { threads.keys() != Set(), nondet w = threads.keys().oneOf() any {
      admit(w), finished(w), faulted(w), postAnswer(w), retired(w), deliver(w) } },
  }

  action answer(w) = finished(w).then(postAnswer(w)).then(deliver(w))
  run runs(w) = admit(w).then(finished(w)).then(postAnswer(w))

  run replyRacesCancelTest = init
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(cancel(1)).then(deliver(1))
    .expect(answers.get(1) == 0 and pool.workers.keys() == Set() and allInvariants)

  run replyRacesTimeoutTest = init
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(timedOut(1)).then(deliver(1))
    .expect(answers.get(1) == 1 and pool.counts.answered == 0 and allInvariants)

  run cancelQueuedNeverStartsTest = init
    .then(submit(1, 0, false)).then(cancel(1)).then(pump)
    .expect(pool.counts.started == 0 and threads == Map() and allInvariants)

  run finishJobCancelledThenOverrunsTest = init
    .then(submit(1, 0, true)).then(pump).then(admit(1)).then(cancel(1))
    .expect(1.in(pool.workers.keys()))
    .then(overran(1)).then(retired(1))
    .expect(pool.workers.keys() == Set() and threads == Map() and answers.get(1) == 0 and allInvariants)

  run preparedJobWaitsForBusyHolderTest = init
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(submit(3, 0, false)).then(pump)
    .expect(pool.queue == List(2) and pool.jobs.get(3).worker == 2)
    .then(runs(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 2 }) and allInvariants)

  run longestIdleHolderIsReplacedTest = init
    .then(submit(1, 1, false)).then(submit(2, 2, false)).then(pump)
    .then(runs(2)).then(deliver(2)).then(runs(1)).then(deliver(1))
    .then(submit(3, 3, false)).then(pump)
    .expect(pool.workers.get(2).key == 3 and pool.workers.get(1).key == 1 and allInvariants)

  run lostWorkerIsReplacedTest = init
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(pump)
    .then(admit(1)).then(faulted(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "prepare", worker: 1, job: 2 }) and pool.counts.lost == 1 and allInvariants)

  run stopBeforeStartThenReuseTest = init
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(submit(3, 0, false)).then(pump)
    .then(cancel(1)).then(retired(1)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.workers.keys() == Set(2, 3) and allInvariants)

  run releasedFileLetsStateGoTest = init
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(pump).then(release(1))
    .then(runs(1)).then(deliver(1)).then(pump).expect(pool.jobs.get(2).worker == 1)
    .then(runs(1)).then(deliver(1))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)
    .then(submit(3, 0, false)).then(submit(4, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 2 and pool.queue == List(4) and allInvariants)
    .then(runs(1)).then(deliver(1)).then(pump).expect(pool.jobs.get(4).worker == 1 and allInvariants)

  run releasedStateGoesWithItsLastJobTest = init
    .then(submit(1, 1, false)).then(pump).then(runs(1)).then(deliver(1))
    .then(submit(2, 1, false)).then(release(1)).expect(pool.holders == List(1))
    .then(cancel(2))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)

  run captureTest = recorded::restore(List(2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    .then(recorded::capture_submit(List(7, 1, 0))).then(recorded::capture_submit(List(9, 1, 1)))
    .then(recorded::capture_pump(List())).then(recorded::capture_release(List(1)))
    .expect(recorded::matches(List(2, 1, 0, 0, 0, 0, 0, 2, 7, 1, 0, 0, 1, 9, 1, 1, 0, 0, 1, 1, 7, 1, 0, 0, 0, 1, 1)))
    .then(recorded::capture_answered(List(7, 1, 1, 0))).then(recorded::capture_pump(List()))
    .then(recorded::capture_cancel(List(9))).then(recorded::capture_answered(List(9, 1, 1, 0)))
    .then(recorded::checkpoint)
    .expect(recorded::matches(List(2, 1, 1, 0, 0, 0, 1, 0, 1, 1, 0, 0, 1, 0, 0, 0)))

  run snapshotRoundTripTest = {
    val data = List(2, 5, 9, 1, 3, 2, 4, 3, 4, 0, 0, 0, 4, 6, 2, 1, 0, 0, 8, 2, 0, 0, 0, 2, 4, 4, 0, 0, 5, 0, 1, 0,
      0, 1, 5, 1, 2)
    recorded::restore(data).expect(recorded::matches(data))
  }
}
