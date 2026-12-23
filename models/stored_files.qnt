// StoreOrder in host/effects/StoreOrder.swift, and what a disk keeps of the
// operations that StoredFiles runs with it: one key, whose stores, removals
// and reads are numbered in the order they were asked for. 0 is the file that
// is already there. The number of a removal stands for having no file.
// The disk may keep a rename early, and must only after a flush.
module stored_files {
  type Kind = Store | Remove | Read
  type Operation = { id: int, kind: Kind, ready: bool }
  // What StoreOrder keeps, and the operations that ended.
  type Line = { operations: List[Operation], placing: int, over: Set[int] }
  type Disk = {
    asked: int, changes: Set[int],
    // The version the name has now, and those it can have after a crash.
    name: int, onDisk: Set[int],
    // Versions whose bytes are all on the disk, and those that had the name.
    whole: Set[int], placed: Set[int],
    // The rename or the removal is done, and the folder is not flushed yet.
    moved: bool,
    // Those that took the name, and whose folder could not be flushed.
    unsure: Set[int],
    answered: Set[int], failed: Set[int], cancelled: Set[int],
    // What each read found.
    found: int -> int,
    quitting: bool, exited: bool, crashed: bool
  }
  var line: Line
  var disk: Disk

  val running = not(disk.exited) and not(disk.crashed)
  def waits(id) = line.operations.indices().exists(i => line.operations[i].id == id)
  def operation(id) = line.operations.select(o => o.id == id)[0]
  def without(id) = line.operations.select(o => o.id != id)
  // A read goes when no older store or removal is left. A change goes when it
  // is ready, whatever the older ones do.
  def canGo(i) = if (line.operations[i].kind == Read)
      0.to(i - 1).forall(j => line.operations[j].kind == Read)
    else line.operations[i].ready
  val going = line.operations.indices().filter(i => canGo(i))
  val first = going.fold(line.operations.length(), (least, i) => if (i < least) i else least)

  action init = all {
    line' = { operations: [], placing: 0, over: Set() },
    disk' = {
      asked: 0, changes: Set(), name: 0, onDisk: Set(0), whole: Set(0), placed: Set(0), moved: false,
      unsure: Set(), answered: Set(), failed: Set(), cancelled: Set(), found: Map(),
      quitting: false, exited: false, crashed: false
    },
  }

  // Quitting refuses it.
  action ask(kind) = all {
    running, not(disk.quitting), disk.asked < 5,
    val id = disk.asked + 1
    all {
      line' = { ...line, operations: line.operations.append({ id: id, kind: kind, ready: kind != Store }) },
      disk' = { ...disk, asked: id,
        changes: if (kind == Read) disk.changes else disk.changes.union(Set(id)),
        whole: if (kind == Remove) disk.whole.union(Set(id)) else disk.whole },
    }
  }

  // Whoever asked has gone. The operation goes on.
  action cancel(id) = all {
    running, waits(id),
    line' = line,
    disk' = { ...disk, cancelled: disk.cancelled.union(Set(id)) },
  }

  // A store that never comes here stands for a source that is gone.
  action written(id) = all {
    running, id.in(disk.changes), not(id.in(disk.whole)), not(id.in(disk.failed)),
    // A newer operation may have ended it. Then its copy is thrown away.
    line' = { ...line, operations: line.operations.foldl([], (kept, o) =>
      kept.append(if (o.id == id) { ...o, ready: true } else o)) },
    disk' = { ...disk, whole: disk.whole.union(Set(id)) },
  }

  // The disk is full, or the source changed.
  action failWrite(id) = all {
    running, waits(id), operation(id).kind == Store, not(operation(id).ready),
    line' = { ...line, operations: without(id), over: line.over.union(Set(id)) },
    disk' = { ...disk, failed: disk.failed.union(Set(id)) },
  }

  action begin = all {
    running, line.placing == 0, first < line.operations.length(),
    line' = { ...line, placing: line.operations[first].id },
    disk' = disk,
  }

  action read = all {
    running, line.placing != 0, operation(line.placing).kind == Read,
    line' = { operations: without(line.placing), placing: 0, over: line.over.union(Set(line.placing)) },
    disk' = { ...disk, found: disk.found.put(line.placing, disk.name) },
  }

  action failMove = all {
    running, line.placing != 0, operation(line.placing).kind != Read, not(disk.moved),
    line' = { operations: without(line.placing), placing: 0, over: line.over.union(Set(line.placing)) },
    disk' = { ...disk, failed: disk.failed.union(Set(line.placing)) },
  }

  // The rename, or the removal.
  action move = all {
    running, line.placing != 0, operation(line.placing).kind != Read, not(disk.moved),
    line' = line,
    disk' = { ...disk, moved: true, name: line.placing, onDisk: disk.onDisk.union(Set(line.placing)),
      placed: disk.placed.union(Set(line.placing)) },
  }

  // The folder is flushed, or that failed. The new file has the name in both
  // cases. Older stores and removals end with it and get the same answer.
  action flushFolder(flushed) = all {
    running, disk.moved,
    val ended = line.operations.foldl(Set(), (ids, o) =>
      if (o.kind != Read and o.id <= line.placing) ids.union(Set(o.id)) else ids)
    all {
      line' = { operations: line.operations.select(o => not(o.id.in(ended))), placing: 0, over: line.over.union(ended) },
      disk' = { ...disk, moved: false,
        onDisk: if (flushed) Set(disk.name) else disk.onDisk,
        answered: if (flushed) disk.answered.union(ended.exclude(disk.cancelled)) else disk.answered,
        unsure: if (flushed) disk.unsure else disk.unsure.union(Set(line.placing)),
        failed: if (flushed) disk.failed else disk.failed.union(ended) },
    }
  }

  action quit = all {
    running, not(disk.quitting), disk.asked >= 2,
    line' = line,
    disk' = { ...disk, quitting: true },
  }

  action exit = all {
    running, disk.quitting, line.operations.length() == 0,
    line' = line,
    disk' = { ...disk, exited: true },
  }

  action crash = all {
    running, disk.asked >= 1,
    line' = line,
    nondet survivor = disk.onDisk.oneOf()
    disk' = { ...disk, crashed: true, name: survivor, onDisk: Set(survivor) },
  }

  action step = {
    nondet id = 1.to(5).oneOf()
    nondet kind = Set(Store, Remove, Read).oneOf()
    nondet flushed = Set(true, false).oneOf()
    any {
      ask(kind), cancel(id), written(id), failWrite(id), begin, read, failMove, move,
      flushFolder(flushed), quit, exit, crash,
    }
  }

  // Whatever the name can stand for after a crash is a whole file, or none.
  val invAlwaysWhole = disk.onDisk.subseteq(disk.whole)
  // The newest operation that took its place has it. An older one never comes
  // back.
  val invNewestInPlace = disk.crashed or disk.placed.forall(id => id <= disk.name)
  // An answer of `Ok` lasts, unless a newer operation replaced the file.
  val invAnsweredLasts = disk.answered.forall(id => disk.onDisk.forall(kept => kept >= id))
  // Quitting finishes every operation it accepted, also a cancelled one.
  val invQuitFinishes = disk.exited implies disk.changes.forall(id => id.in(disk.failed) or disk.name >= id)
  // After a failure the old file has the name, unless only the last flush
  // failed.
  val invFailureKeepsOld = disk.failed.intersect(disk.placed).subseteq(disk.unsure)
  // A read sees every older operation that took its place.
  val invReadInOrder = disk.found.keys().forall(id => disk.placed.forall(other => other < id implies other <= disk.found.get(id)))
  val allInvariants = all { invAlwaysWhole, invNewestInPlace, invAnsweredLasts, invQuitFinishes, invFailureKeepsOld, invReadInOrder }

  action placed(flushed) = begin.then(move).then(flushFolder(flushed))

  run crashWhileWritingTest = init.then(ask(Store)).then(crash)
    .expect(disk.name == 0 and disk.answered == Set())
  run crashAfterRenameTest = init.then(ask(Store)).then(written(1)).then(begin).then(move).then(crash)
    .expect(disk.name.in(Set(0, 1)) and allInvariants)
  run quitWaitsTest = init.then(ask(Store)).then(ask(Store)).then(cancel(2)).then(quit)
    .then(written(1)).then(placed(true))
    .then(all { not(disk.exited), line.operations.length() == 1, line' = line, disk' = disk })
    .then(written(2)).then(placed(true)).then(exit)
    .expect(disk.name == 2 and disk.answered == Set(1))
  // The newer store ends the older one, whose source is gone.
  run stalledStoreTest = init.then(ask(Store)).then(ask(Store)).then(written(2)).then(placed(true))
    .then(written(1))
    .expect(disk.name == 2 and disk.answered == Set(1, 2) and line.operations.length() == 0)
  // The newer one fails, so the older one still finishes.
  run newerFailsTest = init.then(ask(Store)).then(ask(Store)).then(failWrite(2)).then(written(1)).then(placed(true))
    .expect(disk.name == 1 and disk.answered == Set(1) and disk.failed == Set(2))
  run removalStaysTest = init.then(ask(Store)).then(ask(Remove)).then(placed(true)).then(written(1))
    .expect(disk.name == 2 and disk.answered == Set(1, 2) and line.operations.length() == 0)
  run readWaitsTest = init.then(ask(Store)).then(ask(Read)).then(ask(Remove)).then(placed(true)).then(begin).then(read)
    .expect(disk.found == Map(2 -> 3) and allInvariants)
  run readBeforeRemovalTest = init.then(ask(Read)).then(ask(Remove)).then(begin).then(read).then(placed(true))
    .expect(disk.found == Map(1 -> 0) and disk.name == 2)
  // The new file is in place, and nobody was told that it lasts.
  run folderFlushFailsTest = init.then(ask(Store)).then(ask(Store)).then(written(2)).then(placed(false)).then(crash)
    .expect(disk.name.in(Set(0, 2)) and disk.answered == Set() and disk.failed == Set(1, 2) and allInvariants)
}
