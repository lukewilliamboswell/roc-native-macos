import AppKit

@MainActor
final class TextAreaKind: ElementHandler, ElementKind, NSTextViewDelegate {
    static let names = ["ui-text-area"]

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        if let text = scroll.documentView as? NSTextView {
            text.isRichText = false
            text.allowsUndo = true
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.textContainerInset = NSSize(width: 4, height: 6)
            text.delegate = self
            host.byView[ObjectIdentifier(text)] = n
        }
        return scroll
    }

    func attach(_ n: Node) {
        guard let host else { return }
        host.mountTextControl(n)
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let scroll = n.view as? NSScrollView else { return false }
        switch name {
        case "value":
            host.updateText(n)
        case "design":
            let size = NSFont.systemFontSize
            (scroll.documentView as? NSTextView)?.font = (value ?? "proportional") == "proportional"
                ? .systemFont(ofSize: size) : .monospacedSystemFont(ofSize: size, weight: .regular)
        case "enabled":
            guard let text = scroll.documentView as? NSTextView else { return false }
            host.applyTextEnabled(text, n, value)
        case "label":
            (scroll.documentView as? NSTextView)?.setAccessibilityLabel(Host.controlLabel(value))
        default: return false
        }
        return true
    }

    func unmount(_ n: Node, in window: WindowHost) {
        host?.forgetEdit(of: n, named: host?.textEditing(n)?.unheard, in: window)
    }

    func recycle(_ n: Node, in window: WindowHost) { unmount(n, in: window) }

    func detach(_ n: Node) {
        guard let host else { return }
        host.forgetTextControl(n)
        if let scroll = n.view as? NSScrollView, let text = scroll.documentView as? NSTextView {
            text.delegate = nil
            host.byView.removeValue(forKey: ObjectIdentifier(text))
        }
    }

    func textDidChange(_ note: Notification) {
        guard let host, let view = note.object as? NSTextView,
              let n = host.byView[ObjectIdentifier(view)] else { return }
        host.textEditing(n)?.changed(host: host)
    }
}
