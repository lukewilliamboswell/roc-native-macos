import AppKit
import HostCore

/// `ui-text`: a label. A wrapping one (`overflow` `wrap`) has no width of
/// its own; it wraps to the width its frame is given (`width` `fill` or a
/// bound), and its height follows from that width. The host draws the text
/// itself, so that a long one is laid out in parts (`LabelText`).
@MainActor
class Label: NSTextField {
    var wraps: Bool { maximumNumberOfLines != 1 }

    /// The text that AppKit is asked about in parts, or nil if it is short.
    private var long: LabelText?
    /// The look in which AppKit last measured a short `text` whole.
    private var counted: LabelText.Look?
    /// The value that `long` was last decided for, its text and paragraphs.
    private var known: AnyObject?
    private var text: NSString?
    private var paragraphs: [Int]?

    /// The width and height that the app fixed. A long text is measured only
    /// for what they leave open.
    private var fixedWidth: CGFloat?
    private var fixedHeight: CGFloat?

    func fix(_ axis: NSLayoutConstraint.Orientation, at length: CGFloat?) {
        let before = (fixedWidth, fixedHeight)
        if axis == .horizontal { fixedWidth = length } else { fixedHeight = length }
        // A short text's size is the same as before.
        if paragraphs != nil, before != (fixedWidth, fixedHeight) { invalidateIntrinsicContentSize() }
    }

    /// Whether the text is laid out in parts. This lays out nothing.
    private var isLong: Bool {
        guard let cell, currentEditor() == nil else { return false }
        let value = cell.objectValue as AnyObject?
        if value !== known {
            known = value
            let new = stringValue as NSString
            text = new
            paragraphs = LabelText.paragraphs(of: new)
            long = nil
            counted = nil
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

    /// Set the text, unless the label has it. AppKit lays out a text that is
    /// set again, even an equal one.
    func show(_ text: String) {
        if !(stringValue as NSString).isEqual(to: text) { stringValue = text }
    }

    private func look(of cell: NSTextFieldCell, width: CGFloat) -> LabelText.Look {
        LabelText.Look(font: font, lineBreakMode: lineBreakMode, wraps: cell.wraps, width: cell.wraps ? width : LabelText.unbounded)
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
            // Only a line that does not wrap makes a label wider.
            if let fixedHeight, wraps || fixedWidth != nil {
                return NSSize(width: wraps ? NSView.noIntrinsicMetric : fixedWidth ?? 0, height: fixedHeight)
            }
            guard let text = longText(width: width) else { return super.intrinsicContentSize }
            size = NSSize(width: 0, height: text.height(lines: lineLimit))
            if !wraps { size.width = max(0, ((text.width - besideText) * 2).rounded(.up) / 2) }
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
        guard let cell = cell as? NSTextFieldCell, let text = longText(width: bounds.width) else { return super.draw(dirtyRect) }
        text.draw(in: bounds, lines: lineLimit, area: dirtyRect, cell: copy(of: cell), view: self)
    }

    /// A label of one line with the same font, for the baselines. Both are
    /// the same at any length, but AppKit lays out the whole text to tell.
    private var oneLine: NSTextField {
        let label = NSTextField(labelWithString: "x")
        label.font = font
        return label
    }

    override var firstBaselineOffsetFromTop: CGFloat {
        !isLong ? super.firstBaselineOffsetFromTop : oneLine.firstBaselineOffsetFromTop
    }

    override var lastBaselineOffsetFromBottom: CGFloat {
        !isLong ? super.lastBaselineOffsetFromBottom : oneLine.lastBaselineOffsetFromBottom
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

    func make(_ n: Node) -> NSView? {
        return Label(labelWithString: "")
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "color": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let label = n.view as? Label else { return false }
        if name == "font" {
            label.font = Host.font(n.attrs)
            return true
        }
        return host.applyTextLook(label, n, name, value)
    }

    func refresh(_ n: Node) {
        (n.view as? Label)?.show(n.textContent)
    }
}

extension Host {
    func applyTextLook(_ label: NSTextField, _ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "text-style", "font-size", "weight", "design":
            label.font = Host.font(n.attrs)
        case "color":
            label.textColor = Host.color(value ?? "label")
        case "overflow":
            setOverflow(label, value ?? "truncate-tail")
        case "text-align":
            label.alignment = Host.textAlignment(value ?? "natural")
        default: return false
        }
        return true
    }
}
