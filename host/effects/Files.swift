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
// FileService owns the panels and sends blocking reads and writes to a
// dedicated queue. Only FileEntry values and bytes cross that boundary.

import AppKit

// MARK: - Files and handles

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

extension HandleTable {
    func batchFile(_ token: UInt64) -> FileEntry? {
        batchFileResource(token) as? FileEntry
    }
}

// MARK: - Host: events, effects and saves

extension Host {
    // MARK: Files-kind events

    /// Deliver files the user picked or dropped as a files-kind `type` event
    /// (`change` or `drop`) at `target`: mint a handle for each file that
    /// fits, and send the file record and the handles as one turn.
    func deliverFiles(_ paths: [String], type: String, at target: Node) {
        let owner = window(of: target)
        guard filesTargetIsMounted(target, in: owner) else { return }
        switch directTurn() {
        case .run: break
        case .deferred:
            post { [weak self, weak target, weak owner] in
                guard let self, let target, let owner, self.filesTargetIsMounted(target, in: owner) else { return }
                self.deliverFiles(paths, type: type, at: target)
            }
            return
        default: return
        }
        let entries = paths.compactMap(fileEntry)
        guard !entries.isEmpty else { return }  // no files: no dispatch
        var cursor: Node? = target
        while let node = cursor, window(of: node) === owner, node.listeners[type]?.kind != 2 { cursor = node.parent }
        guard let listener = cursor, window(of: listener) === owner, let handler = listener.listeners[type]?.handler else { return }
        var route: Node? = listener
        while let r = route, r.id == nil { route = r.parent }
        guard let id = route?.id else { return }
        var boxes: [UnsafeMutableRawPointer] = []
        var record: [UInt8] = []
        for entry in entries {
            guard let box = pageHandles.mint(entry, as: .file) else { break }
            boxes.append(box)
            Wire.putU64(&record, entry.size); Wire.putStr(&record, entry.name); Wire.putStr(&record, entry.mime)
        }
        var head: [UInt8] = []
        Wire.putU32(&head, UInt32(boxes.count)); Wire.putU32(&head, UInt32(entries.count - boxes.count))
        trace("files \(type): \(boxes.count) minted, \(entries.count - boxes.count) refused, \(pageHandles.liveCount(of: .file)) live")
        let previous = observeTick(owner)
        defer { endTick(previous) }
        let event = QueuedEvent(node: id, handler: handler, payload: head + record, sheetID: owner.sheetID)
        timed(.event, event: event, handles: true) {
            engine.handles(node: id, handler: handler, record: event.payload, handles: boxes)
        }
    }

    private func filesTargetIsMounted(_ node: Node, in owner: WindowHost) -> Bool {
        guard owner.host === self, window(of: node) === owner else { return false }
        if node === root { return true }
        guard let view = node.view else { return false }
        return byView[ObjectIdentifier(view)] === node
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
        serviceTable[8]?.releaseStates(released)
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
        guard !turnQueue.retired, let n = byView[ObjectIdentifier(sender)] else { return }
        let owner = window(of: n)
        fileService?.pickFiles(in: ServiceWindow(owner), opener: sender) { [weak self, weak n, weak owner] paths in
            guard let self, let n, let owner, self.filesTargetIsMounted(n, in: owner) else { return }
            self.deliverFiles(paths, type: "change", at: n)
        }
    }
}

/// A drop target for files around one child (`ui-drop-zone`): a dashed
/// outline, in the accent colour while files are dragged over it. Dropped
/// file URLs become a `drop` event.
@MainActor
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

// MARK: - Media types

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
