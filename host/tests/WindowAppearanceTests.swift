import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum WindowAppearanceTests {
    static let cases: [Case] = [
        Case("WindowAppearanceTests.titleBarHeight") {
            for mode in [WindowTitleBar.standard, .transparent, .overContent] {
                let expected: CGFloat = mode == .transparent ? 28 : 0
                try check(mode.contentInset(440, layoutHeight: 412) == expected,
                          "Only a transparent title bar should reduce usable content height.")
                try check(mode.contentInset(0, layoutHeight: 412) == 0,
                          "An unlaid-out window has no title bar height.")
            }
        },
        Case("WindowAppearanceTests.liveTitleBarAndStatusBar") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let owner = host.primaryWindow
            let room = SpecScreen.room
            defer { SpecScreen.room = room }
            SpecScreen.room = NSSize(width: 560, height: 420)
            host.drive(SpecSteps("roc-spec 1"))
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", "460,375")
            batch += element("ui-text", 2, 1) + text("Page", id: 2)
            batch += element("ui-status-bar", 3, 1) + element("ui-text", 4, 3) + text("Ready", id: 4)
            host.apply(batch)
            let window = owner.window
            let content = try require(window.contentView, "Missing window content.")
            let bar = try require(host.node(3).view, "Missing status bar.")
            let ready = try require(host.node(4).view, "Missing status text.")
            content.layoutSubtreeIfNeeded()
            let barHeight = ready.intrinsicContentSize.height + 9
            let originalSize = owner.usableContentSize
            let pageHeight = originalSize.height - barHeight
            try check(bar.frame.height == barHeight && owner.page.frame.height == pageHeight,
                      "The initial status bar should use its natural height. Bar \(bar.frame), expected height \(barHeight), page \(owner.page.frame).")
            for word in ["standard", "transparent", "over-content", "transparent", "standard"] {
                host.apply([0] + attr("title-bar", word))
                content.layoutSubtreeIfNeeded()
                let transparent = word == "transparent"
                let extended = word != "standard"
                try check(window.styleMask.contains(.fullSizeContentView) == extended
                          && window.titlebarAppearsTransparent == extended, "Apply the AppKit flags for \(word).")
                let inset = content.bounds.maxY - owner.page.frame.maxY
                try check(transparent ? inset > 0 : inset == 0,
                          "Only transparent content should be laid out below the title bar. Saw \(inset) for \(word).")
                try check(owner.page.frame.height == pageHeight && owner.usableContentSize == originalSize,
                          "Changing the title bar to \(word) must preserve page height. Saw \(owner.page.frame), wanted \(pageHeight).")
                try check(bar.frame.minY == content.bounds.minY && bar.frame.width == content.bounds.width
                          && bar.frame.height == barHeight && owner.page.frame.minY == bar.frame.maxY,
                          "Switching to \(word) must leave the status bar pinned below the page. Bar \(bar.frame), expected height \(barHeight), page \(owner.page.frame), content \(content.bounds).")
            }
            host.apply([0] + attr("title-bar", "transparent"))
            owner.resizeForSpec(NSSize(width: 800, height: 800))
            try check(owner.usableContentSize == SpecScreen.room, "The visible frame must reserve the title bar when clamping to the screen.")
            try check(window.frame.height == SpecScreen.frame(for: window).height,
                      "The window with its title bar should fill the virtual screen after clamping.")
        },
        Case("WindowAppearanceTests.virtualPresentationAndRestore") {
            let originalRoom = SpecScreen.room
            defer { SpecScreen.room = originalRoom }
            SpecScreen.room = NSSize(width: 560, height: 420)
            let styles: [WindowTitleBar] = [.standard, .transparent, .overContent]
            for state in [WindowState.zoomed, .fullScreen] {
                for initial in styles {
                    for final in styles {
                        try checkPresentation(state, startingWith: initial, endingWith: final)
                    }
                }
            }
        },
        Case("WindowAppearanceTests.overContentSurfaceAtTop") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let renderer = SurfaceRenderer.choice
            defer { SurfaceRenderer.choice = renderer }
            SurfaceRenderer.choice = .cg
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", "420,300")
            batch += attr("title-bar", "over-content") + element("ui-surface", 2, 1)
            batch += attr("width", "fill", id: 2) + attr("height", "fill", id: 2)
            host.apply(batch)
            let owner = host.primaryWindow
            let content = try require(owner.window.contentView, "Missing window content.")
            let plot = try require(host.node(2).view, "Missing surface.")
            content.layoutSubtreeIfNeeded()
            let plotInWindow = plot.convert(plot.bounds, to: nil)
            try check(plotInWindow.maxY == owner.window.frame.height,
                      "An unpadded surface should meet the top of an OverContent window. Plot \(plotInWindow), window \(owner.window.frame), page \(owner.page.frame), clip \(owner.page.contentView.frame) inside \(owner.page.contentView.bounds), root \(String(describing: host.root.view?.frame)).")
            try check(owner.dumpWindow().contains { $0.contains(" :top-offset 0 :pacing ") },
                      "The surface dump should show an edge-to-edge surface.")
            host.apply([0] + attr("title-bar", "standard"))
            content.layoutSubtreeIfNeeded()
            try check(plot.convert(plot.bounds, to: content).maxY == content.bounds.maxY - 20,
                      "Returning to Standard should restore the synthetic root inset.")
            try check(owner.dumpWindow().allSatisfy { !$0.contains(":top-offset") },
                      "Standard dumps should omit the top offset.")
        },
        Case("WindowAppearanceTests.updatesOneMaterialBehindPage") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let owner = host.primaryWindow
            host.apply([0] + element("ui-window", 1, 0))
            let content = try require(owner.window.contentView, "Missing content.")
            let materials: [(String, NSVisualEffectView.Material)] = [
                ("under-window-background", .underWindowBackground), ("window-background", .windowBackground),
                ("content-background", .contentBackground), ("under-page-background", .underPageBackground),
                ("sidebar", .sidebar), ("header-view", .headerView), ("titlebar", .titlebar), ("menu", .menu),
                ("popover", .popover), ("sheet", .sheet), ("hud-window", .hudWindow), ("full-screen-ui", .fullScreenUI),
                ("tool-tip", .toolTip), ("selection", .selection),
            ]
            try check(content.subviews.elementsEqual([owner.page], by: { $0 === $1 }), "Opaque should have just the page.")
            var previous: NSVisualEffectView?
            for (word, material) in materials {
                host.apply([0] + attr("background", word))
                content.layoutSubtreeIfNeeded()
                let effect = try require(content.subviews.first as? NSVisualEffectView, "Missing effect view behind the page.")
                try check(content.subviews.count == 2 && content.subviews.last === owner.page && effect.frame == content.bounds,
                          "The material should fill the window as the page's rearmost sibling.")
                try check(effect.material == material && effect.blendingMode == .behindWindow && effect.state == .followsWindowActiveState,
                          "Configure the AppKit material for \(word).")
                if let previous { try check(previous === effect, "A material change should reuse the native view.") }
                try check(owner.dumpWindow()[0].contains(" :material \(word) "), "Dump the material for \(word).")
                previous = effect
            }
            host.apply([0] + attr("background", "opaque"))
            try check(previous?.superview == nil && !owner.dumpWindow()[0].contains(":material"),
                      "Returning to opaque should remove the effect and its dump attribute.")
        },
        Case("WindowAppearanceTests.colourFillsTheTitleBarToo") {
            for style in ["standard", "transparent", "over-content"] {
                for toolbar in [false, true] {
                    let host = HostSplitTests.makeHost(deferredWindow: false)
                    defer { host.retire() }
                    var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", "460,200") + attr("title-bar", style)
                    batch += element("ui-text", 2, 1) + text("Page", id: 2)
                    batch += element("ui-status-bar", 3, 1) + element("ui-text", 4, 3) + text("Ready", id: 4)
                    if toolbar {
                        batch += element("ui-toolbar", 5, 1) + element("ui-toolbar-item", 6, 5)
                        batch += attr("key", "add", id: 6) + attr("title", "Add", id: 6) + attr("icon", "symbol:plus", id: 6)
                    }
                    host.apply(batch)
                    let window = host.primaryWindow.window
                    let mask = window.styleMask, size = host.primaryWindow.usableContentSize
                    host.apply([0] + attr("background", "solid:adaptive:ffcc66:402000"))
                    try check(window.styleMask == mask && host.primaryWindow.usableContentSize == size, "A colour moved the page of \(style).")
                    for (name, red, blue) in [(NSAppearance.Name.aqua, 1.0, 0.4), (.darkAqua, 0.25, 0.0), (.aqua, 1.0, 0.4)] {
                        window.appearance = NSAppearance(named: name)
                        let places = try frameColors(window, name: "\(style)\(toolbar ? "-toolbar" : "")-\(name == .aqua ? "light" : "dark")")
                        let page = places[1].1
                        for (place, seen) in places {
                            // The bitmap has the colours of the screen, which are not quite those of the app.
                            try check(abs(seen.redComponent - red) < 0.2 && abs(seen.blueComponent - blue) < 0.2
                                      && abs(seen.redComponent - page.redComponent) < 0.02 && abs(seen.blueComponent - page.blueComponent) < 0.02,
                                      "\(style), toolbar \(toolbar), \(name.rawValue): the \(place) is \(seen).")
                        }
                    }
                    host.apply([0] + attr("background", "opaque"))
                    try check(window.backgroundColor == .windowBackgroundColor && window.titlebarAppearsTransparent == (style != "standard"),
                              "Opaque should give \(style) the system's look back.")
                }
            }
        },
        Case("WindowAppearanceTests.backdropIsBehindEverything") {
            for style in ["standard", "transparent", "over-content"] {
                for toolbar in [false, true] {
                    let plain = HostSplitTests.makeHost(deferredWindow: false), host = HostSplitTests.makeHost(deferredWindow: false)
                    defer { plain.retire(); host.retire() }
                    var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", "460,200") + attr("title-bar", style)
                    batch += element("ui-text", 2, 1) + text("Page", id: 2)
                    batch += element("ui-status-bar", 3, 1) + element("ui-text", 4, 3) + text("Ready", id: 4)
                    if toolbar {
                        batch += element("ui-toolbar", 5, 1) + element("ui-toolbar-item", 6, 5)
                        batch += attr("key", "add", id: 6) + attr("title", "Add", id: 6) + attr("icon", "symbol:plus", id: 6)
                    }
                    plain.apply(batch)
                    // It is larger than the window, and changes nothing about its size.
                    host.apply(batch + attr("backdrop", "true") + attr("background", "solid:adaptive:0000ff:0000ff") + element("ui-backdrop", 7, 1)
                               + element("ui-surface", 8, 7) + attr("background", "adaptive:ffcc66:402000", id: 8) + attr("height", "fixed:2000", id: 8))
                    let owner = host.primaryWindow, window = owner.window
                    let content = try require(window.contentView, "Missing content.")
                    let backdrop = try require(owner.backdrop, "Missing backdrop.")
                    try check(owner.usableContentSize == plain.primaryWindow.usableContentSize, "\(style): the backdrop changed the size of the window.")
                    try check(owner.page.frame.size == plain.primaryWindow.page.frame.size, "\(style): the backdrop moved the page.")
                    for (place, seen) in try frameColors(window, name: style) {
                        try check(seen.redComponent > 0.9 && seen.blueComponent < 0.6, "\(style), toolbar \(toolbar): the \(place) is \(seen).")
                    }
                    for size in [NSSize(width: 700, height: 500), NSSize(width: 340, height: 180)] {
                        window.setContentSize(size)
                        content.layoutSubtreeIfNeeded()
                        try check(backdrop.frame == content.bounds && host.node(8).view?.frame == backdrop.bounds,
                                  "\(style): the picture is \(String(describing: host.node(8).view?.frame)) in a window of \(content.bounds).")
                    }
                    try check(backdrop.hitTest(NSPoint(x: 20, y: 20)) == nil && backdrop.accessibilityChildren()?.isEmpty == true,
                              "The backdrop takes part in the page.")
                    host.apply([0] + AlertTests.remove(7) + attr("backdrop", "false"))
                    try check(owner.backdrop == nil && backdrop.superview == nil, "A removed backdrop stayed.")
                }
            }
        },
        Case("WindowAppearanceTests.backdropIsBesideTheSidebar") {
            let host = HostSplitTests.makeHost(deferredWindow: false)
            defer { host.retire() }
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("backdrop", "true") + element("ui-panes", 2, 1)
            batch += element("ui-pane", 3, 2) + element("ui-text", 4, 3) + text("Page", id: 4)
            batch += element("ui-pane", 5, 2) + attr("role", "sidebar", id: 5) + element("ui-text", 6, 5) + text("Side", id: 6)
            batch += element("ui-backdrop", 7, 1) + element("ui-surface", 8, 7)
            host.apply(batch)
            let owner = host.primaryWindow
            let panes = try require(owner.panes, "Missing panes."), backdrop = try require(owner.backdrop, "Missing backdrop.")
            owner.window.contentView?.layoutSubtreeIfNeeded()
            try check(backdrop.superview === panes.center && backdrop.frame == panes.center.bounds, "The backdrop is not behind the page alone.")
            try check(panes.center.subviews.first === backdrop, "The backdrop is over the page.")
        },
        Case("WindowAppearanceTests.rejectsSecondBackdrop", fatalMessage: "a backdrop must be the only one of a Ui.window") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + element("ui-backdrop", 2, 1) + element("ui-backdrop", 3, 1))
        },
        Case("WindowAppearanceTests.sheetHasTheColourOfItsWindow") {
            let host = HostSplitTests.makeHost(deferredWindow: false)
            defer { host.retire() }
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("background", "solid:red")
            batch += element("ui-sheet", 2, 1) + element("ui-text", 3, 2)
            host.apply(batch)
            let sheet = try require(host.node(2).sheetWindow?.window, "Missing sheet window.")
            try check(sheet.backgroundColor == .systemRed && sheet.titlebarAppearsTransparent, "A sheet should open with the colour.")
            host.apply([0] + attr("background", "solid:blue"))
            try check(sheet.backgroundColor == .systemBlue, "An open sheet should follow the colour.")
            host.apply([0] + attr("background", "sidebar"))
            try check(sheet.backgroundColor == .windowBackgroundColor && !sheet.titlebarAppearsTransparent, "A sheet kept the colour.")
        },
        Case("WindowAppearanceTests.colourOfAWindowIsOpaque") {
            for word in ["clear", "separator", "label", "text-background"] {
                for name in [NSAppearance.Name.aqua, .darkAqua] {
                    var alpha: CGFloat?
                    NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                        alpha = WindowFill.color(word).usingColorSpace(.sRGB)?.alphaComponent
                    }
                    try check(alpha == 1, "\(word) lets \(String(describing: alpha)) through in \(name.rawValue).")
                }
            }
        },
        Case("WindowAppearanceTests.rejectsUnknownColour", fatalMessage: "colour beige is not a semantic colour or adaptive:RRGGBB:RRGGBB") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + attr("background", "solid:beige"))
        },
        Case("WindowAppearanceTests.schemeOverrideAndSheetInheritance") {
            _ = NSApplication.shared
            let previous = NSApp.appearance
            defer { NSApp.appearance = previous }
            let override = Settings.current.appearance
            NSApp.appearance = NSAppearance(named: override.appearanceName ?? .aqua)
            let host = HostSplitTests.makeHost(deferredWindow: false)
            defer { host.retire() }
            let owner = host.primaryWindow
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("scheme", "dark")
            batch += element("ui-sheet", 2, 1) + element("ui-text", 3, 2)
            host.apply(batch)
            let sheet = try require(host.node(2).sheetWindow?.window, "Missing sheet window.")
            for (word, scheme) in [("dark", Settings.Appearance.dark), ("light", .light), ("system", .system)] {
                host.apply([0] + attr("scheme", word))
                let explicit = scheme.appearanceName(overriddenBy: override)
                try check(owner.window.appearance?.name == explicit && sheet.appearance?.name == explicit,
                          "The owner and its mounted sheet should apply \(word) with the same override behavior.")
                let effective = explicit ?? NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                let ownerMatch = owner.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                let sheetMatch = sheet.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                try check(ownerMatch == effective && sheetMatch == effective,
                          "The sheet and the window should draw with the same effective appearance. Window \(String(describing: ownerMatch)), sheet \(String(describing: sheetMatch)), wanted \(String(describing: effective)).")
                try check(owner.dumpWindow()[0].contains(":scheme") == (scheme != .system),
                          "The dump should report the requested scheme only when non-default.")
            }
            try check(Settings.Appearance.dark.appearanceName(overriddenBy: .light) == nil &&
                      Settings.Appearance.light.appearanceName(overriddenBy: .dark) == nil,
                      "A forced application scheme must take precedence over either window scheme.")
        },
    ] + ["scheme", "background", "title-bar"].map { name in
        Case("WindowAppearanceTests.rejectsInvalid-\(name)", fatalMessage: "ui-window: invalid \(name) \"unknown\"") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + attr(name, "unknown"))
        }
    }

    /// What the window shows in its title bar, its page and its status bar, near the trailing edge.
    private static func frameColors(_ window: NSWindow, name: String) throws -> [(String, NSColor)] {
        let frame = try require(window.contentView?.superview, "Missing the window's frame.")
        frame.layoutSubtreeIfNeeded()
        let bitmap = try require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds), "No bitmap.")
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsHigh) / frame.bounds.height
        let height = frame.bounds.height
        let bar = window.contentLayoutRect.maxY
        // Beside the line under the toolbar, where a seam would be.
        return try [("title bar", height - bar - 3), ("page", height - bar + 3), ("status bar", height - 6)].map { place, y in
            let color = bitmap.colorAt(x: Int(frame.bounds.width * 0.6 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
            return (place, try require(color, "No colour in the \(place)."))
        }
    }

    private static func checkPresentation(_ state: WindowState, startingWith initial: WindowTitleBar,
                                          endingWith final: WindowTitleBar) throws {
        let host = HostSplitTests.makeHost()
        defer { host.retire() }
        host.drive(SpecSteps("roc-spec 1"))
        var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", "420,300")
        batch += attr("startup-position", "37,41") + attr("startup-state", state.rawValue)
        batch += attr("title-bar", initial.rawValue) + attr("subtitle", "Appearance")
        batch += element("ui-text", 2, 1) + text("Page", id: 2)
        host.apply(batch)

        let owner = host.primaryWindow
        let window = owner.window
        let content = try require(window.contentView, "Missing window content.")
        let screen = SpecScreen.frame(for: window)
        let normal = window.frame
        let requested = NSSize(width: 420, height: 300)
        let chrome = initial == .overContent ? 0 : screen.height - SpecScreen.room.height
        try check(owner.usableContentSize == requested && normal.height == requested.height + chrome,
                  "Opening \(initial.rawValue) must honor the requested usable size. Saw \(owner.usableContentSize), frame \(normal).")
        try check(normal.minX == 37 && normal.maxY == screen.maxY - 41,
                  "Opening \(initial.rawValue) must honor the requested position. Saw \(normal), screen \(screen).")

        owner.shown()
        host.apply([0] + attr("min-size", "unconstrained,900"))
        for style in [initial, final] {
            host.apply([0] + attr("title-bar", style.rawValue))
            content.layoutSubtreeIfNeeded()
            let expected = style == .overContent ? screen.size : SpecScreen.room
            try check(owner.state == state && window.frame.size == screen.size
                      && SpecScreen.frame(for: window).size == screen.size,
                      "\(style.rawValue) must keep the \(state.rawValue) window at the virtual screen size. Saw \(window.frame), screen \(screen).")
            try check(owner.usableContentSize == expected && owner.page.frame.height == expected.height,
                      "\(style.rawValue) must give the \(state.rawValue) page the usable height. Saw \(owner.usableContentSize), page \(owner.page.frame), wanted \(expected).")
        }

        host.apply([0] + attr("min-size", "unbounded"))
        guard case .failed(let why, _) = host.perform(SpecSteps.Line(k: 1, verb: "window-size", fields: ["440", "320"])), why.contains(state.rawValue) else {
            throw ItfProblem("A \(state.rawValue) window took another size, or the step didn't say why not.")
        }
        let step = SpecSteps.Line(k: 1, verb: "set-window-state", fields: ["normal"])
        guard case .next = host.perform(step) else { throw ItfProblem("Could not restore the normal window.") }
        let restoredChrome = final == .overContent ? 0 : screen.height - SpecScreen.room.height
        let restoredHeight = requested.height + restoredChrome
        let expectedFrame = NSRect(x: normal.minX, y: normal.maxY - restoredHeight,
                                   width: requested.width, height: restoredHeight)
        try check(owner.state == .normal && window.frame == expectedFrame && owner.usableContentSize == requested,
                  "Leaving \(state.rawValue) after \(initial.rawValue) to \(final.rawValue) must restore the usable size and top left. Saw \(window.frame), wanted \(expectedFrame).")
        let resize = SpecSteps.Line(k: 2, verb: "window-size", fields: ["440", "320"])
        guard case .next = host.perform(resize) else { throw ItfProblem("Could not resize the restored window.") }
        try check(owner.usableContentSize == NSSize(width: 440, height: 320) && window.frame.height == 320 + restoredChrome,
                  "Resizing the restored \(final.rawValue) window must use page points. Saw \(owner.usableContentSize), window \(window.frame).")
    }

    private static func element(_ name: String, _ id: UInt32, _ parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    private static func text(_ value: String, id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func attr(_ name: String, _ value: String, id: UInt32 = 1) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }
}
