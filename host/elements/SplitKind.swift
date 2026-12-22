import AppKit
import HostCore

@MainActor
final class SplitKind: ElementHandler, ElementKind {
    static let names = ["ui-split"]

    func stackPlacement(_ n: Node) -> StackPlacement { .constraints }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        n.view == nil ? .content : .flexible
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let split = SplitBox()
        split.handlesCollapse = { [weak host, weak n, weak split] in
            guard let host, let n, let split, !host.turnQueue.applying, host.canTurn() else { return false }
            return host.byView[ObjectIdentifier(split)] === n && n.listeners["collapse"] != nil
        }
        split.onCollapse = { [weak host, weak n] state in
            guard let host, let n else { return }
            host.dispatch("collapse", at: n, text: state.rawValue)
        }
        host.markChildren(n)
        return split
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let split = n.view as? SplitBox else { return false }
        switch name {
        case "axis", "divider", "opening-primary", "min-primary", "min-secondary", "remember", "collapsed":
            if name == "collapsed", let state = SplitCollapse(rawValue: value ?? "expanded"), split.wants != state {
                let owner = host.controlWindow(of: n)
                // Preserve the old responder order before hiding the pane.
                switch state {
                case .first: owner.focusWillChange(in: split.arrangedSubviews[0])
                case .second: owner.focusWillChange(in: split.arrangedSubviews[1])
                case .expanded: owner.loopDirty = true
                }
            }
            split.setAttribute(name, value, inSpec: host.specSteps != nil)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let split = n.view as? SplitBox, host.byView[ObjectIdentifier(split)] === n else { return }
        let children = n.children.filter(\.isLayoutSlot)
        guard children.count == 2 else {
            fatal("ui-split: expected exactly 2 element children, got \(children.count)")
        }
        split.hold(host.shownView(children[0]), host.shownView(children[1]))
    }
}
