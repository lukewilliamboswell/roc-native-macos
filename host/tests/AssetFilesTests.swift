import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost

/// `Files.asset` and `Files.asset!`: files of `assets/`, opened off the main thread.
@MainActor
enum AssetFilesTests {
    /// `assets/` with `data/note.txt`, a link to it, and a link to a file outside.
    private static func inApp(_ body: (URL, Assets.Folder) throws -> Void) throws {
        let files = FileManager.default
        let app = files.temporaryDirectory.appendingPathComponent(UUID().uuidString), assets = app.appendingPathComponent("assets")
        try files.createDirectory(at: assets.appendingPathComponent("data"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: app) }
        let note = assets.appendingPathComponent("data/note.txt"), outside = app.appendingPathComponent("outside.txt")
        try Data("shipped".utf8).write(to: note)
        try Data("outside".utf8).write(to: outside)
        try files.createSymbolicLink(at: assets.appendingPathComponent("link.csv"), withDestinationURL: note)
        try files.createSymbolicLink(at: assets.appendingPathComponent("out.txt"), withDestinationURL: outside)
        try body(app, try require(Assets.Folder(assets.path), "The assets have no folder."))
    }

    private static func open(_ name: String, in folder: Assets.Folder) throws -> StoredFiles.Answer {
        try require(Assets.open(name, in: folder, for: FileJob()), "\(name) stops the app.")
    }

    private static func stops(_ test: String, _ name: String, because message: String) -> Case {
        Case("AssetFilesTests.\(test)", fatalMessage: message) {
            try inApp { _, folder in
                try check(Assets.open(name, in: folder, for: FileJob()) == nil, "\(name) has an answer.")
                try MainLoop.wait { false }
            }
        }
    }

    static let cases: [Case] = [
        Case("AssetFilesTests.aFileHasTheNameThatWasAskedFor") {
            try inApp { _, folder in
                for (asked, name, mime) in [("data/note.txt", "note.txt", "text/plain"), ("link.csv", "link.csv", "text/csv")] {
                    guard case .file(let file) = try open(asked, in: folder) else { throw CheckFailure(message: "\(asked) did not open.", file: #filePath, line: #line) }
                    try check(file.name == name && file.mime == mime && file.contents == Array("shipped".utf8), "\(asked) opened as \(file.name), \(file.mime).")
                    try check(file.isAppsOwn, "Another app may get \(asked).")
                }
            }
        },
        stops("aLinkThatLeadsOutStopsTheApp", "out.txt", because: "asset \"out.txt\" is not in the app's assets"),
        stops("aNameOfNoFileStopsTheApp", "data/other.txt", because: "asset \"data/other.txt\" is not in the app's assets"),
        stops("aNameThatLeavesTheFolderStopsTheApp", "../outside.txt", because: "is not a name inside the app's assets/"),
        Case("AssetFilesTests.anUnreadableFileIsUnavailable") {
            try inApp { app, folder in
                try check(chmod(app.appendingPathComponent("assets/data/note.txt").path, 0) == 0, "The file stays readable.")
                try check(try open("data/note.txt", in: folder).status == StoredFiles.Failure.unavailable.status, "A file that can't be read has another answer.")
            }
        },
        // The person moves the app or deletes it, or an update takes its place.
        Case("AssetFilesTests.theAppGoesOnWhenItsFolderHasGone") {
            try inApp { app, folder in
                let assets = app.appendingPathComponent("assets"), moved = app.appendingPathComponent("moved")
                try FileManager.default.moveItem(at: assets, to: moved)
                try check(try open("data/note.txt", in: folder).status == StoredFiles.Failure.unavailable.status, "A folder that has gone has another answer.")
                try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
                try check(try open("data/note.txt", in: folder).status == StoredFiles.Failure.unavailable.status, "Another version's folder has another answer.")
            }
        },
        Case("AssetFilesTests.aJobWaitsForItsAnswer") {
            try inApp { _, folder in
                let table = HandleTable(), waits = WaitBoard()
                let files = JobFiles(table, waits)
                files.begin(maxOutput: 0)
                defer { table.discard() }
                files.askAsset("data/note.txt", in: folder)
                try check(waits.countElsewhere > 0, "The job does not wait.")
                try check(holdThread { FileService.reading.load == (0, 0, 0) }, "The file was not opened.")
                let token = RocBoxU64.value(of: try require(files.mintEmpty(), "The table is full."))
                try check(files.takeAnswer(token) == 0 && waits.countElsewhere == 0 && files.size(token) == 7, "The job has no file.")
            }
        },
    ]
}
