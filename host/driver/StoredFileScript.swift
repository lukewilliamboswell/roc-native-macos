// A spec's steps for stored files (cli/Spec.roc, docs/specs.adoc, "Steps").

import Foundation
import HostCore

/// A disk that refuses to put a file at some names, and at no others.
struct ScriptedDisk: Disk {
    var failures: [String: Int32] = [:]
    private let system = SystemDisk()

    init(failures: [String: Int32] = [:]) { self.failures = failures }

    func rename(_ part: String, to name: String, in folder: Int32) throws(FileWriter.Failure) {
        if let error = failures[name] { throw .system(error) }
        try system.rename(part, to: name, in: folder)
    }

    func write(_ bytes: UnsafeRawBufferPointer, to file: Int32) throws(FileWriter.Failure) { try system.write(bytes, to: file) }
    func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) { try system.flush(descriptor, name) }
    func remove(_ name: String, in folder: Int32) throws(FileWriter.Failure) { try system.remove(name, in: folder) }
    func makeFolder(_ path: String) throws(FileWriter.Failure) { try system.makeFolder(path) }
}

extension FileService {
    /// The setup form `stored-file`, the step `fail-store`, and the two
    /// expectations, which report what is stored for the tool to judge.
    package func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        let f = line.fields, files = storedFiles
        switch line.verb {
        case "stored-file" where line.k == 0:
            guard f.count == 2 else { fatal("spec input: stored-file needs a key and a fixture") }
            guard let entry = FileEntry.open(f[1]).file else { fatal("spec input: could not read \(SpecSteps.quote(f[1]))") }
            if let failure = files.store(f[0], entry, 0, entry.size) {
                fatal("spec input: could not store \(SpecSteps.quote(f[0])) (status \(failure.status))")
            }
        case "fail-store":
            guard f.count == 2 else { return .failed("fail-store needs a key and a result", nil) }
            guard let name = try? StoredFiles.fileName(f[0]) else { return .failed("fail-store was given a key that is too long", nil) }
            var disk = files.disk as? ScriptedDisk ?? ScriptedDisk()
            switch f[1] {
            case "disk-full": disk.failures[name] = ENOSPC
            case "unavailable": disk.failures[name] = EIO
            case "none": disk.failures[name] = nil
            default: return .failed("fail-store does not know \(f[1])", nil)
            }
            files.disk = disk
        case "observe-stored":
            guard f.count == 1 || f.count == 2 else { return .failed("observe-stored needs a key", nil) }
            guard let found = Self.compare(f[0], in: files, with: f.count == 2 ? f[1] : nil) else {
                return .failed("could not read \(SpecSteps.quote(f[1]))", nil)
            }
            host.emit("@\(line.k) obs")
            host.emit("|\(found)")
        default: return nil
        }
        return .next
    }

    /// `same`, `different` or `missing`: the stored file against a fixture,
    /// if the step names one. Nil when the fixture cannot be read.
    private static func compare(_ key: String, in files: StoredFiles, with fixture: String?) -> String? {
        let wanted = fixture.flatMap { FileEntry.open($0).file }
        if fixture != nil, wanted == nil { return nil }
        switch files.stored(key) {
        case .failed(let failure): return failure == .missing ? "missing" : "unreadable"
        case .done: return "unreadable"
        case .file(let entry):
            guard let wanted, wanted.size == entry.size else { return "different" }
            guard case .bytes(let kept)? = FileService.sha256(entry, 0, entry.size, FileJob()),
                  case .bytes(let given)? = FileService.sha256(wanted, 0, wanted.size, FileJob()) else { return "unreadable" }
            return kept == given ? "same" : "different"
        }
    }
}
