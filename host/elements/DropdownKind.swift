import AppKit

/// AppKit takes the `menu` of a pop-up button for its choices, and gives the button
/// no context menu.
@MainActor
final class Popup: NSPopUpButton {
    var contextMenu: NSMenu?

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu }
}

@MainActor
final class DropdownKind: ElementHandler, ElementKind {
    static let names = ["ui-dropdown"]

    func make(_ n: Node) -> NSView? {
        let popup = Popup(frame: .zero, pullsDown: false)
        popup.target = self
        popup.action = #selector(chose(_:))
        return popup
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let popup = n.view as? NSPopUpButton else { return false }
        switch name {
        case "choices":
            popup.menu?.removeAllItems()
            for label in Host.choices(value) {
                popup.menu?.addItem(NSMenuItem(title: label, action: nil, keyEquivalent: ""))
            }
            host.selectPopup(popup, host.shown(n, "value"))
        case "value":
            host.selectPopup(popup, value)
        case "size":
            host.applyControlSize(popup, value)
        case "enabled":
            host.applyControlEnabled(popup, n, value)
        case "label":
            host.applyControlLabel(popup, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func chose(_ sender: NSPopUpButton) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(sender)] else { return }
        let index = sender.indexOfSelectedItem
        host.choose(n, index)
    }
}

extension Host {
    func selectPopup(_ popup: NSPopUpButton, _ value: String?) {
        let index = Host.choiceSelection(value, count: popup.numberOfItems)
        if popup.indexOfSelectedItem != index { popup.selectItem(at: index) }
    }
}
