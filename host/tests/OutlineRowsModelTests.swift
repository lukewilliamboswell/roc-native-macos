import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum OutlineRowsModelTests {
    static let model = "outline_rows"
    static let cases: [Case] = [
        Case("OutlineRowsModelTests.expandThenCollapseParentTest") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed")
                run.finish()
                let parent = run.row(1)
                try run.request(1, expand: true)
                try run.checkTree([1], open: [])
                run.disclose(1, as: "expanded")
                run.insert(2, depth: 1, selected: true)
                run.finish()
                try run.checkTree([1, 2], open: [1], highlight: [2])
                try check(run.row(1) === parent, "Expansion replaced the parent item.")
                try run.request(1, expand: false)
                run.remove(2)
                run.disclose(1, as: "collapsed")
                run.finish()
                try run.checkTree([1], open: [])
                try check(run.events == ["1:expand", "1:collapse"], "An engine update echoed a disclosure or selection.")
            }
        },
        Case("OutlineRowsModelTests.removeExpandedSubtreeTest") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "expanded")
                run.insert(2, depth: 1, disclosure: "expanded", selected: true)
                run.insert(3, depth: 2)
                run.finish()
                try run.checkTree([1, 2, 3], open: [1, 2], highlight: [2])
                for key in 1...3 { run.remove(key) }
                run.finish()
                try run.checkTree([], open: [])
                try check(run.events.isEmpty, "Removing selected descendants emitted a user event.")
            }
        },
        Case("OutlineRowsModelTests.appRefusesExpandTest") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed")
                run.finish()
                try run.clickDisclosure(1)
                run.finish()
                try run.checkTree([1], open: [])
                try check(run.events == ["1:expand"], "A disclosure-triangle click did not send one request.")
            }
        },
        Case("OutlineRowsModelTests.quickClicksOnTheTriangleAreBothHeard") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed")
                run.finish()
                AlertTests.answer = { event in
                    let word = String(decoding: event.payload, as: UTF8.self) == "expand" ? "expanded" : "collapsed"
                    return [0] + AlertTests.attr("disclosure", word, at: event.node)
                }
                try run.clickDisclosure(1, settling: false)
                try run.clickDisclosure(1, settling: false)
                try MainLoop.wait { run.host.pending.posted == 0 }
                try check(run.events == ["1:expand", "1:collapse"], "The app saw \(run.events).")
            }
        },
        Case("OutlineRowsModelTests.clickMeansThePressedRow") {
            let changes: [(String, (Run) -> Void, Bool)] = [
                ("a row came above", { $0.insert(9, at: 0, depth: 0) }, true),
                ("the row above went", { $0.remove(1) }, true),
                ("the row moved", { $0.move(2, to: 0, depth: 0) }, true),
                ("the row went", { $0.remove(2) }, false),
            ]
            for (what, change, stays) in changes {
                for clicks in [1, 2] {
                    try withRun { run in
                        for key in 1...4 { run.insert(key, depth: 0) }
                        for key in 1...4 { run.batch += Run.listen("activate", at: UInt32(key) * 10 + 100, handler: 3) }
                        run.finish()
                        try ListGestureTests.hold(run.host, run.box.table, row: 1, clicks: clicks) {
                            change(run)
                            run.finish()
                        }
                        let heard = AlertTests.events.map { [Int($0.node), Int($0.handler)] }
                        let wanted = !stays ? [] : clicks == 1 ? [[120, 2]] : [[120, 2], [120, 3]]
                        try check(heard == wanted, "After \(clicks) clicks while \(what), the app heard \(heard) and not \(wanted).")
                    }
                }
            }
        },
        Case("OutlineRowsModelTests.clickWhoseTurnChangesTheRows") {
            let changes: [(String, (Run) -> Void, Bool)] = [
                ("moved the row", { $0.move(2, to: 0, depth: 0) }, true),
                ("removed the row", { $0.remove(2) }, false),
            ]
            for (what, change, stays) in changes {
                for clicks in [1, 2] {
                    try withRun { run in
                        for key in 1...4 { run.insert(key, depth: 0) }
                        for key in 1...4 { run.batch += Run.listen("activate", at: UInt32(key) * 10 + 100, handler: 3) }
                        run.finish()
                        AlertTests.answer = { event in
                            guard event.handler == 2 else { return [] }
                            change(run)
                            defer { run.batch = [0] }
                            return run.batch
                        }
                        try ListGestureTests.hold(run.host, run.box.table, row: 1, clicks: clicks) {}
                        let heard = AlertTests.events.map(\.handler), ignored = run.host.primaryWindow.work.inputIgnored
                        try check(heard == (stays && clicks == 2 ? [2, 3] : [2]) && ignored == (stays || clicks == 1 ? 0 : 1),
                                  "After \(clicks) clicks whose turn \(what), the app heard \(heard), and \(ignored) were ignored.")
                    }
                }
            }
        },
        Case("OutlineRowsModelTests.clickOnARowThatWasSelected") {
            // The app selects another row, or none, while the mouse is down.
            for (selects, moves) in [(true, false), (true, true), (false, false), (false, true)] {
                try withRun { run in
                    for key in 1...4 { run.insert(key, depth: 0, selected: key == 2) }
                    run.finish()
                    try ListGestureTests.hold(run.host, run.box.table, row: 1) {
                        run.batch += AlertTests.attr("selected", "false", at: 120)
                        if selects { run.batch += AlertTests.attr("selected", "true", at: 140) }
                        if moves { run.move(2, to: 0, depth: 0) }
                        run.finish()
                    }
                    let heard = AlertTests.events.map { [Int($0.node), Int($0.handler)] }
                    try check(heard == [[120, 2]], "Another row selected \(selects), rows moved \(moves): the app heard \(heard).")
                }
            }
        },
        Case("OutlineRowsModelTests.leftRightKeysTest") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed", selected: true)
                run.finish()
                try run.arrow(expand: true)
                try run.checkTree([1], open: [], highlight: [1])
                run.disclose(1, as: "expanded")
                run.finish()
                try run.checkTree([1], open: [1], highlight: [1])
                try run.arrow(expand: false)
                try run.checkTree([1], open: [1], highlight: [1])
                run.disclose(1, as: "collapsed")
                run.finish()
                try run.checkTree([1], open: [], highlight: [1])
                try check(run.events == ["1:expand", "1:collapse"], "Arrow keys sent the wrong disclosure requests.")
                run.disclose(1, as: "expanded")
                run.finish()
                run.disclose(1, as: "leaf")
                run.finish()
                try run.checkTree([1], open: [], highlight: [1])
                try check(!run.box.outlineView(run.box.table, isItemExpandable: run.row(1)), "Leaf retained a disclosure triangle.")
            }
        },
        Case("OutlineRowsModelTests.rowsArriveBeforeDisclosureTest") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed")
                run.finish()
                run.insert(2, depth: 1)
                run.disclose(1, as: "expanded")
                run.finish()
                try run.checkTree([1, 2], open: [1])
                run.remove(2)
                run.disclose(1, as: "collapsed")
                run.finish()
                run.disclose(1, as: "expanded")
                run.insert(2, depth: 1)
                run.finish()
                try run.checkTree([1, 2], open: [1])
                try check(run.events.isEmpty, "The app's batch order generated user disclosure events.")
            }
        },
        Case("OutlineRowsModelTests.depthJump", fatalMessage: "ui-outline 10: row 1 has invalid depth \"2\"") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "expanded")
                run.insert(2, depth: 2)
                run.finish()
            }
        },
        Case("OutlineRowsModelTests.invalidRootDepth", fatalMessage: "ui-outline 10: row 0 has invalid depth \"1\"") {
            try withRun { run in
                run.insert(1, depth: 1)
                run.finish()
            }
        },
        Case("OutlineRowsModelTests.invalidDepthWord", fatalMessage: "ui-outline 10: row 0 has invalid depth \"-1\"") {
            try withRun { run in
                run.insert(1, depth: -1)
                run.finish()
            }
        },
        Case("OutlineRowsModelTests.collapsedOwnsNoChildren",
             fatalMessage: "ui-outline 10: row 1 has a parent whose disclosure is not expanded") {
            try withRun { run in
                run.insert(1, depth: 0, disclosure: "collapsed")
                run.insert(2, depth: 1)
                run.finish()
            }
        },
        Case("OutlineRowsModelTests.mountsStaticOutlineTemplateRows") {
            try AlertTests.withHost { host in
                host.apply(staticRowTemplate(container: "ui-outline", row: "ui-outline-row",
                                             attrs: [("depth", "0"), ("disclosure", "leaf")]))
                let owner = host.node(10)
                let box = try require(owner.view as? OutlineBox, "Missing cloned native outline.")
                let staticRow = try require(owner.children.first, "Missing cloned outline row.")
                try check(box.rowCount == 1 && box.rowModel.node(at: 0) === staticRow,
                          "The cloned outline did not present its static row on first mount.")
                try check((box.table.item(atRow: 0) as? Node) === staticRow,
                          "The native item was not the cloned row.")
            }
        },
        Case("OutlineRowsModelTests.mountsStaticTileTemplateAndRespectsListScope") {
            try AlertTests.withHost { host in
                var batch = staticRowTemplate(container: "ui-tiles", row: "ui-tile", attrs: [])
                batch += AlertTests.attr("tile-size", "100 64", at: 10)
                host.apply(batch)
                let grid = try require(host.node(10).view as? TilesBox, "Missing cloned tile grid.")
                try check(grid.rowCount == 1 && grid.rowModel.node(at: 0) === host.node(10).children.first,
                          "The cloned grid lost its static tile.")
                try check(host.firstList() === grid, "A lone tile grid must support short scroll steps.")
                try check(host.primaryWindow.setFocus(grid.collection), "The tile grid did not take the focus.")
                guard case .next = host.perform(.init(k: 1, verb: "deselect", fields: [])) else {
                    throw ItfProblem("The tile grid with the focus did not receive deselect.")
                }
                var ordinary = [UInt8(0)] + AlertTests.elem("ui-list", 20, in: 0)
                ordinary += Run.listen("deselect", at: 20, handler: 42)
                host.apply(ordinary)
                try check(host.firstList() === host.node(20).view, "An earlier tile grid hid a list from scroll.")
                let list = try require(host.node(20).view as? ListBox, "Missing native list.")
                try check(host.primaryWindow.setFocus(list.table), "The list did not take the focus.")
                guard case .next = host.perform(.init(k: 2, verb: "deselect", fields: [])) else {
                    throw ItfProblem("A tile grid hid the list with the focus from deselect.")
                }
                try check(AlertTests.events.map(\.handler) == [42], "Deselect used the wrong collection.")
            }
        },
        Case("OutlineRowsModelTests.mountsStaticListTemplateRowsAndAppliesPatches") {
            try AlertTests.withHost { host in
                host.apply(staticRowTemplate(container: "ui-list", row: "ui-row", attrs: []))
                let owner = host.node(10)
                let box = try require(owner.view as? ListBox, "Missing cloned native list.")
                let staticRow = try require(owner.children.first, "Missing cloned list row.")
                try check(box.rowCount == 1 && box.rowModel.node(at: 0) === staticRow,
                          "The cloned list did not present its static row on first mount.")

                let window = host.primaryWindow
                let reloads = window.work.listReload
                host.apply([0] + AlertTests.elem("ui-row", 20, in: 10) + AlertTests.elem("ui-text", 21, in: 20))
                try check(box.rowCount == 2 && box.rowModel.node(at: 1) === host.node(20),
                          "A later insertion was not applied after the static row.")
                host.apply([0] + AlertTests.remove(20))
                try check(box.rowCount == 1 && box.rowModel.node(at: 0) === staticRow,
                          "A later removal disturbed the static row.")
                try check(window.work.listReload == reloads, "Later list edits reloaded the table instead of applying patches.")
            }
        },
        Case("OutlineRowsModelTests.columnsAccessibilityAndDriver") {
            try AlertTests.withHost { host in
                let run = try Run(host, columns: true)
                run.insert(1, depth: 0, disclosure: "collapsed", secondCell: true)
                run.finish()
                let table = run.box.table
                let owner = host.node(10)
                try check(table.outlineTableColumn === table.tableColumns.first &&
                          table.tableColumns.map { $0.headerCell.title } == ["Name", "Kind"],
                          "The first declared column must hold the native hierarchy.")
                try check(table.accessibilityLabel() == "Files" && table.accessibilityRole() == .outline,
                          "The native outline lost its label or accessibility role.")
                try check(host.locate([LocPart(kind: "outline", text: "Files")]).nodes.first === owner,
                          "The outline could not be located by its label.")
                try check(host.locate([LocPart(kind: "outline#", text: "1")]).nodes.first === owner,
                          "The outline could not be located by its ordinal.")
                try check(host.locate([LocPart(kind: "outline-row#", text: "1")]).nodes.first === run.row(1),
                          "The outline row could not be located by its ordinal.")
                let step = SpecSteps.Line(k: 1, verb: "expand", fields: ["1", "outline-row", "Row 1"])
                guard case .next = host.perform(step) else { throw ItfProblem("The spec driver could not request expansion.") }
                try check(run.events == ["1:expand"] && !run.box.isExpanded(run.row(1)),
                          "The spec driver committed disclosure before the page answered.")
                var dump: [String] = []
                host.primaryWindow.tree(owner, 0, &dump)
                try check(dump.contains { $0.contains("outline-row :depth 0 :disclosure collapsed") },
                          "The dump omitted the first outline row's depth and disclosure.")
                host.apply([0] + AlertTests.attr("label", " \t ", at: 10))
                try check(table.accessibilityLabel()?.isEmpty != false, "A blank label remained exposed to accessibility.")
            }
        },
        Case("OutlineRowsModelTests.mixedCollectionsSpecSteps") {
            try withRun(columns: true) { run in
                run.insert(1, depth: 0, selected: true, secondCell: true)
                run.finish()
                let host = run.host
                let outline = host.node(10)
                try check(host.locate([LocPart(kind: "outline", text: "")]).nodes.first === outline,
                          "A bare outline locator did not match the labelled outline.")

                let schema = "many\nname\t100\t40\t180\tleading\tresizable\tsortable\tName\n"
                    + "kind\t100\t40\t180\tleading\tresizable\tunsortable\tKind"
                var batch = [UInt8(0)] + AlertTests.elem("ui-list", 20, in: 0)
                batch += AlertTests.attr("columns", schema, at: 20)
                batch += AlertTests.attr("column-order", "reorderable", at: 20)
                batch += AlertTests.attr("selection", "many", at: 20)
                batch += AlertTests.attr("view-order", "1", at: 20)
                batch += Run.listen("gesture", at: 20, handler: 60)
                batch += Run.listen("sort", at: 20, handler: 61)
                host.apply(batch)
                let list = try require(host.node(20).view as? ListBox, "Missing native list.")

                try check(host.primaryWindow.setFocus(run.box.table), "The outline did not take the focus.")
                guard case .failed("Edit > Select All is dimmed, because the focus is not in a list with multiple selection", _) = host.perform(.init(k: 1, verb: "select-all", fields: [])) else {
                    throw ItfProblem("Select All reached a list that did not have the focus.")
                }
                try check(host.primaryWindow.setFocus(list.table), "The list did not take the focus.")
                for (verb, fields) in [("select-all", []), ("move-column", ["name", "1"]), ("press-column", ["name"])] {
                    guard case .next = host.perform(.init(k: 1, verb: verb, fields: fields)) else {
                        throw ItfProblem("The outline prevented the list's \(verb) step.")
                    }
                }
                let sort = try NativeFieldsTests.specObservation(host, "list-sort", [])
                try check(list.displayedColumnKeys == ["kind", "name"] && sort == ["@1 obs", "|none"],
                          "The list's column actions did not retain their ordinary list scope.")
                try check(AlertTests.events.map(\.handler) == [60, 61] &&
                          String(decoding: AlertTests.events[1].payload, as: UTF8.self) == "ascending name",
                          "The list's gesture or sort handler did not receive the request.")

                guard case .next = host.perform(.init(k: 2, verb: "deselect", fields: [])) else {
                    throw ItfProblem("The outline prevented the ordinary list's deselect step.")
                }
                try check(AlertTests.events.map(\.handler) == [60, 61, 60], "Deselect did not reach the ordinary list alone.")

                // A list with the same columns, and a sidebar's without any.
                host.apply([0] + AlertTests.elem("ui-list", 21, in: 0) + AlertTests.elem("ui-list", 22, in: 0)
                    + AlertTests.attr("columns", schema, at: 22) + AlertTests.attr("label", "People", at: 22))
                for (verb, fields) in [("press-column", ["name"]), ("move-column", ["name", "1"]), ("list-sort", [])] {
                    let step = verb == "list-sort" ? "expect-sort" : verb
                    let need = "(\(step)) needs one list with columns, and the window has (list 1) and (list \"People\")"
                    guard case .failed(need, _) = host.perform(.init(k: 3, verb: verb, fields: fields)) else {
                        throw ItfProblem("\(verb) did not name the two lists with columns.")
                    }
                }
                host.apply([0] + AlertTests.remove(22))
                guard case .next = host.perform(.init(k: 4, verb: "press-column", fields: ["name"])) else {
                    throw ItfProblem("A list without columns hid the list with columns.")
                }
                host.apply([0] + AlertTests.remove(20) + AlertTests.remove(21))
                _ = host.primaryWindow.setFocus(nil)
                guard case .failed = host.perform(.init(k: 5, verb: "deselect", fields: [])) else {
                    throw ItfProblem("Deselect reached an outline without the focus.")
                }
                try check(host.primaryWindow.setFocus(run.box.table), "The outline did not take the focus.")
                guard case .next = host.perform(.init(k: 6, verb: "deselect", fields: [])) else {
                    throw ItfProblem("The spec could not deselect an outline row.")
                }
                try check(AlertTests.events.last?.handler == 10 && run.box.isSelected(run.row(1)),
                          "Deselect did not request a change while preserving app-owned selection.")
                try check(AlertTests.events.map(\.handler) == [60, 61, 60, 61, 10], "A failed step dispatched an event.")
            }
        },
        // The list is found in the active window or its sheet, and gets the focus there.
        Case("OutlineRowsModelTests.selectFocusesTheListOfASheetOrAWindow") {
            let list = AlertTests.attr("selection", "many", at: 40) + AlertTests.elem("ui-row", 41, in: 40)
                + AlertTests.elem("ui-text", 42, in: 41) + AlertTests.text("First", 43, in: 42)
                + Run.listen("gesture", at: 40, handler: 70)
            let places: [(String, [UInt8])] = [
                ("sheet", [0] + AlertTests.elem("ui-sheet", 30, in: 0) + AlertTests.elem("ui-list", 40, in: 30) + list),
                ("window", [0, 25, 1] + AlertTests.elem("ui-windows", 30, in: 0) + AlertTests.elem("ui-window", 31, in: 30)
                    + Run.listen("close-request", at: 31, handler: 90) + AlertTests.elem("ui-list", 40, in: 31) + list),
            ]
            for (name, batch) in places {
                try AlertTests.withHost(nativeKeys: true) { host in
                    host.apply(batch)
                    for (k, verb, fields) in [(1, "select", ["1", "list-row#", "1"]), (2, "select-all", [])] {
                        let done = host.perform(.init(k: k, verb: verb, fields: fields))
                        guard case .next = done else { throw ItfProblem("\(verb) did not reach the list in the \(name): \(done).") }
                    }
                    let table = try require(host.node(40).view as? ListBox, "Missing list.").table
                    try check(table.window?.firstResponder === table, "The list in the \(name) did not get the focus.")
                }
            }
        },
        Case("OutlineRowsModelTests.shortScrollPrefersFirstOrdinaryList") {
            try withRun { run in
                run.insert(1, depth: 0)
                run.finish()
                let host = run.host
                host.apply([0] + AlertTests.elem("ui-list", 20, in: 0)
                           + AlertTests.elem("ui-text", 21, in: 20) + AlertTests.elem("ui-text", 22, in: 20)
                           + AlertTests.elem("ui-list", 30, in: 0))
                let list = try require(host.node(20).view as? ListBox, "Missing ordinary list.")
                guard case .next = host.perform(.init(k: 1, verb: "scroll", fields: ["1"])) else {
                    throw ItfProblem("Short scroll did not reach the first ordinary list, which has a second row.")
                }
                try check(host.firstList() === list, "The script default did not pick the first ordinary list.")
                guard case .next = host.perform(.init(k: 2, verb: "scroll-at", fields: ["1", "outline", "Files", "0"])) else {
                    throw ItfProblem("Located scroll did not reach the outline.")
                }

                host.apply([0] + AlertTests.remove(20) + AlertTests.remove(30) + AlertTests.elem("ui-outline", 40, in: 0))
                guard case .next = host.perform(.init(k: 3, verb: "scroll", fields: ["0"])) else {
                    throw ItfProblem("Short scroll did not fall back to the first outline.")
                }
                try check(host.firstList() === run.box, "The script default did not fall back to the first outline.")
            }
        },
        Case("OutlineRowsModelTests.columnKeys") {
            try withRun(columns: true) { run in
                run.insert(1, depth: 0, disclosure: "collapsed", secondCell: true)
                run.finish()
                let table = run.box.table
                let window = run.host.primaryWindow.window
                try check(window.makeFirstResponder(table), "The outline could not take focus for the column shortcuts.")
                let first = table.tableColumns[0]
                let second = table.tableColumns[1]
                first.width = first.maxWidth - 4
                let lockedWidth = second.width

                try run.sendArrow(right: true, modifiers: [.option])
                try check(table.highlightedTableColumn === first, "Option-Right did not highlight the outline column.")
                try run.sendArrow(right: true, modifiers: [.option, .command])
                try check(first.width == first.maxWidth, "Keyboard resizing did not clamp to the maximum.")
                try run.sendArrow(right: false, modifiers: [.option, .command])
                try check(first.width == first.maxWidth - 8, "Keyboard resizing did not narrow the highlighted column.")
                try run.sendArrow(right: true, modifiers: [.option])
                try run.sendArrow(right: true, modifiers: [.option, .command])
                try check(table.highlightedTableColumn === second && second.width == lockedWidth,
                          "The keyboard resized a locked outline column.")
                try run.sendArrow(right: false, modifiers: [.option, .shift])
                try check(table.tableColumns[0] === first && table.outlineTableColumn === first,
                          "The keyboard reordered fixed outline columns.")
                try check(window.makeFirstResponder(nil) && table.highlightedTableColumn == nil,
                          "The outline retained its column highlight after blur.")
            }
        },
        Case("OutlineRowsModelTests.scrollRefreshesVisibleKeyLinks") {
            try withRun { run in
                for key in 1...50 { run.insert(key, depth: 0, editable: true) }
                run.finish()
                let window = run.host.primaryWindow
                let table = run.box.table
                let first = try require(run.field(1).view, "Missing first editable cell.")
                try check(table.nextKeyView === first, "The outline did not link the first visible cell after the table.")
                try check(run.field(31).view == nil, "A row out of sight already has views.")

                run.box.scroll(toRow: 30)
                table.layoutSubtreeIfNeeded()
                try MainLoop.wait { run.field(31).view != nil && table.nextKeyView === run.field(31).view }
                let later = try require(run.field(31).view, "Missing later editable cell.")
                let order = window.keyViewLoop()
                try check(table.nextKeyView === later && order.contains { $0 === later } &&
                          !order.contains { $0 === first },
                          "Scrolling left the outline's raw key links pointing to the old viewport.")
            }
        },
        Case("OutlineRowsModelTests.opensAtItsFirstRow") {
            try AlertTests.withHost { host in
                let run = try Run(host, columns: true, rows: 50)
                run.finish()
                let clip = run.box.contentView, header = run.box.table.headerView?.frame.height ?? 0
                try check(header > 0 && clip.bounds.minY == -clip.contentInsets.top && clip.contentInsets.top == header,
                          "The rows start at \(clip.bounds.minY) under a header of \(header), and the insets are \(clip.contentInsets).")
            }
        },
        // AppKit can keep the view for a while after it left the window.
        Case("OutlineRowsModelTests.removedOutlineLetsGoOfItsRows") {
            try AlertTests.withHost { host in
                weak var folder: Node?
                weak var file: Node?
                // AppKit's notifications about the rows hold them until their pool drains.
                let box = try autoreleasepool {
                    let run = try Run(host, columns: true)
                    run.insert(1, depth: 0, disclosure: "expanded", selected: true, secondCell: true)
                    run.insert(2, depth: 1, secondCell: true)
                    run.finish()
                    (folder, file) = (run.row(1), run.row(2))
                    host.apply([0] + AlertTests.remove(10))
                    return try require(run.box, "Missing outline.")
                }
                try MainLoop.wait { folder == nil && file == nil }
                try check(box.rowCount == 0 && AlertTests.events.isEmpty, "The removed outline has \(box.rowCount) rows and told the app of \(AlertTests.events.count) events.")
            }
        },
        Case("OutlineRowsModelTests.reloadRestoresFocusToSurvivingCell") {
            try withRun { run in
                for key in 1...8 { run.insert(key, depth: 0, editable: true) }
                run.finish()
                let owner = run.host.primaryWindow
                let table = run.box.table
                let field = run.field(2)
                let view = try require(field.view, "Missing editable control.")
                let cell = try require(table.view(atColumn: 0, row: 1, makeIfNecessary: false), "Missing native cell.")
                try check(owner.focus(field), "The editable outline cell could not take native focus.")

                run.insert(9, at: 0, depth: 0, editable: true)
                run.finish()
                try MainLoop.wait { owner.focusResponder === view }
                try check(table.view(atColumn: 0, row: 2, makeIfNecessary: false) === cell &&
                          owner.focusResponder === view && owner.canFocus(view),
                          "Reloading did not retain and refocus the surviving cell at its new index.")
            }
        },
        Case("OutlineRowsModelTests.rejectsColumnMismatch",
             fatalMessage: "ui-outline 10: expected 2 element children in its row, got 1") {
            try AlertTests.withHost { host in
                let run = try Run(host, columns: true)
                run.insert(1, depth: 0)
                run.finish()
                _ = run.box.table.view(atColumn: 0, row: 0, makeIfNecessary: true)
            }
        },
        Case("OutlineRowsModelTests.heldRowsReadDepthAndDisclosureHoles") {
            try withRun { run in
                let host = run.host
                var template: [UInt8] = [1, 0]
                Wire.putStr(&template, "")
                Wire.putStr(&template, "ui-outline-row")
                template += [0, 0, 0, 2]
                for attr in ["depth", "disclosure"] {
                    template += [2, 0, 0]
                    Wire.putStr(&template, "")
                    Wire.putStr(&template, attr)
                }
                var batch: [UInt8] = [0, 7]
                Wire.putU32(&batch, 1)
                Wire.putU32(&batch, UInt32(template.count))
                batch += template
                for id: UInt32 in 1000..<1500 {
                    batch.append(1)
                    for field: UInt32 in [id, 10, 0, 1] { Wire.putU32(&batch, field) }
                    batch.append(1)
                    Wire.putStr(&batch, "0")
                    batch.append(1)
                    Wire.putStr(&batch, id == 1499 ? "expanded" : "leaf")
                }
                host.apply(batch)
                let last = host.node(1499)
                try check(run.box.rowCount == 500 && run.box.isExpanded(last) && last.lazy != nil &&
                          run.box.rowModel.rows.filter { $0.lazy == nil }.count < 30,
                          "The outline realized offscreen rows to read root attributes.")
                var patch: [UInt8] = [0, 3]
                Wire.putU32(&patch, 1499)
                patch += [1, 1]
                Wire.putStr(&patch, "collapsed")
                host.apply(patch)
                try check(last.lazy != nil && !run.box.isExpanded(last), "A held disclosure patch failed to update the native item lazily.")
            }
        },
    ]

    private static func staticRowTemplate(container: String, row: String, attrs: [(String, String)]) -> [UInt8] {
        var template: [UInt8] = []
        func element(_ name: String, attrs: [(String, String)] = [], children: UInt8) {
            template += [1, 0]
            Wire.putStr(&template, "")
            Wire.putStr(&template, name)
            template += [0, UInt8(attrs.count)]
            for (key, value) in attrs {
                template.append(0)
                Wire.putStr(&template, "")
                Wire.putStr(&template, key)
                Wire.putStr(&template, value)
            }
            template.append(children)
        }
        element(container, children: 1)
        element(row, attrs: attrs, children: 1)
        element("ui-text", children: 1)
        template.append(2)
        Wire.putStr(&template, "Static row")
        template.append(0) // Hole count.
        var batch: [UInt8] = [0, 7]
        Wire.putU32(&batch, 1)
        Wire.putU32(&batch, UInt32(template.count))
        batch += template
        batch.append(1)
        for field: UInt32 in [10, 0, 0, 1] { Wire.putU32(&batch, field) }
        return batch
    }

    private static func withRun(columns: Bool = false, _ body: (Run) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let run = try Run(host, columns: columns)
            host.primaryWindow.window.makeKeyAndOrderFront(nil)
            defer { host.primaryWindow.window.orderOut(nil) }
            try body(run)
        }
    }

    @MainActor
    private final class Run {
        let host: Host
        private(set) var box: OutlineBox!
        var batch: [UInt8] = [0]
        private var pending: [Int] = []
        private static func id(_ key: Int) -> UInt32 { UInt32(key) * 10 + 100 }
        func row(_ key: Int) -> Node { host.node(Self.id(key)) }
        func field(_ key: Int) -> Node { host.node(Self.id(key) + 1) }
        var events: [String] {
            AlertTests.events.map { event in
                "\((Int(event.node) - 100) / 10):\(String(decoding: event.payload, as: UTF8.self))"
            }
        }

        /// `rows` come in the batch that mounts the outline, as on a page.
        init(_ host: Host, columns: Bool = false, rows: Int = 0) throws {
            self.host = host
            var mount = [UInt8(0)] + AlertTests.elem("ui-outline", 10, in: 0)
            mount += AlertTests.attr("height", "fixed:170", at: 10)
            mount += AlertTests.attr("label", "Files", at: 10)
            mount += Self.listen("deselect", at: 10, handler: 10)
            if columns {
                let schema = "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\n"
                    + "kind\t110\t40\t180\ttrailing\tlocked\tunsortable\tKind"
                mount += AlertTests.attr("columns", schema, at: 10)
            }
            batch = mount
            for key in 0..<rows { insert(key + 1, depth: 0, secondCell: columns) }
            host.apply(batch)
            batch = [0]
            box = try require(host.node(10).view as? OutlineBox, "Missing native outline.")
        }

        static func listen(_ type: String, at id: UInt32, handler: UInt32) -> [UInt8] {
            var bytes: [UInt8] = [11]
            Wire.putU32(&bytes, id)
            Wire.putU32(&bytes, handler)
            Wire.putStr(&bytes, type)
            bytes.append(0)
            Wire.putU32(&bytes, 0)
            return bytes
        }

        private func before(_ at: Int) -> UInt32 {
            pending.indices.contains(at) ? Self.id(pending[at]) : 0
        }

        func insert(_ key: Int, at offset: Int? = nil, depth: Int, disclosure: String = "leaf",
                    selected: Bool = false, secondCell: Bool = false, editable: Bool = false) {
            let index = offset ?? pending.count
            let id = Self.id(key)
            var element = AlertTests.elem("ui-outline-row", id, in: 10)
            var anchor: [UInt8] = []
            Wire.putU32(&anchor, before(index))
            element.replaceSubrange(9..<13, with: anchor)
            pending.insert(key, at: index)
            batch += element
            batch += AlertTests.attr("depth", String(depth), at: id)
            batch += AlertTests.attr("selected", String(selected), at: id)
            disclose(key, as: disclosure)
            batch += Self.listen("disclose", at: id, handler: 1)
            batch += Self.listen("select", at: id, handler: 2)
            if editable {
                batch += AlertTests.elem("ui-text-field", id + 1, in: id)
                batch += AlertTests.attr("value", "Row \(key)", at: id + 1)
            } else {
                batch += AlertTests.elem("ui-text", id + 1, in: id)
                batch += AlertTests.text("Row \(key)", id + 2, in: id + 1)
            }
            if secondCell {
                batch += AlertTests.elem("ui-text", id + 3, in: id)
                batch += AlertTests.text("Kind", id + 4, in: id + 3)
            }
        }

        func remove(_ key: Int) {
            pending.removeAll { $0 == key }
            batch += AlertTests.remove(Self.id(key))
        }

        func move(_ key: Int, to index: Int, depth: Int) {
            pending.removeAll { $0 == key }
            batch.append(4)
            Wire.putU32(&batch, Self.id(key))
            Wire.putU32(&batch, before(index))
            pending.insert(key, at: index)
            batch += AlertTests.attr("depth", String(depth), at: Self.id(key))
        }

        func disclose(_ key: Int, as word: String) {
            batch += AlertTests.attr("disclosure", word, at: Self.id(key))
        }

        func finish() {
            host.apply(batch)
            batch = [0]
            box.table.layoutSubtreeIfNeeded()
        }

        func request(_ key: Int, expand: Bool) throws {
            let count = events.count
            let allowed = expand ? box.outlineView(box.table, shouldExpandItem: row(key))
                : box.outlineView(box.table, shouldCollapseItem: row(key))
            try check(!allowed, "AppKit was allowed to change an item's expansion.")
            try MainLoop.wait { self.events.count > count }
            try check(events.count == count + 1, "The delegate failed to send one disclosure request.")
        }

        func arrow(expand: Bool) throws {
            let count = events.count
            let window = host.primaryWindow.window
            try check(window.makeFirstResponder(box.table), "The native outline refused keyboard focus.")
            try sendArrow(right: expand)
            try MainLoop.wait { self.events.count > count }
            try check(events.count == count + 1, "The native arrow key did not send one disclosure request.")
        }

        func sendArrow(right: Bool, modifiers: NSEvent.ModifierFlags = []) throws {
            let character = right ? "\u{f703}" : "\u{f702}"
            let key = try require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: host.primaryWindow.window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: right ? 124 : 123
            ), "Could not synthesize the native arrow key.")
            box.table.keyDown(with: key)
        }

        func clickDisclosure(_ key: Int, settling: Bool = true) throws {
            let table = box.table
            let index = table.row(forItem: row(key))
            let rect = table.frameOfOutlineCell(atRow: index)
            try check(!rect.isEmpty, "The collapsed item has no visible disclosure triangle.")
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let window = host.primaryWindow.window
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0),
                            "Could not synthesize a disclosure click.")
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            window.sendEvent(try require(host.receive(try event(.leftMouseDown)), "The host took a click on a triangle."))
            if settling { try MainLoop.wait { !self.events.isEmpty } }
        }

        func checkTree(_ keys: [Int], open: Set<Int>, highlight: Set<Int> = []) throws {
            let table = box.table
            try check(table.numberOfRows == keys.count, "AppKit row count differs from the engine preorder.")
            for (index, key) in keys.enumerated() {
                let row = row(key)
                try check((table.item(atRow: index) as? Node) === row, "Wrong native item at row \(index).")
                try check(table.level(forRow: index) == Int(row.attrs["depth"] ?? ""),
                          "Native indentation differs from the engine depth.")
                try check(table.isItemExpanded(row) == open.contains(key), "Wrong native expansion for row \(key).")
                try check(table.selectedRowIndexes.contains(index) == highlight.contains(key), "Wrong native highlight for row \(key).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try withRun { run in
            var eventOffset = 0
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"],
                      case .list(let rows) = state["rows"], case .set(let open) = state["open"],
                      case .set(let highlight) = state["highlight"], case .list(let asked) = state["asked"] else {
                    throw ItfProblem("Missing outline state.")
                }
                let expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: .int(run.box.rowCount), stopped: true).description))
                do {
                    let key = step.picks["key"]?.int ?? 0
                    let at = step.picks["at"]?.int ?? 0
                    let depth = step.picks["depth"]?.int ?? 0
                    let disclosure: String
                    if case .text(let word) = step.picks["disclosure"] { disclosure = word }
                    else { disclosure = "" }
                    switch step.action {
                    case "init": break
                    case "userExpand", "userCollapse": try run.request(key, expand: step.action == "userExpand")
                    case "arrowRight", "arrowLeft": try run.arrow(expand: step.action == "arrowRight")
                    case "engineSetDisclosure": run.disclose(key, as: disclosure)
                    case "engineInsertRow":
                        run.insert(key, at: at, depth: depth, disclosure: disclosure, selected: step.picks["selected"] == .bool(true))
                    case "engineRemoveRow": run.remove(key)
                    case "engineMoveRow": run.move(key, to: at, depth: depth)
                    case "finish":
                        eventOffset = run.events.count
                        run.finish()
                    default: throw ItfProblem("Unknown outline action \(step.action).")
                    }
                    let keys = try rows.map { field -> Int in
                        guard case .record(let row) = field, let key = row["key"]?.int else {
                            throw ItfProblem("Invalid outline row.")
                        }
                        return key
                    }
                    try run.checkTree(keys, open: Set(open.compactMap(\.int)), highlight: Set(highlight.compactMap(\.int)))
                    let requests = try asked.map { field -> String in
                        guard case .record(let request) = field, let key = request["key"]?.int,
                              case .text(let word) = request["word"] else { throw ItfProblem("Invalid disclosure request.") }
                        return "\(key):\(word)"
                    }
                    try check(Array(run.events.dropFirst(eventOffset)) == requests, "Wrong disclosure requests.")
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected, observed: .record(["rowCount": .int(run.box.rowCount), "events": .list(run.events.map(ItfValue.text))]))
                }
            }
        }
        return trace.states.count - 1
    }
}
