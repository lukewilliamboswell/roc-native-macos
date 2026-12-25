import AppKit

@MainActor
final class MenuButtonKind: ElementHandler, ElementKind {
    static let names = ["ui-menu-button"]

    func make(_ n: Node) -> NSView? {
        let button = Popup(frame: .zero, pullsDown: true)
        // A pull-down shows its first item as the button, and leaves it out of the menu.
        let heading = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let menu = LocalMenu()
        menu.heading = heading
        menu.addItem(heading)
        menu.delegate = host?.menuMirror
        menu.declaration = { [weak n] in n.flatMap(ContextMenuKind.declaration) }
        button.menu = menu
        menu.button = button
        return button
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host, let button = n.view as? Popup else { return false }
        switch name {
        case "title", "icon", "title-display": break
        case "bezel":
            host.setBezel(button, value ?? "push")
            setTint(button, n)
        case "tint": setTint(button, n)
        case "size": host.applyControlSize(button, value)
        case "enabled": host.applyControlEnabled(button, n, value)
        default: return false
        }
        if name != "enabled" { showTitle(n, on: button) }
        return true
    }

    /// AppKit leaves most bezels of a pop-up button as they are, and keeps a dark title on
    /// those that it does tint, so only a button without one takes the colour.
    private func setTint(_ button: Popup, _ n: Node) {
        button.contentTintColor = button.isBordered ? nil : Host.tint(n.attrs["tint"])
    }

    private func showTitle(_ n: Node, on button: Popup) {
        guard let heading = (button.menu as? LocalMenu)?.heading else { return }
        let title = n.attrs["title"] ?? "", icon = n.attrs["icon"] ?? "none"
        let isHelp = button.bezelStyle == .helpButton, isHidden = n.attrs["title-display"] == "hidden"
        // As for a button, AppKit would lay out a title that it doesn't draw.
        heading.title = isHelp || isHidden ? "" : title
        heading.image = icon.hasPrefix("symbol:") ? symbolImage(String(icon.dropFirst("symbol:".count))) : nil
        button.synchronizeTitleAndSelectedItem()
        button.imagePosition = isHidden && !isHelp ? .imageOnly : heading.image == nil ? .noImage : .imageLeading
        host?.applyControlLabel(button, isHelp || isHidden ? title : "")
    }
}
