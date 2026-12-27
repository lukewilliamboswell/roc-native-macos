import AppKit
@testable import HostCore
import RocABI
@testable import HostTestSupport
@testable import RocHost

/// The list of a `table_list` tells the engine what the user did, and shows
/// what the engine answers. These tests hold what it sends: each click and key
/// press once, in order, also for a row that has not loaded.
@MainActor
enum ListGestureTests {
    private static let list: UInt32 = 10, firstRow: UInt32 = 100
    private static let total = 1_000, held = 4
    /// So few that the list shows them all. AppKit reads the place of an event in a
    /// window that is not on the screen as another one, and scrolls a longer list
    /// towards it during a drag.
    private static let few = 6

    static let cases: [Case] = End.allCases.map { end in
        Case("ListGestureTests.decisionEnds.\(end)") { try decisionEnds(end) }
    } + Arrival.allCases.map { end in
        Case("ListGestureTests.rowOfAKeyComes.\(end)") { try rowOfAKeyComes(end) }
    } + [
        Case("ListGestureTests.releaseOfAPagedRow") {
            // Rows 0 to 3 are on the page, and the page after the press has others.
            for (first, last, sends) in [(5, 5, ["1 1 only 5"]), (1, 1, ["1 1 only 1 101"]), (1, 3, ["1 1 only 1 101", "2 0 extend 3"])] {
                try drag(ordered: false, from: first, to: last, sends: sends) { host in
                    host.apply([0] + newPlaces() + AlertTests.remove(firstRow + 1) + row(99, before: firstRow))
                }
            }
        },
        Case("ListGestureTests.clickThatWaitsKeepsItsRow") {
            // The page changes while the click stands behind another one.
            try withList(ordered: false) { host, box in
                host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
                box.select(row: 900, gesture: .plain)
                box.select(row: 2, gesture: .command)
                box.select(row: 800, gesture: .shift)
                host.apply([0] + newPlaces() + AlertTests.remove(firstRow + 2))
                for number in 1...3 {
                    host.apply([0] + AlertTests.attr("gesture-answer", "\(number)", at: list))
                    try MainLoop.wait { host.pending.posted == 0 }
                }
                try expect(["1 0 only 900", "2 1 toggle 2 102", "3 1 extend 800"])
            }
        },
        Case("ListGestureTests.keysAreSentOneByOne") {
            try withList(keys: true) { host, box in
                try check(host.primaryWindow.window.makeFirstResponder(box.table), "Could not focus the list.")
                let keys = Array(repeating: "ArrowDown", count: 30) + ["ArrowUp", "shift+ArrowDown", "shift+ArrowUp",
                    "opt+ArrowDown", "shift+opt+ArrowUp", "shift+Space", "Enter"]
                for key in keys {
                    guard case .delivered = host.press(key) else { throw ItfProblem("Could not press \(key).") }
                }
                // Return waits for the place of the row that it opens.
                try MainLoop.wait { host.pending.posted == 0 }
                try expect(Array(repeating: "step 1", count: 30) + ["step -1", "extend-step 1", "extend-step -1",
                    "step \(Int64.max)", "extend-step \(-Int64.max)", "toggle", "show", "activate"])
            }
        },
        Case("ListGestureTests.menuOfTheRowsIsAskedForOnce") {
            // The engine doesn't answer here, so no menu opens.
            let ways: [(String, @MainActor (ListBox, NSTextField) throws -> Void)] = [
                ("menu 2", { box, _ in try check(box.table.menu(for: try secondaryClick(box, row: 2)) == nil, "A menu opened without its rows.") }),
                ("menu 2", { box, _ in try click(box, row: 2, .control) }),
                // VoiceOver's event lies on the edge of the text, where the next row can begin.
                ("menu 1", { box, label in
                    try check(label.menu === box.table.menu, "The text of a row offers no menu.")
                    try check(label.menu(for: try secondaryClick(box, row: 2)) == nil, "The text has the menu of another time.")
                }),
                ("menu 900", { box, _ in
                    box.table.scrollRowToVisible(900)
                    _ = box.table.menu(for: try secondaryClick(box, row: 900))
                }),
            ]
            for (way, (sent, open)) in ways.enumerated() {
                try withList(columns: true, menu: true) { host, box in
                    let label = try require(host.node(firstRow + 1 + 1_000).view as? NSTextField, "The row has no label.")
                    try check(box.table.menu != nil, "The list has no menu.")
                    let event = try secondaryClick(box, row: 2)
                    let clicked = box.table.row(at: box.table.convert(event.locationInWindow, from: nil))
                    try check(clicked == 2, "The click is on row \(clicked).")
                    AlertTests.events.removeAll()
                    try open(box, label)
                    try expect([sent], "Way \(way).")
                }
            }
        },
        Case("ListGestureTests.menuThatWaitedOpensOnce") {
            // The click before it waits for the app, so the menu does too.
            let hits: [(String, @MainActor (ListBox, NSTextField) throws -> Void)] = [
                ("text", { box, label in label.rightMouseDown(with: try secondaryClick(box, row: 2)) }),
                ("row", { box, _ in box.table.rightMouseDown(with: try secondaryClick(box, row: 2)) }),
                ("Control-click", { box, _ in try click(box, row: 2, .control) }),
                ("VoiceOver", { box, label in
                    try check(label.menu(for: try secondaryClick(box, row: 0)) == nil, "The menu opened before its rows were known.")
                }),
                ("row, twice", { box, _ in
                    box.table.rightMouseDown(with: try secondaryClick(box, row: 2))
                    box.table.rightMouseDown(with: try secondaryClick(box, row: 2))
                }),
            ]
            for (name, hit) in hits {
                let opened = try menusOpened(after: hit)
                try check(opened == [102], "\(name): the menus opened for \(opened).")
            }
        },
        Case("ListGestureTests.undecidedMenuOpensWithTheAnswer") {
            // The app doesn't say which rows are selected. It is asked again, and answers
            // in that turn or later.
            for isLater in [false, true] {
                try withList(ordered: false, columns: true, menu: true) { host, box in
                    var asked: [String] = [], opened = 0
                    let answer = [0] + AlertTests.attr("gesture-answer", "1", at: list)
                    AlertTests.answer = { event in
                        asked.append(event.node == 50 ? "rows" : "gesture")
                        if event.node == list { return isLater ? [] : answer }
                        return asked.count == 1 ? [] : [0] + AlertTests.attr("asked", "1", at: 50)
                    }
                    host.menuMirror.shows = { _, _, _ in opened += 1 }
                    if isLater { host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false) }
                    box.table.rightMouseDown(with: try secondaryClick(box, row: 2))
                    if isLater {
                        try MainLoop.wait { host.pending.posted == 0 }
                        try check(opened == 0, "The menu opened without its rows.")
                        host.apply(answer)
                    }
                    try MainLoop.wait { opened == 1 }
                    try check(asked == ["rows", "gesture", "rows"], "The app was asked \(asked).")
                }
            }
        },
        Case("ListGestureTests.menuKeyReachesTheSelectedRow") {
            // The selected row is number 900, and the list holds the first four.
            for (isOrdered, stays, sent) in [
                (true, true, ["show", "window", "menu 900"]), (false, true, ["show", "window", "menu 501"]),
                (true, false, ["show"]), (false, false, ["show"]),
            ] {
                try withList(ordered: isOrdered, columns: true, menu: true) { host, box in
                    host.apply([0] + listen("window", at: list))
                    try MainLoop.wait { host.pending.posted == 0 }
                    AlertTests.events.removeAll()
                    var heard: [String] = [], opened = 0, menus = 0
                    AlertTests.answer = { event in
                        let text = String(decoding: event.payload, as: UTF8.self)
                        let words = text.split(separator: " ").map(String.init)
                        let asked = { menus += 1; return AlertTests.attr("asked", "\(menus)", at: 50) }
                        if event.node == 50 {
                            heard.append("menu \(text)")
                            return [0] + asked()
                        }
                        guard words.count > 2 else {
                            guard let start = Int(words[0]), start > held, !heard.contains("window") else { return [] }
                            heard.append("window")
                            let gone = (0..<UInt32(held)).flatMap { AlertTests.remove(firstRow + $0) }
                            return [0] + gone + AlertTests.attr("window-start", "899", at: list)
                                + (500..<504).flatMap(cells) + AlertTests.attr("selected", "true", at: 501)
                        }
                        heard.append(words.dropFirst(2).joined(separator: " "))
                        if words[2] == "show" { return [0] + AlertTests.attr("gesture-answer", words[0] + (stays ? " 900" : ""), at: list) }
                        return [0] + asked() + AlertTests.attr("gesture-answer", words[0], at: list)
                    }
                    host.menuMirror.shows = { _, _, _ in opened += 1 }
                    box.table.showContextMenuForSelection(nil)
                    try MainLoop.wait { host.pending.posted == 0 && (opened == 1 || !stays) }
                    try check(heard == sent && opened == (stays ? 1 : 0) && (box.table as? ListTable)?.waitsForMenu == false && host.primaryWindow.work.inputIgnored == 0,
                              "Ordered \(isOrdered), the row stays \(stays): the app heard \(heard), and \(opened) menus opened.")
                }
            }
        },
        Case("ListGestureTests.menuKeyWithoutARowOpensTheMenuAround") {
            for way in MenuAround.allCases { try menuAround(way) }
        },
        Case("ListGestureTests.selectedRowGoesWhileItLoads") {
            // Return finds that no row starts an edit, and the menu key opens nothing.
            for (isMenu, wanted) in [(false, ["show", "activate"]), (true, ["show"])] {
                try withList(ordered: false, keys: true, menu: true) { host, box in
                    try check(host.primaryWindow.window.makeFirstResponder(box.table), "Could not focus the list.")
                    let around = Around()
                    around.nextResponder = box.table.nextResponder
                    box.table.nextResponder = around
                    host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
                    if isMenu {
                        box.table.showContextMenuForSelection(nil)
                    } else {
                        guard case .delivered = host.press("Enter") else { throw ItfProblem("Could not press Return.") }
                    }
                    host.apply([0] + AlertTests.attr("gesture-answer", "1 900", at: list))
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(host.waits(in: box), "The list did not wait for the row.")
                    try expect(["show"])
                    host.apply([0] + newPlaces())
                    host.post {}
                    try MainLoop.wait { host.pending.posted == 0 }
                    try expect(wanted)
                    // After Return the list waits for the answer to `activate`.
                    try check(host.waits(in: box) != isMenu && around.opened == 0 && host.primaryWindow.work.inputIgnored == (isMenu ? 1 : 0),
                              "Menu \(isMenu): \(around.opened) menus opened, and \(host.primaryWindow.work.inputIgnored) inputs were ignored.")
                }
            }
        },
        Case("ListGestureTests.showWaitsOnceForAnAppThatDoesNotAnswer") {
            try withList(ordered: false, keys: true, services: .builtIn) { host, box in
                try check(host.primaryWindow.window.makeFirstResponder(box.table), "Could not focus the list.")
                zl_hold(1)
                defer { zl_hold(0) }
                host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
                @MainActor func enter() throws {
                    guard case .delivered = host.press("Enter") else { throw ItfProblem("Could not press Return.") }
                }
                try enter()
                try check(host.waits(in: box), "Return did not wait for the app.")
                try check(zl_skip(5_000) != 0, "The clock did not move.")
                host.endOverdueDecisions()
                try MainLoop.wait { host.pending.posted == 0 }
                try enter()
                try check(!host.waits(in: box), "Return waited again.")
                try MainLoop.wait { host.pending.posted == 0 }
                try expect(["show", "activate", "show", "activate"])
            }
        },
        Case("ListGestureTests.menuThatIsLateStaysClosed") {
            let changes: [(String, @MainActor (Host, ListBox) -> Void)] = [
                ("a sheet", { host, _ in host.primaryWindow.focusSheetCount += 1 }),
                ("a scroll", { _, box in box.table.scrollRowToVisible(500) }),
                ("a key", { host, _ in host.personActs(in: host.primaryWindow) }),
            ]
            for (name, change) in changes {
                let opened = try menusOpened(after: { box, _ in box.table.rightMouseDown(with: try secondaryClick(box, row: 2)) }, meanwhile: change)
                try check(opened.isEmpty, "After \(name) a menu opened for \(opened).")
            }
        },
        Case("ListGestureTests.clicksReachRowsThatHaveNotLoaded") {
            try withList { _, box in
                box.select(row: 900, gesture: .plain)
                box.select(row: 700, gesture: .command)
                box.select(row: 800, gesture: .shift)
                box.activate(row: 600)
                box.requestSelectAll()
                box.deselectAll()
                try expect(["only 900", "toggle 700", "extend 800", "activate 600", "everything", "nothing"])
            }
        },
        Case("ListGestureTests.nativeClicks") {
            try withList { _, box in
                try click(box, row: 1)
                try click(box, row: 2, .command)
                try click(box, row: 7, .shift)
                try click(box, row: 1, [.command, .shift])
                try click(box, row: 3, clicks: 2)
                try expect(["only 1", "toggle 2", "extend 7", "toggle 1", "activate 3"])
                try check(box.selectedRows.isEmpty, "The list showed a selection that the engine did not give it.")
            }
        },
        Case("ListGestureTests.dragSelectsARange") {
            try withList(rows: few) { _, box in
                try click(box, row: 1, dragTo: 3)
                try expect(["only 1", "extend 3"])
            }
        },
        Case("ListGestureTests.dragUp") {
            try drag(from: 3, to: 1, sends: ["only 3", "extend 1"])
        },
        Case("ListGestureTests.pressOnHighlightedRows") {
            // AppKit answers a press on a highlight late, or not at all when a drag
            // ends on the rows that it began with.
            for (modifiers, last, sends) in [([], nil, ["only 2"]), (.control, nil, ["only 2"]), ([], 3, ["only 2", "extend 3"]),
                                             ([], 1, ["only 2", "extend 1"])] as [(NSEvent.ModifierFlags, Int?, [String])] {
                for selected in [1...3, 2...2] {
                    try withList(rows: few) { host, box in
                        host.apply(selected.reduce([0]) { $0 + AlertTests.attr("selected", "true", at: firstRow + UInt32($1)) })
                        try click(box, row: 2, modifiers, dragTo: last)
                        try expect(sends)
                        try check(Array(box.selectedRows) == Array(selected), "The list changed the highlights by itself.")
                    }
                }
            }
        },
        Case("ListGestureTests.selectAllFollowsTheFocus") {
            for (selection, rows, sends) in [("many", few, ["everything"]), ("many", 0, ["everything"]), ("one", few, [])] {
                try withList(selection: selection, keys: true, rows: rows) { host, box in
                    let window = host.primaryWindow.window
                    try check(window.makeFirstResponder(box.table), "Could not focus the list.")
                    let action = #selector(NSText.selectAll(_:))
                    let item = NSMenuItem(title: "Select All", action: action, keyEquivalent: "a")
                    try check(box.table.validateUserInterfaceItem(item) == !sends.isEmpty, "Select All of \(selection) has the wrong state.")
                    try check(window.firstResponder?.tryToPerform(action, with: item) == true, "Select All did not reach the list.")
                    try expect(sends)
                }
            }
        },
        Case("ListGestureTests.typingSelectsOneRow") {
            try withList(keys: true, rows: 1) { host, box in
                // The row is highlighted already, so AppKit reports no change.
                host.apply([0] + AlertTests.attr("selected", "true", at: firstRow))
                try check(host.primaryWindow.window.makeFirstResponder(box.table), "Could not focus the list.")
                guard case .delivered = host.press("r") else { throw ItfProblem("Could not type.") }
                try expect(["only 0"])
            }
        },
        Case("ListGestureTests.dragSelectsWhereItEnds") {
            try drag(selection: "one", from: 1, to: 3, sends: ["only 3"])
        },
        Case("ListGestureTests.dragFromARowThatBecomesAHeading") {
            try drag(from: 1, to: 3, sends: ["only 2", "extend 3"]) { host in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 1))
            }
        },
        Case("ListGestureTests.dragOnFromARowThatBecomesAHeading") {
            try dragOn(over: [5, 3, 5], shows: { Array(2...$0) }, sends: ["only 2", "extend 5"]) { host in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 1))
            }
        },
        Case("ListGestureTests.dragOnOverARowThatBecomesAHeading") {
            try dragOn(over: [5, 3, 5], shows: { (1...$0).filter { $0 != 3 } }, sends: ["only 1", "extend 5"]) { host in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 3))
            }
        },
        // The rows that were highlighted when the turn came stay so until the mouse moves.
        Case("ListGestureTests.dragOnFromARowThatLeaves") {
            try dragOn(over: [4, 2, 4], shows: { Array(1...$0) }, atTheTurn: [1, 2, 3], sends: ["only 1", "extend 4"]) { host in
                host.apply(commandBatch(AlertTests.attr("view-order", "2", at: list), AlertTests.attr("view-rows", String(few - 1), at: list),
                                        AlertTests.remove(firstRow + 1)))
            }
        },
        Case("ListGestureTests.dragOnFromTheLastRowThatLeaves") {
            // Where the pressed row was, the drag is on no row that anyone pressed.
            try dragOn(from: 3, over: [1, 2, 0], shows: { $0 == 2 ? [] : Array($0...2) }, sends: ["only 2", "extend 0"]) { host in
                host.apply(commandBatch(AlertTests.attr("view-order", "2", at: list), AlertTests.attr("view-rows", "3", at: list),
                                        AlertTests.remove(firstRow + 3)))
            }
        },
        Case("ListGestureTests.dragOnFromARowThatMovesUp") {
            try dragOn(from: 2, over: [4, 0, 3], shows: { Array(min(1, $0)...max(1, $0)) }, atTheTurn: [1, 2, 3], sends: ["only 1", "extend 3"]) { host in
                host.apply(commandBatch(AlertTests.attr("view-order", "2", at: list), AlertTests.attr("view-rows", String(few - 1), at: list),
                                        AlertTests.remove(firstRow)))
            }
        },
        // The pointer ends where the pressed row was, on a row that nobody pressed.
        Case("ListGestureTests.dragBackToARowThatLeft") {
            try dragOn(over: [3, 0], shows: { $0 == 0 ? [] : Array(0...$0) }, atTheTurn: [0, 1], sends: []) { host in
                host.apply(commandBatch(AlertTests.attr("view-order", "2", at: list), AlertTests.attr("view-rows", String(few - 2), at: list),
                                        AlertTests.remove(firstRow), AlertTests.remove(firstRow + 1)))
            }
        },
        Case("ListGestureTests.dragOnInANewOrder") {
            try dragOn(over: [5, 3, 5], shows: { Array(1...$0) }, sends: ["only 1", "extend 5"]) { host in
                host.apply([0] + AlertTests.attr("view-order", "2", at: list) + row(99, before: firstRow))
            }
        },
        Case("ListGestureTests.pressOnAHeading") {
            try withList(rows: few) { host, box in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 2) + AlertTests.attr("selected", "true", at: firstRow + 3))
                try MainLoop.wait { host.pending.posted == 0 }
                let changes = Changes()
                let watch = NotificationCenter.default.addObserver(forName: NSTableView.selectionDidChangeNotification, object: box.table, queue: nil) { _ in
                    MainActor.assumeIsolated { changes.count += 1 }
                }
                defer { NotificationCenter.default.removeObserver(watch) }
                try click(box, row: 2)
                try expect([])
                let ignored = host.primaryWindow.work.inputIgnored
                try check(changes.count == 0 && box.table.selectedRowIndexes == [3] && ignored == 0,
                          "The selection changed \(changes.count) times, to \(Array(box.table.selectedRowIndexes)), and \(ignored) clicks were ignored.")
            }
        },
        Case("ListGestureTests.headingInADragKeepsItsColumn") {
            // The heading's one cell stands in the first column until AppKit can
            // give it the whole row.
            var shown: [[Bool]] = []
            try drag(columns: true, from: 1, to: 3, sends: ["only 2", "extend 3"]) { host in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 1) + AlertTests.remove(firstRow + 3_001))
                guard let table = (host.node(list).view as? ListBox)?.table else { return }
                shown.append((0..<table.numberOfColumns).map { table.view(atColumn: $0, row: 1, makeIfNecessary: false)?.subviews.isEmpty == false })
            }
            try check(shown == Array(repeating: [true, false], count: 4), "The columns that show the heading are \(shown).")
        },
        Case("ListGestureTests.clickOnARowThatBecomesAHeading") {
            try drag(from: 1, to: 1, sends: []) { host in
                host.apply([0] + AlertTests.attr("kind", "section", at: firstRow + 1))
            }
        },
        Case("ListGestureTests.clickOnARowThatLeaves") {
            for selection in ["many", "one"] {
                try drag(selection: selection, from: 1, to: 1, sends: []) { host in
                    host.apply([0] + AlertTests.attr("view-order", "2", at: list) + AlertTests.attr("view-rows", String(few - 1), at: list)
                        + AlertTests.remove(firstRow + 1))
                }
            }
        },
        Case("ListGestureTests.clickStaysOnItsRowWhenRowsCome") {
            for selection in ["many", "one"] {
                try drag(selection: selection, from: 2, to: 2, sends: ["1 2 only 3"]) { host in
                    host.apply([0] + AlertTests.attr("view-order", "2", at: list) + AlertTests.attr("view-rows", String(few + 1), at: list)
                        + row(99, before: firstRow))
                }
                // The pressed row moves to the front.
                try drag(selection: selection, from: 2, to: 2, sends: ["1 2 only 0"]) { host in
                    var move: [UInt8] = [4]
                    for id in [firstRow + 2, firstRow] { Wire.putU32(&move, id) }
                    host.apply([0] + AlertTests.attr("view-order", "2", at: list) + AlertTests.attr("view-rows", String(few + 1), at: list)
                        + row(99, before: firstRow + 1) + move)
                }
            }
        },
        Case("ListGestureTests.clickOnAPagedRowThatLeaves") {
            for (last, sends) in [(2, ["1 1 only 2 102"]), (3, ["1 1 only 2 102", "2 0 extend 3"])] {
                try drag(ordered: false, from: 2, to: last, sends: sends) { host in
                    host.apply([0] + newPlaces() + AlertTests.attr("view-rows", String(few - 2), at: list)
                        + AlertTests.remove(firstRow) + AlertTests.remove(firstRow + 2))
                }
            }
        },
        Case("ListGestureTests.clickInAListOfTheApp") {
            // A `Ui.list` sends the click to the row itself.
            let changes: [([UInt8], [UInt32])] = [(row(99, before: firstRow), [firstRow + 2]), (AlertTests.remove(firstRow), [firstRow + 2]), (AlertTests.remove(firstRow + 2), [])]
            for windowed in [true, false] {
                for (change, heard) in changes {
                    try withList(ordered: false, selection: "one", listens: false, windowed: windowed, rows: held) { host, box in
                        host.apply([0] + (0..<UInt32(held)).flatMap { listen("select", at: firstRow + $0) })
                        let total = held + (change.first == AlertTests.remove(1).first ? -1 : 1)
                        try hold(host, box.table, row: 2) { host.apply([0] + (windowed ? AlertTests.attr("view-rows", String(total), at: list) : []) + change) }
                        try check(AlertTests.events.map(\.node) == heard, "Windowed \(windowed): the click went to \(AlertTests.events.map(\.node)) and not \(heard).")
                    }
                }
            }
        },
        Case("ListGestureTests.dragRestsBeyondTheEdge") {
            // A row goes, and then the mouse rests below the list, which scrolls.
            try withList { host, box in
                let table = box.table
                let lastInSight = { box.visibleRowRange().upperBound - 1 }
                var first: Int?, began: UInt64 = 0, looks = 0
                try hold(host, table, row: 2, drags: { NSPoint(x: 20, y: box.convert(NSPoint(x: 0, y: box.bounds.maxY + 30), to: nil).y) }, rests: {
                    if first == nil { (first, began) = (lastInSight(), HostClock.now()) }
                    looks += 1
                    // Let go of a list that stays, before `PressLimit` ends the press. A Mac
                    // that was busy all this time has had few looks.
                    return first.map { lastInSight() > $0 } == true || looks >= 10 && HostClock.elapsed(from: began, to: HostClock.now()) > 700_000_000
                }) {
                    host.apply(commandBatch(AlertTests.attr("view-order", "2", at: list), AlertTests.attr("view-rows", String(total - 1), at: list), AlertTests.remove(firstRow)))
                }
                let start = try require(first, "Nothing was seen.")
                try check(lastInSight() > start, "The list did not scroll: it showed row \(start) and then \(lastInSight()).")
                try expect(["only 1", "extend \(lastInSight())"])
            }
        },
        Case("ListGestureTests.dragInANewOrder") {
            // The pressed row moves to the middle of the range.
            try drag(from: 1, to: 3, sends: ["only 1", "extend 3"]) { host in
                host.apply([0] + AlertTests.attr("view-order", "2", at: list) + row(99, before: firstRow))
            }
        },
        Case("ListGestureTests.dragUpFromARowNoLongerHeld") {
            try drag(from: 3, to: 1, sends: ["only 3", "extend 1"]) { host in
                host.apply([0] + AlertTests.remove(firstRow + 3))
            }
        },
        Case("ListGestureTests.clickOnARowHeldAgain") {
            // The row left the held rows and came back as another node.
            try drag(from: 3, to: 3, sends: ["only 3"]) { host in
                host.apply([0] + AlertTests.remove(firstRow + 3))
                host.apply([0] + row(99))
            }
        },
        Case("ListGestureTests.oneRowList") {
            try withList(selection: "one") { _, box in
                try click(box, row: 1)
                try click(box, row: 2, .shift)
                try click(box, row: 2, .command)
                try expect(["only 1", "only 2", "toggle-alone 2"])
            }
        },
        Case("ListGestureTests.unselectableList") {
            try withList(selection: "none", listens: false) { _, box in
                try click(box, row: 1)
                try check(AlertTests.events.isEmpty && box.selectedRows.isEmpty, "A list that only shows rows took a click.")
            }
        },
        Case("ListGestureTests.clickNamesItsRowAfterAnEarlierTurn") {
            // A turn that waits puts a row first, so each held row moves down.
            for modifiers: NSEvent.ModifierFlags in [[], .command, .shift] {
                try withList { host, box in
                    AlertTests.answer = { event in
                        guard String(decoding: event.payload, as: UTF8.self) == "sort" else { return [0] }
                        return [0] + AlertTests.attr("view-order", "2", at: list) + row(99, before: firstRow)
                    }
                    defer { AlertTests.answer = nil }
                    let place = clickPoint(box, row: 1)
                    host.turnQueue.enqueue(QueuedEvent(node: list, handler: list, payload: Array("sort".utf8)))
                    try click(box, at: place, modifiers)
                    let verb = modifiers == .command ? "toggle" : modifiers == .shift ? "extend" : "only"
                    let words = AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) }
                    try check(words == ["sort", "1 2 \(verb) 2"], "A click went to another row than the user saw: \(words).")
                }
            }
        },
        Case("ListGestureTests.assistiveAppChangesRows") {
            try withList { host, box in
                host.apply([0] + AlertTests.attr("selected", "true", at: firstRow) + AlertTests.attr("selected", "true", at: firstRow + 1))
                for (rows, sent) in [([0, 1, 3], ["toggle 3"]), ([1], ["toggle 0"]), ([2, 3], ["only 2", "extend 3"]),
                                     ([3, 5], ["only 3", "toggle 5"]), ([], ["nothing"])] {
                    AlertTests.events.removeAll()
                    box.table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
                    try expect(sent)
                    try check(Array(box.selectedRows) == [0, 1], "The list displayed the change before the engine accepted it.")
                }
            }
        },
        Case("ListGestureTests.onlyAnAnswerScrolls") {
            try withList { host, box in
                box.select(row: 900, gesture: .plain)
                host.apply([0] + AlertTests.attr("gesture-answer", "1 900", at: list))
                try check(box.visibleRowRange().contains(900), "The list did not show the row that the user went to.")
                box.scroll(toRow: 0)
                host.apply([0] + AlertTests.attr("view-order", "2", at: list))
                try check(box.visibleRowRange().contains(0), "A new order scrolled the list.")
                box.select(row: 500, gesture: .command)
                box.select(row: 0, gesture: .plain)
                host.apply([0] + AlertTests.attr("gesture-answer", "2 500", at: list))
                try check(box.visibleRowRange().contains(0), "The list went back to the row of an earlier gesture.")
            }
        },
    ]

    /// How the wait for the app's decision on a gesture of a `paged_list` ends.
    private enum End: CaseIterable {
        case answered, nothingAsked, onlyAStreamOpen, onlyPanelsOpen, taskFailed, jobBefore, listLeaves, limit
    }

    private static func decisionEnds(_ end: End) throws {
        try withList(ordered: false, services: .builtIn) { host, box in
            let requests = host.requests
            @MainActor func open() -> Bool { host.loads[list] != nil }
            switch end {
            case .onlyAStreamOpen: requests.begin(900, kind: 184, handler: nil, allowsUpdates: true, watches: true, subscribes: true)
            case .onlyPanelsOpen: for (id, kind) in [(900, 59), (901, 65)] as [(UInt64, UInt16)] { requests.begin(id, kind: kind, handler: nil, allowsUpdates: false) }
            case .nothingAsked, .listLeaves: break
            case .limit:
                zl_hold(1)
                fallthrough
            case .answered, .taskFailed, .jobBefore: requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            }
            defer { if end == .limit { zl_hold(0) } }
            box.select(row: 900, gesture: .plain)
            try check(box.isUndecided, "The list did not wait for the app.")
            var ran: [Int] = []
            for key in 1...2 {
                try check(host.keepKey(named: "keydown", in: host.primaryWindow) { ran.append(key) }, "Key \(key) overtook the gesture.")
            }
            let ends = end != .nothingAsked && end != .onlyAStreamOpen && end != .onlyPanelsOpen
            if ends && end != .listLeaves {
                try MainLoop.wait { host.pending.posted == 0 }
                try check(open() && ran.isEmpty, "The window did not wait for a job that can answer.")
            }
            switch end {
            case .nothingAsked, .onlyAStreamOpen, .onlyPanelsOpen: break
            case .answered: host.apply([0] + AlertTests.attr("gesture-answer", "1 900", at: list))
            case .taskFailed: requests.finish(try require(requests[900], "The task is gone.").request)
            case .jobBefore:
                // The app asks for the gesture in the turn that ends the job before it.
                let before = (sent: requests.latest, waiting: host.waiting.latest)
                requests.finish(try require(requests[900], "The job is gone.").request)
                requests.begin(901, kind: 8, handler: nil, allowsUpdates: false)
                host.followLoads(after: before, askedBy: nil, answered: nil)
                host.post {}
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ran.isEmpty, "The window did not wait for the job that the first one led to.")
                requests.finish(try require(requests[901], "The task is gone.").request)
            case .listLeaves: host.apply([0] + AlertTests.remove(list))
            case .limit:
                try check(zl_skip(4_999) != 0, "The clock did not move.")
                host.endOverdueDecisions()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ran.isEmpty && host.primaryWindow.work.gestureOverdue == 0, "The wait ended before its limit.")
                try check(zl_skip(1) != 0, "The clock did not move.")
                host.endOverdueDecisions()
                try MainLoop.wait { host.pending.posted == 0 }
                // The list waits only once for an app that doesn't answer.
                box.select(row: 800, gesture: .plain)
                try check(!box.isUndecided && !host.waits(in: box), "The list waited again.")
                host.apply([0] + AlertTests.attr("gesture-answer", "2 800", at: list))
                box.select(row: 700, gesture: .plain)
                try check(box.isUndecided, "The list did not wait for an app that answers again.")
                host.apply([0] + AlertTests.attr("gesture-answer", "3 700", at: list))
            }
            host.post {}
            try MainLoop.wait { host.pending.posted == 0 }
            try check(ran == [1, 2] && !box.isUndecided, "The keys behind the gesture ran as \(ran).")
            try check(host.primaryWindow.work.gestureOverdue == (end == .limit ? 1 : 0), "The wait was counted wrongly.")
            if end != .listLeaves { try expect(end == .limit ? ["only 900", "only 800", "only 700"] : ["only 900"]) }
        }
    }

    /// How the wait for the row that an arrow key went to ends, once the app has
    /// decided the key.
    private enum Arrival: CaseIterable {
        case loaded, loadEnded, placesChanged, limit
    }

    private static func rowOfAKeyComes(_ end: Arrival) throws {
        try withList(ordered: false, keys: true, services: .builtIn) { host, box in
            try check(host.primaryWindow.window.makeFirstResponder(box.table), "Could not focus the list.")
            if end == .limit { zl_hold(1) }
            defer { if end == .limit { zl_hold(0) } }
            host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            @MainActor func arrow() throws {
                guard case .delivered = host.press("ArrowDown") else { throw ItfProblem("Could not press the key.") }
            }
            try arrow()
            try arrow()
            host.apply([0] + AlertTests.attr("gesture-answer", "1 \(held)", at: list))
            try MainLoop.wait { host.pending.posted == 0 }
            try expect(["step 1"], "The second key did not wait for the row of the first.")
            let load = [0] + row(firstRow + UInt32(held))
            switch end {
            case .loaded: host.apply(load)
            case .loadEnded: host.requests.finish(try require(host.requests[900], "The load is gone.").request)
            case .placesChanged: host.apply([0] + newPlaces())
            case .limit:
                try check(zl_skip(5_000) != 0, "The clock did not move.")
                host.endOverdueDecisions()
            }
            host.post {}
            try MainLoop.wait { host.pending.posted == 0 }
            try expect(["step 1", "step 1"])
            try check(host.primaryWindow.work.gestureOverdue == (end == .limit ? 1 : 0), "The wait was counted wrongly.")
            if end == .limit {
                @MainActor func answered(_ number: Int, _ row: Int) throws {
                    host.apply([0] + AlertTests.attr("gesture-answer", "\(number) \(row)", at: list))
                    try MainLoop.wait { host.pending.posted == 0 }
                }
                try answered(2, held)
                try arrow()
                try answered(3, held)
                try check(!host.waits(in: box), "The list waited again for a row that does not come.")
                // The app does answer, so Delete still stands behind a click.
                box.select(row: 900, gesture: .plain)
                var deleted = false
                try check(host.keepKey(named: "keydown", in: host.primaryWindow) { deleted = true } && !deleted, "Delete overtook the click.")
                try answered(4, 900)
                try check(deleted && !host.waits(in: box), "Delete did not follow the click.")
                host.apply(load)
                try arrow()
                try answered(5, held + 1)
                try check(host.waits(in: box), "The list did not wait after the row had come.")
            }
        }
    }

    /// The page answers another question now, so each place can mean another row.
    private static func newPlaces() -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [90, list, firstRow] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, "ui-list-question")
        bytes.append(0)
        return bytes
    }

    private static func withList(ordered: Bool = true, selection: String = "many", columns: Bool = false, listens: Bool = true, keys: Bool = false, menu: Bool = false, windowed: Bool = true, rows: Int = total, services: ServiceRegistry = .files, _ run: (Host, ListBox) throws -> Void) throws {
        try AlertTests.withHost(services: services, deferredWindow: !keys, nativeKeys: keys) { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-list", list, in: 0)
            for (name, value) in [("label", "Rows"), ("selection", selection), ("height", "fixed:200")]
                + (windowed ? [("window-start", "0"), ("view-rows", String(rows))] : []) + (ordered ? [("view-order", "1")] : []) {
                batch += AlertTests.attr(name, value, at: list)
            }
            if listens { batch += listen("gesture", at: list) }
            if columns {
                batch += AlertTests.attr("columns", "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\n"
                                         + "city\t110\t40\t180\tleading\tresizable\tunsortable\tCity", at: list)
            }
            if menu {
                batch += AlertTests.elem("ui-menu", 50, in: list) + listen("menu", at: 50) + AlertTests.elem("ui-menu-item", 51, in: 50) + AlertTests.attr("asked", "0", at: 50)
            }
            for index in 0..<UInt32(held) { batch += columns ? cells(firstRow + index) : row(firstRow + index) }
            // A press on a titled window that isn't key only activates it, and this
            // one stays hidden.
            host.primaryWindow.window.styleMask = [.borderless]
            host.apply(batch)
            let box = try require(host.node(list).view as? ListBox, "Missing list.")
            box.window?.layoutIfNeeded()
            try MainLoop.wait { host.pending.posted == 0 }
            AlertTests.events.removeAll()
            try run(host, box)
        }
    }

    private static func cells(_ id: UInt32) -> [UInt8] {
        [1_000, 3_000].reduce(AlertTests.elem("ui-row", id, in: list) + AlertTests.attr("selected", "false", at: id)
            + AlertTests.attr("row-number", String(id), at: id)) { bytes, place in
            bytes + AlertTests.elem("ui-text", id + place, in: id) + AlertTests.text("Row \(id)", id + place + 1_000, in: id + place)
        }
    }

    static func row(_ id: UInt32, before next: UInt32 = 0, in list: UInt32 = list) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, list, next] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, "ui-row")
        bytes.append(0)
        return bytes + AlertTests.attr("kind", "item", at: id) + AlertTests.attr("selected", "false", at: id)
            + AlertTests.attr("row-number", String(id), at: id)
            + AlertTests.text("Row \(id)", id + 1_000, in: id)
    }

    static func listen(_ event: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, event)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    /// When the app says that no row is selected, and what the person does before that.
    private enum MenuAround: CaseIterable {
        case atOnce, later, afterAKey, underASheet, never
    }

    /// Takes the place of what is around the list.
    private final class Around: NSResponder {
        var opened = 0
        override func showContextMenuForSelection(_ sender: Any?) { opened += 1 }
    }

    private static func menuAround(_ way: MenuAround) throws {
        try withList(ordered: false, menu: true) { host, box in
            let around = Around()
            around.nextResponder = box.table.nextResponder
            box.table.nextResponder = around
            let answer = [0] + AlertTests.attr("gesture-answer", "1", at: list)
            host.menuMirror.shows = { _, _, _ in }
            if way == .atOnce { AlertTests.answer = { _ in answer } }
            if way != .atOnce { host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false) }
            box.table.showContextMenuForSelection(nil)
            try check(around.opened == (way == .atOnce ? 1 : 0), "\(way): \(around.opened) menus opened with the key.")
            switch way {
            case .atOnce, .later: break
            case .afterAKey: host.personActs(in: host.primaryWindow)
            case .underASheet: host.primaryWindow.focusSheetCount += 1
            case .never: host.requests.finish(try require(host.requests[900], "The task is gone.").request)
            }
            if way != .atOnce && way != .never { host.apply(answer) }
            host.post {}
            try MainLoop.wait { host.pending.posted == 0 }
            var fired = false
            RunLoop.main.add(Timer(timeInterval: 0.01, repeats: false) { _ in MainActor.assumeIsolated { fired = true } }, forMode: .common)
            try MainLoop.wait { fired && host.pending.posted == 0 }
            try check(around.opened == (way == .atOnce || way == .later ? 1 : 0), "\(way): \(around.opened) menus opened.")
            try check((box.table as? ListTable)?.waitsForMenu == false && host.primaryWindow.work.inputIgnored == (way == .never ? 1 : 0),
                      "\(way): the key was counted as ignored \(host.primaryWindow.work.inputIgnored) times.")
        }
    }

    private static func clickPoint(_ box: ListBox, row: Int) -> NSPoint {
        box.table.convert(NSPoint(x: box.table.rect(ofColumn: 0).midX, y: box.table.rect(ofRow: row).midY), to: nil)
    }

    /// The rows that menus opened for, where a click on row 3 waits for the app first and `hit`
    /// comes behind it. The app says at each request which rows its menu is for.
    private static func menusOpened(after hit: @MainActor (ListBox, NSTextField) throws -> Void,
                                    meanwhile change: @MainActor (Host, ListBox) -> Void = { _, _ in }) throws -> [Int] {
        var opened: [Int] = []
        try withList(ordered: false, columns: true, menu: true) { host, box in
            let label = try require(host.node(firstRow + 2 + 1_000).view as? NSTextField, "The row has no label.")
            let mirror = host.menuMirror
            var rows: [Int] = [], problem: String?
            AlertTests.answer = { event in
                guard event.node == 50 else { return [] }
                rows.append(Int(String(decoding: event.payload, as: UTF8.self)) ?? -1)
                return [0] + AlertTests.attr("asked", "\(rows.count)", at: 50)
            }
            mirror.shows = { menu, _, _ in
                mirror.menuNeedsUpdate(menu)
                mirror.menuWillOpen(menu)
                if menu.items.count != 1 { problem = "The open menu has \(menu.items.count) items." }
                opened.append(rows.last ?? -1)
                // The page goes on while the menu is open.
                var ran = false
                host.post { ran = true }
                do { try MainLoop.wait { ran } } catch { problem = "The open menu stopped the page." }
                mirror.menuDidClose(menu)
            }
            // A menu for another row was open before.
            let first = try require(box.table.menu(for: try secondaryClick(box, row: 1)), "The first menu didn't open.")
            mirror.shows?(first, try secondaryClick(box, row: 1), box.table)
            try check(opened == [101], "The first menu was for \(opened).")
            opened.removeAll()
            try check(problem == nil, problem ?? "")
            host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            box.select(row: 3, gesture: .plain)
            try hit(box, label)
            try MainLoop.wait { host.pending.posted == 0 }
            try check(opened.isEmpty, "A menu overtook the click before it.")
            mirror.menuNeedsUpdate(first)
            try check(first.items.isEmpty, "The menu that waits has the rows of the last one.")
            change(host, box)
            host.apply([0] + AlertTests.attr("gesture-answer", "1", at: list))
            let asked = rows.count
            try MainLoop.wait { host.pending.posted == 0 }
            var fired = false
            RunLoop.main.add(Timer(timeInterval: 0.01, repeats: false) { _ in MainActor.assumeIsolated { fired = true } }, forMode: .common)
            try MainLoop.wait { fired && host.pending.posted == 0 }
            try check(rows.count <= 2, "The app was asked \(rows.count) times, \(asked) with the answer.")
            try check(problem == nil, problem ?? "")
        }
        return opened
    }

    private static func secondaryClick(_ box: ListBox, row: Int) throws -> NSEvent {
        try require((box.table as? any RowTable)?.menuClick(onRow: row), "Could not make a mouse event.")
    }

    @MainActor
    private final class Changes {
        var count = 0
    }

    /// A person's hand on the mouse, while AppKit follows it. A step begins when the run
    /// loop is about to sleep in the mode in which AppKit does so, and AppKit has taken
    /// the events of the steps before it. The loop can also sleep between a post and its
    /// event. `PressLimit` ends a script that waits for good.
    @MainActor
    final class Hand {
        private let window: NSWindow?, clicks: Int
        private var steps: [(ready: () -> Bool, act: () -> Void)] = []
        private var next = 0, place = NSPoint.zero
        /// The number of the last event sent, until AppKit has taken it. No two hands
        /// send the same number, because AppKit keeps the last event of another press.
        private var awaited: Int?
        private static var events = 1

        init(in window: NSWindow?, clicks: Int = 1) { (self.window, self.clicks) = (window, clicks) }

        func then(when ready: @escaping () -> Bool = { true }, _ act: @escaping () -> Void) { steps.append((ready, act)) }

        /// A release keeps the place of the last drag, because the row can be gone.
        func send(_ type: NSEvent.EventType, at point: NSPoint? = nil) {
            Self.events += 1
            guard let event = event(type, at: point, number: Self.events) else { return }
            awaited = Self.events
            NSApp.postEvent(event, atStart: false)
        }

        private func event(_ type: NSEvent.EventType, at point: NSPoint?, number: Int = 1) -> NSEvent? {
            place = point ?? place
            return NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: number, clickCount: clicks,
                                      pressure: type == .leftMouseUp ? 0 : 1)
        }

        /// Press in the table, or on this view in it, and do the steps until the mouse is up.
        func press(_ table: NSTableView, on view: NSView? = nil, at point: NSPoint) throws {
            let press = try require(event(.leftMouseDown, at: point), "Could not make the press.")
            try check(table.window?.makeFirstResponder(table) == true, "Could not focus the list.")
            while NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast, inMode: .eventTracking, dequeue: true) != nil {}
            let sleeps = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
                MainActor.assumeIsolated {
                    // The table handles an event before it waits for the next one.
                    if let event = NSApp.currentEvent, event.type == .leftMouseDragged || event.type == .leftMouseUp, event.eventNumber == self.awaited {
                        self.awaited = nil
                    }
                    guard self.awaited == nil, self.next < self.steps.count, self.steps[self.next].ready() else { return }
                    self.next += 1
                    self.steps[self.next - 1].act()
                    // The next step can begin without an event.
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), sleeps, CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
            defer { CFRunLoopObserverInvalidate(sleeps) }
            (view ?? table).mouseDown(with: press)
            // AppKit lets go at the next move of a table that has left its window.
            try check(next == steps.count || table.window == nil, "The list stopped following the mouse after \(next) of \(steps.count) steps.")
        }
    }

    /// Whether AppKit follows the mouse, and did when the turn ran.
    @MainActor
    private final class Follows {
        var tracking = false, changed = false
    }

    /// Press a row, let `change` run as a turn while AppKit follows the mouse, and
    /// release at another row or at the same one. The turn can find the pointer at
    /// that row, on its way there or still at the press, or its first move can wait
    /// for the turn. The list sends the same.
    private static func drag(ordered: Bool = true, selection: String = "many", columns: Bool = false, from first: Int, to last: Int, sends wanted: [String],
                             _ change: @escaping @MainActor (Host) -> Void = { _ in }) throws {
        let turns = first == last ? [(first, false)] : [(last, true), (first, false), ((first + last) / 2, false), (last, false)]
        for (reached, moveWaits) in turns {
            try drag(ordered: ordered, selection: selection, columns: columns, from: first, to: last, reached: reached, moveWaits: moveWaits, sends: wanted, change)
        }
    }

    private static func drag(ordered: Bool, selection: String, columns: Bool, from first: Int, to last: Int, reached: Int, moveWaits: Bool, sends wanted: [String],
                             _ change: @escaping @MainActor (Host) -> Void) throws {
        try withList(ordered: ordered, selection: selection, columns: columns, rows: few) { host, box in
            let top = box.contentView.bounds.minY
            let follows = Follows(), hand = Hand(in: box.window)
            let turn: @MainActor @Sendable () -> Void = {
                follows.changed = follows.tracking
                change(host)
            }
            // The rows are measured as they are drawn, so ask for each place late.
            if reached != first {
                hand.then {
                    hand.send(.leftMouseDragged, at: clickPoint(box, row: reached))
                    if moveWaits { turn() }
                }
            }
            if !moveWaits { hand.then { MainActorHop.post(turn) } }
            if first != last { hand.then(when: { follows.changed }) { hand.send(.leftMouseDragged, at: clickPoint(box, row: last)) } }
            hand.then(when: { follows.changed }) { hand.send(.leftMouseUp) }
            follows.tracking = true
            try hand.press(box.table, at: clickPoint(box, row: first))
            follows.tracking = false
            try check(box.contentView.bounds.minY == top, "The list scrolled during the drag.")
            try check(follows.changed, "The turn did not arrive while AppKit followed the mouse.")
            // The end of a drag stands behind its start, which nobody answers here.
            host.post {}
            try MainLoop.wait { host.pending.posted == 0 }
            try expect(wanted, "The turn found the pointer at row \(reached)\(moveWaits ? ", before the list knew" : "").")
        }
    }

    /// Press a row, go to each row of `path` in turn and release at the last. The
    /// turn comes while the first move waits, or after it. From then on the list
    /// highlights at each step the rows that it would send.
    private static func dragOn(from pressed: Int = 1, over path: [Int], shows wanted: (Int) -> [Int], atTheTurn: [Int]? = nil, sends: [String], _ change: @escaping @MainActor (Host) -> Void) throws {
        for moveWaits in [true, false] {
            try withList(rows: few) { host, box in
                let hand = Hand(in: box.window)
                var shown: [[Int]] = []
                for (stop, row) in path.enumerated() {
                    hand.then {
                        hand.send(.leftMouseDragged, at: clickPoint(box, row: row))
                        if stop == 0, moveWaits { change(host) }
                    }
                    if stop == 0, !moveWaits { hand.then { change(host) } }
                    hand.then { shown.append((0..<box.table.numberOfRows).filter { box.table.rowView(atRow: $0, makeIfNecessary: false)?.isSelected == true }) }
                }
                hand.then { hand.send(.leftMouseUp) }
                try hand.press(box.table, at: clickPoint(box, row: pressed))
                let when = moveWaits ? "The first move waited for the turn." : "The turn came after the first move."
                var expected = path.map(wanted)
                if !moveWaits, let atTheTurn { expected[0] = atTheTurn }
                try check(shown == expected, "The list highlighted \(shown) in place of \(expected). \(when)")
                try expect(sends, when)
            }
        }
    }

    /// Press a row, and let go only after `change` has come. The mouse can go to
    /// another place meanwhile. It stays there until `rests` says so, or is let go
    /// `atOnce`, before AppKit has seen the move. Escape can come first.
    static func hold(_ host: Host, _ table: NSTableView, row: Int, clicks: Int = 1, drags to: (@MainActor () -> NSPoint)? = nil, atOnce: Bool = false, escapes: Bool = false,
                     rests: @escaping @MainActor () -> Bool = { true }, _ change: @escaping @MainActor () -> Void) throws {
        host.primaryWindow.window.styleMask = [.borderless]
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        let hand = Hand(in: table.window, clicks: clicks)
        let letGo: () -> Void = {
            if escapes, let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: table.window?.windowNumber ?? 0,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(escape, atStart: false) }
            hand.send(.leftMouseUp)
        }
        hand.then { change() }
        if let to {
            hand.then {
                hand.send(.leftMouseDragged, at: to())
                if atOnce { letGo() }
            }
        }
        if to == nil || !atOnce { hand.then(when: rests) { letGo() } }
        AlertTests.events.removeAll()
        try hand.press(table, at: table.convert(NSPoint(x: table.rect(ofRow: row).minX + 60, y: table.rect(ofRow: row).midY), to: nil))
        host.post {}
        try MainLoop.wait { host.pending.posted == 0 }
    }

    private static func click(_ box: ListBox, row: Int, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1, dragTo last: Int? = nil) throws {
        try click(box, at: clickPoint(box, row: row), modifiers, clicks: clicks, dragTo: last.map { clickPoint(box, row: $0) })
    }

    private static func click(_ box: ListBox, at point: NSPoint, _ modifiers: NSEvent.ModifierFlags, clicks: Int = 1, dragTo last: NSPoint? = nil) throws {
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: box.window?.windowNumber ?? 0,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 0), "Could not make a mouse event.")
        }
        // AppKit follows some presses until the release, and the list answers the
        // others at once. Another test's release would end this one, so put these first.
        NSApp.postEvent(try event(.leftMouseUp, last ?? point), atStart: true)
        if let last { NSApp.postEvent(try event(.leftMouseDragged, last), atStart: true) }
        box.table.mouseDown(with: try event(.leftMouseDown, point))
        while NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast,
                              inMode: .eventTracking, dequeue: true) != nil {}
    }

    /// The gestures sent, which are numbered from the first of the list on. What a
    /// test wants can start with the number and the order.
    private static func expect(_ wanted: [String], _ when: String = "") throws {
        let words = AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self).split(separator: " ", maxSplits: 2).map(String.init) }
        let isWhole = wanted.first?.first?.isNumber == true
        try check(words.map { isWhole ? $0.joined(separator: " ") : $0.last ?? "" } == wanted, "The list sent \(words) in place of \(wanted). \(when)")
        let numbers = words.compactMap { $0.first.flatMap { Int($0) } }
        try check(zip(numbers, numbers.dropFirst()).allSatisfy { $1 == $0 + 1 }, "The gestures are numbered \(numbers).")
    }
}
