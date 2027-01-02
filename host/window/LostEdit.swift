// The text of an edit whose element the page removed.

import AppKit
import HostCore

/// A person types in a label, and the page takes the label away, for example
/// because a job deleted its row. No handler is left that could take the text.
/// So the window shows it in a sheet, in which the person goes on typing, until
/// they copy or discard it. The sheet is made of the nodes that the page's own
/// sheets have, without engine ids, so it waits its turn and is driven as they are.
@MainActor
final class LostEdit {
    enum Words: String {
        case row = "The row that you were editing is no longer in the list."
        case label = "The text that you were editing is no longer in the window."
        case field = "Your text"
        case copy = "Copy Text"
        case discard = "Discard"
        case copyOvertaken = "The clipboard changed before copying finished. Click Copy Text to try again."
        case copyFailed = "Couldn’t copy to the clipboard. Try again, or select the text and press Command-C."
    }

    let draft: EditableLabel.DraftSnapshot
    let title: Words
    fileprivate weak var owner: WindowHost?
    fileprivate var needsFocus = true
    fileprivate(set) var sheet: Node?
    fileprivate var content: Node?
    fileprivate var buttons: Node?
    fileprivate var feedback: Node?
    fileprivate var area: Node?
    fileprivate var copy: Node?
    fileprivate var discard: Node?

    init(_ draft: EditableLabel.DraftSnapshot, title: Words, in owner: WindowHost?) {
        self.draft = draft
        self.title = title
        self.owner = owner
    }

    fileprivate func build() -> Node {
        let area = Self.element("ui-text-area", ["label": Words.field.rawValue, "value": draft.text, "width": "fixed:420", "height": "fixed:96"])
        let copy = Self.button(.copy, role: "normal"), discard = Self.button(.discard, role: "destructive")
        let buttons = Self.element("ui-hstack", ["spacing": "8"], [Self.element("ui-spacer"), discard, copy])
        let content = Self.element("ui-vstack", ["spacing": "12", "align": "fill"], [Self.element("ui-text", [:], [Self.text(title.rawValue)]), area, buttons])
        let sheet = Self.element("ui-sheet", ["label": title.rawValue], [content])
        (self.sheet, self.content, self.buttons, self.area, self.copy, self.discard) = (sheet, content, buttons, area, copy, discard)
        return sheet
    }

    private static func button(_ title: Words, role: String) -> Node {
        element("ui-button", ["role": role], [text(title.rawValue)])
    }

    static func text(_ value: String) -> Node {
        let node = Node(.text)
        node.text = value
        return node
    }

    static func element(_ name: String, _ attrs: [String: String] = [:], _ children: [Node] = []) -> Node {
        let node = Node(.element(name))
        node.attrs = attrs
        for child in children { node.append(child) }
        return node
    }

    /// Whether a label of this row or one below it is in a row of a list.
    static func isInRow(_ node: Node?) -> Bool {
        var cursor = node
        while let current = cursor, current.name != "ui-row", current.name != "ui-outline-row" { cursor = current.parent }
        return cursor != nil
    }

    fileprivate var editor: NSTextView? { (area?.view as? NSScrollView)?.documentView as? NSTextView }
}

extension WindowHost {
    /// Whether the person has text here that nobody took yet.
    var holdsLostEdit: Bool { host?.lostEdits.contains { $0.owner === self } == true }
}

extension Host {
    /// The page removes a label that a person edits, or whose edit the app has
    /// not heard yet. Called while the batch runs.
    func lostEdit(_ draft: EditableLabel.DraftSnapshot, inRow: Bool, from window: NSWindow?, at control: Node? = nil) {
        guard !turnQueue.retired, canTurn() else { return }
        let owner = self.window(for: window)
        let edit = LostEdit(draft, title: inRow ? .row : .label, in: owner?.sheetOwner ?? owner)
        lostEdits.append(edit)
        leftWith(edit, at: control)
    }

    /// The page removes this part. Nobody is left to hear what the person typed in
    /// a control there, whether the control still holds it or it waits in the queue.
    /// Gives the controls whose edits a sheet shows.
    func keepTyped(under node: Node) -> [Node] {
        var kept: [Node] = []
        var controls = turnQueue.edited.values.compactMap { $0 as? Node }
        for control in windows.flatMap(\.typedIn) {
            if let node = byView[ObjectIdentifier(control)], !controls.contains(where: { $0 === node }) { controls.append(node) }
        }
        for control in controls where control.isInside(node) {
            guard let text = typedText(of: control), !text.isEmpty else { continue }
            kept.append(control)
            lostEdit(.init(finished: text), inRow: LostEdit.isInRow(control), from: control.view?.window, at: control)
        }
        // The app has heard the rest of the text, but not what an input method still
        // composes in it. macOS composes nothing in a secure field.
        for editor in windows.flatMap(\.composing) {
            guard let control = editedNode(of: editor), control.isInside(node), textEditing(control) != nil,
                  control.name != "ui-secure-field" else { continue }
            // Leaving can end the composition with an edit, which has the same text.
            kept.append(control)
            lostEdit(.init(editor), inRow: LostEdit.isInRow(control), from: editor.window, at: control)
        }
        return kept
    }

    private func typedText(of control: Node) -> String? {
        if let picker = control.view as? CivilPicker {
            let value = waits(control) ? control.edits?.shown : control.attrs["value"]
            return picker.typedText(control.attrs, value, waits: waits(control))
        }
        guard control.name == "ui-token-field" else { return nil }
        var tokens = Host.suggestions(control.edits?.shown)
        for old in Host.suggestions(control.edits?.start) {
            if let place = tokens.firstIndex(where: { TokenField.sameToken($0, old) }) { tokens.remove(at: place) }
        }
        if let field = control.view as? TokenField {
            tokens += field.leave(heard: hearing.flatMap { $0.control === control ? $0.text : nil })
        }
        return tokens.joined(separator: ", ")
    }

    /// The label whose commit `event` was, if it is in the part of the page
    /// that leaves with `node`. The label of a row from a template has no
    /// engine id, and that of a tile out of sight has no view.
    func committedLabel(of event: QueuedEvent, under node: Node) -> Node? {
        if node.name == "ui-editable-text",
           node.listeners["commit"]?.handler == event.handler || node.listeners["edit-departure"]?.handler == event.handler {
            return node
        }
        for child in node.children where child.id == nil {
            if let label = committedLabel(of: event, under: child) { return label }
        }
        return nil
    }

    /// The window of the sheet closes. Another window shows the text.
    func lostEditSheetLeaves(_ sheet: Node) {
        guard let index = lostEdits.firstIndex(where: { $0.sheet === sheet }) else { return }
        let old = lostEdits.remove(at: index)
        guard !turnQueue.retired, let editor = old.editor else { return }
        lostEdits.append(LostEdit(.init(editor), title: old.title, in: nil))
    }

    /// The page closed its last window, which would end the app before the person has the
    /// text. So a window that nobody sees holds the sheet, which then stands alone.
    private func openLostEditWindow() {
        guard lostEditWindow == nil, launched, hasNoWindow, !lifecycle.windowClosed,
              let parent = isMultiWindow ? root.children.first(where: { $0.name == "ui-windows" }) : root else { return }
        let node = LostEdit.element("ui-window", ["title": Menus.appName, "visibility": "hidden"])
        node.listeners["close-request"] = (0, 0, 0)
        lostEditWindow = node
        parent.append(node)
        if isMultiWindow { openDocument(node) }
        updateWindowDeclaration()
        // The app can be behind another one, where nobody sees the sheet.
        callForPerson?()
    }

    /// The person has the text, or the page has a window again.
    func closeLostEditWindow() {
        guard let node = lostEditWindow else { return }
        lostEditWindow = nil
        remove(node)
    }

    func openLostEdits() {
        guard !turnQueue.applying else { return }
        openLostEditWindow()
        for edit in lostEdits where edit.sheet == nil {
            let known = edit.owner.flatMap { owner in documentWindows.first { $0 === owner } }
            // The app ends when its last window has closed. Without a window on the
            // screen the text waits for one, unless the app is to quit.
            guard let owner = known.flatMap({ $0.isPresented ? $0 : nil }) ?? activeWindow.map({ $0.sheetOwner ?? $0 })
                    ?? (lostEditsStandAlone || lostEditWindow != nil ? known ?? documentWindows.first : nil),
                  let page = owner.declarationNode ?? (declaredWindowGeneration == 0 ? owner.root : nil) else { continue }
            edit.owner = owner
            let sheet = edit.build()
            page.append(sheet)
            sheet.walk(mountPresentationNode)
            sheet.sheetWindow?.standsAlone = !owner.isPresented || lostEditWindow != nil
            sheet.walk { node in
                makeView(node)
                node.attrs.forEach { applyAttr(node, $0.key, $0.value) }
                markChildren(node)
            }
            markChildren(page, changed: sheet)
            updateEdited(owner, owner.declarationNode)
            // Return and Space belong to the text, and Command-C copies the selection.
            // Command-Return copies the whole text without colliding with Show Colors (Command-Shift-C).
            // Escape stays unbound so it never discards unsaved edits or overwrites the clipboard.
            for (node, key) in [(edit.discard, "d"), (edit.copy, "\r")] {
                guard let button = node?.view as? NSButton else { continue }
                button.keyEquivalent = key
                button.keyEquivalentModifierMask = .command
            }
        }
    }

    /// The sheet has been laid out, so its text can take the keys.
    func focusLostEdits() {
        for edit in lostEdits where edit.needsFocus {
            guard let area = edit.area, let content = edit.sheet?.sheetWindow, let editor = edit.editor else { continue }
            edit.needsFocus = false
            content.focus(area)
            edit.draft.restore(in: editor)
        }
    }

    /// What happens in the sheet is for the host. False for any other element.
    func answersLostEdit(_ type: String, at target: Node, text: String) -> Bool {
        guard target.id == nil, let edit = lostEdits.first(where: { $0.area === target || $0.copy === target || $0.discard === target }) else { return false }
        if type == "input" { target.attrs["value"] = text }
        guard type == "click", let sheet = edit.sheet, let editor = edit.editor else { return true }
        if edit.copy === target {
            // The sheet has the only copy.
            switch clipboard.put([editor.string as NSString], for: clipboard.ask()) {
            case .written: break
            case .overtaken:
                showLostEditFeedback(LostEdit.Words.copyOvertaken.rawValue, in: edit)
                return true
            case .refused:
                showLostEditFeedback(LostEdit.Words.copyFailed.rawValue, in: edit)
                return true
            }
        }
        lostEdits.removeAll { $0 === edit }
        remove(sheet)
        if let owner = edit.owner { updateEdited(owner, owner.declarationNode) }
        if lostEdits.isEmpty { closeLostEditWindow() }
        if !turnQueue.applying { sync() }
        return true
    }

    private func showLostEditFeedback(_ message: String, in edit: LostEdit) {
        guard let content = edit.content else { return }
        if let feedback = edit.feedback, let text = feedback.children.first {
            text.text = message
            markChildren(feedback)
        } else {
            let feedback = LostEdit.element("ui-text", ["color": "red", "text-style": "footnote", "overflow": "wrap"], [LostEdit.text(message)])
            if let buttons = edit.buttons { content.insert(feedback, before: buttons) } else { content.append(feedback) }
            edit.feedback = feedback
            makeView(feedback)
            feedback.attrs.forEach { applyAttr(feedback, $0.key, $0.value) }
            markChildren(feedback)
            markChildren(content, changed: feedback)
        }
        if let window = edit.sheet?.sheetWindow?.window {
            WindowHost.postAnnouncement(message, politeness: .assertive, to: window)
        }
        if !turnQueue.applying { sync() }
    }

    /// The keys of the sheet's buttons go before those of the app's menus.
    func lostEditHears(_ event: NSEvent, in content: WindowHost) -> Bool {
        event.type == .keyDown && lostEdits.contains { $0.sheet?.sheetWindow === content } && content.window.performKeyEquivalent(with: event)
    }

    /// A quit ends nothing while the person has such a text, as long as a
    /// window is left to show it.
    func lostEditKeepsApp() -> Bool {
        showMissedKeys()
        guard !lostEdits.isEmpty, !lifecycle.windowClosed,
              let owner = documentWindows.first(where: \.holdsLostEdit) ?? documentWindows.first else { return false }
        if activeWindow == nil {
            lostEditsStandAlone = true
            sync()
            lostEditsStandAlone = false
            callForPerson?()
        } else {
            showWhatKeepsApp(owner.isPresented ? owner : activeWindow ?? owner)
        }
        return true
    }
}
