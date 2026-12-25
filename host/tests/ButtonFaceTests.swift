import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// Buttons whose surface the app describes, on which everything else stays AppKit's.
@MainActor
enum ButtonFaceTests {
    static let cases: [Case] = [
        Case("ButtonFaceTests.hasTheSizeOfAnAppKitButton") {
            try with(["ui-button", "ui-dropdown", "ui-menu-button"]) { host, node in
                let button = try require(node.view as? NSButton, "Missing the button.")
                for size in ["mini", "small", "regular", "large"] {
                    host.setAttr(node, "size", size)
                    host.setAttr(node, "bezel", nil)
                    let own = (button.intrinsicContentSize, button.firstBaselineOffsetFromTop, button.alignmentRectInsets.top)
                    host.setAttr(node, "bezel", pink)
                    let faced = (button.intrinsicContentSize, button.firstBaselineOffsetFromTop, button.alignmentRectInsets.top)
                    try check(own == faced, "A \(size) \(node.name ?? "node") is \(faced), and AppKit's \(own).")
                }
            }
        },
        Case("ButtonFaceTests.keepsWhatTheButtonHad") {
            try with(["ui-button"]) { host, node in
                let button = try require(node.view as? InputButton, "Missing the button.")
                for (name, value) in [("role", "default"), ("icon", "symbol:plus"), ("enabled", "false"), ("size", "small")] { host.setAttr(node, name, value) }
                let (target, action, font) = (button.target, button.action, button.font)
                host.setAttr(node, "bezel", pink)
                try check(button.cell is FaceCell && button.title == "Save" && button.image != nil && button.imagePosition == .imageLeading, "The face took the title or the symbol.")
                try check(button.keyEquivalent == "\r" && !button.isEnabled && button.controlSize == .small && button.font == font && button.target === target && button.action == action,
                          "The face changed what the button does.")
                host.setAttr(node, "role", "destructive")
                try check(button.hasDestructiveAction, "A faced button has no destructive role.")
                let says = try AccessibilityProbe.element(button).get()
                try check(says == #"(button "Save" :enabled #f)"#, "VoiceOver hears \(says).")
            }
            try with(["ui-dropdown"]) { host, node in
                let popup = try require(node.view as? Popup, "Missing the dropdown.")
                let menu = popup.menu
                host.setAttr(node, "bezel", pink)
                try check(popup.cell is FacePopupCell && popup.menu === menu && popup.itemTitles == ["One", "Two"] && popup.titleOfSelectedItem == "Two" && popup.target != nil,
                          "The face changed the choices: \(popup.itemTitles), \(popup.titleOfSelectedItem ?? "none").")
                host.setAttr(node, "value", "0")
                try check(popup.titleOfSelectedItem == "One", "A faced dropdown doesn't take a choice.")
            }
        },
        Case("ButtonFaceTests.showsItsLook") {
            let word = "face;99;adaptive:ff0000:ff0000;none;adaptive:ffffff:ffffff;adaptive:0000ff:0000ff;sides:2 0 0 0:adaptive:00ff00:00ff00;adaptive:ffffff:ffffff"
            try with(["ui-button"], bezel: word) { host, node in
                let button = try require(node.view as? InputButton, "Missing the button.")
                let bezel = button.alignmentRect(forFrame: button.bounds), (across, down) = (bezel.width, bezel.height)
                var seen = try picture(button)
                try check(try seen(across / 2, 1).isNear(1, 0, 0) && seen(1, 1).alpha < 0.1, "The capsule has \(try seen(across / 2, 1)), and \(try seen(1, 1)) in its corner.")
                button.isHighlighted = true
                seen = try picture(button)
                try check(try seen(across / 2, 1).isNear(0, 1, 0) && seen(across / 2, down - 2).isNear(0, 0, 1), "A held button has \(try seen(across / 2, 1)) and \(try seen(across / 2, down - 2)).")
                button.isHighlighted = false
                host.setAttr(node, "enabled", "false")
                let faded = try picture(button)(across / 2, 1).alpha
                try check(faded > 0.2 && faded < 0.7, "A disabled face has the opacity \(faded).")
            }
        },
        Case("ButtonFaceTests.followsTheBezelAndTheLanguage") {
            let sides = "face;0;adaptive:ffffff:ffffff;sides:0 3 0 3:clear,adaptive:ff0000:ff0000,clear,adaptive:0000ff:0000ff;label"
            try with(["ui-button", "ui-menu-button"], bezel: sides) { _, node in
                let button = try require(node.view as? NSButton, "Missing the button.")
                let bezel = button.alignmentRect(forFrame: button.bounds)
                let ring = button.cell?.focusRingMaskBounds(forFrame: button.bounds, in: button)
                try check(ring == bezel, "The focus ring of \(node.name ?? "node") is around \(ring ?? .zero), and the surface is \(bezel).")
                for (direction, isMirrored) in [(NSUserInterfaceLayoutDirection.leftToRight, false), (.rightToLeft, true)] {
                    button.userInterfaceLayoutDirection = direction
                    button.needsDisplay = true
                    let seen = try picture(button), (left, right) = try (seen(1, bezel.height / 2), seen(bezel.width - 2, bezel.height / 2))
                    let (leading, trailing) = isMirrored ? (right, left) : (left, right)
                    try check(leading.isNear(1, 0, 0) && trailing.isNear(0, 0, 1), "With \(isMirrored ? "right-to-left" : "left-to-right") the sides are \(left) and \(right).")
                }
            }
        },
        Case("ButtonFaceTests.shadeKeepsTheTitleReadable") {
            let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            // A light, a middle and a dark fill, each with the title that can be read on it.
            for (fill, title) in [(NSColor(srgbRed: 0.9, green: 0.86, blue: 1, alpha: 1), NSColor(srgbRed: 0.45, green: 0.3, blue: 0.75, alpha: 1)), (NSColor(srgbRed: 0.45, green: 0.45, blue: 0.47, alpha: 1), white),
                                  (NSColor(srgbRed: 0.55, green: 0.42, blue: 0.9, alpha: 1), white), (NSColor(srgbRed: 0.08, green: 0.05, blue: 0.2, alpha: 1), white), (white, black)] {
                let look = ButtonFace.Look(fill: .color(fill), border: .none, color: title)
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    let appearance = try require(NSAppearance(named: name), "Missing an appearance.")
                    let contrast = ButtonFace.least(look, under: ButtonFace.shade(over: look, in: appearance))
                    try check(contrast >= 3, "The title on \(fill) has the contrast \(contrast) while it is held in \(name.rawValue).")
                }
            }
        },
    ]

    private static let pink = "face;99;pink;none;label"

    /// Each element alone on a page.
    private static func with(_ names: [String], bezel: String? = nil, _ run: (Host, Node) throws -> Void) throws {
        for name in names {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            var page: [[UInt8]] = [[0], AlertTests.elem("ui-vstack", 3, in: 0), AlertTests.elem(name, 1, in: 3)]
            if name == "ui-button" || name == "ui-menu-button" { page.append(AlertTests.attr("title", "Save", at: 1)) }
            if name == "ui-dropdown" { page += [AlertTests.attr("choices", ChoiceControlsTests.indexed("One", "Two"), at: 1), AlertTests.attr("value", "1", at: 1)] }
            if let bezel { page.append(AlertTests.attr("bezel", bezel, at: 1)) }
            host.apply(page.flatMap { $0 })
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
            try run(host, host.node(1))
        }
    }

    private struct Seen: CustomStringConvertible {
        let red, green, blue, alpha: Double
        var description: String { "(\(red), \(green), \(blue), \(alpha))" }
        func isNear(_ r: Double, _ g: Double, _ b: Double) -> Bool { alpha > 0.9 && abs(red - r) < 0.6 && abs(green - g) < 0.6 && abs(blue - b) < 0.6 }
    }

    /// The colour at a place in the bezel, from its top left.
    private static func picture(_ button: NSButton) throws -> (Double, Double) throws -> Seen {
        let content = try require(button.window?.contentView, "Missing the content.")
        content.layoutSubtreeIfNeeded()
        let bitmap = try require(content.bitmapImageRepForCachingDisplay(in: content.bounds), "No bitmap.")
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / content.bounds.width
        return { x, y in
            let bezel = button.alignmentRect(forFrame: button.bounds)
            var place = button.convert(NSPoint(x: bezel.minX + x, y: button.isFlipped ? bezel.minY + y : bezel.maxY - y), to: content)
            if !content.isFlipped { place.y = content.bounds.height - place.y }
            let color = try require(bitmap.colorAt(x: Int(place.x * scale), y: Int(place.y * scale))?.usingColorSpace(.sRGB), "No colour at \(x), \(y).")
            return Seen(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
        }
    }
}
