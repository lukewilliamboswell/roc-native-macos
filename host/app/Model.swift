// The node tree mirroring what the engine built.

import AppKit
import HostCore

// MARK: - The node tree

/// One node the engine created (or one cloned from a row template, which
/// has no engine id of its own).
/// What the next layout pass owes a node.
enum RefreshMark: UInt8 {
    case none
    /// The view takes in new state that moves and resizes nothing.
    case state
    /// The window is laid out again too.
    case layout
}

/// An element that a person pointed at, for as long as the app keeps it.
struct WeakNode {
    private(set) weak var node: Node?
    init(_ node: Node?) { self.node = node }
}

@MainActor
final class Node {
    enum Kind { case element(String), text, comment }

    let kind: Kind
    var elementKind: (any ElementKind)?
    var id: UInt32?
    var announcementID: UInt32?
    var text = ""
    var attrs: [String: String] = [:]
    /// What the person did to it that waits for its turn.
    var edits: WaitingEdits?
    /// How the layout rules measure and place its view (LayoutBridge.swift).
    var item: LayoutItem?
    /// Whether the author has been told that its content is cut off.
    var toldOverflow = (across: false, down: false)
    /// The parent, held strongly (a weak reference costs every node a side
    /// table and slow reference counting, a third of a million-row mount);
    /// `Host.forget` and `detach` let go of it.
    var parent: Node?
    /// The fonts around it, once something asked (`Host.fonts`).
    var fonts: FontScope?
    /// A list row not built yet: its template and hole values
    /// (`Host.materialize`).
    var lazy: LazyRow?
    /// Whether the node is in the host's `dirty` list, and why.
    var marked = RefreshMark.none
    /// The children, in order. Changes are merged in when the children are
    /// next read, so a batch that removes, inserts or moves many children of
    /// one parent (a list's rows: a filter narrowing or widening a million
    /// of them) costs one pass over the children, not one pass each. They are
    /// also merged once they outnumber the children. A
    /// detached child stays in `storage` until then; an inserted one waits
    /// in `pending` with the child it goes before.
    var children: [Node] {
        compact()
        return storage
    }
    /// Whether this is `node` or below it.
    func isInside(_ node: Node) -> Bool {
        var cursor: Node? = self
        while let current = cursor, current !== node { cursor = current.parent }
        return cursor != nil
    }

    private var storage: [Node] = []
    private var stale = 0
    private var pending: [(child: Node, before: Node?, tag: Int)] = []
    /// This node's place among its parent's children: `stored` in its
    /// `storage`, or waiting in its `pending` under `tag`.
    private var stored = false
    private var tag = 0
    private static var tags = 0

    /// Merges the changes in, and lets go of the children that were detached.
    func compact() {
        guard stale > 0 || !pending.isEmpty else { return }
        // Each anchor's waiting children, in the order they were inserted;
        // they go just before it, where it stood when they were inserted.
        var before: [ObjectIdentifier: [Node]] = [:]
        var last: [Node] = []
        for entry in pending where entry.child.parent === self && entry.child.tag == entry.tag {
            if let anchor = entry.before {
                before[ObjectIdentifier(anchor), default: []].append(entry.child)
            } else {
                last.append(entry.child)
            }
        }
        var merged: [Node] = []
        merged.reserveCapacity(storage.count + pending.count)
        for child in storage {
            if !before.isEmpty, let waiting = before[ObjectIdentifier(child)] { merged.append(contentsOf: waiting) }
            if child.parent === self && child.stored { merged.append(child) }
        }
        merged.append(contentsOf: last)
        for child in merged { child.stored = true }
        storage = merged
        pending = []
        stale = 0
    }

    /// Drop every child (the caller forgets them).
    func removeAllChildren() {
        for child in storage where child.parent === self { child.parent = nil }
        for entry in pending where entry.child.parent === self { entry.child.parent = nil }
        storage = []
        pending = []
        stale = 0
    }

    /// Event type → (handler number, payload kind).
    var listeners: [String: (handler: UInt32, kind: UInt8, policies: UInt32)] = [:]

    /// A shortcut hears the keys of its whole window. The engine marks only a handler
    /// that is outside all rows so, and a window can be made from a row.
    func listen(_ type: String, handler: UInt32, kind: UInt8, policies: UInt32) {
        listeners[type] = (handler, kind, name == "ui-shortcut" && kind == 4 ? policies | Self.documentKeyPolicy : policies)
    }

    /// Whether the listener is for the keys of the whole window, wherever the focus is.
    func hearsDocument(_ type: String) -> Bool {
        listeners[type].map { $0.kind == 4 && $0.policies & Self.documentKeyPolicy != 0 } ?? false
    }

    private static let documentKeyPolicy: UInt32 = 16

    /// Whether it only answers keys or commands of its window, and draws nothing.
    var isWindowCommand: Bool {
        name.map { ShortcutKind.names.contains($0) || EditCommandKind.names.contains($0) } ?? false
    }
    /// Where a row's template puts one of its values: the row itself or a
    /// node below it, which the row already owns.
    struct Target {
        unowned let node: Node
        let attr: String?
    }
    /// A row root's hole targets, by the template's hole index.
    var holes: [Target] = []
    var view: NSView?
    weak var sheetWindow: WindowHost?
    weak var documentWindow: WindowHost?

    /// The mark of `RemovedNodes` once the engine has removed the node.
    private var removed: UInt32 = 0

    init(_ kind: Kind) { self.kind = kind }

    deinit {
        if removed != 0 { RemovedNodes.free(removed) }
    }

    func noteRemoved() {
        if removed == 0 { removed = RemovedNodes.remove() }
    }

    var name: String? { if case .element(let n) = kind { return n } else { return nil } }

    /// The name used to select children in ordinary page layout. Window
    /// chrome and declarations stay in the engine tree for updates.
    var layoutName: String? {
        guard let name, name != "ui-status-bar", name != "ui-backdrop", name != "ui-dock-tile", name != "ui-status-item", name != "ui-announce",
              name != "ui-list-question", !Menus.elementNames.contains(name), !ToolbarDelegate.elementNames.contains(name) else { return nil }
        return name
    }

    /// Fixed positions can hold an announcement without a native view.
    var isLayoutSlot: Bool { layoutName != nil || name == "ui-announce" }

    var textContent: String {
        switch kind {
        case .text: return text
        case .comment: return ""
        case .element("ui-status-text"): return attrs["text"] ?? ""
        case .element("ui-editable-text"): return attrs["value"] ?? ""
        case .element: return children.map(\.textContent).joined()
        }
    }

    /// The first text the row shows, without building a deferred row.
    var firstText: String? {
        func value(_ target: Node, _ path: [Int], _ attr: String?) -> String? {
            guard let lazy else { return attr.map { target.attrs[$0] ?? "" } ?? target.text }
            for (index, hole) in lazy.template.holes.enumerated() where hole.kind != 3 && hole.attr == attr && hole.path == path {
                return lazy.values[index]
            }
            return attr.map { target.attrs[$0] ?? "" } ?? target.text
        }
        func search(_ target: Node, _ path: [Int]) -> String? {
            switch target.kind {
            case .comment: return nil
            case .text: return value(target, path, nil).flatMap { $0.isEmpty ? nil : $0 }
            case .element("ui-editable-text"): return value(target, path, "value")
            case .element:
                for (index, child) in target.children.enumerated() {
                    if let text = search(child, path + [index]) { return text }
                }
                return nil
            }
        }
        return search(lazy?.template.root ?? self, [])
    }

    /// The children, with those of a `ui-font` in its place. It is no part of a window.
    var windowParts: [Node] { children.flatMap { $0.name == "ui-font" ? $0.windowParts : [$0] } }

    func clone() -> Node {
        let copy = Node(kind)
        copy.text = text
        copy.attrs = attrs
        copy.listeners = listeners
        for child in children { copy.append(child.clone()) }
        return copy
    }

    func append(_ child: Node) { insert(child, before: nil) }

    /// Insert `child` before `before`, or last (merged in when the
    /// children are next read). An anchor that is itself waiting is merged
    /// in first, so every waiting child's anchor has its place.
    func insert(_ child: Node, before: Node?) {
        if let before, before.parent === self, !before.stored { compact() }
        if child.parent === self { stale += 1 }
        child.parent = self
        child.stored = false
        Node.tags += 1
        child.tag = Node.tags
        pending.append((child, before.flatMap { $0.parent === self ? $0 : nil }, child.tag))
        compactOutgrown()
    }

    func detach() {
        let parent = parent
        self.parent = nil
        stored = false
        parent?.stale += 1
        parent?.compactOutgrown()
    }

    /// Nobody reads the children of a hidden window, so changes that outnumber them are
    /// merged here. Removed children then don't pile up, and each change still costs the same.
    private func compactOutgrown() {
        if stale + pending.count > storage.count + 64 { compact() }
    }

    func walk(_ visit: (Node) -> Void) {
        visit(self)
        for child in children { child.walk(visit) }
    }
}

/// A row template: its node tree and its hole table.
@MainActor
struct Template {
    struct Hole {
        let kind: UInt8
        let path: [Int]
        let attr: String?
    }
    let root: Node
    let holes: [Hole]
    let hasPresentationNodes: Bool
    /// Where the nodes are that hear the keys of the whole window.
    let documentKeys: [[Int]]
    /// Whether a list row of it can wait to be built: its holes are only
    /// text, attributes and listeners, none an engine id or a ref, which
    /// commands could name before the row is shown.
    var deferrable: Bool { !hasPresentationNodes && holes.allSatisfy { $0.kind != 4 && $0.kind != 5 } }
}

/// A list row's template and the values of its holes, kept up to date by
/// `TEXT`, `HATTR` and `HPROP` until the row is built.
@MainActor
final class LazyRow {
    let template: Template
    var values: [String?]
    init(template: Template, values: [String?]) {
        self.template = template
        self.values = values
    }
}
