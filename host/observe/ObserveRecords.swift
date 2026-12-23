import HostCore

/// Private frame payloads, shared by the producer and SQLite sink. Every
/// frame starts with its thread id. Numeric fields precede UTF-8 strings.
struct ObserveRecord {
    var bytes: [UInt8] = []

    init(_ numbers: [Int64], _ strings: [String] = []) {
        bytes.reserveCapacity(8 * numbers.count)
        for number in numbers { Wire.putI64(&bytes, number) }
        for string in strings { Wire.putStr(&bytes, string) }
    }

    /// Each counter that moved, to the end of the record.
    mutating func put(_ work: WorkCounters) {
        for op in WorkOp.allCases where work[op] > 0 {
            Wire.putI64(&bytes, Int64(op.rawValue))
            Wire.putI64(&bytes, work[op])
        }
    }

    /// A log may contain an embedded NUL. Escape that scalar before applying
    /// the byte budget, since the SQLite text interface uses a terminator.
    static func message(_ text: String) -> String {
        bounded(text, limit: 16 << 10, suffix: "... [truncated]")
    }

    static func label(_ text: String) -> String {
        bounded(text, limit: 128, suffix: "")
    }

    private static func bounded(_ text: String, limit: Int, suffix: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(text.utf8.count, limit))
        for byte in text.utf8 {
            if byte == 0 { bytes.append(contentsOf: [92, 48]) }
            else { bytes.append(byte) }
            if bytes.count > limit {
                var end = limit - suffix.utf8.count
                while bytes[end] & 0xc0 == 0x80 { end -= 1 }
                return String(decoding: bytes[..<end], as: UTF8.self) + suffix
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    struct Cursor {
        let bytes: UnsafeRawBufferPointer
        var position = 0
        var done: Bool { position == bytes.count }

        mutating func integer() throws -> Int64 {
            guard bytes.count - position >= 8 else { throw Malformed() }
            defer { position += 8 }
            return Int64(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: Int64.self))
        }

        /// The next counter of `put`.
        mutating func work() throws -> (op: WorkOp, count: Int64) {
            guard let op = WorkOp(rawValue: Int(try integer())) else { throw Malformed() }
            let count = try integer()
            guard count > 0 else { throw Malformed() }
            return (op, count)
        }

        mutating func text() throws -> String {
            guard bytes.count - position >= 4 else { throw Malformed() }
            let length = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt32.self)))
            position += 4
            guard length <= bytes.count - position else { throw Malformed() }
            defer { position += length }
            return String(decoding: bytes[position..<(position + length)], as: UTF8.self)
        }
    }

    struct Malformed: Error, CustomStringConvertible {
        let description = "The observatory received an incomplete record."
    }
}

extension ObserveFamily {
    var name: String {
        switch self {
        case .threads: "threads"
        case .ticks: "ticks"
        case .turns: "turns"
        case .logs: "logs"
        case .transitions: "transitions"
        case .allocTotals: "alloc_totals"
        case .arenaReleased: "arena_released"
        case .samples: "samples"
        case .syncs: "syncs"
        case .commands: "commands"
        case .allocations: "allocations"
        case .effects: "effects"
        case .workerJobs: "worker_jobs"
        case .spans: "spans"
        case .surfaceFrames: "surface_frames"
        case .audioClicks: "audio_clicks"
        case .specSteps: "spec_steps"
        case .input: "input"
        case .idleWork: "idle_work"
        case .sizeRequests: "size_requests"
        case .specRules: "spec_rules"
        case .mainThread: "main_thread"
        case .inputWaits: "input_waits"
        case .requestWork: "request_work"
        }
    }
}
