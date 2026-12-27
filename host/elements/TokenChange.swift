/// What the person did to the tokens of a field. It names tokens and not
/// places, because other input and the app can change the tokens before its turn.
struct TokenChange {
    private struct Token: Equatable {
        /// Tokens are the same only when their bytes are.
        let text: [UInt8]
        /// How many of the same are in front of it.
        let earlier: Int
    }

    /// Which of the tokens with a text go. Those that the person saw side by side
    /// have numbers without a gap.
    private let removed: [[UInt8]: ClosedRange<Int>]
    private let added: [String]
    private let after: Token?
    private let before: Token?

    private static func names(_ tokens: [String]) -> [Token] {
        var counts: [[UInt8]: Int] = [:]
        return tokens.map { text in
            let bytes = Array(text.utf8), earlier = counts[bytes] ?? 0
            counts[bytes] = earlier + 1
            return Token(text: bytes, earlier: earlier)
        }
    }

    /// The person saw `shown` and put `added` in the place of `range`.
    init(replacing range: Range<Int>, of shown: [String], with added: [String]) {
        let names = Self.names(shown)
        removed = names[range].reduce(into: [:]) { removed, token in
            removed[token.text] = (removed[token.text]?.lowerBound ?? token.earlier)...token.earlier
        }
        self.added = added
        after = range.lowerBound > 0 ? names[range.lowerBound - 1] : nil
        before = range.upperBound < names.count ? names[range.upperBound] : nil
    }

    /// The same, known by its result.
    init(from old: [String], to new: [String]) {
        let start = zip(old, new).prefix { TokenField.sameToken($0, $1) }.count
        let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { TokenField.sameToken($0, $1) }.count
        self.init(replacing: start..<(old.count - end), of: old, with: Array(new[start..<(new.count - end)]))
    }

    /// The tokens after the change, or nil when all that it takes out is gone.
    /// What the person added first or last stays first or last. The rest goes
    /// behind the token that was in front of it, or else before the next one.
    func apply(to tokens: [String]) -> [String]? {
        let names = Self.names(tokens)
        var result: [String] = [], place: Int?, next: Int?, isFound = false
        for (name, text) in zip(names, tokens) {
            if name == before { next = result.count }
            if removed[name.text]?.contains(name.earlier) == true { isFound = true } else { result.append(text) }
            if name == after { place = result.count }
        }
        guard isFound || !added.isEmpty else { return nil }
        result.insert(contentsOf: added, at: before == nil ? result.count : after == nil ? 0 : place ?? next ?? result.count)
        return result
    }
}
