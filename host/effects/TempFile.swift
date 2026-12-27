import Foundation
import HostCore
import Synchronization

/// A file that a job's builder wrote, that an HTTP request brought or sends, or that another app sent, in the folder of this run. Every
/// `FileEntry` naming it holds this, in whichever instance's table or
/// request it is; the file is removed when the last one goes, and every
/// one left is removed at quit.
package final class TempFile: Sendable {
    package let path: String

    private struct Registry {
        var serial = 0
        var live: Set<String> = []
    }

    private static let registry = Mutex(Registry())

    /// A new, empty temporary file and a stream writing it.
    package static func create() throws(RunFolder.Failure) -> (TempFile, UnsafeMutableRawPointer) {
        let path = try unused()
        // "x": exclusive creation (ISO C 7.21.5.3), so another file is never
        // overwritten.
        guard let stream = fopen(path, "wbx") else { throw RunFolder.Failure(path) }
        _ = registry.withLock { $0.live.insert(path) }
        return (TempFile(path), UnsafeMutableRawPointer(stream))
    }

    /// A path in the folder of this run that no other file has had.
    private static func unused() throws(RunFolder.Failure) -> String {
        let n = registry.withLock { state in
            state.serial += 1
            return state.serial
        }
        return try RunFolder.current.path() + "/\(n)"
    }

    package enum Frozen: Sendable {
        case file(TempFile)
        /// The file changed since the app got it, can't be read, or has no such part.
        case unreadable
        /// The `errno` of a disk that refused the copy.
        case refused(Int32)
        case cancelled
    }

    /// A part of `entry` as it is now, which nobody changes while a service sends it. The copy of a whole
    /// file costs no bytes where the volume can clone it. Blocks.
    package static func frozen(_ entry: FileEntry, _ start: UInt64, _ length: UInt64, _ job: FileJob) -> Frozen {
        guard start <= entry.size, length <= entry.size - start else { return .unreadable }
        let path: String
        do { path = try unused() } catch { return .refused(error.code) }
        do throws(FileWriter.Failure) {
            try FileWriter.write(path, in: AT_FDCWD, mode: 0o600, entry, start, length, job, on: BriefDisk())
        } catch {
            switch error {
            case .unreadable: return .unreadable
            case .cancelled: return .cancelled
            case .system(let code): return .refused(code)
            }
        }
        _ = registry.withLock { $0.live.insert(path) }
        return .file(TempFile(path))
    }

    /// The copy ends with the request, so it needn't last through a power failure.
    private struct BriefDisk: Disk {
        func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) {}
    }

    /// Move a file that another app wrote in the folder of this run to a place that only this
    /// process knows. Nil for what is no file, such as a link or a package, which is then removed. Blocks.
    static func take(_ sent: String) -> TempFile? {
        guard let path = try? unused(), renameat(AT_FDCWD, sent, AT_FDCWD, path) == 0 else { return nil }
        var info = stat()
        // S_IFMT and S_IFREG (POSIX <sys/stat.h>).
        guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & 0o170000 == 0o100000 else {
            RunFolder.remove(FileEntry.name(at: path), from: (path as NSString).deletingLastPathComponent)
            return nil
        }
        _ = registry.withLock { $0.live.insert(path) }
        return TempFile(path)
    }

    private init(_ path: String) { self.path = path }

    deinit {
        unlink(path)
        _ = TempFile.registry.withLock { $0.live.remove(path) }
    }

    /// At quit: remove every temporary file still held.
    package static func removeAll() {
        let paths = registry.withLock { state in
            let paths = state.live
            state.live = []
            return paths
        }
        for path in paths { unlink(path) }
    }
}
