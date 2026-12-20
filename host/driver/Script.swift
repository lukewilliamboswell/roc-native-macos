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

    /// Press and release `chord` (`cmd+shift+n`: modifiers cmd, ctrl, alt
    /// (opt), shift, then the key), as typed in the window: whether the app
    /// heard it, or nil for an unknown modifier.
    func press(_ chord: String) -> Bool? {
        var parts = chord.split(separator: "+").map(String.init)
        let name = parts.popLast() ?? ""
        var flags: UInt8 = 0
        for p in parts {
            switch p {
            case "ctrl": flags |= 1
            case "alt", "opt": flags |= 2
            case "shift": flags |= 4
            case "cmd": flags |= 8
            default: return nil
            }
        }
        let code = Keymap.asciiLetter(name).map { "Key" + String(UnicodeScalar($0 - 0x20)) } ?? Keymap.asciiDigit(name).map { "Digit" + String(UnicodeScalar($0)) } ?? name
        let prevented = deliverKey(down: true, key: name, code: code, flags: flags, target: nil, inText: false, in: primaryWindow)
        _ = deliverKey(down: false, key: name, code: code, flags: flags, target: nil, inText: false, in: primaryWindow)
        return prevented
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
