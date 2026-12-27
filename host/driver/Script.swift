// Driving the window without a person: the pointer, keys and lists, for a
// spec's steps (Spec.swift).

import AppKit
import HostCore

/// The pointer, keys and lists as a spec's steps drive them (Spec.swift).
extension Host {
    /// `moves` pointer moves along the line from (x0, y0) to (x1, y1), one
    /// every `ms` milliseconds (`v` is x0, y0, x1, y1, moves, ms).
    /// After the last move or a reload, continue on the window's live host.
    func sweep(_ v: [Double], then done: @escaping (Host) -> Void) {
        let moves = Int(v[4]), interval = Duration.seconds(v[5] / 1000), began = HostClock.now()
        let window = specWindow
        let app = NSApp?.delegate as? AppDelegate

        func finish() {
            // Resolve the owner after any reload queued by the last move.
            MainActorFIFO.shared.post { [weak app, weak window] in
                guard let owner = app?.host ?? window?.host, owner.canTurn() else { return }
                done(owner)
            }
        }
        func move(_ i: Int) -> Bool {
            guard canTurn(), window.host === self else { return false }
            let t = moves == 1 ? 1 : Double(i) / Double(moves - 1)
            let point = NSPoint(x: v[0] + (v[2] - v[0]) * t, y: v[1] + (v[3] - v[1]) * t)
            moveSpecPointer(to: window.windowPoint(point), in: window)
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
        /// Whether the app heard it, or nil while the key waits for a row.
        case delivered(Bool?)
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
        let window = specWindow
        let chosen = SpecKey(chord: chord, key: key, flags: flags, modifiers: modifiers, typed: HostClock.seconds(HostClock.now()))
        var heard: Bool? = false
        for down in [true, false] {
            // A key that waits for a row says when its turn comes why it can't be used.
            if keepKey(named: down ? "keydown" : nil, in: window.drivenSheet?.content ?? window, give: { [weak self, weak window] in
                guard let self, let window else { return }
                if case .failed(let reason) = give(chosen, down: down, to: window) { specSteps?.nativeInteractionFailure = reason }
            }) {
                if down { heard = nil }
                continue
            }
            switch give(chosen, down: down, to: window) {
            case .failed(let reason): return .failed(reason)
            case .delivered(let handled): if down { heard = handled }
            }
        }
        return .delivered(heard)
    }

    private struct SpecKey {
        let chord: String
        let key: Keymap.SpecKey
        let flags: UInt8
        let modifiers: NSEvent.ModifierFlags
        /// As with a real key, also when its turn comes later.
        let typed: Double
    }

    /// One half of a chord, for what has the focus now.
    private func give(_ chosen: SpecKey, down: Bool, to window: WindowHost) -> SpecPress {
        let key = chosen.key, chord = chosen.chord, flags = chosen.flags, modifiers = chosen.modifiers
        let sheet = window.drivenSheet
        let owner = sheet?.content ?? window
        let commands = SpecMenuCommands(window: owner.window)
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                           timestamp: chosen.typed, windowNumber: owner.window.windowNumber, context: nil,
                                           characters: key.characters, charactersIgnoringModifiers: key.ignoringModifiers,
                                           isARepeat: false, keyCode: key.keyCode ?? UInt16.max)
        else { return .failed("Could not create a native key event.") }
        let delivery = routeKey(event, name: key.name, code: key.code, flags: flags, in: owner,
                                from: owner.window, modal: sheet != nil, menu: NSApp?.mainMenu, using: commands)
        if let item = commands.refused {
            let test = Menus.specStep(for: item).map { "test the standard item with \($0)" } ?? "check the standard item by hand"
            return .failed("\(chord) runs the standard menu item \(Host.quote(item.title)): choose another key for the app's command, or \(test)")
        }
        var handled = delivery != .appKit
        let fallback = owner.responderShortcut
        defer { owner.responderShortcut = nil }
        guard !handled, !key.characters.isEmpty else { return .delivered(handled) }
        // The raw loop keeps spec focus independent of the system's
        // Keyboard navigation preference. Active inline editors handle
        // Tab through AppKit so they can end the edit or move cells. A text
        // area types a Tab, and Control-Tab leaves it.
        let textArea = (owner.window.firstResponder as? NSTextView)?.isFieldEditor == false
        let leaving: NSEvent.ModifierFlags = textArea ? .control : []
        if down, key.name == "Tab", modifiers == leaving || modifiers == leaving.union(.shift),
           (owner.focusResponder as? EditableLabel)?.editing != true,
           (owner.window.firstResponder as? NSTextView)?.hasMarkedText() != true {
            let loop = owner.keyViewLoop()
            if !loop.isEmpty {
                let backward = modifiers.contains(.shift)
                let index: Int
                if let current = loop.firstIndex(where: { $0 === owner.focusResponder }) {
                    index = (current + (backward ? loop.count - 1 : 1)) % loop.count
                } else {
                    index = backward ? loop.count - 1 : 0
                }
                if owner.setFocus(loop[index]) { return .delivered(handled) }
            }
        }

        if down, modifiers == [.command, .control], let opened = [" ": "the Character Viewer", "d": "Look Up"][key.name] {
            return .failed("\(chord) opens \(opened) in macOS: choose another key for the app's command")
        }
        // The menu pass already offered the chord to every item. AppKit
        // asks the window's views next, and types a Command key that none
        // of them claims. It sends no key up for one.
        if modifiers.contains(.command), !down || owner.window.performKeyEquivalent(with: event) { return .delivered(handled) }
        let responder = owner.focusResponder
        // An editable combo accepts typed input, but an arrow can enter
        // AppKit's tracking loop and wait for a physical selection.
        if responder is NSComboBox, key.name == "ArrowDown" || key.name == "ArrowUp" {
            if down { return .failed("use (choose …) to select a combo box suggestion in a spec") }
            return .delivered(handled)
        }
        if let popup = responder as? NSPopUpButton, [" ", "Enter", "ArrowDown", "ArrowUp"].contains(key.name) {
            if down {
                return .failed(popup.menu is LocalMenu ? "use (menu-button LOCATOR \"item title\") to choose from a menu button in a spec"
                    : "use (choose …) to select an item from a dropdown in a spec")
            }
            return .delivered(handled)
        }
        owner.window.sendEvent(event)
        if down, fallback?.prevented == true { handled = true }
        if let reason = specSteps?.nativeInteractionFailure { return .failed(reason) }
        return .delivered(handled)
    }

    package func say(_ line: String) { fputs(line + "\n", __stderrp) }

    /// `x,y` as a point.
    static func point(_ text: String) -> NSPoint? {
        let v = text.split(separator: ",").compactMap { Double(String($0)) }
        return v.count == 2 ? NSPoint(x: v[0], y: v[1]) : nil
    }

    /// The first list, falling back to the first outline or tile grid. Skip their rows.
    func firstList(in scope: Node? = nil) -> RowContainer? {
        var fallback: RowContainer?
        func search(_ n: Node) -> RowContainer? {
            if let box = n.view as? RowContainer {
                if fallback == nil { fallback = box }
                return box as? ListBox
            }
            for child in n.children { if let found = search(child) { return found } }
            return nil
        }
        return search(scope ?? root) ?? fallback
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

/// The standard menu commands of a spec's window, which is never the key
/// window. Editing commands run in it. The others would act on the person's
/// clipboard, screen or other apps, so the step that chose one fails.
@MainActor
final class SpecMenuCommands: MenuCommands {
    /// These change only the window.
    private static let runs: Set<String> = ["undo:", "redo:", "selectAll:", "delete:", "findInToolbar:", "toggleSidebar:", "toggleInspector:"]
    private let window: NSWindow
    private(set) var refused: NSMenuItem?

    init(window: NSWindow) { self.window = window }

    func isAvailable(_ item: NSMenuItem) -> Bool { Menus.isAvailable(item, in: window) }

    func perform(_ item: NSMenuItem) -> Bool {
        guard let action = item.action, let target = Menus.target(of: item, in: window) else { return false }
        // What the app answers is its own code, as a button's is.
        guard target is EditAnswers || Self.runs.contains(NSStringFromSelector(action)) else {
            refused = item
            return true
        }
        return NSApp.sendAction(action, to: target, from: item)
    }
}

/// A spec's hand on a row, while the app goes on by itself.
///
/// AppKit follows no mouse in a window that isn't key, and a spec leaves the keyboard to
/// the person at the Mac. So this stands in for AppKit's part of a press: it takes
/// events until the mouse is up, and then highlights the row that is under it.
@MainActor
private final class HeldPress {
    /// Longer than the wait of the step, which then names what is left.
    private static let limit = Duration.seconds(40)
    private let table: NSTableView
    private let release: NSEvent
    private let step: () async -> Host.Performed
    private let track: (() -> Void) -> Void
    private var result: Host.Performed?

    init(_ table: NSTableView, until release: NSEvent, step: @escaping () async -> Host.Performed, track: @escaping (() -> Void) -> Void) {
        (self.table, self.release, self.step, self.track) = (table, release, step, track)
    }

    /// The press comes from the run loop, as a person's does, so that turns run during
    /// it. From inside the spec's own task none would.
    func run() async -> Host.Performed {
        await withCheckedContinuation { done in
            MainActorHop.post {
                self.track(self.follow)
                done.resume()
            }
        }
        return result ?? .next
    }

    private func follow() {
        guard let window = release.window else { return }
        Task { @MainActor in
            end(await step())
        }
        let late = Task { @MainActor in
            do { try await ContinuousClock().sleep(for: Self.limit) } catch { return }
            end(.failed("the mouse was still held after 40 s, because its step did not end", nil))
        }
        defer { late.cancel() }
        while result == nil {
            _ = window.nextEvent(matching: [.leftMouseUp])
        }
        let row = table.row(at: table.convert(release.locationInWindow, from: nil))
        if row >= 0 { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
    }

    private func end(_ how: Host.Performed) {
        guard result == nil else { return }
        result = how
        NSApp.postEvent(release, atStart: false)
    }
}

extension Host {
    /// Press the row, do the next step of the spec, and let go.
    func press(_ index: Int?, of box: any RowContainer) -> Performed {
        guard let list = box as? ListBox, let index else { return .failed("select :while holds the mouse on a row of a list", nil) }
        guard let steps = specSteps, steps.next < steps.lines.count else { return .failed("select :while needs a step", nil) }
        let table = list.table
        let line = steps.lines[steps.next]
        steps.next += 1
        table.scrollRowToVisible(index)
        table.window?.contentView?.layoutSubtreeIfNeeded()
        let row = table.rect(ofRow: index).intersection(table.visibleRect)
        let place = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        guard !row.isEmpty, let window = table.window,
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: place, modifierFlags: [], timestamp: HostClock.seconds(HostClock.now()),
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return .failed("the row is not in sight", nil) }
        let held = HeldPress(table, until: up, step: { [self] in
            let result = await performed(line)
            await pending.settled(.posted)
            return result
        }, track: { list.whileTracking(from: index, $0) })
        return .later { await held.run() }
    }

    /// The step and all that it waits for.
    private func performed(_ line: SpecSteps.Line) async -> Performed {
        var performed = perform(line)
        while case .later(let work) = performed { performed = await work() }
        guard case .awaitWork = performed else { return performed }
        return await awaitedWork().map { .failed($0, nil) } ?? .next
    }

    /// Wait for the work that is under way. The answer says why it didn't end.
    func awaitedWork() async -> String? {
        let ended = await awaitWorkOrTimeout()
        if !Task.isCancelled, ended != .settled, canTurn() {
            let why = ended == .waitsForClock ? Host.onlyClockIsLeftText : "after 30 s this was still under way: \(pending.left)"
            return "\(why): \(serviceTable[8]?.updatedJobSummary() ?? "no worker pool")"
        }
        held?.awaitedWork()
        return nil
    }
}
