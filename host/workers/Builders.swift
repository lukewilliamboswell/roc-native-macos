import Foundation
import HostCore
import RocHost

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

/// A file-kind slot whose builder finished into a different slot.
private final class FinishedBuilderHandle: HostResource {}

/// The files and builders of one worker instance: what the functions in
/// HostedFiles.swift do. A discarded instance gets a new one.
final class JobFiles {
    private let table: HandleTable
    private var opened: [UInt64] = []
    private var outputLeft: UInt64 = 0
    private var work: RequestWork?

    init(_ table: HandleTable) { self.table = table }

    /// A job starts, and its builders may write this many bytes.
    func begin(maxOutput: UInt64, counting work: RequestWork? = nil) {
        outputLeft = maxOutput
        self.work = work
    }

    /// The job has ended. Its request may be waiting to hear so.
    func finish() { work = nil }

    /// Close every builder the call that just returned opened: a builder
    /// never outlives its call, so one a prepared state kept is refused
    /// (status 3) to every later job.
    func end() {
        for token in opened {
            if let b = table.held(token, as: .file) as? Builder, b.isOpen { b.expire() }
        }
        opened = []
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

    func mintEmpty() -> UnsafeMutableRawPointer? { table.mint(EmptyFileHandle(), as: .file) }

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

    func finish(_ token: UInt64, _ file: UInt64) -> UInt8? {
        if let status = refusal(token) { return status }
        guard let b = table.held(token, as: .file) as? Builder, table.held(file, as: .file) is EmptyFileHandle else { return 2 }
        guard b.finish(), let entry = FileEntry.open(b.temp, name: b.name, mime: b.mime) else { return nil }
        work?.count(.fileOpen)
        table.update(file, with: entry, as: .file)
        table.update(token, with: FinishedBuilderHandle(), as: .file)
        return 0
    }
}
