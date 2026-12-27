import AppKit
import HostCore
import HostObserve
import Synchronization

/// Where copies go, and what a paste reads. AppKit's own does all of it. A spec gives one that can refuse.
protocol Pasteboard: AnyObject {
    /// Changes with every copy, by any app.
    var changeCount: Int { get }
    /// Empty it. The answer is the new `changeCount`.
    @discardableResult func clearContents() -> Int
    /// False when it takes nothing.
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
    /// The types of all that it has.
    var types: [NSPasteboard.PasteboardType]? { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    /// An object of the first class that fits, for each item that fits one.
    func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [Any]?
    /// The texts of all its items, a line for each.
    func string(forType type: NSPasteboard.PasteboardType) -> String?
    /// The system keeps a pasteboard that a process made until this.
    func releaseGlobally()
}

extension NSPasteboard: Pasteboard {}

extension Pasteboard {
    /// Whether it says that it has a file. In the App Sandbox, to read an address is to get access
    /// to the file, so what only wants to know looks at the type.
    var hasFiles: Bool { types?.contains(.fileURL) == true }

    /// Whether one of the first files has a usable address. An app can give the type without one.
    var hasFileAddress: Bool {
        guard types?.contains(.fileURL) == true, let items = pasteboardItems else { return false }
        return items.lazy.filter { $0.types.contains(.fileURL) }.prefix(PasteboardFiles.part).contains { $0.fileURL != nil }
    }
}

extension NSPasteboardItem {
    /// Another process answers, so this takes about a tenth of a millisecond.
    var fileURL: NSURL? {
        guard let list = propertyList(forType: .fileURL), let url = NSURL(pasteboardPropertyList: list, ofType: .fileURL),
              url.isFileURL else { return nil }
        return url
    }
}

/// The files of one paste, and its pictures if the app takes them. Apple doesn't say that a pasteboard may be used off
/// the main thread, so that thread reads them, a few at a time between
/// other work, and the first few at once. When something else is copied meanwhile, the items
/// that are left have nothing, and count as refused. The pictures are read at once, because the
/// copy of a picture is the only one there is. A drop is read whole (`DroppedThings`).
@MainActor
final class PasteboardFiles {
    struct Part: Sendable {
        var things: [PastedThing] = []
        /// How many things the part has, also when none was read.
        var count = 0
    }

    nonisolated static let part = 16
    /// How many are only counted at a time, which asks no other process.
    private static let counted = 1024
    /// An address of any kind (https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/url).
    static let address = NSPasteboard.PasteboardType("public.url")

    private var items: ArraySlice<NSPasteboardItem>
    /// By the place of its item, until its part is read.
    private var pictures: [Int: PastedThing] = [:]
    /// The file for an address, and the place of its item.
    private let give: (NSURL, Int) -> GivenFile
    private let heard: (Int) -> Void
    private var first: Part?

    /// `mostPictures` is how many the app has room for, and `heard` is told how many items each part asked for.
    init(_ board: any Pasteboard, mostPictures: Int = 0, _ limits: PastedPicture.Limits = .init(), heard: @escaping (Int) -> Void, _ give: @escaping (NSURL, Int) -> GivenFile) {
        (items, self.give, self.heard) = ((board.pasteboardItems ?? [])[...], give, heard)
        if mostPictures > 0, board.hasPictures { takePictures(mostPictures, limits) }
        first = read()
    }

    private func takePictures(_ most: Int, _ limits: PastedPicture.Limits) {
        var asked = 0, bytes = 0
        for (place, item) in zip(items.indices, items) {
            guard let form = PastedPicture.form(of: item) else { continue }
            guard asked < most, bytes < limits.asked else {
                // It still counts.
                pictures[place] = .gone
                continue
            }
            asked += 1
            // Nil when the app that copied it doesn't deliver.
            let picture = item.data(forType: form.type).map { PastedPicture(form: form, bytes: $0) }
            bytes += picture?.bytes.count ?? 0
            pictures[place] = picture.flatMap { $0.fits(limits) && bytes <= limits.asked ? .picture($0) : nil } ?? .gone
        }
        if asked > 0 { heard(asked) }
    }

    /// Nil after the last. A file is read only while there is room for one.
    private func next(hasRoom: Bool) -> Part? {
        if let first {
            self.first = nil
            return first
        }
        return hasRoom ? read() : count()
    }

    private func take(_ most: Int) -> [(place: Int, item: NSPasteboardItem)]? {
        guard !items.isEmpty else { return nil }
        let some = zip(items.indices, items.prefix(most))
        items = items.dropFirst(most)
        return some.filter { place, item in
            if pictures[place] != nil { return true }
            let types = item.types
            // It has none once something else was copied.
            return types.isEmpty || types.contains(.fileURL) || types.contains(Self.address)
        }
    }

    private func read() -> Part? {
        guard let some = take(Self.part) else { return nil }
        var things: [PastedThing] = [], asked = 0
        for (place, item) in some {
            if let picture = pictures.removeValue(forKey: place) {
                things.append(picture)
            } else {
                asked += 1
                things.append(item.fileURL.map { .file(give($0, place)) } ?? .gone)
            }
        }
        heard(asked)
        return Part(things: things, count: some.count)
    }

    /// Let go of the items here, where they were read.
    nonisolated func end() { MainActorHop.post { (self.first, self.items, self.pictures) = (nil, [], [:]) } }

    private func count() -> Part? { take(Self.counted).map { Part(count: $0.count) } }

    private final class Answer: Sendable {
        let part = Mutex<Part?>(nil)
        let ready = DispatchSemaphore(value: 0)
    }

    /// The next part, for a job that opens the files on another thread. The main thread
    /// can be busy for long, and that isn't a job that has stalled.
    nonisolated func next(hasRoom: Bool, for job: FileJob) -> Part? {
        let answer = Answer()
        MainActorHop.post {
            let part = self.next(hasRoom: hasRoom)
            answer.part.withLock { $0 = part }
            answer.ready.signal()
        }
        while true {
            switch answer.ready.wait(timeout: .now() + 0.25) {
            case .success: return answer.part.withLock { $0 }
            case .timedOut: guard job.next() else { return nil }
            }
        }
    }
}

/// The access that a paste got to its files in the App Sandbox. macOS gives it once for each copy,
/// as the address is read, so it lasts as long as the copy. Then the person can paste that again.
/// macOS gives access to about 2,000 files at a time, so this keeps no more than `most`. The
/// others keep theirs until they are open.
@MainActor
final class PastedAccess {
    nonisolated static let usual = 1000

    let changeCount: Int
    private let most: Int
    private let end: @Sendable (NSURL) -> Void
    private var kept: [Int: GivenFile] = [:]

    init(changeCount: Int, most: Int, end: @escaping @Sendable (NSURL) -> Void) { (self.changeCount, self.most, self.end) = (changeCount, most, end) }

    func give(_ url: NSURL, at place: Int) -> GivenFile {
        if let file = kept[place] { return file }
        guard kept.count < most else { return GivenFile(url, isBrief: true, end: end) }
        let file = GivenFile(url, end: end)
        kept[place] = file
        return file
    }
}

/// The clipboard as the process writes it, and the access to what was pasted from it. It outlives a page, because a copy that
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
    private var pasted: PastedAccess?
    private let mostPasted: Int
    private let endAccess: @Sendable (NSURL) -> Void

    init(_ board: (any Pasteboard)? = nil, mostPasted: Int = PastedAccess.usual,
         endAccess: @escaping @Sendable (NSURL) -> Void = GivenFile.endAccess) {
        (given, self.mostPasted, self.endAccess) = (board, mostPasted, endAccess)
    }

    /// Whether there are files to paste. It also ends the access to those of an earlier copy.
    var hasFiles: Bool {
        if let pasted, pasted.changeCount != board.changeCount { self.pasted = nil }
        return board.hasFiles
    }

    /// The access to the files of the copy that is there now.
    func pastedAccess() -> PastedAccess {
        let count = board.changeCount
        if let pasted, pasted.changeCount == count { return pasted }
        let access = PastedAccess(changeCount: count, most: mostPasted, end: endAccess)
        pasted = access
        return access
    }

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

extension Host {
    /// Give the app the text that a person pastes, or say why there is none. It is read now, because
    /// another copy can replace it. The app that copied it can make it only when it is asked, and Apple documents
    /// no way to ask without waiting.
    func deliverText(from board: any Pasteboard, at node: Node, in owner: WindowHost) {
        guard let id = route(node), let taken = node.listeners["paste"], let failed = node.listeners["paste-failed"] else {
            return ignore("paste", .elementLeft, in: owner)
        }
        fileService?.askedPasteboard(for: 1)
        guard let text = board.string(forType: .string) else { return send(id, failed.handler, Array("unavailable".utf8), sheetID: owner.sheetID) }
        guard text.utf8.count <= PasteboardService.maxText else { return send(id, failed.handler, Array("too-large".utf8), sheetID: owner.sheetID) }
        noteEdit("paste", at: node, in: owner)
        send(id, taken.handler, Array(text.utf8), sheetID: owner.sheetID)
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

    private static func answer(_ failure: Failure?) -> (tag: UInt16, body: [UInt8], outcome: ObserveOutcome) {
        if let failure { (266, [failure.code], .failed) } else { (265, [], .ok) }
    }

    /// The outcome is known in the turn that asked. Its answer comes before input that
    /// waits, so that an Undo behind a Cut takes back that Cut.
    private func answerNow(_ request: ServiceRequest, _ failure: Failure?, _ claim: InFlightClaim) {
        hold(claim, for: request)
        let answer = Self.answer(failure)
        context.answerNow(request, answer.tag, answer.body, answer.outcome)
    }

    private func answer(_ request: ServiceRequest, _ failure: Failure?, _ claim: InFlightClaim) {
        hold(claim, for: request)
        let answer = Self.answer(failure)
        context.answer(request, tag: answer.tag, answer.body, .last(answer.outcome))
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
