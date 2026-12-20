// Keep the native editor and the app's controlled value in agreement.
import AppKit

/// Wire offsets count Unicode scalars. AppKit counts UTF-16 code units.
struct ScalarSelection: Equatable {
    let start: UInt64
    let end: UInt64

    var word: String { "\(start),\(end)" }

    init(_ a: UInt64, _ b: UInt64) {
        start = min(a, b)
        end = max(a, b)
    }

    init(word: String) {
        let ends = word.split(separator: ",", omittingEmptySubsequences: false)
        guard ends.count == 2, let a = UInt64(ends[0]), let b = UInt64(ends[1]) else {
            fatal("a text selection needs two unsigned scalar offsets")
        }
        self.init(a, b)
    }

    init(range: NSRange, in text: String) {
        let length = text.utf16.count
        let low = min(length, max(0, range.location))
        let high = low + min(length - low, max(0, range.length))
        func scalar(_ offset: Int) -> UInt64 {
            let i = String.Index(utf16Offset: offset, in: text)
            // A range supplied by an input method may split a surrogate pair.
            let boundary = i.samePosition(in: text.unicodeScalars) ??
                String.Index(utf16Offset: offset - 1, in: text)
            return UInt64(text.unicodeScalars.distance(from: text.startIndex, to: boundary))
        }
        let first = scalar(low)
        self.init(first, high == low ? first : scalar(high))
    }

    func range(in text: String) -> NSRange {
        let scalars = text.unicodeScalars
        func offset(_ count: UInt64) -> Int {
            let i = scalars.index(scalars.startIndex, offsetBy: Int(clamping: count),
                                  limitedBy: scalars.endIndex) ?? scalars.endIndex
            return i.utf16Offset(in: text)
        }
        let lo = offset(start)
        return Self.aligned(lo, start == end ? lo : offset(end), in: text)
    }

    /// Never split a composed sequence. Keep a collapsed caret collapsed.
    static func aligned(_ low: Int, _ high: Int, in text: String) -> NSRange {
        let value = text as NSString
        func edge(_ i: Int, trailing: Bool) -> Int {
            if i == 0 || i >= value.length { return i }
            let cluster = value.rangeOfComposedCharacterSequence(at: i)
            return trailing && cluster.location < i ? NSMaxRange(cluster) : cluster.location
        }
        let lo = edge(low, trailing: low == high)
        let hi = low == high ? lo : edge(high, trailing: true)
        return NSRange(location: lo, length: hi - lo)
    }

    static func preserving(_ range: NSRange, oldLength: Int, in text: String) -> NSRange {
        let length = text.utf16.count
        let low = min(oldLength, max(0, range.location))
        let high = low + min(oldLength - low, max(0, range.length))
        return aligned(max(0, length - (oldLength - low)), max(0, length - (oldLength - high)), in: text)
    }
}

/// Only mounted editable controls need this state. A field borrows the
/// window's shared editor while focused. A text area owns its editor.
@MainActor
final class TextEditing {
    let node: Node
    private(set) var toldText = ""
    private(set) var toldRange = NSRange(location: 0, length: 0)
    private(set) var waiting = false
    private(set) var applyingHostWrite = false
    private weak var focusedEditor: NSTextView?
    private var selectingItem = false
    private var checkingMark = false

    init(_ node: Node) { self.node = node }

    var editor: NSTextView? {
        if let field = node.view as? NSTextField { return field.currentEditor() as? NSTextView }
        return (node.view as? NSScrollView)?.documentView as? NSTextView
    }

    private var hasSelection: Bool { node.attrs["selection"] != nil }

    /// Canonically equivalent strings can have different scalar counts.
    private func matches(_ text: String) -> Bool { toldText.utf8.elementsEqual(text.utf8) }

    /// AppKit sends the selection notification before it finishes reading
    /// the item by its index. Deselecting it from that callback invalidates
    /// the index. Correct a rejected choice after the native operation.
    func chose(_ text: String, host: Host) {
        guard !applyingHostWrite, !selectingItem else { return }
        selectingItem = true
        changed(host: host, replacement: text)
        selectingItem = false
        host.post { [weak self, weak host] in
            guard let self, let host, host.textEditing(self.node) === self else { return }
            self.reconcile()
        }
    }

    func reconcile() {
        guard !applyingHostWrite, !selectingItem else { return }
        let value = node.attrs["value"] ?? ""
        let field = node.view as? NSTextField
        let active = editor
        if active?.hasMarkedText() == true {
            waiting = true
            return
        }
        let cancelledRange = waiting && matches(value) ? toldRange : nil
        waiting = false
        applyingHostWrite = true
        defer { applyingHostWrite = false }
        // Return in a combo box commits its selection after the submit
        // handler. A form may already have cleared it in that handler.
        if let combo = field as? NSComboBox {
            let i = combo.indexOfSelectedItem
            if i >= 0, i < combo.numberOfItems, let item = combo.itemObjectValue(at: i) as? String,
               !item.utf8.elementsEqual(value.utf8) {
                combo.deselectItem(at: i)
            }
        }
        toldText = value
        focusedEditor = active
        guard let active else {
            if let field, !matches(field.stringValue) { field.stringValue = value }
            return
        }
        let selection = active.selectedRange()
        let oldText = active.string
        let replacing = !matches(oldText)
        if replacing {
            let saved = active.typingAttributes
            active.string = value
            active.typingAttributes = saved
            active.undoManager?.removeAllActions()
            if let search = field as? NSSearchField {
                active.didChangeText()
                search.cell?.stringValue = value
                search.needsDisplay = true
            }
        }
        let target: NSRange
        if let word = node.attrs["selection"] {
            target = ScalarSelection(word: word).range(in: value)
        } else if let cancelledRange {
            target = cancelledRange
        } else if replacing {
            target = ScalarSelection.preserving(selection, oldLength: oldText.utf16.count, in: value)
        } else {
            target = selection
        }
        if target != active.selectedRange() { active.setSelectedRange(target) }
        if replacing || selection != target { active.scrollRangeToVisible(target) }
        toldRange = active.selectedRange()
    }

    func begin() {
        guard hasSelection, let active = editor, focusedEditor !== active, matches(active.string) else { return }
        reconcile()
    }

    func end(host: Host) {
        guard !applyingHostWrite else { return }
        focusedEditor = nil
        guard waiting else { return }
        // A quiet cancellation can leave the marked range deleted here.
        // Only the text-change callback can tell us about a real commit.
        // It may run after this notification, before AppKit stores its
        // final editor value in the cell and relinquishes the editor.
        host.post { [weak self, weak host] in
            guard let self, let host, host.textEditing(self.node) === self else { return }
            // A field can regain focus with the stale cell value before
            // this runs. Leave a newer edit or selection alone.
            if let active = self.editor, !self.waiting, self.matches(active.string) { return }
            self.reconcile()
        }
    }

    /// Commit an edit before applying any value deferred during composition.
    func changed(host: Host, replacement: String? = nil) {
        guard !applyingHostWrite, !host.turnQueue.applying, host.canTurn() else { return }
        let active = editor
        if active?.hasMarkedText() == true {
            waiting = true
            return
        }
        let text = replacement ?? active?.string ?? (node.view as? NSTextField)?.stringValue ?? ""
        guard !matches(text) else {
            if waiting { reconcile() }
            return
        }
        toldText = text
        waiting = false
        focusedEditor = active
        let range = active?.selectedRange() ?? NSRange(location: text.utf16.count, length: 0)
        toldRange = range
        if hasSelection {
            let word = ScalarSelection(range: range, in: text).word
            host.dispatchText("edit", at: node, text: word + "\n" + text)
        } else {
            host.dispatchText("input", at: node, text: text)
        }
    }

    /// AppKit may finish cancellation without a text-change callback.
    /// It still announces a selection while the old mark is active. Check
    /// after AppKit returns, when a real commit has already sent its edit.
    private func checkMark(_ active: NSTextView, host: Host) {
        guard !checkingMark else { return }
        checkingMark = true
        host.post { [weak self, weak host, weak active] in
            guard let self else { return }
            self.checkingMark = false
            guard let host, let active, self.waiting, self.editor === active,
                  host.textEditing(self.node) === self, !active.hasMarkedText() else { return }
            self.reconcile()
        }
    }

    func selected(_ active: NSTextView, host: Host) {
        guard !applyingHostWrite, !host.turnQueue.applying, host.canTurn(),
              active === editor else { return }
        if active.hasMarkedText() {
            waiting = true
            checkMark(active, host: host)
            return
        }
        // AppKit may first announce the new selection of a keystroke.
        // Wait for the edit notification to send both changes together.
        guard matches(active.string) else {
            if waiting { checkMark(active, host: host) }
            return
        }
        if waiting || (hasSelection && focusedEditor !== active) {
            reconcile()
            return
        }
        let range = active.selectedRange()
        guard toldRange != range else { return }
        guard hasSelection else {
            toldRange = range
            return
        }
        let next = ScalarSelection(range: range, in: active.string)
        let previous = ScalarSelection(range: toldRange, in: active.string)
        toldRange = range
        if next != previous { host.dispatchText("select", at: node, text: next.word) }
    }
}

extension Host {
    func mountTextControl(_ node: Node) {
        if textControls.isEmpty {
            NotificationCenter.default.addObserver(self, selector: #selector(selectionMoved(_:)),
                                                    name: NSTextView.didChangeSelectionNotification, object: nil)
        }
        textControls[ObjectIdentifier(node)] = TextEditing(node)
    }

    func forgetTextControl(_ node: Node) {
        let id = ObjectIdentifier(node)
        guard textControls.removeValue(forKey: id) != nil else { return }
        dirtyText.remove(id)
        if textControls.isEmpty {
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        }
    }

    func textEditing(_ node: Node) -> TextEditing? { textControls[ObjectIdentifier(node)] }

    func updateText(_ node: Node) {
        if turnQueue.applying {
            dirtyText.insert(ObjectIdentifier(node))
        } else {
            textEditing(node)?.reconcile()
        }
    }

    func reconcileText() {
        guard !dirtyText.isEmpty else { return }
        let dirty = dirtyText
        dirtyText.removeAll()
        for id in dirty { textControls[id]?.reconcile() }
    }

    func dispatchText(_ kind: String, at node: Node, text: String) {
        let id = ObjectIdentifier(node)
        dirtyText.insert(id)
        dispatch(kind, at: node, text: text)
        // A node without a listener runs no turn to flush the edit.
        if dirtyText.remove(id) != nil { textControls[id]?.reconcile() }
    }

    private func fieldChange(_ note: Notification) -> TextEditing? {
        guard let view = note.object as? NSView, let node = byView[ObjectIdentifier(view)] else { return nil }
        return textEditing(node)
    }

    @objc private func selectionMoved(_ note: Notification) {
        guard let editor = note.object as? NSTextView else { return }
        let source = (editor.isFieldEditor ? editor.delegate as? NSView : editor) ?? editor
        guard let node = byView[ObjectIdentifier(source)] else { return }
        textEditing(node)?.selected(editor, host: self)
    }

    func controlTextDidBeginEditing(_ note: Notification) { fieldChange(note)?.begin() }
    func controlTextDidChange(_ note: Notification) {
        if !tokenEditingChanged(note, ending: false) { fieldChange(note)?.changed(host: self) }
    }

    func controlTextDidEndEditing(_ note: Notification) {
        if !tokenEditingChanged(note, ending: true) { fieldChange(note)?.end(host: self) }
    }
}

extension Host: NSTextViewDelegate {
    func textDidChange(_ note: Notification) {
        guard let view = note.object as? NSTextView, let node = byView[ObjectIdentifier(view)] else { return }
        textEditing(node)?.changed(host: self)
    }
}
