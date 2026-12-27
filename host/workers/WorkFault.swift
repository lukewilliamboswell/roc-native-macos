/// Why a job has no answer (design.md, Appendix B, result tag 11). The last
/// three refuse the request before any handle in it moves.
enum WorkFault {
    case contract, resourceLimit, outOfMemory, appCrash, expectFailed, unavailable, executor, `internal`, handleUnavailable, exclusiveInPreparation, tooManyHandles

    /// The class's code on the wire.
    var rawValue: UInt8 {
        switch self {
        case .contract: return 1
        case .resourceLimit: return 2
        case .outOfMemory: return 3
        case .appCrash: return 4
        case .expectFailed: return 5
        case .unavailable: return 6
        case .executor: return 7
        case .internal: return 8
        case .handleUnavailable: return 24
        case .exclusiveInPreparation: return 25
        case .tooManyHandles: return 26
        }
    }

    /// The class a code names; anything else is the host's own failure.
    static func of(_ code: UInt8) -> WorkFault {
        switch code {
        case 1: return .contract
        case 2: return .resourceLimit
        case 3: return .outOfMemory
        case 4: return .appCrash
        case 5: return .expectFailed
        case 6: return .unavailable
        case 8: return .internal
        case 24: return .handleUnavailable
        case 25: return .exclusiveInPreparation
        case 26: return .tooManyHandles
        default: return .executor
        }
    }

    var name: String {
        switch self {
        case .contract: return "contract"
        case .resourceLimit: return "resource_limit"
        case .outOfMemory: return "out_of_memory"
        case .appCrash: return "app_crash"
        case .expectFailed: return "expect_failed"
        case .unavailable: return "unavailable"
        case .executor: return "executor"
        case .internal: return "internal"
        case .handleUnavailable: return "handle_unavailable"
        case .exclusiveInPreparation: return "exclusive_in_preparation"
        case .tooManyHandles: return "too_many_handles"
        }
    }
}
