import AppKit
import HostCore

@MainActor
final class SplitKind: ElementHandler, ElementKind {
    static let names = ["ui-split"]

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
        split.onResize = { [weak host, weak n] in
            guard let host, let item = n?.item else { return }
            item.changedInside()
            // Inside a pass of the page, the page places the panes next.
            if !host.layingOut { item.placeAgain(Host.applyFrame) }
        }
        host.markChildren(n)
        return split
    }

    func layout(_ n: Node, _ item: LayoutItem) {
        guard let split = n.view as? SplitBox else { return }
        item.growsDown = true
        item.squeeze = .scroll
        item.content = .container(LayoutSplit(
            vertical: !split.isVertical, minimums: split.minimums, divider: Double(split.dividerThickness),
            panes: { [weak split] in split?.paneSizes ?? [] },
            cuts: { [weak split] pane, mustCut in split?.cut(pane, mustCut) }
        ))
    }

    func isPaintOnly(_ attr: String) -> Bool { attr == "divider-tint" }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let split = n.view as? SplitBox else { return false }
        switch name {
        case "divider-tint": split.dividerTint = Host.tint(value)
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
            split.setAttribute(name, value)
            if let item = n.item { layout(n, item) }
            host.sizeChanged(n)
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
        let panes = children.map(host.layoutChild)
        split.hold(panes[0]?.view, panes[1]?.view)
        n.item?.hold(panes.map { $0?.item ?? LayoutItem(.leaf { _ in LayoutAnswer() }) })
    }
}
