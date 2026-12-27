// One SQLite connection of an app. It runs a request's bytes and gives an
// answer's bytes, as `platform/Sqlite.roc` writes and reads them. One holder has
// it at a time, on different threads at different times. A statement outlives a
// call only for `SqliteRows`.
import Foundation
import HostCore
import HostObserve
import RocABI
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

    /// There is no folder to put a database in.
    static func noFolder(_ why: RunFolder.Failure) -> Failure {
        .sql(code: why.code == ENOSPC || why.code == EDQUOT ? SQLITE_FULL : SQLITE_CANTOPEN, message: "no folder for temporary databases: \(why.message)")
    }

    enum Refusal {
        case notOneStatement, notAQuery, returnsRows, forbidden, undone
        case parameters(expected: Int, given: Int)
        case rowTooLarge(limit: Int)
    }

    static let maxBytes = 16 << 20
    /// What one call reads of a stream of rows.
    static let pieceRows = 256, pieceBytes = 256 << 10
    private let maxRows: Int

    private let db: OpaquePointer
    private let valueLimit: Int
    /// The file that a person picked, when SQLite reads it without locks. Its open
    /// descriptor says whether the file is still the one that was opened.
    private let still: FileEntry?
    /// The file that a person picked. SQLite can open its path again later, and the app
    /// may use that only while something holds the file.
    private let picked: FileEntry?
    /// The databases that keep no write-ahead log, which the console says once.
    private static let withoutLog = Mutex(Set<String>())
    /// The paths of the files that a connection gives a write-ahead log now. SQLite can
    /// refuse both of two that do so at once to a new file, so the second is refused here
    /// before it touches the file. Its job asks again, and holds no thread meanwhile.
    private static let opening = Mutex(Set<String>())
    static let isOpening = "another job opens the database"
    private let readOnly: Bool
    private let room: AppDatabases.Room?
    /// The pages of `room` that SQLite knows.
    private var pages = 0
    /// Where the statements count what they do. The job that has the connection
    /// can change, and nobody has it while it closes on the closing queue.
    private let counts: () -> RequestWork?
    /// The authorizer denied something. SQLite has no code of its own for it.
    private var isDenied = false
    /// VACUUM runs a transaction of its own, after it attached its file.
    private var isVacuum = false
    /// The host itself begins or ends a transaction.
    private var isHost = false

    enum Transaction {
        case none, open
        /// SQLite undid it after a failure. Nothing runs before the job ends it.
        case undone
    }

    /// The job began one and has not ended it.
    private var hasBegun = false
    /// The job ended it, and SQLite has not undone it yet. Nothing runs before that.
    private var mustUndo = false
    var transaction: Transaction { !hasBegun ? .none : sqlite3_get_autocommit(db) == 0 ? .open : .undone }
    /// The rows that jobs still read.
    private var streams: [SqliteRows] = []
    /// Whether another connection can wait for this one: for its transaction, or without
    /// a write-ahead log also for a statement that is at a row.
    private var hasWriters = false, hasReaders = false
    /// Another job can wait for this connection now. So the job that has it keeps its
    /// thread also after its slice, until this ends.
    private(set) var isInTheWay = false {
        didSet {
            if isInTheWay != oldValue { WorkerContext.current?.pointee.thread.keepsThread(isInTheWay) }
        }
    }
    /// The app's statement is compiled, and does not run yet.
    private var isCompiling = false

    /// `stop` is called while a statement runs and ends it with a value other
    /// than 0. It has no context, because the job that uses the connection
    /// can change. The database can grow into `room`. SQLite reads a `still` file
    /// without locks and makes no file beside it, so each answer from it is given
    /// only while the file is the one that was opened. A database that does not last goes
    /// with this run of the app, so none of its commits waits for the disk.
    init(path: String, readOnly: Bool, lasts: Bool = true, picked: FileEntry? = nil, still: FileEntry? = nil, maxRows: Int = 100_000, room: AppDatabases.Room? = nil,
         counts: @escaping () -> RequestWork? = { WorkerContext.current?.pointee.thread.files.work },
         stop: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Int32) throws(Failure) {
        guard sqlite3_threadsafe() != 0 else { fatal("this Mac's SQLite was built without thread safety, so no job can use it") }
        let givesLog = !readOnly && path != ":memory:"
        guard !givesLog || Self.opening.withLock({ $0.insert(path).inserted }) else { throw .sql(code: SQLITE_BUSY, message: Self.isOpening) }
        defer { if givesLog { Self.opening.withLock { _ = $0.remove(path) } } }
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(still != nil ? Self.stillURI(path) : path, &opened, mode | SQLITE_OPEN_FULLMUTEX | (still != nil ? SQLITE_OPEN_URI : 0), nil)
        guard status == SQLITE_OK, let opened else {
            defer { sqlite3_close_v2(opened) }
            throw Self.failure(opened, status)
        }
        db = opened
        self.readOnly = readOnly
        self.maxRows = maxRows
        self.counts = counts
        self.still = still
        self.picked = picked
        self.room = room
        _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Self.maxBytes))
        _ = sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 1 << 20)
        _ = sqlite3_limit(db, SQLITE_LIMIT_VARIABLE_NUMBER, 32_766)
        // SQLite keeps its own maximum when that is lower.
        valueLimit = Int(sqlite3_limit(db, SQLITE_LIMIT_LENGTH, -1))
        sqlite3_progress_handler(db, 1000, stop, nil)
        do throws(Failure) {
            try execute("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=FILE")
            if readOnly {
                // Read the header now, so a file that is no database fails here.
                try execute("PRAGMA schema_version")
                if still == nil { hasReaders = try journalMode() != "wal" }
            } else if givesLog {
                // The system's build syncs no commit in this mode unless asked,
                // and its syncs stop at the drive's own cache unless asked.
                try execute(lasts ? "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON" : "PRAGMA journal_mode=WAL; PRAGMA synchronous=OFF")
                // The first read of the log makes its index, which refuses others too.
                try execute("PRAGMA schema_version")
                let mode = try journalMode()
                hasWriters = true
                hasReaders = mode != "wal"
                if mode != "wal", Self.withoutLog.withLock({ $0.insert(path).inserted }) {
                    fputs("roc-native-macos: \(path) keeps no write-ahead log (its journal mode is \(mode)), so its readers and its writer wait for each other\n", __stderrp)
                }
            }
        } catch {
            sqlite3_close_v2(db)
            throw isChanged ? .fileChanged : error
        }
        // The connection closes before this object ends.
        authorize()
    }

    private func authorize() { sqlite3_set_authorizer(db, Self.authorize, Unmanaged.passUnretained(self).toOpaque()) }

    /// Another program wrote to a file that is read without locks, or to a log
    /// that it made beside it. A file without a name has no log.
    private var isChanged: Bool {
        guard let still else { return false }
        return !still.isUnchanged || still.currentPath().map { !FileEntry.hasEmptyLog(at: $0) } ?? false
    }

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
    func close() {
        for rows in streams { end(rows) }
        // The rest of a transaction ends with the connection, and no code of the job's
        // comes before that.
        isInTheWay = false
        guard let session = Observe.current else {
            sqlite3_close_v2(db)
            return
        }
        _ = session.measure(.databaseClose) { sqlite3_close_v2(db) }
    }

    /// The next holder begins without a statement that is halfway. A transaction
    /// is a scope of its job. One that SQLite did not undo when the job ended it
    /// keeps every other connection from writing, so it is undone now or the
    /// database closes.
    func leaveJob() -> Leaving {
        // The next holder counts from zero, and so does this worker's next job.
        defer { lookWhoWaits() }
        for rows in streams { end(rows) }
        if mustUndo {
            do throws(Failure) { _ = try rollback() } catch {
                return .failed("SQLite could not undo a transaction, so a database closed that the job's answer has")
            }
        }
        return transaction == .none ? .leaves : .notYet("a job's answer has a database with a transaction that the job did not end")
    }

    #if HOST_TEST
    /// Have SQLite refuse to compile anything, or let it do so again.
    func breakCompiler(_ on: Bool) {
        if on { sqlite3_set_authorizer(db, { _, _, _, _, _, _ in SQLITE_DENY }, nil) } else { authorize() }
    }

    /// Ask SQLite itself, past what the host refuses.
    func number(_ sql: String) -> Int64? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }
    #endif

    // MARK: Requests

    /// Run one request and give its answer. The platform writes requests, so
    /// a malformed one is a fault of the host's.
    func run(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        let answer = perform(request)
        lookWhoWaits()
        // What SQLite read can mix two versions of the file, and so can its error.
        return isChanged ? Self.answer(.fileChanged) : answer
    }

    fileprivate func lookWhoWaits() {
        isInTheWay = (hasWriters || hasReaders) && sqlite3_get_autocommit(db) == 0 || hasReaders && streams.contains { $0.statement != nil }
    }

    private func perform(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        var input = SqliteInput(bytes: request)
        isDenied = false
        isVacuum = false
        do throws(Failure) {
            if mustUndo { _ = try rollback() }
            switch input.u8() {
            case 2: return try begin(joins: input.u8() == 1)
            case 3: return try commit()
            case 4: return try rollback()
            case let request:
                // A failure can undo the transaction. A later statement would
                // then commit by itself.
                if transaction == .undone { throw .refused(.undone) }
                try lookAtRoom()
                switch request {
                case 0: return try query(&input)
                case 1: return try change(&input)
                case 6: return try changeEach(&input)
                case let other: fatal("unknown SQLite request \(other)")
                }
            }
        } catch { return Self.answer(error) }
    }

    private func query(_ input: inout SqliteInput) throws(Failure) -> [UInt8] {
        let maxRows = min(Int(input.u32()), self.maxRows)
        let statement = try prepare(input.text())
        defer { finish(statement) }
        guard sqlite3_column_count(statement) > 0, sqlite3_stmt_readonly(statement) != 0 else { throw .refused(.notAQuery) }
        try bind(&input, to: statement)
        var hasRow = try step(statement), late: Failure?
        let answer = try rows(of: statement, &hasRow, maxRows: maxRows, maxBytes: Self.maxBytes, late: &late)
        if let late { throw late }
        return answer
    }

    /// Write rows from the one that the statement is at. SQLite may compile the
    /// statement again at its first step, when the tables changed, so this reads
    /// the columns after it. A failure after a row is `late`.
    private func rows(of statement: OpaquePointer, _ hasRow: inout Bool, maxRows: Int, maxBytes: Int, late: inout Failure?) throws(Failure) -> [UInt8] {
        let width = sqlite3_column_count(statement)
        var answer: [UInt8] = [0, 0]
        Wire.putU32(&answer, UInt32(width))
        Wire.putU32(&answer, 0)
        for column in 0..<width {
            guard let name = sqlite3_column_name(statement, column) else { throw Self.failure(db, SQLITE_NOMEM) }
            Self.put(&answer, UnsafeRawBufferPointer(start: name, count: strlen(name)))
        }
        var count = 0
        while hasRow, count < maxRows {
            var size = 0
            for column in 0..<width { size += Self.size(statement, column) }
            do throws(Failure) {
                if size > Self.maxBytes { throw .refused(.rowTooLarge(limit: valueLimit)) }
                if answer.count + size > maxBytes, count > 0 { break }
                for column in 0..<width { Self.put(&answer, statement, column) }
                count += 1
                hasRow = try step(statement)
            } catch {
                if count == 0 { throw error }
                late = error
                break
            }
        }
        counts()?.count(.databaseRow, by: count)
        answer[1] = hasRow || late != nil ? 1 : 0
        for i in 0..<4 { answer[6 + i] = UInt8(truncatingIfNeeded: count >> (8 * i)) }
        return answer
    }

    // MARK: Changes

    /// Before a write or a transaction, read what jobs still read into files. A
    /// statement that is halfway would otherwise see the write or not, as it
    /// happens, and a connection that reads an old state of the database cannot
    /// write to it. VACUUM and DROP TABLE want no other statement at all.
    private func keepStreams(before statement: OpaquePointer? = nil) {
        guard statement.map({ sqlite3_stmt_readonly($0) == 0 }) ?? true else { return }
        for rows in streams { keep(rows) }
    }

    /// `sqlite3_changes` keeps its last value after a statement that changes
    /// no table's rows, such as CREATE TABLE.
    private func change(_ input: inout SqliteInput) throws(Failure) -> [UInt8] {
        let statement = try prepare(input.text())
        defer { finish(statement) }
        guard sqlite3_column_count(statement) == 0 else { throw .refused(.returnsRows) }
        try bind(&input, to: statement)
        keepStreams(before: statement)
        return answer(changed: try run(statement))
    }

    /// Run one statement once for each list of parameters.
    private func changeEach(_ input: inout SqliteInput) throws(Failure) -> [UInt8] {
        let statement = try prepare(input.text())
        defer { finish(statement) }
        guard sqlite3_column_count(statement) == 0 else { throw .refused(.returnsRows) }
        keepStreams(before: statement)
        var changed = 0
        while !input.isAtEnd {
            try bind(&input, to: statement)
            changed += try run(statement)
            sqlite3_reset(statement)
        }
        return answer(changed: changed)
    }

    private func run(_ statement: OpaquePointer) throws(Failure) -> Int {
        let before = sqlite3_total_changes(db)
        while try step(statement) {}
        return sqlite3_total_changes(db) == before ? 0 : Int(sqlite3_changes(db))
    }

    // MARK: Transactions

    /// Begin a transaction, and answer whether this did. `joins` allows one that
    /// is open already. A writer takes its place now, so it never has to give up
    /// halfway because another one wrote first.
    private func begin(joins: Bool) throws(Failure) -> [UInt8] {
        if transaction != .none {
            guard joins else { throw .refused(.forbidden) }
            return [0, 0]
        }
        keepStreams()
        try executeAsHost(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        hasBegun = true
        return [0, 1]
    }

    /// A commit that finds the database busy leaves the transaction open, so the
    /// job can ask again.
    private func commit() throws(Failure) -> [UInt8] {
        guard transaction == .open else {
            hasBegun = false
            throw .refused(.undone)
        }
        do throws(Failure) { try executeAsHost("COMMIT") } catch {
            if case .sql(let code, _) = error, code & 0xff == SQLITE_BUSY { throw error }
            _ = try? rollback()
            throw error
        }
        hasBegun = false
        return [0]
    }

    /// Rows that a job still reads can be of the transaction, so keep them. When
    /// this fails, each later request tries again first and gives that failure, so
    /// no write goes into a transaction that nobody commits.
    private func rollback() throws(Failure) -> [UInt8] {
        mustUndo = true
        if sqlite3_get_autocommit(db) == 0 {
            keepStreams()
            try executeAsHost("ROLLBACK")
        }
        mustUndo = false
        hasBegun = false
        return [0]
    }

    private func lookAtRoom() throws(Failure) {
        guard let room else { return }
        let now = room.pages.load(ordering: .relaxed)
        guard now != pages else { return }
        try executeAsHost("PRAGMA max_page_count=\(now)")
        pages = now
    }

    private func executeAsHost(_ sql: String) throws(Failure) {
        isHost = true
        defer { isHost = false }
        try execute(sql)
    }

    // MARK: Streams of rows

    /// Start to read a statement's rows. The first piece comes with them, and
    /// nil instead of the rows says that it is all.
    func open(_ request: UnsafeRawBufferPointer) -> (SqliteRows?, [UInt8]) {
        var input = SqliteInput(bytes: request)
        _ = input.u8()
        isDenied = false
        isVacuum = false
        defer { lookWhoWaits() }
        do throws(Failure) {
            if mustUndo { _ = try rollback() }
            if transaction == .undone { throw .refused(.undone) }
            try lookAtRoom()
            let statement = try prepare(input.text())
            let rows = SqliteRows(statement, of: self)
            streams.append(rows)
            do throws(Failure) {
                guard sqlite3_column_count(statement) > 0, sqlite3_stmt_readonly(statement) != 0 else { throw .refused(.notAQuery) }
                try bind(&input, to: statement, copies: true)
                rows.hasRow = try step(statement)
                let piece = try next(rows)
                if isChanged { throw .fileChanged }
                return (rows.isOver ? nil : rows, piece)
            } catch {
                end(rows)
                throw error
            }
        } catch { return (nil, Self.answer(isChanged ? .fileChanged : error)) }
    }

    /// The next piece of the rows, as an answer.
    fileprivate func read(_ rows: SqliteRows) -> [UInt8] {
        isDenied = false
        defer { lookWhoWaits() }
        do throws(Failure) {
            let piece = try next(rows)
            if isChanged { throw .fileChanged }
            return piece
        } catch {
            end(rows)
            // The rows before have gone to the job.
            return Self.answer(isChanged ? .fileChanged : error, asksAgain: false)
        }
    }

    private func next(_ rows: SqliteRows) throws(Failure) -> [UInt8] {
        if let failure = rows.failure, rows.statement == nil, rows.file?.isAtEnd ?? true { throw failure }
        if let file = rows.file {
            guard let piece = file.next() else { throw Self.lostRows() }
            if file.isAtEnd, rows.failure == nil { end(rows) }
            return piece
        }
        guard let statement = rows.statement else { return [WorkerAnswer.closed] }
        let piece = try self.rows(of: statement, &rows.hasRow, maxRows: Self.pieceRows, maxBytes: Self.pieceBytes, late: &rows.failure)
        if rows.failure != nil || !rows.hasRow { release(rows) }
        if rows.failure == nil, !rows.hasRow { end(rows) }
        return piece
    }

    /// Read the rest of the rows into a file, a piece at a time.
    private func keep(_ rows: SqliteRows) {
        guard rows.statement != nil else { return }
        let file: SqliteRowFile
        do throws(RunFolder.Failure) { file = try SqliteRowFile(counts) } catch { return lose(rows, ": \(error.message)") }
        while let statement = rows.statement {
            do throws(Failure) {
                let piece = try self.rows(of: statement, &rows.hasRow, maxRows: Self.pieceRows, maxBytes: Self.pieceBytes, late: &rows.failure)
                guard file.append(piece) else { return lose(rows) }
            } catch { rows.failure = error }
            if rows.failure != nil || !rows.hasRow { release(rows) }
        }
        guard file.finish() else { return lose(rows) }
        rows.file = file
    }

    private static func lostRows(_ why: String = "") -> Failure {
        .sql(code: SQLITE_IOERR, message: "the rows that were still to read could not be kept in a temporary file\(why)")
    }

    private func lose(_ rows: SqliteRows, _ why: String = "") {
        release(rows)
        rows.failure = Self.lostRows(why)
    }

    private func release(_ rows: SqliteRows) {
        if let statement = rows.statement { finish(statement) }
        rows.statement = nil
    }

    fileprivate func end(_ rows: SqliteRows) {
        release(rows)
        rows.file = nil
        rows.failure = nil
        rows.isOver = true
        streams.removeAll { $0 === rows }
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
        counts()?.count(.databasePrepare)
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
        counts()?.count(.databaseStep, by: Int(sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 0)))
        sqlite3_finalize(statement)
    }

    /// An empty blob needs an address, because SQLite reads none as NULL.
    private static var empty: UnsafeRawPointer { UnsafeRawPointer(("\0" as StaticString).utf8Start) }

    /// Bind the cells that come next in the request. SQLite reads text and
    /// blobs from the request itself, unless the statement outlives it. Then
    /// SQLite `copies` them.
    private func bind(_ input: inout SqliteInput, to statement: OpaquePointer, copies: Bool = false) throws(Failure) {
        let given = Int(input.u32()), expected = Int(sqlite3_bind_parameter_count(statement))
        guard given == expected else { throw .refused(.parameters(expected: expected, given: given)) }
        // SQLITE_TRANSIENT, which is -1.
        let ends = copies ? unsafeBitCast(-1, to: sqlite3_destructor_type.self) : nil
        for index in 0..<Int32(given) {
            let at = index + 1, status: Int32
            switch input.u8() {
            case 0: status = sqlite3_bind_null(statement, at)
            case 1: status = sqlite3_bind_int64(statement, at, Int64(bitPattern: input.u64()))
            case 2: status = sqlite3_bind_double(statement, at, Double(bitPattern: input.u64()))
            case 3:
                let text = input.text()
                let start = text.baseAddress ?? Self.empty
                status = sqlite3_bind_text64(statement, at, start.assumingMemoryBound(to: CChar.self), UInt64(text.count), ends, UInt8(SQLITE_UTF8))
            case 4:
                let blob = input.text()
                status = sqlite3_bind_blob64(statement, at, blob.isEmpty ? Self.empty : blob.baseAddress, UInt64(blob.count), ends)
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

    /// `asksAgain` says that the job can repeat what found the database busy.
    static func answer(_ failure: Failure, asksAgain: Bool = true) -> [UInt8] {
        var answer: [UInt8]
        switch failure {
        case .sql(let code, _) where asksAgain && code & 0xff == SQLITE_BUSY:
            // The job waits and asks again. This clock says for how long.
            answer = [SqliteAnswer.busy]
            Wire.putU64(&answer, zl_clock() / 1_000_000)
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
        case .refused(.undone): answer = [221, 7]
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
        case SQLITE_TRANSACTION: allowed = database.isVacuum || database.isHost
        case SQLITE_DETACH, SQLITE_SAVEPOINT: allowed = false
        case SQLITE_FUNCTION:
            let name = second.map { String(cString: $0).lowercased() } ?? ""
            allowed = name != "load_extension" && name != "fts3_tokenizer"
        case SQLITE_PRAGMA where database.isHost: allowed = true
        case SQLITE_PRAGMA:
            let name = first.map { String(cString: $0).lowercased() } ?? ""
            allowed = name == "user_version" || metadata.contains(name) || second == nil && settings.contains(name)
        default: allowed = true
        }
        if !allowed { database.isDenied = true }
        return allowed ? SQLITE_OK : SQLITE_DENY
    }
}

/// The rows of a statement that a job reads a piece at a time.
final class SqliteRows: ExclusiveResource, @unchecked Sendable {
    fileprivate let database: SqliteDatabase
    fileprivate var statement: OpaquePointer?
    /// The statement is at a row that no piece has.
    fileprivate var hasRow = false
    /// The rows that were kept before a write.
    fileprivate var file: SqliteRowFile?
    /// What comes after the last row that could be read.
    fileprivate var failure: SqliteDatabase.Failure?
    fileprivate(set) var isOver = false
    /// How many pieces the job has.
    private var given = 1

    fileprivate init(_ statement: OpaquePointer, of database: SqliteDatabase) {
        self.statement = statement
        self.database = database
    }

    #if HOST_TEST
    /// SQLite itself still has the statement at a row.
    var isHeld: Bool { statement != nil }
    #endif

    /// Piece `number`, counted from 0. Nil means that the job read it before.
    func piece(_ number: UInt64) -> [UInt8]? {
        if isOver { return [WorkerAnswer.closed] }
        guard number == given else { return nil }
        given += 1
        return database.read(self)
    }

    /// The database can have closed before.
    func close() {
        guard !isOver else { return }
        database.end(self)
        database.lookWhoWaits()
    }
}

/// Pieces of rows in a temporary file, each after its length.
private final class SqliteRowFile {
    private let temp: TempFile
    private var stream: UnsafeMutableRawPointer?
    private var descriptor: Int32 = -1
    private var size: off_t = 0, at: off_t = 0
    private let counts: () -> RequestWork?

    init(_ counts: @escaping () -> RequestWork?) throws(RunFolder.Failure) {
        let (temp, stream) = try TempFile.create()
        self.counts = counts
        counts()?.count(.fileOpen)
        self.temp = temp
        self.stream = stream
    }

    deinit {
        if let stream { fclose(stream.assumingMemoryBound(to: FILE.self)) }
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    var isAtEnd: Bool { at == size }

    func append(_ piece: [UInt8]) -> Bool {
        guard let file = stream?.assumingMemoryBound(to: FILE.self) else { return false }
        var head: [UInt8] = []
        Wire.putU64(&head, UInt64(piece.count))
        size += off_t(head.count + piece.count)
        return fwrite(head, 1, head.count, file) == head.count && fwrite(piece, 1, piece.count, file) == piece.count
    }

    func finish() -> Bool {
        guard let file = stream?.assumingMemoryBound(to: FILE.self) else { return false }
        stream = nil
        guard fclose(file) == 0 else { return false }
        descriptor = roc_file_open_read(temp.path)
        return descriptor >= 0
    }

    func next() -> [UInt8]? {
        guard let head = read(8) else { return nil }
        return read(head.reversed().reduce(0) { $0 << 8 | Int($1) })
    }

    private func read(_ count: Int) -> [UInt8]? {
        guard count <= size - at else { return nil }
        var bytes = [UInt8](repeating: 0, count: count), done = 0
        while done < count {
            let read = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, count - done, at + off_t(done)) }
            counts()?.count(.fileRead)
            if read < 0 && __error().pointee == EINTR { continue }
            guard read > 0 else { return nil }
            counts()?.count(.fileReadBytes, by: read)
            done += read
        }
        at += off_t(count)
        return bytes
    }
}

/// Reads a request in place.
struct SqliteInput {
    let bytes: UnsafeRawBufferPointer
    var at = 0

    init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    var isAtEnd: Bool { at == bytes.count }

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
