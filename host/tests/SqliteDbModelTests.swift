import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers

/// `models/sqlite_db.qnt` against the system's SQLite.
@MainActor
enum SqliteDbModelTests {
    static let model = "sqlite_db"

    private static let witnesses: [(String, [(String, Int?)], Int)] = [
        ("writeWhileReadingTest", [("openStream", nil), ("write", nil), ("openStream", nil), ("read", 0)], 1),
        ("rowsOfAnUndoneTransactionStayTest", [("begin", nil), ("write", nil), ("openStream", nil), ("rollback", nil), ("read", 0)], 2),
        ("nothingRunsAfterAnUndoTest", [("begin", nil), ("write", nil), ("failWrite", nil), ("write", nil), ("commit", nil), ("write", nil), ("openStream", nil)], 2),
        ("closeEndsStreamsTest", [("openStream", nil), ("close", nil), ("read", 0)], 0),
        ("aMoveEndsStreamsTest", [("openStream", nil), ("leave", nil), ("read", 0), ("write", nil), ("openStream", nil)], 2),
        ("aTransactionDoesNotMoveTest", [("begin", nil), ("leave", nil), ("write", nil), ("openStream", nil)], 0),
    ]

    static let cases: [Case] = witnesses.map { name, steps, shown in
        Case("SqliteDbModelTests.\(name)") {
            let run = try Run()
            for (action, stream) in steps { try run.perform(action, stream) }
            try check(run.shown == shown, "The rows are of version \(run.shown).")
        }
    }

    /// Two pieces of rows, each with the version of the table.
    private static let rowCount = 300

    @MainActor
    private final class Run {
        let database: SqliteDatabase
        var isOpen = true
        var saved = 1
        var streams: [(rows: SqliteRows, sees: Int)] = []
        var answer = "ok", shown = 0

        init() throws {
            database = try SqliteDatabase(path: ":memory:", readOnly: false) { _ in 0 }
            _ = request(SqliteDatabaseTests.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v INTEGER)"))
            _ = request(SqliteDatabaseTests.execute("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(SqliteDbModelTests.rowCount)) INSERT INTO t SELECT i, 1 FROM n"))
        }

        isolated deinit { if isOpen { database.close() } }

        /// A closed database is one that its handle no longer gives.
        func request(_ bytes: [UInt8]) -> [UInt8] {
            let reply = isOpen ? bytes.withUnsafeBytes(database.run) : [48]
            switch (reply.first, reply.dropFirst().first) {
            case (0, _): answer = "ok"
            case (48, _): answer = "closed"
            case (221, 4): answer = "forbidden"
            case (221, 7): answer = "undone"
            default: answer = "failed"
            }
            return reply
        }

        /// The one version that every row of a piece has.
        func show(_ piece: [UInt8]) throws {
            guard piece.first == 0 else { return answer = piece == [48] ? "closed" : piece == [221, 7] ? "undone" : "failed" }
            answer = "ok"
            // The head of a result with one column `v`, then a tag and eight bytes a row.
            let versions = Set(stride(from: 15, to: piece.count, by: 9).map { piece[$0 + 1] })
            try check(versions.count == 1, "A piece has rows of the versions \(versions.sorted()).")
            shown = Int(versions.first ?? 0)
        }

        /// SQLite also answers after it undid a transaction, when the host refuses to.
        func version() -> Int { Int(database.number("SELECT max(v) FROM t") ?? -1) }

        func perform(_ action: String, _ stream: Int?) throws {
            shown = 0
            switch action {
            case "init": break
            case "openStream":
                guard isOpen else { return answer = "closed" }
                var bytes: [UInt8] = [8]
                Wire.putStr(&bytes, "SELECT v FROM t")
                Wire.putU32(&bytes, 0)
                let (rows, piece) = bytes.withUnsafeBytes(database.open)
                try show(piece)
                if let rows { streams.append((rows, shown)) }
            case "read": try show(streams[try require(stream, "No stream.")].rows.piece(1) ?? [])
            case "drop":
                streams[try require(stream, "No stream.")].rows.close()
                answer = "ok"
            case "write": _ = request(SqliteDatabaseTests.execute("UPDATE t SET v = v + 1"))
            case "failWrite": _ = request(SqliteDatabaseTests.execute("INSERT OR ROLLBACK INTO t VALUES (1, 0)"))
            case "begin":
                let before = version()
                if request([2, 0]).first == 0 { saved = before }
            case "commit": _ = request([3])
            case "rollback": _ = request([4])
            case "leave":
                guard isOpen else { return answer = "closed" }
                guard database.leaveJob() != .leaves else { return answer = "left" }
                database.close()
                isOpen = false
                answer = "refused"
            case "close":
                database.close()
                isOpen = false
                answer = "ok"
            default: throw ItfProblem("Unknown database action \(action)")
            }
        }

        /// The model keeps the last version of a closed database, which has none.
        func state(_ expected: ItfValue) -> ItfValue {
            var version = isOpen ? ItfValue.int(self.version()) : .int(0)
            if !isOpen, case .record(let all) = expected, case .record(let state)? = all["state"], let last = state["version"] { version = last }
            return .record(["state": .record([
                "open": .bool(isOpen), "transaction": .text(isOpen ? "\(database.transaction)" : "none"),
                "version": version, "saved": .int(saved),
                "streams": .list(streams.map { .record(["sees": .int($0.sees), "left": .int($0.rows.isOver ? 0 : 1), "held": .bool($0.rows.isHeld)]) }),
                "answer": .text(answer), "shown": .int(shown),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = try Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                try check((step.action == "init") == (index == 0), "Expected the initial action only at step 0.")
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state(step.values), stopped: true).description))
                try run.perform(step.action, step.picks["i"]?.int)
                try check(run.state(step.values) == step.values, "State differs after \(step.action)")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error), expected: expected, observed: run.state(.record([:])))
            }
        }
        return trace.states.count - 1
    }
}
