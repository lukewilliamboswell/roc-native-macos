import AppKit
import CommonCrypto
import EngineStub
import Synchronization
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FileServiceTests {
    static let cases: [Case] = heldCases + readCases + panelCases + windowCases + saveCases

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
                try check(entry.contents == (event.readable ? Array("opened".utf8) : nil), "A file \(event.name) read as another version.")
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
            var failure: FileWriter.Failure?
            do throws(FileWriter.Failure) { _ = try FileWriter.save(entry, 0, entry.size, to: GivenFile(withoutAccessTo: destination.path), FileJob()) } catch { failure = error }
            guard case .unreadable = failure else { throw CheckFailure(message: "A changed file was saved.", file: #filePath, line: #line) }
            try check(try Data(contentsOf: destination) == Data("kept".utf8), "A failed save emptied the destination.")
        },
        // Foundation wraps the reason in its own error, and at times in two.
        Case("FileServiceTests.aSaveWithoutAFolderForItsPartSaysWhy") {
            func wrapped(_ error: NSError, _ code: Int) -> NSError {
                NSError(domain: NSCocoaErrorDomain, code: code, userInfo: [NSUnderlyingErrorKey: error])
            }
            let full = wrapped(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), 640)
            let readOnly = wrapped(wrapped(NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS)), 642), 512)
            let statuses = [full, readOnly, NSError(domain: NSCocoaErrorDomain, code: 640)].map { FileWriter.Failure.from($0).saveStatus }
            try check(statuses == [5, 9, 3], "The reasons were read as \(statuses).")
        },
        Case("FileServiceTests.aSaveReplacesTheFileThatWasChosen") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = folder.appendingPathComponent("source"), symbolic = folder.appendingPathComponent("symbolic"),
                hard = folder.appendingPathComponent("hard")
            try Data("first".utf8).write(to: source)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
            try FileManager.default.createSymbolicLink(at: symbolic, withDestinationURL: source)
            try FileManager.default.linkItem(at: source, to: hard)
            let entry = try require(FileEntry.open(source.path).file, "Could not open the file.")
            // Saving onto the open file, or a part of it onto itself, writes
            // a new file, so the app still reads the one that it was given.
            for (destination, length, text) in [(source, 5, "first"), (symbolic, 3, "fir"), (hard, 5, "first")] {
                let name = destination.lastPathComponent
                let saved = try FileWriter.save(entry, 0, UInt64(length), to: GivenFile(withoutAccessTo: destination.path), FileJob())
                try check(try Data(contentsOf: destination) == Data(text.utf8) && saved.size == UInt64(length), "The save onto \(name) is wrong.")
                try check(entry.contents == Array("first".utf8), "The save onto \(name) changed the open file.")
            }
            let link = try FileManager.default.destinationOfSymbolicLink(atPath: symbolic.path)
            let mode = try FileManager.default.attributesOfItem(atPath: source.path)[.posixPermissions] as? Int
            try check(link == source.path && mode == 0o640, "A save replaced a link, or changed the file's permissions.")
            try check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3, "A save left another file behind.")
        },
        // As in the App Sandbox, which lets an app use the chosen path and not its folder.
        Case("FileServiceTests.aSaveNeedsOnlyThePathThatWasChosen") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path) }
            defer { try? allow(0o700); try? FileManager.default.removeItem(at: folder) }
            let old = folder.appendingPathComponent("old"), link = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try Data("old".utf8).write(to: old)
            let entry = try require(FileEntry.open("host/tests/corpus/README.md").file, "Missing test file.")
            try allow(0o300)
            for name in ["old", "new"] {
                let saved = try FileWriter.save(entry, 0, 5, to: GivenFile(withoutAccessTo: folder.path + "/" + name), FileJob())
                try check(saved.isFile(at: folder.path + "/" + name) && saved.size == 5, "The save as \(name) is wrong.")
            }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
            defer { try? FileManager.default.removeItem(at: link) }
            try allow(0)
            var failure: FileWriter.Failure?
            do throws(FileWriter.Failure) { _ = try FileWriter.save(entry, 0, 5, to: GivenFile(withoutAccessTo: link.path), FileJob()) } catch { failure = error }
            try allow(0o700)
            try check(failure?.saveStatus == 9, "A save over a link to a file out of reach answered \(String(describing: failure)).")
            try check(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == old.path, "The save replaced the link.")
            try check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2, "A save left another file behind.")
        },
        // macOS begins the access for each URL that it gives, also of the same file twice.
        Case("FileServiceTests.eachGivenURLIsEndedOnce") {
            let ends = Mutex(0)
            @Sendable func given(_ path: String) -> GivenFile {
                GivenFile(NSURL(fileURLWithPath: path)) { _ in ends.withLock { $0 += 1 } }
            }
            // The main thread hands the call to the queue that closes files.
            @MainActor func ended() -> Int {
                drain(HandleClosing.files)
                return ends.withLock { $0 }
            }
            let path = "host/tests/corpus/todos-declarations.bin"
            var held = FileEntry.open(given(path)).file
            try check(held?.size ?? 0 > 0 && ended() == 0, "A held file lost the use of its path.")
            held = nil
            try check(ended() == 1, "The file that was let go still had its path.")
            if let file = FileEntry.open(path).file {
                do throws(FileWriter.Failure) { _ = try FileWriter.save(file, 0, 5, to: given("host/tests/none/copy.txt"), FileJob()) } catch {}
            }
            try check(ended() == 2, "A save that failed kept its place.")
            // The test's engine lets go of each file that it gets.
            try ServiceTableTests.recording(.files) { host in
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let files = try require(host.fileService, "Missing file service.")
                host.deliverFiles({ [path, path, "host/tests/corpus", "host/tests/none"].map(given) }, type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                let reached = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
                host.deliverFiles({ reached.signal(); gate.wait(); return [given(path)] }, type: "drop", at: host.root)
                reached.wait()
                files.cancelWork(in: host.primaryWindow)
                gate.signal()
                files.filePanels = GivingPanels(path: path, given: given)
                host.apply([0] + FilePanelsModelTests.pick(1, several: true))
                try MainLoop.wait { host.pending.posted == 0 && ServiceTableTests.received.contains { $0.id == 1 } }
            }
            try MainLoop.wait { ended() >= 9 }
            try check(ended() == 9, "A URL was ended more than once.")
        },
        Case("FileServiceTests.lastHolderClosesTheDescriptor") {
            // An earlier case's files can still be closing.
            drain(HandleClosing.files)
            let before = openDescriptors()
            var entries = (0..<100).compactMap { _ in FileEntry.open("host/tests/corpus/todos-declarations.bin").file }
            try check(entries.count == 100 && openDescriptors() == before + 100, "Each held file must hold one descriptor.")
            let gate = DispatchSemaphore(value: 0)
            HandleClosing.files.add { _ in gate.wait() }
            entries.removeAll()
            let held = openDescriptors()
            // Before the check, because the files of other cases close there too.
            gate.signal()
            try check(held == before + 100, "The main thread closed the files itself.")
            drain(HandleClosing.files)
            try check(openDescriptors() == before, "Released files left descriptors open.")
            try check(FileEntry.open("host/tests/corpus").file == nil && openDescriptors() == before,
                      "A folder opened as a file or kept its descriptor.")
        },
        Case("FileServiceTests.selectionOpensOffTheMainThreadAndKeepsItsOrder") {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let gate = DispatchSemaphore(value: 0)
                files.opening.add { _ in gate.wait() }
                let path = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles(withoutAccessTo: [path, path, "host/tests/corpus"], type: "drop", at: host.root)
                host.deliverFiles(withoutAccessTo: [path], type: "drop", at: host.root)
                try check(host.pageHandles.liveCount == 0 && host.pending.posted == 2, "The main thread waited for a file to open.")
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(calls.prefix(count).count { $0 == ROC_TEST_HANDLES } == 2, "Each selection must arrive as one event.")
            }
        },
        Case("FileServiceTests.whatCannotBeOpenedCountsAsRefused") {
            try ServiceTableTests.recording(.files) { host in
                ServiceTableTests.answersOnly = false
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let folder = "host/tests/corpus", file = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles(withoutAccessTo: [folder], type: "drop", at: host.root)
                host.deliverFiles({ [file, folder, "host/tests/none"].map { GivenFile(withoutAccessTo: $0) } + [nil] }, type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                let counts = ServiceTableTests.received.map { Array($0.bytes.prefix(8)) }
                try check(counts == [[0, 0, 0, 0, 1, 0, 0, 0], [1, 0, 0, 0, 3, 0, 0, 0]],
                          "The app was not told of each thing it did not get: \(counts).")
            }
        },
        // Files come first, then folders. A link is the folder that it leads to.
        Case("FileServiceTests.foldersReachOnlyWhatTakesThem") {
            let file = "host/tests/corpus/todos-declarations.bin", folder = "host/tests/corpus"
            let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            try FileManager.default.createDirectory(atPath: place + "/Inside", withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: place) }
            try FileManager.default.createSymbolicLink(atPath: place + "/link", withDestinationPath: place + "/Inside")
            let ends = Mutex(0)
            try ServiceTableTests.recording(.files) { host in
                ServiceTableTests.answersOnly = false
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                host.root.attrs["folders"] = "take"
                host.deliverFiles({
                    [folder, place + "/link", file, "host/tests/none"].map { GivenFile(NSURL(fileURLWithPath: $0)) { _ in ends.withLock { $0 += 1 } } }
                }, type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                let frame = try require(ServiceTableTests.received.first, "No drop arrived.")
                try check(ServiceTableTests.received.count == 1 && frame.handles.map(HandleKind.of) == [.file, .folder, .folder], "The drop came as \(frame.handles.map(HandleKind.of)).")
                var r = Reader(frame.bytes)
                let counts = (r.u32(), r.u32())
                _ = (r.u64(), r.str(), r.str())
                let names = [r.str(), r.str()]
                try check(counts == (3, 1) && names == ["corpus", "Inside"], "The drop says \(counts) and \(names).")
                // Room stays to list them, however many are given.
                drain(HandleClosing.files)
                let held = try (FolderEntry.openCount + 1..<FolderEntry.mostGiven).map { _ in try FolderEntry(GivenFile(withoutAccessTo: folder)) }
                host.deliverFiles(withoutAccessTo: [folder, folder], type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                let last = try require(ServiceTableTests.received.last, "No drop arrived.")
                try check(last.handles.count == 1 && Array(last.bytes.prefix(8)) == [1, 0, 0, 0, 1, 0, 0, 0], "With \(held.count) folders open, a drop gave \(last.handles.count).")
                _ = try require(held.first, "No folder is open.").listing(withHidden: false)
            }
            try MainLoop.wait { ends.withLock { $0 } == 4 }
            // The folders that were held close on this queue, and leave room only then.
            drain(HandleClosing.files)
            let given = [folder, folder, file, file].map { GivenFile(withoutAccessTo: $0) }
            for (folders, taken) in [(0, 0), (1, 1), (9, 2)] {
                let opened = OpenedFiles(given, room: 1, folderRoom: folders, FileJob())
                try check(opened.folders.count == taken && opened.entries.count == 1 && opened.count == 4, "With room for \(folders) folders, \(opened.folders.count) came.")
            }
        },
        Case("FileServiceTests.filesReachANodeWhoseViewIsOutOfSight") {
            try ServiceTableTests.recording(.files) { host in
                ServiceTableTests.answersOnly = false
                let files = try require(host.fileService, "Missing file service.")
                host.apply([0] + AlertTests.elem("ui-file-button", 11, in: 0))
                let button = host.node(11)
                button.listeners["change"] = (handler: 86, kind: 2, policies: 0)
                let gate = DispatchSemaphore(value: 0)
                files.opening.add { _ in gate.wait() }
                host.deliverFiles(withoutAccessTo: ["host/tests/corpus/todos-declarations.bin"], type: "change", at: button)
                // As a tile does when it scrolls away.
                host.releaseTileViews(button)
                try check(button.view == nil, "The button kept its view.")
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ServiceTableTests.received.map(\.id) == [86], "The files were thrown away with the button's view.")
            }
        },
        Case("FileServiceTests.dropFollowsAWaitingGesture") {
            try ServiceTableTests.recording(.files) { host in
                ServiceTableTests.answersOnly = false
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                host.apply([0] + AlertTests.elem("ui-button", 10, in: 0))
                let view = try require(host.node(10).view, "The button has no view."), path = "host/tests/corpus/todos-declarations.bin"
                @MainActor func delivered() -> Int {
                    var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                    let count = roc_test_engine_calls(&calls, calls.count)
                    return calls.prefix(count).count { $0 == ROC_TEST_HANDLES }
                }
                let inFlight = InFlight()
                try require(host.fileService, "Missing file service.").inFlight = inFlight
                func onTheirWay() -> Int { inFlight.active(in: 0..<UInt64.max).count }
                // The request that loads the row of the gesture.
                host.requests.begin(900, kind: 0, handler: nil, allowsUpdates: false)
                host.loads[10] = Set(host.requests.open(since: 0))
                var ran = false
                let gesture = try require(host.keepPlace(of: view) { ran = true }, "The gesture has no place.")
                host.deliverFiles(withoutAccessTo: [path], type: "drop", at: host.root)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(!ran && delivered() == 0, "The dropped file overtook a gesture that waits.")
                try check(onTheirWay() == 1, "Quitting would not wait for the dropped file.")
                host.release(gesture)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ran && delivered() == 1, "The dropped file was lost behind a gesture.")
                try MainLoop.wait { onTheirWay() == 0 }
            }
        },
        Case("FileServiceTests.closingTheWindowStopsOpeningItsFiles") {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                drain(HandleClosing.files)
                let before = openDescriptors()
                let reached = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
                let path = "host/tests/corpus/todos-declarations.bin"
                host.deliverFiles({
                    reached.signal()
                    gate.wait()
                    return [GivenFile(withoutAccessTo: path), GivenFile(withoutAccessTo: path)]
                }, type: "drop", at: host.root)
                reached.wait()
                files.cancelWork(in: host.primaryWindow)
                gate.signal()
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                drain(HandleClosing.files)
                try check(!calls.prefix(count).contains(ROC_TEST_HANDLES) && openDescriptors() == before,
                          "A closed window's files were opened or delivered.")
            }
        },
    ]

    static func sha256(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return digest
    }

    /// The only answer to a request for the digest of one file.
    static func digestAnswer(_ bytes: [UInt8]) -> [UInt8] {
        let firstPlace: [UInt8] = [0, 0, 0, 0], digested: UInt8 = 0
        return Wire.serviceAnswer(tag: 18, firstPlace + [digested] + sha256(bytes), handleCount: 0, last: true)
    }

    private static func writeInPlace(_ text: String, _ path: String) throws {
        let stream = try require(fopen(path, "wb"), "Could not open the file to change it.")
        fputs(text, stream)
        fclose(stream)
    }

    /// The person chooses one file twice in each panel, whose URLs `given` counts.
    private struct GivingPanels: FilePanels {
        let path: String, given: @Sendable (String) -> GivenFile

        func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel {
            let panel = ScriptedFilePanels.Panel(.open(choice), over: window) { chosen($0?.map(given)) }
            MainActorHop.post { panel.choose([path, path]) }
            return panel
        }

        func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
            ScriptedFilePanels().openFolder(over: window, chosen: chosen)
        }

        func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
            ScriptedFilePanels().save(name, over: window, chosen: chosen)
        }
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
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                let token = RocBoxU64.value(of: box)
                @MainActor func digest(_ id: UInt64, start: UInt64) -> [UInt8] {
                    var body: [UInt8] = [1]
                    Wire.putU64(&body, start)
                    Wire.putU64(&body, 2)
                    return ServiceTableTests.effect(id, kind: 13, handles: [token], body: body)
                }

                // Other digests have every place, so neither of these starts yet.
                let gate = DispatchSemaphore(value: 0)
                for _ in 0..<4 { files.digests.add { _ in gate.wait() } }
                host.apply([0] + digest(3, start: 0) + ServiceTableTests.cancel(3) + digest(4, start: 2), layout: false)
                let waiting = files.digests.load.waiting
                for _ in 0..<4 { gate.signal() }
                try check(host.pending.requests == 1, "The cancelled digest kept a claim, or the other digest lacks one.")
                try check(waiting == 1, "The cancelled digest kept its place in the queue.")
                try MainLoop.wait { host.pending.requests == 0 }
                let reply = digestAnswer([3, 4])
                try check(ServiceTableTests.received == [.init(id: 4, bytes: reply)] && host.request(4) == nil,
                          "The cancelled digest answered or kept its flight.")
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
                for _ in 0..<4 { files.digests.add { _ in gate.wait() } }
                host.apply([0] + read(3, token) + read(4, token), layout: false)
                try MainLoop.wait { files.digests.load.waiting == 2 }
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
                    try MainLoop.wait { files.digests.load.running == 1 }
                    host.apply([0] + ServiceTableTests.cancel(3), layout: false)
                    try check(host.request(3) == nil && host.pending.requests == 1 && total.read().mainWake == 0, "A cancelled read was forgotten while its job was still running.")
                }
                try MainLoop.wait { host.pending.requests == 0 }
                try check(total.read().mainWake == 1, "The end of the job did not count.")
            }
        },
        // Asking for a place took a wake, also when the user chooses none.
        Case("FileServiceTests.aSaveThatIsNotWrittenKeepsItsCounts") {
            try recordingFile { host, token, query in
                let files = try require(host.fileService, "Missing file service."), panels = ScriptedFilePanels()
                files.filePanels = panels
                var body: [UInt8] = []
                for number in [0, 4] as [UInt64] { Wire.putU64(&body, number) }
                Wire.putStr(&body, "copy")
                host.apply([0] + ServiceTableTests.effect(3, kind: 65, handles: [token], body: body), layout: false)
                try MainLoop.wait { panels.firstSave != nil }
                panels.firstSave?.cancel(nil)
                try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
                try query("""
                    SELECT group_concat(e.event || ' ' || w.part || ' ' || w.op || ' ' || w.count)
                    FROM request_work AS w JOIN effects AS e ON e.request = w.request AND e.outcome IS NOT NULL
                    """, "completed request main-wake 1,completed request request-bytes 24")
            }
        },
        // Another thread can still hold the work when the quit goes on.
        Case("FileServiceTests.theLastStoreIsCountedBeforeTheQuit") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            let inFlight = InFlight(), stored = StoredFiles(at: (folder, true), counting: inFlight)
            defer { stored.removeTemporary() }
            var held: RequestWork?
            try recordingFile { host, token, query in
                let files = try require(host.fileService, "Missing file service.")
                files.storedFiles = stored
                var body: [UInt8] = []
                for number in [0, 4] as [UInt64] { Wire.putU64(&body, number) }
                Wire.putStr(&body, "k")
                host.apply([0] + ServiceTableTests.effect(3, kind: 61, handles: [token], body: body), layout: false)
                held = host.requests[3]?.work
                host.apply([0] + ServiceTableTests.cancel(3), layout: false)
                let quit = QuitWait(for: inFlight, ask: nil)
                var ended = false
                try check(quit.begin(canStay: false) { _ in ended = true }, "The quit did not wait for the store.")
                try MainLoop.wait { ended }
                try query("SELECT SUM(count) FROM request_work WHERE op = 'file-open'", "1")
                try query("SELECT SUM(count) FROM request_work WHERE op = 'main-wake'", "1")
            }
            try check(held != nil, "The store was not counted.")
        },
        // A bound on one read's counts fails when the file is read twice.
        Case("FileServiceTests.eachReadCounts") {
            try recordingFile { host, token, query in
                let total = RequestCounts()
                host.requests.specWork = total
                for reads in 1...2 {
                    let before = total.read()
                    host.apply([0] + (0..<UInt64(reads)).flatMap { read(3 * UInt64(reads) + $0, token) }, layout: false)
                    try MainLoop.wait { host.pending.requests == 0 }
                    let work = WorkCounters.delta(from: before, to: total.read()), count = Int64(reads)
                    try check(work.fileOpen == 0 && work.fileRead == count && work.fileReadBytes == 4 * count && work.mainWake == count,
                              "\(reads) reads counted \(work.fileOpen) opens, \(work.fileRead) reads, \(work.fileReadBytes) bytes and \(work.mainWake) wakes.")
                }
                try query("SELECT group_concat(op || ' ' || n) FROM (SELECT op, SUM(count) AS n FROM request_work GROUP BY op ORDER BY op)",
                          "file-read 3,file-read-bytes 12,main-wake 3,request-bytes 51")
            }
        },
        Case("FileServiceTests.inputGetsInBeforeManyAnswers") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try Data([1]).write(to: url)
            answered = 0
            try ServiceTableTests.recording(.files, configure: { stub in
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
                for _ in 0..<places { files.digests.add { _ in gate.wait() } }
                var body: [UInt8] = [1]
                for value: UInt64 in [0, 1] { Wire.putU64(&body, value) }
                let count = 40, token = RocBoxU64.value(of: box)
                host.apply([0] + (0..<count).flatMap {
                    ServiceTableTests.effect(UInt64($0 + 1), kind: 13, handles: [token], body: body)
                }, layout: false)
                try check(files.jobsInFlight == count, "The host did not take each request.")
                for _ in 0..<places { gate.signal() }
                drain(files.digests)
                files.queue.sync(flags: .barrier) {}
                let input = MainActorOrderTests.InputPort(ran: { FileServiceTests.answered })
                defer { input.close() }
                input.send()
                try MainLoop.wait { answered == count && input.waited.count == 1 }
                try check(input.waited[0] <= 18, "Input waited for \(input.waited[0]) of \(count) answers.")
            }
        },
    ]

    private static func read(_ id: UInt64, _ token: UInt64) -> [UInt8] {
        var body: [UInt8] = [1]
        for number in [0, 4] as [UInt64] { Wire.putU64(&body, number) }
        return ServiceTableTests.effect(id, kind: 13, handles: [token], body: body)
    }

    /// A page that holds a file of four bytes.
    private static func withFile(_ body: (Host, UInt64) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3, 4]).write(to: url)
        try ServiceTableTests.recording(.files) { host in
            let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
            defer { host.pageHandles.releaseUnsent(box) }
            try body(host, RocBoxU64.value(of: box))
        }
    }

    /// The same page in a recording. `query` gives the text it expects.
    static func recordingFile(_ body: (Host, UInt64, (String, String) throws -> Void) throws -> Void) throws {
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
            try ServiceTableTests.recording(.files) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.elem("ui-file-button", 11, in: 10)
                host.apply(batch)
                let retired = host.node(11)
                retired.listeners["change"] = (handler: 86, kind: 2, policies: 0)
                let path = "host/tests/corpus/todos-declarations.bin"
                host.turnQueue.beginApply()
                host.deliverFiles(withoutAccessTo: [path], type: "change", at: retired)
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
        Case("FileServiceTests.aSavePanelOpensOverTheSheetThatAsked") {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service."), panels = NotedFilePanels(ScriptedFilePanels())
                files.filePanels = panels
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + AlertTests.elem("ui-file-button", 11, in: 10))
                let sheet = try require(host.primaryWindow.drivenSheet?.content, "Missing sheet.")
                try withSaveRequest(host) { save in
                    host.timed(.event, event: QueuedEvent(node: 11, handler: 86, payload: [], sheetID: sheet.sheetID)) { [0] + save }
                    try MainLoop.wait { !panels.saves.isEmpty }
                    try check(panels.saves.map(\.window) == [sheet.window], "The save panel bypassed the sheet that asked for it.")
                    panels.saves[0].panel.cancel(nil)
                    try MainLoop.wait { host.pending.requests == 0 }
                }
            }
        },
        Case("FileServiceTests.aSaveAndAPickShareOneQueue") {
            for saveFirst in [true, false] {
                try ServiceTableTests.recording(.files) { host in
                    let files = try require(host.fileService, "Missing file service."), panels = NotedFilePanels(ScriptedFilePanels())
                    files.filePanels = panels
                    try withSaveRequest(host) { save in
                        let pick = FilePanelsModelTests.pick(saveFirst ? 10 : 8)
                        host.apply([0] + (saveFirst ? save + pick : pick + save))
                        try MainLoop.wait { panels.saves.count + panels.opens.count == 1 && host.pending.posted == 0 }
                        try check(panels.saves.count == (saveFirst ? 1 : 0), "The second panel opened first.")
                        (saveFirst ? panels.saves[0].panel : panels.opens[0].panel).cancel(nil)
                        try MainLoop.wait { panels.saves.count + panels.opens.count == 2 }
                        (saveFirst ? panels.opens[0].panel : panels.saves[0].panel).cancel(nil)
                        try MainLoop.wait { [8, 9, 10].allSatisfy { host.request($0) == nil } }
                    }
                }
            }
        },
        // The one case with AppKit's own panels.
        Case("FileServiceTests.pendingSaveFollowsItsOwner", process: .own) {
            try withNativeFileSheet { host, panels, sheet, openPanel, save in
                let owner = host.primaryWindow
                host.timed(.event, event: QueuedEvent(node: 11, handler: 86, payload: [], sheetID: sheet.sheetID)) {
                    [0] + save + AlertTests.remove(10)
                }
                try waitForPanel("The pending save did not attach to the surviving owner.") { (panels.saves.last?.panel as? NSSavePanel)?.sheetParent === owner.window }
                try check(openPanel.sheetParent == nil && sheet.window.sheets.isEmpty,
                          "Retirement left the sheet's open panel attached.")
                let savePanel = try require(panels.saves.last?.panel, "The save was lost when the sheet closed.")
                savePanel.cancel(nil)
                try waitForPanel("The save panel did not close.") { owner.window.sheets.isEmpty }
            }
        },
    ]

    private static let windowCases: [Case] = [
        Case("FileServiceTests.eachWindowHasItsOwnFilePanel", process: .own) {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                var batch: [UInt8] = [0, 25, 1] + AlertTests.elem("ui-windows", 1, in: 0)
                for window: UInt32 in [10, 20] {
                    batch += AlertTests.elem("ui-window", window, in: 1) + AlertTests.elem("ui-file-button", window + 1, in: window)
                    batch += WindowOwnershipModelTests.listener(window, handler: 90, type: "close-request")
                }
                host.apply(batch)
                try check(host.documentWindows.count == 2, "The test needs two windows.")
                // One window shows the panel of a save.
                let scripted = ScriptedFilePanels(), panels = NotedFilePanels(scripted), entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing file.")
                files.filePanels = panels
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = []
                for number in [0, entry.size] { Wire.putU64(&body, number) }
                Wire.putStr(&body, "copy")
                host.apply([0] + ServiceTableTests.effect(3, kind: 65, handles: [RocBoxU64.value(of: box)], body: body))
                try MainLoop.wait { scripted.firstSave != nil }
                let covered = host.documentWindows.filter(files.hasPanel)
                try check(covered.count == 1, "\(covered.count) windows show the panel of one save.")
                for id: UInt32 in [11, 21] {
                    let button = try require(host.node(id).view as? NSButton, "Missing file button.")
                    try check(button.sendAction(button.action, to: button.target), "The file button lost its target.")
                }
                let free = host.documentWindows.filter { $0 !== covered[0] }
                try check(panels.opens.map(\.window) == free.map(\.window), "A file button heeded the panel of another window, or not its own.")
                files.cancelWork(in: free[0])
                try check(scripted.firstSave != nil, "Closing one window's panels closed another's.")
                files.cancelWork(in: covered[0])
                try check(scripted.firstSave == nil, "The panel stayed on its window.")
                try MainLoop.wait { host.pending.requests == 0 }
            }
        },
    ]

    /// Writes nothing until the gate opens, as a volume that has stopped does.
    private struct StuckDisk: Disk {
        let reached: DispatchSemaphore, gate: DispatchSemaphore

        func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) {
            if name != "." {
                reached.signal()
                gate.wait()
            }
            try SystemDisk().flush(descriptor, name)
        }
    }

    private static let saveCases: [Case] = [
        Case("FileServiceTests.aStuckSaveHoldsNothingBack") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                let timer = FileJobTests.Timer(), panels = ScriptedFilePanels()
                let reached = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
                // When a check fails, the save ends all the same, and no quit of another case waits for it.
                defer { gate.signal() }
                files.inFlight = InFlight()
                files.filePanels = panels
                files.saving = FileJobs(on: DispatchQueue(label: "roc-native-macos.files.test", attributes: .concurrent), places: 1, later: timer.later)
                let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                @MainActor func save(_ id: UInt64, on disk: any Disk) throws {
                    var body: [UInt8] = []
                    Wire.putU64(&body, 0)
                    Wire.putU64(&body, entry.size)
                    Wire.putStr(&body, "\(id)")
                    host.apply([0] + ServiceTableTests.effect(id, kind: 65, handles: [RocBoxU64.value(of: box)], body: body), layout: false)
                    try MainLoop.wait { panels.firstSave != nil }
                    files.saveDisk = disk
                    panels.firstSave?.choose([folder.path + "/\(id)"])
                }
                try save(1, on: StuckDisk(reached: reached, gate: gate))
                // Until it is stuck it moves, and then the first two looks don't find it stalled.
                try check(reached.wait(timeout: .now() + 5) == .success, "The save did not reach the disk.")
                try check(files.hasSaveWork && host.pageHandles.liveCount == 2, "A save did not keep a place for its file.")
                // The page stops waiting, and its place is free at once.
                host.apply([0] + ServiceTableTests.cancel(1), layout: false)
                try check(!files.hasSaveWork && host.pageHandles.liveCount == 1, "A cancelled save still held the page.")
                try save(2, on: SystemDisk())
                for _ in 0..<2 { try timer.fire() }
                try MainLoop.wait { !ServiceTableTests.received.isEmpty }
                let answers = ServiceTableTests.received
                try check(answers.map(\.id) == [2] && answers[0].handles.count == 1, "The next save waited for the stuck one.")
                // The user chose the place, so the file is saved if the volume returns.
                gate.signal()
                try MainLoop.wait { host.pending.requests == 0 }
                try check(try Data(contentsOf: folder.appendingPathComponent("1")).count == Int(entry.size), "A save that the user confirmed was lost.")
                try check(ServiceTableTests.received.count == 1 && host.pageHandles.liveCount == 1, "The cancelled save answered, or kept its place.")
            }
        },
        Case("FileServiceTests.aSaveStoppedInTheMiddleLeavesTheOldFile") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = folder.appendingPathComponent("source"), chosen = folder.appendingPathComponent("chosen")
            try Data(count: 4 * FileService.chunk).write(to: source)
            try Data("old".utf8).write(to: chosen)
            let isOld: @Sendable () -> Bool = {
                (try? Data(contentsOf: chosen)) == Data("old".utf8) && (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) == 2
            }
            // A range is copied a chunk at a time. A process that is gone after the
            // second one leaves the disk as it is seen here.
            let whole = Mutex(false), job = FileJob()
            let entry = try require(FileEntry.open(source.path, read: { descriptor, bytes, count, offset in
                if offset == 2 * FileService.chunk {
                    whole.withLock { $0 = isOld() }
                    job.cancel()
                }
                return pread(descriptor, bytes, count, offset)
            }).file, "Could not open the source.")
            var failure: FileWriter.Failure?
            do throws(FileWriter.Failure) { _ = try FileWriter.save(entry, 0, entry.size - 1, to: GivenFile(withoutAccessTo: chosen.path), job) } catch { failure = error }
            guard case .cancelled = failure else { throw CheckFailure(message: "The save was not stopped.", file: #filePath, line: #line) }
            try check(whole.withLock { $0 }, "The folder showed a file that was still being written.")
            try check(isOld(), "A stopped save changed the old file, or left a part beside it.")
        },
        Case("FileServiceTests.aSaveWithoutRoomAsksNothing") {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing file service.")
                let panels = ScriptedFilePanels()
                files.filePanels = panels
                let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
                var boxes: [UnsafeMutableRawPointer] = []
                while let box = host.pageHandles.mint(entry, as: .file) { boxes.append(box) }
                defer { for box in boxes { host.pageHandles.releaseUnsent(box) } }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, entry.size)
                Wire.putStr(&body, "copy")
                host.apply([0] + ServiceTableTests.effect(1, kind: 65, handles: [RocBoxU64.value(of: boxes[0])], body: body), layout: false)
                try MainLoop.wait { !ServiceTableTests.received.isEmpty }
                try check(ServiceTableTests.received.map(\.bytes) == [Wire.serviceAnswer(tag: 13, [7], handleCount: 0, last: true)] && panels.firstSave == nil,
                          "The user was asked for a place that the app could not use.")
            }
        },
    ]

    /// Open a form sheet and, from its file button, an open panel. `body` also
    /// gets the request that saves a file.
    private static func withNativeFileSheet(
        _ body: (Host, NotedFilePanels, WindowHost, NSOpenPanel, [UInt8]) throws -> Void
    ) throws {
        try ServiceTableTests.recording(.files) { host in
            let owner = host.primaryWindow
            let files = try require(host.fileService, "Missing file service.")
            owner.sheetPresenter = NativeSheets()
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }

            host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + AlertTests.elem("ui-file-button", 11, in: 10)
                + AlertTests.attr("filters", ".csv\naudio", at: 11))
            let sheet = try require(owner.drivenSheet?.content, "Missing sheet.")
            try waitForPanel("The form sheet did not attach.") { owner.window.attachedSheet === sheet.window }
            let picker = try require(host.node(11).view as? NSButton, "Missing file button.")
            let panels = NotedFilePanels(NativeFilePanels())
            files.filePanels = panels
            try check(picker.sendAction(picker.action, to: picker.target), "The file button lost its target.")
            let openPanel = try require(panels.opens.last?.panel as? NSOpenPanel, "The file button did not open its panel.")
            try check(!openPanel.allowsMultipleSelection && FileChoiceTests.types(openPanel) == ["public.comma-separated-values-text", "public.audio"],
                      "The panel does not have the choice of its button.")
            try waitForPanel("The open panel did not attach to its originating sheet.") { openPanel.sheetParent === sheet.window }

            try withSaveRequest(host) { try body(host, panels, sheet, openPanel, $0) }
        }
    }

    /// The request that saves a file of the page.
    private static func withSaveRequest(_ host: Host, _ body: ([UInt8]) throws -> Void) throws {
        let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
        let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save handle.")
        defer { host.pageHandles.releaseUnsent(box) }
        var save: [UInt8] = []
        Wire.putU64(&save, 0)
        Wire.putU64(&save, entry.size)
        Wire.putStr(&save, "Export")
        try body(ServiceTableTests.effect(9, kind: 65, handles: [RocBoxU64.value(of: box)], body: save))
    }

    private static func waitForPanel(_ message: String, until done: () -> Bool) throws {
        do { try MainLoop.wait(until: done) }
        catch { throw CheckFailure(message: message, file: #filePath, line: #line) }
    }
}
