import AppKit
@testable import HostCore
import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// Lists, outlines, tiles and text areas without AppKit's frame, over what lies behind them.
@MainActor
enum ListLookTests {
    static let cases: [Case] = [
        Case("ListLookTests.contentReachesTheEdges") { try contentReachesTheEdges() },
        Case("ListLookTests.rowsKeepInsideTheCornersOfTheirBox") { try rowsKeepInsideTheCornersOfTheirBox() },
        Case("ListLookTests.rowsHaveALeastHeight") { try rowsHaveALeastHeight() },
        Case("ListLookTests.aSelectedTileHasRoomAndARing") { try aSelectedTileHasRoomAndARing() },
        Case("ListLookTests.theHeaderTakesTheBackground") { try theHeaderTakesTheBackground() },
        Case("ListLookTests.linesBeginAtTheFirstText") { try linesBeginAtTheFirstText() },
        Case("ListLookTests.linesGoOnBelowTheRows") { try linesGoOnBelowTheRows() },
        Case("ListLookTests.linesDivideTheRowsToo") { try linesDivideTheRowsToo() },
        Case("ListLookTests.linesHaveTheirColor") { try linesHaveTheirColor() },
        Case("ListLookTests.linesGetStronger") { try linesGetStronger() },
        Case("ListLookTests.linesDivideNamedColumns") { try linesDivideNamedColumns() },
    ]

    private static let kinds = ["ui-list", "ui-outline", "ui-tiles", "ui-text-area"]

    /// A `kind` of 200 by 120 points, unless `attrs` say otherwise, in a box without padding.
    private static func batch(_ kind: String, _ attrs: [(String, String)], radius: Int = 0) -> [UInt8] {
        var batch: [UInt8] = [0] + AlertTests.elem("ui-box", 1, in: 0)
        for (name, value) in [("fill", "red"), ("radius", String(radius)), ("padding", "0 0 0 0")] { batch += AlertTests.attr(name, value, at: 1) }
        batch += AlertTests.elem(kind, 2, in: 1)
        for (name, value) in [("width", "fixed:200"), ("height", "fixed:120")] + attrs { batch += AlertTests.attr(name, value, at: 2) }
        if kind == "ui-tiles" { batch += AlertTests.attr("tile-size", "40 20", at: 2) }
        guard kind != "ui-text-area" else { return batch }
        batch += AlertTests.elem(["ui-list": "ui-row", "ui-outline": "ui-outline-row", "ui-tiles": "ui-tile"][kind] ?? "", 3, in: 2)
        if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: 3) + AlertTests.attr("disclosure", "leaf", at: 3) }
        return batch + AlertTests.attr("selected", "true", at: 3) + AlertTests.elem("ui-text", 4, in: 3) + AlertTests.text("Row", 5, in: 4)
    }

    private static func picture(_ host: Host) throws -> NSBitmapImageRep {
        host.sync()
        let box = try require(host.node(1).view, "Missing box.")
        box.window?.contentView?.layoutSubtreeIfNeeded()
        box.displayIfNeeded()
        let picture = try require(box.bitmapImageRepForCachingDisplay(in: box.bounds), "No picture.")
        box.cacheDisplay(in: box.bounds, to: picture)
        return picture
    }

    private static func isRed(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB) else { return false }
        return color.redComponent > 0.8 && color.greenComponent < 0.5 && color.alphaComponent == 1
    }

    /// Without a frame the content has all of the room, and a clear background shows the box.
    private static func contentReachesTheEdges() throws {
        for kind in kinds {
            for (attrs, inset, clear) in [([], 1, false), ([("border", "none")], 0, false),
                                          ([("border", "none"), ("background", "clear")], 0, true)] as [([(String, String)], CGFloat, Bool)] {
                try AlertTests.withHost { host in
                    host.apply(batch(kind, attrs))
                    let picture = try picture(host)
                    let scroll = try require(host.node(2).view as? NSScrollView, "Missing \(kind).")
                    try check(scroll.contentView.frame == scroll.bounds.insetBy(dx: inset, dy: inset),
                              "The content of a \(kind) with \(attrs) is at \(scroll.contentView.frame) in \(scroll.bounds).")
                    let below = picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh - 12)
                    try check(isRed(below) == clear, "Below the content of a \(kind) with \(attrs) is \(below.map { "\($0)" } ?? "nothing").")
                }
            }
        }
    }

    /// The box cuts a frameless list along its rounded corners: the background, the
    /// selected first row that reaches from edge to edge, and the last one.
    private static func rowsKeepInsideTheCornersOfTheirBox() throws {
        // A box with a shadow doesn't clip, and a view inside it does. This shadow can't be seen.
        for (kind, shadow) in [("ui-list", "none"), ("ui-outline", "none"), ("ui-list", "drop:10 0 8 0:label"), ("ui-outline", "drop:10 0 8 0:label")] {
            try AlertTests.withHost { host in
                host.apply(batch(kind, [("width", "fill"), ("border", "none"), ("style", "full-width"), ("background", "teal")], radius: 16) + AlertTests.attr("shadow", shadow, at: 1))
                let picture = try picture(host)
                let box = try require(host.node(1).view as? Surface, "Missing box."), scroll = try require(host.node(2).view as? NSScrollView, "Missing \(kind).")
                try check(scroll.frame == box.bounds && (box.inside ?? box).clipsToBounds, "The \(kind) is at \(scroll.frame) in \(box.bounds), and nothing clips it.")
                let (right, bottom) = (picture.pixelsWide - 1, picture.pixelsHigh - 1)
                let corners = [(0, 0), (right, 0), (0, bottom), (right, bottom)].map { picture.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? -1 }
                try check(corners == [0, 0, 0, 0] && picture.colorAt(x: right / 2, y: 2)?.alphaComponent == 1, "With the shadow \(shadow), the corners of a \(kind) have the opacity \(corners).")
            }
        }
    }

    /// The selection reaches into the padding and the gaps, and the content stays where the
    /// app put it. The ring is there only while the tiles have the keyboard.
    private static func aSelectedTileHasRoomAndARing() throws {
        for (padding, room) in [("12 12 12 12", 4), ("0 0 0 0", 0)] as [(String, CGFloat)] {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply(batch("ui-tiles", [("border", "none"), ("padding", padding), ("background", "adaptive:ffffff:ffffff"), ("tint", "adaptive:008000:008000")]))
                host.sync()
                let window = try require(host.primaryWindow.window as? HostWindow, "Missing window."), tiles = try require(host.node(2).view as? TilesBox, "Missing tiles.")
                window.contentView?.layoutSubtreeIfNeeded()
                let tile = try require(tiles.visibleCells().first, "Missing tile."), content = try require(tile.subviews.last, "Missing content.")
                let selection = try require(tile.subviews.first { $0 !== content }, "Missing selection.")
                let edge: CGFloat = padding == "0 0 0 0" ? 0 : 12
                let around = NSRect(x: edge, y: edge, width: 40, height: 20).insetBy(dx: -room, dy: -room)
                try check(content.convert(content.bounds, to: tiles.collection) == NSRect(x: edge, y: edge, width: 40, height: 20),
                          "The content is at \(content.convert(content.bounds, to: tiles.collection)).")
                try check(selection.convert(selection.bounds, to: tiles.collection) == around, "The selection is at \(selection.frame) of its tile.")
                /// The green and the red at the middle of the upper edge, and the red at the corner.
                @MainActor func look(isKey: Bool) throws -> (green: CGFloat, red: CGFloat, corner: CGFloat) {
                    window.pictured = (isKey, isKey)
                    defer { window.pictured = nil }
                    let picture = try require(selection.bitmapImageRepForCachingDisplay(in: selection.bounds), "No picture.")
                    selection.cacheDisplay(in: selection.bounds, to: picture)
                    let top = try require(picture.colorAt(x: picture.pixelsWide / 2, y: 1)?.usingColorSpace(.sRGB), "No colour.")
                    return (top.greenComponent, top.redComponent, picture.colorAt(x: 0, y: 0)?.alphaComponent ?? 1)
                }
                @MainActor func filled(_ shape: String) throws -> Int {
                    host.apply([0] + AlertTests.attr("selection-shape", shape, at: 2))
                    let picture = try require(selection.bitmapImageRepForCachingDisplay(in: selection.bounds), "No picture.")
                    selection.cacheDisplay(in: selection.bounds, to: picture)
                    return (0..<picture.pixelsHigh).reduce(0) { sum, y in sum + (0..<picture.pixelsWide).count { (picture.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.05 } }
                }
                let shapes = try ["square", "rounded:3", "automatic", "pill"].map { try filled($0) }, most = try filled("rounded:99")
                try check(zip(shapes, shapes.dropFirst()).allSatisfy(>) && most == shapes.last, "The shapes of a tile have \(shapes) pixels, and the largest radius \(most).")
                host.apply([0] + AlertTests.attr("selection-shape", "automatic", at: 2))
                let away = try look(isKey: true)
                _ = window.makeFirstResponder(tiles.collection)
                let focused = try look(isKey: true), behind = try look(isKey: false)
                try check(focused.green - focused.red > 0.2 && focused.corner < 0.5, "With the focus the edge is \(focused).")
                try check(abs(away.green - away.red) < 0.02 && abs(behind.green - behind.red) < 0.02, "Without the focus the edge is \(away), and \(behind) in a window behind.")
            }
        }
    }

    private static let columns = "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\ncity\t110\t40\t180\tleading\tresizable\tunsortable\tCity"

    /// A low row grows to the least height, a high one keeps its own, and so does a heading.
    private static func rowsHaveALeastHeight() throws {
        for (kind, named) in [("ui-list", false), ("ui-list", true), ("ui-outline", false), ("ui-outline", true)] {
            var heights: [[CGFloat]] = []
            for least in [nil, "40"] as [String?] {
                try AlertTests.withHost { host in
                    var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0) + AlertTests.attr("height", "fixed:300", at: 1)
                    if named { batch += AlertTests.attr("columns", columns, at: 1) }
                    if let least { batch += AlertTests.attr("min-row-height", least, at: 1) }
                    let isList = kind == "ui-list"
                    for (index, high) in [20, 80, 20].enumerated() {
                        let row = UInt32(10 * (index + 1)), isHeading = isList && index == 2
                        batch += AlertTests.elem(isList ? "ui-row" : "ui-outline-row", row, in: 1)
                        if isHeading { batch += AlertTests.attr("kind", "section", at: row) }
                        if !isList { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                        for cell in 1...(named && !isHeading ? 2 : 1) as ClosedRange<UInt32> {
                            batch += AlertTests.elem("ui-box", row + cell, in: row) + AlertTests.attr("width", "fixed:20", at: row + cell)
                                + AlertTests.attr("height", "fixed:\(high)", at: row + cell)
                        }
                    }
                    host.apply(batch)
                    host.sync()
                    let table = try require((host.node(1).view as? NSScrollView)?.documentView as? NSTableView, "Missing \(kind).")
                    table.layoutSubtreeIfNeeded()
                    heights.append((0..<3).map { table.rect(ofRow: $0).height })
                    let first = try require(host.node(11).view, "The first row has no box."), row = try require(table.rowView(atRow: 0, makeIfNecessary: true), "No first row.")
                    let middle = first.convert(first.bounds, to: row).midY
                    try check(abs(middle - row.bounds.midY) <= 0.5, "The box of a low row is at \(middle) in \(row.bounds) with \(least ?? "no") least height.")
                }
            }
            let usual = heights[0], raised = heights[1]
            try check(usual[0] == 28 && raised == [40, usual[1], kind == "ui-list" ? usual[2] : 40],
                      "The rows of a \(kind)\(named ? " with columns" : "") are \(usual) high, and \(raised) with a least height of 40.")
        }
    }

    /// The first column of pixels of the line under each of four rows, or nil without one. Each row
    /// has a box of 40 points before two texts, and the selection moved from the second to the last.
    private static func lineStarts(_ kind: String, _ attrs: [(String, String)]) throws -> [Int?] {
        var starts: [Int?] = []
        try AlertTests.withHost { host in
            host.primaryWindow.window.appearance = NSAppearance(named: .aqua)
            var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
            for (name, value) in [("width", "fixed:300"), ("height", "fixed:200"), ("style", "inset"), ("border", "none"), ("grid", "solid none")] + attrs { batch += AlertTests.attr(name, value, at: 1) }
            for index in 0..<5 {
                let row = UInt32(10 * (index + 1))
                batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 1)
                if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                if index == 1 { batch += AlertTests.attr("selected", "true", at: row) }
                batch += AlertTests.elem("ui-box", row + 1, in: row) + AlertTests.attr("height", "fixed:16", at: row + 1) + AlertTests.attr("width", "fixed:40", at: row + 1)
                for text in [row + 2, row + 4] { batch += AlertTests.elem("ui-text", text, in: row) + AlertTests.text("MM", text + 1, in: text) }
            }
            host.apply(batch)
            let scroll = try require(host.node(1).view as? NSScrollView, "Missing \(kind)."), table = try require(scroll.documentView as? NSTableView, "Missing table.")
            @MainActor func show() {
                host.sync()
                scroll.window?.contentView?.layoutSubtreeIfNeeded()
                host.primaryWindow.window.display()
            }
            show()
            host.apply([0] + AlertTests.attr("selected", "false", at: 20) + AlertTests.attr("selected", "true", at: 50))
            show()
            let picture = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
            scroll.cacheDisplay(in: scroll.bounds, to: picture)
            let scale = CGFloat(picture.pixelsWide) / scroll.bounds.width
            for row in 0..<3 {
                let end = Int(scroll.convert(table.rect(ofRow: row), from: table).maxY * scale)
                let long = (end - 4...end + 2).lazy.map { y in (0..<picture.pixelsWide).filter { (picture.colorAt(x: $0, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.95 } }.first { $0.count > picture.pixelsWide / 3 }
                starts.append(long?.first.map { Int(CGFloat($0) / scale) })
            }
            let text = try require(host.node(12).view, "No text.")
            starts.append(Int(scroll.convert(text.bounds, from: text).minX))
        }
        return starts
    }

    /// The box before the text has no line, also after the selection was in a neighbour.
    private static func linesBeginAtTheFirstText() throws {
        for (kind, tint) in [("ui-list", "standard"), ("ui-list", "purple"), ("ui-outline", "purple")] {
            let starts = try lineStarts(kind, tint == "standard" ? [] : [("tint", tint)])
            let text = try require(starts[3], "No text.")
            try check(starts.prefix(3).allSatisfy { $0.map { abs($0 - text) <= 3 } ?? false }, "The lines of a \(kind) with the tint \(tint) begin at \(starts.prefix(3)), and the text at \(text).")
        }
    }

    /// A list or an outline of 300 points with lines, and rows of the heights that a case gives.
    @MainActor
    private struct Ruled {
        let kind: String, host: Host
        var hasColumns = false
        var scroll: NSScrollView { get throws { try require(host.node(1).view as? NSScrollView, "Missing \(kind).") } }
        var table: NSTableView { get throws { try require(scroll.documentView as? NSTableView, "Missing table.") } }

        func row(_ id: UInt32, high: Int) -> [UInt8] {
            var batch = AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", id, in: 1)
            if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: id) + AlertTests.attr("disclosure", "leaf", at: id) }
            batch += AlertTests.elem("ui-box", id + 1, in: id)
            batch += AlertTests.attr("height", "fixed:\(high)", at: id + 1)
            batch += AlertTests.attr("width", "fixed:20", at: id + 1)
            return batch + (hasColumns ? AlertTests.elem("ui-box", id + 2, in: id) : [])
        }

        func open(_ attrs: [(String, String)]) {
            host.primaryWindow.window.appearance = NSAppearance(named: .aqua)
            var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
            let usual = [("width", "fixed:300"), ("height", "fixed:300"), ("style", "plain"), ("border", "none")]
            for (name, value) in usual + attrs { batch += AlertTests.attr(name, value, at: 1) }
            batch += row(10, high: 24)
            batch += row(20, high: 40)
            host.apply(batch)
        }

        /// How dark each point of a column of the picture is, without what lies behind the list.
        func shades() throws -> [CGFloat] {
            host.sync()
            let scroll = try scroll
            scroll.window?.contentView?.layoutSubtreeIfNeeded()
            scroll.window?.display()
            let picture = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
            scroll.cacheDisplay(in: scroll.bounds, to: picture)
            let height = Int(scroll.bounds.height), scale = picture.pixelsHigh / height
            return (0..<height).map { y in
                guard let color = picture.colorAt(x: picture.pixelsWide - 20 * scale, y: y * scale)?.usingColorSpace(.sRGB) else { return 0 }
                return color.alphaComponent * (1 - color.greenComponent)
            }
        }

        /// The lines are at the ends of the rows, and as far apart down to the end of the list.
        func look(_ when: String) throws {
            let shades = try shades(), scroll = try scroll
            let table = try require(scroll.documentView as? NSTableView, "Missing table.")
            let lines = shades.indices.dropFirst().filter { shades[$0] > shades[$0 - 1] + 0.05 }
            var ends: [Int] = []
            for row in 0..<table.numberOfRows {
                let end = Int(scroll.convert(table.rect(ofRow: row), from: table).maxY) - 1
                if end > 0, end < shades.count { ends.append(end) }
            }
            let last = ends.last ?? 0, below = lines.filter { $0 > last }
            let steps = Set(zip(below, below.dropFirst()).map { $1 - $0 })
            let reach = below.isEmpty ? shades.count - last < 45 : steps.count <= 1 && shades.count - (below.last ?? 0) < 45
            try check(ends.allSatisfy(lines.contains) && lines.count == ends.count + below.count && reach,
                      "\(when), a \(kind) has lines at \(lines), and its rows end at \(ends).")
            guard table.usesAlternatingRowBackgroundColors else { return }
            // Every other row has a stripe, also where there is no row.
            for (index, (from, to)) in zip([last] + below, below).enumerated() {
                let isDark = shades[(from + to) / 2] > 0.02, row = table.numberOfRows + index
                try check(isDark == (row % 2 == 1), "\(when), the empty row \(row) of a \(kind) has \(isDark ? "a" : "no") stripe.")
            }
        }
    }

    /// Whether the list has just opened or its rows changed, and whatever AppKit has drawn before.
    private static func linesGoOnBelowTheRows() throws {
        for kind in ["ui-list", "ui-outline"] {
            for attrs in [[], [("background", "clear")], [("stripes", "striped")]] {
                try AlertTests.withHost { host in
                    let list = Ruled(kind: kind, host: host)
                    list.open(attrs + [("grid", "solid none")])
                    try list.look("When it opens")
                    host.apply([0] + list.row(30, high: 24))
                    try list.look("With a new row")
                    // In a window on a screen a new row fades in, and at the end of that AppKit takes the lines below it away.
                    let table = try list.table
                    table.beginUpdates()
                    table.removeRows(at: [2], withAnimation: .effectFade)
                    table.insertRows(at: [2], withAnimation: .effectFade)
                    table.endUpdates()
                    host.primaryWindow.window.display()
                    let views = table.subviews.count
                    try MainLoop.wait { table.subviews.count < views }
                    try list.look("Once the new row has faded in")
                    host.apply([0] + AlertTests.remove(30))
                    try list.look("Without that row")
                    host.apply([0] + AlertTests.attr("height", "fixed:420", at: 1))
                    try list.look("When it is higher")
                    var more: [UInt8] = [0]
                    for index in 4..<40 as Range<UInt32> { more += list.row(index * 10, high: index % 2 == 0 ? 24 : 32) }
                    host.apply(more)
                    _ = try list.shades()
                    try list.scroll.documentView?.scroll(NSPoint(x: 0, y: 200))
                    try list.look("When it has scrolled")
                }
            }
        }
    }

    /// The colour of the line under the first row and of one below the rows.
    private static func lineColors(_ kind: String, _ attrs: [(String, String)]) throws -> [NSColor] {
        var colors: [NSColor] = []
        try AlertTests.withHost { host in
            let list = Ruled(kind: kind, host: host)
            list.open(attrs + [("grid", "solid none")])
            _ = try list.shades()
            let scroll = try list.scroll, table = try require(scroll.documentView as? NSTableView, "Missing table.")
            let picture = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
            scroll.cacheDisplay(in: scroll.bounds, to: picture)
            let scale = picture.pixelsHigh / Int(scroll.bounds.height)
            let first = Int(table.rect(ofRow: 0).maxY), last = Int(table.rect(ofRow: 1).maxY)
            let step = Int(table.rowHeight + table.intercellSpacing.height)
            for y in [first, last + step] {
                colors.append(try require(picture.colorAt(x: picture.pixelsWide - 20 * scale, y: (y - 1) * scale)?.usingColorSpace(.sRGB), "No line."))
            }
        }
        return colors
    }

    /// The app's colour is under the rows and below them, drawn once also if it lets the ground through.
    private static func linesHaveTheirColor() throws {
        for kind in ["ui-list", "ui-outline"] {
            for ground in ["adaptive:FFFFFF:FFFFFF", "clear"] {
                let colors = try lineColors(kind, [("background", ground), ("grid-tint", "adaptive:00C000:00C000")])
                try check(colors.allSatisfy { $0.greenComponent > 0.6 && $0.redComponent < 0.5 && $0.blueComponent < 0.5 }, "The lines of a \(kind) on \(ground) are \(colors).")
            }
            let faint = try lineColors(kind, [("background", "clear"), ("grid-tint", "separator")])
            try check(abs(faint[0].alphaComponent - faint[1].alphaComponent) < 0.03, "The lines of a clear \(kind) are \(faint).")
        }
    }

    /// The shade of the lines between columns by their place, in each row and at two heights below the rows.
    private static func columnLines(_ list: Ruled) throws -> [[Int: CGFloat]] {
        _ = try list.shades()
        let scroll = try list.scroll, table = try require(scroll.documentView as? NSTableView, "Missing table.")
        let picture = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
        scroll.cacheDisplay(in: scroll.bounds, to: picture)
        let scale = picture.pixelsHigh / Int(scroll.bounds.height)
        let rows: [CGFloat] = (0..<table.numberOfRows).map { scroll.convert(table.rect(ofRow: $0), from: table).midY + 6 }
        let end = scroll.convert(table.rect(ofRow: table.numberOfRows - 1), from: table).maxY
        return try (rows + [end + 8, end + 50]).map { y in
            var found: [Int: CGFloat] = [:]
            for x in 60..<Int(scroll.bounds.width) - 4 {
                let color = try require(picture.colorAt(x: x * scale, y: Int(y) * scale)?.usingColorSpace(.sRGB), "No pixel.")
                let shade = color.alphaComponent * (1 - color.redComponent)
                if shade > 0.05 { found[x] = shade }
            }
            return found
        }
    }

    /// The lines between columns go down through the rows and on below them, once and in one colour.
    private static func linesDivideTheRowsToo() throws {
        for kind in ["ui-list", "ui-outline"] {
            for ground in ["adaptive:FFFFFF:FFFFFF", "clear"] {
                for tint in ["standard", "purple"] {
                    for line in ["standard", "adaptive:00C000:00C000", "separator"] {
                        try AlertTests.withHost { host in
                            let list = Ruled(kind: kind, host: host, hasColumns: true)
                            list.open([("columns", columns), ("grid", "solid solid"), ("grid-tint", line), ("background", ground), ("tint", tint)])
                            for when in ["at opening", "with a new row and a wider column"] {
                                let lines = try columnLines(list), below = try require(lines.last, "No lines.")
                                let edge = Int(try list.table.rect(ofColumn: 0).maxX)
                                let isSame = lines.allSatisfy { row in
                                    row.keys.sorted() == below.keys.sorted() && row.allSatisfy { abs($0.value - (below[$0.key] ?? 0)) < 0.04 }
                                }
                                try check(below.keys.contains { abs($0 - edge) <= 1 } && isSame, "A \(kind) on \(ground) with the tint \(tint) and \(line) lines has these between its columns \(when), and an edge at \(edge): \(lines).")
                                host.apply([0] + list.row(30, high: 24))
                                // The lines go with the edge of a column that a person makes wider.
                                try list.table.tableColumns[0].width += 16
                                host.primaryWindow.window.display()
                            }
                        }
                    }
                }
            }
        }
    }

    private static func level(_ color: NSColor) -> CGFloat {
        func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        let red: CGFloat = linear(color.redComponent) * 0.2126
        let green: CGFloat = linear(color.greenComponent) * 0.7152
        let blue: CGFloat = linear(color.blueComponent) * 0.0722
        return red + green + blue + 0.05
    }

    /// With Increase Contrast a line has a contrast of 3 to 1, and one that has it stays as it is.
    private static func linesGetStronger() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try require(NSAppearance(named: name), "No appearance.")
            for ground in ["adaptive:FFFFFF:1B2036", "adaptive:808080:808080", "clear"] {
                for tint in ["adaptive:C9D6EF:36405E", "separator", "yellow"] {
                    let shown = GridLine.color(ColorWords.color(tint), on: ColorWords.color(ground), in: appearance, contrast: 3)
                    let behind = GridLine.color(.clear, on: ColorWords.color(ground), in: appearance, contrast: 1)
                    let levels = [level(shown), level(behind)].sorted(), contrast = levels[1] / levels[0]
                    try check(contrast >= 3, "A \(tint) line on \(ground) has a contrast of \(contrast) in \(name.rawValue).")
                }
            }
        }
        let aqua = try require(NSAppearance(named: .aqua), "No appearance.")
        let kept = GridLine.color(ColorWords.color("adaptive:004000:004000"), on: .white, in: aqua, contrast: 3)
        try check(abs(kept.greenComponent - 64 / 255) < 0.001 && kept.redComponent == 0, "A strong line became \(kept).")
    }

    /// Lines between columns need columns.
    private static func linesDivideNamedColumns() throws {
        for kind in ["ui-list", "ui-outline"] {
            for (named, lines) in [(false, .dashedHorizontalGridLineMask), (true, [.dashedHorizontalGridLineMask, .solidVerticalGridLineMask])] as [(Bool, NSTableView.GridLineStyle)] {
                try AlertTests.withHost { host in
                    host.apply([0] + AlertTests.elem(kind, 1, in: 0) + AlertTests.attr("grid", "dashed solid", at: 1) + (named ? AlertTests.attr("columns", columns, at: 1) : []))
                    let table = try require((host.node(1).view as? NSScrollView)?.documentView as? NSTableView, "Missing \(kind).")
                    try check(table.gridStyleMask == lines, "A \(kind)\(named ? " with columns" : "") has the lines \(table.gridStyleMask).")
                }
            }
        }
    }

    /// The header of an opaque list is as green as its rows, with the titles as AppKit draws
    /// them. Over a clear one, where the rows show under it, the strip is AppKit's.
    private static func theHeaderTakesTheBackground() throws {
        for kind in ["ui-list", "ui-outline"] {
            for (appearance, fill) in [(NSAppearance.Name.aqua, "adaptive:90ff90:104010"), (.darkAqua, "adaptive:90ff90:104010"), (.aqua, "clear")] {
                try AlertTests.withHost { host in
                    host.primaryWindow.window.appearance = NSAppearance(named: appearance)
                    var batch: [UInt8] = [0] + AlertTests.elem(kind, 2, in: 0)
                    for (name, value) in [("width", "fixed:200"), ("height", "fixed:120"), ("columns", columns), ("style", "full-width"), ("background", fill)] {
                        batch += AlertTests.attr(name, value, at: 2)
                    }
                    host.apply(batch)
                    host.sync()
                    let scroll = try require(host.node(2).view as? NSScrollView, "Missing \(kind)."), table = try require(scroll.documentView as? NSTableView, "Missing table.")
                    scroll.window?.contentView?.layoutSubtreeIfNeeded()
                    let header = try require(table.headerView, "Missing header.")
                    try check(header.frame.height > 20, "The header has \(header.frame).")
                    let picture = try require(header.bitmapImageRepForCachingDisplay(in: header.bounds), "No picture.")
                    header.cacheDisplay(in: header.bounds, to: picture)
                    let whole = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
                    scroll.cacheDisplay(in: scroll.bounds, to: whole)
                    let below = try require(whole.colorAt(x: whole.pixelsWide / 2, y: whole.pixelsHigh - 20)?.usingColorSpace(.sRGB), "No colour under the header.")
                    var green = 0, title = 0, all = 0, light = 0, shaded = 0
                    let isDark = appearance == .darkAqua
                    for y in stride(from: 4, to: picture.pixelsHigh - 4, by: 2) {
                        for x in stride(from: 0, to: picture.pixelsWide, by: 1) {
                            guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
                            all += 1
                            // The green of the dark list is about 0.3 in the picture.
                            if isDark, color.greenComponent > 0.4, color.greenComponent < 0.7 { light += 1 }
                            // AppKit's strip in a window that is not active takes 0.04 of a light green.
                            if !isDark, color.greenComponent > 0.8, color.greenComponent < below.greenComponent - 0.015 { shaded += 1 }
                            if color.greenComponent - max(color.redComponent, color.blueComponent) > 0.1 { green += 1 }
                            if isDark ? color.redComponent > 0.75 : color.greenComponent < 0.35 { title += 1 }
                        }
                    }
                    try check(fill == "clear" ? green == 0 : green * 10 > all * 8 && title > 20, "The header of a \(kind) on \(fill) in \(appearance.rawValue) has \(green) green pixels of \(all), and \(title) in the titles.")
                    try check(light * 10 < all, "The header of a dark \(kind) has \(light) of \(all) pixels that are lighter than its rows.")
                    try check(fill == "clear" || shaded * 10 < all, "The header of a light \(kind) has \(shaded) of \(all) pixels that are darker than its rows.")
                }
            }
        }
    }
}
