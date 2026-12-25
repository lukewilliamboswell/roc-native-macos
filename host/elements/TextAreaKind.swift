import AppKit
import HostDrawing

@MainActor
final class TextAreaKind: ElementHandler, ElementKind, NSTextViewDelegate {
    static let names = ["ui-text-area"]

    func takesFont(_ n: Node) -> Bool { true }
    func applyFont(_ n: Node) { _ = set(n, "design", n.attrs["design"]) }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let scroll = TextScroll(holding: NSTextView.scrollableTextView())
        scroll.showBorder(nil)
        if let text = scroll.documentView as? NSTextView {
            text.isRichText = false
            text.allowsUndo = true
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.textContainerInset = TextScroll.room
            text.delegate = self
            host.byView[ObjectIdentifier(text)] = n
        }
        return scroll
    }

    func attach(_ n: Node) {
        guard let host else { return }
        host.mountTextControl(n)
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "color", "tint", "substitutions": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let scroll = n.view as? NSScrollView else { return false }
        switch name {
        case "value":
            host.updateText(n)
        case "design", "size":
            let points = NSFont.systemFontSize(for: Host.controlSize(n.attrs["size"] ?? "regular"))
            (scroll.documentView as? NSTextView)?.font = FontWords.font(size: points, weight: "regular", design: host.fonts(of: n).design(n.attrs["design"]))
        case "border":
            scroll.showBorder(value)
            showRoom(scroll, n)
        case "background":
            guard let text = scroll.documentView as? NSTextView else { return false }
            text.backgroundColor = value.map(Host.color) ?? .textBackgroundColor
            text.drawsBackground = value != "clear"
            showRoom(scroll, n)
        case "color":
            guard let text = scroll.documentView as? NSTextView else { return false }
            host.showTextColor(text, n)
        case "tint":
            (scroll.documentView as? NSTextView)?.showTint(Host.tint(value))
        case "substitutions":
            guard let scroll = scroll as? TextScroll, let text = scroll.documentView as? NSTextView else { return false }
            scroll.checks.isKept = TextChecks.isOff(value)
            scroll.checks.show(in: text)
        case "enabled":
            guard let text = scroll.documentView as? NSTextView else { return false }
            host.applyTextEnabled(text, n, value)
        case "label":
            (scroll.documentView as? NSTextView)?.setAccessibilityLabel(Host.controlLabel(value))
        default: return false
        }
        return true
    }

    /// The room around the text belongs to its frame or its ground. Without both, the text starts
    /// where that of a field without a border does, and what is behind them gives the room.
    private func showRoom(_ scroll: NSScrollView, _ n: Node) {
        (scroll as? TextScroll)?.isBare = n.attrs["border"] == "none" && n.attrs["background"] == "clear"
    }

    func unmount(_ n: Node, in window: WindowHost) {
        host?.forgetEdit(of: n, named: host?.textEditing(n)?.unheard, in: window)
    }

    func recycle(_ n: Node, in window: WindowHost) { unmount(n, in: window) }

    func detach(_ n: Node) {
        guard let host else { return }
        host.forgetTextControl(n)
        if let scroll = n.view as? NSScrollView, let text = scroll.documentView as? NSTextView {
            text.delegate = nil
            host.byView.removeValue(forKey: ObjectIdentifier(text))
        }
    }

    func textDidChange(_ note: Notification) {
        guard let host, let view = note.object as? NSTextView,
              let n = host.byView[ObjectIdentifier(view)] else { return }
        host.textEditing(n)?.changed(host: host)
    }
}

/// AppKit's scroll view of a text, whose room around the text can go. A field keeps two points for
/// the caret outside the edge by which the host places it, and so does this one.
private final class TextScroll: NSScrollView {
    static let room = NSSize(width: 4, height: 6)
    private static let caret: CGFloat = 2
    private var padding: CGFloat = 0
    var checks = TypedText()

    convenience init(holding usual: NSScrollView) {
        self.init(frame: usual.frame)
        hasVerticalScroller = usual.hasVerticalScroller
        hasHorizontalScroller = usual.hasHorizontalScroller
        autohidesScrollers = usual.autohidesScrollers
        drawsBackground = usual.drawsBackground
        documentView = usual.documentView
        padding = text?.textContainer?.lineFragmentPadding ?? 0
    }

    private var text: NSTextView? { documentView as? NSTextView }

    var isBare = false {
        didSet {
            text?.textContainerInset = isBare ? .zero : Self.room
            text?.textContainer?.lineFragmentPadding = isBare ? Self.caret : padding
        }
    }

    override var alignmentRectInsets: NSEdgeInsets {
        isBare ? NSEdgeInsets(top: 0, left: Self.caret, bottom: 0, right: Self.caret) : super.alignmentRectInsets
    }
}
