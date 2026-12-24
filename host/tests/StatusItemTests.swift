import AppKit
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum StatusItemTests {
    /// The item 1, with a menu of one item or a handler.
    private static func item(_ id: UInt32 = 1, in parent: UInt32 = 0, opens: String = "menu", key: String = "main") -> [UInt8] {
        var batch = AlertTests.elem("ui-status-item", id, in: parent)
        for (name, value) in [("key", key), ("opens", opens), ("label", "Watch"), ("icon", "symbol:stopwatch"), ("title", "")] {
            batch += AlertTests.attr(name, value, at: id)
        }
        guard opens == "menu" else { return batch + InputOrderTests.listen("click", at: id) }
        return batch + AlertTests.elem("ui-menu", id + 1, in: id) + AlertTests.elem("ui-menu-item", id + 2, in: id + 1)
            + AlertTests.attr("title", "Lap", at: id + 2) + InputOrderTests.listen("select", at: id + 2)
    }

    private static func native(_ host: Host, _ id: UInt32 = 1) throws -> StatusItem {
        try require(host.statusItems[host.node(id)], "The element \(id) has no status item.")
    }

    /// AppKit opens the menu, and the person points at its one item.
    private static func open(_ item: StatusItem) throws -> NSMenuItem {
        let menu = try require(item.menu, "The item has no menu.")
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        return try require(menu.items.first, "The menu opened without its item.")
    }

    private static func choose(_ item: NSMenuItem) {
        if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
    }

    private static func press(_ item: StatusItem) -> Bool {
        let button = item.place.button
        return button.action.map { NSApp.sendAction($0, to: button.target, from: button) } ?? false
    }

    /// Whether the item held its menu when the menu gave up its items.
    private static var heldMenu: Bool?

    static let cases: [Case] = [
        Case("StatusItemTests.aTickChangesTheTitleAlone") {
            try AlertTests.withHost { host in
                host.apply([0] + item() + AlertTests.attr("title", "0:01", at: 1))
                let item = try native(host), button = item.place.button, menu = item.menu, icon = button.image
                try check(host.node(1).view == nil && host.root.children.allSatisfy { $0.layoutName == nil }, "The item takes room in the window.")
                try check(icon?.isTemplate == true && button.imagePosition == .imageLeading, "The icon isn't drawn as the menu bar's are.")
                let read = try AccessibilityProbe.element(button).get()
                try check(button.toolTip == "Watch" && read.contains("\"Watch\" :value \"0:01\""), "VoiceOver reads \(read).")
                host.apply([0] + AlertTests.attr("title", "0:02\nleft", at: 1))
                try check(button.title == "0:02 left" && button.image === icon && item.menu === menu && menu?.numberOfItems == 0,
                          "The tick made more than the title \(Host.quote(button.title)).")
                host.apply([0] + AlertTests.attr("title", "", at: 1))
                try check(button.imagePosition == .imageOnly, "An empty title keeps its room.")
            }
        },
        Case("StatusItemTests.aSheetRefusesAPressAndAChoice") {
            for opens in ["press", "menu"] {
                try AlertTests.withHost { host in
                    host.apply([0] + item(opens: opens))
                    let item = try native(host)
                    @MainActor func use() throws {
                        AlertTests.events.removeAll()
                        if opens == "menu" { choose(try open(item)) } else { try check(press(item), "The item has no target.") }
                        if let menu = item.menu { menu.delegate?.menuDidClose?(menu) }
                    }
                    try use()
                    try check(AlertTests.events.map(\.node) == [opens == "menu" ? 3 : 1], "The app heard \(AlertTests.events) of a \(opens).")
                    host.apply([0] + AlertTests.elem("ui-sheet", 40, in: 0) + AlertTests.elem("ui-vstack", 41, in: 40))
                    try use()
                    try check(AlertTests.events.isEmpty && host.primaryWindow.work.inputIgnored == 1,
                              "Under a sheet the app heard \(AlertTests.events) of a \(opens), and \(host.primaryWindow.work.inputIgnored) left a trace.")
                }
            }
        },
        // The person used window 2, went to another app and then to the item.
        Case("StatusItemTests.aChoiceFromAnotherAppIsForTheWindowUsedLast") {
            try AlertTests.withHost { host in
                host.apply(FilePanelsModelTests.twoWindows() + item(500, in: 1))
                let owner = try require(host.window(of: host.node(FilePanelsModelTests.window(2))), "Missing window.")
                host.ownership.activate(owner)
                host.personLeavesApp()
                var asked: WindowHost?
                AlertTests.answer = { [unowned host] _ in
                    asked = host.eventWindow
                    return []
                }
                choose(try open(try native(host, 500)))
                try check(asked === owner, "The choice was for \(asked == nil ? "no window" : "window 1").")
            }
        },
        Case("StatusItemTests.theOpenMenuClosesBeforeItsItemGoes") {
            for reloads in [false, true] {
                try AlertTests.withHost { host in
                    host.apply([0] + item())
                    let item = try native(host), menu = try require(item.menu, "No menu."), lap = try open(item)
                    let id = ObjectIdentifier(menu)
                    heldMenu = nil
                    let seen = NotificationCenter.default.addObserver(forName: NSMenu.didRemoveItemNotification, object: menu, queue: nil) { _ in
                        MainActor.assumeIsolated { heldMenu = item.place.menu.map(ObjectIdentifier.init) == id }
                    }
                    defer { NotificationCenter.default.removeObserver(seen) }
                    if reloads { host.retire() } else { host.apply([0] + AlertTests.remove(1)) }
                    try check(menu.numberOfItems == 0 && host.menuMirror.openLocal == nil, "The menu counts as open after its item left.")
                    try check(heldMenu == true, "The item went while its menu was open.")
                    try check(item.place.menu == nil && item.place.button.target == nil && host.statusItems.all.isEmpty, "The item stayed.")
                    // AppKit sends what the person chose before the menu closed.
                    AlertTests.events.removeAll()
                    choose(lap)
                    try check(AlertTests.events.isEmpty, "The app heard a choice from an item that left.")
                    try check(reloads || host.primaryWindow.work.inputIgnored == 1, "The choice left no trace.")
                }
            }
        },
        // An allowance of work follows the nodes that changed (docs/checking.adoc).
        Case("StatusItemTests.theEntriesOfAnOpenedMenuCountAsChanged") {
            let windows = AlertTests.elem("ui-windows", 1, in: 0) + AlertTests.elem("ui-window", 10, in: 1)
                + AlertTests.attr("window-title", "text:First", at: 10)
                + WindowOwnershipModelTests.listener(10, handler: 9, type: "close-request")
            for (page, parent) in [([], UInt32(0)), (windows, 1)] {
                try AlertTests.withHost { host in
                    host.apply([0] + page + item(30, in: parent))
                    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db").path
                    let recording = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
                    defer {
                        recording.writer.stop()
                        try? FileManager.default.removeItem(atPath: path)
                    }
                    let tick = ObserveTick(recording, window: 0)
                    host.observation = tick
                    defer {
                        host.observation = nil
                        tick.finish()
                    }
                    let front = try require(host.activeWindow, "No window is in front.")
                    _ = front.takeSyncChanges()
                    _ = try open(try native(host, 30))
                    let changed = front.takeSyncChanges().changed
                    try check(changed == 1, "Under \(parent) the one entry counts as \(changed) changed nodes.")
                }
            }
        },
        Case("StatusItemTests.anItemTakesTheKeyOfOneThatLeft") {
            try AlertTests.withHost { host in
                host.apply([0] + item(opens: "press"))
                host.apply([0] + AlertTests.remove(1) + item(4, opens: "press"))
                host.apply([0] + item(8, opens: "press", key: "second"))
                try check(host.statusItems.all.map(\.key) == ["main", "second"], "The items are \(host.statusItems.all.map(\.key)).")
            }
        },
        Case("StatusItemTests.twoItemsNeedTwoKeys", fatalMessage: "two Ui.status_item have the key \"main\": give each its own") {
            try AlertTests.withHost { host in host.apply([0] + item(opens: "press") + item(4, opens: "press")) }
        },
        Case("StatusItemTests.aSymbolThatMacOSLacksStopsTheApp", fatalMessage: "Ui.status_item: macOS has no symbol \"no such symbol\"") {
            try AlertTests.withHost { host in host.apply([0] + item(opens: "press") + AlertTests.attr("icon", "symbol:no such symbol", at: 1)) }
        },
        Case("StatusItemTests.anAssetIsDrawnSmallInOneColour", process: OwnProcess(environment: ["ROC_ASSETS": ElementKindTests.checkout.appendingPathComponent("examples/stopwatch/assets").path])) {
            try AlertTests.withHost { host in
                host.apply([0] + item(opens: "press"))
                let button = try native(host).place.button, symbol = button.image
                host.apply([0] + AlertTests.attr("icon", "asset:icon.png", at: 1))
                try MainLoop.wait { button.image !== symbol }
                let image = try require(button.image, "The asset is not there.")
                try check(image.isTemplate && image.size.height <= 18 && image.size.width <= 18, "The asset is drawn at \(image.size).")
            }
        },
    ]
}
