import AppKit
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum WindowSyncTests {
    private final class ResizeWindow: NSWindow {
        var onResize: (() -> Void)?

        override func setContentSize(_ size: NSSize) {
            super.setContentSize(size)
            let callback = onResize
            onResize = nil
            callback?()
        }
    }

    private static func element(_ name: String, id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, 0, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    private static func text(_ value: String) -> [UInt8] {
        var bytes: [UInt8] = [10]
        for id: UInt32 in [20, 1, 0] { Wire.putU32(&bytes, id) }
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func attribute(_ name: String, _ value: String) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, 1)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func query(_ db: SqliteLibrary, _ sql: String) throws -> String? {
        let statement = try db.prepare(sql)
        return try statement.step() ? statement.text(0) : nil
    }

    private static func rowsBuiltInLayoutCountOnce() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let recording = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
        defer { recording.writer.stop() }
        try AlertTests.withHost { host in
            let window = host.primaryWindow
            host.observation = ObserveTick(recording, window: window.observationID)
            defer { host.observation = nil }
            // A row with two labels, each with one attribute.
            func name(_ value: String, into bytes: inout [UInt8]) {
                bytes.append(0)
                Wire.putStr(&bytes, "")
                Wire.putStr(&bytes, value)
            }
            var template: [UInt8] = [1]
            name("ui-row", into: &template)
            template += [0, 0, 2]
            for _ in 0..<2 {
                template.append(1)
                name("ui-text", into: &template)
                template += [0, 1]
                name("color", into: &template)
                Wire.putStr(&template, "label")
                template.append(0)
            }
            template.append(0)
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 10, in: 0)
            batch.append(7)
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, UInt32(template.count))
            batch += template
            for row: UInt32 in [100, 101] {
                batch.append(1)
                for field in [row, 10, 0, 1] { Wire.putU32(&batch, field) }
            }
            host.apply(batch, layout: false)
            let row = host.node(100)
            try check(row.lazy != nil, "The list did not defer its row.")
            try check(window.syncChanges.changed == 3, "The turn changed the list and two rows, not \(window.syncChanges.changed) nodes.")

            let update = window.beginSyncWork()
            host.materialize(row)
            try check(update.changes.changed == 5, "Building a row of three nodes should add its two labels: \(update.changes.changed).")
            host.recordNodeWrite(row.children[0])
            host.materialize(row)
            try check(update.changes.changed == 5, "A node built and then changed in one update counted twice.")
            _ = window.endSyncWork(update)
            try check(window.syncChanges.changed == 0, "The next update would pay for rows that this one built.")

            // Between updates, as while scrolling, the next one pays.
            host.materialize(host.node(101))
            // The row itself counted when it was inserted.
            try check(window.syncChanges.changed == 2, "A row built between updates adds its two labels to the next one, not \(window.syncChanges.changed) nodes.")
        }
    }

    static let cases: [Case] = [
        Case("WindowSyncTests.recordsPathsThroughSplit") {
            let root = Node(.element("ui-vstack"))
            let split = Node(.element("ui-split"))
            let field = Node(.element("ui-text-field"))
            root.append(split)
            split.append(field)
            defer { split.removeAllChildren(); root.removeAllChildren() }
            var changes = SyncChanges()
            changes.write(field)
            changes.changeChildren(of: split)
            try check(changes.paths == ["ui-vstack/ui-split/ui-text-field", "ui-vstack/ui-split"],
                      "A split and its nested controls should keep their full capture paths.")
        },
        Case("WindowSyncTests.recordsAlertPaths") {
            let root = Node(.element("ui-vstack"))
            let alert = Node(.element("ui-alert"))
            let button = Node(.element("ui-alert-button"))
            root.append(alert)
            alert.append(button)
            defer { alert.removeAllChildren(); root.removeAllChildren() }
            var changes = SyncChanges()
            changes.write(button)
            changes.changeChildren(of: alert)
            try check(changes.paths == ["ui-vstack/ui-alert/ui-alert-button", "ui-vstack/ui-alert"],
                      "A viewless alert and its buttons should keep their full capture paths.")
        },
        Case("WindowSyncTests.recordsWindowElementPaths") {
            for path in [
                "ui-vstack/ui-sheet/ui-text-field",
                "ui-vstack/ui-popover/ui-popover-anchor/ui-button",
                "ui-vstack/ui-popover/ui-text",
                "ui-vstack/ui-color-well",
                "ui-vstack/ui-level",
                "ui-vstack/ui-stepper",
                "ui-vstack/ui-dock-tile",
                "ui-list/ui-context-menu/ui-menu/ui-menu-item",
                "ui-menu-button/ui-menu/ui-menu-item",
                "ui-window/ui-vstack/ui-sheet/ui-text-field",
                "ui-windows/ui-window/ui-text",
                "ui-windows/ui-window/ui-sheet/ui-text-field",
            ] {
                let nodes = path.split(separator: "/").map { Node(.element(String($0))) }
                for (parent, child) in zip(nodes, nodes.dropFirst()) { parent.append(child) }
                defer { for node in nodes { node.removeAllChildren() } }
                var changes = SyncChanges()
                changes.write(nodes[nodes.count - 1])
                try check(changes.paths == [path], "Lost the capture path \(path).")
            }
        },
        Case("WindowSyncTests.recordsPathsThroughFormGrid") {
            let root = Node(.element("ui-vstack"))
            let grid = Node(.element("ui-form-grid"))
            let row = Node(.element("ui-form-row"))
            let field = Node(.element("ui-text-field"))
            root.append(grid)
            grid.append(row)
            row.append(field)
            defer { row.removeAllChildren(); grid.removeAllChildren(); root.removeAllChildren() }
            var changes = SyncChanges()
            changes.write(field)
            changes.changeChildren(of: row)
            changes.changeChildren(of: grid)
            try check(changes.paths == ["ui-vstack/ui-form-grid/ui-form-row/ui-text-field",
                                        "ui-vstack/ui-form-grid/ui-form-row", "ui-vstack/ui-form-grid"],
                      "Record a grid, its viewless row and the row's field in the capture paths.")
        },
        Case("WindowSyncTests.recordsPathsThroughFlows") {
            let grid = Node(.element("ui-grid"))
            let wrap = Node(.element("ui-wrap"))
            let field = Node(.element("ui-text-field"))
            grid.append(wrap)
            wrap.append(field)
            defer { wrap.removeAllChildren(); grid.removeAllChildren() }
            var changes = SyncChanges()
            changes.write(field)
            changes.changeChildren(of: wrap)
            try check(changes.paths == ["ui-grid/ui-wrap/ui-text-field", "ui-grid/ui-wrap"],
                      "Flows and their nested controls should keep their full capture paths.")
        },
        Case("WindowSyncTests.measuresOnlyThePopoverAnchorInThePage") {
            for scrollInAnchor in [false, true] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }

                let scrollParent: UInt32 = scrollInAnchor ? 2 : 1
                let textParent: UInt32 = scrollInAnchor ? 1 : 2
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-popover", 1, in: 0)
                batch += AlertTests.elem("ui-popover-anchor", 2, in: 1)
                batch += AlertTests.elem("ui-scroll", 3, in: scrollParent)
                batch += AlertTests.attr("axis", "horizontal", at: 3)
                batch += AlertTests.attr("opening-width", "140", at: 3)
                batch += AlertTests.elem("ui-text", 4, in: textParent)
                batch += AlertTests.text("Label", 5, in: 4)
                host.apply(batch)

                let scroll = try require(host.node(3).view as? ScrollBox, "The scroll area was not realized.")
                try check(host.primaryWindow.flexible == scrollInAnchor && scroll.settled == scrollInAnchor,
                          "Only the anchor branch should contribute to the page's opening layout.")
            }
        },
        Case("WindowSyncTests.recyclesPopoverAndRetainsTileSheet") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }

            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-tiles", 1, in: 0)
            batch += AlertTests.elem("ui-tile", 2, in: 1)
            batch += AlertTests.elem("ui-popover", 3, in: 2)
            batch += AlertTests.attr("presentation", "presented", at: 3)
            batch += AlertTests.elem("ui-popover-anchor", 4, in: 3)
            batch += AlertTests.elem("ui-button", 5, in: 4)
            batch += AlertTests.elem("ui-text", 6, in: 3)
            batch += AlertTests.elem("ui-sheet", 7, in: 2)
            batch += AlertTests.elem("ui-text", 8, in: 7)
            host.apply(batch, layout: false)

            let tile = host.node(2)
            let popover = host.node(3)
            let anchor = host.node(5)
            let sheetBody = host.node(8)
            let sheetView = try require(sheetBody.view, "A sheet must realize even in a deferred tile.")
            try check(tile.view == nil && anchor.view == nil, "An offscreen tile realized native views.")

            host.realize(tile)
            let original = try require(host.primaryWindow.popover(popover), "Realization skipped the viewless popover.")
            let anchorView = try require(anchor.view, "Realization skipped the popover's anchor.")
            host.releaseTileViews(tile)
            try check(tile.view == nil && anchor.view == nil && sheetBody.view === sheetView,
                      "Tile recycling should release the tile and keep the separate sheet's views.")
            try check(host.primaryWindow.popover(popover) == nil && !original.alive,
                      "Tile recycling kept the original popover presentation.")

            host.realize(tile)
            let replacement = try require(host.primaryWindow.popover(popover), "Realization did not restore the popover.")
            try check(replacement !== original && anchor.view != nil && anchor.view !== anchorView
                      && sheetBody.view === sheetView, "The realized tile has stale views or presentation.")
        },
        // Taking each view of a page out of the others costs as much as making it.
        Case("WindowSyncTests.removedViewsLeaveTogether") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            weak var gone: NSView?
            try autoreleasepool {
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-vstack", 1, in: 0)
                batch += AlertTests.elem("ui-vstack", 2, in: 1)
                batch += AlertTests.elem("ui-box", 3, in: 2)
                batch += AlertTests.elem("ui-button", 4, in: 3)
                batch += AlertTests.elem("ui-text", 5, in: 1)
                host.apply(batch)
                let page = try require(host.node(1).view, "The page has no view.")
                let part = try require(host.node(2).view, "The part has no view.")
                let button = try require(host.node(4).view, "The button has no view.")
                let text = host.node(5).view
                gone = button
                let removed = host.primaryWindow.work[.viewRemove]
                host.apply([0] + AlertTests.remove(2))
                try check(part.superview == nil && button.window == nil && button.isDescendant(of: part),
                          "A removed part did not leave in one piece.")
                try check(text?.superview === page && host.byView[ObjectIdentifier(button)] == nil, "The wrong views left with the part.")
                try check(host.primaryWindow.work[.viewRemove] == removed + 3, "The views of the part were not all counted.")
            }
            try check(gone == nil, "A removed view stayed alive.")
        },
        // A list builds a row's nodes while an update lays it out.
        Case("WindowSyncTests.rowsBuiltInLayoutCountOnce") { try rowsBuiltInLayoutCountOnce() },
        Case("WindowSyncTests.emptyBatchFlushesDeferredAttribute") {
            _ = NSApplication.shared
            let window = ResizeWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700),
                                      styleMask: [.titled], backing: .buffered, defer: true)
            let host = HostSplitTests.makeHost(window: window)
            defer { host.stop() }
            host.timed(.mount) { [0] + element("ui-text", id: 1) + text("Label") }
            host.timed(layout: false) { [0] + attribute("font-size", "23") }
            try check(host.dirty.isEmpty && host.primaryWindow.relayout, "Expected deferred window measurement alone.")
            host.timed { [] }
            try check(!host.primaryWindow.relayout, "An unobserved empty batch skipped deferred measurement.")
            let work = host.primaryWindow.work
            try check(work[.rocTurn] == 3 && work[.viewCreate] == 2 && work[.layoutPass] == 2
                      && work[.fittingSize] == 2 && work.liveViews == 2, "Unobserved work was not counted.")
            host.stop()
            try check(host.primaryWindow.work[.viewRemove] == 2 && host.primaryWindow.work.liveViews == 0,
                      "Teardown did not remove the mounted views from the running count.")
        },
        Case("WindowSyncTests.recordsDelayedMountAndNestedPaint") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }

            let names = ["ui-text", "ui-button", "ui-checkbox", "ui-divider", "ui-spacer",
                         "ui-hstack", "ui-vstack", "ui-row", "ui-overlay"]
            let elements = names.enumerated().flatMap { element($0.element, id: UInt32($0.offset + 1)) }
            let payload = text("Private label 🐑")
            let paint = attribute("color", "label") + attribute("color", "secondary-label")
            let clear: [UInt8] = [6, 0, 0, 0, 0, 0, 0, 0, 0]
            let event = QueuedEvent(node: 1, handler: 7, payload: [])

            for detail in [Settings.Observation.Detail.summary, .standard, .full] {
                let destination = directory.appendingPathComponent("\(detail.rawValue).db").path
                let recording = try Observe(options: .init(detail: detail, lossless: true, destination: destination),
                                            onFailure: { print($0) }, onLimit: {})
                defer { recording.writer.stop() }
                _ = NSApplication.shared
                let window = ResizeWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700),
                                          styleMask: [.titled], backing: .buffered, defer: true)
                let host = HostSplitTests.makeHost(window: window)
                defer { host.stop() }
                let tick = ObserveTick(recording, window: host.primaryWindow.observationID)
                host.observation = tick
                defer { host.observation = nil }
                window.onResize = { [weak host] in host?.timed(event: event) { [0] + paint } }

                host.timed(.mount, layout: false) { [0] + elements + payload }
                host.timed(event: event) { [] }
                host.timed(event: event) { [0] + clear }
                tick.finish()
                try check(recording.writer.stop() == .complete, "Recording failed.")

                let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
                for (sql, expected) in [
                    ("SELECT COUNT(*) FROM syncs", "3"),
                    ("SELECT COUNT(*) FROM syncs WHERE is_mount=1 AND full_sync=1 AND turns=2 AND command_bytes=\(1 + elements.count + payload.count) AND changed=10 AND structure=2 AND removed=0 AND arrange_ns>0 AND layout_ns>0", "1"),
                    ("SELECT COUNT(*) FROM syncs WHERE is_mount=0 AND full_sync=0 AND turns=1 AND command_bytes=\(1 + paint.count) AND changed=1 AND structure=0 AND removed=0 AND arrange_ns=0 AND layout_ns=0 AND changed_paths='ui-vstack/ui-text'", "1"),
                    ("SELECT COUNT(*) FROM syncs WHERE is_mount=0 AND full_sync=1 AND turns=1 AND command_bytes=\(1 + clear.count) AND changed=0 AND structure=1 AND removed=10", "1"),
                    ("SELECT count FROM sync_work JOIN syncs ON sync_id=id WHERE is_mount=1 AND op='view-create'", "10"),
                    ("SELECT count FROM sync_work JOIN syncs ON sync_id=id WHERE is_mount=1 AND op='roc-turn'", "2"),
                    ("SELECT count FROM sync_work JOIN syncs ON sync_id=id WHERE is_mount=1 AND op='window-resize'", "1"),
                    ("SELECT count FROM sync_work JOIN syncs ON sync_id=id WHERE is_mount=1 AND op='command-bytes'", "\(1 + elements.count + payload.count)"),
                    ("SELECT group_concat(entry) FROM (SELECT op || '=' || count AS entry FROM sync_work JOIN syncs ON sync_id=id WHERE full_sync=0 ORDER BY op)", "attr-apply=2,command-bytes=\(1 + paint.count),roc-turn=1"),
                    ("SELECT count FROM sync_work JOIN syncs ON sync_id=id WHERE is_mount=0 AND full_sync=1 AND op='view-remove'", "9"),
                    ("SELECT rows_recorded=(SELECT COUNT(*) FROM sync_work) FROM measurement_status WHERE family='sync_work' AND status='complete' AND required_detail='summary'", "1"),
                    ("SELECT COUNT(*) FROM commands", detail == .full ? "4" : "0"),
                    ("SELECT COUNT(*) FROM commands JOIN turns ON turns.id=commands.turn_id WHERE opcode=8 AND count=9 AND bytes=\(elements.count) AND turns.kind='mount' AND coalesced=1", detail == .full ? "1" : "0"),
                    ("SELECT COUNT(*) FROM commands JOIN turns ON turns.id=commands.turn_id WHERE opcode=9 AND count=2 AND bytes=\(paint.count) AND turns.command_bytes=\(1 + paint.count)", detail == .full ? "1" : "0"),
                ] {
                    try check(try query(db, sql) == expected, "Unexpected \(detail) result from \(sql).")
                }
                let pathString = try require(try query(db, "SELECT changed_paths FROM syncs WHERE is_mount=1"), "No mount paths.")
                let paths = pathString.split(separator: "\n").map(String.init)
                let allowed = Set(["ui-vstack"] + names.map { "ui-vstack/\($0)" })
                try check(paths.count == 8 && Set(paths).count == 8 && paths.allSatisfy(allowed.contains),
                          "Mount paths did not use eight distinct UI vocabulary paths.")
                try check(try query(db, "PRAGMA foreign_key_check") == nil, "Orphaned capture rows.")
            }
        },
        Case("WindowSyncTests.recordsAppKitWorkWithItsChange") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()

            let recording = try Observe(options: .init(detail: .summary, lossless: true,
                                                       destination: directory.appendingPathComponent("layout.db").path),
                                        onFailure: { print($0) }, onLimit: {})
            defer { recording.writer.stop() }
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            let tick = ObserveTick(recording, window: host.primaryWindow.observationID)
            host.observation = tick
            defer { host.observation = nil }
            let event = QueuedEvent(node: 1, handler: 7, payload: [])
            let steps = SpecSteps("roc-spec 1")
            /// What `expect-work` compares for a step that runs `body`.
            @MainActor func step(_ body: () -> Void) -> WorkCounters {
                let before = host.specWork(steps)
                body()
                return WorkCounters.delta(from: before, to: host.specWork(steps))
            }

            let setup = host.primaryWindow.work
            host.timed(.mount) { [0] + element("ui-text", id: 1) + text("Label") }
            let unowned = LayoutCounts.unowned
            let changed = step { host.timed(event: event) { [0] + attribute("font-size", "23") } }
            let deferred = step { host.timed(layout: false, event: event) { [0] + attribute("font-size", "11") } }
            // AppKit asks for sizes while no turn or update runs.
            let idle = step { for _ in 0..<3 { host.node(1).view?.invalidateIntrinsicContentSize() } }
            let later = step { host.timed(event: event) { [0] + element("ui-button", id: 2) } }
            try check(changed.sizeRequest > 0 && deferred.sizeRequest > 0 && idle.sizeRequest == 3,
                      "The steps asked for \(changed.sizeRequest), \(deferred.sizeRequest) and \(idle.sizeRequest) sizes.")
            try check(LayoutCounts.unowned == unowned, "\(LayoutCounts.unowned - unowned) calls from new views counted for no window.")
            tick.finish()
            try check(recording.writer.stop() == .complete, "Recording failed.")

            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            for op in WorkBudget.layout {
                let updates = "SELECT group_concat(n) FROM (SELECT COALESCE(count,0) AS n FROM syncs LEFT JOIN sync_work ON sync_id=id AND op='\(op.name)' WHERE is_mount=0 ORDER BY id)"
                let recorded = try query(db, updates)
                try check(recorded == "\(changed[op]),\(deferred[op] + later[op])",
                          "The steps counted \(changed[op]), \(deferred[op]) and \(later[op]) of \(op.name), but the updates recorded \(recorded ?? "none").")
            }
            for (sql, expected) in [
                // Setting the window up is idle work too: no turn has run yet.
                ("SELECT SUM(count) FROM idle_work WHERE op='size-request' AND window_id=\(host.primaryWindow.observationID) AND end_ns<(SELECT end_ns FROM syncs WHERE is_mount=1)", String(setup.sizeRequest)),
                ("SELECT SUM(count) FROM idle_work WHERE op='size-request' AND window_id=\(host.primaryWindow.observationID) AND end_ns>(SELECT end_ns FROM syncs WHERE is_mount=1)", "3"),
                // Every request has the view that asked.
                ("SELECT (SELECT SUM(count) FROM size_requests WHERE sync_id IS NOT NULL)=(SELECT SUM(count) FROM sync_work WHERE op='size-request')", "1"),
                ("SELECT (SELECT SUM(count) FROM size_requests WHERE sync_id IS NULL)=(SELECT SUM(count) FROM idle_work WHERE op='size-request')", "1"),
                ("SELECT count FROM size_requests WHERE sync_id IS NULL AND path LIKE '%ui-text' AND view<>'' AND end_ns>(SELECT end_ns FROM syncs WHERE is_mount=1)", "3"),
                ("SELECT rows_recorded=(SELECT COUNT(*) FROM idle_work) FROM measurement_status WHERE family='idle_work' AND status='complete'", "1"),
            ] {
                let found = try query(db, sql)
                try check(found == expected, "Got \(found ?? "none") instead of \(expected) from \(sql).")
            }
        },
    ]
}
