import AppKit
import HostCore
import Synchronization
import UniformTypeIdentifiers

// Dragging a file out of the app. The drag promises one file by its name. Once
// somebody has taken it, macOS asks for the content, and the app makes the file then.

/// What an app or the Finder waits for: the file that somebody dropped there. It is
/// answered once. If the app lets go of it, they hear that there is no file.
final class DropPlace: ExclusiveResource, Sendable {
    /// macOS lets any thread call this handler.
    struct Answer: @unchecked Sendable { let completed: ((any Error)?) -> Void }

    /// Whoever takes the place answers it.
    struct Taken: Sendable {
        /// It keeps the access that the App Sandbox gives for this place.
        let file: GivenFile
        fileprivate let answer: Answer
        /// The file among those that a quit waits for.
        let saved: UInt64

        /// Nil says that the file is there.
        func finish(_ failure: FileWriter.Failure?) { answer.completed(failure) }
    }

    private let file: GivenFile, name: String
    private let state: Mutex<(answer: Answer, claim: InFlightClaim)?>

    init(_ file: GivenFile, name: String, in files: InFlight, _ completed: @escaping ((any Error)?) -> Void) {
        (self.file, self.name) = (file, name)
        let answer = Answer(completed: completed)
        state = Mutex((answer, InFlightClaim(.saved(name), in: files)))
    }

    /// Nil when the place was answered before. A quit sees how far `job` has come.
    func take(for job: FileJob) -> Taken? {
        guard let (answer, claim) = state.withLock({ state in
            defer { state = nil }
            return state
        }) else { return nil }
        return Taken(file: file, answer: answer, saved: claim.pass(on: .saved(name), job))
    }

    /// Nobody makes this file.
    func close() {
        let waiting = state.withLock { state in
            defer { state = nil }
            return state
        }
        waiting?.answer.completed(FileWriter.Failure.cancelled)
        waiting?.claim.end(.notMade)
    }

    deinit { close() }
}

/// The file that one drag promises. The provider keeps it, and macOS keeps the
/// provider for as long as somebody can ask.
final class FilePromise: NSObject, NSFilePromiseProviderDelegate {
    /// Runs on the main thread, after the input that came before.
    typealias Wanted = @MainActor @Sendable (DropPlace) -> Void

    private let name: String
    private let files: InFlight
    private let wanted: Wanted

    private init(_ name: String, in files: InFlight, _ wanted: @escaping Wanted) {
        (self.name, self.files, self.wanted) = (name, files, wanted)
    }

    /// The delegate only passes the request on, so this queue never waits.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    @MainActor
    static func provider(_ name: String, in files: InFlight = .current, _ wanted: @escaping Wanted) -> NSFilePromiseProvider {
        let promise = FilePromise(name, in: files, wanted)
        let type = UTTypeReference(filenameExtension: (name as NSString).pathExtension)?.identifier ?? "public.data"
        let provider = NSFilePromiseProvider(fileType: type, delegate: promise)
        // The provider doesn't keep its delegate.
        provider.userInfo = promise
        return provider
    }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { name }

    nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        let place = DropPlace(GivenFile(url as NSURL), name: name, in: files, completionHandler)
        MainActorFIFO.shared.post { [wanted] in wanted(place) }
    }
}

extension Host {
    /// Ask the app for the file of a drag that began in `view`, after the input that
    /// came before. A place that finds no app any more is closed.
    func askForFile(_ place: DropPlace, from view: NSView, at target: @escaping @MainActor () -> (node: Node, lift: UInt64)?) {
        closeAnswers()
        inOrder(of: view) { [weak self] in
            guard let self else { return place.close() }
            guard let (node, lift) = target(), let owner = window(of: node) else {
                ignore("drag-out", .elementLeft, in: nil)
                return place.close()
            }
            ask(for: place, lift, at: node, in: owner)
        }
    }

    private func ask(for place: DropPlace, _ lift: UInt64, at node: Node, in owner: WindowHost) {
        guard filesTargetIsMounted(node, in: owner) else {
            ignore("drag-out", .elementLeft, in: owner)
            return place.close()
        }
        switch directTurn() {
        case .run: break
        case .deferred:
            return post { [weak self, weak node, weak owner] in
                guard let self, let node, let owner else { return place.close() }
                self.ask(for: place, lift, at: node, in: owner)
            }
        default: return place.close()
        }
        let isAsked = sendHandles("drag-out", at: node, in: owner) {
            guard let box = pageHandles.mint(place, as: .place) else { return nil }
            var record: [UInt8] = []
            Wire.putU64(&record, lift)
            return (record, [box])
        }
        if !isAsked { place.close() }
    }
}

// MARK: - The view

/// `ui-drag-source`: a view around one child, from which the user drags a file. A
/// control in it takes its own press. Any other press comes here, and goes on to the
/// row or tile around the view unless it becomes a drag.
@MainActor
final class DragSourceView: NSView, NSDraggingSource {
    weak var host: Host?
    var fileName = ""
    private var child: NSView?
    /// Hands a drag to AppKit.
    var begin: @MainActor (DragSourceView, NSDraggingItem, NSEvent) -> Void = { $0.beginDraggingSession(with: [$1], event: $2, source: $0) }

    /// How far the pointer moves before a press is a drag, in points.
    private static let slack = 4.0

    nonisolated override var isFlipped: Bool { true }

    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        if let view { addSubview(view) }
    }

    func promise(in files: InFlight = .current) -> NSFilePromiseProvider {
        FilePromise.provider(fileName, in: files) { [weak self] place in
            guard let self, let host else { return place.close() }
            host.askForFile(place, from: self) { [weak self] in
                self.flatMap { view in view.host?.byView[ObjectIdentifier(view)].map { ($0, 0) } }
            }
        }
    }

    /// A window without a title bar to see would move with the press.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let host, let window, let owner = host.byView[ObjectIdentifier(self)].flatMap(host.window(of:)) else { return super.mouseDown(with: event) }
        let from = event.locationInWindow, place = convert(from, from: nil)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            // A turn can take the row away while the button is down.
            guard self.window === window else { return host.ignore("select", .elementLeft, in: owner) }
            if next.type == .leftMouseUp {
                // A turn can also move the row, so the click goes where the source is now.
                // Whoever gets the press follows it to its release.
                let now = convert(place, to: nil), way = NSSize(width: now.x - from.x, height: now.y - from.y)
                NSApp.postEvent(Self.moved(next, by: way), atStart: true)
                return super.mouseDown(with: Self.moved(event, by: way))
            }
            let to = next.locationInWindow
            guard max(abs(to.x - from.x), abs(to.y - from.y)) >= Self.slack, host.canTurn() else { continue }
            let item = NSDraggingItem(pasteboardWriter: promise())
            item.setDraggingFrame(bounds, contents: picture())
            return begin(self, item, event)
        }
    }

    private static func moved(_ event: NSEvent, by way: NSSize) -> NSEvent {
        if way == .zero { return event }
        let place = NSPoint(x: event.locationInWindow.x + way.width, y: event.locationInWindow.y + way.height)
        return NSEvent.mouseEvent(with: event.type, location: place, modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber,
                                  context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) ?? event
    }

    private func picture() -> NSImage? {
        guard let shown = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: shown)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(shown)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}

@MainActor
final class DragSourceKind: ElementHandler, ElementKind {
    static let names = ["ui-drag-source"]

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        guard host.grants.contains(.files) else { fatal("Ui.drag_source needs Grants.files in the app's grants") }
        let view = DragSourceView()
        view.host = host
        return view
    }

    func isPaintOnly(_ attr: String) -> Bool { attr == "drag-out" }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard name == "drag-out", let view = n.view as? DragSourceView else { return false }
        view.fileName = value ?? ""
        return true
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.content = .container(LayoutFrameContainer(insets: LayoutInsets("0 0 0 0", usual: "0 0 0 0"))) }

    func refresh(_ n: Node) {
        guard let view = n.view as? DragSourceView else { return }
        host?.holdOne(n, in: view.hold)
    }

    func detach(_ n: Node) { (n.view as? DragSourceView)?.host = nil }
}
