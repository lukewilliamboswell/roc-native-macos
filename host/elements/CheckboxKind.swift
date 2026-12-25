import AppKit

@MainActor
final class CheckboxKind: ElementHandler, ElementKind {
    static let names = ["ui-checkbox"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        return InputButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        if name == "checked" {
            host.setChecked(button, value, mixed: true)
            return true
        }
        if name == "tint" {
            (button as? InputButton)?.tint = Host.tint(value)
            return true
        }
        return host.applyButton(button, n, name, value)
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func toggled(_ sender: NSButton) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)] else { return }
        host.flip(n)
    }
}
