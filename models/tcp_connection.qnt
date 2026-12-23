// A TCP connection of a job, in host/core/TcpState.swift and
// host/workers/TcpConnection.swift. macOS calls back on another thread, so a
// callback can come between any two steps of the job. Each action is one hold of
// the connection's lock with the event that follows it. Bytes are counted, and
// each side reads and writes them in order, so a count says which they are.
//
// A read and a write can wait at once here. A job does one at a time.
module tcp_connection {
  type State = {
    // What `TcpState` holds.
    kept: int, receiving: bool, sending: int, ended: bool, failed: bool, closed: bool,
    // Bytes that came from macOS and bytes that the job read.
    came: int, read: int,
    // Bytes that macOS took, and the rest of the write, or -1 with none.
    gone: int, left: int,
    // The most bytes that the waiting read wants, or 0 with none.
    wants: int,
    readable: bool, writable: bool,
    reads: int, receives: int, cancels: int,
    // How the last call or look of each side ended.
    readSaid: str, writeSaid: str
  }
  var state: State
  pure val piece = 3
  pure val most = 12

  // One look of a read. It takes what is kept, or asks for more and waits.
  pure def looksToRead(s: State, wanted: int): State =
    val none = { ...s, wants: 0 }
    if (s.closed) { ...none, readSaid: "closed" }
    else if (s.kept > 0)
      val count = if (s.kept < wanted) s.kept else wanted
      { ...none, kept: s.kept - count, read: s.read + count, readSaid: "bytes" }
    // The receive can still bring bytes that came before a failure.
    else if (s.receiving) { ...s, wants: wanted, readSaid: "waits" }
    else if (s.failed) { ...none, readSaid: "reset" }
    else if (s.ended) { ...none, readSaid: "closed" }
    else { ...s, wants: wanted, readSaid: "waits", receiving: true, receives: s.receives + 1 }

  pure def looksToWrite(s: State, left: int): State =
    val none = { ...s, left: -1 }
    if (s.closed) { ...none, writeSaid: "closed" }
    else if (s.failed) shut({ ...none, writeSaid: "reset" })
    else if (s.sending > 0) { ...s, left: left, writeSaid: "waits" }
    else if (left == 0) { ...none, writeSaid: "sent" }
    else
      val count = if (left < piece) left else piece
      { ...s, sending: count, left: left - count, writeSaid: "waits" }

  // Both sides look again, because a close can come from either.
  pure def shut(s: State): State =
    if (s.closed) s else { ...s, closed: true, kept: 0, cancels: s.cancels + 1, readable: true, writable: true }

  action init = state' = {
    kept: 0, receiving: false, sending: 0, ended: false, failed: false, closed: false,
    came: 0, read: 0, gone: 0, left: -1, wants: 0, readable: false, writable: false,
    reads: 0, receives: 0, cancels: 0, readSaid: "", writeSaid: ""
  }

  action startRead(count) = all { state.wants == 0, state' = looksToRead({ ...state, reads: state.reads + 1 }, count) }
  action lookToRead = all { state.wants > 0, state.readable, state' = looksToRead({ ...state, readable: false }, state.wants) }
  // The receive goes on, and what it brings is for the next read.
  action readTimesOut = all { state.wants > 0, state' = { ...state, wants: 0, readSaid: "timed out" } }

  action startWrite(count) = all { state.left < 0, state' = looksToWrite(state, count) }
  action lookToWrite = all { state.left >= 0, state.writable, state' = looksToWrite({ ...state, writable: false }, state.left) }
  // Nobody knows how much of it left, so it ends the connection.
  action writeTimesOut = all { state.left >= 0, state' = shut({ ...state, left: -1, writeSaid: "timed out" }) }

  // macOS ends a receive with bytes, the peer's end, a failure or more than one of them.
  action received(count, last, fails) = all {
    state.receiving, count > 0 or last or fails, state.came + count <= most,
    val done = { ...state, receiving: false, readable: true }
    state' = if (state.closed) done
      else { ...done, kept: count, came: state.came + count, ended: state.ended or last, failed: state.failed or fails },
  }

  // macOS took the piece, or could not. A failure is for a read too.
  action sent(fails) = all {
    state.sending > 0,
    state' = { ...state, sending: 0, writable: true, readable: state.readable or fails,
      gone: if (fails) state.gone else state.gone + state.sending,
      failed: state.failed or fails and not(state.closed) },
  }

  action fails = all { not(state.failed), not(state.closed), state' = { ...state, failed: true, readable: true, writable: true } }

  // `close!`, the last box, the end of the job, and its stop.
  action close = all { not(state.closed), state' = shut(state) }

  action step = {
    nondet count = 1.to(4).oneOf()
    nondet amount = 0.to(7).oneOf()
    nondet last = Set(false, true).oneOf()
    nondet broken = Set(false, true).oneOf()
    // A connection that ended early shows little.
    val late = state.came + state.gone >= 6
    any {
      startRead(count), lookToRead, readTimesOut,
      startWrite(amount), lookToWrite,
      all { late, writeTimesOut },
      all { count <= piece, late or not(last or broken), received(count, last, broken) },
      all { late, received(0, last, broken) },
      all { late or not(broken), sent(broken) },
      all { late, fails },
      all { late, close },
    }
  }

  // Nothing is lost, repeated or out of order, also after a read that timed out.
  val invEachByteOnce = and {
    state.read <= state.came,
    not(state.closed) implies state.read + state.kept == state.came
  }
  val invHoldsOneReceive = state.kept <= piece and (state.receiving implies state.kept == 0)
  // A failure is the last thing that a read says.
  val invFailureComesLast = state.readSaid == "reset" implies not(state.receiving)
  // Nothing comes ahead of a read.
  val invReceivesOnDemand = state.receives <= state.reads
  // One that waits has asked for what it waits for.
  val invWaitsForSomething = and {
    state.wants > 0 implies state.receiving or state.readable,
    state.left >= 0 implies state.sending > 0 or state.writable
  }
  // One that could go on is told to.
  val invNothingUnheard = and {
    state.wants > 0 and (state.kept > 0 or state.closed or (state.ended or state.failed) and not(state.receiving)) implies state.readable,
    state.left >= 0 and (state.sending == 0 or state.closed) implies state.writable
  }
  val invCancelledOnce = state.cancels == (if (state.closed) 1 else 0)
  // A write that says it was sent left nothing behind.
  val invSentWhole = state.writeSaid == "sent" and state.left < 0 implies state.sending == 0 or state.closed
  val allInvariants = and {
    invEachByteOnce, invHoldsOneReceive, invFailureComesLast, invReceivesOnDemand, invWaitsForSomething,
    invNothingUnheard, invCancelledOnce, invSentWhole
  }

  run aShortReadLeavesTheRestTest = init.then(startRead(1)).then(received(3, false, false)).then(lookToRead)
    .expect(state.read == 1 and state.kept == 2 and allInvariants)
    .then(startRead(4)).expect(state.read == 3 and state.receives == 1 and allInvariants)
  run aReadThatTimedOutLosesNothingTest = init.then(startRead(4)).then(readTimesOut).then(received(2, false, false))
    .then(startRead(4)).expect(state.read == 2 and state.receives == 1 and allInvariants)
  run theLastBytesComeBeforeTheEndTest = init.then(startRead(4)).then(received(2, true, true)).then(lookToRead)
    .expect(state.readSaid == "bytes").then(startRead(4)).expect(state.readSaid == "reset" and allInvariants)
  run aFailureWaitsForTheReceiveTest = init.then(startRead(4)).then(fails).then(lookToRead)
    .expect(state.readSaid == "waits" and state.wants == 4 and allInvariants)
    .then(received(2, false, false)).then(lookToRead).expect(state.readSaid == "bytes" and state.read == 2 and allInvariants)
    .then(startRead(4)).expect(state.readSaid == "reset" and allInvariants)
  run aPeerThatEndedCanStillReadTest = init.then(startRead(1)).then(received(0, true, false)).then(lookToRead)
    .expect(state.readSaid == "closed").then(startWrite(4)).then(sent(false)).then(lookToWrite).then(sent(false)).then(lookToWrite)
    .expect(state.writeSaid == "sent" and state.gone == 4 and allInvariants)
  run aFailedWriteEndsTheReadTest = init.then(startRead(1)).then(startWrite(5)).then(writeTimesOut).then(lookToRead)
    .expect(state.readSaid == "closed" and state.cancels == 1 and allInvariants)
    .then(received(3, false, false)).then(startRead(1)).expect(state.readSaid == "closed" and state.read == 0 and allInvariants)
}
