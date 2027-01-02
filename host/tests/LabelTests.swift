import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// A long label is laid out in parts. AppKit's own label, which lays out the
/// whole text at once, is what each of these compares it with.
@MainActor
enum LabelTests {
    /// AppKit draws a label in an inner view unless the class draws itself.
    /// That view goes on past the last line of `wrap:N` in a taller frame.
    private final class Whole: NSTextField {
        override func draw(_ dirtyRect: NSRect) { super.draw(dirtyRect) }
    }

    private static let latin = "The quick brown fox jumps over the lazy dog.", arabic = "مرحبا بالعالم هذا نص طويل للاختبار فقط"
    private static let thai = "สวัสดีชาวโลกนี่คือข้อความยาวสำหรับทดสอบ", mixed = "Hello مرحبا 你好 नमस्ते שלום 👩‍👧 é ไทย"

    /// Seven different paragraphs, which take three parts.
    private static func long(_ line: String) -> String {
        (0..<7).map { "\(line) \($0)" }.joined(separator: "\n")
    }

    private static func set(_ label: NSTextField, _ text: String, _ overflow: String, _ size: NSSize, _ align: NSTextAlignment, in host: Host) {
        label.stringValue = text
        label.font = .systemFont(ofSize: 13)
        label.alignment = align
        host.setOverflow(label, overflow)
        label.frame = NSRect(origin: .zero, size: size)
        if let label = label as? Label { return label.prepareWrapping(width: size.width) }
        if label.maximumNumberOfLines != 1 { label.preferredMaxLayoutWidth = label.alignmentRect(forFrame: label.frame).width }
    }

    private static func pixels(_ view: NSView) throws -> [UInt8] {
        let image = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "No bitmap for the label.")
        view.cacheDisplay(in: view.bounds, to: image)
        let data = try require(image.bitmapData, "The bitmap has no data.")
        return Array(UnsafeBufferPointer(start: data, count: image.bytesPerRow * image.pixelsHigh))
    }

    private static func sameDrawing(_ text: String, _ overflow: String, _ size: NSSize, _ align: NSTextAlignment, _ name: String, in host: Host) throws {
        let whole = Whole(labelWithString: ""), label = Label(labelWithString: "")
        for view in [whole, label] {
            set(view, text, overflow, size, align, in: host)
            // An app measures a label before it draws it.
            _ = view.intrinsicContentSize
        }
        let expected = try pixels(whole), drawn = try pixels(label)
        try check(expected.contains { $0 != 0 }, "\(name) \(overflow) drew nothing.")
        // Equal bytes are the rule, and counting the others is slow without optimization.
        if expected.count == drawn.count, memcmp(expected, drawn, expected.count) == 0 { return }
        let different = zip(expected, drawn).count { abs(Int($0) - Int($1)) > 8 }
        try check(expected.count == drawn.count && different == 0,
                  "\(name) \(overflow) in \(Int(size.width)) by \(Int(size.height)) differs in \(different) bytes from AppKit's label.")
    }

    /// What a window shows of a label. AppKit draws its own label in an inner
    /// view, so this renders the layer that has the text.
    private static func shown(_ label: NSTextField, dark: Bool, in window: NSWindow) throws -> [UInt8] {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        page.wantsLayer = true
        page.addSubview(label)
        window.contentView = page
        page.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let layer = try require((label.subviews.first ?? label).layer, "The label has no layer.")
        let bytes = 400 * 200 * 4
        var pixels = [UInt8](repeating: 0, count: bytes)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try require(CGContext(data: buffer.baseAddress, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 1600,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "No bitmap context.")
            context.scaleBy(x: 2, y: 2)
            layer.render(in: context)
        }
        return pixels
    }

    /// The characters laid out since the last call, and to answer for a size.
    private static func measured(_ label: Label, in window: WindowHost) -> Int64 {
        _ = label.intrinsicContentSize
        defer { counted = window.work.textLayout }
        return window.work.textLayout - counted
    }
    private static var counted: Int64 = 0

    static let cases: [Case] = [
        Case("LabelTests.shortLabelsLookLikeAppKits") {
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            // Each has its own reason to differ: the direction, fonts of other
            // scripts and a dark window, lines cut at a limit, a cut in the middle.
            for (text, overflow, align, dark) in [
                (arabic, "wrap", NSTextAlignment.natural, false), (mixed, "truncate-tail", .center, true),
                (thai, "wrap:2", .right, false), ("\(latin)\n\(mixed)", "truncate-middle", .natural, true),
            ] {
                // AppKit's own label draws lines past its limit in a taller frame.
                let size = NSSize(width: 170, height: overflow == "wrap" ? 80 : 34)
                let plain = NSTextField(labelWithString: ""), label = Label(labelWithString: "")
                for view in [plain, label] { set(view, text, overflow, size, align, in: host) }
                let expected = try shown(plain, dark: dark, in: window), drawn = try shown(label, dark: dark, in: window)
                try check(expected.contains { $0 != 0 } && memcmp(expected, drawn, expected.count) == 0, "\(text) \(overflow) does not look like AppKit's label.")
            }
        },
        Case("LabelTests.shortLabelsKeepTheirLimit") {
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            for line in [latin, arabic] {
                let text = Array(repeating: line, count: 3).joined(separator: " "), label = Label(labelWithString: "")
                set(label, text, "wrap:2", NSSize(width: 170, height: 100), .natural, in: host)
                let two = Label(labelWithString: "")
                set(two, "x\nx", "wrap", NSSize(width: 170, height: 100), .natural, in: host)
                let height = label.intrinsicContentSize.height
                try check(height == two.intrinsicContentSize.height, "\(line) in two lines asks for \(height) points.")
                let drawn = try pixels(label), row = drawn.count / Int(try require(label.bitmapImageRepForCachingDisplay(in: label.bounds), "No bitmap.").pixelsHigh)
                // Some scripts reach a little below their line. A third line has letters in its lower half.
                let end = Int((height + height / 4) / 100 * CGFloat(drawn.count / row)) * row
                try check(drawn[..<end].contains { $0 != 0 } && !drawn[end...].contains { $0 != 0 }, "\(line) draws past two lines.")
                try check(label.accessibilityValue() == text, "VoiceOver does not get the whole \(line) text.")
            }
        },
        Case("LabelTests.wrappingLabelIsLaidOutOnceForItsWidth") {
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let window = host.primaryWindow
            let line = "The quick brown fox jumps over the lazy dog, and a longer line wraps."
            let text = (0..<220).map { "\($0) \(line)" }.joined(separator: "\n"), length = Int64(text.utf16.count)
            var before: Int64 = 0
            @MainActor func laidOut(_ step: () throws -> Void) rethrows -> Int64 {
                before = window.work.textLayout
                try step()
                window.window.contentView?.layoutSubtreeIfNeeded()
                return window.work.textLayout - before
            }
            let mount = laidOut {
                FlowTests.apply(host, FlowTests.element("ui-text", 1), FlowTests.attr("width", "fixed:300", at: 1), FlowTests.attr("overflow", "wrap", at: 1), FlowTests.text(text, at: 1))
            }
            let label = try require(host.node(1).view as? Label, "The label did not mount.")
            // Before it has a width, it is measured without one.
            try check(mount > length / 2 && mount <= 2 * length, "Mounting \(length) characters laid out \(mount).")
            let cell = try require(label.cell?.copy() as? NSCell, "The cell does not copy.")
            cell.controlView = label
            let needs = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000_000)).height
            try check(label.frame.height == needs, "The frame is \(label.frame.height) points high, and the text needs \(needs).")
            @MainActor func draw() throws -> Int64 {
                let start = window.work.textDraw, area = NSRect(x: 0, y: 0, width: label.bounds.width, height: 40)
                label.cacheDisplay(in: area, to: try require(label.bitmapImageRepForCachingDisplay(in: area), "No bitmap for the label."))
                return window.work.textDraw - start
            }
            _ = window.takeIdleWork()
            let first = try draw(), idle = window.takeIdleWork().work.textDraw
            try check(idle == first, "Drawing \(first) characters left \(idle) in the idle work.")
            let again = laidOut { label.invalidateIntrinsicContentSize() }
            try check(again == 0, "Measuring what was drawn laid out \(again) characters.")
            // AppKit asks for what the window shows, and not for the whole text.
            try check(first > 0 && first < length / 4, "Drawing laid out \(first) characters of \(length).")
            let coloured = laidOut { FlowTests.apply(host, FlowTests.attr("color", "red", at: 1)) }, second = try draw()
            try check(coloured == 0 && second == first, "A colour laid out \(coloured) characters, and drawing it \(second).")
            let same = laidOut { label.show(text) }
            try check(same == 0, "An equal text laid out \(same) characters.")
        },
        Case("LabelTests.focusedSelectableLabelStillMeasuresInParts") {
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            try AlertTests.withHost(deferredWindow: false) { host in
                let source = (0..<170).map { "\(latin) \($0)" }.joined(separator: "\n")
                var batch = [UInt8(0)] + AlertTests.elem("ui-text", 1, in: 0)
                batch += AlertTests.attr("width", "fixed:170", at: 1)
                batch += AlertTests.attr("overflow", "wrap:3", at: 1)
                batch += AlertTests.attr("selectable", "true", at: 1)
                batch += AlertTests.text(source, 2, in: 1)
                host.apply(batch)
                let owner = host.primaryWindow, window = owner.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                let node = host.node(1)
                let label = try require(node.view as? Label, "The label did not mount.")
                try check(owner.focus(node), "The label took no focus.")
                let editor = try require(label.currentEditor() as? NSTextView, "The label has no field editor.")
                try check(window.firstResponder === editor && !editor.isEditable, "The read-only editor is not active.")

                let start = owner.work.textLayout
                label.prepareWrapping(width: 247)
                let size = label.intrinsicContentSize
                let laidOut = owner.work.textLayout - start
                try check(laidOut > 0 && laidOut < 200, "Measuring three focused lines laid out \(laidOut) characters.")
                let measured = owner.work.textLayout
                try check(label.intrinsicContentSize == size && owner.work.textLayout == measured,
                          "The focused label did not reuse its paragraph measurement.")
                try check(label.show("Short"), "The focused label ignored a text change.")
                let short = label.intrinsicContentSize
                try check(short.height < size.height, "The focused label measured its old text after a change.")
                try check(window.makeFirstResponder(nil) && label.currentEditor() == nil, "The field editor did not end.")
                try check(label.intrinsicContentSize == short, "Losing focus changed the measurement of the new text.")
            }
        },
        Case("LabelTests.longTextDrawsAsAppKitDrawsIt") {
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            // A cut line of each direction, a line that wraps, a limit, and a line cut in its middle.
            for (text, overflow, height, align) in [
                (arabic, "truncate-tail", 52, NSTextAlignment.natural), (mixed, "wrap", 300, .natural), (latin, "wrap", 52, .right),
                (thai, "wrap:5", 300, .center), (mixed, "truncate-middle", 300, .natural), (latin, "clip", 52, .right),
            ] {
                try sameDrawing(long(text), overflow, NSSize(width: 170, height: CGFloat(height)), align, text, in: host)
            }
        },
        Case("LabelTests.blankLinesKeepTheMarkOfACutText") {
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            // The last visible line is blank, or is the first or second one below blank lines.
            for (text, lines) in [
                ("عنوان\n\nسطر\n\n\nسطر آخر\nمرحبا بالعالم\n\nשלום עולם\nשורה\nسطر", [5, 6, 8, 10]),
                ("title" + String(repeating: "\n", count: 9) + "end\nmore\nand more", [8, 10, 11]),
                ("one\n\nthree\n\n\nsix\nseven\n\n\n\neleven", [10]), ("one\r\ntwo\r\n\r\nfour\r\nfive", [3, 4]),
            ] {
                for count in lines {
                    try sameDrawing(text, "truncate-tail", NSSize(width: 170, height: CGFloat(count) * 16 + 3), .natural, text.debugDescription, in: host)
                }
            }
        },
        Case("LabelTests.flowsGiveLongLabelsTheirHeight") {
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            let text = (0..<100).map { "\($0) The quick brown fox jumps over the lazy dog, and a longer line wraps." }.joined(separator: "\n")
            for kind in ["ui-wrap", "ui-grid"] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }
                let window = host.primaryWindow
                FlowTests.apply(host, FlowTests.attr("align", "leading", at: 0), FlowTests.element(kind, 1), FlowTests.attr("width", "fixed:300", at: 1))
                if kind == "ui-grid" { FlowTests.apply(host, FlowTests.attr("columns", "fixed:1", at: 1)) }
                FlowTests.apply(host, FlowTests.element("ui-text", 2, in: 1), FlowTests.attr("overflow", "wrap", at: 2), FlowTests.text("Short", at: 2))
                window.window.contentView?.layoutSubtreeIfNeeded()
                let before = window.work.textLayout
                FlowTests.apply(host, FlowTests.text(text, at: 2))
                window.window.contentView?.layoutSubtreeIfNeeded()
                let laidOut = window.work.textLayout - before, length = Int64(text.utf16.count)
                // Once for the width of its longest line, and once in the width it gets.
                try check(laidOut > length / 2 && laidOut <= 2 * length, "\(kind) laid out \(laidOut) characters of \(length).")
                let label = try require(host.node(2).view as? Label, "The label did not mount.")
                let cell = try require(label.cell?.copy() as? NSCell, "The cell does not copy.")
                cell.controlView = label
                let needs = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000_000)).height
                try check(label.alignmentRect(forFrame: label.frame).width == 300 && label.frame.height == needs, "\(kind) gives the label \(label.frame.size), and its text needs \(needs).")
            }
        },
        Case("LabelTests.blankLinesAreNotLaidOutTogether") {
            // AppKit lays out the rest of a text again for each paragraph.
            let source = ("title" + String(repeating: "\n", count: 600) + "end") as NSString
            let starts = try require(LabelText.paragraphs(of: source), "600 lines are a short text.")
            let look = LabelText.Look(font: .systemFont(ofSize: 13), lineBreakMode: .byTruncatingTail, alignment: .natural, wraps: false, width: LabelText.unbounded)
            let cell = NSTextFieldCell(textCell: "")
            cell.font = look.font
            let text = LabelText(source, starts: starts, look: look, cell: cell)
            for lines in [40, 400, 800] {
                let height = CGFloat(lines) * text.line, pieces = text.pieces(height: height, from: 0, to: height)
                let most = pieces.map { $0.text.split(separator: "\n", omittingEmptySubsequences: false).count }.max() ?? 0
                try check(pieces.count >= min(lines, 600) / 3 && most <= 6, "In \(lines) lines, AppKit gets \(most) paragraphs at once.")
                // The end of a text is drawn without what is above it.
                let shown = min(height, 601 * text.line), end = text.pieces(height: height, from: shown - 40, to: shown)
                try check(!end.isEmpty && end.count <= 3 && end.map(\.text) == pieces.suffix(end.count).map(\.text),
                          "The last 40 points in \(lines) lines are \(end.count) pieces.")
            }
        },
        Case("LabelTests.longTextHasAppKitsSizeAndBaselines") {
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            for (text, overflow) in [
                (long(arabic), "wrap"), (long(mixed), "truncate-tail"), (long(thai), "wrap:5"),
                ("a\n\nb\n\nc\n\nd\n", "wrap"), ("a\r\n\r\nb\r\nc c c\r\nd\r\n", "truncate-tail"),
            ] {
                let name = String(text.debugDescription.prefix(24))
                let whole = Whole(labelWithString: ""), label = Label(labelWithString: "")
                for view in [whole, label] { set(view, text, overflow, NSSize(width: 170, height: 300), .natural, in: host) }
                var expected = whole.intrinsicContentSize
                let size = label.intrinsicContentSize
                if overflow.hasPrefix("wrap") { expected.width = NSView.noIntrinsicMetric }
                try check(size == expected, "\(name) \(overflow) measures \(size), and AppKit's label \(expected).")
                try check(label.firstBaselineOffsetFromTop == whole.firstBaselineOffsetFromTop
                          && label.lastBaselineOffsetFromBottom == whole.lastBaselineOffsetFromBottom,
                          "\(name) \(overflow) has its baselines in another place than AppKit's label.")
                try check(label.accessibilityValue() == text, "VoiceOver does not get the whole \(name) text.")
            }
        },
        Case("LabelTests.layoutFollowsWhatTheLabelCanShow") {
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            let window = host.primaryWindow
            let content = try require(window.window.contentView, "The window has no content.")
            @MainActor func label(_ paragraphs: Int, _ overflow: String) -> Label {
                let label = Label(labelWithString: "")
                content.addSubview(label)
                let text = (0..<paragraphs).map { String(format: "Line %06d", $0) }.joined(separator: "\n")
                set(label, text, overflow, NSSize(width: 170, height: 40), .natural, in: host)
                return label
            }
            counted = window.work.textLayout
            for overflow in ["truncate-tail", "wrap"] {
                let short = measured(label(170, overflow), in: window), long = measured(label(1360, overflow), in: window)
                try check(short > 1000 && long > 7 * short && long < 9 * short, "\(overflow) laid out \(short) characters of 170 lines, and \(long) of 1,360.")
            }
            let limited = label(1360, "wrap:3")
            let few = measured(label(170, "wrap:3"), in: window), many = measured(limited, in: window), asked = measured(limited, in: window)
            try check(asked == 0, "Asking three lines for their size again laid out \(asked) characters.")
            try check(few == many && few < 100, "Three lines laid out \(few) characters of 170 lines, and \(many) of 1,360.")

            // A fixed size is the answer, and room for two lines is what it draws.
            let fixed = label(1360, "wrap")
            @MainActor func answered(_ width: Double?) -> (LayoutAnswer, units: Int64) {
                counted = window.work.textLayout
                return (fixed.layoutAnswer(width: width), window.work.textLayout - counted)
            }
            fixed.lengths = (LayoutBound(exact: 170), LayoutBound(exact: 40))
            let settled = answered(170)
            try check(settled.units < 100 && settled.0.height == 40, "A label of a fixed size laid out \(settled.units) characters.")
            fixed.lengths = (LayoutBound(fills: true), LayoutBound(exact: 40))
            fixed.stringValue += "\nmore"
            let filling = answered(nil), filled = answered(170)
            try check(filling.units + filled.units < 32_000 && filled.0.height == 40,
                      "A wrapping label of a fixed height laid out \(filling.units) characters and then \(filled.units).")
            fixed.lengths.height = LayoutBound()
            let free = answered(170)
            try check(free.units > 15_000 && free.0.height > 15_000, "A label without a fixed height laid out only \(free.units) characters.")

            // Another text in a font that was asked before makes no label.
            let requests = window.work.sizeRequest
            LayoutCounts.charging(window) { fixed.stringValue += "\nand more"; _ = (fixed.layoutAnswer(width: 170), fixed.firstBaselineOffsetFromTop) }
            try check(window.work.sizeRequest - requests < 12, "Measuring a changed text asked for \(window.work.sizeRequest - requests) sizes.")

            let shown = label(1000, "truncate-tail")
            _ = measured(shown, in: window)
            shown.textColor = .systemRed
            _ = shown.firstBaselineOffsetFromTop
            let coloured = measured(shown, in: window)
            let start = window.work.textDraw
            _ = try pixels(shown)
            let drawn = window.work.textDraw - start
            try check(coloured == 0 && drawn > 0 && drawn < 200, "A colour laid out \(coloured) characters, and drawing three lines \(drawn).")
            shown.font = .systemFont(ofSize: 20)
            let bigger = measured(shown, in: window)
            try check(bigger > 10_000, "Another font laid out only \(bigger) characters.")
            shown.stringValue = "Short"
            let changed = measured(shown, in: window), repeated = measured(shown, in: window)
            try check(changed == 5 && repeated == 0, "A short text laid out \(changed) characters, or some again.")
        },
    ]
}
