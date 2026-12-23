// Keyboard input: AppKit key events to the engine's key handlers (payload
// kind 4), matched against the keymaps the engine renders (properties 4
// and 5), as roc-signals' design.md "Keyboard input" specifies.

import AppKit
import HostCore

/// The monitor's snapshot for an event AppKit may leave unhandled.
@MainActor
final class ResponderShortcut {
    let event: NSEvent
    let name: String
    let code: String
    let flags: UInt8
    let inText: Bool
    var prevented = false

    init(_ event: NSEvent, name: String, code: String, flags: UInt8, inText: Bool) {
        self.event = event
        self.name = name
        self.code = code
        self.flags = flags
        self.inText = inText
    }
}

extension Host {
    enum KeyDelivery: Equatable {
        case prevented, menu, appKit
    }

    /// The local monitor must leave foreign windows and blocked owners alone.
    func key(_ event: NSEvent, menu: NSMenu? = NSApp?.mainMenu) -> NSEvent? {
        guard let origin = event.window, let owner = window(for: origin),
              origin.attachedSheet == nil, owner.window.attachedSheet == nil,
              let name = Host.keyName(event) else { return event }

        let popover = owner.popovers.first { $0.nativeWindow === origin }
        let down = event.type == .keyDown
        let flags = Menus.keyFlags(event.modifierFlags) | (down && event.isARepeat ? 16 : 0)
        let result = routeKey(event, name: name, code: Keymap.keyCode(event.keyCode), flags: flags,
                              in: owner, from: origin, modal: owner.sheetOwner != nil || popover != nil,
                              menu: menu, using: AppKitMenuCommands())
        guard result == .appKit else { return nil }
        // AppKit's normal dispatch can offer the same event to the menu bar
        // again. Keep the rest of its responder processing intact.
        if down { (NSApp?.mainMenu as? HostMenuBar)?.skipAppKitEquivalent(for: event) }
        return event
    }

    func routeKey(_ event: NSEvent, name: String, code: String, flags modifiers: UInt8, in owner: WindowHost,
                  from window: NSWindow, modal: Bool, menu: NSMenu?, using commands: any MenuCommands) -> KeyDelivery {
        owner.responderShortcut = nil
        var flags = modifiers
        let responder = window.firstResponder
        var inText = false
        var view = responder as? NSView
        if let text = responder as? NSTextView {
            inText = true
            if text.hasMarkedText() { flags |= 32 }
            // A text field's editor stands in for the field.
            if text.isFieldEditor, let field = text.delegate as? NSView { view = field }
        }
        while let v = view, byView[ObjectIdentifier(v)] == nil { view = v.superview }
        let target = view.flatMap { byView[ObjectIdentifier($0)] }
        let result = dispatchKey(event, name: name, code: code, flags: flags, target: target, inText: inText,
                                 in: owner, modal: modal, menu: menu, using: commands) {
            if event.type == .keyDown, flags & 32 == 0 {
                owner.responderShortcut = ResponderShortcut(event, name: name, code: code, flags: flags, inText: inText)
            }
        }
        return result
    }

    func dispatchKey(_ event: NSEvent, name: String, code: String, flags: UInt8, target: Node?, inText: Bool,
                     in owner: WindowHost, modal: Bool, menu: NSMenu?, using commands: any MenuCommands,
                     unhandled: () -> Void = {}) -> KeyDelivery {
        let down = event.type == .keyDown
        if let prevent = hearInElements(down: down, key: name, code: code, flags: flags, target: target,
                                        inText: inText, in: owner) {
            return prevent ? .prevented : .appKit
        }
        if hearInMenu(event, name: name, flags: flags, inText: inText, modal: modal, menu: menu, using: commands) {
            return .menu
        }
        if let prevent = hearInDocument(down: down, key: name, code: code, flags: flags, inText: inText,
                                        scope: .immediate, in: owner) {
            return prevent ? .prevented : .appKit
        }
        // The shipped app has no such item, and then no second search.
        if Menus.standard?.development != nil,
           hearInMenu(event, name: name, flags: flags, inText: inText, modal: modal, menu: menu, development: true, using: commands) {
            return .menu
        }
        unhandled()
        return .appKit
    }

    func hearInElements(down: Bool, key: String, code: String, flags: UInt8, target: Node?,
                        inText: Bool, in owner: WindowHost) -> Bool? {
        var cursor = target
        while let n = cursor, window(of: n) === owner {
            if let prevent = hearKey(down: down, key: key, code: code, flags: flags,
                                     inText: inText, on: n, document: false, owner: owner) { return prevent }
            cursor = n.parent
        }
        return nil
    }

    func hearInMenu(_ event: NSEvent, name: String, flags: UInt8, inText: Bool, modal: Bool,
                    menu: NSMenu?, development: Bool = false, using commands: any MenuCommands) -> Bool {
        guard event.type == .keyDown, flags & 32 == 0, !(inText && flags & 9 == 0), let menu else { return false }
        if modal && (name == "Enter" || name == "Escape" || (name == "." && flags & 15 == 8)) {
            return false
        }
        return development ? Menus.performDevelopmentKey(event, using: commands)
            : Menus.performKeyEquivalent(event, in: menu, using: commands)
    }

    func hearInDocument(down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                        scope: DocumentShortcutScope, in owner: WindowHost) -> Bool? {
        for n in documentKeys.reversed() where window(of: n) === owner {
            let shortcut = n.name == "ui-shortcut"
            if scope == .afterResponder && !shortcut { continue }
            if let prevent = hearKey(down: down, key: key, code: code, flags: flags, inText: inText,
                                     on: n, document: true, owner: owner, scope: shortcut ? scope : nil) { return prevent }
        }
        return nil
    }

    private func hearKey(down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                         on node: Node, document: Bool, owner: WindowHost, scope: DocumentShortcutScope? = nil) -> Bool? {
        let type = down ? "keydown" : "keyup"
        let mapName = down ? "keymap-down" : "keymap-up"
        guard let listener = node.listeners[type], listener.kind == 4, (listener.policies & 16 != 0) == document,
              let map = node.attrs[mapName],
              let heard = Keymap(map).match(key: key, code: code, flags: flags, inText: inText, shortcutScope: scope)
        else { return nil }
        var payload: [UInt8] = [flags]
        Wire.putStr(&payload, key)
        Wire.putStr(&payload, code)
        payload.append(heard.mods)
        Wire.putStr(&payload, heard.key)
        var route: Node? = node
        while let candidate = route, candidate.id == nil { route = candidate.parent }
        if let id = route?.id {
            send(id, listener.handler, payload, sheetID: owner.sheetID, event: down && heard.command ? .action : .passing)
        }
        return heard.prevent
    }

    /// A command of the whole app is judged by the window in front.
    func findLostMenuKeys() {
        menuKeyProblems = menuMirror.lostKeys { item, node in
            Menus.isAvailable(item, in: (self.window(of: node) ?? self.activeWindow)?.window)
        }
    }

    func findShadowedKey(on node: Node, in menu: NSMenu?) {
        shortcutProblems.removeValue(forKey: ObjectIdentifier(node))
        guard let map = node.attrs["keymap-down"], let menu,
              let (item, entry) = Menus.shadowingItem(in: menu, entries: Keymap(map).entries,
                                                         window: window(of: node)?.window) else { return }
        let chord = Host.quote(Menus.chordName(entry.key, flags: entry.commandModifiers)), title = Host.quote(item.title)
        if item is AppMenuItem {
            say("The document shortcut \(chord) is shadowed by the menu item \(title).")
        } else {
            shortcutProblems[ObjectIdentifier(node)] = "the shortcut \(chord) runs the standard menu item \(title), so choose another key"
        }
    }

    /// The DOM `key` of an AppKit event: a named key, or the characters the
    /// key types ignoring every modifier but Shift.
    static func keyName(_ event: NSEvent) -> String? {
        if let named = Keymap.namedKeys[event.keyCode] { return named }
        guard let chars = event.charactersIgnoringModifiers, !chars.isEmpty else { return nil }
        return chars
    }
}

extension WindowHost {
    /// Reached synchronously at the end of the responder chain. Consume the
    /// handoff before entering Roc so cancellation cannot deliver it again.
    func hearAfterResponder(_ event: NSEvent?) -> Bool {
        guard let event, let key = responderShortcut, key.event === event,
              let host, let origin = event.window, host.window(for: origin) === self,
              origin.attachedSheet == nil, window.attachedSheet == nil else { return false }
        responderShortcut = nil
        if host.hearInDocument(down: true, key: key.name, code: key.code, flags: key.flags, inText: key.inText,
                               scope: .afterResponder, in: self) == true {
            key.prevented = true
            return true
        }
        if key.name == "Escape", key.flags & 15 == 0, let popover = popovers.first(where: { $0.nativeWindow === origin }) {
            _ = popover.requestDismissal()
            return true
        }
        return false
    }
}
