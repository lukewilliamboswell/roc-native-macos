import AppKit

/// A native button with link semantics and the pointing-hand cursor.
@MainActor
final class LinkButton: InputButton {
    override var acceptsFirstResponder: Bool { isEnabled }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

@MainActor
final class LinkKind: ElementHandler, ElementKind {
    static let names = ["ui-link"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let link = LinkButton(frame: .zero)
        link.title = ""  // A new button's is "Button".
        link.target = self
        link.action = #selector(pressed(_:))
        link.isBordered = false
        link.contentTintColor = .linkColor
        // Expose the button itself. Its default NSButtonCell would
        // otherwise take precedence and report the button role.
        link.setAccessibilityElement(true)
        link.setAccessibilityRole(.link)
        return link
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        if name == "tint" {
            button.contentTintColor = Host.tint(value) ?? .linkColor
            return true
        }
        return host.applyButton(button, n, name, value)
    }

    func refresh(_ n: Node) {
        (n.view as? LinkButton)?.title = n.textContent
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func pressed(_ sender: NSButton) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)] else { return }
        host.dispatch("click", at: n)
    }
}
