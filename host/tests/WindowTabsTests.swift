import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum WindowTabsTests {
    private static func label(_ value: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        AlertTests.elem("ui-text", id, in: parent) + AlertTests.text(value, id + 1, in: id)
    }

    /// Windows of one kind as tabs, with the first in front.
    private static func withTabs(_ count: Int = 2, _ run: @MainActor (Host, WindowHost, WindowHost) throws -> Void) throws {
        try AlertTests.withHost { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-windows", 1, in: 0)
            for (id, title) in [(UInt32(10), "First"), (20, "Second"), (60, "Third")].prefix(count) {
                batch += AlertTests.elem("ui-window", id, in: 1)
                batch += AlertTests.attr("window-title", "text:" + title, at: id)
                batch += WindowOwnershipModelTests.listener(id, handler: id + 100, type: "close-request")
                batch += label(title, id + 1, in: id)
            }
            host.apply(batch)
            let owners = host.documentWindows
            for owner in owners {
                owner.window.alphaValue = 0
                owner.canBeTab(besideRowsOf: 1)
            }
            host.beginPresenting()
            for owner in owners.dropFirst().reversed() { owners[0].window.addTabbedWindow(owner.window, ordered: .above) }
            owners[0].selectTab()
            for owner in owners { owner.window.contentView?.layoutSubtreeIfNeeded() }
            host.sync()
            try check(owners[0].tabCount == count && !owners[0].isBehindTab && owners[1].isBehindTab, "The windows are not tabs.")
            try run(host, owners[0], owners[1])
        }
    }

    /// The first tab leaves the front, so the group shows the second, and
    /// nothing makes that window main.
    private static func showsWhatWaited(_ how: String, leave: @MainActor (Host, WindowHost) -> Void) throws {
        try withTabs(3) { host, first, second in
            let sheets = QueuedSheets()
            second.sheetPresenter = sheets
            host.apply([0] + label("One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight\nNine\nTen", 30, in: 20) + AlertTests.alert("Keep it?", id: 40, in: 20))
            host.sync()
            try check(second.isBehindTab && sheets.count == 0, "The alert did not wait for its tab.")
            let passes = second.work.layoutPass
            leave(host, first)
            try MainLoop.wait { host.pending.posted == 0 }
            try check(!second.isBehindTab && second.tabCount == 2, "The second tab does not show after \(how).")
            try check(second.work.layoutPass > passes && sheets.count == 1, "What waited in the tab was not done after \(how).")
        }
    }

    static let cases: [Case] = [
        Case("WindowTabsTests.tabShowsWhenAnotherMovesOut") {
            try showsWhatWaited("Move Tab to New Window") { $1.window.moveTabToNewWindow(nil) }
        },
        Case("WindowTabsTests.tabShowsWhenAnotherIsDraggedOut") {
            try showsWhatWaited("a drag") { _, first in first.window.tabGroup?.removeWindow(first.window) }
        },
        Case("WindowTabsTests.tabShowsWhenAnotherCloses") {
            try showsWhatWaited("a close") { host, _ in host.apply([0] + AlertTests.remove(10)) }
        },
        Case("WindowTabsTests.lateQuestionOfTabWaits") {
            try withTabs(3) { host, first, second in
                let sheets = QueuedSheets()
                second.sheetPresenter = sheets
                try check(!host.shouldClose(second.window), "The window closed without its page.")
                host.personActs(in: first)
                host.apply([0] + AlertTests.alert("Save it?", id: 40, in: 20))
                host.sync()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(second.isBehindTab && !first.isBehindTab && sheets.count == 0, "A late question took the front from the person.")
            }
        },
        Case("WindowTabsTests.tabThatIsAskedToCloseComesForward") {
            try withTabs(3) { host, first, second in
                let sheets = QueuedSheets()
                second.sheetPresenter = sheets
                AlertTests.answer = { _ in [0] + AlertTests.alert("Save it?", id: 40, in: 20) }
                try check(!host.shouldClose(second.window), "The window closed without its page.")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(!second.isBehindTab && first.isBehindTab && sheets.count == 1, "The question did not come forward with its tab.")
            }
        },
        Case("WindowTabsTests.tabBehindIsLaidOutWhenItShows") {
            try withTabs { host, first, second in
                let passes = second.work.layoutPass, height = first.window.frame.height
                host.apply([0] + label("One\nTwo\nThree\nFour\nFive\nSix\nSeven\nEight\nNine\nTen", 30, in: 20))
                host.sync()
                try check(second.work.layoutPass == passes && first.window.frame.height == height, "A tab behind laid itself out.")
                host.activateWindow(second)
                host.becameMain(second)
                try check(!second.isBehindTab && second.work.layoutPass > passes, "The tab was not laid out as it came to the front.")
                try check(second.page.frame.height >= second.document.frame.height - 0.5, "The page of the tab does not fit in its window.")
            }
        },
        Case("WindowTabsTests.tabTakesTheSizeOfTheOthers") {
            try withTabs { host, first, second in
                first.window.setContentSize(NSSize(width: 700, height: 500))
                host.activateWindow(second)
                host.becameMain(second)
                try check(second.window.frame == first.window.frame, "The window changed its frame to \(second.window.frame) for another tab.")
            }
        },
        Case("WindowTabsTests.sheetOfTabBehindWaits") {
            try withTabs { host, _, second in
                let sheets = QueuedSheets()
                second.sheetPresenter = sheets
                host.apply([0] + AlertTests.elem("ui-sheet", 40, in: 20) + label("Details", 41, in: 40))
                host.sync()
                try check(sheets.count == 0 && !second.hasAttachedSheet, "A sheet opened over a tab behind.")
                host.activateWindow(second)
                host.becameMain(second)
                try check(sheets.count == 1, "The sheet did not open as its tab came to the front.")
            }
        },
        Case("WindowTabsTests.windowKeepsItsContentsWhenTheBarGoes") {
            try withTabs { host, first, second in
                second.window.moveTabToNewWindow(nil)
                host.sync()
                for owner in [first, second] {
                    owner.window.contentView?.layoutSubtreeIfNeeded()
                }
                host.sync()
                for owner in [first, second] {
                    try check(owner.tabCount == 1 && owner.usableContentSize.height == second.usableContentSize.height
                        && owner.page.frame.height >= owner.document.frame.height - 0.5,
                        "\(owner.window.title) has \(owner.usableContentSize) after the bar went.")
                }
            }
        },
    ]
}
