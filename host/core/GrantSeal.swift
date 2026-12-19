/// Boot and reload keep this value on the main actor. The published table
/// is an immutable value that the transport and worker instances can read.
struct GrantSeal {
    enum Phase: Equatable {
        case unsealed
        case sealing
        case sealed
        case refused
    }

    enum Registration: Equatable {
        case registered
        case wrongContext
    }

    private(set) var phase: Phase = .unsealed
    private(set) var table: GrantTable?
    private(set) var registered: [Feature] = []
    private var raw: [UInt8] = []

    mutating func begin(_ raw: [UInt8]) throws {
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
    mutating func register(_ feature: Feature, fromMainThread: Bool) throws -> Registration {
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

    mutating func finish() throws {
        guard phase == .sealing, let table else {
            throw GrantProblem("grant registration can only finish during grant sealing")
        }
        for feature in Feature.allCases where table.contains(feature) && !registered.contains(feature) {
            throw GrantProblem("\(feature.grantName) did not register during grant sealing")
        }
        phase = .sealed
    }

    func verifyReload(_ raw: [UInt8]) throws {
        guard phase == .sealed, raw == self.raw else {
            throw GrantProblem("grants cannot change across a reload; restart the app")
        }
    }
}
