import Foundation

/// Standalone core builds have no host runtime or worker entry points.
func fatal(_ message: String) -> Never {
    FileHandle.standardError.write(Data("roc-native-macos: \(message)\n".utf8))
    exit(1)
}

enum RocHosted {}
