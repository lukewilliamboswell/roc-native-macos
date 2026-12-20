import Foundation

enum WorkOp: Int, CaseIterable {
    case rocTurn, commandBytes, viewCreate, viewRemove, attrApply, refresh, arrange
    case layoutPass, fittingSize, windowResize, listReload, listRowReload, rowMaterialize, displayForced

    var name: String {
        switch self {
        case .rocTurn: "roc-turn"
        case .commandBytes: "command-bytes"
        case .viewCreate: "view-create"
        case .viewRemove: "view-remove"
        case .attrApply: "attr-apply"
        case .refresh: "refresh"
        case .arrange: "arrange"
        case .layoutPass: "layout-pass"
        case .fittingSize: "fitting-size"
        case .windowResize: "window-resize"
        case .listReload: "list-reload"
        case .listRowReload: "list-row-reload"
        case .rowMaterialize: "row-materialize"
        case .displayForced: "display-forced"
        }
    }
}

/// Inline, main-thread totals. Taking a snapshot copies only the counters.
struct WorkCounters {
    var rocTurn: Int64 = 0
    var commandBytes: Int64 = 0
    var viewCreate: Int64 = 0
    var viewRemove: Int64 = 0
    var attrApply: Int64 = 0
    var refresh: Int64 = 0
    var arrange: Int64 = 0
    var layoutPass: Int64 = 0
    var fittingSize: Int64 = 0
    var windowResize: Int64 = 0
    var listReload: Int64 = 0
    var listRowReload: Int64 = 0
    var rowMaterialize: Int64 = 0
    var displayForced: Int64 = 0

    subscript(op: WorkOp) -> Int64 {
        get {
            switch op {
            case .rocTurn: rocTurn
            case .commandBytes: commandBytes
            case .viewCreate: viewCreate
            case .viewRemove: viewRemove
            case .attrApply: attrApply
            case .refresh: refresh
            case .arrange: arrange
            case .layoutPass: layoutPass
            case .fittingSize: fittingSize
            case .windowResize: windowResize
            case .listReload: listReload
            case .listRowReload: listRowReload
            case .rowMaterialize: rowMaterialize
            case .displayForced: displayForced
            }
        }
        set {
            switch op {
            case .rocTurn: rocTurn = newValue
            case .commandBytes: commandBytes = newValue
            case .viewCreate: viewCreate = newValue
            case .viewRemove: viewRemove = newValue
            case .attrApply: attrApply = newValue
            case .refresh: refresh = newValue
            case .arrange: arrange = newValue
            case .layoutPass: layoutPass = newValue
            case .fittingSize: fittingSize = newValue
            case .windowResize: windowResize = newValue
            case .listReload: listReload = newValue
            case .listRowReload: listRowReload = newValue
            case .rowMaterialize: rowMaterialize = newValue
            case .displayForced: displayForced = newValue
            }
        }
    }

    var liveViews: Int64 { max(0, viewCreate - viewRemove) }

    static func delta(from before: Self, to after: Self) -> Self {
        var result = Self()
        for op in WorkOp.allCases {
            result[op] = max(0, after[op] - before[op])
        }
        return result
    }

    mutating func add(_ other: Self) {
        for op in WorkOp.allCases { self[op] += other[op] }
    }
}

/// The same rules apply to a live pass and to its row in the writer.
enum WorkBudget {
    static let frame: Int64 = 16_000_000
    static let judged: [WorkOp] = [
        .viewCreate, .viewRemove, .attrApply, .refresh, .arrange,
        .fittingSize, .windowResize, .listReload, .listRowReload, .rowMaterialize,
    ]

    struct Finding: Equatable {
        let op: WorkOp?
        let value: Int64
        let allowance: Int64

        var kind: String { op == nil ? "slow" : "per-node" }
        var name: String { op?.name ?? "duration-ns" }
    }

    static func judge(_ work: WorkCounters, changed: Int64, duration: Int64, mount: Bool) -> [Finding] {
        guard !mount else { return [] }
        let limit = changed > Int64.max / 16 ? Int64.max : 16 * max(16, changed)
        var findings: [Finding] = []
        for op in judged where work[op] > limit {
            findings.append(Finding(op: op, value: work[op], allowance: limit))
        }
        if duration > frame {
            findings.append(Finding(op: nil, value: duration, allowance: frame))
        }
        return findings
    }

    /// A line reports the worst counter and a slow duration together.
    /// Count only findings that the reader did not see.
    struct Limiter {
        private var last: UInt64?
        private var held = 0

        mutating func report(at now: UInt64, count: Int, slow: Bool) -> Int? {
            guard count > 0 else { return nil }
            if let last, now < last || now - last < 1_000_000_000 {
                held += count
                return nil
            }
            let previous = held
            last = now
            held = max(0, count - (slow ? 2 : 1))
            return previous
        }
    }
}

/// Cumulative main-thread phase timings sampled at the start of a spec action.
struct SpecStepStart {
    let time: Int64
    let engine: Int64
    let apply: Int64
    let layout: Int64
}
