// Files (roc-signals design.md, "Files"): handles, picking, reading,
// digests and saving, performed natively.
//
// A file the user gives the app (picked in an open panel or dropped on a
// drop zone) reaches Roc as a handle, never as bytes: the host keeps the
// file's URL, size, name and type under a token, mints a `Box(U64)` holding
// that token in its handle table, and the engine pairs each handle with the
// file record into a `File`. Roc's reference count decides when the app is
// done with a file: Roc frees the box through `roc_dealloc`, the table
// retires the slot, and once the batch has been applied (its commands may
// still name the token) the host drops the entry.
//
// Threading: the page's Roc instance runs only on the main thread, and no
// Roc value or Roc-owned memory crosses threads (a worker job's files cross
// as `FileEntry` values too; Workers.swift). A read,
// digest or save resolves its token on the main thread into a `FileEntry`
// (plain Swift data: a URL and a range), runs on `Files.queue` over that,
// and returns plain bytes to the main thread, where they are encoded and
// enter the engine as one turn through `Host.send`. `CANCEL` drops a job:
// its worker stops at the next chunk and its completion, which is checked
// against the job table on the main thread, never enters Roc.

import AppKit
import CommonCrypto

// MARK: - The handle table

/// A file the host holds for a handle: plain Swift data, safe to hand to a
/// background job or to another instance's table.
final class FileEntry: HeldResource, Sendable {
    /// The file's absolute path. A non-sandboxed app needs no
    /// security-scoped bookmark to read it again later.
    let path: String
    let size: UInt64
    let name: String
    let mime: String
    /// Entries naming the same temporary file keep it alive together.
    let backing: TempFile?

    init(path: String, size: UInt64, name: String, mime: String, backing: TempFile? = nil) {
        self.path = path
        self.size = size
        self.name = name
        self.mime = mime
        self.backing = backing
    }

    /// A file job or another instance may still hold this entry.
    func released() {}
}

/// The total number of slots in one instance, across all kinds.
let handleCapacity = 64

enum HandleKind: UInt8 {
    case file = 1
    #if HOST_TEST
    case testOnly = 2
    #endif

    var name: String {
        switch self {
        case .file: return "file"
        #if HOST_TEST
        case .testOnly: return "test"
        #endif
        }
    }

    var cap: Int {
        switch self {
        case .file: return 64
        #if HOST_TEST
        case .testOnly: return 2
        #endif
        }
    }

    static func of(_ token: UInt64) -> HandleKind? {
        HandleKind(rawValue: UInt8(truncatingIfNeeded: token >> 16))
    }
}

protocol HeldResource: AnyObject {
    /// Called once when this slot gives up ownership. Runs on the table's
    /// owner thread. Release callbacks must not reenter the table.
    func released()
}

/// One instance's `Box(U64)` handles. Each slot has the layout reported by
/// `RocBoxU64`: a refcount word followed by the token. Roc frees the box
/// with `roc_dealloc`, which retires its slot. The table owns the resource
/// until `drainReleased` after the batch, or until the instance is discarded.
///
/// The page's table is owned by the main thread and each worker's table
/// by that worker. Only the address range is read from another thread.
final class HandleTable {
    private struct Slot {
        var generation: UInt64 = 0
        var token: UInt64 = 0
        var resource: HeldResource? = nil
        var retired = false
    }

    private let table: UnsafeMutableRawPointer
    private let capacity: Int
    private var entries: [Slot]
    private var freeSlots: [Int]
    private var retiredSlots: [Int] = []
    private var counts = Array(repeating: 0, count: 256)

    init(capacity: Int = handleCapacity) {
        precondition((1...handleCapacity).contains(capacity))
        self.capacity = capacity
        entries = Array(repeating: Slot(), count: capacity)
        freeSlots = Array((0..<capacity).reversed())
        retiredSlots.reserveCapacity(capacity)
        var raw: UnsafeMutableRawPointer? = nil
        let bytes = RocBoxU64.stride * capacity
        if posix_memalign(&raw, max(RocBoxU64.alignment, 16), bytes) != 0 || raw == nil { fatal("cannot allocate a handle table") }
        memset(raw!, 0, bytes)
        table = raw!
    }

    deinit {
        discard()
        Darwin.free(table)
    }

    var liveCount: Int { capacity - freeSlots.count }

    func liveCount(of kind: HandleKind) -> Int { counts[Int(kind.rawValue)] }

    func free(of kind: HandleKind) -> Int {
        min(freeSlots.count, kind.cap - liveCount(of: kind))
    }

    var slots: UnsafeMutableRawPointer { table }
    var slotBytes: Int { RocBoxU64.stride * capacity }

    /// Mint a unique box Roc will own, if both the kind and table have room.
    func mint(_ value: HeldResource, as kind: HandleKind) -> UnsafeMutableRawPointer? {
        guard liveCount(of: kind) < kind.cap, let index = freeSlots.popLast() else { return nil }
        let generation = entries[index].generation + 1
        guard generation < 1 << 40 else { fatal("handle slot \(index) ran out of generations") }
        let token = (generation << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
        entries[index] = Slot(generation: generation, token: token, resource: value)
        counts[Int(kind.rawValue)] += 1
        return RocBoxU64.initialize(at: table + index * RocBoxU64.stride, token)
    }

    /// Whether `ptr` lies among this table's slots.
    func contains(_ ptr: UnsafeMutableRawPointer) -> Bool {
        let offset = ptr - table
        return offset >= 0 && offset < slotBytes
    }

    /// Offer an address `roc_dealloc` is freeing. An address in the table
    /// must be aligned to the start of a live box with its expected token.
    func route(_ ptr: UnsafeMutableRawPointer) -> Bool {
        guard contains(ptr) else { return false }
        let offset = ptr - table
        let index = offset / RocBoxU64.stride
        let slot = entries[index]
        guard offset % RocBoxU64.stride == 0, slot.resource != nil, !slot.retired,
              RocBoxU64.value(of: ptr + RocBoxU64.headerBytes) == slot.token
        else { fatal("roc_dealloc of a handle that is not live (offset \(offset))") }
        entries[index].retired = true
        retiredSlots.append(index)
        return true
    }

    private func slot(_ token: UInt64, as kind: HandleKind) -> Int? {
        let index = Int(token & 0xffff) - 1
        guard token != 0, index >= 0, index < capacity, HandleKind.of(token) == kind,
              entries[index].token == token else { return nil }
        return index
    }

    func held(_ token: UInt64, as kind: HandleKind) -> HeldResource? {
        guard let index = slot(token, as: kind), !entries[index].retired else { return nil }
        return entries[index].resource
    }

    /// Resolve file tokens already emitted in the current engine batch or
    /// worker answer. Roc can drop their last box before returning them.
    func batchFile(_ token: UInt64) -> FileEntry? {
        guard let index = slot(token, as: .file) else { return nil }
        return entries[index].resource as? FileEntry
    }

    /// Replace the resource owned by a live slot without changing the token.
    @discardableResult
    func update(_ token: UInt64, with value: HeldResource, as kind: HandleKind) -> Bool {
        guard let index = slot(token, as: kind), !entries[index].retired,
              let previous = entries[index].resource else { return false }
        if previous !== value {
            entries[index].resource = value
            previous.released()
        }
        return true
    }

    private func release(_ index: Int) -> UInt64 {
        let slot = entries[index]
        slot.resource?.released()
        entries[index] = Slot(generation: slot.generation)
        counts[Int(HandleKind.of(slot.token)!.rawValue)] -= 1
        freeSlots.append(index)
        return slot.token
    }

    /// Release the slots Roc retired since the last drain, in retirement order.
    func drainReleased() -> [UInt64] {
        let tokens = retiredSlots.map { release($0) }
        retiredSlots.removeAll(keepingCapacity: true)
        return tokens
    }

    /// Release every resource. Keep the last generations so a reused table
    /// never resolves a token from before the discard.
    func discard() {
        for index in entries.indices where entries[index].resource != nil {
            _ = release(index)
        }
        retiredSlots.removeAll(keepingCapacity: true)
        freeSlots = Array((0..<capacity).reversed())
    }
}

typealias PageHandles = HandleTable

/// The page instance's handles, offered every address it deallocates.
let pageHandles = PageHandles()

// MARK: - Jobs off the main thread

/// One read, digest or save in flight. The worker reads `isCancelled`
/// between chunks; the main thread decides whether its completion counts.
final class FileJob {
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private var cancelled = false

    init() { lock.initialize(to: os_unfair_lock()) }
    deinit { lock.deallocate() }

    func cancel() { os_unfair_lock_lock(lock); cancelled = true; os_unfair_lock_unlock(lock) }

    var isCancelled: Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return cancelled
    }
}

/// What a job hands back to the main thread: plain bytes, never Roc memory.
enum FileOutcome {
    case bytes([UInt8])
    case failed(UInt8)
}

/// The host's file service: the job table (main thread only) and the queue
/// jobs run on.
final class Files {
    /// How much a worker reads at once, and between cancellation checks.
    static let chunk = 1 << 20

    /// `FileFailed` reasons (design.md, Appendix B, result tag 13).
    static let unreadable: UInt8 = 1, tooLarge: UInt8 = 2, unavailable: UInt8 = 3

    /// Reads and digests run concurrently, bounded by the engine's in-flight
    /// limit; nothing on this queue touches Roc or the handle table.
    let queue = DispatchQueue(label: "roc-native-macos.files", qos: .userInitiated, attributes: .concurrent)

    /// Effect id → its job in flight. Main thread only.
    var jobs: [UInt32: FileJob] = [:]

    /// Saves wait here for the save panel, one at a time.
    var saves: [(entry: FileEntry, start: UInt64, len: UInt64, name: String)] = []
    var saving = false
}

// MARK: - Host: events, effects and saves

extension Host {
    // MARK: Files-kind events

    /// Deliver files the user picked or dropped as a files-kind `type` event
    /// (`change` or `drop`) at `target`: mint a handle for each file that
    /// fits, and send the file record and the handles as one turn.
    func deliverFiles(_ paths: [String], type: String, at target: Node) {
        if applying {
            DispatchQueue.main.async { self.deliverFiles(paths, type: type, at: target) }
            return
        }
        let entries = paths.compactMap(fileEntry)
        guard !entries.isEmpty else { return }  // no files: no dispatch
        var cursor: Node? = target
        while let node = cursor, node.listeners[type]?.kind != 2 { cursor = node.parent }
        guard let listener = cursor, let handler = listener.listeners[type]?.handler else { return }
        var route: Node? = listener
        while let r = route, r.id == nil { route = r.parent }
        guard let id = route?.id else { return }
        var boxes: [UnsafeMutableRawPointer] = []
        var record = Bytes()
        for entry in entries {
            guard let box = pageHandles.mint(entry, as: .file) else { break }
            boxes.append(box)
            record.u64(entry.size); record.str(entry.name); record.str(entry.mime)
        }
        var head = Bytes()
        head.u32(UInt32(boxes.count)); head.u32(UInt32(entries.count - boxes.count))
        trace("files \(type): \(boxes.count) minted, \(entries.count - boxes.count) refused, \(pageHandles.liveCount(of: .file)) live")
        apply(engine.files(node: id, handler: handler, record: head.bytes + record.bytes, handles: boxes))
    }

    /// A regular file's entry, or nil (a folder, or a file that cannot be read).
    func fileEntry(_ given: String) -> FileEntry? {
        guard let resolved = realpath(given, nil) else { return nil }
        let path = String(cString: resolved)
        free(resolved)
        var info = stat()
        // S_IFMT and S_IFREG (POSIX <sys/stat.h>): a regular file, not a
        // folder or device.
        guard stat(path, &info) == 0, info.st_mode & 0o170000 == 0o100000 else { return nil }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let ext = name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? ""
        return FileEntry(path: path, size: UInt64(info.st_size), name: name, mime: mimeType(ext))
    }

    /// Drop the entries of handles Roc released, once the batch that may
    /// name them has been applied and its effects resolved.
    func releaseHandles() {
        let released = pageHandles.drainReleased()
        for token in released { trace("\(HandleKind.of(token)!.name) released \(token)") }
        releaseWorkStates(released)
    }

    // MARK: Effects (FX 11, 13, 14)

    /// The file a request names: a token the host does not hold is the
    /// runtime's contract fault, as in the browser host.
    func resolve(_ token: UInt64) -> FileEntry {
        guard let entry = pageHandles.batchFile(token) else { fatal("a request names file token \(token), which the host does not hold") }
        return entry
    }

    func fileEffect(id: UInt32, kind: UInt8, _ r: inout Reader) {
        switch kind {
        case 11: // READ mode token start len max_bytes
            let mode = r.u8(), entry = resolve(r.u64()), start = r.u64(), len = r.u64(), maxBytes = r.u64()
            guard mode == 1 || mode == 2 else { fatal("read mode \(mode) is not 1 (bytes) or 2 (text)") }
            if len > maxBytes || len > Settings.current.maxFileBytes { return answer(id, .failed(Files.tooLarge)) }
            run(id) { job in Files.read(entry, start, len, tag: mode == 1 ? 16 : 17, job) }
        case 13: // DIGEST algorithm token start len
            let algorithm = r.u8(), entry = resolve(r.u64()), start = r.u64(), len = r.u64()
            guard algorithm == 1 else { fatal("digest algorithm \(algorithm) is not 1 (SHA-256)") }
            if len > Settings.current.maxFileBytes { return answer(id, .failed(Files.tooLarge)) }
            run(id) { job in Files.sha256(entry, start, len, job) }
        case 14: // URL token start len
            let entry = resolve(r.u64()), start = r.u64(), len = r.u64()
            // A file:// URL shows the whole file; a range of one has no URL
            // of its own natively.
            if start != 0 || len != entry.size { return answer(id, .failed(Files.unavailable)) }
            let url = NSURL(fileURLWithPath: entry.path).absoluteString ?? ""
            answer(id, .bytes([19] + Array(url.utf8)))
        default:
            fatal("effect kind \(kind) is not supported by this host")
        }
    }

    /// Run `work` on the file queue under effect `id`, and deliver its
    /// outcome on the main thread unless it was cancelled meanwhile.
    func run(_ id: UInt32, _ work: @escaping (FileJob) -> FileOutcome?) {
        let job = FileJob()
        files.jobs[id] = job
        files.queue.async {
            guard let outcome = work(job) else { return }  // stopped: cancelled
            DispatchQueue.main.async { self.complete(id, job, outcome) }
        }
    }

    /// Answer `id` one task later, through the same path as a job.
    func answer(_ id: UInt32, _ outcome: FileOutcome) {
        let job = FileJob()
        files.jobs[id] = job
        DispatchQueue.main.async { self.complete(id, job, outcome) }
    }

    /// On the main thread: deliver a job's outcome as one turn, if the job is
    /// still the one tracked under its id.
    func complete(_ id: UInt32, _ job: FileJob, _ outcome: FileOutcome) {
        guard files.jobs[id] === job, !job.isCancelled else {
            trace("file job \(id) finished after it was cancelled: dropped")
            return
        }
        files.jobs.removeValue(forKey: id)
        switch outcome {
        case .bytes(let payload): answer(id, payload, last: true)
        case .failed(let reason): answer(id, [13, reason], last: true)
        }
    }

    /// `CANCEL` of a file job: it stops at its next chunk, and its completion
    /// is dropped. Returns whether `id` was one.
    @discardableResult
    func cancelFileJob(_ id: UInt32) -> Bool {
        guard let job = files.jobs.removeValue(forKey: id) else { return false }
        job.cancel()
        return true
    }

    // MARK: SAVE

    /// `SAVE token start len name`: resolved while the batch is applied (the
    /// handle may be released in the same batch), then saved after it.
    func save(token: UInt64, start: UInt64, len: UInt64, name: String) {
        // A save streams the range a chunk at a time, so it is not bounded
        // by maxFileBytes.
        files.saves.append((resolve(token), start, len, name))
        DispatchQueue.main.async { self.nextSave() }
    }

    /// Show the save panel for the next waiting save. A spec run never
    /// opens one: with `ROC_SAVE_DIR` it writes there, otherwise it skips.
    func nextSave() {
        guard !files.saving, !files.saves.isEmpty else { return }
        let next = files.saves.removeFirst()
        switch Settings.current.saves {
        case .directory(let dir):
            write(next.entry, next.start, next.len, to: dir + "/" + next.name)
            return nextSave()
        case .skipped:
            say("save \(next.name): skipped (spec run without ROC_SAVE_DIR)")
            return nextSave()
        case .panel:
            break
        }
        files.saving = true
        let panel = NSSavePanel()
        panel.nameFieldStringValue = next.name
        panel.beginSheetModal(for: window) { response in
            self.files.saving = false
            if response == .OK, let path = (panel.url as NSURL?)?.path { self.write(next.entry, next.start, next.len, to: path) }
            self.nextSave()
        }
    }

    /// Copy a file's range to `destination` off the main thread. A save has
    /// no result in Roc; the outcome is reported on stderr.
    func write(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to destination: String) {
        files.queue.async {
            let ok = Files.copy(entry, start, len, to: destination)
            DispatchQueue.main.async {
                self.say(ok ? "saved \(destination) (\(len) bytes)" : "save to \(destination) failed")
            }
        }
    }
}

// MARK: - Views: picking and dropping

extension Host {
    /// `ui-file-button` (a push button that opens an open panel) or
    /// `ui-drop-zone` (a bordered area that takes dropped files).
    func makeFileView(_ name: String) -> NSView {
        if name == "ui-file-button" {
            return NSButton(title: "", target: self, action: #selector(pickFiles(_:)))
        }
        let zone = DropZoneView()
        zone.host = self
        return zone
    }

    /// Ask for files in an open panel, as a sheet on the window, and deliver
    /// the chosen ones as a `change` event.
    @objc func pickFiles(_ sender: NSButton) {
        guard let n = byView[ObjectIdentifier(sender)] else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            self.deliverFiles(panel.urls.compactMap { ($0 as NSURL).path }, type: "change", at: n)
        }
    }
}

/// A drop target for files around one child (`ui-drop-zone`): a dashed
/// outline, in the accent colour while files are dragged over it. Dropped
/// file URLs become a `drop` event.
final class DropZoneView: Surface {
    weak var host: Host?
    private var targeted = false {
        didSet {
            border = targeted ? .solid(.controlAccentColor, 2) : .dashed(.separatorColor, 1.5)
            fill = targeted ? NSColor.controlAccentColor.withAlphaComponent(0.08) : .clear
        }
    }

    override init() {
        super.init()
        registerForDraggedTypes([.fileURL])
        border = .dashed(.separatorColor, 1.5)
        fill = .clear
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The paths of the file URLs being dragged.
    private func filePaths(_ info: NSDraggingInfo) -> [String] {
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) ?? []
        return objects.compactMap { ($0 as? NSURL).flatMap { $0.isFileURL ? $0.path : nil } }
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        targeted = !filePaths(info).isEmpty
        return targeted ? .copy : []
    }

    override func draggingExited(_ info: NSDraggingInfo?) { targeted = false }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        targeted = false
        let paths = filePaths(info)
        guard let host, !paths.isEmpty, let n = host.byView[ObjectIdentifier(self)] else { return false }
        host.deliverFiles(paths, type: "drop", at: n)
        return true
    }
}

// MARK: - The work itself (any thread; plain Swift data only)

extension Files {
    enum Progress {
        case done, cancelled, unreadable

        /// Whether every chunk was visited. A `switch`, not `== .done`, for
        /// the reason `ShaderStage.isWarp` gives.
        var isDone: Bool {
            switch self {
            case .done: return true
            case .cancelled, .unreadable: return false
            }
        }
    }

    /// Visit `len` bytes of the file from `start`, a chunk at a time
    /// (stdio: `fopen`, `fseeko`, `fread`), stopping when `job` is
    /// cancelled. A file that cannot be opened, or that now holds fewer
    /// bytes than the range, is unreadable.
    static func chunks(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob?, _ visit: (UnsafeRawBufferPointer) -> Void) -> Progress {
        guard let file = fopen(entry.path, "rb") else { return .unreadable }
        defer { fclose(file) }
        guard fseeko(file, off_t(start), SEEK_SET) == 0 else { return .unreadable }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var left = len
        while left > 0 {
            if job?.isCancelled == true { return .cancelled }
            let want = Int(min(left, UInt64(chunk)))
            let got = buffer.withUnsafeMutableBytes { fread($0.baseAddress, 1, want, file) }
            if got == 0 { return .unreadable }
            buffer.withUnsafeBytes { visit(UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
            left -= UInt64(got)
        }
        return .done
    }

    /// The range's bytes after the result tag (16 bytes, 17 text; the
    /// engine checks that text is UTF-8), or nil when cancelled.
    static func read(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, tag: UInt8, _ job: FileJob) -> FileOutcome? {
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
    static func sha256(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob) -> FileOutcome? {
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
    static func copy(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to destination: String) -> Bool {
        guard let out = fopen(destination, "wb") else { return false }
        var failed = false
        let progress = chunks(entry, start, len, nil) { bytes in
            if !failed, fwrite(bytes.baseAddress, 1, bytes.count, out) != bytes.count { failed = true }
        }
        if fclose(out) != 0 { failed = true }
        return progress.isDone && !failed
    }
}

// MARK: - Encoding and media types

/// Little-endian encoding for event payloads and file records.
struct Bytes {
    var bytes: [UInt8] = []
    mutating func u32(_ v: UInt32) { for i in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(i)))) } }
    mutating func u64(_ v: UInt64) { for i in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: v >> (8 * UInt64(i)))) } }
    mutating func str(_ s: String) { let utf8 = Array(s.utf8); u32(UInt32(utf8.count)); bytes += utf8 }
}

/// A file's media type from its extension, `""` when unknown (as a browser
/// reports a type it does not know). A short table instead of
/// UniformTypeIdentifiers, which would be another framework to link.
func mimeType(_ ext: String) -> String {
    switch ext.lowercased() {
    case "txt", "text", "log": return "text/plain"
    case "md", "markdown": return "text/markdown"
    case "csv": return "text/csv"
    case "html", "htm": return "text/html"
    case "css": return "text/css"
    case "js", "mjs": return "text/javascript"
    case "json": return "application/json"
    case "xml": return "application/xml"
    case "pdf": return "application/pdf"
    case "zip": return "application/zip"
    case "gz": return "application/gzip"
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "gif": return "image/gif"
    case "webp": return "image/webp"
    case "svg": return "image/svg+xml"
    case "heic": return "image/heic"
    case "mp3": return "audio/mpeg"
    case "wav": return "audio/wav"
    case "mp4": return "video/mp4"
    case "mov": return "video/quicktime"
    case "wasm": return "application/wasm"
    default: return ""
    }
}

final class FileHandler: ServiceHandler {
    let kinds: [UInt8] = [11, 13, 14]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt8, _ r: inout Reader) {
        host?.fileEffect(id: id, kind: kind, &r)
    }

    func cancel(_ id: UInt32) -> Bool { host?.cancelFileJob(id) ?? false }

    func teardown() {
        guard let host else { return }
        for id in Array(host.files.jobs.keys) { host.cancelFileJob(id) }
    }
}
