import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum SheetToolbarTests {
    private static func sheet(height: String) -> [UInt8] {
        AlertTests.elem("ui-sheet", 1, in: 0)
            + AlertTests.attr("label", "Edit", at: 1)
            + AlertTests.elem("ui-vstack", 2, in: 1)
            + AlertTests.attr("width", "fixed:320", at: 2)
            + AlertTests.attr("height", height, at: 2)
    }

    private static func toolbar(in parent: UInt32 = 2) -> [UInt8] {
        AlertTests.elem("ui-toolbar", 3, in: parent)
            + AlertTests.attr("style", "expanded", at: 3)
            + AlertTests.attr("display", "icon-and-label", at: 3)
            + AlertTests.elem("ui-toolbar-item", 4, in: 3)
            + AlertTests.attr("key", "sheet-action", at: 4)
            + AlertTests.attr("title", "Sheet action", at: 4)
    }

    static let cases: [Case] = [
        Case("ToolbarItemsModelTests.viewMenuResizesToScreen") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                let room = SpecScreen.room
                defer { SpecScreen.room = room }
                SpecScreen.room = NSSize(width: 560, height: 420)
                host.drive(SpecSteps("roc-spec 1"))
                let owner = host.primaryWindow
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-window", 1, in: 0)
                batch += AlertTests.attr("startup-size", "360,180", at: 1)
                batch += AlertTests.elem("ui-text", 2, in: 1)
                batch += AlertTests.text("Page", 5, in: 2)
                batch += toolbar(in: 1)
                host.apply(batch)
                let shown = owner.windowRoom()
                let frame = SpecScreen.frame(for: owner.window).size
                let view = NSMenu(title: "View")
                let command = view.addItem(withTitle: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)),
                                           keyEquivalent: "t")
                command.target = owner.window
                for visible in [false, true] {
                    view.update()
                    view.performActionForItem(at: 0)
                    try check(owner.window.toolbar?.isVisible == visible, "The native View action did not toggle the toolbar.")
                    try check(visible ? owner.windowRoom() == shown : owner.windowRoom().height > shown.height,
                              "The visible toolbar did not change the available height.")
                    let allowed = owner.userResizeFrame(frame)
                    try check(allowed.height == frame.height,
                              "The old toolbar limited a resize to \(allowed.height) on a \(frame.height)-point screen.")
                    owner.resizeForSpec(NSSize(width: 900, height: 900))
                    try check(owner.usableContentSize == owner.windowRoom(),
                              "The resized page did not fill the room available after toggling the toolbar.")
                }
            }
        },
        Case("ToolbarItemsModelTests.parentToolbarResizesOpenSheet") {
            try AlertTests.withHost(deferredWindow: false) { host in
                let room = SpecScreen.room
                defer { SpecScreen.room = room }
                SpecScreen.room = NSSize(width: 560, height: 420)
                host.drive(SpecSteps("roc-spec 1"))
                host.apply([0] + sheet(height: "fixed:900"))
                let owner = host.primaryWindow
                let entry = try require(owner.drivenSheet, "The sheet was not presented.")
                let sheet = entry.content
                let plain = sheet.windowRoom()
                host.apply([0] + toolbar(in: 0))
                try check(sheet.windowRoom().height < plain.height && sheet.usableContentSize.height == sheet.windowRoom().height,
                          "An open sheet did not shrink to fit after mounting the parent toolbar.")
                host.apply([0] + AlertTests.remove(3))
                try check(sheet.usableContentSize.height == plain.height,
                          "An open sheet did not recover its height after removing the parent toolbar.")
            }
        },
        Case("ToolbarItemsModelTests.sheetToolbarReducesRoom") {
            try AlertTests.withHost(deferredWindow: false) { host in
                let room = SpecScreen.room
                defer { SpecScreen.room = room }
                SpecScreen.room = NSSize(width: 560, height: 420)
                host.drive(SpecSteps("roc-spec 1"))
                host.apply([0] + sheet(height: "fixed:900"))
                let owner = host.primaryWindow
                let entry = try require(owner.drivenSheet, "The sheet was not presented.")
                let sheet = entry.content
                let plainRoom = sheet.windowRoom()
                let plainFrame = sheet.window.frame.size
                try check(sheet.usableContentSize.height == plainRoom.height,
                          "Tall sheet content did not reach its height limit.")

                host.apply([0] + toolbar())
                try check(sheet.window.toolbar?.items.map(\.label) == ["Sheet action"],
                          "The toolbar was not mounted on the sheet.")
                try check(sheet.windowRoom().height < plainRoom.height
                          && sheet.usableContentSize.height == sheet.windowRoom().height
                          && sheet.window.frame.height <= plainFrame.height,
                          "A visible toolbar must fit within the same sheet frame as the plain sheet.")

                host.apply([0] + AlertTests.remove(3))
                try check(sheet.windowRoom() == plainRoom && sheet.usableContentSize.height == plainRoom.height,
                          "Removing the sheet toolbar did not restore its content room.")
            }
        },
        Case("ToolbarItemsModelTests.sheetToolbarAppearsInDump") {
            try AlertTests.withHost(deferredWindow: false) { host in
                host.apply([0] + sheet(height: "fixed:120") + toolbar())
                let owner = host.primaryWindow
                let entry = try require(owner.drivenSheet, "The sheet was not presented.")
                let located = host.locate("toolbar-item", "Sheet action", in: entry.node)
                try check(located.nodes.count == 1 && located.nodes.first === host.node(4),
                          "The sheet toolbar item could not be located.")

                let dump = owner.dumpWindow()
                let toolbar = "    (toolbar :style expanded :display icon-and-label"
                let item = #"      (item "Sheet action")"#
                let index = try require(dump.firstIndex(of: toolbar), "The sheet dump omitted its toolbar.")
                try check(index + 1 < dump.count && dump[index + 1].hasPrefix(item),
                          "The sheet toolbar dump omitted its item.")
            }
        },
    ]
}
