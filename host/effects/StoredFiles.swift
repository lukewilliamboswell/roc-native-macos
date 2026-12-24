import AppKit
import HostCore
import HostObserve
import RocABI
import Synchronization

// MARK: - Files the app stores between launches

/// The app's own copies of files, one for each key. A store writes a copy
/// beside the old file and flushes it to the disk, a few at a time and without
/// an order, because the source can be on a volume that is slow or gone. Then
/// it takes its turn to be renamed over the old file (`StoreOrder`), so whoever
/// reads meanwhile, a crash or a power failure finds the old file or the new
/// one, whole. The page and the worker jobs ask in the same way.
///
/// It belongs to the process. A reload keeps it, and quitting waits for it
/// (`InFlight`).
package final class StoredFiles: Sendable {
    /// Why an operation failed. Kinds 61 to 63 answer these after tag 13,
    /// and the job calls return them.
    package enum Failure: Error, Equatable {
        case unreadable, unavailable, diskFull, missing, tooManyHandles, keyTooLong
        /// These are only about a file that the app remembers (`RememberedFiles`).
        case fileGone, notSaved, notPermitted, noDisk(String)

        package var status: UInt8 {
            switch self {
            case .unreadable: 1
            case .unavailable: 3
            case .diskFull: 5
            case .missing: 6
            case .tooManyHandles: 7
            case .keyTooLong: 8
            case .fileGone: 9
            case .notSaved: 10
            case .notPermitted: 11
            case .noDisk: 12
            }
        }
    }

    package enum Request: Sendable {
        case store(FileEntry, UInt64, UInt64)
        /// Store the bytes that this makes. It can block, so it runs among the copies.
        case write(@Sendable (FileJob) throws(Failure) -> [UInt8])
        /// Store the second bytes in place of the first, unless anybody has asked for something
        /// else under the key.
        case renew([UInt8], [UInt8])
        case read
        case remove
    }

    package enum Answer: Sendable {
        case done
        case file(FileEntry)
        case failed(Failure)

        package var status: UInt8 {
            if case .failed(let failure) = self { return failure.status }
            return 0
        }
    }

    /// Every key this long has a name that fits the file system's 255 bytes,
    /// as each byte takes at most three.
    static let longestKey = 85

    package static let current = StoredFiles(at: directory(for: Settings.current.storage))

    private let directory: String
    private let removedAtExit: Bool
    /// Writes the copies.
    private let copies = FileJobs(on: DispatchQueue(label: "roc-native-macos.stored-copies", qos: .userInitiated, attributes: .concurrent), places: 4)
    /// Renames, removes, opens and flushes in the app's own folder. No source
    /// that is slow or gone holds it up.
    private let placing = DispatchQueue(label: "roc-native-macos.stored-files", qos: .userInitiated)
    private let inFlight: InFlight
    private let state = Mutex(State())

    private struct Operation {
        let name: String
        let key: String
        let request: Request
        /// Also counts what a store and its answer do.
        let job: FileJob
        let observation: EffectObservation?
        let then: @Sendable (Answer, EffectJob.Result?) -> Void
        /// Its number in `InFlight`.
        let flight: UInt64
        /// A store's whole copy, not yet in place.
        var part: Part?
        /// The work as a recording sees it, from its first part on.
        var began: EffectJob?
    }

    private struct Part {
        let name: String
        /// The app's folder, open with a lock.
        let folder: Int32
    }

    private struct State {
        /// Accepted operations that have not ended, and their order by name.
        var operations: [UInt64: Operation] = [:]
        var orders: [String: StoreOrder] = [:]
        var last: UInt64 = 0
        /// The process is ending, so it accepts nothing more.
        var closed = false
        var swept = false
        var disk: any Disk = SystemDisk()
    }

    init(at place: (path: String, temporary: Bool), counting inFlight: InFlight = .current) {
        self.inFlight = inFlight
        directory = place.path
        removedAtExit = place.temporary
    }

    /// `~/Library/Application Support/<app>/Files`. A spec run has a fresh
    /// temporary directory.
    static func directory(for storage: Settings.Storage) -> (path: String, temporary: Bool) {
        storage.folder.map { ($0 + "/Files", false) } ?? (TemporaryPath.of("stored"), true)
    }

    // MARK: Names

    /// The key's file name. Bytes other than `a-z 0-9 . _ -` are escaped,
    /// because a volume can ignore case and `/` ends a name. So is a leading
    /// dot, which leaves dot names for files still being written.
    static func fileName(_ key: String) throws(Failure) -> String {
        guard key.utf8.count <= longestKey else { throw .keyTooLong }
        // No key makes a lone `%`, so it can stand for the empty one.
        if key.isEmpty { return "%" }
        let digits = Array("0123456789abcdef".utf8)
        var name: [UInt8] = []
        for byte in key.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
                name.append(byte)
            case UInt8(ascii: ".") where !name.isEmpty: name.append(byte)
            default:
                name.append(UInt8(ascii: "%"))
                name.append(digits[Int(byte >> 4)])
                name.append(digits[Int(byte & 15)])
            }
        }
        return String(decoding: name, as: UTF8.self)
    }

    // MARK: Operations (any thread)

    /// Hold a quit for an operation whose request waits for a slot.
    func claimWaiting() -> InFlightClaim { InFlightClaim(.waits(nil), in: inFlight) }

    package enum Asker: Sendable { case page, job(saves: Bool) }

    /// Ask for an operation. It goes on even if whoever asked has gone. `then`
    /// runs once, on a queue of the host or right here.
    package func submit(_ request: Request, _ key: String, by asker: Asker = .page, claimed: InFlightClaim? = nil,
                        observing observation: EffectObservation? = nil, counting work: RequestWork? = nil,
                        then: @escaping @Sendable (Answer, EffectJob.Result?) -> Void) {
        let name: String
        do throws(Failure) { name = try Self.fileName(key) } catch {
            return then(.failed(error), observation?.begin()?.finish(.failed))
        }
        let job = FileJob(counting: work)
        let id: UInt64? = state.withLock { state in
            guard !state.closed else { return nil }
            if case .renew = request, state.orders[name] != nil { return nil }
            state.last += 1
            let item: InFlight.Item = switch asker {
            case .page: .stored
            case .job(let saves): .storedByJob(saves: saves)
            }
            state.operations[state.last] = Operation(name: name, key: key, request: request, job: job, observation: observation, then: then,
                                                     flight: claimed?.pass(on: item, job) ?? inFlight.begin(item, job))
            let kind: StoreOrder.Kind = switch request {
            case .store, .write, .renew: .store
            case .read: .read
            case .remove: .remove
            }
            state.orders[name, default: StoreOrder()].add(state.last, kind)
            return state.last
        }
        guard let id else { return then(.failed(.unavailable), observation?.begin()?.finish(.failed)) }
        switch request {
        case .store(let entry, let start, let len):
            copies.add(job) { [self] job in write(id, name, job) { job throws(Failure) in try copy(entry, start, len, job) } }
        case .write(let make):
            copies.add(job) { [self] job in write(id, name, job) { job throws(Failure) in try part(of: try make(job), job) } }
        case .renew(_, let bytes):
            copies.add(job) { [self] job in write(id, name, job) { job throws(Failure) in try part(of: bytes, job) } }
        case .read, .remove: break
        }
        advance(name)
    }

    /// The process is ending. Refuse every new operation. The accepted ones
    /// go on, and `InFlight` has them.
    func close() { state.withLock { $0.closed = true } }

    /// A part of the operation's work starts on this thread. The first is its
    /// start in the recording, noted before anyone else can end it, so that a
    /// start always has its result.
    private func begin(_ id: UInt64) -> EffectJob? {
        state.withLock { state in
            guard let operation = state.operations[id] else { return nil }
            if let began = operation.began { return EffectJob(began.token) }
            let timing = operation.observation?.begin()
            state.operations[id]?.began = timing
            return timing
        }
    }

    private func write(_ id: UInt64, _ name: String, _ job: FileJob, _ make: (FileJob) throws(Failure) -> Part) {
        let timing = begin(id)
        do throws(Failure) {
            let part = try make(job)
            timing?.pause()
            let wanted = state.withLock { state in
                guard state.orders[name]?.written(id) == true else { return false }
                state.operations[id]?.part = part
                return true
            }
            if !wanted { discard(part) }
        } catch {
            timing?.pause()
            let failed = state.withLock { state in
                state.orders[name]?.failed(id) == true ? Self.end([id], name, &state) : []
            }
            answer(failed, .failed(error))
        }
        advance(name)
    }

    /// Let the next operation on a file take its place.
    private func advance(_ name: String) {
        let next: (id: UInt64, operation: Operation)? = state.withLock { state in
            guard let id = state.orders[name]?.next(), let operation = state.operations[id] else { return nil }
            return (id, operation)
        }
        guard let next else { return }
        placing.async { [self] in
            place(next.id, next.operation)
            advance(name)
        }
    }

    private func place(_ id: UInt64, _ operation: Operation) {
        let timing = begin(id)
        var answer: Answer, placed = false
        switch operation.request {
        case .read:
            answer = stored(operation.key)
            if case .file = answer { operation.job.work?.count(.fileOpen) }
        case .renew(let old, _) where bytes(operation.key) != old:
            discard(operation.part!)
            (placed, answer) = (false, .done)
        case .store, .write, .renew: (placed, answer) = put(operation.part!, operation.name)
        case .remove: (placed, answer) = take(operation.name)
        }
        timing?.pause()
        let (own, older) = state.withLock { state in
            let older = state.orders[operation.name]?.finish(placed: placed) ?? []
            return (Self.end([id], operation.name, &state), Self.end(older, operation.name, &state))
        }
        self.answer(own, answer)
        // In the order of the requests each was stored and then replaced. If
        // the new file may not last, neither may that.
        for operation in older {
            _ = copies.cancel(operation.job)
            if let part = operation.part { discard(part) }
        }
        self.answer(older, answer)
    }

    /// Take operations out, to be answered.
    private static func end(_ ids: [UInt64], _ name: String, _ state: inout State) -> [Operation] {
        if state.orders[name]?.operations.isEmpty == true { state.orders[name] = nil }
        return ids.compactMap { state.operations.removeValue(forKey: $0) }
    }

    private func answer(_ operations: [Operation], _ answer: Answer) {
        for operation in operations {
            // One that was overtaken in the queue never began.
            let timing = operation.began ?? operation.observation?.begin()
            operation.then(answer, timing.map { EffectJob.end($0.token, answer.status == 0 ? .ok : .failed) })
            operation.job.work?.recordLate()
            // Only a file that was not stored is lost. One that was not remembered is where it was.
            switch operation.request {
            case .store where answer.status != 0: inFlight.end(operation.flight, .failed(answer.status))
            default: inFlight.end(operation.flight)
            }
        }
    }

    // MARK: The work, on the caller's thread

    /// Store a file before anything else can ask, as a spec's setup does.
    func store(_ key: String, _ entry: FileEntry, _ start: UInt64, _ len: UInt64) -> Failure? {
        do throws(Failure) {
            let name = try Self.fileName(key)
            if case .failed(let failure) = put(try copy(entry, start, len, FileJob()), name).answer { return failure }
            return nil
        } catch { return error }
    }

    func stored(_ key: String) -> Answer {
        do throws(Failure) {
            let path = directory + "/" + (try Self.fileName(key))
            var info = stat()
            guard stat(path, &info) == 0 else {
                return .failed(__error().pointee == ENOENT ? .missing : .unavailable)
            }
            switch FileEntry.open(stored: path, name: key, isAppsOwn: true) {
            case .opened(let entry): return .file(entry)
            case .noDescriptor: return .failed(.tooManyHandles)
            // Another copy of the app can remove it in between.
            case .notAFile: return .failed(stat(path, &info) != 0 && __error().pointee == ENOENT ? .missing : .unavailable)
            }
        } catch { return .failed(error) }
    }

    /// What is stored under a key, or nil when nothing is or it can't be read.
    private func bytes(_ key: String) -> [UInt8]? {
        guard case .file(let entry) = stored(key) else { return nil }
        return Self.bytes(of: entry, for: FileJob())
    }

    /// The whole of a small file.
    static func bytes(of entry: FileEntry, for job: FileJob) -> [UInt8]? {
        var isWhole = false
        let bytes = [UInt8](unsafeUninitializedCapacity: Int(entry.size)) { buffer, count in
            isWhole = entry.fill(UnsafeMutableRawBufferPointer(buffer), from: 0, for: job)
            count = isWhole ? buffer.count : 0
        }
        return isWhole ? bytes : nil
    }

    /// Write a flushed copy beside the stored files.
    private func copy(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, _ job: FileJob) throws(Failure) -> Part {
        let disk = disk
        return try part { name, folder throws(FileWriter.Failure) in
            try FileWriter.write(name, in: folder, mode: 0o600, entry, start, len, job, on: disk)
        }
    }

    private func part(of bytes: [UInt8], _ job: FileJob) throws(Failure) -> Part {
        let disk = disk
        return try part { name, folder throws(FileWriter.Failure) in
            try FileWriter.write(name, in: folder, mode: 0o600, bytes, job, on: disk)
        }
    }

    private func part(_ write: (String, Int32) throws(FileWriter.Failure) -> Void) throws(Failure) -> Part {
        let part = Part(name: Self.newPart(), folder: try prepare())
        do throws(FileWriter.Failure) {
            try write(part.name, part.folder)
            return part
        } catch {
            Darwin.close(part.folder)
            throw Self.failure(error)
        }
    }

    /// Move a copy to its name. `placed` is whether the name now has it, also
    /// when it may not last because the folder could not be flushed.
    private func put(_ part: Part, _ name: String) -> (placed: Bool, answer: Answer) {
        let disk = disk
        do throws(FileWriter.Failure) { try disk.rename(part.name, in: part.folder, to: name, in: part.folder) } catch {
            discard(part)
            return (false, .failed(Self.failure(error)))
        }
        defer { Darwin.close(part.folder) }
        do throws(FileWriter.Failure) { try disk.flush(part.folder, ".") } catch { return (true, .failed(Self.failure(error))) }
        return (true, .done)
    }

    private func take(_ name: String) -> (placed: Bool, answer: Answer) {
        let disk = disk, folder = roc_directory_open(directory)
        if folder < 0 { return __error().pointee == ENOENT ? (true, .done) : (false, .failed(.unavailable)) }
        defer { Darwin.close(folder) }
        do throws(FileWriter.Failure) { try disk.remove(name, in: folder) } catch {
            guard case .system(ENOENT) = error else { return (false, .failed(.unavailable)) }
        }
        // Also when nothing was there, as an earlier removal may not last yet.
        do throws(FileWriter.Failure) { try disk.flush(folder, ".") } catch { return (true, .failed(.unavailable)) }
        return (true, .done)
    }

    private func discard(_ part: Part) {
        unlinkat(part.folder, part.name, 0)
        Darwin.close(part.folder)
    }

    /// Make the directory and open it with a shared lock, which holds until
    /// the store is over. The first store of a launch also removes what an
    /// interrupted one left. It does so with the directory to itself, so no
    /// other running copy of the app is writing. When one is, a later store
    /// tries again.
    private func prepare() throws(Failure) -> Int32 {
        do throws(FileWriter.Failure) { try Self.makeFolder(directory, on: disk) } catch { throw Self.failure(error) }
        if !state.withLock({ $0.swept }) {
            let alone = roc_directory_open_alone(directory)
            if alone >= 0 {
                defer { Darwin.close(alone) }
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where Self.isPart(name) {
                    unlinkat(alone, name, 0)
                }
                state.withLock { $0.swept = true }
            }
        }
        let folder = roc_directory_open(directory)
        guard folder >= 0 else { throw Self.failure(.system(__error().pointee)) }
        return folder
    }

    /// Make a folder and those above it that are missing. A folder lasts
    /// through a power failure once the one that holds it is flushed.
    private static func makeFolder(_ path: String, on disk: any Disk) throws(FileWriter.Failure) {
        let parent = path.lastIndex(of: "/").map { $0 == path.startIndex ? "/" : String(path[..<$0]) } ?? "."
        do throws(FileWriter.Failure) { try disk.makeFolder(path) } catch {
            switch error {
            case .system(EEXIST): return
            case .system(ENOENT) where parent != path && parent != ".":
                try makeFolder(parent, on: disk)
                do throws(FileWriter.Failure) { try disk.makeFolder(path) } catch {
                    if case .system(EEXIST) = error { return }
                    throw error
                }
            default: throw error
            }
        }
        let holder = roc_directory_open(parent)
        guard holder >= 0 else { throw .system(__error().pointee) }
        defer { Darwin.close(holder) }
        try disk.flush(holder, parent)
    }

    /// How the name of a file still being written starts. No key's does.
    private static let part = ".part-"

    /// Whether a name has the whole form of `newPart`. Any other file is a person's.
    private static func isPart(_ name: String) -> Bool {
        UInt64(name.dropFirst(part.count)).map { name == "\(part)\($0)" } ?? false
    }

    /// A name that no other part has, in this process or another.
    static func newPart() -> String {
        var random: UInt64 = 0
        arc4random_buf(&random, 8)
        return "\(part)\(random)"
    }

    private static func failure(_ failure: FileWriter.Failure) -> Failure {
        switch failure {
        case .unreadable: .unreadable
        case .system(ENOSPC), .system(EDQUOT): .diskFull
        case .system(EMFILE), .system(ENFILE): .tooManyHandles
        case .system, .cancelled: .unavailable
        }
    }

    /// The disk that stores accepted from here on are written to.
    var disk: any Disk {
        get { state.withLock { $0.disk } }
        set { state.withLock { $0.disk = newValue } }
    }

    /// Remove a temporary directory, as the process ends.
    func removeTemporary() {
        guard removedAtExit else { return }
        _ = try? FileManager.default.removeItem(atPath: directory)
    }
}
