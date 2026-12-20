// Driving the window without a person: the pointer, keys and lists, for a
// spec's steps (Spec.swift).

import AppKit

/// The pointer, keys and lists as a spec's steps drive them (Spec.swift).
extension Host {
    /// `moves` pointer moves along the line from (x0, y0) to (x1, y1), one
    /// every `ms` milliseconds (`v` is x0, y0, x1, y1, moves, ms).
    /// After the last move or a reload, continue on the window's live host.
    func sweep(_ v: [Double], then done: @escaping (Host) -> Void) {
        let moves = Int(v[4]), interval = Duration.seconds(v[5] / 1000), began = HostClock.now()
        let window = primaryWindow

        func finish() {
            // Resolve the owner after any reload queued by the last move.
            MainActorFIFO.shared.post { [weak window] in
                guard let owner = window?.host, owner.canTurn() else { return }
                done(owner)
            }
        }
        func move(_ i: Int) -> Bool {
            guard canTurn(), window.host === self else { return false }
            let t = moves == 1 ? 1 : Double(i) / Double(moves - 1)
            window.pointer(at: window.windowPoint(NSPoint(x: v[0] + (v[2] - v[0]) * t, y: v[1] + (v[3] - v[1]) * t)))
            return canTurn()
        }
        func report() {
            say("sweep: \(moves) moves in \(HostClock.elapsed(from: began, to: HostClock.now()) / 1_000_000) ms (planned \(Int(Double(moves - 1) * v[5])) ms)")
        }

        let active = move(0)
        if !active || moves == 1 {
            if active { report() }
            finish()
            return
        }
        Task { @MainActor in
            defer { finish() }
            let clock = ContinuousClock()
            for i in 1..<moves {
                do { try await clock.sleep(for: interval) }
                catch { return }
                if !move(i) { return }
            }
            report()
        }
    }

    enum SpecPress {
        case delivered(Bool)
        case failed(String)
    }

    /// Deliver the same logical chord with or without a first responder.
    func press(_ chord: String) -> SpecPress {
        let literalPlus = chord == "+" || chord.hasSuffix("++")
        let prefix = literalPlus ? chord.dropLast() : chord[...]
        var parts = prefix.split(separator: "+", omittingEmptySubsequences: false)
        let tail = parts.popLast()
        let name = literalPlus ? "+" : String(tail ?? "")
        guard !name.isEmpty else { return .failed("A press chord needs a key name.") }
        var flags: UInt8 = 0
        var modifiers: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "ctrl": flags |= 1; modifiers.insert(.control)
            case "alt", "opt": flags |= 2; modifiers.insert(.option)
            case "shift": flags |= 4; modifiers.insert(.shift)
            case "cmd": flags |= 8; modifiers.insert(.command)
            default:
                return .failed("\(chord) has an unknown modifier; they are cmd, ctrl, alt (opt) and shift")
            }
        }

        let key = Keymap.specKey(name, flags: flags)
        let sheet = primaryWindow.drivenSheet
        let owner = sheet?.content ?? primaryWindow
        var prevented = false
        for down in [true, false] {
            guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                               timestamp: 0, windowNumber: owner.window.windowNumber, context: nil,
                                               characters: key.characters, charactersIgnoringModifiers: key.ignoringModifiers,
                                               isARepeat: false, keyCode: key.keyCode ?? UInt16.max)
            else { return .failed("Could not create a native key event.") }
            let delivery = routeKey(event, name: key.name, code: key.code, flags: flags, in: owner,
                                    from: owner.window, modal: sheet != nil, menu: NSApp?.mainMenu, driven: true)
            let handled = delivery != .appKit
            if down { prevented = delivery == .prevented }

            // Use the same loop as expect-tab-order. Sending a native Tab
            // would consult this Mac's Keyboard navigation preference.
            if key.name == "Tab" {
                if down, !handled, flags == 0 || modifiers == .shift {
                    let loop = owner.keyViewLoop()
                    guard !loop.isEmpty else { continue }
                    let backward = modifiers == .shift
                    let index: Int
                    if let current = loop.firstIndex(where: { $0 === owner.focusResponder }) {
                        index = (current + (backward ? loop.count - 1 : 1)) % loop.count
                    } else {
                        index = backward ? loop.count - 1 : 0
                    }
                    guard owner.setFocus(loop[index]) else { return .failed("could not move focus with Tab") }
                }
                continue
            }

            if down, !handled, let sheet {
                if key.name == "Escape", flags == 0 {
                    var cancelButton: NSButton?
                    sheet.node.walk { node in
                        guard cancelButton == nil, let button = node.view as? NSButton,
                              button.window === owner.window, button.isEnabled, !button.isHiddenOrHasHiddenAncestor,
                              button.keyEquivalent == "\u{1b}" else { return }
                        cancelButton = button
                    }
                    if let cancelButton {
                        pressed(cancelButton)
                        continue
                    }
                    if (owner.window.firstResponder as? NSTextView)?.hasMarkedText() != true {
                        cancelSheet(sheet.id, on: primaryWindow)
                        continue
                    }
                } else if key.name == ".", flags == 8 {
                    cancelSheet(sheet.id, on: primaryWindow)
                    continue
                }
            }

            // Command equivalents can invoke app menus or the system pasteboard.
            guard !handled, !modifiers.contains(.command),
                  let responder = owner.focusResponder, !key.characters.isEmpty else { continue }
            // An editable combo accepts typed input, but an arrow can enter
            // AppKit's tracking loop and wait for a physical selection.
            if responder is NSComboBox, key.name == "ArrowDown" || key.name == "ArrowUp" {
                if down { return .failed("use (choose …) to select a combo box suggestion in a spec") }
                continue
            }
            if responder is NSPopUpButton {
                if down { return .failed("use (choose …) to select an item from a dropdown in a spec") }
                continue
            }
            owner.window.sendEvent(event)
            if let reason = specSteps?.nativeInteractionFailure { return .failed(reason) }
        }
        return .delivered(prevented)
    }

    func say(_ line: String) { fputs(line + "\n", __stderrp) }

    /// `x,y` as a point.
    static func point(_ text: String) -> NSPoint? {
        let v = text.split(separator: ",").compactMap { Double(String($0)) }
        return v.count == 2 ? NSPoint(x: v[0], y: v[1]) : nil
    }

    /// The first list's view, found without walking its rows.
    func firstList() -> RowContainer? {
        func search(_ n: Node) -> RowContainer? {
            if let box = n.view as? RowContainer { return box }
            for child in n.children { if let found = search(child) { return found } }
            return nil
        }
        return search(root)
    }

    func find(_ test: (Node) -> Bool) -> Node? {
        var found: Node?
        root.walk { if found == nil, test($0) { found = $0 } }
        return found
    }

}

extension WindowHost {
    /// A point of the content view, from its top-left corner, in window
    /// coordinates.
    func windowPoint(_ p: NSPoint) -> NSPoint {
        guard let content = window.contentView else { return p }
        return content.convert(NSPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y), to: nil)
    }
}

extension Node {
    /// Whether this node or a descendant passes `test`.
    func contains(_ test: (Node) -> Bool) -> Bool {
        var found = false
        walk { if !found, test($0) { found = true } }
        return found
    }
}
