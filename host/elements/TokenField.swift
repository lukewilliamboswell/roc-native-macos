import AppKit
import HostCore

/// AppKit attachments carry these objects. Unfinished editor text stays a string.
final class TokenText: NSObject {
    let text: String
    init(_ text: String) { self.text = text }
}

@MainActor
final class TokenField: NSTokenField, LayoutMeasuring, TypedControl, EditorTinted, TypedField {
    override class var cellClass: AnyClass? {
        get { TokenFieldCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
    var checks = TypedText()
    /// The room that AppKit keeps for the fill of a token around the text, beyond that of a text field.
    /// A token with a fill needs it.
    private var spare: BareRoom { isBezeled || drawsBackground || tokenStyle != .plainSquared ? .none : .tokenField(controlSize) }
    override var alignmentRectInsets: NSEdgeInsets { spare.beside(super.alignmentRectInsets, userInterfaceLayoutDirection) }

    /// AppKit measures one line.
    var asksWindow: Bool { true }
    /// The tokens that the field showed last. Others are the person's.
    private var shown: [String] = []
    /// An edit had its turn, and the field has yet to show what came of it.
    private var owed = false
    private var readingEditor = false
    private var measuring = false
    private(set) var writing = false
    private var inDelegate = false
    private var correctionPending = false
    private var lastTyping = ""
    private var laid: TokenLines?
    /// What Undo or Redo left, until the app has it. An input method can start
    /// to compose over it first.
    private var undone: (tokens: [String], draft: String)?

    var editor: NSTextView? { currentEditor() as? NSTextView }

    /// Runs when AppKit asks for a new size, such as while the user types.
    var onResize: (() -> Void)?

    /// AppKit validates an open editor whenever it measures the field or
    /// looks for a baseline. That assigns the cell's `objectValue` again,
    /// which asks for a new size although nothing changed.
    private func quietly<Answer>(_ measure: () -> Answer) -> Answer {
        let previous = measuring
        measuring = true
        defer { measuring = previous }
        return measure()
    }

    override func layout() { quietly { super.layout() } }
    override var firstBaselineOffsetFromTop: CGFloat { quietly { super.firstBaselineOffsetFromTop } - spare.line }
    override var lastBaselineOffsetFromBottom: CGFloat { quietly { super.lastBaselineOffsetFromBottom } + spare.line - spare.top - spare.bottom }

    override func invalidateIntrinsicContentSize() {
        if measuring { return }
        super.invalidateIntrinsicContentSize()
        onResize?()
    }

    /// AppKit gives an editable field the height of one line. Tokens wrap, so
    /// the field asks for all of their lines at the width it gets.
    func layoutAnswer(width: Double?) -> LayoutAnswer {
        quietly {
            let own = intrinsicContentSize
            var answer = LayoutAnswer(width: max(0, Double(own.width.rounded(.up))), height: Double(own.height.rounded(.up)))
            answer.takesWidth = own.width == NSView.noIntrinsicMetric
            if let width {
                answer.width = width
                answer.height = max(answer.height, Double(linesHeight(width: CGFloat(width)).rounded(.up)))
            }
            return answer
        }
    }

    /// The tokens take another space from now on.
    func forgetLines() {
        laid = nil
        onResize?()
    }

    private func linesHeight(width: CGFloat) -> CGFloat {
        guard let cell = cell as? NSTextFieldCell else { return 0 }
        let bounds = NSRect(x: 0, y: 0, width: frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: 0)).width,
                            height: LabelText.unbounded)
        let inside = cell.drawingRect(forBounds: bounds)
        let lines: TokenLines
        if let laid, laid.font == cell.font {
            lines = laid
        } else {
            guard let copy = cell.copy() as? NSTextFieldCell else { fatal("A token field's cell does not copy") }
            lines = TokenLines(cell: copy)
            laid = lines
        }
        // An open editor also has unfinished text, which is in `contents` too.
        LayoutCounts.count(.textLayout, self, by: lines.show(contents, width: inside.width))
        return lines.height + bounds.height - inside.height - spare.top - spare.bottom
    }

    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func sameToken(_ a: String, _ b: String) -> Bool {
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

    /// What waits in the queue as tokens. The editor has its text until the
    /// field shows them.
    private var taken: [Draft] = []
    /// Half-typed text that the running edit turns into tokens.
    private var entering: [String] = []

    /// What is half typed, and not in the queue.
    private var drafts: [Draft] {
        written.compactMap { draft in
            guard let old = taken.first(where: { $0.after == draft.after }), draft.text.utf8.starts(with: old.text.utf8) else { return draft }
            let rest = String(decoding: draft.text.utf8.dropFirst(old.text.utf8.count), as: UTF8.self)
            return rest.isEmpty ? nil : Draft(after: draft.after, text: rest)
        }
    }

    private var written: [Draft] {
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
        guard taken.isEmpty, !editor.hasMarkedText(), let draft = activeDraft(in: editor) else { return }
        // AppKit's focus traversal can end the editor without consulting
        // shouldAdd. Commit the whole draft through the normal delimiter first.
        let end = NSRange(location: draft.end, length: 0)
        editor.setSelectedRange(end)
        editor.insertText(",", replacementRange: end)
    }

    var holdsTyped: Bool { !typed.isEmpty }
    var isTelling: Bool { inDelegate || writing }

    /// The tokens that the drafts would be.
    var typed: [String] { drafts.map { Self.clean($0.text) }.filter { !$0.isEmpty } }

    /// The page removes the field. What is half typed and the app doesn't know:
    /// not the text that it hears now, and not what becomes a token by that.
    func leave(heard: String?) -> [String] {
        var left = typed
        for text in entering + (heard.map { [Self.clean($0)] } ?? []) {
            if let place = left.firstIndex(where: { Self.sameToken($0, text) }) { left.remove(at: place) }
        }
        // AppKit ends the editing later, and that adds nothing.
        taken = written
        return left
    }

    /// The person goes on with something else, or the control goes. What is half
    /// typed becomes tokens, as with Tab. They take their place in the queue at
    /// once. The field shows them after their turn, when AppKit has returned.
    func giveUp(at node: Node, to host: Host) {
        guard !isTelling, host.canTurn() else { return }
        let native = committed
        var tokens = native
        for draft in drafts.reversed() {
            let text = Self.clean(draft.text)
            if !text.isEmpty { tokens.insert(text, at: min(draft.after, tokens.count)) }
        }
        guard tokens.count > native.count else { return }
        taken = written
        lastTyping = ""
        _ = ask(TokenChange(from: native, to: tokens), node: node, host: host, order: .nextTurn)
    }

    func representedObject(_ text: String) -> Any? {
        if readingEditor { return text }
        let clean = Self.clean(text)
        return clean.isEmpty ? nil : TokenText(clean)
    }

    /// What the field should show: the app's tokens with the edits that wait.
    private func tokens(node: Node, host: Host) -> [String] { Host.suggestions(host.shown(node, "tokens")) }

    /// The app has other tokens, or an edit had its turn. A callback that is
    /// still open shows them itself.
    func settle(node: Node, host: Host, edited: Bool) {
        guard host.byView[ObjectIdentifier(self)] === node else { return }
        owed = owed || edited
        guard !host.holdsEdit(node, named: unheard) else { return }
        reconcile(tokens(node: node, host: host), driven: host.specSteps != nil, correcting: owed)
    }

    private func reconcile(_ tokens: [String], driven: Bool, correcting: Bool = false, discardDraft: Bool = false) {
        guard !inDelegate, !writing, !correctionPending, editor?.hasMarkedText() != true else { return }
        guard correcting || editor == nil || drafts.isEmpty else { return }
        owed = false
        show(tokens, driven: driven, discardDraft: discardDraft)
    }

    private func show(_ tokens: [String], driven: Bool, discardDraft: Bool) {
        let unfinished = editor == nil ? [] : drafts
        let old = committed
        guard discardDraft || !taken.isEmpty || !old.elementsEqual(tokens, by: Self.sameToken) else {
            shown = tokens
            return
        }

        let wasEditing = editor != nil
        writing = true
        defer { writing = false }
        objectValue = tokens.map(TokenText.init)
        taken = []
        // The assignment can ask for a new size before the open editor shows
        // the new tokens, and the edits below send no change notification.
        defer { invalidateIntrinsicContentSize() }
        shown = tokens
        guard wasEditing else { return }
        if !driven, editor == nil, isEnabled { _ = window?.makeFirstResponder(self) }
        guard let editor else { return }
        // A refused deletion restores the controlled tokens and the draft
        // beside them. Insert plain text without starting another AppKit edit.
        if !discardDraft {
            for draft in unfinished.reversed() {
                let index = draft.after == old.count ? tokens.count : min(draft.after, tokens.count)
                editor.replaceCharacters(in: NSRange(location: index, length: 0), with: draft.text)
            }
        }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    }

    private func ask(_ change: TokenChange, node: Node, host: Host, event: Host.EventKind = .action,
                     order: Host.EventOrder = .immediate) -> Bool {
        inDelegate = true
        defer { inDelegate = false }
        let edit = host.turnQueue.edit(node, "tokens") { value in
            change.apply(to: Host.suggestions(value))?.joined(separator: "\n")
        }
        host.dispatch("change", at: node, edit: edit, event: event, order: order)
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
        let snapshot = contents
        let native = snapshot.compactMap { ($0 as? TokenText)?.text }
        let start = min(max(0, index), native.count)
        let replaced = replacedTokens(at: index, in: snapshot) ?? start..<start
        let change = TokenChange(replacing: replaced, of: native, with: objects.map(\.text))
        var old = native
        old.removeSubrange(replaced)
        let previous = host.editingTokenField
        host.editingTokenField = self
        entering = objects.map(\.text)
        defer { (host.editingTokenField, entering) = (previous, []) }
        guard ask(change, node: node, host: host) else { return [] }

        let wanted = tokens(node: node, host: host), count = wanted.count - old.count
        if count >= 0, count <= objects.count, wanted.prefix(start).elementsEqual(old.prefix(start), by: Self.sameToken),
           wanted.suffix(old.count - start).elementsEqual(old.suffix(old.count - start), by: Self.sameToken) {
            // AppKit can insert an ordered subsequence without rewriting
            // its field editor. Keep the actual objects it handed us.
            var addition = wanted.dropFirst(start).prefix(count).makeIterator()
            var next = addition.next()
            var inserting: [TokenText] = []
            for object in objects {
                guard let text = next else { break }
                if Self.sameToken(text, object.text) {
                    inserting.append(object)
                    next = addition.next()
                }
            }
            if next == nil, replaced.isEmpty || !inserting.isEmpty {
                shown = wanted
                owed = false
                return inserting
            }
        }
        correctAfterCallback(node: node, host: host)
        return []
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
            self.reconcile(self.tokens(node: node, host: host), driven: host.specSteps != nil, correcting: correcting || self.owed)
        }
    }

    func changed(node: Node, host: Host, ending: Bool) {
        if ending { giveUp(at: node, to: host) }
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
        if edited, !tell(native, node: node, host: host) { return }

        if ending {
            lastTyping = ""
        } else {
            let draft = editor.flatMap { activeDraft(in: $0) }
            _ = complete(draft?.text ?? "", node: node, host: host)
        }
        // AppKit can still be processing attribute ranges in the old editor
        // when it sends either notification. Restore a refused edit as soon
        // as the callback returns, preserving any independent draft.
        let correcting = ending || edited || owed
        if native.elementsEqual(tokens(node: node, host: host), by: Self.sameToken) {
            owed = false
        } else if host.byView[ObjectIdentifier(self)] === node, correcting || !isTyping {
            correctAfterCallback(node: node, host: host, correcting: correcting)
        }
    }

    /// The person changed the tokens in the field to `native`.
    private func tell(_ native: [String], node: Node, host: Host, event: Host.EventKind = .action) -> Bool {
        let change = TokenChange(from: shown, to: native)
        shown = native
        return ask(change, node: node, host: host, event: event)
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
            guard tell(tokens, node: node, host: host, event: .passing) else { return }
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
        var chosen = committed
        let draft = editor.flatMap { activeDraft(in: $0) }
        chosen.insert(completion, at: min(draft?.after ?? chosen.count, chosen.count))
        requestTokens(chosen, node: node, host: host, choosing: true)
    }

    func request(_ tokens: [String], node: Node, host: Host) {
        requestTokens(tokens, node: node, host: host, choosing: false)
    }

    private func requestTokens(_ tokens: [String], node: Node, host: Host, choosing: Bool) {
        let native = committed
        guard choosing || !tokens.elementsEqual(native, by: Self.sameToken) else { return }
        if choosing {
            lastTyping = ""
            entering = editor.flatMap { activeDraft(in: $0) }.map { [Self.clean($0.text)] } ?? []
        }
        defer { entering = [] }
        guard ask(TokenChange(from: native, to: tokens), node: node, host: host) else { return }
        reconcile(self.tokens(node: node, host: host), driven: true, correcting: true, discardDraft: choosing)
    }
}
