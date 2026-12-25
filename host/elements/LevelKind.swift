import AppKit

@MainActor
final class LevelKind: ElementHandler, ElementKind {
    static let names = ["ui-level"]

    func make(_ n: Node) -> NSView? {
        let level = InputLevelIndicator()
        level.levelIndicatorStyle = .continuousCapacity
        level.isEditable = false
        level.focusRingType = .exterior
        level.setAccessibilityElement(true)
        level.setAccessibilityRole(.levelIndicator)
        level.target = self
        level.action = #selector(levelChanged(_:))
        return level
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "value", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let level = n.view as? InputLevelIndicator else { return false }
        switch name {
        case "range", "value", "warning", "critical", "editable", "style":
            host.applyLevel(level, n, attribute: name)
        case "tint": level.fillColor = Host.tint(value)
        case "size":
            host.applyControlSize(level, n, value, font: false)
        case "enabled":
            host.applyControlEnabled(level, n, value)
        case "label":
            host.applyControlLabel(level, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func levelChanged(_ sender: InputLevelIndicator) {
        guard let host else { return }
        let chosen = sender.chosenValue()
        _ = host.setLevel(sender) { $0.clamped(chosen) }
    }
}
