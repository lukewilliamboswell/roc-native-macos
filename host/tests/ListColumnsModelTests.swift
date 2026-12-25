import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum ListColumnsModelTests {
    static let model = "list_columns"
    static let cases: [Case] = editingCases + columnCases

    private static let editingCases: [Case] = [
        // AppKit keeps the row that was edited last while it is out of sight.
        Case("ListColumnsModelTests.keptRowShowsTheRowThatTookItsPlace") {
            for (windowed, change) in [(true, "order"), (true, "length"), (false, "order"), (false, "length"), (false, "many")] {
                try withRun(editing: true, windowed: windowed, fillers: 30) { run in
                    try run.beginEdit(0, 0)
                    run.box.scroll(toRow: run.box.rowCount - 1)
                    try run.wait()
                    switch change {
                    case "length" where windowed:
                        try run.moveRows(and: AlertTests.attr("view-rows", "151", at: run.id))
                    case "length":
                        try run.moveRows(and: AlertTests.remove(try require(run.box.rowModel.node(at: 20)?.id, "No row to remove.")))
                    case "many":
                        try run.moveRows()
                        try run.reload()
                    default:
                        try run.moveRows()
                    }
                    let reloads = run.host.primaryWindow.work.listReload
                    run.box.scroll(toRow: 0)
                    let table = run.box.table
                    table.layoutSubtreeIfNeeded()
                    for row in 0..<2 {
                        let index = try require(run.box.rowModel.index(of: run.host.node(run.editRowID(row))), "Row \(row) left.")
                        for column in 0..<3 {
                            let shown = table.view(atColumn: column, row: index, makeIfNecessary: false)
                            try check(try run.editField(row, column).superview === shown && shown != nil,
                                      "After a change of \(change), windowed \(windowed), column \(column) of row \(index) shows no cell or another row's.")
                        }
                    }
                    try run.beginEdit(1, 2)
                    try check(run.host.primaryWindow.work.listReload == reloads, "The edit reloaded the list.")
                }
            }
        },
        Case("ListColumnsModelTests.opensAtItsFirstRow") {
            try withRun(fillers: 50) { run in
                run.box.table.layoutSubtreeIfNeeded()
                let clip = run.box.contentView, header = run.box.table.headerView?.frame.height ?? 0
                try check(header > 0 && clip.contentInsets.top == header && clip.bounds.minY == -header,
                          "The rows start at \(clip.bounds.minY) under a header of \(header), and the insets are \(clip.contentInsets).")
            }
        },
        Case("ListColumnsModelTests.reorderColumnWhileEditingTest") {
            try withRun(editing: true) { run in
                let field = try run.beginEdit(1, 0)
                try run.draft("new")
                try run.perform("reorder", 0, 2)
                try run.moveRows()
                try check(field.editor?.string == "new" && run.box.table.column(for: field) == 2
                          && run.box.table.row(for: field) == 1, "The editor did not follow its row and column keys.")
                try run.press("Enter")
                try run.wait()
                try run.checkEdits([(1, 0, "new")])
                try check(field.stringValue == "original" && !field.editing, "The edit did not restore the engine's value.")
            }
        },
        Case("ListColumnsModelTests.rowScrollsOutWhileEditingTest") {
            try withRun(editing: true, fillers: 12) { run in
                let field = try run.beginEdit(0, 0)
                try run.draft("new")
                run.box.scroll(toRow: run.box.rowCount - 1)
                try run.wait()
                try run.checkEdits([(0, 0, "new")])
                try check(!field.editing, "Scrolling left the field editor open.")
            }
        },
        Case("ListColumnsModelTests.windowReportFollowsScrollCommit") {
            try withRun(editing: true, windowed: true) { run in
                let field = try run.beginEdit(0, 0)
                try run.wait()
                try run.draft("scrolled")
                let remove = AlertTests.remove(run.editRowID(0))
                try withEditorReply(handler: run.id, commands: remove) {
                    run.box.scroll(toRow: 0)
                    run.box.scroll(toRow: 149)
                    try check(!field.editing && run.box.rowModel.node(at: 1)?.id == run.editRowID(0),
                              "Scrolling must close the field before the engine evicts the held row.")
                    try check(AlertTests.events.isEmpty, "Scrolling called the engine from AppKit layout.")
                    try run.wait()
                    try check(AlertTests.events.map(\.handler) == [run.fieldID(0, 0), run.id],
                              "The viewport report evicted the row before its draft could commit.")
                    try run.checkEdits([(0, 0, "scrolled")])
                    try check(run.box.rowModel.node(at: 1)?.id == run.editRowID(1), "The viewport reply did not remove the row.")
                }
            }
        },
        Case("ListColumnsModelTests.modifiedClickFollowsFinishedEdit") {
            try withRun(editing: true) { run in
                run.host.apply([0] + AlertTests.attr("selection", "many", at: run.id)
                               + AlertTests.attr("view-order", "1", at: run.id) + listen("gesture", at: run.id))
                for modifiers: NSEvent.ModifierFlags in [.command, .shift] {
                    try run.beginEdit(0, 0)
                    try run.wait()
                    try run.draft("finished")
                    AlertTests.events.removeAll()
                    let table = run.box.table
                    let point = table.convert(NSPoint(x: table.rect(ofRow: 1).midX, y: table.rect(ofRow: 1).midY), to: nil)
                    let click = try require(NSEvent.mouseEvent(
                        with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: 0,
                        windowNumber: run.host.primaryWindow.window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 0), "Could not create a click.")
                    table.mouseDown(with: click)
                    try run.wait()
                    try check(AlertTests.events.first?.handler == run.fieldID(0, 0) && AlertTests.events.count > 1,
                              "The click on a row overtook the edit that it ended: \(AlertTests.events.map(\.handler)).")
                }
            }
        },
        // The table is sorted by the text that is edited. Its turn moves the
        // clicked row and names a new order.
        Case("ListColumnsModelTests.clickedRowIsFoundAfterTheEditMovesIt") { try clickedRowIsFoundAfterTheEditMovesIt() },
        Case("ListColumnsModelTests.clickedRowIsFoundAfterTheEditMovesTheTable") {
            var moved = false
            for lines in [nil, "above", "below"] {
                try withRun(editing: true, fillers: 12) { run in
                    run.host.primaryWindow.window.styleMask = [.borderless]
                    run.host.apply([0] + listen("select", at: run.editRowID(0)) + listen("select", at: run.editRowID(1)))
                    try run.beginEdit(0, 0)
                    try run.wait()
                    try run.draft("saved")
                    AlertTests.events.removeAll()
                    let table = run.box.table
                    let row = try require(run.box.rowModel.index(of: run.host.node(run.editRowID(1))), "No row.")
                    let point = table.convert(NSPoint(x: table.rect(ofRow: row).minX + 4, y: table.rect(ofRow: row).midY), to: nil)
                    let number = run.host.primaryWindow.window.windowNumber
                    func event(_ type: NSEvent.EventType) throws -> NSEvent {
                        try require(NSEvent.mouseEvent(
                            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: number, context: nil,
                            eventNumber: 1, clickCount: 1, pressure: 0), "No click.")
                    }
                    NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                    // Lines appear beside the table. The window can grow with
                    // them, and then only those below it move the table.
                    var status: [UInt8] = []
                    if let lines {
                        for id: UInt32 in [900, 902] {
                            status += AlertTests.elem("ui-text", id, in: 0) + AlertTests.text("Saved", id + 1, in: id)
                        }
                        if lines == "above" {
                            status.append(4)
                            Wire.putU32(&status, run.id)
                            Wire.putU32(&status, 0)
                        }
                    }
                    try withEditorReply(handler: run.fieldID(0, 0), commands: status) {
                        table.mouseDown(with: try event(.leftMouseDown))
                        try run.wait()
                    }
                    let now = table.row(at: table.convert(point, from: nil))
                    moved = moved || now != row
                    try check(AlertTests.events.map(\.node) == [run.fieldID(0, 0), run.editRowID(1)],
                              "The click on row \(row) reached another. The app saw \(AlertTests.events.map(\.node)), and row \(now) is under the pointer.")
                }
            }
            try check(moved, "No commit moved the table.")
        },
        Case("ListColumnsModelTests.clickOnARowThatTheEditRemovesLeavesATrace") {
            try withRun(editing: true) { run in
                run.host.apply([0] + listen("select", at: run.editRowID(1)))
                try run.beginEdit(0, 0)
                try run.wait()
                try run.draft("zebra")
                AlertTests.events.removeAll()
                let table = run.box.table
                let row = try require(run.box.rowModel.index(of: run.host.node(run.editRowID(1))), "No row.")
                let point = table.convert(NSPoint(x: table.rect(ofRow: row).minX + 4, y: table.rect(ofRow: row).midY), to: nil)
                let click = try require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: run.host.primaryWindow.window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 0), "No click.")
                let before = run.host.primaryWindow.work.inputIgnored
                try withEditorReply(handler: run.fieldID(0, 0), commands: AlertTests.remove(run.editRowID(1))) {
                    table.mouseDown(with: click)
                    try run.wait()
                }
                try check(AlertTests.events.map(\.node) == [run.fieldID(0, 0)], "The app saw \(AlertTests.events.map(\.node)).")
                try check(run.host.primaryWindow.work.inputIgnored == before + 1, "The click left no trace.")
            }
        },
        // A spec's select finds the row before the focus ends the edit, as a click does.
        Case("ListColumnsModelTests.selectStepPressesTheRowThatItSaw") {
            for leaves in [false, true] {
                try withRun(editing: true) { run in
                    let edited = run.editRowID(0), chosen = run.editRowID(1)
                    run.host.apply([0] + listen("select", at: edited) + listen("select", at: chosen))
                    let place = try require(run.box.rowModel.index(of: run.host.node(chosen)), "No row.")
                    try run.beginEdit(0, 0)
                    try run.wait()
                    try run.draft("zebra")
                    AlertTests.events.removeAll()
                    var reply = AlertTests.remove(chosen)
                    if !leaves {
                        reply = [4]
                        Wire.putU32(&reply, edited)
                        Wire.putU32(&reply, 0)
                    }
                    let before = run.host.primaryWindow.work.inputIgnored
                    try withEditorReply(handler: run.fieldID(0, 0), commands: reply) {
                        guard case .next = run.host.perform(.init(k: 1, verb: "select", fields: ["1", "list-row#", "\(place + 1)"])) else {
                            throw ItfProblem("The step could not select a row during an edit.")
                        }
                        try run.wait()
                    }
                    if !leaves { try check(run.box.rowModel.index(of: run.host.node(chosen)) == place - 1, "The edit did not move the row.") }
                    let seen = AlertTests.events.map(\.node)
                    try check(seen == (leaves ? [run.fieldID(0, 0)] : [run.fieldID(0, 0), chosen]), "The step pressed another row. The app saw \(seen).")
                    try check(run.host.primaryWindow.work.inputIgnored == before + (leaves ? 1 : 0), "A press on a row that left must leave a trace.")
                }
            }
        },
        Case("ListColumnsModelTests.deletedRowDropsDeferredScrollCommit") {
            try withRun(editing: true, windowed: true) { run in
                let field = try run.beginEdit(0, 0)
                try run.wait()
                try run.draft("deleted")
                run.box.scroll(toRow: 0)
                run.box.scroll(toRow: 149)
                try check(!field.editing, "Scrolling did not close the field.")
                run.host.apply([0] + AlertTests.remove(run.editRowID(0)))
                try run.wait()
                try run.checkEdits([])
                try check(AlertTests.events.map(\.handler) == [run.id], "The latest viewport was not reported once.")
            }
        },
        Case("ListColumnsModelTests.windowedRowMovePreservesDraft") {
            try withRun(editing: true, windowed: true) { run in
                let field = try run.beginEdit(1, 0)
                try run.wait()
                try run.draft("moved")
                try run.moveRows()
                try run.wait()
                try check(field.editor?.string == "moved" && run.box.table.row(for: field) == 1
                          && run.host.primaryWindow.focusResponder === field, "Refreshing a moved row lost its editor.")
                try run.checkEdits([])
                try run.press("Enter")
                try run.wait()
                try run.checkEdits([(1, 0, "moved")])
            }
        },
        Case("ListColumnsModelTests.tabFromLockedEditorInSameCell") {
            try tabInStack(removing: false)
        },
        Case("ListColumnsModelTests.tabFromRemovedEditorInSameCell") {
            try tabInStack(removing: true)
        },
        Case("ListColumnsModelTests.tabAfterRemovingSourceAndNeighbor") {
            for backward in [false, true] {
                try withRun(editing: true, editableRows: 4) { run in
                    // The commit removes both middle rows. The leading row
                    // also disappears on Tab, but stays on Shift-Tab.
                    let source = backward ? 2 : 1
                    let target = backward ? 0 : 3
                    try run.beginEdit(source, 1)
                    try run.draft("filtered")
                    var commands = AlertTests.remove(run.editRowID(1)) + AlertTests.remove(run.editRowID(2))
                    if !backward {
                        commands += AlertTests.remove(run.id + 1)
                        commands += AlertTests.remove(run.editRowID(0))
                    }
                    let id = run.fieldID(source, 1)
                    try withEditorReply(handler: id, commands: commands) {
                        try run.press(backward ? "shift+Tab" : "Tab")
                        try run.wait()
                        let field = try run.editField(target, backward ? 2 : 0)
                        try check(field.editing && field.editor === run.host.primaryWindow.window.firstResponder,
                                  "Tab missed the first surviving editor after the adjacent rows were removed.")
                        try check(AlertTests.events.map(\.handler) == [id], "Tab committed more than the source.")
                    }
                }
            }
        },
        Case("ListColumnsModelTests.tabAfterFilteredRowForward") {
            try tabAfterFiltering(backward: false)
        },
        Case("ListColumnsModelTests.tabAfterFilteredRowBackward") {
            try tabAfterFiltering(backward: true)
        },
        Case("ListColumnsModelTests.tabAfterFilteredRowRespectsRequestedFocus") {
            try tabAfterFiltering(backward: false, requestFocus: true)
        },
        Case("ListColumnsModelTests.tabRespectsExplicitFocusOnSameList") {
            try withRun(editing: true) { run in
                let source = try run.beginEdit(0, 0)
                try run.draft("keep table focus")
                var commands: [UInt8] = [18, 1]
                Wire.putU32(&commands, run.id)
                try withEditorReply(handler: run.fieldID(0, 0), commands: commands) {
                    try run.press("Tab")
                    try run.wait()
                    try run.checkEdits([(0, 0, "keep table focus")])
                    try check(!source.editing && run.host.primaryWindow.window.firstResponder === run.box.table,
                              "Tab opened another editor after the commit explicitly focused the table.")
                }
            }
        },
        Case("ListColumnsModelTests.rowDeletedWhileEditingTest") {
            try withRun(editing: true) { run in
                let field = try run.beginEdit(0, 0)
                try run.draft("new")
                run.host.apply([0] + AlertTests.remove(run.editRowID(0)))
                try run.wait()
                try run.checkEdits([])
                try check(!field.editing && field.currentEditor() == nil, "Deleting the row retained its editor.")
            }
        },
        Case("ListColumnsModelTests.engineWritesDuringEditTest") {
            try withRun(editing: true) { run in
                let field = try run.beginEdit(0, 0)
                try run.draft("new")
                run.write("latest", row: 0, column: 0)
                try check(field.editor?.string == "new", "The engine replaced the draft.")
                try run.press("Enter")
                try run.wait()
                try run.checkEdits([(0, 0, "new")])
                try check(field.stringValue == "latest", "Ending the edit did not show the held write.")
            }
        },
        Case("ListColumnsModelTests.escapeSendsNothingTest") {
            try withRun(editing: true) { run in
                let field = try run.beginEdit(0, 0)
                try run.draft("new")
                run.write("latest", row: 0, column: 0)
                try run.press("Escape")
                try run.wait()
                try run.checkEdits([])
                try check(field.stringValue == "latest" && !field.editing, "Escape did not restore the held write.")
            }
        },
        Case("ListColumnsModelTests.inlineEditCommandsAndLifecycle") {
            try withRun(editing: true) { run in
                let first = try run.beginEdit(0, 0)
                let editor = try require(first.editor, "The table did not install its editor.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try check(editor.hasMarkedText(), "The text system did not compose marked text.")
                for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
                                #selector(NSResponder.insertTab(_:))] {
                    try check(!first.control(first, textView: editor, doCommandBy: command) && first.editing,
                              "The edit command consumed marked text.")
                }
                editor.unmarkText()
                try run.draft("one")
                run.lock(0, 1)
                try run.press("Tab")
                try run.wait()
                let third = try run.editField(0, 2)
                try check(!first.editing && third.editing, "Tab did not skip a locked column.")
                try run.draft("two")
                try run.press("Tab")
                try run.wait()
                let next = try run.editField(1, 0)
                try check(next.editing, "Tab did not advance to the adjacent row.")
                try run.draft("three")
                try run.press("shift+Tab")
                try run.wait()
                try check(third.editing, "Shift-Tab did not return to the previous editable row.")
                try run.draft("four")
                try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "The table could not take focus.")
                try run.wait()
                let locked = try run.beginEdit(0, 0)
                try run.draft("five")
                run.lock(0, 0)
                try run.wait()
                try check(!locked.editing && locked.locked, "The locked cell kept editing.")
                _ = try run.beginEdit(1, 0)
                try run.draft("six")
                try run.reload()
                try run.wait()
                try run.checkEdits([(0, 0, "one"), (0, 2, "two"), (1, 0, "three"),
                                   (0, 2, "four"), (0, 0, "five"), (1, 0, "six")])
            }
        },
        Case("ListColumnsModelTests.selectedRowClickAndReturn", process: .own) {
            try withRun(editing: true) { run in
                let window = run.host.primaryWindow.window
                let table = run.box.table
                let row = run.editRowID(0)
                run.host.apply([0] + AlertTests.attr("selected", "true", at: row))
                try check(window.makeFirstResponder(table), "The table could not take focus.")
                let first = try run.editField(0, 0)
                try run.press("Enter")
                try check(first.editing && AlertTests.events.isEmpty, "Return activated the row rather than opening its editor.")
                try check(!run.host.primaryWindow.keyViewLoop().contains { $0 === first },
                          "The table editor became an ordinary Tab stop.")
                try run.press("Escape")

                @MainActor func click(_ count: Int) throws {
                    let rect = first.bounds
                    let point = first.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                    @MainActor func event(_ type: NSEvent.EventType) throws -> NSEvent {
                        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: HostClock.seconds(HostClock.now()),
                                                       windowNumber: window.windowNumber, context: nil,
                                                       eventNumber: count, clickCount: count, pressure: 0),
                                    "Could not create a click on the selected label.")
                    }
                    NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                    table.mouseDown(with: try event(.leftMouseDown))
                }

                try click(1)
                try check(!first.editing, "A single click opened the editor before the double-click interval.")
                try click(2)
                try check(AlertTests.events.last?.handler == row + 400_000 && !first.editing, "A double-click did not activate the selected row.")
                let start = HostClock.now()
                let interval = NSEvent.doubleClickInterval + 0.02
                try MainLoop.wait {
                    HostClock.seconds(HostClock.elapsed(from: start, to: HostClock.now())) >= interval
                }
                try check(!first.editing, "The first half of a double-click started a delayed edit.")
                try click(1)
                try MainLoop.wait { first.editing }
                try run.press("Escape")
            }
        },
        Case("ListColumnsModelTests.nativeStandaloneTabAndEdit") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-text-field", 10, in: 0)
                for id: UInt32 in [20, 30] {
                    batch += AlertTests.elem("ui-editable-text", id, in: 0)
                    batch += AlertTests.attr("value", "Title", at: id)
                    batch += listen("commit", at: id)
                }
                batch += AlertTests.attr("editing", "locked", at: 30)
                batch += AlertTests.elem("ui-text-field", 40, in: 0)
                host.apply(batch)
                let owner = host.primaryWindow
                let window = owner.window
                window.makeKeyAndOrderFront(nil)
                defer { window.orderOut(nil) }
                let field = try require(host.node(20).view as? EditableLabel, "Missing standalone label.")
                let locked = try require(host.node(30).view as? EditableLabel, "Missing locked label.")
                let before = try require(host.node(10).view, "Missing previous field.")
                let after = try require(host.node(40).view, "Missing next field.")
                try check(owner.keyViewLoop().contains { $0 === field } && !owner.keyViewLoop().contains { $0 === locked },
                          "Only the unlocked label belongs in the native key loop.")

                @MainActor func key(_ name: String, modifiers: NSEvent.ModifierFlags = []) throws {
                    let spec = Keymap.specKey(name, flags: Menus.keyFlags(modifiers))
                    let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                             timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                             characters: spec.characters, charactersIgnoringModifiers: spec.ignoringModifiers,
                                                             isARepeat: false, keyCode: spec.keyCode ?? UInt16.max),
                                            "Could not create a native key for the label.")
                    window.sendEvent(event)
                }

                try check(window.makeFirstResponder(before), "Could not focus the previous native field.")
                try key("Tab")
                try check(window.firstResponder === field && !field.editing && field.focusRingType == .exterior,
                          "Tab did not give the idle label visible focus.")
                try check(field.focusRingMaskBounds == field.bounds, "The focus ring did not enclose the label.")
                let accessibility = try AccessibilityProbe.element(field).get()
                try check(accessibility == #"(text-field :value "Title" :focused #t)"#,
                          "The focused label exposed \(accessibility).")
                try key("Tab")
                try check(owner.focusResponder === after && !field.editing, "Tab from the idle label did not skip the locked label.")
                try key("Tab", modifiers: [.shift])
                try check(window.firstResponder === field && !field.editing, "Shift-Tab did not return to the idle label.")
                try key("Enter")
                let editor = try require(field.editor, "Return did not open the native field editor.")
                try check(window.firstResponder === editor, "Editing did not focus the field editor.")
                field.replaceDraft(with: "cancelled", range: NSRange(location: 0, length: editor.string.utf16.count))
                try key("Escape")
                try check(window.firstResponder === field && !field.editing && field.stringValue == "Title",
                          "Escape did not discard the draft and return focus to the label.")
                try key("Enter")
                let next = try require(field.editor, "Return did not reopen the editor.")
                field.replaceDraft(with: "saved", range: NSRange(location: 0, length: next.string.utf16.count))
                try key("Tab")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(owner.focusResponder === after && !field.editing, "Tab did not leave the editor and skip the locked label.")
                try check(AlertTests.events == [QueuedEvent(node: 20, handler: 20, payload: Array("saved".utf8))],
                          "Escape or Tab emitted an incorrect edit event.")
                try key("Tab", modifiers: [.shift])
                try check(window.firstResponder === field && !field.editing, "Shift-Tab did not return to the idle label.")
            }
        },
        Case("ListColumnsModelTests.drivenTabAfterStandaloneCancel") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-text-field", 10, in: 0)
                batch += AlertTests.elem("ui-editable-text", 20, in: 0)
                batch += AlertTests.attr("value", "Title", at: 20)
                batch += listen("commit", at: 20)
                batch += AlertTests.elem("ui-button", 30, in: 0) + AlertTests.text("Remove", 31, in: 30)
                host.apply(batch)
                let owner = host.primaryWindow
                owner.window.orderFrontRegardless()
                defer { owner.window.orderOut(nil) }
                let field = try require(host.node(20).view as? EditableLabel, "Missing standalone label.")
                let button = try require(host.node(30).view, "Missing next button.")

                @MainActor func press(_ key: String) throws {
                    if case .failed(let reason) = host.press(key) { throw ItfProblem(reason) }
                }

                try check(owner.setFocus(host.node(10).view), "Could not focus the preceding field.")
                try press("Tab")
                try check(owner.focusResponder === field && !field.editing, "Tab did not focus the idle label.")
                try press("Enter")
                try check(field.editor != nil, "Return did not open the editor.")
                try press("x")
                try press("Escape")
                try check(owner.focusResponder === field && !field.editing && field.stringValue == "Title",
                          "Escape did not restore the label with focus.")
                try press("Tab")
                try check(owner.focusResponder === button, "Tab did not follow the driven loop to the next button.")
                try press("shift+Tab")
                try check(owner.focusResponder === field && !field.editing, "Shift-Tab did not return to the idle label.")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(AlertTests.events.isEmpty, "Escape emitted a commit.")
            }
        },
        Case("ListColumnsModelTests.editSpecUsesStandaloneFieldEditor") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply([0] + AlertTests.elem("ui-editable-text", 10, in: 0) + listen("commit", at: 10))
                host.primaryWindow.window.makeKeyAndOrderFront(nil)
                defer { host.primaryWindow.window.orderOut(nil) }
                @MainActor func edit(_ label: String, _ draft: String, cancel: Bool = false) throws {
                    let args = ["1", "editable-text", label, draft] + (cancel ? ["cancel"] : [])
                    guard case .next = host.perform(SpecSteps.Line(k: 1, verb: "edit", fields: args)) else {
                        throw ItfProblem("The edit spec could not edit the standalone label.")
                    }
                    try MainLoop.wait { host.pending.posted == 0 }
                }
                try edit("", "new")
                let committed = QueuedEvent(node: 10, handler: 10, payload: Array("new".utf8))
                try check(AlertTests.events == [committed], "Editing the blank label did not emit one commit.")
                host.apply([0] + AlertTests.attr("value", "new", at: 10))
                try edit("new", "", cancel: true)
                try edit("new", "new")
                try check(AlertTests.events == [committed], "Cancelling or retaining the original title emitted a commit.")
                try edit("new", "")
                try check(AlertTests.events == [committed, QueuedEvent(node: 10, handler: 10, payload: [])],
                          "Removing all text did not commit an empty value.")
            }
        },
        Case("ListColumnsModelTests.theBackgroundIsThereDuringAnEdit") { try theBackgroundIsThereDuringAnEdit() },
        Case("ListColumnsModelTests.aLabelHasTheUsualCaretAfterATintedField") { try aLabelHasTheUsualCaretAfterATintedField() },
        Case("ListColumnsModelTests.theTintIsThatOfOneLabel") { try theTintIsThatOfOneLabel() },
        Case("ListColumnsModelTests.aNewColorKeepsTheEdit") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply([0] + AlertTests.elem("ui-editable-text", 10, in: 0) + AlertTests.attr("value", "Tea", at: 10) + AlertTests.attr("color", "red", at: 10) + listen("commit", at: 10))
                try check(host.primaryWindow.focus(host.node(10)), "The label did not open.")
                let field = try require(host.node(10).view as? EditableLabel, "Missing label.")
                let editor = try require(field.editor, "The label has no editor."), undo = try require(editor.undoManager, "The editor has no undo manager.")
                editor.insertText("Green ", replacementRange: NSRange(location: 0, length: 0))
                try MainLoop.wait { undo.groupingLevel == 0 }
                editor.setSelectedRange(NSRange(location: 2, length: 1))
                host.apply([0] + AlertTests.attr("color", "blue", at: 10))
                try check(field.textColor == .systemBlue && field.editor === editor && editor.string == "Green Tea" && editor.selectedRange() == NSRange(location: 2, length: 1),
                          "After a new colour the editor has \(editor.string) with \(editor.selectedRange()) selected.")
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 9, length: 0))
                host.apply([0] + AlertTests.attr("color", "red", at: 10))
                try check(editor.markedRange() == NSRange(location: 9, length: 1) && editor.string == "Green Teaに", "A new colour ended a composition: \(editor.string), \(editor.markedRange()).")
                editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.unmarkText()
                try MainLoop.wait { undo.groupingLevel == 0 }
                while editor.string != "Tea", undo.canUndo { undo.undo() }
                try check(editor.string == "Tea" && undo.canRedo && AlertTests.events.isEmpty, "After undoing the editor has \(editor.string), and the app heard \(AlertTests.events.count) edits.")
            }
        },
        Case("ListColumnsModelTests.disabledLabelKeepsTheEditedText") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply([0] + AlertTests.elem("ui-editable-text", 10, in: 0) + listen("commit", at: 10))
                try check(host.primaryWindow.focus(host.node(10)), "The label did not open.")
                let field = try require(host.node(10).view as? EditableLabel, "Missing label.")
                field.replaceDraft(with: "Tea", range: NSRange(location: 0, length: 0))
                host.apply([0] + AlertTests.attr("enabled", "false", at: 10))
                try MainLoop.wait { host.pending.posted == 0 }
                try check(AlertTests.events == [QueuedEvent(node: 10, handler: 10, payload: Array("Tea".utf8))] && !field.editing && !field.isEnabled,
                          "The app heard \(AlertTests.events.count) edits of the label that it disabled.")
            }
        },
    ]

    private static func theBackgroundIsThereDuringAnEdit() throws {
        for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.primaryWindow.window.appearance = NSAppearance(named: name)
                var batch: [UInt8] = [0] + AlertTests.elem("ui-editable-text", 10, in: 0) + listen("commit", at: 10)
                for (attr, value) in [("value", "Tea"), ("width", "fixed:200"), ("background", "adaptive:D0FFD0:104010")] { batch += AlertTests.attr(attr, value, at: 10) }
                host.apply(batch)
                host.sync()
                let field = try require(host.node(10).view as? EditableLabel, "Missing label.")
                /// The colour at the end of the label, where there is no text.
                @MainActor func behind() throws -> NSColor {
                    let picture = try require(field.bitmapImageRepForCachingDisplay(in: field.bounds), "No picture.")
                    field.cacheDisplay(in: field.bounds, to: picture)
                    return try require(picture.colorAt(x: picture.pixelsWide - 12, y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB), "No colour.")
                }
                try check(behind().alphaComponent == 0, "The label has a background before the edit.")
                try check(host.primaryWindow.focus(host.node(10)), "The label did not open.")
                let editor = try require(field.editor, "The label has no editor."), shown = try behind()
                let isGreen = shown.greenComponent > shown.redComponent + 0.1, isDark = shown.greenComponent < 0.5
                try check(shown.alphaComponent == 1 && isGreen && isDark == dark, "During an edit the background is \(shown).")
                editor.insertText("Green", replacementRange: NSRange(location: 0, length: 3))
                field.end()
                try check(behind().alphaComponent == 0, "The label has a background after the edit.")
            }
        }
    }

    /// A window has one editor for the tinted field and for the label with a background of its own.
    private static func aLabelHasTheUsualCaretAfterATintedField() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-vstack", 9, in: 0)
            batch += AlertTests.elem("ui-editable-text", 10, in: 9) + AlertTests.elem("ui-text-field", 20, in: 9)
            batch += AlertTests.attr("value", "Tea", at: 10) + AlertTests.attr("background", "teal", at: 10)
            batch += AlertTests.attr("label", "Field", at: 20) + AlertTests.attr("tint", "purple", at: 20)
            host.apply(batch)
            host.sync()
            let label = try require(host.node(10).view as? EditableLabel, "Missing label.")
            let field = try require(host.node(20).view as? NSTextField, "Missing field.")
            for _ in 0..<2 {
                try check(host.primaryWindow.focus(host.node(20)), "The field took no focus.")
                let tinted = try require(field.currentEditor() as? NSTextView, "The field has no editor.")
                try check(tinted.insertionPointColor == .systemPurple, "The caret of the field is \(tinted.insertionPointColor as Any).")
                try check(host.primaryWindow.focus(host.node(10)), "The label did not open.")
                let editor = try require(label.editor, "The label has no editor.")
                let selection = editor.selectedTextAttributes[.backgroundColor] as? NSColor
                try check(label.drawsBackground && label.backgroundColor == .systemTeal, "The edited label has not its background.")
                try check(editor.insertionPointColor == .textInsertionPointColor && selection == .selectedTextBackgroundColor, "The label has the caret of the field.")
                label.end()
            }
        }
    }

    /// The caret and the selection of a label with a tint, also after a new tint, and of the label after it.
    private static func theTintIsThatOfOneLabel() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-vstack", 9, in: 0)
            for id in [10, 20] as [UInt32] { batch += AlertTests.elem("ui-editable-text", id, in: 9) + AlertTests.attr("value", "Tea", at: id) }
            host.apply(batch + AlertTests.attr("tint", "purple", at: 10))
            host.sync()
            let tinted = try require(host.node(10).view as? EditableLabel, "Missing label.")
            let plain = try require(host.node(20).view as? EditableLabel, "Missing label.")
            for cancelled in [false, true] {
                try check(host.primaryWindow.focus(host.node(10)), "The label did not open.")
                let editor = try require(tinted.editor, "The label has no editor.")
                try check(editor.insertionPointColor == .systemPurple && editor.selectedTextAttributes[.backgroundColor] as? NSColor != .selectedTextBackgroundColor, "The edit has not the tint.")
                host.apply([0] + AlertTests.attr("tint", "teal", at: 10))
                try check(tinted.editor === editor && editor.insertionPointColor == .systemTeal, "The edit has not the new tint.")
                host.apply([0] + AlertTests.attr("tint", "purple", at: 10))
                tinted.end(cancelled: cancelled)
                try check(host.primaryWindow.focus(host.node(20)), "The usual label did not open.")
                let usual = try require(plain.editor, "The usual label has no editor.")
                try check(usual.insertionPointColor == .textInsertionPointColor && usual.selectedTextAttributes[.backgroundColor] as? NSColor == .selectedTextBackgroundColor, "The tint stayed for the next label.")
                plain.end()
            }
        }
    }

    private static let columnCases: [Case] = [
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
        Case("ListColumnsModelTests.savedLayoutKeepsEngineSort") {
            try withRun { run in
                let original = try mount(run.host, id: 100, schema: 0, name: run.name, sort: "ascending:c2")
                original.table.moveColumn(2, toColumn: 0)
                run.host.apply([0] + AlertTests.remove(100))

                let next = try mount(run.host, id: 200, schema: 0, name: run.name, sort: "descending:c0")
                try check(next.displayedColumnKeys == ["c2", "c0", "c1"] && next.table.sortDescriptors.count == 1 &&
                          next.displayedSort?.key == "c0" && next.displayedSort?.direction == "descending",
                          "A restored layout overrode the engine's sort or lost the column order.")
                try check(AlertTests.events.isEmpty, "Restoring a saved layout echoed a sort event.")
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
        Case("ListColumnsModelTests.layoutGoesToLocalStorage") {
            try withRun { run in
                let key = LocalStorage.listColumnsPrefix + run.name
                let box = try mount(run.host, id: 200, schema: 0, name: run.name)
                box.table.moveColumn(2, toColumn: 0)
                try check(LocalStorage.current.get(key)?.contains("c2") == true, "The list did not save its columns.")
                // AppKit saves under names of its own, which a spec would share with the app.
                let names = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasSuffix(run.name) }
                try check(names.isEmpty, "A list saved its columns under \(names).")
            }
        },
        Case("ListColumnsModelTests.damagedLayoutIsIgnored") {
            try withRun { run in
                let key = LocalStorage.listColumnsPrefix + run.name
                let damaged = ["c2", "c2\twide", "c2\tnan", "c2\tinf", "c2\t-90", "c2\t90\t90", "\t90", "gone\t90", "\n\n\t\n"]
                var id: UInt32 = 200
                for text in damaged {
                    LocalStorage.current.set(key, text)
                    let box = try mount(run.host, id: id, schema: 0, name: run.name)
                    try check(box.displayedColumnKeys == ["c0", "c1", "c2"] && box.table.tableColumns.map(\.width) == [80, 85, 90],
                              "\(Host.quote(text)) changed the declared columns.")
                    run.host.apply([0] + AlertTests.remove(id))
                    id += 10
                }
                // A line that can be read still counts beside one that cannot.
                LocalStorage.current.set(key, "c2\t120\nc0\tnan")
                let box = try mount(run.host, id: id, schema: 0, name: run.name)
                try check(box.displayedColumnKeys == ["c2", "c0", "c1"] && box.table.tableColumns.map(\.width) == [120, 80, 85],
                          "A damaged line cost the column that was saved beside it.")
            }
        },
        Case("ListColumnsModelTests.byteDistinctKeys") {
            try AlertTests.withHost { host in
                let name = "roc-list-columns-test-\(UUID())"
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
        Case("ListColumnsModelTests.combiningName") {
            try AlertTests.withHost { host in
                let name = "\u{0301}roc-test-\(UUID())"
                let box = try mount(host, id: 10, schema: 0, name: name)
                box.table.moveColumn(2, toColumn: 0)
                host.apply([0] + AlertTests.remove(10))
                try check(try mount(host, id: 20, schema: 0, name: name).displayedColumnKeys == ["c2", "c0", "c1"],
                          "A name that begins with a combining mark lost its layout.")
            }
        },
        Case("ListColumnsModelTests.wrappedRowUsesAndReleasesItsNativeAnchor") { try wrappedRowAnchor() },
        Case("ListColumnsModelTests.rowIsAsTallAsItsTallestCell") { try rowIsAsTallAsItsTallestCell() },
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

    /// The taller cell can be in any column.
    private static func rowIsAsTallAsItsTallestCell() throws {
        for tall in [16, 17] as [UInt32] {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-list", 10, in: 0)
                batch += AlertTests.attr("columns", "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\n"
                                         + "city\t110\t40\t180\tleading\tresizable\tunsortable\tCity", at: 10)
                batch += AlertTests.attr("height", "fixed:200", at: 10)
                batch += AlertTests.elem("ui-row", 15, in: 10)
                for cell in [16, 17] as [UInt32] {
                    batch += AlertTests.elem("ui-box", cell, in: 15) + AlertTests.attr("width", "fixed:20", at: cell)
                        + AlertTests.attr("height", cell == tall ? "fixed:40" : "fixed:10", at: cell)
                }
                host.apply(batch)
                let box = try require(host.node(10).view as? ListBox, "Missing table.")
                box.table.layoutSubtreeIfNeeded()
                _ = try require(box.table.rowView(atRow: 0, makeIfNecessary: true), "Missing native row.")
                box.table.layoutSubtreeIfNeeded()
                let row = box.table.rect(ofRow: 0).height, cell = host.node(tall).view?.frame.height ?? 0
                try check(row >= 48 && cell == 40, "The row is \(row) points high, and its tallest cell \(cell).")
            }
        }
    }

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
                              empty: Bool = false, editing: Bool = false, windowed: Bool = false, fillers: Int = 0,
                              stacked: Bool = false, editableRows: Int = 2) throws -> ListBox {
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
        if windowed {
            batch += AlertTests.attr("window-start", "0", at: id)
            batch += AlertTests.attr("view-rows", "150", at: id)
            batch += listen("window", at: id)
        }
        if editing {
            batch += AlertTests.attr("height", "fixed:130", at: id)
            for row in 0..<editableRows {
                let target = Run.editRowID(row, list: id)
                batch += AlertTests.elem("ui-row", target, in: id)
                batch += listen("select", at: target)
                batch += listen("activate", at: target, handler: target + 400_000)
                for key in keys {
                    let field = target + UInt32(key) + 1
                    if stacked && row == 0 && key == 0 {
                        let stack = field + 70_000
                        batch += AlertTests.elem("ui-vstack", stack, in: target)
                        for label in [field, field + 60_000] {
                            batch += AlertTests.elem("ui-editable-text", label, in: stack)
                            batch += AlertTests.attr("value", "original", at: label)
                            batch += listen("commit", at: label)
                        }
                    } else {
                        batch += AlertTests.elem("ui-editable-text", field, in: target)
                        batch += AlertTests.attr("value", "original", at: field)
                        batch += listen("commit", at: field)
                    }
                }
            }
            // Only a list that scrolls or fills its window needs these.
            for row in 0..<fillers {
                let target = Run.editRowID(row + editableRows, list: id)
                batch += AlertTests.elem("ui-row", target, in: id)
                for key in keys {
                    let field = target + UInt32(key) + 1
                    batch += AlertTests.elem("ui-text", field, in: target)
                    batch += AlertTests.text("filler", field + 50_000, in: field)
                }
            }
        }
        host.apply(batch)
        return try require(host.node(id).view as? ListBox, "No native list for column replay.")
    }

    private static func tabInStack(removing: Bool) throws {
        for backward in [false, true] {
            try withRun(editing: true, stacked: true) { run in
                let first = run.fieldID(0, 0)
                let second = first + 60_000
                let source = backward ? second : first
                let target = backward ? first : second
                try check(run.host.primaryWindow.focus(run.host.node(source)), "Could not open the source editor.")
                try run.draft("changed")
                let commands = removing ? AlertTests.remove(source) : AlertTests.attr("editing", "locked", at: source)
                try withEditorReply(handler: source, commands: commands) {
                    try run.press(backward ? "shift+Tab" : "Tab")
                    try run.wait()
                    let field = try require(run.host.node(target).view as? EditableLabel, "No neighboring label.")
                    try check(field.editing && field.editor === run.host.primaryWindow.window.firstResponder,
                              "Tab skipped the remaining unlocked editor in the same cell.")
                    try check(AlertTests.events.map(\.handler) == [source], "Tab did not commit the source once.")
                }
            }
        }
    }

    private static func tabAfterFiltering(backward: Bool, requestFocus: Bool = false) throws {
        try withRun(editing: true) { run in
            let source = backward ? 1 : 0
            let target = backward ? 0 : 1
            let outside: UInt32 = 20
            run.host.apply([0] + AlertTests.elem("ui-text-field", outside, in: 0))
            run.lock(target, backward ? 2 : 0)
            try run.beginEdit(source, 1)
            try run.draft("filtered")
            // The leading row also leaves the filter, shifting the
            // surviving editor away from the source's old row index.
            var commands = AlertTests.remove(run.id + 1) + AlertTests.remove(run.editRowID(source))
            if requestFocus {
                commands += [18, 1]
                Wire.putU32(&commands, outside)
            }
            try withEditorReply(handler: run.fieldID(source, 1), commands: commands) {
                try run.press(backward ? "shift+Tab" : "Tab")
                try run.wait()
                try run.checkEdits([(source, 1, "filtered")])
                try check(run.host.nodes[run.editRowID(source)] == nil, "The commit reply did not filter out the source row.")
                let owner = run.host.primaryWindow
                if requestFocus {
                    try check(owner.focusResponder === run.host.node(outside).view,
                              "Tab replaced the focus explicitly requested by the commit.")
                } else {
                    let field = try run.editField(target, 1)
                    try check(field.editing && field.editor === owner.window.firstResponder,
                              "Tab did not open the next unlocked editor after the source row was filtered out.")
                }
            }
        }
    }

    private static func listen(_ event: String, at id: UInt32, handler: UInt32? = nil) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler ?? id)
        Wire.putStr(&bytes, event)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    private static var editorReply: (handler: UInt32, commands: RocList)?

    private static func clickedRowIsFoundAfterTheEditMovesIt() throws {
        for modifiers: NSEvent.ModifierFlags in [.command, .shift, []] {
            try withRun(editing: true) { run in
                let edited = run.editRowID(0), clicked = run.editRowID(1)
                var setup: [UInt8] = [0]
                setup += AlertTests.attr("selection", "many", at: run.id)
                setup += AlertTests.attr("view-order", "1", at: run.id)
                setup += listen("gesture", at: run.id)
                run.host.apply(setup)
                let last = try require(run.box.rowModel.rows.last?.id, "The list has no rows.")
                try run.beginEdit(0, 0)
                try run.wait()
                try run.draft("zebra")
                AlertTests.events.removeAll()
                let table = run.box.table
                let hit = try require(run.box.rowModel.index(of: run.host.node(clicked)), "The clicked row is not in the list.")
                let point = table.convert(NSPoint(x: table.rect(ofRow: hit).midX, y: table.rect(ofRow: hit).midY), to: nil)
                let click = try require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: run.host.primaryWindow.window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 0), "Could not create a click.")
                // Move the edited row behind the last one.
                var move: [UInt8] = [4]
                Wire.putU32(&move, edited)
                Wire.putU32(&move, 0)
                try withEditorReply(handler: run.fieldID(0, 0), commands: move + AlertTests.attr("view-order", "2", at: run.id)) {
                    table.mouseDown(with: click)
                    try run.wait()
                }
                let place = try require(run.box.rowModel.index(of: run.host.node(clicked)), "The clicked row left.")
                try check(place == hit - 1 && last != edited, "The commit did not move the clicked row.")
                let events = AlertTests.events
                try check(events.map(\.handler).first == run.fieldID(0, 0) && events.count == 2, "The app saw \(events.map(\.handler)).")
                let words = String(decoding: events[1].payload, as: UTF8.self).split(separator: " ")
                try check(events[1].handler == run.id && words[1] == "2" && words.last == "\(place)",
                          "The click named a row of the old order: \(words).")
            }
        }
    }

    private static func withEditorReply(handler: UInt32, commands: [UInt8], _ run: () throws -> Void) rethrows {
        var stub = HostSplitTests.mountStub()
        let reply = RocList.ownedBytes([0] + commands)
        defer {
            editorReply = nil
            reply.releaseBytes()
            stub.keys.releaseBytes()
        }
        editorReply = (handler, reply)
        stub.eventCommands = { _, handler, _, out in
            MainActor.assumeIsolated {
                guard let reply = ListColumnsModelTests.editorReply, reply.handler == handler else { return }
                ListColumnsModelTests.editorReply = nil
                out.pointee = reply.commands
            }
        }
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                AlertTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        try run()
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
        let editing: Bool
        let fillers: Int
        weak var activeField: EditableLabel?
        var editBaseline = ""

        init(_ host: Host, editing: Bool, windowed: Bool = false, fillers: Int = 0, stacked: Bool = false, editableRows: Int = 2) throws {
            self.host = host
            self.editing = editing
            self.fillers = fillers
            box = try mount(host, id: id, schema: 0, editing: editing, windowed: windowed, fillers: fillers, stacked: stacked, editableRows: editableRows)
            if editing {
                host.primaryWindow.window.makeKeyAndOrderFront(nil)
                host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
                box.table.layoutSubtreeIfNeeded()
            }
        }

        static func editRowID(_ row: Int, list: UInt32) -> UInt32 { list * 1_000 + 10 * UInt32(row) }

        func editRowID(_ row: Int) -> UInt32 { Self.editRowID(row, list: id) }

        func fieldID(_ row: Int, _ column: Int) -> UInt32 { editRowID(row) + UInt32(column) + 1 }

        func editField(_ row: Int, _ column: Int) throws -> EditableLabel {
            try require(host.node(fieldID(row, column)).view as? EditableLabel, "The editable cell is not realized.")
        }

        @discardableResult func beginEdit(_ row: Int, _ column: Int) throws -> EditableLabel {
            let node = host.node(fieldID(row, column))
            let focused = host.primaryWindow.focus(node)
            let list = box.table
            let field = try editField(row, column)
            try check(focused, "The cell could not open for editing at logical cell \(row), \(column); "
                      + "AppKit reported \(list.row(for: field)), \(list.column(for: field)), "
                      + "attached: \(field.window != nil), viewport: \(list.visibleRect).")

            try check(field.editor === host.primaryWindow.window.firstResponder, "The active native editor does not own focus.")
            activeField = field
            editBaseline = field.value
            return field
        }

        func draft(_ text: String) throws {
            let field = try require(host.primaryWindow.focusResponder as? EditableLabel, "No active editable label.")
            let editor = try require(field.editor, "No active text editor.")
            field.replaceDraft(with: text, range: NSRange(location: 0, length: editor.string.utf16.count))
        }

        func write(_ text: String, row: Int, column: Int) {
            host.apply([0] + AlertTests.attr("value", text, at: fieldID(row, column)))
        }

        func lock(_ row: Int, _ column: Int) {
            host.apply([0] + AlertTests.attr("editing", "locked", at: fieldID(row, column)))
        }

        func press(_ chord: String) throws {
            guard case .delivered = host.press(chord) else { throw ItfProblem("Could not press \(chord).") }
        }

        func wait() throws { try MainLoop.wait { self.host.pending.posted == 0 } }

        func moveRows(and more: [UInt8] = []) throws {
            let first = try require(box.rowModel.node(at: 1)?.id, "No first editable row.")
            let second = try require(box.rowModel.node(at: 2)?.id, "No second editable row.")
            var batch: [UInt8] = [0, 4]
            Wire.putU32(&batch, second)
            Wire.putU32(&batch, first)
            host.apply(batch + more)
        }

        func reload() throws {
            var batch: [UInt8] = [0]
            // The 65th patch triggers a full native reload. Remove the
            // temporary rows in the same batch to preserve the final order.
            for row in 0...RowModel.bulkLimit {
                let temp = UInt32(300_000 + row)
                batch += AlertTests.elem("ui-row", temp, in: id)
                batch += AlertTests.remove(temp)
            }
            host.apply(batch)
        }

        private var editEvents: [QueuedEvent] {
            AlertTests.events.filter { (editRowID(0)..<editRowID(2)).contains($0.node) }
        }

        func checkEdits(_ expected: [(Int, Int, String)]) throws {
            let events = expected.map { row, column, text in
                let target = fieldID(row, column)
                return QueuedEvent(node: target, handler: target, payload: Array(text.utf8))
            }
            try check(editEvents == events, "Cell editing delivered the wrong commit events.")
        }

        func performEditor(_ action: String, picks: [String: ItfValue]) throws -> Bool {
            let row = picks["editRow"]?.int ?? 0
            let column = picks["editColumn"]?.int ?? 0
            let text = if case .text(let value) = picks["text"] { value } else { "" }
            switch action {
            case "beginEdit": try beginEdit(row, column)
            case "typeDraft": try draft(text)
            case "engineWritesValue": write(text, row: row, column: column)
            case "engineLocksCell": lock(row, column)
            case "engineMovesRow": try moveRows()
            case "engineRemovesRow": host.apply([0] + AlertTests.remove(editRowID(row)))
            case "commit": try press("Enter")
            case "cancel": try press("Escape")
            case "rowLeavesWindow": box.scroll(toRow: box.rowCount - 1)
            case "reload": try reload()
            default: return false
            }
            try wait()
            return true
        }

        func verifyEditor(_ expected: ItfValue) throws {
            guard case .record(let edits) = expected,
                  case .list(let rows) = edits["rows"], case .list(let cells) = edits["cells"],
                  case .list(let endings) = edits["endings"] else {
                throw ItfProblem("Missing editor state.")
            }
            let actual = box.rowModel.rows.compactMap { node -> ItfValue? in
                guard let id = node.id, (editRowID(0)..<editRowID(2)).contains(id) else { return nil }
                return .int(Int((id - editRowID(0)) / 10))
            }
            try check(actual == rows, "Editable rows diverged.")
            for cell in cells {
                guard case .record(let data) = cell, let row = data["rowKey"]?.int, let column = data["colKey"]?.int,
                      case .text(let value) = data["value"] else { throw ItfProblem("Malformed editor cell.") }
                let node = host.node(fieldID(row, column))
                let field = node.view as? EditableLabel
                let lock = data["locked"] == .bool(true)
                try check((node.attrs["editing"] == "locked") == lock && (field == nil || field?.locked == lock),
                          "Editing mode diverged.")
                if field?.editing != true {
                    try check(node.attrs["value"] == value && (field == nil || field?.stringValue == value),
                              "The idle cell did not display its authoritative value.")
                }
            }
            let draft = activeField?.editor?.string
            if case .variant("Editing", .record(let expectedDraft)) = edits["editor"],
               let row = expectedDraft["rowKey"]?.int, let column = expectedDraft["colKey"]?.int {
                let field = try editField(row, column)
                try check(field === activeField, "The edit moved to a different field.")
                try check(draft.map(ItfValue.text) == expectedDraft["draft"],
                          "The editor draft was \(String(describing: draft)).")
                try check(.text(editBaseline) == expectedDraft["baseline"], "The editor's baseline changed.")
                if case .variant("Held", .text(let value)) = edits["heldWrite"] {
                    try check(field.value == value, "Holding an engine write lost its value.")
                }
            } else {
                try check(draft == nil, "An ended edit left its native editor open.")
            }
            let commits = try endings.compactMap { value -> (Int, Int, String)? in
                guard case .record(let ending) = value, ending["committed"] == .bool(true) else { return nil }
                guard case .record(let edit) = ending["edit"], let row = edit["rowKey"]?.int,
                      let column = edit["colKey"]?.int, case .text(let draft) = edit["draft"] else {
                    throw ItfProblem("Malformed ending.")
                }
                return (row, column, draft)
            }
            try checkEdits(commits)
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
            box = try mount(host, id: id, schema: schema, name: name, editing: editing, fillers: fillers)
            box.savedColumnsKey = nil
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
                // The commit of an open edit comes first.
                let sent = AlertTests.events.dropFirst(before)
                try check(sent.last == event && sent.filter { $0.handler == event.handler }.count == 1,
                          "The sort callback did not send one exact request.")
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
            let reports = AlertTests.events.filter { $0.handler == $0.node + 100 }
                .map { observedSort(String(decoding: $0.payload, as: UTF8.self), separator: " ") }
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

    /// A list with a window holds more rows than it shows.
    private static func withRun(editing: Bool = false, windowed: Bool = false, fillers: Int? = nil, stacked: Bool = false,
                                editableRows: Int = 2, _ verify: (Run) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: !editing, nativeKeys: editing) { host in
            let run = try Run(host, editing: editing, windowed: windowed, fillers: fillers ?? (windowed ? 30 : 0),
                              stacked: stacked, editableRows: editableRows)
            defer {
                if editing { host.primaryWindow.window.orderOut(nil) }
            }
            try verify(run)
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try withRun(editing: true, fillers: 12) { run in
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, let expected = envelope["state"] else {
                    throw ItfProblem("Missing list column state.")
                }
                do {
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected.description,
                                                   observed: try run.observe(), stopped: true).description))
                    func pick(_ names: String...) -> Int? { names.lazy.compactMap { step.picks[$0]?.int }.first }
                    let first = pick("from", "index", "schema", "key", "sortKey") ?? 0
                    let second = pick("destination", "points") ?? (step.picks["ascending"] == .bool(true) ? 1 : 0)
                    if try !run.performEditor(step.action, picks: step.picks) {
                        try run.perform(step.action, first, second)
                        try run.wait()
                    }
                    guard case .record(var fields) = expected, let edits = fields.removeValue(forKey: "edits") else {
                        throw ItfProblem("Missing list editor state.")
                    }
                    try check(try run.observe() == .record(fields), "Columns differ after \(step.action).")
                    try run.verifyEditor(edits)
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected.description, observed: try run.observe())
                }
            }
        }
        return trace.states.count - 1
    }
}
