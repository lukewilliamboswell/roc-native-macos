import Foundation
@testable import HostTestSupport
@testable import HostWorkers
import SQLite3
import Synchronization

/// What the manual promises of the SQLite on every supported Mac, asked as a
/// job asks it. The gate runs this on the oldest macOS that the host supports.
@MainActor
enum SqliteFloorTests {
    /// Each feature that `docs/services.adoc` promises. A statement that
    /// gives rows is a query.
    private static let promised: [(asks: Bool, sql: String)] = [
        (true, "SELECT sum(a) OVER (ORDER BY a) FROM (SELECT 1 AS a)"),
        (false, "INSERT INTO t VALUES (1, 'x') ON CONFLICT (id) DO UPDATE SET name = excluded.name"),
        (false, "CREATE TABLE strict_table (id INTEGER PRIMARY KEY) STRICT"),
        (true, "SELECT '{\"a\": 1}' ->> 'a', json_group_array(id) FROM t"),
        (true, "SELECT sqrt(2.0), pow(2, 3)"),
        (false, "CREATE VIRTUAL TABLE words USING fts5 (text)"),
        (false, "INSERT INTO words VALUES ('hello world'), ('goodbye')"),
        (false, "DELETE FROM words WHERE words MATCH 'goodbye'"),
        (false, "INSERT INTO words (words) VALUES ('optimize')"),
        (false, "CREATE VIRTUAL TABLE places USING rtree (id, x0, x1)"),
        (false, "INSERT INTO places VALUES (1, 2, 3)"),
    ]

    nonisolated private static let stopping = Atomic<Bool>(false)

    static let cases: [Case] = [
        Case("SqliteFloorTests.theSystemHasWhatTheManualPromises") {
            print("System SQLite \(String(cString: sqlite3_libversion())): \(compileOptions().joined(separator: ", "))")
            try SqliteDatabaseTests.with { db in
                @MainActor func answer(_ asks: Bool, _ sql: String) throws -> [UInt8] {
                    let answer = db.run(asks ? SqliteDatabaseTests.query(sql) : SqliteDatabaseTests.execute(sql))
                    try check(answer.first == 0, "SQLite cannot run \(sql): \(answer.prefix(9)) \(String(decoding: answer.dropFirst(5), as: UTF8.self))")
                    return answer
                }
                _ = try answer(false, "CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")
                for (asks, sql) in promised { _ = try answer(asks, sql) }
                try check(answer(true, "SELECT rowid AS n FROM words WHERE words MATCH 'hello'") == SqliteDatabaseTests.result(["n"], [[.int(1)]]), "A search lost its row.")
                try check(answer(true, "SELECT id AS n FROM places WHERE x0 < 5") == SqliteDatabaseTests.result(["n"], [[.int(1)]]), "An R-tree lost its row.")
            }
        },
        // A build can leave either out, and then the host's limits hold nothing.
        Case("SqliteFloorTests.theSystemAsksTheHost") {
            try SqliteDatabaseTests.with(stop: { _ in stopping.load(ordering: .relaxed) ? 1 : 0 }) { db in
                try check(db.run(SqliteDatabaseTests.execute("ATTACH ':memory:' AS other")) == [221, 4], "The authorizer was not asked.")
                stopping.store(true, ordering: .relaxed)
                defer { stopping.store(false, ordering: .relaxed) }
                let endless = db.run(SqliteDatabaseTests.query("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n"))
                try check(endless.starts(with: [219, UInt8(SQLITE_INTERRUPT)]), "The progress handler was not asked.")
            }
        },
    ]

    private static func compileOptions() -> [String] {
        var db: OpaquePointer?, statement: OpaquePointer?, options: [String] = []
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open(":memory:", &db) == SQLITE_OK, sqlite3_prepare_v2(db, "PRAGMA compile_options", -1, &statement, nil) == SQLITE_OK else { return options }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { options.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "") }
        return options
    }
}
