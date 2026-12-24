// A spec's steps for stored and saved files (cli/Spec.roc, docs/specs.adoc, "Steps").

import AppKit
import HostCore

/// A disk that refuses to put a file at some names, and at no others.
struct ScriptedDisk: Disk {
    var failures: [String: Int32] = [:]

    func rename(_ part: String, in parts: Int32, to name: String, in folder: Int32) throws(FileWriter.Failure) {
        if let error = failures[name] { throw .system(error) }
        try SystemDisk().rename(part, in: parts, to: name, in: folder)
    }
}

/// Holds each question until a step answers it, as the panel holds it for the user.
@MainActor
final class ScriptedFilePanels: FilePanels {
    final class Panel: FilePanel {
        enum Question {
            case save(String)
            case open(FileChoice)
            case folder
        }

        let question: Question
        private(set) weak var window: NSWindow?
        private var chosen: (@MainActor ([String]?) -> Void)?

        init(_ question: Question, over window: NSWindow, _ chosen: @escaping @MainActor ([String]?) -> Void) {
            self.question = question
            self.window = window
            self.chosen = chosen
        }

        func cancel(_ sender: Any?) { choose(nil) }

        func choose(_ paths: [String]?) {
            // As a sheet that has closed, it answers once.
            guard let chosen else { return }
            self.chosen = nil
            chosen(paths)
        }

        var isOpen: Bool { chosen != nil }
    }

    private var saves: [Panel] = []
    private(set) var opens: [Panel] = []

    var hasOpenPanel: Bool { firstSave != nil || !opens.isEmpty }

    /// The oldest save that is open.
    var firstSave: Panel? {
        saves.removeAll { !$0.isOpen }
        return saves.first
    }

    func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel {
        let panel = Panel(.open(choice), over: window) { [weak self] paths in
            self?.opens.removeAll { !$0.isOpen }
            chosen(paths?.map { GivenFile(withoutAccessTo: $0) })
        }
        opens.append(panel)
        return panel
    }

    func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = Panel(.folder, over: window) { [weak self] paths in
            self?.opens.removeAll { !$0.isOpen }
            chosen(paths?.first.map { GivenFile(withoutAccessTo: $0) })
        }
        opens.append(panel)
        return panel
    }

    func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = Panel(.save(name), over: window) { chosen($0?.first.map { GivenFile(withoutAccessTo: $0) }) }
        saves.append(panel)
        return panel
    }
}

extension FileService {
    /// The steps that answer a save, the setup form `stored-file`, the step
    /// `fail-store`, and the expectations, which report what is on the disk
    /// for the tool to judge. The steps that hold and release answers do so for
    /// digests here.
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
        case "hold-answers":
            if held == nil { held = [] }
            // In an app with workers, their service hears the step too.
            return host.grants.contains(.workers) ? nil : .next
        case "await-work" where f.isEmpty:
            let waiting = held ?? []
            held = nil
            for asked in waiting { asked.setGate(.whole) }
            return nil
        case "save-file-at", "cancel-save-file", "fail-save-file":
            return answerSave(line.verb, f, host)
        case "observe-saved":
            guard f.count == 1, let folder = host.specSteps?.scratch.saves() else { return .failed("observe-saved needs a name", nil) }
            host.emit("@\(line.k) obs")
            guard let entry = FileEntry.open(folder + "/" + f[0]).file else {
                host.emit("|missing")
                break
            }
            guard entry.size <= 65536 else {
                return .failed("the saved file \(SpecSteps.quote(f[0])) is over 64 KiB, so its text is not compared", nil)
            }
            var bytes = [UInt8](repeating: 0, count: Int(entry.size))
            guard bytes.withUnsafeMutableBytes({ entry.fill($0, from: 0) }) else {
                return .failed("the saved file \(SpecSteps.quote(f[0])) could not be read", nil)
            }
            host.emit("|text \(SpecSteps.escape(String(decoding: bytes, as: UTF8.self)))")
        default: return nil
        }
        return .next
    }

    private func answerSave(_ verb: String, _ f: [String], _ host: Host) -> Host.Performed {
        guard let panel = (filePanels as? ScriptedFilePanels)?.firstSave, case .save(let suggested) = panel.question else { return .failed("no save panel is open", nil) }
        guard verb != "cancel-save-file" else {
            panel.cancel(nil)
            return .next
        }
        guard f.count == 1, let folder = host.specSteps?.scratch.saves() else { return .failed("\(verb) could not make its folder", nil) }
        var disk = ScriptedDisk(), name = suggested
        switch (verb, f[0]) {
        case ("fail-save-file", "disk-full"): disk.failures[name] = ENOSPC
        case ("fail-save-file", "access-denied"): disk.failures[name] = EACCES
        case ("fail-save-file", "unavailable"): disk.failures[name] = EIO
        case ("fail-save-file", _): return .failed("fail-save-file does not know \(f[0])", nil)
        default:
            name = f[0]
            guard !name.isEmpty, !name.utf8.contains(UInt8(ascii: "/")) else { return .failed("save-file-at needs a file name without a directory", nil) }
        }
        saveDisk = disk
        panel.choose([folder + "/" + name])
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
