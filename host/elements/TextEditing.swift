// Keep the native editor and the app's controlled value in agreement.
import AppKit
import HostCore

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
    private let queue: TurnQueue
    /// Told the shown text and the app's, when the control takes the app's.
    private let wrote: (String, String) -> Void
    private(set) var toldText = ""
    private(set) var toldRange = NSRange(location: 0, length: 0)
    private(set) var waiting = false
    private(set) var applyingHostWrite = false
    /// Whether the selection moved while a text area was in no window.
    private(set) var unseen = false
    /// The focus left during a composition, and AppKit may still store its text.
    private var closing = false
    /// What Undo or Redo left, until the app has it. An input method can start
    /// to compose over it first.
    private var undone: (text: String, range: NSRange?)?
    /// What the app heard since the control last showed the app's text.
    private var unsettled: [String] = []
    private weak var focusedEditor: NSTextView?
    private var selectingItem = false
    private var checkingMark = false

    init(_ node: Node, queue: TurnQueue, wrote: @escaping (String, String) -> Void) {
        self.node = node
        self.queue = queue
        self.wrote = wrote
    }

    var editor: NSTextView? {
        if let field = node.view as? NSTextField { return field.currentEditor() as? NSTextView }
        return (node.view as? NSScrollView)?.documentView as? NSTextView
    }

    private var text: String { editor?.string ?? (node.view as? NSTextField)?.stringValue ?? "" }

    /// Text that an input method composes is no edit until it commits, and
    /// AppKit reports that.
    var composing: Bool { waiting || closing }

    /// The name of an edit that the app hasn't got.
    var unheard: String? { matches(text) ? nil : hasSelection ? "edit" : "input" }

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
        host.afterInput(at: node) { [weak self, weak host] in
            guard let self, let host, host.textEditing(self.node) === self else { return }
            self.reconcile()
        }
    }

    /// The app's value is about a text that the control no longer shows while a
    /// later edit waits. The turn of that edit settles the control.
    func reconcile() {
        guard !applyingHostWrite, !selectingItem, !queue.holdsText(at: node) else { return }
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
        undone = nil
        focusedEditor = active
        let heard = unsettled
        unsettled = []
        guard let active else {
            if let field, !matches(field.stringValue) {
                wrote(field.stringValue, value)
                field.stringValue = value
            }
            return
        }
        let selection = active.selectedRange()
        let oldText = active.string
        let replacing = !matches(oldText)
        if replacing {
            wrote(oldText, value)
            let saved = active.typingAttributes
            // Any other text is the app's own, and Undo can't take that back.
            let corrected = heard.last?.utf8.elementsEqual(oldText.utf8) == true
                && TextCorrection(editor: active, heard: heard).show(value)
            if !corrected {
                active.string = value
                ForgottenSteps.drop(of: active, in: history)
            }
            active.typingAttributes = saved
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
        // Before the layout in a window, the control has no size to scroll in.
        if replacing || selection != target {
            if active.window == nil { unseen = true } else { active.scrollRangeToVisible(target) }
        }
        toldRange = active.selectedRange()
    }

    /// The control leaves, and Undo can't show what a step of it would change.
    func retire() {
        if let editor { ForgottenSteps.drop(of: editor, in: history) }
    }

    /// The history that has the steps of this control.
    fileprivate weak var history: UndoManager?

    /// The app's value waits for the person's edit.
    func wait() { waiting = true }

    /// Scroll to the selection that no window showed, once one has.
    func see() {
        guard unseen, let active = editor, active.window != nil else { return }
        unseen = false
        active.scrollRangeToVisible(active.selectedRange())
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
        closing = true
        host.afterInput(at: node) { [weak self, weak host] in
            self?.closing = false
            guard let self, let host, host.textEditing(self.node) === self else { return }
            // A field can regain focus with the stale cell value before
            // this runs. Leave a newer edit or selection alone.
            if let active = self.editor, !self.waiting, self.matches(active.string) { return }
            host.settle(self)
        }
    }

    /// Commit an edit before applying any value deferred during composition.
    func changed(host: Host, replacement: String? = nil) {
        guard !applyingHostWrite, host.canTurn() else { return }
        host.heard(node)
        let active = editor
        if active?.hasMarkedText() == true {
            composes(host: host)
            return
        }
        let text = replacement ?? self.text
        undone = nil
        guard !matches(text) else {
            if waiting { host.updateText(node) }
            return
        }
        waiting = false
        // The window's editor can come back before the turn of this edit. It
        // needs the app's selection then, as any field that gets the focus.
        focusedEditor = closing ? nil : active
        tell(text, range: active?.selectedRange(), host: host)
    }

    /// The app's value waits, but what the person did before does not. Sending
    /// that must not end the composition.
    private func composes(host: Host) {
        waiting = true
        guard let (text, range) = undone else { return }
        undone = nil
        if !matches(text) { tell(text, range: range, host: host, event: .passing) }
    }

    func undid(_ text: String) { undone = (text, nil) }

    private func tell(_ text: String, range: NSRange?, host: Host, event: Host.EventKind = .action) {
        toldText = text
        unsettled.append(text)
        let range = range ?? NSRange(location: text.utf16.count, length: 0)
        toldRange = range
        if hasSelection {
            let word = ScalarSelection(range: range, in: text).word
            host.dispatchText("edit", at: node, text: word + "\n" + text, edited: text, event: event)
        } else {
            host.dispatchText("input", at: node, text: text, edited: text, event: event)
        }
    }

    /// AppKit may finish cancellation without a text-change callback.
    /// It still announces a selection while the old mark is active. Check
    /// after AppKit returns, when a real commit has already sent its edit.
    private func checkMark(_ active: NSTextView, host: Host) {
        guard !checkingMark else { return }
        checkingMark = true
        host.afterInput(at: node) { [weak self, weak host, weak active] in
            guard let self else { return }
            self.checkingMark = false
            guard let host, let active, self.waiting, self.editor === active,
                  host.textEditing(self.node) === self, !active.hasMarkedText() else { return }
            host.settle(self)
        }
    }

    func selected(_ active: NSTextView, host: Host) {
        guard !applyingHostWrite, host.canTurn(), active === editor else { return }
        if active.hasMarkedText() {
            host.heard(node)
            composes(host: host)
            checkMark(active, host: host)
            return
        }
        // AppKit first announces the new selection of a keystroke. The edit
        // sends both changes together, and `hearText` sends it if AppKit doesn't.
        guard matches(active.string) else {
            if let undone { self.undone = (undone.text, active.selectedRange()) }
            if waiting { checkMark(active, host: host) }
            if !composing { host.expectEdit(of: node) }
            return
        }
        if waiting || (hasSelection && focusedEditor !== active) {
            host.updateText(node)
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
    /// The `edited` bit of a listener's policies.
    static let editedPolicy: UInt32 = 64

    func mountTextControl(_ node: Node) {
        textControls[ObjectIdentifier(node)] = TextEditing(node, queue: turnQueue) { [weak self, weak node] old, new in
            guard let self, let node, window(of: node)?.presses.isEmpty == false else { return }
            follow(TextChange(from: old, to: new), at: node)
        }
    }

    func forgetTextControl(_ node: Node) {
        let id = ObjectIdentifier(node)
        guard let control = textControls.removeValue(forKey: id) else { return }
        control.retire()
        dirtyText.remove(id)
        unseenText.remove(id)
    }

    func textEditing(_ node: Node) -> TextEditing? { textControls[ObjectIdentifier(node)] }

    func updateText(_ node: Node) {
        if turnQueue.applying {
            dirtyText.insert(ObjectIdentifier(node))
        } else if let control = textEditing(node) {
            settle(control)
        }
    }

    func reconcileText() {
        settleControls()
        guard !dirtyText.isEmpty else { return }
        let dirty = dirtyText
        dirtyText.removeAll()
        for id in dirty { if let control = textControls[id] { settle(control) } }
    }

    /// Writing the app's text would lose an edit that it hasn't got. The turn
    /// of that edit settles the control.
    fileprivate func settle(_ control: TextEditing) {
        if holdsEdit(control.node, named: control.unheard) { control.wait() } else { control.reconcile() }
        if control.unseen { unseenText.insert(ObjectIdentifier(control.node)) }
    }

    /// A layout has given the text areas of the windows their sizes.
    func seeText() {
        guard !unseenText.isEmpty else { return }
        unseenText = unseenText.filter { id in
            textControls[id]?.see()
            return textControls[id]?.unseen == true
        }
    }

    func holdsEdit(_ node: Node, named type: @autoclosure () -> String?) -> Bool {
        unheardText.contains { $0 === node } && type() != nil
    }

    /// An edit or a selection. `edited` is the text of an edit.
    func dispatchText(_ kind: String, at node: Node, text: String, edited: String? = nil, event: EventKind = .action) {
        let id = ObjectIdentifier(node)
        dirtyText.insert(id)
        dispatch(kind, at: node, text: text, textInput: TextInput(at: node, edited: edited), event: event)
        // A node without a listener runs no turn to flush the edit. One that
        // waits in the queue flushes it when it runs.
        if !turnQueue.applying, !turnQueue.holdsText(at: node), dirtyText.remove(id) != nil { textControls[id]?.reconcile() }
    }

    /// The turn of an edit begins. A listener with the `edited` policy belongs
    /// to `Engine.attr_edited`: the engine takes the edited text as the value
    /// that it last sent, and so does the node. No value back means accepted.
    /// Without the policy the engine repeats accepted text, and no value back
    /// restores what the node has.
    func recordEdit(_ input: TextInput, handler: UInt32) {
        guard let node = input.node as? Node, textEditing(node) != nil else { return }
        dirtyText.insert(ObjectIdentifier(node))
        if let text = input.edited,
           node.listeners.values.contains(where: { $0.handler == handler && $0.policies & Self.editedPolicy != 0 }) {
            node.attrs["value"] = text
        }
    }

    /// Every change of an editor's text comes through its storage, whoever made
    /// it. A storage off the main thread belongs to no editor.
    @objc nonisolated func textWasStored(_ note: Notification) {
        guard Thread.isMainThread, let storage = note.object as? NSTextStorage else { return }
        nonisolated(unsafe) let edited = storage
        MainActor.assumeIsolated {
            let content = edited.textStorageObserver as? NSTextContentStorage
            let container = content?.textLayoutManagers.first?.textContainer ?? edited.layoutManagers.first?.textContainers.first
            guard let editor = container?.textView, let node = editedNode(of: editor) else { return }
            // A new alignment or direction of the text is a step too.
            let history = editor.undoManager
            if let history {
                textEditing(node)?.history = history
                addStep(of: editor, at: node, to: history, isText: edited.editedMask.contains(.editedCharacters))
            }
            guard edited.editedMask.contains(.editedCharacters) else { return }
            if let control = textEditing(node) {
                // No report follows an Undo, even while an input method is leaving.
                let undone = history.map { $0.isUndoing || $0.isRedoing } ?? false
                guard !control.applyingHostWrite, undone || !control.composing else { return }
                if undone { control.undid(edited.string) }
                expectEdit(of: node)
            } else if let field = node.view as? TokenField, !field.writing {
                // AppKit asks for no new size while an input method composes.
                field.invalidateIntrinsicContentSize()
                expectEdit(of: node)
            }
        }
    }

    /// The app's own text and look are no step of the person's. A correction adds its own.
    private func addStep(of editor: NSTextView, at node: Node, to history: UndoManager, isText: Bool) {
        let isApps = isText ? textEditing(node)?.applyingHostWrite != false : turnQueue.applying
        if !isApps { TextStep.add(editor, to: history) }
    }

    /// AppKit reports most edits at once, and that report takes the node out
    /// again. It reports no Undo or Redo of a TextKit 2 editor. Whatever is
    /// left becomes an edit when AppKit has returned, or before anything that
    /// the person does next.
    func expectEdit(of node: Node) {
        guard !unheardText.contains(where: { $0 === node }) else { return }
        unheardText.append(node)
        hearTextLater()
    }

    func hearTextLater() {
        guard !hearsTextLater else { return }
        hearsTextLater = true
        post { [weak self] in
            self?.hearsTextLater = false
            self?.hearText()
            self?.drain()
        }
    }

    func heard(_ node: Node) {
        if !unheardText.isEmpty { unheardText.removeAll { $0 === node } }
    }

    /// The control leaves the page before the app got its last edit.
    func forgetEdit(of node: Node, named type: @autoclosure () -> String?, in window: WindowHost) {
        guard unheardText.contains(where: { $0 === node }) else { return }
        heard(node)
        if let type = type() { ignore(type, .elementLeft, in: window) }
    }

    /// Every edit takes its place in the queue before the turn of the first
    /// runs. What arrives in that turn then comes after them all.
    ///
    /// This doesn't post itself again for a note that is left, because one that
    /// nothing takes would then keep the main thread busy. The end of a batch
    /// and a token field's correction each see to theirs.
    func hearText() {
        guard !unheardText.isEmpty, !turnQueue.applying, canTurn() else { return }
        let committing = committingDrafts
        committingDrafts = true
        defer { committingDrafts = committing }
        for node in unheardText where unheardText.contains(where: { $0 === node }) {
            if let control = textEditing(node) {
                control.changed(host: self)
            } else if let field = node.view as? TokenField {
                field.changed(node: node, host: self, ending: false)
            } else {
                heard(node)
                ignore("input", .elementLeft, in: window(of: node))
            }
        }
    }

    func editedNode(of editor: NSTextView) -> Node? {
        let source = (editor.isFieldEditor ? editor.delegate as? NSView : editor) ?? editor
        return byView[ObjectIdentifier(source)]
    }

    func fieldChange(_ note: Notification) -> TextEditing? {
        guard let view = note.object as? NSView, let node = byView[ObjectIdentifier(view)] else { return nil }
        return textEditing(node)
    }

    @objc func selectionMoved(_ note: Notification) {
        guard let editor = note.object as? NSTextView else { return }
        guard let node = editedNode(of: editor) else { return }
        textEditing(node)?.selected(editor, host: self)
        (node.view as? TokenField)?.selected(editor, node: node, host: self)
    }
}
