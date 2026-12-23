import Foundation
@testable import HostCore
@testable import RocHost
@testable import HostTestSupport
@testable import HostWorkers
import SQLite3

/// Requests as `platform/Sqlite.roc` writes them, against the system's SQLite.
@MainActor
enum SqliteDatabaseTests {
    enum Cell { case null, int(Int64), real(Double), text(String), blob([UInt8]) }

    private static func put(_ bytes: inout [UInt8], _ cells: [Cell]) {
        Wire.putU32(&bytes, UInt32(cells.count))
        for cell in cells { put(&bytes, cell) }
    }

    private static func put(_ bytes: inout [UInt8], _ cell: Cell) {
        switch cell {
        case .null: bytes.append(0)
        case .int(let value): bytes.append(1); Wire.putI64(&bytes, value)
        case .real(let value): bytes.append(2); Wire.putU64(&bytes, value.bitPattern)
        case .text(let value): bytes.append(3); Wire.putStr(&bytes, value)
        case .blob(let value):
            bytes.append(4)
            Wire.putU32(&bytes, UInt32(value.count))
            bytes += value
        }
    }

    static func query(_ sql: String, _ cells: [Cell] = [], max: UInt32 = 500) -> [UInt8] {
        var bytes: [UInt8] = [0]
        Wire.putU32(&bytes, max)
        Wire.putStr(&bytes, sql)
        put(&bytes, cells)
        return bytes
    }

    static func execute(_ sql: String, _ cells: [Cell] = []) -> [UInt8] {
        var bytes: [UInt8] = [1]
        Wire.putStr(&bytes, sql)
        put(&bytes, cells)
        return bytes
    }

    /// The answer to a query of these columns and rows.
    static func result(_ columns: [String], _ rows: [[Cell]], truncated: Bool = false) -> [UInt8] {
        var bytes: [UInt8] = [0, truncated ? 1 : 0]
        Wire.putU32(&bytes, UInt32(columns.count))
        Wire.putU32(&bytes, UInt32(rows.count))
        for column in columns { Wire.putStr(&bytes, column) }
        for row in rows { for cell in row { put(&bytes, cell) } }
        return bytes
    }

    private static func changed(_ rows: UInt64, last: Int64) -> [UInt8] {
        var bytes: [UInt8] = [0]
        Wire.putU64(&bytes, rows)
        Wire.putI64(&bytes, last)
        return bytes
    }

    /// Run `body` on an open connection, and close it.
    static func with(_ path: String = ":memory:", readOnly: Bool = false, still: FileEntry? = nil, maxRows: Int = 100_000, stop: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { _ in 0 },
                             _ body: (Connection) throws -> Void) throws {
        let database = try SqliteDatabase(path: path, readOnly: readOnly, still: still, maxRows: maxRows, stop: stop)
        defer { database.close() }
        try body(Connection(database: database))
    }

    struct Connection {
        let database: SqliteDatabase
        func run(_ request: [UInt8]) -> [UInt8] { request.withUnsafeBytes(database.run) }
        func takeWork() -> SqliteDatabase.Work { database.takeWork() }
    }

    private static func expect(_ answer: [UInt8], _ wanted: [UInt8], line: Int = #line) throws {
        try check(answer == wanted, "Line \(line): \(answer.prefix(120)), \(String(decoding: answer, as: UTF8.self).suffix(120))")
    }

    static let cases: [Case] = [
        Case("SqliteDatabaseTests.cellsKeepTheirStorageClass") {
            try with { db in
                let row: [Cell] = [.null, .int(.min), .real(-0.0), .real(.infinity), .text(""), .text("a\0é"), .blob([]), .blob([0, 255])]
                let names = (1...row.count).map { "c\($0)" }
                let sql = "SELECT " + (1...row.count).map { "?\($0) AS c\($0)" }.joined(separator: ", ")
                try expect(db.run(query(sql, row)), result(names, [row]))
                // SQLite has no NaN.
                try expect(db.run(query("SELECT ?1 AS n", [.real(.nan)])), result(["n"], [[.null]]))
            }
        },
        Case("SqliteDatabaseTests.refusals") {
            try with { db in
                try expect(db.run(execute("CREATE TABLE t (a)")), changed(0, last: 0))
                for sql in ["", " -- nothing", "SELECT 1; SELECT 2", "SELECT 1; nonsense", "SELECT 1\0"] { try expect(db.run(query(sql)), [221, 0]) }
                try check(db.run(query("SELECT 1 AS a; -- one \n /* more */ ;")).starts(with: [0]), "A comment may follow a statement.")
                for sql in ["INSERT INTO t VALUES (1)", "INSERT INTO t VALUES (1) RETURNING a"] { try expect(db.run(query(sql)), [221, 1]) }
                try expect(db.run(execute("SELECT 1")), [221, 2])
                var wrong: [UInt8] = [221, 3]
                Wire.putU64(&wrong, 2)
                Wire.putU64(&wrong, 1)
                try expect(db.run(query("SELECT ?1, ?2", [.int(1)])), wrong)
                for sql in ["ATTACH ':memory:' AS other", "ATTACH '' AS other", "BEGIN", "COMMIT", "SAVEPOINT s", "PRAGMA journal_mode=DELETE", "PRAGMA temp_store_directory='/'", "PRAGMA synchronous=OFF", "CREATE TABLE x AS SELECT fts3_tokenizer('simple')"] {
                    let answer = db.run(execute(sql))
                    try check(answer == [221, 4], "\(sql) was not refused: \(answer)")
                }
                try expect(db.run(query("SELECT count(*) AS n FROM t")), result(["n"], [[.int(0)]]))
                let missing = db.run(query("SELECT no_such_function(1)"))
                try check(missing.first == 220 && String(decoding: missing.dropFirst(9), as: UTF8.self) == "no such function: no_such_function", "Not NotPrepared.")
            }
        },
        Case("SqliteDatabaseTests.resultsStopAtTheirBounds") {
            try with(maxRows: 1000) { db in
                let count = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1) SELECT i FROM n"
                try expect(db.run(query(count, [.int(3)], max: 3)), result(["i"], [[.int(1)], [.int(2)], [.int(3)]]))
                try expect(db.run(query(count, [.int(3)], max: 2)), result(["i"], [[.int(1)], [.int(2)]], truncated: true))
                try expect(db.run(query(count, [.int(3)], max: 0)), result(["i"], [], truncated: true))
                _ = db.takeWork()
                try check(db.run(query(count, [.int(2000)], max: .max))[1] == 1, "The host's bound did not hold.")
                let work = db.takeWork()
                try check(work.rows == 1000 && work.prepares == 1 && work.steps > work.rows, "\(work)")
                // Five rows of 4 MiB are more than 16 MiB.
                let large = db.run(query("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5) SELECT zeroblob(4194304) FROM n"))
                try check(large[1] == 1 && large[6] == 3 && large.count <= SqliteDatabase.maxBytes, "A result outgrew its bound.")
                var over: [UInt8] = [221, 6]
                Wire.putU64(&over, UInt64(SqliteDatabase.maxBytes))
                try expect(db.run(query("SELECT zeroblob(9000000), zeroblob(9000000)")), over)
                try expect(db.run(query("SELECT zeroblob(17000000)")), over)
            }
        },
        Case("SqliteDatabaseTests.aFileKeepsItsCommits") {
            try temporary { path in
                try with(path) { db in
                    try expect(db.run(execute("CREATE TABLE t (a)")), changed(0, last: 0))
                    try expect(db.run(execute("INSERT INTO t VALUES (?1)", [.text("kept")])), changed(1, last: 1))
                    try expect(db.run(execute("PRAGMA user_version = 7")), changed(0, last: 1))
                    try check(FileManager.default.fileExists(atPath: path + "-wal"), "The database keeps no write-ahead log.")
                    try expect(db.run(execute("VACUUM;")), changed(0, last: 1))
                    for sql in ["VACUUM INTO '\(path)-copy'", "/**/ vacuum main into '\(path)-copy'"] {
                        try check(db.run(execute(sql)) == [221, 4] && !FileManager.default.fileExists(atPath: path + "-copy"), "\(sql) wrote a file.")
                    }
                    // A commit waits for the disk itself, and so does a checkpoint.
                    try expect(db.run(query("PRAGMA synchronous")), result(["synchronous"], [[.int(2)]]))
                    try expect(db.run(query("PRAGMA fullfsync")), result(["fullfsync"], [[.int(1)]]))
                    try with(path, readOnly: true) { reader in
                        let refused = reader.run(execute("DROP TABLE t"))
                        try check(refused.starts(with: [219, UInt8(SQLITE_READONLY)]), "\(refused)")
                        try check(reader.run(execute("CREATE TEMP TABLE shown (id INTEGER)")).first == 0, "A temporary table was refused.")
                    }
                }
                // The system's SQLite keeps the log's file, and empties it.
                try check((try? Data(contentsOf: URL(fileURLWithPath: path + "-wal")))?.isEmpty ?? true, "The last close did not write its log back.")
                try with(path) { db in
                    try expect(db.run(query("SELECT a, (SELECT user_version FROM pragma_user_version) AS v FROM t")), result(["a", "v"], [[.text("kept"), .int(7)]]))
                }
            }
        },
        Case("SqliteDatabaseTests.aSecondWriterIsToldAtOnce") {
            try temporary { path in
                try with(path) { db in
                    _ = db.run(execute("CREATE TABLE t (a)"))
                    var writer: OpaquePointer?
                    try check(sqlite3_open_v2(path, &writer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, "No second connection.")
                    defer { sqlite3_close_v2(writer) }
                    try check(sqlite3_exec(writer, "BEGIN IMMEDIATE; INSERT INTO t VALUES (1)", nil, nil, nil) == SQLITE_OK, "The other writer could not begin.")
                    try check(db.run(execute("INSERT INTO t VALUES (2)")).starts(with: [222]), "A second writer was not refused.")
                    try expect(db.run(query("SELECT count(*) AS n FROM t")), result(["n"], [[.int(0)]]))
                }
            }
        },
        Case("SqliteDatabaseTests.aLockedFileIsBusyWhileAStatementIsCompiled") {
            try temporary { path in
                var owner: OpaquePointer?
                try check(sqlite3_open(path, &owner) == SQLITE_OK, "The file's owner could not open it.")
                defer { sqlite3_close_v2(owner) }
                try check(sqlite3_exec(owner, "CREATE TABLE t (a)", nil, nil, nil) == SQLITE_OK, "No table.")
                try with(path, readOnly: true) { db in
                    // The first statement reads the tables' definitions.
                    try check(sqlite3_exec(owner, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK, "The owner could not lock the file.")
                    try check(db.run(query("SELECT * FROM t")).starts(with: [222]), "A locked file was not busy.")
                    try check(sqlite3_exec(owner, "COMMIT", nil, nil, nil) == SQLITE_OK, "The owner could not commit.")
                    try expect(db.run(query("SELECT * FROM t")), result(["a"], []))
                }
            }
        },
        Case("SqliteDatabaseTests.aCopyWithoutItsLogOpensAndGetsNoFile") {
            try temporary { path in
                try with(path) { db in
                    _ = db.run(execute("CREATE TABLE t (a)"))
                    _ = db.run(execute("INSERT INTO t VALUES (1)"))
                }
                let copy = path + " a?b#50%é.db"
                try FileManager.default.copyItem(atPath: path, toPath: copy)
                defer { unlink(copy); unlink(copy + "-wal"); unlink(copy + "-shm") }
                guard case .opened(let file) = FileEntry.open(copy) else { return try check(false, "The copy did not open.") }
                try check(file.isStillDatabase(at: copy), "The header does not say what the file is.")
                try with(copy, readOnly: true, still: file) { db in
                    try expect(db.run(query("SELECT a FROM t")), result(["a"], [[.int(1)]]))
                    for end in ["-wal", "-shm"] { try check(!FileManager.default.fileExists(atPath: copy + end), "A \(end) file appeared beside the copy.") }
                }
                try Data().write(to: URL(fileURLWithPath: copy + "-wal"))
                try check(!file.isStillDatabase(at: copy), "A database with a log can change.")
            }
        },
        Case("SqliteDatabaseTests.aStillFileThatChangesGivesNoRows") {
            try temporary { path in
                try with(path) { db in
                    _ = db.run(execute("CREATE TABLE t (a)"))
                    _ = db.run(execute("INSERT INTO t VALUES (1)"))
                }
                // The system's SQLite leaves the log beside a closed database.
                let copy = path + " copy.db"
                try FileManager.default.copyItem(atPath: path, toPath: copy)
                defer { unlink(copy); unlink(copy + "-wal"); unlink(copy + "-shm") }
                guard case .opened(let file) = FileEntry.open(copy) else { return try check(false, "The copy did not open.") }
                try check(file.isStillDatabase(at: copy), "The copy has a log.")
                try with(copy, readOnly: true, still: file) { db in
                    try expect(db.run(query("SELECT count(*) FROM t")), result(["count(*)"], [[.int(1)]]))
                    var owner: OpaquePointer?
                    try check(sqlite3_open(copy, &owner) == SQLITE_OK, "The owner did not open.")
                    defer { sqlite3_close(owner) }
                    try check(sqlite3_exec(owner, "INSERT INTO t VALUES (2); PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK, "The owner did not write.")
                    for sql in ["SELECT count(*) FROM t", "SELECT nothing FROM t"] { try expect(db.run(query(sql)), [223]) }
                }
                // It opens when SQLite finds nothing wrong, and gives no rows then either.
                do {
                    try with(copy, readOnly: true, still: file) { db in try expect(db.run(query("SELECT a FROM t")), [223]) }
                } catch SqliteDatabase.Failure.fileChanged {}
            }
        },
        Case("SqliteDatabaseTests.aDamagedFileDoesNotOpen") {
            try temporary { path in
                try Data("This is not a database, and it is longer than a header is.".utf8 + [UInt8](repeating: 7, count: 4096)).write(to: URL(fileURLWithPath: path))
                for readOnly in [false, true] {
                    do {
                        try with(path, readOnly: readOnly) { _ in }
                        try check(false, "A damaged database opened.")
                    } catch let failure as SqliteDatabase.Failure {
                        try check(SqliteDatabase.answer(failure).starts(with: [219, UInt8(SQLITE_NOTADB)]), "\(failure)")
                    }
                }
            }
        },
    ]

    private static func temporary(_ body: (String) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { for end in ["", "-wal", "-shm"] { unlink(path + end) } }
        try body(path)
    }
}
