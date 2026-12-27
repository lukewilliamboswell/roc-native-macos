import AppKit
import HostCore

/// The public pasteboard representation is a comma-separated text record.
private enum TokenClipboard {
    private static let comma = UInt8(ascii: ",")
    private static let quote = UInt8(ascii: "\"")

    static func encode(_ tokens: [String]) -> String {
        tokens.map { text in
            guard text.utf8.contains(comma) || text.utf8.contains(quote) else { return text }
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: ",")
    }

    static func decode(_ text: String) -> [String] {
        var rest = Array(text.utf8)[...]
        var tokens: [String] = []
        while !rest.isEmpty {
            if let field = quoted(rest) {
                tokens.append(field.text)
                rest = field.rest
            } else {
                let plain = rest.prefix { $0 != comma }
                tokens.append(String(decoding: plain, as: UTF8.self))
                rest = rest.dropFirst(plain.count + 1)
            }
        }
        return tokens
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

    private static func quoted(_ input: ArraySlice<UInt8>) -> (text: String, rest: ArraySlice<UInt8>)? {
        var rest = input.drop(while: space)
        guard rest.popFirst() == quote else { return nil }
        var bytes: [UInt8] = []
        while let byte = rest.popFirst() {
            if byte != quote {
                bytes.append(byte)
            } else if rest.first == quote {
                bytes.append(quote)
                rest = rest.dropFirst()
            } else {
                rest = rest.drop(while: space)
                // Quotes typed in ordinary text remain literal unless the
                // whole field follows the quoted form.
                guard rest.isEmpty || rest.first == comma else { return nil }
                return (String(decoding: bytes, as: UTF8.self), rest.dropFirst())
            }
        }
        return nil
    }
}

@MainActor
final class TokenFieldKind: ElementHandler, ElementKind, NSTokenFieldDelegate {
    static let names = ["ui-token-field"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let field = TokenField(frame: .zero)
        field.delegate = self
        field.onResize = { [weak host, weak n] in
            if let n { host?.sizeAsked(n) }
        }
        return field
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.wraps = true }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "selection", "color", "tint", "substitutions": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let field = n.view as? TokenField else { return false }
        if name == "tokens" {
            field.settle(node: n, host: host, edited: false)
            return true
        }
        if name == "style" {
            switch value ?? "standard" {
            case "standard": field.tokenStyle = .default
            case "squared": field.tokenStyle = .squared
            case "plain-squared": field.tokenStyle = .plainSquared
            case let other: fatal("token style \(other) is not standard, squared or plain-squared")
            }
            field.forgetLines()
            return true
        }
        return host.applyField(field, n, name, value)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        host?.forgetEdit(of: n, named: (n.view as? TokenField)?.unheard, in: window)
    }

    func recycle(_ n: Node, in window: WindowHost) { unmount(n, in: window) }

    func detach(_ n: Node) {
        guard let field = n.view as? TokenField else { return }
        field.delegate = nil
    }

    private func tokenNode(_ field: NSTokenField) -> Node? { host?.byView[ObjectIdentifier(field)] }

    func tokenField(_ field: NSTokenField, representedObjectForEditing editingString: String) -> Any? {
        (field as? TokenField)?.representedObject(editingString)
    }

    func tokenField(_ field: NSTokenField, displayStringForRepresentedObject representedObject: Any) -> String? {
        (representedObject as? TokenText)?.text
    }

    func tokenField(_ field: NSTokenField, editingStringForRepresentedObject representedObject: Any) -> String? {
        (representedObject as? TokenText)?.text
    }

    func tokenField(_ field: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
        guard let host, let field = field as? TokenField, let node = tokenNode(field) else { return [] }
        return field.adding(tokens.compactMap { $0 as? TokenText }, at: index, node: node, host: host)
    }

    func tokenField(_ field: NSTokenField, completionsForSubstring substring: String,
                    indexOfToken tokenIndex: Int, indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?) -> [Any]? {
        selectedIndex?.pointee = -1
        guard let host, let field = field as? TokenField, let node = tokenNode(field) else { return [] }
        // The spec driver explicitly chooses from the returned suggestions.
        let matches = field.complete(substring, node: node, host: host)
        return host.specSteps == nil ? matches : []
    }

    func tokenField(_ field: NSTokenField, writeRepresentedObjects objects: [Any], to pboard: NSPasteboard) -> Bool {
        guard tokenNode(field) != nil else { return false }
        let tokens = objects.compactMap { ($0 as? TokenText)?.text }
        guard !tokens.isEmpty else { return false }
        pboard.clearContents()
        return pboard.setString(TokenClipboard.encode(tokens), forType: .string)
    }

    func tokenField(_ field: NSTokenField, readFrom pboard: NSPasteboard) -> [Any]? {
        guard tokenNode(field) != nil, let text = pboard.string(forType: .string) else { return nil }
        return TokenClipboard.decode(text).compactMap { (field as? TokenField)?.representedObject($0) }
    }

    func controlTextDidChange(_ note: Notification) { changed(note, ending: false) }

    func controlTextDidEndEditing(_ note: Notification) { changed(note, ending: true) }

    private func changed(_ note: Notification, ending: Bool) {
        guard let host, let field = note.object as? TokenField, let n = tokenNode(field) else { return }
        field.changed(node: n, host: host, ending: ending)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let host, let field = control as? TokenField, let n = tokenNode(field) else { return false }
        if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
            field.commitBeforeTab(in: textView)
            return false
        }
        guard selector == #selector(NSResponder.insertNewline(_:)), !field.isTyping else { return false }
        host.submit(from: n)
        return true
    }
}
