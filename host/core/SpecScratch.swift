import Foundation
import RocABI

/// Copies of fixtures that a spec changes while the app holds them, in a
/// directory of this run. A spec names a copy by the fixture's path.
@MainActor
package final class SpecScratch {
    private var directory: String?
    private var folders = 0
    /// Empty folders that nobody can read, not even to look for what to remove.
    private var closed: [String] = []
    private var copies: [String: (place: String, name: String)] = [:]

    /// The copy that stands for `path`, or `path` itself.
    package func resolve(_ path: String) -> String { copy(of: path) ?? path }

    private func copy(of path: String) -> String? { copies[path].map { $0.place + "/" + $0.name } }

    /// Copy a fixture. Returns what went wrong.
    package func copy(_ path: String) -> String? {
        guard copies[path] == nil else { return "\(SpecSteps.quote(path)) already has a scratch copy" }
        // A copy of a link is a link, and a rewrite would follow it out.
        let source = roc_file_open_read(path)
        guard source >= 0 else { return "could not open \(SpecSteps.quote(path)), which must be a file and not a symbolic link" }
        close(source)
        guard let directory = made() else { return "could not make a scratch directory" }
        // Two fixtures can share a name, so each copy has its own directory.
        let place = directory + "/\(copies.count)"
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard mkdir(place, 0o700) == 0, (try? FileManager.default.copyItem(atPath: path, toPath: place + "/" + name)) != nil else {
            return "could not copy \(SpecSteps.quote(path))"
        }
        copies[path] = (place, name)
        return nil
    }

    /// Where a step saves what the app asks to save.
    package func saves() -> String? {
        guard let directory = made() else { return nil }
        let folder = directory + "/saves"
        return mkdir(folder, 0o700) == 0 || __error().pointee == EEXIST ? folder : nil
    }

    /// A folder that holds each thing in `path` so many times, under names of their own.
    package func folder(like path: String, times: Int) -> String? {
        guard let directory = made(), let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        let folder = directory + "/folder-\(folders)"
        folders += 1
        guard mkdir(folder, 0o700) == 0 else { return nil }
        for name in names {
            for number in 1...times {
                guard (try? FileManager.default.copyItem(atPath: path + "/" + name, toPath: folder + "/\(number) \(name)")) != nil else { return nil }
            }
        }
        return folder
    }

    /// A copy of a folder with what a repository can't keep: `link`, which leads back to
    /// the folder, and `closed`, a folder that can't be read.
    package func oddFolder(like path: String) -> String? {
        guard let directory = made() else { return nil }
        let folder = directory + "/folder-\(folders)"
        folders += 1
        guard (try? FileManager.default.copyItem(atPath: path, toPath: folder)) != nil,
              (try? FileManager.default.createSymbolicLink(atPath: folder + "/link", withDestinationPath: ".")) != nil,
              mkdir(folder + "/closed", 0) == 0 else { return nil }
        closed.append(folder + "/closed")
        return folder
    }

    private func made() -> String? {
        if let directory { return directory }
        let path = TemporaryPath.of("spec")
        // A run that ended in a fatal error had this process id before.
        try? FileManager.default.removeItem(atPath: path)
        guard mkdir(path, 0o700) == 0 else { return nil }
        directory = path
        return path
    }

    /// Give the copy another name, as Finder does.
    package func rename(_ path: String, to name: String) -> String? {
        guard let place = copies[path]?.place, let copy = copy(of: path) else { return Self.missing(path) }
        guard !name.isEmpty, !name.utf8.contains(UInt8(ascii: "/")) else { return "rename-scratch needs a file name without a directory" }
        guard (try? FileManager.default.moveItem(atPath: copy, toPath: place + "/" + name)) != nil else { return "could not rename the copy of \(SpecSteps.quote(path))" }
        copies[path] = (place, name)
        return nil
    }

    /// Replace the copy's bytes in place, as an editor that keeps the file does.
    package func rewrite(_ path: String, _ text: String) -> String? {
        guard let copy = copy(of: path) else { return Self.missing(path) }
        return Self.write(Array(text.utf8), to: copy) ? nil : "could not write the copy of \(SpecSteps.quote(path))"
    }

    /// The run is over.
    package func remove() {
        for path in closed { unlinkat(AT_FDCWD, path, AT_REMOVEDIR) }
        closed = []
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
        directory = nil
        copies = [:]
    }

    private static func write(_ bytes: [UInt8], to path: String) -> Bool {
        guard let stream = fopen(path, "wb") else { return false }
        let count = bytes.withUnsafeBytes { fwrite($0.baseAddress, 1, $0.count, stream) }
        return fclose(stream) == 0 && count == bytes.count
    }

    private static func missing(_ path: String) -> String { "\(SpecSteps.quote(path)) has no scratch copy, so use scratch-file first" }
}
