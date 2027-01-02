import AppKit
import HostCore
import HostObserve

/// Where a URL or a file goes to be opened in another app. macOS does it for an app
/// that a person uses. A spec and the host tests give one that opens nothing.
protocol Opener: Sendable {
    /// Open a URL in its default app. `done` hears whether an app took it.
    func open(_ url: URL, _ done: @escaping @Sendable (Bool) -> Void)
    /// Select files in Finder.
    func show(_ files: [URL])
}

/// AppKit lets any thread make both calls, and they can wait for other processes, so
/// the main thread makes neither
/// (https://developer.apple.com/documentation/appkit/nsworkspace).
struct SystemOpener: Opener {
    func open(_ url: URL, _ done: @escaping @Sendable (Bool) -> Void) {
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in done(error == nil) }
    }

    func show(_ files: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(files) }
}

/// `Workspace` in Roc: kinds 228 to 230.
@MainActor
final class WorkspaceService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(228), .byItself(229), .byItself(230)]
    nonisolated static let maxURL = 4096, maxFiles = 256

    /// The byte of the answer with tag 261.
    enum Failure: UInt8, Sendable {
        case invalidURL = 1, notOpened, gone, notSaved
    }

    private enum Outcome: Sendable {
        case opened, shown(missing: Int), failed(Failure)

        var answer: (tag: UInt16, body: [UInt8], outcome: ObserveOutcome) {
            switch self {
            case .opened: (260, [], .ok)
            case .shown(let missing): (260, [UInt8(missing & 0xFF), UInt8(missing >> 8)], .ok)
            case .failed(let why): (261, [why.rawValue], .failed)
            }
        }
    }

    private let context: ServiceContext
    let opener: any Opener
    var inFlight = InFlight.current
    /// One at a time, so that the last click ends in front. Apart from the reads of
    /// files, so that long ones don't hold up a click.
    let jobs = FileJobs(on: DispatchQueue(label: "roc-native-macos.workspace", qos: .userInitiated, attributes: .concurrent), places: 1)

    init(_ context: ServiceContext, opener: (any Opener)? = nil) {
        self.context = context
        self.opener = opener ?? (Settings.current.opensOtherApps ? SystemOpener() : RecordedOpener())
    }

    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? { InFlightClaim(.opening, in: inFlight) }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard progressMS == 0 else { fatal("a request to open something expects no progress") }
        guard let request = context.requests[id]?.request else { return }
        let opener = opener, claim = context.takeQuitClaim() ?? InFlightClaim(.opening, in: inFlight)
        switch kind {
        case 228:
            guard handles.isEmpty else { fatal("a URL to open expects no handles") }
            let text = r.str()
            guard text.utf8.count <= Self.maxURL else { fatal("contract: a request to open a URL was sent \(text.utf8.count) bytes") }
            // The scheme of what macOS gets decides, and not the text.
            guard let url = URL(string: text), let scheme = url.scheme, Self.isComplete(url, scheme) else { return answer(request, .failed(.invalidURL)) }
            guard context.grants.admits(scheme: scheme) else { return context.answer(request, tag: 253, [], .last(.failed)) }
            run(request, claim) { _, done in opener.open(url) { done($0 ? .opened : .failed(.notOpened)) } }
        case 229:
            guard handles.count == 1 else { fatal("a file to open expects one handle") }
            let entry = context.resolve(handles[0])
            guard Self.isThePersons(entry) else { return answer(request, .failed(.notSaved)) }
            run(request, claim) { _, done in
                guard let path = entry.presentPath() else { return done(.failed(.gone)) }
                // The entry can carry the app's access to the path.
                opener.open(Self.url(path)) { isOpen in withExtendedLifetime(entry) { done(isOpen ? .opened : .failed(.notOpened)) } }
            }
        case 230:
            guard (1...Self.maxFiles).contains(handles.count) else { fatal("contract: Finder was sent \(handles.count) files") }
            let entries = handles.map(context.resolve), saved = entries.filter(Self.isThePersons)
            guard !saved.isEmpty else { return answer(request, .failed(.notSaved)) }
            run(request, claim) { job, done in
                let paths = saved.compactMap { entry in
                    _ = job.next()
                    return entry.presentPath()
                }
                guard !paths.isEmpty else { return done(.failed(.gone)) }
                withExtendedLifetime(saved) { opener.show(paths.map(Self.url)) }
                done(.shown(missing: entries.count - paths.count))
            }
        default: fatal("effect kind \(Int(kind)) is not supported by this host")
        }
    }

    /// A web address needs a host. The schemes of other apps have rules of their own.
    private static func isComplete(_ url: URL, _ scheme: String) -> Bool {
        !["http", "https"].contains(scheme.lowercased()) || url.host?.isEmpty == false
    }

    /// Whether the person has the file. One that a job built goes with its last holder,
    /// and nobody knows the name of one that the app stored.
    private static func isThePersons(_ entry: FileEntry) -> Bool { !entry.isTemporary && !entry.isAppsOwn }

    private nonisolated static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    /// Look and open off the main thread. Nothing stops that: a page that no longer
    /// waits loses only the answer.
    private func run(_ request: ServiceRequest, _ claim: InFlightClaim, _ body: @escaping @Sendable (FileJob, @escaping @Sendable (Outcome) -> Void) -> Void) {
        let observation = context.observe(request.id), work = context.requests[request.id]?.work
        observation?.step(.startWork)
        let pending = context.requests.claimWork()
        context.requests.holdPending(request)
        jobs.add(FileJob(counting: work)) { [self] job in
            let begun = observation?.begin()
            body(job) { [weak self] outcome in
                // The work ends when macOS has answered.
                let timing = begun.map { EffectJob.end($0.token, outcome.answer.outcome) }
                MainActorFIFO.shared.post {
                    work?.count(.mainWake)
                    defer {
                        work?.recordLate()
                        pending.finish()
                        claim.end()
                    }
                    guard let self, self.context.requests.contains(request) else { return }
                    if let timing { observation?.accept(timing) }
                    self.answer(request, outcome)
                }
            }
            begun?.pause()
        }
    }

    private func answer(_ request: ServiceRequest, _ outcome: Outcome) {
        let answer = outcome.answer
        context.answer(request, tag: answer.tag, answer.body, .last(answer.outcome))
    }
}
