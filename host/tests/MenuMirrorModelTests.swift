import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum MenuMirrorModelTests {
    static let model = "menu_mirror"

    @MainActor
    private final class Replay {
        let root = Node(.element("ui-vstack"))
        let file = NSMenu(title: "File")
        private let bar = HostMenuBar()
        private var groups: [Int: Node] = [:]
        private var trackedMenus: [Int: NSMenu] = [:]
        private var nodes: [Int: Node] = [:]
        private var held: [Int: (node: Node, item: NSMenuItem)] = [:]
        private var dirty: Set<Int> = []
        private var projectionDirty = false
        private(set) var hasSheet = false
        private var retired = false
        private var attempt = -1
        private(set) var validated = false
        private(set) var sent: [ItfValue] = []

        private lazy var mirror = Menus.Mirror(standard: standard, blocked: { [unowned self] _ in hasSheet },
                                              dispatch: { [unowned self] node, type in
            // The host turns the tick over at the turn. Nothing waits here.
            let payload = type != "change" ? "" : node.attrs["checked"] == "true" ? "false" : "true"
            sent.append(.record(["item": .int(Int(node.id ?? UInt32.max)),
                                 "kind": .text(type), "value": .text(payload)]))
            return true
        })
        private let standard: Menus.StandardBar

        init() {
            _ = NSApplication.shared
            let header = bar.addItem(withTitle: "File", action: nil, keyEquivalent: "")
            header.submenu = file
            let close = file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            close.tag = -1
            let labels = Dictionary(uniqueKeysWithValues: [header, close].map { (ObjectIdentifier($0), MenuBarDump.Label($0)) })
            standard = Menus.StandardBar(bar: bar, slots: ["file": .init(menu: file, anchor: close)], items: labels)
        }

        func close() {
            mirror.retire()
            root.walk { $0.parent = nil }
        }

        func mountBar(_ id: Int) throws {
            let bar = Node(.element("ui-menu-bar"))
            bar.id = UInt32(id)
            let slot = Node(.element("ui-menu"))
            slot.attrs["slot"] = "file"
            let group = Node(.element("ui-menu"))
            group.id = UInt32(id)
            group.attrs["title"] = "Recent \(id)"
            root.append(bar)
            bar.append(slot)
            slot.append(group)
            mirror.mount(bar)
            mirror.mount(slot)
            mirror.mount(group)
            groups[id] = group
            let item = try require(mirror.item(group), "Missing nested menu.")
            item.tag = id
            trackedMenus[id] = try require(item.submenu, "Missing native submenu.")
            projectionDirty = true
        }

        func insertItem(_ id: Int, in bar: Int) throws {
            let group = try require(groups[bar], "Missing parent menu.")
            if let node = nodes[id] {
                group.append(node)
                mirror.mark(group)
                try check(mirror.item(node) === held[id]?.item, "Moving an item replaced its native sender.")
            } else {
                let node = Node(.element("ui-menu-item"))
                node.id = UInt32(id)
                node.attrs = ["title": "Original", "enabled": "true", "checked": "false"]
                group.append(node)
                mirror.mount(node)
                let item = try require(mirror.item(node), "Mount did not create a native item.")
                item.tag = id
                nodes[id] = node
                held[id] = (node, item)
            }
            dirty.insert(bar)
        }

        func removeItem(_ id: Int) throws {
            let node = try require(nodes.removeValue(forKey: id), "Missing item to remove.")
            let parent = try require(node.parent?.id, "Missing menu for item.")
            mirror.mark(node.parent)
            node.detach()
            mirror.forget(node)
            dirty.insert(Int(parent))
        }

        func setItemAttr(_ id: Int, renamed: Bool, enabled: Bool, checked: Bool) throws {
            let node = try require(nodes[id], "Missing item for attributes.")
            for (attr, value) in [("title", renamed ? "Renamed" : "Original"),
                                  ("enabled", String(enabled)), ("checked", String(checked))] {
                node.attrs[attr] = value
                mirror.attribute(node, attr)
            }
            try check(mirror.item(node) === held[id]?.item, "Attribute updates replaced the native item.")
        }

        func forget(_ id: Int) throws {
            let group = try require(groups.removeValue(forKey: id), "Missing group to forget.")
            let slot = try require(group.parent, "Missing slot to forget.")
            let bar = try require(slot.parent, "Missing bar to forget.")
            if mirror.activeBar === bar { projectionDirty = true }
            for node in [group, slot, bar] {
                mirror.forget(node)
                node.detach()
            }
        }

        func rebuild() {
            mirror.rebuildMarked()
            dirty.removeAll()
            projectionDirty = false
        }

        func beginTracking(_ id: Int) throws {
            let menu = try require(trackedMenus[id], "Missing tracking menu.")
            try check(menu.delegate === mirror, "The mirror is missing as menu delegate.")
            menu.delegate?.menuWillOpen?(menu)
        }

        func endTracking(_ id: Int) throws {
            let menu = try require(trackedMenus[id], "Missing closing menu.")
            menu.delegate?.menuDidClose?(menu)
        }

        func validate(_ id: Int) throws {
            attempt = id
            let item = try require(held[id]?.item, "Missing native sender to validate.")
            let validator = try require(item.target as? NSMenuItemValidation, "The action target has no validator.")
            validated = validator.validateMenuItem(item)
        }

        func choose(_ id: Int) throws {
            attempt = id
            let item = try require(held[id]?.item, "Missing native sender.")
            let action = try require(item.action, "Missing menu action.")
            try check(NSApp.sendAction(action, to: item.target, from: item), "AppKit did not call the native selector.")
        }

        func retire() {
            mirror.retire()
            root.walk { $0.parent = nil }
            root.removeAllChildren()
            groups.removeAll()
            nodes.removeAll()
            dirty.removeAll()
            projectionDirty = false
            retired = true
        }

        func clearOutput() {
            attempt = -1
            validated = false
            sent.removeAll()
        }

        func setSheet(_ value: Bool) { hasSheet = value }

        var fileEntries: [Int] { file.items.map(\.tag) }
        func nativeChildren(_ id: Int) -> [Int] { trackedMenus[id]?.items.map(\.tag) ?? [] }
        func nativeState(_ id: Int) -> NSControl.StateValue? { held[id]?.item.state }

        var state: ItfValue {
            func list(_ items: [Int]) -> ItfValue { .list(items.map(ItfValue.int)) }
            func map<T>(_ input: [Int: T], _ encode: (Int, T) -> ItfValue) -> ItfValue {
                .map(Dictionary(uniqueKeysWithValues: input.map { (.int($0.key), encode($0.key, $0.value)) }))
            }
            func attributes(_ title: String, _ enabled: Bool, _ checked: Bool) -> [String: ItfValue] {
                ["title": .text(title), "enabled": .bool(enabled), "checked": .bool(checked)]
            }
            let native = held.compactMapValues { mirror.item($0.node) }
            let tracking = trackedMenus.compactMap { mirror.tracking.contains(ObjectIdentifier($0.value)) ? $0.key : nil }
            return .record(["state": .record([
                "mounted": list(root.children.compactMap { $0.id.map(Int.init) }),
                "active": .int(mirror.activeBar?.id.map(Int.init) ?? -1), "file": list(fileEntries),
                "tree": map(groups) { _, group in list(group.children.compactMap { $0.id.map(Int.init) }) },
                "items": map(nodes) { _, node in
                    var fields = attributes(node.attrs["title"] ?? "", node.attrs["enabled"] != "false",
                                            node.attrs["checked"] == "true")
                    fields["parent"] = .int(node.parent?.id.map(Int.init) ?? -1)
                    return .record(fields)
                },
                "native": map(native) { _, item in .record(attributes(item.title, item.isEnabled, item.state == .on)) },
                "children": map(groups) { id, _ in list(nativeChildren(id)) },
                "dirty": .set(Set(dirty.map(ItfValue.int))), "projectionDirty": .bool(projectionDirty),
                "held": .set(Set(held.keys.map(ItfValue.int))), "tracking": .set(Set(tracking.map(ItfValue.int))),
                "hasSheet": .bool(hasSheet), "retired": .bool(retired),
                "attempt": .int(attempt), "validated": .bool(validated), "sent": .list(sent),
            ])])
        }

        func perform(_ step: ItfTrace.State) throws {
            func number(_ name: String) throws -> Int {
                try require(step.picks[name]?.int, "Missing \(name) in \(step.action).")
            }
            func boolean(_ name: String) throws -> Bool {
                guard case .bool(let value) = step.picks[name] else { throw ItfProblem("Missing \(name) in \(step.action).") }
                return value
            }
            clearOutput()
            switch step.action {
            case "init": break
            case "mountBar": try mountBar(number("bar"))
            case "insertItem": try insertItem(number("itemId"), in: number("bar"))
            case "removeItem": try removeItem(number("itemId"))
            case "setItemAttr": try setItemAttr(number("itemId"), renamed: boolean("renamed"),
                                                enabled: boolean("isEnabled"), checked: boolean("checked"))
            case "rebuildMarked": rebuild()
            case "forget": try forget(number("bar"))
            case "beginTracking": try beginTracking(number("bar"))
            case "endTracking": try endTracking(number("bar"))
            case "validateMenuItem": try validate(number("itemId"))
            case "itemChosen": try choose(number("itemId"))
            case "attachSheet": setSheet(true)
            case "endSheet": setSheet(false)
            case "retire": retire()
            default: throw ItfProblem("Unknown menu mirror action \(step.action).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Replay()
        defer { run.close() }
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step)
                try check(run.state == step.values, "Menu state differs after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    private static func withOpenMenu(_ body: (Replay) throws -> Void) throws {
        let run = Replay()
        defer { run.close() }
        try run.mountBar(0)
        try run.insertItem(0, in: 0)
        run.rebuild()
        try run.beginTracking(0)
        try body(run)
    }

    private static func event(_ id: Int, _ value: Bool) -> ItfValue {
        .record(["item": .int(id), "kind": .text("change"), "value": .text(String(value))])
    }

    static let cases: [Case] = [
        Case("MenuMirrorModelTests.itemRemovedWhileMenuOpenTest") {
            try withOpenMenu { run in
                try run.validate(0)
                try check(run.validated, "The mounted command was unavailable.")
                try run.removeItem(0)
                try check(run.nativeChildren(0) == [0], "The old native row was not available before rebuild.")
                try run.validate(0)
                try run.choose(0)
                try check(!run.validated && run.sent.isEmpty, "The removed native row dispatched during tracking.")
                run.rebuild()
                try check(run.nativeChildren(0).isEmpty, "A rebuild retained a removed menu item.")
            }
        },
        Case("MenuMirrorModelTests.itemDisabledWhileMenuOpenTest") {
            try withOpenMenu { run in
                try run.validate(0)
                try check(run.validated, "The mounted command was unavailable.")
                try run.setItemAttr(0, renamed: true, enabled: false, checked: true)
                try run.validate(0)
                try run.choose(0)
                try check(!run.validated && run.sent.isEmpty, "The disabled menu item dispatched during tracking.")
                try run.setItemAttr(0, renamed: false, enabled: true, checked: true)
                try run.choose(0)
                try check(run.sent == [event(0, false)] && run.nativeState(0) == .on,
                          "The toggle did not request the inverse without changing the checkmark.")
            }
        },
        Case("MenuMirrorModelTests.secondBarMountsThenGoesTest") {
            try withOpenMenu { run in
                try run.endTracking(0)
                try run.mountBar(1)
                run.rebuild()
                try check(run.fileEntries == [1, -1], "The second bar did not replace the first around Close Window.")
                try run.choose(0)
                try check(run.sent.isEmpty, "An item in the inactive bar dispatched.")
                try run.forget(1)
                run.rebuild()
                try run.choose(0)
                try check(run.fileEntries == [0, -1] && run.sent == [event(0, true)], "The first bar was not restored.")
            }
        },
        Case("MenuMirrorModelTests.eachItemsReorderedTest") {
            try withOpenMenu { run in
                try run.insertItem(1, in: 0)
                run.rebuild()
                try run.insertItem(0, in: 0)
                try check(run.nativeChildren(0) == [0, 1], "A move rebuilt the native menu inside the batch.")
                run.rebuild()
                try check(run.nativeChildren(0) == [1, 0], "The native menu did not preserve the new order.")
            }
        },
        Case("MenuMirrorModelTests.reloadWhileMenuOpenTest") {
            try withOpenMenu { run in
                run.retire()
                try run.validate(0)
                try run.choose(0)
                try check(run.fileEntries == [-1] && !run.validated && run.sent.isEmpty, "A retired action remained available.")
            }
        },
        Case("MenuMirrorModelTests.choiceUnderSheetRefusedTest") {
            try withOpenMenu { run in
                try run.validate(0)
                try check(run.validated, "The mounted command was unavailable.")
                run.setSheet(true)
                try run.validate(0)
                try run.choose(0)
                try check(!run.validated && run.sent.isEmpty, "The nested command dispatched under a sheet.")
                run.setSheet(false)
                try run.choose(0)
                try check(run.sent == [event(0, true)], "The nested command did not resume after the sheet.")
            }
        },
        Case("MenuMirrorModelTests.seededWalk") { try seededWalk() },
        Case("MenuMirrorModelTests.onlyMovedItemsGoIn") { try onlyMovedItemsGoIn() },
        Case("MenuMirrorModelTests.templateMovesRouteToClone") { try templateMovesRouteToClone() },
        Case("MenuMirrorModelTests.deleteKeyEquivalents") { try deleteKeyEquivalents() },
        Case("MenuMirrorModelTests.shiftTellsLettersApart") { try shiftTellsLettersApart() },
        Case("MenuMirrorModelTests.unmodifiedBackspaceIsFatal", fatalMessage: "invalid menu key \"Backspace\"") {
            try invalidDeleteKey("Backspace", modifiers: "-----")
        },
        Case("MenuMirrorModelTests.shiftDeleteIsFatal", fatalMessage: "invalid menu key \"Delete\"") {
            try invalidDeleteKey("Delete", modifiers: "--S--")
        },
    ]

    private static func seededWalk() throws {
        var seed: UInt64 = 113
        func pick(_ bound: UInt64) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % bound)
        }
        for _ in 0..<8 {
            let run = Replay()
            defer { run.close() }
            var order: [[Int]] = [[], []]
            var enabled: [Int: Bool] = [:]
            var checked: [Int: Bool] = [:]
            var seen: Set<Int> = []
            try run.mountBar(0)
            try run.mountBar(1)
            run.rebuild()
            try run.beginTracking(1)
            for _ in 0..<70 {
                let id = pick(4)
                run.clearOutput()
                switch pick(6) {
                case 0:
                    let bar = order.firstIndex(where: { $0.contains(id) }) ?? pick(2)
                    try run.insertItem(id, in: bar)
                    order[bar].removeAll { $0 == id }
                    order[bar].append(id)
                    if seen.insert(id).inserted || enabled[id] == nil {
                        enabled[id] = true
                        checked[id] = false
                    }
                case 1:
                    if let bar = order.firstIndex(where: { $0.contains(id) }) {
                        try run.removeItem(id)
                        order[bar].removeAll { $0 == id }
                        enabled[id] = nil
                        checked[id] = nil
                    }
                case 2:
                    if enabled[id] != nil {
                        let active = pick(2) == 0
                        let value = pick(2) == 0
                        try run.setItemAttr(id, renamed: pick(2) == 0, enabled: active, checked: value)
                        enabled[id] = active
                        checked[id] = value
                    }
                case 3: run.setSheet(!run.hasSheet)
                case 4:
                    run.rebuild()
                    try check(run.fileEntries == [1, -1] && run.nativeChildren(0) == order[0] &&
                              run.nativeChildren(1) == order[1], "The rebuilt bar or ordered children differ from the engine tree.")
                default:
                    if seen.contains(id) {
                        let allowed = enabled[id] == true && order[1].contains(id) && !run.hasSheet
                        try run.validate(id)
                        try run.choose(id)
                        try check(run.validated == allowed && run.sent == (allowed ? [event(id, checked[id] == false)] : []),
                                  "A native command disagreed with current validation or toggle state.")
                        if let value = checked[id] {
                            try check(run.nativeState(id) == (value ? .on : .off), "A choice changed the engine checkmark.")
                        }
                    }
                }
            }
            run.retire()
            try check(run.fileEntries == [-1], "Retiring did not restore Close Window.")
        }
    }

    private static func templateMovesRouteToClone() throws {
        try AlertTests.withHost { host in
            // A clone's child has no engine ID. Its handler must route to
            // the row root, including after a key property hole is replaced.
            func name(_ bytes: inout [UInt8], _ value: String) {
                bytes.append(0)
                Wire.putStr(&bytes, "")
                Wire.putStr(&bytes, value)
            }
            var template: [UInt8] = [1]
            name(&template, "ui-menu")
            template += [0, 0, 1, 1]
            name(&template, "ui-menu-item")
            template += [0, 2]
            name(&template, "title")
            Wire.putStr(&template, "Open")
            name(&template, "checked")
            Wire.putStr(&template, "false")
            template += [0, 3, 2, 0]
            name(&template, "title")
            template += [6, 1, 1, 0, 4, 3, 1, 1, 0, 19]
            Wire.putStr(&template, "change")
            template.append(0)
            Wire.putU32(&template, 0)

            var define: [UInt8] = [7]
            Wire.putU32(&define, 21)
            Wire.putU32(&define, UInt32(template.count))
            define += template
            func clone(_ id: UInt32, _ title: String, _ key: String) -> [UInt8] {
                var bytes: [UInt8] = [1]
                for n in [id, 2, 0, 21] { Wire.putU32(&bytes, n) }
                bytes.append(1)
                Wire.putStr(&bytes, title)
                Wire.putStr(&bytes, key)
                return bytes
            }
            var batch = menuBatch("Open Recent")
            batch += define
            batch += clone(3, "One", "pa----P1:a")
            batch += clone(4, "Two", "pa----P1:b")
            host.apply(batch)
            let group = try require(host.menuMirror.item(host.node(2))?.submenu, "Missing native recent menu.")
            let child = try require(host.node(3).children.first, "Missing clone child.")
            let sender = try require(host.menuMirror.item(child), "Missing native clone item.")
            let action = try require(sender.action, "Missing clone selector.")
            try check(child.id == nil && group.items.map(\.title) == ["One", "Two"] &&
                      sender.keyEquivalent == "a" && sender.keyEquivalentModifierMask == .command,
                      "The cloned template lost its native titles or Primary chord.")

            var move: [UInt8] = [4]
            Wire.putU32(&move, 4)
            Wire.putU32(&move, 3)
            var prop: [UInt8] = [22]
            Wire.putU32(&prop, 3)
            prop.append(1)
            Wire.putStr(&prop, "pa----P1:d")
            group.delegate?.menuWillOpen?(group)
            defer { group.delegate?.menuDidClose?(group) }
            host.apply([0] + move + prop)
            try check(group.items.map(\.title) == ["Two", "One"] && host.menuMirror.item(child) === sender &&
                      sender.keyEquivalent == "d", "A MOVE or key property hole replaced or lost the cloned native item.")
            let validator = try require(sender.target as? NSMenuItemValidation, "Missing clone validator.")
            try check(validator.validateMenuItem(sender), "The mounted clone was unavailable.")
            host.post { host.apply([0] + AlertTests.elem("ui-sheet", 5, in: 0)) }
            try MainLoop.wait { host.primaryWindow.drivenSheet != nil }
            try check(host.primaryWindow.drivenSheet != nil && !validator.validateMenuItem(sender) &&
                      NSApp.sendAction(action, to: sender.target, from: sender) && AlertTests.events.isEmpty,
                      "A posted sheet did not block the tracked clone.")
            host.apply([0] + AlertTests.remove(5))
            try check(NSApp.sendAction(action, to: sender.target, from: sender), "The clone selector did not run.")
            let receipt = try require(AlertTests.events.last, "The clone did not dispatch.")
            try check(receipt.node == 3 && receipt.handler == 19 && receipt.payload == Array("true".utf8) && sender.state == .off,
                      "The cloned toggle sent the wrong route or changed its checkmark.")
            host.apply([0] + AlertTests.remove(3))
            try check(group.items.map(\.title) == ["Two"] && NSApp.sendAction(action, to: sender.target, from: sender) &&
                      AlertTests.events.count == 1, "A removed clone still dispatched while its menu was open.")
        }
    }

    /// Put random orders of items in the standard Window menu, where AppKit
    /// adds its own, and in a menu of the app. Each new or moved item goes in
    /// once, and nothing else does.
    private static func onlyMovedItemsGoIn() throws {
        let bar = NSMenu(), window = NSMenu(title: "Window")
        bar.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        let zoom = window.addItem(withTitle: "Zoom", action: nil, keyEquivalent: "")
        window.addItem(withTitle: "Bring All to Front", action: nil, keyEquivalent: "")
        let mirror = Menus.Mirror(standard: .init(bar: bar, slots: ["window": .init(menu: window, anchor: zoom, afterAnchor: true)], items: [:]),
                                  blocked: { _ in false }, dispatch: { _, _ in true })
        defer { mirror.retire() }
        func node(_ name: String, in parent: Node?, _ attrs: [String: String] = [:]) -> Node {
            let node = Node(.element(name))
            node.attrs = attrs
            parent?.append(node)
            mirror.mount(node)
            return node
        }
        let declared = node("ui-menu-bar", in: nil)
        defer { declared.walk { $0.parent = nil } }
        let slot = node("ui-menu", in: declared, ["slot": "window"])
        let own = node("ui-menu", in: declared, ["title": "Own"])
        var held: [ObjectIdentifier: [String]] = [:]
        mirror.rebuildMarked()
        try check(mirror.takeInsertions() == 1, "The app's own menu did not go into the bar once.")
        var seed: UInt64 = 271
        func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }
        for step in 0..<150 {
            for parent in [slot, own] where draw(2) == 0 {
                let old = held[ObjectIdentifier(parent), default: []]
                for child in parent.children where draw(4) == 0 {
                    child.detach()
                    mirror.mark(parent)
                    mirror.forget(child)
                }
                for child in parent.children where draw(4) == 0 {
                    child.detach()
                    parent.insert(child, before: parent.children.isEmpty ? nil : parent.children[draw(parent.children.count)])
                    mirror.mark(parent)
                }
                for count in 0..<draw(4) where parent.children.count < 7 {
                    _ = node("ui-menu-item", in: parent, ["title": "\(step).\(count)"])
                }
                mirror.rebuildMarked()
                let wanted = parent.children.compactMap { $0.attrs["title"] }
                held[ObjectIdentifier(parent)] = wanted
                // The most items that can stay, by trying every choice.
                let places = wanted.map { old.firstIndex(of: $0) }
                let most = (0..<(1 << places.count)).filter { choice in
                    let run = places.indices.filter { choice & (1 << $0) != 0 }.map { places[$0] }
                    return !run.contains(nil) && zip(run, run.dropFirst()).allSatisfy { $0! < $1! }
                }.map(\.nonzeroBitCount).max() ?? 0
                let inserted = Int(mirror.takeInsertions())
                let native = parent === slot ? window : try require(mirror.item(own)?.submenu, "Missing the app's menu.")
                let shown = native.items.map(\.title).filter { $0.contains(".") }
                try check(shown == wanted, "The menu shows \(shown), and the page has \(wanted).")
                try check(inserted == wanted.count - most,
                          "\(inserted) items went into the menu to get from \(old) to \(wanted).")
            }
            if step % 40 == 20 { window.insertItem(withTitle: "AppKit \(step)", action: nil, keyEquivalent: "", at: draw(window.numberOfItems + 1)) }
            try check(window.items.first { $0 === zoom } != nil && window.items.contains { $0.title == "Bring All to Front" }, "A standing item left the menu.")
        }
    }

    /// A spec's key reaches the item that a keyboard's key reaches.
    private static func shiftTellsLettersApart() throws {
        try AlertTests.withHost { host in
            var batch = menuBatch("Letters")
            for (id, map) in [(UInt32(3), "pa----P1:n"), (4, "pa--S-P1:n")] {
                batch += AlertTests.elem("ui-menu-item", id, in: 2) + AlertTests.attr("title", "Item \(id)", at: id)
                batch += AlertTests.attr("keymap-down", map, at: id) + [11]
                Wire.putU32(&batch, id)
                Wire.putU32(&batch, id)
                Wire.putStr(&batch, "select")
                batch.append(0)
                Wire.putU32(&batch, 0)
            }
            host.apply(batch)
            let menu = try require(host.menuMirror.item(host.node(2))?.submenu, "Missing the app's menu.")
            for (flags, id) in [(NSEvent.ModifierFlags.command, UInt32(3)), ([.command, .shift], 4)] {
                let key = Keymap.specKey("n", flags: Menus.keyFlags(flags))
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                         windowNumber: 0, context: nil, characters: key.characters,
                                                         charactersIgnoringModifiers: key.ignoringModifiers, isARepeat: false,
                                                         keyCode: key.keyCode ?? .max), "Could not create a key event.")
                AlertTests.events.removeAll()
                try check(Menus.performKeyEquivalent(event, in: menu, using: AppKitMenuCommands()), "No item took the key.")
                let heard = AlertTests.events.map(\.handler)
                try check(heard == [id], "The items \(heard) heard the key of item \(id).")
            }
        }
    }

    private static func deleteKeyEquivalents() throws {
        try AlertTests.withHost { host in
            host.apply(menuBatch("Delete Tests"))
            let native = try require(host.menuMirror.item(host.node(2))?.submenu, "Missing native key-equivalent menu.")
            for (name, scalar, code, id): (String, Int, UInt16, UInt32) in
                [("Backspace", NSDeleteCharacter, 51, 3), ("Delete", NSDeleteFunctionKey, 117, 4)] {
                var listen: [UInt8] = [11]
                Wire.putU32(&listen, id)
                Wire.putU32(&listen, id + 10)
                Wire.putStr(&listen, "select")
                listen.append(0)
                Wire.putU32(&listen, 0)
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-menu-item", id, in: 2)
                batch += AlertTests.attr("title", name, at: id)
                batch += AlertTests.attr("keymap-down", "pa----P\(name.utf8.count):\(name)", at: id)
                batch += listen
                host.apply(batch)
                try check(Menus.keyEquivalent(name, flags: 0) == nil && Menus.keyEquivalent(name, flags: 4) == nil,
                          "The deletion key accepted an unmodified or Shift-only equivalent.")
                let character = String(try require(UnicodeScalar(scalar), "Invalid AppKit key scalar."))
                let item = try require(host.menuMirror.item(host.node(id)), "Missing native action item.")
                try check(item.keyEquivalent == character && item.keyEquivalentModifierMask == .command &&
                          item.keyEquivalent != String(UnicodeScalar(NSBackspaceCharacter)!),
                          "The menu equivalent is not the character emitted by the Mac keyboard.")
                @MainActor func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
                    try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                 timestamp: 0, windowNumber: 0, context: nil, characters: character,
                                                 charactersIgnoringModifiers: character, isARepeat: false, keyCode: code),
                                "Could not create the native deletion key.")
                }
                let before = AlertTests.events.count
                try check(try native.performKeyEquivalent(with: key(.command)), "AppKit did not match Command-\(name).")
                try check(try !native.performKeyEquivalent(with: key([])), "An unmodified \(name) matched.")
                try check(AlertTests.events.count == before + 1 && AlertTests.events.last?.handler == id + 10 &&
                          AlertTests.events.last?.payload == [], "AppKit did not dispatch the matching menu action once.")
            }
        }
    }

    private static func invalidDeleteKey(_ name: String, modifiers: String) throws {
        try AlertTests.withHost { host in
            var batch = menuBatch("Delete Tests")
            batch += AlertTests.elem("ui-menu-item", 3, in: 2)
            batch += AlertTests.attr("keymap-down", "pa\(modifiers)\(name.utf8.count):\(name)", at: 3)
            host.apply(batch)
        }
    }

    private static func menuBatch(_ title: String) -> [UInt8] {
        var batch: [UInt8] = [0]
        batch += AlertTests.elem("ui-menu-bar", 1, in: 0)
        batch += AlertTests.elem("ui-menu", 2, in: 1)
        batch += AlertTests.attr("title", title, at: 2)
        return batch
    }
}
