import AppKit
import HostCore

/// The allowed scroll directions and their wire words.
enum ScrollAxis: String {
    case vertical, horizontal, both
}

/// `ui-scroll`: an eagerly realized stack in a native scroll view.
@MainActor
final class ScrollBox: Box {
    /// The content, which is also what scrolls.
    let stack = Stack(.vertical)
    var document: Stack { stack }
    override class var usualOpeningHeight: Double { 240 }
    var openingWidth = 320.0 { didSet { if openingWidth != oldValue { onRule?() } } }
    private(set) var axis: ScrollAxis = .vertical
    weak var focusOwner: WindowHost?
    private(set) var keyboardFocusable = false
    private var wasOverflowing = false

    init() {
        super.init(frame: .zero)
        autohidesScrollers = true
        drawsBackground = false
        focusRingType = .exterior
        documentView = stack
        setAxis(.vertical)
    }

    required init?(coder: NSCoder) { fatal("ScrollBox is not archived") }

    func setAxis(_ axis: ScrollAxis) {
        self.axis = axis
        stack.orientation = axis == .horizontal ? .horizontal : .vertical
        hasHorizontalScroller = axis != .vertical
        hasVerticalScroller = axis != .horizontal
        onRule?()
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

    /// The content's own item, below the item of the area.
    private func content(_ n: Node) -> LayoutItem? { n.item?.children.first }

    func layout(_ n: Node, _ item: LayoutItem) {
        guard let box = n.view as? ScrollBox else { return }
        let content = LayoutItem(.stack(LayoutStack()))
        content.view = box.stack
        item.hold([content])
        host?.layoutViewport(n, item) { [weak self, weak n, weak box] _ in
            guard let host = self?.host, let n, let box else { return LayoutViewport() }
            return LayoutViewport(
                scrollsAcross: box.axis != .vertical, scrollsDown: box.axis != .horizontal,
                openingWidth: min(box.openingWidth, Double(host.controlWindow(of: n).windowRoom().width)),
                openingHeight: box.openingHeight, settled: box.settled,
                clip: { [weak box] width, height in box.map { (Double($0.room.width), Double($0.room.height)) } ?? (width, height) },
                settling: { [weak box] place in if let box { box.settle(place) } else { place() } })
        }
        box.onRoom = { [weak item] in
            // The page places the content next if it is placing the area.
            guard let item, !item.placing else { return }
            item.changedInside()
            item.placeAgain(Host.applyFrame)
        }
        arrangeContent(n)
    }

    private func arrangeContent(_ n: Node) {
        guard let host, let box = n.view as? ScrollBox, let content = content(n) else { return }
        let align: String? = box.axis == .vertical ? "fill" : nil
        content.content = .stack(host.stackRule(n, vertical: box.stack.orientation == .vertical, align: align))
        host.sizeChanged(n)
        host.resized.append(content)
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let box = ScrollBox()
        box.focusOwner = host.controlWindow(of: n)
        return box
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host, let box = n.view as? ScrollBox else { return false }
        switch name {
        case "spacing", "padding": break
        case "axis":
            let word = value ?? "vertical"
            guard let axis = ScrollAxis(rawValue: word) else { fatal("scroll axis \(word) is not vertical, horizontal or both") }
            if axis == box.axis { return true }
            box.setAxis(axis)
            host.controlWindow(of: n).loopDirty = true
        case "opening-width":
            box.openingWidth = Double(Host.points(value ?? "320", name))
        case "opening-height":
            box.openingHeight = value.map { Double(Host.points($0, name)) } ?? ScrollBox.usualOpeningHeight
        default: return false
        }
        arrangeContent(n)
        return true
    }

    func refresh(_ n: Node) {
        guard let host, let box = n.view as? ScrollBox, let content = content(n) else { return }
        host.hold(n.children.compactMap(host.layoutChild), in: box.stack, of: content)
    }
}
