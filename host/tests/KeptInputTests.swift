import EngineStub
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost

/// A preparation's input that the host keeps, and what a preparation that fails
/// leaves behind.
@MainActor
enum KeptInputTests {
    static let cases: [Case] = [
        Case("KeptInputTests.questionsShareOneInput") {
            try withPage(roc_test_ending_preparation) { page in
                let input = Array(repeating: UInt8(7), count: 60_000) + word(ROC_TEST_PREPARES)
                let kept = try require(page.keep(input), "The input was not kept.")
                let resource = try require(page.host.pageHandles.batchResource(kept) as? KeptPreparationInput, "The handle names no input.")
                let first = page.ask(kept), second = page.ask(kept)
                for id in [first, second] {
                    let given = try require(page.service.work.jobs[id]?.prepared, "The question has no preparation.")
                    let isShared = given.input.bytes.withUnsafeBytes { given in resource.bytes.withUnsafeBytes { given.baseAddress == $0.baseAddress } }
                    try check(isShared, "The main thread copied the input for a question.")
                    try check(given.key == PrepKey(name: "prepare", input: .kept(kept)), "The key is not the handle: \(given.key.name).")
                }
                try page.settle()
                try check(page.service.work.counts.prepared == 1 && page.service.work.counts.answered == 2, page.service.updatedJobSummary())
                try check(page.host.pageHandles.liveCount(of: .kept) == 1, "The questions changed the input's handle.")
                page.drop(kept)
                try check(!page.service.isAtRest(), "The page was at rest while a worker let go of the state.")
                try page.settle()
                try check(HandleKind.kept.open == page.openBefore && page.service.work.schedule.view.holders.isEmpty, "The input or its state outlived the last handle.")
            }
        },
        Case("KeptInputTests.eachHandleHasAStateOfItsOwn") {
            try withPage(roc_test_ending_preparation) { page in
                let one = try require(page.keep(word(ROC_TEST_PREPARES)), "The input was not kept.")
                let two = try require(page.keep(word(ROC_TEST_PREPARES)), "The input was not kept.")
                page.ask(one)
                page.ask(two)
                try page.settle()
                try check(page.service.work.counts.prepared == 2, "Two inputs with equal bytes shared a state.")
            }
        },
        Case("KeptInputTests.aPageKeepsNoMoreThanItsLimit") {
            try withPage(roc_test_ending_preparation) { page in
                let kept = try require(page.keep([1], most: 1), "The first input was not kept.")
                try check(page.keep([1], most: 1) == nil && page.lastTag == 194, "The limit did not hold: \(page.lastTag).")
                page.drop(kept)
                try check(page.keep([1], most: 1) != nil, "A dropped input still counted.")
            }
        },
        // The page drops its file, and the kept input still has it.
        Case("KeptInputTests.anInputKeepsItsFiles") {
            try withPage(roc_test_ending_preparation) { page in
                weak var file: FileEntry?
                do {
                    let entry = FileEntry(testSize: 4, name: "kept.txt")
                    file = entry
                    let box = try require(page.host.pageHandles.mint(entry, as: .file), "The page has no room.")
                    let token = RocBoxU64.value(of: box)
                    let kept = try require(page.keep(word(ROC_TEST_PREPARES), files: [token]), "The input was not kept.")
                    rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                    page.host.releaseHandles()
                    try check(file != nil && page.host.pageHandles.liveCount(of: .file) == 0, "The input lost its file.")
                    page.ask(kept)
                    page.ask(kept)
                    try page.settle()
                    try check(page.service.work.counts.answered == 2 && page.service.work.counts.prepared == 1, page.service.updatedJobSummary())
                    page.drop(kept)
                }
                // A worker lets go of the state, and the page's files close on a queue.
                try page.settle()
                Closes.waitForFiles()
                try check(file == nil, "The file outlived the input.")
            }
        },
        Case("KeptInputTests.handlesThatMoveAreNotKept") {
            try withPage(roc_test_ending_preparation) { page in
                let box = try require(page.host.pageHandles.mint(Moving(), as: .database), "The page has no room.")
                try check(page.keep([1], files: [RocBoxU64.value(of: box)]) == nil && page.lastTag == 11, "A handle that moves was kept.")
                try check(page.host.pageHandles.holdsEach(of: [RocBoxU64.value(of: box)]), "The refused handle left the page.")
                rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                page.host.releaseHandles()
            }
        },
        // The jobs that wait get the error that one preparation gave, and a job
        // that comes later prepares again.
        Case("KeptInputTests.aFailureIsForTheJobsThatWait") {
            for isKept in [true, false] {
                try withPage(roc_test_failing_preparation) { page in
                    let kept = isKept ? try require(page.keep(word(0)), "The input was not kept.") : nil
                    @MainActor func ask() { if let kept { page.ask(kept) } else { page.askValue(word(0)) } }
                    for _ in 0..<5 { ask() }
                    try page.settle()
                    let counts = page.service.work.counts
                    try check(counts.prepared == 1 && counts.answered == 5, "Kept \(isKept): \(counts.prepared) preparations, \(page.service.updatedJobSummary())")
                    try check(page.service.work.schedule.view.holders.isEmpty, "A worker kept the error.")
                    ask()
                    try page.settle()
                    try check(page.service.work.counts.prepared == 2, "A later job did not prepare again.")
                }
            }
        },
        // The job that prepared never starts, because its own input has no room.
        Case("KeptInputTests.aFailureGoesWithAJobThatNeverStarts") {
            try withPage(roc_test_failing_preparation) { page in
                let kept = try require(page.keep(word(0)), "The input was not kept.")
                page.ask(kept, padding: 2 << 20, limitMib: 1)
                try page.settle()
                try check(page.lastTag == 11 && page.service.work.counts.lost == 1, page.service.updatedJobSummary())
                page.ask(kept)
                try page.settle()
                try check(page.service.work.counts.prepared == 2, "A later job got the error that the first one left.")
            }
        },
    ]

    private static func word<T: BinaryInteger>(_ value: T) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putU32(&bytes, UInt32(value))
        return bytes
    }

    private static func withPage(_ preparation: @escaping @convention(c) (RocList, RocList) -> PrepareForHost, _ body: (KeepingPage) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        KeepingPage.received = nil
        try ServiceTableTests.recording(configure: {
            $0.prepareCall = preparation
            $0.askCall = roc_test_keeping_job
            $0.handlesCall = { _, _, record, handles in
                MainActor.assumeIsolated {
                    KeepingPage.received = handles.elements!.load(as: UnsafeMutableRawPointer.self)
                    rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
                }
                record.releaseBytes()
            }
        }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 4
            let page = KeepingPage(host: host, service: service)
            try body(page)
            for token in page.boxes.keys { page.drop(token) }
        }
    }
}

private final class Moving: ExclusiveResource {
    func close() {}
}

/// What the page's Roc code would do: keep the boxes it gets, and drop them.
@MainActor
private final class KeepingPage {
    static var received: UnsafeMutableRawPointer?
    let host: Host
    let service: WorkService
    let openBefore = HandleKind.kept.open
    private(set) var boxes: [UInt64: UnsafeMutableRawPointer] = [:]
    private var last: UInt64 = 0

    init(host: Host, service: WorkService) {
        self.host = host
        self.service = service
    }

    var lastTag: UInt16 {
        guard let bytes = ServiceTableTests.received.last?.bytes, bytes.count >= 4 else { return 0 }
        var r = Reader(Array(bytes[2...]))
        return r.u16()
    }

    /// The handle's token, or nil when the input was not kept.
    func keep(_ input: [UInt8], files: [UInt64] = [], most: UInt32 = 8) -> UInt64? {
        var body: [UInt8] = []
        Wire.putU32(&body, most)
        Wire.putU32(&body, UInt32(input.count))
        body += input
        Wire.putU32(&body, UInt32(files.count))
        for token in files where HandleKind.of(token) == .file { Wire.putU64(&body, 0); Wire.putU64(&body, 4) }
        Self.received = nil
        let id = send(185, files, body)
        guard (try? MainLoop.wait { self.host.request(id) == nil }) != nil, let box = Self.received else { return nil }
        let token = RocBoxU64.value(of: box)
        boxes[token] = box
        return token
    }

    @discardableResult
    func ask(_ kept: UInt64, padding: Int = 0, limitMib: UInt32 = 0) -> UInt64 {
        var body = question(Array(repeating: 0, count: padding), limitMib: limitMib)
        body.append(2)
        Wire.putStr(&body, "prepare")
        return send(8, [kept], body)
    }

    func askValue(_ input: [UInt8]) {
        var body = question(input)
        body.append(1)
        Wire.putStr(&body, "prepare")
        Wire.putU32(&body, UInt32(input.count))
        Wire.putU32(&body, 0)
        _ = send(8, [], body)
    }

    func drop(_ token: UInt64) {
        guard let box = boxes.removeValue(forKey: token) else { return }
        rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
        host.releaseHandles()
    }

    func settle(file: StaticString = #filePath, line: UInt = #line) throws {
        do {
            try MainLoop.wait(file: file, line: line) { self.host.pending.isSettled(.all) && self.service.isAtRest() }
        } catch {
            try check(false, "The page waits for \(host.pending.left), \(service.updatedJobSummary()).", file: file, line: line)
        }
    }

    /// The input of the preparation, and then four bytes for the task.
    private func question(_ input: [UInt8], limitMib: UInt32 = 0) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, "ask")
        Wire.putU32(&body, UInt32(input.count + 4))
        body += input + [0, 0, 0, 0]
        Wire.putU32(&body, 0)  // files
        Wire.putU32(&body, 0)  // timeout
        Wire.putU32(&body, limitMib)
        body += [1, 1]  // quit, cancel
        return body
    }

    private func send(_ kind: UInt16, _ handles: [UInt64], _ body: [UInt8]) -> UInt64 {
        last += 1
        host.apply([0] + ServiceTableTests.effect(last, kind: kind, handles: handles, body: body), layout: false)
        return last
    }
}
