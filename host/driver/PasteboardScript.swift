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
    func string(forType type: NSPasteboard.PasteboardType) -> String? { board.string(forType: type) }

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
        guard ["clipboard-busy", "copy-files", "copy-pictures", "copy-other-text", "observe-clipboard"].contains(line.verb) else { return nil }
        let copies = line.verb.hasPrefix("copy-")
        guard line.fields.isEmpty != copies else { return .failed(copies ? "\(line.verb) takes what to copy" : "\(line.verb) takes no arguments", nil) }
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
        if line.verb == "copy-other-text" {
            guard line.fields.count == 2, let times = Int(line.fields[0]) else { return .failed("copy-other-text takes a count and a text", nil) }
            board.clearContents()
            return board.writeObjects([String(repeating: line.fields[1], count: times) as NSString]) ? .next : .failed("the clipboard did not take the text", nil)
        }
        if line.verb == "copy-pictures" { return copyPictures(line.fields.dropFirst().map(host.scratched), beside: line.fields[0], to: board) }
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

    /// As an app copies pictures, each in the form of its file. The first can have a text beside it, as a
    /// spreadsheet does, or none when `text` is empty.
    private func copyPictures(_ paths: [String], beside text: String, to board: NSPasteboard) -> Host.Performed {
        var read: [String: Data] = [:], items: [any NSPasteboardWriting] = []
        for path in paths {
            let form: NSPasteboard.PasteboardType? = switch (path as NSString).pathExtension {
            case "png": .png
            case "jpg", "jpeg": PastedPicture.jpeg
            case "tif", "tiff": PastedPicture.tiff
            default: nil
            }
            guard let form else { return .failed("copy-pictures takes .png, .jpg and .tiff files, not \(SpecSteps.quote(path))", nil) }
            guard let bytes = read[path] ?? FileManager.default.contents(atPath: path) else { return .failed("there is no picture at \(SpecSteps.quote(path))", nil) }
            read[path] = bytes
            let item = NSPasteboardItem()
            item.setData(bytes, forType: form)
            if items.isEmpty, !text.isEmpty { item.setString(text, forType: .string) }
            items.append(item)
        }
        board.clearContents()
        return board.writeObjects(items) ? .next : .failed("the clipboard did not take the pictures", nil)
    }
}
