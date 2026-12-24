import CommonCrypto
import Foundation
import HostCore
import HostObserve
import RocABI
import RocHost
import Synchronization

/// A file a job is writing (`Files.build!`): a temporary file open for
/// writing, until `finish!` makes it a file or the call that opened it
/// returns.
final class Builder: HostResource {
    let temp: TempFile
    /// The `FILE` stream writing it, held untyped.
    private var stream: UnsafeMutableRawPointer?
    let name: String
    let mime: String
    private(set) var size: UInt64 = 0
    /// The call that opened it has returned (status 3).
    private(set) var expired = false

    init(temp: TempFile, stream: UnsafeMutableRawPointer, name: String, mime: String) {
        self.temp = temp
        self.stream = stream
        self.name = name
        self.mime = mime
    }

    deinit { close() }

    var isOpen: Bool { stream != nil && !expired }

    func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let stream, bytes.count > 0 else { return true }
        guard fwrite(bytes.baseAddress, 1, bytes.count, stream.assumingMemoryBound(to: FILE.self)) == bytes.count else { return false }
        size += UInt64(bytes.count)
        return true
    }

    /// Finish: the bytes are flushed and the stream closed. False when they
    /// could not be written.
    func finish() -> Bool {
        guard let stream else { return false }
        self.stream = nil
        return fclose(stream.assumingMemoryBound(to: FILE.self)) == 0
    }

    /// The call that opened it returned: nothing more is written, and its
    /// file goes when the builder does.
    func expire() {
        expired = true
        close()
    }

    func close() {
        if let stream { fclose(stream.assumingMemoryBound(to: FILE.self)) }
        stream = nil
    }
}

/// A file-kind slot that Roc minted before giving it a resource.
private final class EmptyFileHandle: HostResource {}

/// The files and builders of one worker instance: what the functions in
/// HostedFiles.swift do. A discarded instance gets a new one.
final class JobFiles {
    private let table: HandleTable
    private var opened: [UInt64] = []
    private var outputLeft: UInt64 = 0
    private(set) var work: RequestWork?
    /// A quit waits for the running job.
    private var saves = false
    /// How long the job waits for a database that is busy.
    let busy = DatabaseWait()
    private let waits: WaitBoard

    init(_ table: HandleTable, _ waits: WaitBoard = WaitBoard()) {
        self.table = table
        self.waits = waits
    }

    /// A job starts, and its builders may write this many bytes.
    func begin(maxOutput: UInt64, saves: Bool = false, counting work: RequestWork? = nil, observing token: ObservedEffect? = nil) {
        outputLeft = maxOutput
        self.saves = saves
        self.work = work
        busy.begin(token)
    }

    /// The job has ended. Its request may be waiting to hear so.
    func finish() {
        work = nil
        busy.begin(nil)
    }

    /// Close every builder the call that just returned opened: a builder
    /// never outlives its call, so one a prepared state kept is refused
    /// (status 3) to every later job.
    func end() {
        for token in opened {
            if let b = table.held(token, as: .file) as? Builder, b.isOpen { b.expire() }
        }
        opened = []
        asked = nil
        stopReading()
    }

    /// The status a builder effect answers for `token`: nil when it is an
    /// open builder, 2 when it is not one, 3 when its call has returned.
    private func refusal(_ token: UInt64) -> UInt8? {
        guard let b = table.held(token, as: .file) as? Builder else { return 2 }
        if b.expired { return 3 }
        return b.isOpen ? nil : 2
    }

    // Extracting a file token can retire its last box before the hosted
    // call. Resolve file inputs until this turn drains, as for answers.
    // Builders and output slots still need live handles.
    func holds(_ token: UInt64, _ start: UInt64, _ len: UInt64) -> Bool {
        guard let entry = table.batchFile(token) else { return false }
        return start <= entry.size && len <= entry.size - start
    }

    // MARK: Reads

    /// The range that the job reads now. Its caller waits for each piece
    /// (`WaitHost.read!`), so the job holds no thread meanwhile.
    private var reading: JobRead? {
        didSet { waitsForDisk(reading != nil, before: oldValue != nil) }
    }

    /// A job that has asked the disk for something is not at rest.
    private func waitsForDisk(_ waits: Bool, before: Bool) {
        if waits != before { self.waits.waitsElsewhere(waits) }
    }

    /// Read as many bytes as `list` holds from `start`, then `takeRead`.
    func read(_ token: UInt64, _ start: UInt64, into list: RocList) {
        guard let entry = table.batchFile(token) else { fatal("a job reads a file that it does not hold") }
        reading = JobRead(entry, start, UInt64(list.length), into: .list(list), counting: work)
    }

    /// How far the job is with the pieces of its digest that have come, if that reports.
    var digestReport: ProgressReport? { reading?.report }

    /// Digest a range into `list`, then `takeRead`.
    func digest(_ token: UInt64, _ start: UInt64, _ length: UInt64, into list: RocList, reportingAfter before: ProgressReport? = nil) {
        guard let entry = table.batchFile(token) else { fatal("a job digests a file that it does not hold") }
        reading = JobRead(entry, start, length, into: .digest(JobDigest(), list), counting: work, reportingAfter: before)
    }

    /// The event of the next piece, or nil when none is to come.
    func nextPiece() -> OpaquePointer? { reading?.next() }

    /// The job lets its thread go until its piece comes. `note` hears when the
    /// job also gives up its place in the pool.
    func parksForPiece(_ note: @escaping @Sendable () -> Void) { reading?.wait?.parks(note) }

    /// Whether it had given up its place.
    func resumesWithPiece() -> Bool { reading?.wait?.resumes() ?? false }

    /// The bytes that `read` or `digest` asked for, or none when the file changed or
    /// could not be read.
    func takeRead() -> RocList {
        guard let read = reading, let list = read.target.list else { return .empty }
        reading = nil
        if read.isWhole {
            if case .digest(let digest, let list) = read.target { digest.finish(into: list) }
            return list
        }
        list.releaseBytes()
        return .empty
    }

    /// Whether the file changed or could not be read, before `takeRead`.
    var isUnreadable: Bool { reading.map { !$0.isWhole } ?? false }

    /// The end of a copy into a builder. False when it failed.
    func isCopied() -> Bool {
        guard let read = reading, case .builder = read.target else { return true }
        reading = nil
        return read.isWhole
    }

    /// A stopped job leaves its read behind. The instance's heap goes, and with
    /// it the list, so the read has a buffer of its own.
    private func stopReading() {
        reading?.stop()
        reading = nil
    }

    /// Of a file, or of a builder that is still open.
    func size(_ token: UInt64) -> UInt64 {
        if let builder = table.held(token, as: .file) as? Builder { return UInt64(builder.size) }
        return table.batchFile(token)?.size ?? 0
    }

    func mime(_ token: UInt64) -> String { table.batchFile(token)?.mime ?? "" }

    /// Reclaim what the job has let go first, so that it can use any number
    /// of files one after another.
    func mintEmpty() -> UnsafeMutableRawPointer? {
        _ = table.drainReleased()
        return table.mint(EmptyFileHandle(), as: .file)
    }

    /// Fails when no temporary file can be made.
    func open(_ token: UInt64, _ name: String, _ mime: String) throws(RunFolder.Failure) -> UInt8 {
        guard table.held(token, as: .file) is EmptyFileHandle else { return 2 }
        let (temp, stream) = try TempFile.create()
        work?.count(.fileOpen)
        table.update(token, with: Builder(temp: temp, stream: stream, name: name, mime: mime), as: .file)
        opened.append(token)
        return 0
    }

    /// Nil when the bytes could not be written.
    func append(_ token: UInt64, _ bytes: UnsafeRawBufferPointer) -> UInt8? {
        if let status = refusal(token) { return status }
        guard let b = table.held(token, as: .file) as? Builder else { return 2 }
        if UInt64(bytes.count) > outputLeft { return 1 }
        outputLeft -= UInt64(bytes.count)
        return b.write(bytes) ? 0 : nil
    }

    /// Copy a range of another file in. A built file is one temporary file, so
    /// this copies its bytes; as the API specifies, they do not count against
    /// the job's output bound. `isCopied` says how it ended.
    func appendFile(_ token: UInt64, _ file: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8 {
        if let status = refusal(token) { return status }
        guard let b = table.held(token, as: .file) as? Builder,
              let source = table.batchFile(file), start <= source.size, len <= source.size - start
        else { return 2 }
        reading = JobRead(source, start, len, into: .builder(b), counting: work)
        return 0
    }

    /// The file takes the builder's slot, and so its handle.
    func finish(_ token: UInt64) -> UInt8? {
        if let status = refusal(token) { return status }
        guard let b = table.held(token, as: .file) as? Builder else { return 2 }
        guard b.finish(), let entry = FileEntry.open(b.temp, name: b.name, mime: b.mime) else { return nil }
        work?.count(.fileOpen)
        table.update(token, with: entry, as: .file)
        return 0
    }

    // MARK: Stored files

    /// The operation that the job asked for last. It goes on if the job is
    /// stopped, and then nobody takes its answer.
    private var asked: StoredAnswer? {
        didSet { waitsForDisk(asked != nil, before: oldValue != nil) }
    }

    /// False when the job does not hold the file.
    func store(_ token: UInt64, _ start: UInt64, _ len: UInt64, _ key: String) -> Bool {
        guard let entry = table.batchFile(token), start <= entry.size, len <= entry.size - start else { return false }
        ask(.store(entry, start, len), key)
        return true
    }

    func ask(_ request: StoredFiles.Request, _ key: String) {
        let answer = StoredAnswer()
        asked = answer
        StoredFiles.current.submit(request, key, by: .job(saves: saves), counting: work) { given, _ in answer.give(given) }
    }

    /// Ask for a file of the app's `assets/`. Its answer is that for a stored file.
    func askAsset(_ name: String, in folder: Assets.Folder? = Assets.folder) {
        let answer = StoredAnswer()
        asked = answer
        FileService.reading.add(FileJob(counting: work)) { job in
            if let given = Assets.open(name, in: folder, for: job) { answer.give(given) }
        }
    }

    /// Set when the answer is there.
    var storedEvent: OpaquePointer? { asked?.arrival.event }

    /// The answer's status. A stored file goes behind the fresh handle
    /// `token`. Nil when there is no answer, or no such handle.
    func takeAnswer(_ token: UInt64) -> UInt8? {
        guard let answer = asked?.take() else { return nil }
        asked = nil
        if case .file(let entry) = answer {
            guard table.held(token, as: .file) is EmptyFileHandle else { return nil }
            table.update(token, with: entry, as: .file)
        }
        return answer.status
    }
}

/// A `zl_event`, which any thread may set.
final class WaitEvent: Sendable {
    private let address = UInt(bitPattern: zl_event_new())

    deinit { zl_event_free(event) }

    var event: OpaquePointer? { OpaquePointer(bitPattern: address) }

    func set() { zl_event_set(event) }
}

/// What a job waits for. The store gives it on a thread of its own.
private final class StoredAnswer: Sendable {
    let arrival = WaitEvent()
    private let answer = Mutex<StoredFiles.Answer?>(nil)

    func give(_ given: StoredFiles.Answer) {
        answer.withLock { $0 = given }
        arrival.set()
    }

    func take() -> StoredFiles.Answer? { answer.withLock { $0.take() } }
}

/// A job's wait for one piece. A job that reads holds the memory for all that it
/// asked for, so it keeps its place in the pool while the read moves, and no more
/// jobs hold such memory than the pool has places. Once `FileJobs` says that the
/// read has stalled, the job gives its place to one that can go on.
private final class PieceWait: Sendable {
    private struct State {
        /// Set while the job waits.
        var note: (@Sendable () -> Void)?
        var isStalled = false
        var isNoted = false

        // The lock is held while the pool is told, so it hears of a stall before it
        // hears that the job goes on.
        mutating func noteStall() {
            guard isStalled, !isNoted, let note else { return }
            isNoted = true
            note()
        }
    }
    private let state = Mutex(State())

    func parks(_ note: @escaping @Sendable () -> Void) {
        state.withLock { state in
            state.note = note
            state.noteStall()
        }
    }

    func stalls() {
        state.withLock { state in
            state.isStalled = true
            state.noteStall()
        }
    }

    /// Whether the pool was told of a stall.
    func resumes() -> Bool {
        state.withLock { state in
            state.note = nil
            return state.isNoted
        }
    }
}

/// The SHA-256 of what a job reads.
final class JobDigest {
    static let count = Int(CC_SHA256_DIGEST_LENGTH)
    private var context = CC_SHA256_CTX()

    init() { CC_SHA256_Init(&context) }

    func add(_ bytes: UnsafeRawBufferPointer) { CC_SHA256_Update(&context, bytes.baseAddress, CC_LONG(bytes.count)) }

    /// `list` has room for `count` bytes.
    func finish(into list: RocList) {
        CC_SHA256_Final(list.elements?.assumingMemoryBound(to: UInt8.self), &context)
    }
}

/// A range that a job reads, one piece after another. The read runs in
/// `FileService.reading`, and the job copies the piece when it wakes. macOS can
/// take any time to return from a read, and the job may be stopped by then, so
/// a read never writes where Roc's memory was.
private final class JobRead {
    enum Target {
        case list(RocList)
        case builder(Builder)
        /// The digest goes into the list once all of the range has come.
        case digest(JobDigest, RocList)

        /// What the job gets.
        var list: RocList? {
            switch self {
            case .list(let list), .digest(_, let list): list
            case .builder: nil
            }
        }

        func put(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool {
            switch self {
            case .list(let list):
                list.elements?.advanced(by: offset).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                return true
            case .builder(let builder): return builder.write(bytes)
            case .digest(let digest, _):
                digest.add(bytes)
                return true
            }
        }
    }

    /// Memory that no Roc value uses. The read has it until `arrival` is set,
    /// and the job after that.
    private final class Buffer: @unchecked Sendable {
        let bytes: UnsafeMutableRawBufferPointer
        let arrival = WaitEvent()
        let isFilled = Atomic(false)

        init(_ count: Int) { bytes = .allocate(byteCount: count, alignment: 16) }
        deinit { bytes.deallocate() }
    }

    /// A stop takes effect after this many bytes at the latest.
    static let piece: UInt64 = 1 << 20

    let target: Target
    private let entry: FileEntry
    private let start: UInt64, length: UInt64
    private let work: RequestWork?
    private let buffer: Buffer
    private var done: UInt64 = 0
    /// What the job had done before this read, if the read reports.
    private let before: ProgressReport?
    /// Each piece says whether the file is still the version that was opened, so an empty
    /// range asks for one empty piece.
    private var hasLooked = false
    private var asked: (job: FileJob, count: UInt64)?
    /// For the piece that was asked for last.
    private(set) var wait: PieceWait?

    init(_ entry: FileEntry, _ start: UInt64, _ length: UInt64, into target: Target, counting work: RequestWork?, reportingAfter before: ProgressReport? = nil) {
        self.entry = entry
        self.start = start
        self.length = length
        self.target = target
        self.work = work
        self.before = before
        buffer = Buffer(Int(min(length, Self.piece)))
    }

    var isWhole: Bool { done == length && hasLooked }
    var report: ProgressReport? { before.map { ProgressReport(done: $0.done &+ done, total: $0.total) } }

    /// Use the piece that has come, and ask for the next one.
    func next() -> OpaquePointer? {
        if let (_, count) = asked {
            asked = nil
            guard buffer.isFilled.exchange(false, ordering: .acquiring), target.put(UnsafeRawBufferPointer(rebasing: buffer.bytes[..<Int(count)]), at: Int(done)) else { return nil }
            done += count
            hasLooked = true
        }
        guard !isWhole else { return nil }
        let wait = PieceWait()
        let job = FileJob(counting: work, onStall: { wait.stalls() }), count = min(length - done, Self.piece)
        asked = (job, count)
        self.wait = wait
        FileService.reading.add(job) { [entry, buffer, from = start + done] job in
            let bytes = UnsafeMutableRawBufferPointer(rebasing: buffer.bytes[..<Int(count)])
            buffer.isFilled.store(entry.fill(bytes, from: from, for: job), ordering: .releasing)
            buffer.arrival.set()
        }
        return buffer.arrival.event
    }

    func stop() {
        if let (job, _) = asked { _ = FileService.reading.cancel(job) }
    }
}
