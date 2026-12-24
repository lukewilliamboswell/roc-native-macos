import AppKit
import HostCore

/// The links and files that macOS asks the app to open and the notifications that the
/// person clicked or answered with a button, in order. They wait here
/// until a turn of the app has read them: before the first turn, during a reload
/// and while nothing subscribes. So the app keeps this, and not a page. It has no
/// limit, because each entry is something that a person did.
@MainActor
package final class OpenRequests {
    static let current = OpenRequests()

    enum Asked: Equatable { case link(String), files([String]), notification(String, button: String?), reopened }

    /// The person clicked the notification with this tag, or pressed this button of it.
    package static func clicked(_ tag: String, button: String?) {
        guard let app = NSApp?.delegate as? AppDelegate else { return current.add(clicked: tag, button: button) }
        app.takeRequest { $0.add(clicked: tag, button: button) }
    }

    enum Stage {
        case waits, opening(FileJob), opened(OpenedFiles)
        /// An answer with it is on its way to a turn.
        case sent
    }

    @MainActor
    final class Request {
        let asked: Asked
        /// The files that it names, until the app has them.
        fileprivate let given: [GivenFile]
        fileprivate(set) var stage = Stage.waits
        /// Its disk has stopped answering, so that others can pass.
        fileprivate(set) var stalled = false
        /// Counts how often its files began to open, for a notice that comes late.
        fileprivate var attempt = 0
        fileprivate var saidLost = false

        fileprivate init(_ asked: Asked, _ given: [GivenFile] = []) { (self.asked, self.given) = (asked, given) }
    }

    fileprivate(set) var waiting: [Request] = []
    /// The service of the page, while something subscribes.
    fileprivate weak var service: OpenRequestService?
    private var said = false
    var say: (String) -> Void = { fputs("roc-native-macos: \($0)\n", __stderrp) }

    init() {}

    /// Files that come together are one request, and each link is one.
    func add(_ urls: [URL]) {
        var files: [GivenFile] = []
        func endFiles() {
            if !files.isEmpty { waiting.append(Request(.files(files.map { $0.path ?? "" }), files)) }
            files = []
        }
        for url in urls {
            let url = url as NSURL
            if url.isFileURL {
                files.append(GivenFile(url))
            } else {
                endFiles()
                waiting.append(Request(.link(url.absoluteString ?? "")))
            }
        }
        endFiles()
        service?.changed()
    }

    func addReopened() {
        waiting.append(Request(.reopened))
        service?.changed()
    }

    /// Whether something subscribes.
    var isHeard: Bool { service != nil }

    func add(clicked tag: String, button: String? = nil) {
        waiting.append(Request(.notification(tag, button: button)))
        service?.changed()
    }

    /// Tell the author once that the app never hears of a request. Call it when the
    /// page has had its first turn.
    func sayIfUnheard() {
        guard !said, service == nil, !waiting.isEmpty else { return }
        said = true
        say("macOS asked the app to open something, and it waits because nothing subscribes to App.events.")
    }

    /// The app ends, so nothing that waits is ever heard. Say so once for each. A link
    /// can carry a secret, such as a sign-in code, so say only its scheme.
    func sayIfLost() {
        for request in waiting where !request.saidLost {
            request.saidLost = true
            let what = switch request.asked {
            case .link(let url): "a link of the scheme \(url.prefix { $0 != ":" })"
            case .files(let paths): paths.joined(separator: ", ")
            case .notification(let tag, _): "what the notification \(tag) is about"
            case .reopened: "its windows again"
            }
            say("the app ends before it could open \(what)")
        }
    }
}

/// Gives the requests to the newest subscription of `App.events`, one at a time and
/// each in a turn of its own.
@MainActor
final class OpenRequestService: ServiceHandler {
    static let kind: UInt16 = 224, answer: UInt16 = 256
    let kinds: [ServiceKind] = [.byItself(OpenRequestService.kind)]
    private let context: ServiceContext
    lazy var queue = OpenRequests.current
    lazy var inFlight = InFlight.current
    private var subscribers: [ServiceRequest] = []
    private var sent: (request: OpenRequests.Request, to: ServiceRequest)?
    /// Holds a quit while a request waits that some subscriber will hear.
    private var claim: InFlightClaim?
    private var scheduled = false
    private var ending = false

    init(_ context: ServiceContext) { self.context = context }

    func allowsUpdates(_ kind: UInt16) -> Bool { true }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0, r.done else { fatal("a subscription to App.events takes no handles or body") }
        guard let subscriber = context.requests[id]?.request else { return }
        subscribers.append(subscriber)
        queue.service = self
        context.requests.whenHeard(subscriber) { [weak self] in self?.heard() }
        changed()
    }

    func cancel(_ id: UInt64) -> Bool {
        guard let index = subscribers.firstIndex(where: { $0.id == id }) else { return false }
        let subscriber = subscribers.remove(at: index)
        if let sent, sent.to == subscriber {
            sent.request.stage = .waits
            self.sent = nil
        }
        if subscribers.isEmpty { stop() } else { changed() }
        return true
    }

    func stopStarting() {
        ending = true
        if !subscribers.isEmpty { queue.sayIfLost() }
        holdQuit()
    }

    func teardown() {
        subscribers = []
        stop()
    }

    /// A request came, or was read, or can go on.
    fileprivate func changed() {
        holdQuit()
        guard !scheduled, !queue.waiting.isEmpty else { return }
        scheduled = true
        context.post { [weak self] in
            self?.scheduled = false
            self?.sendNext()
        }
    }

    /// `reopen`, and `open-url` and `open-files` before the first turn or later. The app
    /// gets them as it gets those of macOS.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard ["reopen", "open-url", "open-files"].contains(line.verb) else { return nil }
        guard let app = NSApp.delegate as? AppDelegate else { return .failed("the app has no delegate", nil) }
        let urls: [URL]
        switch line.verb {
        case "reopen":
            guard line.fields.isEmpty else { return .failed("reopen takes no arguments", nil) }
            let onScreen = host.documentWindows.contains { !$0.isUnseen && $0.state != .minimized }
            // AppKit does this for an app with a window in the Dock.
            if app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: onScreen) { host.showWindowForRequest() }
            return .next
        case "open-url":
            guard line.fields.count == 1, let url = URL(string: line.fields[0]), url.scheme != nil else {
                return .failed("\(Host.quote(line.fields.first ?? "")) is not a URL", nil)
            }
            urls = [url]
        case "open-files":
            guard !line.fields.isEmpty else { return .failed("open-files needs a file", nil) }
            urls = line.fields.map { URL(fileURLWithPath: host.scratched($0)) }
        default: return nil
        }
        app.application(NSApp, open: urls)
        return .next
    }

    /// Nothing subscribes, so the requests are again as they came.
    private func stop() {
        for request in queue.waiting {
            if case .opening(let job) = request.stage { context.fileService()?.cancelSelection(job) }
            request.stage = .waits
            request.stalled = false
        }
        sent = nil
        if queue.service === self { queue.service = nil }
        holdQuit()
    }

    private func holdQuit() {
        if ending || subscribers.isEmpty || queue.waiting.isEmpty {
            claim?.end()
            claim = nil
        } else if claim == nil {
            claim = InFlightClaim(.given, in: inFlight)
        }
    }

    func sendNext() {
        guard sent == nil, !ending, !subscribers.isEmpty else { return }
        for request in queue.waiting {
            switch (request.stage, request.asked) {
            case (.opened(let files), _): return send(request, files)
            case (.waits, .link(let url)):
                var body: [UInt8] = [1]
                Wire.putStr(&body, url)
                return send(request, body, [])
            case (.waits, .notification(let tag, let button)):
                var body: [UInt8] = [3]
                Wire.putStr(&body, tag)
                body.append(button == nil ? 0 : 1)
                if let button { Wire.putStr(&body, button) }
                return send(request, body, [])
            case (.waits, .reopened): return send(request, [4], [])
            case (.waits, .files):
                guard context.grants.contains(.files) else { return send(request, OpenedFiles(refusing: request.given.count)) }
                open(request)
                return
            case (.opening, _):
                if !request.stalled { return }
            case (.sent, _): return
            }
        }
    }

    private func open(_ request: OpenRequests.Request) {
        context.closeAnswers()
        guard !subscribers.isEmpty else { return }
        request.attempt += 1
        let attempt = request.attempt
        let onStall: @Sendable () -> Void = { [weak self, weak request] in
            MainActorHop.post {
                guard let self, let request, request.attempt == attempt, case .opening = request.stage, !request.stalled else { return }
                request.stalled = true
                self.context.say("The disk of a file that macOS asked the app to open does not answer, so later requests go first.")
                self.changed()
            }
        }
        let job = context.openFiles(request.given, onStall) { [weak self, weak request] files in
            guard let self, let request, case .opening = request.stage else { return }
            request.stage = .opened(files)
            request.stalled = false
            self.changed()
        }
        if let job { request.stage = .opening(job) }
    }

    private func send(_ request: OpenRequests.Request, _ files: OpenedFiles) {
        // An open group of answers keeps the handles that its handlers let go.
        context.closeAnswers()
        guard !subscribers.isEmpty else { return }
        let (record, handles) = files.mint(in: context.pageHandles)
        send(request, [2] + record, handles)
    }

    private func send(_ request: OpenRequests.Request, _ body: [UInt8], _ handles: [UnsafeMutableRawPointer]) {
        // A button leaves the person where they are.
        if case .notification(_, button: .some) = request.asked {} else { context.showWindow() }
        guard let subscriber = subscribers.last else {
            for handle in handles { context.pageHandles.releaseUnsent(handle) }
            return
        }
        sent = (request, subscriber)
        request.stage = .sent
        context.deliverAlone(subscriber, Self.answer, body, handles)
    }

    /// The app's handler has the request. What the turn does next can end the
    /// subscription, and must not bring the request back.
    private func heard() {
        guard let sent else { return }
        self.sent = nil
        queue.waiting.removeAll { $0 === sent.request }
        changed()
    }
}
