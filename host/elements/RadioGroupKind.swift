import AppKit
import HostCore

@MainActor
final class RadioGroupKind: ElementHandler, ElementKind {
    static let names = ["ui-radio-group"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let group = RadioGroup(frame: .zero)
        group.kind = self
        return group
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let group = n.view as? RadioGroup else { return false }
        switch name {
        case "choices":
            host.controlWindow(of: n).loopDirty = true
            host.applyChoices(n, group)
            host.applyAttr(n, "size", n.attrs["size"])
            host.applyAttr(n, "enabled", n.attrs["enabled"])
            host.applyAttr(n, "tint", n.attrs["tint"])
            group.keepFocus()
        case "direction":
            switch value ?? "vertical" {
            case "vertical":
                group.vertical = true
            case "horizontal":
                group.vertical = false
            case let other: fatal("radio group direction \(other) is not vertical or horizontal")
            }
        case "size":
            let size = Host.controlSize(value ?? "regular")
            let font = host.fonts(of: n).font(.systemFont(ofSize: NSFont.systemFontSize(for: size)))
            for button in group.buttons {
                button.controlSize = size
                button.font = font
            }
            group.needsLayout = true
        case "enabled":
            let enabled = host.controlEnabled(value)
            if enabled { host.controlWindow(of: n).loopDirty = true }
            else { host.controlWindow(of: n).focusWillChange(in: group) }
            group.setAccessibilityEnabled(enabled)
            for button in group.buttons { button.isEnabled = enabled }
        case "value":
            host.applyChoice(group, value)
            host.controlWindow(of: n).loopDirty = true
        case "tint":
            let tint = Host.tint(value)
            for button in group.buttons { button.tint = tint }
        case "label": group.setAccessibilityLabel(Host.controlLabel(value))
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let group = n.view as? RadioGroup else { return }
        for button in group.buttons {
            button.action = nil
            button.target = nil
        }
    }

    func willRemove(_ button: RadioButton, from group: RadioGroup) {
        guard let host, let n = host.byView[ObjectIdentifier(group)] else { return }
        host.controlWindow(of: n).focusWillChange(in: button)
    }

    @objc func radioChanged(_ sender: RadioButton) {
        guard let host else { return }
        guard sender.isEnabled, let group = sender.group, let n = host.byView[ObjectIdentifier(group)],
              let index = group.buttons.firstIndex(where: { $0 === sender }) else { return }
        host.choose(n, group.offered[index])
    }
}
