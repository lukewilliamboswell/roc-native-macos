// A label whose field editor holds a draft until the user accepts it.

import AppKit
import HostCore

@MainActor
final class EditableLabel: Label, NSTextFieldDelegate, EditorTinted, TypedField {
    override class var cellClass: AnyClass? {
        get { TextFieldCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
    var checks = TypedText()
    private weak var host: Host?
    private weak var node: Node?
    private(set) weak var list: ListBox?
    private var baseline: String?
    /// Whether the last edit was in a row of a list.
    private(set) var editedInRow = false
    private(set) var moving = false
    /// The draft while the label moves, when AppKit has no editor for it.
    private var held: DraftSnapshot?
    /// What lies behind the text during an edit, or nil for AppKit's own.
    var ground: NSColor? { didSet { showGround() } }
    /// The person has gone on, and the edit ends when what is before that has run.
    var endsInOrder = false

    struct DraftSnapshot {
        let text: String
        let selection: NSRange
        let marked: NSRange

        /// The text of an edit that had ended.
        init(finished: String) {
            text = finished
            selection = NSRange(location: finished.utf16.count, length: 0)
            marked = NSRange(location: NSNotFound, length: 0)
        }

        @MainActor init(_ editor: NSTextView) {
            text = editor.string
            selection = editor.selectedRange()
            marked = editor.markedRange()
        }

        /// Put the insertion point, or a composition, back in an editor that has
        /// the text.
        @MainActor func restore(in editor: NSTextView) {
            if marked.location != NSNotFound,
               let range = Range(marked, in: text),
               selection.location >= marked.location,
               NSMaxRange(selection) <= NSMaxRange(marked) {
                let inner = NSRange(location: selection.location - marked.location, length: selection.length)
                editor.setMarkedText(String(text[range]), selectedRange: inner, replacementRange: marked)
            } else {
                editor.setSelectedRange(selection)
            }
        }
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

    private func showGround() {
        drawsBackground = editing && ground != nil
        if let ground { backgroundColor = ground }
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
        editedInRow = LostEdit.isInRow(node)
        baseline = value
        host?.openEditors.append(self)
        isEditable = true
        isSelectable = true
        showGround()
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
        held = DraftSnapshot(editor)
        return held
    }

    func afterMoving(_ draft: DraftSnapshot) {
        (moving, held) = (false, nil)
        guard editing else { return }
        if let editor, window?.firstResponder === editor { return }
        stringValue = draft.text
        selectText(nil)
        guard let editor else {
            end()
            return
        }
        draft.restore(in: editor)
    }

    /// The draft stays with the label, but the focus did not come back.
    func endUnlessShown() {
        guard moving else { return }
        (moving, held) = (false, nil)
        if editor == nil { end() }
    }

    /// Whether the page removes the label with `node`.
    func leaves(with node: Node) -> Bool { self.node?.isInside(node) == true }

    /// The page removes the label, so no handler can take the text.
    func leave() {
        if let baseline, let draft = editor.map({ DraftSnapshot($0) }) ?? held, !draft.text.utf8.elementsEqual(baseline.utf8) {
            host?.lostEdit(draft, inRow: editedInRow, from: window, at: node)
        }
        end(cancelled: true)
    }

    /// Explicit exits capture the text before tearing down AppKit's shared
    /// editor. A subsequent delegate notification no longer owns a session.
    func end(cancelled: Bool = false, tab: Int? = nil) {
        endsInOrder = false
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
        complete(draft, baseline: baseline, cancelled: cancelled, advance: advance)
    }

    func controlTextDidEndEditing(_ note: Notification) {
        guard !moving, let baseline else { return }
        let draft = stringValue
        restoreLabel()
        complete(draft, baseline: baseline, cancelled: false, advance: nil)
    }

    private func restoreLabel() {
        baseline = nil
        endsInOrder = false
        host?.openEditors.removeAll { $0 === self }
        list?.endedEdit(self)
        list = nil
        isEditable = false
        isSelectable = false
        showGround()
        stringValue = value
    }

    private func complete(_ draft: String, baseline: String, cancelled: Bool,
                          advance: (@MainActor @Sendable () -> Void)?) {
        guard !cancelled, let host, let node else { return }
        let changed = !draft.utf8.elementsEqual(baseline.utf8)
        // A commit can move or delete this cell. Leave AppKit's delegate or
        // layout callback before its turn runs.
        if changed { host.dispatch("commit", at: node, text: draft, order: .nextTurn) }
        if let advance { host.afterInput(at: node, advance) }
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

/// A control that can hold something typed which the app has not heard.
@MainActor
protocol TypedControl: NSView {
    var holdsTyped: Bool { get }
    /// Whether the event that is being sent is the control's own, and ends nothing.
    var isTelling: Bool { get }
    /// Put it in the queue. No turn runs in here, and what the control shows stays.
    func giveUp(at node: Node, to host: Host)
}

extension Host {
    /// The person did something else while they were typing. The text of a label
    /// that is open, text that an input method composes, and what another control
    /// still holds, takes its place in the queue first.
    ///
    /// No turn runs in here. It could remove what the person has just clicked,
    /// and give its id to another element, before the click is in the queue.
    func commitDrafts() {
        guard !committingDrafts else { return }
        committingDrafts = true
        defer { committingDrafts = false }
        hearText()
        for owner in windows where endsEdits(in: owner) { owner.commitComposedText(using: self) }
        // A label that moves has lent its focus to an older key.
        for field in openEditors where !field.moving && !field.endsInOrder {
            guard let owner = window(for: field.window) else {
                field.end()
                continue
            }
            guard endsEdits(in: owner) else { continue }
            guard !turnQueue.givingKey, holdsKeys(of: owner) else {
                field.end()
                continue
            }
            // What the person typed in it waits, so the end of the edit does too.
            field.endsInOrder = true
            turnQueue.place(QueuedEvent(InputStep { [weak field] in field?.end() }, in: ObjectIdentifier(owner)))
        }
        for owner in windows where endsEdits(in: owner) {
            for control in owner.typedIn where !control.isTelling {
                guard !turnQueue.givingKey, holdsKeys(of: owner) else {
                    giveUp(control)
                    continue
                }
                // More of it can wait, before and after this.
                turnQueue.place(QueuedEvent(InputStep { [weak self, weak control] in
                    if let self, let control { giveUp(control) }
                }, in: ObjectIdentifier(owner)))
            }
        }
    }

    /// The app hears what the person typed in the control so far.
    func giveUp(_ control: any TypedControl) {
        guard let node = byView[ObjectIdentifier(control)] else { return }
        let committing = committingDrafts
        committingDrafts = true
        defer { committingDrafts = committing }
        control.giveUp(at: node, to: self)
    }

    /// Whether what runs now ends an edit in this window. A key that waited is older
    /// than what the person has typed since in another one.
    private func endsEdits(in owner: WindowHost) -> Bool {
        guard turnQueue.givingKey, let key = keyGiven else { return true }
        return owner === key.home || owner.lastInput <= key.number
    }

    /// A batch is about to take the control from an input method.
    func commitComposedText(in editor: NSTextView?) {
        guard let editor, editor.hasMarkedText(), editor.window?.firstResponder === editor else { return }
        let committing = committingDrafts
        committingDrafts = true
        defer { committingDrafts = committing }
        commit(editor)
    }

    fileprivate func commit(_ editor: NSTextView) {
        editor.unmarkText()
        // The input method still holds the text and would insert it again.
        editor.inputContext?.discardMarkedText()
        guard let node = editedNode(of: editor) else { return }
        textEditing(node)?.changed(host: self)
    }

    /// End an open edit and run its turn before a gesture reads where the rows
    /// are, because the turn can add, remove and reorder them.
    func finishEdit() {
        // A gesture that waited is about earlier input than what is typed now.
        guard typing, !turnQueue.performing else { return }
        commitDrafts()
        settleInput()
    }

    /// Whether the app has not heard all that the person typed.
    var typing: Bool {
        !openEditors.isEmpty || !unheardText.isEmpty || !turnQueue.queued.isEmpty ||
            windows.contains { !$0.composing.isEmpty || $0.typedIn.contains(where: \.holdsTyped) }
    }
}

extension WindowHost {
    /// The editors in which an input method composes text. A popover has a focus of its own.
    var composing: [NSTextView] {
        ([window] + popovers.compactMap(\.nativeWindow)).compactMap { $0.firstResponder as? NSTextView }.filter { $0.hasMarkedText() }
    }

    func commitComposedText(using host: Host) {
        for editor in composing { host.commit(editor) }
    }

    /// The controls that have the keys, if they can hold what is typed.
    var typedIn: [any TypedControl] {
        ([window] + popovers.compactMap(\.nativeWindow)).compactMap { window in
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return editor.delegate as? any TypedControl }
            return window.firstResponder as? any TypedControl
        }
    }
}
