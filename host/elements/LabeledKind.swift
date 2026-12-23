import AppKit
import HostCore

@MainActor
final class LabeledKind: ElementHandler, ElementKind {
    static let names = ["ui-labeled"]

    func make(_ n: Node) -> NSView? { Stack(.horizontal) }

    func layout(_ n: Node, _ item: LayoutItem) { applyRule(n) }

    private func applyRule(_ n: Node) {
        guard let host, let stack = n.view as? Stack else { return }
        switch n.attrs["placement"] ?? "leading" {
        case "above":
            stack.orientation = .vertical
            n.item?.content = .stack(host.stackRule(n, vertical: true, spacing: "4"))
        case "leading":
            stack.orientation = .horizontal
            n.item?.content = .stack(host.stackRule(n, vertical: false, align: "first-baseline"))
        default:
            fatal("ui-labeled: placement must be above or leading")
        }
        host.sizeChanged(n)
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "placement", "spacing", "padding", "align", "distribution":
            applyRule(n)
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
