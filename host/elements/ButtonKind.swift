import AppKit
import HostCore

@MainActor
class InputButton: NSButton {
    private var press: NSEvent?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { retainNativeKey(event) }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let previous = press
        press = event
        defer { press = previous }
        super.mouseDown(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        sendTrackedAction(press, continuous: false) { super.sendAction(action, to: target) }
    }
}

@MainActor
final class ButtonKind: ElementHandler, ElementKind {
    static let names = ["ui-button"]

    func make(_ n: Node) -> NSView? {
        let button = InputButton(title: "", target: self, action: #selector(pressed(_:)))
        button.bezelStyle = .push
        return button
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        return host.applyButton(button, n, name, value)
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let button = n.view as? NSButton { host.refreshButton(button, n) }
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func pressed(_ sender: NSButton) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(sender)] else { return }
        if n.attrs["submit"] != nil {
            host.submit(from: n)
        } else {
            host.dispatch("click", at: n)
        }
    }
}

extension Host {
    func applyButton(_ button: NSButton, _ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "title":
            if button.bezelStyle != .helpButton { button.title = value ?? "" }
        case "bezel":
            let wasHelp = button.bezelStyle == .helpButton
            setBezel(button, value ?? "push")
            if button.bezelStyle == .helpButton {
                setHelpTitle(button, n)
            } else if wasHelp {
                button.setAccessibilityLabel(nil)
                button.title = n.textContent
            }
        case "role":
            setRole(button, n, value ?? "normal")
        case "submit":
            setRole(button, n, n.attrs["role"] ?? "normal")
        case "icon":
            let icon = value ?? "none"
            if icon == "none" {
                button.image = nil
            } else if icon.hasPrefix("symbol:") {
                let symbol = String(icon.dropFirst("symbol:".count))
                button.image = symbolImage(symbol)
            } else {
                fatal("icon \(icon) is not none or symbol:NAME")
            }
        case "title-display":
            setTitleDisplay(button, value ?? "visible")
        case "size":
            applyControlSize(button, value)
        case "enabled":
            applyControlEnabled(button, n, value)
        default: return false
        }
        // Changing the title, bezel or size may move the image.
        switch name {
        case "title", "bezel", "size", "icon": setTitleDisplay(button, n.attrs["title-display"] ?? "visible")
        default: break
        }
        return true
    }

    func refreshButton(_ button: NSButton, _ n: Node) {
        if button.bezelStyle == .helpButton {
            setHelpTitle(button, n)
        } else {
            button.title = n.textContent
            setTitleDisplay(button, n.attrs["title-display"] ?? "visible")
        }
    }

    func setBezel(_ button: NSButton, _ word: String) {
        button.isBordered = word != "borderless"
        switch word {
        case "push", "borderless": button.bezelStyle = .push
        case "flexible-push": button.bezelStyle = .flexiblePush
        case "toolbar": button.bezelStyle = .toolbar
        case "accessory-bar": button.bezelStyle = .accessoryBarAction
        case "badge": button.bezelStyle = .badge
        case "circular": button.bezelStyle = .circular
        case "small-square": button.bezelStyle = .smallSquare
        case "help": button.bezelStyle = .helpButton
        default: fatal("bezel \(word) is not in the grammar")
        }
    }

    /// `default` answers Return (as a form's submit button does), `cancel`
    /// answers Escape, `destructive` is drawn as destructive.
    func setRole(_ button: NSButton, _ n: Node, _ word: String) {
        let submits = n.attrs["submit"] != nil
        switch word {
        case "normal": button.keyEquivalent = submits ? "\r" : ""
        case "default": button.keyEquivalent = "\r"
        case "cancel": button.keyEquivalent = "\u{1b}"
        case "destructive": button.keyEquivalent = submits ? "\r" : ""
        default: fatal("role \(word) is not normal, default, cancel or destructive")
        }
        button.hasDestructiveAction = word == "destructive"
    }

    private func setHelpTitle(_ button: NSButton, _ n: Node) {
        button.title = ""
        button.setAccessibilityLabel(n.textContent)
        button.cell?.setAccessibilityLabel(n.textContent)
    }

    /// A hidden title still names the control to VoiceOver; only its symbol
    /// (or a checkbox's box) is drawn.
    func setTitleDisplay(_ button: NSButton, _ word: String) {
        guard button.bezelStyle != .helpButton, button.bezelStyle != .disclosure else { return }
        let checkbox = byView[ObjectIdentifier(button)]?.name == "ui-checkbox"
        switch word {
        case "visible":
            button.imagePosition = checkbox || button.image != nil ? .imageLeading : .noImage
            button.setAccessibilityLabel(nil)
            button.cell?.setAccessibilityLabel(nil)
        case "hidden":
            // AppKit can expose the cell instead of its button. A system
            // symbol supplies its own name even with a nil description.
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(button.title)
            button.cell?.setAccessibilityLabel(button.title)
        default: fatal("title display \(word) is not visible or hidden")
        }
    }
}
