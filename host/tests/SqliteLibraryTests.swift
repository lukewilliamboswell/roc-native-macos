import Foundation
@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum SqliteLibraryTests {
    private static func withDirectory(_ body: (URL) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try body(root)
    }

    private static func failure(_ body: () throws -> Void) throws -> SqliteLibrary.Failure {
        do {
            try body()
        } catch let problem as SqliteLibrary.Failure {
            return problem
        }
        throw CheckFailure(message: "SQLite unexpectedly succeeded.", file: #filePath, line: #line)
    }

    nonisolated private static func label(_ id: Int64) -> String {
        id.isMultiple(of: 2) ? "" : "録音 '🎛' — sample \(id)"
    }

    static let cases: [Case] = [
        Case("SqliteLibraryTests.systemBuild") {
            print("System SQLite \(SqliteLibrary.version), sqlite3_threadsafe() = \(SqliteLibrary.threadsafe)")
            try SqliteLibrary.requireMutexes(SqliteLibrary.threadsafe)
            let problem = try failure { try SqliteLibrary.requireMutexes(0) }
            try check(problem.message == "This Mac's SQLite \(SqliteLibrary.version) was built without thread safety.",
                      "Missing SQLite threading diagnostic.")
            let memory = try SqliteLibrary(path: ":memory:", flags: SqliteLibrary.serialized)
            let journal = try failure { try memory.enableWAL() }
            try check(journal.message == "SQLite could not put :memory: in write-ahead mode (it answered memory).",
                      "An in-memory database cannot enter WAL mode.")
        },
        Case("SqliteLibraryTests.walRoundTrip") {
            try withDirectory { directory in
                let path = directory.appendingPathComponent("capture.sqlite").path
                let writer = try SqliteLibrary(path: path, flags: SqliteLibrary.writer)
                try writer.enableWAL()
                try writer.execute("CREATE TABLE samples(id INTEGER PRIMARY KEY, label TEXT, absent INTEGER)")
                let insert = try writer.prepare("INSERT INTO samples VALUES (?1, ?2, ?3)")
                func append(_ range: Range<Int64>) throws {
                    try writer.execute("BEGIN IMMEDIATE")
                    for id in range {
                        try insert.bind(id, at: 1)
                        try insert.bind(label(id), at: 2)
                        try insert.bindNull(at: 3)
                        try check(try !insert.step(), "An insert unexpectedly returned a row.")
                        try insert.reset()
                    }
                }
                try append(0..<10_000)
                try writer.execute("COMMIT")
                let reader = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
                try append(10_000..<20_000)
                // A read transaction begun while the writer is active retains
                // its snapshot across the commit. A fresh one sees every row.
                let snapshot = try reader.prepare("SELECT count(*) FROM samples")
                try check(try snapshot.step(), "The row count is missing.")
                try check(snapshot.integer(0) == 10_000, "Reader saw uncommitted writes.")
                try writer.execute("COMMIT")
                let rows = try reader.prepare("SELECT id, label, absent FROM samples ORDER BY id")
                for end: Int64 in [10_000, 20_000] {
                    for id in 0..<end {
                        try check(try rows.step(), "Missing row \(id).")
                        try check(rows.integer(0) == id, "Wrong integer in row \(id).")
                        try check(try rows.text(1) == label(id), "Wrong text in row \(id).")
                        try check(rows.integer(2) == nil, "NULL read as a number.")
                        try check(try rows.text(2) == nil, "NULL read as text.")
                    }
                    try check(try !rows.step(), "The reader lost its snapshot.")
                    try rows.reset()
                    try snapshot.reset()
                }
            }
        },
        Case("SqliteLibraryTests.openFailure") {
            try withDirectory { directory in
                let path = directory.appendingPathComponent("missing/capture.sqlite").path
                let problem = try failure { _ = try SqliteLibrary(path: path, flags: SqliteLibrary.writer) }
                try check(problem.code & 0xff == 14, "Expected SQLITE_CANTOPEN, got \(problem.code).")
                try check(problem.message == "SQLite could not open \(path) (unable to open database file, code \(problem.code)).",
                          problem.message)
            }
        },
        Case("SqliteLibraryTests.statementLifetimeAndErrors") {
            let db = try SqliteLibrary(path: ":memory:", flags: SqliteLibrary.writer)
            try db.execute("CREATE TABLE ids(id INTEGER PRIMARY KEY)")
            try db.execute("INSERT INTO ids VALUES (1)")
            let duplicate = try db.prepare("INSERT INTO ids VALUES (1)")
            let problem = try failure { _ = try duplicate.step() }
            try check(problem.code == 1555 && problem.message.contains("code 1555"),
                      "Expected extended SQLITE_CONSTRAINT_PRIMARYKEY, got \(problem.message)")
            let reset = try failure { try duplicate.reset() }
            try check(reset.code == problem.code, "Reset lost the evaluation error.")
            let retained = try SqliteLibrary(path: ":memory:", flags: SqliteLibrary.writer).prepare("SELECT ?1")
            try retained.bind(Int64.min, at: 1)
            try check(try retained.step(), "Statement outlived its connection.")
            try check(retained.integer(0) == Int64.min, "Lost a signed 64-bit integer.")
        },
        Case("SqliteLibraryTests.hostSQL") {
            try check(!SqliteLibrary.journalMode.contains("\""), "Host SQL contains a double quote.")
            let db = try SqliteLibrary(path: ":memory:", flags: SqliteLibrary.writer)
            for invalid in ["SELECT \"text\"", "SELECT 1\0; SELECT 2"] {
                _ = try failure { _ = try db.prepare(invalid) }
                _ = try failure { try db.execute(invalid) }
            }
            let statement = try db.prepare("SELECT ?1")
            _ = try failure { try statement.bind("first\0second", at: 1) }
            _ = try failure { _ = try db.prepare("") }
        },
    ]
}
