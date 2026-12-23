import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost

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

        func text(_ token: UInt64, _ start: UInt64, _ len: UInt64) -> String? {
            files.read(token, start, len).map { String(decoding: $0, as: UTF8.self) }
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
            try check(job.files.open(file, "a.txt", "text/plain", 0, 0, 0) == 0, "The builder did not open.")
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
            try check(job.files.open(copy, "b.txt", "text/plain", file, 6, 5) == 0, "The builder did not open from a file.")
            try check(job.append(copy, "-") == 0 && job.files.appendFile(copy, file, 0, 5) == 0, "An append failed.")
            try check(job.files.finish(copy) == 0 && job.text(copy, 0, 11) == "world-hello", "The copy differs.")
        },
        Case("JobFilesTests.refusals") {
            let job = Job(maxOutput: 4)
            defer { job.table.discard() }
            let builder = try job.mint(), unopened = try job.mint()
            try check(job.append(unopened, "a") == 2 && job.files.finish(unopened) == 2, "An unopened builder was used.")
            try check(job.files.open(builder, "a", "", 0, 0, 0) == 0, "The builder did not open.")
            try check(job.files.open(builder, "a", "", 0, 0, 0) == 2, "A builder opened twice.")
            try check(job.append(builder, "12345") == 1 && job.append(builder, "1234") == 0, "The output bound is wrong.")
            try check(job.append(builder, "5") == 1, "The output bound was not kept.")
            try check(job.files.appendFile(builder, unopened, 0, 0) == 2, "A slot without a file was copied.")
            try check(job.files.finish(builder) == 0 && job.append(builder, "") == 2, "A finished builder was used.")
            try check(job.text(builder, 0, 5) == nil && job.text(builder, 5, 0) == nil && job.text(builder, 1, .max) == nil,
                      "A range past the end was read.")
            try check(job.files.open(unopened, "b", "", builder, 3, 2) == 2, "A builder opened from a range past the end.")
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
            try check(job.files.open(builder, "a", "", 0, 0, 0) == 0, "The builder did not open.")
            try check(job.files.appendFile(builder, token, 0, 4) == nil, "A changed file was copied.")
        },
        Case("JobFilesTests.callEnds") {
            let job = Job()
            defer { job.table.discard() }
            let builder = try job.mint()
            try check(job.files.open(builder, "a", "", 0, 0, 0) == 0, "The builder did not open.")
            let path = try require(job.table.held(builder, as: .file) as? Builder, "The token has no builder.").temp.path
            job.files.end()
            try check(job.append(builder, "late") == 3 && job.files.finish(builder) == 3, "A builder outlived its call.")
            try check(FileManager.default.fileExists(atPath: path), "The file went before its builder.")
            job.table.discard()
            try check(!FileManager.default.fileExists(atPath: path), "The builder left its file.")
        },
        Case("JobFilesTests.aStoredFileIsAwaitedUntilItsAnswerIsTaken") {
            let job = Job(), tooLong = String(repeating: "k", count: StoredFiles.longestKey + 1)
            defer { job.table.discard() }
            try check(job.waits.noneElsewhere, "A job waited before it asked.")
            job.files.ask(.read, tooLong)
            try check(!job.waits.noneElsewhere, "A job that asked for a stored file did not wait for it.")
            try check(job.files.takeAnswer(0) == StoredFiles.Failure.keyTooLong.status && job.waits.noneElsewhere, "A job still waits after its answer.")
            job.files.ask(.read, tooLong)
            job.files.ask(.read, tooLong)
            job.files.end()
            try check(job.waits.noneElsewhere, "A job that ended still waits.")
        },
    ]
}
