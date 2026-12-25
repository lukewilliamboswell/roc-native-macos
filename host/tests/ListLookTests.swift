import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// Lists, outlines, tiles and text areas without AppKit's frame, over what lies behind them.
@MainActor
enum ListLookTests {
    static let cases: [Case] = [
        Case("ListLookTests.contentReachesTheEdges") { try contentReachesTheEdges() },
        Case("ListLookTests.rowsKeepInsideTheCornersOfTheirBox") { try rowsKeepInsideTheCornersOfTheirBox() },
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
}
