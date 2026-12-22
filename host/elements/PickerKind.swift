import AppKit
import HostCore

@MainActor
final class PickerKind: ElementHandler, ElementKind {
    static let names = ["ui-date-picker", "ui-time-picker"]

    func make(_ n: Node) -> NSView? {
        let picker = CivilPicker.make(showsDate: n.name == "ui-date-picker")
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        return picker
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let picker = n.view as? CivilPicker else { return false }
        switch name {
        case "style":
            picker.setStyle(value)
            picker.applyValue(n.attrs)
        case "precision" where !picker.showsDate:
            picker.setPrecision(value)
            picker.applyValue(n.attrs)
        case "min" where picker.showsDate, "max" where picker.showsDate, "value":
            picker.applyValue(n.attrs)
        case "size":
            host.applyControlSize(picker, value)
        case "enabled":
            host.applyControlEnabled(picker, n, value)
        case "label":
            host.applyControlLabel(picker, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func pickerChanged(_ sender: CivilPicker) {
        guard let host else { return }
        guard let node = host.byView[ObjectIdentifier(sender)],
              !host.turnQueue.applying, let payload = sender.change(node.attrs) else { return }
        host.dispatch("change", at: node, text: payload)
    }
}
