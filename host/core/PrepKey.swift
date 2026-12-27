/// The state of a preparation a worker may hold: the preparation's name and
/// what it was given. A job over an equal key may run on the worker that holds it.
package struct PrepKey: Hashable {
    package enum Input: Hashable {
        /// The input's bytes and `token, start, len` for each of its files.
        case value([UInt8], ranges: [UInt64])
        /// The page's token of an input that the host keeps. No other input ever
        /// has it, so a look for its state reads nothing of the input.
        case kept(UInt64)

        /// Bytes are hashed as one piece, because an array combines them one by one.
        package func hash(into hasher: inout Hasher) {
            switch self {
            case .value(let bytes, let ranges):
                hasher.combine(0 as UInt8)
                hasher.combine(bytes.count)
                bytes.withUnsafeBytes { hasher.combine(bytes: $0) }
                hasher.combine(ranges)
            case .kept(let token):
                hasher.combine(1 as UInt8)
                hasher.combine(token)
            }
        }
    }

    package let name: String
    package let input: Input

    package init(name: String, input: Input) {
        self.name = name
        self.input = input
    }

    /// The page's tokens that the state depends on. One can appear twice, for two
    /// ranges of a file.
    var tokens: [UInt64] {
        switch input {
        case .value(_, let ranges): stride(from: 0, to: ranges.count, by: 3).map { ranges[$0] }
        case .kept(let token): [token]
        }
    }
}

/// A preparation's input that the host keeps for the page: its bytes and its
/// files. Neither changes, so jobs share them and the main thread copies nothing.
package final class KeptPreparationInput: HostResource, Sendable {
    package let bytes: [UInt8]
    package let files: SentHandles

    package init(bytes: [UInt8], files: SentHandles) {
        self.bytes = bytes
        self.files = files
    }
}
