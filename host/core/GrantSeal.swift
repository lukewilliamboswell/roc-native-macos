/// Boot and reload keep this value on the main actor. The published table
/// is an immutable value that the transport and worker instances can read.
package struct GrantSeal {
    package enum Phase: Equatable {
        case unsealed
        case sealing
        case sealed
        case refused
    }

    package enum Registration: Equatable {
        case registered
        case wrongContext
    }

    package private(set) var phase: Phase = .unsealed
    package private(set) var table: GrantTable?
    private(set) var registered: [Feature] = []
    private var raw: [UInt8] = []

    package init(phase: Phase = .unsealed, table: GrantTable? = nil, registered: [Feature] = [],
                 raw: [UInt8] = []) {
        self.phase = phase
        self.table = table
        self.registered = registered
        self.raw = raw
    }

    package mutating func begin(_ raw: [UInt8]) throws {
        guard phase == .unsealed else { throw GrantProblem("the app's grants can only be sealed once") }
        do {
            table = try GrantTable.decode(raw)
        } catch {
            phase = .refused
            throw error
        }
        self.raw = raw
        phase = .sealing
    }

    /// Off-main calls stop before consulting or modifying the seal.
    package mutating func register(_ feature: Feature, fromMainThread: Bool) throws -> Registration {
        guard fromMainThread else { return .wrongContext }
        guard phase == .sealing else {
            throw GrantProblem("\(feature.grantName) can only register during grant sealing")
        }
        guard table?.contains(feature) == true else {
            throw GrantProblem("\(feature.grantName) tried to register without a grant")
        }
        guard !registered.contains(feature) else {
            throw GrantProblem("\(feature.grantName) tried to register twice")
        }
        registered.append(feature)
        return .registered
    }

    package mutating func finish() throws {
        guard phase == .sealing, let table else {
            throw GrantProblem("grant registration can only finish during grant sealing")
        }
        for feature in Feature.allCases where table.contains(feature) && !feature.isInCore && !registered.contains(feature) {
            throw GrantProblem("\(feature.grantName) did not register during grant sealing")
        }
        phase = .sealed
    }

    package func verifyReload(_ raw: [UInt8]) throws {
        guard phase == .sealed, raw == self.raw else {
            throw GrantProblem("grants cannot change across a reload; restart the app")
        }
    }
}
