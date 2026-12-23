import AppKit
import HostCore

extension Node: EditedControl {
    func value(of attr: String) -> String? { attrs[attr] }
}

/// What the person does to a control has its own turn, and can wait for it. The
/// control shows it at once.
extension Host {
    /// What the control shows: the app's value with the edits that wait.
    func shown(_ n: Node, _ attr: String) -> String? {
        guard let edits = n.edits, edits.attr == attr else { return n.attrs[attr] }
        return edits.shown
    }

    /// Whether the person did something to the control that waits for its turn.
    func waits(_ n: Node) -> Bool { n.edits?.isEmpty == false }

    /// The turn of an edit begins with the value that comes of it. A listener
    /// with the `edited` policy belongs to `Engine.attr_edited`: the engine
    /// takes that as the value that it last sent, and so does the node.
    func beginEdit(_ edit: ControlEdit, _ value: String, handler: UInt32) {
        guard let node = edit.control as? Node else { return }
        if node.listeners.values.contains(where: { $0.handler == handler && $0.policies & Self.editedPolicy != 0 }) {
            node.attrs[edit.attr] = value
        }
        node.edits?.rebase(value)
        touch(node, hadTurn: true)
    }

    private func touch(_ n: Node, hadTurn: Bool) {
        guard let edits = n.edits else { return }
        if hadTurn { edits.hadTurn = true }
        guard !edits.isTouched else { return }
        edits.isTouched = true
        touchedControls.append(n)
    }

    /// The turn that runs can leave the control with another value to show.
    func settling(_ n: Node, hadTurn: Bool = false) {
        touch(n, hadTurn: hadTurn)
        if !turnQueue.applying { settleControls() }
    }

    /// The end of a turn. A control with more edits waiting shows them once,
    /// however many have their turns before AppKit goes on.
    func settleControls() {
        guard !touchedControls.isEmpty else { return }
        let controls = touchedControls
        touchedControls.removeAll()
        for node in controls {
            guard let edits = node.edits else { continue }
            edits.isTouched = false
            if let attr = edits.attr { edits.rebase(node.attrs[attr]) }
            if !waits(node) {
                show(node)
            } else if !edits.isLate {
                edits.isLate = true
                lateControls.append(node)
            }
        }
        if !isDraining { showLateControls() }
    }

    func showLateControls() {
        guard !lateControls.isEmpty else { return }
        let controls = lateControls
        lateControls.removeAll()
        for node in controls where node.edits?.isLate == true { show(node) }
    }

    private func show(_ node: Node) {
        guard let edits = node.edits else { return }
        let hadTurn = edits.hadTurn
        edits.isLate = false
        edits.hadTurn = false
        if let field = node.view as? TokenField { field.settle(node: node, host: self, edited: hadTurn) }
        if edits.isEmpty, !edits.isTouched, node.edits === edits { node.edits = nil }
    }
}
