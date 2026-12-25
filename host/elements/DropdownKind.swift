import AppKit
import HostCore

/// AppKit takes the `menu` of a pop-up button for its choices, and gives the button
/// no context menu.
@MainActor
final class Popup: NSPopUpButton, NSMenuDelegate, ChoiceControl {
    var contextMenu: NSMenu?
    let choosing = Choosing()
    private(set) var offered: [Choice] = []
    var chosenIndex: Int? { offered.indices.contains(indexOfSelectedItem) ? indexOfSelectedItem : nil }

    /// Only the items that differ are replaced, so an item that stays keeps its
    /// place for VoiceOver.
    func offer(_ choices: [Choice]) {
        guard let menu else { return }
        let old = offered, common = min(old.count, choices.count)
        var head = 0, tail = 0
        while head < common, old[head].has(label: choices[head].label) { head += 1 }
        while tail < common - head, old[old.count - 1 - tail].has(label: choices[choices.count - 1 - tail].label) { tail += 1 }
        for index in (head..<old.count - tail).reversed() { menu.removeItem(at: index) }
        for index in head..<choices.count - tail {
            menu.insertItem(NSMenuItem(title: choices[index].label, action: nil, keyEquivalent: ""), at: index)
        }
        offered = choices
    }

    func choose(_ index: Int?) { selectItem(at: index ?? -1) }

    // Both return once the action of the picked item is sent.
    override func mouseDown(with event: NSEvent) { whileChoosing { super.mouseDown(with: event) } }
    override func performClick(_ sender: Any?) { whileChoosing { super.performClick(sender) } }

    func menuWillOpen(_ menu: NSMenu) { choosing.begin() }

    /// AppKit can close the menu before it sends the action of the picked item.
    func menuDidClose(_ menu: NSMenu) {
        guard let host = handler?.host else { return choosing.end() }
        host.post { [weak self, weak host] in
            guard let self else { return }
            choosing.end()
            host?.finishChoosing(self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu }

    /// AppKit leaves most bezels of a pop-up button as they are, and keeps a dark title on
    /// those that it does tint, so only a button without one takes the colour.
    func setTint(_ n: Node) { contentTintColor = isBordered ? nil : Host.tint(n.attrs["tint"]) }
}

@MainActor
final class DropdownKind: ElementHandler, ElementKind {
    static let names = ["ui-dropdown"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let popup = Popup(frame: .zero, pullsDown: false)
        popup.menu?.delegate = popup
        popup.target = self
        popup.action = #selector(chose(_:))
        return popup
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let popup = n.view as? Popup else { return false }
        switch name {
        case "choices":
            host.applyChoices(n, popup)
        case "value":
            host.applyChoice(popup, value)
        case "bezel":
            host.setBezel(popup, value ?? "push")
            popup.setTint(n)
        case "tint": popup.setTint(n)
        case "size":
            host.applyControlSize(popup, n, value)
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

    @objc func chose(_ sender: Popup) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)], let choice = sender.chosen else { return }
        host.choose(n, choice)
    }
}
