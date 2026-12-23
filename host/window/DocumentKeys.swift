import HostCore

/// The live document key handlers of an app, each found by its node. Its
/// window or sheet keeps them by chord (`WindowHost.shortcuts`). A batch can
/// mount a handler before its keymap or its window is there, so a handler is
/// filed at the end of the batch. A node stays in its window until it leaves.
@MainActor
final class DocumentKeys {
    final class Key {
        let node: Node
        /// Higher for a handler that was mounted later.
        let order: UInt64
        fileprivate(set) var down: Keymap?
        fileprivate(set) var up: Keymap?
        fileprivate(set) weak var window: WindowHost?
        fileprivate var filing: ShortcutIndex.Filing?
        fileprivate var waits = false
        fileprivate var asksMenu = false
        fileprivate var live = true

        fileprivate init(_ node: Node, order: UInt64) {
            self.node = node
            self.order = order
        }
    }

    private var keys: [ObjectIdentifier: Key] = [:]
    private var byOrder: [UInt64: Key] = [:]
    private var waiting: [Key] = []
    private var changed: [Key] = []
    private var mounts: UInt64 = 0
    private var visits: Int64 = 0

    func contains(_ node: Node) -> Bool { keys[ObjectIdentifier(node)] != nil }

    /// `node` has a document key handler, a new one or one in the place of
    /// another. `asksMenu` when it hears other presses than before.
    func mounted(_ node: Node, asksMenu: Bool) {
        if let key = keys[ObjectIdentifier(node)] {
            wait(for: key, asksMenu: asksMenu)
            return
        }
        mounts += 1
        let key = Key(node, order: mounts)
        keys[ObjectIdentifier(node)] = key
        byOrder[key.order] = key
        wait(for: key, asksMenu: asksMenu)
    }

    /// The keymap of `node` changed, which may have no document key handler.
    func changed(_ node: Node, asksMenu: Bool) {
        if let key = keys[ObjectIdentifier(node)] { wait(for: key, asksMenu: asksMenu) }
    }

    func released(_ node: Node) -> Key? {
        guard let key = keys.removeValue(forKey: ObjectIdentifier(node)) else { return nil }
        key.live = false
        byOrder.removeValue(forKey: key.order)
        takeOut(key)
        return key
    }

    /// Put the handlers that came or changed under their chords.
    func file(windowOf: (Node) -> WindowHost?) {
        guard !waiting.isEmpty else { return }
        // In the order of their mounts, each goes behind those before it.
        let ready = waiting.filter(\.live).sorted { $0.order < $1.order }
        waiting.removeAll()
        // Filing one goes over the newer ones that are there, so all leave first.
        for key in ready { takeOut(key) }
        for key in ready {
            key.waits = false
            key.down = keymap(of: key.node, "keydown", "keymap-down")
            key.up = keymap(of: key.node, "keyup", "keymap-up")
            key.window = windowOf(key.node)
            guard let window = key.window else { continue }
            let chords = (key.down?.chords(down: true) ?? []).union(key.up?.chords(down: false) ?? [])
            let before = window.shortcuts.visits
            key.filing = window.shortcuts.file(key.order, chords: chords)
            visits += window.shortcuts.visits - before
        }
    }

    subscript(order: UInt64) -> Key? { byOrder[order] }

    var isEmpty: Bool { keys.isEmpty }
    var hasChanged: Bool { !changed.isEmpty }

    /// Ask again about the handlers of these chords in that window.
    func menuChanged(_ chords: [Keymap.Chord], in window: WindowHost) {
        guard !window.shortcuts.isEmpty else { return }
        let before = window.shortcuts.visits
        for order in window.shortcuts.all(of: chords) {
            guard let key = byOrder[order], !key.asksMenu else { continue }
            key.asksMenu = true
            changed.append(key)
        }
        visits += window.shortcuts.visits - before
    }

    /// The handlers that a menu item can have come to shadow, or no longer
    /// shadows, since the last call.
    func takeChanged() -> [Key] {
        defer { changed.removeAll() }
        for key in changed { key.asksMenu = false }
        return changed.filter(\.live)
    }

    /// The handlers that mounting and releasing went over since the last call.
    func takeVisits() -> Int64 {
        defer { visits = 0 }
        return visits
    }

    private func wait(for key: Key, asksMenu: Bool) {
        if asksMenu, !key.asksMenu {
            key.asksMenu = true
            changed.append(key)
        }
        guard !key.waits else { return }
        key.waits = true
        waiting.append(key)
    }

    private func takeOut(_ key: Key) {
        guard let filing = key.filing else { return }
        key.filing = nil
        guard let window = key.window else { return }
        let before = window.shortcuts.visits
        window.shortcuts.remove(filing)
        visits += window.shortcuts.visits - before
    }

    private func keymap(of node: Node, _ type: String, _ name: String) -> Keymap? {
        guard let listener = node.listeners[type], listener.kind == 4, listener.policies & 16 != 0 else { return nil }
        return node.attrs[name].map { Keymap($0) }
    }
}
