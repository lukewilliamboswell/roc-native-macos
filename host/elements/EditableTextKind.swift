import AppKit

@MainActor
final class EditableTextKind: ElementHandler, ElementKind {
    static let names = ["ui-editable-text"]

    func takesFont(_ n: Node) -> Bool { true }
    func applyFont(_ n: Node) { _ = set(n, "design", n.attrs["design"]) }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let field = EditableLabel(labelWithString: "")
        host.setOverflow(field, "truncate-tail")
        field.connect(host: host, node: n)
        return field
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "color", "background", "tint", "substitutions", "label", "invalid": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let field = n.view as? EditableLabel else { return false }
        switch name {
        case "value": field.write(value ?? "")
        case "editing": field.setEditingMode(value ?? "editable")
        case "size":
            field.font = Host.textFont(n.attrs, in: host.fonts(of: n))
            host.applyControlSize(field, n, value, font: false)
        case "background": field.ground = value.map(Host.color)
        case "tint": field.editorTint = Host.tint(value)
        case "substitutions": field.keepTyped(TextChecks.isOff(value))
        case "enabled": host.applyControlEnabled(field, n, value)
        case "invalid": break // Read only after the Return handler's turn.
        default: return host.applyTextLook(field, n, name, value)
        }
        return true
    }

    func detach(_ n: Node) {
        guard let field = n.view as? EditableLabel else { return }
        field.end(cancelled: true)
        field.delegate = nil
    }
}
