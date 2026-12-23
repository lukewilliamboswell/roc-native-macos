// One SQLite connection of an app. It runs a request's bytes and gives an
// answer's bytes, as `platform/Sqlite.roc` writes and reads them. One holder has
// it at a time, on different threads at different times. No statement outlives
// a call.
import Foundation
import HostCore
import RocHost
import SQLite3
import Synchronization

final class SqliteDatabase: ExclusiveResource, @unchecked Sendable {
    /// What an answer's status byte and its payload say.
    enum Failure: Error {
        case sql(code: Int32, message: String)
        case notPrepared(code: Int32, message: String)
        case refused(Refusal)
        /// Another program wrote to the file that this reads without locks.
        case fileChanged
    }

    enum Refusal {
        case notOneStatement, notAQuery, returnsRows, forbidden
        case parameters(expected: Int, given: Int)
        case rowTooLarge(limit: Int)
    }

    /// The work of the statements since it was last taken.
    struct Work: Equatable { var steps = 0, prepares = 0, rows = 0 }

    static let maxBytes = 16 << 20
    private let maxRows: Int

    private let db: OpaquePointer
    private let valueLimit: Int
    /// The file, when SQLite reads it without locks.
    private let still: FileEntry?
    /// The databases that keep no write-ahead log, which the console says once.
    private static let withoutLog = Mutex(Set<String>())
    private(set) var work = Work()
    /// The authorizer denied something. SQLite has no code of its own for it.
    private var isDenied = false
    /// VACUUM runs a transaction of its own, after it attached its file.
    private var isVacuum = false
    /// The app's statement is compiled, and does not run yet.
    private var isCompiling = false

    /// `stop` is called while a statement runs and ends it with a value other
    /// than 0. It has no context, because the job that uses the connection
    /// can change. SQLite reads a `still` file without locks and makes no file
    /// beside it, so each answer from it is given only while the file is the one
    /// that was opened.
    init(path: String, readOnly: Bool, still: FileEntry? = nil, maxRows: Int = 100_000, stop: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Int32) throws(Failure) {
        guard sqlite3_threadsafe() != 0 else { fatal("this Mac's SQLite was built without thread safety, so no job can use it") }
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(still == nil ? path : Self.stillURI(path), &opened, mode | SQLITE_OPEN_FULLMUTEX | (still == nil ? 0 : SQLITE_OPEN_URI), nil)
        guard status == SQLITE_OK, let opened else {
            defer { sqlite3_close_v2(opened) }
            throw Self.failure(opened, status)
        }
        db = opened
        self.maxRows = maxRows
        self.still = still
        _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Self.maxBytes))
        _ = sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 1 << 20)
        _ = sqlite3_limit(db, SQLITE_LIMIT_VARIABLE_NUMBER, 32_766)
        // SQLite keeps its own maximum when that is lower.
        valueLimit = Int(sqlite3_limit(db, SQLITE_LIMIT_LENGTH, -1))
        sqlite3_progress_handler(db, 1000, stop, nil)
        do throws(Failure) {
            try execute("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY")
            if readOnly {
                // Read the header now, so a file that is no database fails here.
                try execute("PRAGMA schema_version")
            } else if path != ":memory:" {
                // The system's build syncs no commit in this mode unless asked,
                // and its syncs stop at the drive's own cache unless asked.
                try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON")
                let mode = try journalMode()
                if mode != "wal", Self.withoutLog.withLock({ $0.insert(path).inserted }) {
                    fputs("roc-native-macos: \(path) keeps no write-ahead log (its journal mode is \(mode)), so its readers and its writer wait for each other\n", __stderrp)
                }
            }
        } catch {
            sqlite3_close_v2(db)
            throw isChanged ? .fileChanged : error
        }
        // The connection closes before this object ends.
        sqlite3_set_authorizer(db, Self.authorize, Unmanaged.passUnretained(self).toOpaque())
    }

    private var isChanged: Bool { still.map { !$0.isUnchanged } ?? false }

    private func journalMode() throws(Failure) -> String {
        let sql: StaticString = "PRAGMA journal_mode"
        let (compiled, _) = try compile(UnsafeRawBufferPointer(start: sql.utf8Start, count: sql.utf8CodeUnitCount))
        guard let statement = compiled else { return "unknown" }
        defer { sqlite3_finalize(statement) }
        return try step(statement) ? sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "unknown" : "unknown"
    }

    /// The header of a file in write-ahead mode has 2 for the versions that
    /// write and read it.
    static func isWriteAhead(header: UnsafeRawBufferPointer) -> Bool { header.count >= 20 && header[18] == 2 && header[19] == 2 }

    /// Each byte that could mean something in a URI is written as a number.
    private static func stillURI(_ path: String) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var uri = Array("file:".utf8)
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "/"): uri.append(byte)
            default: uri += [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
            }
        }
        return String(decoding: uri, as: UTF8.self) + "?immutable=1"
    }

    /// The last connection to a file writes its log back here, which can take
    /// long.
    func close() { sqlite3_close_v2(db) }

    func takeWork() -> Work {
        defer { work = Work() }
        return work
    }

    // MARK: Requests

    /// Run one request and give its answer. The platform writes requests, so
    /// a malformed one is a fault of the host's.
    func run(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        let answer = perform(request)
        // What SQLite read can mix two versions of the file, and so can its error.
        return isChanged ? Self.answer(.fileChanged) : answer
    }

    private func perform(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        var input = SqliteInput(bytes: request)
        isDenied = false
        isVacuum = false
        do throws(Failure) {
            switch input.u8() {
            case 0: return try query(&input)
            case 1: return try change(&input)
            case let other: fatal("unknown SQLite request \(other)")
            }
        } catch { return Self.answer(error) }
    }

    private func query(_ input: inout SqliteInput) throws(Failure) -> [UInt8] {
        let maxRows = min(Int(input.u32()), self.maxRows)
        let statement = try prepare(input.text())
        defer { finish(statement) }
        guard sqlite3_column_count(statement) > 0, sqlite3_stmt_readonly(statement) != 0 else { throw .refused(.notAQuery) }
        try bind(&input, to: statement)
        // SQLite may compile the statement again at its first step, when the
        // tables changed, so the columns are read after it.
        var more = try step(statement)
        let width = sqlite3_column_count(statement)
        var answer: [UInt8] = [0, 0]
        Wire.putU32(&answer, UInt32(width))
        Wire.putU32(&answer, 0)
        for column in 0..<width {
            guard let name = sqlite3_column_name(statement, column) else { throw Self.failure(db, SQLITE_NOMEM) }
            Self.put(&answer, UnsafeRawBufferPointer(start: name, count: strlen(name)))
        }
        var count = 0
        while more, count < maxRows {
            var size = 0
            for column in 0..<width { size += Self.size(statement, column) }
            if size > Self.maxBytes { throw .refused(.rowTooLarge(limit: valueLimit)) }
            if answer.count + size > Self.maxBytes, count > 0 { break }
            for column in 0..<width { Self.put(&answer, statement, column) }
            count += 1
            more = try step(statement)
        }
        work.rows += count
        answer[1] = more ? 1 : 0
        for i in 0..<4 { answer[6 + i] = UInt8(truncatingIfNeeded: count >> (8 * i)) }
        return answer
    }

    /// `sqlite3_changes` keeps its last value after a statement that changes
    /// no table's rows, such as CREATE TABLE.
    private func change(_ input: inout SqliteInput) throws(Failure) -> [UInt8] {
        let statement = try prepare(input.text())
        defer { finish(statement) }
        guard sqlite3_column_count(statement) == 0 else { throw .refused(.returnsRows) }
        try bind(&input, to: statement)
        let before = sqlite3_total_changes(db)
        while try step(statement) {}
        return answer(changed: sqlite3_total_changes(db) == before ? 0 : Int(sqlite3_changes(db)))
    }

    private func answer(changed: Int) -> [UInt8] {
        var answer: [UInt8] = [0]
        Wire.putU64(&answer, UInt64(changed))
        Wire.putI64(&answer, sqlite3_last_insert_rowid(db))
        return answer
    }

    private func execute(_ sql: String) throws(Failure) {
        let status = sqlite3_exec(db, sql, nil, nil, nil)
        if status != SQLITE_OK { throw Self.failure(db, status) }
    }

    // MARK: Statements

    private func prepare(_ sql: UnsafeRawBufferPointer) throws(Failure) -> OpaquePointer {
        // SQLite stops reading at a zero byte.
        guard !sql.contains(0) else { throw .refused(.notOneStatement) }
        var (compiled, rest) = try compile(sql)
        guard let statement = compiled else { throw .refused(.notOneStatement) }
        // White space and comments may follow, and nothing else.
        while !rest.isEmpty {
            do throws(Failure) { (compiled, rest) = try compile(rest) } catch {
                finish(statement)
                throw .refused(.notOneStatement)
            }
            if let compiled {
                sqlite3_finalize(compiled)
                finish(statement)
                throw .refused(.notOneStatement)
            }
        }
        work.prepares += 1
        return statement
    }

    private func compile(_ sql: UnsafeRawBufferPointer) throws(Failure) -> (OpaquePointer?, UnsafeRawBufferPointer) {
        guard let start = sql.baseAddress?.assumingMemoryBound(to: CChar.self), !sql.isEmpty else { return (nil, sql) }
        var statement: OpaquePointer?, tail: UnsafePointer<CChar>?
        isCompiling = true
        defer { isCompiling = false }
        let status = sqlite3_prepare_v2(db, start, Int32(clamping: sql.count), &statement, &tail)
        guard status == SQLITE_OK else {
            if isDenied { throw .refused(.forbidden) }
            // SQLite reads the tables' definitions here, so it can also find the
            // database busy or damaged.
            guard case .sql(let code, let message) = Self.failure(db, status), status == SQLITE_ERROR || status == SQLITE_TOOBIG else { throw Self.failure(db, status) }
            throw .notPrepared(code: code, message: message)
        }
        return (statement, UnsafeRawBufferPointer(rebasing: sql[(tail.map { $0 - start } ?? sql.count)...]))
    }

    private func step(_ statement: OpaquePointer) throws(Failure) -> Bool {
        let status = sqlite3_step(statement)
        switch status {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case _ where isDenied: throw .refused(.forbidden)
        case SQLITE_TOOBIG where sqlite3_column_count(statement) > 0: throw .refused(.rowTooLarge(limit: valueLimit))
        default: throw Self.failure(db, status)
        }
    }

    private func finish(_ statement: OpaquePointer) {
        work.steps += Int(sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 0))
        sqlite3_finalize(statement)
    }

    /// An empty blob needs an address, because SQLite reads none as NULL.
    private static var empty: UnsafeRawPointer { UnsafeRawPointer(("\0" as StaticString).utf8Start) }

    /// Bind the cells that come next in the request. SQLite reads text and
    /// blobs from the request itself, which outlives the statement.
    private func bind(_ input: inout SqliteInput, to statement: OpaquePointer) throws(Failure) {
        let given = Int(input.u32()), expected = Int(sqlite3_bind_parameter_count(statement))
        guard given == expected else { throw .refused(.parameters(expected: expected, given: given)) }
        for index in 0..<Int32(given) {
            let at = index + 1, status: Int32
            switch input.u8() {
            case 0: status = sqlite3_bind_null(statement, at)
            case 1: status = sqlite3_bind_int64(statement, at, Int64(bitPattern: input.u64()))
            case 2: status = sqlite3_bind_double(statement, at, Double(bitPattern: input.u64()))
            case 3:
                let text = input.text()
                let start = text.baseAddress ?? Self.empty
                status = sqlite3_bind_text64(statement, at, start.assumingMemoryBound(to: CChar.self), UInt64(text.count), nil, UInt8(SQLITE_UTF8))
            case 4:
                let blob = input.text()
                status = sqlite3_bind_blob64(statement, at, blob.isEmpty ? Self.empty : blob.baseAddress, UInt64(blob.count), nil)
            case let other: fatal("unknown SQLite cell \(other)")
            }
            if status != SQLITE_OK { throw Self.failure(db, status) }
        }
    }

    // MARK: Answers

    /// How many bytes a cell takes in an answer.
    private static func size(_ statement: OpaquePointer, _ column: Int32) -> Int {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: 1
        case SQLITE_INTEGER, SQLITE_FLOAT: 9
        default: 5 + Int(sqlite3_column_bytes(statement, column))
        }
    }

    private static func put(_ answer: inout [UInt8], _ statement: OpaquePointer, _ column: Int32) {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: answer.append(0)
        case SQLITE_INTEGER:
            answer.append(1)
            Wire.putI64(&answer, sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            answer.append(2)
            Wire.putU64(&answer, sqlite3_column_double(statement, column).bitPattern)
        case let kind:
            // Ask for the value before its length, which it may change.
            answer.append(kind == SQLITE_TEXT ? 3 : 4)
            let start = kind == SQLITE_TEXT ? UnsafeRawPointer(sqlite3_column_text(statement, column)) : sqlite3_column_blob(statement, column)
            put(&answer, UnsafeRawBufferPointer(start: start, count: start == nil ? 0 : Int(sqlite3_column_bytes(statement, column))))
        }
    }

    private static func put(_ answer: inout [UInt8], _ bytes: UnsafeRawBufferPointer) {
        Wire.putU32(&answer, UInt32(bytes.count))
        answer.append(contentsOf: bytes)
    }

    static func answer(_ failure: Failure) -> [UInt8] {
        var answer: [UInt8]
        switch failure {
        case .sql(let code, _) where code & 0xff == SQLITE_BUSY:
            // The job waits and asks again. This clock says for how long.
            answer = [222]
            Wire.putU64(&answer, HostClock.now() / 1_000_000)
        case .sql(let code, let message):
            answer = [219]
            Wire.putU32(&answer, UInt32(bitPattern: code))
            answer.append(contentsOf: message.utf8)
        case .notPrepared(let code, let message):
            answer = [220]
            Wire.putU32(&answer, UInt32(sqlite3_libversion_number()))
            Wire.putU32(&answer, UInt32(bitPattern: code))
            answer.append(contentsOf: message.utf8)
        case .fileChanged: answer = [223]
        case .refused(.notOneStatement): answer = [221, 0]
        case .refused(.notAQuery): answer = [221, 1]
        case .refused(.returnsRows): answer = [221, 2]
        case .refused(.parameters(let expected, let given)):
            answer = [221, 3]
            Wire.putU64(&answer, UInt64(expected))
            Wire.putU64(&answer, UInt64(given))
        case .refused(.forbidden): answer = [221, 4]
        case .refused(.rowTooLarge(let limit)):
            answer = [221, 6]
            Wire.putU64(&answer, UInt64(limit))
        }
        return answer
    }

    private static func failure(_ db: OpaquePointer?, _ status: Int32) -> Failure {
        let extended = db.map { sqlite3_extended_errcode($0) } ?? status
        return .sql(code: extended & 0xff == status & 0xff ? extended : status, message: String(cString: sqlite3_errmsg(db)))
    }

    // MARK: What a statement may do

    /// Metadata an app may ask for, and settings it may read. SQLite's own FTS5
    /// and R-tree read the last two.
    private static let metadata: Set = ["table_info", "table_xinfo", "index_list", "index_info", "index_xinfo", "foreign_key_list"]
    private static let settings: Set = ["foreign_keys", "synchronous", "fullfsync", "schema_version", "page_count", "data_version", "page_size"]

    /// Refuse what would leave the database's file, load code or begin a
    /// transaction. The system's `fts3_tokenizer` takes the address of code
    /// from SQL. `user_version` is the app's own number.
    private static let authorize: @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?
    ) -> Int32 = { connection, action, first, second, _, _ in
        guard let connection else { return SQLITE_DENY }
        let database = Unmanaged<SqliteDatabase>.fromOpaque(connection).takeUnretainedValue(), allowed: Bool
        switch action {
        // VACUUM attaches a temporary file as it runs, which has no name. VACUUM INTO names its file.
        case SQLITE_ATTACH:
            allowed = !database.isCompiling && first.map { $0.pointee == 0 } ?? false
            database.isVacuum = allowed
        case SQLITE_TRANSACTION: allowed = database.isVacuum
        case SQLITE_DETACH, SQLITE_SAVEPOINT: allowed = false
        case SQLITE_FUNCTION:
            let name = second.map { String(cString: $0).lowercased() } ?? ""
            allowed = name != "load_extension" && name != "fts3_tokenizer"
        case SQLITE_PRAGMA:
            let name = first.map { String(cString: $0).lowercased() } ?? ""
            allowed = name == "user_version" || metadata.contains(name) || second == nil && settings.contains(name)
        default: allowed = true
        }
        if !allowed { database.isDenied = true }
        return allowed ? SQLITE_OK : SQLITE_DENY
    }
}

/// Reads a request in place.
struct SqliteInput {
    let bytes: UnsafeRawBufferPointer
    var at = 0

    init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    mutating func u8() -> UInt8 { UInt8(truncatingIfNeeded: number(1)) }
    mutating func u32() -> UInt32 { UInt32(truncatingIfNeeded: number(4)) }
    mutating func u64() -> UInt64 { number(8) }

    mutating func text() -> UnsafeRawBufferPointer {
        let count = Int(u32())
        return take(count)
    }

    private mutating func number(_ count: Int) -> UInt64 {
        take(count).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private mutating func take(_ count: Int) -> UnsafeRawBufferPointer {
        guard count <= bytes.count - at else { fatal("a SQLite request is short") }
        defer { at += count }
        return UnsafeRawBufferPointer(rebasing: bytes[at..<at + count])
    }
}
