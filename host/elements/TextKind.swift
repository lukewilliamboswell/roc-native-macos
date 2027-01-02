import AppKit
import HostCore

/// `ui-text`: a label. A wrapping one (`overflow` `wrap`) takes its height
/// from the width it is given. The host draws the text itself, so that a
/// long one is laid out in parts (`LabelText`).
@MainActor
class Label: NSTextField, LayoutMeasuring {
    var wraps: Bool { maximumNumberOfLines != 1 }

    override var acceptsFirstResponder: Bool {
        super.acceptsFirstResponder || (isSelectable && isEnabled)
    }

    /// The text that AppKit is asked about in parts, or nil if it is short.
    private var long: LabelText?
    /// The look in which AppKit last measured a short `text` whole.
    private var counted: LabelText.Look?
    /// The cell value and the text and paragraphs measured for it.
    private var known: AnyObject?
    private var text: NSString?
    private var paragraphs: [Int]?

    override var menu: NSMenu? {
        get { super.menu ?? menuOfRow() }
        set { super.menu = newValue }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        super.menu == nil && tableForMenu != nil ? openedMenuOfRow() : super.menu(for: event)
    }

    /// Only VoiceOver asks the text for the menu of its row. The table decides about a click.
    override func rightMouseDown(with event: NSEvent) {
        if super.menu == nil, let table = tableForMenu { table.rightMouseDown(with: event) } else { super.rightMouseDown(with: event) }
    }

    /// The lengths that the app gave. What they settle is not measured.
    var lengths = (width: LayoutBound(), height: LayoutBound())
    /// The widest line, up to a limit, in the look it was last measured in.
    private var widest: (look: LabelText.Look, limit: CGFloat, width: CGFloat)?

    func layoutAnswer(width: Double?) -> LayoutAnswer {
        guard wraps else {
            if let width = lengths.width.exact, let height = lengths.height.exact { return LayoutAnswer(width: width, height: height) }
            let size = intrinsicContentSize
            return LayoutAnswer(width: Double(size.width.rounded(.up)), height: Double(size.height.rounded(.up)))
        }
        // A label that fills takes the room that others leave, so its own
        // width is only what it keeps for itself.
        let own = lengths.width.fills || width != nil ? Self.leastEms * (font?.pointSize ?? NSFont.systemFontSize) : .infinity
        var answer = LayoutAnswer(width: lengths.width.exact ?? Double(textWidth(upTo: own).rounded(.up)))
        answer.leastWidth = min(answer.width, Double((Self.leastEms * (font?.pointSize ?? NSFont.systemFontSize)).rounded(.up)))
        // Text that wraps never makes a window wider.
        answer.firmWidth = answer.leastWidth
        if let width { answer.width = width }
        if let height = lengths.height.exact {
            answer.height = height
        } else if let width {
            // The label is drawn in its frame, so it is measured in that width.
            prepareWrapping(width: frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: 0)).width)
            answer.height = Double(intrinsicContentSize.height.rounded(.up))
        } else {
            answer.height = Double(oneLine.height.rounded(.up))
        }
        return answer
    }

    /// A wrapping label keeps room for this many times its font's size.
    private static let leastEms: CGFloat = 8

    /// The backing scale used to round single-line label widths to whole pixels.
    private var backingScale: CGFloat {
        max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
    }

    /// The width of the text without wrapping, or `limit` if it is wider.
    private func textWidth(upTo limit: CGFloat) -> CGFloat {
        guard let cell = cell as? NSTextFieldCell else { return 0 }
        _ = isLong
        let look = look(of: cell, width: LabelText.unbounded)
        if let widest, widest.look == look, widest.limit == limit || widest.width < min(limit, widest.limit) { return widest.width }
        let inside = LabelText.width(of: stringValue as NSString, upTo: limit + besideText, cell: copy(of: cell)) - besideText
        let scale = backingScale
        let width = min(limit, max(0, (inside * scale).rounded(.up) / scale))
        widest = (look, limit, width)
        return width
    }

    /// Whether the text is laid out in parts. This lays out nothing.
    private var isLong: Bool {
        guard let cell else { return false }
        if currentEditor() != nil {
            guard isSelectable, !isEditable else { return false }
            // AppKit gives this value a new identity on each read. show(_:) invalidates it when the text changes.
            if text != nil { return paragraphs != nil }
        }
        let value = cell.objectValue as AnyObject?
        if text == nil || value !== known {
            known = value
            let new = stringValue as NSString
            text = new
            paragraphs = LabelText.paragraphs(of: new)
            long = nil
            counted = nil
            widest = nil
        }
        return paragraphs != nil
    }

    private func longText(width: CGFloat) -> LabelText? {
        guard isLong, let cell = cell as? NSTextFieldCell, let text, let paragraphs else { return nil }
        let look = look(of: cell, width: width)
        if let long, long.look == look { return long }
        let new = LabelText(text, starts: paragraphs, look: look, cell: copy(of: cell))
        long = new
        return new
    }

    /// Set the text, unless the label has it, and tell whether it was new.
    /// AppKit lays out a text that is set again, even an equal one.
    @discardableResult
    func show(_ text: String) -> Bool {
        if (stringValue as NSString).isEqual(to: text) { return false }
        if isSelectable, let editor = currentEditor() {
            editor.string = text
            editor.selectedRange = NSRange(location: 0, length: 0)
        }
        self.text = nil
        stringValue = text
        updateAccessibility()
        return true
    }

    /// Whether the label is the title of a control, which VoiceOver reads with the control.
    var isControlTitle = false { didSet { updateAccessibility() } }

    /// VoiceOver gets the cell of a label. It skips a title, and an unnamed text that is empty.
    func updateAccessibility() {
        let hasLabel = !(accessibilityLabel()?.isEmpty ?? true)
        cell?.setAccessibilityElement(!isControlTitle && ((stringValue as NSString).length > 0 || hasLabel))
    }

    private func look(of cell: NSTextFieldCell, width: CGFloat) -> LabelText.Look {
        LabelText.Look(font: font, lineBreakMode: lineBreakMode, alignment: alignment, wraps: cell.wraps, width: cell.wraps ? width : LabelText.unbounded)
    }

    private func copy(of cell: NSTextFieldCell) -> NSTextFieldCell {
        guard let copy = cell.copy() as? NSTextFieldCell else { fatal("A label's cell does not copy") }
        // Without its view, a cell breaks some lines in another place.
        copy.controlView = self
        return copy
    }

    /// The lines that a wrapping label may show, or 0 for all of them. One
    /// that does not wrap shows each paragraph on its own line.
    private var lineLimit: Int { wraps ? maximumNumberOfLines : 0 }

    /// `preferredMaxLayoutWidth` leaves out the space that AppKit keeps
    /// beside the text of a label, and the width that it draws in does not.
    private var besideText: CGFloat { alignmentRectInsets.left + alignmentRectInsets.right }

    override var intrinsicContentSize: NSSize {
        let width = preferredMaxLayoutWidth > 0 ? preferredMaxLayoutWidth + besideText : LabelText.unbounded
        var size: NSSize
        if isLong {
            guard let text = longText(width: width) else { return super.intrinsicContentSize }
            size = NSSize(width: 0, height: text.height(lines: lineLimit))
            if !wraps {
                let scale = backingScale
                size.width = max(0, ((text.width - besideText) * scale).rounded(.up) / scale)
            }
        } else {
            size = super.intrinsicContentSize
            // AppKit can ask again for the same answer, which it keeps.
            if LayoutCounts.installed, let text, let cell = cell as? NSTextFieldCell, counted != look(of: cell, width: width) {
                counted = look(of: cell, width: width)
                LayoutCounts.count(.textLayout, self, by: text.length)
            }
        }
        if wraps { size.width = NSView.noIntrinsicMetric }
        return size
    }

    override func draw(_ dirtyRect: NSRect) {
        guard currentEditor() == nil, let cell = cell as? NSTextFieldCell else { return super.draw(dirtyRect) }
        let text = longText(width: bounds.width), isMarked = isOnSelection(cell)
        guard text != nil || isMarked else { return super.draw(dirtyRect) }
        let copy = copy(of: cell)
        if isMarked { copy.textColor = .alternateSelectedControlTextColor }
        if let text {
            text.draw(in: bounds, lines: lineLimit, area: dirtyRect, cell: copy, view: self)
        } else {
            copy.draw(withFrame: bounds, in: self)
        }
    }

    /// Whether the app chose the colour. AppKit shows its own label colours in white on a
    /// selection, and leaves another one as it is.
    var hasOwnColor = false

    /// Whether the text could be lost in the colour of the selected row that it is on. In
    /// a box with a fill, a gradient or a material of its own, it is on that.
    private func isOnSelection(_ cell: NSTextFieldCell) -> Bool {
        guard hasOwnColor, cell.backgroundStyle == .emphasized else { return false }
        var view = superview
        while let next = view, !(next is NSTableRowView) {
            if let box = next as? Surface, box.backing != nil || box.shownFill.alphaComponent > 0.5 { return false }
            view = next.superview
        }
        return view != nil
    }

    /// The size and baselines of one line. They are the same at any length,
    /// but AppKit lays out the whole text to tell, and making a label to ask
    /// costs more than the rest of a measurement. So each font is asked once.
    struct Line {
        let height, first, last: CGFloat

        @MainActor private static var known: [ObjectIdentifier: (font: NSFont, line: Line)] = [:]

        @MainActor static func of(_ font: NSFont) -> Line {
            if let known = known[ObjectIdentifier(font)] { return known.line }
            let label = NSTextField(labelWithString: "x")
            label.font = font
            let line = Line(height: label.intrinsicContentSize.height, first: label.firstBaselineOffsetFromTop, last: label.lastBaselineOffsetFromBottom)
            // An app that animates a font's size makes many of them.
            if known.count >= 256 { known.removeAll() }
            known[ObjectIdentifier(font)] = (font, line)
            return line
        }
    }

    private var oneLine: Line { .of(font ?? .systemFont(ofSize: NSFont.systemFontSize)) }

    /// The height of a line, below which AppKit draws outside the frame.
    var lineHeight: Double { Double(oneLine.height.rounded(.up)) }

    override var firstBaselineOffsetFromTop: CGFloat {
        !isLong ? super.firstBaselineOffsetFromTop : oneLine.first
    }

    override var lastBaselineOffsetFromBottom: CGFloat {
        !isLong ? super.lastBaselineOffsetFromBottom : oneLine.last
    }

    override func layout() {
        super.layout()
        prepareWrapping(width: frame.width)
    }

    /// Wrap at the width of a frame, so that the text is measured in the
    /// width it is drawn in.
    func prepareWrapping(width: CGFloat) {
        let inside = max(0, width - besideText)
        if wraps, preferredMaxLayoutWidth != inside {
            preferredMaxLayoutWidth = inside
            invalidateIntrinsicContentSize()
        }
    }
}

@MainActor
final class TextKind: ElementHandler, ElementKind {
    static let names = ["ui-text"]

    func takesFont(_ n: Node) -> Bool { true }
    func applyFont(_ n: Node) { _ = set(n, "design", n.attrs["design"]) }

    func make(_ n: Node) -> NSView? {
        let label = Label(labelWithString: "")
        host?.setOverflow(label, "truncate-tail")
        label.updateAccessibility()
        return label
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.growsTaller = true }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "color", "enabled", "label", "selectable": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let label = n.view as? Label else { return false }
        switch name {
        case "font": label.font = Host.font(n.attrs, in: host.fonts(of: n))
        case "color", "enabled":
            _ = host.applyTextLook(label, n, "color", n.attrs["color"])
            // The title of a control that can't be used is as faint as AppKit's own titles then.
            if !host.controlEnabled(n.attrs["enabled"]) { label.textColor = Host.fadedTitle(Host.color(n.attrs["color"] ?? "label")) }
        case "selectable":
            let selectable = value == "true"
            guard label.isSelectable != selectable else { return true }
            let window = host.controlWindow(of: n)
            if selectable {
                window.loopDirty = true
            } else {
                window.focusWillChange(in: label)
                if let editor = label.currentEditor() {
                    editor.selectedRange = NSRange(location: 0, length: 0)
                    label.window?.makeFirstResponder(nil)
                }
            }
            label.isSelectable = selectable
        default: return host.applyTextLook(label, n, name, value)
        }
        return true
    }

    func refresh(_ n: Node) {
        (n.view as? Label)?.show(n.textContent)
    }
}

extension Host {
    func applyTextLook(_ label: NSTextField, _ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "size", "text-style", "font-size", "weight", "design":
            label.font = Host.textFont(n.attrs, in: fonts(of: n))
        case "color":
            label.textColor = Host.color(value ?? "label")
            (label as? Label)?.hasOwnColor = value.map { !$0.hasSuffix("label") } ?? false
        case "overflow":
            setOverflow(label, value ?? "truncate-tail")
            n.item?.wraps = label.maximumNumberOfLines != 1
        case "text-align":
            label.alignment = Host.textAlignment(value ?? "natural")
        case "label":
            let text = Host.controlLabel(value)
            label.setAccessibilityLabel(text)
            label.cell?.setAccessibilityLabel(text)
            (label as? Label)?.updateAccessibility()
        default: return false
        }
        return true
    }
}
