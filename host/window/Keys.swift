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
              origin.attachedSheet == nil, owner.attachedSheet == nil,
              let name = Host.keyName(event) else { return event }

        let popover = owner.popovers.first { $0.nativeWindow === origin }
        let down = event.type == .keyDown
        // A key that is held down was meant for the control that had the focus before.
        if down, !event.isARepeat { owner.ignoresHeldKey = false }
        if down, owner.ignoresHeldKey, [36, 49, 76].contains(event.keyCode), !(origin.firstResponder is NSTextView) { return nil }
        let flags = Menus.keyFlags(event.modifierFlags) | (down && event.isARepeat ? 16 : 0)
        let result = routeKey(event, name: name, code: Keymap.keyCode(event.keyCode), flags: flags,
                              in: owner, from: origin, modal: owner.sheetOwner != nil || popover != nil,
                              menu: menu, using: origin === NSApp?.keyWindow ? AppKitMenuCommands() as any MenuCommands
                                  : WindowMenuCommands(window: origin, main: owner.window))
        guard result == .appKit else { return nil }
        // AppKit's normal dispatch can offer the same event to the menu bar
        // again. Keep the rest of its responder processing intact.
        if down { (NSApp?.mainMenu as? HostMenuBar)?.skipAppKitEquivalent(for: event) }
        return event
    }

    func routeKey(_ event: NSEvent, name: String, code: String, flags modifiers: UInt8, in owner: WindowHost,
                  from window: NSWindow, modal: Bool, menu: NSMenu?, using commands: any MenuCommands) -> KeyDelivery {
        owner.responderShortcut = nil
        if !lostEdits.isEmpty, lostEditHears(event, in: owner) { return .prevented }
        if window === owner.window, case .left(let left) = owner.keyFocus.target(ofKeyAt: event.timestamp, in: owner),
           let result = missKey(event, name: name, code: code, flags: modifiers, for: left as? MissedKeys, in: owner,
                                modal: modal, menu: menu, using: commands) { return result }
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
        // Asked before the item runs, which can take the shortcut away.
        var hidden: String?
        if hearInMenu(event, name: name, flags: flags, inText: inText, modal: modal, menu: menu, using: commands, chosen: { [self] item in
            hidden = hiddenShortcut(under: item, key: name, code: code, flags: flags, inText: inText, in: owner)
        }) {
            if let hidden { announceKeyProblem(hidden) }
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
            if let heard = hears(n.attrs[down ? "keymap-down" : "keymap-up"].map { Keymap($0) }, down: down, key: key,
                                 code: code, flags: flags, inText: inText, on: n, document: false) {
                deliver(heard, down: down, key: key, code: code, flags: flags, to: n, owner: owner)
                return heard.prevent
            }
            cursor = n.parent
        }
        return nil
    }

    func hearInMenu(_ event: NSEvent, name: String, flags: UInt8, inText: Bool, modal: Bool,
                    menu: NSMenu?, development: Bool = false, using commands: any MenuCommands,
                    chosen: @escaping (NSMenuItem) -> Void = { _ in }) -> Bool {
        guard event.type == .keyDown, flags & 32 == 0, !(inText && flags & 9 == 0), let menu else { return false }
        if modal && (name == "Enter" || name == "Escape" || (name == "." && flags & 15 == 8)) {
            return false
        }
        return development ? Menus.performDevelopmentKey(event, using: commands)
            : Menus.performKeyEquivalent(event, in: menu, using: commands, chosen: chosen)
    }

    func hearInDocument(down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                        scope: DocumentShortcutScope, in owner: WindowHost) -> Bool? {
        documentKeys.file { self.window(of: $0) }
        let chords = Keymap.chords(hearing: key, code: code, flags: flags, down: down)
        let before = owner.shortcuts.visits
        var heard: (node: Node, chord: HeardKey)?
        _ = owner.shortcuts.newest(of: chords) { order in
            guard let shortcut = documentKeys[order] else { return false }
            let node = shortcut.node, scoped = node.name == "ui-shortcut"
            if scope == .afterResponder && !scoped { return false }
            heard = hears(down ? shortcut.down : shortcut.up, down: down, key: key, code: code, flags: flags, inText: inText, on: node,
                         document: true, scope: scoped ? scope : nil).map { (node, $0) }
            return heard != nil
        }
        owner.work.shortcutVisit += owner.shortcuts.visits - before
        guard let heard else { return nil }
        deliver(heard.chord, down: down, key: key, code: code, flags: flags, to: heard.node, owner: owner)
        return heard.chord.prevent
    }

    /// What to say when a menu item takes this key from a shortcut of the
    /// window. A key that the person gave to the item is no mistake of the app.
    private func hiddenShortcut(under item: NSMenuItem, key: String, code: String, flags: UInt8, inText: Bool,
                                in owner: WindowHost) -> String? {
        guard item.userKeyEquivalent.isEmpty else { return nil }
        documentKeys.file { self.window(of: $0) }
        // A handler of every key has no key of its own to lose.
        let chords = Keymap.chords(hearing: key, code: code, flags: flags, down: true).filter { $0 != .every(down: true) }
        let before = owner.shortcuts.visits
        var hidden: Keymap.Entry?
        _ = owner.shortcuts.newest(of: chords) { order in
            hidden = documentKeys[order]?.down?.entry(key: key, code: code, flags: flags, inText: inText)
            return hidden != nil
        }
        owner.work.shortcutVisit += owner.shortcuts.visits - before
        return hidden.map { shadowProblem(of: $0, under: item) }
    }

    private func shadowProblem(of entry: Keymap.Entry, under item: NSMenuItem) -> String {
        let chord = Host.quote(Menus.chordName(entry.key, flags: entry.commandModifiers)), title = Host.quote(item.title)
        return item is AppMenuItem ? "The document shortcut \(chord) is shadowed by the menu item \(title)"
            : "the shortcut \(chord) runs the standard menu item \(title), so choose another key"
    }

    private typealias HeardKey = (handler: UInt32, mods: UInt8, key: String, prevent: Bool, command: Bool)

    private func hears(_ map: @autoclosure () -> Keymap?, down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                       on node: Node, document: Bool, scope: DocumentShortcutScope? = nil) -> HeardKey? {
        guard let listener = node.listeners[down ? "keydown" : "keyup"], listener.kind == 4,
              node.hearsDocument(down ? "keydown" : "keyup") == document,
              let heard = map()?.match(key: key, code: code, flags: flags, inText: inText, shortcutScope: scope)
        else { return nil }
        return (listener.handler, heard.mods, heard.key, heard.prevent, heard.command)
    }

    private func deliver(_ heard: HeardKey, down: Bool, key: String, code: String, flags: UInt8,
                         to node: Node, owner: WindowHost) {
        var payload: [UInt8] = [flags]
        Wire.putStr(&payload, key)
        Wire.putStr(&payload, code)
        payload.append(heard.mods)
        Wire.putStr(&payload, heard.key)
        var route: Node? = node
        while let candidate = route, candidate.id == nil { route = candidate.parent }
        if let id = route?.id {
            send(id, heard.handler, payload, sheetID: owner.sheetID, event: down && heard.command ? .action : .passing)
        }
    }

    /// A command of the whole app is judged by the window in front.
    func findLostMenuKeys() {
        menuKeyProblems = menuMirror.lostKeys { item, node in
            Menus.isAvailable(item, in: (self.window(of: node) ?? self.activeWindow)?.window)
        }
    }

    func findShadowedKey(on key: DocumentKeys.Key, among items: Menus.KeyedItems) {
        shortcutProblems.removeValue(forKey: key.order)
        shadowedShortcuts.removeValue(forKey: key.order)
        guard let map = key.down, let (item, entry) = items.shadowing(map.entries, window: key.window?.window) else { return }
        let problem = shadowProblem(of: entry, under: item)
        if item is AppMenuItem {
            shadowedShortcuts[key.order] = problem
        } else {
            shortcutProblems[key.order] = problem
        }
        announceKeyProblem(problem)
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
              origin.attachedSheet == nil, attachedSheet == nil else { return false }
        responderShortcut = nil
        let heard = host.hearInDocument(down: true, key: key.name, code: key.code, flags: key.flags, inText: key.inText,
                                        scope: .afterResponder, in: self)
        // A shortcut with the Delete key takes the place of the Edit command.
        if heard == true || heard == nil && key.name == "Backspace" && key.flags & 15 == 0 && editAnswers.hearDelete(in: origin) {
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
