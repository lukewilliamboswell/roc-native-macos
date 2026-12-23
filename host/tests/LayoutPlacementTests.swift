import AppKit
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

/// The layout rules in AppKit's own views: scroll bars, windows and right to
/// left.
@MainActor
enum LayoutPlacementTests {
    static let cases: [Case] = [
        Case("LayoutPlacementTests.rightToLeftInsideNativeViews") { try rightToLeftInsideNativeViews() },
        Case("LayoutPlacementTests.scrollBarTakesRoomFromTheContent") { try scrollBarTakesRoomFromTheContent() },
        Case("LayoutPlacementTests.pageLeavesRoomForItsScrollBar") { try pageLeavesRoomForItsScrollBar() },
        Case("LayoutPlacementTests.windowIsAsTallAsItsTextAtItsNewWidth") { try windowIsAsTallAsItsTextAtItsNewWidth() },
        Case("LayoutPlacementTests.narrowerWindowKeepsRoomForItsText") { try narrowerWindowKeepsRoomForItsText() },
        Case("LayoutPlacementTests.fixedHeightCutsItsContent", process: .own) { try fixedHeightCutsItsContent() },
        Case("LayoutPlacementTests.onlyAnotherEnvironmentMeasuresAgain") { try onlyAnotherEnvironmentMeasuresAgain() },
        Case("LayoutPlacementTests.newControlSizeMovesOnlyTheControl") { try newControlSizeMovesOnlyTheControl() },
        Case("LayoutPlacementTests.scrolledTilesKeepNoItems") { try scrolledTilesKeepNoItems() },
    ]

    private static func elem(_ name: String, _ id: UInt32, in parent: UInt32) -> [UInt8] { AlertTests.elem(name, id, in: parent) }
    private static func attr(_ name: String, _ value: String, at id: UInt32) -> [UInt8] { AlertTests.attr(name, value, at: id) }
    private static func text(_ value: String, _ id: UInt32, in parent: UInt32) -> [UInt8] { AlertTests.text(value, id, in: parent) }

    private static func box(_ id: UInt32, in parent: UInt32, _ width: String, _ height: String) -> [UInt8] {
        elem("ui-box", id, in: parent) + attr("width", width, at: id) + attr("height", height, at: id)
    }

    private static func lines(_ count: Int, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        elem("ui-text", id, in: parent) + attr("overflow", "wrap", at: id)
            + text(String(repeating: "Some words that wrap. ", count: count), id + 100, in: id)
    }

    private static func place(_ host: Host) {
        host.primaryWindow.window.contentView?.needsLayout = true
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The page's own scroll view.
    private static func page(_ host: Host) throws -> PageView {
        try require((host.node(1).item?.root.region as? NSView)?.enclosingScrollView as? PageView, "Missing the page.")
    }

    private static func rightToLeftInsideNativeViews() throws {
        try AlertTests.withHost { host in
            host.apply(commandBatch(
                elem("ui-vstack", 1, in: 0), attr("width", "fixed:300", at: 1),
                elem("ui-group-box", 2, in: 1), attr("title", "Group", at: 2),
                attr("padding", "0 0 0 0", at: 2), attr("width", "fixed:300", at: 2),
                box(3, in: 2, "fixed:40", "fixed:20"), elem("ui-split", 4, in: 1),
                attr("width", "fixed:300", at: 4), attr("height", "fixed:80", at: 4),
                box(5, in: 4, "fixed:40", "fixed:20"), box(6, in: 4, "fixed:40", "fixed:20"), elem("ui-scroll", 7, in: 1),
                attr("width", "fixed:300", at: 7), attr("height", "fixed:80", at: 7),
                attr("axis", "both", at: 7), box(8, in: 7, "fixed:40", "fixed:20")))
            let page = try page(host)
            page.document.userInterfaceLayoutDirection = .rightToLeft
            host.node(1).item?.forgetAll()
            page.place()
            for id in [3, 5, 6] as [UInt32] {
                let view = try require(host.node(id).view, "Missing view \(id)."), room = view.superview?.bounds.width ?? 0
                try check(abs(view.frame.maxX - room) < 1, "From right to left, view \(id) is at \(view.frame) of \(room).")
            }
            // The content of an area that scrolls sideways starts at the right.
            let area = try require(host.node(7).view as? ScrollBox, "Missing the scroll area.")
            try check(abs(area.document.frame.maxX - area.room.width) < 1, "The content is at \(area.document.frame) of \(area.room).")
        }
    }

    private static func scrollBarTakesRoomFromTheContent() throws {
        try AlertTests.withHost { host in
            host.apply(commandBatch(elem("ui-vstack", 1, in: 0), elem("ui-scroll", 2, in: 1), attr("width", "fixed:300", at: 2),
                attr("height", "fixed:80", at: 2), box(3, in: 2, "fill", "fixed:40")))
            let area = try require(host.node(2).view as? ScrollBox, "Missing the scroll area."), row = try require(host.node(3).view, "Missing the row.")
            @MainActor func fits(_ what: String) throws {
                try check(area.document.frame.width == area.room.width && row.frame.width == area.document.bounds.width,
                          "\(what), the content is \(area.document.frame.width) wide and its row \(row.frame.width), in \(area.room.width).")
            }
            area.autohidesScrollers = true
            area.scrollerStyle = .legacy
            try fits("Without a bar")
            let whole = area.room.width
            host.apply(commandBatch(attr("height", "fixed:200", at: 3)))
            try check(area.room.width < whole, "The bar took no room.")
            try fits("With a bar")
            area.scrollerStyle = .overlay
            try check(area.room.width == whole, "The bar kept its room.")
            try fits("With a bar over the content")
            area.scrollerStyle = .legacy
            try fits("With a bar again")
        }
    }

    private static func pageLeavesRoomForItsScrollBar() throws {
        try AlertTests.withHost { host in
            host.apply(commandBatch(
                elem("ui-vstack", 1, in: 0), attr("width", "fill", at: 1), box(2, in: 1, "fill", "fixed:4000")))
            let page = try page(host)
            for style in [NSScroller.Style.legacy, .overlay, .legacy] {
                page.scrollerStyle = style
                try check(page.document.frame.width == page.room.width,
                          "With the style \(style.rawValue), the page is \(page.document.frame.width) wide in \(page.room.width).")
            }
        }
    }

    private static func windowIsAsTallAsItsTextAtItsNewWidth() throws {
        let declared = elem("ui-window", 90, in: 0) + attr("window-title", "text:Text", at: 90)
        for (parent, start) in [(0, []), (90, declared)] as [(UInt32, [UInt8])] {
            try AlertTests.withHost { host in
                host.apply(commandBatch(
                    start, elem("ui-vstack", 1, in: parent), box(2, in: 1, "fixed:700", "fixed:20"), lines(60, 3, in: 1)))
                let owner = host.primaryWindow
                @MainActor func fits(_ what: String) throws {
                    let page = try page(host), wanted = page.fit(width: Double(owner.usableContentSize.width)).height
                    try check(owner.usableContentSize.height >= wanted && page.document.frame.height <= page.room.height,
                              "\(what), a page that needs \(wanted) points is in a window \(owner.usableContentSize) in size.")
                }
                try fits("At first")
                let wide = owner.usableContentSize.width
                host.apply(commandBatch(attr("width", "fixed:330", at: 2)))
                try check(owner.usableContentSize.width < wide, "The window kept its width \(wide).")
                try fits("After it became narrower")
            }
        }
    }

    private static func narrowerWindowKeepsRoomForItsText() throws {
        try AlertTests.withHost { host in
            host.apply(commandBatch(
                elem("ui-vstack", 1, in: 0), attr("height", "fill", at: 1), lines(40, 2, in: 1)))
            let owner = host.primaryWindow, page = try page(host)
            var last = 0.0
            for width in [700.0, 500, 340, 600] {
                let asked = owner.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: 10)).size
                let given = owner.window.contentRect(forFrameRect: NSRect(origin: .zero, size: owner.userResizeFrame(asked))).size
                let wanted = page.fit(width: Double(given.width)).height
                try check(given.width == width && abs(given.height - wanted) < 1 && given.height != last,
                          "The person can make a window \(width) wide \(given) in size, and its text needs \(wanted).")
                last = given.height
            }
        }
    }

    private static func fixedHeightCutsItsContent() throws {
        WorkSentry.start()
        try AlertTests.withHost { host in
            host.apply(commandBatch(elem("ui-vstack", 1, in: 0), box(2, in: 1, "fixed:200", "fixed:30"), lines(20, 3, in: 2),
                box(4, in: 1, "fixed:200", "fixed:60"), lines(1, 5, in: 4), elem("ui-text", 6, in: 1),
                attr("height", "fixed:6", at: 6), text("Name", 7, in: 6)))
            let cut = try require(host.node(2).view, "Missing the box."), whole = try require(host.node(4).view, "Missing the box.")
            let line = try require(host.node(6).view, "Missing the text.")
            try check(cut.clipsToBounds && line.clipsToBounds, "Content that is too tall draws over its neighbour.")
            try check(host.node(2).item?.overflow?.has == 30 && host.node(4).item?.overflow == nil, "The wrong box has too little room.")
            try check(!host.node(1).view!.clipsToBounds && whole.clipsToBounds == Surface().clipsToBounds, "A view with room for its content cuts it.")
            try check(host.toldOverflow.count == 2 && host.toldOverflow.allSatisfy { $0.hasSuffix(" height") },
                      "The author was told of \(host.toldOverflow.sorted()).")
            let item = try require(host.node(2).item, "Missing the box's item.")
            for _ in 0..<3 { Host.applyFrame(item) }
            try check(Host.overflowed.count == 1, "Three placements listed the box \(Host.overflowed.count) times.")
            host.apply(commandBatch(attr("height", "fixed:900", at: 2)))
            try check(host.node(2).item?.overflow == nil && cut.clipsToBounds == whole.clipsToBounds, "The box still cuts its content.")
        }
    }

    private static func onlyAnotherEnvironmentMeasuresAgain() throws {
        let wasInstalled = LayoutCounts.installed
        defer { if !wasInstalled { LayoutCounts.remove() } }
        LayoutCounts.install()
        try AlertTests.withHost { host in
            host.apply(commandBatch(
                elem("ui-vstack", 1, in: 0), lines(3, 2, in: 1), lines(3, 3, in: 1)))
            let owner = host.primaryWindow, content = try require(owner.window.contentView, "Missing the content.")
            @MainActor func measured(_ change: () -> Void) -> Int64 {
                let before = owner.work.viewMeasure
                change()
                host.syncWindows()
                place(host)
                return owner.work.viewMeasure - before
            }
            let other: NSAppearance.Name = content.effectiveAppearance.name == .darkAqua ? .aqua : .darkAqua
            let painted = measured { content.appearance = NSAppearance(named: other) }
            try check(painted == 0, "Another appearance measured \(painted) controls, whose sizes stay the same.")
            let region = try require(owner.page.document.superview, "Missing the page.")
            @MainActor func joinAgain() {
                owner.page.document.removeFromSuperview()
                region.addSubview(owner.page.document)
            }
            let same = measured(joinAgain)
            try check(same == 0, "The same window measured \(same) controls again.")
            let turned = measured {
                owner.page.document.userInterfaceLayoutDirection = .rightToLeft
                joinAgain()
            }
            try check(turned >= 2, "The other direction measured \(turned) of 2 controls.")
        }
        try AlertTests.withHost { host in
            host.apply(commandBatch(elem("ui-window", 1, in: 0), lines(3, 2, in: 1), elem("ui-status-bar", 5, in: 1), lines(1, 6, in: 5)))
            let owner = host.primaryWindow, bar = try require(host.node(5).view, "Missing the status bar.")
            let content = try require(bar.superview, "The status bar is in no window."), before = owner.work.viewMeasure
            bar.removeFromSuperview()
            bar.userInterfaceLayoutDirection = .rightToLeft
            content.addSubview(bar)
            host.syncWindows()
            place(host)
            try check(owner.work.viewMeasure > before, "The other direction measured no control of the status bar.")
        }
    }

    /// AppKit gives a control its new size in a window, so a detached one goes
    /// into another for a moment. It comes back to its place, and alone.
    private static func newControlSizeMovesOnlyTheControl() throws {
        final class Counting: NSTextField {
            var moves = 0
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moves += 1 }
        }
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let parent = NSView(), others = [Counting(), Counting()]
        for place in 0...2 {
            let control = NSSwitch()
            parent.subviews = others
            var wanted: [NSView] = others
            wanted.insert(control, at: place)
            parent.subviews = wanted
            for other in others { other.moves = 0 }
            host.applyControlSize(control, "mini", font: false)
            try check(parent.subviews == wanted, "The control came back to another place than \(place).")
            try check(others.allSatisfy { $0.moves == 0 }, "The new size of one control moved the others beside it.")
        }
    }

    private static func scrolledTilesKeepNoItems() throws {
        for count in [100, 400] as [UInt32] {
            try AlertTests.withHost(deferredWindow: false) { host in
                var batch = [UInt8(0)] + elem("ui-vstack", 1, in: 0) + elem("ui-tiles", 2, in: 1)
                for (name, value) in [("label", "Places"), ("tile-size", "80 24"), ("width", "fixed:200"), ("height", "fixed:60")] {
                    batch += attr(name, value, at: 2)
                }
                for tile in 0..<count {
                    batch += elem("ui-tile", 1_000 + 3 * tile, in: 2) + elem("ui-text", 1_001 + 3 * tile, in: 1_000 + 3 * tile)
                        + text("Tile \(tile)", 1_002 + 3 * tile, in: 1_001 + 3 * tile)
                }
                host.apply(batch)
                let tiles = try require(host.node(2).view as? TilesBox, "Missing the tiles.")
                place(host)
                var seen = Set<UInt32>()
                for step in 0...count / 2 {
                    tiles.collection.scroll(NSPoint(x: 0, y: CGFloat(step) * 30))
                    tiles.collection.layoutSubtreeIfNeeded()
                    try MainLoop.wait { host.pending.posted == 0 }
                    for tile in 0..<count where host.node(1_000 + 3 * tile).item != nil { seen.insert(tile) }
                }
                let held = (0..<count).filter { host.node(1_000 + 3 * $0).item != nil }.count
                let shown = (0..<count).filter { host.node(1_000 + 3 * $0).view != nil }.count
                try check(seen.count > 40, "Only \(seen.count) of \(count) tiles were ever shown.")
                try check(held == shown && held < 40, "After scrolling over \(seen.count) tiles, \(held) have items and \(shown) have views.")
            }
        }
    }
}
