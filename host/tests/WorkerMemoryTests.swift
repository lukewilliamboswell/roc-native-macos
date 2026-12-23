import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

private let mib = 1 << 20

/// A job's memory limit is 8 MiB in each case.
@MainActor
enum WorkerMemoryTests {
    static let cases: [Case] = [
        Case("WorkerMemoryTests.limit", limit),
        Case("WorkerMemoryTests.preparedState", preparedState),
        Case("WorkerMemoryTests.newStateBesideItsJobsInput", newStateBesideItsJobsInput),
        Case("WorkerMemoryTests.stateOfAnotherTask", stateOfAnotherTask),
        Case("WorkerMemoryTests.endsAtTheNextStep", endsAtTheNextStep),
        Case("WorkerMemoryTests.requestCarriesTheLimit", requestCarriesTheLimit),
    ]

    private static func limit() throws {
        try withWorker { worker in
            try check(worker.run(.fits) == .done, "A job that used all of its memory was lost.")
            try check(worker.run(.grows) == .done, "A list that grows counted at both of its sizes.")
            try check(worker.peak == 8, "The job's peak is \(worker.peak) MiB.")
            try check(worker.run(.passes) == .outOfMemory, "A job passed its limit.")
            try check(worker.run(.growsPast) == .outOfMemory, "A list grew past the limit.")
            try check(worker.peak == 9, "The peak leaves out the size that ended the job: \(worker.peak) MiB.")
            try check(worker.run(.answers) == .outOfMemory, "A hosted function's answer passed the limit.")
            try check(worker.run(.fits, input: 9 * mib) == .outOfMemory, "The job's input passed the limit.")
            try check(worker.peak == 10, "The peak leaves out the job's input: \(worker.peak) MiB.")
            try check(worker.run(.overflows) == .outOfMemory, "The largest size there is did not end the job.")
            // Each lost job took what it had with it, or this one had no room.
            try check(worker.run(.fits) == .done, "A lost job left memory behind.")
            try check(worker.run(.overflows, limit: unlimitedBytes) == .outOfMemory, "A job without a limit got the largest size there is.")
            try check(worker.run(.passes, limit: unlimitedBytes) == .done, "A job without a limit has one.")
        }
    }

    private static func preparedState() throws {
        try withWorker { worker in
            try check(worker.run(.idles, preparing: 9) == .outOfMemory, "A state passed the limit.")
            try check(worker.run(.idles, preparing: 5) == .done, "A smaller state after it was lost.")
            try check(worker.run(.allocatesFour, held: true) == .outOfMemory, "The state did not count toward its job's limit.")
            try check(worker.run(.idles, preparing: 5) == .done, "The state was not made again.")
            try check(worker.run(.idles, held: true, limit: 4 * mib) == .outOfMemory, "A state above another task's limit was used.")
            try check(worker.run(.idles, held: true) == .done, "That job took the state with it.")
        }
    }

    private static func newStateBesideItsJobsInput() throws {
        try withWorker { worker in
            try check(worker.run(.idles, input: 4 * mib, preparing: 5) == .outOfMemory, "The input beside a new state passed the limit.")
            try check(worker.run(.idles, held: true) == .done, "That job took its new state with it.")
        }
    }

    /// The job ends before it can write or commit anything more.
    private static func endsAtTheNextStep() throws {
        try withWorker { worker in
            for action in [Action.answersThenAllocates, .answersThenCalls] {
                try check(worker.run(action) == .outOfMemory, "The job ended in another way.")
                try check(wentOn.load(ordering: .relaxed) == false, "The job went on past its limit: \(action).")
            }
            try check(worker.run(.answersThenCrashes) == .crashed, "The limit hid the app's own crash.")
        }
    }

    /// The only worker holds another preparation's state while plain jobs run.
    private static func stateOfAnotherTask() throws {
        try withWorker { worker in
            try check(worker.run(.idles, preparing: 5) == .done, "The state was not made.")
            try check(worker.run(.allocatesEight) == .done, "A state that the job doesn't use counted toward its limit.")
            try check(worker.peak == 8, "The job's peak has a state that it doesn't use: \(worker.peak) MiB.")
            try check(worker.run(.fits, input: 9 * mib) == .outOfMemory, "The job's input passed the limit.")
            try check(worker.run(.idles, held: true) == .done, "The state is gone.")
        }
    }

    private static func requestCarriesTheLimit() throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try ServiceTableTests.recording(configure: { $0.workCall = work }) { host in
            for (id, limit, fault) in [(UInt64(1), UInt32(8), true), (2, 16, false), (3, 0, false)] {
                var body: [UInt8] = []
                Wire.putStr(&body, "memory")
                Wire.putU32(&body, 1)
                body.append(Action.passes.rawValue)
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, 0)  // timeout
                Wire.putU32(&body, limit)
                body += [1, 1, 0]
                host.apply([0] + ServiceTableTests.effect(id, kind: 8, body: body), layout: false)
                try MainLoop.wait { host.request(id) == nil }
                let lost = Wire.serviceAnswer(tag: 11, [WorkFault.outOfMemory.rawValue], handleCount: 0, last: true)
                try check((ServiceTableTests.received.last?.bytes == lost) == fault, "The request's limit of \(limit) MiB was not kept.")
            }
        }
    }

    private static func withWorker(_ body: (Worker) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        var stub = EngineStubResults()
        stub.workCall = work
        stub.prepareCall = { bytes, _ in
            let size = Int(bytes.bytes[4]) * mib
            bytes.releaseBytes()
            return PrepareForHost(held: rocAlloc(size, 16), failed: false)
        }
        stub.askCall = { state, bytes, handles in AskForHost(held: state, out: work(bytes, handles)) }
        roc_test_engine_set_results(stub)
        WorkerRuntime.start(limit: 1)
        let worker = Worker()
        defer { worker.stop() }
        try body(worker)
    }
}

private enum Ended { case done, outOfMemory, crashed, other }

private let wentOn = Atomic<Bool>(false)

private enum Action: UInt8 {
    case idles, fits, grows, passes, growsPast, overflows, answers, allocatesFour, allocatesEight
    case answersThenAllocates, answersThenCalls, answersThenCrashes
}

@MainActor
private final class Worker {
    private let memory = JobMemory()
    private let replied = DispatchSemaphore(value: 0)
    private let thread: WorkerThread
    private let outcome: Outcome
    private var last: UInt64 = 0

    private final class Outcome: Sendable { let value = Mutex<JobOutcome?>(nil) }

    init() {
        let outcome = Outcome(), replied = replied
        self.outcome = outcome
        thread = WorkerThread(seq: 0, memory: memory) { _, reply in
            guard case .answered(_, let answer) = reply else { return }
            outcome.value.withLock { $0 = answer }
            replied.signal()
        }
    }

    var peak: Int { memory.peakMib }

    func stop() { thread.stop() }

    func run(_ action: Action, input: Int = 1, preparing: UInt8? = nil, held: Bool = false, limit: Int = 8 * mib) throws -> Ended {
        last += 1
        thread.send(.run(JobOrder(id: last, task: "memory", mode: preparing != nil ? .prepare : held ? .ask : .work,
                                  payload: [action.rawValue] + [UInt8](repeating: 0, count: input - 1), handles: .none,
                                  prepare: preparing.map { PreparationInput(name: "", bytes: [$0], handles: .none) } ?? .none, maxOutput: 0, memoryLimit: limit)))
        try check(replied.wait(timeout: .now() + 10) == .success, "The job did not answer.")
        return switch outcome.value.withLock({ $0 }) {
        case .done: .done
        case .lost(WorkFault.outOfMemory.rawValue, _, _): .outOfMemory
        case .lost(WorkFault.appCrash.rawValue, _, _): .crashed
        default: .other
        }
    }
}

private func passByAnswer(_ context: UnsafeMutablePointer<WorkerContext>) {
    context.list([UInt8](repeating: 0, count: 8 * mib + 1)).releaseBytes()
}

// The limit unwinds these, so they hold nothing of Swift's.
private func work(_ bytes: RocList, _ handles: RocList) -> RocList {
    let action = Action(rawValue: bytes.elements!.load(as: UInt8.self))!
    bytes.releaseBytes()
    let context = WorkerContext.job("test")
    let room = 8 * mib - context.pointee.liveBytes
    switch action {
    case .idles: break
    case .fits: rocDealloc(rocAlloc(room, 16), 16)
    case .grows: rocDealloc(rocRealloc(rocAlloc(room - mib, 16), room, 16), 16)
    case .passes: rocDealloc(rocAlloc(room + 1, 16), 16)
    case .growsPast: rocDealloc(rocRealloc(rocAlloc(room, 16), room + 1, 16), 16)
    case .overflows: rocDealloc(rocAlloc(.max, 16), 16)
    case .answers: passByAnswer(context)
    case .allocatesFour: rocDealloc(rocAlloc(4 * mib, 16), 16)
    case .allocatesEight: rocDealloc(rocAlloc(8 * mib, 16), 16)
    case .answersThenAllocates:
        passByAnswer(context)
        rocDealloc(rocAlloc(1, 16), 16)
        wentOn.store(true, ordering: .relaxed)
    case .answersThenCalls:
        passByAnswer(context)
        _ = WorkerContext.job("test")
        wentOn.store(true, ordering: .relaxed)
    case .answersThenCrashes:
        passByAnswer(context)
        context.fault(.appCrash, "the app's own crash")
    }
    return .ownedBytes([0, 0, 0, 0])
}
