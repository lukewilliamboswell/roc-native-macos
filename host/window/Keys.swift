// Keyboard input: AppKit key events to the engine's key handlers (payload
// kind 4), matched against the keymaps the engine renders (properties 4
// and 5), as roc-signals' design.md "Keyboard input" specifies.

import AppKit

extension Host {
    /// An AppKit key event in the window; true when a keymap that heard it
    /// prevents its default (AppKit then never sees it).
    func key(_ event: NSEvent, in owner: WindowHost) -> Bool {
        guard let name = Host.keyName(event) else { return false }
        var flags: UInt8 = 0
        let m = event.modifierFlags
        if m.contains(.control) { flags |= 1 }
        if m.contains(.option) { flags |= 2 }
        if m.contains(.shift) { flags |= 4 }
        if m.contains(.command) { flags |= 8 }
        if event.type == .keyDown, event.isARepeat { flags |= 16 }
        if event.type == .keyDown, name == "Escape", flags == 0,
           let popover = owner.popovers.first(where: { $0.nativeWindow === event.window && $0.nativeWindow != nil }) {
            _ = popover.requestDismissal()
            return true
        }
        return routeKey(down: event.type == .keyDown, name: name, code: Keymap.keyCode(event.keyCode), flags: flags, in: owner, from: event.window)
    }

    func routeKey(down: Bool, name: String, code: String, flags modifiers: UInt8, in owner: WindowHost, from window: NSWindow? = nil) -> Bool {
        var flags = modifiers
        let responder = (window ?? owner.window).firstResponder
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
        return deliverKey(down: down, key: name, code: code, flags: flags, target: target,
                          inText: inText, nativeControlUsesKey: nativeControlUsesKey, in: owner)
    }

    /// Dispatch a key: the nearest element at or above `target` whose key
    /// handler's keymap hears it, otherwise the most recently mounted
    /// document handler that hears it. Native controls keep the plain keys
    /// they use ahead of `Ui.shortcut`. Returns whether the key is prevented.
    func deliverKey(down: Bool, key: String, code: String, flags: UInt8, target: Node?, inText: Bool,
                    nativeControlUsesKey: Bool = false, in owner: WindowHost) -> Bool {
        let type = down ? "keydown" : "keyup"
        let mapName = down ? "keymap-down" : "keymap-up"
        func hears(_ n: Node, document: Bool) -> Bool? {
            guard let l = n.listeners[type], l.kind == 4, (l.policies & 16 != 0) == document,
                  let map = n.attrs[mapName],
                  let heard = Keymap(map).match(key: key, code: code, flags: flags, inText: inText)
            else { return nil }
            var payload: [UInt8] = [flags]
            Wire.putStr(&payload, key)
            Wire.putStr(&payload, code)
            payload.append(heard.mods)
            Wire.putStr(&payload, heard.key)
            var route: Node? = n
            while let r = route, r.id == nil { route = r.parent }
            if let id = route?.id { send(id, l.handler, payload, sheetID: owner.sheetID) }
            return heard.prevent
        }
        var cursor = target
        while let n = cursor, window(of: n) === owner {
            if let prevent = hears(n, document: false) { return prevent }
            cursor = n.parent
        }
        for n in documentKeys.reversed() where window(of: n) === owner {
            if nativeControlUsesKey, n.name == "ui-shortcut" { continue }
            if let prevent = hears(n, document: true) { return prevent }
        }
        return false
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
