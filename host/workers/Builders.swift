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

    /// Copy a range of another file in. A built file is one temporary file,
    /// so appending a file copies its bytes; as the API specifies, they do
    /// not count against the job's output bound.
    func append(_ entry: FileEntry, _ start: UInt64, _ len: UInt64, counting work: RequestWork?) -> Bool {
        var ok = true
        let progress = FileService.chunks(entry, start, len, nil, counting: work) { if ok { ok = write($0) } }
        return progress.isDone && ok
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
    /// How long the job waits for a database that is busy.
    let busy = DatabaseWait()
    private let waits: WaitBoard

    init(_ table: HandleTable, _ waits: WaitBoard = WaitBoard()) {
        self.table = table
        self.waits = waits
    }

    /// A job starts, and its builders may write this many bytes.
    func begin(maxOutput: UInt64, counting work: RequestWork? = nil, observing token: ObservedEffect? = nil) {
        outputLeft = maxOutput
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
    func read(_ token: UInt64, _ start: UInt64, _ len: UInt64) -> [UInt8]? {
        guard let entry = table.batchFile(token), start <= entry.size, len <= entry.size - start else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(len))
        return FileService.chunks(entry, start, len, nil, counting: work, { bytes.append(contentsOf: $0) }).isDone ? bytes : nil
    }

    func size(_ token: UInt64) -> UInt64 {
        table.batchFile(token)?.size ?? 0
    }

    func mime(_ token: UInt64) -> String { table.batchFile(token)?.mime ?? "" }

    /// Reclaim what the job has let go first, so that it can use any number
    /// of files one after another. The platform mints before it takes the
    /// token of any file the same effect reads, so no dropped file whose
    /// token is still to be read is released here.
    func mintEmpty() -> UnsafeMutableRawPointer? {
        _ = table.drainReleased()
        return table.mint(EmptyFileHandle(), as: .file)
    }

    /// Nil when no temporary file could be made.
    func open(_ token: UInt64, _ name: String, _ mime: String, _ from: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8? {
        guard table.held(token, as: .file) is EmptyFileHandle else { return 2 }
        guard let (temp, stream) = TempFile.create() else { return nil }
        work?.count(.fileOpen)
        let builder = Builder(temp: temp, stream: stream, name: name, mime: mime)
        if from != 0 {
            guard let source = table.batchFile(from), start <= source.size, len <= source.size - start else { return 2 }
            if !builder.append(source, start, len, counting: work) { return nil }
        }
        table.update(token, with: builder, as: .file)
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

    func appendFile(_ token: UInt64, _ file: UInt64, _ start: UInt64, _ len: UInt64) -> UInt8? {
        if let status = refusal(token) { return status }
        guard let b = table.held(token, as: .file) as? Builder,
              let source = table.batchFile(file), start <= source.size, len <= source.size - start
        else { return 2 }
        return b.append(source, start, len, counting: work) ? 0 : nil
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
        didSet { if (oldValue == nil) != (asked == nil) { waits.waitsElsewhere(asked != nil) } }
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
        StoredFiles.current.submit(request, key, byJob: true, counting: work) { given, _ in answer.give(given) }
    }

    /// Set when the answer is there.
    var storedEvent: OpaquePointer? { asked?.event }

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

/// What a job waits for. The store gives it on a thread of its own.
private final class StoredAnswer: Sendable {
    /// The address of a `zl_event`, which any thread may set.
    private let address: UInt
    private let answer = Mutex<StoredFiles.Answer?>(nil)

    init() { address = UInt(bitPattern: zl_event_new()) }
    deinit { zl_event_free(event) }

    var event: OpaquePointer? { OpaquePointer(bitPattern: address) }

    func give(_ given: StoredFiles.Answer) {
        answer.withLock { $0 = given }
        zl_event_set(event)
    }

    func take() -> StoredFiles.Answer? { answer.withLock { $0.take() } }
}
