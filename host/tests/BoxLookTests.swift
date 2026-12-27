import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// What a box shows beyond a colour and one line: materials, gradients, shadows,
/// lines on single sides and opacity.
@MainActor
enum BoxLookTests {
    static let cases: [Case] = [
        Case("BoxLookTests.plainBoxHasNoExtraView") {
            try with { host, box in
                try check(box.subviews.count == 1 && box.backdrop == nil && box.shadow == nil && box.alphaValue == 1, "A plain box has more than its layer.")
                for (name, value) in [("fill", "gradient:to-bottom:red,blue"), ("fill", "material:sidebar"), ("shadow", "drop:8 0 2 0.25:label"),
                                      ("border", "sides:0 0 1 0:separator")] {
                    set(host, name, value)
                    let backdrop = try require(box.backdrop, "\(value) has no view.")
                    try check(box.subviews.first === backdrop && backdrop.frame == box.bounds, "\(value) is not behind the child.")
                    set(host, name, nil)
                    try check(box.subviews.count == 1 && box.backdrop == nil, "\(value) left its view behind.")
                }
            }
        },
        Case("BoxLookTests.aLargeRadiusMakesACapsule") {
            try with { host, box in
                set(host, "radius", "99")
                for (name, value) in [("fill", "adaptive:0000ff:0000ff"), ("border", "line:4:adaptive:0000ff:0000ff"), ("border", "dashed:4:adaptive:0000ff:0000ff"),
                                      ("shadow", "drop:8 0 2 0.25:label"), ("fill", "gradient:to-bottom:adaptive:0000ff:0000ff")] {
                    set(host, name, value)
                    let seen = try picture(host)
                    // A capsule of 120 by 80 is full from 40 points on, and round before that.
                    let (top, side, corner) = try (seen(box, 60, 6), seen(box, 6, 40), seen(box, 8, 8))
                    try check(top.red < 0.5 && side.red < 0.5 && corner.red > 0.6, "With \(value) the box has \(top) at its top, \(side) at its side and \(corner) in its corner.")
                    try check((box.layer?.cornerRadius ?? 0) <= 40, "With \(value) the layer has the radius \(box.layer?.cornerRadius ?? 0).")
                    if let inside = box.inside { try check((inside.layer?.cornerRadius ?? 0) == 40, "The content has the radius \(inside.layer?.cornerRadius ?? 0).") }
                }
                set(host, "border", nil)
                set(host, "fill", "adaptive:0000ff:0000ff")
                set(host, "shadow", nil)
                host.apply([0] + AlertTests.attr("height", "fixed:40", at: 1))
                _ = try picture(host)
                try check(box.layer?.cornerRadius == 20, "A lower box has the radius \(box.layer?.cornerRadius ?? 0).")
            }
        },
        Case("BoxLookTests.gradientFollowsItsDirection") {
            try with { host, box in
                set(host, "radius", "0")
                let far = [("to-bottom", 60.0, 78.0), ("to-trailing", 118.0, 40.0), ("to-bottom-trailing", 118.0, 78.0), ("to-top-trailing", 118.0, 2.0)]
                let near = [("to-bottom", 60.0, 2.0), ("to-trailing", 2.0, 40.0), ("to-bottom-trailing", 2.0, 2.0), ("to-top-trailing", 2.0, 78.0)]
                for (first, last) in zip(near, far) {
                    set(host, "fill", "gradient:\(first.0):adaptive:ff0000:ff0000,adaptive:0000ff:0000ff")
                    let seen = try picture(host)
                    let (start, end) = try (seen(box, first.1, first.2), seen(box, last.1, last.2))
                    try check(start.red > 0.8 && start.blue < 0.2 && end.blue > 0.8 && end.red < 0.2, "\(first.0) goes from \(start) to \(end).")
                }
                set(host, "fill", "gradient:to-bottom:adaptive:00ff00:00ff00")
                try check(try picture(host)(box, 60, 40).green > 0.8, "One colour should fill the box.")
                set(host, "fill", "gradient:to-bottom:")
                _ = try picture(host)
            }
        },
        Case("BoxLookTests.gradientFollowsTheAppearance") {
            try with { host, box in
                set(host, "fill", "gradient:to-bottom:adaptive:ffffff:000000,adaptive:ffffff:000000")
                let window = host.primaryWindow.window
                for (name, isLight) in [(NSAppearance.Name.aqua, true), (.darkAqua, false), (.accessibilityHighContrastAqua, true),
                                         (.accessibilityHighContrastDarkAqua, false), (.aqua, true)] {
                    window.appearance = NSAppearance(named: name)
                    try check((try picture(host)(box, 60, 40).red > 0.5) == isLight, "The gradient kept its colours in \(name.rawValue).")
                }
            }
        },
        Case("BoxLookTests.shadowIsOnlyOutside") {
            try with { host, box in
                set(host, "fill", "clear")
                let before = try picture(host)
                let (inside, below, above) = try (before(box, 60, 40), before(box, 60, 86), before(box, 60, -14))
                set(host, "shadow", "drop:10 0 8 1:adaptive:ff0000:ff0000")
                let after = try picture(host)
                try check(try after(box, 60, 40).isNear(inside), "The shadow shows through a clear box.")
                let shade = try after(box, 60, 86)
                try check(shade.green < below.green - 0.2, "There is no shadow below the box: \(shade), and \(below) before.")
                // The soft edge of a corner shows nothing of what casts the shadow.
                for step in 0...20 {
                    let color = try after(box, 0.5 + Double(step) / 5, 79.5 - Double(step) / 5)
                    try check(color.red > 0.8, "A corner is \(color).")
                }
                try check(try after(box, 60, -14).isNear(above), "A shadow that is moved down shows above the box.")
                set(host, "shadow", "drop:10 0 8 0:adaptive:ff0000:ff0000")
                try check(try picture(host)(box, 60, 86).isNear(below), "A shadow without opacity shows.")
            }
        },
        Case("BoxLookTests.shadowKeepsTheChildInItsPlace") {
            try AlertTests.withHost { host in
                let page: [[UInt8]] = [
                    [0], AlertTests.elem("ui-box", 1, in: 0), AlertTests.attr("width", "fixed:120", at: 1), AlertTests.attr("padding", "0 0 0 0", at: 1),
                    AlertTests.elem("ui-text-field", 2, in: 1), AlertTests.attr("width", "fixed:300", at: 2),
                ]
                host.apply(page.flatMap { $0 })
                let box = try require(host.node(1).view as? Surface, "The box did not mount.")
                let field = try require(host.node(2).view as? NSTextField, "The field did not mount.")
                box.window?.contentView?.layoutSubtreeIfNeeded()
                try check(box.window?.makeFirstResponder(field) == true, "The field takes no keys.")
                let editor = try require(field.currentEditor(), "The field is not being edited.")
                let place = field.convert(field.bounds, to: nil)
                for word in ["drop:8 0 2 0.25:label", nil, "drop:9 0 2 0.25:label"] {
                    set(host, "shadow", word)
                    _ = try picture(host)
                    try check(field.currentEditor() === editor && box.window?.firstResponder === editor, "A change of the shadow ended the edit.")
                    try check(field.convert(field.bounds, to: nil) == place, "A change of the shadow moved the field.")
                    let cut = try require(word == nil ? box : box.inside, "Nothing cuts off the child.")
                    try check(cut.clipsToBounds && box.clipsToBounds == (word == nil), "The box doesn't cut off a child that is too wide.")
                }
            }
        },
        Case("BoxLookTests.gridCellKeepsAShadow") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let page: [[UInt8]] = [
                [0], AlertTests.elem("ui-grid", 3, in: 0), AlertTests.attr("columns", "fixed:1", at: 3), AlertTests.attr("padding", "30 30 30 30", at: 3),
                AlertTests.attr("width", "fixed:180", at: 3), AlertTests.elem("ui-box", 1, in: 3), AlertTests.attr("height", "fixed:80", at: 1),
                AlertTests.attr("shadow", "drop:10 0 8 1:adaptive:ff0000:ff0000", at: 1),
            ]
            host.apply(page.flatMap { $0 })
            let box = try require(host.node(1).view, "The box did not mount.")
            let shade = try picture(host)(box, 60, 86)
            try check(shade.green < 0.9, "The grid cuts off the shadow of its cell: \(shade).")
        },
        Case("BoxLookTests.boxesShareAShadow") {
            try with { host, box in
                set(host, "shadow", "drop:9 0 3 0.3:adaptive:123456:123456")
                _ = try picture(host)
                let one = BoxBackdrop.pictureCount
                for size in 100..<200 {
                    box.setFrameSize(NSSize(width: size, height: size))
                    box.backdrop?.display()
                }
                try check(BoxBackdrop.pictureCount == one, "Boxes of other sizes made \(BoxBackdrop.pictureCount - one) more pictures of one shadow.")
                for size in 1...80 {
                    box.setFrameSize(NSSize(width: size, height: size))
                    box.backdrop?.display()
                }
                try check(BoxBackdrop.pictureCount <= BoxBackdrop.keptPictures, "The pictures of shadows are kept without a bound.")
            }
        },
        Case("BoxLookTests.linesOnSingleSides") {
            try with { host, box in
                set(host, "fill", "adaptive:ffffff:ffffff")
                set(host, "radius", "0")
                let places = [("sides:4 0 0 0", 60.0, 1.0), ("sides:0 4 0 0", 1.0, 40.0), ("sides:0 0 4 0", 60.0, 78.0), ("sides:0 0 0 4", 118.0, 40.0)]
                for (word, _, _) in places {
                    set(host, "border", word + ":adaptive:ff0000:ff0000")
                    let seen = try picture(host)
                    for (other, across, down) in places {
                        let color = try seen(box, across, down)
                        try check((color.green < 0.5) == (other == word), "\(word) shows \(color) at \(other).")
                    }
                }
                // Each side has its own colour, also beside another side in a corner.
                set(host, "border", "sides:4 4 4 4:adaptive:ff0000:ff0000,adaptive:00ff00:00ff00,adaptive:0000ff:0000ff,adaptive:000000:000000")
                let each = try picture(host)
                let (top, leading, bottom, trailing) = try (each(box, 118, 1), each(box, 1, 2), each(box, 2, 79), each(box, 119, 78))
                try check(top.red > 0.8 && top.blue < 0.5 && leading.green > 0.8 && bottom.blue > 0.8 && trailing.red < 0.3 && trailing.blue < 0.3,
                          "The sides have the colours \(top), \(leading), \(bottom) and \(trailing).")
                let middle4 = try each(box, 60, 40)
                try check(middle4.green > 0.9 && middle4.red > 0.9, "The lines cover the inside: \(middle4).")
                // The rounded outline cuts off the end of a line.
                set(host, "border", "sides:0 0 4 0:adaptive:ff0000:ff0000")
                set(host, "radius", "20")
                let seen = try picture(host)
                let (middle, corner) = try (seen(box, 60, 78), seen(box, 1, 78))
                try check(middle.green < 0.5 && !corner.isNear(middle), "The line goes on outside the rounded corner: \(corner).")
            }
        },
        Case("BoxLookTests.dashesOverAGradient") {
            try with { host, box in
                set(host, "fill", "gradient:to-bottom:adaptive:ffffff:ffffff")
                set(host, "border", "dashed:4:adaptive:ff0000:ff0000")
                let seen = try picture(host)
                let edge = try (20...100).map { try seen(box, Double($0), 2).green }
                try check(edge.contains { $0 < 0.5 } && edge.contains { $0 > 0.7 }, "The dashes don't show over the gradient.")
                set(host, "fill", nil)
                try check(box.backdrop == nil, "Dashes around a colour need no view.")
            }
        },
        Case("BoxLookTests.materialIsAppKits") {
            try with { host, box in
                set(host, "fill", "material:hud-window")
                let effect = try require(box.backdrop?.effect, "Missing the material.")
                try check(effect.material == .hudWindow && effect.blendingMode == .withinWindow && effect.state == .followsWindowActiveState
                          && effect.frame == box.bounds, "The material is not set up.")
                _ = try picture(host)
                try check(effect.maskImage?.capInsets.top == 8, "The material doesn't have the radius of its box.")
                set(host, "fill", "material-behind-window:sidebar")
                try check(box.backdrop?.effect === effect && effect.material == .sidebar && effect.blendingMode == .behindWindow, "A change should keep the view.")
                set(host, "fill", "blue")
                try check(box.backdrop == nil && box.fill == .systemBlue, "The material is still there under a colour.")
            }
        },
        Case("BoxLookTests.fadedBoxStillWorks") {
            try with { host, box in
                set(host, "shadow", "drop:8 0 2 0.25:label")
                set(host, "fill", "material:popover")
                for (word, shown) in [("0.5", 0.5), ("0", 0.0), ("2", 1.0), ("-1", 0.0), ("nan", 0.0), ("0", 0.0)] {
                    set(host, "opacity", word)
                    try check(box.alphaValue == shown, "Opacity \(word) shows as \(box.alphaValue).")
                }
                let button = try require(host.node(2).view as? NSButton, "Missing the button.")
                let content = try require(host.primaryWindow.window.contentView, "Missing the content.")
                content.layoutSubtreeIfNeeded()
                let press = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: content.superview)
                try check(content.hitTest(press) === button, "A faded button can't be clicked.")
                let edge = box.convert(NSPoint(x: 3, y: 40), to: content.superview)
                try check(content.hitTest(edge) === box, "The backdrop takes a click that belongs to the box.")
                try check(button.isAccessibilityElement() || button.cell?.isAccessibilityElement() == true, "VoiceOver can't find a faded button.")
                try check(box.backdrop?.isAccessibilityElement() == false, "VoiceOver finds the backdrop.")
            }
        },
    ]

    private struct Seen: CustomStringConvertible {
        let red, green, blue: Double
        var description: String { "(\(red), \(green), \(blue))" }
        func isNear(_ other: Seen) -> Bool { abs(red - other.red) < 0.03 && abs(green - other.green) < 0.03 && abs(blue - other.blue) < 0.03 }
    }

    /// A box of 120 by 80 points with a button in it.
    private static func with(_ run: (Host, Surface) throws -> Void) throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let page: [[UInt8]] = [
            [0], AlertTests.elem("ui-vstack", 3, in: 0), AlertTests.attr("padding", "30 30 30 30", at: 3),
            AlertTests.elem("ui-box", 1, in: 3), AlertTests.attr("width", "fixed:120", at: 1), AlertTests.attr("height", "fixed:80", at: 1),
            AlertTests.elem("ui-button", 2, in: 1), AlertTests.attr("width", "fixed:40", at: 2),
        ]
        host.apply(page.flatMap { $0 })
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        try run(host, try require(host.node(1).view as? Surface, "The box did not mount."))
    }

    private static func set(_ host: Host, _ name: String, _ value: String?) { host.setAttr(host.node(1), name, value) }

    /// The page as a spec's picture has it: the colour at a place in a view, from its top left.
    private static func picture(_ host: Host) throws -> (NSView, Double, Double) throws -> Seen {
        let content = try require(host.primaryWindow.window.contentView, "Missing the content.")
        content.layoutSubtreeIfNeeded()
        let bitmap = try require(content.bitmapImageRepForCachingDisplay(in: content.bounds), "No bitmap.")
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / content.bounds.width
        return { view, x, y in
            var place = view.convert(NSPoint(x: x, y: y), to: content)
            if !content.isFlipped { place.y = content.bounds.height - place.y }
            let color = try require(bitmap.colorAt(x: Int(place.x * scale), y: Int(place.y * scale))?.usingColorSpace(.sRGB), "No colour at \(place).")
            // What shows through is white, as in a light window.
            let rest = 1 - color.alphaComponent
            return Seen(red: color.redComponent * color.alphaComponent + rest, green: color.greenComponent * color.alphaComponent + rest,
                        blue: color.blueComponent * color.alphaComponent + rest)
        }
    }
}
