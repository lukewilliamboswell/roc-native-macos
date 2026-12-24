import AppKit
import CommonCrypto
import HostCore
import HostObserve
import Synchronization

// MARK: - Jobs off the main thread

/// What a job hands back to the main thread: plain bytes, never Roc memory.
enum FileOutcome: Sendable {
    case bytes([UInt8])
    case failed(UInt8)

    /// What the page hears of it.
    var answer: (payload: [UInt8], outcome: ObserveOutcome) {
        switch self {
        case .bytes(let payload): (payload, .ok)
        case .failed(let reason): ([13, reason], .failed)
        }
    }
}

/// A panel for files.
protocol FilePanel: WindowPanel {}

extension NSSavePanel: FilePanel {}

/// Asks the user for files, and where a file goes. A spec's steps answer
/// instead. `chosen` runs once, later, with nil when the user cancels.
@MainActor
protocol FilePanels {
    func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel
    func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel
    func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel
}

struct NativeFilePanels: FilePanels {
    func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = choice.several
        FileChoice.limit(panel, to: choice.types)
        panel.beginSheetModal(for: window) { [weak panel] response in
            guard response == .OK, let panel else { return chosen(nil) }
            chosen(panel.urls.map { GivenFile($0 as NSURL) })
        }
        return panel
    }

    func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { [weak panel] response in
            guard response == .OK, let panel else { return chosen(nil) }
            chosen((panel.url as NSURL?).map { GivenFile($0) })
        }
        return panel
    }

    func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = Self.savePanel(for: name)
        panel.beginSheetModal(for: window) { [weak panel] response in
            guard response == .OK, let panel else { return chosen(nil) }
            chosen((panel.url as NSURL?).map { GivenFile($0) })
        }
        return panel
    }

    /// The panel itself adds the ending, so it asks about replacing the file
    /// that is written.
    static func savePanel(for name: String) -> NSSavePanel {
        let panel = NSSavePanel()
        if let ending = FileChoice.ending(of: name) {
            FileChoice.limit(panel, to: [ending])
            panel.allowsOtherFileTypes = true
        }
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = name
        return panel
    }
}

/// The place that a save keeps for its file in the page's table, so that a
/// save which succeeds always has a handle to answer with.
private final class SavedFilePlace: HostResource {
    func close() {}
}

private enum ChosenFolder: Sendable {
    case folder(FolderEntry)
    case problem(FolderProblem)
}

@MainActor
package final class FileService: ServiceHandler {
    package let kinds: [ServiceKind] = [.byItself(13), .byItself(14), .byPerson(59), .byPerson(60), .byItself(61), .byItself(62), .byItself(63), .byPerson(65), .byItself(202), .byItself(204),
                                        .byItself(205), .byItself(206), .byItself(207)]
    nonisolated static let chunk = 64 << 10
    nonisolated static let unreadable: UInt8 = 1, tooLarge: UInt8 = 2, unavailable: UInt8 = 3
    let queue = DispatchQueue(label: "roc-native-macos.files", qos: .userInitiated, attributes: .concurrent)
    /// What jobs read, and what the page opens by path. Each place is the
    /// app's, because a file that has stopped answering keeps its place also
    /// when its page or its job has gone.
    package nonisolated static let reading = FileJobs(
        on: DispatchQueue(label: "roc-native-macos.files.reading", qos: .userInitiated, attributes: .concurrent), places: 4)
    /// A read never waits for a hash.
    package var reads: FileJobs { Self.reading }
    let digests: FileJobs
    /// The files that people dragged out of the app.
    var dropping = FileService.drops
    /// Opens the files of each selection, one selection after another.
    var opening: FileJobs

    /// The process's store. A test gives its own.
    lazy var storedFiles = StoredFiles.current
    lazy var rememberedFiles = RememberedFiles.current

    /// A save the user chose a place for finishes, whoever asked for it. One
    /// that has stopped gives its place to the next.
    nonisolated static let saving = FileJobs(
        on: DispatchQueue(label: "roc-native-macos.files.saving", qos: .userInitiated, attributes: .concurrent), places: 1)

    /// Writes files where somebody dropped them, apart from saves, so that a large
    /// drop holds up no save.
    private nonisolated static let drops = FileJobs(
        on: DispatchQueue(label: "roc-native-macos.files.dropping", qos: .userInitiated, attributes: .concurrent), places: 2)

    /// Where the user's answers come from, and where a save goes.
    var filePanels: any FilePanels = NativeFilePanels()
    var saveDisk: any Disk = SystemDisk()
    lazy var saving = Self.saving
    var inFlight = InFlight.current

    private struct Save {
        let request: ServiceRequest
        let entry: FileEntry
        let start: UInt64
        let length: UInt64
        let name: String
        /// Its place in the page's table.
        let handle: UnsafeMutableRawPointer
        /// The question to the user, among the files in flight.
        let asked: UInt64
    }

    private let context: ServiceContext
    private let window: ServiceWindow
    /// How to cancel the work of each request, or nil when only its answer is
    /// still to come.
    private var activeReads: [UInt64: (@MainActor () -> Void)?] = [:]
    /// The digests that a spec holds, or nil when it holds none.
    var held: [FileDigests]?
    /// The drops that still wait for a file or for another drop, in order.
    var incoming: [IncomingDrop] = []
    /// Selections being opened, each with the window it goes to.
    private var selections: [(job: FileJob, owner: ObjectIdentifier?, given: InFlightClaim, end: () -> Void)] = []
    /// Every save that has not been answered, and nil for every other question that
    /// the user has not answered.
    private var questions: [UInt64: Save?] = [:]
    private var activeStores = 0
    /// Work a held Quit waits for: the page may be storing its file before
    /// it lets the app go.
    var hasSaveWork: Bool { activeStores != 0 || questions.values.contains { $0 != nil } }
    /// Files opened for selections since the last `takeWork`.
    private var opens: Int64 = 0
    /// Files asked of a pasteboard since then.
    private var asked: Int64 = 0
    /// The panels of the page, which printing shares.
    let panels: PanelQueue
    private var closed = false

    init(_ context: ServiceContext, _ window: ServiceWindow) {
        self.context = context
        self.window = window
        panels = PanelQueue(context, window)
        digests = FileJobs(on: queue, places: 4)
        opening = FileJobs(on: queue, places: 1)
    }

    package var jobsInFlight: Int { activeReads.count }

    package func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        if kind == 65 { return startSave(id: id, progressMS: progressMS, handles: handles, &r) }
        if kind == 59 || kind == 60 { return startPick(id: id, kind: kind, progressMS: progressMS, handles: handles, &r) }
        if (61...63).contains(kind) || (205...207).contains(kind) { return startStored(id: id, kind: kind, progressMS: progressMS, handles: handles, &r) }
        if kind == 202 { return finishDrop(id: id, progressMS: progressMS, handles: handles, &r) }
        if kind == 204 { return startAsset(id: id, progressMS: progressMS, handles: handles, &r) }
        if kind == 13 { return startDigests(id: id, progressMS: progressMS, handles: handles, &r) }
        guard handles.count == 1, progressMS == 0 else { fatal("a file request expects one handle and no progress") }
        guard let request = context.requests[id]?.request else { return }
        let entry = context.resolve(handles[0])
        switch kind {
        case 14:
            let start = r.u64(), len = r.u64()
            if start != 0 || len != entry.size { return replyLater(request, FileOutcome.failed(Self.unavailable).answer) }
            run(request, in: reads) { _ -> (FileOutcome, Bool) in
                guard let path = entry.currentPath(), let url = NSURL(fileURLWithPath: path).absoluteString else {
                    return (.failed(Self.unavailable), false)
                }
                return (.bytes([19] + Array(url.utf8)), true)
            } then: { $0.complete($1, $2.answer) }
        default:
            fatal("effect kind \(Int(kind)) is not supported by this host")
        }
    }

    /// Digests end when each file has its result, and until then the request
    /// takes an answer for those that are ready.
    package func allowsUpdates(_ kind: UInt16) -> Bool { kind == 13 }
    package func isSubscription(_ kind: UInt16) -> Bool { false }

    /// The person sees no panel yet, so the notice names the file.
    package func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? {
        var r = r
        switch kind {
        case 61, 63: return storedFiles.claimWaiting()
        case 205, 207: return rememberedFiles.records.claimWaiting()
        case 65:
            r.skip(16)
            return InFlightClaim(.waits(r.str()), in: inFlight)
        default: return nil
        }
    }

    private func startDigests(id: UInt64, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard progressMS == 0 else { fatal("a digest request expects no progress") }
        guard let request = context.requests[id]?.request else { return }
        let algorithm = r.u8()
        guard algorithm == 1 else { fatal("digest algorithm \(algorithm) is not 1 (SHA-256)") }
        let files = handles.map { FileDigests.File(entry: context.resolve($0), start: r.u64(), length: r.u64()) }
        let asked = FileDigests(request, of: files, in: digests, limit: UInt64(Settings.current.maxFileBytes), gate: held == nil ? .open : .shut,
                                counting: context.requests[id]?.work, observing: context.observe(id)) { [weak self] asked in
            Self.post(asked, to: self)
        }
        activeReads[id] = { [requests = context.requests] in asked.cancel(claiming: requests) }
        held?.append(asked)
        context.requests.holdPending(request)
        asked.start()
    }

    private nonisolated static func post(_ asked: FileDigests, to service: FileService?) {
        MainActorFIFO.shared.post { [weak service] in
            asked.work?.count(.mainWake)
            guard let service, service.context.requests.contains(asked.request) else { return asked.finishClaim() }
            let answer = asked.take()
            if answer.last { service.activeReads.removeValue(forKey: asked.request.id) }
            // Before the answer, whose turn can end the request.
            if answer.more { post(asked, to: service) }
            service.context.answer(asked.request, tag: 18, answer.body, answer.last ? .last(.ok) : .update)
        }
    }

    /// The step that gives the digests of one waits for them itself.
    package func heldRequests() -> [HeldRequest]? {
        held?.filter { context.requests.contains($0.request) }.map { HeldRequest(request: $0.request, name: "file digests", state: .ready) }
    }

    /// One request can have several answers, and this gives them all.
    package func giveHeld(_ request: ServiceRequest, host: Host) async -> HeldRequest.End {
        guard let index = held?.firstIndex(where: { $0.request.id == request.id }), let asked = held?.remove(at: index) else { return .gone }
        asked.setGate(.whole)
        let ended = await Host.withinTimeout { [requests = context.requests] in
            while requests.contains(request), !Task.isCancelled {
                try? await ContinuousClock().sleep(for: .milliseconds(1))
            }
        }
        return !ended ? .late : asked.isTaken ? .given : .gone
    }

    /// The app's stored files (`StoredFiles`), and those of the person that it remembers
    /// (`RememberedFiles`). Cancelling drops the answer. The operation still finishes, and
    /// `await-work` still waits for it.
    private func startStored(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.count == (kind == 61 || kind == 205 ? 1 : 0), progressMS == 0 else { fatal("a stored-file request has the wrong handles") }
        guard let request = context.requests[id]?.request else { return }
        let range: (start: UInt64, length: UInt64) = kind == 61 ? (start: r.u64(), length: r.u64()) : (start: 0, length: 0)
        let key = r.str()
        let entry = handles.first.map(context.resolve)
        let observation = context.observe(request.id), work = context.requests[request.id]?.work
        let job = FileJob(counting: work)
        activeReads.updateValue(kind == 206 ? { @MainActor @Sendable in job.cancel() } : nil, forKey: request.id)
        context.requests.holdPending(request)
        observation?.step(.startWork)
        let claim = context.requests.claimWork()
        // A remembered file can be on a server that has stopped answering, so no quit waits for it.
        let isAwaited = kind != 206
        if isAwaited { activeStores += 1 }
        let then: RememberedFiles.Then = { [weak self] outcome, timing in
            MainActorFIFO.shared.post {
                defer {
                    work?.recordLate()
                    claim.finish()
                }
                work?.count(.mainWake)
                guard let self else { return }
                if isAwaited { self.activeStores -= 1 }
                // Let a held close or quit go on, also after a dropped answer.
                if isAwaited, self.activeStores == 0 { self.context.post {} }
                guard self.context.requests.contains(request) else { return }
                if let timing { observation?.accept(timing) }
                self.activeReads.removeValue(forKey: request.id)
                self.answer(request, outcome)
            }
        }
        let quit = context.takeQuitClaim()
        switch kind {
        case 61: storedFiles.submit(.store(entry!, range.start, range.length), key, claimed: quit, observing: observation, counting: work, then: then)
        case 62: storedFiles.submit(.read, key, claimed: quit, observing: observation, counting: work, then: then)
        case 63: storedFiles.submit(.remove, key, claimed: quit, observing: observation, counting: work, then: then)
        case 205: rememberedFiles.remember(key, entry!, claimed: quit, observing: observation, counting: work, then: then)
        case 206: rememberedFiles.open(key, job, observing: observation, then: then)
        default: rememberedFiles.forget(key, claimed: quit, observing: observation, counting: work, then: then)
        }
    }

    /// A file of the app's `assets/`. The answer is that for a stored file.
    private func startAsset(id: UInt64, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("a request for an asset expects no handle and no progress") }
        guard let request = context.requests[id]?.request else { return }
        let name = r.str()
        run(request, in: reads) { job in
            let answer = Assets.open(name, for: job)
            return (answer, answer?.status == 0)
        } then: { service, request, answer in
            guard let answer else { return }
            service.activeReads.removeValue(forKey: request.id)
            service.answer(request, answer)
        }
    }

    private func answer(_ request: ServiceRequest, _ outcome: StoredFiles.Answer) {
        switch outcome {
        case .done: context.answer(request, [40], .last(.ok))
        case .failed(let failure):
            var answer = [13, failure.status]
            if case .noDisk(let name) = failure { Wire.putStr(&answer, name) }
            context.answer(request, answer, .last(.failed))
        case .file(let file):
            // An open group of answers keeps the handles that its handlers let go.
            // An answer in it can cancel this request.
            if !context.pageHandles.hasRoom(for: .file) { context.closeAnswers() }
            guard context.requests.contains(request) else { return }
            guard let box = context.pageHandles.mint(file, as: .file) else {
                return context.answer(request, [13, StoredFiles.Failure.tooManyHandles.status], .last(.failed))
            }
            var body: [UInt8] = []
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
            context.answer(request, tag: 41, body, handles: [box], .last(.ok))
        }
    }

    /// Run `perform` when its turn comes in `jobs`. It gives its result, and whether it did
    /// what was asked. The result wakes the main
    /// thread once, with all other posted work, so that input gets in between.
    /// A cancelled job counts as pending work until its call to the system
    /// has returned.
    private func run<Outcome: Sendable>(_ request: ServiceRequest, in jobs: FileJobs, _ perform: @escaping @Sendable (FileJob) -> (Outcome, Bool),
                                        then answer: @escaping @MainActor @Sendable (FileService, ServiceRequest, Outcome) -> Void) {
        let observation = context.observe(request.id)
        observation?.step(.startWork)
        let work = context.requests[request.id]?.work
        let job = FileJob(counting: work), claim = context.requests.claimWork()
        // A job that never starts has nobody else to end its claim.
        activeReads[request.id] = { if jobs.cancel(job) { claim.finish() } }
        context.requests.holdPending(request)
        jobs.add(job) { [weak self] job in
            let measurement = observation?.begin()
            let (outcome, isDone) = perform(job)
            let timing = measurement?.finish(isDone ? .ok : .failed)
            MainActorFIFO.shared.post {
                work?.count(.mainWake)
                claim.finish()
                guard let self, self.context.requests.contains(request) else { return }
                if let timing { observation?.accept(timing) }
                answer(self, request, outcome)
            }
        }
    }

    private func replyLater(_ request: ServiceRequest, _ answer: (payload: [UInt8], outcome: ObserveOutcome)) {
        activeReads.updateValue(nil, forKey: request.id)
        context.postAnswer(for: context.requests[request.id]?.work) { [weak self] in self?.complete(request, answer) }
    }

    private func complete(_ request: ServiceRequest, _ answer: (payload: [UInt8], outcome: ObserveOutcome)) {
        guard context.requests.contains(request) else { return }
        activeReads.removeValue(forKey: request.id)
        context.answer(request, answer.payload, .last(answer.outcome))
    }

    package func cancel(_ id: UInt64) -> Bool {
        let asked = cancelQuestion(id)
        guard let read = activeReads.removeValue(forKey: id) else { return asked }
        read?()
        return true
    }

    /// The files one selection opened, whether or not the app took them.
    func opened(_ count: Int) { opens += Int64(count) }

    /// How many files of a paste or a drop the main thread asked another process for.
    func askedPasteboard(for count: Int) { asked += Int64(count) }

    package func takeWork(into work: inout WorkCounters) {
        work.fileOpen += opens
        work.pasteboardRead += asked
        (opens, asked) = (0, 0)
    }

    /// `end` runs once: when the files arrive, or at once when the window or
    /// the page goes.
    /// Files that go to the app, and not to a window, have no `owner`.
    /// `begun` is a drop that a quit has waited for since then.
    func beginSelection(for owner: WindowHost?, onStall: (@Sendable () -> Void)? = nil, as begun: (FileJob, InFlightClaim)? = nil,
                        end: @escaping () -> Void) -> (FileJob, InFlightClaim) {
        let job: FileJob, given: InFlightClaim
        if let begun {
            (job, given) = begun
        } else {
            job = FileJob(onStall: onStall)
            given = InFlightClaim(.given, in: inFlight, job)
        }
        selections.append((job, owner.map(ObjectIdentifier.init), given, end))
        return (job, given)
    }

    /// The selections still being opened. Each counts as posted work.
    var openSelections: Int { selections.count }

    /// The end of a selection that nobody cancelled.
    func takeSelection(_ job: FileJob) -> (() -> Void)? {
        guard let index = selections.firstIndex(where: { $0.job === job }) else { return nil }
        return selections.remove(at: index).end
    }

    /// Stop opening the files of one selection.
    func cancelSelection(_ job: FileJob) {
        _ = opening.cancel(job)
        guard let index = selections.firstIndex(where: { $0.job === job }) else { return }
        let selection = selections.remove(at: index)
        selection.given.end()
        selection.end()
    }

    /// Nobody gets the drops on a zone that has gone. The answer is how many those are.
    func cancelDrops(at target: Node) -> Int { cancelDrops { $0.target === target } }

    @discardableResult
    private func cancelDrops(_ isOver: (IncomingDrop) -> Bool) -> Int {
        let cancelled = incoming.filter(isOver)
        guard !cancelled.isEmpty else { return 0 }
        incoming.removeAll(where: isOver)
        for drop in cancelled { drop.cancel() }
        return cancelled.count
    }

    private func cancelSelections(of owner: ObjectIdentifier? = nil) {
        cancelDrops { drop in owner == nil || drop.owner.map(ObjectIdentifier.init) == owner }
        let cancelled = selections.filter { owner == nil || $0.owner == owner }
        selections.removeAll { owner == nil || $0.owner == owner }
        for selection in cancelled {
            _ = opening.cancel(selection.job)
            // Its call to the system can take for ever.
            selection.given.end()
            selection.end()
        }
    }

    func pickFiles(_ choice: FileChoice, in window: ServiceWindow, opener: NSView, deliver: @escaping @MainActor ([GivenFile]) -> Void) {
        // A window's own panel covers its buttons.
        guard !closed, let owner = window.owner, !panels.hasPanel(owner) else { return }
        _ = panels.present(over: owner, opener: opener, { filePanels.open(choice, over: $0, chosen: $1) }) { files in
            if let files { deliver(files) }
        }
    }

    // MARK: Panels

    private func ask(_ save: Save) {
        questions[save.request.id] = .some(save)
        panels.ask(save.request, { [filePanels] in filePanels.save(save.name, over: $0, chosen: $1) },
                   unavailable: { [weak self] in self?.finish(save, .failed(Self.unavailable)) }) { [weak self] place, _ in
            guard let self else { return }
            if let place { write(save, to: place) } else { finish(save, .cancelled) }
        }
    }

    /// Ask for something that the user picks. `chosen` opens it.
    private func ask<Choice>(_ request: ServiceRequest,
                             _ open: @escaping @MainActor (NSWindow, @escaping @MainActor (Choice?) -> Void) -> any FilePanel,
                             chosen: @escaping @MainActor (FileService, Choice, WindowHost?) -> Void) {
        questions[request.id] = .some(nil)
        panels.ask(request, open, unavailable: { [weak self] in self?.finishPick(request, .failed(Self.unavailable)) }) { [weak self] choice, owner in
            guard let self else { return }
            if let choice { return chosen(self, choice, owner) }
            PanelQueue.afterInput(in: owner) { [weak self] in self?.finishPick(request, .bytes([42])) }
        }
    }

    /// Whether a panel covers the window.
    func hasPanel(_ owner: WindowHost) -> Bool { panels.hasPanel(owner) }

    /// The page stopped waiting.
    private func cancelQuestion(_ id: UInt64) -> Bool {
        guard let question = questions.removeValue(forKey: id) else { return false }
        if let save = question {
            inFlight.end(save.asked)
            context.pageHandles.releaseUnsent(save.handle)
        }
        panels.cancel(id)
        return true
    }

    // MARK: Picks

    private func startPick(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("a choice of files or a folder expects no handle and no progress") }
        guard let request = context.requests[id]?.request else { return }
        if kind == 60 {
            ask(request, { [filePanels] in filePanels.openFolder(over: $0, chosen: $1) }) { $0.open($1, for: request, in: $2) }
        } else {
            let choice = FileChoice(several: r.u8() != 0, filters: r.str())
            ask(request, { [filePanels] in filePanels.open(choice, over: $0, chosen: $1) }) { $0.open($1, for: request, in: $2) }
        }
    }

    /// The user chose files, so the app gets them even if the window closes
    /// meanwhile. They open as those of a file button do.
    private func open(_ files: [GivenFile], for request: ServiceRequest, in owner: WindowHost?) {
        open(for: request, in: owner, { host, opened in host.openFiles({ files }, for: nil, opened) }) { $0.answer(request, $1) }
    }

    private func open(_ folder: GivenFile, for request: ServiceRequest, in owner: WindowHost?) {
        open(for: request, in: owner, { host, opened in
            host.openGiven(for: nil, { _ in
                do throws(FolderProblem) {
                    return (ChosenFolder.folder(try FolderEntry(folder)), 1)
                } catch {
                    return (ChosenFolder.problem(error), 0)
                }
            }, opened)
        }) { $0.answer(request, $1) }
    }

    private func open<Opened: Sendable>(for request: ServiceRequest, in owner: WindowHost?,
                                        _ start: (Host, @escaping @MainActor @Sendable (Opened, InFlightClaim) -> Void) -> FileJob?,
                                        answer: @escaping @MainActor @Sendable (FileService, Opened) -> Void) {
        guard let host = window.host else { return finishPick(request, .failed(Self.unavailable)) }
        context.requests.holdPending(request)
        // An open group of answers keeps the handles that its handlers let go. An
        // answer in it can cancel this request.
        context.closeAnswers()
        host.personActs(in: owner)
        guard context.requests.contains(request) else { return }
        context.observe(request.id)?.step(.startWork)
        let job = start(host) { [weak self, weak owner] opened, given in
            guard let self else { return given.end() }
            context.woke(request)
            PanelQueue.afterInput(in: owner) { [weak self] in
                if let self { answer(self, opened) }
                given.end()
            }
        }
        questions[request.id] = nil
        activeReads[request.id] = { [weak self] in if let job { self?.cancelSelection(job) } }
    }

    private func answer(_ request: ServiceRequest, _ opened: OpenedFiles) {
        context.closeAnswers()
        guard context.requests.contains(request) else { return }
        activeReads.removeValue(forKey: request.id)
        let (record, handles) = opened.mint(in: context.pageHandles)
        context.answer(request, tag: 75, record, handles: handles, .last(.ok))
    }

    private func answer(_ request: ServiceRequest, _ opened: ChosenFolder) {
        context.closeAnswers()
        guard context.requests.contains(request) else { return }
        activeReads.removeValue(forKey: request.id)
        let failure: UInt8
        switch opened {
        case .folder(let folder):
            if let box = context.pageHandles.mint(folder, as: .folder) {
                var body: [UInt8] = []
                Wire.putStr(&body, folder.name)
                return context.answer(request, tag: 76, body, handles: [box], .last(.ok))
            }
            failure = StoredFiles.Failure.tooManyHandles.status
        case .problem(.tooManyHandles): failure = StoredFiles.Failure.tooManyHandles.status
        case .problem(.notPermitted): failure = 9
        case .problem: failure = Self.unavailable
        }
        context.answer(request, [13, failure], .last(.failed))
    }

    private func finishPick(_ request: ServiceRequest, _ outcome: FileOutcome) {
        questions[request.id] = nil
        complete(request, outcome.answer)
    }

    // MARK: Saves

    private func startSave(id: UInt64, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.count == 1, progressMS == 0 else { fatal("a file save expects one handle and no progress") }
        guard let request = context.requests[id]?.request else { return }
        let entry = context.resolve(handles[0])
        let start = r.u64(), length = r.u64(), name = r.str()
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
              !name.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ":") || $0 == 0 }) else {
            fatal("contract: a save was sent a name that is not a file name")
        }
        guard let handle = context.pageHandles.mint(SavedFilePlace(), as: .file) else {
            return replyLater(request, FileOutcome.failed(StoredFiles.Failure.tooManyHandles.status).answer)
        }
        ask(Save(request: request, entry: entry, start: start, length: length, name: name, handle: handle,
                                asked: context.takeQuitClaim()?.pass(on: .asked(name)) ?? inFlight.begin(.asked(name))))
    }

    /// Give the file that a drop waits for, or say that there is none. It is
    /// written even if the page stops waiting for the answer.
    private func finishDrop(id: UInt64, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        let isMade = r.u8() != 0
        guard handles.count == (isMade ? 2 : 1), progressMS == 0 else { fatal("a dropped file expects its place, the file and no progress") }
        guard let request = context.requests[id]?.request else { return }
        guard let place = context.pageHandles.batchResource(handles[0]) as? DropPlace else { fatal("a request names place token \(handles[0]), which the host does not hold") }
        let made = isMade ? (entry: context.resolve(handles[1]), start: r.u64(), length: r.u64()) : nil
        let work = context.requests[id]?.work, job = FileJob(counting: work)
        guard let taken = place.take(for: job) else { return replyLater(request, ([30], .failed)) }
        guard let made else {
            taken.finish(.system(ENOENT))
            inFlight.end(taken.saved, .notMade)
            return replyLater(request, ([29], .ok))
        }
        let observation = context.observe(id)
        observation?.step(.startWork)
        let claim = context.requests.claimWork(), inFlight = inFlight
        activeReads.updateValue(nil, forKey: id)
        context.requests.holdPending(request)
        dropping.add(job) { [weak self] job in
            let timing = observation?.begin()
            var failure: FileWriter.Failure?
            do throws(FileWriter.Failure) {
                guard let path = taken.file.path else { throw .system(ENOENT) }
                try FileWriter.write(path, in: AT_FDCWD, mode: 0o644, made.entry, made.start, made.length, job)
            } catch { failure = error }
            taken.finish(failure)
            let measured = timing?.finish(failure == nil ? .ok : .failed), status = failure?.saveStatus
            MainActorFIFO.shared.post {
                work?.count(.mainWake)
                defer {
                    work?.recordLate()
                    claim.finish()
                    // Quit hears of it after the page.
                    inFlight.end(taken.saved, status.map { .failed($0) } ?? .done)
                }
                guard let self, self.context.requests.contains(request) else { return }
                if let measured { observation?.accept(measured) }
                self.complete(request, (status.map { FileOutcome.failed($0) } ?? .bytes([29])).answer)
            }
        }
    }

    private enum SaveOutcome: Sendable {
        case saved(FileEntry)
        case cancelled
        case failed(UInt8)

        var failure: UInt8? {
            if case .failed(let reason) = self { return reason }
            return nil
        }

        /// The answer without a file.
        var answer: [UInt8] { failure.map { [13, $0] } ?? [42] }
    }

    /// The user chose a place, so the file is written even if the page stops
    /// waiting for it, and Quit waits until it is there.
    private func write(_ save: Save, to place: GivenFile) {
        let request = save.request, entry = save.entry, start = save.start, length = save.length, disk = saveDisk
        let observation = context.observe(request.id), work = context.requests[request.id]?.work
        observation?.step(.startWork)
        let claim = context.requests.claimWork()
        let job = FileJob(counting: work), inFlight = inFlight
        let written = inFlight.begin(.saved(save.name), job)
        inFlight.end(save.asked)
        saving.add(job) { [weak self] job in
            let timing = observation?.begin()
            let outcome: SaveOutcome
            do throws(FileWriter.Failure) { outcome = .saved(try FileWriter.save(entry, start, length, to: place, job, on: disk)) }
            catch { outcome = .failed(error.saveStatus) }
            let measured = timing?.finish(outcome.failure == nil ? .ok : .failed)
            MainActorFIFO.shared.post {
                work?.count(.mainWake)
                defer {
                    work?.recordLate()
                    claim.finish()
                    // Quit hears of it after the page.
                    inFlight.end(written, outcome.failure.map { .failed($0) } ?? .done)
                }
                guard let self else { return }
                // Let the page settle after a dropped answer.
                self.context.post {}
                guard let question = self.questions[request.id], let save = question else { return }
                if let measured { observation?.accept(measured) }
                self.finish(save, outcome)
            }
        }
    }

    private func finish(_ save: Save, _ outcome: SaveOutcome) {
        questions[save.request.id] = nil
        // No effect once the user has chosen a place.
        switch outcome {
        case .saved: break
        case .cancelled: inFlight.end(save.asked, .cancelled)
        case .failed(let reason): inFlight.end(save.asked, .failed(reason))
        }
        guard case .saved(let file) = outcome else {
            context.pageHandles.releaseUnsent(save.handle)
            return context.answer(save.request, outcome.answer, .last(outcome.failure == nil ? .ok : .failed))
        }
        context.pageHandles.update(RocBoxU64.value(of: save.handle), with: file, as: .file)
        var body: [UInt8] = []
        Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
        context.answer(save.request, tag: 41, body, handles: [save.handle], .last(.ok))
    }

    /// Stop what only this window was waiting for: its panels, and the
    /// opening of files it was given.
    func cancelWork(in owner: WindowHost) {
        cancelSelections(of: ObjectIdentifier(owner))
        panels.close(in: owner)
    }

    package func teardown() {
        closed = true
        for read in activeReads.values { read?() }
        activeReads.removeAll()
        cancelSelections()
        for save in questions.values.compactMap({ $0 }) {
            context.pageHandles.releaseUnsent(save.handle)
            inFlight.end(save.asked)
        }
        questions.removeAll()
        panels.teardown()
    }
}

// MARK: - The work itself (any thread; plain Swift data only)

extension FileService {
    package enum Progress: Sendable {
        case done, cancelled, unreadable

        /// Whether every chunk was visited. A `switch`, not `== .done`, for
        /// the reason `ShaderStage.isWarp` gives.
        package var isDone: Bool {
            switch self {
            case .done: return true
            case .cancelled, .unreadable: return false
            }
        }
    }

    /// Visit `len` bytes of the file from `start`, a chunk at a time
    /// (POSIX `pread`), stopping when `job` is cancelled. A file that
    /// changed since it was opened is unreadable. It is checked before the
    /// first chunk and after the last, so a caller uses what it visited only
    /// when the whole range is done.
    package nonisolated static func chunks(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob?,
                                           counting work: RequestWork? = nil, _ visit: (UnsafeRawBufferPointer) -> Void) -> Progress {
        if job?.next() == false { return .cancelled }
        guard start <= entry.size, len <= entry.size - start, entry.isUnchanged else { return .unreadable }
        if len == 0 { return .done }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var left = len
        var position = off_t(start)
        while left > 0 {
            if job?.next() == false { return .cancelled }
            let want = Int(min(left, UInt64(chunk)))
            let got = buffer.withUnsafeMutableBytes { entry.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<want]), at: position, counting: work) }
            if got <= 0 { return .unreadable }
            buffer.withUnsafeBytes { visit(UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
            left -= UInt64(got)
            position += off_t(got)
        }
        return entry.isUnchanged ? .done : .unreadable
    }

    /// The range's SHA-256 digest, streamed through
    /// CommonCrypto a chunk at a time, or nil when cancelled.
    nonisolated static func sha256(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob) -> FileOutcome? {
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        let progress = chunks(entry, start, len, job, counting: job.work) { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
        switch progress {
        case .done:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            CC_SHA256_Final(&digest, &context)
            return .bytes(digest)
        case .cancelled: return nil
        case .unreadable: return .failed(unreadable)
        }
    }
}
