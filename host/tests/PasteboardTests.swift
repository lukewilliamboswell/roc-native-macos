import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
import Synchronization
@testable import RocHost

/// Copies, from the engine's commands to a pasteboard of the test's own.
@MainActor
enum PasteboardTests {
    /// The smallest picture that a decoder takes: one grey point.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNoAAAAggCBd81ytgAAAABJRU5ErkJggg==")!

    private final class Refusing: RocHost.Pasteboard {
        let board: any RocHost.Pasteboard
        init(board: any RocHost.Pasteboard) { self.board = board }
        var changeCount: Int { board.changeCount }
        func clearContents() -> Int { board.clearContents() }
        func releaseGlobally() { board.releaseGlobally() }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool { false }
        var types: [NSPasteboard.PasteboardType]? { board.types }
        var pasteboardItems: [NSPasteboardItem]? { board.pasteboardItems }
        func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [Any]? { board.readObjects(forClasses: classes, options: options) }
        func string(forType type: NSPasteboard.PasteboardType) -> String? { board.string(forType: type) }
    }

    private struct Copies {
        let host: Host
        let board: NSPasteboard
        let folder: URL
        private(set) var boxes: [UnsafeMutableRawPointer] = []

        init(_ host: Host, _ board: NSPasteboard, _ folder: URL) { (self.host, self.board, self.folder) = (host, board, folder) }

        @MainActor mutating func hold(_ entry: FileEntry?) throws -> UInt64 {
            let box = try require(host.pageHandles.mint(try require(entry, "Missing file."), as: .file), "Missing file handle.")
            boxes.append(box)
            return RocBoxU64.value(of: box)
        }

        @MainActor mutating func file(_ name: String, _ contents: Data) throws -> UInt64 {
            let url = folder.appendingPathComponent(name)
            try contents.write(to: url)
            return try hold(FileEntry.open(url.path).file)
        }
    }

    /// How often a page copies again, and what it said to that.
    private static let last: UInt64 = 40
    private static var replies: [RocList] = []

    private static func text(_ id: UInt64, _ text: String, html: String? = nil) -> [UInt8] {
        ServiceTableTests.effect(id, kind: 19, body: textBody(text, html: html))
    }

    private static func textBody(_ text: String, html: String? = nil) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, text)
        body.append(html == nil ? 0 : 1)
        if let html { Wire.putStr(&body, html) }
        return body
    }

    private static func pictureBody(_ length: Int) -> [UInt8] {
        var body: [UInt8] = [1]
        for number in [0, UInt64(length)] { Wire.putU64(&body, number) }
        return body
    }

    private static func picture(_ id: UInt64, _ token: UInt64, _ length: Int = png.count) -> [UInt8] {
        ServiceTableTests.effect(id, kind: 64, handles: [token], body: pictureBody(length))
    }

    private static func files(_ id: UInt64, _ tokens: [UInt64]) -> [UInt8] { ServiceTableTests.effect(id, kind: 261, handles: tokens) }

    private static let done = Wire.serviceAnswer(tag: 265, [], handleCount: 0, last: true)
    private static func failed(_ why: PasteboardService.Failure) -> [UInt8] {
        Wire.serviceAnswer(tag: 266, [why.code], handleCount: 0, last: true)
    }

    private static func withCopies(configure: @escaping (inout EngineStubResults) -> Void = { _ in }, _ body: (inout Copies) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = Clipboard.ownBoard()
        defer { board.releaseGlobally() }
        try ServiceTableTests.recording(configure: configure) { host in
            host.clipboard = Clipboard(board)
            var copies = Copies(host, board, folder)
            defer { for box in copies.boxes { host.pageHandles.releaseUnsent(box) } }
            try body(&copies)
        }
    }

    /// Apply the commands and wait for what they asked.
    private static func run(_ host: Host, _ commands: [UInt8]) throws -> [ServiceTableTests.Frame] {
        let before = ServiceTableTests.received.count
        host.apply([0] + commands, layout: false)
        try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
        return Array(ServiceTableTests.received.dropFirst(before))
    }

    /// Keep every read back while `body` runs, then let them go and wait.
    private static func whileReadsWait(_ host: Host, _ body: () throws -> Void) throws {
        let reads = try require(host.fileService, "Missing file service.").reads, gate = DispatchSemaphore(value: 0)
        for _ in 0..<4 { reads.add { _ in gate.wait() } }
        defer { for _ in 0..<4 { gate.signal() } }
        try body()
    }

    static let cases: [Case] = [
        Case("PasteboardTests.readsFilesInParts") { try readsFilesInParts() },
        Case("PasteboardTests.readsADropWhole") { try readsADropWhole() },
        Case("PasteboardTests.picturesBecomeFiles") { try picturesBecomeFiles() },
        Case("PasteboardTests.picturesOverALimitAreRefused") { try picturesOverALimitAreRefused() },
        Case("PasteboardTests.accessLastsAsLongAsTheCopy") { try accessLastsAsLongAsTheCopy() },
        Case("PasteboardTests.eachCopyIsThere") {
            try withCopies { copies in
                let host = copies.host, board = copies.board
                host.apply([0] + text(1, "Tee ✓"), layout: false)
                try check(board.string(forType: .string) == "Tee ✓", "The text came after the turn that copied it.")
                try check(try run(host, []) == [.init(id: 1, bytes: done)], "The copy of a text did not answer.")

                try check(try run(host, text(2, "Tee ✓", html: "<b>Tee ✓</b>")) == [.init(id: 2, bytes: done)], "The copy of HTML did not answer.")
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
                try check(view.readSelection(from: board, type: .html) && view.string == "Tee ✓", "The HTML pastes as \(view.string).")
                try check(board.string(forType: .string) == "Tee ✓", "The HTML has no plain form.")

                let file = try copies.file("point.png", png), other = try copies.file("a b.txt", Data("a".utf8))
                try check(try run(host, picture(3, file)) == [.init(id: 3, bytes: done)], "The copy of a picture did not answer.")
                try check(board.data(forType: .png) == png && board.string(forType: .string) == nil, "The clipboard has another picture.")
                try check(board.data(forType: .tiff) != nil, "macOS gives no TIFF of a PNG.")

                try check(try run(host, files(4, [file, other])) == [.init(id: 4, bytes: done)], "The copy of files did not answer.")
                let found = (board.readObjects(forClasses: [NSURL.self]) as? [NSURL] ?? []).compactMap { $0.path }
                try check(found.map { URL(fileURLWithPath: $0).lastPathComponent } == ["point.png", "a b.txt"], "The clipboard has the files \(found).")
            }
        },
        // The specs of a run start their apps together, and each ends when it is done.
        Case("PasteboardTests.boardsMadeAtOnceAreApart") {
            let names = Mutex<[String]>([]), start = DispatchTime.now().uptimeNanoseconds + 1_000_000
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                for moment in 0..<50 {
                    while DispatchTime.now().uptimeNanoseconds < start + UInt64(moment) * 200_000 {}
                    let board = Clipboard.ownBoard()
                    names.withLock { $0.append(board.name.rawValue) }
                    board.releaseGlobally()
                }
            }
            let made = names.withLock { $0 }
            try check(Set(made).count == 200, "\(made.count - Set(made).count) of \(made.count) pasteboards have the name of another.")
        },
        // A spec that finds its clipboard empty says with this whether another process emptied it.
        Case("PasteboardTests.aChangeByAnotherShowsInTheState") {
            let board = Clipboard.ownBoard(), clipboard = Clipboard(board), name = board.name.rawValue
            defer { board.releaseGlobally() }
            let before = board.changeCount
            try check(PasteboardService.state(of: board, clipboard) == "board \(name) - \(before)", "A state without a copy names one.")
            try check(clipboard.put(["ours" as NSString], for: clipboard.ask()) == .written, "The copy was refused.")
            let count = board.changeCount
            try check(PasteboardService.state(of: board, clipboard) == "board \(name) \(count) \(count)", "The app's own copy counts as another's change.")
            NSPasteboard(name: board.name).clearContents()
            try check(PasteboardService.state(of: board, clipboard) == "board \(name) \(count) \(count + 1)", "Another's change does not show.")
        },
        Case("PasteboardTests.whatCannotBeCopiedChangesNothing") {
            try withCopies { copies in
                let host = copies.host, board = copies.board
                _ = try run(host, text(1, "kept"))
                let words = try copies.file("words.png", Data("not a picture".utf8))
                let changed = try copies.file("changed.png", png)
                try Data("other".utf8).write(to: copies.folder.appendingPathComponent("changed.png"))
                let gone = try copies.file("gone.txt", Data("a".utf8))
                try FileManager.default.removeItem(at: copies.folder.appendingPathComponent("gone.txt"))
                let (temporary, stream) = try TempFile.create()
                fclose(OpaquePointer(stream).map { UnsafeMutablePointer<FILE>($0) })
                let built = try copies.hold(FileEntry.open(temporary, name: "built.txt", mime: ""))
                let kept = copies.folder.appendingPathComponent("%6bept")
                try Data("a".utf8).write(to: kept)
                let stored = try copies.hold(FileEntry.open(stored: kept.path, name: "kept", isAppsOwn: true).file)
                for (id, copy, why) in [(UInt64(2), picture(2, words, 13), PasteboardService.Failure.notAPicture), (3, picture(3, changed), .unreadable),
                                        (4, files(4, [words, gone]), .gone), (5, files(5, [words, built]), .notSaved), (6, files(6, [stored]), .notSaved)] {
                    try check(try run(host, copy) == [.init(id: id, bytes: failed(why))], "Copy \(id) did not answer \(why).")
                    try check(board.string(forType: .string) == "kept", "Copy \(id) failed and took what was there.")
                }
                let scripted = ScriptedPasteboard(board)
                scripted.refusesNext = true
                host.clipboard = Clipboard(scripted)
                try check(try run(host, text(7, "no")) == [.init(id: 7, bytes: failed(.unavailable))], "A pasteboard that refused did not answer.")
                try check(try run(host, text(8, "yes")) == [.init(id: 8, bytes: done)] && board.string(forType: .string) == "yes", "It refused twice.")
            }
        },
        Case("PasteboardTests.cancellingDropsOnlyTheAnswer") {
            try withCopies { copies in
                let host = copies.host, file = try copies.file("point.png", png)
                try check(try run(host, text(1, "copied") + ServiceTableTests.cancel(1)).isEmpty, "A cancelled text answered.")
                try check(copies.board.string(forType: .string) == "copied", "A cancelled text is not on the clipboard.")
                try check(try run(host, picture(2, file) + ServiceTableTests.cancel(2)).isEmpty, "A cancelled picture answered.")
                try check(copies.board.data(forType: .png) == png, "A cancelled picture is not on the clipboard.")
            }
        },
        // A copy that takes long never takes the place of a later one, and does when the later one fails.
        Case("PasteboardTests.aLaterCopyStays") {
            try withCopies { copies in
                let host = copies.host, board = copies.board
                let file = try copies.file("point.png", png), words = try copies.file("words.txt", Data("words".utf8))
                try whileReadsWait(host) {
                    host.apply([0] + picture(1, file) + text(2, "cut"), layout: false)
                    try check(board.string(forType: .string) == "cut", "A text waited for a picture.")
                }
                try check(try run(host, []).contains(.init(id: 1, bytes: failed(.overtaken))), "The picture did not say that it was replaced.")
                try check(board.string(forType: .string) == "cut", "An older picture took the place of a text.")

                try whileReadsWait(host) {
                    host.apply([0] + files(3, [words]), layout: false)
                    board.clearContents()
                    board.setString("from another app", forType: .string)
                }
                try check(try run(host, []) == [.init(id: 3, bytes: failed(.overtaken))] && board.string(forType: .string) == "from another app",
                          "Files took the place of what another app copied.")

                // Whichever is read first, the later one is there at the end.
                let slow = try run(host, files(6, [words]) + picture(7, file))
                try check(slow.contains(.init(id: 7, bytes: done)) && board.data(forType: .png) == png, "The later of two slow copies is not there.")

                let scripted = ScriptedPasteboard(board)
                host.clipboard = Clipboard(scripted)
                try whileReadsWait(host) {
                    scripted.refusesNext = true
                    host.apply([0] + files(8, [words]) + text(9, "no"), layout: false)
                }
                try check(try run(host, []).contains(.init(id: 8, bytes: done)), "A later copy that the pasteboard refused left it empty.")

                let both = try run(host, picture(10, file) + picture(11, words, 5))
                try check(Set(both.map(\.id)) == [10, 11] && both.contains(.init(id: 10, bytes: done)) && board.data(forType: .png) == png,
                          "A later copy that failed took the earlier one with it.")
            }
        },
        // The first is read, and then finds that the clipboard has something newer.
        Case("PasteboardTests.theRecordingSaysThatACopyFailed", process: .own) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            Observe.start(.init(lossless: true, destination: folder.path))
            let capture = try require(Observe.current, "The capture did not start.")
            defer { capture.stop() }
            try withCopies { copies in
                let host = copies.host
                let file = try copies.file("point.png", png), words = try copies.file("words.txt", Data("words".utf8))
                try whileReadsWait(host) { host.apply([0] + picture(1, file) + text(2, "newer"), layout: false) }
                try check(try run(host, []).contains(.init(id: 1, bytes: failed(.overtaken))), "The picture did not say that it was replaced.")
                try check(try run(host, picture(3, words, 5)) == [.init(id: 3, bytes: failed(.notAPicture))], "A text was copied as a picture.")
            }
            try check(capture.writer.stop() == .complete, "The capture failed to close.")
            let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
            for (id, read) in [(UInt64(1), 0), (3, 3)] {
                let steps = try EffectSpanTests.steps(db, of: id)
                try check(steps == "effect 0, startWork 0, post 0, resultPosted \(read), resultDelivered \(read), complete 3, send 0", "Copy \(id) is recorded as \(steps).")
            }
        },
        Case("PasteboardTests.aCopyThatWaitedIsAsOldAsItsPost") {
            try withCopies { copies in
                let host = copies.host, board = copies.board, file = try copies.file("point.png", png)
                host.apply([0] + WaitingRequestsTests.wait(1, kind: 64, handles: [file], body: pictureBody(png.count))
                    + WaitingRequestsTests.wait(2, kind: 19, body: textBody("cut")), layout: false)
                board.clearContents()
                board.setString("from another app", forType: .string)
                try check(try run(host, WaitingRequestsTests.send(1, as: 9)) == [.init(id: 9, bytes: failed(.overtaken))], "The picture is as new as its slot.")
                // A Cut keeps its rows then.
                try check(try run(host, WaitingRequestsTests.send(2, as: 10)) == [.init(id: 10, bytes: failed(.overtaken))]
                    && board.string(forType: .string) == "from another app", "A text that waited took the place of what another app copied.")
                try check(try run(host, WaitingRequestsTests.wait(3, kind: 19, body: textBody("one")) + WaitingRequestsTests.wait(4, kind: 19, body: textBody("two"))
                    + WaitingRequestsTests.send(3, as: 11) + WaitingRequestsTests.send(4, as: 12)) == [.init(id: 11, bytes: done), .init(id: 12, bytes: done)]
                    && board.string(forType: .string) == "two", "Two copies that waited did not both happen, in their order.")
            }
        },
        Case("PasteboardTests.aQuitWaitsForACopyAndItsAnswer") {
            try withCopies { copies in
                let host = copies.host, file = try copies.file("point.png", png)
                var replies: [(allowed: Bool, answers: Int, copied: Bool)] = []
                let board = copies.board, before = ServiceTableTests.received.count
                host.replyToTermination = { replies.append(($0, ServiceTableTests.received.count - before, board.data(forType: .png) == png)) }
                try whileReadsWait(host) {
                    host.apply([0] + picture(1, file), layout: false)
                    try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The app quit before its copy.")
                    try check(host.quitWait.unfinished == "The app is still copying.", "The person hears \(host.quitWait.unfinished ?? "nothing").")
                }
                try MainLoop.wait { !replies.isEmpty }
                try check(replies.map(\.allowed) == [true] && replies[0].answers == 1 && replies[0].copied, "The quit went on with \(replies).")
            }
        },
        // Command-X and then Command-Z, while the page was busy.
        Case("PasteboardTests.theAnswerOfATextComesBeforeLaterInput") {
            try withCopies { copies in
                let host = copies.host
                ServiceTableTests.answersOnly = false
                let first = InFlight.current.next
                host.apply([0] + AlertTests.elem("ui-vstack", 11, in: 0))
                let before = ServiceTableTests.received.count
                host.timed(.event, event: QueuedEvent(node: 11, handler: 90, payload: [])) {
                    host.turnQueue.enqueue(QueuedEvent(node: 11, handler: 91, payload: []))
                    return [0] + text(1, "cut") + text(2, "cut again")
                }
                host.drain()
                try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
                let heard = ServiceTableTests.received.dropFirst(before).map(\.id)
                try check(heard == [1, 2, 91], "The page heard \(heard).")

                // The same for one that waited for a slot, in the turn that gives it one.
                host.apply([0] + WaitingRequestsTests.wait(3, kind: 19, body: textBody("cut later")), layout: false)
                let sent = ServiceTableTests.received.count
                host.timed(.event, event: QueuedEvent(node: 11, handler: 90, payload: [])) {
                    host.turnQueue.enqueue(QueuedEvent(node: 11, handler: 91, payload: []))
                    return [0] + WaitingRequestsTests.send(3, as: 9)
                }
                host.drain()
                let later = ServiceTableTests.received.dropFirst(sent).map(\.id)
                try check(later == [9, 91], "The page heard \(later) after a wait.")
                // An item ends a pass of the main thread later.
                try MainLoop.wait { InFlight.current.active(in: first..<InFlight.current.next).isEmpty }
            }
        },
        // The page tries again after each failure, and macOS goes on refusing.
        Case("PasteboardTests.aCopyThatIsTriedAgainLetsInputIn") {
            defer {
                for reply in replies { reply.releaseBytes() }
                replies.removeAll()
            }
            try withCopies(configure: {
                $0.eventCommands = { node, request, _, out in
                    MainActor.assumeIsolated {
                        guard node == Wire.effectNode, request < last else { return }
                        let reply = RocList.ownedBytes([0] + text(UInt64(request) + 1, "again"))
                        replies.append(reply)
                        out.pointee = reply
                    }
                }
            }) { copies in
                let host = copies.host
                host.clipboard = Clipboard(Refusing(board: copies.board))
                ServiceTableTests.answersOnly = false
                host.apply([0] + AlertTests.elem("ui-vstack", 11, in: 0))
                let before = ServiceTableTests.received.count
                MainActorHop.post { host.send(11, 91, []) }
                host.apply([0] + text(1, "first"), layout: false)
                host.drain()
                try MainLoop.wait { ServiceTableTests.received.count == before + Int(last) + 1 }
                let heard = ServiceTableTests.received.dropFirst(before).map(\.id)
                try check(heard.last == last, "The page heard its input after \(heard.count - 1) copies.")
                try check(heard.filter { $0 != 91 } == Array(1...last), "The page heard \(heard).")
            }
        },
    ]

    /// One read of 16,000 files would hold the main thread for seconds.
    private static func readsFilesInParts() throws {
        let board = Clipboard.ownBoard(), part = PasteboardFiles.part
        defer { board.releaseGlobally() }
        let path = FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin"
        func files(_ count: Int) -> [any NSPasteboardWriting] { (0..<count).map { _ in NSURL(fileURLWithPath: path) } }
        // Beside a text, how many are copied, how many files and folders the app has room for, and whether
        // something else is copied after the first part. Then what is read, and how many arrive.
        for (copied, room, folderRoom, isReplaced, parts, given) in [(40, 100, 0, false, [part - 1, part, 41 - 2 * part], 40), (40, part, 0, false, [part - 1, part], part),
                                                                     (40, 100, 0, true, [part - 1, part, 41 - 2 * part], part - 1), (3000, 1, 0, false, [part - 1], 1),
                                                                     (3000, 1, part, false, [part - 1, part], 1)] {
            board.clearContents()
            try check(board.writeObjects(["words" as NSString] + files(copied)), "The files were not copied.")
            var heard: [Int] = []
            let paste = PasteboardFiles(board, heard: { heard.append($0) }) { url, _ in GivenFile(url) }
            try check(heard.count == 1, "The first files were not read with the paste.")
            if isReplaced {
                board.clearContents()
                try check(board.writeObjects(files(1)), "The other file was not copied.")
            }
            let result = Result()
            DispatchQueue.global().async {
                let opened = OpenedFiles(paste, room: room, folderRoom: folderRoom, FileJob())
                result.opened.withLock { $0 = opened }
            }
            try MainLoop.wait { result.opened.withLock { $0 != nil } }
            let opened = try require(result.opened.withLock { $0 }, "Nothing arrived.")
            try check(opened.entries.count == given && opened.count == copied, "\(opened.entries.count) of \(opened.count) files arrived.")
            try check(heard == parts, "The main thread read the files in parts of \(heard).")
        }
    }

    /// Pixels of any kind, as the TIFF that AppKit puts on a pasteboard.
    private static func tiff(_ wide: Int, _ high: Int) throws -> Data {
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "No bitmap.")
        arc4random_buf(try require(bitmap.bitmapData, "No pixels."), bitmap.bytesPerRow * high)
        // As a screen with two pixels for each point has it.
        bitmap.size = NSSize(width: wide / 2, height: high / 2)
        return try require(bitmap.tiffRepresentation, "No TIFF.")
    }

    private static func item(_ forms: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, bytes) in forms { item.setData(bytes, forType: type) }
        return item
    }

    private static func open(_ board: NSPasteboard, room: Int = 100, _ limits: PastedPicture.Limits = .init(), _ meanwhile: () -> Void = {}) throws -> (opened: OpenedFiles, heard: Int) {
        var heard = 0
        let paste = PasteboardFiles(board, mostPictures: room, limits, heard: { heard += $0 }) { url, _ in GivenFile(url) }
        meanwhile()
        let result = Result()
        DispatchQueue.global().async {
            let opened = OpenedFiles(paste, room: room, FileJob())
            result.opened.withLock { $0 = opened }
        }
        try MainLoop.wait { result.opened.withLock { $0 != nil } }
        return (try require(result.opened.withLock { $0 }, "Nothing arrived."), heard)
    }

    /// Each item is one file, in order, whatever else is copied right after the paste.
    private static func picturesBecomeFiles() throws {
        let board = Clipboard.ownBoard(), jpeg = NSPasteboard.PasteboardType("public.jpeg"), empty = Provider()
        defer { board.releaseGlobally() }
        let photo = try require(NSBitmapImageRep(data: try tiff(8, 4))?.representation(using: .jpeg, properties: [:]), "No JPEG.")
        let screen = try tiff(8, 4), notDelivered = NSPasteboardItem()
        notDelivered.setDataProvider(empty, forTypes: [.png])
        board.clearContents()
        let file = NSURL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin")
        try check(board.writeObjects([item([(.tiff, screen), (.png, png)]), file, "words" as NSString, item([(jpeg, photo), (.tiff, screen)]), item([(.tiff, screen)]), notDelivered]),
                  "The pictures were not copied.")
        let (opened, heard) = try open(board) { board.clearContents() }
        // The address of the file is read with the first part, before the other copy.
        try check(opened.entries.map(\.name) == ["Pasted picture.png", "todos-declarations.bin", "Pasted picture.jpg", "Pasted picture.png"],
                  "The paste has \(opened.entries.map(\.name)).")
        try check(opened.count == 5 && heard == 5, "\(opened.count) things were pasted, and \(heard) asked for.")
        try check([0, 2, 3].map { opened.entries[$0].mime } == ["image/png", "image/jpeg", "image/png"], "The types are \(opened.entries.map(\.mime)).")
        try check(opened.entries[0].size == UInt64(png.count) && opened.entries[2].size == UInt64(photo.count), "A PNG or a JPEG was changed.")
        try check(opened.entries[0].isTemporary, "The person would have a file of this picture.")
        var bytes = Data(count: Int(opened.entries[3].size))
        try check(bytes.withUnsafeMutableBytes { opened.entries[3].fill($0, from: 0, for: FileJob()) }, "The PNG can't be read.")
        let converted = try require(NSBitmapImageRep(data: bytes), "The TIFF became no picture.")
        try check(converted.pixelsWide == 8 && converted.pixelsHigh == 4 && converted.size == NSSize(width: 4, height: 2),
                  "The TIFF became \(converted.pixelsWide) × \(converted.pixelsHigh) pixels at \(converted.size).")
    }

    private static func picturesOverALimitAreRefused() throws {
        let board = Clipboard.ownBoard()
        defer { board.releaseGlobally() }
        let screen = try picture(.tiff, on: board, try tiff(64, 32)), small = try picture(.png, on: board, png)
        for (what, pasted, limits, isOpen) in [("A PNG at the limit", small, PastedPicture.Limits(bytes: png.count), true), ("A PNG over the limit", small, .init(bytes: png.count - 1), false),
                                                ("A TIFF at the limit", screen, .init(pixels: 64 * 32), true), ("A TIFF with too many pixels", screen, .init(pixels: 64 * 32 - 1), false),
                                                ("A TIFF that makes a large PNG", screen, .init(bytes: 1000), false), ("What is no PNG", try picture(.png, on: board, Data("no".utf8)), .init(), false),
                                                ("What is no TIFF", try picture(.tiff, on: board, Data("no".utf8)), .init(), false)] {
            try check((pasted.open(limits, for: FileJob()) != nil) == isOpen, "\(what) was \(isOpen ? "refused" : "taken").")
        }
        // The queue must know that the picture is being made, or the next paste could arrive first.
        let job = FileJob()
        try check(screen.open(for: job) != nil && job.progress == 2, "A TIFF is not made into a PNG by `compute`.")
        // How many bytes one paste may ask for, of three pictures. Then how many come, and how many are asked for.
        for (asked, come, heard) in [(3 * png.count, 3, 3), (2 * png.count, 2, 2), (2 * png.count - 1, 1, 2)] {
            board.clearContents()
            try check(board.writeObjects((0..<3).map { _ in item([(.png, png)]) }), "The pictures were not copied.")
            let paste = try open(board, .init(asked: asked))
            try check(paste.opened.entries.count == come && paste.opened.count == 3 && paste.heard == heard,
                      "With \(asked) bytes, \(paste.opened.entries.count) of \(paste.opened.count) came, and \(paste.heard) were asked for.")
        }
        _ = try picture(PastedPicture.jpeg, on: board, Data([0xFF]))
        try check(board.hasPictures, "A JPEG alone is no picture.")
        // A picture beside the address of a file can be its icon.
        let file = item([(.png, png)])
        file.setString(URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin").absoluteString, forType: .fileURL)
        board.clearContents()
        try check(board.writeObjects([file]) && !board.hasPictures, "A file counts as a picture.")
        try check(try open(board).opened.entries.map(\.name) == ["todos-declarations.bin"], "A file came as its icon.")
        // There is no room for the last.
        board.clearContents()
        try check(board.writeObjects((0..<3).map { _ in item([(.png, png)]) }), "The pictures were not copied.")
        let (opened, heard) = try open(board, room: 2)
        try check(opened.entries.count == 2 && opened.count == 3 && heard == 2, "\(opened.entries.count) of \(opened.count) pictures came, and \(heard) were asked for.")
    }

    private static func picture(_ type: NSPasteboard.PasteboardType, on board: NSPasteboard, _ bytes: Data) throws -> PastedPicture {
        board.clearContents()
        try check(board.writeObjects([item([(type, bytes)])]), "The picture was not copied.")
        let copied = try require(board.pasteboardItems?.first, "The clipboard is empty.")
        let form = try require(PastedPicture.form(of: copied), "No picture.")
        return PastedPicture(form: form, bytes: try require(copied.data(forType: form.type), "No bytes."))
    }

    /// The pasteboard of a drag is there only while macOS delivers the drop.
    private static func readsADropWhole() throws {
        let board = Clipboard.ownBoard()
        defer { board.releaseGlobally() }
        let path = FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin"
        func files(_ count: Int) -> [any NSPasteboardWriting] { (0..<count).map { _ in NSURL(fileURLWithPath: path) } }
        // How many are dropped with a text among them, and how many the app has room for.
        for (dropped, room, asked) in [(40, 100, 40), (40, 20, 40), (300, 0, 0)] {
            board.clearContents()
            try check(board.writeObjects(["words" as NSString] + files(dropped)), "The files were not put there.")
            var heard = 0
            let drop = DroppedThings.read(board, room: room) { heard += $0 }
            try check(heard == asked, "\(heard) of \(dropped) files were read with room for \(room).")
            board.clearContents()
            let rest = drop.rest
            let given = drop.things.map { thing -> DroppedFile in
                guard case .file(let file) = thing else { return .gone }
                return .given(file)
            }
            let result = Result()
            DispatchQueue.global().async {
                let opened = OpenedFiles(given, rest: rest, room: room, FileJob())
                result.opened.withLock { $0 = opened }
            }
            try MainLoop.wait { result.opened.withLock { $0 != nil } }
            let opened = try require(result.opened.withLock { $0 }, "Nothing arrived.")
            try check(opened.entries.count == min(dropped, room) && opened.count == dropped, "\(opened.entries.count) of \(opened.count) files arrived.")
        }
        try AlertTests.withHost(services: .core, deferredWindow: false) { host in
            host.apply([0] + AlertTests.elem("ui-drop-zone", 71, in: 0))
            let zone = try require(host.node(71).view as? DropZoneView, "Missing drop zone.")
            let service = try require(host.fileService, "Missing file service.")
            @MainActor func asks() -> Int64 {
                var work = WorkCounters()
                service.takeWork(into: &work)
                return work.pasteboardRead
            }
            board.clearContents()
            try check(board.writeObjects(files(40)), "The files were not put there.")
            try check(zone.performDragOperation(DragInfo(from: nil, with: board)), "The zone refused the files.")
            try check(asks() == 40, "The drop ended before its files were read.")
            // A zone that has gone reads no address, because macOS gives access with it.
            let provider = Provider(), item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: [.fileURL])
            board.clearContents()
            try check(board.writeObjects([item]), "The promise of an address was not put there.")
            host.byView.removeValue(forKey: ObjectIdentifier(zone))
            try check(!zone.performDragOperation(DragInfo(from: nil, with: board)), "A zone that has gone took a drop.")
            try check(provider.asks == 0, "A zone that has gone read the address of a file.")
        }
    }

    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        var asks = 0
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) { asks += 1 }
    }

    /// macOS gives access once for each copy, so to end it with the first paste would leave the
    /// second without its files.
    private static func accessLastsAsLongAsTheCopy() throws {
        let board = Clipboard.ownBoard(), ended = Ended()
        defer { board.releaseGlobally() }
        let folder = FileManager.default.currentDirectoryPath + "/host/tests/corpus/"
        let names = ["todos-declarations.bin", "todos-declarations.bin", "todos-declarations.bin"]
        func copy() throws {
            board.clearContents()
            try check(board.writeObjects(names.map { NSURL(fileURLWithPath: folder + $0) }), "The files were not copied.")
        }
        func ends(_ count: Int, _ when: String) throws {
            do { try MainLoop.wait { ended.count.withLock { $0 } >= count } } catch {}
            try check(ended.count.withLock { $0 } == count, "\(when) the access to \(ended.count.withLock { $0 }) files has ended.")
        }
        let clipboard = Clipboard(board, mostPasted: 2, endAccess: { _ in ended.count.withLock { $0 += 1 } })
        try copy()
        try check(clipboard.hasFiles, "The menu finds no files.")
        try ends(0, "After a look at the type")
        for paste in 1...2 {
            let result = Result(), files = PasteboardFiles(board, heard: { _ in }, clipboard.pastedAccess().give)
            DispatchQueue.global().async {
                let opened = OpenedFiles(files, room: 10, FileJob())
                result.opened.withLock { $0 = opened }
            }
            try MainLoop.wait { result.opened.withLock { $0 != nil } }
            try check(result.opened.withLock { $0?.entries.count } == 3, "Paste \(paste) lacks a file.")
            // The third is past the bound, so it kept its access only until it was open.
            try ends(paste, "With the files of paste \(paste) open")
        }
        try ends(2, "After the app let go of both pastes")
        try copy()
        try check(clipboard.hasFiles, "The menu finds no files of the new copy.")
        try ends(4, "After another copy")
    }

    private final class Ended: Sendable { let count = Mutex(0) }
    private final class Result: Sendable { let opened = Mutex<OpenedFiles?>(nil) }
}
