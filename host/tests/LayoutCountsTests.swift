import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum LayoutCountsTests {
    static let cases: [Case] = [
        Case("LayoutCountsTests.countingChangesNoLayout") {
            final class Probe: NSTextField {
                var requests = 0, passes = 0
                override func invalidateIntrinsicContentSize() { requests += 1; super.invalidateIntrinsicContentSize() }
                override func updateConstraints() { passes += 1; super.updateConstraints() }
            }
            @MainActor func layout() -> (own: [Int], frames: [NSRect], work: WorkCounters) {
                let host = HostSplitTests.makeHost(deferredWindow: true)
                defer { host.stop() }
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-vstack", 1, in: 0)
                batch += AlertTests.elem("ui-text", 2, in: 1)
                batch += AlertTests.text("Name", 3, in: 2)
                host.apply(batch)
                let probe = Probe(string: "a")
                (host.node(1).view as? Stack)?.addSubview(probe)
                let window = host.primaryWindow, content = window.window.contentView
                let before = window.work, early = (probe.requests, probe.passes)
                for text in ["b", "a longer value", ""] {
                    probe.stringValue = text
                    probe.font = .systemFont(ofSize: text.isEmpty ? 11 : 22)
                    content?.layoutSubtreeIfNeeded()
                }
                let frames: [NSRect] = probe.superview?.subviews.map(\.frame) ?? []
                return ([probe.requests - early.0, probe.passes - early.1], frames, WorkCounters.delta(from: before, to: window.work))
            }
            let wasInstalled = LayoutCounts.installed
            defer { if wasInstalled { LayoutCounts.install() } else { LayoutCounts.remove() } }
            LayoutCounts.remove()
            let plain = layout()
            try check(!LayoutCounts.installed && plain.work.sizeRequest == 0 && plain.work.constraintPass == 0,
                      "A run without a spec or recording must not count.")
            LayoutCounts.install()
            let counted = layout()
            try check(plain.own == counted.own && plain.frames == counted.frames,
                      "Counting changed the layout: \(plain.own) \(plain.frames), then \(counted.own) \(counted.frames).")
            // The page's other views count too.
            try check(counted.own[0] > 0 && counted.work.sizeRequest >= Int64(counted.own[0])
                      && counted.own[1] > 0 && counted.work.constraintPass >= Int64(counted.own[1]),
                      "The probe made \(counted.own) requests and passes, but the window counted \(counted.work.sizeRequest) and \(counted.work.constraintPass).")
        },
        Case("LayoutCountsTests.heldViewsKeepTheirOrderAndPlace") {
            final class Watched: NSView {
                var moves = 0
                override func viewDidMoveToSuperview() { moves += 1; super.viewDidMoveToSuperview() }
            }
            var seed: UInt64 = 7
            func random(_ below: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1; return Int(seed >> 33) % below }
            let parent = NSView(), all = (0..<9).map { _ in Watched() }
            var before: [Watched] = []
            for _ in 0..<500 {
                var pool = all, next: [Watched] = []
                for _ in 0..<random(10) { next.append(pool.remove(at: random(pool.count))) }
                for view in all { view.moves = 0 }
                parent.holdSubviews(next)
                try check(parent.subviews.elementsEqual(next, by: ===), "The views are in the wrong order.")
                let stayed = next.filter { view in before.contains { $0 === view } }
                try check(stayed.allSatisfy { $0.moves == 0 }, "A view that stayed was detached.")
                before = next
            }
        },
        Case("LayoutCountsTests.narrowerPageResizesTheWindowOnce") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem("ui-box", 2, in: 1)
                           + AlertTests.attr("width", "fixed:609", at: 2) + AlertTests.attr("height", "fixed:100", at: 2))
                let owner = host.primaryWindow
                owner.measureIfNeeded()
                let wide = owner.usableContentSize.width, before = owner.work.windowResize
                host.apply([0] + AlertTests.attr("width", "fixed:560", at: 2))
                owner.measureIfNeeded()
                let narrow = owner.usableContentSize.width, frame = owner.window.frame.width
                try check(wide - narrow == 49 && frame == narrow,
                          "The page became 49 points narrower, the content \(wide - narrow), and the window is \(frame) wide with content of \(narrow).")
                try check(owner.work.windowResize == before + 1, "The window was resized \(owner.work.windowResize - before) times.")
                host.apply([0] + AlertTests.attr("height", "fixed:100", at: 2))
                owner.relayout = true
                owner.measureIfNeeded()
                try check(owner.work.windowResize == before + 1, "Measuring an unchanged page resized the window again.")
            }
        },
        Case("LayoutCountsTests.hiddenViewTakesNoRoom") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.attr("spacing", "16", at: 1)
                for box in [2, 4] as [UInt32] {
                    batch += AlertTests.elem("ui-box", box, in: 1) + AlertTests.attr("width", "fixed:40", at: box) + AlertTests.attr("height", "fixed:20", at: box)
                    batch += AlertTests.elem("ui-shortcut", box + 1, in: 1)
                }
                host.apply(batch)
                let height = host.node(1).view?.frame.height
                try check(height == 56, "Two boxes and the gap between them are 56 points high, but the stack is \(height ?? 0).")
            }
        },
        Case("LayoutCountsTests.windowKeepsTheWidthThePersonGaveIt") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem("ui-box", 2, in: 1)
                           + AlertTests.attr("width", "fixed:500", at: 2) + AlertTests.attr("height", "fixed:100", at: 2))
                let owner = host.primaryWindow
                owner.resizeForSpec(NSSize(width: 700, height: 300))
                host.apply([0] + AlertTests.attr("width", "fixed:400", at: 2))
                try check(owner.usableContentSize.width == 700, "The window went from 700 points to \(owner.usableContentSize.width).")
            }
        },
        Case("LayoutCountsTests.wrappingTextNeverWidensTheWindow") {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow, width = owner.usableContentSize.width
                let long = String(repeating: "A long line that wraps. ", count: 60)
                host.apply([0] + AlertTests.elem("ui-text", 1, in: 0) + AlertTests.attr("overflow", "wrap", at: 1) + AlertTests.text(long, 2, in: 1))
                try check(owner.usableContentSize.width == width, "The window went from \(width) points to \(owner.usableContentSize.width).")
                let label = try require(host.node(1).view as? Label, "Missing label.")
                try check(label.frame.width > width / 2 && label.frame.height > 40, "The text has the frame \(label.frame).")
            }
        },
        Case("LayoutCountsTests.onlyAPageThatCanUseHeightGetsTaller") {
            for (height, takes) in [("fixed:100", false), ("fill", true)] {
                try AlertTests.withHost { host in
                    host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.attr("height", height, at: 1))
                    let owner = host.primaryWindow
                    owner.resizeForSpec(NSSize(width: 700, height: 500))
                    try check((owner.usableContentSize.height == 500) == takes,
                              "With the height \(height), the window is \(owner.usableContentSize.height) points tall.")
                }
            }
        },
        Case("LayoutCountsTests.newRowLeavesTheWindowAlone") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-list", 1, in: 0) + AlertTests.attr("height", "fixed:200", at: 1)
                batch += AlertTests.elem("ui-row", 2, in: 1) + AlertTests.elem("ui-text", 3, in: 2)
                batch += AlertTests.text("Name", 4, in: 3)
                host.apply(batch)
                let owner = host.primaryWindow
                owner.measureIfNeeded()
                owner.relayout = false
                // A list that scrolls does this from inside AppKit's layout.
                host.realize(host.node(2))
                try check(!owner.relayout, "The next turn measures the window because a row got its views.")
            }
        },
        Case("LayoutCountsTests.measuringCountsEachViewBelow") {
            let wasInstalled = LayoutCounts.installed
            defer { if wasInstalled { LayoutCounts.install() } else { LayoutCounts.remove() } }
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            // Four views: the root, two children, and a view inside one of them.
            let root = NSView(), child = NSView()
            child.addSubview(NSView())
            root.addSubview(child)
            root.addSubview(NSView())
            let window = host.primaryWindow
            @MainActor func counted(_ times: Int, _ view: NSView) -> Int64 {
                let before = window.work.viewMeasure
                for _ in 0..<times { _ = view.measuredFit(for: window) }
                return window.work.viewMeasure - before
            }
            LayoutCounts.install()
            let once = counted(1, root), twice = counted(2, root), part = counted(1, child)
            try check(once == 4 && twice == 8 && part == 2, "Four views counted \(once) once and \(twice) twice, and two of them \(part).")
            LayoutCounts.remove()
            let plain = counted(1, root)
            try check(plain == 0, "A run without a spec or recording counted \(plain).")
        },
        Case("LayoutCountsTests.oneTextMeasuresOnlyItself") {
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            var counts: [[Int64]] = []
            for rows in [8, 32, 128] as [UInt32] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }
                var page = FlowTests.element("ui-vstack", 1)
                for row in 0..<rows {
                    page += FlowTests.element("ui-hstack", 10 + 2 * row, in: 1) + FlowTests.element("ui-text", 11 + 2 * row, in: 10 + 2 * row)
                        + FlowTests.text("Row", at: 11 + 2 * row)
                }
                FlowTests.apply(host, page)
                let window = host.primaryWindow
                window.window.contentView?.layoutSubtreeIfNeeded()
                let before = window.work
                FlowTests.apply(host, FlowTests.text("A row with more text", at: 11))
                window.window.contentView?.layoutSubtreeIfNeeded()
                let after = window.work
                try check(after.viewMeasure > before.viewMeasure, "A new text was not measured in \(rows) rows.")
                counts.append([after.viewMeasure - before.viewMeasure, after.sizeRequest - before.sizeRequest,
                               after.constraintPass - before.constraintPass])
            }
            try check(counts[1] == counts[0] && counts[2] == counts[0],
                      "The views measured, sizes asked for and constraint passes of one new text in 8, 32 and 128 rows: \(counts).")
        },
        Case("LayoutCountsTests.newDocumentCountsForItself") {
            try opensForItself { host in
                let declaration = Node(.element("ui-window"))
                host.openDocument(declaration)
                return try require(declaration.documentWindow, "The document has no window.")
            } close: { host, new in host.closeDocument(new) }
        },
        Case("LayoutCountsTests.newSheetCountsForItself") {
            try opensForItself { host in
                let sheet = Node(.element("ui-sheet"))
                sheet.parent = host.root
                host.mountSheet(sheet)
                return try require(sheet.sheetWindow, "The sheet has no window.")
            } close: { host, _ in host.unmountSheets(host.primaryWindow.sheets.ordered, from: host.primaryWindow) }
        },
        Case("LayoutCountsTests.offMainThreadCallsGoThrough") {
            // A count must never trap in a view called from another thread.
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            let view = NSView()
            nonisolated(unsafe) let method = class_getMethodImplementation(NSView.self, #selector(NSView.invalidateIntrinsicContentSize))
            typealias Call = @convention(c) (NSView, Selector) -> Void
            let call = unsafeBitCast(try require(method, "NSView lost its method."), to: Call.self)
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                call(view, #selector(NSView.invalidateIntrinsicContentSize))
                done.signal()
            }
            try check(done.wait(timeout: .now() + 5) == .success, "The call off the main thread did not return.")
        },
    ]

    /// Open and close a window while the primary window's nodes change.
    private static func opensForItself(_ open: (Host) throws -> WindowHost, close: (Host, WindowHost) -> Void) throws {
        let wasInstalled = LayoutCounts.installed
        defer { if !wasInstalled { LayoutCounts.remove() } }
        LayoutCounts.install()
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let opener = host.primaryWindow, before = opener.work.sizeRequest
        var made: WindowHost?
        try LayoutCounts.charging(opener) { made = try open(host) }
        let new = try require(made, "The window did not open."), opened = new.work.sizeRequest
        try check(opened > 0 && opener.work.sizeRequest == before,
                  "The new window counted \(opened) size requests for itself and \(opener.work.sizeRequest - before) for the one that opened it.")
        LayoutCounts.charging(opener) { close(host, new) }
        try check(new.work.sizeRequest > opened && opener.work.sizeRequest == before,
                  "Closing it counted \(new.work.sizeRequest - opened) size requests for itself and \(opener.work.sizeRequest - before) for the one that opened it.")
    }
}
