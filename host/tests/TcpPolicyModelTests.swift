import Foundation
@testable import HostCore
@testable import HostTestSupport

/// Replays `models/tcp_policy.qnt` against the grant table. The host's form of a
/// name is the platform's work, so each written form is here as `HostName` gives
/// it, and tests/star/tcp holds that. `TcpConnectionTests` has the order of the
/// answers.
@MainActor
enum TcpPolicyModelTests {
    static let model = "tcp_policy"

    static let cases: [Case] = [
        Case("TcpPolicyModelTests.formsAdmitWhatTheyName") {
            let exact = try table([(0, "example.com", 636), (0, "localhost", 389)])
            try check(exact.admits(host: "example.com", port: 636) && exact.admits(host: "localhost", port: 389), "A listed endpoint was refused.")
            for (host, port) in [("example.com", 389), ("example.org", 636), ("127.0.0.1", 389), ("::1", 389)] as [(String, UInt16)] {
                try check(!exact.admits(host: host, port: port), "\(host):\(port) is not in the list.")
            }
            let port = try table([(1, "", 636)])
            try check(port.admits(host: "::1", port: 636) && !port.admits(host: "::1", port: 637), "AnyHostOn admits its port and no other.")
            try check(try table([(2, "", 0)]).admits(host: "example.org", port: 1), "AnyEndpoint admits every endpoint.")
            try check(try !table([]).admits(host: "example.org", port: 1), "An empty list admits nothing.")
        },
        Case("TcpPolicyModelTests.malformedLists") {
            let malformed: [[(UInt8, String, UInt16)]] = [
                [(0, "", 1)], [(0, "example.com", 0)], [(0, "Example.com", 1)], [(1, "a", 1)], [(1, "", 0)], [(2, "", 1)], [(3, "", 0)],
                Array(repeating: (2, "", 0), count: 65),
            ]
            for list in malformed {
                do {
                    _ = try table(list)
                    try check(false, "Decoded a malformed list of endpoints.")
                } catch is GrantProblem {}
            }
        },
    ]

    private static func table(_ endpoints: [(UInt8, String, UInt16)]) throws -> GrantTable {
        try GrantTable.decode(HttpOriginTests.response([.tcp], endpoints: endpoints))
    }

    private struct Run {
        var table = GrantTable.empty
        var isSpec = false, places = 0, answer = "NothingYet"

        @MainActor mutating func perform(_ step: ItfTrace.State) throws {
            guard case .record(let values) = step.values, case .record(let state) = values["state"] else { throw ItfProblem("Expected a state") }
            switch step.action {
            case "init", "start":
                guard case .set(let endpoints) = state["grant"], case .bool(let isSpec) = state["isSpec"] else { throw ItfProblem("Expected a grant") }
                table = try TcpPolicyModelTests.table(endpoints.map(Self.endpoint).sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) })
                self.isSpec = isSpec
            case "connect":
                guard case .variant(let caller, _) = step.picks["caller"], case .variant(let text, _) = step.picks["text"],
                      let port = step.picks["port"]?.int else { throw ItfProblem("Missing choices of a connect") }
                answer = decide(caller, Self.written[text] ?? "", UInt16(port))
                if answer == "Connects" { places += 1 }
            case "close": (places, answer) = (places - 1, "NothingYet")
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            let touched = answer == "Connects"
            let mine: ItfValue = .record(["open": .int(places), "answer": .variant(answer, .tuple([])), "tookPlace": .bool(touched), "lookedUp": .bool(touched)])
            let theirs: ItfValue = .record(state.filter { $0.key != "grant" && $0.key != "isSpec" })
            guard mine == theirs else { throw ItfProblem("\(mine) differs from \(theirs)") }
        }

        private func decide(_ caller: String, _ host: String, _ port: UInt16) -> String {
            if caller != "Task" { return "WrongContext" }
            if host.isEmpty || port == 0 { return "InvalidEndpoint" }
            if !table.admits(host: host, port: port) { return "NotGranted" }
            return isSpec ? "NoFixture" : places >= 2 ? "TooManyConnections" : "Connects"
        }

        private static let hosts = ["Name": "example.com", "Other": "example.org", "Localhost": "localhost", "Loop4": "127.0.0.1", "Loop6": "::1"]
        private static let written = [
            "WName": "example.com", "WUpper": "example.com", "WDot": "example.com", "WOther": "example.org", "WLocalhost": "localhost",
            "WLocalhostDot": "localhost", "WLoop4": "127.0.0.1", "WLoop6": "::1", "WBrackets": "::1",
        ]

        private static func endpoint(_ value: ItfValue) throws -> (UInt8, String, UInt16) {
            guard case .variant(let form, let payload) = value else { throw ItfProblem("Expected an endpoint") }
            switch (form, payload) {
            case ("Exact", .tuple(let pair)):
                guard pair.count == 2, case .variant(let host, _) = pair[0], let name = hosts[host], let port = pair[1].int else { throw ItfProblem("Expected a host") }
                return (0, name, UInt16(port))
            case ("AnyHostOn", let port): return (1, "", UInt16(try require(port.int, "Expected a port")))
            default: return (2, "", 0)
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Run()
        for index in trace.states.indices {
            let expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: .text(run.answer), stopped: true).description))
                try run.perform(step)
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: .text(run.answer))
            }
        }
        return trace.states.count - 1
    }
}
