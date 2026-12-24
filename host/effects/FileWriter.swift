import Foundation
import HostCore
import RocABI
import Synchronization

// MARK: - The disk

/// What the host does to a disk to store or save a file. A spec or a test
/// gives a disk that fails, or that notes the order.
protocol Disk: Sendable {
    func write(_ bytes: UnsafeRawBufferPointer, to file: Int32) throws(FileWriter.Failure)
    /// Make what was written to a file, or a rename or a removal in a folder,
    /// last through a power failure. `name` is the file's, or `.` for a folder.
    func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure)
    func rename(_ part: String, in parts: Int32, to name: String, in folder: Int32) throws(FileWriter.Failure)
    func remove(_ name: String, in folder: Int32) throws(FileWriter.Failure)
    func makeFolder(_ path: String) throws(FileWriter.Failure)
}

/// What a disk does unless a test or a spec says otherwise.
extension Disk {
    func write(_ bytes: UnsafeRawBufferPointer, to file: Int32) throws(FileWriter.Failure) {
        var left = bytes
        while !left.isEmpty {
            let wrote = Darwin.write(file, left.baseAddress, left.count)
            if wrote >= 0 { left = UnsafeRawBufferPointer(rebasing: left[wrote...]) }
            else if __error().pointee != EINTR { throw .system(__error().pointee) }
        }
    }

    func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) {
        guard roc_file_flush(descriptor) == 0 else { throw .system(__error().pointee) }
    }

    func rename(_ part: String, in parts: Int32, to name: String, in folder: Int32) throws(FileWriter.Failure) {
        guard renameat(parts, part, folder, name) == 0 else { throw .system(__error().pointee) }
    }

    func remove(_ name: String, in folder: Int32) throws(FileWriter.Failure) {
        guard unlinkat(folder, name, 0) == 0 else { throw .system(__error().pointee) }
    }

    func makeFolder(_ path: String) throws(FileWriter.Failure) {
        guard mkdir(path, 0o700) == 0 else { throw .system(__error().pointee) }
    }
}

struct SystemDisk: Disk {}

// MARK: - Writing a file whole

/// Writes a range of a held file into an open folder, so that its name there
/// has the old file or the new one, whole, whatever happens. Everything here
/// blocks, so it runs on a host queue.
enum FileWriter {
    enum Failure: Error {
        /// The source changed since the app received it, or cannot be read.
        case unreadable
        case cancelled
        /// An `errno`. Each caller turns it into its own answer.
        case system(Int32)

        /// Why a save answers that it did not happen, after tag 13.
        var saveStatus: UInt8 {
            switch self {
            case .unreadable: 1
            case .system(ENOSPC), .system(EDQUOT): 5
            case .system(EMFILE), .system(ENFILE): 7
            case .system(EACCES), .system(EPERM), .system(EROFS): 9
            case .system, .cancelled: 3
            }
        }

        /// The `errno` that Foundation gives below its own error.
        static func from(_ error: any Error) -> Failure {
            var next: (any Error)? = error
            while let error = next.map({ $0 as NSError }) {
                if error.domain == NSPOSIXErrorDomain { return .system(Int32(error.code)) }
                next = error.underlyingErrors.first
            }
            return .system(EIO)
        }
    }

    /// Save the range where the user chose, and open the saved file. The
    /// system gives a folder on the same volume for the file being written,
    /// and clears it after a crash, so the user's folder never shows a part
    /// of a file. The saved file is opened under its first name, so a save
    /// that the app could not hold leaves the old file. When only the last
    /// flush fails, the new file is in place and the save fails.
    static func save(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to chosen: String, _ job: FileJob,
                     on disk: any Disk = SystemDisk()) throws(Failure) -> FileEntry {
        // Saving over a link replaces the file that it names.
        var path = chosen
        if let resolved = realpath(chosen, nil) {
            path = String(cString: resolved)
            free(resolved)
        }
        guard let slash = path.lastIndex(of: "/") else { throw .system(ENOENT) }
        let name = String(path[path.index(after: slash)...])
        let folder = roc_folder_open(slash == path.startIndex ? "/" : String(path[..<slash]))
        guard folder >= 0 else { throw .system(__error().pointee) }
        defer { close(folder) }

        var info = stat()
        let mode: mode_t = stat(path, &info) == 0 ? info.st_mode & 0o777 : 0o644
        let parts: String
        do {
            let place = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                    appropriateFor: URL(fileURLWithPath: path), create: true) as NSURL
            guard let found = place.path else { throw Failure.system(EIO) }
            parts = found
        } catch { throw Failure.from(error) }
        defer { _ = try? FileManager.default.removeItem(atPath: parts) }
        let held = roc_folder_open(parts)
        guard held >= 0 else { throw .system(__error().pointee) }
        defer { close(held) }

        try write(name, in: held, mode: mode, entry, start, len, job, on: disk)
        let saved: FileEntry
        switch FileEntry.open(stored: parts + "/" + name, name: name, isKept: false) {
        case .opened(let entry):
            saved = entry
            job.work?.count(.fileOpen)
        case .noDescriptor: throw .system(EMFILE)
        case .notAFile: throw .system(EIO)
        }
        try disk.rename(name, in: held, to: name, in: folder)
        try disk.flush(folder, ".")
        return saved
    }

    /// Write the range as the new file `name` and flush it to the disk. A
    /// failure removes it. A whole file is cloned where the volume can, so
    /// its size costs nothing. Either way it keeps its extended attributes,
    /// such as a download's quarantine mark. A range is new content and has
    /// none.
    static func write(_ name: String, in folder: Int32, mode: mode_t, _ entry: FileEntry, _ start: UInt64, _ len: UInt64,
                      _ job: FileJob, on disk: any Disk = SystemDisk()) throws(Failure) {
        guard job.next() else { throw .cancelled }
        let whole = start == 0 && len == entry.size
        let out: Int32, clone = whole ? entry.clone(as: name, in: folder, mode: mode) : nil
        if let clone {
            out = clone
        } else {
            out = roc_file_create(folder, name, mode)
            guard out >= 0 else { throw .system(__error().pointee) }
        }
        job.work?.count(.fileOpen)
        defer { close(out) }
        do throws(Failure) {
            if clone == nil {
                try copy(entry, start, len, to: out, job, on: disk)
                if whole, !entry.copyAttributes(to: out) { throw .system(__error().pointee) }
            }
            guard job.next() else { throw .cancelled }
            try disk.flush(out, name)
        } catch {
            unlinkat(folder, name, 0)
            throw error
        }
    }

    private static func copy(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, to out: Int32, _ job: FileJob, on disk: any Disk) throws(Failure) {
        var failure: Failure?
        let progress = FileService.chunks(entry, start, len, job, counting: job.work) { bytes in
            guard failure == nil else { return }
            do throws(Failure) { try disk.write(bytes, to: out) } catch { failure = error }
        }
        if let failure { throw failure }
        switch progress {
        case .done: return
        case .cancelled: throw .cancelled
        case .unreadable: throw .unreadable
        }
    }
}
