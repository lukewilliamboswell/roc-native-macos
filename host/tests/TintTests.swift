import AppKit
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// AppKit draws the tint. These cases hold the host to the property that it gives
/// the colour to, and to the colour that a dark or light window gets.
@MainActor
enum TintTests {
    static let cases: [Case] = [
        Case("TintTests.aButtonTintsItsBezelOrItsTitle") {
            try withControl("button") { host, node in
                let button = try require(node.view as? NSButton, "Expected a button.")
                host.setAttr(node, "tint", "purple")
                try check(button.bezelColor == .systemPurple && button.contentTintColor == nil, "The bezel has no tint.")
                host.setAttr(node, "bezel", "borderless")
                try check(button.bezelColor == nil && button.contentTintColor == .systemPurple, "Without a bezel the title has no tint.")
                host.setAttr(node, "bezel", nil)
                try check(button.bezelColor == .systemPurple && button.contentTintColor == nil, "The bezel came back without its tint.")
                host.setAttr(node, "tint", nil)
                try check(button.bezelColor == nil && button.contentTintColor == nil, "The tint stayed.")
            }
        },
        Case("TintTests.aMenuButtonTintsItsTitleAlone") {
            try withControl("menu-button") { host, node in
                let button = try require(node.view as? NSPopUpButton, "Expected a pop-up button.")
                host.setAttr(node, "tint", "purple")
                try check(button.bezelColor == nil && button.contentTintColor == nil, "AppKit keeps the title dark on the bezel, so it takes no tint.")
                host.setAttr(node, "bezel", "borderless")
                try check(button.contentTintColor == .systemPurple, "Without a bezel the title has no tint.")
            }
        },
        Case("TintTests.aSelectedSegmentHasTheColourForItsWindow") {
            try withControl("segmented") { host, node in
                let control = try require(node.view as? InputSegments, "Expected segments.")
                let window = host.primaryWindow.window
                // The colour comes before the control has a window, as on a new page.
                host.setAttr(node, "tint", "adaptive:1a3359:bfd9ff")
                let light = try require(ColorWords.rgb("1a3359"), "No light colour."), dark = try require(ColorWords.rgb("bfd9ff"), "No dark colour.")
                host.syncWindows()
                try check(control.window === window, "The segments are in no window.")
                for (name, wanted) in [(NSAppearance.Name.aqua, light), (.darkAqua, dark), (.accessibilityHighContrastAqua, light),
                                       (.accessibilityHighContrastDarkAqua, dark), (.aqua, light)] {
                    window.appearance = NSAppearance(named: name)
                    let shown = control.selectedSegmentBezelColor?.usingColorSpace(.sRGB)
                    try check(shown == wanted.usingColorSpace(.sRGB), "In \(name.rawValue) the segment has \(String(describing: shown)).")
                }
                host.setAttr(node, "tint", nil)
                window.appearance = NSAppearance(named: .darkAqua)
                try check(control.selectedSegmentBezelColor == nil, "The tint stayed.")
            }
        },
        Case("TintTests.aLevelKeepsTheColoursOfItsLimits") {
            try withControl("level") { host, node in
                let level = try require(node.view as? NSLevelIndicator, "Expected a level.")
                let usual = (level.fillColor, level.warningFillColor, level.criticalFillColor)
                host.setAttr(node, "tint", "purple")
                try check(level.fillColor == .systemPurple && level.warningFillColor == usual.1 && level.criticalFillColor == usual.2,
                          "The tint is only for a value below the limits.")
                host.setAttr(node, "tint", nil)
                try check(level.fillColor == usual.0, "The tint stayed.")
            }
        },
        Case("TintTests.aSliderTintsItsTrack") {
            try withControl("slider") { host, node in
                let slider = try require(node.view as? NSSlider, "Expected a slider.")
                host.setAttr(node, "tint", "purple")
                try check(slider.trackFillColor == .systemPurple, "The track has no tint.")
                host.setAttr(node, "tint", nil)
                try check(slider.trackFillColor == nil, "The tint stayed.")
            }
        },
    ]

    private static func withControl(_ name: String, _ body: (Host, Node) throws -> Void) throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let node = Node(.element("ui-\(name)"))
        node.id = 1
        host.nodes[1] = node
        host.insert(node, parent: 0, before: 0, createView: true)
        try body(host, node)
    }
}
