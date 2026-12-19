/// The state of a preparation a worker may hold: the preparation's name, its
/// input's bytes and the page's handles and ranges of its files. A job over
/// an equal key may run on the worker that holds it.
struct PrepKey: Equatable {
    let name: String
    let initBytes: [UInt8]
    /// `token, start, len` for each of the preparation's files.
    let ranges: [UInt64]

    func names(_ token: UInt64) -> Bool { stride(from: 0, to: ranges.count, by: 3).contains { ranges[$0] == token } }
}
