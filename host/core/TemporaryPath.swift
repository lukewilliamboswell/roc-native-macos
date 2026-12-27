import Foundation
import Synchronization

package enum TemporaryPath {
    /// A path in the temporary directory that only this process uses.
    package static func of(_ name: String) -> String {
        let dir = getenv("TMPDIR").map { String(cString: $0) } ?? "/tmp/"
        return (dir.hasSuffix("/") ? dir : dir + "/") + "roc-native-macos-\(getpid())-\(name)"
    }

    private static let folders = Mutex<Set<String>>([])

    /// A folder for the whole run, also when the page reloads.
    /// Ask for each name once.
    package static func folderOfRun(_ name: String) -> String {
        let folder = of(name)
        // A run that ended in a fatal error had this process id before.
        try? FileManager.default.removeItem(atPath: folder)
        folders.withLock { _ = $0.insert(folder) }
        return folder
    }

    /// The process is about to end. Nothing waits for a worker that still uses a
    /// folder, because one that hangs would hold up the quit.
    package static func removeFolders() {
        for folder in folders.withLock({ $0 }) { try? FileManager.default.removeItem(atPath: folder) }
    }
}
