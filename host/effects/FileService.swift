import AppKit
import CommonCrypto
import HostCore
import HostObserve
import RocABI
import Synchronization

// MARK: - Jobs off the main thread

/// The blocking loop checks this flag between chunks.
package final class FileJob: Sendable {
    private let cancelled = Atomic(false)

    func cancel() { cancelled.store(true, ordering: .relaxed) }

    var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
}

/// What a job hands back to the main thread: plain bytes, never Roc memory.
enum FileOutcome: Sendable {
    case bytes([UInt8])
    case failed(UInt8)
}

@MainActor
package final class FileService: ServiceHandler {
    package let kinds: [UInt16] = [11, 13, 14, 107]
    nonisolated static let chunk = 64 << 10
    nonisolated static let unreadable: UInt8 = 1, tooLarge: UInt8 = 2, unavailable: UInt8 = 3
    package let queue = DispatchQueue(label: "roc-native-macos.files", qos: .userInitiated, attributes: .concurrent)

    private struct Save {
        let entry: FileEntry
        let start: UInt64
        let length: UInt64
        let name: String
        let observation: EffectObservation?
        let owner: ServiceWindow
    }

    private let context: ServiceContext
    private let window: ServiceWindow
    private var activeReads: Set<UInt32> = []
    private var saves: [Save] = []
    private var activeWrites = 0
    var hasSaveWork: Bool { !saves.isEmpty || activeWrites != 0 || savePanel != nil }
    private var saveObservations: [Int64: EffectObservation] = [:]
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
            run(request) { job in Self.read(entry, start, len, tag: mode == 1 ? 16 : 17, job) }
        case 13:
            let algorithm = r.u8(), start = r.u64(), len = r.u64()
            guard algorithm == 1 else { fatal("digest algorithm \(algorithm) is not 1 (SHA-256)") }
            if len > Settings.current.maxFileBytes { return replyLater(request, .failed(Self.tooLarge)) }
            run(request) { job in Self.sha256(entry, start, len, job) }
        case 14:
            let start = r.u64(), len = r.u64()
            if start != 0 || len != entry.size { return replyLater(request, .failed(Self.unavailable)) }
            let url = NSURL(fileURLWithPath: entry.path).absoluteString ?? ""
            replyLater(request, .bytes([19] + Array(url.utf8)))
        default:
            fatal("effect kind \(Int(kind)) is not supported by this host")
        }
    }

    private func run(_ request: ServiceRequest, _ work: @escaping @Sendable (FileJob) -> FileOutcome?) {
        activeReads.insert(request.id)
        let observation = context.observe(request.id)
        observation?.step(.startWork)
        let token = observation?.token
        observation?.step(.post)
        context.requests.start(request, awaitingWork: true) { [weak self, queue] in
            let job = FileJob()
            let (outcome, timing): (FileOutcome?, EffectJob.Result?) = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    queue.async {
                        let measurement = token.map(EffectJob.init)
                        let outcome = work(job)
                        let status: ObserveOutcome
                        switch outcome {
                        case .bytes: status = .ok
                        case .failed: status = .failed
                        case nil: status = .cancelled
                        }
                        continuation.resume(returning: (outcome, measurement?.finish(status)))
                    }
                    #if HOST_TEST
                    self?.didSubmitRead?(request)
                    #endif
                }
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled, let self, let outcome,
                  self.context.requests.contains(request) else { return }
            if let timing { observation?.accept(timing) }
            self.complete(request, outcome)
        }
    }

    private func replyLater(_ request: ServiceRequest, _ outcome: FileOutcome) {
        activeReads.insert(request.id)
        context.post { [weak self] in self?.complete(request, outcome) }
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

    func pickFiles(in window: ServiceWindow, opener: NSView, deliver: @escaping @MainActor ([String]) -> Void) {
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
            if response == .OK { deliver(panel.urls.compactMap { ($0 as NSURL).path }) }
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
        saves.append(Save(entry: context.resolve(handles[0]), start: start, length: length, name: name,
                          observation: observation, owner: ServiceWindow(owner)))
        if let observation { saveObservations[observation.token.key] = observation }
        context.post { [weak self] in self?.nextSave() }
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
        guard let observation else { return nil }
        return saveObservations.removeValue(forKey: observation.token.key)
    }

    private func write(_ save: Save, to destination: String) {
        save.observation?.step(.startWork)
        save.observation?.step(.post)
        let token = save.observation?.token
        let entry = save.entry, start = save.start, length = save.length
        let claim = context.requests.claimWork()
        activeWrites += 1
        queue.async { [weak self] in
            let timing = token.map(EffectJob.init)
            let outcome: ObserveOutcome = Self.copy(entry, start, length, to: destination) ? .ok : .failed
            let result = timing?.finish(outcome)
            MainActorHop.post {
                defer { claim.finish() }
                guard let self else { return }
                self.activeWrites -= 1
                // Let any answer and sheet callback already posted by AppKit
                // finish before the quit fallback observes an idle page.
                self.context.post {}
                if let command = self.takeSaveObservation(save.observation) {
                    if let result { command.accept(result) }
                    command.step(.complete, outcome: outcome)
                }
                self.context.say(outcome == .ok ? "saved \(destination) (\(length) bytes)" : "save to \(destination) failed")
            }
        }
    }

    func cancelPanels(in owner: WindowHost) {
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
        for save in saveObservations.values { save.step(.teardownEffects, outcome: .cancelled) }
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
    /// (POSIX `pread`), stopping when `job` is
    /// cancelled. A file that cannot be opened, or that now holds fewer
    /// bytes than the range, is unreadable.
    package nonisolated static func chunks(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob?, _ visit: (UnsafeRawBufferPointer) -> Void) -> Progress {
        if job?.isCancelled == true { return .cancelled }
        guard let offset = off_t(exactly: start) else { return .unreadable }
        let fd = roc_file_open_read(entry.path)
        guard fd >= 0 else { return .unreadable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & 0o170000 == 0o100000 else { return .unreadable }
        if len == 0 { return .done }
        guard offset <= info.st_size, len <= UInt64(info.st_size - offset) else { return .unreadable }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var left = len
        var position = offset
        while left > 0 {
            if job?.isCancelled == true { return .cancelled }
            let want = Int(min(left, UInt64(chunk)))
            let got = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, position) }
            if got < 0 && __error().pointee == EINTR { continue }
            if got <= 0 { return .unreadable }
            buffer.withUnsafeBytes { visit(UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
            left -= UInt64(got)
            position += off_t(got)
        }
        return .done
    }

    /// The range's bytes after the result tag (16 bytes, 17 text; the
    /// engine checks that text is UTF-8), or nil when cancelled.
    nonisolated static func read(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, tag: UInt8, _ job: FileJob) -> FileOutcome? {
        var payload: [UInt8] = [tag]
        payload.reserveCapacity(Int(len) + 1)
        switch chunks(entry, start, len, job, { payload.append(contentsOf: $0) }) {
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
        let progress = chunks(entry, start, len, job) { _ = CC_SHA256_Update(&context, $0.baseAddress, CC_LONG($0.count)) }
        switch progress {
        case .done:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            CC_SHA256_Final(&digest, &context)
            return .bytes([18] + digest)
        case .cancelled: return nil
        case .unreadable: return .failed(unreadable)
        }
    }

    /// Write the range to `destination`, replacing it.
    nonisolated static func copy(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to destination: String) -> Bool {
        guard let out = fopen(destination, "wb") else { return false }
        var failed = false
        let progress = chunks(entry, start, len, nil) { bytes in
            if !failed, fwrite(bytes.baseAddress, 1, bytes.count, out) != bytes.count { failed = true }
        }
        if fclose(out) != 0 { failed = true }
        return progress.isDone && !failed
    }
}
