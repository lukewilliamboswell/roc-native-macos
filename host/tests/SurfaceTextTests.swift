import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// Text as a mark of a scene.
@MainActor
enum SurfaceTextTests {
    /// The part of 200 by 100 points that `scene` covers, and how much of it is ink above
    /// and below the middle of that part.
    private struct Ink { var left = Double.infinity, right = -Double.infinity, top = Double.infinity, bottom = -Double.infinity, rows: [Int] = [] }

    private static func ink(_ scene: String) throws -> Ink {
        let steps = DrawingSurface.resolve(Scene.parse(scene), at: 0)
        let drawing = SceneDrawing(steps: steps, colours: DrawingSurface.colours(of: steps), mapping: Mapping(scale: 1, dx: 0, dy: 0), width: 200, height: 100, scale: 2)
        let image = try require(drawing.make(), "The scene drew no picture.")
        let bitmap = NSBitmapImageRep(cgImage: image)
        var ink = Ink()
        for y in 0..<bitmap.pixelsHigh {
            let row = (0..<bitmap.pixelsWide).filter { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.3 }
            guard let first = row.first, let last = row.last else { continue }
            ink.left = min(ink.left, Double(first) / 2)
            ink.right = max(ink.right, Double(last + 1) / 2)
            ink.top = min(ink.top, Double(y) / 2)
            ink.bottom = Double(y + 1) / 2
            ink.rows.append(row.count)
        }
        return ink
    }

    private static func line(_ text: String, anchor: String = "center", room: String = "any", colour: String = "red") -> String {
        "text 100 50 20 \(room) regular proportional \(anchor) \(colour) \(text)"
    }

    static let cases: [Case] = [
        Case("SurfaceTextTests.anAnchorIsAtThePlace") {
            for (word, across, down) in [("top-left", 0.0, 0.0), ("top", 0.5, 0), ("top-right", 1, 0), ("left", 0, 0.5), ("center", 0.5, 0.5),
                                         ("right", 1, 0.5), ("bottom-left", 0, 1), ("bottom", 0.5, 1), ("bottom-right", 1, 1)] {
                let ink = try ink(line("HHHH", anchor: word))
                let width = ink.right - ink.left
                try check(abs(ink.left + width * across - 100) < 3, "\(word) draws from \(ink.left) to \(ink.right).")
                // The box has room above and below a capital letter.
                let place = down == 0 ? ink.top >= 50 : down == 1 ? ink.bottom <= 50 : ink.top < 50 && ink.bottom > 50
                try check(place, "\(word) draws from \(ink.top) down to \(ink.bottom).")
            }
        },
        Case("SurfaceTextTests.aTextIsUpright") {
            let rows = try ink(line("L")).rows
            try check(rows.count > 8 && rows[rows.count - 1] > 2 * rows[0], "The foot of an L is \(rows.last ?? 0) wide and its top is \(rows.first ?? 0).")
        },
        Case("SurfaceTextTests.aLongTextEndsInAnEllipsis") {
            let whole = try ink(line("September in Reykjavik", anchor: "left")), cut = try ink(line("September in Reykjavik", anchor: "left", room: "60"))
            try check(whole.right > 180 && cut.right <= 161 && cut.right > 140, "The whole text ends at \(whole.right) and the cut one at \(cut.right).")
            let fits = try ink(line("May", anchor: "left", room: "60")), free = try ink(line("May", anchor: "left"))
            try check(fits.right == free.right, "A text with enough room was changed.")
            try check(try ink(line("September", room: "1")).rows.isEmpty, "A text with no room for an ellipsis is drawn.")
        },
        Case("SurfaceTextTests.theTextIsTheRestOfTheLine") {
            for text in ["", " ", "Two  words ", "\u{301}accent", "日本語 🎉", "save"] {
                let marks = Scene.parse("save\n\(line(text))\nrestore")
                try check(marks.count == 3, "\(marks.count) marks came of three lines.")
                guard case let .text(mark) = marks[1] else { continue }
                try check(mark.text == text && mark.word == "red" && mark.points == max(1, text.utf8.count), "\"\(text)\" was read as \"\(mark.text)\" in \(mark.word).")
            }
            try check(try ink(line("日本語 🎉")).rows.count > 8, "Characters outside the system font are not drawn.")
        },
        Case("SurfaceTextTests.aTextTakesTheColourOfTheAppearance") {
            for (name, red) in [(NSAppearance.Name.aqua, 0 ... 30), (.darkAqua, 70 ... 100)] {
                let surface = DrawingSurface()
                surface.appearance = NSAppearance(named: name)
                surface.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
                // A full block covers the middle of its box.
                surface.apply("scene", line("█", colour: "label"))
                let found = surface.probe(100, 50)
                try check(found[3] > 70 && red.contains(found[0]), "The text is \(found) in \(name.rawValue).")
            }
        },
        Case("SurfaceTextTests.aSceneWithTextNeedsNoMetal") {
            let chosen = SurfaceRenderer.choice
            SurfaceRenderer.choice = .metal
            defer { SurfaceRenderer.choice = chosen }
            let surface = DrawingSurface()
            surface.apply("scene", line("Level"))
            surface.apply("pacing", "display")
            surface.apply("shader-warp", "any source")
            // A page does this after the batch.
            surface.updateShaders()
            try check(surface.shaderWord == "fallback", "The shaders of a scene with text are \(surface.shaderWord ?? "none").")
        },
    ]
}
