import AppKit

@MainActor
final class DisclosureKind: ElementHandler, ElementKind {
    static let names = ["ui-disclosure"]

    func make(_ n: Node) -> NSView? {
        let triangle = InputButton(title: "", target: self, action: #selector(toggled(_:)))
        triangle.setButtonType(.pushOnPushOff)
        triangle.bezelStyle = .disclosure
        // AppKit draws this bezel but does not expose it to accessibility.
        triangle.setAccessibilityElement(true)
        triangle.setAccessibilityRole(.disclosureTriangle)
        return triangle
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        switch name {
        case "checked":
            host.setChecked(button, value, mixed: false)
            let checked = button.state == .on
            button.setAccessibilityExpanded(checked)
            button.setAccessibilityValue(NSNumber(value: checked))
        case "label": button.setAccessibilityLabel(value)
        default: return host.applyButton(button, n, name, value)
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func toggled(_ sender: NSButton) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)] else { return }
        let next = sender.state == .on
        host.setChecked(sender, n.attrs["checked"], mixed: false)
        host.dispatch("change", at: n, flag: next)
    }
}
