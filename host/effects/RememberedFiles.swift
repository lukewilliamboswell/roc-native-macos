import Foundation
import HostCore
import HostObserve
import RocABI

/// The files of a person that the app can open again in a later launch, one for each key.
///
/// A record is a small file in a store of its own, so it is replaced whole, the operations on a key
/// have an order, and quitting waits for them. Nothing reads a record until the app asks for its
/// file, and only `forget` removes one: a disk that isn't there today can be back tomorrow.
///
/// A record names a place on the person's disk. So its bytes and that place are never in an
/// answer, a message or a capture.
final class RememberedFiles: Sendable {
    typealias Failure = StoredFiles.Failure
    typealias Then = @Sendable (StoredFiles.Answer, EffectJob.Result?) -> Void

    static let current = RememberedFiles(StoredFiles(at: directory(for: Settings.current.storage)), isSandboxed: Sandbox.isActive)

    let records: StoredFiles
    /// Whether a bookmark also has to give the app access to the file.
    private let isSandboxed: Bool

    init(_ records: StoredFiles, isSandboxed: Bool) { (self.records, self.isSandboxed) = (records, isSandboxed) }

    /// `~/Library/Application Support/<app>/Bookmarks`. A spec run has a fresh temporary directory.
    static func directory(for storage: Settings.Storage) -> (path: String, temporary: Bool) {
        storage.folder.map { ($0 + "/Bookmarks", false) } ?? (TemporaryPath.of("bookmarks"), true)
    }

    /// Where the file is now, and what finds it after it has moved.
    struct Record {
        let path: String
        let bookmark: Data

        private static let version: UInt8 = 1

        init(path: String, bookmark: Data) { (self.path, self.bookmark) = (path, bookmark) }

        /// Nil for a record that is damaged, or that a later version of the host made.
        init?(_ bytes: [UInt8]) {
            guard bytes.count >= 5, bytes[0] == Self.version else { return nil }
            let length = bytes[1..<5].reversed().reduce(0) { $0 << 8 | Int($1) }
            guard bytes.count > 5 + length, let path = String(bytes: bytes[5..<5 + length], encoding: .utf8) else { return nil }
            self.init(path: path, bookmark: bytes.withUnsafeBytes { NSData(bytes: $0.baseAddress! + 5 + length, length: bytes.count - 5 - length) as Data })
        }

        var bytes: [UInt8] {
            var bytes = [Self.version]
            Wire.putStr(&bytes, path)
            return bytes + bookmark
        }

        /// The disk that the file was on, when nothing is where macOS had put it.
        var missingDisk: String? {
            let parts = path.split(separator: "/", maxSplits: 2)
            guard parts.count == 3, path.hasPrefix("/Volumes/") else { return nil }
            var info = stat()
            return fstatat(AT_FDCWD, "/Volumes/\(parts[1])", &info, AT_SYMLINK_NOFOLLOW) != 0 && __error().pointee == ENOENT ? String(parts[1]) : nil
        }
    }

    // MARK: Operations (any thread)

    /// Remember where a file is. It takes its turn among the operations on the key from now on.
    func remember(_ key: String, _ entry: FileEntry, claimed: InFlightClaim? = nil, observing observation: EffectObservation? = nil,
                  counting work: RequestWork? = nil, then: @escaping Then) {
        let make: @Sendable (FileJob) throws(Failure) -> [UInt8] = { [isSandboxed] _ throws(Failure) in
            guard !entry.isTemporary, !entry.isAppsOwn else { throw .notSaved }
            guard let path = entry.presentPath(), !Self.isInTrash(path) else { throw .fileGone }
            return try Self.record(NSURL(fileURLWithPath: path), path, isSandboxed: isSandboxed).bytes
        }
        records.submit(.write(make), key, claimed: claimed, observing: observation, counting: work, then: then)
    }

    /// Open the file remembered under a key, once the older operations on the key are over.
    /// `job` stops it before it starts to look for the file.
    func open(_ key: String, _ job: FileJob, on jobs: FileJobs = FileService.reading, observing observation: EffectObservation? = nil, then: @escaping Then) {
        records.submit(.read, key, counting: job.work) { [self] answer, _ in
            guard case .file(let entry) = answer else {
                return then(answer, observation?.begin()?.finish(.failed))
            }
            jobs.add(job) { [self] job in
                let timing = observation?.begin()
                let answer: StoredFiles.Answer
                do throws(Failure) { answer = .file(try find(key, entry, job)) } catch { answer = .failed(error) }
                then(answer, timing?.finish(answer.status == 0 ? .ok : .failed))
            }
        }
    }

    func forget(_ key: String, claimed: InFlightClaim? = nil, observing observation: EffectObservation? = nil, counting work: RequestWork? = nil,
                then: @escaping Then) {
        records.submit(.remove, key, claimed: claimed, observing: observation, counting: work, then: then)
    }

    // MARK: The work, on the caller's thread

    /// macOS makes the bookmark from the file at the path, so the app must still have access to it.
    private static func record(_ url: NSURL, _ path: String, isSandboxed: Bool) throws(Failure) -> Record {
        do {
            return Record(path: path, bookmark: try url.bookmarkData(options: isSandboxed ? .withSecurityScope : [], includingResourceValuesForKeys: nil, relativeTo: nil))
        } catch { throw failure(error, at: path) }
    }

    /// The person deleted a file that is there. Its record stays with its old place, where a new
    /// file is found.
    private static func isInTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// Look for the file without mounting a disk or asking the person for one.
    private func find(_ key: String, _ entry: FileEntry, _ job: FileJob) throws(Failure) -> FileEntry {
        guard job.next(), let bytes = StoredFiles.bytes(of: entry, for: job), let record = Record(bytes) else { throw .unavailable }
        var isStale = ObjCBool(false)
        let url: NSURL
        do {
            url = try NSURL(resolvingBookmarkData: record.bookmark, options: isSandboxed ? [.withSecurityScope, .withoutUI, .withoutMounting] : [.withoutUI, .withoutMounting],
                            relativeTo: nil, bookmarkDataIsStale: &isStale)
        } catch { throw record.missingDisk.map(Failure.noDisk) ?? Self.failure(error, at: record.path) }
        // Before anything else uses the place.
        let hasAccess = isSandboxed && url.startAccessingSecurityScopedResource()
        let given = GivenFile(url) { if hasAccess { GivenFile.endAccess($0) } }
        // The access ends once nothing below needs it.
        defer { withExtendedLifetime(given) {} }
        guard let path = given.path, !Self.isInTrash(path) else { throw .fileGone }
        switch FileEntry.open(given) {
        case .opened(let file):
            job.work?.count(.fileOpen)
            if isStale.boolValue || path != record.path, let new = try? Self.record(url, path, isSandboxed: isSandboxed) {
                records.submit(.renew(bytes, new.bytes), key) { _, _ in }
            }
            return file
        case .noDescriptor: throw .tooManyHandles
        case .notAFile:
            if let disk = record.missingDisk { throw .noDisk(disk) }
            throw Self.reason(at: path)
        }
    }

    /// Why macOS found no file. It says the same of a file that was deleted and of one in a folder
    /// that the app may not open, so the place itself tells.
    private static func failure(_ error: any Error, at path: String) -> Failure {
        if case .system(let code) = FileWriter.Failure.from(error), code == EMFILE || code == ENFILE { return .tooManyHandles }
        return reason(at: path)
    }

    /// Why no file can be read at a place. A folder there, for example, is not the file.
    private static func reason(at path: String) -> Failure {
        var info = stat()
        guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return reason(__error().pointee) }
        guard info.st_mode & 0o170000 == 0o100000 else { return .fileGone }
        let descriptor = roc_file_open_read(path)
        guard descriptor < 0 else {
            close(descriptor)
            return .unavailable
        }
        return reason(__error().pointee)
    }

    private static func reason(_ code: Int32) -> Failure {
        switch code {
        case ENOENT, ENOTDIR: .fileGone
        case EPERM, EACCES: .notPermitted
        case EMFILE, ENFILE: .tooManyHandles
        default: .unavailable
        }
    }
}
