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

    var types: [NSPasteboard.PasteboardType]? { board.types }
    var pasteboardItems: [NSPasteboardItem]? { board.pasteboardItems }
    func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]?) -> [Any]? {
        board.readObjects(forClasses: classes, options: options)
    }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if refusesNext {
            refusesNext = false
            return false
        }
        return board.writeObjects(objects)
    }
}

extension PasteboardService {
    /// The name of the pasteboard, its change count after the app's last copy, or `-`, and
    /// the one now. They differ when something else has changed it since.
    static func state(of board: NSPasteboard, _ clipboard: Clipboard) -> String {
        "board \(board.name.rawValue) \(clipboard.countAfterCopy.map(String.init) ?? "-") \(board.changeCount)"
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard ["clipboard-busy", "copy-files", "observe-clipboard"].contains(line.verb) else { return nil }
        guard line.fields.isEmpty != (line.verb == "copy-files") else { return .failed(line.fields.isEmpty ? "copy-files takes the files to copy" : "\(line.verb) takes no arguments", nil) }
        guard let scripted = host.clipboard.board as? ScriptedPasteboard, let board = scripted.board as? NSPasteboard else {
            return .failed("the spec has no clipboard", nil)
        }
        if line.verb == "clipboard-busy" {
            scripted.refusesNext = true
            return .next
        }
        // Another app copies them, so this goes around what refuses the app's own copies.
        if line.verb == "copy-files" {
            board.clearContents()
            // The pasteboard accepts the URL of a relative path, and then has nothing.
            let directory = FileManager.default.currentDirectoryPath
            let files: [any NSPasteboardWriting] = line.fields.map(host.scratched).map { NSURL(fileURLWithPath: $0.hasPrefix("/") ? $0 : directory + "/" + $0) }
            return board.writeObjects(files) ? .next : .failed("the clipboard did not take the files", nil)
        }
        host.emit("@\(line.k) obs")
        // macOS offers more forms than the app wrote, such as a TIFF of a PNG.
        let forms: [(NSPasteboard.PasteboardType, String)] = [(.string, "text"), (.html, "html"), (.png, "png"), (.fileURL, "files")]
        let types = board.types ?? []
        host.emit("|types \(forms.filter { types.contains($0.0) }.map(\.1).joined(separator: " "))")
        let text = board.string(forType: .string)
        host.emit("|\(Self.state(of: board, host.clipboard))")
        if let text { host.emit("|text \(SpecSteps.escape(text))") }
        return .next
    }
}
