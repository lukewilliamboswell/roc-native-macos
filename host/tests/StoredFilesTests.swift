import AppKit
import RocABI
import Synchronization
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum StoredFilesTests {
    static let cases: [Case] = [
        Case("StoredFilesTests.namesAreSafeAndDistinct") {
            let keys = ["", "%", ".", "..", ".part-1-1", "a", "A", "a.txt", "a/b", "a%2fb", "é", "e\u{301}", String(repeating: "Z", count: 85), String(repeating: "z", count: 85)]
            let names = try keys.map { try StoredFiles.fileName($0) }
            try check(Set(names).count == keys.count, "Two keys share a file name.")
            for name in names {
                try check(!name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && name.utf8.count <= 255 && name == name.lowercased(),
                          "\(name) is not a safe file name.")
            }
            do {
                _ = try StoredFiles.fileName(String(repeating: "é", count: 43))
                throw CheckFailure(message: "A key of 86 bytes was accepted.", file: #filePath, line: #line)
            } catch StoredFiles.Failure.keyTooLong {}
        },
        Case("StoredFilesTests.aFailedStoreKeepsTheOldFile") {
            try withStore { files, directory in
                let source = directory + "-source"
                defer { unlink(source) }
                try Data("old".utf8).write(to: URL(fileURLWithPath: source))
                let old = try require(FileEntry.open(source).file, "Could not open the source.")
                try check(files.store("k.txt", old, 0, old.size) == nil, "Could not store a file.")
                let held = try file("k.txt", in: files)
                files.disk = ScriptedDisk(failures: ["k.txt": ENOSPC])
                try check(files.store("k.txt", old, 1, 1) == .diskFull, "The failure was not reported.")
                files.disk = SystemDisk()
                // The source changes in place, so there is no whole version to copy.
                let stream = try require(fopen(source, "wb"), "Could not rewrite the source.")
                fputs("newer", stream)
                fclose(stream)
                try check(files.store("k.txt", old, 0, old.size) == .unreadable, "A changed source was stored.")
                try check(text(file("k.txt", in: files)) == "old", "A failed store changed the file.")
                let new = try require(FileEntry.open(source).file, "Could not open the source.")
                try check(files.store("k.txt", new, 1, 3) == nil, "Could not replace the file.")
                try check(text(file("k.txt", in: files)) == "ewe" && text(held) == "old",
                          "A replacement did not store the range, or changed a held file.")
                try check(held.name == "k.txt" && held.mime == "text/plain", "The key did not give the name and type.")
                try check(try FileManager.default.contentsOfDirectory(atPath: directory) == ["k.txt"], "A store left a part behind.")
                // A clone would be locked too, so a locked file is copied.
                try check(chflags(source, UInt32(UF_IMMUTABLE)) == 0, "Could not lock the source.")
                defer { chflags(source, 0) }
                let locked = try require(FileEntry.open(source).file, "Could not open the source.")
                try check(files.store("k.txt", locked, 0, locked.size) == nil && files.store("k.txt", held, 0, held.size) == nil,
                          "A stored copy of a locked file could not be replaced.")
                let first = ask(files, .remove, "k.txt"), again = ask(files, .remove, "k.txt")
                try MainLoop.wait { first.status != nil && again.status != nil }
                try check(first.status == 0 && again.status == 0, "Removal must accept a missing file.")
                guard case .failed(.missing) = files.stored("k.txt") else {
                    throw CheckFailure(message: "A removed file is still stored.", file: #filePath, line: #line)
                }
            }
        },
        Case("StoredFilesTests.aCopyKeepsTheQuarantineMark") {
            let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path, copy = source + "-copy"
            defer { unlink(source); unlink(copy) }
            for path in [source, copy] { try Data("text".utf8).write(to: URL(fileURLWithPath: path)) }
            let mark = "0081;00000000;Test;"
            try check(setxattr(source, "com.apple.quarantine", mark, mark.utf8.count, 0, 0) == 0, "Could not mark the source.")
            let entry = try require(FileEntry.open(source).file, "Could not open the source.")
            let out = Darwin.open(copy, O_WRONLY)
            defer { close(out) }
            try check(out >= 0 && entry.copyAttributes(to: out), "Could not copy the attributes.")
            try check(getxattr(copy, "com.apple.quarantine", nil, 0, 0, 0) > 0, "The copy lost its quarantine mark.")
            try withStore { files, directory in
                try check(files.store("k", entry, 0, entry.size) == nil, "Could not store the file.")
                try check(getxattr(directory + "/k", "com.apple.quarantine", nil, 0, 0, 0) > 0, "The stored file lost its quarantine mark.")
            }
        },
        Case("StoredFilesTests.firstStoreRemovesInterruptedParts") {
            try withStore { files, directory in
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try Data("half".utf8).write(to: URL(fileURLWithPath: directory + "/.part-1"))
                let others: Set = [".part-", ".part-01", ".part-+1", ".part-1.txt", ".part-list", ".part-99999999999999999999"]
                for name in others { try Data("a person's".utf8).write(to: URL(fileURLWithPath: directory + "/" + name)) }
                // Another copy of the app that is storing a file.
                let other = Darwin.open(directory, O_RDONLY | O_SHLOCK)
                try check(other >= 0, "Could not lock the folder.")
                let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing fixture.")
                try check(files.store("k", entry, 0, entry.size) == nil, "Could not store a file.")
                try check(Set(try FileManager.default.contentsOfDirectory(atPath: directory)) == others.union(["k", ".part-1"]), "A part still being written went.")
                close(other)
                try check(files.store("k", entry, 0, entry.size) == nil, "Could not store a file again.")
                try check(Set(try FileManager.default.contentsOfDirectory(atPath: directory)) == others.union(["k"]), "An interrupted part stayed, or a file of another went.")
            }
        },
        Case("StoredFilesTests.quittingWaitsForACancelledStore") {
            let inFlight = InFlight()
            try withStore(counting: inFlight) { files, _ in
                let gate = Gate()
                files.disk = TestDisk(hold: gate)
                try ServiceTableTests.recording(.core) { host in
                    let service = try require(host.fileService, "Missing file service.")
                    service.storedFiles = files
                    let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing fixture.")
                    let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                    defer { host.pageHandles.releaseUnsent(box) }
                    var body: [UInt8] = []
                    Wire.putU64(&body, 0)
                    Wire.putU64(&body, entry.size)
                    Wire.putStr(&body, "k")
                    host.apply([0] + ServiceTableTests.effect(3, kind: 61, handles: [RocBoxU64.value(of: box)], body: body)
                               + ServiceTableTests.cancel(3), layout: false)
                    var idle = false
                    let quit = QuitWait(for: inFlight, ask: nil)
                    try check(quit.begin(canStay: true) { idle = $0 }, "A waiting store was not counted.")
                    try check(service.hasSaveWork && host.pending.requests == 1 && !idle, "The page forgot a cancelled store.")
                    gate.open()
                    try MainLoop.wait { idle && host.pending.requests == 0 }
                    try check((try? file("k", in: files))?.size == entry.size, "The cancelled store did not finish.")
                    try check(ServiceTableTests.received.isEmpty && !service.hasSaveWork, "A cancelled store answered.")
                    try check(!quit.begin(canStay: true) { _ in idle = false } && idle, "An idle store held a quit.")
                }
            }
        },
        Case("StoredFilesTests.quittingEndsWhileJobsKeepStoring") {
            let inFlight = InFlight()
            try withStore(counting: inFlight) { files, directory in
                let source = try written("new", beside: directory)
                let going = Atomic(true), asked = Atomic(0), refused = Atomic(0), stopped = DispatchGroup()
                defer { going.store(false, ordering: .relaxed); stopped.wait() }
                // Each asks again before its last store has ended, so the count
                // never reaches zero until the store refuses them.
                for key in ["a", "b"] {
                    DispatchQueue.global().async(group: stopped) {
                        let place = DispatchSemaphore(value: 2)
                        while going.load(ordering: .relaxed) {
                            place.wait()
                            asked.add(1, ordering: .relaxed)
                            files.submit(.store(source, 0, source.size), key, by: .job(saves: false)) { answer, _ in
                                if answer.status == 3 { refused.add(1, ordering: .relaxed) }
                                place.signal()
                            }
                        }
                    }
                }
                try MainLoop.wait { asked.load(ordering: .relaxed) > 4 }
                var idle = false
                // It has waited for the jobs' stores once.
                let quit = QuitWait(for: inFlight, ask: nil)
                try check(quit.begin(canStay: true) { idle = $0 }, "Nothing was running.")
                try MainLoop.wait { idle }
                idle = false
                files.close()
                try check(quit.finish { idle = true } || refused.load(ordering: .relaxed) > 0, "Nothing was running.")
                try MainLoop.wait { idle && refused.load(ordering: .relaxed) > 0 }
                try check(text(file("a", in: files)) == "new" && text(file("b", in: files)) == "new", "An accepted store did not finish.")
            }
        },
        Case("StoredFilesTests.aStuckSourceHoldsNothingElseUp") {
            try withStore { files, directory in
                let gate = Gate(), disk = TestDisk(hold: gate, writes: 1)
                files.disk = disk
                let old = try written("old!", beside: directory), new = try written("new", beside: directory)
                let first = ask(files, .store(old, 1, 3), "k")
                try MainLoop.wait { disk.steps.contains("write 3") }
                let read = ask(files, .read, "k"), other = ask(files, .store(new, 0, 3), "other")
                try MainLoop.wait { other.status == 0 }
                try check(first.status == nil && read.status == nil, "A read did not wait for the older store.")
                let second = ask(files, .store(new, 0, 3), "k")
                try MainLoop.wait { second.status != nil && first.status != nil && read.status != nil }
                try check(first.status == 0 && second.status == 0 && read.status == 0, "The newer store did not answer for the older one.")
                gate.open()
                try MainLoop.wait { (try? FileManager.default.contentsOfDirectory(atPath: directory).count) == 2 }
                try check(text(file("k", in: files)) == "new", "An older copy came back.")
            }
        },
        Case("StoredFilesTests.anOlderStoreFinishesWhenTheNewerFails") {
            try withStore { files, directory in
                let gate = Gate(), disk = TestDisk(hold: gate, writes: 1)
                files.disk = disk
                let old = try written("old!", beside: directory)
                let first = ask(files, .store(old, 1, 3), "k")
                try MainLoop.wait { disk.steps.contains("write 3") }
                disk.fail("rename", ENOSPC)
                let second = ask(files, .store(old, 0, 4), "k")
                try MainLoop.wait { second.status != nil }
                try check(second.status == 5 && first.status == nil, "The failure was not the newer store's alone.")
                gate.open()
                try MainLoop.wait { first.status != nil }
                try check(first.status == 0 && text(file("k", in: files)) == "ld!", "The older store was lost.")
            }
        },
        Case("StoredFilesTests.eachStepIsFlushedInOrder") {
            try withStore(below: "/new/Files") { files, directory in
                let disk = TestDisk(), top = String(directory.dropLast("/new/Files".count))
                files.disk = disk
                let source = try written("new", beside: top)
                try check(files.store("k", source, 1, 2) == nil, "Could not store a file.")
                let part = try require(disk.steps.compactMap { $0.hasPrefix("rename ") ? String($0.split(separator: " ")[1]) : nil }.first, "Nothing was renamed.")
                try check(disk.steps == ["make \(directory)", "make \(top)/new", "make \(top)", "flush \(parent(of: top))", "make \(top)/new",
                                         "flush \(top)", "make \(directory)", "flush \(top)/new", "write 2", "flush \(part)", "rename \(part) k", "flush ."],
                          "The steps were \(disk.steps).")
                disk.forget()
                let removal = ask(files, .remove, "k")
                try MainLoop.wait { removal.status == 0 }
                try check(disk.steps == ["remove k", "flush ."], "A removal took \(disk.steps).")
            }
        },
        Case("StoredFilesTests.eachFailedStepLeavesAWholeFile") {
            try withStore { files, directory in
                let bytes = FileService.chunk * 2
                let source = try written(String(repeating: "n", count: bytes + 1), beside: directory), old = try written("old", beside: directory)
                try check(files.store("k", old, 0, 3) == nil, "Could not store a file.")
                // The disk fills up in the middle, and then each later step fails.
                let failures: [(step: String, after: Int, error: Int32, status: UInt8)] = [("write", 1, ENOSPC, 5), ("flush", 0, EIO, 3), ("rename", 0, EIO, 3)]
                for (step, after, error, status) in failures {
                    let disk = TestDisk()
                    disk.fail(step, error, after: after)
                    files.disk = disk
                    try check(files.store("k", source, 1, UInt64(bytes))?.status == status, "A failed \(step) had the wrong answer.")
                    try check(text(file("k", in: files)) == "old", "A failed \(step) changed the old file.")
                    try check(try FileManager.default.contentsOfDirectory(atPath: directory) == ["k"], "A failed \(step) left its copy.")
                }
                // The new file is in place, and the answer says that it may not last.
                let disk = TestDisk()
                disk.fail("flush", EIO, after: 1)
                files.disk = disk
                try check(files.store("k", source, 1, UInt64(bytes))?.status == 3, "A folder that was not flushed answered Ok.")
                try check(try file("k", in: files).size == UInt64(bytes), "The new file is not whole.")
            }
        },
        Case("StoredFilesTests.onlyAMissingFlushFallsBack") {
            let errors = [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL, EIO, ENOSPC, EBADF, EDQUOT]
            try check(errors.map { roc_flush_unsupported($0) } == [1, 1, 1, 1, 0, 0, 0, 0], "A failed flush would count as a volume without one.")
        },
    ]

    /// Holds a disk's writes until a test opens it.
    private final class Gate: Sendable {
        private let signal = DispatchSemaphore(value: 0)

        func open() { signal.signal() }
        func pass() {
            signal.wait()
            signal.signal()
        }
    }

    /// The real disk, which notes each step, holds writes and fails when asked.
    private final class TestDisk: Disk {
        private struct State {
            var steps: [String] = []
            var failures: [String: (error: Int32, after: Int)] = [:]
            var held: Int
        }

        private let system = SystemDisk()
        private let gate: Gate?
        private let state: Mutex<State>

        /// Hold the first `writes` writes, or every copy when there is no number.
        init(hold gate: Gate? = nil, writes: Int = .max) {
            self.gate = gate
            state = Mutex(State(held: gate == nil ? 0 : writes))
        }

        var steps: [String] { state.withLock { $0.steps } }
        func forget() { state.withLock { $0.steps = [] } }
        /// Fail the step once, after so many that work.
        func fail(_ step: String, _ error: Int32, after: Int = 0) { state.withLock { $0.failures[step] = (error, after) } }

        private func note(_ step: String, _ detail: String) throws(FileWriter.Failure) {
            let error: Int32? = state.withLock { state in
                state.steps.append("\(step) \(detail)")
                guard let failure = state.failures[step] else { return nil }
                state.failures[step] = failure.after == 0 ? nil : (failure.error, failure.after - 1)
                return failure.after == 0 ? failure.error : nil
            }
            if let error { throw .system(error) }
        }

        private func hold() {
            let held = state.withLock { state in
                guard state.held > 0 else { return false }
                state.held -= 1
                return true
            }
            if held { gate?.pass() }
        }

        func write(_ bytes: UnsafeRawBufferPointer, to file: Int32) throws(FileWriter.Failure) {
            try note("write", "\(bytes.count)")
            hold()
            try system.write(bytes, to: file)
        }

        func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) {
            try note("flush", name)
            // A clone writes nothing, so its flush is what a test can hold.
            if name.hasPrefix(".part-"), !steps.contains(where: { $0.hasPrefix("write") }) { hold() }
            try system.flush(descriptor, name)
        }

        func rename(_ part: String, in parts: Int32, to name: String, in folder: Int32) throws(FileWriter.Failure) {
            try note("rename", "\(part) \(name)")
            try system.rename(part, in: parts, to: name, in: folder)
        }

        func remove(_ name: String, in folder: Int32) throws(FileWriter.Failure) {
            try note("remove", name)
            try system.remove(name, in: folder)
        }

        func makeFolder(_ path: String) throws(FileWriter.Failure) {
            try note("make", path)
            try system.makeFolder(path)
        }
    }

    /// The status of an operation, once it has ended.
    private final class Outcome: Sendable {
        private let given = Mutex<UInt8?>(nil)
        var status: UInt8? { given.withLock { $0 } }
        func give(_ answer: StoredFiles.Answer) { given.withLock { $0 = answer.status } }
    }

    private static func ask(_ files: StoredFiles, _ request: StoredFiles.Request, _ key: String) -> Outcome {
        let outcome = Outcome()
        files.submit(request, key) { answer, _ in outcome.give(answer) }
        return outcome
    }

    /// A file whose name is gone already, so nothing has to remove it.
    private static func written(_ text: String, beside directory: String) throws -> FileEntry {
        let path = directory + "-\(UUID().uuidString)"
        defer { unlink(path) }
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return try require(FileEntry.open(path).file, "Could not open the source.")
    }

    private static func parent(of path: String) -> String { String(path[..<path.lastIndex(of: "/")!]) }

    private static func withStore(below path: String = "", counting inFlight: InFlight = InFlight(),
                                  _ body: (StoredFiles, String) throws -> Void) throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path, directory = top + path
        defer { _ = try? FileManager.default.removeItem(atPath: top) }
        let files = StoredFiles(at: (directory, true), counting: inFlight)
        defer { files.removeTemporary() }
        try body(files, directory)
    }

    private static func file(_ key: String, in files: StoredFiles) throws -> FileEntry {
        guard case .file(let entry) = files.stored(key) else {
            throw CheckFailure(message: "Nothing is stored under \(key).", file: #filePath, line: #line)
        }
        return entry
    }

    private static func text(_ entry: FileEntry) -> String? {
        entry.contents.flatMap { String(bytes: $0, encoding: .utf8) }
    }
}
