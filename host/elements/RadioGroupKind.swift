import AppKit
import HostCore

@MainActor
final class RadioGroupKind: ElementHandler, ElementKind {
    static let names = ["ui-radio-group"]

    func make(_ n: Node) -> NSView? {
        return RadioGroup(frame: .zero)
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let group = n.view as? RadioGroup else { return false }
        switch name {
        case "choices":
            host.controlWindow(of: n).focusWillChange(in: group)
            group.setChoices(Host.choices(value), target: self, action: #selector(radioChanged(_:)))
            host.applyAttr(n, "size", n.attrs["size"])
            host.applyAttr(n, "enabled", n.attrs["enabled"])
            group.select(n.attrs["value"])
        case "direction":
            switch value ?? "vertical" {
            case "vertical":
                group.orientation = .vertical
                group.alignment = .leading
            case "horizontal":
                group.orientation = .horizontal
                group.alignment = .firstBaseline
            case let other: fatal("radio group direction \(other) is not vertical or horizontal")
            }
        case "size":
            let size = Host.controlSize(value ?? "regular")
            for button in group.buttons {
                button.controlSize = size
                button.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
            }
        case "enabled":
            let enabled = host.controlEnabled(value)
            if enabled { host.controlWindow(of: n).loopDirty = true }
            else { host.controlWindow(of: n).focusWillChange(in: group) }
            group.setAccessibilityEnabled(enabled)
            for button in group.buttons { button.isEnabled = enabled }
        case "value":
            group.select(value)
            host.controlWindow(of: n).loopDirty = true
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

    @objc func radioChanged(_ sender: RadioButton) {
        guard let host else { return }
        guard sender.isEnabled, let group = sender.group, let n = host.byView[ObjectIdentifier(group)],
              let index = group.buttons.firstIndex(where: { $0 === sender }) else { return }
        group.select(n.attrs["value"])
        host.dispatch("change", at: n, text: String(index))
    }
}
