import AppKit

@MainActor
enum ListColumnsModelTests {
    static let model = "list_columns"
    static let cases = [
        Case("ListColumnsModelTests.pressTwiceReversesTest") {
            try withRun { run in
                try run.perform("reorder", 2, 0)
                try run.perform("pressHeader", 0)
                try run.perform("reportSort")
                try check(run.box.table.sortDescriptors.isEmpty, "The native request committed before the engine answered.")
                try run.perform("engineSort", 0, 1)
                try check(run.box.displayedSort?.direction == "ascending", "The first answer did not show an ascending arrow.")
                try run.perform("pressHeader", 0)
                try run.perform("reportSort")
                try run.perform("engineSort", 0, 0)
                try check(run.box.displayedSort?.key == "c0" && run.box.displayedSort?.direction == "descending",
                          "The second answer did not reverse the moved column.")
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["ascending c0", "descending c0"],
                          "The table sent the wrong requests or echoed an engine answer.")
            }
        },
        Case("ListColumnsModelTests.accessibleSortFollowsEngine") {
            try withRun { run in
                let table = run.box.table
                let first = table.tableColumns[0].headerCell
                let last = table.tableColumns[2].headerCell
                try run.perform("reorder", 2, 0)
                try check(first.accessibilitySortDirection() == .unknown && last.accessibilitySortDirection() == .unknown,
                          "An unsorted column claimed an accessible sort direction.")
                try run.perform("engineSort", 2, 1)
                try check(last.accessibilitySortDirection() == .ascending,
                          "The moved heading did not announce the accepted ascending sort.")
                try run.perform("pressHeader", 2)
                try run.perform("reportSort")
                try check(last.accessibilitySortDirection() == .ascending,
                          "A refused request changed the accessible sort direction.")
                try run.perform("engineSort", 0, 0)
                try check(last.accessibilitySortDirection() == .unknown && first.accessibilitySortDirection() == .descending,
                          "Accessible sort direction stayed on the old heading.")
                var probe = AccessibilityProbe()
                var lines: [String] = []
                try probe.append(table, to: &lines)
                try check(lines.filter { $0.contains(":sort ") }.count == 1 &&
                          lines.contains { $0.contains("Heading 0") && $0.contains(":sort descending") },
                          "The accessible dump did not show the one accepted direction.")
                run.host.apply([0] + AlertTests.attr("sort", "none", at: run.id))
                try check(first.accessibilitySortDirection() == .unknown,
                          "Clearing the sort left an accessible direction.")
            }
        },
        Case("ListColumnsModelTests.engineSortOverridesAutosave") {
            try withRun { run in
                let original = try mount(run.host, id: 100, schema: 0, name: run.name, sort: "ascending:c2")
                original.table.moveColumn(2, toColumn: 0)
                run.host.apply([0] + AlertTests.remove(100))

                // Check that AppKit really has a stored sort, without inspecting its private archive.
                let saved = NSTableView()
                for column in original.table.tableColumns {
                    let copy = NSTableColumn(identifier: column.identifier)
                    copy.sortDescriptorPrototype = column.sortDescriptorPrototype
                    saved.addTableColumn(copy)
                }
                saved.autosaveName = run.name
                saved.autosaveTableColumns = true
                try check(saved.sortDescriptors.first?.key == "c2" && saved.sortDescriptors.first?.ascending == true,
                          "The fixture did not persist its native sort.")
                saved.autosaveTableColumns = false

                let next = try mount(run.host, id: 200, schema: 0, name: run.name, sort: "descending:c0")
                try check(next.displayedColumnKeys == ["c2", "c0", "c1"] && next.table.sortDescriptors.count == 1 &&
                          next.displayedSort?.key == "c0" && next.displayedSort?.direction == "descending",
                          "A restored descriptor overrode the new engine order or disturbed the column order.")
                try check(AlertTests.events.isEmpty, "Restoring a saved descriptor echoed a sort event.")
            }
        },
        Case("ListColumnsModelTests.mouseAndKeyboardPressReorderedHeader") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                let box = try mount(host, id: 10, schema: 0)
                let table = box.table
                let window = host.primaryWindow.window
                window.makeKeyAndOrderFront(nil)
                defer { window.orderOut(nil) }
                table.moveColumn(2, toColumn: 0)
                window.contentView?.layoutSubtreeIfNeeded()
                let header = try require(table.headerView, "The native list has no header.")
                let rect = header.headerRect(ofColumn: 0)
                let point = header.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                let windowNumber = window.windowNumber
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 0),
                                "Could not create a header click.")
                }
                NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                header.mouseDown(with: try event(.leftMouseDown))
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["ascending c2"],
                          "A native header click did not request the key of the moved column.")
                try check(table.sortDescriptors.isEmpty, "A native click committed an order without an engine answer.")

                host.apply([0] + AlertTests.attr("sort", "ascending:c2", at: 10))
                try check(window.makeFirstResponder(table), "The table should take focus before sorting by keyboard.")
                let arrow = try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
                    windowNumber: windowNumber, context: nil, characters: "\u{f703}",
                    charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124
                ), "Could not create Option–Right Arrow.")
                let space = try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
                    windowNumber: windowNumber, context: nil, characters: "\u{a0}",
                    charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
                ), "Could not create Option–Space.")
                table.highlightedTableColumn = nil
                for key in [arrow, space] {
                    if host.key(key) != nil { window.sendEvent(key) }
                }
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["ascending c2", "descending c2"],
                          "The keyboard did not reverse the highlighted column.")
                try check(window.firstResponder === table && box.displayedSort?.direction == "ascending",
                          "The keyboard request moved focus or changed the arrow before the engine answered.")
            }
        },
        Case("ListColumnsModelTests.appRefusesSortTest") {
            try withRun { run in
                try run.perform("engineSort", 2, 1)
                let table = run.box.table
                let prototype = try require(table.tableColumns[0].sortDescriptorPrototype, "Missing sort prototype.")
                table.sortDescriptors = [prototype] + table.sortDescriptors
                try check(table.sortDescriptors.count == 1 && run.box.displayedSort?.key == "c2" &&
                          run.box.displayedSort?.direction == "ascending",
                          "A refused sort disturbed the engine's arrow or kept a secondary arrow.")
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["ascending c0"],
                          "The table reported a secondary descriptor or echoed a restore.")
            }
        },
        Case("ListColumnsModelTests.emptyListUsesExactKeys") {
            try AlertTests.withHost { host in
                let key = "  café: name?  "
                let box = try mount(host, id: 10, schema: 0, names: [key, "same label", "  cafe\u{301}: name?  "],
                                    empty: true)
                try check(box.rowCount == 0, "The empty sort fixture has a row.")
                let step = SpecSteps.Line(k: 1, verb: "press-column", fields: [key])
                guard case .next = host.perform(step) else { throw ItfProblem("The spec could not press the header.") }
                try check(AlertTests.events == [.init(node: 10, handler: 110, payload: Array("ascending \(key)".utf8))],
                          "The empty list lost the exact key or used the heading as the key.")
                host.apply([0] + AlertTests.attr("sort", "ascending:\(key)", at: 10))
                try check(host.primaryWindow.dumpWindow().joined(separator: "\n").contains(":sort (\(Host.atom(key)) ascending)"),
                          "The dump did not quote and preserve the sorted column key.")
                host.apply([0] + AlertTests.attr("sort", "none", at: 10))
                try check(!host.primaryWindow.dumpWindow().joined(separator: "\n").contains(":sort"),
                          "The dump reported a sort for an unsorted list.")
            }
        },
        Case("ListColumnsModelTests.ignoredAndUnsortable") {
            try AlertTests.withHost { host in
                let box = try mount(host, id: 10, schema: 0, listenSort: false, sort: "descending:c2")
                try check(box.table.tableColumns[1].sortDescriptorPrototype == nil, "An unsortable column has a prototype.")
                box.pressColumn(at: 1)
                box.pressColumn(at: 0)
                try check(box.table.sortDescriptors.count == 1 && box.displayedSort?.key == "c2" &&
                          box.displayedSort?.direction == "descending" && AlertTests.events.isEmpty,
                          "An unsortable or unhandled press changed the engine's sort.")
            }
        },
        Case("ListColumnsModelTests.suppressesSortDuringApply") {
            try withRun { run in
                try run.perform("engineSort", 2, 1)
                run.host.turnQueue.beginApply()
                run.box.pressColumn(at: 0)
                run.host.turnQueue.endApply()
                try check(run.box.displayedSort?.key == "c2" && run.box.displayedSort?.direction == "ascending" &&
                          AlertTests.events.isEmpty, "A callback during an engine batch changed or reported the sort.")
            }
        },
        Case("ListColumnsModelTests.rejectsUnknownSortKey", fatalMessage: "ui-list 10: cannot sort by column \"missing key\"") {
            try AlertTests.withHost { host in
                _ = try mount(host, id: 10, schema: 0, sort: "ascending:missing key")
            }
        },
        Case("ListColumnsModelTests.rejectsUnsortableSortKey", fatalMessage: "ui-list 10: cannot sort by column \"c1\"") {
            try AlertTests.withHost { host in
                _ = try mount(host, id: 10, schema: 0)
                host.apply([0] + AlertTests.attr("sort", "descending:c1", at: 10))
            }
        },
        Case("ListColumnsModelTests.rejectsHeaderlessSort", fatalMessage: "ui-list 10: cannot sort by column \"row\"") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-list", 10, in: 0) + AlertTests.attr("sort", "ascending:row", at: 10))
            }
        },
        Case("ListColumnsModelTests.reorderThenResizeTest") {
            try withRun { run in
                let cell = try run.cell(at: 2)
                try run.perform("reorder", 2, 0)
                try run.perform("resize", 0, 200)
                try check(run.box.displayedColumnKeys == ["c2", "c0", "c1"], "AppKit did not move the column.")
                try check(try run.cell(at: 0) === cell, "Reordering replaced the native cell.")
                try check(run.box.table.tableColumns[0].width == 180, "AppKit did not clamp the width.")
                try check(AlertTests.events.isEmpty, "Editing the header sent an engine event.")
            }
        },
        Case("ListColumnsModelTests.restoreAfterColumnRemovedTest") {
            try withRun { run in
                try run.perform("reorder", 2, 0)
                try run.perform("reorder", 1, 0)
                try run.perform("resize", 1, 200)
                try run.perform("save")
                try run.perform("redeclare", 1)
                try check(run.box.displayedColumnKeys == ["c2", "c1", "c3"], "Restore did not project saved keys onto the new schema.")
                try check(run.box.table.tableColumns[0].width == 100, "Restore did not clamp the saved width.")
                try check(try run.label(at: 0) == "c2", "Restored order put the wrong cell under a heading.")
                try run.perform("redeclare", 2)
                try check(run.box.displayedColumnKeys == ["c0", "c2", "c3"],
                          "A newly added key interrupted the surviving saved order.")
            }
        },
        Case("ListColumnsModelTests.specIgnoresSavedLayout") {
            try withRun { run in
                try run.perform("reorder", 2, 0)
                try run.perform("resize", 0, 170)
                try run.perform("save")
                let prefs = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasSuffix(run.name) } as NSDictionary
                try check(prefs.count > 0, "The persistence fixture did not seed preferences.")
                run.host.specSteps = SpecSteps("roc-spec 1\n")
                try run.perform("restore")
                try check(run.box.table.autosaveName == nil && !run.box.table.autosaveTableColumns,
                          "A spec enabled column autosave.")
                try check(run.box.displayedColumnKeys == ["c0", "c1", "c2"], "A spec loaded saved order.")
                try run.perform("resize", 0, 85)
                try run.perform("reorder", 0, 1)
                let after = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasSuffix(run.name) } as NSDictionary
                try check(prefs == after, "A spec wrote column preferences.")
            }
        },
        Case("ListColumnsModelTests.byteDistinctKeys") {
            try AlertTests.withHost { host in
                let name = "roc-list-columns-test-\(UUID())"
                defer {
                    for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasSuffix(name) {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                }
                let keys = ["\u{e9}", "e\u{301}", "~c3a9"]
                let box = try mount(host, id: 10, schema: 0, name: name, names: keys)
                try check(keys.map { box.columnIndex(for: $0) } == [0, 1, 2],
                          "Native identifiers merged two Roc column keys.")
                guard case .next = host.perform(.init(k: 1, verb: "move-column", fields: [keys[1], "0"])) else {
                    throw ItfProblem("The spec could not move the decomposed key.")
                }
                let order = [keys[1], keys[0], keys[2]].map { Array($0.utf8) }
                try check(box.displayedColumnKeys.map { Array($0.utf8) } == order,
                          "The dump lost the original UTF-8 keys.")
                box.table.tableColumns[0].width = 120
                box.table.tableColumns[1].width = 155
                host.apply([0] + AlertTests.remove(10))
                let again = try mount(host, id: 20, schema: 0, name: name, names: keys)
                try check(again.displayedColumnKeys.map { Array($0.utf8) } == order &&
                          again.table.tableColumns.map { $0.width } == [120, 155, 90],
                          "The saved layout merged byte-distinct keys or lost their widths.")
                let contained = try require(again.tableView(again.table, viewFor: again.table.tableColumns[0], row: 0),
                                            "The first restored cell was missing.")
                try check((contained.subviews.first as? NSTextField)?.stringValue == "c1",
                          "The first restored cell was under the wrong heading.")
            }
        },
        Case("ListColumnsModelTests.resizeWithKeyboard") {
            try withRun { run in
                let window = run.host.primaryWindow.window
                let table = run.box.table
                try check(window.makeFirstResponder(table), "The table should take keyboard focus.")
                let column = table.tableColumns[0]
                let original = column.width
                let event = try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.option, .command], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{f703}",
                    charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124
                ), "Could not create a resize key event.")
                if run.host.key(event) != nil { window.sendEvent(event) }
                try check(column.width == original + 8 && table.highlightedTableColumn === column,
                          "The focused table should resize the selected column by eight points.")
                for _ in 0..<20 { table.keyDown(with: event) }
                try check(column.width == column.maxWidth && AlertTests.events.isEmpty,
                          "Keyboard resizing should stop at the maximum without a Roc turn.")
            }
        },
        Case("ListColumnsModelTests.combiningAutosaveName") {
            try AlertTests.withHost { host in
                let name = "\u{0301}roc-test-\(UUID())"
                let box = try mount(host, id: 10, schema: 0, name: name)
                defer {
                    for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasSuffix(name) {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                }
                try check(box.table.autosaveName == name, "The prefix consumed part of the autosave name.")
            }
        },
        Case("ListColumnsModelTests.wrappedRowUsesAndReleasesItsNativeAnchor") { try wrappedRowAnchor() },
        Case("ListColumnsModelTests.nativeAppearance") {
            try AlertTests.withHost { host in
                let styles: [(String, NSTableView.Style)] = [
                    ("automatic", .automatic), ("inset", .inset), ("full-width", .fullWidth),
                    ("plain", .plain), ("source-list", .sourceList),
                ]
                for (index, style) in styles.enumerated() {
                    let id = UInt32(10 + 10 * index)
                    let box = try mount(host, id: id, schema: 0, style: style.0, locked: true)
                    try check(box.table.numberOfRows == 1 && box.rowModel.total == 1,
                              "The native \(style.0) table should contain just the declared row.")
                    try check(box.table.style == style.1, "The native table has the wrong style for \(style.0).")
                    let header = try require(box.table.headerView, "The table has no header view.")
                    try check((box.table.accessibilityHeader() as? NSView) === header,
                              "The table does not expose the native header to accessibility.")
                    try check(box.table.usesAlternatingRowBackgroundColors, "The table has no stripes.")
                    try check(box.hasHorizontalScroller && box.table.rect(ofColumn: 2).maxX > box.contentView.bounds.width,
                              "The full table has no horizontal scrolling extent.")
                    try check(box.table.tableColumns[0].resizingMask.isEmpty, "The locked column allows user resizing.")
                    try check(box.table.tableColumns[1].headerCell.alignment == .center, "The heading's alignment was lost.")
                    try check(box.table.tableColumns[2].headerCell.title == "Third\t\n\r\\ é", "The heading was not decoded.")
                    host.apply([0] + AlertTests.remove(id))
                }
            }
        },
        Case("ListColumnsModelTests.specFindChecksColumnViewport") {
            try withRun { run in
                let table = run.box.table
                let owner = run.host.primaryWindow.window
                owner.setContentSize(NSSize(width: 320, height: 200))
                run.host.sync()
                owner.contentView?.layoutSubtreeIfNeeded()
                table.layoutSubtreeIfNeeded()
                let target = ["1", "text", "c2"]
                let before = try NativeFieldsTests.specObservation(run.host, "find", target)
                try check(before.contains("|count 1") && before.contains("|clipped true"),
                          "The spec driver treated a trailing cell outside the viewport as visible.")
                let clip = run.box.contentView
                let right = table.rect(ofColumn: 2).maxX - clip.bounds.width
                clip.scroll(to: NSPoint(x: right, y: clip.bounds.minY))
                run.box.reflectScrolledClipView(clip)
                owner.contentView?.layoutSubtreeIfNeeded()
                table.layoutSubtreeIfNeeded()
                let label = try require(run.host.node(run.id + 4).view, "No trailing label.")
                try check(label.isDescendant(of: table) && label.visibleRect.intersects(label.bounds),
                          "The scroll did not reveal the native label.")
                let after = try NativeFieldsTests.specObservation(run.host, "find", target)
                try check(after.contains("|count 1") && !after.contains("|clipped true"),
                          "The driver treated the trailing cell as clipped after scrolling to it.")
            }
        },
        Case("ListColumnsModelTests.exposesNativeHeadingsInDisplayedOrder") {
            try withRun { run in
                try run.perform("reorder", 1, 0)
                var probe = AccessibilityProbe()
                var lines: [String] = []
                try probe.append(run.box.table, to: &lines)
                let titles = lines.filter { $0.contains("Heading ") }
                try check(titles.count == 2 && titles[0].contains("Heading 1") && titles[1].contains("Heading 0"),
                          "The table's accessible headings did not follow the column move.")
            }
        },
        Case("ListColumnsModelTests.replacesChildInHeldCell") {
            try withRun { run in
                let cell = try run.cell(at: 2)
                let id = run.id
                run.host.apply([0] + AlertTests.remove(id + 4)
                    + AlertTests.elem("ui-text", id + 6, in: id + 1)
                    + AlertTests.text("replacement", id + 7, in: id + 6))
                try check(try run.cell(at: 2) === cell, "Replacing a child replaced its cell.")
                try check(try run.label(at: 2) == "replacement", "The held cell did not pick up its new view.")
            }
        },
        Case("ListColumnsModelTests.realizedRowCountMismatch", fatalMessage: "ui-list 10: expected 3 element children in its row, got 2") {
            try withRun { run in
                _ = try run.cell(at: 0)
                run.host.apply([0] + AlertTests.remove(run.id + 4))
            }
        },
        Case("ListColumnsModelTests.seededWalk") {
            try withRun { run in
                var seed: UInt64 = 1
                var shown = [0, 1, 2]
                for _ in 0..<60 {
                    seed = seed &* 6364136223846793005 &+ 1
                    let from = Int(seed >> 32) % 3
                    let to = Int((seed >> 48) % 3)
                    let moving = shown.remove(at: from)
                    shown.insert(moving, at: to)
                    try run.perform("reorder", from, to)
                    try run.perform("resize", to, Int(seed >> 40) % 250)
                    try check(run.box.displayedColumnKeys == shown.map { "c\($0)" }, "Column order diverged.")
                    try check(try run.label(at: to) == "c\(moving)", "A cell followed its previous screen position.")
                }
            }
        },
    ]

    private static func wrappedRowAnchor() throws {
        try AlertTests.withHost { host in
            host.specSteps = SpecSteps("roc-spec 1\n")
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 10, in: 0)
            batch += AlertTests.attr("columns", "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\n"
                                     + "city\t110\t40\t180\tleading\tresizable\tunsortable\tCity", at: 10)
            batch += AlertTests.attr("window-start", "0", at: 10)
            batch += AlertTests.attr("view-rows", "150", at: 10)
            batch += AlertTests.attr("height", "fixed:100", at: 10)
            batch += AlertTests.elem("ui-hover", 11, in: 10)
            batch += hoverListener(at: 11)
            batch += AlertTests.elem("ui-popover", 12, in: 11)
            batch += AlertTests.attr("presentation", "presented", at: 12)
            batch += AlertTests.elem("ui-popover-anchor", 13, in: 12)
            batch += AlertTests.elem("ui-tooltip", 14, in: 13)
            batch += AlertTests.attr("text", "Entire row help", at: 14)
            batch += AlertTests.elem("ui-row", 15, in: 14)
            batch += AlertTests.elem("ui-text", 16, in: 15)
            batch += AlertTests.text("Ada", 17, in: 16)
            batch += AlertTests.elem("ui-text", 18, in: 15)
            batch += AlertTests.text("Boston", 19, in: 18)
            batch += AlertTests.elem("ui-text", 20, in: 12)
            batch += AlertTests.text("More about Ada", 21, in: 20)
            host.apply(batch)
            let box = try require(host.node(10).view as? ListBox, "Missing table.")
            box.table.layoutSubtreeIfNeeded()
            let row = try require(box.table.rowView(atRow: 0, makeIfNecessary: true), "Missing native row.")
            let city = try require(box.table.view(atColumn: 1, row: 0, makeIfNecessary: true), "Missing native city cell.")
            let entry = try require(host.primaryWindow.popover(host.node(12)), "Missing popover entry.")
            try check(host.presentationView(host.node(13), visibleRow: true) === row && entry.holder != nil,
                      "The controlled popover did not resolve the native row anchor.")
            try check(row.toolTip == "Entire row help" && row.accessibilityHelp() == "Entire row help",
                      "The wrapper did not set help on the whole row.")

            let hover = SpecSteps.Line(k: 1, verb: "hover", fields: ["1", "hover-target#", "1"])
            guard case .next = host.perform(hover) else { throw ItfProblem("The spec could not hover a named row.") }
            let point = row.convert(NSPoint(x: row.visibleRect.midX, y: row.visibleRect.midY), to: nil)
            let chain = host.primaryWindow.chain(under: box.table, pointer: point)
            try check(chain.first === host.node(11) && host.primaryWindow.chain(under: row).first === host.node(11),
                      "The table and row hit views must both resolve the hover wrapper.")
            host.primaryWindow.hover(chain, time: HostClock.seconds(HostClock.now()))
            try check(AlertTests.events.last?.handler == 73, "Hover did not reach the row wrapper.")

            host.apply([0] + AlertTests.remove(18)
                       + AlertTests.elem("ui-text", 22, in: 15) + AlertTests.text("Cambridge", 23, in: 22))
            try check(box.table.rowView(atRow: 0, makeIfNecessary: false) === row
                      && box.table.view(atColumn: 1, row: 0, makeIfNecessary: false) === city,
                      "Replacing a wrapped row's cell remounted the row or its anchor.")
            try check((city.subviews.first as? NSTextField)?.stringValue == "Cambridge", "The held cell did not refresh.")

            box.scroll(toRow: 149)
            box.table.layoutSubtreeIfNeeded()
            try check(host.presentationView(host.node(13), visibleRow: true) == nil,
                      "A scrolled-off row still anchored its popover.")
            box.table.reloadData()
            box.table.layoutSubtreeIfNeeded()
            try check(row.toolTip == nil && box.anchoredNode(at: row, pointer: nil) == nil,
                      "A recycled row kept the old tooltip or hover identity.")

            host.apply([0] + AlertTests.remove(10))
            try check(!entry.alive && entry.holder == nil && host.tooltipTargets.isEmpty,
                      "Removing the list retained row presentation state.")
        }
    }

    private static func hoverListener(at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, 73)
        Wire.putStr(&bytes, "hover")
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    private static func declared(_ schema: Int) -> [Int] {
        switch schema {
        case 0: [0, 1, 2]
        case 1: [1, 2, 3]
        default: [3, 0, 2]
        }
    }

    private static func mount(_ host: Host, id: UInt32, schema: Int, name: String? = nil,
                              style: String = "inset", locked: Bool = false,
                              names: [String]? = nil, listenSort: Bool = true, sort: String = "none",
                              empty: Bool = false) throws -> ListBox {
        let keys = declared(schema)
        let maximum = schema == 1 ? 100 : 180
        let lines = keys.enumerated().map { index, key in
            let align = ["leading", "center", "trailing"][index]
            let resizing = locked && index == 0 ? "locked" : "resizable"
            let title = index == 2 ? "Third\\t\\n\\r\\\\ é" : "Heading \(key)"
            let identifier = names?[index] ?? "c\(key)"
            let sorting = key == 1 ? "unsortable" : "sortable"
            return "\(identifier)\t\(80 + 5 * key)\t\(40 + 5 * key)\t\(maximum)\t\(align)\t\(resizing)\t\(sorting)\t\(title)"
        }
        var batch: [UInt8] = [0]
        batch += AlertTests.elem("ui-list", id, in: 0)
        batch += AlertTests.attr("columns", (["many"] + lines).joined(separator: "\n"), at: id)
        batch += AlertTests.attr("column-order", "reorderable", at: id)
        batch += AlertTests.attr("stripes", "striped", at: id)
        batch += AlertTests.attr("style", style, at: id)
        batch += AlertTests.attr("width", "fixed:150", at: id)
        if let name { batch += AlertTests.attr("remember", "remember:\(name)", at: id) }
        batch += AlertTests.attr("sort", sort, at: id)
        if listenSort {
            batch.append(11)
            Wire.putU32(&batch, id)
            Wire.putU32(&batch, id + 100)
            Wire.putStr(&batch, "sort")
            batch.append(0)
            Wire.putU32(&batch, 0)
        }
        if !empty {
            batch += AlertTests.elem("ui-row", id + 1, in: id)
            for (index, key) in keys.enumerated() {
                let cell = id + 2 + UInt32(index)
                batch += AlertTests.elem("ui-text", cell, in: id + 1)
                batch += AlertTests.text("c\(key)", cell + 50_000, in: cell)
            }
        }
        host.apply(batch)
        return try require(host.node(id).view as? ListBox, "No native list for column replay.")
    }

    @MainActor
    private final class Run {
        let host: Host
        let name = "roc-list-columns-test-\(UUID())"
        var id: UInt32 = 10
        var box: ListBox
        var schema = 0
        var saved: ItfValue = .variant("None", .tuple([]))
        var restored = true
        var pending: (key: Int, ascending: Bool)?
        var requests = 0

        init(_ host: Host) throws {
            self.host = host
            box = try mount(host, id: id, schema: 0)
        }

        func clean() {
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasSuffix(name) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        func cell(at column: Int) throws -> NSView {
            let table = box.table
            return try require(box.tableView(table, viewFor: table.tableColumns[column], row: 0),
                               "The table did not supply a cell.")
        }

        func label(at column: Int) throws -> String {
            let cell = try cell(at: column)
            return try require(cell.subviews.first as? NSTextField, "The cell did not hold its label.").stringValue
        }

        private func open(_ next: Int) throws {
            host.apply([0] + AlertTests.remove(id))
            id += 10
            schema = next
            box = try mount(host, id: id, schema: schema, name: name)
            box.table.autosaveTableColumns = false
            restored = true
        }

        private func save() throws {
            let spare = id + 5000
            let replica = try mount(host, id: spare, schema: schema, name: name)
            defer { host.apply([0] + AlertTests.remove(spare)) }
            for (index, column) in box.table.tableColumns.enumerated() {
                let current = replica.table.column(withIdentifier: column.identifier)
                if current != index { replica.table.moveColumn(current, toColumn: index) }
                replica.table.tableColumns[index].width = column.width
            }
            // A model save is explicit even if every width equals its default.
            replica.table.moveColumn(1, toColumn: 0)
            replica.table.moveColumn(0, toColumn: 1)
            saved = .variant("Saved", .record([
                "shown": .list(replica.table.tableColumns.map { .int(Self.key($0)) }),
                "widths": .list(widths(of: replica)),
            ]))
        }

        func perform(_ action: String, _ first: Int = 0, _ second: Int = 0) throws {
            switch action {
            case "init": break
            case "reorder":
                if first != second { box.table.moveColumn(first, toColumn: second) }
                restored = false
            case "resize":
                box.table.tableColumns[first].width = CGFloat(second)
                restored = false
            case "save":
                try save()
                restored = false
            case "pressHeader":
                let shown = box.displayedSort
                let ascending = shown?.key != "c\(first)" || shown?.direction == "descending"
                pending = (first, ascending)
                requests += 1
            case "reportSort":
                let order = try require(pending, "No header request was pending.")
                let before = AlertTests.events.count
                box.pressColumn(at: box.columnIndex(for: "c\(order.key)"))
                let direction = order.ascending ? "ascending" : "descending"
                let event = QueuedEvent(node: id, handler: id + 100, payload: Array("\(direction) c\(order.key)".utf8))
                try check(Array(AlertTests.events.dropFirst(before)) == [event], "The sort callback did not send one exact request.")
                pending = nil
            case "engineSort":
                let sort = first < 0 ? "none" : "\(second == 1 ? "ascending" : "descending"):c\(first)"
                host.apply([0] + AlertTests.attr("sort", sort, at: id))
            case "restore": try open(schema)
            case "redeclare": try open(first)
            default: throw ItfProblem("Unknown list column action \(action).")
            }
        }

        private static func key(_ column: NSTableColumn) -> Int {
            Int(column.identifier.rawValue.dropFirst()) ?? -1
        }

        private func widths(of box: ListBox) -> [ItfValue] {
            declared(schema).map { key in
                let index = box.table.column(withIdentifier: .init("c\(key)"))
                guard index >= 0 else { return .int(-1) }
                let column = box.table.tableColumns[index]
                return .record(["key": .int(key), "min": .int(Int(column.minWidth)),
                                "max": .int(Int(column.maxWidth)), "points": .int(Int(column.width))])
            }
        }

        private func sortValue(_ key: Int, ascending: Bool) -> ItfValue {
            .variant("Sorted", .record(["key": .int(key), "ascending": .bool(ascending)]))
        }

        private func observedSort(_ word: String?, separator: String) -> ItfValue {
            guard let word, word != "none" else { return .variant("Unsorted", .tuple([])) }
            let fields = word.components(separatedBy: separator)
            guard fields.count == 2, let key = Int(fields[1].dropFirst()) else { return .int(-1) }
            return sortValue(key, ascending: fields[0] == "ascending")
        }

        func observe() throws -> ItfValue {
            let keys = declared(schema)
            let shown = box.table.tableColumns.map(Self.key)
            let cells = try shown.indices.map { index in
                let label = try label(at: index)
                return ItfValue.int(keys.firstIndex(of: Int(label.dropFirst()) ?? -1) ?? -1)
            }
            let displayed = box.displayedSort.map { "\($0.direction):\($0.key)" }
            let sortable = box.table.tableColumns.filter { $0.sortDescriptorPrototype != nil }.map(Self.key)
            let reports = AlertTests.events.map { observedSort(String(decoding: $0.payload, as: UTF8.self), separator: " ") }
            try check(box.table.sortDescriptors.count <= 1, "The header kept a secondary sort descriptor.")
            return .record(["schema": .int(schema), "declared": .list(keys.map(ItfValue.int)),
                            "shown": .list(shown.map(ItfValue.int)), "widths": .list(widths(of: box)),
                            "cells": .list(cells), "saved": saved, "restored": .bool(restored),
                            "sortableKeys": .list(keys.filter { sortable.contains($0) }.map(ItfValue.int)),
                            "arrow": observedSort(displayed, separator: ":"),
                            "sortAttr": observedSort(host.node(id).attrs["sort"], separator: ":"),
                            "pending": pending.map { sortValue($0.key, ascending: $0.ascending) } ?? .variant("Unsorted", .tuple([])),
                            "requests": .int(requests), "reported": .list(reports)])
        }
    }

    private static func withRun(_ verify: (Run) throws -> Void) throws {
        try AlertTests.withHost { host in
            let run = try Run(host)
            defer { run.clean() }
            try verify(run)
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try withRun { run in
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, let expected = envelope["state"] else {
                    throw ItfProblem("Missing list column state.")
                }
                do {
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected.description,
                                                   observed: try run.observe(), stopped: true).description))
                    let first = step.picks["from"]?.int ?? step.picks["index"]?.int ?? step.picks["schema"]?.int
                        ?? step.picks["key"]?.int ?? step.picks["sortKey"]?.int ?? 0
                    let second = step.picks["destination"]?.int ?? step.picks["points"]?.int
                        ?? (step.picks["ascending"] == .bool(true) ? 1 : 0)
                    try run.perform(step.action, first, second)
                    try check(try run.observe() == expected, "Columns differ after \(step.action).")
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected.description, observed: try run.observe())
                }
            }
        }
        return trace.states.count - 1
    }
}
