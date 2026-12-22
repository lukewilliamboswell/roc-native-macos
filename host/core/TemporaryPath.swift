import Foundation

package enum TemporaryPath {
    /// A path in the temporary directory that only this process uses.
    package static func of(_ name: String) -> String {
        let dir = getenv("TMPDIR").map { String(cString: $0) } ?? "/tmp/"
        return (dir.hasSuffix("/") ? dir : dir + "/") + "roc-native-macos-\(getpid())-\(name)"
    }
}
