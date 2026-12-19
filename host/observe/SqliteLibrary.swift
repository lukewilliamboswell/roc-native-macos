// A single owner uses each connection. A prepared statement keeps that
// connection alive until sqlite3_finalize has released its last reference.
import SQLite3

final class SqliteLibrary {
    struct Failure: Error, CustomStringConvertible {
        var description: String { message }
        let code: Int32
        let message: String
    }

    static var version: String { String(cString: sqlite3_libversion()) }
    static var threadsafe: Int32 { sqlite3_threadsafe() }

    static let reader = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    static let writer = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
    // The launcher has already reserved the path with O_EXCL.
    static let capture = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
    static let serialized = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    static let journalMode = "PRAGMA journal_mode = WAL"

    private let db: OpaquePointer
    private let path: String

    init(path: String, flags: Int32) throws {
        try Self.requireMutexes(Self.threadsafe)
        guard !path.utf8.contains(0) else {
            throw Failure(code: SQLITE_MISUSE, message: "A SQLite file path cannot contain a zero byte.")
        }
        var opened: OpaquePointer?
        let rc = sqlite3_open_v2(path, &opened, flags, nil)
        guard rc == SQLITE_OK, let connection = opened else {
            let problem = Self.failure(opened, rc, "open \(path)")
            if let opened { sqlite3_close_v2(opened) }
            throw problem
        }
        self.path = path
        db = connection
    }

    deinit { sqlite3_close_v2(db) }

    static func requireMutexes(_ supported: Int32) throws {
        if supported == 0 {
            throw Failure(code: SQLITE_ERROR, message: "This Mac's SQLite \(version) was built without thread safety.")
        }
    }

    /// SQLite can report success yet retain the old journal mode.
    func enableWAL() throws {
        let query = try prepare(Self.journalMode)
        let mode = try query.step() ? query.text(0) : nil
        guard mode == "wal" else {
            throw Failure(code: SQLITE_ERROR, message: "SQLite could not put \(path) in write-ahead mode (it answered \(mode ?? "nothing")).")
        }
    }

    /// SQL is fixed by the host. Use bind parameters for all input values.
    private func validate(_ sql: String) throws {
        guard !sql.utf8.contains(34), !sql.utf8.contains(0) else {
            throw Failure(code: SQLITE_MISUSE, message: "Host SQL cannot contain a double quote or a zero byte.")
        }
    }

    func execute(_ sql: String) throws {
        try validate(sql)
        try check(sqlite3_exec(db, sql, nil, nil, nil), "execute the statement")
    }

    func prepare(_ sql: String) throws -> Statement {
        try validate(sql)
        var compiled: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &compiled, nil)
        try check(rc, "prepare the statement")
        guard let compiled else {
            throw Failure(code: SQLITE_MISUSE, message: "SQLite needs a statement to prepare.")
        }
        return Statement(connection: self, statement: compiled)
    }

    private func check(_ result: Int32, _ operation: String) throws {
        if result != SQLITE_OK { throw Self.failure(db, result, operation) }
    }

    /// Copy diagnostics before cleanup can replace the connection's error.
    private static func failure(_ connection: OpaquePointer?, _ result: Int32, _ operation: String) -> Failure {
        let detail = String(cString: sqlite3_errmsg(connection))
        let extended = connection.map { sqlite3_extended_errcode($0) } ?? result
        let code = extended == SQLITE_OK ? result : extended
        return Failure(code: code, message: "SQLite could not \(operation) (\(detail), code \(code)).")
    }

    final class Statement {
        private let connection: SqliteLibrary
        private let statement: OpaquePointer
        private var hasRow = false

        fileprivate init(connection: SqliteLibrary, statement: OpaquePointer) {
            self.connection = connection
            self.statement = statement
        }

        // Any evaluation error has already been reported by step().
        deinit { sqlite3_finalize(statement) }

        func bind(_ value: Int64, at index: Int32) throws {
            try connection.check(sqlite3_bind_int64(statement, index, value), "bind an integer")
        }

        func bind(_ value: String, at index: Int32) throws {
            // Capture text is NUL-terminated. Reject truncation on both
            // Swift and C strings and copy the bytes before leaving Swift.
            guard !value.utf8.contains(0) else {
                throw Failure(code: SQLITE_MISUSE, message: "SQLite capture text cannot contain a zero byte.")
            }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let rc = value.withCString { sqlite3_bind_text(statement, index, $0, -1, transient) }
            try connection.check(rc, "bind text")
        }

        func bindNull(at index: Int32) throws {
            try connection.check(sqlite3_bind_null(statement, index), "bind NULL")
        }

        /// True for each row and false when the statement has finished.
        func step() throws -> Bool {
            let rc = sqlite3_step(statement)
            hasRow = rc == SQLITE_ROW
            if !hasRow && rc != SQLITE_DONE {
                throw SqliteLibrary.failure(connection.db, rc, "step the statement")
            }
            return hasRow
        }

        /// Reset preserves bindings. Bind every parameter again for a new row.
        func reset() throws {
            hasRow = false
            try connection.check(sqlite3_reset(statement), "reset the statement")
        }

        private func isNull(_ column: Int32) -> Bool {
            precondition(hasRow, "Read a SQLite column only while positioned on a row.")
            return sqlite3_column_type(statement, column) == SQLITE_NULL
        }

        func integer(_ column: Int32) -> Int64? {
            isNull(column) ? nil : sqlite3_column_int64(statement, column)
        }

        func text(_ column: Int32) throws -> String? {
            if isNull(column) { return nil }
            guard let bytes = sqlite3_column_text(statement, column) else {
                throw SqliteLibrary.failure(connection.db, SQLITE_NOMEM, "read a text column")
            }
            return String(cString: bytes)
        }
    }
}
