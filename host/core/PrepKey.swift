/// The state of a preparation a worker may hold: the preparation's name, its
/// input's bytes and the page's handles and ranges of its files. A job over
/// an equal key may run on the worker that holds it.
struct PrepKey: Hashable {
    let name: String
    let initBytes: [UInt8]
    /// `token, start, len` for each of the preparation's files.
    let ranges: [UInt64]

    /// The page's tokens of those files. One can appear twice, for two ranges.
    var tokens: [UInt64] { stride(from: 0, to: ranges.count, by: 3).map { ranges[$0] } }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        initBytes.withUnsafeBytes { hasher.combine(bytes: $0) }
        for value in ranges { hasher.combine(value) }
    }
}
