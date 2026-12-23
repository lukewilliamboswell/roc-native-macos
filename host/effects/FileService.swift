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
}

@MainActor
package final class FileService: ServiceHandler {
    package let kinds: [UInt16] = [11, 13, 14, 61, 62, 63, 107]
    nonisolated static let chunk = 64 << 10
    nonisolated static let unreadable: UInt8 = 1, tooLarge: UInt8 = 2, unavailable: UInt8 = 3
    let queue = DispatchQueue(label: "roc-native-macos.files", qos: .userInitiated, attributes: .concurrent)
    /// A short read never waits for a hash.
    package let reads: FileJobs, digests: FileJobs
    /// Opens the files of each selection, one selection after another.
    let opening: FileJobs

    /// The process's store. A test gives its own.
    lazy var storedFiles = StoredFiles.current

    private struct Save {
        let entry: FileEntry
        let start: UInt64
        let length: UInt64
        let name: String
        let observation: EffectObservation?
        let owner: ServiceWindow
        let work: RequestWork?
    }

    private let context: ServiceContext
    private let window: ServiceWindow
    /// The work of a request, or nil when only its answer is still to come.
    private struct Read {
        let job: FileJob
        let jobs: FileJobs
        let claim: Pending.Request

        /// A job that never starts has nobody else to end its claim.
        @MainActor func cancel() {
            if jobs.cancel(job) { claim.finish() }
        }
    }
    private var activeReads: [UInt32: Read?] = [:]
    /// Selections being opened, each with the window it goes to.
    private var selections: [(job: FileJob, owner: ObjectIdentifier, end: () -> Void)] = []
    private var saves: [Save] = []
    private var activeWrites = 0
    private var activeStores = 0
    /// Work a held Quit waits for: the page may be storing its file before
    /// it lets the app go.
    var hasSaveWork: Bool { !saves.isEmpty || activeWrites != 0 || activeStores != 0 || panels.contains { $0.saves } }
    private var saveObservations: [Int64: (observation: EffectObservation, work: RequestWork?)] = [:]
    /// Files opened for selections since the last `takeWork`.
    private var opens: Int64 = 0
    /// The panels on screen, at most one for each window.
    private var panels: [(panel: NSSavePanel, owner: ObjectIdentifier, saves: Bool)] = []
    #if HOST_TEST
    var permitOpenPanel: (() -> Bool)?
    var didShowOpenPanel: ((NSOpenPanel) -> Void)?
    var didShowSavePanel: ((NSSavePanel) -> Void)?
    #endif
    private var closed = false
    #if HOST_TEST
    var didSubmitRead: ((ServiceRequest) -> Void)?
    #endif

    init(_ context: ServiceContext, _ window: ServiceWindow) {
        self.context = context
        self.window = window
        reads = FileJobs(on: queue, places: 4)
        digests = FileJobs(on: queue, places: 4)
        opening = FileJobs(on: queue, places: 1)
    }

    package var jobsInFlight: Int { activeReads.count }

    package func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard kind != 107 else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        if kind >= 61, kind <= 63 { return startStored(id: id, kind: kind, progressMS: progressMS, handles: handles, &r) }
        guard handles.count == 1, progressMS == 0 else { fatal("a file request expects one handle and no progress") }
        guard let request = context.requests[id]?.request else { return }
        let entry = context.resolve(handles[0])
        switch kind {
        case 11:
            let mode = r.u8(), start = r.u64(), len = r.u64(), maxBytes = r.u64()
            guard mode == 1 || mode == 2 else { fatal("read mode \(mode) is not 1 (bytes) or 2 (text)") }
            if len > maxBytes || len > Settings.current.maxFileBytes { return replyLater(request, .failed(Self.tooLarge)) }
            run(request, in: reads) { job in Self.read(entry, start, len, tag: mode == 1 ? 16 : 17, job) }
        case 13:
            let algorithm = r.u8(), start = r.u64(), len = r.u64()
            guard algorithm == 1 else { fatal("digest algorithm \(algorithm) is not 1 (SHA-256)") }
            if len > Settings.current.maxFileBytes { return replyLater(request, .failed(Self.tooLarge)) }
            run(request, in: digests) { job in Self.sha256(entry, start, len, job) }
        case 14:
            let start = r.u64(), len = r.u64()
            if start != 0 || len != entry.size { return replyLater(request, .failed(Self.unavailable)) }
            run(request, in: reads) { _ in
                guard let path = entry.currentPath(), let url = NSURL(fileURLWithPath: path).absoluteString else {
                    return .failed(Self.unavailable)
                }
                return .bytes([19] + Array(url.utf8))
            }
        default:
            fatal("effect kind \(Int(kind)) is not supported by this host")
        }
    }

    /// The app's stored files (`StoredFiles`). Cancelling drops the answer.
    /// The operation still finishes, and `await-work` still waits for it.
    private func startStored(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.count == (kind == 61 ? 1 : 0), progressMS == 0 else { fatal("a stored-file request has the wrong handles") }
        guard let request = context.requests[id]?.request else { return }
        let range: (start: UInt64, length: UInt64) = kind == 61 ? (start: r.u64(), length: r.u64()) : (start: 0, length: 0)
        let key = r.str()
        let entry = handles.first.map(context.resolve)
        activeReads.updateValue(nil, forKey: request.id)
        context.requests.holdPending(request)
        let observation = context.observe(request.id), work = context.requests[request.id]?.work
        observation?.step(.startWork)
        let claim = context.requests.claimWork()
        activeStores += 1
        let operation: StoredFiles.Request = switch kind {
        case 61: .store(entry!, range.start, range.length)
        case 62: .read
        default: .remove
        }
        storedFiles.submit(operation, key, observing: observation, counting: work) { [weak self] outcome, timing in
            MainActorFIFO.shared.post {
                defer { claim.finish() }
                work?.count(.mainWake)
                guard let self else { return }
                self.activeStores -= 1
                // Let a held close or quit go on, also after a dropped answer.
                if self.activeStores == 0 { self.context.post {} }
                guard self.context.requests.contains(request) else { return }
                if let timing { observation?.accept(timing) }
                self.activeReads.removeValue(forKey: request.id)
                self.answer(request, outcome)
            }
        }
    }

    private func answer(_ request: ServiceRequest, _ outcome: StoredFiles.Answer) {
        switch outcome {
        case .done: context.answer(request, [40], last: true)
        case .failed(let failure): context.answer(request, [13, failure.status], last: true)
        case .file(let file):
            // An open group of answers keeps the handles that its handlers let go.
            // An answer in it can cancel this request.
            if !context.pageHandles.hasRoom(for: .file) { context.closeAnswers() }
            guard context.requests.contains(request) else { return }
            guard let box = context.pageHandles.mint(file, as: .file) else {
                return context.answer(request, [13, StoredFiles.Failure.tooManyHandles.status], last: true)
            }
            var body: [UInt8] = []
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
            context.answer(request, tag: 41, body, handles: [box], last: true)
        }
    }

    /// Run `perform` when its turn comes in `jobs`. Its result wakes the main
    /// thread once, with all other posted work, so that input gets in between.
    /// A cancelled job counts as pending work until its call to the system
    /// has returned.
    private func run(_ request: ServiceRequest, in jobs: FileJobs, _ perform: @escaping @Sendable (FileJob) -> FileOutcome?) {
        let observation = context.observe(request.id)
        observation?.step(.startWork)
        let work = context.requests[request.id]?.work
        let job = FileJob(counting: work), claim = context.requests.claimWork()
        activeReads[request.id] = Read(job: job, jobs: jobs, claim: claim)
        context.requests.holdPending(request)
        jobs.add(job) { [weak self] job in
            let measurement = observation?.begin()
            let outcome = perform(job)
            let status: ObserveOutcome
            switch outcome {
            case .bytes: status = .ok
            case .failed: status = .failed
            case nil: status = .cancelled
            }
            let timing = measurement?.finish(status)
            MainActorFIFO.shared.post {
                work?.count(.mainWake)
                claim.finish()
                guard let self, let outcome, self.context.requests.contains(request) else { return }
                if let timing { observation?.accept(timing) }
                self.complete(request, outcome)
            }
        }
        #if HOST_TEST
        didSubmitRead?(request)
        #endif
    }

    private func replyLater(_ request: ServiceRequest, _ outcome: FileOutcome) {
        activeReads.updateValue(nil, forKey: request.id)
        context.postAnswer(for: context.requests[request.id]?.work) { [weak self] in self?.complete(request, outcome) }
    }

    private func complete(_ request: ServiceRequest, _ outcome: FileOutcome) {
        guard context.requests.contains(request) else { return }
        activeReads.removeValue(forKey: request.id)
        switch outcome {
        case .bytes(let payload): context.answer(request, payload, last: true)
        case .failed(let reason): context.answer(request, [13, reason], last: true)
        }
    }

    package func cancel(_ id: UInt32) -> Bool {
        guard let read = activeReads.removeValue(forKey: id) else { return false }
        read?.cancel()
        return true
    }

    /// The files one selection opened, whether or not the app took them.
    func opened(_ count: Int) { opens += Int64(count) }

    package func takeWork(into work: inout WorkCounters) {
        work.fileOpen += opens
        opens = 0
    }

    /// `end` runs once: when the files arrive, or at once when the window or
    /// the page goes.
    func beginSelection(for owner: WindowHost, end: @escaping () -> Void) -> FileJob {
        let job = FileJob()
        selections.append((job, ObjectIdentifier(owner), end))
        return job
    }

    /// The end of a selection that nobody cancelled.
    func takeSelection(_ job: FileJob) -> (() -> Void)? {
        guard let index = selections.firstIndex(where: { $0.job === job }) else { return nil }
        return selections.remove(at: index).end
    }

    private func cancelSelections(of owner: ObjectIdentifier? = nil) {
        let cancelled = selections.filter { owner == nil || $0.owner == owner }
        selections.removeAll { owner == nil || $0.owner == owner }
        for selection in cancelled {
            _ = opening.cancel(selection.job)
            selection.end()
        }
    }

    func pickFiles(in window: ServiceWindow, opener: NSView, deliver: @escaping @MainActor ([NSURL]) -> Void) {
        // A window's own panel covers its buttons.
        guard !closed, let owner = window.owner, !hasPanel(owner) else { return }
        if let steps = owner.host?.specSteps {
            steps.nativeInteractionFailure = "use (files …) to give a file button its files in a spec"
            return
        }
        #if HOST_TEST
        if let permitOpenPanel, !permitOpenPanel() { return }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panels.append((panel, ObjectIdentifier(owner), saves: false))
        owner.beginFocusSheet(opener: opener)
        panel.beginSheetModal(for: owner.window) { [weak self, weak panel, weak owner] response in
            guard let self, let panel, self.takePanel(panel) else { return }
            owner?.endFocusSheet()
            if response == .OK { deliver(panel.urls.map { $0 as NSURL }) }
            // A sheet may be ending as part of this turn. AppKit can
            // drop a new panel queued before that sheet has ended.
            self.context.post { [weak self] in self?.nextSave() }
        }
        #if HOST_TEST
        didShowOpenPanel?(panel)
        #endif
    }

    package func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard kind == 107 else { fatal("service command kind \(Int(kind)) is not supported by this host") }
        guard handles.count == 1 else { fatal("a file save expects one handle") }
        let start = r.u64(), length = r.u64(), name = r.str()
        let owner = window.owner?.host?.eventWindow ?? window.owner
        let work = context.requests.countedWork(for: observation)
        saves.append(Save(entry: context.resolve(handles[0]), start: start, length: length, name: name,
                          observation: observation, owner: ServiceWindow(owner), work: work))
        if let observation { saveObservations[observation.token.key] = (observation, work) }
        context.post(for: work) { [weak self] in self?.nextSave() }
    }

    private func nextSave() {
        guard !closed else { return }
        var next = 0
        while next < saves.count {
            // A save waits for the panel its window is showing.
            if let owner = panelWindow(for: saves[next]), hasPanel(owner) {
                next += 1
                continue
            }
            let save = saves.remove(at: next)
            switch Settings.current.saves {
            case .directory(let dir):
                write(save, to: dir + "/" + save.name)
            case .skipped:
                takeSaveObservation(save.observation)?.step(.cancelEffect, outcome: .cancelled)
                context.say("save \(save.name): skipped (spec run without ROC_SAVE_DIR)")
            case .panel:
                guard let owner = panelWindow(for: save), let host = owner.host, !host.turnQueue.retired, host.specSteps == nil else {
                    takeSaveObservation(save.observation)?.step(.cancelEffect, outcome: .cancelled)
                    continue
                }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = save.name
                panels.append((panel, ObjectIdentifier(owner), saves: true))
                owner.beginFocusSheet()
                panel.beginSheetModal(for: owner.window) { [weak self, weak panel, weak owner] response in
                    guard let self, let panel, self.takePanel(panel) else { return }
                    owner?.endFocusSheet()
                    if response != .OK {
                        self.takeSaveObservation(save.observation)?.step(.cancelEffect, outcome: .cancelled)
                    } else if let path = (panel.url as NSURL?)?.path {
                        self.write(save, to: path)
                    } else {
                        self.takeSaveObservation(save.observation)?.step(.complete, outcome: .failed)
                    }
                    self.context.post { [weak self] in self?.nextSave() }
                }
                #if HOST_TEST
                didShowSavePanel?(panel)
                #endif
            }
        }
    }

    private func panelWindow(for save: Save) -> WindowHost? {
        save.owner.owner?.host != nil ? save.owner.owner : window.owner
    }

    private func hasPanel(_ owner: WindowHost) -> Bool { panels.contains { $0.owner == ObjectIdentifier(owner) } }

    /// Whether the panel was still on screen for this service.
    private func takePanel(_ panel: NSSavePanel) -> Bool {
        guard let index = panels.firstIndex(where: { $0.panel === panel }) else { return false }
        panels.remove(at: index)
        return true
    }

    private func takeSaveObservation(_ observation: EffectObservation?) -> EffectObservation? {
        guard let observation, let save = saveObservations.removeValue(forKey: observation.token.key) else { return nil }
        save.work?.end()
        return save.observation
    }

    private func write(_ save: Save, to destination: String) {
        let observation = save.observation, work = save.work
        observation?.step(.startWork)
        let entry = save.entry, start = save.start, length = save.length
        let claim = context.requests.claimWork()
        activeWrites += 1
        queue.async { [weak self] in
            let timing = observation?.begin()
            let problem = Self.copy(entry, start, length, to: destination, work)
            let outcome: ObserveOutcome = problem == nil ? .ok : .failed
            let result = timing?.finish(outcome)
            MainActorHop.post {
                defer { claim.finish() }
                work?.count(.mainWake)
                guard let self else { return }
                self.activeWrites -= 1
                // Let any answer and sheet callback already posted by AppKit
                // finish before the quit fallback observes an idle page.
                self.context.post {}
                if let command = self.takeSaveObservation(save.observation) {
                    if let result { command.accept(result) }
                    command.finish(outcome)
                }
                self.context.say(problem.map { "save to \(destination) failed: \($0)" } ?? "saved \(destination) (\(length) bytes)")
            }
        }
    }

    /// Stop what only this window was waiting for: its panels, and the
    /// opening of files it was given.
    func cancelWork(in owner: WindowHost) {
        cancelSelections(of: ObjectIdentifier(owner))
        // A completion can start the next save immediately. Reparent
        // pending saves before AppKit completes the current panel.
        for save in saves where save.owner.owner === owner { save.owner.owner = nil }
        for shown in panels where shown.owner == ObjectIdentifier(owner) { shown.panel.cancel(nil) }
    }

    package func teardown() {
        closed = true
        for read in activeReads.values { read?.cancel() }
        activeReads.removeAll()
        cancelSelections()
        for save in saveObservations.values {
            save.work?.end()
            save.observation.step(.teardownEffects, outcome: .cancelled)
        }
        saveObservations.removeAll()
        saves.removeAll()
        let shown = panels
        panels = []
        for (panel, _, _) in shown { panel.cancel(nil) }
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
            let got = buffer.withUnsafeMutableBytes { entry.read(into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<want]), at: position) }
            if got < 0 && __error().pointee == EINTR { continue }
            work?.count(.fileRead)
            if got <= 0 { return .unreadable }
            work?.count(.fileReadBytes, by: got)
            buffer.withUnsafeBytes { visit(UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
            left -= UInt64(got)
            position += off_t(got)
        }
        return entry.isUnchanged ? .done : .unreadable
    }

    /// The range's bytes after the result tag (16 bytes, 17 text; the
    /// engine checks that text is UTF-8), or nil when cancelled.
    nonisolated static func read(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, tag: UInt8, _ job: FileJob) -> FileOutcome? {
        var payload: [UInt8] = [tag]
        payload.reserveCapacity(Int(len) + 1)
        switch chunks(entry, start, len, job, counting: job.work, { payload.append(contentsOf: $0) }) {
        case .done: return .bytes(payload)
        case .cancelled: return nil
        case .unreadable: return .failed(unreadable)
        }
    }

    /// The range's SHA-256 digest (result tag 18), streamed through
    /// CommonCrypto a chunk at a time, or nil when cancelled.
    nonisolated static func sha256(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob) -> FileOutcome? {
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        let progress = chunks(entry, start, len, job, counting: job.work) { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
        switch progress {
        case .done:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            CC_SHA256_Final(&digest, &context)
            return .bytes([18] + digest)
        case .cancelled: return nil
        case .unreadable: return .failed(unreadable)
        }
    }

    /// Write the range to `destination`, replacing it, and return why it was
    /// not written. A source that has changed leaves the destination as it
    /// was. Opening the source's own file for writing would empty it, so the
    /// whole file is already saved there and a part of it is refused.
    nonisolated static func copy(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to destination: String, _ work: RequestWork? = nil) -> String? {
        guard start <= entry.size, len <= entry.size - start, entry.isUnchanged else { return "the file changed or cannot be read" }
        if entry.isFile(at: destination) {
            return start == 0 && len == entry.size ? nil : "a part of a file cannot replace that file"
        }
        guard let out = fopen(destination, "wb") else { return "the destination cannot be written" }
        work?.count(.fileOpen)
        var failed = false
        let progress = chunks(entry, start, len, nil, counting: work) { bytes in
            if !failed, fwrite(bytes.baseAddress, 1, bytes.count, out) != bytes.count { failed = true }
        }
        if fclose(out) != 0 { failed = true }
        if failed { return "the destination cannot be written" }
        return progress.isDone ? nil : "the file changed or cannot be read"
    }
}
