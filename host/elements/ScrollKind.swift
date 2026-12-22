import AppKit
import HostCore

/// The allowed scroll directions and their wire words.
enum ScrollAxis: String {
    case vertical, horizontal, both
}

/// `ui-scroll`: an eagerly realized stack in a native scroll view.
@MainActor
final class ScrollBox: Box {
    let stack = NSStackView()
    let document = FlippedView()
    private(set) var axis: ScrollAxis = .vertical
    weak var focusOwner: WindowHost?
    private(set) var keyboardFocusable = false
    private var wasOverflowing = false
    private lazy var pinnedWidth = document.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
    private lazy var pinnedHeight = document.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)

    init() {
        super.init(frame: .zero)
        autohidesScrollers = true
        drawsBackground = false
        focusRingType = .exterior
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        documentView = document
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        ])
        setAxis(.vertical)
    }

    required init?(coder: NSCoder) { fatal("ScrollBox is not archived") }

    func setAxis(_ axis: ScrollAxis) {
        self.axis = axis
        pinnedWidth.isActive = false
        pinnedHeight.isActive = false
        stack.orientation = axis == .horizontal ? .horizontal : .vertical
        stack.alignment = axis == .horizontal ? .centerY : .leading
        hasHorizontalScroller = axis != .vertical
        hasVerticalScroller = axis != .horizontal
        pinnedWidth.isActive = axis == .vertical
        pinnedHeight.isActive = axis == .horizontal
    }

    private var scrollsHorizontally: Bool {
        axis != .vertical && document.bounds.width > contentView.bounds.width + 0.5
    }

    private var scrollsVertically: Bool {
        axis != .horizontal && document.bounds.height > contentView.bounds.height + 0.5
    }

    var overflows: Bool { scrollsHorizontally || scrollsVertically }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        let overflowing = overflows
        if wasOverflowing != overflowing {
            wasOverflowing = overflowing
            focusOwner?.scrollOverflowChanged()
        }
    }

    func allowKeyboardFocus(_ allowed: Bool) {
        guard keyboardFocusable != allowed else { return }
        keyboardFocusable = allowed
        setAccessibilityEnabled(allowed)
    }

    override var acceptsFirstResponder: Bool { keyboardFocusable }

    override func becomeFirstResponder() -> Bool {
        guard keyboardFocusable else { return false }
        // Keep the scroll view as the responder. AppKit ordinarily defers
        // to a focusable control in its document.
        setAccessibilityFocused(true)
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        setAccessibilityFocused(false)
        needsDisplay = true
        return true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(rect: focusRingMaskBounds).fill()
    }

    private func keyboardAxis(_ key: String, sidewaysPage: Bool = false) -> ScrollAxis? {
        switch key {
        case "ArrowLeft", "ArrowRight": .horizontal
        case "ArrowUp", "ArrowDown": .vertical
        case "PageUp", "PageDown", "Home", "End": sidewaysPage || !scrollsVertically ? .horizontal : .vertical
        default: nil
        }
    }

    private func scrollArea(along axis: ScrollAxis, startingAt start: NSView?) -> ScrollBox? {
        var cursor = start
        while let view = cursor {
            if let scroll = view as? ScrollBox,
               axis == .horizontal ? scroll.scrollsHorizontally : scroll.scrollsVertically {
                return scroll
            }
            cursor = view.superview
        }
        return nil
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let key = Host.keyName(event) else { return super.keyDown(with: event) }
        let page = key == "PageUp" || key == "PageDown"
        guard modifiers.isEmpty || (page && modifiers == .shift),
              let axis = keyboardAxis(key, sidewaysPage: modifiers == .shift),
              let first = scrollArea(along: axis, startingAt: self) else { return super.keyDown(with: event) }
        let horizontal = axis == .horizontal
        let boundary = key == "Home" || key == "End"
        let forward = key == "ArrowDown" || key == "ArrowRight" || key == "PageDown" || key == "End"
        // A nested scroll area can supply its ancestors' only Tab stop.
        // Keep it focused while a clamped move goes to the next eligible area.
        var area: ScrollBox? = first
        while let scroll = area {
            let visible = scroll.documentVisibleRect
            let rtl = horizontal && (page || boundary) && scroll.userInterfaceLayoutDirection == .rightToLeft
            let direction: CGFloat = forward != rtl ? 1 : -1
            let distance: CGFloat
            if boundary {
                distance = horizontal ? scroll.document.bounds.width : scroll.document.bounds.height
            } else if page {
                distance = horizontal ? visible.width : visible.height
            } else {
                distance = 32
            }
            var origin = visible.origin
            if horizontal { origin.x += direction * distance }
            else { origin.y += direction * distance }
            if scroll.scrollDocument(to: origin) { return }
            area = scrollArea(along: axis, startingAt: scroll.superview)
        }
    }

    @discardableResult
    func scrollDocument(to origin: NSPoint) -> Bool {
        let visible = documentVisibleRect
        let bounds = document.bounds
        let x = axis == .vertical ? 0 : min(max(0, origin.x), max(0, bounds.width - visible.width))
        let y = axis == .horizontal ? 0 : min(max(0, origin.y), max(0, bounds.height - visible.height))
        let clamped = NSPoint(x: x, y: y)
        guard clamped != visible.origin else { return false }
        // A trailing-pinned document can have a negative frame origin in RTL.
        let clip = contentView
        clip.scroll(to: clip.convert(clamped, from: document))
        reflectScrolledClipView(clip)
        return documentVisibleRect.origin != visible.origin
    }
}

@MainActor
final class ScrollKind: ElementHandler, ElementKind {
    static let names = ["ui-scroll"]

    func stackPlacement(_ n: Node) -> StackPlacement { .constraints }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        guard let box = n.view as? ScrollBox else { return .content }
        if !box.settled { setOpeningWidth(box, n) }
        return .viewport(box, measuresChildren: true)
    }

    private func setOpeningWidth(_ box: ScrollBox, _ n: Node) {
        guard let host else { return }
        let width = Host.points(n.attrs["opening-width"] ?? "320", "opening-width")
        let opening = width > 0 && box.axis != .vertical
            ? min(width, host.controlWindow(of: n).windowRoom().width) : nil
        host.setSize(box, "opening-width", opening, priority: .init(box.settled ? 49 : 300))
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let box = ScrollBox()
        box.focusOwner = host.controlWindow(of: n)
        box.setContentHuggingPriority(.init(1), for: .vertical)
        return box
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? ScrollBox else { return false }
        switch name {
        case "spacing", "padding":
            host.configure(box.stack, n)
        case "axis":
            let word = value ?? "vertical"
            guard let axis = ScrollAxis(rawValue: word) else { fatal("scroll axis \(word) is not vertical, horizontal or both") }
            if axis != box.axis {
                // A cross-axis fill is a constraint on the old orientation.
                for view in box.stack.arrangedSubviews { host.setFill(view, in: box.stack, false) }
                box.setAxis(axis)
                host.configure(box.stack, n)
                host.controlWindow(of: n).loopDirty = true
                setOpeningWidth(box, n)
            }
        case "opening-width":
            setOpeningWidth(box, n)
        case "opening-height":
            host.setSize(box, "opening-height", value.map { Host.points($0, name) }, priority: .init(box.settled ? 49 : 300))
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let box = n.view as? ScrollBox else { return }
        host.arrange(box.stack, n, fillAll: box.axis == .vertical, fillAcross: box.axis != .both)
    }
}
