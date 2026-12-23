import Foundation
import HostCore
import RocABI
import RocHost
import Synchronization

@_cdecl("roc_grant_register_sqlite")
nonisolated func rocGrantRegisterSqlite() -> UInt8 {
    Grants.register(.sqlite, teardownOrder: 5) { _ in SqliteService() }
}

/// The page asks for no database, so this has no request. It says that the app
/// has the grant, and removes the databases of a run that keeps none.
@MainActor
final class SqliteService: ServiceHandler {
    let kinds: [UInt16] = []

    /// Set on the main thread before a worker can start.
    nonisolated static let isGranted = Atomic<Bool>(false)

    init() { Self.isGranted.store(true, ordering: .relaxed) }

    func teardown() {
        if Settings.current.storage == .ephemeral { try? FileManager.default.removeItem(atPath: AppDatabases.directory(for: .ephemeral)) }
    }
}

/// Where the app's own databases are.
enum AppDatabases {
    static func directory(for storage: Settings.Storage) -> String {
        let app: String
        switch storage {
        case .standard: app = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        case .suite(let name): app = name
        case .ephemeral: return TemporaryPath.of("databases")
        }
        let support = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)[0]
        return support + "/" + app.replacingOccurrences(of: "/", with: "-") + "/databases"
    }

    /// The path of a database. `Sqlite.DbName` checked the name, so another one
    /// is a mistake of the platform's.
    static func path(_ name: String) -> String {
        let letters = name.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
        guard letters, (1...64).contains(name.utf8.count) else { fatal("a SQLite request names a database that no DbName allows") }
        return directory(for: Settings.current.storage) + "/" + name + ".db"
    }
}

/// The hosted functions for databases. Each answers bytes that
/// `platform/Sqlite.roc` reads, and leaves no Swift object behind when a stop
/// unwinds the job: SQLite's own frames end first, because the statement sees
/// the stop flag and fails.
extension RocHosted {
    static func sqliteHostOpen(_ request: RocList) -> RocList {
        guard let context = WorkerContext.task() else {
            request.releaseBytes()
            return WorkerContext.answer([SqliteAnswer.wrongContext])
        }
        _ = WorkerContext.job("Sqlite.open")
        let thread = context.pointee.thread
        let answer = JobDatabases(table: thread.table, askPage: thread.wantsPlace).open(UnsafeRawBufferPointer(start: request.elements, count: request.length))
        request.releaseBytes()
        return context.list(answer)
    }

    static func sqliteHostBoxed(_ token: UInt64) -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Sqlite.open")
        if let box = context.pointee.thread.table.box(token, as: HandleKind.of(token) ?? .database) { return box }
        context.fault(.contract, "contract: a database that Sqlite opened has no box")
    }

    static func sqliteHostRun(_ token: UInt64, _ request: RocList) -> RocList {
        guard let context = WorkerContext.task() else {
            request.releaseBytes()
            return WorkerContext.answer([SqliteAnswer.wrongContext])
        }
        let bytes = UnsafeRawBufferPointer(start: request.elements, count: request.length)
        let answer = HandleKind.of(token) == .rows ? context.readRows(token, bytes) : context.runDatabase(token, bytes)
        guard let answer else {
            request.releaseBytes()
            context.fault(.contract, "contract: a stream of Sqlite rows went back to an earlier place; read db.rows again from its start")
        }
        request.releaseBytes()
        return context.list(answer)
    }
}

enum SqliteAnswer {
    static let closed: UInt8 = 48, noPlaceYet: UInt8 = 224, invalidFile: UInt8 = 217, tooMany: UInt8 = 218, notGranted: UInt8 = 253, wrongContext: UInt8 = 254
}

extension UnsafeMutablePointer where Pointee == WorkerContext {
    /// Run one request on an open database. Request 5 closes it.
    fileprivate func runDatabase(_ token: UInt64, _ request: UnsafeRawBufferPointer) -> [UInt8]? {
        let (_, resource) = WorkerContext.job("Sqlite", uses: token, as: .database)
        guard let database = resource as? SqliteDatabase else { return [SqliteAnswer.closed] }
        let table = pointee.thread.table
        if request.first == 5 {
            table.unpin(token, as: .database)
            table.close(token)
            return [0]
        }
        defer { table.unpin(token, as: .database) }
        if request.first == 8 { return openRows(of: database, request) }
        return database.run(request)
    }

    /// Request 8: the first piece of a statement's rows, after the token for
    /// the rest of them, or 0 when it is all.
    private func openRows(of database: SqliteDatabase, _ request: UnsafeRawBufferPointer) -> [UInt8] {
        let kind = HandleKind.rows, table = pointee.thread.table
        var full = [SqliteAnswer.tooMany]
        Wire.putU64(&full, UInt64(kind.open >= kind.perApp ? kind.perApp : kind.perJob))
        guard table.free(of: kind) > 0 else { return full }
        let (rows, piece) = database.open(request)
        guard piece.first == 0 else { return piece }
        var token: UInt64 = 0
        if let rows {
            guard let box = table.mint(rows, as: kind) else {
                rows.close()
                return full
            }
            token = RocBoxU64.value(of: box)
        }
        var answer: [UInt8] = [0]
        Wire.putU64(&answer, token)
        return answer + piece.dropFirst()
    }

    /// The next piece. Nil means that the job read it before.
    fileprivate func readRows(_ token: UInt64, _ request: UnsafeRawBufferPointer) -> [UInt8]? {
        let (_, resource) = WorkerContext.job("Sqlite.rows", uses: token, as: .rows)
        guard let rows = resource as? SqliteRows else { return [SqliteAnswer.closed] }
        defer { pointee.thread.table.unpin(token, as: .rows) }
        var input = SqliteInput(bytes: request)
        return rows.piece(input.u64())
    }
}

extension FileEntry {
    /// A database in write-ahead mode without commits in a log beside it, such as
    /// a copy or an attachment. SQLite cannot open it to read without making files
    /// there. A program that holds it for itself alone looks the same, so the host
    /// looks for a change after each statement.
    /// This reads the header through the entry's own descriptor: closing another
    /// one would end the locks that this process has on the file.
    func isStillDatabase(at path: String) -> Bool {
        func isMissing(_ end: String) -> Bool {
            var info = stat()
            return stat(path + end, &info) != 0 && __error().pointee == ENOENT
        }
        var header = [UInt8](repeating: 0, count: 20), log = stat()
        let count = header.withUnsafeMutableBytes { self.read(into: $0, at: 0) }
        guard count == 20, header.withUnsafeBytes(SqliteDatabase.isWriteAhead) else { return false }
        return isMissing("-wal") || stat(path + "-wal", &log) == 0 && log.st_size == 0 && isMissing("-shm")
    }
}

/// A job's wait for a place among the databases of the app. Roc's side holds how
/// far it is between two looks, so a job that stops leaves nothing here.
enum DatabasePlaces {
    struct Request: Sendable { fileprivate let number: UInt64 }

    private static let asked = Atomic<UInt64>(0), done = Atomic<UInt64>(0)

    /// The page has let go of everything that it dropped before `request`.
    static func pageLetGo(_ request: Request) { _ = done.max(request.number, ordering: .sequentiallyConsistent) }

    enum Wait: Equatable {
        case notYet
        case page(UInt64)
        /// Until so many databases of the app have closed.
        case closes(Int)
        case over

        init(_ number: UInt64) {
            switch number & 3 {
            case 0: self = .notYet
            case 1: self = .page(number >> 2)
            default: self = .closes(Int(number >> 2))
            }
        }

        var number: UInt64 {
            switch self {
            case .notYet, .over: 0
            case .page(let number): number << 2 | 1
            case .closes(let count): UInt64(count) << 2 | 2
            }
        }

        /// Where the wait is now. A try that comes after `over` is the last.
        var now: Wait {
            let kind = HandleKind.database
            switch self {
            case .page(let number) where DatabasePlaces.done.load(ordering: .sequentiallyConsistent) >= number:
                let closed = kind.closed, closing = kind.closing
                return closing == 0 ? .over : .closes(closed + closing)
            case .closes(let count) where kind.closing == 0 || kind.closed >= count: return .over
            default: return self
            }
        }
    }

    /// How long an open waits, as `busy_ms` in `Sqlite.roc`: a close can hang.
    static let longest: UInt64 = 10_000_000_000

    static func ask(_ page: (Request) -> Void) -> Wait {
        let number = asked.add(1, ordering: .sequentiallyConsistent).newValue
        page(Request(number: number))
        return .page(number)
    }
}

/// The databases that one worker instance opens.
struct JobDatabases {
    let table: HandleTable
    let askPage: (DatabasePlaces.Request) -> Void

    /// The request starts with what the last answer said about the wait for a
    /// place: how far it is, and when it began.
    func open(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        guard SqliteService.isGranted.load(ordering: .relaxed) else { return [SqliteAnswer.notGranted] }
        var input = SqliteInput(bytes: request)
        // Look at the closes first: a place that one gives after this is there for the try.
        var wait = DatabasePlaces.Wait(input.u64()).now
        let now = zl_clock(), told = input.u64(), since = wait == .notYet ? now : told
        if HostClock.elapsed(from: since, to: now) >= DatabasePlaces.longest { wait = .over }
        guard table.free(of: .database) > 0 else { return noPlace(wait, since) }
        let database: SqliteDatabase
        do throws(SqliteDatabase.Failure) {
            switch input.u8() {
            case 0: database = try connect(":memory:", readOnly: false)
            case 1:
                let path = AppDatabases.path(String(decoding: input.text(), as: UTF8.self))
                do { try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true) } catch {
                    // SQLite then says why it cannot open the file.
                }
                database = try connect(path, readOnly: false)
            case 2:
                guard let file = table.batchFile(input.u64()), input.u64() == 0, input.u64() == file.size,
                      !file.isTemporary, let path = file.currentPath() else {
                    return [SqliteAnswer.invalidFile]
                }
                let isStill = file.isStillDatabase(at: path)
                database = try connect(path, readOnly: true, still: isStill ? file : nil)
                guard file.isFile(at: path) else {
                    database.close()
                    return [SqliteAnswer.invalidFile]
                }
                // A program can have opened it since, and made its log.
                guard !isStill || file.isUnchanged && file.isStillDatabase(at: path) else {
                    database.close()
                    return SqliteDatabase.answer(.fileChanged)
                }
            case let other: fatal("unknown SQLite open \(other)")
            }
        } catch { return SqliteDatabase.answer(error) }
        // Another job can have taken the app's last place meanwhile.
        guard let box = table.mint(database, as: .database) else {
            database.close()
            return noPlace(wait, since)
        }
        var answer: [UInt8] = [0]
        Wire.putU64(&answer, RocBoxU64.value(of: box))
        return answer
    }

    private func connect(_ path: String, readOnly: Bool, still: FileEntry? = nil) throws(SqliteDatabase.Failure) -> SqliteDatabase {
        try SqliteDatabase(path: path, readOnly: readOnly, still: still) { _ in
            WorkerContext.current?.pointee.stop.pointee.load(ordering: .relaxed) ?? 0 == 0 ? 0 : 1
        }
    }

    private func noPlace(_ wait: DatabasePlaces.Wait, _ since: UInt64) -> [UInt8] {
        let kind = HandleKind.database
        let isJobFull = table.liveCount(of: kind) >= kind.perJob
        guard isJobFull || wait == .over else {
            var answer = [SqliteAnswer.noPlaceYet]
            Wire.putU64(&answer, (wait == .notYet ? DatabasePlaces.ask(askPage) : wait).number)
            Wire.putU64(&answer, since)
            return answer
        }
        var answer = [SqliteAnswer.tooMany]
        Wire.putU64(&answer, UInt64(isJobFull ? kind.perJob : kind.perApp))
        return answer
    }
}
