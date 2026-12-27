import Foundation
import RocABI
import Synchronization

/// A folder for what belongs to one run of the app and to no other running copy. It is
/// in Application Support, because macOS can empty the temporary folder of an app that is
/// open for days. The run holds a lock on it. A crash lets go of the lock, and the next
/// start removes the folder. It finds it by a name that only this type gives, and never
/// goes through a link, so nothing else that is there can be lost.
package final class RunFolder: Sendable {
    package struct Failure: Error {
        package let path: String
        package let code: Int32
        package init(_ path: String, _ code: Int32 = __error().pointee) { (self.path, self.code) = (path, code) }

        /// What the author of an app reads.
        package var message: String {
            switch code {
            case ELOOP: "\(path) is a link, and the app keeps its files only in a folder"
            case ENOTDIR: "\(path) is not a folder, and the app keeps its files only in one"
            default: "\(path) could not be made or written to (system error \(code))"
            }
        }
    }

    /// Holds the folders of the runs, and nothing else that is ours.
    private static let runs = "runs"
    private static let prefix = ".run-"

    private static func newName() -> String {
        var random: UInt64 = 0
        arc4random_buf(&random, 8)
        return "\(prefix)\(random)"
    }

    /// Whether `newName` can have made this name.
    private static func isOurs(_ name: String) -> Bool {
        UInt64(name.dropFirst(prefix.count)).map { name == "\(prefix)\($0)" } ?? false
    }

    /// The app's folder. A run that keeps nothing, such as a spec, has one in its temporary
    /// folder.
    private static let place: (app: String, isTemporary: Bool) = Settings.current.storage.folder.map { ($0, false) }
        ?? (TemporaryPath.folderOfRun("run"), true)
    package static let current = RunFolder(in: place.app)

    private struct Made {
        let name: String
        let path: String
        /// The open folder, with a lock.
        let folder: Int32
    }

    private let app: String
    private let made = Mutex<Made?>(nil)

    package init(in app: String) { self.app = app }

    deinit { if let made = made.withLock({ $0 }) { Darwin.close(made.folder) } }

    /// The folder, which the first call makes. Blocks, so it runs off the main thread.
    package func path() throws(Failure) -> String {
        try made.withLock { made throws(Failure) in
            if let made { return made.path }
            let new = try make()
            made = new
            return new.path
        }
    }

    private func make() throws(Failure) -> Made {
        // When this fails, opening the folder says why.
        try? FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        let runs = try Self.openRuns(in: app, making: true)
        defer { Darwin.close(runs) }
        while true {
            let name = Self.newName()
            guard mkdirat(runs, name, 0o700) == 0 else {
                let failure = Failure("\(app)/\(Self.runs)/\(name)")
                if failure.code == EEXIST { continue }
                throw failure
            }
            // Until the lock is there, another start takes the folder for one that is left.
            let folder = roc_directory_open_in(runs, name)
            guard folder >= 0 else {
                let failure = Failure("\(app)/\(Self.runs)/\(name)")
                if failure.code == ENOENT { continue }
                unlinkat(runs, name, AT_REMOVEDIR)
                throw failure
            }
            if Self.isFolder(folder, name, in: runs) { return Made(name: name, path: "\(app)/\(Self.runs)/\(name)", folder: folder) }
            Darwin.close(folder)
        }
    }

    /// A person can keep the app's folder on another volume, so the way to it can go
    /// through links. `runs` itself can't be one.
    private static func openRuns(in app: String, making: Bool = false) throws(Failure) -> Int32 {
        let holder = roc_folder_open(app)
        guard holder >= 0 else { throw Failure(app) }
        defer { Darwin.close(holder) }
        if making, mkdirat(holder, runs, 0o700) != 0, __error().pointee != EEXIST { throw Failure("\(app)/\(runs)") }
        let folder = roc_folder_open_in(holder, runs)
        guard folder >= 0 else { throw Failure("\(app)/\(runs)") }
        return folder
    }

    private static func isFolder(_ descriptor: Int32, _ name: String, in runs: Int32) -> Bool {
        var held = stat(), there = stat()
        return fstat(descriptor, &held) == 0 && fstatat(runs, name, &there, AT_SYMLINK_NOFOLLOW) == 0
            && held.st_dev == there.st_dev && held.st_ino == there.st_ino
    }

    /// The app has started. Remove what runs left that crashed. Nobody waits for it.
    package static func removeLeft() {
        guard !place.isTemporary else { return }
        let thread = Thread { removeLeft(in: place.app) }
        thread.name = "roc-native-macos.runs"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// On a volume without locks no folder can be had alone, so there they stay.
    package static func removeLeft(in app: String) {
        guard let runs = try? openRuns(in: app) else { return }
        defer { Darwin.close(runs) }
        for name in names(in: runs) where isOurs(name) {
            let alone = roc_directory_open_alone_in(runs, name)
            guard alone >= 0 else { continue }
            defer { Darwin.close(alone) }
            if !isMounted(alone, in: runs) { remove(alone, name, in: runs) }
        }
    }

    private static func remove(_ folder: Int32, _ name: String, in runs: Int32) {
        empty(folder)
        if isFolder(folder, name, in: runs) { unlinkat(runs, name, AT_REMOVEDIR) }
    }

    /// Whether another volume begins at an open folder. What is on it is not ours.
    private static func isMounted(_ folder: Int32, in holder: Int32) -> Bool {
        var inner = stat(), outer = stat()
        return fstat(folder, &inner) != 0 || fstat(holder, &outer) != 0 || inner.st_dev != outer.st_dev
    }

    /// Remove what is in an open folder. Of a link only the link goes.
    private static func empty(_ folder: Int32) {
        for name in names(in: folder) { removeWhole(name, in: folder) }
    }

    private static func removeWhole(_ name: String, in folder: Int32) {
        guard unlinkat(folder, name, 0) != 0 else { return }
        let inner = roc_folder_open_in(folder, name)
        guard inner >= 0 else { return }
        defer { Darwin.close(inner) }
        if isMounted(inner, in: folder) { return }
        empty(inner)
        unlinkat(folder, name, AT_REMOVEDIR)
    }

    /// Remove a file, or a folder and all that is in it, from a folder that is ours. Blocks,
    /// so it runs off the main thread.
    package static func remove(_ name: String, from folder: String) {
        let holder = roc_folder_open(folder)
        guard holder >= 0 else { return }
        defer { Darwin.close(holder) }
        removeWhole(name, in: holder)
    }

    private static func names(in folder: Int32) -> [String] {
        let path = withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(MAXPATHLEN)) { buffer in
            roc_file_path(folder, buffer.baseAddress!) == 0 ? String(cString: buffer.baseAddress!) : nil
        }
        return path.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0) } ?? []
    }

    /// The process is about to end. Nothing waits for a worker that still uses the folder.
    /// One that asks for it after this gets a new one, which the next start removes.
    package func remove() {
        guard let made = made.withLock({ $0.take() }) else { return }
        defer { Darwin.close(made.folder) }
        guard let runs = try? Self.openRuns(in: app) else { return }
        Self.remove(made.folder, made.name, in: runs)
        Darwin.close(runs)
    }
}
