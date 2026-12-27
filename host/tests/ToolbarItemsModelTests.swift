import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ToolbarItemsModelTests {
    static let model = "toolbar_items"
    private static let toolbarID: UInt32 = 1
    private static let keyCount = 4
    private static let childCount = 9
    private static let searchChild = 8

    private static func nodeID(_ id: Int) -> UInt32 { UInt32(10 + id) }
    private static func childID(_ id: UInt32) -> Int { Int(id) - 10 }

    private static func toolbar(in parent: UInt32 = 0) -> [UInt8] {
        AlertTests.elem("ui-toolbar", toolbarID, in: parent)
    }

    private static func insert(_ id: Int, before: Int = -1) -> [UInt8] {
        let name: String
        if id < keyCount { name = "ui-toolbar-item" }
        else if id == searchChild { name = ToolbarDelegate.searchName }
        else { name = id.isMultiple(of: 2) ? "ui-toolbar-space" : "ui-toolbar-flexible-space" }
        let child = nodeID(id)
        var bytes = AlertTests.elem(name, child, in: toolbarID)
        if before >= 0 {
            var target: [UInt8] = []
            Wire.putU32(&target, nodeID(before))
            bytes.replaceSubrange(9..<13, with: target)
        }
        if id < keyCount {
            bytes += AlertTests.attr("key", String(id), at: child)
            bytes += AlertTests.attr("title", "Item \(id)", at: child)
            bytes += listen(child)
        }
        return bytes
    }

    private static func listen(_ id: UInt32, _ name: String = "select", policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, name)
        bytes.append(0)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    /// What `Ui.toolbar_search` sends.
    static func search(_ id: UInt32, in toolbar: UInt32) -> [UInt8] {
        AlertTests.elem(ToolbarDelegate.searchName, id, in: toolbar) + AlertTests.attr("label", "Notes", at: id)
            + AlertTests.attr("value", "", at: id) + listen(id, "input", policies: Host.editedPolicy)
    }

    @MainActor
    private final class Replay {
        let host: Host
        private(set) var held: [Int: NSToolbarItem] = [:]
        private var retired = false
        private var attempt = -1

        // Replay validates AppKit's View action against this window. The
        // installed menu's responder-chain routing has its own native test.
        private let view = NSMenu(title: "View")
        private let toggle = NSMenuItem(title: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "t")

        init(_ host: Host) {
            self.host = host
            toggle.target = host.primaryWindow.window
            view.addItem(toggle)
        }
        private var owner: WindowHost { host.primaryWindow }
        private var native: NSToolbar? { owner.window.toolbar }

        func mount() { host.apply([0] + toolbar()) }

        func insertChild(_ id: Int, before: Int = -1) throws {
            host.apply([0] + insert(id, before: before))
            try keepCurrentSenders()
        }

        func moveChild(_ id: Int, before: Int) throws {
            var bytes: [UInt8] = [0, 4]
            Wire.putU32(&bytes, nodeID(id))
            Wire.putU32(&bytes, before == -1 ? 0 : nodeID(before))
            host.apply(bytes)
            try keepCurrentSenders()
        }

        func removeChild(_ id: Int) throws {
            host.apply([0] + AlertTests.remove(nodeID(id)))
            try keepCurrentSenders()
        }

        private func keepCurrentSenders() throws {
            for child in owner.toolbar.node?.children ?? [] where ToolbarDelegate.isCommand(child) {
                let id = try require(child.id, "A toolbar model child has no engine ID.")
                held[childID(id)] = try require(owner.toolbar.item(child), "The projected toolbar item is missing.")
            }
        }
        func removeToolbar() { host.apply([0] + AlertTests.remove(toolbarID)) }

        func setEnabled(_ id: Int) throws {
            let item = try require(held[id], "Missing item for enabled update.")
            host.apply([0] + AlertTests.attr("enabled", String(!item.isEnabled), at: nodeID(id)))
        }

        /// What the menu item does, without the flash of a menu that AppKit draws first.
        func sendToggle() throws {
            view.update()
            let action = try require(toggle.action, "The toolbar item lost its action.")
            if toggle.isEnabled { try check(NSApp.sendAction(action, to: toggle.target, from: toggle), "The window took no action.") }
        }

        func toggleToolbarShown() {
            view.update()
            if toggle.isEnabled { view.performActionForItem(at: 0) }
        }
        func find() { owner.toolbar.find() }
        var isFinding: Bool { (native?.items.first { $0.itemIdentifier == ToolbarDelegate.searchIdentifier } as? NSSearchToolbarItem)?.searchField.currentEditor() != nil }
        func toggleSheet() { owner.focusSheetCount = owner.hasAttachedSheet ? 0 : 1 }

        func press(_ id: Int, fromOverflow: Bool = false) throws {
            attempt = id
            let item = try require(held[id], "Missing native toolbar sender.")
            if fromOverflow {
                let menu = try require(item.menuFormRepresentation, "Missing overflow menu item.")
                let action = try require(menu.action, "Missing overflow selector.")
                try check(NSApp.sendAction(action, to: menu.target, from: menu), "AppKit did not call the overflow action.")
            } else {
                let action = try require(item.action, "Missing toolbar selector.")
                try check(NSApp.sendAction(action, to: item.target, from: item), "AppKit did not call the toolbar action.")
            }
        }

        func retire() {
            host.retire()
            retired = true
        }

        func clearOutput() {
            attempt = -1
            AlertTests.events.removeAll()
        }

        var identifiers: [Int] {
            native?.items.map { item in
                switch item.itemIdentifier {
                case .space: return -1
                case .flexibleSpace: return -2
                case ToolbarDelegate.searchIdentifier: return -3
                default:
                    return (0..<keyCount).first { ToolbarDelegate.identifier(forKey: String($0)) == item.itemIdentifier } ?? -99
                }
            } ?? []
        }

        var sent: [Int] { AlertTests.events.map { childID($0.node) } }

        var state: ItfValue {
            view.update()
            let children = owner.toolbar.node?.children.compactMap { $0.id.map(childID) } ?? []
            let disabled = children.compactMap { id in held[id]?.isEnabled == false ? ItfValue.int(id) : nil }
            return .record(["state": .record([
                "children": .list(children.map(ItfValue.int)), "items": .list(identifiers.map(ItfValue.int)),
                "mounted": .bool(native != nil), "hidden": .bool(native?.isVisible == false),
                "showToolbar": .bool(toggle.isEnabled), "hasSheet": .bool(owner.hasAttachedSheet), "retired": .bool(retired),
                "held": .set(Set(held.keys.map(ItfValue.int))), "disabled": .set(Set(disabled)),
                "attempt": .int(attempt), "sent": .list(sent.map(ItfValue.int)), "finding": .bool(isFinding),
            ])])
        }

        func perform(_ step: ItfTrace.State) throws {
            func number(_ name: String) throws -> Int {
                try require(step.picks[name]?.int, "Missing \(name) in \(step.action).")
            }
            clearOutput()
            switch step.action {
            case "init": break
            case "mountToolbar": mount()
            case "insertChild": try insertChild(number("id"), before: number("before"))
            case "moveChild": try moveChild(number("id"), before: number("before"))
            case "removeChild": try removeChild(number("id"))
            case "removeToolbar": removeToolbar()
            case "toggleToolbarShown": toggleToolbarShown()
            case "setEnabled": try setEnabled(number("id"))
            case "toggleSheet": toggleSheet()
            case "find": find()
            case "itemPressed": try press(number("id"))
            case "retire": retire()
            default: throw ItfProblem("Unknown toolbar action \(step.action).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try AlertTests.withHost(deferredWindow: false) { host in
            let run = Replay(host)
            for index in trace.states.indices {
                var expected = String(describing: trace.states[index])
                do {
                    let step = try trace.state(at: index)
                    expected = step.values.description
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected,
                                                   observed: run.state, stopped: true).description))
                    try run.perform(step)
                    try check(run.state == step.values, "Toolbar state differs after \(step.action).")
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected, observed: run.state)
                }
            }
        }
        return trace.states.count - 1
    }

    static let cases: [Case] = [
        Case("ToolbarItemsModelTests.childMovedAcrossASpaceTest") {
            try withToolbar { run in
                for id in [0, 4, 1, 6, 5, 7] { try run.insertChild(id) }
                try run.moveChild(1, before: 0)
                try check(run.identifiers == [1, 0, -1, -1, -2, -2], "AppKit lost order or repeated spaces.")
                try run.press(1, fromOverflow: true)
                try check(run.sent == [1], "The overflow item did not dispatch the moved button.")
            }
        },
        Case("ToolbarItemsModelTests.toolbarRemovedWhileHiddenTest") {
            try withToolbar { run in
                try run.insertChild(0)
                run.toggleToolbarShown()
                try check(!run.host.primaryWindow.toolbar.isShown && run.identifiers == [0], "Hiding changed the toolbar's items.")
                run.removeToolbar()
                try run.press(0)
                try check(run.host.primaryWindow.window.toolbar == nil && run.sent.isEmpty, "A removed toolbar still had an action.")
            }
        },
        Case("ToolbarItemsModelTests.reloadBuildsTheToolbarAgainTest") {
            try withToolbar { run in
                try run.insertChild(0)
                let owner = run.host.primaryWindow
                run.retire()
                try run.press(0)
                try check(owner.window.toolbar == nil && run.sent.isEmpty, "Retirement left a toolbar action attached.")
                let fresh = Host(windowHost: owner, services: ServiceRegistry())
                defer { fresh.stop() }
                fresh.start()
                let replacement = Replay(fresh)
                replacement.mount()
                try replacement.insertChild(0)
                try run.press(0)
                try check(run.sent.isEmpty, "A stale sender fired after the same key mounted again.")
                try replacement.press(0)
                try check(replacement.identifiers == [0] && replacement.sent == [0], "The fresh toolbar did not dispatch.")
            }
        },
        Case("ToolbarItemsModelTests.lastChildRemovedTest") {
            try withToolbar { run in
                try run.insertChild(0)
                try run.removeChild(0)
                try run.press(0)
                try check(run.host.primaryWindow.window.toolbar != nil && run.identifiers.isEmpty && run.sent.isEmpty,
                          "Removing the last child should leave an empty toolbar without the old action.")
            }
        },
        // The page has a control to go to, which the model has not.
        Case("ToolbarItemsModelTests.fieldRemovedWhileFocusedTest") {
            try withToolbar { run in
                let owner = run.host.primaryWindow
                run.host.apply([0] + AlertTests.elem("ui-text-field", 2, in: 0))
                try run.insertChild(0)
                run.host.apply([0] + search(nodeID(searchChild), in: toolbarID))
                run.find()
                let field = try require(run.host.node(nodeID(searchChild)).view as? NSSearchField, "Missing search field.")
                let editor = try require(field.currentEditor() as? NSTextView, "Find gave no editor.")
                editor.setMarkedText("a", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                run.find()
                try check(editor.selectedRange() == NSRange(location: 1, length: 0), "Find selected a text that is being composed.")
                try run.moveChild(0, before: -1)
                try check(run.identifiers == [-3, 0] && field.currentEditor() === editor && editor.hasMarkedText(),
                          "An item that moved past the field ended its edit.")
                try run.removeChild(searchChild)
                try check(run.identifiers == [0] && field.window == nil && owner.focusResponder === run.host.node(2).view && run.sent.isEmpty,
                          "The focus did not go to the page when the field left.")
            }
        },
        Case("ToolbarItemsModelTests.duplicateSearch", fatalMessage: "ui-toolbar cannot have more than one ui-toolbar-search") {
            try withToolbar { $0.host.apply([0] + search(2, in: toolbarID) + search(3, in: toolbarID)) }
        },
        Case("ToolbarItemsModelTests.seededWalk") { try seededWalk() },
        Case("ToolbarItemsModelTests.menuAndWindowGeometry") { try menuAndGeometry() },
        Case("ToolbarItemsModelTests.transparentTitleBarRoom") { try transparentTitleBarRoom() },
        Case("ToolbarItemsModelTests.clearAndReplaceSameKey") { try clearAndReplaceSameKey() },
        Case("ToolbarItemsModelTests.toolbarsArePerWindow") { try toolbarsArePerWindow() },
        Case("ToolbarItemsModelTests.emptyKey", fatalMessage: "ui-toolbar-item requires a non-empty key") {
            try withToolbar { $0.host.apply([0] + AlertTests.elem("ui-toolbar-item", 2, in: toolbarID)) }
        },
        Case("ToolbarItemsModelTests.distinctUTF8Keys") {
            try withToolbar { run in
                mountPair(in: run.host, first: "\u{e9}", second: "e\u{301}")
                let items = run.host.primaryWindow.window.toolbar?.items ?? []
                try check(items.map(\.label) == ["Item 0", "Item 1"] &&
                          Set(items.map(\.itemIdentifier)).count == 2, "Distinct UTF-8 keys collapsed into one native identifier.")
            }
        },
        Case("ToolbarItemsModelTests.duplicateUTF8Key", fatalMessage: "ui-toolbar: duplicate key \"é\"") {
            try withToolbar { run in mountPair(in: run.host, first: "\u{e9}", second: "\u{e9}") }
        },
        Case("ToolbarItemsModelTests.multipleToolbars", fatalMessage: "a window cannot mount more than one ui-toolbar") {
            try withToolbar { $0.host.apply([0] + AlertTests.elem("ui-toolbar", 2, in: 0)) }
        },
        Case("ToolbarItemsModelTests.ordinaryChild", fatalMessage: "ui-button cannot be mounted inside ui-toolbar") {
            try withToolbar { $0.host.apply([0] + AlertTests.elem("ui-button", 2, in: toolbarID)) }
        },
        Case("ToolbarItemsModelTests.outsideToolbar", fatalMessage: "ui-toolbar-space cannot be mounted inside ui-vstack") {
            try AlertTests.withHost { $0.apply([0] + AlertTests.elem("ui-toolbar-space", 2, in: 0)) }
        },
        Case("ToolbarItemsModelTests.missingMenu", fatalMessage: "ui-toolbar-menu requires exactly one ui-menu child") {
            try withToolbar { $0.host.apply([0] + AlertTests.elem("ui-toolbar-menu", 2, in: toolbarID)
                                           + AlertTests.attr("key", "menu", at: 2)) }
        },
    ]

    private static func mountPair(in host: Host, first: String, second: String) {
        var batch: [UInt8] = [0]
        batch += insert(0)
        batch += AlertTests.attr("key", first, at: nodeID(0))
        batch += insert(1)
        batch += AlertTests.attr("key", second, at: nodeID(1))
        host.apply(batch)
    }

    private static func withToolbar(_ test: (Replay) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let run = Replay(host)
            run.mount()
            try test(run)
            try check(!host.primaryWindow.window.isVisible, "The toolbar test revealed its window.")
        }
    }

    private static func seededWalk() throws {
        var seed: UInt64 = 129
        func pick(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }
        try withToolbar { run in
            var order: [Int] = []
            var disabled: Set<Int> = []
            var hidden = false
            var sheet = false, finding = false
            var walk = Coverage()
            for _ in 0..<400 {
                let id = pick(childCount)
                let offset = pick(order.count + 1)
                let before = offset < order.count ? order[offset] : -1
                run.clearOutput()
                switch pick(8) {
                case 0 where !order.contains(id):
                    try run.insertChild(id, before: before)
                    order.insert(id, at: offset)
                    walk.reach("insert")
                case 1 where order.contains(id) && id != before:
                    try run.moveChild(id, before: before)
                    order.removeAll { $0 == id }
                    order.insert(id, at: order.firstIndex(of: before) ?? order.count)
                    walk.reach("move")
                case 2 where order.contains(id):
                    try run.removeChild(id)
                    order.removeAll { $0 == id }
                    disabled.remove(id)
                    if id == searchChild { finding = false }
                    walk.reach("remove")
                case 3:
                    try run.sendToggle()
                    hidden.toggle()
                    finding = false
                case 4:
                    run.toggleSheet()
                    sheet.toggle()
                case 6:
                    run.find()
                    if order.contains(searchChild), !sheet {
                        walk.reach(hidden ? "find while hidden" : "find")
                        (hidden, finding) = (false, true)
                    }
                case 5 where id < keyCount && order.contains(id):
                    try run.setEnabled(id)
                    if !disabled.insert(id).inserted { disabled.remove(id) }
                default:
                    if run.held[id] != nil {
                        try run.press(id, fromOverflow: pick(2) == 0)
                        let allowed = order.contains(id) && !hidden && !sheet && !disabled.contains(id)
                        walk.reach(allowed ? "press" : !order.contains(id) ? "press a removed item" : hidden ? "press while hidden"
                                   : sheet ? "press under a sheet" : "press a disabled item")
                        try check(run.sent == (allowed ? [id] : []), "A stale, hidden, blocked, or disabled item dispatched incorrectly.")
                    }
                }
                let expected = order.map { $0 < keyCount ? $0 : $0 == searchChild ? -3 : $0.isMultiple(of: 2) ? -1 : -2 }
                try check(run.identifiers == expected, "The native item order differs from the engine order.")
                try check(run.isFinding == finding && run.host.primaryWindow.toolbar.isShown == !hidden, "The search field has the wrong focus.")
            }
            try walk.requireAll(["find", "find while hidden", "insert", "move", "remove", "press", "press a removed item", "press while hidden",
                                 "press under a sheet", "press a disabled item"])
        }
    }

    private static func menuAndGeometry() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let owner = host.primaryWindow
            let window = owner.window
            let frame = NSRect(x: 0, y: 0, width: 600, height: 500)
            let before = window.contentRect(forFrameRect: frame)
            var batch = [0 as UInt8] + toolbar()
            batch += AlertTests.attr("style", "expanded", at: toolbarID)
            batch += AlertTests.attr("display", "icon-and-label", at: toolbarID)
            batch += AlertTests.elem("ui-toolbar-menu", 2, in: toolbarID)
            batch += AlertTests.attr("key", "sort", at: 2)
            batch += AlertTests.attr("title", "Sort", at: 2)
            batch += AlertTests.attr("icon", "symbol:plus", at: 2)
            batch += AlertTests.elem("ui-menu", 3, in: 2)
            batch += AlertTests.attr("title", "Sort", at: 3)
            batch += AlertTests.elem("ui-menu-item", 4, in: 3)
            batch += AlertTests.attr("title", "By City", at: 4)
            batch += AlertTests.attr("keymap-down", "pa----P1:c", at: 4)
            batch += listen(4)
            host.apply(batch)
            let item = try require(window.toolbar?.items.first as? NSMenuToolbarItem, "Missing native toolbar menu.")
            let action = try require(item.menu.items.first, "The menu mirror did not populate the toolbar menu.")
            try check(action.title == "By City" && action.keyEquivalent.isEmpty && item.label == "Sort" && item.image != nil,
                      "The menu, title, icon, or suppressed key equivalent did not reach AppKit.")
            try check(window.toolbarStyle == .expanded && window.toolbar?.displayMode == .iconAndLabel
                      && window.contentRect(forFrameRect: frame).height < before.height,
                      "The toolbar did not take up room in the title bar.")
            host.apply([0] + insert(4) + insert(5) + insert(0))
            window.setFrame(frame, display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            let button = try require(window.toolbar?.items.last, "Missing native toolbar button.")
            let buttonFact = try AccessibilityProbe.toolbarItem(button, in: window).get()
            let menuFact = try AccessibilityProbe.toolbarItem(item, in: window).get()
            try check(buttonFact.hasPrefix("(button \"Item 0\"") && menuFact.hasPrefix("(menu-button \"Sort\""),
                      "Toolbar items must expose their native roles and names across repeated spaces. Saw \(buttonFact) and \(menuFact).")
            let selector = try require(action.action, "Missing menu action.")
            try check(NSApp.sendAction(selector, to: action.target, from: action), "AppKit did not call the toolbar menu action.")
            try check(AlertTests.events.map(\.node) == [4], "The toolbar menu action did not reach the engine.")
            let result = owner.toolbar.choose(host.node(2), title: "By City")
            try check(result == nil && AlertTests.events.map(\.node) == [4, 4], "The spec did not dispatch the mirrored menu action.")
            try check(owner.toolbar.choose(host.node(2), title: "Missing") != nil && AlertTests.events.count == 2,
                      "A missing choice reported success or dispatched.")
            host.apply([0] + AlertTests.attr("enabled", "false", at: 4))
            _ = NSApp.sendAction(selector, to: action.target, from: action)
            try check(owner.toolbar.choose(host.node(2), title: "By City") != nil && AlertTests.events.count == 2,
                      "A disabled choice reported success or dispatched.")
            host.apply([0] + AlertTests.attr("enabled", "true", at: 4) + AlertTests.attr("enabled", "false", at: 2))
            _ = NSApp.sendAction(selector, to: action.target, from: action)
            let disabled = try AccessibilityProbe.toolbarItem(item, in: window).get()
            try check(disabled.contains(":enabled #f"), "The disabled toolbar menu is still accessible as enabled.")
            try check(!item.isEnabled && AlertTests.events.map(\.node) == [4, 4], "A disabled toolbar menu dispatched.")
            try check(host.shownNode(host.node(toolbarID)) == nil && host.node(2).view == nil
                      && host.node(3).view == nil, "The toolbar or its menu occupies content space.")
        }
    }

    private static func transparentTitleBarRoom() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let owner = host.primaryWindow
            let room = SpecScreen.room
            defer { SpecScreen.room = room }
            SpecScreen.room = NSSize(width: 560, height: 420)
            let windowID: UInt32 = 7
            host.drive(SpecSteps("roc-spec 1"))
            var initial: [UInt8] = [0]
            initial += AlertTests.elem("ui-window", windowID, in: 0)
            initial += AlertTests.attr("startup-size", "460,375", at: windowID)
            initial += AlertTests.attr("title-bar", "transparent", at: windowID)
            initial += AlertTests.elem("ui-text", 8, in: windowID)
            initial += AlertTests.text("Content below the toolbar", 9, in: 8)
            host.apply(initial)
            let plain = owner.windowRoom()
            var expanded: [UInt8] = [0]
            expanded += toolbar(in: windowID)
            expanded += AlertTests.attr("style", "expanded", at: toolbarID)
            expanded += insert(0)
            host.apply(expanded)
            let withToolbar = owner.windowRoom()
            try check(withToolbar.height < plain.height, "The toolbar must reduce transparent window room.")
            owner.resizeForSpec(NSSize(width: 800, height: 800))
            let screen = SpecScreen.frame(for: owner.window)
            try check(owner.usableContentSize == withToolbar && owner.window.frame.height == screen.height,
                      "The transparent window must clamp to \(withToolbar) in \(screen.size). "
                      + "AppKit gave usable \(owner.usableContentSize) in frame \(owner.window.frame.size).")
        }
    }

    private static func toolbarsArePerWindow() throws {
        try withToolbar { first in
            let secondHost = HostSplitTests.makeHost(deferredWindow: false)
            defer { secondHost.retire() }
            let second = Replay(secondHost)
            second.mount()
            try second.insertChild(1)
            try first.insertChild(0)
            try check(first.identifiers == [0] && second.identifiers == [1],
                      "AppKit synchronized the items of independent toolbars.")
            first.toggleToolbarShown()
            try check(!first.host.primaryWindow.toolbar.isShown && secondHost.primaryWindow.toolbar.isShown,
                      "Hiding one toolbar affected the other window.")
        }
    }

    private static func clearAndReplaceSameKey() throws {
        try withToolbar { run in
            try run.insertChild(0)
            let old = try require(run.held[0], "Missing original button.")
            var clear: [UInt8] = [0, 6]
            Wire.putU32(&clear, toolbarID)
            Wire.putU32(&clear, 0)
            run.host.apply(clear + insert(0))
            let current = try require(run.host.primaryWindow.window.toolbar?.items.first, "No replacement button.")
            try check(old !== current, "Replacing a same-key child kept the retired native sender.")
            let action = try require(old.action, "Missing retired selector.")
            _ = NSApp.sendAction(action, to: old.target, from: old)
            _ = NSApp.sendAction(action, to: current.target, from: current)
            try check(run.sent == [0], "Both the replaced and the live sender dispatched.")
        }
    }
}
