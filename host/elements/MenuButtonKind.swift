import AppKit

@MainActor
final class MenuButtonKind: ElementHandler, ElementKind {
    static let names = ["ui-menu-button"]

    func takesFont(_ n: Node) -> Bool { true }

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
            host.setTint(button, n)
        case "tint": host.setTint(button, n)
        case "size": host.applyControlSize(button, n, value)
        case "enabled": host.applyControlEnabled(button, n, value)
        default: return false
        }
        if name != "enabled" { showTitle(n, on: button) }
        return true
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
