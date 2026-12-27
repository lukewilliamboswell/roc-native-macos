import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// The colour that an app gives the selected rows of a list or an outline.
@MainActor
enum ListTintTests {
    static let cases: [Case] = [
        Case("ListTintTests.theTintHasTheShapeOfAppKitsSelection") { try theTintHasTheShapeOfAppKitsSelection() },
        Case("ListTintTests.withoutTheFocusTheSelectionGoesWithTheGround") { try withoutTheFocusTheSelectionGoesWithTheGround() },
        Case("ListTintTests.aShapeIsAsWideAsAppKits") { try aShapeIsAsWideAsAppKits() },
        Case("ListTintTests.neighboursAreOneShape") { try neighboursAreOneShape() },
        Case("ListTintTests.textCanBeReadOnAnyTint") { try textCanBeReadOnAnyTint() },
        Case("ListTintTests.textOfAnyColourIsWhiteOnTheTint") { try textOfAnyColourIsWhiteOnTheTint() },
        Case("ListTintTests.textOfAnyColourIsWhiteOnAppKitsSelection") { try textOfAnyColourIsWhiteOnAppKitsSelection() },
    ]

    private static let kinds = ["ui-list", "ui-outline"]

    private static func listen(to event: String, _ handler: UInt32, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, event)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    /// A picture of four rows. The second is selected, and the third too for `both`, which only a list can do.
    private static func picture(_ kind: String, _ attrs: [(String, String)], _ appearance: NSAppearance.Name, focused: Bool, selected: Bool = true, both: Bool = false, text: [(String, String)]? = nil, pill: String? = nil) throws -> NSBitmapImageRep {
        var result: NSBitmapImageRep?
        try AlertTests.withHost { host in
            host.primaryWindow.window.appearance = NSAppearance(named: appearance)
            var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
            for (name, value) in [("width", "fixed:200"), ("height", "fixed:140"), ("border", "none")] + (both ? [("selection", "many")] : []) + attrs { batch += AlertTests.attr(name, value, at: 1) }
            for index in 0..<4 {
                let row = UInt32(10 * (index + 1))
                batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 1)
                if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                if selected, index == 1 || index == 2 && both { batch += AlertTests.attr("selected", "true", at: row) }
                if let text {
                    if let pill { batch += AlertTests.elem("ui-box", row + 3, in: row) + AlertTests.attr("fill", pill, at: row + 3) }
                    batch += AlertTests.elem("ui-text", row + 1, in: pill == nil ? row : row + 3) + AlertTests.text("MMMM", row + 2, in: row + 1)
                    for (name, value) in text { batch += AlertTests.attr(name, value, at: row + 1) }
                } else {
                    batch += AlertTests.elem("ui-box", row + 1, in: row) + AlertTests.attr("height", "fixed:16", at: row + 1)
                }
            }
            if both { batch += listen(to: "gesture", 6, at: 1) }
            host.apply(batch)
            host.sync()
            let scroll = try require(host.node(1).view as? NSScrollView, "Missing \(kind).")
            let table = try require(scroll.documentView as? NSTableView, "Missing table.")
            scroll.window?.contentView?.layoutSubtreeIfNeeded()
            try check(table.selectedRowIndexes == (!selected ? [] : both ? [1, 2] : [1]), "The \(kind) selected \(Array(table.selectedRowIndexes)).")
            table.enumerateAvailableRowViews { row, _ in row.isEmphasized = focused }
            // AppKit makes the layers of its own selection when it draws.
            host.primaryWindow.window.display()
            let picture = try require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds), "No picture.")
            scroll.cacheDisplay(in: scroll.bounds, to: picture)
            result = picture
        }
        return try require(result, "No picture.")
    }

    /// Where two pictures differ by more than rounding.
    private static func changes(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep) -> [Bool] {
        guard let a = one.bitmapData, let b = other.bitmapData, one.bytesPerRow == other.bytesPerRow, one.pixelsHigh == other.pixelsHigh else { return [] }
        let samples = one.samplesPerPixel
        // Every other pixel of the rows at the top is enough to see a shape.
        var changed: [Bool] = []
        for y in stride(from: 0, to: min(one.pixelsHigh, 160), by: 2) {
            for x in stride(from: 0, to: one.pixelsWide, by: 2) {
                let at = y * one.bytesPerRow + x * samples
                changed.append(abs(Int(a[at]) - Int(b[at])) + abs(Int(a[at + 1]) - Int(b[at + 1])) + abs(Int(a[at + 2]) - Int(b[at + 2])) > 18)
            }
        }
        return changed
    }

    /// The rounded ends of a row and the room beside it are where AppKit has them. The
    /// material that AppKit draws in a sidebar is in no picture, and has the shape of an inset row.
    private static func theTintHasTheShapeOfAppKitsSelection() throws {
        for (kind, style, appearance) in [("ui-list", "inset", NSAppearance.Name.aqua), ("ui-outline", "full-width", .darkAqua)] {
            let own = try picture(kind, [("style", style)], appearance, focused: true), none = try picture(kind, [("style", style)], appearance, focused: false)
            let tinted = try picture(kind, [("style", style), ("tint", "adaptive:008000:00a000")], appearance, focused: true)
            let shape = changes(own, none), wrong = zip(shape, changes(tinted, none)).count { $0 != $1 }
            try check(shape.count { $0 } > 1_000 && wrong <= 5, "In a \(style) \(kind) with \(appearance.rawValue), \(shape.count { $0 }) pixels are selected, and \(wrong) differ with a tint.")
        }
    }

    /// On a ground in a colour, the selection has the shape of AppKit's and more of the ground's colour.
    private static func withoutTheFocusTheSelectionGoesWithTheGround() throws {
        for kind in kinds {
            let ground = ("background", "adaptive:202080:202080")
            let own = try picture(kind, [("style", "inset"), ground], .darkAqua, focused: false), none = try picture(kind, [("style", "inset"), ground], .darkAqua, focused: false, selected: false)
            let shape = changes(own, none).count { $0 }
            let blue = (0..<own.pixelsHigh).contains { y in
                guard let color = own.colorAt(x: own.pixelsWide / 2, y: y), let before = none.colorAt(x: own.pixelsWide / 2, y: y) else { return false }
                return color.redComponent > before.redComponent + 0.05 && color.blueComponent > color.redComponent + 0.2
            }
            try check(shape > 1_000 && blue, "Without the focus, \(shape) pixels of a \(kind) are selected, and \(blue ? "blue" : "none is blue").")
        }
    }

    /// The app's shapes begin and end where AppKit's does at the middle of the row. A square one reaches the corners, and a pill leaves out more of them than AppKit.
    private static func aShapeIsAsWideAsAppKits() throws {
        for (kind, style, focused) in [("ui-list", "inset", false), ("ui-list", "full-width", true), ("ui-outline", "source-list", true)] {
            let looks = [("style", style), ("tint", "adaptive:004000:004000")]
            let none = try picture(kind, looks, .aqua, focused: focused, selected: false)
            let before = try require(none.bitmapData, "No pixels."), samples = none.samplesPerPixel
            func filled(_ shape: String) throws -> (wide: Int, all: Int, high: Int) {
                let own = try picture(kind, looks + [("selection-shape", shape)], .aqua, focused: focused), after = try require(own.bitmapData, "No pixels.")
                try check(own.bytesPerRow == none.bytesPerRow && own.pixelsHigh == none.pixelsHigh, "The pictures differ in size.")
                var rows: [Int] = []
                for y in stride(from: 0, to: min(own.pixelsHigh, 160), by: 2) {
                    func isFilled(_ x: Int) -> Bool {
                        let at = y * own.bytesPerRow + x * samples
                        return (0..<samples).contains { abs(Int(before[at + $0]) - Int(after[at + $0])) > 12 }
                    }
                    // From end to end, because the content of the row lies on the selection.
                    guard let first = (0..<own.pixelsWide).first(where: isFilled), let last = (0..<own.pixelsWide).last(where: isFilled) else { continue }
                    rows.append(last - first + 1)
                }
                return (rows.max() ?? 0, rows.reduce(0, +), rows.count)
            }
            let usual = try filled("automatic"), square = try filled("square"), pill = try filled("pill")
            let slightly = try filled("rounded:6"), most = try filled("rounded:99")
            try check(usual.wide > 100 && square.wide == usual.wide && pill.wide == usual.wide && square.high == usual.high,
                      "In a \(style) \(kind), focus \(focused), AppKit's selection is \(usual), a square one \(square) and a pill \(pill).")
            try check(square.all == square.wide * square.high && pill.all < square.all - 20 && pill.all < usual.all,
                      "In a \(style) \(kind), AppKit's selection has \(usual.all) pixels, a square one \(square.all) and a pill \(pill.all).")
            try check(slightly.wide == usual.wide && pill.all < slightly.all && slightly.all < square.all && most == pill,
                      "In a \(style) \(kind), a radius of 6 gives \(slightly.all) pixels, and one of 99 gives \(most) where a pill has \(pill).")
        }
    }

    /// At the edge of two selected rows, all of the height is in the tint but the two ends.
    private static func neighboursAreOneShape() throws {
        for (kind, style) in [("ui-list", "inset"), ("ui-list", "source-list"), ("ui-outline", "source-list")] {
            let picture = try picture(kind, [("style", style), ("tint", "adaptive:004000:004000")], .aqua, focused: true, both: kind == "ui-list")
            func rows(_ x: Int) -> [Int] { (0..<min(picture.pixelsHigh, 200)).filter { (picture.colorAt(x: x, y: $0)?.redComponent ?? 1) < 0.2 } }
            let middle = rows(picture.pixelsWide / 2)
            let edge = try require((0..<picture.pixelsWide / 2).lazy.map(rows).first { !$0.isEmpty }, "No selection.")
            try check(edge.last.map { $0 - (edge.first ?? 0) + 1 } == edge.count && edge.count > middle.count / 2, "The edge of a \(style) \(kind) selection has \(edge.count) of \(middle.count) pixels, with a gap.")
        }
    }

    private static func contrastToWhite(_ color: NSColor) -> CGFloat {
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] + 0.05)
    }

    private static func textCanBeReadOnAnyTint() throws {
        for word in ["yellow", "adaptive:ffffff:ffffff", "adaptive:ffe0f0:102030", "purple", "accent", "label", "clear", "adaptive:004000:004000"] {
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                for least in [4.5, 7] as [CGFloat] {
                    let shade = TintedRowView.shade(of: ColorWords.color(word), in: try require(NSAppearance(named: name), "No appearance."), contrast: least)
                    try check(contrastToWhite(shade) >= least - 0.01 && shade.alphaComponent == 1, "White has a contrast of \(contrastToWhite(shade)) to \(word) in \(name.rawValue).")
                }
            }
        }
        let kept = TintedRowView.shade(of: ColorWords.color("adaptive:004000:ffffff"), in: try require(NSAppearance(named: .aqua), "No appearance."), contrast: 7)
        try check(abs(kept.greenComponent - 64 / 255) < 0.001 && kept.redComponent == 0, "A dark tint became \(kept).")
    }

    /// The white pixels in the selected row, and those that have a colour which is not the tint's.
    private static func textPixels(_ picture: NSBitmapImageRep) throws -> (white: Int, own: Int) {
        let bytes = try require(picture.bitmapData, "No pixels."), samples = picture.samplesPerPixel
        var white = 0, own = 0
        for y in 0..<picture.pixelsHigh {
            let line = bytes + y * picture.bytesPerRow
            guard line[(picture.pixelsWide - 4) * samples] < 50 else { continue }
            for x in 0..<picture.pixelsWide {
                let red = Int(line[x * samples]), green = Int(line[x * samples + 1]), blue = Int(line[x * samples + 2])
                if min(red, green, blue) > 240 { white += 1 }
                if max(red, blue) - green > 80 { own += 1 }
            }
        }
        return (white, own)
    }

    /// AppKit shows text in its own label colours in white. The host does so for the others.
    private static func textOfAnyColourIsWhiteOnTheTint() throws {
        for kind in kinds {
            for (color, text) in [("label", "short"), ("red", "short"), ("accent", "short"), ("red", "long")] {
                var attrs = [("color", color), ("weight", "bold")]
                if text == "long" { attrs += [("overflow", "wrap")] }
                let picture = try picture(kind, [("tint", "adaptive:004000:004000"), ("style", "full-width")], .aqua, focused: true, text: attrs)
                let (white, own) = try textPixels(picture)
                try check(white > 40 && own == 0, "In a \(kind), \(color) text on the tint has \(white) white pixels and \(own) of its own colour.")
            }
        }
    }

    /// Red text would be lost on a red accent colour. In a box with a fill of its own it is
    /// not on the selection, and stays as the app wants it.
    private static func textOfAnyColourIsWhiteOnAppKitsSelection() throws {
        for (kind, pill, isWhite) in [("ui-list", nil, true), ("ui-outline", nil, true), ("ui-list", "clear", true), ("ui-list", "adaptive:ffff00:ffff00", false),
                                      ("ui-list", "gradient:to-bottom:adaptive:ffff00:ffff00,adaptive:ffffa0:ffffa0", false)] as [(String, String?, Bool)] {
            let attrs = [("color", "adaptive:ff0000:ff0000"), ("weight", "bold")]
            let picture = try picture(kind, [("style", "full-width")], .aqua, focused: true, text: attrs, pill: pill)
            let bytes = try require(picture.bitmapData, "No pixels."), samples = picture.samplesPerPixel
            var white = 0, red = 0
            // Only the selection is not white at its end.
            for y in 0..<picture.pixelsHigh where bytes[y * picture.bytesPerRow + (picture.pixelsWide - 4) * samples] < 200 {
                for x in 0..<picture.pixelsWide {
                    let at = y * picture.bytesPerRow + x * samples, parts = (0..<3).map { Int(bytes[at + $0]) }
                    if (parts.min() ?? 0) > 240 { white += 1 }
                    if parts[0] - max(parts[1], parts[2]) > 120 { red += 1 }
                }
            }
            try check(isWhite ? white > 40 && red == 0 : red > 40, "In a \(kind) on \(pill ?? "the row"), red text has \(white) white pixels and \(red) red ones.")
        }
    }
}
