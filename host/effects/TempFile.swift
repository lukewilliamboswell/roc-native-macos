import Foundation
import Synchronization

/// A file a job's builder wrote, in the temporary directory. Every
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

    /// A new, empty temporary file and a stream writing it, or nil.
    package static func create() -> (TempFile, UnsafeMutableRawPointer)? {
        let n = registry.withLock { state in
            state.serial += 1
            return state.serial
        }
        let dir = getenv("TMPDIR").map { String(cString: $0) } ?? "/tmp/"
        let path = (dir.hasSuffix("/") ? dir : dir + "/") + "roc-native-macos-\(Int(ProcessInfo.processInfo.processIdentifier))-\(n)"
        // "x": exclusive creation (ISO C 7.21.5.3), so another file is never
        // overwritten.
        guard let stream = fopen(path, "wbx") else { return nil }
        _ = registry.withLock { $0.live.insert(path) }
        return (TempFile(path), UnsafeMutableRawPointer(stream))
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
