import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers

/// The queue of a stream against models/stream_delivery.qnt.
@MainActor
enum StreamDeliveryModelTests {
    static let model = "stream_delivery"

    /// The queue is the host's. The job's place and what the page saw are kept
    /// here. Two updates of this size fill the queue, as in the model.
    @MainActor private final class Run {
        static let size = StreamQueue.mostBytes / 2
        let queue = StreamQueue()
        var job = "running", sent = 0, taking = false, ended = false
        var queued: [Int] = [], reading: [[Int]] = [], page: [Int] = []
        var hadRoom = false

        private func read(_ frame: StreamQueue.Frame?) throws {
            guard let frame else { return }
            var updates = Reader(frame.payload)
            let count = Int(updates.u32())
            try check(count == frame.count && count > 0, "A frame of \(frame.count) updates holds \(count).")
            var numbers: [Int] = []
            for _ in 0..<count {
                let size = Int(updates.u32())
                let number = Int(updates.u8())
                for _ in 1..<size { _ = updates.u8() }
                numbers.append(number)
            }
            page += numbers
            reading.append(numbers)
            queued = []
        }

        func perform(_ action: String) throws {
            switch action {
            case "init": break
            case "offer":
                let update = [UInt8](repeating: UInt8(sent), count: Self.size)
                switch update.withUnsafeBytes({ queue.offer($0) }) {
                case .full: job = "waiting"
                case .queued(let isFirst):
                    if !queue.isClosed { queued.append(sent) }
                    sent += 1
                    if isFirst { taking = true }
                }
            case "resume":
                job = "running"
                hadRoom = false
            case "finish": job = "finished"
            case "take":
                try read(queue.take())
                taking = false
            case "finishReading":
                let waited = queue.isFull
                queue.finishReading()
                reading.removeFirst()
                if waited, !queue.isFull { hadRoom = true }
            case "end":
                try read(queue.take())
                ended = true
            case "timeout":
                try read(queue.take())
                queue.close()
                ended = true
                job = "stopped"
            case "close":
                queue.close()
                queued = []
                job = "stopped"
            default: throw ItfProblem("Unknown stream action \(action)")
            }
            let unread = queue.unread
            try check(unread.queued == queued.count && unread.reading == reading.map(\.count), "The queue has \(unread) unread.")
        }

        var state: ItfValue {
            .record(["state": .record([
                "queued": .list(queued.map(ItfValue.int)), "reading": .list(reading.map { .list($0.map(ItfValue.int)) }),
                "wanted": .bool(queue.isFull), "room": .bool(hadRoom), "closed": .bool(queue.isClosed),
                "job": .text(job),
                "sent": .int(sent), "taking": .bool(taking),
                "page": .list(page.map(ItfValue.int)), "ended": .bool(ended),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                expected = step.values.description
                let stopped = ReplayFailure(model: model, trace: file.path, step: index,
                                            problem: "Swift stopped during \(step.action)",
                                            expected: expected, observed: run.state, stopped: true)
                try report(.step(stopped.description))
                try run.perform(step.action)
                guard run.state == step.values else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        try check(!trace.states.isEmpty, "The stream trace has no initial state.")
        return trace.states.count - 1
    }

    private static func run(_ actions: String, _ done: (Run) -> Bool) throws {
        let run = Run()
        for action in actions.split(separator: " ") { try run.perform(String(action)) }
        try check(done(run), "After \(actions): \(run.state)")
    }

    static let cases: [Case] = [
        Case("StreamDeliveryModelTests.slowPageMakesProducerWaitTest") {
            try run("offer offer offer take") { $0.job == "waiting" && !$0.hadRoom && $0.page == [0, 1] }
            try run("offer offer offer take finishReading") { $0.hadRoom }
        },
        Case("StreamDeliveryModelTests.fullBehindReadingTest") {
            try run("offer take offer offer finishReading") { $0.hadRoom && $0.queued == [1] }
        },
        Case("StreamDeliveryModelTests.framesInTwoTurnsTest") {
            try run("offer take offer take finishReading") { $0.reading == [[1]] }
            try run("offer take offer take finishReading offer offer") { $0.job == "waiting" && !$0.hadRoom }
            try run("offer take offer take finishReading offer offer finishReading") { $0.hadRoom }
        },
        Case("StreamDeliveryModelTests.endBehindUnreadFrameTest") {
            try run("offer take offer finish end") { $0.reading == [[0], [1]] && $0.page == [0, 1] && $0.ended }
        },
        Case("StreamDeliveryModelTests.timeoutBringsUnreadTest") {
            try run("offer offer offer timeout take") { $0.page == [0, 1] && $0.ended }
        },
        Case("StreamDeliveryModelTests.endBringsUnreadTest") {
            try run("offer offer finish end take") { $0.page == [0, 1] && $0.ended }
        },
        Case("StreamDeliveryModelTests.closeStopsWaitingJobTest") {
            try run("offer offer offer close take") { $0.page.isEmpty }
        },
    ]
}
