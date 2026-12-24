import AppKit
import HostCore
import HostObserve

/// Where copies go. AppKit's own does all of it. A spec gives one that can refuse.
protocol Pasteboard: AnyObject {
    /// Changes with every copy, by any app.
    var changeCount: Int { get }
    /// Empty it. The answer is the new `changeCount`.
    @discardableResult func clearContents() -> Int
    /// False when it takes nothing.
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
    /// The system keeps a pasteboard that a process made until this.
    func releaseGlobally()
}

extension NSPasteboard: Pasteboard {}

/// The clipboard as the process writes it. It outlives a page, because a copy that
/// a page asked for still happens after the page has gone.
@MainActor
package final class Clipboard {
    static let current = Clipboard()

    /// A place among the copies, from the turn that asked for one.
    package struct Ask {
        fileprivate let serial: UInt64
        fileprivate let count: Int
    }

    var board: any Pasteboard {
        get {
            if let given { return given }
            let board = Settings.current.clipboard == .general ? NSPasteboard.general : Self.ownBoard()
            given = board
            return board
        }
        set { given = newValue }
    }
    private var given: (any Pasteboard)?
    private var asks: UInt64 = 0
    /// The change that the newest copy made, and its place.
    private var last: (count: Int, serial: UInt64)?

    init(_ board: (any Pasteboard)? = nil) { given = board }

    /// An empty pasteboard that no other process has. The names of `withUniqueName`
    /// are only the time, and two apps that ask at once get the same pasteboard. The
    /// first of them to end then empties it for the other.
    nonisolated static func ownBoard() -> NSPasteboard {
        var random: (UInt64, UInt64) = (0, 0)
        arc4random_buf(&random, 16)
        return NSPasteboard(name: .init("roc-native-macos.\(random.0).\(random.1)"))
    }

    func ask() -> Ask {
        asks += 1
        return Ask(serial: asks, count: board.changeCount)
    }

    enum Outcome { case written, overtaken, refused }

    /// Whether something was copied after `ask`, here or in another app.
    private func isOvertaken(_ ask: Ask) -> Bool {
        let count = board.changeCount
        if count == ask.count { return false }
        // The only change can be an older copy of this app that took longer.
        guard let last, count == last.count else { return true }
        return last.serial > ask.serial
    }

    /// Replace the contents, unless something was copied after `ask`. When the
    /// pasteboard refuses, it can be empty.
    func put(_ objects: [any NSPasteboardWriting], for ask: Ask) -> Outcome {
        guard !isOvertaken(ask) else { return .overtaken }
        let board = board, count = board.clearContents()
        let isWritten = board.writeObjects(objects)
        // One that failed is no later copy, so an older one that takes longer still goes in.
        last = (count, isWritten ? ask.serial : 0)
        return isWritten ? .written : .refused
    }

    /// The change count that the newest copy left, also one that the pasteboard refused.
    var countAfterCopy: Int? { last?.count }

    /// The end of a process that had a pasteboard of its own.
    func discard() {
        guard Settings.current.clipboard == .own, let board = given else { return }
        given = nil
        board.releaseGlobally()
    }
}

/// `Clipboard` in Roc: kinds 19, 64 and 261.
@MainActor
final class PasteboardService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(19), .byItself(64), .byItself(261)]
    nonisolated static let maxText = 1 << 20, maxPicture = 32 << 20, maxFiles = 256
    /// How a PNG file begins (https://www.w3.org/TR/png-3/#3PNGsignature).
    private nonisolated static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    enum Failure {
        case unavailable, notAPicture, unreadable, gone, notSaved, overtaken

        /// The byte of the answer with tag 266.
        var code: UInt8 {
            switch self {
            case .unavailable: 1
            case .notAPicture: 2
            case .unreadable: 3
            case .gone: 4
            case .notSaved: 5
            case .overtaken: 6
            }
        }
    }

    /// What a job found to copy.
    /// The files stay the app's to use until their paths are on the pasteboard.
    private enum Found {
        case picture(Data), paths([String], of: [FileEntry]), nothing(Failure)
    }

    private let context: ServiceContext
    var inFlight = InFlight.current
    /// What holds a quit until the page has had its turn for the answer.
    private var answered: [UInt64: InFlightClaim] = [:]
    private var pageIsDone = false

    init(_ context: ServiceContext) { self.context = context }

    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? { InFlightClaim(.copied, in: inFlight) }
    func copyAsk(_ kind: UInt16) -> Clipboard.Ask? { context.clipboard().ask() }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard progressMS == 0 else { fatal("a copy expects no progress") }
        guard let request = context.requests[id]?.request else { return }
        let ask = context.takeCopyAsk() ?? context.clipboard().ask()
        let claim = context.takeQuitClaim() ?? InFlightClaim(.copied, in: inFlight)
        switch kind {
        case 19:
            guard handles.isEmpty else { fatal("a copy of text expects no handles") }
            let text = r.str(), html = r.u8() == 0 ? nil : r.str()
            guard text.utf8.count <= Self.maxText, (html?.utf8.count ?? 0) <= Self.maxText else { fatal("contract: a copy was sent more text than it takes") }
            // In the turn that asks, so that a Paste after it finds the text.
            answerNow(request, Self.write([Self.item(text, html)], to: context.clipboard(), for: ask), claim)
        case 64:
            guard handles.count == 1, r.u8() == 1 else { fatal("a copy of a picture expects one file") }
            let entry = context.resolve(handles[0]), start = r.u64(), length = r.u64()
            guard length <= UInt64(Self.maxPicture) else { fatal("contract: a copy was sent a larger picture than it takes") }
            prepare(request, ask, claim) { Self.picture(entry, start, Int(length), $0) }
        case 261:
            guard (1...Self.maxFiles).contains(handles.count) else { fatal("contract: a copy was sent \(handles.count) files") }
            let entries = handles.map(context.resolve)
            // The first goes with its last holder, and nobody knows the name of the second.
            guard !entries.contains(where: { $0.isTemporary || $0.isAppsOwn }) else { return answerNow(request, .notSaved, claim) }
            prepare(request, ask, claim) { Self.paths(entries, $0) }
        default: fatal("effect kind \(Int(kind)) is not supported by this host")
        }
    }

    /// An app that takes HTML from a pasteboard can read it as Latin-1 unless it says
    /// what it is.
    private static func item(_ text: String, _ html: String?) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let html { item.setString("<meta charset=\"utf-8\">" + html, forType: .html) }
        item.setString(text, forType: .string)
        return item
    }

    private nonisolated static func picture(_ entry: FileEntry, _ start: UInt64, _ length: Int, _ job: FileJob) -> Found {
        guard start <= entry.size, UInt64(length) <= entry.size - start else { return .nothing(.unreadable) }
        var bytes = Data(count: length)
        guard bytes.withUnsafeMutableBytes({ entry.fill($0, from: start, for: job) }) else { return .nothing(.unreadable) }
        guard bytes.starts(with: signature) else { return .nothing(.notAPicture) }
        return .picture(bytes)
    }

    private nonisolated static func paths(_ entries: [FileEntry], _ job: FileJob) -> Found {
        var paths: [String] = []
        paths.reserveCapacity(entries.count)
        for entry in entries {
            _ = job.next()
            guard let path = entry.currentPath() else { return .nothing(.gone) }
            paths.append(path)
        }
        return .paths(paths, of: entries)
    }

    /// Get what is copied off the main thread, and then write it. Nothing stops that: a
    /// page that no longer waits loses only the answer.
    private func prepare(_ request: ServiceRequest, _ ask: Clipboard.Ask, _ claim: InFlightClaim, _ find: @escaping @Sendable (FileJob) -> Found) {
        let observation = context.observe(request.id), work = context.requests[request.id]?.work
        observation?.step(.startWork)
        let pending = context.requests.claimWork(), clipboard = context.clipboard()
        context.requests.holdPending(request)
        guard let files = context.fileService() else { fatal("a copy needs the file service") }
        files.reads.add(FileJob(counting: work)) { [weak self] job in
            let measurement = observation?.begin()
            let found = find(job)
            var outcome = ObserveOutcome.ok
            if case .nothing = found { outcome = .failed }
            let timing = measurement?.finish(outcome)
            MainActorFIFO.shared.post {
                work?.count(.mainWake)
                defer {
                    work?.recordLate()
                    pending.finish()
                }
                let failure = Self.write(found, to: clipboard, for: ask)
                guard let self, self.context.requests.contains(request) else { return claim.end() }
                if let timing { observation?.accept(timing) }
                self.answer(request, failure, claim)
            }
        }
    }

    private static func write(_ found: Found, to clipboard: Clipboard, for ask: Clipboard.Ask) -> Failure? {
        let objects: [any NSPasteboardWriting]
        switch found {
        case .nothing(let failure): return failure
        case .paths(let paths, _): objects = paths.map { NSURL(fileURLWithPath: $0, isDirectory: false) }
        case .picture(let bytes):
            let item = NSPasteboardItem()
            item.setData(bytes, forType: .png)
            objects = [item]
        }
        return write(objects, to: clipboard, for: ask)
    }

    private static func write(_ objects: [any NSPasteboardWriting], to clipboard: Clipboard, for ask: Clipboard.Ask) -> Failure? {
        switch clipboard.put(objects, for: ask) {
        case .written: nil
        case .overtaken: .overtaken
        case .refused: .unavailable
        }
    }

    /// The outcome is known in the turn that asked. Its answer comes before input that
    /// waits, so that an Undo behind a Cut takes back that Cut.
    private func answerNow(_ request: ServiceRequest, _ failure: Failure?, _ claim: InFlightClaim) {
        hold(claim, for: request)
        context.answerNow(request, failure == nil ? 265 : 266, failure.map { [$0.code] } ?? [])
    }

    private func answer(_ request: ServiceRequest, _ failure: Failure?, _ claim: InFlightClaim) {
        hold(claim, for: request)
        context.answer(request, tag: failure == nil ? 265 : 266, failure.map { [$0.code] } ?? [], last: true)
    }

    private func hold(_ claim: InFlightClaim, for request: ServiceRequest) {
        guard !pageIsDone else { return claim.end() }
        answered[request.id] = claim
        context.requests.whenOver(request) { [weak self] in self?.answered.removeValue(forKey: request.id)?.end() }
    }

    /// The app is certain to end, so no turn comes for an answer. What is being read is
    /// still copied.
    func stopStarting() {
        pageIsDone = true
        for claim in answered.values { claim.end() }
        answered.removeAll()
    }

    func teardown() { stopStarting() }
}
