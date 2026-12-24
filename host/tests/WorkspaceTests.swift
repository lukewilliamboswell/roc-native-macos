import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
@testable import RocHost
import Synchronization

/// Links and files for other apps, from the engine's commands to an opener that opens nothing.
@MainActor
enum WorkspaceTests {
    /// Keeps each call until the test lets it go.
    private final class Waiting: Opener {
        let gate = DispatchSemaphore(value: 0)
        let calledOnMain = Mutex(false)
        let opened = Mutex([String]())

        func open(_ url: URL, _ done: @escaping @Sendable (Bool) -> Void) {
            calledOnMain.withLock { $0 = $0 || Thread.isMainThread }
            opened.withLock { $0.append((url as NSURL).lastPathComponent ?? "") }
            gate.wait()
            done(true)
        }

        func show(_ files: [URL]) {}
    }

    private struct Desk {
        let host: Host
        let folder: URL
        private(set) var boxes: [UnsafeMutableRawPointer] = []

        init(_ host: Host, _ folder: URL) { (self.host, self.folder) = (host, folder) }

        @MainActor var opener: RecordedOpener {
            get throws { try require((host.serviceTable[228] as? WorkspaceService)?.opener as? RecordedOpener, "A host test could open other apps.") }
        }

        @MainActor mutating func hold(_ entry: FileEntry?) throws -> UInt64 {
            let box = try require(host.pageHandles.mint(try require(entry, "Missing file."), as: .file), "Missing file handle.")
            boxes.append(box)
            return RocBoxU64.value(of: box)
        }

        @MainActor mutating func file(_ name: String) throws -> UInt64 {
            let place = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: place)
            return try hold(FileEntry.open(place.path).file)
        }
    }

    private static func withDesk(_ services: ServiceRegistry? = nil, _ body: (inout Desk) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try ServiceTableTests.recording(services ?? .builtIn) { host in
            var desk = Desk(host, folder)
            defer { for box in desk.boxes { host.pageHandles.releaseUnsent(box) } }
            try body(&desk)
        }
    }

    private static func url(_ id: UInt64, _ text: String) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, text)
        return ServiceTableTests.effect(id, kind: 228, body: body)
    }

    private static func open(_ id: UInt64, _ file: UInt64) -> [UInt8] { ServiceTableTests.effect(id, kind: 229, handles: [file]) }
    private static func show(_ id: UInt64, _ files: [UInt64]) -> [UInt8] { ServiceTableTests.effect(id, kind: 230, handles: files) }

    private static func answer(_ tag: UInt16, _ body: [UInt8] = []) -> [UInt8] { Wire.serviceAnswer(tag: tag, body, handleCount: 0, last: true) }
    private static func failed(_ why: WorkspaceService.Failure) -> [UInt8] { answer(261, [why.rawValue]) }

    /// Apply the commands and wait for what they asked.
    private static func run(_ host: Host, _ commands: [UInt8]) throws -> [ServiceTableTests.Frame] {
        let before = ServiceTableTests.received.count
        host.apply([0] + commands, layout: false)
        try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
        return Array(ServiceTableTests.received.dropFirst(before))
    }

    static let cases: [Case] = [
        Case("WorkspaceTests.onlyAListedSchemeLeaves") {
            try withDesk { desk in
                let host = desk.host, opener = try desk.opener
                try check(try run(host, url(1, "https://example.com/a?b#c")) == [.init(id: 1, bytes: answer(260))], "A URL did not open.")
                try check(try run(host, url(2, "HTTPS://example.com/")) == [.init(id: 2, bytes: answer(260))], "The case of a scheme matters.")
                try check(opener.takeOpened() == ["https://example.com/a?b#c", "HTTPS://example.com/"], "Another URL opened.")
                for (id, text) in [(UInt64(3), "http://example.com/"), (4, "file:///bin/ls"), (5, "FILE:///bin/ls"), (6, "javascript:alert(1)")] {
                    try check(try run(host, url(id, text)) == [.init(id: id, bytes: answer(253))], "\(text) did not answer NotGranted.")
                }
                for (id, text) in [(UInt64(7), "/bin/ls"), (8, ""), (9, "https://exam[ple.com/"), (12, "https:"), (13, "https:foo"), (14, "https:///bin/ls"), (15, "https:file:///bin/ls")] {
                    try check(try run(host, url(id, text)) == [.init(id: id, bytes: failed(.invalidURL))], "\(text) did not answer InvalidUrl.")
                }
                try check(opener.takeOpened().isEmpty, "A refused URL reached another app.")
                opener.failNext()
                try check(try run(host, url(20, "https://example.com/")) == [.init(id: 20, bytes: failed(.notOpened))], "A URL that no app took said nothing.")
                try check(try run(host, url(21, "https://example.com/")) == [.init(id: 21, bytes: answer(260))], "It failed twice.")
            }
        },
        Case("WorkspaceTests.theFileThatIsThereNow") {
            try withDesk { desk in
                let host = desk.host, opener = try desk.opener, folder = desk.folder
                let edited = try desk.file("edited.txt"), moved = try desk.file("old.txt"), replaced = try desk.file("replaced.txt"), gone = try desk.file("gone.txt")
                let safelySaved = try desk.file("safe.txt"), swapped = try desk.file("swapped.txt")
                try Data("other".utf8).write(to: folder.appendingPathComponent("edited.txt"))
                try FileManager.default.moveItem(at: folder.appendingPathComponent("old.txt"), to: folder.appendingPathComponent("new.txt"))
                // Another file takes the old name, and the renamed one is still meant.
                try Data("other".utf8).write(to: folder.appendingPathComponent("old.txt"))
                try Data("other".utf8).write(to: folder.appendingPathComponent("replaced.txt"), options: .atomic)
                try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.txt"))
                // As Mac apps save: a new file takes the place, and the old one goes.
                let draft = folder.appendingPathComponent("draft")
                try Data("other".utf8).write(to: draft)
                _ = try FileManager.default.replaceItemAt(folder.appendingPathComponent("safe.txt"), withItemAt: draft)
                try Data("other".utf8).write(to: draft)
                try check(renamex_np(draft.path, folder.appendingPathComponent("swapped.txt").path, UInt32(RENAME_SWAP)) == 0, "The files did not change places.")
                try FileManager.default.removeItem(at: draft)
                for (id, file, name) in [(UInt64(1), edited, "edited.txt"), (2, moved, "new.txt"), (3, replaced, "replaced.txt"), (6, safelySaved, "safe.txt"), (7, swapped, "swapped.txt")] {
                    try check(try run(host, open(id, file)) == [.init(id: id, bytes: answer(260))], "\(name) did not open.")
                    try check(opener.takeOpened() == [name], "Another file than \(name) opened.")
                }
                try check(try run(host, open(8, gone)) == [.init(id: 8, bytes: failed(.gone))], "A deleted file did not answer FileGone.")
                // A folder in its place is not the file.
                try FileManager.default.createDirectory(at: folder.appendingPathComponent("gone.txt"), withIntermediateDirectories: false)
                try check(try run(host, open(9, gone)) == [.init(id: 9, bytes: failed(.gone))], "A folder opened in place of a file.")
                try check(opener.takeOpened().isEmpty, "A file that is gone opened.")
            }
        },
        Case("WorkspaceTests.finderShowsWhatIsThere") {
            try withDesk { desk in
                let host = desk.host, opener = try desk.opener
                let here = try desk.file("here.txt"), gone = try desk.file("gone.txt")
                try FileManager.default.removeItem(at: desk.folder.appendingPathComponent("gone.txt"))
                let (temporary, stream) = try TempFile.create()
                fclose(OpaquePointer(stream).map { UnsafeMutablePointer<FILE>($0) })
                let built = try desk.hold(FileEntry.open(temporary, name: "built.txt", mime: ""))
                let kept = desk.folder.appendingPathComponent("%6bept")
                try Data("a".utf8).write(to: kept)
                let stored = try desk.hold(FileEntry.open(stored: kept.path, name: "kept", isAppsOwn: true).file)
                try check(try run(host, show(1, [gone, here, built, stored])) == [.init(id: 1, bytes: answer(260, [3, 0]))], "Finder did not say how many are missing.")
                try check(opener.takeShown() == ["here.txt"], "Finder shows other files.")
                try check(try run(host, show(2, [gone, built])) == [.init(id: 2, bytes: failed(.gone))], "Files that are gone did not answer FileGone.")
                try check(try run(host, show(3, [built, stored])) == [.init(id: 3, bytes: failed(.notSaved))], "Files that were never saved did not answer NotSaved.")
                for (id, file) in [(UInt64(4), built), (5, stored)] {
                    try check(try run(host, open(id, file)) == [.init(id: id, bytes: failed(.notSaved))], "A file that the person never had opened.")
                }
                try check(opener.takeShown().isEmpty && opener.takeOpened().isEmpty, "A refused file reached another app.")
            }
        },
        Case("WorkspaceTests.theRecordingHasTheWorkBeforeTheAnswer", process: .own) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            Observe.start(.init(lossless: true, destination: folder.path))
            let capture = try require(Observe.current, "The capture did not start.")
            defer { capture.stop() }
            try withDesk { desk in
                let host = desk.host, opener = try desk.opener, here = try desk.file("here.txt")
                _ = try run(host, url(1, "https://example.com/"))
                _ = try run(host, show(2, [here]))
                opener.failNext()
                try check(try run(host, url(3, "https://example.com/")) == [.init(id: 3, bytes: failed(.notOpened))], "A URL that no app took said nothing.")
            }
            try check(capture.writer.stop() == .complete, "The capture failed to close.")
            let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
            for (id, outcome) in [(UInt64(1), 0), (2, 0), (3, 3)] {
                let steps = try EffectSpanTests.steps(db, of: id)
                try check(steps == "effect 0, startWork 0, post 0, resultPosted \(outcome), resultDelivered \(outcome), complete \(outcome), send 0",
                          "Request \(id) is recorded as \(steps).")
            }
        },
        // macOS can wait for another process in the call.
        Case("WorkspaceTests.theMainThreadGoesOn") {
            let waiting = Waiting()
            try withDesk(serving(waiting)) { desk in
                let host = desk.host, before = ServiceTableTests.received.count
                host.apply([0] + url(1, "https://example.com/1") + url(2, "https://example.com/2"), layout: false)
                try check(host.pending.requests > 0 && ServiceTableTests.received.count == before, "A URL answered before macOS did.")
                try MainLoop.wait { waiting.opened.withLock { $0 } == ["1"] }
                // The second goes on only once the first has hung for a while.
                let jobs = try require(host.serviceTable[228] as? WorkspaceService, "No service.").jobs
                jobs.lookNow()
                jobs.lookNow()
                try MainLoop.wait { waiting.opened.withLock { $0 } == ["1", "2"] }
                // A page that no longer waits loses only the answer.
                host.apply([0] + ServiceTableTests.cancel(2), layout: false)
                waiting.gate.signal()
                waiting.gate.signal()
                try check(try run(host, []) == [.init(id: 1, bytes: answer(260))], "The wrong requests answered.")
                try check(!waiting.calledOnMain.withLock { $0 }, "The main thread called Launch Services.")
            }
        },
        Case("WorkspaceTests.aQuitWaitsForAnOpen") {
            let waiting = Waiting()
            try withDesk(serving(waiting)) { desk in
                let host = desk.host
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0] + url(1, "https://example.com/1"), layout: false)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The app quit before the link opened.")
                try check(host.quitWait.unfinished == "The app is still opening something in another app.", "The person hears \(host.quitWait.unfinished ?? "nothing").")
                waiting.gate.signal()
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true] && waiting.opened.withLock { $0 } == ["1"], "The quit went on with \(replies).")
            }
        },
    ]

    private static func serving(_ opener: any Opener) -> ServiceRegistry {
        var services = ServiceRegistry()
        services.grants = GrantIntegrationTests.all
        services.register { context, _ in WorkspaceService(context, opener: opener) }
        return services
    }
}
