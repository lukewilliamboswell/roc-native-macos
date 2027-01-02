// The focus of a control that the page takes away and builds again.

import AppKit
import HostCore

/// A part of the page that a batch removes, and what it puts in the same place.
@MainActor
final class RebuiltPart {
    fileprivate let parent: Node
    fileprivate var removed: [Node] = []
    fileprivate var arrived: [Node] = []
    private var before: Node?
    fileprivate var left: LeftFocus?

    fileprivate init(in parent: Node) { self.parent = parent }

    /// The parts of a page have an anchor behind them, so all of one part goes in front of the same node.
    fileprivate func takes(_ node: Node, before: Node?) -> Bool {
        guard arrived.isEmpty || before === self.before else { return false }
        self.before = before
        arrived.append(node)
        return true
    }
}

/// A control that had the keyboard when the page removed it.
@MainActor
final class LeftFocus {
    fileprivate let control: Node
    fileprivate let view: NSView
    fileprivate let window: NSWindow
    fileprivate let owner: WindowHost
    fileprivate let isEditing: Bool
    fileprivate let selection: NSRange?
    fileprivate let composition: EditableLabel.DraftSnapshot?
    fileprivate let missedKeys: MissedKeys
    /// The control that got the same `focus_name` since.
    fileprivate var named: Node?
    fileprivate var lost: [LostEdit] = []

    fileprivate init(_ control: Node, _ view: NSView, in window: NSWindow, of owner: WindowHost) {
        (self.control, self.view, self.window, self.owner) = (control, view, window, owner)
        let editor = (view as? NSTextField)?.currentEditor() as? NSTextView ?? view as? NSTextView
        isEditing = (view as? EditableLabel)?.editing == true
        // The focus can leave again before it has come to the control, as under a sheet.
        let landing = owner.landing.flatMap { $0.control === control ? $0 : nil }
        selection = landing?.selection ?? editor?.selectedRange()
        composition = landing?.composition ?? editor.flatMap { $0.hasMarkedText() ? .init($0) : nil }
        missedKeys = MissedKeys(of: control, editor)
    }

    fileprivate var name: String? { control.focusName }
}

/// The control that takes over, until the layout has given it a place.
@MainActor
struct FocusLanding {
    fileprivate let control: Node
    fileprivate let view: NSView
    fileprivate let window: NSWindow
    /// Whether it shows the text that the old one showed.
    fileprivate let hasText: Bool
    fileprivate let isEditing: Bool
    fileprivate let selection: NSRange?
    fileprivate let composition: EditableLabel.DraftSnapshot?
    fileprivate let lost: [LostEdit]
}

/// What a part of the page says and shows, however it draws that.
@MainActor
private struct PartContent {
    /// A control with the label that a person reads, in it or beside it.
    struct Control: Hashable {
        let job: String
        let label: String
        let state: [String]
    }

    private(set) var controls: [(node: Node, is: Control)] = []
    private var words: Set<String> = []
    /// They take the keyboard too, and can be without a label of their own.
    private static let others: Set<String> = ["ui-text-area", "ui-editable-text", "ui-radio-group", "ui-list", "ui-outline", "ui-tiles", "ui-split"]

    init(_ roots: [Node]) {
        for root in roots { add(root, label: nil) }
        // One look puts the label beside a control, and another in it.
        for control in controls { words.remove(control.is.label) }
    }

    func isSame(as other: PartContent) -> Bool {
        func counts(_ content: PartContent) -> [Control: Int] { content.controls.reduce(into: [:]) { $0[$1.is, default: 0] += 1 } }
        return words == other.words && counts(self) == counts(other)
    }

    /// The only control with this label and use.
    func only(_ like: Control) -> Node? {
        let found = controls.filter { $0.is.job == like.job && $0.is.label == like.label }
        return found.count == 1 ? found[0].node : nil
    }

    /// The nodes of a part that has gone don't know their parents any more.
    private mutating func add(_ node: Node, label: String?) {
        guard let name = node.name else {
            if !node.text.isEmpty { words.insert(node.text) }
            return
        }
        if Menus.elementNames.contains(name) { return }
        var beside: String?
        if Host.controls.contains(name) || Self.others.contains(name) || node.attrs["label"] != nil {
            let state = ["value", "checked", "tokens", "choices", "range"].map { node.attrs[$0] ?? "" }
            let label = label ?? node.attrs["label"] ?? node.attrs["title"] ?? node.textContent
            controls.append((node, Control(job: node.focusJob, label: label, state: state)))
            // These hold other elements.
            if Host.controls.contains(name), name != "ui-disclosure" { return }
        } else {
            for attr in ["label", "title", "text", "value"] {
                if let text = node.attrs[attr], !text.isEmpty { words.insert(text) }
            }
            if name == "ui-labeled" { beside = node.children.first { $0.name == "ui-text" }?.textContent }
        }
        // A list has its rows from the app as they come in sight.
        guard !(node.view is RowContainer) else { return }
        for child in node.children { add(child, label: beside) }
    }
}

private extension Node {
    var focusName: String? { attrs["focus-name"].flatMap { $0.isEmpty ? nil : $0 } }

    /// What a control is for. A setting can be a switch in one look and a checkbox in another.
    var focusJob: String { name == "ui-switch" ? "ui-checkbox" : name ?? "" }

    /// Without a name, a control that destroys something is never taken for another one.
    var isDestructive: Bool { attrs["role"] == "destructive" }

    var ownText: String { attrs["value"] ?? "" }
}

/// The page can remove a control and build it again in one batch, as with another theme. The person
/// goes on in the new one, if it is the same for them: the app gave it the same name, or it is in the
/// part that takes the place of the old one, and that part has the same content. Another record in the
/// same form has other content, and what is typed for one must not come into the other.
extension Host {
    /// Hiding is not replacement, but typing already on its way still belongs to this editor.
    func hideFocus(in node: Node, view: NSView, owner: WindowHost) {
        owner.focusWillChange(in: view)
        guard let held = owner.keyFocus.holder(in: owner) as? NSView, !held.isHiddenOrHasHiddenAncestor,
              held === view || held.isDescendant(of: view),
              let left = focusLeaving(node, in: owner) else { return }
        owner.keyFocus.leave(left.view, left.missedKeys)
    }

    /// Called before the node lets go of its parent.
    func leavesPlace(_ node: Node) {
        guard let parent = node.parent else { return }
        if let part = rebuilding, part.parent === parent, part.arrived.isEmpty {
            // The same part goes on.
        } else {
            endRebuiltPart()
            rebuilding = parent.view is RowContainer ? nil : RebuiltPart(in: parent)
        }
        rebuilding?.removed.append(node)
        guard let owner = window(of: node), let left = focusLeaving(node, in: owner) else { return }
        rebuilding?.left = left
        leftFocus.append(left)
    }

    /// The rows of a list or a template are other rows, whatever their place is.
    func takesPlace(_ node: Node, in parent: Node, before: Node?) {
        guard let part = rebuilding else { return }
        if part.parent !== parent || !part.takes(node, before: before) { endRebuiltPart() }
    }

    private func endRebuiltPart() {
        if let part = rebuilding, part.left != nil { rebuiltParts.append(part) }
        rebuilding = nil
    }

    private func focusLeaving(_ node: Node, in owner: WindowHost) -> LeftFocus? {
        func left(_ view: NSView?, _ window: NSWindow?) -> LeftFocus? {
            guard let view, let window, let control = owner.focusNode(view), control.isInside(node),
                  !leftFocus.contains(where: { $0.control === control }) else { return nil }
            return LeftFocus(control, view, in: window, of: owner)
        }
        if let found = left(owner.keyFocus.holder(in: owner) as? NSView, owner.window) { return found }
        for popover in owner.popovers {
            if let found = left(popover.nativeWindow?.focusResponder, popover.nativeWindow) { return found }
        }
        return nil
    }

    func gotFocusName(_ node: Node) {
        guard !leftFocus.isEmpty, let name = node.focusName else { return }
        for left in leftFocus where left.name == name { left.named = node }
    }

    /// The text that a sheet would show, if no control takes it.
    func leftWith(_ edit: LostEdit, at control: Node?) {
        leftFocus.first { $0.control === control }?.lost.append(edit)
    }

    /// The batch is complete, and the layout has yet to come.
    func passFocusOn() {
        endRebuiltPart()
        let parts = rebuiltParts
        rebuiltParts = []
        let all = leftFocus
        leftFocus = []
        for left in all {
            guard let next = successor(of: left, in: parts.first { $0.left === left }), window(of: next) === left.owner,
                  let view = left.owner.focusView(next) else {
                // A sheet shows the text already, and takes the keys.
                if left.lost.isEmpty { left.owner.keyFocus.leave(left.view, left.missedKeys) }
                continue
            }
            let hasText = left.control.ownText.utf8.elementsEqual(next.ownText.utf8)
            let isKept = next.name == "ui-token-field" || hasText && (textEditing(next) != nil || next.view is EditableLabel)
            if isKept { lostEdits.removeAll { edit in left.lost.contains { $0 === edit } } }
            left.owner.landing = FocusLanding(control: next, view: view, window: left.window, hasText: hasText, isEditing: left.isEditing,
                                              selection: left.selection, composition: left.composition, lost: isKept ? left.lost : [])
            left.owner.keyFocus.passOn(from: left.view, to: view)
            left.owner.waitingFocusFollows(from: left.view, to: view, keepsPlace: hasText)
        }
    }

    private func successor(of left: LeftFocus, in part: RebuiltPart?) -> Node? {
        if left.name != nil { return left.named }
        guard let part, !part.arrived.isEmpty, !left.control.isDestructive else { return nil }
        let old = PartContent(part.removed), new = PartContent(part.arrived)
        guard let control = old.controls.first(where: { $0.node === left.control })?.is, old.only(control) != nil,
              let next = new.only(control), next.focusName == nil, !next.isDestructive, new.isSame(as: old) else { return nil }
        return next
    }
}

extension WindowHost {
    /// The layout has placed the control that took over, and it can have the keyboard.
    func landFocus() {
        guard let landing, focusSheetCount == 0 else { return }
        self.landing = nil
        if landing.window !== window, landing.view.window === landing.window { landing.window.makeFirstResponder(landing.view) }
        guard landing.window === window ? focusResponder === landing.view : landing.window.focusResponder === landing.view else {
            guard let host, !landing.lost.isEmpty else { return }
            host.lostEdits += landing.lost
            host.post { [weak host] in host?.sync() }
            return
        }
        if landing.isEditing, landing.hasText, let label = landing.view as? EditableLabel, label.begin(),
           let draft = landing.lost.first?.draft, let editor = label.editor {
            label.replaceDraft(with: draft.text, range: NSRange(location: 0, length: editor.string.utf16.count))
            return draft.restore(in: editor)
        }
        guard let editor = landing.window.firstResponder as? NSTextView else { return }
        let end = NSRange(location: editor.string.utf16.count, length: 0)
        if landing.view is TokenField {
            for edit in landing.lost where !edit.draft.text.isEmpty { editor.insertText(edit.draft.text, replacementRange: end) }
        } else if landing.hasText, let composition = landing.composition {
            composition.compose(in: editor)
        } else if let draft = landing.lost.last?.draft {
            // The app has not heard of the last edits in the old one.
            editor.insertText(draft.text, replacementRange: NSRange(location: 0, length: end.location))
        } else if landing.control.attrs["selection"] == nil {
            // AppKit selects all of a field that gets the focus, and the next key would replace it.
            let range = landing.hasText ? landing.selection ?? end : end
            let start = min(range.location, end.location)
            editor.setSelectedRange(NSRange(location: start, length: min(range.length, end.location - start)))
        }
    }
}

private extension EditableLabel.DraftSnapshot {
    /// Go on with the composition in a text without it, or in which it replaces what was selected.
    @MainActor func compose(in editor: NSTextView) {
        let old = text as NSString, behind = old.length - NSMaxRange(marked)
        let (before, after) = (old.substring(to: marked.location), old.substring(from: NSMaxRange(marked)))
        var now = editor.string as NSString
        if marked.location + behind > now.length || now.substring(to: marked.location) != before || now.substring(from: now.length - behind) != after {
            // The app has not heard of the edits before the composition.
            editor.insertText(before + after, replacementRange: NSRange(location: 0, length: now.length))
            now = editor.string as NSString
        }
        let inner = NSRange(location: max(0, selection.location - marked.location), length: min(selection.length, marked.length))
        editor.setMarkedText(old.substring(with: marked), selectedRange: inner,
                             replacementRange: NSRange(location: marked.location, length: now.length - behind - marked.location))
    }
}
