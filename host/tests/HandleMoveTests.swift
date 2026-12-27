import EngineStub
import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

/// Handles that go from the page to a job and back, through the real pool.
@MainActor
enum HandleMoveTests {
    static let cases: [Case] = [
        Case("HandleMoveTests.eachTripCostsTheSame") {
            /// The page's slots that each trip looks at, with `held` files there.
            @MainActor func visits(_ trips: Int, holding held: Int) throws -> [Int] {
                try page { page in
                    for _ in 0..<held {
                        _ = try require(page.table.mint(FileEntry(testSize: 1, name: ""), as: .file), "Could not hold a file.")
                    }
                    try page.ask([], .opens)
                    let probe = try require(probes.withLock { $0.last }, "The job opened nothing.")
                    var counts: [Int] = []
                    for trip in 1...trips {
                        let old = try page.lastBox(), token = RocBoxU64.value(of: old), before = page.table.slotVisits
                        try page.ask([token], .returns) {
                            try check(page.table.held(token, as: .database) == nil && page.table.hasMoved(token), "The page kept what it sent.")
                        }
                        page.drop(old)
                        counts.append(page.table.slotVisits - before)
                        try check(page.table.held(RocBoxU64.value(of: try page.lastBox()), as: .database) === probe && probe.calls == 0,
                                  "Trip \(trip) lost the resource.")
                        try check(page.table.liveCount == held + 1 && page.opened == 1, "Trip \(trip) left a handle behind.")
                    }
                    page.drop(try page.lastBox())
                    try Closes.wait()
                    try check(probe.calls == 1 && !probe.closedOnMain && page.opened == 0, "The page's drop did not close the resource once, off the main thread.")
                    return counts
                }
            }
            let few = try visits(20, holding: 0), many = try visits(2, holding: 4_000)
            try check(Set(few + many).count == 1 && few[0] > 0, "Trips with an empty table: \(few). With 4,000 files: \(many).")
        },
        Case("HandleMoveTests.filesAndResourcesKeepTheirOrder") {
            try page { page in
                try page.ask([], .opens)
                let resource = RocBoxU64.value(of: try page.lastBox())
                let entry = FileEntry(testSize: 7, name: "a.txt", mime: "text/plain")
                let file = RocBoxU64.value(of: try require(page.table.mint(entry, as: .file), "Could not hold a file."))
                let before = page.boxes.count
                try page.ask([file, resource, file], .returns)
                let kinds = page.boxes[before...].map { HandleKind.of(RocBoxU64.value(of: $0)) }
                try check(kinds == [.file, .database, .file], "The answer changed the order: \(kinds).")
                try check(page.table.batchFile(file) === entry, "The page lost a file that it sent.")
                var expected: [UInt8] = []
                Wire.putU32(&expected, 3)
                for _ in 0..<2 { Wire.putU64(&expected, 7); Wire.putStr(&expected, "a.txt"); Wire.putStr(&expected, "text/plain") }
                try check(page.lastAnswer == Wire.serviceAnswer(tag: 10, expected, handleCount: 3, last: true), "The answer has the wrong snapshots.")
            }
        },
        Case("HandleMoveTests.aRefusedRequestMovesNothing") {
            try page { page in
                // One more than a job can have.
                let count = HandleKind.database.perJob + 1
                for _ in 0..<count { try page.ask([], .opens) }
                let open = page.boxes.map { RocBoxU64.value(of: $0) }
                for (tokens, stateful, fault) in [
                    ([open[0], open[0]], 0, WorkFault.handleUnavailable),
                    ([open[0]], 1, .exclusiveInPreparation),
                    (open, 0, .tooManyHandles),
                ] {
                    try page.ask(tokens, .returns, forState: stateful)
                    try page.expectFault(fault)
                    try check(open.allSatisfy { page.table.held($0, as: .database) != nil }, "\(fault) moved a handle.")
                }
                try page.ask([open[0]], .returns)
                try page.ask([open[1], open[0]], .returns)
                try page.expectFault(.handleUnavailable)
                try check(page.table.held(open[1], as: .database) != nil && page.opened == count, "The refusal moved a handle.")
                // An answer that has one twice loses the job, and closes it.
                try page.ask([open[1]], .answersTwice)
                try page.expectFault(.contract)
                try MainLoop.wait { page.opened == count - 1 }
            }
        },
        Case("HandleMoveTests.aMessageWithoutRoomClosesWhatMoved") {
            try page { page in
                @MainActor func isClosed(_ probe: MoveProbe) throws {
                    try page.expectFault(.resourceLimit)
                    try MainLoop.wait { page.opened == 0 }
                    try check(probe.calls == 1 && !probe.closedOnMain, "Closed \(probe.calls) times, on the main thread: \(probe.closedOnMain).")
                }
                @MainActor func file() throws -> UInt64 {
                    let entry = FileEntry(testSize: 7, name: "a.txt")
                    return RocBoxU64.value(of: try require(page.table.mint(entry, as: .file), "Could not hold a file."))
                }

                // The files fill the job's table.
                try page.ask([], .opens)
                let sent = RocBoxU64.value(of: try page.lastBox())
                try page.ask(try (0..<workerHandleCapacity).map { _ in try file() } + [sent], .returns)
                try check(page.table.hasMoved(sent), "The page kept what the job lost.")
                try isClosed(try require(probes.withLock { $0.last }, "The job opened nothing."))

                while page.table.free(of: .file) > 0 { _ = try file() }
                try page.ask([], .opens)
                try isClosed(try require(probes.withLock { $0.last }, "The job opened nothing."))
                try check(probes.withLock { $0.count } == 2, "Another resource opened.")
            }
        },
        Case("HandleMoveTests.answersThatShareATurnLoseNoFile") {
            try page { page in
                let service = try require(page.host.serviceTable[8] as? WorkService, "Missing work service.")
                let job = HandleTable(), entry = FileEntry(testSize: 1, name: "a.txt")
                let boxes = try (0..<workerHandleCapacity).map { _ in try require(job.mint(entry, as: .file), "Could not hold a file.") }
                let tokens = boxes.map { RocBoxU64.value(of: $0) }
                // Each handler drops the files it gets. Together the answers
                // have more than the page can hold, with a few to spare.
                let answers = pageHandleCapacity / workerHandleCapacity + 6
                page.host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let requests = try (1...UInt64(answers)).map { id in
                    page.host.requests.begin(id, kind: 8, handler: nil, allowsUpdates: false)
                    return try require(page.host.request(id), "The request is not in flight.")
                }
                let sent = try requests.map { _ in try require(job.send(tokens), "The files did not leave the job.") }
                var brought: [Int] = []
                page.host.answeringTogether(limit: .max) {
                    for (request, files) in zip(requests, sent) {
                        service.deliverWork(request, [], files)
                        brought.append(MovePage.received.count)
                        for box in MovePage.received { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) }
                        MovePage.received = []
                        // A drop finds the table full of files that nothing holds.
                        if brought.count == pageHandleCapacity / workerHandleCapacity {
                            page.host.deliverFiles(withoutAccessTo: ["host/tests/corpus/todos-declarations.bin"], type: "drop", at: page.host.root)
                        }
                    }
                }
                try check(brought == Array(repeating: workerHandleCapacity, count: answers), "The answers brought these numbers of files: \(brought).")
                try MainLoop.wait { MovePage.received.count == 1 }
                boxes.forEach { job.releaseUnsent($0) }
            }
        },
        Case("HandleMoveTests.anOpenGetsThePlaceOfWhatAnOpenGroupDropped") {
            let kind = HandleKind.database
            let wasGranted = SqliteService.isGranted.exchange(true, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            // The answer comes before the job's question in its pass, or after it.
            for answersFirst in [true, false] {
                try page { page in
                    try check(kind.open == 0 && kind.closing == 0, "Another test left a database open.")
                    let service = try require(page.host.serviceTable[8] as? WorkService, "Missing work service.")
                    let kept = try (0..<kind.perApp).map { _ in try require(page.table.mint(MoveProbe(), as: kind), "No place.") }
                    let job = HandleTable()
                    let file = try require(job.mint(FileEntry(testSize: 1, name: "a.txt"), as: .file), "Could not hold a file.")
                    let sent = try require(job.send([RocBoxU64.value(of: file)]), "The file did not leave the job.")
                    MovePage.lastRequest += 1
                    page.host.requests.begin(MovePage.lastRequest, kind: 8, handler: nil, allowsUpdates: false)
                    let request = try require(page.host.request(MovePage.lastRequest), "The request is not in flight.")
                    // The handler lets a database go, and its group stays open at least
                    // until this returns. The job looks for a place meanwhile.
                    let closed = kind.closed
                    (MovePage.looksWhileOpen, MovePage.closedWhileOpen) = (0, 0)
                    let answer: @MainActor @Sendable () -> Void = {
                        service.deliverWork(request, [], sent)
                        rocDealloc(RocBoxU64.allocation(of: kept[0]), RocBoxU64.alignment)
                        let before = looksForPlace.load(ordering: .acquiring)
                        _ = holdThread { looksForPlace.load(ordering: .acquiring) >= before + 2 }
                        MovePage.looksWhileOpen = looksForPlace.load(ordering: .acquiring) - before
                        MovePage.closedWhileOpen = kind.closed - closed
                    }

                    // The job waits until the main thread can no longer hear it, so
                    // that its question has a known place beside the answer.
                    mayOpen.store(false, ordering: .releasing)
                    let before = looksForPlace.load(ordering: .acquiring), ready = readyToOpen.load(ordering: .acquiring)
                    let asked = page.start([], .opensDatabase)
                    try MainLoop.wait { readyToOpen.load(ordering: .acquiring) > ready }
                    if answersFirst { MainActorFIFO.shared.post(answer) }
                    mayOpen.store(true, ordering: .releasing)
                    try check(holdThread { looksForPlace.load(ordering: .acquiring) > before }, "The job did not look for a place.")
                    if !answersFirst { MainActorFIFO.shared.post(answer) }
                    try MainLoop.wait { page.host.request(asked) == nil }
                    try check(MovePage.looksWhileOpen >= 2 && MovePage.closedWhileOpen == 0,
                              "While the group was open the job looked \(MovePage.looksWhileOpen) times, and \(MovePage.closedWhileOpen) databases closed.")
                    try check(MovePage.received.count == 2 && kind.open == kind.perApp,
                              "The job got no place: \(MovePage.answers), \(kind.open) databases are open.")

                    for box in kept.dropFirst() { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) }
                    for box in MovePage.received { page.drop(box) }
                    job.releaseUnsent(file)
                    try Closes.wait()
                }
            }
        },
        Case("HandleMoveTests.aReloadClosesWhatIsOnItsWay") {
            for answered in [false, true] {
                try page { page in
                    try page.ask([], .opens)
                    let probe = try require(probes.withLock { $0.last }, "The job opened nothing.")
                    let service = try require(page.host.serviceTable[8] as? WorkService, "Missing work service.")
                    service.work.heldAnswers = HeldAnswers()
                    let before = endlessEntered.load(ordering: .acquiring)
                    if !answered { page.start([], .neverEnds) }
                    page.start([RocBoxU64.value(of: try page.lastBox())], .returns)
                    try MainLoop.wait {
                        answered ? service.work.heldAnswers?.count == 1 : endlessEntered.load(ordering: .acquiring) > before
                    }
                    try check(probe.calls == 0, "The resource closed before the reload.")
                    page.host.retire()
                    service.work.heldAnswers = nil
                    // The old page's boxes went with it.
                    MovePage.received = []
                    try Closes.wait()
                    try check(probe.calls == 1 && !probe.closedOnMain && page.opened == 0,
                              "With its answer on the way (\(answered)), the resource closed \(probe.calls) times.")
                }
            }
        },
        // The page and its case are over while the stopped job still allocates.
        Case("HandleMoveTests.aStoppedJobOutlivesItsPage") {
            pageIsOver.store(false, ordering: .releasing)
            struct Seen { weak var worker: WorkerThread? }
            let seen = try page { page in
                let service = try require(page.host.serviceTable[8] as? WorkService, "Missing work service.")
                let before = endlessEntered.load(ordering: .acquiring)
                page.start([], .outlivesPage)
                try MainLoop.wait { endlessEntered.load(ordering: .acquiring) > before }
                let seen = service.work.workers.values.map { Seen(worker: $0) }
                page.host.retire()
                return seen
            }
            try check(seen.count == 1 && seen[0].worker != nil, "The job ended before its page.")
            pageIsOver.store(true, ordering: .releasing)
            try MainLoop.wait { seen[0].worker == nil }
        },
        Case("HandleMoveTests.aPreparationKeepsNoHandleThatMoves") {
            try page { page in
                let id = page.start([], .returns, forState: 0, prepares: true)
                try MainLoop.wait { page.host.request(id) == nil && page.opened == 0 }
                try page.expectFault(.contract)
                try check(probes.withLock { $0.map(\.calls) } == [1], "The refused state did not close what it held.")
            }
        },
        Case("HandleMoveTests.aResourceCanRefuseToLeaveItsJob") {
            try page { page in
                let id = page.start([], .opensForItself)
                try MainLoop.wait { page.host.request(id) == nil && page.opened == 0 }
                try page.expectFault(.contract)
                try check(page.boxes.isEmpty && probes.withLock { $0.map(\.calls) } == [1], "The page got what the job must keep, or it did not close.")
            }
        },
        Case("HandleMoveTests.aDroppedMessageClosesOnce") {
            try page { page in
                /// Send a new resource with a request, end that request, and
                /// expect one close away from the main thread.
                @MainActor func ends(_ what: String, _ end: @MainActor (UInt64, MoveProbe) throws -> Void) throws {
                    try page.ask([], .opens)
                    let probe = try require(probes.withLock { $0.last }, "The job opened nothing.")
                    try end(RocBoxU64.value(of: try page.lastBox()), probe)
                    try MainLoop.wait { page.opened == 0 && page.host.pending.requests == 0 }
                    try Closes.wait()
                    page.drop(try page.lastBox())
                    try Closes.wait()
                    try check(probe.calls == 1 && !probe.closedOnMain, "\(what): closed \(probe.calls) times, on the main thread: \(probe.closedOnMain).")
                }
                @MainActor func runs() throws -> UInt64 {
                    let before = endlessEntered.load(ordering: .acquiring)
                    let id = page.start([], .neverEnds)
                    try MainLoop.wait { endlessEntered.load(ordering: .acquiring) > before }
                    return id
                }

                try ends("Cancelled in the queue") { token, _ in
                    let running = try runs()
                    page.cancel(page.start([token], .returns))
                    page.cancel(running)
                }
                try ends("Timed out in the queue") { token, _ in
                    let running = try runs()
                    let queued = page.start([token], .returns, timeout: 1)
                    try MainLoop.wait { page.host.request(queued) == nil }
                    page.cancel(running)
                }
                try ends("Stopped while it ran") { token, _ in
                    let before = endlessEntered.load(ordering: .acquiring)
                    let running = page.start([token], .neverEnds)
                    try MainLoop.wait { endlessEntered.load(ordering: .acquiring) > before }
                    page.cancel(running)
                }
                try ends("Answered after its cancel") { token, probe in
                    let running = page.start([token], .returns, finish: true)
                    try require(page.host.serviceTable[8] as? WorkService, "Missing work service.").pumpWork()
                    page.cancel(running)
                }
                try ends("Refused a worker") { token, _ in
                    page.cancel(try runs())
                    WorkerThread.refusesStacks = true
                    defer { WorkerThread.refusesStacks = false }
                    let refused = page.start([token], .returns)
                    try MainLoop.wait { page.host.request(refused) == nil }
                }
                try ends("Torn down in the queue") { token, _ in
                    _ = try runs()
                    page.start([token], .returns)
                    page.host.teardownEffects()
                }
            }
        },
    ]

    private static func page<T>(_ body: @MainActor (MovePage) throws -> T) throws -> T {
        registerWorkers()
        MovePage.received = []
        MovePage.answers = []
        MovePage.lastRequest = 0
        probes.withLock { $0 = [] }
        var result: T?
        try ServiceTableTests.recording(configure: {
            $0.workCall = movingStub
            $0.prepareCall = openingPreparation
            $0.handlesCall = { _, _, record, handles in
                MainActor.assumeIsolated {
                    let boxes = handles.elements!.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                    MovePage.received += (0..<handles.length).map { boxes[$0] }
                    MovePage.answers.append(record.bytes)
                    rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
                }
                record.releaseBytes()
            }
        }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 1
            // What an earlier case dropped counts until it has closed.
            try Closes.wait()
            result = try body(MovePage(host: host, openedBefore: HandleKind.database.open))
            for box in MovePage.received { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) }
            MovePage.received = []
        }
        return result!
    }
}

/// What the page's Roc code would do: keep the boxes it gets, and drop them.
@MainActor
private struct MovePage {
    static var received: [UnsafeMutableRawPointer] = []
    static var answers: [[UInt8]] = []
    static var lastRequest: UInt64 = 0
    static var looksWhileOpen = 0, closedWhileOpen = 0
    let host: Host
    let openedBefore: Int

    var table: HandleTable { host.pageHandles }
    var boxes: [UnsafeMutableRawPointer] { Self.received }
    var opened: Int { HandleKind.database.open - openedBefore }
    var lastAnswer: [UInt8]? { Self.answers.last }

    func lastBox() throws -> UnsafeMutableRawPointer { try require(boxes.last, "The page has no handle.") }

    func drop(_ box: UnsafeMutableRawPointer) {
        Self.received.removeAll { $0 == box }
        rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
        host.releaseHandles()
    }

    /// Start a request, and say which one it is.
    @discardableResult
    func start(_ tokens: [UInt64], _ mode: Mode, forState: Int = 0, timeout: UInt32 = 0, finish: Bool = false, prepares: Bool = false) -> UInt64 {
        Self.lastRequest += 1
        let id = Self.lastRequest
        var body: [UInt8] = []
        Wire.putStr(&body, "test")
        Wire.putU32(&body, 1)
        body.append(mode.rawValue)
        Wire.putU32(&body, UInt32(tokens.count))
        for token in tokens where HandleKind.of(token) == .file { Wire.putU64(&body, 0); Wire.putU64(&body, 7) }
        Wire.putU32(&body, timeout)
        Wire.putU32(&body, 0)
        body += [1, finish ? 2 : 1]
        body.append(prepares || forState > 0 ? 1 : 0)
        if prepares || forState > 0 {
            Wire.putStr(&body, "state")
            Wire.putU32(&body, 0)
            Wire.putU32(&body, UInt32(forState))
        }
        host.apply([0] + ServiceTableTests.effect(id, kind: 8, handles: tokens, body: body), layout: false)
        return id
    }

    func cancel(_ id: UInt64) { host.apply([0] + ServiceTableTests.cancel(id), layout: false) }

    /// Run one request to its answer.
    func ask(_ tokens: [UInt64], _ mode: Mode, forState: Int = 0, whileItRuns check: () throws -> Void = {}) throws {
        let id = start(tokens, mode, forState: forState)
        try check()
        try MainLoop.wait { host.request(id) == nil }
    }

    func expectFault(_ fault: WorkFault) throws {
        let frame = try require(ServiceTableTests.received.last, "The request has no answer.")
        try check(frame.bytes == Wire.serviceAnswer(tag: 11, [fault.rawValue], handleCount: 0, last: true), "Expected \(fault), got \(frame.bytes).")
    }
}

private enum Mode: UInt8 { case opens = 1, returns, answersTwice, neverEnds, opensForItself, opensDatabase, outlivesPage }

private final class MoveProbe: ExclusiveResource, Sendable {
    private let closes = Atomic<Int>(0), onMain = Atomic<Bool>(false)
    var calls: Int { closes.load(ordering: .acquiring) }
    var closedOnMain: Bool { onMain.load(ordering: .acquiring) }
    private let stays: Bool

    init(stays: Bool = false) { self.stays = stays }

    func leaveJob() -> Leaving { stays ? .notYet("a test's resource stays") : .leaves }

    func close() {
        if Thread.isMainThread { onMain.store(true, ordering: .releasing) }
        closes.add(1, ordering: .acquiringAndReleasing)
    }
}

// The stub stores a C function pointer and cannot capture these.
private let probes = Mutex<[MoveProbe]>([])
private let endlessEntered = Atomic<Int>(0), looksForPlace = Atomic<Int>(0), readyToOpen = Atomic<Int>(0)
private let mayOpen = Atomic<Bool>(false), pageIsOver = Atomic<Bool>(false)

/// A preparation whose state has a handle that moves.
private func openingPreparation(_ job: RocList, _ handles: RocList) -> PrepareForHost {
    job.releaseBytes()
    let probe = MoveProbe()
    probes.withLock { $0.append(probe) }
    return PrepareForHost(held: WorkerContext.job("test").pointee.thread.table.mint(probe, as: .database), failed: false)
}

private func movingStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    let mode = Mode(rawValue: bytes.elements!.load(fromByteOffset: bytes.length - 1, as: UInt8.self))!
    bytes.releaseBytes()
    if mode == .neverEnds || mode == .outlivesPage {
        endlessEntered.add(1, ordering: .acquiringAndReleasing)
        if mode == .outlivesPage { _ = holdThread { pageIsOver.load(ordering: .acquiring) } }
        runUntilStopped()
    }
    var boxes: [UnsafeMutableRawPointer] = []
    if handles.length > 0 {
        let elements = handles.elements!.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
        boxes = (0..<handles.length).map { elements[$0] }
        rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
    }
    if mode == .opens || mode == .opensForItself {
        let probe = MoveProbe(stays: mode == .opensForItself)
        probes.withLock { $0.append(probe) }
        boxes = [WorkerContext.job("test").pointee.thread.table.mint(probe, as: .database)!]
    }
    if mode == .opensDatabase, let box = openDatabase() { boxes = [box] }
    let tokens = boxes.map { RocBoxU64.value(of: $0) } + (mode == .answersTwice ? boxes.map { RocBoxU64.value(of: $0) } : [])
    // Roc drops the boxes before the host reads the answer.
    for box in Set(boxes) { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) }
    var answer: [UInt8] = []
    Wire.putU32(&answer, UInt32(tokens.count))
    for token in tokens { Wire.putU64(&answer, token) }
    return .ownedBytes(answer)
}

/// Open a database in memory as `Sqlite.roc` does: try again with what the last
/// answer said about the wait.
private func openDatabase() -> UnsafeMutableRawPointer? {
    readyToOpen.add(1, ordering: .acquiringAndReleasing)
    guard holdThread(until: { mayOpen.load(ordering: .acquiring) }) else { return nil }
    var told = [UInt8](repeating: 0, count: 16)
    while true {
        let answer = RocHosted.sqliteHostOpen(.ownedBytes(told + [0]))
        let bytes = answer.bytes
        answer.releaseBytes()
        switch bytes.first {
        case 0:
            looksForPlace.add(2, ordering: .acquiringAndReleasing)
            return RocHosted.sqliteHostBoxed(bytes.dropFirst().reversed().reduce(0) { $0 << 8 | UInt64($1) })
        case SqliteAnswer.noPlaceYet:
            told = Array(bytes.dropFirst())
            looksForPlace.add(1, ordering: .acquiringAndReleasing)
            usleep(1_000)
        default:
            looksForPlace.add(2, ordering: .acquiringAndReleasing)
            return nil
        }
    }
}
