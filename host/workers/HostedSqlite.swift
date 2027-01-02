import Foundation
import HostCore
import HostObserve
import RocABI
import RocHost
import class RocHost.Host
import Synchronization

@_cdecl("roc_grant_register_sqlite")
nonisolated func rocGrantRegisterSqlite() -> UInt8 {
    Grants.register(.sqlite, teardownOrder: 5) { _ in SqliteService() }
}

/// The page asks for no database, so this has no request. It says that the app
/// has the grant.
@MainActor
final class SqliteService: ServiceHandler {
    let kinds: [ServiceKind] = []

    /// Set on the main thread before a worker can start.
    nonisolated static let isGranted = Atomic<Bool>(false)

    init() { Self.isGranted.store(true, ordering: .relaxed) }

    /// `database` puts a file where one of the app's own databases goes, before
    /// the app starts. `database-pages` says how much room the disk has for one.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        let f = line.fields
        switch line.verb {
        case "database" where line.k == 0:
            guard f.count == 2, AppDatabases.isName(f[0]) else { return .failed("database needs a name and a file", nil) }
            guard Settings.current.storage == .ephemeral else { return .failed("database needs the spec's own storage, which ROC_STORAGE_SUITE replaces", nil) }
            do { try AppDatabases.copy(f[1], to: AppDatabases.openPath(f[0])) } catch { return .failed("could not copy \(SpecSteps.quote(f[1])) to the database \(f[0]): \(error.localizedDescription)", nil) }
            return .next
        case "database-pages":
            guard f.count == 2, AppDatabases.isName(f[0]), let pages = Int(f[1]), pages > 0 else { return .failed("database-pages needs a name and a positive number", nil) }
            AppDatabases.room(for: f[0]).pages.store(pages, ordering: .relaxed)
            return .next
        default: return nil
        }
    }
}

/// Where the app's own databases are.
enum AppDatabases {
    /// The room that the disk has for a database. Every connection to it looks here
    /// before a statement, because the room can change while it is open.
    final class Room: Sendable {
        /// 0 lets the database grow until the disk itself is full.
        let pages = Atomic<Int>(0)
    }

    private static let rooms = Mutex<[String: Room]>([:])

    static func room(for name: String) -> Room {
        rooms.withLock { rooms in
            if let room = rooms[name] { return room }
            let room = Room()
            rooms[name] = room
            return room
        }
    }

    private static let ephemeral = TemporaryPath.folderOfRun("databases")

    /// A copy of a link is a link, and the app would write to the file behind it.
    static func copy(_ source: String, to place: String) throws {
        try FileManager.default.createDirectory(atPath: (place as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: (source as NSString).resolvingSymlinksInPath, toPath: place)
    }

    static func directory(for storage: Settings.Storage) -> String {
        storage.folder.map { $0 + "/databases" } ?? TemporaryPath.of("databases")
    }

    /// The path of a database. `Sqlite.DbName` checked the name, so another one
    /// is a mistake of the platform's.
    static func path(_ name: String) -> String {
        guard isName(name) else { fatal("a SQLite request names a database that no DbName allows") }
        return directory(for: Settings.current.storage) + "/" + name + ".db"
    }

    static func openPath(_ name: String) -> String {
        if Settings.current.storage == .ephemeral { _ = ephemeral }
        return path(name)
    }

    /// The path of a database that goes with this run of the app. It is in a folder that
    /// this makes.
    static func temporaryPath(_ name: String) throws(SqliteDatabase.Failure) -> String {
        guard isName(name) else { fatal("a SQLite request names a database that no DbName allows") }
        do throws(RunFolder.Failure) {
            let folder = try RunFolder.current.path() + "/databases"
            guard mkdir(folder, 0o700) == 0 || __error().pointee == EEXIST else { throw RunFolder.Failure(folder) }
            return folder + "/" + name + ".db"
        } catch { throw SqliteDatabase.noFolder(error) }
    }

    static func isName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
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
        let thread = context.pointee.thread, bytes = UnsafeRawBufferPointer(start: request.elements, count: request.length)
        let answer = JobDatabases(table: thread.table, askPage: thread.wantsPlace, work: thread.files.work).open(bytes)
        thread.files.busy.saw(answer, to: bytes, on: nil)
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
            context.fault(.contract, "contract: a stream of Sqlite rows went back to an earlier place; read db.rows or db.pieces again from the start")
        }
        context.pointee.thread.files.busy.saw(answer, to: bytes, on: token)
        request.releaseBytes()
        return context.list(answer)
    }
}

/// The time that a job waits for a database that another connection keeps busy.
/// `Sqlite.roc` asks for the same thing again until it is done or 10 seconds are over.
final class DatabaseWait {
    private struct Asked {
        let token: UInt64?, start: [UInt8], count: Int
        let since: Int64
        var last: Int64
    }
    private var asked: Asked?
    private var effect: ObservedEffect?

    /// Another job starts, or none. The one before can have stopped while it waited.
    func begin(_ effect: ObservedEffect?) {
        if let asked { record(asked, until: asked.last) }
        self.effect = effect
    }

    func saw(_ answer: [UInt8], to request: UnsafeRawBufferPointer, on token: UInt64?) {
        guard let effect else { return }
        let isBusy = answer.first == SqliteAnswer.busy
        guard isBusy || asked != nil else { return }
        let now = effect.now(), start = request.prefix(1024)
        if let asked {
            let isSame = asked.token == token && asked.count == request.count && asked.start.elementsEqual(start)
            if isBusy, isSame { return self.asked!.last = now }
            record(asked, until: isSame ? now : asked.last)
        }
        if isBusy { asked = Asked(token: token, start: Array(start), count: request.count, since: now, last: now) }
    }

    private func record(_ asked: Asked, until end: Int64) {
        effect?.span(.databaseBusy, thread: Observe.threadID(), start: asked.since, end: end)
        self.asked = nil
    }
}

enum SqliteAnswer {
    static let busy: UInt8 = 222, closed: UInt8 = WorkerAnswer.closed, noPlaceYet: UInt8 = 224, journalOutOfReach: UInt8 = 225, invalidFile: UInt8 = 217, tooMany: UInt8 = 218, notGranted: UInt8 = WorkerAnswer.notGranted, wrongContext: UInt8 = WorkerAnswer.wrongContext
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
    func isStillDatabase(at path: String, counting work: RequestWork? = nil) -> Bool {
        var header = [UInt8](repeating: 0, count: 20)
        let count = header.withUnsafeMutableBytes { self.read(into: $0, at: 0, counting: work) }
        guard count == 20, header.withUnsafeBytes(SqliteDatabase.isWriteAhead) else { return false }
        return Self.isMissing(path + "-wal") || Self.hasEmptyLog(at: path) && Self.isMissing(path + "-shm")
    }

    /// Whether the log beside a database has no commits, or is not there. A program
    /// commits to it first, and the database itself changes later. A log that
    /// cannot be looked at can have some.
    static func hasEmptyLog(at path: String) -> Bool {
        var log = stat()
        return stat(path + "-wal", &log) == 0 ? log.st_size == 0 : __error().pointee == ENOENT
    }

    /// Whether the host may look for the files that SQLite keeps beside a database.
    /// SQLite takes a journal that it can't see for one that is not there, and would
    /// then read what an interrupted write left, without an error. A name that is too
    /// long for the disk can't be there.
    static func canSeeLogs(at path: String) -> Bool {
        ["-journal", "-wal"].allSatisfy { end in
            var info = stat()
            return stat(path + end, &info) == 0 || [ENOENT, ENAMETOOLONG].contains(__error().pointee)
        }
    }

    private static func isMissing(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && __error().pointee == ENOENT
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
    var work: RequestWork?

    /// The request starts with what the last answer said about the wait for a
    /// place: how far it is, and when it began.
    func open(_ request: UnsafeRawBufferPointer) -> [UInt8] {
        guard SqliteService.isGranted.load(ordering: .relaxed) else { return [SqliteAnswer.notGranted] }
        var input = SqliteInput(bytes: request)
        // Look at the closes first: a place that one gives after this is there for the try.
        var wait = DatabasePlaces.Wait(input.u64()).now
        let now = zl_clock(), told = input.u64(), since = wait == .notYet ? now : told
        if HostClock.elapsed(from: since, to: now) >= DatabasePlaces.longest { wait = .over }
        let kind = input.u8()
        if kind == 4 {
            let name = String(decoding: input.text(), as: UTF8.self)
            return [0] + Array(AppDatabases.path(name).utf8)
        }
        guard table.free(of: .database) > 0 else { return noPlace(wait, since) }
        let database: SqliteDatabase
        do throws(SqliteDatabase.Failure) {
            switch kind {
            case 0: database = try connect(":memory:", readOnly: false)
            case 1:
                let name = String(decoding: input.text(), as: UTF8.self), path = AppDatabases.openPath(name)
                do { try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true) } catch {
                    // SQLite then says why it cannot open the file.
                }
                database = try connect(path, readOnly: false, room: AppDatabases.room(for: name))
            case 2:
                guard let file = table.batchFile(input.u64()), input.u64() == 0, input.u64() == file.size,
                      !file.isTemporary, let path = file.currentPath() else {
                    return [SqliteAnswer.invalidFile]
                }
                guard FileEntry.canSeeLogs(at: path) else { return [SqliteAnswer.journalOutOfReach] }
                let isStill = file.isStillDatabase(at: path, counting: work)
                database = try connect(path, readOnly: true, picked: file, still: isStill ? file : nil)
                guard file.isFile(at: path) else {
                    database.close()
                    return [SqliteAnswer.invalidFile]
                }
                // A program can have opened it since, and made its log.
                guard !isStill || file.isUnchanged && file.isStillDatabase(at: path, counting: work) else {
                    database.close()
                    return SqliteDatabase.answer(.fileChanged)
                }
            case 3:
                let path = try AppDatabases.temporaryPath(String(decoding: input.text(), as: UTF8.self))
                database = try connect(path, readOnly: false, lasts: false)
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

    private func connect(_ path: String, readOnly: Bool, picked: FileEntry? = nil, still: FileEntry? = nil, room: AppDatabases.Room? = nil, lasts: Bool = true) throws(SqliteDatabase.Failure) -> SqliteDatabase {
        try SqliteDatabase(path: path, readOnly: readOnly, lasts: lasts, picked: picked, still: still, room: room) { _ in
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
