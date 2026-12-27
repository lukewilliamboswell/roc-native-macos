import AppKit
import RocABI
import Synchronization
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum RememberedFilesTests {
    static let cases: [Case] = [
        Case("RememberedFilesTests.aFileIsFoundAfterItMoves") {
            try withFiles { files, folder in
                try write("song", to: folder + "/a.txt")
                try remember("k", folder + "/a.txt", in: files)
                try check(text(opened("k", in: files)) == "song", "The file did not open.")
                try check(mkdir(folder + "/new", 0o700) == 0 && rename(folder + "/a.txt", folder + "/new/b.txt") == 0, "Could not move the file.")
                let moved = try opened("k", in: files)
                try check(moved.name == "b.txt" && text(moved) == "song" && !moved.isAppsOwn && moved.presentPath() != nil, "The moved file is \(moved.name).")
                // The record is made again, so the file is also found when only its place tells which it is.
                try MainLoop.wait { record("k", in: files)?.path.hasSuffix("/new/b.txt") == true }
            }
        },
        // As most apps save.
        Case("RememberedFilesTests.aFileThatWasReplacedIsTheNewOne") {
            try withFiles { files, folder in
                let path = folder + "/a.txt"
                try write("old", to: path)
                try remember("k", path, in: files)
                try write("new version", to: folder + "/saving")
                try check(rename(folder + "/saving", path) == 0, "Could not replace the file.")
                try check(text(opened("k", in: files)) == "new version", "The old file opened.")
                try check(text(opened("k", in: files)) == "new version", "The file did not open again.")
                // Deleted and made again, as a download that somebody repeats.
                unlink(path)
                try write("third", to: path)
                try check(text(opened("k", in: files)) == "third", "The file that was made again did not open.")
            }
        },
        Case("RememberedFilesTests.noFailureRemovesARecord") {
            try withFiles { files, folder in
                let path = folder + "/a.txt"
                try write("song", to: path)
                try remember("k", path, in: files)
                let kept = try require(stored("k", in: files), "Nothing was recorded.")

                try check(rename(path, folder + "-away") == 0, "Could not take the file away.")
                defer { unlink(folder + "-away") }
                // A file that was only renamed is found, so it goes for good.
                unlink(folder + "-away")
                try check(status(open("k", in: files)) == 9, "A deleted file has another answer.")
                try check(mkdir(path, 0o700) == 0, "Could not make a folder.")
                try check(status(open("k", in: files)) == 9, "A folder at the place of the file has another answer.")
                rmdir(path)
                try write("song", to: path)
                try check(chmod(path, 0) == 0, "Could not lock the file.")
                try check(status(open("k", in: files)) == 11, "A file that may not be read has another answer.")
                chmod(path, 0o600)
                try check(text(opened("k", in: files)) == "song", "A failure lost the record.")
                // macOS finds no file in a folder that the app may not open, as if there were none.
                try check(mkdir(folder + "/locked", 0o700) == 0, "Could not make a folder.")
                try write("song", to: folder + "/locked/b.txt")
                try remember("b", folder + "/locked/b.txt", in: files)
                let locked = stored("b", in: files)
                try check(chmod(folder + "/locked", 0) == 0, "Could not lock the folder.")
                let answer = try status(open("b", in: files))
                chmod(folder + "/locked", 0o700)
                try check(answer == 11 && stored("b", in: files) == locked, "A file in a locked folder answered \(answer).")
                try check(text(opened("b", in: files)) == "song", "The file did not open after its folder was unlocked.")
                // The bookmark is of no use, but the file is there.
                try put(RememberedFiles.Record(path: path, bookmark: Data([1, 2, 3])).bytes, under: "bad", in: files)
                try check(status(open("bad", in: files)) == 3, "A damaged bookmark has another answer.")
                try check(status(open("other", in: files)) == 6, "A key without a file has another answer.")

                // No disk is mounted or missed here: its place alone is not there.
                let name = "roc-test-\(UUID().uuidString)"
                let away = RememberedFiles.Record(path: "/Volumes/\(name)/Songs/a.txt", bookmark: Data([1, 2, 3])).bytes
                try put(away, under: "k", in: files)
                guard case .failed(.noDisk(name)) = try open("k", in: files) else {
                    throw CheckFailure(message: "A missing disk has another answer.", file: #filePath, line: #line)
                }
                try check(stored("k", in: files) == away, "A missing disk cost the record.")
                for damaged in [[], [1], [2] + kept.dropFirst(), [1, 255, 255, 255, 255], Array(kept.prefix(9))] as [[UInt8]] {
                    try put(damaged, under: "k", in: files)
                    let answer = try status(open("k", in: files))
                    try check(answer == 3 && stored("k", in: files) == damaged, "A damaged record answered \(answer).")
                }
            }
        },
        Case("RememberedFilesTests.aFileInTheTrashIsGone") {
            try withFiles { files, folder in
                let path = folder + "/a.txt", trash = folder + "/.Trash"
                try write("song", to: path)
                try remember("k", path, in: files)
                let kept = stored("k", in: files)
                try check(mkdir(trash, 0o700) == 0 && rename(path, trash + "/a.txt") == 0, "Could not move the file.")
                try check(status(open("k", in: files)) == 9 && stored("k", in: files) == kept, "A file in the Trash opened.")
                let thrown = try require(FileEntry.open(trash + "/a.txt").file, "Could not open the file.")
                try check(ask { files.remember("other", thrown, then: $0) } == 9, "A file in the Trash was remembered.")
                try write("again", to: path)
                try check(text(opened("k", in: files)) == "again", "A new file at the old place did not open.")
            }
        },
        // Whatever fails, the person's file is where it was.
        Case("RememberedFilesTests.aQuitTellsOfNoFileThatWasNotRemembered") {
            try withFiles { files, folder in
                let flight = InFlight(), records = StoredFiles(at: (folder + "/Quit", true), counting: flight), gate = DispatchSemaphore(value: 0)
                var told = 0, ends: [Bool] = []
                let quit = QuitWait(for: flight) { _, _ in
                    told += 1
                    return NoAlert()
                }
                let failed = Outcome()
                records.submit(.write { _ throws(StoredFiles.Failure) in
                    gate.wait()
                    throw .diskFull
                }, "k") { answer, _ in failed.give(answer) }
                _ = quit.begin(canStay: true) { ends.append($0) }
                gate.signal()
                try MainLoop.wait { !ends.isEmpty || told > 0 }
                try check(failed.status == 5 && ends == [true] && told == 0, "The quit told of a file that is not lost.")
            }
        },
        Case("RememberedFilesTests.onlyAPersonsFileIsRemembered") {
            try withFiles { files, folder in
                try write("song", to: folder + "/a.txt")
                let own = try require(FileEntry.open(stored: folder + "/a.txt", name: "a.txt", isAppsOwn: true).file, "Could not open the file.")
                try check(ask { files.remember("k", own, then: $0) } == 10, "The app's own file was remembered.")
                let gone = try require(FileEntry.open(folder + "/a.txt").file, "Could not open the file.")
                unlink(folder + "/a.txt")
                try check(ask { files.remember("k", gone, then: $0) } == 9, "A deleted file was remembered.")
                try check(ask { files.remember(String(repeating: "k", count: 86), gone, then: $0) } == 8, "A long key was taken.")
                try check(stored("k", in: files) == nil, "A failure made a record.")
            }
        },
        Case("RememberedFilesTests.aRecordIsThePersonsAlone") {
            try withFiles { files, folder in
                try write("song", to: folder + "/a.txt")
                try remember("k", folder + "/a.txt", in: files)
                var info = stat()
                try check(stat(folder + "/Bookmarks/k", &info) == 0 && info.st_mode & 0o777 == 0o600, "Others may read a record.")
                try check(stat(folder + "/Bookmarks", &info) == 0 && info.st_mode & 0o777 == 0o700, "Others may read the folder.")
                try check(ask { files.forget("k", then: $0) } == 0 && ask { files.forget("k", then: $0) } == 0, "Could not forget the file.")
                try check(status(open("k", in: files)) == 6, "A forgotten file opened.")
            }
        },
        // A record that was made again must not undo what the app asked meanwhile.
        Case("RememberedFilesTests.aRenewedRecordGivesWay") {
            try withFiles { files, folder in
                let old: [UInt8] = [1], new: [UInt8] = [2], other: [UInt8] = [3]
                try put(old, under: "k", in: files)
                try check(ask { files.records.submit(.renew(other, new), "k", then: $0) } == 0 && stored("k", in: files) == old, "Another record was replaced.")
                try check(ask { files.records.submit(.renew(old, new), "k", then: $0) } == 0 && stored("k", in: files) == new, "The record was not renewed.")
                try check(ask { files.forget("k", then: $0) } == 0, "Could not forget the file.")
                try check(ask { files.records.submit(.renew(new, old), "k", then: $0) } == 0 && stored("k", in: files) == nil, "A forgotten file came back.")
                // An older operation that still writes would count as replaced by it.
                let gate = DispatchSemaphore(value: 0), first = Outcome(), renewal = Outcome()
                files.records.submit(.write { _ in gate.wait(); return other }, "k") { answer, _ in first.give(answer) }
                files.records.submit(.renew(new, old), "k") { answer, _ in renewal.give(answer) }
                let isRefused = renewal.status != nil
                gate.signal()
                try MainLoop.wait { first.status != nil && renewal.status != nil }
                try check(isRefused && first.status == 0 && stored("k", in: files) == other, "A renewal took the place of what was asked.")
            }
        },
        Case("RememberedFilesTests.aRequestAnswersAndKeepsThePlaceToItself") {
            try withFiles { files, folder in
                let disk = "roc-test-\(UUID().uuidString)"
                try put(RememberedFiles.Record(path: "/Volumes/\(disk)/Secret/a.txt", bookmark: Data([1])).bytes, under: "away", in: files)
                try ServiceTableTests.recording(.files) { host in
                    let service = try require(host.fileService, "Missing file service.")
                    service.rememberedFiles = files
                    try write("song", to: folder + "/a.txt")
                    let entry = try require(FileEntry.open(folder + "/a.txt").file, "Could not open the file.")
                    let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                    defer { host.pageHandles.releaseUnsent(box) }
                    @MainActor func ask(_ id: UInt64, _ kind: UInt16, _ key: String, _ handles: [UInt64] = []) throws -> [UInt8] {
                        var body: [UInt8] = []
                        Wire.putStr(&body, key)
                        host.apply([0] + ServiceTableTests.effect(id, kind: kind, handles: handles, body: body), layout: false)
                        try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
                        return try require(ServiceTableTests.received.last, "Nothing was answered.").bytes
                    }
                    try check(try ask(3, 205, "k", [RocBoxU64.value(of: box)]).contains(40), "The file was not remembered.")
                    let found = try ask(4, 206, "k")
                    try check(contains(found, "a.txt") && !contains(found, folder), "The answer has the place of the file.")
                    let missing = try ask(5, 206, "away")
                    try check(contains(missing, disk) && !contains(missing, "Secret"), "A missing disk has the wrong answer.")
                    try check(try ask(6, 207, "k").contains(40), "The file was not forgotten.")
                }
            }
        },
    ]

    private final class NoAlert: QuitAlert {
        func update(_ notice: QuitNotice) {}
        func end() {}
    }

    private final class Outcome: Sendable {
        private let given = Mutex<StoredFiles.Answer?>(nil)
        var answer: StoredFiles.Answer? { given.withLock { $0 } }
        var status: UInt8? { answer?.status }
        func give(_ answer: StoredFiles.Answer) { given.withLock { $0 = answer } }
    }

    private static func ask(_ start: (@escaping RememberedFiles.Then) -> Void) throws -> UInt8? {
        let outcome = Outcome()
        start { answer, _ in outcome.give(answer) }
        try MainLoop.wait { outcome.status != nil }
        return outcome.status
    }

    private static func remember(_ key: String, _ path: String, in files: RememberedFiles) throws {
        let entry = try require(FileEntry.open(path).file, "Could not open the file.")
        try check(ask { files.remember(key, entry, then: $0) } == 0, "The file was not remembered.")
    }

    private static func open(_ key: String, in files: RememberedFiles) throws -> StoredFiles.Answer {
        let outcome = Outcome()
        files.open(key, FileJob()) { answer, _ in outcome.give(answer) }
        try MainLoop.wait { outcome.answer != nil }
        return outcome.answer!
    }

    private static func opened(_ key: String, in files: RememberedFiles) throws -> FileEntry {
        let answer = try open(key, in: files)
        guard case .file(let entry) = answer else {
            throw CheckFailure(message: "The file answered \(answer.status).", file: #filePath, line: #line)
        }
        return entry
    }

    private static func status(_ answer: StoredFiles.Answer) -> UInt8 { answer.status }

    private static func stored(_ key: String, in files: RememberedFiles) -> [UInt8]? {
        guard case .file(let entry) = files.records.stored(key) else { return nil }
        return StoredFiles.bytes(of: entry, for: FileJob())
    }

    private static func record(_ key: String, in files: RememberedFiles) -> RememberedFiles.Record? { stored(key, in: files).flatMap { RememberedFiles.Record($0) } }

    private static func put(_ bytes: [UInt8], under key: String, in files: RememberedFiles) throws {
        try check(ask { files.records.submit(.write { _ in bytes }, key, then: $0) } == 0, "Could not write a record.")
    }

    private static func write(_ text: String, to path: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }

    private static func text(_ entry: FileEntry) -> String? { entry.contents.flatMap { String(bytes: $0, encoding: .utf8) } }

    private static func contains(_ bytes: [UInt8], _ text: String) -> Bool { Data(bytes).range(of: Data(text.utf8)) != nil }

    /// Records in a temporary folder, beside the files of the test.
    private static func withFiles(_ body: (RememberedFiles, String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        defer { _ = try? FileManager.default.removeItem(atPath: folder) }
        let records = StoredFiles(at: (folder + "/Bookmarks", true), counting: InFlight())
        try body(RememberedFiles(records, isSandboxed: false), folder)
    }
}
