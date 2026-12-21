import AppKit

/// `ui-text`: a label. A wrapping one (`overflow` `wrap`) has no width of
/// its own; it wraps to the width its frame is given (`width` `fill` or a
/// bound), and its height follows from that width.
@MainActor
class Label: NSTextField {
    var wraps: Bool { maximumNumberOfLines != 1 }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if wraps { size.width = NSView.noIntrinsicMetric }
        return size
    }

    override func layout() {
        super.layout()
        prepareWrapping(width: frame.width)
    }

    func prepareWrapping(width: CGFloat) {
        if wraps, preferredMaxLayoutWidth != width {
            preferredMaxLayoutWidth = width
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
        (n.view as? Label)?.stringValue = n.textContent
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
