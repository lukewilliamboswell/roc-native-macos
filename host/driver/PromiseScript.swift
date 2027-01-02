// A spec's steps for files that another app promises in a drag (cli/Spec.roc, docs/specs.adoc, "Steps").

import AppKit
import HostCore

/// The app that sends a drag. Its promises are AppKit's own, on a pasteboard of its own. But macOS has a
/// sender write only after a real drag, so this writes the file and answers when the spec says so.
@MainActor
final class ScriptedSender: NSObject, NSFilePromiseProviderDelegate {
    /// A pasteboard goes once nobody asks for a file on it.
    fileprivate final class Board {
        let board = Clipboard.ownBoard()
        deinit { board.releaseGlobally() }
    }

    /// AppKit's receiver of one promise. It is asked as in the app, and its answer comes from the spec.
    final class Promise: PromiseReceiver {
        let path: String
        private let receiver: any PromiseReceiver
        private var board: Board?
        fileprivate var asked: (folder: String, queue: OperationQueue, reader: @Sendable (URL, (any Error)?) -> Void)?

        fileprivate init(_ path: String, _ receiver: any PromiseReceiver, on board: Board) { (self.path, self.receiver, self.board) = (path, receiver, board) }

        var fileNames: [String] { receiver.fileNames }

        func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                                  reader: @escaping @Sendable (URL, (any Error)?) -> Void) {
            receiver.receivePromisedFiles(atDestination: folder, options: options, operationQueue: operationQueue) { _, _ in }
            asked = ((folder as NSURL).path ?? "", operationQueue, reader)
            board = nil
        }
    }

    /// The pasteboard of one drag, whose receivers answer when the spec says so.
    private final class Drag: Pasteboard {
        private let own: Board
        /// Runs once for each receiver, in order.
        private let wrap: (any PromiseReceiver) -> Promise

        init(_ own: Board, _ wrap: @escaping (any PromiseReceiver) -> Promise) { (self.own, self.wrap) = (own, wrap) }

        var changeCount: Int { own.board.changeCount }
        func clearContents() -> Int { own.board.clearContents() }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool { own.board.writeObjects(objects) }
        var types: [NSPasteboard.PasteboardType]? { own.board.types }
        var pasteboardItems: [NSPasteboardItem]? { own.board.pasteboardItems }
        func releaseGlobally() {}
        func string(forType type: NSPasteboard.PasteboardType) -> String? { own.board.string(forType: type) }
        func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [Any]? {
            guard let found = own.board.readObjects(forClasses: classes, options: options) else { return nil }
            var given: [Any] = []
            for object in found {
                if let receiver = object as? any PromiseReceiver { given.append(wrap(receiver)) } else { given.append(object) }
            }
            return given
        }
    }

    enum Thing { case file(String), promise(String) }

    struct Failed: Error {}

    private nonisolated static let queue = DispatchQueue(label: "roc-native-macos.spec.sender", qos: .userInitiated)

    /// What it has not sent, by path, the last first.
    private var promises: [String: [Promise]] = [:]

    /// Put the things on a pasteboard, as the app does in which the drag begins.
    func drag(_ things: [Thing]) -> (any Pasteboard)? {
        let own = Board()
        own.board.clearContents()
        // The pasteboard accepts the URL of a relative path, and then has nothing.
        let directory = FileManager.default.currentDirectoryPath
        var promised: [String] = [], next = 0
        let written = own.board.writeObjects(things.map { thing -> any NSPasteboardWriting in
            switch thing {
            case .file(let path): return NSURL(fileURLWithPath: path.hasPrefix("/") ? path : directory + "/" + path)
            case .promise(let path):
                promised.append(path)
                let provider = NSFilePromiseProvider(fileType: "public.data", delegate: self)
                provider.userInfo = FileEntry.name(at: path)
                return provider
            }
        })
        guard written else { return nil }
        return Drag(own) { [unowned self] receiver in
            guard next < promised.count else { fatal("a drag has more promises than were put there") }
            let path = promised[next], promise = Promise(path, receiver, on: own)
            next += 1
            promises[path, default: []].insert(promise, at: 0)
            return promise
        }
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { provider.userInfo as? String ?? "" }

    /// macOS asks for this only after a drag.
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(Failed())
    }

    /// The oldest promise of each path that is left, or the path that has none.
    func take(_ paths: [String]) -> (promises: [Promise], missing: String?) {
        var taken: [Promise] = []
        for path in paths {
            guard let promise = promises[path]?.popLast() else { return ([], path) }
            taken.append(promise)
        }
        return (taken, nil)
    }

    /// Write them as an app does, away from the main thread, until the drop has heard of each.
    /// Nothing asks for a file whose drop was over first, or that the app had no room for, so
    /// that one is not written.
    func send(_ promises: [(promise: Promise, source: String)], fails: Bool) async {
        // The folders come in order, so with one more every drop so far has asked.
        await withCheckedContinuation { asked in DropFolders.current.take { _ in asked.resume() } }
        for (promise, source) in promises {
            guard let asked = promise.asked else { continue }
            promise.asked = nil
            let path = asked.folder + "/" + FileEntry.name(at: promise.path), queue = asked.queue, reader = asked.reader
            await withCheckedContinuation { done in
                Self.queue.async {
                    // One that fails leaves a part of the file.
                    let isWhole = fails ? !FileManager.default.createFile(atPath: path, contents: Data("part".utf8))
                        : (try? FileManager.default.copyItem(atPath: source, toPath: path)) != nil
                    queue.addOperation {
                        reader(URL(fileURLWithPath: path), isWhole ? nil : Failed())
                        MainActorHop.post { done.resume() }
                    }
                }
            }
        }
    }
}

extension Host {
    private var sender: ScriptedSender? {
        if let sender = specSteps?.sender as? ScriptedSender { return sender }
        let sender = ScriptedSender()
        specSteps?.sender = sender
        return sender
    }

    /// Drop things, each given as what it is and its path.
    func specDrop(_ fields: [String], at zone: Node) {
        let things = stride(from: 0, to: fields.count - 1, by: 2).map { at -> ScriptedSender.Thing in
            switch fields[at] {
            case "file": .file(scratched(fields[at + 1]))
            case "promise": .promise(fields[at + 1])
            case let other: fatal("a drop has no \(other)")
            }
        }
        guard let board = sender?.drag(things) else { fatal("the pasteboard did not take a drop") }
        deliverDrop(from: board, at: zone)
    }

    func sendPromised(_ paths: [String], fails: Bool) -> Performed {
        guard let sender else { return .failed("nothing was promised", nil) }
        let (promises, missing) = sender.take(paths)
        if let missing { return .failed("no drop still waits for \(SpecSteps.quote(missing))", nil) }
        let sent = promises.map { ($0, scratched($0.path)) }
        return .later {
            await sender.send(sent, fails: fails)
            return .next
        }
    }

    /// Press the button in the zone, once it is there.
    func specStopDrop(_ fields: [String]) -> Performed {
        let zone: Node
        if fields.isEmpty {
            var zones: [Node] = []
            walkSpecTree(root) { if $0.name == "ui-drop-zone" { zones.append($0) } }
            guard zones.count == 1 else { return .failed("found \(zones.count) drop zones; stop-drop needs exactly one", nil) }
            zone = zones[0]
        } else {
            let (node, miss) = locateOne(Host.locator(fields).0, as: "drop zone")
            guard let node else { return miss }
            zone = node
        }
        if let blocked = blockedInteraction(at: zone) { return blocked }
        guard let drop = fileService?.incoming.first(where: { $0.target === zone }) else { return .failed("no drop is on its way there", nil) }
        return .later {
            await withCheckedContinuation { shown in drop.whenShown { shown.resume() } }
            // The zone shows it right after.
            await withCheckedContinuation { next in MainActorHop.post { next.resume() } }
            if let blocked = self.blockedInteraction(at: zone) { return blocked }
            guard let button = (zone.view as? DropZoneView)?.progress?.button else { return .failed("the drop zone has no Stop button", nil) }
            button.performClick(nil)
            return .next
        }
    }
}
