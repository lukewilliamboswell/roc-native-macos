// A label whose field editor holds a draft until the user accepts it.

import AppKit
import HostCore

@MainActor
final class EditableLabel: Label, NSTextFieldDelegate {
    private weak var host: Host?
    private weak var node: Node?
    private(set) weak var list: ListBox?
    private var baseline: String?
    private var moving = false

    struct DraftSnapshot {
        let text: String
        let selection: NSRange
        let marked: NSRange
    }
    private(set) var value = ""
    private(set) var locked = false

    var editing: Bool { baseline != nil }
    var editor: NSTextView? { editing ? currentEditor() as? NSTextView : nil }
    var standalone: Bool {
        var ancestor = node?.parent
        while let current = ancestor {
            if current.view is ListBox { return false }
            ancestor = current.parent
        }
        return true
    }

    var keyboardFocusable: Bool { standalone && !locked && isEnabled }

    override var acceptsFirstResponder: Bool { editing ? super.acceptsFirstResponder : keyboardFocusable }

    // NSTextField normally excludes nonselectable labels from Tab.
    override var canBecomeKeyView: Bool {
        keyboardFocusable && window != nil && !isHiddenOrHasHiddenAncestor
    }

    override func becomeFirstResponder() -> Bool {
        guard !editing else { return super.becomeFirstResponder() }
        needsDisplay = true
        return keyboardFocusable
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(rect: focusRingMaskBounds).fill()
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        keyboardFocusable ? .textField : super.accessibilityRole()
    }

    override func isAccessibilityFocused() -> Bool {
        window?.firstResponder === self || super.isAccessibilityFocused()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        if !editing, keyboardFocusable, modifiers.isEmpty, Host.keyName(event) == "Enter", begin() { return }
        super.keyDown(with: event)
    }

    func connect(host: Host, node: Node) {
        self.host = host
        self.node = node
        delegate = self
        focusRingType = .exterior
        // The standalone control owns keyboard focus and its accessible
        // role. AppKit otherwise exposes the noneditable cell instead.
        if standalone { setAccessibilityElement(true) }
    }

    func write(_ value: String) {
        // The signal owns the resting label. While the field editor is
        // open, this value is held separately from its baseline and draft.
        self.value = value
        if !editing, !stringValue.utf8.elementsEqual(value.utf8) { stringValue = value }
    }

    func replaceDraft(with text: String, range: NSRange) {
        guard let editor else { return }
        if !text.isEmpty {
            editor.insertText(text, replacementRange: range)
        } else if range.length > 0 {
            editor.setSelectedRange(range)
            editor.deleteBackward(nil)
        }
    }

    func setEditingMode(_ mode: String) {
        let owner = window.flatMap { host?.window(for: $0) }
        switch mode {
        case "editable":
            guard locked else { return }
            locked = false
            if standalone { owner?.loopDirty = true }
        case "locked":
            guard !locked else { return }
            if standalone { owner?.focusWillChange(in: self) }
            locked = true
            end()
        default: fatal("ui-editable-text: unknown editing mode \(mode)")
        }
    }

    override func mouseDown(with event: NSEvent) {
        if editing {
            super.mouseDown(with: event)
            return
        }
        var ancestor = superview
        while let view = ancestor {
            if let table = view as? ListTable {
                table.mouseDown(with: event)
                return
            }
            ancestor = view.superview
        }
        if event.clickCount == 1, !locked {
            _ = begin()
        } else {
            super.mouseDown(with: event)
        }
    }

    @discardableResult
    func begin(in list: ListBox? = nil, opening: (() -> Void)? = nil) -> Bool {
        guard !locked, isEnabled, let window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return false }
        if editor != nil { return true }
        self.list = list
        baseline = value
        isEditable = true
        isSelectable = true
        opening?()
        // For a field nested inside the cell's contents, AppKit may not
        // discover it from the table's cell view alone.
        if editor == nil { selectText(nil) }
        if editor != nil { return true }
        restoreLabel()
        return false
    }

    /// Moving a native row can cause AppKit to give up its field editor
    /// even though the same logical cell survives.
    func beforeMoving() -> DraftSnapshot? {
        guard let editor else { return nil }
        moving = true
        return DraftSnapshot(text: editor.string, selection: editor.selectedRange(), marked: editor.markedRange())
    }

    func afterMoving(_ draft: DraftSnapshot) {
        moving = false
        guard editing else { return }
        if let editor, window?.firstResponder === editor { return }
        stringValue = draft.text
        selectText(nil)
        guard let editor else {
            end()
            return
        }
        if draft.marked.location != NSNotFound,
           let range = Range(draft.marked, in: draft.text),
           draft.selection.location >= draft.marked.location,
           NSMaxRange(draft.selection) <= NSMaxRange(draft.marked) {
            let selection = NSRange(location: draft.selection.location - draft.marked.location,
                                    length: draft.selection.length)
            editor.setMarkedText(String(draft.text[range]), selectedRange: selection, replacementRange: draft.marked)
        } else {
            editor.setSelectedRange(draft.selection)
        }
    }

    /// Explicit exits capture the text before tearing down AppKit's shared
    /// editor. A subsequent delegate notification no longer owns a session.
    func end(cancelled: Bool = false, tab: Int? = nil) {
        guard let baseline else { return }
        let activeEditor = editor
        let draft = activeEditor?.string ?? stringValue
        let list = self.list
        let advance = tab.flatMap { list?.tabAfterEdit(self, direction: $0) }
        let window = self.window
        let wasFocused = activeEditor != nil && window?.firstResponder === activeEditor
        self.baseline = nil
        _ = abortEditing()
        restoreLabel()
        if wasFocused { window?.makeFirstResponder(list?.table ?? (keyboardFocusable ? self : nil)) }
        complete(draft, baseline: baseline, cancelled: cancelled, in: list, advance: advance)
    }

    func controlTextDidEndEditing(_ note: Notification) {
        guard !moving, let baseline else { return }
        let draft = stringValue
        let list = self.list
        restoreLabel()
        complete(draft, baseline: baseline, cancelled: false, in: list, advance: nil)
    }

    private func restoreLabel() {
        baseline = nil
        list?.endedEdit(self)
        list = nil
        isEditable = false
        isSelectable = false
        stringValue = value
    }

    private func complete(_ draft: String, baseline: String, cancelled: Bool, in list: ListBox?,
                          advance: (@MainActor @Sendable () -> Void)?) {
        guard !cancelled, let host, let node else { return }
        let changed = !draft.utf8.elementsEqual(baseline.utf8)
        guard changed || advance != nil else { return }
        // A commit can move or delete this cell. Leave AppKit's delegate or
        // layout callback before delivering it to the engine.
        let deliver: @MainActor @Sendable () -> Void = { [weak self, weak host, weak node] in
            guard let host else { return }
            if changed, let self, let node, host.byView[ObjectIdentifier(self)] === node {
                host.dispatch("commit", at: node, text: draft)
            }
            advance?()
        }
        if changed, let list { list.rowModel.postBeforeReport(deliver) }
        else { host.post(deliver) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard editing, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): end(cancelled: true)
        case #selector(NSResponder.insertNewline(_:)): end()
        case #selector(NSResponder.insertTab(_:)):
            guard list != nil else { return false }
            end(tab: 1)
        case #selector(NSResponder.insertBacktab(_:)):
            guard list != nil else { return false }
            end(tab: -1)
        default: return false
        }
        return true
    }
}
