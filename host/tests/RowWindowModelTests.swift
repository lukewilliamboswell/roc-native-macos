import AppKit
import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost
import class RocHost.Picture

@MainActor
enum RowWindowModelTests {
    static let model = "row_window"
    static let cases: [Case] = [
        Case("RowWindowModelTests.editsPutEachRowInItsPlace") {
            // Rows from 0 on are old, and those from 100 on are new.
            var random: UInt64 = 7
            func next(_ below: Int) -> Int {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int(random >> 33) % below
            }
            for _ in 0..<300 {
                let before = Array(0..<next(12))
                var after: [Int] = []
                for row in before where next(4) > 0 { after.insert(row, at: next(3) == 0 ? next(after.count + 1) : after.count) }
                for new in 0..<next(5) { after.insert(100 + new, at: next(after.count + 1)) }
                let both = after.enumerated().filter { $0.element < 100 }.map { (from: $0.element, to: $0.offset) }
                let stay = RowOrder.rising(both.map(\.from)).map { both[$0] }
                let edits = RowOrder.edits(stay)
                var rows = before
                for edit in edits.reversed() {
                    rows.replaceSubrange(edit.at..<edit.at + edit.removed, with: repeatElement(-1, count: edit.inserted))
                }
                try check(stay.allSatisfy { rows.indices.contains($0.to) && rows[$0.to] == $0.from && RowOrder.place($0.from, after: edits) == $0.to
                              && RowOrder.nearest($0.from, after: edits) == $0.to },
                          "\(before) became \(rows) and not \(after), after \(edits).")
            }
        },
        Case("RowWindowModelTests.scrollPastWindowTest") { try scrollPastWindow() },
        Case("RowWindowModelTests.tilesComeBackWithTheirHeight") { try tilesComeBackWithTheirHeight() },
        Case("RowWindowModelTests.firstRequestAtTheTopTest") { try firstRequestAtTheTop() },
        Case("RowWindowModelTests.filterShrinksUnderScrollTest") { try filterShrinksUnderScroll() },
        Case("RowWindowModelTests.staleWindowAnswerTest") { try staleWindowAnswer() },
        Case("RowWindowModelTests.replacedAnswerIsAskedForAgain") { try replacedAnswerIsAskedForAgain() },
        Case("RowWindowModelTests.refreshesExactlyTheStalePreparedRows") { try refreshesExactlyTheStalePreparedRows() },
        Case("RowWindowModelTests.bulkReloadTest") { try bulkReload() },
        Case("RowWindowModelTests.seededWalk") { try seededWalk() },
        Case("RowWindowModelTests.queuedSelectionFollowsOnlyItsArrivedRow") { try queuedSelectionFollowsOnlyItsArrivedRow() },
        Case("RowWindowModelTests.nativeViewport") { try nativeViewport() },
        Case("RowWindowModelTests.widenChangesWindowTest") { try widenChangesWindow() },
        Case("RowWindowModelTests.recycleWhileWindowMovesTest") { try recycleWhileWindowMoves() },
        Case("RowWindowModelTests.eachTileGestureIsHeard") { try eachTileGestureIsHeard() },
        Case("RowWindowModelTests.clickedTileIsHeardAfterItMoves") { try clickedTileIsHeardAfterItMoves() },
        Case("RowWindowModelTests.modifiedTileClickAsksOnce") { try modifiedTileClickAsksOnce() },
        Case("RowWindowModelTests.slippedTileClickIsHeard") { try slippedTileClickIsHeard() },
        Case("RowWindowModelTests.keyLeavesAHeldPressAlone") { try keyLeavesAHeldPressAlone() },
        Case("RowWindowModelTests.tileThatCannotBeSelectedLeavesATrace") { try tileThatCannotBeSelectedLeavesATrace() },
        Case("RowWindowModelTests.tileClickIsHeardBeforeQuitAndClose") { try tileClickIsHeardBeforeQuitAndClose() },
        Case("RowWindowModelTests.returnActsAfterTheArrow") { try returnActsAfterTheArrow() },
        Case("RowWindowModelTests.emptySpaceDeselectsATileOutsideTheWindow") { try emptySpaceDeselectsATileOutsideTheWindow() },
        Case("RowWindowModelTests.recycledTileHearsThePointerLeave") { try recycledTileHearsThePointerLeave() },
        Case("RowWindowModelTests.tilesSelectionAndAccessibility") { try tilesSelectionAndAccessibility() },
        Case("RowWindowModelTests.tileEditDefersStructuralReload") { try tileEditDefersStructuralReload() },
        Case("RowWindowModelTests.scrollingTilesRecoversFocus") { try scrollingTilesRecoversFocus() },
        Case("RowWindowModelTests.scrollingTilesKeepsAHalfTypedToken") { try scrollingTilesKeepsAHalfTypedToken() },
        // A process looks its assets up in one directory, which it reads at startup.
        Case("RowWindowModelTests.pictureInATileComesBack",
             process: OwnProcess(environment: ["ROC_ASSETS": ElementKindTests.checkout.appendingPathComponent("tests/apps/assets/assets").path])) {
            try pictureInATileComesBack()
        },
        Case("RowWindowModelTests.invalidTileSize", fatalMessage: "ui-tiles: invalid tile-size 0 20") {
            try AlertTests.withHost { host in _ = try mountTiles(host, size: "0 20") }
        },
        Case("RowWindowModelTests.malformedTileSize", fatalMessage: "ui-tiles: invalid tile-size 20  20") {
            try AlertTests.withHost { host in _ = try mountTiles(host, size: "20  20") }
        },
    ]

    @MainActor
    private final class Posts {
        var jobs: [@MainActor @Sendable () -> Void] = []

        /// The gestures whose wait ended. They run before any posted work.
        var gestures: [@MainActor @Sendable () -> Void] = []

        func runGestures() {
            let released = gestures
            gestures.removeAll()
            for gesture in released { gesture() }
        }

        func drain() {
            runGestures()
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
        var ignored = 0

        func visibleRowRange() -> Range<Int> { visible }
        func rowsWithViews() -> IndexSet {
            guard !visible.isEmpty else { return [] }
            return IndexSet(integersIn: max(visible.lowerBound - 4, 0)..<(visible.upperBound + 4))
        }
        func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool {
            scan.append(index)
            return displayed[index] != expected?.id
        }
        let allowsMultipleSelection = false
        func applyRowChange(_ change: RowBatchChange, selecting indexes: IndexSet) {
            self.change = change
            visible = visible.clamped(to: 0..<total)
            selectedRow = indexes.first ?? -1
        }
        func selectionWord(for row: Node) -> String? { row.attrs["selected"] }
        func selectionTarget(for row: Node) -> Node? { row }
        func reportWindow(_ window: RowWindow?, for owner: Node) { request = window }
        func ignoreWaitingGesture() { ignored += 1 }
        var posts: Posts?
        /// `TurnQueue` keeps a step until it has run.
        private var places: [InputStep] = []
        func keepPlace(_ gesture: @escaping @MainActor @Sendable () -> Void) -> InputStep? {
            let step = InputStep(waits: true, gesture)
            places.append(step)
            return step
        }
        func release(_ step: InputStep) {
            places.removeAll { $0 == step }
            posts?.gestures.append(step.body)
        }
    }

    @MainActor
    private final class Run {
        let owner = Node(.element("ui-list"))
        let presenter = Presenter()
        let posts = Posts()
        lazy var rowModel = makeModel()
        private var tiles = false
        private var perLine = 1
        private var topLine = 0
        private var shownLines = 0
        private var itemOwner: [Int: (index: Int, node: Int)] = [:]
        private var native: NativeReplay?
        var nextID: UInt32 = 1
        var delivered = -1
        var committed: [Node] = []
        var count = 0

        private func makeModel() -> RowModel {
            presenter.posts = posts
            return RowModel(presenter: presenter, rebuildOnStructure: tiles, post: { [posts] in posts.jobs.append($0) },
                     isActive: { _ in true })
        }

        deinit { MainActor.assumeIsolated { owner.removeAllChildren() } }

        func inserted(at index: Int, amount: Int) {
            let before = index < owner.children.count ? owner.children[index] : nil
            for _ in 0..<amount {
                let row = Node(.element(tiles ? "ui-tile" : "ui-row"))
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
            if tiles {
                switch presenter.change {
                case .reloadAll, .resize: itemOwner.removeAll()
                default: break
                }
                tileGeometry()
            }
        }

        private func tileGeometry() {
            presenter.visible = TilesBox.visibleBand(y: CGFloat(topLine * 10), height: CGFloat(shownLines * 10),
                inset: 0, tile: 10, spacing: 0, columns: perLine, total: rowModel.total)
            itemOwner = itemOwner.filter { _, binding in
                presenter.visible.contains(binding.index) && rowModel.node(at: binding.index)?.id.map(Int.init) == binding.node
            }
        }

        func scroll(_ first: Int) {
            if tiles {
                topLine = first / perLine
                tileGeometry()
                return
            }
            presenter.visible = (first..<(first + presenter.visible.count)).clamped(to: 0..<rowModel.total)
        }

        func resize(_ count: Int) {
            if tiles {
                shownLines = count
                tileGeometry()
                return
            }
            let first = presenter.visible.lowerBound
            presenter.visible = (first..<(first + count)).clamped(to: 0..<rowModel.total)
        }

        func select(_ row: Int) {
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
            case "init": native = try NativeReplay(tiles: false)
            case "begin": break
            case "useTiles":
                tiles = true
                presenter.visible = 0..<0
                posts.jobs.removeAll()
                rowModel = makeModel()
                rowModel.viewRows(count)
                native = try NativeReplay(tiles: true)
            case "inserted": inserted(at: try get("at"), amount: try get("amount"))
            case "removed": removed(at: try get("at"))
            case "moved": moved(from: try get("from"), to: try get("destination"))
            case "cleared": clear()
            case "finish":
                finish()
                // The trace's report action does the report that this posted.
                posts.runGestures()
                try native?.finish(rowModel, committed: committed)
            case "scroll":
                let first = try get("first")
                scroll(first)
                try native?.scroll(first)
            case "resize":
                let lines = try get("count")
                resize(lines)
                try native?.resize(lines)
            case "resizeWidth":
                let width = CGFloat(try get("width"))
                perLine = TilesBox.columns(width: width, insets: 8, tile: 20, spacing: 4)
                tileGeometry()
                try native?.width(width)
            case "recycle":
                let slot = try get("slot"), index = try get("index")
                itemOwner.removeValue(forKey: slot)
                if let id = rowModel.node(at: index)?.id.map(Int.init) {
                    itemOwner = itemOwner.filter { $0.value.node != id }
                    itemOwner[slot] = (index, id)
                }
                try native?.recycle(index: index, expected: itemOwner[slot]?.node)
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
            case .resize: batch = "resize"
            }
            return .record([
                "presenter": .text(tiles ? "Tiles" : "Table"), "perLine": .int(perLine),
                "topLine": .int(topLine), "shownLines": .int(shownLines),
                "itemOwner": .set(Set(itemOwner.map { slot, binding in
                    .record(["item": .int(slot), "index": .int(binding.index), "node": .int(binding.node)])
                })),
                "total": .int(rowModel.total), "windowed": .bool(rowModel.windowed),
                "rows": .list(committed.map { .int(Int($0.id ?? 0)) }),
                "children": .list(owner.children.map { .int(Int($0.id ?? 0)) }),
                "held": window(RowWindow(start: start, count: min(committed.count, rowModel.total - start))),
                "visible": window(RowWindow(start: presenter.visible.lowerBound, count: presenter.visible.count)),
                "asked": window(rowModel.asked), "request": window(presenter.request),
                "pending": .int(rowModel.pendingRow ?? -1),
                "delivered": .int(delivered), "change": .text(batch),
            ])
        }
    }

    /// Replay committed model windows through both native data sources.
    /// Convert traced lines into native clip heights. AppKit clamps the
    /// scroll position to the document and owns which items it recycles.
    @MainActor
    private final class NativeReplay {
        private let host: Host
        private let owner: Node
        private let box: Box & RowContainer

        init(tiles: Bool) throws {
            _ = NSApplication.shared
            host = HostSplitTests.makeHost()
            owner = Node(.element(tiles ? "ui-tiles" : "ui-list"))
            owner.attrs["tile-size"] = "20 10"
            owner.attrs["padding"] = "0 4 0 4"
            owner.attrs["spacing"] = "4"
            owner.attrs["line-spacing"] = "0"
            host.makeView(owner)
            box = try require(owner.view as? (Box & RowContainer), "Replay could not mount the native presenter.")
            box.frame = NSRect(x: 0, y: 0, width: 30, height: 50)
            host.primaryWindow.window.contentView?.addSubview(box)
            (box as? TilesBox)?.configure(owner)
        }

        deinit {
            MainActor.assumeIsolated {
                owner.removeAllChildren()
                box.removeFromSuperview()
                host.stop()
            }
        }

        func finish(_ model: RowModel, committed: [Node]) throws {
            let previous = Dictionary(uniqueKeysWithValues: owner.children.map { ($0.id, $0) })
            for node in owner.children {
                node.detach()
                if !committed.contains(where: { $0.id == node.id }) { host.forget(node) }
            }
            box.rowModel.cleared()
            for node in committed {
                let native = previous[node.id] ?? Node(.element(node.name ?? "ui-row"))
                native.id = node.id
                owner.append(native)
            }
            if model.windowed {
                box.rowModel.windowStart(model.start, owner: owner)
                box.rowModel.viewRows(model.total)
            }
            box.rowModel.finish(owner)
            try check(box.rowCount == model.total, "Native replay exposed the wrong row count.")
            try checkItems()
        }

        func scroll(_ index: Int) throws {
            box.scroll(toRow: index)
            try checkItems()
        }

        func width(_ width: CGFloat) throws {
            box.setFrameSize(NSSize(width: width + 2, height: box.frame.height))
            try checkItems()
        }

        func resize(_ lines: Int) throws {
            let pitch: CGFloat
            if let list = box as? ListBox {
                pitch = list.table.rowHeight + list.table.intercellSpacing.height
            } else {
                pitch = 10
            }
            box.tile()
            let chrome = box.bounds.height - box.contentView.frame.height
            let height = CGFloat(lines) * pitch
            box.setFrameSize(NSSize(width: box.frame.width, height: height + chrome))
            box.tile()
            try check(abs(box.contentView.frame.height - height) < 1, "Native replay did not apply the traced resize.")
            try checkItems()
        }

        func recycle(index: Int, expected: Int?) throws {
            let tiles = try require(box as? TilesBox, "A recycle step needs the tile presenter.")
            try check(tiles.rowModel.node(at: index)?.id.map(Int.init) == expected,
                      "Native replay has a different binding for tile \(index).")
            try scroll(index)
            let item = try require(tiles.collection.item(at: IndexPath(item: index, section: 0)),
                                   "AppKit did not display traced tile \(index) after scrolling.")
            try checkCell(item.view, at: index)
        }

        private func checkCell(_ cell: NSView, at index: Int) throws {
            if let node = box.rowModel.node(at: index) {
                let view = try require(node.view, "Native row \(index) has no realized view.")
                try check(cell.subviews.count == 1 && cell.subviews.first === view,
                          "Native row \(index) shows the wrong view for node \(node.id ?? 0).")
            } else {
                try check(cell.subviews.isEmpty, "Native placeholder \(index) retained a row view.")
            }
        }

        private func checkItems() throws {
            box.layoutSubtreeIfNeeded()
            var cells: [NSView] = []
            if let tiles = box as? TilesBox {
                tiles.collection.layoutSubtreeIfNeeded()
                for item in tiles.collection.visibleItems() {
                    let path = try require(tiles.collection.indexPath(for: item), "A replayed tile lost its index path.")
                    try checkCell(item.view, at: path.item)
                    cells.append(item.view)
                }
            } else if let list = box as? ListBox {
                list.table.layoutSubtreeIfNeeded()
                for index in list.visibleRowRange() {
                    let cell = try require(list.table.view(atColumn: 0, row: index, makeIfNecessary: true),
                                           "A visible replayed table row has no cell.")
                    try checkCell(cell, at: index)
                    cells.append(cell)
                }
            }
            let views = cells.flatMap(\.subviews)
            try check(views.count == Set(views.map(ObjectIdentifier.init)).count, "A replayed view belongs to two cells.")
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

    /// No row is above the first, and that asks for no more of them below.
    private static func firstRequestAtTheTop() throws {
        let run = Run()
        run.engineWindow(0)
        run.engineCount(200)
        run.inserted(at: 0, amount: 16)
        run.finish()
        run.resize(8)
        run.report()
        try check(run.presenter.request == RowWindow(start: 0, count: 28), "The top asked for \(String(describing: run.presenter.request)).")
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

    /// An answer that arrived can be replaced by rows elsewhere or by fewer
    /// rows. The list must then ask again, and once only.
    private static func replacedAnswerIsAskedForAgain() throws {
        let want = RowWindow(start: 95, count: 48)
        for shorter in [false, true] {
            let run = Run()
            run.mount()
            run.scroll(115)
            run.resize(8)
            run.report()
            try check(run.presenter.request == want, "The scroll did not ask for its rows.")
            run.engineWindow(80)
            run.finish()
            run.report()
            try check(run.presenter.request == nil, "An answered request was sent again.")
            if shorter {
                run.clear()
                run.inserted(at: 0, amount: 20)
            } else {
                run.engineWindow(45)
            }
            run.finish()
            run.report()
            try check(run.presenter.request == want, "The visible rows stayed empty (shorter page: \(shorter)).")
            run.report()
            try check(run.presenter.request == nil, "The repeated request was sent twice.")
        }
    }

    private static func refreshesExactlyTheStalePreparedRows() throws {
        let run = Run()
        run.mount()
        run.scroll(63)
        run.resize(2)
        run.presenter.displayed = [58: 100, 59: 60, 60: 100, 61: 62, 62: 63,
                                   63: 64, 64: 65, 65: 100, 69: 100]
        run.finish()
        guard case .refreshRows(let rows, let replacing) = run.presenter.change else {
            throw ItfProblem("An unchanged row count should only refresh stale prepared rows.")
        }
        var expected = IndexSet(integer: 60)
        expected.insert(65)
        try check(rows == expected && replacing.isEmpty && run.presenter.scan == Array(59..<69),
                  "A window refresh must redraw exactly its stale prepared rows.")
    }

    private static func bulkReload() throws {
        let run = Run()
        run.inserted(at: 0, amount: 64)
        run.finish()
        guard case .patch(let patches, _) = run.presenter.change else { throw ItfProblem("64 edits should patch.") }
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

    private static func queuedSelectionFollowsOnlyItsArrivedRow() throws {
        let run = Run()
        run.mount()
        run.select(65)
        run.engineWindow(65)
        run.finish()
        try check(run.rowModel.pendingRow == nil && run.delivered == -1, "Arrival must post the select event.")
        run.moved(from: 0, to: 1)
        run.finish()
        run.posts.drain()
        try check(run.delivered == 1, "A move must preserve the arrived row's queued select.")

        run.delivered = -1
        run.select(0)
        run.engineWindow(0)
        run.finish()
        weak let removed = run.rowModel.node(at: 0)
        run.removed(at: 0)
        run.finish()
        try check(removed == nil, "A queued select retained a removed row.")
        run.posts.drain()
        try check(run.delivered == -1, "A queued select delivered to a removed row or its replacement.")
        try check(run.presenter.ignored == 1, "A click whose row left while it waited left no trace.")
        run.select(65)
        run.rowModel.endWait()
        run.posts.drain()
        try check(run.presenter.ignored == 2, "A click whose list left its window left no trace.")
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
        row.attrs["selected"] = "true"
        box.rowModel.finish(owner)
        try check(box.selectedRow == 0, "Controlled selection did not reach the moved, wrapped row.")
    }

    private static func listener(_ word: String, at id: UInt32, handler: UInt32, kind: UInt8 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, word)
        bytes.append(kind)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    private static func mountTiles(_ host: Host, size: String = "20 10", windowed: Bool = false) throws -> TilesBox {
        var batch = [UInt8(0)] + AlertTests.elem("ui-tiles", 10, in: 0)
        for (name, value) in [("label", "Saved places"), ("tile-size", size), ("spacing", "4"),
                              ("line-spacing", "0"), ("padding", "0 4 0 4"),
                              ("width", "fill"), ("height", "fixed:60")] {
            batch += AlertTests.attr(name, value, at: 10)
        }
        batch += listener("deselect", at: 10, handler: 30)
        if windowed {
            batch += AlertTests.attr("window-start", "0", at: 10)
            batch += AlertTests.attr("view-rows", "200000", at: 10)
            batch += listener("window", at: 10, handler: 40, kind: 1)
        }
        host.apply(batch)
        return try require(host.node(10).view as? TilesBox, "Missing native tiles.")
    }

    private static func tile(_ id: UInt32, selected: Bool = false) -> [UInt8] {
        AlertTests.elem("ui-tile", id, in: 10) + AlertTests.attr("selected", String(selected), at: id)
            + listener("select", at: id, handler: 20) + listener("activate", at: id, handler: 21)
            + AlertTests.elem("ui-text", id + 1, in: id) + AlertTests.text("Tile \(id)", id + 2, in: id + 1)
    }

    private static func tiles(_ count: Int, from first: Int) -> [UInt8] {
        var commands: [UInt8] = []
        for index in 0..<count { commands += tile(UInt32(first + 3 * index)) }
        return commands
    }

    private static func layOut(_ host: Host, _ box: TilesBox, width: Int) {
        // The platform window imposes its own document minimum independent
        // of NSScrollView. Size the mounted grid in its offscreen window.
        if let content = host.primaryWindow.window.contentView, box.superview !== content {
            box.removeFromSuperview()
            box.translatesAutoresizingMaskIntoConstraints = true
            box.autoresizingMask = []
            content.addSubview(box)
        }
        box.frame = NSRect(x: 0, y: 0, width: width, height: 60)
        box.tile()
        box.layoutSubtreeIfNeeded()
        box.collection.layoutSubtreeIfNeeded()
    }

    /// The window gets too short for the grid under a box, then wider, then tall again.
    private static func tilesComeBackWithTheirHeight() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let window = host.primaryWindow.window
            @MainActor func size(_ width: CGFloat, _ height: CGFloat) throws {
                window.setContentSize(NSSize(width: width, height: height))
                window.contentView?.layoutSubtreeIfNeeded()
                try drainPosted(host)
            }
            var page = AlertTests.elem("ui-vstack", 10, in: 0) + AlertTests.elem("ui-box", 11, in: 10) + AlertTests.elem("ui-tiles", 12, in: 10)
            for (name, value, id) in [("width", "fill", 10), ("height", "fill", 10), ("height", "fixed:100", 11), ("tile-size", "40 20", 12),
                                      ("width", "fill", 12), ("height", "fill", 12), ("window-start", "0", 12), ("view-rows", "400", 12)] {
                page += AlertTests.attr(name, value, at: UInt32(id))
            }
            host.apply(commandBatch(page))
            let box = try require(host.node(12).view as? TilesBox, "Missing the tiles.")
            try size(360, 200)
            box.scroll(toRow: 200)
            let tall = box.contentView.frame.height
            for left in [0, 1] as [CGFloat] {
                try size(360, 200)
                try size(360, 200 - tall + left)
                try size(500, 200 - tall + left)
                try check(box.contentView.frame.height == left, "The short window left the grid \(box.contentView.frame.height) points.")
                try size(500, 200)
                let wanted = box.visibleRowRange()
                let shown = Set(box.collection.indexPathsForVisibleItems().map(\.item))
                try check(wanted.lowerBound > 0 && !wanted.isEmpty && wanted.allSatisfy(shown.contains),
                          "The grid has room for tiles \(wanted) after \(left) points, and shows \(shown.sorted()).")
            }
        }
    }

    private static func drainPosted(_ host: Host) throws {
        try MainLoop.wait { host.pending.posted == 0 }
        try check(host.pending.posted == 0, "Posted tile work did not settle.")
    }

    private static func widenChangesWindow() throws {
        try AlertTests.withHost { host in
            let box = try mountTiles(host, windowed: true)
            host.apply(commandBatch(tiles(65, from: 100)))
            layOut(host, box, width: 15)
            let flow = try require(box.collection.collectionViewLayout as? NSCollectionViewFlowLayout, "Missing tile flow layout.")
            try check(box.perLine == 1 && box.bounds.width == 15 && box.contentView.bounds.width > 28
                      && flow.itemSize.width == 20 && !box.collection.visibleItems().isEmpty,
                      "A narrow viewport did not show one fixed-width tile per line.")
            box.scroll(toRow: 24)
            box.collection.layoutSubtreeIfNeeded()
            try check(box.visibleRowRange().contains(24), "Narrow tile geometry missed the scrolled item.")
            try drainPosted(host)
            AlertTests.events.removeAll()
            layOut(host, box, width: 152)
            let shown = box.visibleRowRange()
            try check(box.perLine == 6 && shown.count >= 30 && shown.lowerBound % box.perLine == 0,
                      "Widening did not update the visible lines: \(shown) at \(box.perLine).")
            try check(box.collection.numberOfItems(inSection: 0) == 200_000,
                      "Native scrollbar extent must count every row.")
            try check(box.collection.visibleItems().count < 80, "AppKit allocated items beyond a screenful.")
            try drainPosted(host)
            try check(AlertTests.events.filter { $0.handler == 40 }.count == 1, "A width change must report one window.")
            AlertTests.events.removeAll()
            host.apply([0] + AlertTests.attr("view-rows", "0", at: 10))
            try drainPosted(host)
            try check(AlertTests.events.isEmpty, "An empty grid requested a window.")
            try check(box.visibleRowRange().isEmpty && box.collection.numberOfItems(inSection: 0) == 0,
                      "An empty native grid still has visible items.")
        }
    }

    private static func recycleWhileWindowMoves() throws {
        try AlertTests.withHost { host in
            let box = try mountTiles(host, windowed: true)
            host.apply(commandBatch(tiles(65, from: 100)))
            layOut(host, box, width: 50)
            let node = host.node(100)
            let view = try require(node.view, "The first visible tile was never realized.")
            box.scroll(toRow: 64)
            box.scroll(toRow: 0)
            box.collection.layoutSubtreeIfNeeded()
            _ = host.perform(.init(k: 1, verb: "select", fields: ["1", "tile#", "66"]))
            try check(box.visibleRowRange().contains(65) && box.rowModel.pendingRow == 65,
                      "A positional placeholder pick did not scroll and wait for its tile.")
            var replacement = [UInt8(0)] + AlertTests.attr("window-start", "60", at: 10)
            for index in 0..<65 { replacement += AlertTests.remove(UInt32(100 + 3 * index)) }
            replacement += tiles(30, from: 400)
            host.apply(replacement)
            layOut(host, box, width: 50)
            try drainPosted(host)
            try check(AlertTests.events.filter { $0.handler == 20 }.map(\.node) == [415],
                      "The pending pick missed the tile that arrived at its index.")
            let items = box.collection.visibleItems()
            try check(!items.isEmpty && !view.isDescendant(of: box.collection), "A recycled item kept the former tile.")
            let views = items.flatMap { $0.view.subviews }
            try check(!views.isEmpty && views.count == Set(views.map(ObjectIdentifier.init)).count,
                      "The recycled items lost a tile view or assigned it twice.")
            for item in items {
                let path = try require(box.collection.indexPath(for: item), "A visible item lost its index path.")
                try check(item.view.subviews.count <= 1, "A recycled item has more than one child.")
                try check(item.view.subviews.first === box.rowModel.node(at: path.item)?.view,
                          "A recycled item represents the wrong row at \(path.item).")
            }
        }
    }

    private static var tileEditResponse = RocList.empty

    private static func tileEditDefersStructuralReload() throws {
        let host = HostSplitTests.makeHost(deferredWindow: false)
        tileEditResponse = RocList.ownedBytes([0] + tile(103))
        var stub = HostSplitTests.mountStub()
        stub.eventCommands = { _, handler, _, out in
            MainActor.assumeIsolated {
                if handler == 42 { out.pointee = RowWindowModelTests.tileEditResponse }
            }
        }
        stub.eventCall = { _, _, payload in payload.releaseBytes() }
        roc_test_engine_set_results(stub)
        defer {
            host.stop()
            roc_test_engine_reset()
            tileEditResponse.releaseBytes()
            tileEditResponse = .empty
            stub.keys.releaseBytes()
        }
        host.start()
        let box = try mountTiles(host, size: "160 56")
        var batch = [UInt8(0)] + tile(100)
        batch += AlertTests.elem("ui-token-field", 150, in: 100)
        batch += AlertTests.attr("label", "Tags", at: 150)
        batch += AlertTests.attr("tokens", "a", at: 150)
        batch += listener("typing", at: 150, handler: 42, kind: 1)
        host.apply(batch)
        layOut(host, box, width: 344)
        let field = try require(host.node(150).view as? TokenField, "The visible tile did not mount its token field.")
        try drainPosted(host)
        try check(host.primaryWindow.setFocus(field), "The tile editor could not take focus.")
        let editor = try require(field.editor, "The tile token field has no native editor.")
        let cell = try require(box.cellView(for: host.node(100)), "The editor's tile has no native cell.")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText("draft", replacementRange: editor.selectedRange())
        try check(box.rowCount == 2, "Typing did not append the sibling tile through the engine.")
        try check(field.editor === editor && field.isDescendant(of: cell) && cell.isDescendant(of: box.collection),
                  "The typing handler detached the editor during its native callback.")
        try drainPosted(host)
        box.collection.layoutSubtreeIfNeeded()
        try check(box.collection.numberOfItems(inSection: 0) == 2 && box.cellView(for: host.node(103)) != nil,
                  "The deferred collection reload did not display the sibling tile.")
    }

    private static func scrollingTilesRecoversFocus() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let box = try mountTiles(host, size: "80 24")
            var batch = [UInt8(0)] + AlertTests.elem("ui-text-field", 50, in: 0)
            for offset in 0..<50 {
                let id = UInt32(100 + 4 * offset)
                batch += tile(id) + AlertTests.elem("ui-text-field", id + 3, in: id)
            }
            host.apply(batch)
            layOut(host, box, width: 185)
            let window = host.primaryWindow
            let anchor = try require(host.node(50).view, "The fallback field did not mount.")
            let first = try require(host.node(103).view, "The first tile field did not mount.")
            try drainPosted(host)
            try check(window.setFocus(first), "The first tile field could not take focus.")
            box.scroll(toRow: 30)
            box.collection.layoutSubtreeIfNeeded()
            try drainPosted(host)
            try check(AlertTests.events.isEmpty && !first.isDescendant(of: box.collection),
                      "The eager grid did not recycle the focused tile during native scrolling.")
            try check(window.focusResponder === box.collection || window.focusResponder === anchor,
                      "Native scrolling did not restore focus to a mounted control.")
            let fields = box.visibleRowRange().compactMap { index in host.node(UInt32(103 + 4 * index)).view }
            let loop = window.keyViewLoop().filter { view in fields.contains { $0 === view } }
            try check(fields.count > 1 && loop.map(ObjectIdentifier.init) == fields.map(ObjectIdentifier.init),
                      "The scrolled tile controls are missing from the key loop or out of item order.")
        }
    }

    private static func scrollingTilesKeepsAHalfTypedToken() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let box = try mountTiles(host, size: "80 24")
            var batch: [UInt8] = [0]
            for offset in 0..<50 { batch += tile(UInt32(100 + 4 * offset)) }
            batch += AlertTests.elem("ui-token-field", 103, in: 100) + AlertTests.attr("tokens", "a", at: 103) + InputOrderTests.listen("change", at: 103)
            host.apply(batch)
            layOut(host, box, width: 185)
            try drainPosted(host)
            let field = try require(host.node(103).view as? TokenField, "The field did not mount.")
            try check(host.primaryWindow.focus(host.node(103)), "The field could not take focus.")
            try require(field.editor, "The field has no editor.").insertText("we", replacementRange: NSRange(location: 1, length: 0))
            box.scroll(toRow: 30)
            box.collection.layoutSubtreeIfNeeded()
            try drainPosted(host)
            try check(host.node(103).view == nil && AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["a\nwe"],
                      "The app heard \(AlertTests.events) of a tag in a tile that scrolled away.")
        }
    }

    /// Its picture is decoded or still on its way when the tile scrolls away.
    private static func pictureInATileComesBack() throws {
        for decoded in [false, true] {
            try AlertTests.withHost(deferredWindow: false) { host in
                let box = try mountTiles(host, size: "80 24"), name = decoded ? "decoded" : "on its way"
                var batch: [UInt8] = [0]
                for offset in 0..<50 { batch += tile(UInt32(100 + 4 * offset)) }
                batch += AlertTests.elem("ui-asset-image", 103, in: 100)
                for (name, value) in [("asset", "icon.png"), ("width", "fixed:16"), ("height", "fixed:16")] {
                    batch += AlertTests.attr(name, value, at: 103)
                }
                host.apply(batch)
                layOut(host, box, width: 185)
                @MainActor func draw() throws -> Picture {
                    let picture = try require(host.node(103).view as? Picture, "The picture \(name) has no view.")
                    try check(picture.isDescendant(of: box.collection) && !picture.bounds.isEmpty, "The picture \(name) has no place.")
                    let pixels = try require(picture.bitmapImageRepForCachingDisplay(in: picture.bounds), "No bitmap.")
                    picture.cacheDisplay(in: picture.bounds, to: pixels)
                    return picture
                }
                let first = try draw()
                if decoded {
                    try MainLoop.wait { Pictures.shared.isSettled }
                    try check(first.shown != nil, "The picture did not come.")
                }
                box.scroll(toRow: 40)
                box.collection.layoutSubtreeIfNeeded()
                try drainPosted(host)
                try check(!first.isDescendant(of: box.collection) && Pictures.shared.isSettled,
                          "The picture \(name) did not scroll away, or is still waited for.")
                box.scroll(toRow: 0)
                box.collection.layoutSubtreeIfNeeded()
                try drainPosted(host)
                let back = try draw()
                try MainLoop.wait { Pictures.shared.isSettled }
                try check(back.shown != nil, "The picture \(name) did not come back with its tile.")
            }
        }
    }

    private static func tilesSelectionAndAccessibility() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let box = try mountTiles(host)
            host.apply([0] + tile(100, selected: true) + tile(103) + tile(106))
            layOut(host, box, width: 56)
            try check(AlertTests.events.isEmpty && box.selectedRow == 0, "A model selection was echoed or omitted.")
            try check(box.collection.accessibilityLabel() == "Saved places", "The collection missed its accessible label.")
            let cells = (box.collection.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
            try check(cells.map { $0.accessibilityLabel() } == ["Tile 100", "Tile 103", "Tile 106"],
                      "Accessibility did not expose the visible tile labels in reading order.")
            guard let first = cells.first else { throw ItfProblem("The grid has no accessible first tile.") }
            try check(first.isAccessibilitySelected() && cells.allSatisfy { $0.isAccessibilityEnabled() },
                      "The visible accessibility cells lost their selection or enabled state.")
            try check(box.cellView(for: host.node(100)) === first, "A tile locator must address its accessibility cell.")
            guard case .next = host.perform(.init(k: 1, verb: "accessible", fields: ["1", "tile", "Tile 100"])) else {
                throw ItfProblem("The direct tile accessibility probe could not read its cell.")
            }
            box.collection.isSelectable = false
            try check(cells.allSatisfy { !$0.isAccessibilityEnabled() }, "An unavailable grid exposed enabled tiles.")
            box.collection.isSelectable = true
            for label in ["", "Saved places"] {
                let locator = host.locate([.init(kind: "tiles", text: label), .init(kind: "tile", text: "Tile 103")])
                try check(locator.nodes.first === host.node(103), "The tile locator missed its scoped tile.")
            }
            _ = host.perform(.init(k: 1, verb: "select", fields: ["1", "tile#", "2"]))
            box.activate(row: 0)
            box.deselectAll()
            try check(AlertTests.events.map(\.handler) == [20, 21, 30] && AlertTests.events.first?.node == 103,
                      "Tile gestures did not dispatch the correct bare events.")
            try check(box.selectedRow == 0, "An unanswered gesture took over app-owned selection.")
            try check(box.perLine == 2, "The keyboard fixture needs two columns, got \(box.perLine).")
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                   characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                                                   isARepeat: false, keyCode: 125), "AppKit could not make a Down key event.")
            box.collection.keyDown(with: event)
            try drainPosted(host)
            try check(AlertTests.events.last?.handler == 20 && AlertTests.events.last?.node == 106 && box.selectedRow == 0,
                      "Down did not ask for the tile one line below the app-owned selection.")
            host.apply([0] + AlertTests.attr("label", " \n ", at: 10))
            try check(box.collection.accessibilityLabel() == nil, "A whitespace-only accessibility label must clear the old label.")
        }
    }

    private static func clickTiles(_ host: Host, _ box: TilesBox, at point: NSPoint, count: Int = 1,
                                   modifiers: NSEvent.ModifierFlags = [], slip: CGFloat = 0, held: () throws -> Void = {}) throws {
        let window = try require(box.window, "The grid has no window.")
        let start = box.collection.convert(point, to: nil)
        func event(_ type: NSEvent.EventType, slip: CGFloat = 0) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + slip, y: start.y), modifierFlags: modifiers,
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: count, pressure: type == .leftMouseDown ? 1 : 0),
                        "Could not synthesize a click on a tile.")
        }
        // macOS reports the first click of a double-click by itself.
        if count == 2 { try clickTiles(host, box, at: point) }
        box.collection.mouseDown(with: try event(.leftMouseDown))
        try held()
        if slip != 0 { box.collection.mouseDragged(with: try event(.leftMouseDragged, slip: slip)) }
        box.collection.mouseUp(with: try event(.leftMouseUp, slip: slip))
    }

    private static func center(_ host: Host, _ box: TilesBox, _ id: UInt32) throws -> NSPoint {
        let cell = try require(box.cellView(for: host.node(id)), "Tile \(id) is not displayed.")
        return box.collection.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), from: cell)
    }

    private static func pressTiles(_ host: Host, _ box: TilesBox, _ character: String, _ code: UInt16) throws {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: host.primaryWindow.window.windowNumber, context: nil, characters: character,
                                     charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)
        box.collection.keyDown(with: try require(event, "Could not synthesize a key."))
    }

    private static func heard() -> [String] {
        AlertTests.events.map { event in
            let name = [20: "select", 21: "activate", 30: "deselect", 50: String(decoding: event.payload, as: UTF8.self)][event.handler]
            return "\(name ?? "\(event.handler)") \(event.node)"
        }
    }

    private static func withTiles(_ run: (Host, TilesBox) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let box = try mountTiles(host)
            host.apply(commandBatch(tile(100, selected: true), tile(103), tile(106), tile(109)))
            layOut(host, box, width: 56)
            try drainPosted(host)
            AlertTests.events.removeAll()
            try run(host, box)
        }
    }

    /// The app has answered neither gesture when the next one arrives.
    private static func eachTileGestureIsHeard() throws {
        try withTiles { host, box in
            try clickTiles(host, box, at: center(host, box, 103))
            try clickTiles(host, box, at: center(host, box, 106))
            try clickTiles(host, box, at: center(host, box, 109), count: 2)
            try drainPosted(host)
            try check(heard() == ["select 103", "select 106", "select 109", "activate 109"], "The app saw \(heard()).")
        }
    }

    private static func clickedTileIsHeardAfterItMoves() throws {
        for whileHeld in [false, true] {
            try withTiles { host, box in
                let move = { host.apply([0] + AlertTests.remove(103)) }
                try clickTiles(host, box, at: center(host, box, 106), held: { if whileHeld { move() } })
                if !whileHeld { move() }
                try drainPosted(host)
                try check(heard() == ["select 106"], "A click on a tile that moved was lost. The app saw \(heard()).")
            }
        }
    }

    private static func select(_ id: UInt32?) -> [UInt8] {
        [0] + [UInt32(100), 103, 106, 109].flatMap { AlertTests.attr("selected", String($0 == id), at: $0) }
    }

    /// AppKit holds the old tile and the new one while the button is down.
    private static func modifiedTileClickAsksOnce() throws {
        for accepts in [true, false] {
            for modifiers: NSEvent.ModifierFlags in [.command, .shift] {
                try withTiles { host, box in
                    if accepts {
                        AlertTests.answer = { $0.handler == 20 ? select($0.node) : $0.handler == 30 ? select(nil) : [] }
                    }
                    try clickTiles(host, box, at: center(host, box, 106), modifiers: modifiers)
                    try drainPosted(host)
                    try check(heard() == ["select 106"], "\(modifiers) and a click asked for \(heard()).")
                    let shown = Set([IndexPath(item: accepts ? 2 : 0, section: 0)])
                    try check(box.collection.selectionIndexPaths == shown, "The grid shows \(box.collection.selectionIndexPaths).")
                    guard accepts, modifiers == .command else { return }
                    AlertTests.events.removeAll()
                    try clickTiles(host, box, at: center(host, box, 106), modifiers: modifiers)
                    try drainPosted(host)
                    try check(heard() == ["deselect 10"], "Command and a click on the selected tile asked for \(heard()).")
                }
            }
        }
    }

    private static func slippedTileClickIsHeard() throws {
        for moves in [false, true] {
            try withTiles { host, box in
                try clickTiles(host, box, at: center(host, box, 106), count: 2, slip: 6,
                               held: { if moves { host.apply([0] + AlertTests.remove(103)) } })
                try drainPosted(host)
                try check(heard().first == "select 106" && heard().last == "activate 106" && heard().allSatisfy { $0.hasSuffix(" 106") },
                          "A double-click that slipped reached \(heard()).")
            }
        }
    }

    /// AppKit takes no arrow while the button is down.
    private static func keyLeavesAHeldPressAlone() throws {
        try withTiles { host, box in
            AlertTests.answer = { $0.handler == 20 ? select($0.node) : [] }
            try clickTiles(host, box, at: center(host, box, 106), count: 2) { try pressTiles(host, box, "\u{F703}", 124) }
            try drainPosted(host)
            try check(heard() == ["select 106", "activate 106"], "The app saw \(heard()).")
        }
    }

    private static func tileThatCannotBeSelectedLeavesATrace() throws {
        try withTiles { host, box in
            try clickTiles(host, box, at: center(host, box, 106), held: { host.node(106).listeners["select"] = nil })
            try drainPosted(host)
            try check(heard().isEmpty && host.primaryWindow.work.inputIgnored == 1,
                      "The app saw \(heard()), and \(host.primaryWindow.work.inputIgnored) clicks left a trace.")
        }
    }

    private static func tileClickIsHeardBeforeQuitAndClose() throws {
        for closing in [false, true] {
            try withTiles { host, box in
                let window = host.primaryWindow.window
                try clickTiles(host, box, at: center(host, box, 103))
                try clickTiles(host, box, at: center(host, box, 106), count: 2)
                if closing {
                    try check(host.shouldClose(window), "The window did not close.")
                } else {
                    try check(host.shouldTerminate(keyWindow: window) == .terminateNow, "The app did not quit.")
                }
                try check(heard() == ["select 103", "select 106", "activate 106"],
                          "\(closing ? "Closing" : "Quitting") dropped clicks on tiles. The app saw \(heard()).")
            }
        }
    }

    private static func returnActsAfterTheArrow() throws {
        try withTiles { host, box in
            AlertTests.answer = { event in
                guard event.handler == 20 else { return [] }
                return [0] + [UInt32(100), 103, 106, 109].flatMap {
                    AlertTests.attr("selected", String($0 == event.node), at: $0)
                }
            }
            try pressTiles(host, box, "\u{F703}", 124)
            try pressTiles(host, box, "\r", 36)
            try drainPosted(host)
            try check(heard() == ["select 103", "activate 103"], "Return overtook the arrow. The app saw \(heard()).")
        }
    }

    private static func emptySpaceDeselectsATileOutsideTheWindow() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let box = try mountTiles(host, windowed: true)
            host.apply(commandBatch(tiles(20, from: 100)))
            layOut(host, box, width: 56)
            try drainPosted(host)
            AlertTests.events.removeAll()
            try check(box.perLine == 2 && box.selectedRow == -1, "The grid needs two columns and no selected tile.")
            let gap = NSPoint(x: 28, y: 5)
            try check(box.collection.indexPathForItem(at: gap) == nil, "The gap between the two columns holds a tile.")
            try clickTiles(host, box, at: gap)
            try drainPosted(host)
            try check(heard() == ["deselect 10"], "A click on empty space kept a selection the window does not hold. The app saw \(heard()).")
        }
    }

    private static func recycledTileHearsThePointerLeave() throws {
        try AlertTests.withHost { host in
            let box = try mountTiles(host)
            var batch: [UInt8] = [0]
            for index in 0..<60 {
                let id = UInt32(100 + 4 * index)
                batch += AlertTests.elem("ui-tile", id, in: 10) + AlertTests.elem("ui-hover", id + 1, in: id)
                    + listener("hover", at: id + 1, handler: 50)
                    + AlertTests.elem("ui-text", id + 2, in: id + 1) + AlertTests.text("Tile", id + 3, in: id + 2)
            }
            host.apply(batch)
            layOut(host, box, width: 56)
            try drainPosted(host)
            let view = try require(host.node(102).view, "The first tile is not displayed.")
            let window = host.primaryWindow
            window.hover(window.chain(under: view), time: 0)
            box.scroll(toRow: 40)
            box.collection.layoutSubtreeIfNeeded()
            try drainPosted(host)
            try check(host.node(102).view == nil, "AppKit did not recycle the tile.")
            try check(heard() == ["enter 101", "leave 101"], "The pointer stayed in a recycled tile. The app saw \(heard()).")
            host.apply([0] + AlertTests.remove(100))
            try check(window.hovered.isEmpty, "The window kept a recycled tile under the pointer.")
        }
    }
}
