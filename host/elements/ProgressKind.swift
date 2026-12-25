import AppKit
import HostCore

@MainActor
final class ProgressKind: ElementHandler, ElementKind {
    static let names = ["ui-progress", "ui-spinner"]

    func make(_ n: Node) -> NSView? {
        ProgressIndicator(style: n.name == "ui-spinner" ? .spinning : .bar)
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "progress", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let indicator = n.view as? ProgressIndicator else { return false }
        switch name {
        case "progress":
            let word = value ?? "idle"
            guard let state = TaskProgress(indicatorWord: word) else {
                fatal("\(n.name ?? "progress"): invalid progress \(Host.quote(word))")
            }
            indicator.apply(state)
        case "label":
            indicator.setAccessibilityLabel(Host.controlLabel(value))
        case "tint": indicator.tint = Host.tint(value)
        case "size":
            indicator.controlSize = Host.controlSize(value ?? "regular")
        default: return false
        }
        return true
    }
}
