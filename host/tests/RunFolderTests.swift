import Foundation
import Synchronization
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum RunFolderTests {
    private static func temporary(_ body: (String) throws -> Void) throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: app) }
        try body(app)
    }

    private static func names(in app: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: app + "/runs")) ?? []).sorted() }

    /// A folder with a file in it, which nobody may lose.
    private static func keep(_ folder: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: URL(fileURLWithPath: folder + "/keep.txt"))
    }

    private static func isKept(_ folder: String) -> Bool { FileManager.default.fileExists(atPath: folder + "/keep.txt") }

    /// No run can have a folder there, and it says which place is wrong and why.
    private static func refuses(_ app: String, _ why: String) throws {
        do throws(RunFolder.Failure) { _ = try RunFolder(in: app).path() } catch {
            return try check(error.message == "\(app)/runs \(why)", error.message)
        }
        try check(false, "A run made its folder all the same.")
    }

    static let cases: [Case] = [
        Case("RunFolderTests.eachRunHasItsOwn") {
            try temporary { app in
                let one = RunFolder(in: app), other = RunFolder(in: app)
                let path = try one.path()
                try check(try path == one.path() && path != other.path(), "Two runs share a folder, or one has two.")
                one.remove()
                try check(try names(in: app).count == 1 && FileManager.default.fileExists(atPath: other.path()), "The end of one run removed another's folder, or left its own.")
            }
        },
        // What a crash leaves is a folder without a lock.
        Case("RunFolderTests.aStartRemovesWhatACrashLeft") {
            try temporary { app in
                RunFolder.removeLeft(in: app)
                try check(!FileManager.default.fileExists(atPath: app), "A start made a folder that it didn't need.")
                let running = RunFolder(in: app)
                var crashed: RunFolder? = RunFolder(in: app)
                let left = try require(crashed, "There is no run.").path()
                try keep(left + "/databases")
                // What a link leads to is not in the folder.
                try keep(app + "/other")
                try FileManager.default.createSymbolicLink(atPath: left + "/link", withDestinationPath: app + "/other")
                let kept = try running.path()
                RunFolder.removeLeft(in: app)
                try check(names(in: app).count == 2, "A start removed the folder of a run that goes on.")
                crashed = nil
                RunFolder.removeLeft(in: app)
                try check(names(in: app).map { app + "/runs/" + $0 } == [kept], "A start left what a crash left, or removed more.")
                try check(isKept(app + "/other"), "A start removed what a link leads to.")
            }
        },
        // Anybody can put something there, and no run has a lock on it.
        Case("RunFolderTests.aStartRemovesOnlyFoldersOfRuns") {
            try temporary { app in
                let others = ["My experiments", "2024", ".run-", ".run-007", ".run-+7", ".run-7 copy", ".run-99999999999999999999", ".Run-7"]
                for name in others { try keep(app + "/runs/" + name) }
                try keep(app + "/other")
                try FileManager.default.createSymbolicLink(atPath: app + "/runs/.run-8", withDestinationPath: app + "/other")
                try Data([1]).write(to: URL(fileURLWithPath: app + "/runs/.run-9"))
                RunFolder.removeLeft(in: app)
                try check(names(in: app) == (others + [".run-8", ".run-9"]).sorted(), "A start left only \(names(in: app)).")
                try check((others.map { "runs/" + $0 } + ["other"]).allSatisfy { isKept(app + "/" + $0) }, "A start emptied a folder that is not a run's.")
            }
        },
        Case("RunFolderTests.nothingHappensBehindALink") {
            try temporary { app in
                try keep(app + "/other/.run-7")
                try FileManager.default.createSymbolicLink(atPath: app + "/runs", withDestinationPath: app + "/other")
                RunFolder.removeLeft(in: app)
                try check(isKept(app + "/other/.run-7"), "A start removed what is behind a link.")
                try refuses(app, "is a link, and the app keeps its files only in a folder")
                try check(names(in: app) == [".run-7"], "A run left \(names(in: app)) behind a link.")
            }
        },
        Case("RunFolderTests.aFileInThePlaceOfTheFolderIsNamed") {
            try temporary { app in
                try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
                try Data([1]).write(to: URL(fileURLWithPath: app + "/runs"))
                try refuses(app, "is not a folder, and the app keeps its files only in one")
            }
        },
        // The folder is there for a moment before its lock is.
        Case("RunFolderTests.startsAtOnceKeepTheirFolders") {
            try temporary { app in
                let lost = Mutex(0)
                DispatchQueue.concurrentPerform(iterations: 400) { turn in
                    guard turn % 2 == 0 else { return RunFolder.removeLeft(in: app) }
                    let run = RunFolder(in: app), path = try? run.path()
                    RunFolder.removeLeft(in: app)
                    if path.map(FileManager.default.fileExists) != true { lost.withLock { $0 += 1 } }
                    withExtendedLifetime(run) {}
                }
                try check(lost.withLock { $0 } == 0, "A run lost its folder to another start.")
            }
        },
    ]
}
