import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum DockTileTests {
    static let cases: [Case] = [
        Case("DockTileTests.nativeLifecycle") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let tile = NSApp.dockTile
            host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0)
                + AlertTests.elem("ui-dock-tile", 2, in: 1)
                + AlertTests.attr("badge", "text:none", at: 2))
            try check(tile.badgeLabel == "none" && tile.contentView == nil && host.dockTile.timer == nil,
                      "An idle tile needs only its literal badge label.")
            try check(host.node(2).view == nil && (host.node(1).view as? NSStackView)?.arrangedSubviews.isEmpty == true,
                      "The tile took a place in the window layout.")

            host.apply([0] + AlertTests.attr("progress", "indeterminate", at: 2))
            let firstTimer = try timer(host)
            let content = tile.contentView as? DockTileView
            try check(firstTimer.timeInterval == 0.1 && content?.indicator.isIndeterminate == true,
                      "Indeterminate progress needs a native bar with a 10 Hz redraw.")
            let firstFire = firstTimer.fireDate
            RunLoop.main.run(until: firstFire.addingTimeInterval(0.05))
            try check(firstTimer.fireDate > firstFire && tile.contentView === content,
                      "The installed timer did not fire with the indeterminate tile mounted.")
            host.apply([0] + AlertTests.attr("badge", "text:2", at: 2))
            try check(host.dockTile.timer === firstTimer && tile.contentView === content && tile.badgeLabel == "2",
                      "A badge update restarted the progress bar.")

            host.apply([0] + AlertTests.attr("progress", "determinate 40 100", at: 2))
            try check(!firstTimer.isValid && host.dockTile.timer == nil && tile.badgeLabel == "2",
                      "Determinate progress retained the animation timer or lost the badge.")
            try check(tile.contentView === content && content?.indicator.isIndeterminate == false
                      && content?.indicator.minValue == 0 && content?.indicator.maxValue == 100
                      && content?.indicator.doubleValue == 40,
                      "The native progress indicator did not receive the determinate range and value.")

            host.apply([0] + AlertTests.attr("progress", "indeterminate", at: 2))
            let secondTimer = try timer(host)
            host.apply([0] + AlertTests.attr("progress", "idle", at: 2))
            try check(!secondTimer.isValid && tile.contentView == nil && tile.badgeLabel == "2",
                      "Returning to idle did not remove the custom content while keeping the badge.")

            host.apply([0] + AlertTests.attr("progress", "indeterminate", at: 2))
            let thirdTimer = try timer(host)
            host.apply([0] + AlertTests.remove(1))
            try check(!thirdTimer.isValid && tile.contentView == nil && tile.badgeLabel == nil,
                      "Removing the tile's ancestor left native state running.")

            host.apply([0] + AlertTests.elem("ui-dock-tile", 3, in: 0)
                + AlertTests.attr("progress", "indeterminate", at: 3) + AlertTests.attr("badge", "text:3", at: 3))
            let stopTimer = try timer(host)
            host.stop()
            try check(!stopTimer.isValid && tile.contentView == nil && tile.badgeLabel == nil,
                      "Stopping the page left the Dock presentation active.")
        },
        Case("DockTileTests.fixedStacksAndFlowsSkipTheTile", fixedStacksAndFlowsSkipTheTile),
        Case("DockTileTests.gridsAndListsSkipTheTile", gridsAndListsSkipTheTile),
        Case("DockTileTests.viewlessSiblingsKeepTheirSlots", viewlessSiblingsKeepTheirSlots),
        Case("DockTileTests.reloadRetiresTheOldPresentation") {
            let old = HostSplitTests.makeHost()
            defer { old.retire() }
            old.apply([0] + AlertTests.elem("ui-dock-tile", 1, in: 0)
                + AlertTests.attr("progress", "indeterminate", at: 1) + AlertTests.attr("badge", "text:old", at: 1))
            let redraw = try timer(old)
            old.retire()
            try check(!redraw.isValid && NSApp.dockTile.contentView == nil && NSApp.dockTile.badgeLabel == nil,
                      "Reload's retirement did not clear the old tile.")
            let fresh = Host(windowHost: old.primaryWindow, services: ServiceRegistry())
            defer { fresh.stop() }
            fresh.apply([0] + AlertTests.elem("ui-dock-tile", 1, in: 0) + AlertTests.attr("badge", "text:new", at: 1))
            try check(NSApp.dockTile.badgeLabel == "new" && fresh.dockTile.timer == nil,
                      "The fresh page could not mount its independent tile.")
        },
        Case("DockTileTests.virtualStateNeverTouchesNativeTile") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + AlertTests.elem("ui-dock-tile", 1, in: 0) + AlertTests.attr("badge", "text:live", at: 1))
            let driven = DockTile(screen: .virtual)
            let node = Node(.element("ui-dock-tile"))
            node.attrs = ["badge": "text:virtual", "progress": "indeterminate"]
            driven.mount(node)
            try check(driven.badge == "virtual" && driven.progress == .indeterminate && driven.timer == nil,
                      "The virtual tile did not retain decoded state without a timer.")
            driven.unmount(node)
            try check(NSApp.dockTile.badgeLabel == "live" && NSApp.dockTile.contentView == nil,
                      "The virtual tile changed the Dock during mount or cleanup.")
        },
    ]

    private static func fixedStacksAndFlowsSkipTheTile() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, AlertTests.elem("ui-hstack", 1, in: 0),
            AlertTests.attr("spacing", "5", at: 1),
            fixedButton(2, in: 1), AlertTests.elem("ui-dock-tile", 3, in: 1), fixedButton(4, in: 1))
        let stack = host.node(1).view as? Stack
        try check(stack?.framed == true && stack?.placed?.count == 2 && stack?.framedWidth == 85,
                  "The Dock declaration changed the fixed stack's placement or measured width.")
        apply(host, AlertTests.remove(3), AlertTests.elem("ui-wrap", 5, in: 0),
            fixedButton(6, in: 5), AlertTests.elem("ui-dock-tile", 7, in: 5), fixedButton(8, in: 5))
        let flow = host.node(5).view as? Flow
        try check(flow?.subviews.count == 2 && host.node(6).view?.superview === flow && host.node(8).view?.superview === flow,
                  "The Dock declaration occupied a place in the flow.")
    }

    private static func gridsAndListsSkipTheTile() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, AlertTests.elem("ui-form-grid", 1, in: 0),
            AlertTests.elem("ui-dock-tile", 2, in: 1), AlertTests.elem("ui-form-row", 3, in: 1),
            fixedButton(4, in: 3), fixedButton(5, in: 3))
        let grid = (host.node(1).view as? GridBox)?.nativeGrid
        try check(grid?.numberOfRows == 1 && grid?.numberOfColumns == 2,
                  "The Dock declaration occupied a form grid row.")
        apply(host, AlertTests.remove(2), AlertTests.elem("ui-dock-tile", 6, in: 3))
        try check(grid?.cell(atColumnIndex: 0, rowIndex: 0).contentView === host.node(4).view
                  && grid?.cell(atColumnIndex: 1, rowIndex: 0).contentView === host.node(5).view,
                  "The Dock declaration occupied a form grid column.")
        apply(host, AlertTests.remove(6), AlertTests.elem("ui-list", 7, in: 0),
            AlertTests.elem("ui-row", 8, in: 7), AlertTests.elem("ui-dock-tile", 9, in: 7),
            AlertTests.elem("ui-row", 10, in: 7))
        let rows = (host.node(7).view as? RowContainer)?.rowModel.rows.map(\.id)
        try check(rows == [8, 10], "The Dock declaration occupied a list row.")
    }

    private static func viewlessSiblingsKeepTheirSlots() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, AlertTests.elem("ui-box", 1, in: 0),
            AlertTests.elem("ui-dock-tile", 2, in: 1), fixedButton(3, in: 1))
        let box = host.node(1).view as? Surface
        try check(box?.child === host.node(3).view, "The Dock declaration displaced the box's child.")
        apply(host, AlertTests.remove(2), AlertTests.elem("ui-tooltip", 4, in: 0),
            AlertTests.elem("ui-dock-tile", 5, in: 4), fixedButton(6, in: 4))
        try check(host.shownView(host.node(4)) === host.node(6).view,
                  "The Dock declaration displaced the tooltip's child.")
        apply(host, AlertTests.remove(5), AlertTests.elem("ui-split", 7, in: 0),
            fixedButton(8, in: 7), AlertTests.elem("ui-dock-tile", 9, in: 7), fixedButton(10, in: 7))
        let split = host.node(7).view as? SplitBox
        try check(split?.arrangedSubviews.count == 2, "The Dock declaration occupied a split pane.")
    }

    private static func apply(_ host: Host, _ commands: [UInt8]...) {
        host.apply([0] + commands.flatMap { $0 })
    }

    private static func fixedButton(_ id: UInt32, in parent: UInt32) -> [UInt8] {
        AlertTests.elem("ui-button", id, in: parent)
            + AlertTests.attr("width", "fixed:40", at: id) + AlertTests.attr("height", "fixed:20", at: id)
    }

    private static func timer(_ host: Host) throws -> Timer {
        guard let timer = host.dockTile.timer, timer.isValid else {
            throw CheckFailure(message: "Live indeterminate progress did not start a redraw timer.", file: #filePath, line: #line)
        }
        return timer
    }
}
