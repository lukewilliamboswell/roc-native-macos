import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FileServiceTests {
    static let cases: [Case] = heldCases + readCases + panelCases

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
        Case("FileServiceTests.closingTheWindowStopsOpeningItsFiles") {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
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

    private static func openDescriptors() -> Int { (0..<Int32(1024)).count { fcntl($0, F_GETFD) != -1 } }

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

                var submitted: [UInt64] = []
                files.didSubmitRead = { submitted.append($0.sequence) }
                host.apply([0] + read(start: 0) + ServiceTableTests.cancel(3) + read(start: 2), layout: false)
                try check(host.pending.requests == 1, "Reusing the ID leaked or undercounted a pending claim.")
                try MainLoop.wait { host.pending.requests == 0 }
                let reply = Wire.serviceAnswer(tag: 16, [3, 4], handleCount: 0, last: true)
                try check(submitted == [2] && ServiceTableTests.received == [.init(id: 3, bytes: reply)] && host.request(3) == nil,
                          "The cancelled read started on the file queue, answered, or kept its flight.")
            }
        },
    ]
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
