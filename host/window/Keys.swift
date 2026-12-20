// Keyboard input: AppKit key events to the engine's key handlers (payload
// kind 4), matched against the keymaps the engine renders (properties 4
// and 5), as roc-signals' design.md "Keyboard input" specifies.

import AppKit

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
                              menu: menu, driven: Settings.current.screen == .virtual)
        guard result == .appKit else { return nil }
        // AppKit's normal dispatch can offer the same event to the menu bar
        // again. Keep the rest of its responder processing intact.
        if down { (NSApp?.mainMenu as? HostMenuBar)?.skipAppKitEquivalent(for: event) }
        if down, name == "Escape", flags == 0, let popover {
            _ = popover.requestDismissal()
            return nil
        }
        return event
    }

    func routeKey(_ event: NSEvent, name: String, code: String, flags modifiers: UInt8, in owner: WindowHost,
                  from window: NSWindow, modal: Bool, menu: NSMenu?, driven: Bool) -> KeyDelivery {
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
        let nativeControlUsesKey = flags & 15 == 0 && Host.controlUsesPlainKey(name, responder: responder)
        return dispatchKey(event, name: name, code: code, flags: flags, target: target, inText: inText,
                           nativeControlUsesKey: nativeControlUsesKey, in: owner, modal: modal, menu: menu, driven: driven)
    }

    func dispatchKey(_ event: NSEvent, name: String, code: String, flags: UInt8, target: Node?, inText: Bool,
                     nativeControlUsesKey: Bool = false, in owner: WindowHost, modal: Bool,
                     menu: NSMenu?, driven: Bool) -> KeyDelivery {
        let down = event.type == .keyDown
        if let prevent = hearInElements(down: down, key: name, code: code, flags: flags, target: target,
                                        inText: inText, in: owner) {
            return prevent ? .prevented : .appKit
        }
        if hearInMenu(event, name: name, flags: flags, inText: inText, modal: modal, menu: menu, driven: driven) {
            return .menu
        }
        if hearInDocument(down: down, key: name, code: code, flags: flags, inText: inText,
                          nativeControlUsesKey: nativeControlUsesKey, in: owner) == true {
            return .prevented
        }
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
                    menu: NSMenu?, driven: Bool) -> Bool {
        guard event.type == .keyDown, !(inText && flags & 9 == 0), let menu else { return false }
        if modal && (name == "Enter" || name == "Escape" || (name == "." && flags & 15 == 8)) {
            return false
        }
        return Menus.performKeyEquivalent(event, in: menu, driven: driven)
    }

    func hearInDocument(down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                        nativeControlUsesKey: Bool, in owner: WindowHost) -> Bool? {
        for n in documentKeys.reversed() where window(of: n) === owner {
            if nativeControlUsesKey, n.name == "ui-shortcut" { continue }
            if let prevent = hearKey(down: down, key: key, code: code, flags: flags,
                                     inText: inText, on: n, document: true, owner: owner) { return prevent }
        }
        return nil
    }

    private func hearKey(down: Bool, key: String, code: String, flags: UInt8, inText: Bool,
                         on node: Node, document: Bool, owner: WindowHost) -> Bool? {
        let type = down ? "keydown" : "keyup"
        let mapName = down ? "keymap-down" : "keymap-up"
        guard let listener = node.listeners[type], listener.kind == 4, (listener.policies & 16 != 0) == document,
              let map = node.attrs[mapName],
              let heard = Keymap(map).match(key: key, code: code, flags: flags, inText: inText)
        else { return nil }
        var payload: [UInt8] = [flags]
        Wire.putStr(&payload, key)
        Wire.putStr(&payload, code)
        payload.append(heard.mods)
        Wire.putStr(&payload, heard.key)
        var route: Node? = node
        while let candidate = route, candidate.id == nil { route = candidate.parent }
        if let id = route?.id { send(id, listener.handler, payload, sheetID: owner.sheetID) }
        return heard.prevent
    }

    func warnAboutShadowedKey(on node: Node, in menu: NSMenu?) {
        guard let map = node.attrs["keymap-down"], let menu,
              let (item, entry) = Menus.shadowingItem(in: menu, entries: Keymap(map).entries) else { return }
        let chord = Menus.chordName(entry.key, flags: entry.commandModifiers)
        say("The document shortcut \(Host.quote(chord)) is shadowed by the menu item \(Host.quote(item.title)).")
    }

    /// Keep the activation and navigation keys used by native responders.
    private static func controlUsesPlainKey(_ key: String, responder: NSResponder?) -> Bool {
        if let picker = responder as? CivilPicker { return picker.usesPlainKey(key) }
        if let split = responder as? SplitBox { return split.usesPlainKey(key) }
        if let scroll = responder as? ScrollBox { return scroll.usesPlainKey(key) }
        switch key {
        case "Enter":
            return (responder as? ListTable)?.handlesEnter == true
        case " ":
            return responder is NSButton || responder is NSColorWell || responder is NSSegmentedControl || responder is NSTextView
        case "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown":
            return responder is NSSlider || responder is NSPopUpButton || responder is NSSegmentedControl
                || responder is InputStepper || (responder as? InputLevelIndicator)?.isEditable == true
                || responder is NSTableView || responder is NSTextView
        default:
            return false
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
