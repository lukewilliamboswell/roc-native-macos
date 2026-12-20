import AppKit

/// AppKit attachments carry these objects. Unfinished editor text stays a string.
final class TokenText: NSObject {
    let text: String
    init(_ text: String) { self.text = text }
}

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
final class TokenField: NSTokenField {
    private var accepted: [String] = []
    private var shown: [String] = []
    private var readingEditor = false
    private var layingOut = false
    private var writing = false
    private var inDelegate = false
    private var correctionPending = false
    private var lastTyping = ""

    var editor: NSTextView? { currentEditor() as? NSTextView }

    override func layout() {
        let previous = layingOut
        layingOut = true
        defer { layingOut = previous }
        super.layout()
    }

    override func invalidateIntrinsicContentSize() {
        // AppKit validates the active editor during layout. That validation
        // assigns the cell's objectValue even when its measured size stays
        // the same. Keep that write from starting another constraint pass.
        if !layingOut { super.invalidateIntrinsicContentSize() }
    }

    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sameToken(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    private var contents: [Any] {
        // Reading objectValue while editing asks for represented objects
        // even for plain substrings. Keep them distinguishable from attachments.
        readingEditor = true
        defer { readingEditor = false }
        return objectValue as? [Any] ?? []
    }

    var committed: [String] { contents.compactMap { ($0 as? TokenText)?.text } }

    private struct Draft {
        let after: Int
        let text: String
    }

    private var drafts: [Draft] {
        var count = 0
        var runs: [Draft] = []
        for object in contents {
            if object is TokenText {
                count += 1
            } else if let text = object as? String, !text.isEmpty {
                runs.append(Draft(after: count, text: text))
            }
        }
        return runs
    }

    var isTyping: Bool { editor?.hasMarkedText() == true || (editor != nil && !drafts.isEmpty) }

    private func activeDraft(in editor: NSTextView) -> (text: String, after: Int, end: Int)? {
        let caret = editor.selectedRange().location
        var precedingText = 0
        var last: (text: String, after: Int, end: Int)?
        // Each native token occupies one attachment character in the editor.
        for draft in drafts {
            let count = draft.text.utf16.count
            let end = draft.after + precedingText + count
            last = (draft.text, draft.after, end)
            if caret <= end { return last }
            precedingText += count
        }
        return last
    }

    func commitBeforeTab(in editor: NSTextView) {
        guard !editor.hasMarkedText(), let draft = activeDraft(in: editor) else { return }
        // AppKit's focus traversal can end the editor without consulting
        // shouldAdd. Commit the whole draft through the normal delimiter first.
        let end = NSRange(location: draft.end, length: 0)
        editor.setSelectedRange(end)
        editor.insertText(",", replacementRange: end)
    }

    func representedObject(_ text: String) -> Any? {
        if readingEditor { return text }
        let clean = Self.clean(text)
        return clean.isEmpty ? nil : TokenText(clean)
    }

    func applyTokens(_ value: String?, driven: Bool) {
        accepted = Host.suggestions(value)
        reconcile(driven: driven)
    }

    private func reconcile(driven: Bool, correcting: Bool = false, discardDraft: Bool = false) {
        guard !inDelegate, !writing, !correctionPending, editor?.hasMarkedText() != true else { return }
        let unfinished = editor == nil ? [] : drafts
        guard correcting || unfinished.isEmpty else { return }
        let old = committed
        guard discardDraft || !old.elementsEqual(accepted, by: Self.sameToken) else {
            shown = accepted
            return
        }

        let wasEditing = editor != nil
        writing = true
        defer { writing = false }
        objectValue = accepted.map(TokenText.init)
        shown = accepted
        guard wasEditing else { return }
        if !driven, editor == nil, isEnabled { _ = window?.makeFirstResponder(self) }
        guard let editor else { return }
        // A refused deletion restores the controlled tokens and the draft
        // beside them. Insert plain text without starting another AppKit edit.
        if !discardDraft {
            for draft in unfinished.reversed() {
                let index = draft.after == old.count ? accepted.count : min(draft.after, accepted.count)
                editor.replaceCharacters(in: NSRange(location: index, length: 0), with: draft.text)
            }
        }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    }

    private func ask(_ tokens: [String], node: Node, host: Host) -> Bool {
        inDelegate = true
        defer { inDelegate = false }
        host.dispatch("change", at: node, text: tokens.joined(separator: "\n"))
        return host.byView[ObjectIdentifier(self)] === node && host.canTurn()
    }

    private func replacedTokens(at index: Int, in objects: [Any]) -> Range<Int>? {
        guard let selection = editor?.selectedRange(), selection.length > 0 else { return nil }
        var offset = 0
        var tokenIndex = 0
        var first: Int?
        var count = 0
        for object in objects {
            if object is TokenText {
                if NSLocationInRange(offset, selection) {
                    if first == nil { first = tokenIndex }
                    count += 1
                }
                tokenIndex += 1
                offset += 1
            } else if let draft = object as? String {
                offset += draft.utf16.count
            }
        }
        // A drop away from its source selection is an insertion. A paste
        // into the selection starts at the first attachment it replaces.
        guard first == index else { return nil }
        return index..<(index + count)
    }

    func adding(_ objects: [TokenText], at index: Int, node: Node, host: Host) -> [TokenText] {
        guard !objects.isEmpty, !writing, !inDelegate, !correctionPending,
              editor?.hasMarkedText() != true, !host.turnQueue.applying, host.canTurn() else { return [] }
        let snapshot = contents
        let replaced = replacedTokens(at: index, in: snapshot)
        var old = snapshot.compactMap { ($0 as? TokenText)?.text }
        if let replaced { old.removeSubrange(replaced) }
        let start = min(max(0, index), old.count)
        var request = old
        request.insert(contentsOf: objects.map(\.text), at: start)
        let previous = host.editingTokenField
        host.editingTokenField = self
        defer { host.editingTokenField = previous }
        guard ask(request, node: node, host: host) else { return [] }

        let count = accepted.count - old.count
        if count >= 0, count <= objects.count, accepted.prefix(start).elementsEqual(old.prefix(start), by: Self.sameToken),
           accepted.suffix(old.count - start).elementsEqual(old.suffix(old.count - start), by: Self.sameToken) {
            // AppKit can insert an ordered subsequence without rewriting
            // its field editor. Keep the actual objects it handed us.
            var addition = accepted.dropFirst(start).prefix(count).makeIterator()
            var next = addition.next()
            var inserting: [TokenText] = []
            for object in objects {
                guard let text = next else { break }
                if Self.sameToken(text, object.text) {
                    inserting.append(object)
                    next = addition.next()
                }
            }
            if next == nil, replaced == nil || !inserting.isEmpty {
                shown = accepted
                return inserting
            }
        }
        correctAfterCallback(node: node, host: host)
        return []
    }

    private func correctAfterCallback(node: Node, host: Host, correcting: Bool = true) {
        guard !correctionPending else { return }
        correctionPending = true
        host.post { [weak self, weak host, weak node] in
            guard let self, let host, let node else { return }
            self.correctionPending = false
            guard host.byView[ObjectIdentifier(self)] === node else { return }
            self.reconcile(driven: host.specSteps != nil, correcting: correcting)
        }
    }

    func changed(node: Node, host: Host, ending: Bool) {
        guard !writing, !inDelegate, !correctionPending, editor?.hasMarkedText() != true,
              !host.turnQueue.applying, host.canTurn() else { return }
        let previous = host.editingTokenField
        host.editingTokenField = self
        defer { host.editingTokenField = previous }
        let native = committed
        let edited = !native.elementsEqual(shown, by: Self.sameToken)
        if edited {
            shown = native
            if !native.elementsEqual(accepted, by: Self.sameToken), !ask(native, node: node, host: host) { return }
        }

        if ending {
            lastTyping = ""
        } else {
            let draft = editor.flatMap { activeDraft(in: $0) }
            _ = complete(draft?.text ?? "", node: node, host: host)
        }
        // AppKit can still be processing attribute ranges in the old editor
        // when it sends either notification. Restore a refused edit as soon
        // as the callback returns, preserving any independent draft.
        let correcting = ending || edited
        if host.byView[ObjectIdentifier(self)] === node,
           !native.elementsEqual(accepted, by: Self.sameToken), correcting || !isTyping {
            correctAfterCallback(node: node, host: host, correcting: correcting)
        }
    }

    func complete(_ text: String, node: Node, host: Host) -> [String] {
        guard !writing, !inDelegate, !host.turnQueue.applying, host.canTurn() else { return [] }
        if editor?.hasMarkedText() != true, !Self.sameToken(text, lastTyping) {
            lastTyping = text
            let previous = host.editingTokenField
            host.editingTokenField = self
            inDelegate = true
            host.dispatch("typing", at: node, text: text)
            inDelegate = false
            host.editingTokenField = previous
        }
        guard host.byView[ObjectIdentifier(self)] === node else { return [] }
        return Host.suggestions(node.attrs["completions"])
    }

    /// The spec driver requests whole-list edits without a native drag or
    /// completion popup. It uses the same controlled event as the delegate.
    func choose(_ completion: String, node: Node, host: Host) {
        var request = committed
        let draft = editor.flatMap { activeDraft(in: $0) }
        request.insert(completion, at: min(draft?.after ?? request.count, request.count))
        requestTokens(request, node: node, host: host, choosing: true)
    }

    func request(_ tokens: [String], node: Node, host: Host) {
        requestTokens(tokens, node: node, host: host, choosing: false)
    }

    private func requestTokens(_ tokens: [String], node: Node, host: Host, choosing: Bool) {
        guard !tokens.elementsEqual(accepted, by: Self.sameToken) || choosing else { return }
        if choosing { lastTyping = "" }
        if ask(tokens, node: node, host: host) {
            reconcile(driven: true, correcting: true, discardDraft: choosing)
        }
    }
}

extension Host: NSTokenFieldDelegate {
    private func tokenNode(_ field: NSTokenField) -> Node? { byView[ObjectIdentifier(field)] }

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
        guard let field = field as? TokenField, let node = tokenNode(field) else { return [] }
        return field.adding(tokens.compactMap { $0 as? TokenText }, at: index, node: node, host: self)
    }

    func tokenField(_ field: NSTokenField, completionsForSubstring substring: String,
                    indexOfToken tokenIndex: Int, indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?) -> [Any]? {
        selectedIndex?.pointee = -1
        guard let field = field as? TokenField, let node = tokenNode(field) else { return [] }
        // The spec driver explicitly chooses from the returned suggestions.
        let matches = field.complete(substring, node: node, host: self)
        return specSteps == nil ? matches : []
    }

    func tokenField(_ field: NSTokenField, writeRepresentedObjects objects: [Any], to pboard: NSPasteboard) -> Bool {
        let tokens = objects.compactMap { ($0 as? TokenText)?.text }
        guard !tokens.isEmpty else { return false }
        pboard.clearContents()
        return pboard.setString(TokenClipboard.encode(tokens), forType: .string)
    }

    func tokenField(_ field: NSTokenField, readFrom pboard: NSPasteboard) -> [Any]? {
        guard let text = pboard.string(forType: .string) else { return nil }
        return TokenClipboard.decode(text).compactMap { (field as? TokenField)?.representedObject($0) }
    }

    func tokenEditingChanged(_ note: Notification, ending: Bool) -> Bool {
        guard let field = note.object as? TokenField else { return false }
        if let node = tokenNode(field) { field.changed(node: node, host: self, ending: ending) }
        return true
    }
}
