import AppKit
import HostCore

@MainActor
final class LabeledKind: ElementHandler, ElementKind {
    static let names = ["ui-labeled"]

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        .stack(of: n)
    }

    func make(_ n: Node) -> NSView? {
        return Stack()
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let stack = n.view as? Stack else { return false }
        switch name {
        case "placement":
            host.configureLabelPlacement(stack, value)
            host.markChildren(n)
        case "spacing", "padding", "align", "distribution":
            host.configure(stack, n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let stack = n.view as? Stack else { return }
        host.arrange(stack, n)
        host.linkControlTitle(n)
    }
}

extension Host {
    func linkControlTitle(_ owner: Node) {
        guard let children = owner.labeledChildren,
              let label = children.label.view as? NSTextField,
              let control = children.control.controlAccessibilityView else {
            fatal("ui-labeled: expected a text label and a control")
        }
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        control.setAccessibilityLabel(nil)
        control.setAccessibilityTitleUIElement(label)
        // Some controls expose their cell, or expose both view and cell.
        if let cell = (control as? NSControl)?.cell {
            cell.setAccessibilityLabel(nil)
            cell.setAccessibilityTitleUIElement(label)
        }
        refreshTooltips(around: owner)
    }
}

extension Node {
    var labeledChildren: (label: Node, control: Node)? {
        guard name == "ui-labeled" else { return nil }
        let views = children.filter(\.isLayoutSlot)
        guard views.count == 2, views[0].name == "ui-text" else { return nil }
        return (views[0], views[1])
    }

    /// The document view owns the accessibility role and value of a text area.
    var controlAccessibilityView: NSView? {
        if name == "ui-text-area", let scroll = view as? NSScrollView { return scroll.documentView }
        return view
    }

    /// The normalized control name used in dumps and locators.
    var controlLabel: String {
        if let labeled = parent?.labeledChildren, labeled.control === self { return labeled.label.textContent }
        return attrs["label"] ?? ""
    }
}
