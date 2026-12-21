import AppKit

@MainActor
final class InputSwitch: NSSwitch {
    override func keyDown(with event: NSEvent) {
        retainHorizontalGesture(event)
        super.keyDown(with: event)
    }
}

@MainActor
final class SwitchKind: ElementHandler, ElementKind {
    static let names = ["ui-switch"]

    func make(_ n: Node) -> NSView? {
        let toggle = InputSwitch()
        toggle.target = self
        toggle.action = #selector(switched(_:))
        return toggle
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let toggle = n.view as? NSSwitch else { return false }
        switch name {
        case "checked":
            toggle.state = host.checkValue(value)
        case "label":
            toggle.setAccessibilityLabel(Host.controlLabel(value))
        case "size":
            host.applyControlSize(toggle, value, font: false)
        case "enabled":
            host.applyControlEnabled(toggle, n, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func switched(_ sender: NSSwitch) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(sender)], sender.isEnabled else { return }
        let next = sender.state == .on
        sender.state = host.checkValue(n.attrs["checked"])
        host.dispatch("change", at: n, flag: next)
    }
}
