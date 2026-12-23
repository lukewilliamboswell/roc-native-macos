// The worker pool. WorkerSchedule in host/core/WorkerSchedule.swift is the
// part named Pool: it runs on the main actor and returns commands. The rest
// is what it cannot see, a coroutine for each worker and what they posted.
// A worker's step and the main actor's can come in any order.
//
// The coroutines share 2 * limit + 2 executor threads. A job that waits in a
// hosted function is parked: it holds no executor, and its worker leaves its
// place in the pool to another. So does one that has run past its slice: from then
// on it has a thread only while it is among the oldest (worker_turns.qnt).
//
// The limit is state, as it is in Swift. Quint's TypeScript backend mixes up
// two instances of a nested module that differ in a constant, and captures
// checked together can have pools of different sizes.
module worker_pool_machine {
  // A job without a worker is waiting. Key 0 is a job without a preparation.
  // Wait is 0 before its first wait, 1 while parked, 2 while parked in a pool
  // that has no room for one more, 3 once it has waited and runs, and 4 once it has
  // run past its slice.
  type Job = { key: int, finish: bool, finishing: bool, worker: int, wait: int }
  type Worker = { job: int, key: int, forgetting: bool }
  // Mode is "work", "prepare" or "ask" for a job, or "start", "forget", "stop".
  type Command = { mode: str, worker: int, job: int }
  type Counts = { started: int, answered: int, lost: int, stopped: int, timedOut: int, dropped: int, retired: int }
  type Pool = {
    limit: int, cap: int, jobs: int -> Job, queue: List[int], workers: int -> Worker,
    idle: List[int], holders: List[int], revoked: Set[int],
    // Stopped workers whose coroutine has not ended.
    leaving: int,
    counts: Counts, closed: bool, out: Set[Command],
  }

  pure def fresh(limit: int, cap: int): Pool = {
    limit: limit, cap: cap, jobs: Map(), queue: List(), workers: Map(), idle: List(), holders: List(), revoked: Set(),
    counts: { started: 0, answered: 0, lost: 0, stopped: 0, timedOut: 0, dropped: 0, retired: 0 },
    leaving: 0, closed: false, out: Set(),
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

  pure def inWait(p: Pool, wait: int): Set[int] =
    p.jobs.keys().filter(j => p.jobs.get(j).worker != 0 and p.jobs.get(j).wait == wait)
  // The workers and the jobs that count towards the limit.
  pure def active(p: Pool): int = p.workers.keys().size() - inWait(p, 1).size() - inWait(p, 4).size()
  pure def runnable(p: Pool): int = p.jobs.keys().size() - p.queue.length() - inWait(p, 1).size()
  // Above the limit a job starts only when each one before it has had its first
  // slice, has waited or is over. So short jobs start nothing extra, and a waiting
  // job is held up neither by long ones nor by those that wake again and again.
  // Jobs in their first slice, and workers on their way out, leave an executor free.
  // A job that wakes needs one for a moment, to get into the queue for a thread.
  pure def mayStart(p: Pool): bool = and {
    inWait(p, 0).size() + p.leaving < 2 * p.limit + 1,
    runnable(p) < p.limit or inWait(p, 0) == Set(),
  }
  // Above the limit, a worker without a job goes, unless one waits for its
  // state.
  pure def trimmed(p: Pool): Pool = tidy(p.workers.keys().fold(p, (q, _) => {
    val victim = if (active(q) <= q.limit) 0
      else if (q.idle.length() > 0) q.idle[q.idle.length() - 1]
      else if (q.holders.length() > 0 and not(wanted(q, q.workers.get(q.holders[0]).key))) q.holders[0]
      else 0
    if (victim == 0) q
    else emit({ ...q, workers: q.workers.mapRemove(victim), idle: without(q.idle, victim),
      holders: without(q.holders, victim), leaving: q.leaving + 1,
      counts: { ...q.counts, retired: q.counts.retired + 1 } }, "stop", victim, 0)
  }))

  pure def give(p: Pool, w: int, j: int, mode: str): Pool = {
    val before = p.workers.get(w)
    val key = if (mode == "prepare") p.jobs.get(j).key else before.key
    emit({
      ...p, jobs: p.jobs.setBy(j, job => { ...job, worker: w }), queue: without(p.queue, j),
      workers: p.workers.set(w, { ...before, job: j, key: key }),
      idle: without(p.idle, w), holders: without(p.holders, w),
    }, mode, w, j)
  }

  // Whether it matters to the pool that a job begins or ends a wait. A place
  // can come free for a job in the queue, and a woken job can take the pool
  // above its limit while a worker has nothing to do.
  pure def heeds(p: Pool): bool = or {
    p.queue.length() > 0,
    p.workers.keys().size() > p.limit and p.workers.keys().exists(w => p.workers.get(w).job == 0),
  }

  // First each job whose state an idle worker holds, in order.
  pure def askAll(p: Pool): Pool = p.queue.foldl(p, (q, j) => {
    val able = holdersOf(q, q.jobs.get(j).key).filter(w => q.workers.get(w).job == 0 and mayStart(q))
    able.fold(q, (r, w) => give(r, w, j, "ask"))
  })
  // Then the oldest job whose state no worker holds, on a free worker.
  pure def placeNext(p: Pool): Pool = {
    val ready = p.queue.select(j => holdersOf(p, p.jobs.get(j).key) == Set())
    if (ready.length() == 0 or not(mayStart(p))) p
    else {
      val j = ready[0]
      val mode = if (p.jobs.get(j).key == 0) "work" else "prepare"
      if (p.idle.length() > 0) give(p, p.idle[p.idle.length() - 1], j, mode)
      else if (active(p) >= p.limit and p.workers.keys().exists(w => p.workers.get(w).forgetting)) p
      else if (active(p) >= p.limit and p.holders.length() > 0) give(p, p.holders[0], j, mode)
      else {
        val w = p.counts.started + 1
        val more = { ...p, counts: { ...p.counts, started: w },
          workers: p.workers.put(w, { job: 0, key: 0, forgetting: false }) }
        give(emit(more, "start", w, 0), w, j, mode)
      }
    }
  }
  pure def pumped(p: Pool): Pool = trimmed(p.queue.foldl(askAll(p), (q, _) => placeNext(q)))

  pure def submitted(p: Pool, j: int, key: int, finish: bool): Pool = {
    ...p, jobs: p.jobs.put(j, { key: key, finish: finish, finishing: false, worker: 0, wait: 0 }),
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
    trimmed(if (key == 0) { ...done, idle: done.idle.append(w) }
      else if (key.in(done.revoked) and not(wanted(done, key))) evict(done, w)
      else { ...done, holders: done.holders.append(w) })
  }
  pure def letGo(p: Pool, w: int): Pool = trimmed({
    ...p, idle: p.idle.append(w), workers: p.workers.setBy(w, worker => { ...worker, forgetting: false })
  })

  pure def parkedJob(p: Pool, j: int): Pool = {
    val wait = if (inWait(p, 1).size() < p.cap) 1 else 2
    { ...p, jobs: p.jobs.setBy(j, job => { ...job, wait: wait }) }
  }
  pure def resumedJob(p: Pool, j: int): Pool =
    trimmed({ ...p, jobs: p.jobs.setBy(j, job => { ...job, wait: 3 }) })
  // It keeps its instance and its worker, and leaves its place.
  pure def pastJob(p: Pool, j: int): Pool = { ...p, jobs: p.jobs.setBy(j, job => { ...job, wait: 4 }) }
  // A stopped worker's coroutine ended.
  pure def leftPool(p: Pool): Pool = if (p.closed) p else { ...p, leaving: p.leaving - 1 }

  // An idle worker lets a released state go once no job waits for it.
  pure def settled(p: Pool, key: int): Pool = {
    val idle = holdersOf(p, key).filter(w => p.workers.get(w).job == 0)
    if (key.in(p.revoked) and not(wanted(p, key))) idle.fold(p, evict) else p
  }
  pure def dequeue(p: Pool, j: int): Pool =
    trimmed(settled({ ...p, jobs: p.jobs.mapRemove(j), queue: without(p.queue, j) }, p.jobs.get(j).key))
  pure def stop(p: Pool, j: int): Pool = {
    val w = p.jobs.get(j).worker
    tidy(emit({ ...p, jobs: p.jobs.mapRemove(j), workers: p.workers.mapRemove(w),
      leaving: p.leaving + 1, counts: { ...p.counts, stopped: p.counts.stopped + 1 } }, "stop", w, j))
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
    trimmed(settled({ ...p, revoked: p.revoked.union(Set(key)) }, key))
  pure def tornDown(p: Pool): Pool = {
    ...fresh(p.limit, p.cap), counts: p.counts, closed: true,
    out: p.workers.keys().map(w => { mode: "stop", worker: w, job: p.workers.get(w).job }),
  }

  // A worker's thread: idle (0), with an order it has not taken (1), running
  // it (2), done with it (3), or with its answer posted (4).
  // It is asleep while a hosted function waits. Mail is what it posted about
  // its waits, before any answer, and gone says that its coroutine ended.
  type Thread = { phase: int, mode: str, job: int, holds: int, lost: bool, stop: bool, gone: bool,
    asleep: bool, past: bool, mail: List[str] }

  var pool: Pool
  var threads: int -> Thread
  // What became of each job, for the invariants: how often the engine was
  // answered, and which jobs the page had already cancelled or timed out.
  var answers: int -> int
  var revokedJobs: Set[int]
  var wrong: Set[str]
  // A transition that can make a job placeable, with no pump since.
  var pumpDue: bool
  // The pool asks to be told of waits only while it heeds them, so a job that
  // reads a file a piece at a time does not wake the main thread for each.
  // Told says that a message is on its way, which reads the mail and pumps.
  var listens: bool
  var told: bool

  action open(limit, cap) = all {
    pool' = fresh(limit, cap), threads' = Map(), answers' = Map(), revokedJobs' = Set(), wrong' = Set(), pumpDue' = false,
    listens' = true, told' = false,
  }

  // The host carries the commands out before anything else happens.
  pure def carryOut(ts: int -> Thread, out: Set[Command]): int -> Thread = {
    val started = out.filter(c => c.mode == "start").fold(ts, (acc, c) => acc.put(c.worker,
      { phase: 0, mode: "", job: 0, holds: 0, lost: false, stop: false, gone: false,
        asleep: false, past: false, mail: List() }))
    out.filter(c => c.mode != "start").fold(started, (acc, c) => {
      val t = acc.get(c.worker)
      acc.set(c.worker, if (c.mode == "stop") { ...t, stop: true }
        else { ...t, phase: 1, mode: c.mode, job: c.job, past: false })
    })
  }
  action main(after, due) = all {
    pool' = after, pumpDue' = due, threads' = carryOut(threads, after.out),
    listens' = if (due) listens else heeds(after), told' = (due and told),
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
  // It reads all mail first, whoever asked for the pump.
  action pump = all { not(pool.closed), threads.keys().forall(w => threads.get(w).mail == List()), main(pumped(current), false), quiet }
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
    w.in(threads.keys()), threads.get(w).phase == 4, threads.get(w).mail == List(),
    {
      val t = threads.get(w)
      val inPool = w.in(pool.workers.keys())
      val after = if (not(inPool)) current
        else if (t.mode == "forget") letGo(current, w)
        else replied(current, t.job, w, t.holds != 0, t.lost)
      val sent = inPool and t.mode != "forget" and not(pool.jobs.get(t.job).finishing)
      val rested = threads.set(w, { ...t, phase: 0, mode: "", job: 0, lost: false })
      all {
        pool' = after, pumpDue' = (pumpDue or inPool), threads' = carryOut(rested, after.out),
        answers' = if (sent) answers.setBy(t.job, n => n + 1) else answers,
        wrong' = if (sent and t.job.in(revokedJobs)) wrong.union(Set("cancelled")) else wrong,
        revokedJobs' = revokedJobs, listens' = listens, told' = told,
      }
    },
  }

  // It takes what a worker posted about a wait. A stopped worker's is stale.
  action deliverWait(w) = all {
    w.in(threads.keys()), threads.get(w).mail != List(),
    {
      val t = threads.get(w)
      val after = if (not(w.in(pool.workers.keys()))) current
        else if (t.mail[0] == "parked") parkedJob(current, t.job)
        else if (t.mail[0] == "past") pastJob(current, t.job)
        else resumedJob(current, t.job)
      all {
        pool' = after, pumpDue' = true, listens' = true, told' = told, quiet,
        threads' = carryOut(threads.set(w, { ...t, mail: t.mail.slice(1, t.mail.length()) }), after.out),
      }
    },
  }
  action left(w) = all {
    w.in(threads.keys()), threads.get(w).gone, threads.get(w).phase != 4, threads.get(w).mail == List(),
    pool' = leftPool(current), pumpDue' = true, threads' = threads.mapRemove(w), listens' = listens, told' = told, quiet,
  }

  // The worker's own coroutine.
  action worker(w, phase, after) = all {
    w.in(threads.keys()), threads.get(w).phase == phase,
    threads' = threads.set(w, after), pool' = pool, pumpDue' = pumpDue, quiet,
    listens' = listens, told' = (told or (listens and after.mail.length() > threads.get(w).mail.length())),
  }
  action admit(w) = all { w.in(threads.keys()), not(threads.get(w).stop),
    worker(w, 1, { ...threads.get(w), phase: 2 }) }
  // The state that the worker has once this order's own work is done.
  def kept(t) = if (t.mode == "forget") 0
    else if (t.mode == "prepare") (if (t.job.in(pool.jobs.keys())) pool.jobs.get(t.job).key else 0)
    else t.holds
  action finished(w) = {
    val t = threads.get(w)
    all { w.in(threads.keys()), not(t.asleep), worker(w, 2, { ...t, phase: 3, holds: kept(t) }) }
  }
  action park(w) = all { w.in(threads.keys()), threads.get(w).mode != "forget", not(threads.get(w).asleep),
    not(threads.get(w).stop),
    worker(w, 2, { ...threads.get(w), asleep: true, mail: threads.get(w).mail.append("parked") }) }
  // The event, the deadline or a stop ended the wait.
  action wake(w) = all { w.in(threads.keys()), threads.get(w).asleep,
    worker(w, 2, { ...threads.get(w), asleep: false, past: false, mail: threads.get(w).mail.append("resumed") }) }
  // The timer thread says so, once for each time that the job started or woke.
  action pass(w) = all { w.in(threads.keys()), threads.get(w).mode != "forget", not(threads.get(w).asleep), not(threads.get(w).past),
    not(threads.get(w).stop),
    worker(w, 2, { ...threads.get(w), past: true, mail: threads.get(w).mail.append("past") }) }
  // Any fault, also of a preparation, discards the instance and its state.
  action faulted(w) = all { w.in(threads.keys()), not(threads.get(w).asleep),
    worker(w, 2, { ...threads.get(w), phase: 3, holds: 0, lost: true }) }
  // The job's limit has no room for its input and the state, so it never
  // starts, and the worker keeps the state for others. That can be one it has
  // just made for this job.
  action refused(w) = {
    val t = threads.get(w)
    all { w.in(threads.keys()), t.mode != "forget", not(t.asleep),
      worker(w, 2, { ...t, phase: 3, holds: kept(t), lost: true }) }
  }
  action postAnswer(w) = all { w.in(threads.keys()), worker(w, 3, { ...threads.get(w), phase: 4 }) }
  // A stop unwinds the worker wherever it is, or the worker sees it before it
  // takes an order. What it had posted still arrives.
  action retired(w) = {
    val t = threads.get(w)
    all {
      w.in(threads.keys()), t.stop, not(t.gone), not(t.asleep),
      threads' = threads.set(w, { ...t, gone: true }),
      pool' = pool, pumpDue' = pumpDue, listens' = listens, told' = told, quiet,
    }
  }

  val waiting = pool.queue.indices().map(i => pool.queue[i])
  val busy = pool.workers.keys().filter(w => pool.workers.get(w).job != 0)
  val invOneOutcome = answers.keys().forall(j => answers.get(j) <= 1)
  val invNoAnswerAfterCancel = wrong == Set()
  // A job past its slice holds nothing up: it counts for no place, is not at rest
  // and keeps its worker. Only woken jobs take the pool above its limit, and it shrinks as soon as
  // a worker has nothing to do.
  val invSlots = and {
    active(pool) <= pool.limit or (pool.idle == List() and
      (pool.holders == List() or wanted(pool, pool.workers.get(pool.holders[0]).key))),
    inWait(pool, 1).size() <= pool.cap,
  }
  // An executor is free for jobs that wake, however long the others compute.
  val invRoomForWoken = inWait(pool, 0).size() <= pool.limit
  // A job that gave way keeps its worker, and with it the instance.
  val invPlaceKept = inWait(pool, 4).forall(j => pool.workers.keys().contains(pool.jobs.get(j).worker)
    and pool.workers.get(pool.jobs.get(j).worker).job == j)
  val invLeavingAgrees = pool.closed or pool.leaving == threads.keys().exclude(pool.workers.keys()).size()
  // Once the pool has read what a worker posted, it knows whether it waits.
  val invWaitsAgree = busy.forall(w => or {
    threads.get(w).mail != List(), threads.get(w).phase == 4,
    and {
      threads.get(w).asleep iff pool.jobs.get(pool.workers.get(w).job).wait.in(Set(1, 2)),
      not(threads.get(w).asleep) and threads.get(w).past iff pool.jobs.get(pool.workers.get(w).job).wait == 4,
    },
  })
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
    not(mayStart(pool)) or (if (holders != Set()) holders.subseteq(busy)
      else pool.idle.length() == 0 and pool.workers.keys().exists(w => pool.workers.get(w).forgetting))
  })
  // Whatever runs, a job without a state to wait for waits only for a first slice, for
  // stopped workers, or for one that lets a state go. Each of these ends soon.
  val invWaitsForAFirstSlice = pumpDue or pool.closed or waiting.forall(j => or {
    holdersOf(pool, pool.jobs.get(j).key) != Set(), inWait(pool, 0) != Set(), pool.leaving >= 2 * pool.limit + 1,
    pool.workers.keys().exists(w => pool.workers.get(w).forgetting),
  })
  // A wait that matters is never left unread.
  val invWaitsAreHeard = pumpDue or pool.closed or told or not(heeds(pool))
    or threads.keys().forall(w => threads.get(w).mail == List())
  val invNothingAfterTeardown = pool.closed implies
    pool.jobs.keys() == Set() and pool.workers.keys() == Set() and pool.queue == List()
  val invCountersAgree = pool.closed or pool.counts.started == pool.workers.keys().size() + pool.counts.stopped + pool.counts.retired
  val allInvariants = and {
    invOneOutcome, invNoAnswerAfterCancel, invSlots, invRoomForWoken, invPlaceKept, invLeavingAgrees, invWaitsAgree, invPlacesAgree, invWorkersAgree, invHeldState,
    invReleasedStateGoes, invStoppedWorkerLeftPool, invNoStarvedQueue, invWaitsForAFirstSlice, invWaitsAreHeard, invNothingAfterTeardown, invCountersAgree,
  }
}

// One pool of a real run. The capture has the main actor's transitions, in
// the order it made them, and a snapshot now and then. A worker's side of a
// job is in the job's own effect_records and service_requests traces.
module worker_pool_rules {
  const LIMIT: int
  // WorkerSchedule.waitingCap
  pure val WAITING = 10000
  import worker_pool_machine as machine
  var native: machine::Pool

  pure def bit(b: bool): int = if (b) 1 else 0
  pure def ordered(ids: Set[int]): List[int] =
    ids.fold(List(), (out, id) => out.select(x => x < id).append(id).concat(out.select(x => x > id)))
  pure def counted(list: List[int]): List[int] = List(list.length()).concat(list)
  pure def encode(p: machine::Pool): List[int] = {
    val c = p.counts
    val start = List(p.limit, c.started, c.answered, c.lost, c.stopped, c.timedOut, c.dropped, c.retired,
      p.leaving, p.jobs.keys().size())
    val jobs = ordered(p.jobs.keys()).foldl(start,
      (out, j) => { val job = p.jobs.get(j)
        out.concat(List(j, job.key, bit(job.finish), bit(job.finishing), job.worker, job.wait)) })
    ordered(p.workers.keys()).foldl(jobs.append(p.workers.keys().size()),
      (out, w) => { val worker = p.workers.get(w)
        out.concat(List(w, worker.job, worker.key, bit(worker.forgetting))) })
      .concat(counted(p.idle)).concat(counted(p.holders)).concat(counted(ordered(p.revoked)))
  }
  pure def decode(data: List[int]): machine::Pool = {
    val jobsEnd = 10 + data[9] * 6
    val workersEnd = jobsEnd + 1 + data[jobsEnd] * 4
    val holdersAt = workersEnd + 1 + data[workersEnd]
    val revokedAt = holdersAt + 1 + data[holdersAt]
    val jobs = 0.range(data[9]).foldl(Map(), (acc, i) => { val p = 10 + i * 6
      acc.put(data[p], { key: data[p + 1], finish: data[p + 2] == 1, finishing: data[p + 3] == 1, worker: data[p + 4],
        wait: data[p + 5] }) })
    { ...machine::fresh(data[0], WAITING), jobs: jobs, leaving: data[8],
      // A job is numbered as it is submitted, so this is their order.
      queue: ordered(jobs.keys().filter(j => jobs.get(j).worker == 0)),
      workers: 0.range(data[jobsEnd]).foldl(Map(), (acc, i) => { val p = jobsEnd + 1 + i * 4
        acc.put(data[p], { job: data[p + 1], key: data[p + 2], forgetting: data[p + 3] == 1 }) }),
      idle: data.slice(workersEnd + 1, holdersAt), holders: data.slice(holdersAt + 1, revokedAt),
      revoked: data.slice(revokedAt + 1, data.length()).foldl(Set(), (s, key) => s.union(Set(key))),
      counts: { started: data[1], answered: data[2], lost: data[3], stopped: data[4],
        timedOut: data[5], dropped: data[6], retired: data[7] } }
  }

  action restore(data) = all { data[0] == LIMIT, native' = decode(data), machine::open(LIMIT, WAITING) }
  def matches(data) = encode(native) == data
  action become(after) = all {
    native' = { ...after, out: Set() }, machine::pool' = machine::pool, machine::threads' = machine::threads,
    machine::pumpDue' = machine::pumpDue, machine::listens' = machine::listens, machine::told' = machine::told, machine::quiet,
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
  action capture_parked(args) = all { running(args[0]), not(native.jobs.get(args[0]).wait.in(Set(1, 2))),
    become(machine::parkedJob(native, args[0])) }
  action capture_resumed(args) = all { running(args[0]), native.jobs.get(args[0]).wait.in(Set(1, 2)),
    become(machine::resumedJob(native, args[0])) }
  action capture_past(args) = all { running(args[0]), native.jobs.get(args[0]).wait.in(Set(0, 3)),
    become(machine::pastJob(native, args[0])) }
  action capture_left(args) = all { args == List(), native.leaving > 0, become(machine::leftPool(native)) }
  action capture_release(args) = become(machine::released(native, args[0]))
  action capture_teardown(args) = all { args == List(), not(native.closed), become(machine::tornDown(native)) }
  action checkpoint = all { machine::inWait(native, 1).size() <= native.cap, become(native) }
}

module worker_pool {
  import worker_pool_machine.*
  import worker_pool_rules(LIMIT = 2) as recorded

  pure val JOBS = 6
  // One job can wait uncounted, so the pool is often full of waiting jobs. A
  // pool of one worker reaches the rarer states in fewer steps.
  action init = { nondet limit = Set(1, 2).oneOf() open(limit, 1) }
  action two = open(2, 1)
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
      admit(w), finished(w), faulted(w), refused(w), postAnswer(w), retired(w), deliver(w),
      all { threads.get(w).mail.length() < 4, any { park(w), pass(w) } }, wake(w), deliverWait(w), left(w) } },
  }

  action answer(w) = finished(w).then(postAnswer(w)).then(deliver(w))
  run runs(w) = admit(w).then(finished(w)).then(postAnswer(w))

  run replyRacesCancelTest = two
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(cancel(1)).then(deliver(1))
    .expect(answers.get(1) == 0 and pool.workers.keys() == Set() and allInvariants)

  run replyRacesTimeoutTest = two
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(finished(1)).then(postAnswer(1))
    .then(timedOut(1)).then(deliver(1))
    .expect(answers.get(1) == 1 and pool.counts.answered == 0 and allInvariants)

  run cancelQueuedNeverStartsTest = two
    .then(submit(1, 0, false)).then(cancel(1)).then(pump)
    .expect(pool.counts.started == 0 and threads == Map() and allInvariants)

  run finishJobCancelledThenOverrunsTest = two
    .then(submit(1, 0, true)).then(pump).then(admit(1)).then(cancel(1))
    .expect(1.in(pool.workers.keys()))
    .then(overran(1)).then(retired(1)).then(left(1))
    .expect(pool.workers.keys() == Set() and threads == Map() and answers.get(1) == 0 and allInvariants)

  run preparedJobWaitsForBusyHolderTest = two
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(submit(3, 0, false)).then(pump)
    .expect(pool.queue == List(2) and pool.jobs.get(3).worker == 2)
    .then(runs(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 2 }) and allInvariants)

  run longestIdleHolderIsReplacedTest = two
    .then(submit(1, 1, false)).then(submit(2, 2, false)).then(pump)
    .then(runs(2)).then(deliver(2)).then(runs(1)).then(deliver(1))
    .then(submit(3, 3, false)).then(pump)
    .expect(pool.workers.get(2).key == 3 and pool.workers.get(1).key == 1 and allInvariants)

  run lostWorkerIsReplacedTest = two
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(pump)
    .then(admit(1)).then(faulted(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "prepare", worker: 1, job: 2 }) and pool.counts.lost == 1 and allInvariants)

  run refusedJobLeavesStateTest = two
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(submit(3, 1, false)).then(pump)
    .then(runs(1)).then(deliver(1)).then(pump)
    .then(admit(1)).then(refused(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 3 }) and pool.counts.lost == 1 and allInvariants)

  run refusedJobLeavesItsNewStateTest = two
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(pump)
    .then(admit(1)).then(refused(1)).then(postAnswer(1)).then(deliver(1)).then(pump)
    .expect(pool.out == Set({ mode: "ask", worker: 1, job: 2 }) and pool.counts.lost == 1 and allInvariants)

  run stopBeforeStartThenReuseTest = two
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(submit(3, 0, false)).then(pump)
    .then(cancel(1)).then(retired(1)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.workers.keys() == Set(2, 3) and allInvariants)

  run releasedFileLetsStateGoTest = two
    .then(submit(1, 1, false)).then(submit(2, 1, false)).then(pump).then(release(1))
    .then(runs(1)).then(deliver(1)).then(pump).expect(pool.jobs.get(2).worker == 1)
    .then(runs(1)).then(deliver(1))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)
    .then(submit(3, 0, false)).then(submit(4, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 2 and pool.queue == List(4) and allInvariants)
    .then(runs(1)).then(deliver(1)).then(pump).expect(pool.jobs.get(4).worker == 1 and allInvariants)

  run releasedStateGoesWithItsLastJobTest = two
    .then(submit(1, 1, false)).then(pump).then(runs(1)).then(deliver(1))
    .then(submit(2, 1, false)).then(release(1)).expect(pool.holders == List(1))
    .then(cancel(2))
    .expect(pool.workers.get(1).forgetting and pool.revoked == Set() and allInvariants)

  action naps(w) = admit(w).then(park(w)).then(deliverWait(w))
  action wakes(w) = wake(w).then(deliverWait(w))

  run queuedJobHearsOfAWaitTest = open(1, 1)
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(pump).then(admit(1)).then(park(1))
    .expect(told and allInvariants)

  // Nobody was queued when the first job began to wait, so nobody was told.
  run laterJobFindsAnUnheardWaitTest = open(1, 1)
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(park(1)).expect(not(told) and allInvariants)
    .then(submit(2, 0, false)).then(deliverWait(1)).then(pump)
    .expect(pool.jobs.get(2).worker == 2 and allInvariants)

  run queuedJobStartsWhileOtherSleepsTest = open(1, 1)
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(pump).expect(pool.queue == List(2))
    .then(naps(1)).then(pump).expect(pool.jobs.get(2).worker == 2 and allInvariants)
    .then(wakes(1)).expect(active(pool) == 2)
    .then(finished(1)).then(postAnswer(1)).then(deliver(1))
    .expect(pool.workers.keys() == Set(2) and pool.counts.retired == 1 and allInvariants)
    .then(retired(1)).then(left(1)).expect(pool.leaving == 0 and allInvariants)

  run idleWorkerLeavesForWokenJobTest = open(1, 1)
    .then(submit(1, 0, false)).then(pump).then(naps(1)).then(submit(2, 0, false)).then(pump)
    .then(runs(2)).then(deliver(2)).expect(pool.idle == List(2) and active(pool) == 1)
    .then(wakes(1)).expect(pool.workers.keys() == Set(1) and pool.counts.retired == 1 and allInvariants)

  run parkedJobStoppedTest = open(1, 1)
    .then(submit(1, 0, false)).then(pump).then(naps(1)).then(cancel(1))
    .expect(pool.workers == Map() and pool.leaving == 1)
    .then(wake(1)).then(retired(1)).then(deliverWait(1)).then(left(1))
    .expect(threads == Map() and pool.leaving == 0 and answers.get(1) == 0 and allInvariants)

  run capFullKeepsCountingTest = two
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(submit(3, 0, false)).then(submit(4, 0, false))
    .then(pump).then(naps(1)).then(naps(2)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)

  action turns(w) = pass(w).then(deliverWait(w))

  // One job more starts for each that is past its slice, and only then.
  run longJobsHoldNothingUpTest = two
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(submit(3, 0, false)).then(submit(4, 0, false))
    .then(pump).then(admit(1)).then(admit(2)).then(turns(1)).then(pump).expect(pool.queue == List(3, 4) and allInvariants)
    .then(turns(2)).then(pump).expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)
    .then(runs(3)).then(deliver(3)).expect(pool.idle == List(3) and allInvariants)
    .then(pump).expect(pool.jobs.get(4).worker == 3 and pool.counts.started == 3 and allInvariants)

  run shortJobsStartNothingExtraTest = two
    .then(submit(1, 0, false)).then(submit(2, 0, false)).then(submit(3, 0, false)).then(submit(4, 0, false))
    .then(pump).then(runs(1)).then(deliver(1)).then(pump).then(runs(2)).then(deliver(2)).then(pump)
    .expect(pool.queue == List() and pool.counts.started == 2 and allInvariants)

  // Two jobs wake again and again. Neither keeps the third from its start.
  run wokenJobsHoldNothingUpTest = open(1, 3)
    .then(submit(1, 0, false)).then(pump).then(naps(1)).then(submit(2, 0, false)).then(pump).then(naps(2))
    .then(wakes(1)).then(wakes(2)).then(submit(3, 0, false)).then(submit(4, 0, false)).then(pump)
    .expect(pool.jobs.get(3).worker == 3 and pool.queue == List(4) and allInvariants)

  run cancelledPastItsSliceTest = open(1, 1)
    .then(submit(1, 0, false)).then(pump).then(admit(1)).then(turns(1)).then(cancel(1))
    .expect(pool.workers == Map() and pool.leaving == 1 and allInvariants)

  run computingJobsLeaveRoomForWokenTest = open(1, 9)
    .then(submit(1, 0, false)).then(pump).then(cancel(1))
    .then(submit(2, 0, false)).then(pump).then(cancel(2))
    .then(submit(3, 0, false)).then(pump).then(cancel(3)).then(submit(4, 0, false)).then(pump)
    .expect(pool.leaving == 3 and pool.queue == List(4) and allInvariants)
    .then(retired(1)).then(left(1)).then(pump).expect(pool.jobs.get(4).worker == 4 and allInvariants)

  run captureTest = recorded::restore(List(2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    .then(recorded::capture_submit(List(7, 1, 0))).then(recorded::capture_submit(List(9, 1, 1)))
    .then(recorded::capture_pump(List())).then(recorded::capture_release(List(1)))
    .expect(recorded::matches(List(2, 1, 0, 0, 0, 0, 0, 0, 0, 2, 7, 1, 0, 0, 1, 0, 9, 1, 1, 0, 0, 0, 1, 1, 7, 1, 0, 0,
      0, 1, 1)))
    .then(recorded::capture_answered(List(7, 1, 1, 0))).then(recorded::capture_pump(List()))
    .then(recorded::capture_cancel(List(9))).then(recorded::capture_answered(List(9, 1, 1, 0)))
    .then(recorded::checkpoint)
    .expect(recorded::matches(List(2, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 0, 1, 0, 0, 0)))

  run snapshotRoundTripTest = {
    val data = List(2, 8, 9, 1, 3, 2, 4, 3, 1, 3, 4, 0, 0, 0, 4, 1, 6, 2, 1, 0, 0, 0, 8, 2, 0, 0, 0, 0,
      2, 4, 4, 0, 0, 5, 0, 1, 0, 0, 1, 5, 1, 2)
    recorded::restore(data).expect(recorded::matches(data))
  }
}
