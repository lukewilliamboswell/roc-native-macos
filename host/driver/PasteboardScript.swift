// A spec's steps for the clipboard (cli/Spec.roc, docs/specs.adoc, "Steps").

import AppKit
import HostCore

/// The spec's own pasteboard, which can refuse what it is given.
final class ScriptedPasteboard: Pasteboard {
    let board: any Pasteboard
    var refusesNext = false

    init(_ board: any Pasteboard) { self.board = board }

    var changeCount: Int { board.changeCount }
    func clearContents() -> Int { board.clearContents() }
    func releaseGlobally() { board.releaseGlobally() }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if refusesNext {
            refusesNext = false
            return false
        }
        return board.writeObjects(objects)
    }
}

extension PasteboardService {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.verb == "clipboard-busy" || line.verb == "observe-clipboard" else { return nil }
        guard line.fields.isEmpty else { return .failed("\(line.verb) takes no arguments", nil) }
        guard let scripted = host.clipboard.board as? ScriptedPasteboard, let board = scripted.board as? NSPasteboard else {
            return .failed("the spec has no clipboard", nil)
        }
        if line.verb == "clipboard-busy" {
            scripted.refusesNext = true
            return .next
        }
        host.emit("@\(line.k) obs")
        // macOS offers more forms than the app wrote, such as a TIFF of a PNG.
        let forms: [(NSPasteboard.PasteboardType, String)] = [(.string, "text"), (.html, "html"), (.png, "png"), (.fileURL, "files")]
        let types = board.types ?? []
        host.emit("|types \(forms.filter { types.contains($0.0) }.map(\.1).joined(separator: " "))")
        if let text = board.string(forType: .string) { host.emit("|text \(SpecSteps.escape(text))") }
        return .next
    }
}
