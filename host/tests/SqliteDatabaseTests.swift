import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostObserve
@testable import RocHost
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
import SQLite3
import Synchronization

/// Requests as `platform/Sqlite.roc` writes them, against the system's SQLite.
@MainActor
enum SqliteDatabaseTests {
    enum Cell { case null, int(Int64), real(Double), text(String), blob([UInt8]) }

    fileprivate static func put(_ bytes: inout [UInt8], _ cells: [Cell]) {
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
    static func with(_ path: String = ":memory:", readOnly: Bool = false, still: FileEntry? = nil, maxRows: Int = 100_000, counting work: RequestWork? = nil, stop: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { _ in 0 },
                             _ body: (Connection) throws -> Void) throws {
        let database = try SqliteDatabase(path: path, readOnly: readOnly, still: still, maxRows: maxRows, counts: { work }, stop: stop)
        defer { database.close() }
        try body(Connection(database: database))
    }

    struct Connection {
        let database: SqliteDatabase
        func run(_ request: [UInt8]) -> [UInt8] { request.withUnsafeBytes(database.run) }
        @MainActor func open(_ sql: String, _ cells: [Cell] = []) -> (SqliteRows?, [UInt8]) {
            var request: [UInt8] = [8]
            Wire.putStr(&request, sql)
            SqliteDatabaseTests.put(&request, cells)
            return request.withUnsafeBytes(database.open)
        }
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
            let total = RequestCounts()
            try with(maxRows: 1000, counting: RequestWork(total: total)) { db in
                let count = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1) SELECT i FROM n"
                try expect(db.run(query(count, [.int(3)], max: 3)), result(["i"], [[.int(1)], [.int(2)], [.int(3)]]))
                try expect(db.run(query(count, [.int(3)], max: 2)), result(["i"], [[.int(1)], [.int(2)]], truncated: true))
                try expect(db.run(query(count, [.int(3)], max: 0)), result(["i"], [], truncated: true))
                let before = total.read()
                try check(db.run(query(count, [.int(2000)], max: .max))[1] == 1, "The host's bound did not hold.")
                let after = total.read()
                try check(after.databaseRow - before.databaseRow == 1000 && after.databasePrepare - before.databasePrepare == 1
                          && after.databaseStep - before.databaseStep > 1000, "\(before) \(after)")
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
        // The runtime interrupts the thread of a job to end its slice, also in the middle of
        // a call to the system. Each call then goes on where it was. The writer goes on until
        // some have come while it wrote, however seldom the thread that sends them runs.
        Case("SqliteDatabaseTests.signalsLeaveWhatIsWritten") {
            registerWorkers()
            WorkerRuntime.start(limit: 2)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            let cells = (0..<10).map { row in (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ row &* 7 &+ $0 >> 8) } }

            let ends = Atomic(false), sent = Atomic(0), gone = DispatchSemaphore(value: 0)
            let thread = UInt(bitPattern: pthread_self())
            Thread.detachNewThread {
                while !ends.load(ordering: .relaxed) {
                    if pthread_kill(pthread_t(bitPattern: thread)!, SIGUSR1) == 0 { sent.add(1, ordering: .relaxed) }
                    usleep(50)
                }
                gone.signal()
            }
            func stop() {
                guard !ends.exchange(true, ordering: .relaxed) else { return }
                gone.wait()
            }
            defer { stop() }

            let path = folder.appendingPathComponent("signals.db").path
            // The builder of a job, with small pieces and large ones.
            let (temp, stream) = try TempFile.create()
            let builder = Builder(temp: temp, stream: stream, name: "copy", mime: "")
            var written: [[UInt8]] = []
            try with(path) { db in
                try expect(db.run(execute("CREATE TABLE t(b)")), changed(0, last: 0))
                let before = sent.load(ordering: .relaxed)
                repeat {
                    try expect(db.run([2, 0]), [0, 1])
                    for cell in cells {
                        written.append(cell)
                        try expect(db.run(execute("INSERT INTO t VALUES(?)", [.blob(cell)])), changed(1, last: Int64(written.count)))
                    }
                    try expect(db.run([3]), [0])
                    for cell in cells {
                        for piece in [cell[..<100], cell[100...]] { try check(piece.withUnsafeBytes(builder.write), "A write failed.") }
                    }
                } while sent.load(ordering: .relaxed) < before + 10
            }
            try check(builder.finish(), "The file was not finished.")
            stop()

            try check(try Data(contentsOf: URL(fileURLWithPath: temp.path)) == Data(written.joined()), "The file has other bytes.")
            try with(path) { db in
                for (row, cell) in written.enumerated() { try expect(db.run(query("SELECT b FROM t WHERE rowid=?", [.int(Int64(row + 1))])), result(["b"], [[.blob(cell)]])) }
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
            }
        },
        Case("SqliteDatabaseTests.anOpenNeedsTheGrant") {
            let wasGranted = SqliteService.isGranted.exchange(false, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            let table = HandleTable(), free = table.free(of: .database), inMemory = [UInt8](repeating: 0, count: 17)
            let answer = inMemory.withUnsafeBytes { JobDatabases(table: table, askPage: { _ in }).open($0) }
            try check(answer == [SqliteAnswer.notGranted] && table.free(of: .database) == free, "A database opened without Grants.sqlite: \(answer)")
        },
        Case("SqliteDatabaseTests.appPathNeedsTheGrant") {
            let wasGranted = SqliteService.isGranted.exchange(false, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            var request = [UInt8](repeating: 0, count: 16) + [4]
            Wire.putStr(&request, "book")
            let databases = JobDatabases(table: HandleTable(), askPage: { _ in })
            try check(request.withUnsafeBytes(databases.open) == [SqliteAnswer.notGranted], "A path was given without Grants.sqlite.")
        },
        Case("SqliteDatabaseTests.appPathNeedsAJob") {
            var request = [UInt8](repeating: 0, count: 16) + [4]
            Wire.putStr(&request, "book")
            let answer = RocHosted.sqliteHostOpen(.ownedBytes(request))
            defer { answer.releaseBytes() }
            try check(answer.bytes == [SqliteAnswer.wrongContext], "A path was given outside a job.")
        },
        Case("SqliteDatabaseTests.appPathDoesNotCreateStorageAndNamesTheOpenedFile", process: OwnProcess(directory: "TMPDIR")) {
            let wasGranted = SqliteService.isGranted.exchange(true, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            try check(Settings.current.storage == .ephemeral, "The test needs ephemeral storage.")
            let folder = TemporaryPath.of("databases"), expected = folder + "/book.db"
            let files = FileManager.default
            try check(!files.fileExists(atPath: folder), "The fresh database folder already exists.")
            let table = HandleTable(), databases = JobDatabases(table: table, askPage: { _ in })
            func request(_ kind: UInt8) -> [UInt8] {
                var bytes = [UInt8](repeating: 0, count: 16) + [kind]
                Wire.putStr(&bytes, "book")
                return bytes
            }
            let answer = request(4).withUnsafeBytes(databases.open)
            try check(answer == [0] + Array(expected.utf8), "The path did not name the intended database.")
            try check(!files.fileExists(atPath: folder) && !files.fileExists(atPath: expected), "Looking up a path created storage.")
            let opened = request(1).withUnsafeBytes(databases.open)
            try check(opened.first == 0 && opened.count == 9, "The named database did not open: \(opened)")
            let token = opened.dropFirst().reversed().reduce(0) { $0 << 8 | UInt64($1) }
            let exists = files.fileExists(atPath: expected)
            table.close(token)
            try Closes.wait()
            try check(exists, "The open did not create the previously returned path.")
        },
        // Looking for a name that is a link to itself fails, as in the App Sandbox.
        Case("SqliteDatabaseTests.aJournalOutOfReachRefusesThePickedFile") {
            let wasGranted = SqliteService.isGranted.exchange(true, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            try temporary { path in
                try with(path) { db in _ = db.run(execute("CREATE TABLE t (a)")) }
                let ends = Mutex(0), table = HandleTable()
                func open() throws -> [UInt8] {
                    let given = GivenFile(NSURL(fileURLWithPath: path)) { _ in ends.withLock { $0 += 1 } }
                    let file = try require(FileEntry.open(given).file, "The database did not open as a file.")
                    let box = try require(table.mint(file, as: .file), "No place.")
                    var request = [UInt8](repeating: 0, count: 16) + [2]
                    for number in [RocBoxU64.value(of: box), 0, file.size] { Wire.putU64(&request, number) }
                    let answer = request.withUnsafeBytes { JobDatabases(table: table, askPage: { _ in }).open($0) }
                    table.releaseUnsent(box)
                    return answer
                }
                @MainActor func ended() throws -> Int {
                    try Closes.wait()
                    let done = DispatchSemaphore(value: 0)
                    HandleClosing.files.add { _ in done.signal() }
                    done.wait()
                    return ends.withLock { $0 }
                }
                for end in ["-journal", "-wal"] {
                    unlink(path + end)
                    symlink(path + end, path + end)
                    try check(try open() == [SqliteAnswer.journalOutOfReach], "A database opened without a look at its \(end) file.")
                    unlink(path + end)
                }
                let answer = try open()
                try check(answer.first == 0, "A database alone answered \(answer).")
                try check(try ended() == 2, "The database lost the use of its path, or a refused one kept it.")
                table.close(answer.dropFirst().reversed().reduce(0) { $0 << 8 | UInt64($1) })
                try check(try ended() == 3, "The closed database kept its path.")
            }
        },
        Case("SqliteDatabaseTests.aLogWithCommitsNeedsAFolderToWriteIn") {
            try temporary { path in
                try with(path) { db in _ = db.run(execute("CREATE TABLE t (a)")) }
                let folder = path + ".folder", copy = folder + "/copy.db"
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
                defer {
                    chmod(folder, 0o700)
                    for end in ["", "-wal", "-shm"] { unlink(copy + end) }
                    rmdir(folder)
                }
                try FileManager.default.copyItem(atPath: path, toPath: copy)
                guard case .opened(let file) = FileEntry.open(copy) else { return try check(false, "The copy did not open.") }
                // SQLite leaves an empty log beside a closed database.
                for (log, isStill) in [(Data(), true), (Data([1]), false)] {
                    chmod(folder, 0o700)
                    try log.write(to: URL(fileURLWithPath: copy + "-wal"))
                    chmod(folder, 0o500)
                    try check(file.isStillDatabase(at: copy) == isStill, "A log of \(log.count) bytes was misread.")
                    do {
                        try with(copy, readOnly: true, still: isStill ? file : nil) { db in try expect(db.run(query("SELECT a FROM t")), result(["a"], [])) }
                        try check(isStill, "SQLite read a log without its index.")
                    } catch let failure as SqliteDatabase.Failure {
                        try check(!isStill && SqliteDatabase.answer(failure).starts(with: [219, UInt8(SQLITE_CANTOPEN)]), "\(failure)")
                    }
                }
            }
        },
        Case("SqliteDatabaseTests.aStillFileThatChangesGivesNoRows") {
            try temporary { path in
                try with(path) { db in
                    _ = db.run(execute("CREATE TABLE t (a)"))
                    _ = db.run(execute("INSERT INTO t WITH n(i) AS (VALUES (1) UNION ALL SELECT i + 1 FROM n WHERE i < 300) SELECT i FROM n"))
                }
                // The system's SQLite leaves the log beside a closed database.
                let copy = path + " copy.db"
                try FileManager.default.copyItem(atPath: path, toPath: copy)
                defer { unlink(copy); unlink(copy + "-wal"); unlink(copy + "-shm") }
                guard case .opened(let file) = FileEntry.open(copy) else { return try check(false, "The copy did not open.") }
                try check(file.isStillDatabase(at: copy), "The copy has a log.")
                try with(copy, readOnly: true, still: file) { db in
                    try expect(db.run(query("SELECT count(*) FROM t")), result(["count(*)"], [[.int(300)]]))
                    let (rows, _) = db.open("SELECT a FROM t")
                    var owner: OpaquePointer?
                    try check(sqlite3_open(copy, &owner) == SQLITE_OK, "The owner did not open.")
                    defer { sqlite3_close(owner) }
                    try check(sqlite3_exec(owner, "INSERT INTO t VALUES (2); PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK, "The owner did not write.")
                    for sql in ["SELECT count(*) FROM t", "SELECT nothing FROM t"] { try expect(db.run(query(sql)), [223]) }
                    try expect(rows?.piece(1) ?? [], [223])
                    try expect(rows?.piece(2) ?? [], [48])
                }
                // It opens when SQLite finds nothing wrong, and gives no rows then either.
                do {
                    try with(copy, readOnly: true, still: file) { db in try expect(db.run(query("SELECT a FROM t")), [223]) }
                } catch SqliteDatabase.Failure.fileChanged {}
            }
        },
        // The page keeps the database between two jobs, and the owner's commit
        // stays in the log beside the file for as long as the owner has it open.
        Case("SqliteDatabaseTests.aStillFileWithANewLogGivesNoRows") {
            try temporary { path in
                try with(path) { db in _ = db.run(execute("CREATE TABLE t (a)")) }
                let copy = path + " copy.db"
                try FileManager.default.copyItem(atPath: path, toPath: copy)
                defer { for end in ["", "-wal", "-shm"] { unlink(copy + end) } }
                guard case .opened(let file) = FileEntry.open(copy) else { return try check(false, "The copy did not open.") }
                try with(copy, readOnly: true, still: file) { db in
                    let count = query("SELECT count(*) FROM t")
                    try check(db.database.leaveJob() == .leaves, "The database stayed in its job.")
                    var owner: OpaquePointer?
                    try check(sqlite3_open(copy, &owner) == SQLITE_OK, "The owner did not open.")
                    defer { sqlite3_close(owner) }
                    // One that only reads makes an empty log.
                    try check(sqlite3_exec(owner, "SELECT count(*) FROM t", nil, nil, nil) == SQLITE_OK, "The owner did not read.")
                    try expect(db.run(count), result(["count(*)"], [[.int(0)]]))
                    try check(sqlite3_exec(owner, "INSERT INTO t VALUES (1)", nil, nil, nil) == SQLITE_OK, "The owner did not write.")
                    try check(file.isUnchanged, "The commit is in the file itself.")
                    try expect(db.run(count), [223])
                    try expect(db.open("SELECT a FROM t").1, [223])
                }
            }
        },
        Case("SqliteDatabaseTests.aWriteLeavesTheRowsThatAreRead") {
            try temporary { path in
                try with(path) { db in
                    try fill(db, 1000)
                    let sql = "SELECT id AS n FROM t ORDER BY id"
                    let (rows, first) = db.open(sql), (other, _) = db.open("SELECT count(*) AS n FROM t")
                    try check(other == nil, "One row was not all of it.")
                    let (second, _) = db.open(sql)
                    try expect(first, numbers(1...256, more: true))
                    try expect(db.run(execute("DELETE FROM t WHERE id > 100")), changed(900, last: 1000))
                    try expect(db.run(execute("DROP TABLE t")), changed(0, last: 1000))
                    for stream in [rows, second] {
                        guard let stream else { return try check(false, "No stream.") }
                        try expect(stream.piece(1) ?? [], numbers(257...512, more: true))
                        try check(stream.piece(1) == nil, "An old place was read again.")
                        try expect(stream.piece(2) ?? [], numbers(513...768, more: true))
                    }
                    try expect(rows?.piece(3) ?? [], numbers(769...1000))
                    try expect(rows?.piece(4) ?? [], [48])
                }
            }
        },
        Case("SqliteDatabaseTests.anotherWriterLeavesTheRowsAndThenTheJobWrites") {
            try temporary { path in
                try with(path) { db in
                    try fill(db, 300)
                    try with(path) { other in
                        let (rows, _) = db.open("SELECT id AS n FROM t ORDER BY id")
                        try expect(other.run(execute("DELETE FROM t WHERE id > 1")), changed(299, last: 0))
                        // The connection reads an old state, which it gives up to write.
                        try expect(db.run(execute("INSERT INTO t VALUES (7, 'x')")), changed(1, last: 7))
                        try expect(rows?.piece(1) ?? [], numbers(257...300))
                    }
                }
            }
        },
        // The log starts again only when nothing reads an old state in it.
        Case("SqliteDatabaseTests.aLongReadMakesTheLogGrow") {
            try temporary { path in
                try with(path) { db in
                    try fill(db, 300)
                    func log() -> Int { ((try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? Int) ?? 0 }
                    // More pages than the 1,000 after which SQLite writes the log back.
                    @MainActor func write() throws { try check(db.run(execute("INSERT INTO t (name) VALUES (zeroblob(4300000))")).first == 0, "No write.") }
                    try with(path, readOnly: true) { reader in
                        let (rows, _) = reader.open("SELECT id FROM t")
                        for _ in 1...3 { try write() }
                        try check(log() > 12_000_000, "The log is only \(log()) bytes beside a reader.")
                        rows?.close()
                    }
                    try write()
                    try write()
                    try check(log() < 6_000_000, "The log kept \(log()) bytes after the reader had gone.")
                }
            }
        },
        Case("SqliteDatabaseTests.aWriteGoesOnWhenTheRowsCannotBeKept") {
            try with { db in
                try fill(db, 300)
                let (rows, first) = db.open("SELECT id AS n FROM t ORDER BY id")
                try expect(first, numbers(1...256, more: true))
                let folder = try RunFolder.current.path()
                try check(chmod(folder, 0o500) == 0, "The folder of the run can still be written to.")
                defer { chmod(folder, 0o700) }
                try expect(db.run(execute("DELETE FROM t")), changed(300, last: 300))
                try check(rows?.piece(1)?.starts(with: [219, UInt8(SQLITE_IOERR)]) == true, "The stream did not say that its rows are lost.")
                try expect(rows?.piece(2) ?? [], [48])
            }
        },
        Case("SqliteDatabaseTests.anOpenWaitsForTheDatabasesThatClose") {
            let kind = HandleKind.database
            // What another case dropped counts until it has closed.
            try Closes.wait()
            try check(kind.open == 0, "Another test left a database open.")
            let wasGranted = SqliteService.isGranted.exchange(true, ordering: .relaxed)
            defer { SqliteService.isGranted.store(wasGranted, ordering: .relaxed) }
            let page = HandleTable(.page, closesElsewhere: true), job = HandleTable()
            var probes: [HandleTableTests.SlowProbe] = [], boxes: [UnsafeMutableRawPointer] = []
            for _ in 0..<kind.perApp {
                probes.append(HandleTableTests.SlowProbe())
                boxes.append(try require(page.mint(probes.last!, as: kind), "No place."))
            }
            var asked: [DatabasePlaces.Request] = [], told = [UInt8](repeating: 0, count: 16)
            /// Try as `Sqlite.roc` does, with what the last answer said.
            func open() -> UInt8? {
                let answer = (told + [0]).withUnsafeBytes { JobDatabases(table: job, askPage: { asked.append($0) }).open($0) }
                told = Array(answer.dropFirst())
                return answer.first
            }
            func drop(_ index: Int) throws {
                try check(page.route(RocBoxU64.allocation(of: boxes[index])), "The page does not have the box.")
                _ = page.drainReleased()
            }

            // All are in use, so the page's answer is all there is to wait for.
            try check(open() == SqliteAnswer.noPlaceYet && open() == SqliteAnswer.noPlaceYet && asked.count == 1, "The page was not asked once.")
            DatabasePlaces.pageLetGo(asked[0])
            try check(open() == SqliteAnswer.tooMany, "An open waited for databases that are in use.")

            // The page dropped one, and it closes slowly.
            zl_hold(1)
            defer { zl_hold(0) }
            told = [UInt8](repeating: 0, count: 16)
            try check(open() == SqliteAnswer.noPlaceYet && asked.count == 2, "The page was not asked.")
            try drop(0)
            DatabasePlaces.pageLetGo(asked[1])
            for _ in 0..<3 { try check(open() == SqliteAnswer.noPlaceYet, "An open did not wait for the close.") }
            // One that hangs does not keep the job for ever.
            let waiting = told
            try check(zl_skip(9_999) == 1 && open() == SqliteAnswer.noPlaceYet && zl_skip(1) == 1 && open() == SqliteAnswer.tooMany,
                      "The wait for a close did not end after 10 seconds.")
            told = waiting
            probes[0].mayEnd.signal()
            try Closes.wait()
            try check(open() == 0, "The place of a closed database was not used.")

            job.close(told.reversed().reduce(0) { $0 << 8 | UInt64($1) })
            for index in 1..<boxes.count {
                probes[index].mayEnd.signal()
                try drop(index)
            }
            try Closes.wait()
            try check(kind.open == 0, "A database stayed open.")
        },
        Case("SqliteDatabaseTests.aTransactionThatCannotBeUndoneTakesNoWrite") {
            try with { db in
                try expect(db.run(execute("CREATE TABLE t (id INTEGER)")), changed(0, last: 0))
                try expect(db.run([2, 0]), [0, 1])
                try expect(db.run(execute("INSERT INTO t VALUES (1)")), changed(1, last: 1))
                db.database.breakCompiler(true)
                for request in [[4], execute("INSERT INTO t VALUES (2)"), [4], [2, 0]] as [[UInt8]] {
                    try check(![0, 221].contains(db.run(request).first), "A database went on inside a transaction that was to end.")
                }
                try check(db.open("SELECT id FROM t").1.first != 0, "A stream read what was to be undone.")
                db.database.breakCompiler(false)
                try expect(db.run(execute("INSERT INTO t VALUES (3)")), changed(1, last: 1))
                try expect(db.run(query("SELECT id FROM t")), result(["id"], [[.int(3)]]))
                try check(db.database.number("SELECT count(*) FROM t") == 1 && db.database.transaction == .none, "The write was not kept.")
            }
        },
        // A page can keep a database for a long time, and nobody else writes to
        // it while it has a transaction.
        Case("SqliteDatabaseTests.noTransactionLeavesWithTheDatabase") {
            try temporary { path in
                try with(path) { other in
                    try expect(other.run(execute("CREATE TABLE t (id INTEGER)")), changed(0, last: 0))
                    let database = try SqliteDatabase(path: path, readOnly: false, counts: { nil }) { _ in 0 }, db = Connection(database: database)
                    @MainActor func begin(_ id: Int64) throws {
                        try expect(db.run([2, 0]), [0, 1])
                        try expect(db.run(execute("INSERT INTO t VALUES (?1)", [.int(id)])), changed(1, last: 1))
                    }
                    try expect(db.run([2, 0]), [0, 1])
                    try check(database.isInTheWay, "A transaction holds nobody up.")
                    try expect(db.run([3]), [0])
                    try check(!database.isInTheWay, "A transaction that ended still holds others up.")
                    try begin(1)
                    guard case .notYet = database.leaveJob() else { return try check(false, "A database left its job in a transaction.") }
                    database.breakCompiler(true)
                    try check(db.run([4]).first != 0, "The transaction was undone.")
                    database.breakCompiler(false)
                    try check(database.leaveJob() == .leaves && !database.isInTheWay, "A database stayed after its transaction was undone.")
                    try expect(other.run(execute("INSERT INTO t VALUES (2)")), changed(1, last: 1))
                    try expect(db.run([2, 0]), [0, 1])
                    database.breakCompiler(true)
                    try check(db.run([4]).first != 0, "The transaction was undone.")
                    guard case .failed = database.leaveJob() else { return try check(false, "A database left its job with the lock of a writer.") }
                    try check(other.run(execute("INSERT INTO t VALUES (3)")).first == 222, "The other connection wrote beside a transaction.")
                    database.close()
                    try expect(other.run(execute("INSERT INTO t VALUES (3)")), changed(1, last: 2))
                    try expect(other.run(query("SELECT id FROM t")), result(["id"], [[.int(2)], [.int(3)]]))
                }
            }
        },
        // As two jobs do that an app starts with. SQLite itself refuses neither, so one is in at once.
        Case("SqliteDatabaseTests.twoThreadsOpenANewDatabaseTogether") {
            let read = query("SELECT name FROM sqlite_schema")
            for round in 1...200 {
                try temporary { path in
                    let here = Atomic(0), opened = Mutex<[SqliteDatabase]>([]), atOnce = Atomic(0), faults = Mutex<[String]>([]), ended = DispatchGroup()
                    for _ in 1...2 {
                        ended.enter()
                        Thread.detachNewThread {
                            defer { ended.leave() }
                            here.add(1, ordering: .sequentiallyConsistent)
                            while here.load(ordering: .sequentiallyConsistent) < 2 {}
                            var isFirst = true
                            while true {
                                do throws(SqliteDatabase.Failure) {
                                    let database = try SqliteDatabase(path: path, readOnly: false, counts: { nil }) { _ in 0 }
                                    opened.withLock { $0.append(database) }
                                    if isFirst { atOnce.add(1, ordering: .sequentiallyConsistent) }
                                    let answer = read.withUnsafeBytes(database.run)
                                    if answer.first != 0 { faults.withLock { $0.append("a read answered \(answer)") } }
                                    return
                                } catch {
                                    guard case .sql(SQLITE_BUSY, SqliteDatabase.isOpening) = error else { return faults.withLock { $0.append("\(error)") } }
                                    isFirst = false
                                    sched_yield()
                                }
                            }
                        }
                    }
                    ended.wait()
                    for database in opened.withLock({ $0 }) { database.close() }
                    let why = faults.withLock { $0 }, first = atOnce.load(ordering: .sequentiallyConsistent)
                    try check(why.isEmpty && first > 0, "Round \(round): \(first) opened at once, \(why)")
                }
            }
        },
        // Without a write-ahead log a reader keeps others from writing.
        Case("SqliteDatabaseTests.aDatabaseThatLeavesHoldsNobodyUp") {
            try temporary { path in
                var owner: OpaquePointer?
                defer { sqlite3_close(owner) }
                try check(sqlite3_open(path, &owner) == SQLITE_OK && sqlite3_exec(owner, "CREATE TABLE t (id INTEGER); WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000) INSERT INTO t SELECT i FROM n", nil, nil, nil) == SQLITE_OK, "The owner could not write.")
                try with(path, readOnly: true) { db in
                    let rows = try require(db.open("SELECT id FROM t").0, "The stream did not open.")
                    try check(db.database.isInTheWay && sqlite3_exec(owner, "DELETE FROM t", nil, nil, nil) != SQLITE_OK, "The stream holds nobody up.")
                    try check(db.database.leaveJob() == .leaves && !db.database.isInTheWay, "The database left and still holds others up.")
                    rows.close()
                    try check(!db.database.isInTheWay && sqlite3_exec(owner, "DELETE FROM t", nil, nil, nil) == SQLITE_OK, "The owner could not write after the stream.")
                }
            }
        },
        Case("SqliteDatabaseTests.anOpenDatabaseGetsItsRoom") {
            let room = AppDatabases.Room()
            let database = try SqliteDatabase(path: ":memory:", readOnly: false, room: room, counts: { nil }) { _ in 0 }
            defer { database.close() }
            let db = Connection(database: database), large = execute("INSERT INTO t VALUES (?1)", [.blob([UInt8](repeating: 1, count: 100_000))])
            try expect(db.run(execute("CREATE TABLE t (b BLOB)")), changed(0, last: 0))
            room.pages.store(8, ordering: .relaxed)
            try check(db.run(large).starts(with: [219, UInt8(SQLITE_FULL)]), "A full disk took a row.")
            room.pages.store(100, ordering: .relaxed)
            try expect(db.run(large), changed(1, last: 1))
            try expect(db.run(execute("PRAGMA max_page_count=1000")), [221, 4])
        },
        Case("SqliteDatabaseTests.aRecordingHasEachWaitAndClose") {
            let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let recording = try Observe(options: .init(detail: .full, lossless: true, destination: directory.path + "/waits.db"), onFailure: { print($0) }, onLimit: {})
            defer { recording.writer.stop() }
            let wait = DatabaseWait()
            func answer(_ status: UInt8, to request: [UInt8]) { request.withUnsafeBytes { wait.saw([status], to: $0, on: 1) } }
            wait.begin(ObservedEffect(recording, id: 42, kind: 8))
            answer(0, to: [1])
            for status in [222, 222, 0, 0] as [UInt8] { answer(status, to: [2, 0]) }
            // A job that stops while it waits, and one that nobody records.
            answer(222, to: [3])
            wait.begin(nil)
            answer(222, to: [3])
            recording.measure(.databaseClose) {}
            try check(recording.writer.stop() == .complete, "The recording did not complete.")
            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            for (sql, expected) in [("SELECT COUNT(*) FROM spans WHERE span='database-busy' AND arg=42", "2"),
                                    ("SELECT COUNT(*) FROM spans WHERE span='database-close' AND arg=0", "1")] {
                let rows = try db.prepare(sql)
                try check(try rows.step() && rows.text(0) == expected, "Not \(expected): \(sql)")
            }
        },
        Case("SqliteDatabaseTests.aCloseEndsItsStreams") {
            let database = try SqliteDatabase(path: ":memory:", readOnly: false) { _ in 0 }
            let db = Connection(database: database)
            try fill(db, 300)
            let (rows, _) = db.open("SELECT id FROM t")
            database.close()
            try expect(rows?.piece(1) ?? [], [48])
            rows?.close()
        },
        Case("SqliteDatabaseTests.aStreamEndsWithItsFailure") {
            try with { db in
                // The third row's number is too large for abs().
                let sql = "WITH n(i) AS (VALUES (1), (2), (3)) SELECT abs(CASE i WHEN 3 THEN -9223372036854775808 ELSE i END) AS n FROM n"
                for keeps in [false, true] {
                    let (rows, first) = db.open(sql)
                    try expect(first, numbers(1...2, more: true))
                    if keeps { try check(db.run(execute("CREATE TABLE t (a)")).first == 0, "No table.") }
                    try check(rows?.piece(1)?.starts(with: [219, UInt8(SQLITE_ERROR)]) == true, "The failure was lost.")
                }
                let (none, answer) = db.open("DELETE FROM t")
                try check(none == nil && answer == [221, 1], "A write gave rows.")
                let busy = SqliteDatabase.Failure.sql(code: SQLITE_BUSY, message: "")
                try check(SqliteDatabase.answer(busy).first == 222 && SqliteDatabase.answer(busy, asksAgain: false) == [219, 5, 0, 0, 0], "A stream asks again.")
            }
        },
        Case("SqliteDatabaseTests.aTransactionIsKeptOrNot") {
            try with { db in
                try fill(db, 0)
                let count = query("SELECT count(*) AS n FROM t")
                for (end, kept) in [([4], 0), ([3], 1)] as [([UInt8], Int64)] {
                    try expect(db.run([2, 0]), [0, 1])
                    try expect(db.run([2, 0]), [221, 4])
                    try expect(db.run([2, 1]), [0, 0])
                    try expect(db.run(execute("INSERT INTO t VALUES (1, 'x')")), changed(1, last: 1))
                    try expect(db.run(end), [0])
                    try expect(db.run(count), result(["n"], [[.int(kept)]]))
                }
                // SQLite undoes the transaction itself, and nothing after it is kept.
                try expect(db.run([2, 0]), [0, 1])
                try check(db.run(execute("INSERT OR ROLLBACK INTO t VALUES (1, 'x')")).first == 219, "A key came twice.")
                for request in [execute("INSERT INTO t VALUES (2, 'x')"), count, [3]] { try expect(db.run(request), [221, 7]) }
                try expect(db.run(count), result(["n"], [[.int(1)]]))
            }
        },
        Case("SqliteDatabaseTests.oneStatementTakesManyRows") {
            let total = RequestCounts()
            try with(counting: RequestWork(total: total)) { db in
                try fill(db, 0)
                let before = total.read().databasePrepare
                var request: [UInt8] = [6]
                Wire.putStr(&request, "INSERT INTO t VALUES (?1, ?2)")
                for id in 1...3 as ClosedRange<Int64> { put(&request, [.int(id), .text("n\(id)")]) }
                try expect(db.run(request), changed(3, last: 3))
                try check(total.read().databasePrepare == before + 1, "The statement was compiled for each row.")
                try expect(db.run(query("SELECT name FROM t WHERE id = 2")), result(["name"], [[.text("n2")]]))
            }
        },
        Case("SqliteDatabaseTests.aFixtureStaysAsItIs") {
            try temporary { path in
                let link = path + "-shm", copy = path + "-wal"
                try Data("fixture".utf8).write(to: URL(fileURLWithPath: path))
                try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
                try AppDatabases.copy(link, to: copy)
                try Data("app".utf8).write(to: URL(fileURLWithPath: copy))
                try check(try String(contentsOfFile: path, encoding: .utf8) == "fixture", "The app wrote to the fixture.")
                do {
                    try AppDatabases.copy(link, to: copy)
                    try check(false, "A fixture took the place of a database that was there.")
                } catch is CocoaError {}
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

    /// A table of the numbers from 1.
    private static func fill(_ db: Connection, _ count: Int64) throws {
        try check(db.run(execute("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")).first == 0, "No table.")
        let numbers = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1) INSERT INTO t SELECT i, 'x' FROM n WHERE i <= ?1"
        try check(db.run(execute(numbers, [.int(count)])).first == 0, "No rows.")
    }

    private static func numbers(_ range: ClosedRange<Int64>, more: Bool = false) -> [UInt8] {
        result(["n"], range.map { [.int($0)] }, truncated: more)
    }

    private static func temporary(_ body: (String) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { for end in ["", "-wal", "-shm"] { unlink(path + end) } }
        try body(path)
    }
}
