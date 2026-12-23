import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FileServiceTests {
    static let cases: [Case] = heldCases + readCases + panelCases + windowCases

    /// Each disk event happens while the app holds "opened".
    private static let heldCases: [Case] = [
        Case("FileServiceTests.heldFileFollowsTheFileThatWasOpened") {
            typealias Event = (_ path: String, _ other: String) throws -> Void
            let events: [(name: String, act: Event, readable: Bool, moved: Bool)] = [
                ("untouched", { _, _ in }, true, false),
                ("renamed", { path, other in try check(rename(path, other) == 0, "Could not rename.") }, true, true),
                ("replaced", { path, other in
                    try Data("newer!".utf8).write(to: URL(fileURLWithPath: other))
                    try check(rename(other, path) == 0, "Could not replace.")
                }, true, false),
                ("deleted", { path, _ in try check(unlink(path) == 0, "Could not delete.") }, true, false),
                ("changed in place", { path, _ in try writeInPlace("edited", path) }, false, false),
                ("shortened in place", { path, _ in try writeInPlace("e", path) }, false, false),
            ]
            for event in events {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: directory) }
                let path = directory.appendingPathComponent("a.txt").path, other = directory.appendingPathComponent("b.txt").path
                try Data("opened".utf8).write(to: URL(fileURLWithPath: path))
                let entry = try require(FileEntry.open(path).file, "Could not open the file.")
                try event.act(path, other)
                let read = FileService.read(entry, 0, entry.size, tag: 16, FileJob())
                if event.readable {
                    guard case .bytes(let bytes) = read, bytes == [16] + Array("opened".utf8) else {
                        throw CheckFailure(message: "A file \(event.name) did not read as it was opened.", file: #filePath, line: #line)
                    }
                } else {
                    guard case .failed(FileService.unreadable) = read else {
                        throw CheckFailure(message: "A file \(event.name) mixed two versions.", file: #filePath, line: #line)
                    }
                }
                let now = entry.currentPath().map { $0.split(separator: "/").last.map(String.init) ?? "" }
                let expected: String? = event.moved ? "b.txt" : event.name == "untouched" ? "a.txt" : nil
                try check(now == expected, "A file \(event.name) is at \(now ?? "no path").")
            }
        },
        Case("FileServiceTests.changeDuringReadIsUnreadable") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try Data(repeating: 1, count: 2 * FileService.chunk).write(to: url)
            let entry = try require(FileEntry.open(url.path).file, "Could not open the file.")
            var chunks = 0
            let progress = FileService.chunks(entry, 0, entry.size, nil) { _ in
                chunks += 1
                guard chunks == 1, let stream = fopen(url.path, "r+b") else { return }
                fputs("changed", stream)
                fclose(stream)
            }
            try check(chunks == 2 && !progress.isDone, "A read finished across a change to its file.")
        },
        Case("FileServiceTests.aSaveOfAChangedFileKeepsTheDestination") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = folder.appendingPathComponent("source"), destination = folder.appendingPathComponent("destination")
            try Data("first".utf8).write(to: source)
            try Data("kept".utf8).write(to: destination)
            let entry = try require(FileEntry.open(source.path).file, "Could not open the file.")
            let stream = try require(fopen(source.path, "wb"), "Could not rewrite the file.")
            fputs("edited", stream)
            fclose(stream)
            try check(FileService.copy(entry, 0, entry.size, to: destination.path) != nil, "A changed file was saved.")
            try check(try Data(contentsOf: destination) == Data("kept".utf8), "A failed save emptied the destination.")
        },
        Case("FileServiceTests.aSaveOntoTheFileItselfKeepsIt") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = folder.appendingPathComponent("source"), symbolic = folder.appendingPathComponent("symbolic"),
                hard = folder.appendingPathComponent("hard")
            let bytes = Data("first".utf8)
            try bytes.write(to: source)
            try FileManager.default.createSymbolicLink(at: symbolic, withDestinationURL: source)
            try FileManager.default.linkItem(at: source, to: hard)
            let entry = try require(FileEntry.open(source.path).file, "Could not open the file.")
            for destination in [source, symbolic, hard] {
                let name = destination.lastPathComponent
                try check(FileService.copy(entry, 0, entry.size, to: destination.path) == nil, "The whole file was not saved onto \(name).")
                try check(FileService.copy(entry, 1, 2, to: destination.path)?.contains("part of a file") == true, "A part was saved onto \(name).")
                try check(try Data(contentsOf: source) == bytes && entry.isUnchanged, "Saving onto \(name) changed the file.")
            }
        },
        Case("FileServiceTests.lastHolderClosesTheDescriptor") {
            // An earlier case's files can still be closing.
            drain(FileEntry.closing)
            let before = openDescriptors()
            var entries = (0..<100).compactMap { _ in FileEntry.open("host/tests/corpus/todos-declarations.bin").file }
            try check(entries.count == 100 && openDescriptors() == before + 100, "Each held file must hold one descriptor.")
            let gate = DispatchSemaphore(value: 0)
            FileEntry.closing.add { _ in gate.wait() }
            entries.removeAll()
            try check(openDescriptors() == before + 100, "The main thread closed the files itself.")
            gate.signal()
            drain(FileEntry.closing)
            try check(openDescriptors() == before, "Released files left descriptors open.")
            try check(FileEntry.open("host/tests/corpus").file == nil && openDescriptors() == before,
                      "A folder opened as a file or kept its descriptor.")
        },
        Case("FileServiceTests.selectionOpensOffTheMainThreadAndKeepsItsOrder") {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let gate = DispatchSemaphore(value: 0)
                files.opening.add { _ in gate.wait() }
                let path = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles([path, path, "host/tests/corpus"], type: "drop", at: host.root)
                host.deliverFiles([path], type: "drop", at: host.root)
                try check(host.pageHandles.liveCount == 0 && host.pending.posted == 2, "The main thread waited for a file to open.")
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(calls.prefix(count).count { $0 == ROC_TEST_HANDLES } == 2, "Each selection must arrive as one event.")
            }
        },
        Case("FileServiceTests.whatCannotBeOpenedCountsAsRefused") {
            try ServiceTableTests.recording(.core) { host in
                ServiceTableTests.answersOnly = false
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let folder = "host/tests/corpus", file = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles([folder], type: "drop", at: host.root)
                host.deliverFiles({ [file, folder, "host/tests/none", nil] }, type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                let counts = ServiceTableTests.received.map { Array($0.bytes.prefix(8)) }
                try check(counts == [[0, 0, 0, 0, 1, 0, 0, 0], [1, 0, 0, 0, 3, 0, 0, 0]],
                          "The app was not told of each thing it did not get: \(counts).")
            }
        },
        Case("FileServiceTests.filesReachANodeWhoseViewIsOutOfSight") {
            try ServiceTableTests.recording(.core) { host in
                ServiceTableTests.answersOnly = false
                let files = try require(host.fileService, "Missing file service.")
                host.apply([0] + AlertTests.elem("ui-file-button", 11, in: 0))
                let button = host.node(11)
                button.listeners["change"] = (handler: 86, kind: 2, policies: 0)
                let gate = DispatchSemaphore(value: 0)
                files.opening.add { _ in gate.wait() }
                host.deliverFiles(["host/tests/corpus/todos-declarations.bin"], type: "change", at: button)
                // As a tile does when it scrolls away.
                host.releaseTileViews(button)
                try check(button.view == nil, "The button kept its view.")
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ServiceTableTests.received.map(\.id) == [86], "The files were thrown away with the button's view.")
            }
        },
        Case("FileServiceTests.closingTheWindowStopsOpeningItsFiles") {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                drain(FileEntry.closing)
                let before = openDescriptors()
                let reached = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
                let path = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles({
                    reached.signal()
                    gate.wait()
                    return [path, path]
                }, type: "drop", at: host.root)
                reached.wait()
                files.cancelWork(in: host.primaryWindow)
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                drain(FileEntry.closing)
                try check(!calls.prefix(count).contains(ROC_TEST_HANDLES) && openDescriptors() == before,
                          "A closed window's files were opened or delivered.")
            }
        },
    ]

    private static func writeInPlace(_ text: String, _ path: String) throws {
        let stream = try require(fopen(path, "wb"), "Could not open the file to change it.")
        fputs(text, stream)
        fclose(stream)
    }

    /// Wait for the jobs given so far to `jobs`, which has one place.
    private static func drain(_ jobs: FileJobs) {
        let done = DispatchSemaphore(value: 0)
        jobs.add { _ in done.signal() }
        done.wait()
    }

    /// The descriptors on the corpus, whose files these cases open. The rest of
    /// the process opens and closes others meanwhile.
    private static func openDescriptors() -> Int {
        let resolved = realpath("host/tests/corpus", nil)
        defer { free(resolved) }
        guard let resolved else { return 0 }
        let corpus = String(cString: resolved)
        return (0..<Int32(1024)).count { descriptor in
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(MAXPATHLEN)) { path in
                guard fcntl(descriptor, F_GETPATH, path.baseAddress!) != -1 else { return false }
                let name = String(cString: path.baseAddress!)
                return name == corpus || name.hasPrefix(corpus + "/")
            }
        }
    }

    static let uncountedCase = "FileServiceTests.nothingIsCountedUntilSomebodyAsks"

    private static var answered = 0

    private static let readCases: [Case] = [
        Case("FileServiceTests.cancelInBatchAndReuseFileRequest") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let content: [UInt8] = [1, 2, 3, 4]
            try Data(content).write(to: url)
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                let token = RocBoxU64.value(of: box)
                @MainActor func read(start: UInt64) -> [UInt8] {
                    var body: [UInt8] = [1]
                    Wire.putU64(&body, start)
                    Wire.putU64(&body, 2)
                    Wire.putU64(&body, 2)
                    return ServiceTableTests.effect(3, kind: 11, handles: [token], body: body)
                }

                // Other reads have every place, so neither of these starts yet.
                let gate = DispatchSemaphore(value: 0)
                for _ in 0..<4 { files.reads.add { _ in gate.wait() } }
                host.apply([0] + read(start: 0) + ServiceTableTests.cancel(3) + read(start: 2), layout: false)
                let waiting = files.reads.load.waiting
                for _ in 0..<4 { gate.signal() }
                // A read holds two claims, its request's and its job's.
                try check(host.pending.requests == 2, "The cancelled read kept a claim, or the other read lacks one.")
                try check(waiting == 1, "The cancelled read kept its place in the queue.")
                try MainLoop.wait { host.pending.requests == 0 }
                let reply = Wire.serviceAnswer(tag: 16, [3, 4], handleCount: 0, last: true)
                try check(ServiceTableTests.received == [.init(id: 3, bytes: reply)] && host.request(3) == nil,
                          "The cancelled read answered or kept its flight.")
            }
        },
        // Nobody asks for counts in a process of its own.
        Case(uncountedCase, process: .own) {
            try withFile { host, token in
                host.apply([0] + read(3, token), layout: false)
                let flight = try require(host.requests[3], "The read did not start.")
                try check(flight.work == nil && host.requests.countedWork(for: nil) == nil, "A counter was made for nobody.")
                try MainLoop.wait { host.pending.requests == 0 }
            }
        },
        Case("FileServiceTests.aWaitingRequestHasNotStarted") {
            try recordingFile { host, token, query in
                let gate = DispatchSemaphore(value: 0)
                let files = try require(host.fileService, "Missing file service.")
                for _ in 0..<4 { files.reads.add { _ in gate.wait() } }
                host.apply([0] + read(3, token) + read(4, token), layout: false)
                try MainLoop.wait { files.reads.load.waiting == 2 }
                host.apply([0] + ServiceTableTests.cancel(3), layout: false)
                for _ in 0..<4 { gate.signal() }
                try MainLoop.wait { host.pending.requests == 0 }
                try query("SELECT group_concat(event) FROM (SELECT event FROM effects WHERE effect_id=3 ORDER BY id)", "requested,queued,cancelled")
                try query("SELECT group_concat(event) FROM (SELECT event FROM effects WHERE effect_id=4 ORDER BY id)",
                          "requested,queued,started,completed,delivered")
            }
        },
        // A cancel cannot stop a call to the system. The read still counts as
        // pending work until that call has returned.
        Case("FileServiceTests.aCancelledReadIsPendingUntilItStops") {
            try recordingFile { host, token, query in
                let total = RequestCounts(), files = try require(host.fileService, "Missing file service.")
                host.requests.specWork = total
                files.queue.suspend()
                do {
                    defer { files.queue.resume() }
                    host.apply([0] + read(3, token), layout: false)
                    try MainLoop.wait { files.reads.load.running == 1 }
                    host.apply([0] + ServiceTableTests.cancel(3), layout: false)
                    try check(host.request(3) == nil && host.pending.requests == 1 && total.read().mainWake == 0, "A cancelled read was forgotten while its job was still running.")
                }
                try MainLoop.wait { host.pending.requests == 0 }
                try check(total.read().mainWake == 1, "The end of the job did not count.")
            }
        },
        // Nobody writes a save without a panel or a folder. It took a wake to
        // find that out.
        Case("FileServiceTests.aSaveThatIsNotWrittenKeepsItsCounts") {
            try recordingFile { host, token, query in
                host.specSteps = SpecSteps("roc-spec 1")
                defer { host.specSteps = nil }
                var body: [UInt8] = []
                for number in [0, 4] as [UInt64] { Wire.putU64(&body, number) }
                Wire.putStr(&body, "copy")
                host.apply([0] + ServiceTableTests.command(107, handles: [token], body: body), layout: false)
                try MainLoop.wait { host.pending.posted == 0 }
                try query("""
                    SELECT group_concat(e.event || ' ' || w.part || ' ' || w.op || ' ' || w.count)
                    FROM request_work AS w JOIN effects AS e ON e.request = w.request AND e.outcome IS NOT NULL
                    """, "cancelled request main-wake 1")
            }
        },
        // A bound on one read's counts fails when the file is read twice.
        Case("FileServiceTests.eachReadCounts") {
            try recordingFile { host, token, query in
                let total = RequestCounts()
                host.requests.specWork = total
                for reads in 1...2 {
                    let before = total.read()
                    host.apply([0] + (0..<UInt32(reads)).flatMap { read(3 + $0, token) }, layout: false)
                    try MainLoop.wait { host.pending.requests == 0 }
                    let work = WorkCounters.delta(from: before, to: total.read()), count = Int64(reads)
                    try check(work.fileOpen == 0 && work.fileRead == count && work.fileReadBytes == 4 * count && work.mainWake == count,
                              "\(reads) reads counted \(work.fileOpen) opens, \(work.fileRead) reads, \(work.fileReadBytes) bytes and \(work.mainWake) wakes.")
                }
                try query("SELECT group_concat(op || ' ' || n) FROM (SELECT op, SUM(count) AS n FROM request_work GROUP BY op ORDER BY op)",
                          "file-read 3,file-read-bytes 12,main-wake 3")
            }
        },
        Case("FileServiceTests.inputGetsInBeforeManyAnswers") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try Data([1]).write(to: url)
            answered = 0
            try ServiceTableTests.recording(.core, configure: { stub in
                stub.eventCall = { _, _, payload in
                    // Longer turns only mean fewer answers in a pass.
                    usleep(1000)
                    MainActor.assumeIsolated { FileServiceTests.answered += 1 }
                    payload.releaseBytes()
                }
            }) { host in
                let files = try require(host.fileService, "Missing file service.")
                let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                // Hold every place, so that all the answers are ready at once.
                let gate = DispatchSemaphore(value: 0), places = 4
                for _ in 0..<places { files.reads.add { _ in gate.wait() } }
                var submitted = 0
                files.didSubmitRead = { _ in submitted += 1 }
                var body: [UInt8] = [1]
                for value: UInt64 in [0, 1, 1] { Wire.putU64(&body, value) }
                let count = 40, token = RocBoxU64.value(of: box)
                host.apply([0] + (0..<count).flatMap {
                    ServiceTableTests.effect(UInt32($0 + 1), kind: 11, handles: [token], body: body)
                }, layout: false)
                try MainLoop.wait { submitted == count }
                for _ in 0..<places { gate.signal() }
                drain(files.reads)
                files.queue.sync(flags: .barrier) {}
                let input = MainActorOrderTests.InputPort(ran: { FileServiceTests.answered })
                defer { input.close() }
                input.send()
                try MainLoop.wait { answered == count && input.waited.count == 1 }
                try check(input.waited[0] <= 18, "Input waited for \(input.waited[0]) of \(count) answers.")
            }
        },
    ]

    private static func read(_ id: UInt32, _ token: UInt64) -> [UInt8] {
        var body: [UInt8] = [1]
        for number in [0, 4, 4] as [UInt64] { Wire.putU64(&body, number) }
        return ServiceTableTests.effect(id, kind: 11, handles: [token], body: body)
    }

    /// A page that holds a file of four bytes.
    private static func withFile(_ body: (Host, UInt64) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3, 4]).write(to: url)
        try ServiceTableTests.recording(.core) { host in
            let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
            defer { host.pageHandles.releaseUnsent(box) }
            try body(host, RocBoxU64.value(of: box))
        }
    }

    /// The same page in a recording. `query` gives the text it expects.
    private static func recordingFile(_ body: (Host, UInt64, (String, String) throws -> Void) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".db").path
        let session = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
        defer {
            session.writer.stop()
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        var expected: [(sql: String, text: String)] = []
        try session.withTestRecording {
            try withFile { host, token in try body(host, token) { expected.append(($0, $1)) } }
        }
        try check(session.writer.stop() == .complete, "The recording failed.")
        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
        for (sql, text) in expected {
            let statement = try db.prepare(sql)
            let found = try statement.step() ? statement.text(0) ?? "" : ""
            try check(found == text, "\(sql) gave \(found).")
        }
    }

    private static let panelCases: [Case] = [
        Case("FileServiceTests.retiredSheetDropsDeferredFilesBeforeSendingHandles") {
            try ServiceTableTests.recording(.core) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.elem("ui-file-button", 11, in: 10)
                host.apply(batch)
                let retired = host.node(11)
                retired.listeners["change"] = (handler: 86, kind: 2, policies: 0)
                let path = "host/tests/corpus/todos-declarations.bin"
                host.turnQueue.beginApply()
                host.deliverFiles([path], type: "change", at: retired)
                host.turnQueue.endApply()
                host.apply([0] + AlertTests.remove(10))
                // Retain the old node and reuse its engine ID before the
                // posted retry runs. The original view is no longer mounted.
                host.apply(batch)
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(!calls.prefix(count).contains(ROC_TEST_HANDLES),
                          "A file callback sent handles from a retired sheet to the replacement.")
                try check(host.node(11) !== retired, "The test did not reuse the file button's engine ID.")
            }
        },
        Case("FileServiceTests.nativeFilePanelsUseTheirOrigin", process: .own) {
            try withNativeFileSheet { host, files, sheet, openPanel, save in
                try check(host.primaryWindow.window.attachedSheet === sheet.window, "The open panel bypassed its originating sheet.")
                var saving: NSSavePanel?
                files.didShowSavePanel = { saving = $0 }
                openPanel.cancel(nil)
                try waitForPanel("The open panel did not close.") { sheet.window.sheets.isEmpty }
                host.timed(.event, event: QueuedEvent(node: 11, handler: 86, payload: [], sheetID: sheet.sheetID)) { [0] + save }
                try waitForPanel("The save panel did not attach to its originating sheet.") { saving?.sheetParent === sheet.window }
                saving?.cancel(nil)
                try waitForPanel("The save panel did not close.") { sheet.window.sheets.isEmpty }
            }
        },
        Case("FileServiceTests.pendingSaveFollowsItsOwner", process: .own) {
            try withNativeFileSheet { host, files, sheet, openPanel, save in
                let owner = host.primaryWindow
                var saving: NSSavePanel?
                files.didShowSavePanel = { saving = $0 }
                host.timed(.event, event: QueuedEvent(node: 11, handler: 86, payload: [], sheetID: sheet.sheetID)) {
                    [0] + save + AlertTests.remove(10)
                }
                try waitForPanel("The pending save did not attach to the surviving owner.") { saving?.sheetParent === owner.window }
                try check(openPanel.sheetParent == nil && sheet.window.sheets.isEmpty,
                          "Retirement left the sheet's open panel attached.")
                let savePanel = try require(saving, "The save was lost when the sheet closed.")
                savePanel.cancel(nil)
                try waitForPanel("The save panel did not close.") { owner.window.sheets.isEmpty }
            }
        },
    ]

    private static let windowCases: [Case] = [
        Case("FileServiceTests.eachWindowHasItsOwnFilePanel", process: .own) {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                var batch: [UInt8] = [0, 25, 1] + AlertTests.elem("ui-windows", 1, in: 0)
                for window: UInt32 in [10, 20] {
                    batch += AlertTests.elem("ui-window", window, in: 1) + AlertTests.elem("ui-file-button", window + 1, in: window)
                    batch += WindowOwnershipModelTests.listener(window, handler: 90, type: "close-request")
                }
                host.apply(batch)
                try check(host.documentWindows.count == 2, "The test needs two windows.")
                var panels: [NSOpenPanel] = []
                files.didShowOpenPanel = { panels.append($0) }
                for id: UInt32 in [11, 21, 11] {
                    let button = try require(host.node(id).view as? NSButton, "Missing file button.")
                    try check(button.sendAction(button.action, to: button.target), "The file button lost its target.")
                }
                try check(panels.count == 2, "Two windows showed \(panels.count) file panels.")
                let windows = host.documentWindows.map(\.window)
                try waitForPanel("A panel did not attach to its own window.") {
                    zip(panels, windows).allSatisfy { $0.sheetParent === $1 }
                }
                // Closing one leaves the other.
                files.cancelWork(in: host.documentWindows[0])
                try waitForPanel("The first panel did not close.") { panels[0].sheetParent == nil }
                try check(panels[1].sheetParent === windows[1], "Closing one window's panel closed another's.")
                panels[1].cancel(nil)
                try waitForPanel("The second panel did not close.") { panels[1].sheetParent == nil }
            }
        },
    ]

    /// Open a form sheet and, from its file button, an open panel. `body` also
    /// gets the command that saves a file.
    private static func withNativeFileSheet(
        _ body: (Host, FileService, WindowHost, NSOpenPanel, [UInt8]) throws -> Void
    ) throws {
        try ServiceTableTests.recording(.core) { host in
            let owner = host.primaryWindow
            let files = try require(host.fileService, "Missing file service.")
            owner.showsNativeSheetsForTests = true
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }

            host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + AlertTests.elem("ui-file-button", 11, in: 10))
            let sheet = try require(owner.drivenSheet?.content, "Missing sheet.")
            try waitForPanel("The form sheet did not attach.") { owner.window.attachedSheet === sheet.window }
            let picker = try require(host.node(11).view as? NSButton, "Missing file button.")
            var opening: NSOpenPanel?
            files.didShowOpenPanel = { opening = $0 }
            try check(picker.sendAction(picker.action, to: picker.target), "The file button lost its target.")
            let openPanel = try require(opening, "The file button did not open its panel.")
            try waitForPanel("The open panel did not attach to its originating sheet.") { openPanel.sheetParent === sheet.window }

            let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save handle.")
            defer { host.pageHandles.releaseUnsent(box) }
            var save: [UInt8] = []
            Wire.putU64(&save, 0)
            Wire.putU64(&save, entry.size)
            Wire.putStr(&save, "Export")
            try body(host, files, sheet, openPanel, ServiceTableTests.command(107, handles: [RocBoxU64.value(of: box)], body: save))
        }
    }

    private static func waitForPanel(_ message: String, until done: () -> Bool) throws {
        do { try MainLoop.wait(until: done) }
        catch { throw CheckFailure(message: message, file: #filePath, line: #line) }
    }
}
