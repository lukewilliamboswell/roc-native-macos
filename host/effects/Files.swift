// Files (roc-signals design.md, "Files"): handles, picking, reading,
// digests and saving, performed natively.
//
// A file the user gives the app (picked in an open panel, dropped on a
// drop zone or pasted) reaches Roc as a handle, never as bytes: the host keeps the
// file open, with its size, name and type, under a token, mints a `Box(U64)` holding
// that token in its handle table, and the engine pairs each handle with the
// file record into a `File`. Roc's reference count decides when the app is
// done with a file: Roc frees the box through `roc_dealloc`, the table
// retires the slot, and once the batch has been applied (its commands may
// still name the token) the host drops the entry.
//
// FileService owns the panels and sends blocking reads and writes to a
// dedicated queue. Only FileEntry values and bytes cross that boundary.

import AppKit
import HostCore
import RocABI
import Synchronization
import UniformTypeIdentifiers

// MARK: - Files and handles

/// A file or a place that a person gave the app, as the URL that macOS gave the
/// host for it. In the App Sandbox, that URL also lets the app use the path, and the
/// app must end this when it has finished: macOS gives access to no more files
/// once too many are left. So whatever uses the path keeps this object.
final class GivenFile: Sendable {
    private let url: NSURL
    private let end: @Sendable (NSURL) -> Void
    /// The app has the open file alone and not its path, so the access ends once it is open. A
    /// folder keeps it, because a job opens what is inside later.
    let isBrief: Bool

    static let endAccess: @Sendable (NSURL) -> Void = { $0.stopAccessingSecurityScopedResource() }

    init(_ url: NSURL, isBrief: Bool = false, end: @escaping @Sendable (NSURL) -> Void = GivenFile.endAccess) {
        (self.url, self.isBrief, self.end) = (url, isBrief, end)
    }

    /// A path that came without access from the system, as a spec's files do. Never use it
    /// for the URL of a panel, a drag or an open request: that access would never end.
    convenience init(withoutAccessTo path: String) { self.init(NSURL(fileURLWithPath: path), end: { _ in }) }

    /// Nil for a file that has gone. Can look on the disk, so it runs off the main thread.
    var path: String? { url.isFileURL ? url.path : nil }

    /// Ending the access is a call to the system, and thousands can go in one turn.
    deinit {
        if Thread.isMainThread {
            HandleClosing.files.add { [url, end] _ in end(url) }
        } else {
            end(url)
        }
    }
}

/// Another name for a file of the host, as long as this lives. It is in the folder of this run.
private final class NamedLink: Sendable {
    let path: String
    private let folder: String
    private static let last = Mutex(0)

    /// Nil when the disk refuses it, or the name can't be a file's.
    init?(to file: String, _ name: String) {
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 == 0 }),
              let run = try? RunFolder.current.path() else { return nil }
        let number = Self.last.withLock { last in
            last += 1
            return last
        }
        folder = "\(run)/preview-\(number)"
        path = "\(folder)/\(name)"
        guard mkdir(folder, 0o700) == 0, (try? FileManager.default.linkItem(atPath: file, toPath: path)) != nil else {
            unlinkat(AT_FDCWD, folder, AT_REMOVEDIR)
            return nil
        }
    }

    /// Whether this still names the file at `file`.
    func isFile(at file: String) -> Bool {
        var here = stat(), there = stat()
        return stat(path, &here) == 0 && stat(file, &there) == 0 && here.st_dev == there.st_dev && here.st_ino == there.st_ino
    }

    deinit {
        unlink(path)
        unlinkat(AT_FDCWD, folder, AT_REMOVEDIR)
    }
}

/// A file the app holds, by an open descriptor. Reads follow the file when
/// it is renamed, moved or put in the Trash, and still see the file that was
/// opened after another replaces it. A file changed in place since then
/// is unreadable, so a read never mixes two versions.
///
/// The page, workers and jobs share an entry. The descriptor closes when
/// the last of them lets go, on whichever thread that is.
package final class FileEntry: HostResource, Sendable {
    package let size: UInt64
    package let name: String
    package let mime: String

    package func putMetadata(into bytes: inout [UInt8]) {
        Wire.putU64(&bytes, size)
        Wire.putStr(&bytes, name)
        Wire.putStr(&bytes, mime)
    }
    /// The temporary file behind an entry a job built. It is removed with
    /// the entry.
    private let backing: TempFile?
    /// Where the file was when it was opened, without links.
    private let place: String?
    /// How the app may use the file's path, when a person gave it.
    private let given: GivenFile?
    /// It is stored or shipped by the app, so the person has no such file.
    let isAppsOwn: Bool
    /// The name that `namedPresentPath` gave the file.
    private let link = Mutex<NamedLink?>(nil)
    private let descriptor: Int32
    fileprivate let stamp: Stamp
    private let readBytes: Read

    /// Answers as `pread` does.
    typealias Read = @Sendable (Int32, UnsafeMutableRawPointer?, Int, off_t) -> Int
    static let system: Read = { pread($0, $1, $2, $3) }

    /// What tells one version of a file from another.
    fileprivate struct Stamp: Hashable {
        let device: Int
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = Int(info.st_dev)
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    /// A job or a response made this file, and it goes with its last holder.
    package var isTemporary: Bool { backing != nil }

    /// Whether `path` names this file, under any of its names or by a link.
    package func isFile(at path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && Int(info.st_dev) == stamp.device && info.st_ino == stamp.inode
    }

    package enum Opening {
        case opened(FileEntry)
        /// A folder, a device, or a file that cannot be read.
        case notAFile
        /// The process has no descriptor left.
        case noDescriptor

        var file: FileEntry? {
            if case .opened(let entry) = self { return entry }
            return nil
        }
    }

    /// Open the regular file at `given`. Blocks, so it runs off the main
    /// thread. `read` can wait as long as a volume that is gone.
    static func open(_ file: GivenFile, read: @escaping Read = FileEntry.system) -> Opening {
        file.path.map { open($0, given: file.isBrief ? nil : file, read: read) } ?? .notAFile
    }

    /// The last name in a path. An accent can follow a slash, and to Swift the two are then one
    /// character, so this looks at the bytes.
    static func name(at path: String) -> String {
        path.utf8.split(separator: UInt8(ascii: "/")).last.map { String(decoding: $0, as: UTF8.self) } ?? path
    }

    static func open(_ path: String, given: GivenFile? = nil, read: @escaping Read = FileEntry.system) -> Opening {
        guard let resolved = realpath(path, nil) else { return .notAFile }
        let path = String(cString: resolved)
        free(resolved)
        let name = Self.name(at: path)
        return open(resolved: path, name: name, mime: mime(of: name), backing: nil, given: given, read: read)
    }

    /// Open the app's own copy, under the name the app knows it by.
    static func open(stored path: String, name: String, isAppsOwn: Bool, given: GivenFile? = nil) -> Opening {
        return open(resolved: path, name: name, mime: mime(of: name), backing: nil, given: given, isAppsOwn: isAppsOwn)
    }

    /// Open the finished temporary file of a job or an answer.
    package static func open(_ temp: TempFile, name: String, mime: String) -> FileEntry? { opening(temp, name: name, mime: mime).file }

    /// As `open`, but it says when no descriptor is left.
    package static func opening(_ temp: TempFile, name: String, mime: String) -> Opening {
        open(resolved: temp.path, name: name, mime: mime, backing: temp)
    }

    private static func open(resolved path: String, name: String, mime: String, backing: TempFile?, given: GivenFile? = nil, isAppsOwn: Bool = false,
                             read: @escaping Read = FileEntry.system) -> Opening {
        let descriptor = roc_file_open_read(path)
        guard descriptor >= 0 else {
            let error = __error().pointee
            return error == EMFILE || error == ENFILE ? .noDescriptor : .notAFile
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, isRegular(info) else {
            Darwin.close(descriptor)
            return .notAFile
        }
        return .opened(FileEntry(descriptor, info, place: path, name: name, mime: mime, backing: backing, given: given, isAppsOwn: isAppsOwn, read: read))
    }

    /// Take over the descriptor of what a folder has under `name`. It is closed when that
    /// is no regular file.
    convenience init?(takingOver descriptor: Int32, name: String, given: GivenFile?) {
        var info = stat()
        guard fstat(descriptor, &info) == 0, Self.isRegular(info) else {
            Darwin.close(descriptor)
            return nil
        }
        self.init(descriptor, info, place: Self.path(of: descriptor), name: name, mime: Self.mime(of: name), backing: nil, given: given, isAppsOwn: false, read: Self.system)
    }

    static func mime(of name: String) -> String {
        mimeType(name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? "")
    }

    init(_ descriptor: Int32, _ info: stat, place: String?, name: String, mime: String, backing: TempFile?, given: GivenFile?, isAppsOwn: Bool, read: @escaping Read) {
        self.descriptor = descriptor
        readBytes = read
        stamp = Stamp(info)
        size = UInt64(info.st_size)
        self.place = place
        self.name = name
        self.mime = mime
        self.backing = backing
        self.given = given
        self.isAppsOwn = isAppsOwn
    }

    deinit {
        guard descriptor >= 0 else { return }
        if Thread.isMainThread {
            // To remove a temporary file or a name is a call to the system too.
            HandleClosing.files.add { [descriptor, backing, link = link.withLock { $0.take() }] _ in
                Darwin.close(descriptor)
                _ = (backing, link)
            }
        } else {
            Darwin.close(descriptor)
        }
    }

    /// Whether the file is still the version that was opened.
    package var isUnchanged: Bool {
        var info = stat()
        return fstat(descriptor, &info) == 0 && Stamp(info) == stamp
    }

    /// Read into `buffer` at `offset`, as `pread` does, but go on after a
    /// signal. Every read through an entry is made here and counts in `work`.
    package func read(into buffer: UnsafeMutableRawBufferPointer, at offset: off_t, counting work: RequestWork?) -> Int {
        while true {
            let got = readBytes(descriptor, buffer.baseAddress, buffer.count, offset)
            if got < 0 && __error().pointee == EINTR { continue }
            work?.count(.fileRead)
            if got > 0 { work?.count(.fileReadBytes, by: got) }
            return got
        }
    }

    /// The most that one step of `fill` asks for. A volume that answers this much
    /// between two looks of `FileJobs` is slow, and has not stalled.
    private static let step = 64 << 10

    /// Fill `buffer` from `start`, straight from the file. False when the
    /// file ends before that, cannot be read or is another version by then,
    /// or when `job` must stop.
    package func fill(_ buffer: UnsafeMutableRawBufferPointer, from start: UInt64, for job: FileJob? = nil) -> Bool {
        guard job?.next() != false, isUnchanged else { return false }
        var at = 0
        while at < buffer.count {
            guard job?.next() != false else { return false }
            let part = UnsafeMutableRawBufferPointer(rebasing: buffer[at..<min(at + Self.step, buffer.count)])
            let got = read(into: part, at: off_t(start) + off_t(at), counting: job?.work)
            if got <= 0 { return false }
            at += got
        }
        return isUnchanged
    }

    /// A clone of the whole file as a new file in an open folder, opened for
    /// reading, or nil when it changed or the volume cannot clone it.
    func clone(as name: String, in folder: Int32, mode: mode_t) -> Int32? {
        // A clone of a locked file is locked, so its name could not be moved.
        var info = stat()
        let locks = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
        guard fstat(descriptor, &info) == 0, Stamp(info) == stamp, info.st_flags & locks == 0 else { return nil }
        let clone = roc_file_clone(descriptor, folder, name, mode)
        guard clone >= 0 else { return nil }
        if isUnchanged { return clone }
        Darwin.close(clone)
        unlinkat(folder, name, 0)
        return nil
    }

    /// Make the file last through a power failure, with what it is named as far as the
    /// drive's queue holds that.
    func flush(on disk: any Disk) throws(FileWriter.Failure) { try disk.flush(descriptor, name) }

    /// Give a copy of the whole file its extended attributes, as a clone
    /// has. Answers whether they are there.
    func copyAttributes(to copy: Int32) -> Bool { roc_file_copy_attributes(descriptor, copy) == 0 }

    /// Where the file is now, for a service that opens it by path, or nil
    /// when it was deleted or replaced. Blocks, so it runs off the main thread.
    package func currentPath() -> String? {
        guard isUnchanged else { return nil }
        // The system can remember the path of a file that has gone.
        var info = stat()
        guard let path = isHosts ? place : Self.path(of: descriptor), stat(path, &info) == 0, Stamp(info) == stamp else { return nil }
        return path
    }

    /// Where the file is now, to open it in another app as Finder would. Unlike
    /// `currentPath`, it may have changed, or be a new file in the place of this one.
    /// Nil when there is none. Blocks, so it runs off the main thread.
    ///
    /// The descriptor knows a new name. After another app has saved by swapping in a new
    /// file, it can name one that has gone, and the new one is at the old place.
    func presentPath() -> String? {
        if !isHosts, let path = namedPath() { return path }
        var info = stat()
        guard let place, stat(place, &info) == 0, Self.isRegular(info) else { return nil }
        return place
    }

    /// As `presentPath`, but a path that ends in the file's name. macOS knows a format by the
    /// name, and the host names its own files in its own way. So such a file gets a second name,
    /// once, which stays as long as the app holds the file: another app can have been given it.
    func namedPresentPath() -> String? {
        guard let path = presentPath() else { return nil }
        guard isHosts, Self.name(at: path) != name else { return path }
        return link.withLock { link in
            // The app can have stored a new version at the place since.
            if link?.isFile(at: path) != true { link = NamedLink(to: path, name) }
            return link?.path ?? path
        }
    }

    /// The host made the file and never renames it. Its place is its path, because the
    /// descriptor can answer with a second name.
    private var isHosts: Bool { isTemporary || isAppsOwn }

    /// The path of the file at the descriptor's own name, if one is there.
    private func namedPath() -> String? {
        // The system can remember the path of a file that has gone.
        var info = stat()
        guard let path = Self.path(of: descriptor), stat(path, &info) == 0, Self.isRegular(info) else { return nil }
        return path
    }

    /// What the system says the path of a descriptor is, or nil when it can't say.
    private static func path(of descriptor: Int32) -> String? {
        withUnsafeTemporaryAllocation(byteCount: Int(MAXPATHLEN), alignment: 1) { buffer in
            let path = buffer.baseAddress!.assumingMemoryBound(to: CChar.self)
            return roc_file_path(descriptor, path) == 0 ? String(cString: path) : nil
        }
    }

    // S_IFMT and S_IFREG (POSIX <sys/stat.h>): not a folder or a device.
    private static func isRegular(_ info: stat) -> Bool { info.st_mode & 0o170000 == 0o100000 }
}

/// A part of a file, as a `File` of the app names it.
struct FileRange: Sendable {
    /// The part of one version of one file, whichever handle names it.
    struct Version: Hashable, Sendable {
        fileprivate let stamp: FileEntry.Stamp
        let start: UInt64, length: UInt64
    }

    let entry: FileEntry
    let start: UInt64, length: UInt64

    var version: Version { Version(stamp: entry.stamp, start: start, length: length) }
}

extension HandleTable {
    package func batchFile(_ token: UInt64) -> FileEntry? {
        batchFileResource(token) as? FileEntry
    }
}

/// The files of one selection or one request to open some, opened off the main thread.
struct OpenedFiles: Sendable {
    /// The files there was room for, in order.
    private(set) var entries: [FileEntry] = []
    /// The folders there was room for. `folderRoom` is zero for an element that takes none.
    private(set) var folders: [FolderEntry] = []
    /// How many things the user gave. The app learns how many it did not
    /// get, such as a file that cannot be read.
    private(set) var count = 0
    private(set) var opens = 0

    /// Nil is something that has gone. Holds at most `room`
    /// descriptors at once. None when `job` is cancelled.
    init(_ given: [GivenFile?], room: Int, folderRoom: Int = 0, _ job: FileJob) {
        if !open(given, room: room, folderRoom, job) { clear() }
    }

    /// As above, for the files of a drop. `rest` is how many others it had.
    init(_ dropped: [DroppedFile], rest: Int, room: Int, folderRoom: Int = 0, _ job: FileJob) {
        for file in dropped {
            guard job.next() else {
                clear()
                return
            }
            switch file {
            case .given(let file): add(file, room: room, folderRoom)
            case .received(let file, let name):
                add(FileEntry.open(file, name: name, mime: FileEntry.mime(of: name)), room: room)
            case .gone: add(nil, room: room)
            }
        }
        count += rest
    }

    private mutating func clear() { (entries, folders, count) = ([], [], 0) }

    /// Open what the person gave as a file, or else as a folder. A link counts as what it leads to.
    private mutating func add(_ given: GivenFile, room: Int, _ folderRoom: Int) {
        let opening = FileEntry.open(given)
        // A drop before this one can have opened its folders since the room was counted.
        if case .notAFile = opening, folders.count < folderRoom, FolderEntry.freePlaces > 0, let folder = try? FolderEntry(given) {
            count += 1
            opens += 1
            folders.append(folder)
        } else {
            add(opening.file, room: room)
        }
    }

    private mutating func add(_ entry: FileEntry?, room: Int) {
        count += 1
        guard let entry else { return }
        opens += 1
        if entries.count < room { entries.append(entry) }
    }

    /// As above, for files that the main thread still reads. It reads no more of them than
    /// there is room for, and counts the rest.
    init(_ files: PasteboardFiles, room: Int, folderRoom: Int = 0, _ job: FileJob) {
        while job.next(), let part = files.next(hasRoom: entries.count < room || (folders.count < folderRoom && count < room + folderRoom), for: job) {
            let isOpen = open(part.things, room: room, folderRoom, job)
            count += part.count - part.things.count
            if !isOpen { break }
        }
        files.end()
        if job.isCancelled { clear() }
    }

    /// False when `job` is cancelled.
    private mutating func open(_ given: [GivenFile?], room: Int, _ folderRoom: Int, _ job: FileJob) -> Bool {
        for file in given {
            guard job.next() else { return false }
            if let file { add(file, room: room, folderRoom) } else { add(nil, room: room) }
        }
        return true
    }

    /// False when `job` is cancelled.
    private mutating func open(_ things: [PastedThing], room: Int, _ folderRoom: Int, _ job: FileJob) -> Bool {
        for thing in things {
            guard job.next() else { return false }
            switch thing {
            case .file(let file): add(file, room: room, folderRoom)
            case .picture(let picture): add(picture.open(for: job), room: room)
            case .gone: add(nil, room: room)
            }
        }
        return true
    }

    /// Things that the app may not have.
    init(refusing count: Int) { self.count = count }

    /// Mint a handle for each file and then each folder that fits, beside the record that
    /// says what they are and how many things have none.
    @MainActor
    func mint(in table: HandleTable) -> (record: [UInt8], handles: [UnsafeMutableRawPointer]) {
        var handles: [UnsafeMutableRawPointer] = []
        var record: [UInt8] = []
        for entry in entries {
            guard let handle = table.mint(entry, as: .file) else { break }
            handles.append(handle)
            entry.putMetadata(into: &record)
        }
        for folder in folders {
            guard let handle = table.mint(folder, as: .folder) else { break }
            handles.append(handle)
            Wire.putStr(&record, folder.name)
        }
        var head: [UInt8] = []
        Wire.putU32(&head, UInt32(handles.count)); Wire.putU32(&head, UInt32(count - handles.count))
        return (head + record, handles)
    }
}

// MARK: - Host: events, effects and saves

extension Host {
    // MARK: Files-kind events

    /// Deliver files the user picked, dropped or pasted as a files-kind `type` event
    /// (`change`, `drop` or `paste`) at `target`. The files open on their own serial
    /// queue, so a selection of any size or a slow volume never holds the
    /// main thread, and deliveries keep their order. The page settles its
    /// posted work only after they arrive, and quitting waits for them.
    /// Meanwhile other input has its turns. Closing the window stops the
    /// opening and closes what is open.
    ///
    /// The path of each is found on that queue too: a dragged file can be named by its
    /// identity, and the system then looks its path up on the disk.
    func deliverFiles(_ given: @escaping @Sendable () -> [GivenFile?], type: String, at target: Node) {
        deliverFiles(type: type, at: target) { room, folderRoom in { job in OpenedFiles(job.next() ? given() : [], room: room, folderRoom: folderRoom, job) } }
    }

    /// The same for the files of a pasteboard, with the access that `give` finds for each, and for its pictures if `target` takes them.
    func deliverFiles(from board: any Pasteboard, type: String, at target: Node, _ give: @escaping (NSURL, Int) -> GivenFile) {
        deliverFiles(type: type, at: target) { room, folderRoom in
            let files = PasteboardFiles(board, mostPictures: target.attrs["pictures"] == "take" ? room : 0,
                                        heard: { [weak fileService] in fileService?.askedPasteboard(for: $0) }, give)
            return { job in OpenedFiles(files, room: room, folderRoom: folderRoom, job) }
        }
    }

    /// `prepare` runs now, and what it answers opens the files off the main thread.
    private func deliverFiles(type: String, at target: Node, _ prepare: (_ room: Int, _ folderRoom: Int) -> @Sendable (FileJob) -> OpenedFiles) {
        guard let owner = beginDelivery(to: target) else { return }
        open(for: owner, type: type, at: target, prepare(pageHandles.free(of: .file), folderRoom(at: target)))
    }

    /// How many folders the page can take from what a person gives at `target`: none, unless the
    /// app says that it takes them. A folder counts for no more until a job lists it.
    private func folderRoom(at target: Node) -> Int {
        folderRoom(taking: target.attrs["folders"] == "take")
    }

    private func folderRoom(taking folders: Bool) -> Int {
        folders ? max(0, min(pageHandles.free(of: .folder), FolderEntry.freePlaces)) : 0
    }

    /// Take what a person dropped on a zone. Its pasteboard is read now, while macOS delivers the drop.
    /// The files open once all that are promised have come, and those of the drops before
    /// it on this zone. Other input goes on meanwhile.
    func deliverDrop(from board: any Pasteboard, at target: Node) {
        guard let owner = beginDelivery(to: target), let files = fileService else { return }
        let dropped = DroppedThings.read(board, room: pageHandles.free(of: .file) + folderRoom(at: target)) { files.askedPasteboard(for: $0) }
        files.incoming.append(IncomingDrop(at: target, in: owner, dropped, waits: files.incoming.contains { $0.target === target },
                                           counting: files.inFlight))
        let drop = files.incoming.last!
        drop.whenWhole { [weak self, weak target] in
            if let target { self?.openDrops(at: target) }
        }
        openDrops(at: target)
        guard files.incoming.contains(where: { $0 === drop }) else { return }
        MainActorHop.post(after: Self.dropPatience) { [weak self, weak drop, weak target] in
            guard let self, let drop, let target else { return }
            drop.show()
            showDrops(at: target)
        }
    }

    /// Seconds until the person sees that a drop takes long.
    private static let dropPatience = 0.5

    /// Open the drops at the front of the line of this zone that have all of their files.
    private func openDrops(at target: Node) {
        guard let files = fileService else { return }
        while let place = files.incoming.firstIndex(where: { $0.target === target }), files.incoming[place].isWhole {
            open(files.incoming.remove(at: place), at: target)
        }
        showDrops(at: target)
    }

    private func open(_ drop: IncomingDrop, at target: Node) {
        guard let owner = drop.owner else { return drop.cancel() }
        let dropped = drop.take(), rest = drop.rest
        // An answer that is kept open can hold the last handles.
        closeAnswers()
        let room = pageHandles.free(of: .file), folderRoom = folderRoom(at: target)
        open(for: owner, type: "drop", at: target, as: (drop.job, drop.given)) { job in OpenedFiles(dropped, rest: rest, room: room, folderRoom: folderRoom, job) }
    }

    /// Give the app what has come so far. The rest counts as refused.
    func stopDrops(at target: Node) {
        guard let files = fileService else { return }
        let drops = files.incoming.filter { $0.target === target }
        files.incoming.removeAll { $0.target === target }
        showDrops(at: target)
        for drop in drops { open(drop, at: target) }
    }

    /// Show in the zone whether files are on their way.
    func showDrops(at target: Node) {
        guard let zone = target.view as? DropZoneView else { return }
        let isShown = fileService?.incoming.contains { $0.target === target && $0.isShown } == true
        guard isShown != (zone.progress != nil), let owner = window(of: target) else { return }
        if isShown {
            zone.progress = DropProgress { [weak self, weak target] in
                if let target { self?.stopDrops(at: target) }
            }
            if !zone.isHiddenOrHasHiddenAncestor { announce("Receiving files", in: owner.window) }
        } else if let progress = zone.progress {
            owner.focusWillChange(in: progress)
            zone.progress = nil
        }
        owner.focusLoopChanged()
    }

    /// The window for files that a person gives now, or nil when the target takes none.
    private func beginDelivery(to target: Node) -> WindowHost? {
        // What the person was still typing comes before the files.
        commitDrafts()
        // An open group of answers keeps the handles that its handlers let go, and
        // its commands can take the target away.
        closeAnswers()
        personActs(in: window(of: target))
        guard canTurn(), let owner = window(of: target), filesTargetIsMounted(target, in: owner) else { return nil }
        return owner
    }

    private func open(for owner: WindowHost, type: String, at target: Node, as begun: (FileJob, InFlightClaim)? = nil,
                      _ open: @escaping @Sendable (FileJob) -> OpenedFiles) {
        openGiven(for: owner, as: begun, { job in
            let result = open(job)
            return (result, result.opens)
        }) { [weak self, weak target, weak owner] (opened: OpenedFiles, given) in
            self?.post { [weak self, weak target, weak owner] in
                guard let self, let target, let owner else { return given.end() }
                self.deliver(opened, given, type: type, at: target, in: owner)
            }
        }
    }

    /// Open the files off the main thread, after the files that were given before.
    /// `opened` runs on the main thread, unless the window or the page has gone or
    /// the job was cancelled. Close an open group of answers first, because it
    /// keeps handles that its handlers let go.
    @discardableResult
    func openFiles(_ list: @escaping @Sendable () -> [GivenFile?], for owner: WindowHost?, onStall: (@Sendable () -> Void)? = nil, folders: Bool = false,
                   _ opened: @escaping @MainActor @Sendable (OpenedFiles, InFlightClaim) -> Void) -> FileJob? {
        let room = pageHandles.free(of: .file)
        let folderRoom = folderRoom(taking: folders)
        return openGiven(for: owner, onStall: onStall, { job in
            let result = OpenedFiles(job.next() ? list() : [], room: room, folderRoom: folderRoom, job)
            return (result, result.opens)
        }, opened)
    }

    /// Run `open` for something that a person gave, in the order of `openFiles`. It also
    /// says how many files it opened. `begun` is what a quit already waits for.
    @discardableResult
    func openGiven<Opened: Sendable>(for owner: WindowHost?, onStall: (@Sendable () -> Void)? = nil, as begun: (FileJob, InFlightClaim)? = nil,
                                     _ open: @escaping @Sendable (FileJob) -> (Opened, Int),
                                     _ opened: @escaping @MainActor @Sendable (Opened, InFlightClaim) -> Void) -> FileJob? {
        guard let files = fileService else { return nil }
        pending.begin(.posted)
        let (job, given) = files.beginSelection(for: owner, onStall: onStall, as: begun) { [pending] in pending.end(.posted) }
        files.opening.add(job) { [weak files] job in
            let (result, opens) = open(job)
            MainActorHop.post {
                files?.opened(opens)
                // The next job is counted before this one ends.
                guard let end = files?.takeSelection(job) else { return }
                defer { end() }
                opened(result, given)
            }
        }
        return job
    }

    func deliverFiles(withoutAccessTo paths: [String], type: String, at target: Node) {
        deliverFiles({ paths.map { GivenFile(withoutAccessTo: $0) } }, type: type, at: target)
    }

    /// Mint a handle for each opened file that fits, and send the file
    /// record and the handles as one turn.
    private func deliver(_ files: OpenedFiles, _ given: InFlightClaim, type: String, at target: Node, in owner: WindowHost) {
        var waits = false
        defer { if !waits { given.end() } }
        guard filesTargetIsMounted(target, in: owner) else {
            if files.count > 0 { ignore(type, .elementLeft, in: owner) }
            return
        }
        // A gesture that waits for its row goes first. A quit ends its wait, and
        // goes on waiting for these files.
        if turnQueue.holds(ObjectIdentifier(owner)) {
            waits = true
            return turnQueue.place(QueuedEvent(InputStep { [weak self, weak target, weak owner] in
                guard let self, let target, let owner else {
                    given.end()
                    self?.ignore(type, .elementLeft, in: owner)
                    return
                }
                deliver(files, given, type: type, at: target, in: owner)
            }, in: ObjectIdentifier(owner)))
        }
        switch directTurn() {
        case .run: break
        case .deferred:
            waits = true
            post { [weak self, weak target, weak owner] in
                guard let self, let target, let owner else { return given.end() }
                self.deliver(files, given, type: type, at: target, in: owner)
            }
            return
        default: return
        }
        guard files.count > 0 else { return }  // nothing given: no dispatch
        _ = sendHandles(type, at: target, in: owner) {
            let (record, boxes) = files.mint(in: pageHandles)
            trace("files \(type): \(boxes.count) minted, \(files.count - boxes.count) refused, \(pageHandles.liveCount(of: .file)) live")
            return (record, boxes)
        }
    }

    /// Send a record with handles as one turn, to the nearest listener at or above
    /// `target`. It says whether there was one and `mint` gave something.
    func sendHandles(_ type: String, at target: Node, in owner: WindowHost, _ mint: () -> ([UInt8], [UnsafeMutableRawPointer])?) -> Bool {
        var cursor: Node? = target
        while let node = cursor, window(of: node) === owner, node.listeners[type]?.kind != 2 { cursor = node.parent }
        guard let listener = cursor, window(of: listener) === owner, let handler = listener.listeners[type]?.handler else { return false }
        var route: Node? = listener
        while let r = route, r.id == nil { route = r.parent }
        guard let id = route?.id, let (record, boxes) = mint() else { return false }
        let previous = observeTick(owner)
        defer { endTick(previous) }
        noteEdit(type, at: listener, in: owner)
        let event = QueuedEvent(node: id, handler: handler, payload: record, sheetID: owner.sheetID)
        timed(.event, event: event, handles: true) {
            engine.handles(node: id, handler: handler, record: event.payload, handles: boxes)
        }
        drain()
        return true
    }

    /// Whether the engine still has the node, in this window. Its view does
    /// not count: a tile gives its views back while it is out of sight.
    func filesTargetIsMounted(_ node: Node, in owner: WindowHost) -> Bool {
        guard owner.host === self, window(of: node) === owner else { return false }
        var top = node
        while let parent = top.parent { top = parent }
        return top === root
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

/// A drop target for files around one child (`ui-drop-zone`): a dashed
/// outline, or none, and one in the accent colour while files are dragged over it. Dropped
/// file URLs become a `drop` event.
@MainActor
final class DropZoneView: Surface {
    weak var host: Host?
    private var targeted = false { didSet { if targeted != oldValue { lookChanged() } } }
    private var permittedHover = false
    override class var usualFill: NSColor { .clear }
    override class var usualRadius: Double { 10 }
    override var usualBorder: Stroke { .dashed(.separatorColor, 1.5) }
    override var shownFill: NSColor { targeted ? NSColor.controlAccentColor.withAlphaComponent(0.08) : fill }
    override var shownBorder: Stroke { targeted ? .solid(.controlAccentColor, 2) : border }

    override init() {
        super.init()
        registerForDraggedTypes([.fileURL] + IncomingPromise.types)
        border = usualBorder
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func applyLabel(_ label: String?) {
        setAccessibilityLabel(label)
        if label != nil {
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
        } else if !(menu is LocalMenu) {
            setAccessibilityElement(false)
            setAccessibilityRole(nil)
        }
    }

    /// Over what the app has in the zone, so that its layout stays as it is.
    var progress: DropProgress? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let progress else { return }
            addSubview(progress)
            progress.place(in: bounds)
        }
    }

    override func hold(_ view: NSView?) {
        super.hold(view)
        // What was added last is on top.
        if let progress, subviews.last !== progress { addSubview(progress) }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        progress?.place(in: bounds)
    }

    /// Cached pre-drop validation for the active drag sequence and node attributes.
    private var lastDrag: (sequence: Int, acceptsFolders: Bool, filters: String, allowed: Bool)?
    private static let promisedContentType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
    private static let folderTypes: [UTTypeReference] = ["public.folder", "public.directory"].compactMap { UTTypeReference($0) }

    /// A short slip of a press in here, on a row that can be dragged out, is not a drop.
    private func contains(sourceOf info: NSDraggingInfo) -> Bool { (info.draggingSource as? NSView)?.isDescendant(of: self) == true }

    private func accepts(_ info: NSDraggingInfo) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, info.draggingSourceOperationMask.contains(.copy), !contains(sourceOf: info),
              let attrs = host?.byView[ObjectIdentifier(self)]?.attrs else { return false }
        let board = info.draggingPasteboard
        let hasPromises = board.hasPromises
        guard board.hasFiles || hasPromises else { return false }
        let acceptsFolders = attrs["folders"] == "take"
        let filters = attrs["filters"] ?? ""
        let sequence = info.draggingSequenceNumber
        if let lastDrag, lastDrag.sequence == sequence, lastDrag.acceptsFolders == acceptsFolders, lastDrag.filters == filters {
            return lastDrag.allowed
        }
        let allowed = Self.canAccept(board, acceptsFolders: acceptsFolders, filters: filters)
        lastDrag = (sequence, acceptsFolders, filters, allowed)
        return allowed
    }

    private static func canAccept(_ board: NSPasteboard, acceptsFolders: Bool, filters: String) -> Bool {
        let types = filters.isEmpty ? [] : FileChoice(filters: filters).types
        guard !types.isEmpty else { return true }
        guard let items = board.pasteboardItems, !items.isEmpty else { return true }
        for item in items {
            if item.types.contains(.fileURL) {
                guard let url = item.fileURL else { continue }
                if isDirectory(url) {
                    if acceptsFolders { return true }
                    continue
                }
                if types.isEmpty { return true }
                let ext = url.pathExtension ?? ""
                if let type = UTTypeReference(filenameExtension: ext),
                   types.contains(where: { type.conforms(to: $0 as UTType) }) {
                    return true
                }
                continue
            }
            if item.types.contains(where: IncomingPromise.types.contains) {
                if let uti = item.string(forType: promisedContentType) ?? item.propertyList(forType: promisedContentType) as? String,
                   let type = UTTypeReference(uti) {
                    if folderTypes.contains(where: { type.conforms(to: $0 as UTType) }) {
                        if acceptsFolders { return true }
                        continue
                    }
                    if types.isEmpty || types.contains(where: { type.conforms(to: $0 as UTType) }) {
                        return true
                    }
                    continue
                }
                // A promise without a declared UTI cannot be checked before drop.
                return true
            }
        }
        return false
    }

    private static func isDirectory(_ url: NSURL) -> Bool {
        if url.hasDirectoryPath { return true }
        guard let path = url.path else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        permittedHover = false
        lastDrag = nil
        return draggingUpdated(info)
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard accepts(info) else {
            permittedHover = false
            targeted = false
            return []
        }
        if !permittedHover {
            permittedHover = true
            targeted = true
            if info.draggingPasteboard.hasPromises { DropFolders.current.prepare() }
        }
        return .copy
    }

    override func draggingExited(_ info: NSDraggingInfo?) {
        permittedHover = false
        targeted = false
        lastDrag = nil
    }

    override func viewDidHide() {
        super.viewDidHide()
        draggingExited(nil)
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let allowed = accepts(info)
        permittedHover = false
        targeted = false
        lastDrag = nil
        guard allowed else { return false }
        let board = info.draggingPasteboard
        // To read an address is to get access to the file, so a zone that has gone reads none.
        guard let host, let n = host.byView[ObjectIdentifier(self)], board.hasPromises || board.hasFileAddress else { return false }
        host.deliverDrop(from: board, at: n)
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
