import Foundation
import HostCore
import RocABI
import Synchronization

/// Why a folder can't be listed, or a path in it can't be opened.
package enum FolderProblem: Error {
    case invalidPath, notFound, isLink, notAFile, notAFolder, notPermitted, tooManyHandles, unavailable
    /// The listing has given this piece before.
    case alreadyRead
    /// The volume can't list a folder in the way that the host does.
    case notListable

    /// The status byte that `platform/FolderInternal.roc` reads (docs/wire-numbers.adoc).
    package var status: UInt8 {
        switch self {
        case .invalidPath: 180
        case .notFound: 181
        case .isLink: 182
        case .notAFile: 183
        case .notAFolder: 184
        case .notPermitted: 185
        case .tooManyHandles: 186
        case .unavailable: 187
        case .alreadyRead: 188
        case .notListable: 189
        }
    }

    init(_ error: Int32) {
        self = switch error {
        case ENOENT: .notFound
        case ELOOP: .isLink
        case ENOTDIR: .notAFolder
        case EACCES, EPERM: .notPermitted
        case EMFILE, ENFILE: .tooManyHandles
        // No file can have such a name.
        case ENAMETOOLONG, EILSEQ: .invalidPath
        default: .unavailable
        }
    }
}

/// A path in a folder that stays inside it. It is checked here, where it arrives, and on its
/// bytes as the disk sees them: Swift takes a slash and an accent after it for one character.
package struct FolderPath: Sendable {
    fileprivate let parts: [String]

    package init(_ bytes: [UInt8]) throws(FolderProblem) {
        guard bytes.count <= 4096, !bytes.contains(0) else { throw .invalidPath }
        let parts = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        let dot = UInt8(ascii: ".")
        guard parts.allSatisfy({ !$0.isEmpty && !$0.elementsEqual([dot]) && !$0.elementsEqual([dot, dot]) }) else { throw .invalidPath }
        self.parts = parts.map { String(decoding: $0, as: UTF8.self) }
    }
}

/// An open folder's descriptor, one of the places that all folders and listings of
/// the app share.
private final class FolderDescriptor: Sendable {
    static let limit = 256
    private static let open = Atomic(0)
    static var count: Int { open.load(ordering: .relaxed) }

    let number: Int32

    /// `body` opens the folder as `openat` does.
    init(_ body: () -> Int32) throws(FolderProblem) {
        guard Self.open.add(1, ordering: .relaxed).newValue <= Self.limit else {
            Self.open.subtract(1, ordering: .relaxed)
            throw .tooManyHandles
        }
        do throws(FolderProblem) {
            number = try opened(body)
        } catch {
            Self.open.subtract(1, ordering: .relaxed)
            throw error
        }
    }

    /// On a network volume, closing can wait for the server.
    deinit {
        let close = { @Sendable [number] in
            _ = Darwin.close(number)
            Self.open.subtract(1, ordering: .relaxed)
        }
        if Thread.isMainThread { HandleClosing.files.add { _ in close() } } else { close() }
    }
}

private func opened(isFile: Bool = false, _ body: () -> Int32) throws(FolderProblem) -> Int32 {
    while true {
        let descriptor = body()
        if descriptor >= 0 { return descriptor }
        let error = __error().pointee
        // A socket or a device can't be opened as a file.
        if isFile, error == ENXIO || error == EOPNOTSUPP { throw .notAFile }
        if error != EINTR { throw FolderProblem(error) }
    }
}

/// A folder that a person gave the app, or one inside it, by an open descriptor. It
/// follows the folder when that is renamed or moved. The page and the jobs share it.
package final class FolderEntry: HostResource, Sendable {
    package let name: String
    private let descriptor: FolderDescriptor
    /// What is opened inside holds this too, so the access ends with the last of them.
    private let given: GivenFile?

    /// Lists folders and opens what is in them, for every job. One that has stopped
    /// answering takes no place from the reads of files.
    package static let jobs = FileJobs(
        on: DispatchQueue(label: "roc-native-macos.folders", qos: .userInitiated, attributes: .concurrent), places: 4)

    private init(_ descriptor: FolderDescriptor, name: String, given: GivenFile?) {
        (self.descriptor, self.name, self.given) = (descriptor, name, given)
    }

    /// Open the folder that a person gave, or the one that a link leads to. Blocks, so it runs
    /// off the main thread.
    convenience init(_ folder: GivenFile) throws(FolderProblem) {
        guard let given = folder.path else { throw .notFound }
        guard let resolved = realpath(given, nil) else { throw FolderProblem(__error().pointee) }
        let path = String(cString: resolved)
        free(resolved)
        self.init(try FolderDescriptor { roc_folder_open(path) }, name: FileEntry.name(at: path), given: folder)
    }

    /// Go to what `path` names, one part after another from the open folder, and follow
    /// no link. So nobody who swaps a part meanwhile can lead the app outside.
    private func open<Opened>(_ path: FolderPath, for job: FileJob, _ last: (Int32, String) throws(FolderProblem) -> Opened) throws(FolderProblem) -> Opened {
        var parts = path.parts
        let name = parts.removeLast()
        var between: Int32?
        defer { if let between { Darwin.close(between) } }
        for part in parts {
            guard job.next() else { throw .unavailable }
            let folder = between ?? descriptor.number
            let next = try opened { roc_folder_open_in(folder, part) }
            job.work?.count(.fileOpen)
            if let between { Darwin.close(between) }
            between = next
        }
        guard job.next() else { throw .unavailable }
        job.work?.count(.fileOpen)
        return try last(between ?? descriptor.number, name)
    }

    package func file(at path: FolderPath, for job: FileJob) throws(FolderProblem) -> FileEntry {
        try open(path, for: job) { (folder, name) throws(FolderProblem) in
            let descriptor = try opened(isFile: true) { roc_file_open_in(folder, name) }
            guard let entry = FileEntry(takingOver: descriptor, name: name, given: given) else { throw .notAFile }
            return entry
        }
    }

    package func folder(at path: FolderPath, for job: FileJob) throws(FolderProblem) -> FolderEntry {
        try open(path, for: job) { (folder, name) throws(FolderProblem) in
            FolderEntry(try FolderDescriptor { roc_folder_open_in(folder, name) }, name: name, given: given)
        }
    }

    /// How many more a person can give in one drop or paste. The rest of the places stays for the
    /// listings, and for what a job opens inside.
    static var freePlaces: Int { max(0, mostGiven - FolderDescriptor.count) }
    static let mostGiven = 192

    /// The folders and listings that are open, for a test.
    static var openCount: Int { FolderDescriptor.count }

    /// Start a listing, which has a descriptor and so a position of its own.
    package func listing(withHidden: Bool) throws(FolderProblem) -> FolderListing {
        FolderListing(try FolderDescriptor { roc_folder_open_in(descriptor.number, ".") }, given: given, withHidden: withHidden)
    }
}

/// One listing of a folder, in the order of the disk and one piece at a time. It stays
/// in the job that reads it.
package final class FolderListing: ExclusiveResource, Sendable {
    private let descriptor: FolderDescriptor
    private let given: GivenFile?
    private let withHidden: Bool
    private struct State {
        /// The number of the piece that comes next.
        var next: UInt64 = 0
        var job: FileJob?
    }
    private let state = Mutex(State())

    /// The smallest entry has 44 bytes, so a piece has at most 256 entries. What Roc gets
    /// is smaller than this, and so fits in one update of a stream.
    private static let pieceBytes = 256 * 44

    fileprivate init(_ descriptor: FolderDescriptor, given: GivenFile?, withHidden: Bool) {
        (self.descriptor, self.given, self.withHidden) = (descriptor, given, withHidden)
    }

    /// The call in progress has the listing too, so the descriptor closes after it.
    package func close() {
        if let job = state.withLock({ $0.job }) { _ = FolderEntry.jobs.cancel(job) }
    }

    /// The piece with this number as `unreadable:u32 hidden:u32 count:u32` and the entries,
    /// or nil after the last one. An entry is `name:str kind:u8 is_hidden:u8`, and after kind
    /// 0, a file, `size:u64`. 1 is a folder, 2 a link and 3 anything else. Blocks.
    package func piece(_ number: UInt64, for job: FileJob) throws(FolderProblem) -> [UInt8]? {
        let isNext = state.withLock { state in
            guard number == state.next else { return false }
            (state.next, state.job) = (number + 1, job)
            return true
        }
        guard isNext else { throw .alreadyRead }
        guard job.next() else { throw .unavailable }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.pieceBytes, alignment: 8)
        defer { buffer.deallocate() }
        var count: Int32
        repeat { count = roc_folder_read(descriptor.number, buffer.baseAddress, buffer.count) } while count < 0 && __error().pointee == EINTR
        guard count >= 0 else {
            let error = __error().pointee
            throw error == ENOTSUP || error == EINVAL ? .notListable : FolderProblem(error)
        }
        guard count > 0 else {
            // A folder that has gone lists as empty.
            if try hasGone() { throw .notFound }
            return nil
        }
        job.work?.count(.entryScan, by: Int(count))
        return Self.encode(Int(count), from: UnsafeRawBufferPointer(buffer), withHidden: withHidden)
    }

    /// The system remembers the path of a folder that has gone, and counts its links as before.
    private func hasGone() throws(FolderProblem) -> Bool {
        var held = stat(), found = stat()
        guard fstat(descriptor.number, &held) == 0 else { throw FolderProblem(__error().pointee) }
        var before = ""
        while let path = path() {
            if stat(path, &found) == 0 {
                if found.st_dev == held.st_dev, found.st_ino == held.st_ino { return false }
            } else if __error().pointee != ENOENT, __error().pointee != ENOTDIR {
                return false
            }
            // Somebody can have moved it between the two calls.
            if path == before { return true }
            before = path
        }
        return false
    }

    private func path() -> String? {
        let bytes = UnsafeMutablePointer<CChar>.allocate(capacity: Int(MAXPATHLEN))
        defer { bytes.deallocate() }
        return roc_file_path(descriptor.number, bytes) == 0 ? String(cString: bytes) : nil
    }

    /// Read what `getattrlistbulk` answers (its man page): for each entry its length, which
    /// attributes it has and these in order, on boundaries of four bytes. A volume can say
    /// what makes no sense, and then the entry counts as unreadable.
    static func encode(_ count: Int, from bytes: UnsafeRawBufferPointer, withHidden: Bool) -> [UInt8] {
        var entries: [UInt8] = [], unreadable = 0, hidden = 0, listed = 0
        entries.reserveCapacity(bytes.count)
        let headerSize = MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size
        var start = 0
        for _ in 0..<count {
            guard bytes.count - start >= headerSize else {
                unreadable += 1
                break
            }
            let length = Int(bytes.loadUnaligned(fromByteOffset: start, as: UInt32.self))
            guard length >= headerSize, bytes.count - start >= length else {
                unreadable += 1
                break
            }
            let entryStart = start
            let entryEnd = entryStart + length
            start = entryEnd
            var at = entryStart
            func take<Value: BitwiseCopyable>(_: Value.Type) -> Value? {
                guard entryEnd - at >= MemoryLayout<Value>.size else { return nil }
                defer { at += MemoryLayout<Value>.size }
                return bytes.loadUnaligned(fromByteOffset: at, as: Value.self)
            }
            guard take(UInt32.self) != nil, let has = take(attribute_set_t.self) else {
                unreadable += 1
                continue
            }
            func hasCommon(_ attribute: UInt32) -> Bool { has.commonattr & attribute != 0 }
            let error: UInt32? = hasCommon(UInt32(ATTR_CMN_ERROR)) ? take(UInt32.self) : 0
            var name: String?
            var nameOK = true
            if hasCommon(UInt32(ATTR_CMN_NAME)) {
                let place = at
                guard let reference = take(attrreference_t.self) else {
                    unreadable += 1
                    continue
                }
                // Its length counts the zero at the end.
                let offset = Int(reference.attr_dataoffset), refLength = Int(reference.attr_length)
                if offset >= 0, refLength > 0, entryEnd - place >= offset {
                    let first = place + offset
                    if first >= at, entryEnd - first >= refLength {
                        name = String(validating: bytes[first..<(first + refLength - 1)], as: UTF8.self)
                    } else {
                        nameOK = false
                    }
                } else {
                    nameOK = false
                }
            }
            let type: UInt32?? = hasCommon(UInt32(ATTR_CMN_OBJTYPE)) ? take(UInt32.self).map(Optional.some) : Optional.some(nil)
            let flags: UInt32? = hasCommon(UInt32(ATTR_CMN_FLAGS)) ? take(UInt32.self) : 0
            let size: Int64?? = has.fileattr & UInt32(ATTR_FILE_DATALENGTH) != 0 ? take(Int64.self).map(Optional.some) : Optional.some(nil)
            guard let error, nameOK, let type, let flags, let size else {
                unreadable += 1
                continue
            }

            let isFile = type == VREG.rawValue
            guard error == 0, let name, let type, !isFile || (size ?? -1) >= 0 else {
                unreadable += 1
                continue
            }
            let isHidden = name.utf8.first == UInt8(ascii: ".") || flags & UInt32(UF_HIDDEN) != 0
            if isHidden, !withHidden {
                hidden += 1
                continue
            }
            listed += 1
            Wire.putStr(&entries, name)
            entries.append(isFile ? 0 : type == VDIR.rawValue ? 1 : type == VLNK.rawValue ? 2 : 3)
            entries.append(isHidden ? 1 : 0)
            if isFile, let size { Wire.putU64(&entries, UInt64(size)) }
        }
        var head: [UInt8] = []
        for number in [unreadable, hidden, listed] { Wire.putU32(&head, UInt32(number)) }
        return head + entries
    }
}
