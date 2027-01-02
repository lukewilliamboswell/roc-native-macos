import AppKit
@testable import HostCore
@testable import HostTestSupport
import RocABI
import Synchronization
@testable import RocHost

/// Drops with files that another app still has to write. macOS has a sender write only after
/// a drag by hand, so a receiver of the test's own answers as AppKit's does then.
@MainActor
enum IncomingDropTests {
    private final class Sender: PromiseReceiver {
        let fileNames: [String]
        private(set) var folder: String?
        private var answer: (@Sendable (URL, (any Error)?) -> Void)?

        init(_ files: Int = 1) { fileNames = Array(repeating: "", count: files) }

        func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                                  reader: @escaping @Sendable (URL, (any Error)?) -> Void) {
            (self.folder, answer) = ((folder as NSURL).path, reader)
        }

        func write(_ name: String, _ text: String? = nil) throws {
            try Data((text ?? name).utf8).write(to: URL(fileURLWithPath: try require(folder, "The sender was not asked.") + "/" + name))
        }

        func tell(_ name: String, _ error: (any Error)? = nil) throws { answer?(URL(fileURLWithPath: try require(folder, "The sender was not asked.") + "/" + name), error) }

        func send(_ name: String, _ text: String? = nil) throws {
            try write(name, text)
            try tell(name)
        }

        func forget() { (folder, answer) = (nil, nil) }
    }

    /// The pasteboard of a drag, with receivers of the test in place of AppKit's.
    private final class Drag: RocHost.Pasteboard {
        /// Nil for an item that is no file.
        let objects: [Any?]
        init(_ objects: [Any?]) { self.objects = objects }

        let changeCount = 1
        func clearContents() -> Int { 1 }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool { false }
        let types: [NSPasteboard.PasteboardType]? = [.fileURL]
        var pasteboardItems: [NSPasteboardItem]? {
            objects.map { _ in
                let item = NSPasteboardItem()
                item.setString("", forType: .fileURL)
                return item
            }
        }
        func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [Any]? { objects.compactMap { $0 } }
        func releaseGlobally() {}
        func string(forType type: NSPasteboard.PasteboardType) -> String? { nil }
    }

    private static let zone: UInt32 = 71, other: UInt32 = 72, box: UInt32 = 73

    /// Two zones, the first of them in a box.
    private static func withZones(container: String = "ui-box", _ body: (Host, FileService) throws -> Void) throws {
        try AlertTests.withHost(services: .core, deferredWindow: false) { host in
            func listen(_ node: UInt32) -> [UInt8] {
                var bytes: [UInt8] = [11]
                Wire.putU32(&bytes, node)
                Wire.putU32(&bytes, node)
                Wire.putStr(&bytes, "drop")
                bytes.append(2)
                Wire.putU32(&bytes, 0)
                return bytes
            }
            var page: [UInt8] = [0]
            page += AlertTests.elem(container, box, in: 0)
            page += AlertTests.elem("ui-drop-zone", zone, in: box)
            if container == "ui-vstack" {
                page += AlertTests.attr("width", "fixed:220", at: zone) + AlertTests.attr("height", "fixed:80", at: zone)
            }
            page += listen(zone)
            page += AlertTests.elem("ui-drop-zone", other, in: 0)
            page += listen(other)
            host.apply(page)
            AlertTests.events.removeAll()
            try body(host, try require(host.fileService, "Missing file service."))
        }
    }

    private static func drop(_ things: [Any?], on zone: UInt32, of host: Host) { host.deliverDrop(from: Drag(things), at: host.node(zone)) }

    /// The names in the last drop, and how many files it says were refused.
    private static func received(_ event: QueuedEvent? = nil) throws -> (names: [String], refused: UInt32) {
        let event = try require(event ?? AlertTests.events.last, "No drop arrived.")
        var r = Reader(event.payload)
        let count = r.u32(), refused = r.u32()
        let names = (0..<count).map { _ in
            r.skip(8)
            let name = r.str()
            _ = r.str()
            return name
        }
        return (names, refused)
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    static let cases: [Case] = [
        Case("IncomingDropTests.anItemIsAFileOrAPromise") { try anItemIsAFileOrAPromise() },
        Case("IncomingDropTests.onlyWhatIsInTheFolderIsTouched") { try onlyWhatIsInTheFolderIsTouched() },
        Case("IncomingDropTests.filesKeepTheirOrder") {
            try withZones { host, files in
                let first = Sender(2), second = Sender()
                let given = NSURL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin")
                drop([first, given, nil, second], on: zone, of: host)
                try MainLoop.wait { second.folder != nil }
                let folder = try require(second.folder, "There is no folder.")
                try second.send("c.txt")
                try first.send("a.txt")
                try MainLoop.wait { files.incoming.first?.left == 1 }
                try check(AlertTests.events.isEmpty && files.openSelections == 0, "The drop came before all of its files.")
                try first.send("b.txt")
                try MainLoop.wait { !AlertTests.events.isEmpty }
                let (names, refused) = try received()
                try check(names == ["a.txt", "b.txt", "todos-declarations.bin", "c.txt"] && refused == 1, "The drop had \(names) and refused \(refused).")
                // The app let go of all, so nothing stays on the disk.
                first.forget()
                second.forget()
                try MainLoop.wait { !exists(folder) }
            }
        },
        Case("IncomingDropTests.aQuitWaitsUntilTheZoneGoes") {
            try withZones { host, files in
                let sender = Sender(), start = files.inFlight.next
                drop([sender], on: zone, of: host)
                @MainActor func waits() -> Int { files.inFlight.active(in: start..<files.inFlight.next).count }
                try MainLoop.wait { sender.folder != nil }
                try check(waits() == 1, "A quit does not wait for the files.")
                let items = files.inFlight.active(in: start..<files.inFlight.next).map(\.item)
                let notice = try require(QuitNotice.waiting(for: items, responding: false, canStay: true), "The person hears nothing.")
                try check(!notice.detail.contains("disk"), "The notice blames the disk: \(notice.detail)")
                let folder = try require(sender.folder, "There is no folder.")
                let ignored = host.primaryWindow.work.inputIgnored
                host.apply([0] + AlertTests.remove(box))
                try MainLoop.wait { waits() == 0 }
                try check(files.incoming.isEmpty, "The drop stays without its zone.")
                try check(host.primaryWindow.work.inputIgnored == ignored + 1, "Nobody notes that the drop is lost.")
                try sender.send("late.txt")
                sender.forget()
                try MainLoop.wait { !exists(folder) }
                try check(AlertTests.events.isEmpty, "A zone that has gone got files.")
            }
        },
        Case("IncomingDropTests.stopIsInTheTabOrder") {
            try withZones { host, files in
                let sender = Sender(), owner = host.primaryWindow
                owner.window.orderFrontRegardless()
                defer { owner.window.orderOut(nil) }
                drop([sender], on: zone, of: host)
                let view = try require(host.node(zone).view as? DropZoneView, "Missing drop zone.")
                try check(view.progress == nil, "The zone shows a wait that has not lasted.")
                let drop = try require(files.incoming.first, "The drop is not on its way.")
                drop.show()
                host.showDrops(at: host.node(zone))
                let button = try require(view.progress?.button, "The zone has no Stop button.")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(owner.keyViewLoop().contains(button), "Tab does not reach Stop.")
                button.performClick(nil)
                try MainLoop.wait { !AlertTests.events.isEmpty }
                let (names, refused) = try received()
                try check(names.isEmpty && refused == 1 && view.progress == nil, "Stop gave \(names) and refused \(refused).")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(!owner.keyViewLoop().contains(button), "Tab still goes to Stop.")
            }
        },
        Case("IncomingDropTests.aHiddenZoneRefusesNewDrops") {
            try withZones(container: "ui-vstack") { host, files in
                host.setAttr(host.node(zone), "outline", "while-dragging")
                let view = try require(host.node(zone).view as? DropZoneView, "Missing drop zone.")
                let board = Clipboard.ownBoard(), delegate = Delegate()
                let promise = NSFilePromiseProvider(fileType: "public.plain-text", delegate: delegate)
                defer { board.releaseGlobally() }
                board.clearContents()
                try check(board.writeObjects([promise]), "The promise was not put there.")
                let drag = DragInfo(from: nil, with: board, operation: .copy)
                try check(view.draggingEntered(drag) == .copy, "The visible zone refused a copy.")
                host.apply([0] + AlertTests.attr("visibility", "hidden", at: box))
                guard case .none = view.shownBorder else { return try check(false, "Hiding kept the active highlight.") }
                try check(view.draggingUpdated(drag) == [] && !view.performDragOperation(drag)
                          && files.incoming.isEmpty && delegate.asked == 0,
                          "A hidden zone offered or accepted a drop.")
                host.apply([0] + AlertTests.attr("visibility", "visible", at: box))
                drag.draggingSourceOperationMask = .move
                try check(view.draggingEntered(drag) == [], "Reveal bypassed the source's copy permission.")
                drag.draggingSourceOperationMask = .copy
                try check(view.draggingUpdated(drag) == .copy, "Reveal did not allow a new copy.")
                view.draggingExited(drag)
                withExtendedLifetime(promise) {}
            }
        },
        Case("IncomingDropTests.aHiddenZoneKeepsAcceptedDrops") {
            try withZones(container: "ui-vstack") { host, files in
                let first = Sender(), second = Sender(), owner = host.primaryWindow
                owner.window.orderFrontRegardless()
                defer { owner.window.orderOut(nil) }
                let steps = SpecSteps("roc-spec 1\n")
                host.specSteps = steps
                host.apply([0] + AlertTests.remove(other))
                let target = host.node(zone)
                let view = try require(target.view as? DropZoneView, "Missing drop zone.")
                drop([first], on: zone, of: host)
                drop([second], on: zone, of: host)
                try MainLoop.wait { first.folder != nil && second.folder != nil }
                host.apply([0] + AlertTests.attr("visibility", "hidden", at: box))
                let path = ["1", "drop-zone", ""]
                let promise = ["promise", "blocked.txt"]
                for (verb, fields) in [("drop", promise), ("drop-at", path + promise), ("files", ["blocked.txt"]), ("stop-drop", path)] {
                    guard case .failed(let reason, _) = host.perform(.init(k: 1, verb: verb, fields: fields)),
                          reason.contains("hidden stack") else {
                        throw ItfProblem("\(verb) did not reject a retained hidden zone.")
                    }
                }
                try check(host.locate(Host.locator(path).0).nodes.first === target && steps.sender == nil,
                          "The hidden zone became uninspectable or started a new scripted drop.")
                for drop in files.incoming { drop.show() }
                host.showDrops(at: target)
                let button = try require(view.progress?.button, "Missing pending Stop button.")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(!owner.keyViewLoop().contains(button) && steps.announcements.isEmpty,
                          "A hidden drop exposed Stop or announced progress.")
                button.performClick(nil)
                try check(files.incoming.count == 2, "A hidden Stop interrupted accepted drops.")
                try second.send("second.txt")
                try MainLoop.wait { files.incoming.last?.isWhole == true }
                try check(AlertTests.events.isEmpty, "A later drop passed the first while hidden.")
                try first.send("first.txt")
                try MainLoop.wait { AlertTests.events.count == 2 }
                let firstDrop = try received(AlertTests.events[0]), secondDrop = try received(AlertTests.events[1])
                try check(AlertTests.events.map(\.node) == [zone, zone]
                          && firstDrop.names == ["first.txt"] && secondDrop.names == ["second.txt"]
                          && firstDrop.refused == 0 && secondDrop.refused == 0,
                          "Hidden delivery reordered or retargeted the drops.")

                let pending = Sender()
                host.specSteps = nil
                host.apply([0] + AlertTests.attr("visibility", "visible", at: box))
                drop([pending], on: zone, of: host)
                host.apply([0] + AlertTests.attr("visibility", "hidden", at: box))
                let next = try require(files.incoming.first, "Missing pending drop.")
                next.show()
                host.showDrops(at: target)
                let stop = try require(view.progress?.button, "Missing Stop before reveal.")
                host.apply([0] + AlertTests.attr("visibility", "visible", at: box))
                try check(view.progress?.button === stop && owner.keyViewLoop().contains(stop),
                          "Reveal did not return the existing Stop to the key loop.")
                stop.performClick(nil)
                try MainLoop.wait { AlertTests.events.count == 3 }
                try check((try received()).refused == 1, "After reveal, Stop did not refuse the pending file.")
            }
        },
        Case("IncomingDropTests.anAnswerEndsOnlyItsOwnWait") {
            try withZones { host, files in
                let first = Sender(), second = Sender()
                drop([first, second], on: zone, of: host)
                try MainLoop.wait { second.folder != nil }
                try first.send("image.png", "one")
                try first.tell("image.png")
                try MainLoop.wait { files.incoming.first?.left == 1 }
                try MainLoop.wait { host.pending.posted == 0 }
                try check(AlertTests.events.isEmpty && files.incoming.first?.left == 1, "A second answer for one file ended the wait for another.")
                // The first file is out of the way of one that has its name.
                try second.send("image.png", "second")
                try MainLoop.wait { !AlertTests.events.isEmpty }
                let (names, refused) = try received()
                try check(names == ["image.png", "image.png"] && refused == 0, "The drop had \(names) and refused \(refused).")
                try check(try sizes() == [3, 6], "One file replaced the other: \(try sizes()).")
            }
        },
        Case("IncomingDropTests.anOutlineCanWaitForTheDrag") { try anOutlineCanWaitForTheDrag() },
        Case("IncomingDropTests.aFileNeedsCopyPermission") { try aFileNeedsCopyPermission() },
        Case("IncomingDropTests.appKitAsksTheSender") { try appKitAsksTheSender() },
        Case("IncomingDropTests.aZoneTakesAFileOfItsOwnApp") { try aZoneTakesAFileOfItsOwnApp() },
        Case("IncomingDropTests.anAppCanAnswerItsOwnDrop") { try anAppCanAnswerItsOwnDrop() },
    ]

    private static func sizes() throws -> [UInt64] {
        var r = Reader(try require(AlertTests.events.last, "No drop arrived.").payload)
        let count = r.u32()
        _ = r.u32()
        return (0..<count).map { _ in
            let size = r.u64()
            _ = (r.str(), r.str())
            return size
        }
    }

    /// The outline of a drag is the same for both zones, and it leaves with the drag.
    private static func anOutlineCanWaitForTheDrag() throws {
        try withZones { host, _ in
            host.setAttr(host.node(zone), "outline", "while-dragging")
            for id in [zone, other] { host.setAttr(host.node(id), "radius", "20") }
            let views = try [zone, other].map { try require(host.node($0).view as? DropZoneView, "Missing drop zone.") }
            @MainActor func pictures() throws -> [[Bool]] {
                try views.map { view in
                    view.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
                    let layer = try require(view.layer, "The zone has no layer."), side = 4
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4,
                                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "No bitmap.")
                    layer.render(in: try require(NSGraphicsContext(bitmapImageRep: bitmap), "No context.").cgContext)
                    // The middle of the left edge has the line, and the round corner has nothing.
                    let edge = (0..<side).contains { x in (20..<40).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 } }
                    return [edge, (bitmap.colorAt(x: 1, y: 1)?.alphaComponent ?? 0) > 0]
                }
            }
            let board = Clipboard.ownBoard()
            defer { board.releaseGlobally() }
            board.clearContents()
            try check(board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL]), "The file was not put there.")
            let drag = DragInfo(from: nil, with: board, operation: .copy)
            for round in 1...2 {
                guard case .none = views[0].shownBorder, case .dashed = views[1].shownBorder else { return try check(false, "Round \(round): a zone at rest has the wrong outline.") }
                try check(try pictures()[0] == [false, false], "Round \(round): the zone shows a line before a drag.")
                for view in views {
                    try check(view.draggingEntered(drag) == .copy, "The zone refused a file.")
                    guard case .solid(.controlAccentColor, 2) = view.shownBorder else { return try check(false, "The zone does not show the drag.") }
                }
                try check(try pictures() == [[true, false], [true, false]], "Round \(round): the zones differ under a drag: \(try pictures()).")
                for view in views { view.draggingExited(drag) }
            }
        }
    }

    private static func aFileNeedsCopyPermission() throws {
        for isPromise in [false, true] {
            try withZones { host, files in
                host.setAttr(host.node(zone), "outline", "while-dragging")
                let view = try require(host.node(zone).view as? DropZoneView, "Missing drop zone.")
                let board = Clipboard.ownBoard(), delegate = Delegate()
                let promise = NSFilePromiseProvider(fileType: "public.plain-text", delegate: delegate)
                defer { board.releaseGlobally() }
                board.clearContents()
                let item: any NSPasteboardWriting = isPromise ? promise : URL(fileURLWithPath: "/etc/hosts") as NSURL
                try check(board.writeObjects([item]), "The item was not put there.")
                let drag = DragInfo(from: nil, with: board, operation: .move)
                try check(view.draggingEntered(drag) == [], "The zone offered a copy on entry without permission.")
                guard case .none = view.shownBorder else { return try check(false, "A disallowed entry is highlighted.") }
                drag.draggingSourceOperationMask = [.copy, .move]
                try check(view.draggingUpdated(drag) == .copy, "The zone refused a copy.")
                guard case .solid(.controlAccentColor, 2) = view.shownBorder else { return try check(false, "The zone does not highlight a copy.") }
                for operation in [NSDragOperation.move, []] {
                    drag.draggingSourceOperationMask = operation
                    try check(view.draggingUpdated(drag) == [], "The zone offered a copy without permission.")
                    guard case .none = view.shownBorder else { return try check(false, "The zone highlights a disallowed drop.") }
                    drag.draggingSourceOperationMask = .copy
                    try check(view.draggingUpdated(drag) == .copy, "The zone did not restore the copy.")
                    guard case .solid(.controlAccentColor, 2) = view.shownBorder else { return try check(false, "The restored copy is not highlighted.") }
                }
                view.draggingExited(drag)
                guard case .none = view.shownBorder else { return try check(false, "The highlight remains after exit.") }
                for operation in [NSDragOperation.move, []] {
                    drag.draggingSourceOperationMask = .copy
                    try check(view.draggingEntered(drag) == .copy, "The zone refused a copy on entry.")
                    drag.draggingSourceOperationMask = operation
                    try check(!view.performDragOperation(drag), "The zone accepted a disallowed drop.")
                    guard case .none = view.shownBorder else { return try check(false, "The highlight remains after release.") }
                    try check(files.incoming.isEmpty && AlertTests.events.isEmpty && delegate.asked == 0, "A disallowed drop had side effects.")
                }
                withExtendedLifetime(promise) {}
            }
        }
    }

    /// AppKit's own receivers, as far as they go without a drag: each asks its sender for a name.
    private static func appKitAsksTheSender() throws {
        try withZones { host, files in
            let board = Clipboard.ownBoard(), delegate = Delegate()
            defer { board.releaseGlobally() }
            board.clearContents()
            let promises = (0..<2).map { _ in NSFilePromiseProvider(fileType: "public.plain-text", delegate: delegate) }
            try check(board.writeObjects(promises), "The promises were not put there.")
            let view = try require(host.node(zone).view as? DropZoneView, "Missing drop zone.")
            let drag = DragInfo(from: nil, with: board, operation: .copy)
            try check(view.draggingEntered(drag) == .copy && view.performDragOperation(drag), "The zone refused the promises.")
            try MainLoop.wait { delegate.asked == 2 }
            try check(files.incoming.first?.left == 2, "The drop does not wait for its files.")
            try check(files.cancelDrops(at: host.node(zone)) == 1, "The drop did not end.")
            withExtendedLifetime(promises) {}
        }
    }

    /// The zone around the source refuses it, so a short slip of a press ends there.
    private static func aZoneTakesAFileOfItsOwnApp() throws {
        try withSource { host, files, source in
            let board = Clipboard.ownBoard(), promise = source.promise(in: files.inFlight)
            defer { board.releaseGlobally() }
            board.clearContents()
            try check(board.writeObjects([promise]), "The promise was not put there.")
            let around = try require(host.node(zone).view as? DropZoneView, "Missing drop zone."), beside = try require(host.node(other).view as? DropZoneView, "Missing drop zone.")
            let drag = DragInfo(from: source, with: board, operation: .copy)
            try check(around.draggingEntered(drag) == [] && !around.performDragOperation(drag) && files.incoming.isEmpty, "The zone took a file that was dragged from inside it.")
            try check(beside.draggingEntered(drag) == .copy && beside.performDragOperation(drag), "Another zone refused the file.")
            try check(files.incoming.count == 1 && files.cancelDrops(at: host.node(other)) == 1, "The drop is not on its way.")
            withExtendedLifetime(promise) {}
        }
    }

    /// The app makes the file while its own zone and a quit wait for it. Neither keeps the app from
    /// its turn, and both end, also when it makes none.
    private static func anAppCanAnswerItsOwnDrop() throws {
        for isMade in [true, false] {
            try withSource { host, files, source in
                let quit = QuitWait(for: files.inFlight, later: { _ in }, callsLate: { _ in }, ask: nil)
                var ended: Bool?
                AlertTests.took = { tokens in
                    guard isMade, let place = tokens.lazy.compactMap({ host.pageHandles.batchResource($0) as? DropPlace }).first,
                          let taken = place.take(for: FileJob()) else { return }
                    let isWritten = taken.file.path.map { FileManager.default.createFile(atPath: $0, contents: Data("made".utf8)) } == true
                    taken.finish(isWritten ? nil : .cancelled)
                    files.inFlight.end(taken.saved)
                }
                drop([OwnPromise(source.promise(in: files.inFlight))], on: other, of: host)
                try check(quit.begin(canStay: false) { ended = $0 }, "A quit does not wait for the drop.")
                try MainLoop.wait { AlertTests.events.count == 2 }
                let (names, refused) = try received()
                try check(names == (isMade ? ["Out.txt"] : []) && refused == (isMade ? 0 : 1), "The drop had \(names) and refused \(refused).")
                try MainLoop.wait { ended != nil }
                try check(ended == true && files.inFlight.active(in: 0..<files.inFlight.next).isEmpty, "The quit goes on waiting.")
            }
        }
    }

    /// A source in the first zone.
    private static func withSource(_ body: (Host, FileService, DragSourceView) throws -> Void) throws {
        try withZones { host, files in
            host.apply([0] + AlertTests.elem("ui-drag-source", 80, in: zone) + AlertTests.attr("drag-out", "Out.txt", at: 80))
            host.node(80).listeners["drag-out"] = (handler: 80, kind: 2, policies: 0)
            try body(host, files, try require(host.node(80).view as? DragSourceView, "Missing source."))
        }
    }

    /// A promise of the app itself. Its source is asked as macOS asks after a drag.
    private final class OwnPromise: PromiseReceiver {
        private let promise: NSFilePromiseProvider
        let fileNames = ["Out.txt"]

        init(_ promise: NSFilePromiseProvider) { self.promise = promise }

        func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                                  reader: @escaping @Sendable (URL, (any Error)?) -> Void) {
            guard let source = promise.delegate, let queue = source.operationQueue?(for: promise) else { fatal("the promise has no source") }
            let asked = Asked(promise: promise, source: source, place: folder.appendingPathComponent(source.filePromiseProvider(promise, fileNameForType: promise.fileType)))
            queue.addOperation {
                asked.ask { error in operationQueue.addOperation { reader(asked.place, error) } }
            }
        }
    }

    /// macOS asks away from the main thread.
    private struct Asked: @unchecked Sendable {
        let promise: NSFilePromiseProvider, source: any NSFilePromiseProviderDelegate, place: URL
        func ask(_ answered: @escaping @Sendable ((any Error)?) -> Void) { source.filePromiseProvider(promise, writePromiseTo: place, completionHandler: answered) }
    }

    private final class Delegate: NSObject, NSFilePromiseProviderDelegate {
        private(set) var asked = 0
        func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
            asked += 1
            return "a.txt"
        }
        func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) { completionHandler(nil) }
    }

    /// A picture dragged out of a browser is a promise, with the address that it has on the web.
    private final class PromiseWithAddress: NSFilePromiseProvider {
        static let address = NSPasteboard.PasteboardType("public.url")
        override func writableTypes(for board: NSPasteboard) -> [NSPasteboard.PasteboardType] { [Self.address] + super.writableTypes(for: board) }
        override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            type == Self.address ? "https://example.com/a.png" : super.pasteboardPropertyList(forType: type)
        }
    }

    private static func anItemIsAFileOrAPromise() throws {
        let board = Clipboard.ownBoard(), delegate = Delegate()
        defer { board.releaseGlobally() }
        board.clearContents()
        let both = NSPasteboardItem(), promised = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
        both.setString(URL(fileURLWithPath: "/dev/null").absoluteString, forType: .fileURL)
        both.setPropertyList("public.plain-text", forType: promised)
        let web = NSPasteboardItem()
        web.setString("https://example.com/", forType: NSPasteboard.PasteboardType("public.url"))
        let promise = NSFilePromiseProvider(fileType: "public.plain-text", delegate: delegate)
        try check(board.writeObjects([both, promise, "words" as NSString, web, PromiseWithAddress(fileType: "public.png", delegate: delegate)]), "The items were not put there.")
        try check(board.hasPromises, "The promise is not seen.")
        func read(_ room: Int) -> (kinds: [String], rest: Int, asked: Int) {
            var asked = 0
            let dropped = DroppedThings.read(board, room: room) { asked += $0 }
            return (dropped.things.map { thing in
                switch thing {
                case .file: "file"
                case .promise: "promise"
                }
            }, dropped.rest, asked)
        }
        let all = read(10), one = read(1)
        try check(all.kinds == ["file", "promise", "promise"] && all.rest == 1 && all.asked == 3, "The drop was read as \(all).")
        try check(one.kinds == ["file"] && one.rest == 3 && one.asked == 3, "With room for one it was read as \(one).")
    }

    /// The sender chooses the names, and the host removes what it is sent.
    private static func onlyWhatIsInTheFolderIsTouched() throws {
        let files = FileManager.default
        var folder: DropFolder? = try DropFolder()
        let path = try require(folder?.path, "There is no folder.")
        let outside = (path as NSString).deletingLastPathComponent + "/outside-\(getpid()).txt"
        try Data("kept".utf8).write(to: URL(fileURLWithPath: outside))
        defer { unlink(outside) }
        try check(name(folder?.take(outside)) == nil, "A file outside the folder was taken.")
        folder?.discard(outside)
        try check(name(folder?.take(path)) == nil && name(folder?.take(path + "/..")) == nil, "The folder itself was taken.")
        folder?.discard(path + "/..")
        try check(exists(outside) && exists(path), "Something outside the folder was removed.")

        try files.createSymbolicLink(atPath: path + "/link.txt", withDestinationPath: outside)
        try check(name(folder?.take(path + "/link.txt")) == nil && !exists(path + "/link.txt") && exists(outside), "A link was taken, or what it leads to was removed.")
        try files.createDirectory(atPath: path + "/a.pages/inner", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path + "/a.pages/inner/x"))
        try check(name(folder?.take(path + "/a.pages")) == nil && !exists(path + "/a.pages"), "A package was taken or stays.")
        try Data("part".utf8).write(to: URL(fileURLWithPath: path + "/part.txt"))
        folder?.discard(path + "/part.txt")
        try check(!exists(path + "/part.txt"), "A part of a file stays.")

        try Data("whole".utf8).write(to: URL(fileURLWithPath: path + "/a.txt"))
        var file = folder?.take(path + "/a.txt")
        guard case .received(let taken, let name) = file, name == "a.txt" else { return try check(false, "The file was refused.") }
        let kept = taken.path
        try check(!exists(path + "/a.txt") && exists(kept), "The file stays where its sender can replace it.")
        try check(Self.name(folder?.take(path + "/a.txt")) == nil, "One file was taken twice.")
        try Data("left".utf8).write(to: URL(fileURLWithPath: path + "/left.txt"))
        folder = nil
        try MainLoop.wait { !exists(path) }
        try check(exists(kept), "The file went with its folder.")
        file = nil
        try check(exists(outside), "Something outside the folder was removed.")
    }

    /// The name of a file that was taken.
    private static func name(_ file: DroppedFile?) -> String? {
        if case .received(_, let name) = file { name } else { nil }
    }
}
