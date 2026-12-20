import AppKit
import Foundation

@MainActor
enum RowWindowModelTests {
    static let model = "row_window"
    static let cases = [
        Case("RowWindowModelTests.scrollPastWindowTest") { try scrollPastWindow() },
        Case("RowWindowModelTests.filterShrinksUnderScrollTest") { try filterShrinksUnderScroll() },
        Case("RowWindowModelTests.staleWindowAnswerTest") { try staleWindowAnswer() },
        Case("RowWindowModelTests.refreshesExactlyTheStalePreparedRows") { try refreshesExactlyTheStalePreparedRows() },
        Case("RowWindowModelTests.bulkReloadTest") { try bulkReload() },
        Case("RowWindowModelTests.seededWalk") { try seededWalk() },
        Case("RowWindowModelTests.replacingSelectedSearchResult") { try replacingSelectedSearchResult() },
        Case("RowWindowModelTests.replacingSelectionAfterPlaceholder") { try replacingSelectionAfterPlaceholder() },
        Case("RowWindowModelTests.queuedSelectionFollowsOnlyTheSelectedRow") { try queuedSelectionFollowsOnlyTheSelectedRow() },
        Case("RowWindowModelTests.nativeViewport") { try nativeViewport() },
    ]

    @MainActor
    private final class Posts {
        var jobs: [@MainActor @Sendable () -> Void] = []

        func drain() {
            let submitted = jobs
            jobs.removeAll()
            for job in submitted { job() }
        }
    }

    @MainActor
    private final class Presenter: RowPresenter {
        var visible = 0..<0
        var selectedRow = -1
        var change: RowBatchChange = .none
        var request: RowWindow?
        var scan: [Int] = []
        var displayed: [Int: UInt32] = [:]
        var total = 0
        var measuringViewport = true

        func visibleRowRange() -> Range<Int> { measuringViewport ? visible : 0..<0 }
        func preparedRowRange() -> Range<Int> {
            guard !visible.isEmpty else { return 0..<0 }
            return max(visible.lowerBound - 4, 0)..<(visible.upperBound + 4)
        }
        func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool {
            scan.append(index)
            return displayed[index] != expected?.id
        }
        func applyRowChange(_ change: RowBatchChange, selecting index: Int?) {
            self.change = change
            visible = visible.clamped(to: 0..<total)
            selectedRow = index ?? (selectedRow < total ? selectedRow : -1)
        }
        func selectionTarget(for row: Node) -> Node? { row }
        func reportWindow(_ window: RowWindow?, for owner: Node) { request = window }
    }

    @MainActor
    private final class Run {
        let owner = Node(.element("ui-list"))
        let presenter = Presenter()
        let posts = Posts()
        let rowModel: RowModel
        var nextID: UInt32 = 1
        var delivered = -1
        var committed: [Node] = []
        var count = 0

        init() {
            rowModel = RowModel(presenter: presenter, post: { [posts] in posts.jobs.append($0) },
                                isActive: { _ in true })
        }

        deinit { MainActor.assumeIsolated { owner.removeAllChildren() } }

        func inserted(at index: Int, amount: Int) {
            let before = index < owner.children.count ? owner.children[index] : nil
            for _ in 0..<amount {
                let row = Node(.element("ui-row"))
                row.id = nextID
                nextID += 1
                owner.insert(row, before: before)
                rowModel.inserted(row, in: owner)
            }
        }

        func removed(at index: Int) {
            let row = owner.children[index]
            rowModel.removed(row)
            row.detach()
        }

        func moved(from: Int, to: Int) {
            let row = owner.children[from]
            row.detach()
            let remaining = owner.children
            owner.insert(row, before: to < remaining.count ? remaining[to] : nil)
            rowModel.moved(row, in: owner)
        }

        func clear() {
            owner.removeAllChildren()
            rowModel.cleared()
        }

        func engineWindow(_ start: Int) { rowModel.windowStart(start, owner: owner) }

        func engineCount(_ count: Int) {
            self.count = count
            rowModel.viewRows(count)
        }

        func finish() {
            presenter.total = rowModel.windowed ? count : owner.children.count
            rowModel.finish(owner)
            committed = rowModel.rows
        }

        func scroll(_ first: Int) {
            presenter.visible = (first..<(first + presenter.visible.count)).clamped(to: 0..<rowModel.total)
        }

        func resize(_ count: Int) {
            let first = presenter.visible.lowerBound
            presenter.visible = (first..<(first + count)).clamped(to: 0..<rowModel.total)
        }

        func select(_ row: Int) {
            presenter.selectedRow = row
            rowModel.selectionChanged()
            rowModel.selectPlaceholder(row) { [weak self] node in self?.delivered = Int(node.id ?? 0) }
        }

        func report() {
            rowModel.queueReport()
            posts.drain()
        }

        func mount() {
            engineWindow(0)
            engineCount(200)
            inserted(at: 0, amount: 65)
            finish()
        }

        func perform(_ action: String, picks: [String: ItfValue]) throws {
            var args = picks
            func get(_ name: String) throws -> Int {
                guard let value = args.removeValue(forKey: name)?.int else { throw ItfProblem("Missing \(name)") }
                return value
            }

            presenter.change = .none
            presenter.request = nil
            delivered = -1
            switch action {
            case "init", "begin": break
            case "inserted": inserted(at: try get("at"), amount: try get("amount"))
            case "removed": removed(at: try get("at"))
            case "moved": moved(from: try get("from"), to: try get("destination"))
            case "cleared": clear()
            case "finish":
                finish()
                // Deferred selection completes here; the trace's report
                // action owns the next viewport measurement.
                presenter.measuringViewport = false
                posts.drain()
                presenter.measuringViewport = true
            case "scroll": scroll(try get("first"))
            case "resize": resize(try get("count"))
            case "engineWindow": engineWindow(try get("start"))
            case "engineCount": engineCount(try get("total"))
            case "selectPlaceholder", "selectLoaded": select(try get("index"))
            case "report": report()
            default: throw ItfProblem("Unknown row action \(action)")
            }
            try check(args.isEmpty, "Unexpected picks in \(action).")
        }

        var observed: ItfValue {
            func window(_ value: RowWindow?) -> ItfValue {
                .record(["start": .int(value?.start ?? 0), "count": .int(value?.count ?? 0)])
            }
            let start = min(rowModel.start, rowModel.total)
            let batch: String
            switch presenter.change {
            case .none: batch = "none"
            case .patch: batch = "patch"
            case .reloadAll: batch = "reload"
            case .refreshRows: batch = "refresh"
            }
            return .record([
                "total": .int(rowModel.total), "windowed": .bool(rowModel.windowed),
                "rows": .list(committed.map { .int(Int($0.id ?? 0)) }),
                "children": .list(owner.children.map { .int(Int($0.id ?? 0)) }),
                "held": window(RowWindow(start: start, count: min(committed.count, rowModel.total - start))),
                "visible": window(RowWindow(start: presenter.visible.lowerBound, count: presenter.visible.count)),
                "asked": window(rowModel.asked), "request": window(presenter.request),
                "pending": .int(rowModel.pendingRow ?? -1), "selected": .int(presenter.selectedRow),
                "delivered": .int(delivered), "change": .text(batch),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let fields) = envelope["state"] else {
                    throw ItfProblem("Missing row model state")
                }
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: run.observed, stopped: true).description))
                try run.perform(step.action, picks: step.picks)
                if case .record(let actual) = run.observed {
                    for (key, value) in actual {
                        try check(fields[key] == value, "Row model field \(key) differs after \(step.action).")
                    }
                }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.observed)
            }
        }
        return trace.states.count - 1
    }

    private static func scrollPastWindow() throws {
        let run = Run()
        run.mount()
        run.scroll(65)
        run.resize(8)
        run.rowModel.queueReport()
        run.rowModel.queueReport()
        try check(run.posts.jobs.count == 1, "Viewport reports did not coalesce.")
        run.report()
        try check(run.presenter.request == RowWindow(start: 45, count: 48), "Wrong overscan.")
        run.report()
        try check(run.presenter.request == nil, "An identical request was sent twice.")
    }

    private static func filterShrinksUnderScroll() throws {
        let run = Run()
        run.mount()
        run.scroll(90)
        run.resize(8)
        run.select(90)
        try check(run.rowModel.pendingRow == 90, "A placeholder selection was lost.")
        run.engineCount(10)
        run.finish()
        guard case .reloadAll = run.presenter.change else { throw ItfProblem("Shrink did not reload.") }
        try check(run.rowModel.pendingRow == nil && run.rowModel.node(at: 10) == nil &&
                  run.rowModel.node(at: Int.min) == nil && run.presenter.visible.isEmpty, "Shrink left invalid rows.")
        run.clear()
        run.engineWindow(80)
        run.finish()
        run.report()
        try check(run.presenter.request == nil, "The report used a viewport outside the table.")
        run.scroll(0)
        run.resize(8)
        run.report()
        try check(run.presenter.request == RowWindow(start: 0, count: 10),
                  "A stale empty window prevented the filtered table from recovering.")
        run.engineWindow(0)
        run.inserted(at: 0, amount: 10)
        run.finish()
        try check(run.rowModel.node(at: 0) != nil && run.rowModel.node(at: 9) != nil,
                  "The new window did not populate the filtered table.")
        run.clear()
        run.finish()
        run.report()
        try check(run.presenter.request == nil, "An ordinary empty held window requested rows.")
        run.engineCount(0)
        run.finish()
        run.report()
        try check(run.presenter.request == nil && run.rowModel.node(at: 0) == nil, "An empty table reported rows.")
    }

    private static func staleWindowAnswer() throws {
        let run = Run()
        run.mount()
        run.scroll(65)
        run.resize(8)
        run.report()
        run.scroll(115)
        run.report()
        try check(run.presenter.request == RowWindow(start: 95, count: 48), "The later scroll request was lost.")
        run.engineWindow(45)
        run.finish()
        run.report()
        try check(run.presenter.request == nil, "A stale answer caused a duplicate request.")
    }

    private static func refreshesExactlyTheStalePreparedRows() throws {
        let run = Run()
        run.mount()
        run.scroll(63)
        run.resize(2)
        run.presenter.displayed = [58: 100, 59: 60, 60: 100, 61: 62, 62: 63,
                                   63: 64, 64: 65, 65: 100, 69: 100]
        run.finish()
        guard case .refreshRows(let rows) = run.presenter.change else {
            throw ItfProblem("An unchanged row count should only refresh stale prepared rows.")
        }
        var expected = IndexSet(integer: 60)
        expected.insert(65)
        try check(rows == expected && run.presenter.scan == Array(59..<69),
                  "A window refresh must redraw exactly its stale prepared rows.")
    }

    private static func bulkReload() throws {
        let run = Run()
        run.inserted(at: 0, amount: 64)
        run.finish()
        guard case .patch(let patches) = run.presenter.change else { throw ItfProblem("64 edits should patch.") }
        try check(patches == (0..<64).map(RowPatchOp.insert), "A patch lost edits or used the wrong indices.")
        run.inserted(at: 0, amount: 65)
        run.finish()
        guard case .reloadAll = run.presenter.change else { throw ItfProblem("65 edits should reload.") }
        try check(run.rowModel.rows.count == 129, "The reload lost rows.")
    }

    private static func seededWalk() throws {
        let run = Run()
        run.engineWindow(0)
        run.engineCount(200_000)
        run.inserted(at: 0, amount: 100)
        run.finish()
        var seed: UInt64 = 1
        for _ in 0..<400 {
            seed = seed &* 6364136223846793005 &+ 1
            let index = Int((seed >> 32) % 200_000)
            run.scroll(index)
            run.resize(8)
            run.report()
            guard let request = run.presenter.request else { continue }
            try check(request.start <= index && index < request.start + request.count &&
                      request.start + request.count <= 200_000, "The requested window missed the viewport.")
            run.select(index)
            run.clear()
            run.engineWindow(request.start)
            run.inserted(at: 0, amount: request.count)
            run.presenter.scan.removeAll()
            run.finish()
            run.posts.drain()
            try check(run.presenter.scan.count <= 16, "Window refresh scanned beyond the prepared rows.")
            try check(run.rowModel.node(at: index) != nil, "The answer did not provide the selected row.")
        }
    }

    private static func replacingSelectedSearchResult() throws {
        _ = NSApplication.shared
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let owner = Node(.element("ui-list"))
        host.makeView(owner)
        let box = try require(owner.view as? ListBox, "Missing native table.")
        box.frame = NSRect(x: 0, y: 0, width: 250, height: 120)
        host.primaryWindow.window.contentView?.addSubview(box)
        defer { owner.removeAllChildren(); box.removeFromSuperview() }

        let first = Node(.element("ui-row"))
        owner.append(first)
        box.rowModel.windowStart(0, owner: owner)
        box.rowModel.viewRows(1)
        box.rowModel.finish(owner)
        box.select(row: 0)
        box.rowModel.finish(owner)
        try check(box.selectedRow == 0, "An unchanged result lost its selection.")

        first.detach()
        let second = Node(.element("ui-row"))
        owner.append(second)
        box.rowModel.finish(owner)
        try check(box.selectedRow == -1, "A different search result inherited the selection.")
        box.select(row: 0)
        try check(box.selectedRow == 0, "The replacement result could not be selected.")
    }

    private static func replacingSelectionAfterPlaceholder() throws {
        _ = NSApplication.shared
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let owner = Node(.element("ui-list"))
        host.makeView(owner)
        let box = try require(owner.view as? ListBox, "Missing native table.")
        box.frame = NSRect(x: 0, y: 0, width: 250, height: 120)
        host.primaryWindow.window.contentView?.addSubview(box)
        defer { owner.removeAllChildren(); box.removeFromSuperview() }

        let first = Node(.element("ui-row"))
        first.id = 1
        owner.append(first)
        box.rowModel.windowStart(0, owner: owner)
        box.rowModel.viewRows(2)
        box.rowModel.finish(owner)
        box.select(row: 0)

        first.detach()
        let away = Node(.element("ui-row"))
        owner.append(away)
        box.rowModel.windowStart(1, owner: owner)
        box.rowModel.finish(owner)
        try check(box.selectedRow == 0 && box.rowModel.node(at: 0) == nil,
                  "Scrolling away cleared selection before the original row could return.")

        away.detach()
        owner.append(first)
        box.rowModel.windowStart(0, owner: owner)
        box.rowModel.finish(owner)
        try check(box.selectedRow == 0, "The same row lost selection after leaving the window.")

        first.detach()
        owner.append(away)
        box.rowModel.windowStart(1, owner: owner)
        box.rowModel.finish(owner)
        away.detach()
        let replacement = Node(.element("ui-row"))
        replacement.id = first.id
        owner.append(replacement)
        box.rowModel.windowStart(0, owner: owner)
        box.rowModel.finish(owner)
        try check(box.selectedRow == -1, "A replacement with a recycled ID inherited a placeholder's selection.")
        box.select(row: 0)
        try check(box.selectedRow == 0, "The replacement result could not be selected.")
    }

    private static func queuedSelectionFollowsOnlyTheSelectedRow() throws {
        let run = Run()
        run.mount()
        run.select(65)
        run.engineWindow(65)
        run.finish()
        run.posts.drain()
        try check(run.delivered == 1, "Selecting a placeholder did not dispatch when its row arrived.")

        run.delivered = -1
        run.select(130)
        run.engineWindow(130)
        run.finish()
        let queued = try require(run.rowModel.node(at: 130), "The selected placeholder did not load.")
        try check(run.rowModel.pendingRow == nil && run.delivered == -1, "The selection must be queued for delivery.")
        run.moved(from: 0, to: 1)
        run.engineCount(199)
        run.finish()
        try check(run.rowModel.node(at: 131) === queued && run.presenter.selectedRow == 131,
                  "Selection did not follow the moved row.")
        run.posts.drain()
        try check(run.delivered == 1, "The moved selection did not deliver to the same row.")

        run.delivered = -1
        run.select(0)
        run.engineWindow(0)
        run.finish()
        weak let removed = run.rowModel.node(at: 0)
        run.removed(at: 0)
        run.finish()
        try check(removed == nil, "Selection kept a detached row alive.")
        try check(run.presenter.selectedRow == -1, "A replacement row inherited the selection.")
        run.posts.drain()
        try check(run.delivered == -1, "Clearing selection left its previously posted handler active.")
    }

    private static func nativeViewport() throws {
        _ = NSApplication.shared
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let owner = Node(.element("ui-list"))
        host.makeView(owner)
        let box = try require(owner.view as? ListBox, "Missing native table.")
        box.frame = NSRect(x: 0, y: 0, width: 250, height: 120)
        host.primaryWindow.window.contentView?.addSubview(box)
        defer { owner.removeAllChildren(); box.removeFromSuperview() }

        let row = Node(.element("ui-row"))
        let wrapper = Node(.element("ui-hover"))
        wrapper.append(row)
        owner.append(wrapper)
        box.rowModel.inserted(wrapper, in: owner)
        box.rowModel.finish(owner)
        box.layoutSubtreeIfNeeded()
        let cell = try require(box.tableView(box.table, viewFor: nil, row: 0), "Missing wrapped row cell.")
        let content = try require(row.view, "The wrapped row was not realized.")
        try check(cell.subviews.first === content, "The wrapped row had no visible cell content.")
        let other = Node(.element("ui-row"))
        owner.insert(other, before: wrapper)
        box.rowModel.inserted(other, in: owner)
        wrapper.detach()
        owner.insert(wrapper, before: other)
        box.rowModel.moved(wrapper, in: owner)
        box.rowModel.removed(other)
        other.detach()
        box.rowModel.finish(owner)
        try check(box.rowCount == 1 && box.rowModel.node(at: 0) === wrapper, "AppKit did not apply the row patch.")
        box.select(row: 0)
        try check(box.selectedRow == 0, "AppKit selection did not reach the moved row.")
    }
}
