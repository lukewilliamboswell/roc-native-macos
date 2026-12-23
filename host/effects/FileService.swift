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

/// Who waits for a job's outcome: answered once, by the job or by a cancel.
private final class FileCaller: Sendable {
    /// `running` when a cancel answered for a job that goes on until its next
    /// chunk, or until a call to the system returns.
    typealias Answer = (outcome: FileOutcome?, timing: EffectJob.Result?, running: Bool)

    private struct State {
        var resume: (@Sendable (sending Answer) -> Void)?
    }

    private let state = Mutex(State())

    func wait(_ next: CheckedContinuation<Answer, Never>) { state.withLock { $0.resume = { next.resume(returning: $0) } } }

    /// False when somebody answered before.
    @discardableResult
    func answer(_ outcome: FileOutcome? = nil, _ timing: EffectJob.Result? = nil, running: Bool = false) -> Bool {
        guard let resume = state.withLock({ $0.resume.take() }) else { return false }
        resume((outcome, timing, running))
        return true
    }
}

@MainActor
package final class FileService: ServiceHandler {
    package let kinds: [UInt16] = [11, 13, 14, 107]
    nonisolated static let chunk = 64 << 10
    nonisolated static let unreadable: UInt8 = 1, tooLarge: UInt8 = 2, unavailable: UInt8 = 3
    let queue = DispatchQueue(label: "roc-native-macos.files", qos: .userInitiated, attributes: .concurrent)
    /// A short read never waits for a hash.
    package let reads: FileJobs, digests: FileJobs
    /// Opens the files of each selection, one selection after another.
    let opening: FileJobs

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
    private var activeReads: Set<UInt32> = []
    /// Selections being opened, each with the window it goes to.
    private var selections: [(job: FileJob, owner: ObjectIdentifier, end: () -> Void)] = []
    private var saves: [Save] = []
    private var activeWrites = 0
    var hasSaveWork: Bool { !saves.isEmpty || activeWrites != 0 || savePanel != nil }
    private var saveObservations: [Int64: (observation: EffectObservation, work: RequestWork?)] = [:]
    /// Files opened for selections since the last `takeWork`.
    private var opens: Int64 = 0
    private var savePanel: NSSavePanel?
    private var openPanel: NSOpenPanel?
    private weak var panelOwner: WindowHost?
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

    /// Run `perform` when its turn comes in `jobs`. A cancel answers at once,
    /// even when a call to the system has yet to return. The job then counts
    /// as pending work until it does.
    private func run(_ request: ServiceRequest, in jobs: FileJobs, _ perform: @escaping @Sendable (FileJob) -> FileOutcome?) {
        activeReads.insert(request.id)
        let observation = context.observe(request.id)
        observation?.step(.startWork)
        let work = context.requests[request.id]?.work
        context.requests.start(request, awaitingWork: true) { [weak self] in
            let job = FileJob(counting: work)
            let caller = FileCaller()
            guard let claim = self?.context.requests.claimWork() else { return }
            let answer: FileCaller.Answer = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    caller.wait(continuation)
                    // A cancel that came first found nobody to answer.
                    if Task.isCancelled { caller.answer(); return }
                    jobs.add(job) { job in
                        let measurement = observation?.begin()
                        let outcome = perform(job)
                        let status: ObserveOutcome
                        switch outcome {
                        case .bytes: status = .ok
                        case .failed: status = .failed
                        case nil: status = .cancelled
                        }
                        guard !caller.answer(outcome, measurement?.finish(status)) else { return }
                        MainActorHop.post {
                            work?.count(.mainWake)
                            claim.finish()
                        }
                    }
                    #if HOST_TEST
                    self?.didSubmitRead?(request)
                    #endif
                }
            } onCancel: {
                caller.answer(running: !jobs.cancel(job))
            }
            work?.count(.mainWake)
            if !answer.running { claim.finish() }
            guard !Task.isCancelled, let self, let outcome = answer.outcome,
                  self.context.requests.contains(request) else { return }
            if let timing = answer.timing { observation?.accept(timing) }
            self.complete(request, outcome)
        }
    }

    private func replyLater(_ request: ServiceRequest, _ outcome: FileOutcome) {
        activeReads.insert(request.id)
        context.post(for: context.requests[request.id]?.work) { [weak self] in self?.complete(request, outcome) }
    }

    private func complete(_ request: ServiceRequest, _ outcome: FileOutcome) {
        guard context.requests.contains(request) else { return }
        activeReads.remove(request.id)
        switch outcome {
        case .bytes(let payload): context.answer(request, payload, last: true)
        case .failed(let reason): context.answer(request, [13, reason], last: true)
        }
    }

    package func cancel(_ id: UInt32) -> Bool { activeReads.remove(id) != nil }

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
        guard !closed, openPanel == nil, savePanel == nil, let owner = window.owner else { return }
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
        openPanel = panel
        panelOwner = owner
        owner.beginFocusSheet(opener: opener)
        panel.beginSheetModal(for: owner.window) { [weak self, weak panel, weak owner] response in
            guard let self, let panel, self.openPanel === panel else { return }
            self.openPanel = nil
            self.panelOwner = nil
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
        guard !closed, savePanel == nil, openPanel == nil else { return }
        while !saves.isEmpty {
            let save = saves.removeFirst()
            switch Settings.current.saves {
            case .directory(let dir):
                write(save, to: dir + "/" + save.name)
            case .skipped:
                takeSaveObservation(save.observation)?.step(.cancelEffect, outcome: .cancelled)
                context.say("save \(save.name): skipped (spec run without ROC_SAVE_DIR)")
            case .panel:
                let origin = save.owner.owner
                let owner = origin?.host != nil ? origin : window.owner
                guard let owner, let host = owner.host, !host.turnQueue.retired, host.specSteps == nil else {
                    takeSaveObservation(save.observation)?.step(.cancelEffect, outcome: .cancelled)
                    continue
                }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = save.name
                savePanel = panel
                panelOwner = owner
                owner.beginFocusSheet()
                panel.beginSheetModal(for: owner.window) { [weak self, weak panel, weak owner] response in
                    guard let self, let panel, self.savePanel === panel else { return }
                    self.savePanel = nil
                    self.panelOwner = nil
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
                return
            }
        }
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
        if panelOwner === owner {
            openPanel?.cancel(nil)
            savePanel?.cancel(nil)
        }
    }

    package func teardown() {
        closed = true
        activeReads.removeAll()
        cancelSelections()
        for save in saveObservations.values {
            save.work?.end()
            save.observation.step(.teardownEffects, outcome: .cancelled)
        }
        saveObservations.removeAll()
        saves.removeAll()
        let opening = openPanel, saving = savePanel
        openPanel = nil
        savePanel = nil
        opening?.cancel(nil)
        saving?.cancel(nil)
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
