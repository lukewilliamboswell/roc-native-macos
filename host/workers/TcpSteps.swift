import HostCore

/// The recorded steps of one connection (models/captures/tcp_connection.qnt), with
/// counts and never a byte. The connection's lock keeps them in order.
struct TcpSteps {
    /// Takes an action and its numbers, or no action and the state.
    typealias Record = @Sendable (String, [Int64]) -> Void

    let record: Record?
    /// The steps since the last recorded state.
    private var steps = 0
    /// The bytes of the lines that a job read since the last step. They have one
    /// step together, so a recording doesn't grow with short lines.
    private var lines = 0

    init(record: Record?, state: TcpState) {
        self.record = record
        save(state)
    }

    mutating func gave(line count: Int) { lines += count }

    mutating func note(_ action: String, _ args: @autoclosure () -> [Int], _ state: TcpState) {
        guard let record else { return }
        if lines > 0 {
            record("lines", [Int64(lines)])
            lines = 0
        }
        record(action, args().map(Int64.init))
        steps += 1
        if steps == 64 { save(state) }
    }

    private mutating func save(_ state: TcpState) {
        record?("", state.numbers.map(Int64.init))
        steps = 0
    }
}
