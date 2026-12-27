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
        Case("TintTests.aLinkWithoutATintIsBlue") {
            try withControl("link") { host, node in
                let link = try require(node.view as? NSButton, "Expected a link.")
                host.setAttr(node, "tint", "purple")
                try check(link.contentTintColor == .systemPurple && link.bezelColor == nil, "The link has no tint.")
                host.setAttr(node, "tint", nil)
                try check(link.contentTintColor == .linkColor, "The link lost the colour of a link.")
            }
        },
        Case("TintTests.aPopUpButtonTintsItsTitleAlone") {
            for kind in ["menu-button", "dropdown"] { try withControl(kind) { host, node in
                let button = try require(node.view as? NSPopUpButton, "Expected a pop-up button.")
                host.setAttr(node, "tint", "purple")
                try check(button.bezelColor == nil && button.contentTintColor == nil, "AppKit keeps the title dark on the bezel, so it takes no tint.")
                host.setAttr(node, "bezel", "borderless")
                try check(button.contentTintColor == .systemPurple, "Without a bezel the title has no tint.")
                host.setAttr(node, "bezel", nil)
                try check(button.isBordered && button.bezelStyle == .push && button.contentTintColor == nil, "The bezel came back with a tint on the title.")
            } }
        },
        Case("TintTests.aBadgeFadesWhenItCannotBeUsed") {
            try withControl("button") { host, node in
                let button = try require(node.view as? NSButton, "Expected a button.")
                for (bezel, enabled, shown) in [("badge", "true", 1), ("badge", "false", 0.5), ("push", "false", 1), ("badge", "false", 0.5), ("badge", "true", 1)] as [(String, String, CGFloat)] {
                    host.setAttr(node, "bezel", bezel)
                    host.setAttr(node, "enabled", enabled)
                    try check(button.alphaValue == shown, "A \(bezel) with enabled \(enabled) has the opacity \(button.alphaValue).")
                }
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
                host.setAttr(node, "enabled", "false")
                try check(control.selectedSegmentBezelColor == nil, "A segment that can't be used has its tint.")
                host.setAttr(node, "enabled", "true")
                try check(control.selectedSegmentBezelColor?.usingColorSpace(.sRGB) == light.usingColorSpace(.sRGB), "The segment stayed faded.")
                host.setAttr(node, "tint", nil)
                window.appearance = NSAppearance(named: .darkAqua)
                try check(control.selectedSegmentBezelColor == nil, "The tint stayed.")
            }
        },
        Case("TintTests.aCheckboxKeepsATitleForItsWindow") {
            try withControl("checkbox") { host, node in
                let button = try require(node.view as? InputButton, "Expected a checkbox.")
                host.setAttr(node, "title", "Grid")
                host.setAttr(node, "tint", "purple")
                host.syncWindows()
                try checkTitles([button], host) { host.setAttr(node, "enabled", $0 ? "true" : "false") }
                host.setAttr(node, "title", "Guides")
                try checkTitles([button], host) { host.setAttr(node, "enabled", $0 ? "true" : "false") }
                host.setAttr(node, "tint", nil)
                try check(button.contentTintColor == nil && button.title == "Guides" && titleColor(button) != fixed(.controlTextColor, button), "The tint stayed.")
            }
        },
        Case("TintTests.aNewRadioButtonHasTheTintOfItsGroup") {
            try withControl("radio-group") { host, node in
                let group = try require(node.view as? RadioGroup, "Expected radio buttons.")
                host.setAttr(node, "tint", "purple")
                host.setAttr(node, "choices", ChoiceControlsTests.indexed("First", "Second"))
                host.syncWindows()
                try check(group.buttons.count == 2, "The group has \(group.buttons.count) buttons.")
                try checkTitles(group.buttons, host) { host.setAttr(node, "enabled", $0 ? "true" : "false") }
                host.setAttr(node, "tint", nil)
                try check(group.buttons.allSatisfy { $0.contentTintColor == nil }, "The tint stayed.")
            }
        },
        Case("TintTests.aFieldWithoutABezelHasItsColours") {
            for kind in ["text-field", "secure-field", "search-field", "combo-box", "token-field"] { try withControl(kind) { host, node in
                let field = try require(node.view as? NSTextField, "Expected a field."), usual = (field.drawsBackground, field.backgroundColor, field.textColor)
                host.setAttr(node, "placeholder", "Prompt")
                host.setAttr(node, "color", "adaptive:1a3359:bfd9ff")
                try check(field.isBezeled && field.textColor == usual.2 && field.placeholderString == "Prompt", "\(kind) has a colour inside its bezel.")
                host.setAttr(node, "border", "none")
                try check(!field.isBezeled && !field.isBordered && !field.drawsBackground, "\(kind) kept its bezel or a background.")
                try check((field as? NSComboBox)?.isButtonBordered != true, "The combo box kept the bezel of its button.")
                host.setAttr(node, "size", "small")
                let prompt = try require(field.placeholderAttributedString, "\(kind) has AppKit's placeholder.")
                try check(prompt.string == "Prompt" && prompt.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == field.font, "The placeholder of \(kind) has another font.")
                let faint = try require(prompt.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, "\(kind) has no colour for its placeholder.")
                for (name, word) in [(NSAppearance.Name.aqua, "1a3359"), (.darkAqua, "bfd9ff")] {
                    let own = try require(ColorWords.rgb(word), "No colour.").usingColorSpace(.sRGB)
                    var shown: [NSColor?] = [nil, nil]
                    NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                        shown = [faint.usingColorSpace(.sRGB), own?.withAlphaComponent(NSColor.secondaryLabelColor.usingColorSpace(.sRGB)?.alphaComponent ?? 0)]
                    }
                    try check(shown[0] != nil && shown[0]?.redComponent == shown[1]?.redComponent && shown[0]?.alphaComponent == shown[1]?.alphaComponent,
                              "In \(name.rawValue) the placeholder has \(shown).")
                }
                host.setAttr(node, "background", "teal")
                try check(field.drawsBackground == !(field is NSSearchField) && field.backgroundColor == .systemTeal, "\(kind) has no background.")
                for name in ["border", "color", "background"] { host.setAttr(node, name, nil) }
                try check(field.isBezeled && field.drawsBackground == usual.0 && field.backgroundColor == usual.1 && field.textColor == usual.2
                          && field.placeholderString == "Prompt", "\(kind) kept a colour with its bezel.")
            } }
        },
        Case("TintTests.aPickerWithoutABezelHasItsColours") {
            for kind in ["date-picker", "time-picker"] { try withControl(kind) { host, node in
                let picker = try require(node.view as? NSDatePicker, "Expected a picker."), usual = (picker.drawsBackground, picker.backgroundColor, picker.textColor)
                for (name, word) in [("border", "none"), ("color", "purple"), ("background", "teal")] { host.setAttr(node, name, word) }
                try check(!picker.isBezeled && picker.drawsBackground && picker.backgroundColor == .systemTeal && picker.textColor == .systemPurple, "\(kind) has not its colours.")
                host.setAttr(node, "border", nil)
                try check(picker.isBezeled && picker.drawsBackground == usual.0 && picker.backgroundColor == usual.1 && picker.textColor == usual.2, "\(kind) kept a colour with its bezel.")
            } }
        },
        Case("TintTests.theCaretAndTheSelectionHaveTheTintOfTheirField") {
            let host = HostSplitTests.makeHost(nativeKeys: true)
            defer { host.stop() }
            let kinds = ["text-field", "secure-field", "search-field", "combo-box", "token-field"]
            var page: [[UInt8]] = [[0], AlertTests.elem("ui-vstack", 9, in: 0)]
            for (index, kind) in (kinds + ["text-field", "text-area"]).enumerated() {
                let id = UInt32(index + 1)
                page += [AlertTests.elem("ui-" + kind, id, in: 9), AlertTests.attr("label", "Field", at: id)] + (id == 6 ? [] : [AlertTests.attr("tint", "adaptive:ff0000:00ff00", at: id)])
            }
            host.apply(page.flatMap { $0 })
            let window = host.primaryWindow.window
            window.contentView?.layoutSubtreeIfNeeded()
            @MainActor func shown(_ editor: NSTextView, _ name: NSAppearance.Name) -> (caret: NSColor?, selection: NSColor?) {
                var colors: (NSColor?, NSColor?)
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    colors = (editor.insertionPointColor?.usingColorSpace(.sRGB), (editor.selectedTextAttributes[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB))
                }
                return colors
            }
            for id in 1...5 as ClosedRange<UInt32> {
                let field = try require(host.node(id).view as? NSTextField, "Missing the field."), plain = try require(host.node(6).view as? NSTextField, "Missing the usual field.")
                try check(window.makeFirstResponder(field), "\(kinds[Int(id) - 1]) took no focus.")
                // AppKit sets up the editor once more whenever it selects the text.
                for _ in 0..<2 {
                    let editor = try require(field.currentEditor() as? NSTextView, "Missing the editor.")
                    let (light, dark) = (shown(editor, .aqua), shown(editor, .darkAqua))
                    try check(light.caret?.redComponent == 1 && dark.caret?.greenComponent == 1 && dark.caret?.redComponent == 0, "The caret of \(kinds[Int(id) - 1]) is \(light.caret as Any).")
                    try check(light.selection?.redComponent == 1 && light.selection?.greenComponent == 0 && (light.selection?.alphaComponent ?? 1) < 0.5 && dark.selection?.greenComponent == 1,
                              "The selection of \(kinds[Int(id) - 1]) is \(light.selection as Any).")
                    field.selectText(nil)
                }
                host.setAttr(host.node(id), "tint", nil)
                try check((field.currentEditor() as? NSTextView)?.insertionPointColor == .textInsertionPointColor, "The caret keeps a tint that the app took away.")
                host.setAttr(host.node(id), "tint", "purple")
                try check((field.currentEditor() as? NSTextView)?.insertionPointColor == .systemPurple, "The caret doesn't take a new tint.")
                try check(window.makeFirstResponder(plain), "The usual field took no focus.")
                let editor = try require(plain.currentEditor() as? NSTextView, "Missing the editor.")
                try check(editor.insertionPointColor == .textInsertionPointColor && editor.selectedTextAttributes[.backgroundColor] as? NSColor == .selectedTextBackgroundColor,
                          "The tint of \(kinds[Int(id) - 1]) stayed for the next field.")
            }
            let area = try require((host.node(7).view as? NSScrollView)?.documentView as? NSTextView, "Missing the text.")
            try check(shown(area, .aqua).caret?.redComponent == 1, "A text area has no tint.")
            host.setAttr(host.node(7), "tint", nil)
            let usual = NSTextView(frame: .zero)
            try check(area.insertionPointColor == usual.insertionPointColor && area.selectedTextAttributes.count == usual.selectedTextAttributes.count
                && area.selectedTextAttributes[.backgroundColor] as? NSColor == usual.selectedTextAttributes[.backgroundColor] as? NSColor, "A text area keeps its tint.")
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
                host.setAttr(node, "enabled", "false")
                try check(level.alphaValue == ButtonFace.disabledOpacity, "A level that can't be used looks like one that can.")
                host.setAttr(node, "enabled", "true")
                try check(level.alphaValue == 1, "A level stays faint.")
            }
        },
        Case("TintTests.aDisabledTitleWithATintIsAsFaintAsOneWithout") {
            for kind in ["button", "link", "menu-button", "dropdown"] {
                var shown: [Double] = []
                for tint in ["standard", "adaptive:ff0000:ff0000"] {
                    try withControl(kind) { host, node in
                        let button = try require(node.view as? NSButton, "Expected a button.")
                        if kind == "link" { button.title = "HHHH" } else { host.setAttr(node, kind == "dropdown" ? "choices" : "title", kind == "dropdown" ? ChoiceControlsTests.indexed("HHHH", "One") : "HHHH") }
                        if kind == "dropdown" { host.setAttr(node, "value", "0") }
                        if kind != "link" { host.setAttr(node, "bezel", "borderless") }
                        if tint != "standard" { host.setAttr(node, "tint", tint) }
                        host.setAttr(node, "enabled", "false")
                        button.frame = NSRect(x: 0, y: 0, width: 100, height: 24)
                        shown.append(try pixels(button).map(\.alpha).max() ?? 0)
                        host.setAttr(node, "enabled", "true")
                        try check((button.contentTintColor?.usingColorSpace(.sRGB)?.alphaComponent ?? 1) == 1, "The tint of a \(kind) stays faint.")
                    }
                }
                try check(shown.allSatisfy { abs($0 - ButtonFace.disabledOpacity) < 0.05 }, "A disabled \(kind) shows \(shown) of its title, without a tint and with one.")
            }
        },
        Case("TintTests.aDisabledCalendarAndClockFadeAsAWhole") {
            for (kind, style, value) in [("date-picker", "calendar", "2026-05-24"), ("time-picker", "clock", "09:15:00")] { try withControl(kind) { host, node in
                let picker = try require(node.view as? NSDatePicker, "Expected a picker.")
                for (name, value) in [("style", style), ("border", "none"), ("value", value)] { host.setAttr(node, name, value) }
                picker.appearance = NSAppearance(named: .aqua)
                picker.setFrameSize(picker.fittingSize)
                let usual = try pixels(picker).map(\.alpha)
                host.setAttr(node, "enabled", "false")
                let shown = try pixels(picker).map(\.alpha)
                try check(usual.count == shown.count && usual.contains { $0 > 0.8 }, "The \(style) shows nothing.")
                // AppKit draws the arrows beside the month fainter itself.
                let below = usual.count / 5
                for at in usual.indices {
                    let wanted = usual[at] * ButtonFace.disabledOpacity
                    try check(shown[at] < wanted + 0.02 && (at < below || shown[at] > wanted - 0.02), "A pixel of the disabled \(style) shows \(shown[at]) in the place of \(usual[at]).")
                }
                let month = (usual[..<below].max() ?? 0) * ButtonFace.disabledOpacity
                try check(abs((shown[..<below].max() ?? 0) - month) < 0.02, "The month fades by another share than the days.")
                try check(!picker.isEnabled && picker.cell?.isEnabled == false && !picker.isAccessibilityEnabled(), "A picture of the disabled \(style) enables it.")
            } }
        },
        Case("TintTests.aDisabledTokenFadesWithItsFill") {
            for (border, style) in [("bezel", "standard"), ("none", "standard"), ("none", "squared"), ("none", "plain-squared")] { try withControl("token-field") { host, node in
                let field = try require(node.view as? TokenField, "Expected a token field.")
                for (name, value) in [("border", border), ("style", style), ("tokens", "HHHH")] { host.setAttr(node, name, value) }
                field.appearance = NSAppearance(named: .aqua)
                field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
                // The least bright part of a pixel, on white.
                @MainActor func dark() throws -> [Double] { try pixels(field).map { 1 - $0.alpha * (1 - min($0.red, $0.green, $0.blue)) } }
                let usual = try dark()
                host.setAttr(node, "enabled", "false")
                let shown = try dark(), wide = shown.count / 24 / (shown.count == 120 * 24 ? 1 : 2)
                // Inside the bezel, which AppKit fades itself.
                let inside = usual.indices.filter { at in
                    let (x, y) = (at % wide, at / wide), edge = shown.count == 120 * 24 ? 3 : 6
                    return x >= edge && x < wide - edge && y >= edge && y < shown.count / wide - edge
                }
                try check(inside.contains { usual[$0] < 0.4 }, "The \(style) token shows nothing.")
                for at in inside {
                    try check(abs((1 - shown[at]) - (1 - usual[at]) * ButtonFace.disabledOpacity) < 0.05,
                              "A pixel of the disabled \(style) token (\(border)) is \(shown[at]) in the place of \(usual[at]).")
                }
                try check(!field.isEnabled && field.cell?.isEnabled == false && !field.isAccessibilityEnabled(), "A picture of the field enables it.")
            } }
        },
        Case("TintTests.aProgressBarHasItsTintInTheShapeOfAppKit") {
            for front in [true, false] { for (size, progress) in [("regular", "2/5"), ("small", "2/5"), ("regular", "1/50"), ("regular", "5/5"), ("regular", "0/5")] {
                let host = HostSplitTests.makeHost(nativeKeys: true)
                defer { host.stop() }
                let window = try require(host.primaryWindow.window as? HostWindow, "Missing the window.")
                window.appearance = NSAppearance(named: .aqua)
                window.pictured = (front, front)
                if front { window.becomeKey(); window.becomeMain() }
                host.apply([[0], AlertTests.elem("ui-vstack", 9, in: 0)].flatMap { $0 })
                for id in [1, 2] as [UInt32] {
                    host.apply([[0], AlertTests.elem("ui-progress", id, in: 9), AlertTests.attr("label", "Done", at: id), AlertTests.attr("width", "fixed:100", at: id), AlertTests.attr("size", size, at: id),
                                AlertTests.attr("progress", progress, at: id)].flatMap { $0 })
                }
                host.setAttr(host.node(2), "tint", "adaptive:000080:000080")
                let (plain, tinted) = try (pixels(host.node(1).view), pixels(host.node(2).view))
                try check(plain.count == tinted.count && plain.contains { $0.alpha > 0.02 }, "The bar shows nothing.")
                let filled = plain.filter { $0.blue - $0.red > 0.6 }.count
                try check(front && progress != "0/5" ? filled > 0 : filled == 0, "\(filled) pixels of the \(progress) bar have the accent colour.")
                for (own, new) in zip(plain, tinted) {
                    let isFilled = own.alpha > 0.99 && own.blue - own.red > 0.9, isGrey = abs(own.blue - own.red) < 0.02
                    try check(abs(own.alpha - new.alpha) < 0.01 && (!isFilled || (new.red < 0.08 && new.green < 0.08 && abs(new.blue - 0.5) < 0.08))
                        && (!isGrey || (abs(own.red - new.red) < 0.03 && abs(own.blue - new.blue) < 0.03)), "A pixel \(own) of the \(size) \(progress) bar is \(new) with a tint, \(front ? "in front" : "behind").")
                }
            } }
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

    /// The titles can be read in each appearance, enabled and disabled.
    private static func checkTitles(_ buttons: [InputButton], _ host: Host, enable: (Bool) -> Void) throws {
        let window = host.primaryWindow.window
        for name in [NSAppearance.Name.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua] {
            window.appearance = NSAppearance(named: name)
            for on in [false, true] {
                enable(on)
                for button in buttons {
                    let wanted = fixed(on ? .controlTextColor : .disabledControlTextColor, button)
                    try check(button.contentTintColor == .systemPurple, "The button has no tint.")
                    try check(titleColor(button) == wanted, "In \(name.rawValue) the title has \(String(describing: titleColor(button))), not \(wanted).")
                }
            }
        }
    }

    private static func titleColor(_ button: NSButton) -> NSColor? {
        button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    }

    private static func fixed(_ color: NSColor, _ view: NSView) -> NSColor {
        var shown = color
        view.effectiveAppearance.performAsCurrentDrawingAppearance { shown = NSColor(cgColor: color.cgColor) ?? color }
        return shown
    }

    private static func withControl(_ name: String, _ body: (Host, Node) throws -> Void) throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let node = Node(.element("ui-\(name)"))
        node.id = 1
        host.nodes[1] = node
        host.insert(node, parent: 0, before: 0, createView: true)
        try body(host, node)
    }

    private static func pixels(_ view: NSView?) throws -> [(red: Double, green: Double, blue: Double, alpha: Double)] {
        let view = try require(view, "Missing the view.")
        view.window?.contentView?.layoutSubtreeIfNeeded()
        let bitmap = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "No bitmap.")
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return (0..<bitmap.pixelsHigh).flatMap { y in (0..<bitmap.pixelsWide).compactMap { x in
            bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { (Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent), Double($0.alphaComponent)) }
        } }
    }
}
