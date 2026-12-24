import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost


/// Quick Look without its panel, which no test opens.
@MainActor
enum QuickLookTests {
    /// Counts what the panel would be asked, and says which signs it gives.
    @MainActor
    private final class Stage {
        var presented = 0, reloaded = 0, left = 0
        var isAppActive = true
        private var waiting: [@MainActor () -> Void] = []
        private(set) lazy var panel = SystemPreviewPanel(.init(
            present: { self.presented += 1; return true }, reload: { self.reloaded += 1 }, leave: { self.left += 1 },
            isAppActive: { self.isAppActive }, later: { self.waiting.append($0) }))

        /// What AppKit does now is over.
        func pass() {
            let due = waiting
            waiting = []
            for body in due { body() }
        }
    }

    private struct Desk {
        let host: Host
        let folder: URL
        var boxes: [UnsafeMutableRawPointer] = []

        @MainActor var recorded: RecordedPreviewPanel {
            get throws { try require(host.quickLook?.panel as? RecordedPreviewPanel, "A host test could open Quick Look.") }
        }

        /// The name that macOS would see.
        @MainActor var shown: String? { get throws { try recorded.file.map { FileEntry.name(at: $0.path) } } }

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

    private static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private static func withDesk(_ body: (inout Desk) throws -> Void) throws {
        try withFolder { folder in
            try ServiceTableTests.recording { host in
                var desk = Desk(host: host, folder: folder)
                defer { for box in desk.boxes { host.pageHandles.releaseUnsent(box) } }
                try body(&desk)
            }
        }
    }

    private static func look(_ id: UInt64, _ file: UInt64) -> [UInt8] { ServiceTableTests.effect(id, kind: 203, handles: [file]) }
    private static func answer(_ id: UInt64, _ tag: UInt16, _ body: [UInt8] = []) -> ServiceTableTests.Frame {
        .init(id: id, bytes: Wire.serviceAnswer(tag: tag, body, handleCount: 0, last: true))
    }

    private static func run(_ host: Host, _ commands: [UInt8] = []) throws -> [ServiceTableTests.Frame] {
        let before = ServiceTableTests.received.count
        host.apply([0] + commands, layout: false)
        try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
        return Array(ServiceTableTests.received.dropFirst(before))
    }

    private static func preview(in folder: URL) throws -> PreviewFile {
        let place = folder.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: place)
        return try require(FileEntry.open(place.path).file.flatMap(PreviewFile.init), "Missing file.")
    }

    static let cases: [Case] = [
        Case("QuickLookTests.oneRequestAtATime") {
            try withDesk { desk in
                let host = desk.host, first = try desk.file("first.txt"), second = try desk.file("second.txt"), gone = try desk.file("gone.txt")
                try FileManager.default.removeItem(at: desk.folder.appendingPathComponent("gone.txt"))
                try check(try run(host, look(1, first)).isEmpty && desk.shown == "first.txt", "The first file isn't shown.")
                // As `watch_latest` does for another file.
                try check(try run(host, ServiceTableTests.cancel(1) + look(2, second)).isEmpty && desk.shown == "second.txt", "The second file isn't shown.")
                try check(try run(host, look(3, first)) == [answer(2, 32)], "The place that lost the panel didn't hear of it.")
                let before = ServiceTableTests.received.count
                try check(try desk.recorded.closeAsPerson(), "No panel is open.")
                _ = try run(host)
                try check(Array(ServiceTableTests.received.dropFirst(before)) == [answer(3, 32)], "Closing the panel didn't answer once.")
                try check(try run(host, look(4, first)).isEmpty && desk.shown == "first.txt", "The panel doesn't open again.")
                try check(try run(host, ServiceTableTests.cancel(4)).isEmpty && desk.shown == nil, "A cancelled request left its panel.")
                try check(try run(host, look(5, first) + ServiceTableTests.cancel(5)).isEmpty && desk.shown == nil, "A panel opened that nobody waits for.")
                try check(try run(host, look(6, first)).isEmpty, "The file isn't shown.")
                try check(try run(host, look(7, gone)) == [answer(6, 32), answer(7, 33, [1])] && desk.shown == nil, "A file that is gone was shown.")
            }
        },
        Case("QuickLookTests.thePanelGoesWithItsWindow") {
            try withDesk { desk in
                let host = desk.host, file = try desk.file("a.txt")
                try check(try run(host, look(1, file)).isEmpty && desk.shown == "a.txt", "The file isn't shown.")
                let service = try require(host.quickLook, "No service.")
                service.close(in: host.primaryWindow)
                try check(try run(host) == [answer(1, 32)] && desk.shown == nil, "The panel outlived the window that asked.")
            }
        },
        // macOS finds the format by the name, which the host's own files don't have.
        Case("QuickLookTests.aFileOfTheHostGetsItsName") {
            try withFolder { folder in
                let (temporary, stream) = try TempFile.create()
                fclose(OpaquePointer(stream).map { UnsafeMutablePointer<FILE>($0) })
                @MainActor func open(_ name: String) throws -> FileEntry { try require(FileEntry.open(temporary, name: name, mime: ""), "Missing file.") }
                var built: FileEntry? = try open("report.pdf")
                var links: Set<String> = []
                // The app holds the file and closes the panel each time.
                for _ in 0..<3 { links.insert(try require(built.flatMap(PreviewFile.init), "Missing file.").path) }
                let link = try require(links.first, "Missing name.")
                try check(links.count == 1 && FileEntry.name(at: link) == "report.pdf" && FileManager.default.fileExists(atPath: link),
                          "A built file that is shown often has the names \(links).")
                let again = try open("report.pdf"), second = try require(PreviewFile(again), "Missing file.")
                try check(second.path != link && FileEntry.name(at: second.path) == "report.pdf", "Two files share a name that goes with the first.")
                // The second name goes, so nothing may take it for the file's own.
                for entry in [built, again] { try check(entry?.currentPath() == temporary.path && entry?.presentPath() == temporary.path, "The name for the panel became the file's path.") }
                let odd = try require(PreviewFile(open("a/b.pdf")), "Missing file.")
                try check(FileEntry.name(at: odd.path) == FileEntry.name(at: temporary.path) && odd.previewItemTitle == "a/b.pdf", "A name with a slash led to another place.")
                built = nil
                // The folder of the name goes last.
                try MainLoop.wait { !FileManager.default.fileExists(atPath: (link as NSString).deletingLastPathComponent) }
                try check(FileManager.default.fileExists(atPath: temporary.path), "The name took the file with it.")
                let place = folder.appendingPathComponent("1").path
                try Data("old".utf8).write(to: URL(fileURLWithPath: place))
                let stored = try require(FileEntry.open(stored: place, name: "note.txt", isAppsOwn: true).file, "Missing file.")
                _ = PreviewFile(stored)
                try Data("new".utf8).write(to: URL(fileURLWithPath: place), options: .atomic)
                let now = try require(PreviewFile(stored), "Missing file.").path
                try check(FileEntry.name(at: now) == "note.txt" && FileManager.default.contents(atPath: now) == Data("new".utf8), "The panel shows a version that the app replaced.")
                try check(try preview(in: folder).path.hasSuffix("/a.txt"), "The person's own file got another name.")
            }
        },
        Case("QuickLookTests.closedOnceByEitherSign") {
            try withFolder { folder in
                let file = try preview(in: folder), window = NSWindow(), other = NSWindow()
                for windowClosesFirst in [true, false] {
                    try AlertTests.withHost { host in
                        let stage = Stage()
                        var closed = 0
                        try check(stage.panel.show(file, for: host.primaryWindow) { closed += 1 }, "No panel.")
                        stage.panel.controlBegan(by: window)
                        // The person goes to another window of the app and comes back.
                        for next in [other, window] {
                            stage.panel.controlEnded()
                            stage.panel.controlBegan(by: next)
                            stage.pass()
                        }
                        try check(closed == 0 && stage.left == 0, "Another window closed the panel.")
                        let sign = Notification(name: NSWindow.willCloseNotification)
                        if windowClosesFirst { stage.panel.windowWillClose(sign) }
                        stage.panel.controlEnded()
                        stage.pass()
                        if !windowClosesFirst { stage.panel.windowWillClose(sign) }
                        stage.pass()
                        try check(closed == 1 && !stage.panel.isWanted, "Closing the panel was heard \(closed) times.")
                    }
                }
            }
        },
        Case("QuickLookTests.anotherAppInFrontClosesNothing") {
            try withFolder { folder in
                try AlertTests.withHost { host in
                    let stage = Stage(), window = NSWindow(), file = try preview(in: folder)
                    var closed = 0
                    _ = stage.panel.show(file, for: host.primaryWindow) { closed += 1 }
                    stage.panel.controlBegan(by: window)
                    stage.isAppActive = false
                    stage.panel.controlEnded()
                    stage.pass()
                    try check(closed == 0, "Going to another app closed the panel.")
                    stage.isAppActive = true
                    stage.panel.appCameForward()
                    stage.panel.controlBegan(by: window)
                    stage.pass()
                    try check(closed == 0, "Coming back closed the panel.")
                    stage.isAppActive = false
                    stage.panel.controlEnded()
                    stage.isAppActive = true
                    stage.panel.appCameForward()
                    stage.pass()
                    try check(closed == 1, "A panel that closed meanwhile was not heard.")
                }
            }
        },
        Case("QuickLookTests.anotherFileKeepsThePanel") {
            try withFolder { folder in
                try AlertTests.withHost { host in
                    let stage = Stage(), window = NSWindow(), file = try preview(in: folder)
                    var closed: [Int] = []
                    _ = stage.panel.show(file, for: host.primaryWindow) { closed.append(1) }
                    stage.panel.controlBegan(by: window)
                    _ = stage.panel.show(file, for: host.primaryWindow) { closed.append(2) }
                    try check((stage.presented, stage.reloaded, stage.left) == (1, 1, 0), "Another file did more than change the panel.")
                    // The person closes it, and the app shows a file before it hears of that.
                    stage.panel.controlEnded()
                    _ = stage.panel.show(file, for: host.primaryWindow) { closed.append(3) }
                    stage.pass()
                    try check(stage.presented == 2 && closed.isEmpty, "The file that came last isn't shown.")
                    stage.panel.controlBegan(by: window)
                    stage.panel.close()
                    stage.panel.controlEnded()
                    stage.pass()
                    try check(closed.isEmpty && stage.left == 1, "The app closed the panel and heard that the person did.")
                }
            }
        },
        Case("QuickLookTests.keysGoOnlyToTheWindowThatAsked") {
            try withFolder { folder in
                try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                    let stage = Stage(), owner = host.primaryWindow, file = try preview(in: folder)
                    @MainActor func press() throws -> Bool {
                        stage.panel.take(try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                                      characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125), "No key event."))
                    }
                    let before = host.keysGiven
                    try check(try !press(), "A key went on without a panel.")
                    _ = stage.panel.show(file, for: owner) {}
                    stage.panel.controlBegan(by: NSWindow())
                    try check(try !press() && host.keysGiven == before, "A key went to a window behind another one.")
                    stage.panel.controlBegan(by: owner.window)
                    try check(try press() && host.keysGiven == before + 1, "The window that asked got no key.")
                    stage.panel.close()
                    try check(try !press() && host.keysGiven == before + 1, "A key went on after the panel closed.")
                }
            }
        },
    ]
}
