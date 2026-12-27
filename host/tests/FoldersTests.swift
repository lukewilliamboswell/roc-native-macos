import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// Folders on the disk that hold what a test puts there.
@MainActor
enum FoldersTests {
    /// What a piece of a listing says, read as Roc reads it.
    private struct Piece {
        var names: [String] = []
        /// By name, 0 a file, 1 a folder, 2 a link and 3 anything else.
        var kinds: [String: UInt8] = [:]
        var sizes: [String: UInt64] = [:]
        let unreadable: UInt32, hidden: UInt32

        init(_ bytes: [UInt8]) {
            var r = Reader(bytes)
            (unreadable, hidden) = (r.u32(), r.u32())
            for _ in 0..<r.u32() {
                let name = r.str(), kind = r.u8()
                _ = r.u8()
                names.append(name)
                kinds[name] = kind
                if kind == 0 { sizes[name] = r.u64() }
            }
        }
    }

    /// An open folder of the test's own, and its path.
    private static func newFolder() throws -> (FolderEntry, String) {
        var name = Array((NSTemporaryDirectory() + "folders.XXXXXX").utf8CString)
        let path = String(cString: try require(mkdtemp(&name), "There is no folder to test in."))
        return (try FolderEntry(GivenFile(withoutAccessTo: path)), path)
    }

    private static func write(_ text: String, to path: String) throws {
        try check(FileManager.default.createFile(atPath: path, contents: Data(text.utf8)), "\(path) could not be written.")
    }

    /// Every piece from the next one on.
    private static func rest(of listing: FolderListing, from number: UInt64 = 0) throws -> [Piece] {
        var pieces: [Piece] = [], next = number
        while let bytes = try listing.piece(next, for: FileJob()) {
            pieces.append(Piece(bytes))
            next += 1
        }
        return pieces
    }

    /// A listing's buffer with one file, as a volume could fill it.
    private static func entry(nameBytes: UInt32, size: Int64) -> [UInt8] {
        var bytes: [UInt8] = []
        func put(_ value: some BitwiseCopyable) { withUnsafeBytes(of: value) { bytes += $0 } }
        put(UInt32(52))
        put(attribute_set_t(commonattr: UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE), volattr: 0, dirattr: 0, fileattr: UInt32(ATTR_FILE_DATALENGTH), forkattr: 0))
        // The name comes after the type and the size.
        put(Int32(20)); put(nameBytes)
        put(UInt32(VREG.rawValue)); put(size)
        bytes += [97, 0, 0, 0, 0, 0, 0, 0]
        return bytes
    }

    private static func problem(_ body: () throws(FolderProblem) -> Void) -> FolderProblem? {
        do throws(FolderProblem) { try body() } catch { return error }
        return nil
    }

    static let cases: [Case] = [
        Case("FoldersTests.namesWhatIsInside") {
            let (folder, path) = try newFolder()
            let long = String(repeating: "é", count: 120)
            try write("four", to: path + "/a.txt")
            try write("", to: path + "/" + long)
            try check(mkdir(path + "/sub", 0o700) == 0 && symlink("a.txt", path + "/link") == 0 && mkfifo(path + "/pipe", 0o600) == 0, "The entries could not be made.")
            try write("", to: path + "/.dot")
            try write("", to: path + "/flagged")
            try check(chflags(path + "/flagged", UInt32(UF_HIDDEN)) == 0, "The file could not be hidden.")
            let pieces = try rest(of: folder.listing(withHidden: false))
            let shown = try require(pieces.first, "The folder listed as empty.")
            try check(pieces.count == 1 && shown.kinds == ["a.txt": 0, long: 0, "sub": 1, "link": 2, "pipe": 3], "It lists \(shown.kinds).")
            try check(shown.sizes == ["a.txt": 4, long: 0] && shown.hidden == 2 && shown.unreadable == 0, "It gives \(shown.sizes) and \(shown.hidden) hidden.")
            let all = try rest(of: folder.listing(withHidden: true)).flatMap(\.names)
            try check(Set(all) == Set(shown.names + [".dot", "flagged"]) && all.count == 7, "With hidden ones it lists \(all).")
            try check(problem { () throws(FolderProblem) in _ = try folder.file(at: "pipe", for: FileJob()) } == .notAFile, "A pipe opened as a file.")
        },

        // Each has a position of its own, and gives a piece once.
        Case("FoldersTests.listsTwiceAtOnce") {
            let (folder, path) = try newFolder(), names = Set((0..<700).map { "file \($0)" })
            for name in names { try write("", to: path + "/" + name) }
            let first = try folder.listing(withHidden: false), second = try folder.listing(withHidden: false)
            let total = RequestCounts()
            let one = Piece(try require(first.piece(0, for: FileJob(counting: RequestWork(total: total))), "The listing has no first piece."))
            try check((1...256).contains(one.names.count) && total.read().entryScan == Int64(one.names.count), "The first piece read \(one.names.count) entries.")
            let other = try rest(of: second).flatMap(\.names), more = try rest(of: first, from: 1).flatMap(\.names)
            try check(Set(other) == names && other.count == 700, "The second listing has \(other.count) entries.")
            try check(Set(one.names + more) == names && one.names.count + more.count == 700, "The first listing has \(one.names.count + more.count) entries.")
            try check(problem { () throws(FolderProblem) in _ = try first.piece(1, for: FileJob()) } == .alreadyRead, "A piece came again.")
        },

        Case("FoldersTests.givesWhatStaysOnce") {
            let (folder, path) = try newFolder()
            for number in 0..<1_000 { try write("", to: path + "/\(number)") }
            let listing = try folder.listing(withHidden: false)
            var seen: [String] = [], next: UInt64 = 0
            while let bytes = try listing.piece(next, for: FileJob()) {
                seen += Piece(bytes).names
                // All of the multiples of three go, some before they are listed.
                for number in stride(from: Int(next) * 200, to: min(1_000, Int(next + 1) * 200), by: 1) where number % 3 == 0 { unlink(path + "/\(number)") }
                next += 1
            }
            let kept = seen.filter { Int($0)! % 3 != 0 }
            try check(kept.count == 666 && Set(kept).count == 666, "Of 666 files that stay, \(kept.count) came, \(Set(kept).count) of them different.")
        },

        Case("FoldersTests.followsTheFolderAndMissesOneThatWent") {
            let (folder, path) = try newFolder()
            try write("", to: path + "/a")
            let moved = path + " moved"
            try check(rename(path, moved) == 0, "The folder could not be moved.")
            try check(try rest(of: folder.listing(withHidden: false)).flatMap(\.names) == ["a"], "A folder that was moved lists something else.")
            try check(unlink(moved + "/a") == 0 && (try rest(of: folder.listing(withHidden: false))).isEmpty, "An empty folder isn't empty.")
            try check(rmdir(moved) == 0, "The folder could not be deleted.")
            try check(problem { () throws(FolderProblem) in _ = try folder.listing(withHidden: false).piece(0, for: FileJob()) } == .notFound, "A folder that was deleted lists as empty.")
            try check(mkdir(moved, 0o700) == 0, "Another folder of its name could not be made.")
            try check(problem { () throws(FolderProblem) in _ = try folder.listing(withHidden: false).piece(0, for: FileJob()) } == .notFound, "Another folder of its name counts as this one.")
        },

        Case("FoldersTests.findsAFileThatAnotherAppSaved") {
            let (folder, path) = try newFolder()
            let root = URL(fileURLWithPath: path)
            try write("", to: path + "/a.txt")
            let file = try folder.file(at: "a.txt", for: FileJob())
            // As Mac apps save: a new file takes the place, and the old one goes.
            try write("other", to: path + "/draft")
            _ = try FileManager.default.replaceItemAt(root.appendingPathComponent("a.txt"), withItemAt: root.appendingPathComponent("draft"))
            let found = file.presentPath()
            try check(found?.hasSuffix(path + "/a.txt") == true, "The file is at \(found ?? "no path") after another app saved it.")
            try check(try folder.file(at: "a.txt", for: FileJob()).size == 5, "The folder gives the file that was replaced.")
        },
        Case("FoldersTests.staysInside") {
            let (folder, path) = try newFolder()
            try check(mkdir(path + "/in", 0o700) == 0 && mkdir(path + "/in/sub", 0o700) == 0 && mkdir(path + "/out", 0o700) == 0, "The folders could not be made.")
            try write("inside", to: path + "/in/sub/a")
            try write("outside", to: path + "/out/a")
            let inside = try folder.folder(at: "in", for: FileJob())
            try check(inside.name == "in" && (try inside.file(at: "sub/a", for: FileJob())).size == 6, "The file inside didn't open.")
            // The folder is listed, and somebody swaps it for a link before the app opens it.
            try check(try rest(of: inside.listing(withHidden: false)).first?.kinds == ["sub": 1], "The folder lists something else.")
            try check(rename(path + "/in/sub", path + "/in/old") == 0 && symlink("../out", path + "/in/sub") == 0, "The folder could not be swapped.")
            for path in ["sub", "sub/a"] {
                try check(problem { () throws(FolderProblem) in _ = try inside.file(at: path, for: FileJob()) } == .isLink, "The file at \(path) was not refused.")
                try check(problem { () throws(FolderProblem) in _ = try inside.folder(at: path, for: FileJob()) } == .isLink, "The folder at \(path) was not refused.")
            }
            let tooLong = String(repeating: "a/", count: 2_048) + "a"
            for bad in ["", "/", "/in", "in/", "a//b", ".", "..", "in/..", "./a", "a\0b", tooLong, String(repeating: "a", count: 300)] {
                try check(problem { () throws(FolderProblem) in _ = try folder.file(at: bad, for: FileJob()) } == .invalidPath, "\(bad.prefix(20)) was not refused.")
            }
            // To Swift a slash and the mark after it are one character. To the disk they are two.
            for mark in ["\u{301}", "\u{200D}", "\u{FE0F}"] {
                let name = mark + "x"
                try write("outside", to: path + "/" + name)
                try write("inside", to: path + "/in/old/" + name)
                for bad in ["../" + name, "old/../../" + name, "/" + name, "./" + name] {
                    try check(problem { () throws(FolderProblem) in _ = try inside.file(at: bad, for: FileJob()) } == .invalidPath, "A path led outside: \(Array(bad.utf8)).")
                    try check(problem { () throws(FolderProblem) in _ = try inside.folder(at: bad, for: FileJob()) } == .invalidPath, "A path led outside: \(Array(bad.utf8)).")
                }
                let work = RequestCounts()
                let found = try inside.file(at: "old/" + name, for: FileJob(counting: RequestWork(total: work)))
                try check(found.size == 6 && found.name == name && work.read().fileOpen == 2, "The file inside didn't open in two steps.")
            }
            // Other names are the disk's to judge.
            try write("", to: path + "/..a\\b")
            try check((try folder.file(at: "..a\\b", for: FileJob())).name == "..a\\b", "A name with a backslash didn't open.")
            try check(problem { () throws(FolderProblem) in _ = try folder.file(at: "none/a", for: FileJob()) } == .notFound, "A missing folder has another problem.")
        },

        // What a volume says is not to be trusted.
        Case("FoldersTests.countsWhatMakesNoSense") {
            for (nameBytes, size, readable) in [(2, 7, true), (0, 7, false), (2, -1, false), (9_999, 7, false)] as [(UInt32, Int64, Bool)] {
                let piece = Piece(entry(nameBytes: nameBytes, size: size).withUnsafeBytes { FolderListing.encode(1, from: $0, withHidden: true) })
                try check(piece.names == (readable ? ["a"] : []) && piece.unreadable == (readable ? 0 : 1), "A name of \(nameBytes) bytes and a size of \(size) give \(piece.names).")
            }
        },

        Case("FoldersTests.saysWhatIsNotPermitted") {
            let (folder, path) = try newFolder()
            try check(mkdir(path + "/shut", 0o700) == 0 && mkdir(path + "/shut/in", 0o700) == 0, "The folders could not be made.")
            for mode in [0, 0o111] as [mode_t] {
                try check(chmod(path + "/shut", mode) == 0, "The folder could not be shut.")
                for inside in ["shut", "shut/in"] {
                    try check(problem { () throws(FolderProblem) in _ = try folder.folder(at: inside, for: FileJob()) } == .notPermitted, "\(inside) was not refused.")
                }
            }
            chmod(path + "/shut", 0o700)
        },

        // A call that a disk doesn't answer keeps the descriptor, and nothing else waits for it.
        Case("FoldersTests.closesAfterItsLastCall", process: .own) {
            let returns = DispatchSemaphore(value: 0), began = DispatchSemaphore(value: 0)
            var (folder, _): (FolderEntry?, String) = try newFolder()
            var listing: FolderListing? = try folder!.listing(withHidden: false)
            try check(FolderEntry.openCount == 2, "\(FolderEntry.openCount) folders are open.")
            let job = FileJob()
            FolderEntry.jobs.add(job) { [listing] _ in
                began.signal()
                returns.wait()
                withExtendedLifetime(listing) {}
            }
            began.wait()
            let reading = FileJob()
            _ = try listing!.piece(0, for: reading)
            listing!.close()
            try check(!reading.next(), "The listing closed and its read goes on.")
            (listing, folder) = (nil, nil)
            let other = DispatchSemaphore(value: 0)
            FolderEntry.jobs.add { _ in other.signal() }
            try check(other.wait(timeout: .now() + 10) == .success, "Another folder's work waits for the call.")
            try check(FolderEntry.openCount == 1, "\(FolderEntry.openCount) folders are open during the call.")
            returns.signal()
            while FolderEntry.jobs.load.running > 0 || FolderEntry.openCount > 0 { usleep(100) }
        },
    ]
}

private extension FolderEntry {
    func file(at path: String, for job: FileJob) throws(FolderProblem) -> FileEntry { try file(at: FolderPath(Array(path.utf8)), for: job) }
    func folder(at path: String, for job: FileJob) throws(FolderProblem) -> FolderEntry { try folder(at: FolderPath(Array(path.utf8)), for: job) }
}
