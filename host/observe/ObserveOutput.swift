import Foundation
import RocABI

/// The launching thread reserves a new file before the spec driver can
/// change directory. Only the writer opens it as a SQLite database.
struct ObserveOutput: Sendable {
    struct Failure: Error {
        let message: String
    }

    let path: String
    private let device: dev_t
    private let inode: ino_t

    static func reserve(_ destination: String?) throws -> Self {
        let process = ProcessInfo.processInfo
        let utc = Int64(Date().timeIntervalSince1970 * 1000)
        let name = "\(utc)-\(process.processIdentifier).db"
        let path: String
        if let destination {
            guard !destination.isEmpty, !destination.utf8.contains(0) else {
                throw Failure(message: "The observatory needs a nonempty path without zero bytes.")
            }
            var target = systemPath(destination.hasPrefix("/") ? destination : FileManager.default.currentDirectoryPath + "/" + destination)
            let requiresDirectory = target.hasSuffix("/")
            while target.count > 1 && target.hasSuffix("/") { target = String(target.dropLast()) }
            if isDirectory(target) {
                path = target + "/" + name
            } else {
                guard !requiresDirectory else { throw creationFailure(target) }
                path = target
            }
        } else {
            guard let support = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true).first else {
                throw Failure(message: "Could not locate Application Support for the observatory.")
            }
            let id = Bundle.main.bundleIdentifier ?? process.processName
            guard !id.isEmpty, id != ".", id != "..", !id.utf8.contains(47) else {
                throw Failure(message: "The app name cannot be used for the observatory directory.")
            }
            let app = systemPath(support) + "/" + id
            let directory = app + "/observatory"
            for part in [support, app, directory] {
                if mkdir(part, 0o700) != 0 && !isDirectory(part) {
                    throw Failure(message: "Could not create the observatory directory at \(part).")
                }
            }
            path = directory + "/" + name
        }
        let fd = roc_observe_create(path)
        guard fd >= 0 else { throw creationFailure(path) }
        var info = stat()
        let inspected = fstat(fd, &info)
        let closed = close(fd)
        guard inspected == 0, closed == 0 else { throw creationFailure(path) }
        return Self(path: path, device: info.st_dev, inode: info.st_ino)
    }

    // The system temporary directories are exposed under /var and /tmp
    // even by Foundation. Select their physical names before both exclusive
    // creation and SQLITE_OPEN_NOFOLLOW, without resolving any user link.
    private static func systemPath(_ path: String) -> String {
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") || path == "/var" || path == "/tmp" {
            return "/private" + path
        }
        return path
    }

    private static func creationFailure(_ path: String) -> Failure {
        Failure(message: "Could not create a new observatory capture at \(path) in an existing directory.")
    }

    private static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & 0o170000 == 0o040000
    }

    func stillReserved() -> Bool {
        var info = stat()
        return fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
            info.st_dev == device && info.st_ino == inode && info.st_mode & 0o170000 == 0o100000
    }

    func discardEmptyFile() {
        var info = stat()
        if fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size == 0,
           info.st_dev == device, info.st_ino == inode { _ = unlink(path) }
    }
}
