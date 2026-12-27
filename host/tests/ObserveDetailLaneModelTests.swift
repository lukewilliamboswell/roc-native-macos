import Foundation
@testable import HostObserve
@testable import HostTestSupport
import Synchronization

@MainActor
enum ObserveDetailLaneModelTests {
    static let model = "observe_detail_lane"
    static let cases: [Case] = [
        Case("ObserveDetailLaneModelTests.poolFullDropsDetailOnlyTest") { try dropsDetailOnly() },
        Case("ObserveDetailLaneModelTests.poolFullWaitsThenChunkReturnsTest") { try waiters(stop: false) },
        Case("ObserveDetailLaneModelTests.stopWithThreadsWaitingForChunksTest") { try waiters(stop: true) },
        Case("ObserveDetailLaneModelTests.moreProducersThanChunksTest") { try moreProducersThanChunks() },
        Case("ObserveDetailLaneModelTests.backlogRaisesPriorityTest") { try backlogRaisesPriority() },
    ]

    private struct Frame: Sendable {
        let id: Int
        let family: ObserveFamily
        let mayWait: Bool

        // Two frames fit exactly into one of the real lane's 64 KiB chunks.
        static let bytes = ObserveDetailLane.chunkBytes / 2
        static let payloadBytes = bytes - 5

        var payload: [UInt8] {
            var bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: id), count: Self.payloadBytes)
            bytes.withUnsafeMutableBytes { destination in
                withUnsafeBytes(of: Int64(id).littleEndian) { destination.copyMemory(from: $0) }
            }
            return bytes
        }

        static func readID(_ bytes: UnsafeRawBufferPointer) -> Int? {
            guard bytes.count >= MemoryLayout<Int64>.size else { return nil }
            return Int(exactly: Int64(littleEndian: bytes.loadUnaligned(as: Int64.self)))
        }
    }

    private final class Reply: Sendable {
        private let ready = DispatchSemaphore(value: 0)
        private let result = Mutex<(accepted: Bool, ownsChunk: Bool)?>(nil)

        func send(accepted: Bool, ownsChunk: Bool) {
            result.withLock { $0 = (accepted, ownsChunk) }
            ready.signal()
        }

        func receive() throws -> (accepted: Bool, ownsChunk: Bool) {
            guard ready.wait(timeout: .now() + 5) == .success, let result = result.withLock({ $0 }) else {
                throw ItfProblem("The detail producer did not finish its action")
            }
            return result
        }
    }

    // Each producer and its current chunk stay on one real thread, including
    // across a blocking record call. Only the command and its result cross.
    private final class Worker: Sendable {
        private enum Action: Sendable { case record(Frame), flush, finish }

        private let commands = Mutex<[(Action, Reply)]>([])
        private let submitted = DispatchSemaphore(value: 0)

        init(_ id: Int64, lane: ObserveDetailLane) {
            Thread.detachNewThread {
                var producer = ObserveDetailProducer(thread: id)
                while true {
                    self.submitted.wait()
                    let (action, reply) = self.commands.withLock { $0.removeFirst() }
                    switch action {
                    case .record(let frame):
                        let result = frame.payload.withUnsafeBytes {
                            lane.record(frame.family, $0, producer: &producer, mayWait: frame.mayWait)
                        }
                        reply.send(accepted: result, ownsChunk: producer.hasChunk)
                    case .flush:
                        lane.flush(&producer)
                        reply.send(accepted: true, ownsChunk: producer.hasChunk)
                    case .finish:
                        lane.flush(&producer)
                        reply.send(accepted: true, ownsChunk: producer.hasChunk)
                        return
                    }
                }
            }
        }

        private func send(_ action: Action) -> Reply {
            let reply = Reply()
            commands.withLock { $0.append((action, reply)) }
            submitted.signal()
            return reply
        }

        func record(_ frame: Frame) -> Reply { send(.record(frame)) }
        func flush() throws -> Bool { try send(.flush).receive().ownsChunk }
        func finish() -> Reply { send(.finish) }
    }

    private static func awaitWaiters(_ expected: Int, on lane: ObserveDetailLane) throws {
        let deadline = DispatchTime.now() + 5
        while lane.waitingProducers != expected, DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        try check(lane.waitingProducers == expected, "The detail lane never reached \(expected) waiting producers.")
    }

    private static func dropsDetailOnly() throws {
        let lane = ObserveDetailLane(capacity: ObserveDetailLane.chunkBytes, lossless: false)
        let first = Worker(1, lane: lane)
        let second = Worker(2, lane: lane)
        defer {
            lane.close()
            for reply in [first.finish(), second.finish()] { _ = try? reply.receive() }
        }

        for id in 257...258 {
            let result = try first.record(Frame(id: id, family: .allocations, mayWait: true)).receive()
            try check(result.accepted, "The initial chunk filled too early.")
        }
        let firstLoss = try first.record(Frame(id: 259, family: .allocations, mayWait: true)).receive()
        let secondLoss = try second.record(Frame(id: 260, family: .commands, mayWait: true)).receive()
        try check(!firstLoss.accepted && !secondLoss.accepted && !firstLoss.ownsChunk && !secondLoss.ownsChunk,
                  "Drop pressure accepted detail or left a producer holding a full chunk.")
        let summary = ObserveBuffer(capacity: 128)
        let appended = [UInt8(1)].withUnsafeBytes { summary.append(.turns, $0, wait: false) }
        try check(appended == .appended, "A full detail pool lost a summary record.")
        let batch = lane.takeBatch { _ = summary.swapBatch() }
        let (records, _) = try contents(batch)
        try check(records.map(\.id) == [257, 258] && tally(batch.losses) == [
            Loss(thread: 1, family: .allocations): 1, Loss(thread: 2, family: .commands): 1,
        ], "Drop pressure lost a queued record or attributed loss to the wrong thread or family.")
        lane.commit(batch)
        summary.didCommit()
        try check(summary.committed == 1 && lane.reservedBytes == ObserveDetailLane.chunkBytes,
                  "Detail pressure lost a summary row or exceeded the cap.")
    }

    private static func waiters(stop: Bool) throws {
        let lane = ObserveDetailLane(capacity: 2 * ObserveDetailLane.chunkBytes, lossless: true)
        let first = Worker(1, lane: lane)
        let second = Worker(2, lane: lane)
        defer {
            lane.close()
            for reply in [first.finish(), second.finish()] { _ = try? reply.receive() }
        }

        for id in 1...2 {
            let result = try first.record(Frame(id: id, family: .allocations, mayWait: true)).receive()
            try check(result.accepted && result.ownsChunk, "The first producer did not fill its chunk.")
        }
        let queued = try second.record(Frame(id: 3, family: .commands, mayWait: false)).receive()
        try check(queued.accepted && !queued.ownsChunk, "The last slot stayed with the second producer.")
        let firstWait = first.record(Frame(id: 4, family: .allocations, mayWait: true))
        try awaitWaiters(1, on: lane)
        let secondAttempt = second.record(Frame(id: 5, family: .commands, mayWait: stop))
        if stop {
            try awaitWaiters(2, on: lane)
        } else {
            let loss = try secondAttempt.receive()
            try check(!loss.accepted && !loss.ownsChunk, "A producer forbidden to wait retained a chunk or accepted a record.")
        }

        let batch = lane.takeBatch()
        try check(lane.waitingProducers == (stop ? 2 : 1), "Taking a batch recycled writer-owned storage before commit.")
        let expectedLoss: [Loss: Int] = stop ? [:] : [Loss(thread: 2, family: .commands): 1]
        try check(tally(batch.losses) == expectedLoss, "Wait pressure assigned detail loss to the wrong producer or family.")
        if stop {
            lane.close()
            for reply in [firstWait, secondAttempt] {
                let result = try reply.receive()
                try check(!result.accepted && !result.ownsChunk, "Close let a waiter take or retain a chunk.")
            }
        }
        let (records, _) = try contents(batch)
        try check(records.map(\.id) == [3, 1, 2], "A producer overwrote a queued chunk.")
        lane.commit(batch)
        if !stop {
            let result = try firstWait.receive()
            try check(result.accepted && result.ownsChunk, "Commit failed to give the waiting producer writable storage.")
            let ownsChunk = try first.flush()
            try check(!ownsChunk, "A producer retained a partial chunk after exit.")
            let partial = lane.takeBatch()
            let (rows, _) = try contents(partial)
            try check(rows.map(\.id) == [4] && partial.chunkCount == 1 && partial.losses.isEmpty,
                      "The resumed producer stranded or duplicated its partial chunk.")
            lane.commit(partial)
        }
        lane.close()
        try check(lane.waitTime().count == (stop ? 2 : 1) && !lane.hasPending,
                  "The detail lane lost waiter accounting or left a batch pending.")
    }

    private static func moreProducersThanChunks() throws {
        let writerWake = DispatchSemaphore(value: 0)
        let lane = ObserveDetailLane(capacity: 2 * ObserveDetailLane.chunkBytes, lossless: true,
                                     wake: { writerWake.signal() })
        let first = Worker(1, lane: lane)
        let second = Worker(2, lane: lane)
        let third = Worker(3, lane: lane)
        defer {
            lane.close()
            for reply in [first.finish(), second.finish(), third.finish()] { _ = try? reply.receive() }
        }

        let retained = try first.record(Frame(id: 1, family: .commands, mayWait: true)).receive()
        _ = writerWake.wait(timeout: .now())
        let queued = try second.record(Frame(id: 2, family: .commands, mayWait: false)).receive()
        try check(retained.accepted && retained.ownsChunk && queued.accepted && !queued.ownsChunk && lane.hasPending,
                  "An idle producer kept the last chunk from the writer.")
        try check(writerWake.wait(timeout: .now()) == .success, "Publishing the last chunk did not wake the writer.")

        let blocked = third.record(Frame(id: 3, family: .commands, mayWait: true))
        try awaitWaiters(1, on: lane)
        try check(writerWake.wait(timeout: .now() + 5) == .success, "The blocked producer did not wake the writer.")
        let batch = lane.takeBatch()
        let (rows, _) = try contents(batch)
        try check(rows.map(\.id) == [2] && batch.losses.isEmpty && lane.waitingProducers == 1,
                  "The writer did not detach the last slot while leaving the producer waiting for commit.")
        lane.commit(batch)
        let resumed = try blocked.receive()
        try check(resumed.accepted && !resumed.ownsChunk && writerWake.wait(timeout: .now()) == .success,
                  "The resumed producer did not publish the last slot and wake the writer.")
        let resumedBatch = lane.takeBatch()
        let (resumedRows, _) = try contents(resumedBatch)
        try check(resumedRows.map(\.id) == [3] && resumedBatch.losses.isEmpty,
                  "The writer did not receive the resumed producer's row.")
        lane.commit(resumedBatch)

        let ownsChunk = try first.flush()
        let partial = lane.takeBatch()
        let (partialRows, _) = try contents(partial)
        try check(!ownsChunk && partialRows.map(\.id) == [1] && partial.losses.isEmpty,
                  "Writer progress changed the idle producer's partial chunk.")
        lane.commit(partial)
    }

    private static func backlogRaisesPriority() throws {
        let limit = ObserveDetailLane.batchBytes / ObserveDetailLane.chunkBytes
        let lane = ObserveDetailLane(capacity: (limit + 1) * ObserveDetailLane.chunkBytes, lossless: false)
        var producer = ObserveDetailProducer(thread: 1)
        let bytes = [UInt8](repeating: 7, count: ObserveDetailLane.chunkBytes - 5)
        for index in 0...limit {
            let accepted = bytes.withUnsafeBytes { lane.record(.commands, $0, producer: &producer) }
            try check(accepted, "The bounded pool lost a chunk before reaching its cap.")
            lane.flush(&producer)
            try check(lane.underPressure == (index == limit), "The priority threshold differs from the batch cap.")
        }

        let summary = ObserveBuffer(capacity: 128)
        let appended = [UInt8(1)].withUnsafeBytes { summary.append(.turns, $0, wait: false) }
        try check(appended == .appended, "Detail pressure prevented a summary record.")
        var sawSummary = false
        let first = lane.takeBatch {
            summary.swapBatch().forEachRecord { family, _, payload in
                sawSummary = family == .turns && payload.first == 1
            }
        }
        try check(sawSummary && first.byteCount == ObserveDetailLane.batchBytes && first.chunkCount == limit &&
                  !lane.underPressure && lane.backlogBytes == bytes.count + 5 + first.byteCount,
                  "The writer skipped the summary, exceeded its detail limit, or missed the remaining backlog.")
        lane.commit(first)
        summary.didCommit()
        let remaining = lane.takeBatch()
        try check(remaining.chunkCount == 1 && remaining.recordCount == 1, "The next batch did not take the backlog.")
        lane.commit(remaining)
        lane.close()
    }

    private struct Loss: Hashable {
        let thread: Int64
        let family: ObserveFamily
    }

    private struct Record: Equatable {
        let id: Int
        let family: ObserveFamily
    }

    private struct Chunk: Equatable {
        let thread: Int64
        let allocations: Int
        let commands: Int
    }

    private static func tally(_ losses: [ObserveDetailLoss]) -> [Loss: Int] {
        losses.reduce(into: [:]) { $0[Loss(thread: $1.thread, family: $1.family), default: 0] += $1.count }
    }

    private static func contents(_ batch: ObserveDetailBatch) throws -> ([Record], [Chunk]) {
        var records: [Record] = []
        var chunks: [Chunk] = []
        try batch.forEachRecord { family, payload in
            guard let id = Frame.readID(payload), payload.count == Frame.payloadBytes,
                  payload.last == UInt8(truncatingIfNeeded: id) else {
                throw ItfProblem("A detail chunk contained a damaged frame")
            }
            records.append(Record(id: id, family: family))
        }
        batch.forEachChunk { thread, allocations, commands in
            chunks.append(Chunk(thread: thread, allocations: allocations, commands: commands))
        }
        try check(batch.recordCount == records.count && batch.chunkCount == chunks.count,
                  "Batch extent or record count disagreed with the encoded frames.")
        return (records, chunks)
    }

    private struct ModelRow {
        let id: Int
        let thread: Int64
        let family: ObserveFamily
        let mayWait: Bool

        init(_ value: ItfValue) throws {
            guard case .record(let fields) = value, let id = fields["id"]?.int,
                  let thread = fields["thread"]?.int, let family = fields["family"]?.int,
                  (0...1).contains(family), case .bool(let mayWait) = fields["mayWait"] else {
                throw ItfProblem("Malformed detail model row")
            }
            self.id = id
            self.thread = Int64(thread)
            self.family = family == 0 ? .allocations : .commands
            self.mayWait = mayWait
        }

        var frame: Frame { Frame(id: id, family: family, mayWait: mayWait) }
        var record: Record { Record(id: id, family: family) }
    }

    private struct Snapshot {
        let fields: [String: ItfValue]

        func list(_ key: String) throws -> [ItfValue] {
            guard case .list(let list) = fields[key] else { throw ItfProblem("Missing model list \(key)") }
            return list
        }

        func map(_ key: String) throws -> [ItfValue: ItfValue] {
            guard case .map(let map) = fields[key] else { throw ItfProblem("Missing model map \(key)") }
            return map
        }

        func rows(_ key: String) throws -> [ModelRow] { try list(key).map(ModelRow.init) }

        func chunks(_ key: String) throws -> [[ModelRow]] {
            let chunks = try list("chunks")
            return try list(key).map { value in
                guard let index = value.int, chunks.indices.contains(index), case .record(let chunk) = chunks[index],
                      case .list(let rows) = chunk["rows"], !rows.isEmpty else {
                    throw ItfProblem("Invalid model chunk reference in \(key)")
                }
                return try rows.map(ModelRow.init)
            }
        }

        var closed: Bool { fields["closed"] == .bool(true) }
    }

    @MainActor
    private final class Replay {
        let summary = ObserveBuffer(capacity: 8 * 1024)
        var lane: ObserveDetailLane?
        var workers: [Int64: Worker] = [:]
        var waiting: [Int64: Reply] = [:]
        var writing: ObserveDetailBatch?
        var owned: Set<ItfValue> = []
        var produced = 0
        var committed: [Record] = []

        func apply(_ step: ItfTrace.State, _ state: Snapshot) throws {
            if step.action == "init" { return }
            if step.action == "start" {
                guard case .bool(let wait) = step.picks["p"] else { throw ItfProblem("Missing pressure choice") }
                let lane = ObserveDetailLane(capacity: 2 * ObserveDetailLane.chunkBytes, lossless: wait)
                self.lane = lane
                workers = Dictionary(uniqueKeysWithValues: (Int64(1)...3).map { ($0, Worker($0, lane: lane)) })
            }
            let lane = try require(lane, "The trace did not start the lane")
            let modeledWaiters = try state.map("waiting")

            switch step.action {
            case "start", "done": break
            case "noteAlloc", "noteFree", "noteCommand", "waitForChunk":
                let requests = try state.list("requests")
                if requests.count == produced {
                    guard let block = step.picks["block"]?.int, block % 2 == 1 else {
                        throw ItfProblem("Only unsampled blocks may omit a detail request")
                    }
                } else {
                    try check(requests.count == produced + 1, "A model action produced multiple records.")
                    let row = try ModelRow(require(requests.last, "Missing requested row"))
                    let id = ItfValue.int(Int(row.thread))
                    try check(step.picks["thread"] == id, "Model request came from the wrong producer.")
                    let worker = try require(workers[row.thread], "Unknown detail producer")
                    let reply = worker.record(row.frame)
                    if modeledWaiters[id] != nil {
                        waiting[row.thread] = reply
                        owned.remove(id)
                    } else {
                        let result = try reply.receive()
                        let dropped = try state.rows("drops").last?.id == row.id
                        try check(result.accepted == !dropped, "Detail pressure returned the wrong record result.")
                        if result.ownsChunk { owned.insert(id) } else { owned.remove(id) }
                    }
                    produced = requests.count
                }
            case "swapChunk":
                let id = try require(step.picks["thread"]?.int, "Missing detail producer id")
                let worker = try require(workers[Int64(id)], "Unknown detail producer")
                let ownsChunk = try worker.flush()
                try check(!ownsChunk, "A producer retained a flushed chunk.")
                owned.remove(.int(id))
            case "threadExit":
                let id = try require(step.picks["thread"]?.int, "Missing exiting producer id")
                let worker = try require(workers.removeValue(forKey: Int64(id)), "Unknown exiting detail producer")
                let result = try worker.finish().receive()
                try check(!result.ownsChunk, "A producer retained a partial chunk at thread exit.")
                owned.remove(.int(id))
            case "noteSummary":
                let id = try require(try state.list("summary").last?.int, "Missing summary row")
                let appended = withUnsafeBytes(of: Int64(id).littleEndian) { summary.append(.turns, $0, wait: false) }
                try check(appended == .appended, "Detail pressure affected the independent summary buffer.")
            case "raisePriority":
                try check(lane.underPressure, "A backed-up pool did not request writer priority.")
            case "takeBatch":
                try check(writing == nil, "A second batch arrived before the writer committed the first.")
                var summaries: [ItfValue] = []
                writing = lane.takeBatch {
                    summary.swapBatch().forEachRecord { _, _, payload in
                        if let id = Frame.readID(payload) { summaries.append(.int(id)) }
                    }
                }
                let expected = try state.list("writingSummary")
                try check(summaries == expected, "The detail batch did not first take all pending summary rows.")
            case "commit":
                let batch = try require(writing, "Commit did not have a detail batch")
                committed += try contents(batch).0
                lane.commit(batch)
                summary.didCommit()
                writing = nil
                try finishWaiters(except: modeledWaiters, accepted: true)
            case "stop":
                lane.close()
                owned.removeAll()
                try finishWaiters(except: modeledWaiters, accepted: false)
            default: throw ItfProblem("Unknown detail transition \(step.action)")
            }

            try awaitWaiters(modeledWaiters.count, on: lane)
            let modelOwned = Set(try state.map("current").keys)
            let reserved = try state.list("chunks").count * ObserveDetailLane.chunkBytes
            let queued = try state.chunks("queued")
            let draining = try state.chunks("writing")
            let pendingDrops = try state.list("pendingDrops")
            let backlog = (queued + draining).reduce(0) { $0 + $1.count * Frame.bytes }
            try check(owned == modelOwned && lane.reservedBytes == reserved && lane.backlogBytes == backlog &&
                      lane.hasPending == (!queued.isEmpty || !pendingDrops.isEmpty) &&
                      lane.underPressure == (queued.count * ObserveDetailLane.chunkBytes > ObserveDetailLane.batchBytes),
                      "Pool ownership, capacity, or backlog disagreed with the model.")

            if let writing {
                let expectedRows = draining.flatMap { $0.map(\.record) }
                let expectedChunks = draining.map { rows in
                    Chunk(thread: rows[0].thread, allocations: rows.filter { $0.family == .allocations }.count,
                          commands: rows.filter { $0.family == .commands }.count)
                }
                let (actualRows, actualChunks) = try contents(writing)
                let losses = try state.rows("writingDrops").reduce(into: [Loss: Int]()) {
                    $0[Loss(thread: $1.thread, family: $1.family), default: 0] += 1
                }
                // Closing seals chunks still owned by producers. The lane
                // can visit those producers in either order.
                let matches = state.closed
                    ? actualRows.sorted { $0.id < $1.id } == expectedRows.sorted { $0.id < $1.id }
                        && actualChunks.sorted { $0.thread < $1.thread } == expectedChunks.sorted { $0.thread < $1.thread }
                    : actualRows == expectedRows && actualChunks == expectedChunks
                try check(matches && tally(writing.losses) == losses, "Detail data, ownership, or counted drops differed in a batch.")
            }
            let expectedCommitted = try state.rows("committed").map(\.record)
            let expectedSummaryCount = try state.list("committedSummary").count
            try check(committed.sorted { $0.id < $1.id } == expectedCommitted.sorted { $0.id < $1.id } &&
                      summary.committed == Int64(expectedSummaryCount), "The writer did not commit all modeled rows.")
        }

        private func finishWaiters(except remaining: [ItfValue: ItfValue], accepted: Bool) throws {
            for thread in Array(waiting.keys) where remaining[.int(Int(thread))] == nil {
                let reply = try require(waiting.removeValue(forKey: thread), "Missing waiter reply")
                let result = try reply.receive()
                try check(result.accepted == accepted,
                          "A released waiter did not follow the commit or close decision.")
                if result.ownsChunk { owned.insert(.int(Int(thread))) }
            }
        }

        func finish() throws {
            lane?.close()
            let replies = workers.values.map { $0.finish() }
            for reply in replies { _ = try reply.receive() }
            workers.removeAll()
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let driver = Replay()
        defer { try? driver.finish() }
        for index in trace.states.indices {
            let expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let variables) = step.values, case .record(let fields) = variables["state"],
                      (step.action == "init") == (index == 0) else {
                    throw ItfProblem("Expected detail state with init only at step 0")
                }
                let checkpoint = ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: nil, stopped: true)
                try report(.step(checkpoint.description))
                try driver.apply(step, Snapshot(fields: fields))
            } catch {
                let problem = (error as? CheckFailure)?.message ?? String(describing: error)
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: problem, expected: expected, observed: nil)
            }
        }
        try driver.finish()
        return trace.states.count - 1
    }
}
