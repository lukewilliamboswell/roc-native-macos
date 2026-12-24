import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// The menus of elements, rows, buttons and status items, which have no item until they open.
@MainActor
enum LocalMenuModelTests {
    static let model = "local_menu"

    private static func wrapper(_ element: Int) -> UInt32 { UInt32(100 + element * 10) }
    private static func menu(_ element: Int) -> UInt32 { wrapper(element) + 2 }
    private static func item(_ id: Int) -> UInt32 { UInt32(200 + id) }

    private static func element(_ index: Int, in parent: UInt32 = 0, content: String = "ui-button") -> [UInt8] {
        AlertTests.elem("ui-context-menu", wrapper(index), in: parent)
            + AlertTests.elem(content, wrapper(index) + 1, in: wrapper(index))
            + AlertTests.elem("ui-menu", menu(index), in: wrapper(index))
    }

    private static func statusItem(_ index: Int) -> [UInt8] {
        let id = wrapper(index)
        return AlertTests.elem("ui-status-item", id, in: 0) + AlertTests.attr("key", "item \(index)", at: id)
            + AlertTests.attr("opens", "menu", at: id) + AlertTests.elem("ui-menu", menu(index), in: id)
    }

    private static func item(_ id: Int, in parent: UInt32) -> [UInt8] {
        AlertTests.elem("ui-menu-item", item(id), in: parent) + AlertTests.attr("title", "Item \(id)", at: item(id))
            + InputOrderTests.listen("select", at: item(id))
    }

    private static let list: UInt32 = 60
    private static let elements = 0..<3, ids = 0..<6
    private static func home(_ id: Int) -> Int { id % elements.count }

    private static func native(_ element: Int, in host: Host) throws -> NSMenu {
        if let box = host.nodes[list]?.view as? ListBox {
            let index = try require(box.rowModel.index(of: host.node(wrapper(element))), "The row has left.")
            let event = try require((box.table as? any RowTable)?.menuClick(onRow: index), "Could not make a mouse event.")
            return try require(box.table.menu(for: event), "The row has no menu.")
        }
        if let item = host.statusItems[host.node(wrapper(element))] { return try require(item.menu, "The status item has no menu.") }
        return try require(host.shownView(host.node(wrapper(element)))?.menu, "The element has no menu.")
    }

    /// What has the menus. The rows of a list share one, and the others have their own.
    private enum Owner { case row, element, statusItem }

    @MainActor
    private final class Replay {
        private let host: Host
        private let shared: Bool
        private var held: [Int: NSMenuItem] = [:]
        /// The menus that were asked for, by element.
        private var menus: [Int: NSMenu] = [:]
        private var opened: Int?
        private var tracking: Set<Int> = []
        private var chosen = -1, sent: Set<Int> = [], refused: Set<Int> = []

        init(_ host: Host, of owner: Owner) {
            self.host = host
            shared = owner == .row
            var batch: [UInt8] = [0]
            if shared { batch += AlertTests.elem("ui-list", list, in: 0) + AlertTests.attr("label", "Rows", at: list) }
            for index in elements {
                let made = switch owner {
                case .row: LocalMenuModelTests.element(index, in: list, content: "ui-row")
                case .element: LocalMenuModelTests.element(index)
                case .statusItem: LocalMenuModelTests.statusItem(index)
                }
                batch += made
            }
            for id in ids { batch += LocalMenuModelTests.item(id, in: menu(home(id))) }
            host.apply(batch)
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        }

        private func isMounted(_ id: UInt32) -> Bool { host.nodes[id] != nil }

        private func clear() { (chosen, sent, refused) = (-1, [], []) }

        /// The items that AppKit has, by their numbers in the model.
        private func native() -> Set<Int> {
            Set(ids.filter { id in
                guard let node = host.nodes[item(id)], let item = host.menuMirror.item(node) else { return false }
                return menus[home(id)]?.items.contains(item) == true
            })
        }

        private var filled: Set<Int> { Set(elements.filter { host.nodes[menu($0)].map(host.menuMirror.isFilled) == true }) }

        private func hold() {
            for id in native() { held[id] = host.nodes[item(id)].flatMap(host.menuMirror.item) }
        }

        /// AppKit lets go of the items of a menu that was filled for something else.
        private func fill(_ element: Int) throws {
            let menu = try LocalMenuModelTests.native(element, in: host)
            let before = filled
            menus[element] = menu
            menu.delegate?.menuNeedsUpdate?(menu)
            let after = filled
            if after != before { held = held.filter { after.contains(home($0.key)) } }
            hold()
        }

        func open(_ element: Int) throws {
            clear()
            try fill(element)
            let menu = try require(menus[element], "No menu.")
            menu.delegate?.menuWillOpen?(menu)
            opened = element
            tracking.insert(element)
        }

        func ask(_ element: Int) throws {
            clear()
            try fill(element)
        }

        func close(_ element: Int) {
            clear()
            if let menu = menus[element] { menu.delegate?.menuDidClose?(menu) }
            tracking.remove(element)
            if opened == element { opened = nil }
        }

        func turn(_ change: String, _ target: Int, choice: Int) throws {
            clear()
            chosen = choice
            var batch: [UInt8] = []
            switch change {
            case "remove-item": if isMounted(item(target)) { batch = AlertTests.remove(item(target)) }
            case "add-item":
                if !isMounted(item(target)), isMounted(menu(home(target))) { batch = LocalMenuModelTests.item(target, in: menu(home(target))) }
            case "disable", "enable":
                if isMounted(item(target)) { batch = AlertTests.attr("enabled", change == "enable" ? "true" : "false", at: item(target)) }
            case "remove-element": batch = AlertTests.remove(wrapper(target))
            default: break
            }
            let ignored = host.primaryWindow.work.inputIgnored
            AlertTests.events.removeAll()
            // AppKit sends what the person chose while the page is in its turn.
            host.turnQueue.beginApply()
            if let sender = held[choice], let action = sender.action { NSApp.sendAction(action, to: sender.target, from: sender) }
            host.turnQueue.endApply()
            host.apply([0] + batch)
            try MainLoop.wait { host.pending.posted == 0 && host.turnQueue.isEmpty }
            sent = Set(AlertTests.events.map { Int($0.node) - 200 })
            if host.primaryWindow.work.inputIgnored == ignored + 1 { refused = [choice] }
            else { try check(host.primaryWindow.work.inputIgnored == ignored, "One choice was refused more than once.") }
            if change == "remove-element", tracking.remove(target) != nil {
                // AppKit closes the menu as it was told.
                if let menu = menus[target] { menu.delegate?.menuDidClose?(menu) }
                if opened == target { opened = nil }
            }
            hold()
        }

        var state: ItfValue {
            func set(_ ids: Set<Int>) -> ItfValue { .set(Set(ids.map(ItfValue.int))) }
            let mounted = Set(elements.filter { isMounted(wrapper($0)) })
            let items = ids.filter { isMounted(item($0)) }.map { id in
                (ItfValue.int(id), ItfValue.record(["element": .int(home(id)), "enabled": .bool(host.node(item(id)).attrs["enabled"] != "false")]))
            }
            // The mirror says which menu is open, and AppKit which it did not close.
            let open = tracking.first { menus[$0] === host.menuMirror.openLocal && (!shared || $0 == opened) }
            return .record(["state": .record([
                "mounted": set(mounted), "items": .map(Dictionary(uniqueKeysWithValues: items)),
                "shared": .bool(shared), "opened": .int(open ?? -1), "tracking": set(tracking),
                "filled": set(filled), "native": set(native()), "held": set(Set(held.keys)), "chosen": .int(chosen), "sent": set(sent), "refused": set(refused),
            ])])
        }

        func perform(_ step: ItfTrace.State) throws {
            func number(_ name: String) throws -> Int { try require(step.picks[name]?.int, "Missing \(name) in \(step.action).") }
            switch step.action {
            case "init": break
            case "open": try open(number("element"))
            case "ask": try ask(number("element"))
            case "close": try close(number("element"))
            case "turn":
                if case .text(let change) = step.picks["change"] {
                    try turn(change, number("target"), choice: number("choice"))
                } else {
                    try turn("remove-element", number("target"), choice: number("choice"))
                }
            default: throw ItfProblem("Unknown local menu action \(step.action).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        guard case .record(let all) = try trace.state(at: 0).values, case .record(let first)? = all["state"],
              case .bool(let shared)? = first["shared"] else { throw ItfProblem("The trace doesn't say who has the menus.") }
        for owner in shared ? [Owner.row] : [.element, .statusItem] { try AlertTests.withHost { host in
            let run = Replay(host, of: owner)
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                @MainActor func failure(_ problem: String, stopped: Bool = false) -> ReplayFailure {
                    ReplayFailure(model: model, trace: file.path, step: index, problem: problem,
                                  expected: step.values.description, observed: run.state, stopped: stopped)
                }
                try report(.step(failure("Swift stopped during \(step.action)", stopped: true).description))
                do { try run.perform(step) } catch { throw failure(String(describing: error)) }
                if run.state != step.values { throw failure("Menu state differs after \(step.action).") }
            }
        } }
        return trace.states.count - 1
    }

    private static func withRun(of owners: [Owner] = [.row, .element, .statusItem], _ body: (Replay) throws -> Void) throws {
        for owner in owners { try AlertTests.withHost { try body(Replay($0, of: owner)) } }
    }

    private static func ends(_ run: Replay, sent: [Int], refused: [Int]) throws {
        guard case .record(let outer) = run.state, case .record(let state)? = outer["state"] else { throw ItfProblem("No state.") }
        try check(state["sent"] == .set(Set(sent.map(ItfValue.int))) && state["refused"] == .set(Set(refused.map(ItfValue.int))),
                  "The choice came to something else: \(run.state)")
    }

    static let cases: [Case] = [
        Case("LocalMenuModelTests.itemLeavesDuringTheChoiceTest") {
            try withRun { run in
                try run.open(0)
                try run.turn("remove-item", 0, choice: 0)
                try ends(run, sent: [], refused: [0])
            }
        },
        Case("LocalMenuModelTests.elementLeavesDuringTheChoiceTest") {
            try withRun { run in
                try run.open(0)
                try run.turn("remove-element", 0, choice: 0)
                try ends(run, sent: [], refused: [0])
            }
        },
        Case("LocalMenuModelTests.itemIsDisabledAfterTheChoiceTest") {
            try withRun { run in
                try run.open(0)
                try run.turn("disable", 0, choice: 0)
                try ends(run, sent: [0], refused: [])
                try run.turn("nothing", 0, choice: 0)
                try ends(run, sent: [], refused: [0])
            }
        },
        Case("LocalMenuModelTests.otherMenuIsAskedAboutWhileOneIsOpenTest") {
            try withRun { run in
                try run.open(0)
                try run.ask(1)
                try run.turn("nothing", 0, choice: 0)
                try ends(run, sent: [0], refused: [])
            }
        },
        Case("LocalMenuModelTests.otherRowIsAskedAboutWhileTheMenuIsOpenTest") {
            try withRun(of: [.row]) { run in
                try run.open(0)
                try run.ask(1)
                try run.turn("nothing", 0, choice: 0)
                try ends(run, sent: [0], refused: [])
            }
        },
        Case("LocalMenuModelTests.nextMenuOpensBeforeTheFirstClosesTest") {
            try withRun(of: [.element, .statusItem]) { run in
                try run.open(0)
                try run.ask(1)
                try run.open(1)
                run.close(0)
                try run.turn("nothing", 0, choice: 1)
                try ends(run, sent: [1], refused: [])
            }
        },
        Case("LocalMenuModelTests.nextMenuOpensAfterTheFirstClosedTest") {
            try withRun { run in
                try run.open(0)
                run.close(0)
                try run.ask(1)
                try run.open(1)
                try run.turn("nothing", 0, choice: 1)
                try ends(run, sent: [1], refused: [])
            }
        },
        Case("LocalMenuModelTests.buttonLeavesWhileItsMenuIsOpen") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-menu-button", 60, in: 0) + AlertTests.elem("ui-menu", 61, in: 60) + item(0, in: 61))
                let menu = try require((host.node(60).view as? NSPopUpButton)?.menu, "The button has no menu.")
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.delegate?.menuWillOpen?(menu)
                try check(menu.numberOfItems == 2 && host.menuMirror.openLocal === menu, "The menu did not open.")
                host.apply([0] + AlertTests.remove(60))
                menu.delegate?.menuDidClose?(menu)
                try check(menu.numberOfItems == 1 && host.menuMirror.openLocal == nil, "The menu counts as open after its button left.")
            }
        },
        Case("LocalMenuModelTests.buttonKeepsItsTitleWhenAnotherMenuOpens") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                for (button, index) in [(UInt32(60), 0), (70, 1)] {
                    batch += AlertTests.elem("ui-menu-button", button, in: 0) + AlertTests.attr("title", "Export", at: button)
                    batch += AlertTests.elem("ui-menu", button + 1, in: button) + item(index, in: button + 1)
                }
                host.apply(batch)
                let buttons = try [60, 70].map { try require(host.node($0).view as? NSPopUpButton, "Missing button.") }
                for button in buttons {
                    let menu = try require(button.menu, "The button has no menu.")
                    menu.delegate?.menuNeedsUpdate?(menu)
                    menu.delegate?.menuWillOpen?(menu)
                    menu.performActionForItem(at: 1)
                    menu.delegate?.menuDidClose?(menu)
                }
                let titles = buttons.map { ($0.cell as? NSPopUpButtonCell)?.menuItem?.title ?? "none" }
                try check(titles == ["Export", "Export"], "The buttons show \(titles).")
            }
        },
        Case("LocalMenuModelTests.choiceComesAfterTheMenuClosedTest") {
            try withRun { run in
                try run.open(0)
                run.close(0)
                try run.turn("nothing", 0, choice: 0)
                try ends(run, sent: [0], refused: [])
            }
        },
        Case("LocalMenuModelTests.closedMenusAreUnbuilt") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                for index in 0..<8 { batch += element(index) + item(index, in: menu(index)) }
                host.apply(batch)
                try check((0..<8).allSatisfy { host.menuMirror.item(host.node(item($0))) == nil }, "A closed menu has native items.")
                for index in [3, 5] {
                    let menu = try native(index, in: host)
                    menu.delegate?.menuNeedsUpdate?(menu)
                    try check((0..<8).filter { host.menuMirror.item(host.node(item($0))) != nil } == [index], "More than the menu that opened has items.")
                }
            }
        },
        Case("LocalMenuModelTests.voiceOverFindsTheMenuOfAStack") {
            try AlertTests.withHost { host in
                // A stack that has a menu becomes something that VoiceOver can stop at.
                var batch: [UInt8] = [0] + element(0, content: "ui-vstack")
                batch += AlertTests.elem("ui-text", wrapper(0) + 5, in: wrapper(0) + 1)
                batch += AlertTests.text("Song", wrapper(0) + 6, in: wrapper(0) + 5)
                host.apply(batch + element(1, in: wrapper(0) + 1))
                let outer = try require(host.node(wrapper(0) + 1).view, "Missing the stack."), inner = try native(1, in: host)
                try check(outer.menu != nil && outer.menu !== inner && outer.isAccessibilityElement() && outer.accessibilityRole() == .group,
                          "The stack's menu can't be found.")
                try check(outer.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.accessibilityPerformShowMenu)), "VoiceOver isn't offered the menu.")
                try check(outer.accessibilityLabel() == "Song", "The group is called \(outer.accessibilityLabel() ?? "nothing").")
                host.apply([0] + AlertTests.remove(wrapper(0) + 5))
                try check(outer.accessibilityLabel() != "Song", "The group kept the name of a text that left.")
                host.apply([0] + AlertTests.remove(wrapper(1)))
                try check(outer.menu != nil, "The outer menu left with the inner one.")
            }
        },
        Case("LocalMenuModelTests.closedMenuIsAskedAboutBeforeTheChoiceTest") {
            try withRun { run in
                try run.open(0)
                run.close(0)
                try run.ask(0)
                try run.turn("nothing", 0, choice: 0)
                try ends(run, sent: [0], refused: [])
            }
        },
        Case("LocalMenuModelTests.rowMenuStaysWithItsRow") { try rowMenuStaysWithItsRow() },
    ]

    private static func rowMenuStaysWithItsRow() throws {
        try AlertTests.withHost { host in
            @MainActor func row(_ index: Int, menu: Bool = true) -> [UInt8] {
                let root = wrapper(index)
                var batch: [UInt8] = menu ? AlertTests.elem("ui-context-menu", root, in: 60) : []
                batch += AlertTests.elem("ui-row", root + 1, in: menu ? root : 60)
                batch += AlertTests.elem("ui-text", root + 3, in: root + 1)
                batch += AlertTests.text("Row \(index)", root + 4, in: root + 3)
                guard menu else { return batch }
                batch += AlertTests.elem("ui-menu", root + 2, in: root)
                batch += item(index, in: root + 2)
                return batch
            }
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 60, in: 0)
            batch += AlertTests.attr("label", "Rows", at: 60)
            batch += row(0)
            batch += row(1)
            batch += row(2, menu: false)
            host.apply(batch)
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
            let table = try require((host.node(60).view as? ListBox)?.table, "Missing the table.")
            try check(table.numberOfRows == 3, "The list has \(table.numberOfRows) rows.")
            @MainActor func click(_ index: Int) throws -> NSMenu? {
                let rect = table.rect(ofRow: index), place = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
                                                           windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                           eventNumber: 0, clickCount: 1, pressure: 1), "No event.")
                return table.menu(for: event)
            }
            try check(try click(2) == nil, "A row without a menu has one.")
            let menu = try require(try click(1), "The row has no menu.")
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate?.menuWillOpen?(menu)
            try check(menu.items.map(\.title) == ["Item 1"] && table.selectedRowIndexes.isEmpty, "The menu is not that of the clicked row.")
            // The row above leaves. The menu stays what it was opened for until the choice,
            // which comes after it closed, though AppKit asks again.
            host.apply([0] + AlertTests.remove(wrapper(0)))
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.delegate?.menuDidClose?(menu)
            menu.delegate?.menuNeedsUpdate?(menu)
            try check(menu.items.map(\.title) == ["Item 1"], "The menu went to another row.")
            menu.performActionForItem(at: 0)
            try check(AlertTests.events.map(\.node) == [item(1)], "The choice did not reach the clicked row.")
            host.apply([0] + AlertTests.remove(wrapper(1)))
            try check(menu.items.isEmpty, "The menu outlived its row.")
        }
    }
}
