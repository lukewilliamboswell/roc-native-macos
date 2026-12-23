import AppKit
import HostCore

/// AppKit attachments carry these objects. Unfinished editor text stays a string.
final class TokenText: NSObject {
    let text: String
    init(_ text: String) { self.text = text }
}

@MainActor
final class TokenField: NSTokenField {
    private var accepted: [String] = []
    private var shown: [String] = []
    private var readingEditor = false
    private var layingOut = false
    private(set) var writing = false
    private var inDelegate = false
    private var correctionPending = false
    private var lastTyping = ""
    /// Where the last tokens went in.
    private var addedAt = 0
    /// What Undo or Redo left, until the app has it. An input method can start
    /// to compose over it first.
    private var undone: (tokens: [String], draft: String)?

    var editor: NSTextView? { currentEditor() as? NSTextView }

    override func layout() {
        let previous = layingOut
        layingOut = true
        defer { layingOut = previous }
        super.layout()
    }

    /// What the field's size depends on while its editor is open.
    private struct Measured: Equatable {
        let text: NSObject?
        let width: CGFloat
        let font: NSFont?
        let controlSize: NSControl.ControlSize
        let bezeled: Bool
    }

    private var measured: Measured?
    /// Runs when AppKit asks for a new size, such as while the user types.
    var onResize: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        // AppKit validates the active editor whenever it measures the field:
        // for its size in a layout pass, and for its baseline in the
        // constraint pass before one. Validation assigns the cell's
        // objectValue even when nothing changed, and that assignment asks
        // for a new size. In a row aligned on baselines the constraint pass
        // then does not settle.
        if layingOut { return }
        if let editor {
            let now = Measured(text: editor.textStorage?.copy() as? NSObject, width: frame.width,
                               font: font, controlSize: controlSize, bezeled: isBezeled)
            if now == measured { return }
            measured = now
        } else {
            measured = nil
        }
        super.invalidateIntrinsicContentSize()
        onResize?()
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

    /// The name of an edit that the app hasn't got.
    var unheard: String? {
        if !committed.elementsEqual(shown, by: Self.sameToken) { return "change" }
        return Self.sameToken(editor.flatMap { activeDraft(in: $0) }?.text ?? "", lastTyping) ? nil : "typing"
    }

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

    /// `waits`: the turn of an edit that the app hasn't got shows the tokens.
    func applyTokens(_ value: String?, driven: Bool, waits: Bool) {
        accepted = Host.suggestions(value)
        if !waits { reconcile(driven: driven) }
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
        // The assignment can ask for a new size before the open editor shows
        // the new tokens, and the edits below send no change notification.
        defer {
            measured = nil
            invalidateIntrinsicContentSize()
        }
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

    private func ask(_ tokens: [String], node: Node, host: Host, event: Host.EventKind = .action) -> Bool {
        inDelegate = true
        defer { inDelegate = false }
        host.dispatch("change", at: node, text: tokens.joined(separator: "\n"), textInput: TextInput(at: node, edited: nil), event: event)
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
        guard !objects.isEmpty, !writing, !inDelegate,
              editor?.hasMarkedText() != true, host.canTurn() else { return [] }
        // An earlier edit has yet to be answered, or its answer to be shown.
        if correctionPending || host.turnQueue.applying || host.turnQueue.holdsText(at: node) {
            addLater(objects, at: index, node: node, host: host)
            return []
        }
        let snapshot = contents
        let replaced = replacedTokens(at: index, in: snapshot)
        var old = snapshot.compactMap { ($0 as? TokenText)?.text }
        if let replaced { old.removeSubrange(replaced) }
        let start = min(max(0, index), old.count)
        addedAt = start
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

    /// AppKit has taken this out of the draft already, so keep it. The tokens
    /// that come first move its place.
    private func addLater(_ objects: [TokenText], at index: Int, node: Node, host: Host) {
        let count = committed.count, moves = index >= addedAt
        addedAt = index
        host.afterInput(at: node) { [weak self, weak host, weak node] in
            guard let host, let node else { return }
            guard let self, host.byView[ObjectIdentifier(self)] === node else {
                return host.ignore("change", .elementLeft, in: host.window(of: node))
            }
            var request = committed
            request.insert(contentsOf: objects.map(\.text), at: min(max(0, moves ? index + request.count - count : index), request.count))
            requestTokens(request, node: node, host: host, choosing: false)
        }
    }

    private func correctAfterCallback(node: Node, host: Host, correcting: Bool = true) {
        guard !correctionPending else { return }
        correctionPending = true
        host.afterInput(at: node) { [weak self, weak host, weak node] in
            guard let self, let host, let node else { return }
            self.correctionPending = false
            guard host.byView[ObjectIdentifier(self)] === node else { return }
            // An edit made since then comes first. It can bring its own correction.
            if host.holdsEdit(node, named: self.unheard) {
                self.changed(node: node, host: host, ending: false)
            } else {
                host.heard(node)
            }
            self.reconcile(driven: host.specSteps != nil, correcting: correcting)
        }
    }

    func changed(node: Node, host: Host, ending: Bool) {
        guard !writing, !inDelegate, !correctionPending, !host.turnQueue.applying, host.canTurn() else { return }
        host.heard(node)
        // AppKit reports the commit of a composition.
        guard editor?.hasMarkedText() != true else { return tellUndone(node: node, host: host) }
        undone = nil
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

    func selected(_ editor: NSTextView, node: Node, host: Host) {
        guard !writing, !inDelegate, host.canTurn(), host.unheardText.contains(where: { $0 === node }) else { return }
        if editor.hasMarkedText() {
            host.heard(node)
            tellUndone(node: node, host: host)
        } else if let undo = editor.undoManager, undo.isUndoing || undo.isRedoing {
            undone = (committed, activeDraft(in: editor)?.text ?? "")
        }
    }

    /// Sending what the person did before must not end the composition.
    private func tellUndone(node: Node, host: Host) {
        guard let (tokens, draft) = undone else { return }
        undone = nil
        if !tokens.elementsEqual(shown, by: Self.sameToken) {
            shown = tokens
            guard ask(tokens, node: node, host: host, event: .passing) else { return }
        }
        guard !Self.sameToken(draft, lastTyping) else { return }
        lastTyping = draft
        host.dispatch("typing", at: node, text: draft, textInput: TextInput(at: node, edited: nil), event: .passing)
    }

    func complete(_ text: String, node: Node, host: Host) -> [String] {
        guard !writing, !inDelegate, !host.turnQueue.applying, host.canTurn() else { return [] }
        if editor?.hasMarkedText() != true, !Self.sameToken(text, lastTyping) {
            lastTyping = text
            let previous = host.editingTokenField
            host.editingTokenField = self
            inDelegate = true
            host.dispatch("typing", at: node, text: text, textInput: TextInput(at: node, edited: nil))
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
