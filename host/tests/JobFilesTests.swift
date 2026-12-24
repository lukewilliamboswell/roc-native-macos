import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost

extension JobFiles {
    /// What `File.read!` gives a job. `next` runs before each piece.
    func read(_ token: UInt64, _ start: UInt64, _ len: UInt64, before next: (Int) -> Void = { _ in }) throws -> [UInt8]? {
        guard holds(token, start, len) else { return nil }
        read(token, start, into: .unfilledBytes(Int(len)))
        try waitForRead(before: next)
        return ended()
    }

    /// What `File.sha256!` gives a job.
    func digest(_ token: UInt64, _ start: UInt64, _ len: UInt64) throws -> [UInt8]? {
        guard holds(token, start, len) else { return nil }
        digest(token, start, len, into: .unfilledBytes(JobDigest.count))
        try waitForRead()
        return ended()
    }

    /// The bytes, or nil when the status says that the file is unreadable.
    private func ended() -> [UInt8]? {
        let isUnreadable = isUnreadable, list = takeRead()
        defer { list.releaseBytes() }
        return isUnreadable ? nil : list.bytes
    }

    /// What `FileBuilder.append_file!` does.
    func copy(_ file: UInt64, _ start: UInt64, _ len: UInt64, to builder: UInt64) throws -> Bool {
        guard appendFile(builder, file, start, len) == 0 else { return false }
        try waitForRead()
        return isCopied()
    }

    /// What `WaitHost.read!` does, on a thread of the test's.
    func waitForRead(before next: (Int) -> Void = { _ in }) throws {
        var pieces = 0
        next(0)
        while nextPiece() != nil {
            try check(holdThread { FileService.reading.load == (0, 0, 0) }, "A piece was not read.")
            pieces += 1
            next(pieces)
        }
    }
}

extension FileEntry {
    /// All of the file, or nil when it has changed or cannot be read.
    var contents: [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: Int(size))
        return bytes.withUnsafeMutableBytes { fill($0, from: 0) } ? bytes : nil
    }
}

/// The files and builders of a job, with no thread and no Roc instance.
@MainActor
enum JobFilesTests {
    private struct Job {
        let table = HandleTable()
        let files: JobFiles

        let waits = WaitBoard()

        init(maxOutput: UInt64 = 1_000) {
            files = JobFiles(table, waits)
            files.begin(maxOutput: maxOutput)
        }

        func mint() throws -> UInt64 {
            RocBoxU64.value(of: try require(files.mintEmpty(), "The table is full."))
        }

        func append(_ token: UInt64, _ text: String) -> UInt8? {
            Array(text.utf8).withUnsafeBytes { files.append(token, $0) }
        }

        func text(_ token: UInt64, _ start: UInt64, _ len: UInt64) throws -> String? {
            try files.read(token, start, len).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    static let cases: [Case] = [
        Case("JobFilesTests.opensAThousandDescriptors", process: .own) {
            var limit = rlimit()
            try check(getrlimit(RLIMIT_NOFILE, &limit) == 0, "The limit could not be read.")
            limit.rlim_cur = 256
            try check(setrlimit(RLIMIT_NOFILE, &limit) == 0, "The limit could not be lowered.")
            OpenFiles.raiseLimit()
            let before = ObserveSampler.openFiles()
            let copies = (0..<1_000).map { _ in dup(STDERR_FILENO) }
            defer { for copy in copies where copy >= 0 { close(copy) } }
            try check(!copies.contains(-1), "The app ran out of descriptors.")
            try check(ObserveSampler.openFiles() - before == 1_000, "The sampler did not count the descriptors.")
        },
        Case("JobFilesTests.buildThenRead") {
            let job = Job()
            defer { job.table.discard() }
            let file = try job.mint()
            try check(job.files.open(file, "a.txt", "text/plain") == 0, "The builder did not open.")
            try check(job.append(file, "hello ") == 0 && job.append(file, "world") == 0, "An append failed.")
            try check(job.files.finish(file) == 0, "The builder did not finish.")
            try check(job.files.size(file) == 11 && job.text(file, 0, 11) == "hello world", "The file's bytes differ.")
            try check(job.text(file, 6, 5) == "world" && job.text(file, 11, 0) == "", "A range's bytes differ.")
            let entry = try require(job.table.held(file, as: .file) as? FileEntry, "The token has no file.")
            try check(entry.name == "a.txt" && entry.mime == "text/plain", "The file lost its name or type.")

            // From a range of that file, then more of it. Copies do not
            // count as output.
            let copy = try job.mint()
            job.files.begin(maxOutput: 1)
            try check(job.files.open(copy, "b.txt", "text/plain") == 0 && job.files.copy(file, 6, 5, to: copy), "The first file was not copied.")
            try check(job.append(copy, "-") == 0 && job.files.copy(file, 0, 5, to: copy), "An append failed.")
            try check(job.files.finish(copy) == 0 && job.text(copy, 0, 11) == "world-hello", "The copy differs.")
        },
        Case("JobFilesTests.refusals") {
            let job = Job(maxOutput: 4)
            defer { job.table.discard() }
            let builder = try job.mint(), unopened = try job.mint()
            try check(job.append(unopened, "a") == 2 && job.files.finish(unopened) == 2, "An unopened builder was used.")
            try check(job.files.open(builder, "a", "") == 0, "The builder did not open.")
            try check(job.files.open(builder, "a", "") == 2, "A builder opened twice.")
            try check(job.append(builder, "12345") == 1 && job.append(builder, "1234") == 0, "The output bound is wrong.")
            try check(job.append(builder, "5") == 1, "The output bound was not kept.")
            try check(job.files.appendFile(builder, unopened, 0, 0) == 2, "A slot without a file was copied.")
            try check(job.files.finish(builder) == 0 && job.append(builder, "") == 2, "A finished builder was used.")
            try check(job.text(builder, 0, 5) == nil && job.text(builder, 5, 0) == nil && job.text(builder, 1, .max) == nil,
                      "A range past the end was read.")
            try check(job.files.open(unopened, "b", "") == 0 && job.files.appendFile(unopened, builder, 3, 2) == 2, "A range past the end was copied.")
            try check(job.files.size(0) == 0 && job.files.read(0, 0, 0) == nil, "An unknown token had a file.")
        },
        Case("JobFilesTests.droppedHandlesAreUsedAgain") {
            let job = Job()
            defer { job.table.discard() }
            for _ in 0..<2 * workerHandleCapacity {
                let box = try require(job.files.mintEmpty(), "Dropped handles filled the table.")
                try check(job.table.route(RocBoxU64.allocation(of: box)), "The table did not take back its handle.")
            }
            try check(job.table.liveCount == 1, "Minting left more than the last dropped handle.")
        },
        Case("JobFilesTests.changedFile") {
            let job = Job()
            defer { job.table.discard() }
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            defer { unlink(path) }
            try Data("four".utf8).write(to: URL(fileURLWithPath: path))
            let entry = try require(FileEntry.open(path).file, "Could not open the file.")
            let token = RocBoxU64.value(of: try require(job.table.mint(entry, as: .file), "The table is full."))
            try check(job.text(token, 0, 4) == "four", "The file was not read.")
            try check(truncate(path, 2) == 0, "Could not change the file.")
            try check(job.text(token, 0, 4) == nil, "A changed file was read.")
            let builder = try job.mint()
            try check(job.files.open(builder, "a", "") == 0, "The builder did not open.")
            try check(!job.files.copy(token, 0, 4, to: builder), "A changed file was copied.")
        },
        Case("JobFilesTests.chunksOfAFileThatChanges") {
            // Bytes 0 and 1 are read before the event, and 2 and 3 after it.
            let events: [(name: String, act: (String) throws -> Void, rest: String?)] = [
                ("longer", { try Data("abcdef".utf8).write(to: URL(fileURLWithPath: $0), options: []) }, nil),
                ("shorter", { try check(truncate($0, 3) == 0, "Could not shorten the file.") }, nil),
                ("replaced", { try Data("wxyz".utf8).write(to: URL(fileURLWithPath: $0), options: .atomic) }, "cd"),
                ("deleted", { try check(unlink($0) == 0, "Could not delete the file.") }, "cd"),
            ]
            for event in events {
                let job = Job()
                defer { job.table.discard() }
                let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
                defer { unlink(path) }
                try Data("abcd".utf8).write(to: URL(fileURLWithPath: path))
                let entry = try require(FileEntry.open(path).file, "Could not open the file.")
                let token = RocBoxU64.value(of: try require(job.table.mint(entry, as: .file), "The table is full."))
                try check(job.text(token, 0, 2) == "ab", "The first chunk was not read.")
                try event.act(path)
                let rest = try job.text(token, 2, 2)
                try check(rest == event.rest, "The next chunk of a file that is \(event.name) is \(rest ?? "unreadable").")
            }
        },
        // A piece is the most that a stop waits for, and the file is checked
        // around each one.
        Case("JobFilesTests.readsAPieceAtATime") {
            let bytes = (0..<(5 << 19)).map { UInt8(truncatingIfNeeded: $0 / 7) }
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            defer { unlink(path) }
            try Data(bytes).write(to: URL(fileURLWithPath: path))
            let job = Job()
            defer { job.table.discard() }
            let entry = try require(FileEntry.open(path).file, "Could not open the file.")
            let token = RocBoxU64.value(of: try require(job.table.mint(entry, as: .file), "The table is full."))
            let counts = RequestCounts()
            job.files.begin(maxOutput: 0, counting: RequestWork(total: counts))
            let start = 3, whole = try job.files.read(token, UInt64(start), UInt64(bytes.count - start))
            try check(whole.map { $0 == Array(bytes[start...]) } == true, "The bytes of a long read differ.")
            let work = counts.read()
            try check(work.fileRead == 40 && work.fileReadBytes == Int64(bytes.count - start), "A long read made \(work.fileRead) reads of \(work.fileReadBytes) bytes.")

            let length = UInt64(bytes.count)
            for range in [0..<length, 3..<length, 7..<7] {
                guard case .bytes(let onPage)? = FileService.sha256(entry, range.lowerBound, UInt64(range.count), FileJob()) else { return try check(false, "The page has no digest.") }
                try check(try job.files.digest(token, range.lowerBound, UInt64(range.count)) == onPage, "The digest of \(range) differs from the page's.")
            }
            try check(try job.files.digest(token, 1, length) == nil, "A range outside the file has a digest.")

            // The bytes of each piece are added to what the job had done before.
            var reports: [ProgressReport?] = []
            job.files.digest(token, 0, length, into: .unfilledBytes(JobDigest.count), reportingAfter: ProgressReport(done: 100, total: 3_000_000))
            try job.files.waitForRead { _ in reports.append(job.files.digestReport) }
            reports.append(job.files.digestReport)
            job.files.takeRead().releaseBytes()
            let expected = [0, 0, 1 << 20, 2 << 20, length].map { ProgressReport(done: 100 + $0, total: 3_000_000) }
            try check(reports == expected, "The digest reported \(reports).")
            try check(job.files.digestReport == nil, "A digest that has ended still reports.")
            // A copy waits for its pieces in the same way.
            let copied = try job.mint()
            try check(job.files.open(copied, "b", "") == 0 && job.files.appendFile(copied, token, 0, length) == 0, "The copy did not begin.")
            reports = []
            try job.files.waitForRead { _ in reports.append(job.files.digestReport) }
            try check(job.files.isCopied() && reports == [nil, nil, nil, nil], "A copy reported \(reports) for the digest before it.")

            let builder = try job.mint()
            try check(job.files.open(builder, "a", "") == 0 && job.files.copy(token, 0, UInt64(bytes.count), to: builder)
                      && job.files.finish(builder) == 0, "A long file was not copied.")
            try check(job.files.read(builder, 0, UInt64(bytes.count)).map { $0 == bytes } == true, "The copy of a long file differs.")

            var isShorter = false, wasAtRest = false
            let torn = try job.files.read(token, 0, UInt64(bytes.count)) { done in
                if job.waits.countElsewhere == 0 { wasAtRest = true }
                if done == 1 { isShorter = truncate(path, 5 << 18) == 0 }
            }
            try check(isShorter && torn == nil, "A file that changed between two pieces was read.")
            try check(try job.files.digest(token, 0, length) == nil, "A file that changed has a digest.")
            try check(!wasAtRest && job.waits.countElsewhere == 0, "A job that reads did not wait for the disk, or still waits after its bytes.")
        },
        Case("JobFilesTests.anEmptyFileThatWasFilledIsUnreadable") {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            defer { unlink(path) }
            try Data().write(to: URL(fileURLWithPath: path))
            let job = Job()
            defer { job.table.discard() }
            let entry = try require(FileEntry.open(path).file, "Could not open the file.")
            let token = RocBoxU64.value(of: try require(job.table.mint(entry, as: .file), "The table is full."))
            guard case .bytes(let onPage)? = FileService.sha256(entry, 0, 0, FileJob()) else { return try check(false, "The page has no digest of an empty file.") }
            try check(try job.files.digest(token, 0, 0) == onPage, "The digest of an empty file differs from the page's.")
            let builder = try job.mint()
            try check(job.files.open(builder, "a", "") == 0 && job.files.copy(token, 0, 0, to: builder) && job.files.read(token, 0, 0) == [], "An empty file was not read or copied.")
            let handle = try require(FileHandle(forWritingAtPath: path), "The file did not open to write.")
            try handle.write(contentsOf: Data([1]))
            try handle.close()
            try check(try job.files.digest(token, 0, 0) == nil, "A file that was filled since has the digest of nothing.")
            try check(try job.files.read(token, 0, 0) == nil && !job.files.copy(token, 0, 0, to: builder), "A file that was filled since reads or copies as empty.")
        },
        Case("JobFilesTests.callEnds") {
            let job = Job()
            defer { job.table.discard() }
            let builder = try job.mint()
            try check(job.files.open(builder, "a", "") == 0, "The builder did not open.")
            let path = try require(job.table.held(builder, as: .file) as? Builder, "The token has no builder.").temp.path
            job.files.end()
            try check(job.append(builder, "late") == 3 && job.files.finish(builder) == 3, "A builder outlived its call.")
            try check(FileManager.default.fileExists(atPath: path), "The file went before its builder.")
            // macOS can empty the temporary folder of an app that is open for days.
            try check(path.hasPrefix(try RunFolder.current.path() + "/"), "The file is not in the folder of the run.")
            job.table.discard()
            try check(!FileManager.default.fileExists(atPath: path), "The builder left its file.")
        },
        Case("JobFilesTests.aFullDiskAndAQuitLeaveNoFile", process: .own) {
            let (temp, stream) = try TempFile.create(), path = temp.path
            fclose(OpaquePointer(stream).map { UnsafeMutablePointer<FILE>($0) })
            // Nothing can be written to this stream, as on a full disk.
            var builder: Builder? = Builder(temp: temp, stream: UnsafeMutableRawPointer(try require(fopen(path, "rb"), "The file did not open.")), name: "a", mime: "")
            let wrote = [UInt8](repeating: 1, count: 100_000).withUnsafeBytes { builder?.write($0) }
            try check(wrote == false && builder?.size == 0, "A write that failed was counted.")
            let kept = try TempFile.create()
            fclose(OpaquePointer(kept.1).map { UnsafeMutablePointer<FILE>($0) })
            TempFile.removeAll()
            try check(!FileManager.default.fileExists(atPath: kept.0.path) && !FileManager.default.fileExists(atPath: path), "A quit left the file of a job.")
            builder = nil
        },
        Case("JobFilesTests.aStoredFileIsAwaitedUntilItsAnswerIsTaken") {
            let job = Job(), tooLong = String(repeating: "k", count: StoredFiles.longestKey + 1)
            defer { job.table.discard() }
            try check(job.waits.countElsewhere == 0, "A job waited before it asked.")
            job.files.ask(.read, tooLong)
            try check(job.waits.countElsewhere > 0, "A job that asked for a stored file did not wait for it.")
            try check(job.files.takeAnswer(0) == StoredFiles.Failure.keyTooLong.status && job.waits.countElsewhere == 0, "A job still waits after its answer.")
            job.files.ask(.read, tooLong)
            job.files.ask(.read, tooLong)
            job.files.end()
            try check(job.waits.countElsewhere == 0, "A job that ended still waits.")
        },
    ]
}
