import Foundation
import Synchronization

private let fatalHandler = Mutex<(@Sendable (String) -> Never)?>(nil)

/// The app stops its page, its recording and its workers before it exits.
package func setFatalHandler(_ handler: @escaping @Sendable (String) -> Never) {
    fatalHandler.withLock { $0 = handler }
}

/// Stop on an error no caller can recover from: print it and exit non-zero.
package func fatal(_ message: String) -> Never {
    if let handler = fatalHandler.withLock({ $0 }) { handler(message) }
    fputs("roc-native-macos: \(message)\n", __stderrp)
    exit(1)
}
