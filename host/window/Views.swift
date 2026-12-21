// AppKit views for the `ui-*` elements, and AppKit events back into the engine.

import AppKit

/// A view whose origin is its top-left, so a scroll area's content starts at the top.
@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A scroll view that takes the window's slack. Once the window has been
/// sized for its opening preferences (`settled`), the window sizes it
/// within its frame bounds.
@MainActor
class Box: NSScrollView {
    var settled = false
}

/// AppKit controls can retrieve events inside mouseDown and send actions
/// without returning those events through NSApplication.sendEvent.
@MainActor
func sendTrackedAction(_ press: NSEvent?, continuous: Bool, send: () -> Bool) -> Bool {
    guard let press, let session = Observe.current, let loop = session.runLoop else { return send() }
    let tracked = NSApp.currentEvent.flatMap { event -> NSEvent? in
        guard event.windowNumber == press.windowNumber, event.timestamp >= press.timestamp else { return nil }
        switch event.type {
        case .leftMouseUp: return event
        case .leftMouseDragged where continuous: return event
        case .leftMouseDown where continuous && event.eventNumber == press.eventNumber && event.timestamp == press.timestamp:
            return press
        default: return nil
        }
    }
    return loop.controlAction(tracked, at: session.now(), send)
}

@MainActor
class InputButton: NSButton {
    private var press: NSEvent?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { retainNativeKey(event) }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let previous = press
        press = event
        defer { press = previous }
        super.mouseDown(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        sendTrackedAction(press, continuous: false) { super.sendAction(action, to: target) }
    }
}

@MainActor
final class InputSwitch: NSSwitch {
    override func keyDown(with event: NSEvent) {
        retainHorizontalGesture(event)
        super.keyDown(with: event)
    }
}

@MainActor
final class InputSegments: NSSegmentedControl {
    override func keyDown(with event: NSEvent) {
        retainHorizontalGesture(event)
        super.keyDown(with: event)
    }
}

private extension NSControl {
    /// Switches and segmented controls handle Left and Right even with
    /// Shift or Option, but use Space only without modifiers.
    func retainHorizontalGesture(_ event: NSEvent) {
        switch event.keyCode {
        case 123, 124:
            retainNativeKey(event)
        case 49 where Menus.keyFlags(event.modifierFlags) == 0:
            retainNativeKey(event)
        default:
            break
        }
    }

    /// Some cells forward key-down while processing their keyboard gesture
    /// through AppKit's window handling or the matching key-up.
    func retainNativeKey(_ event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.command, .control]).isEmpty,
              let owner = (target as? Host)?.window(for: window), owner.responderShortcut?.event === event else { return }
        owner.responderShortcut = nil
    }
}

@MainActor
final class InputSlider: NSSlider {
    private var press: NSEvent?

    override func keyDown(with event: NSEvent) {
        if [123, 124, 125, 126].contains(event.keyCode) { retainNativeKey(event) }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        trackingPress(event) { super.mouseDown(with: event) }
    }

    func trackingPress(_ event: NSEvent, perform: () -> Void) {
        let previous = press
        press = event
        defer { press = previous }
        perform()
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        sendTrackedAction(press, continuous: true) { super.sendAction(action, to: target) }
    }
}

/// Driven runs set the colour through the action without showing native pickers.
@MainActor
final class InputColorWell: NSColorWell {
    var driven = false

    override func activate(_ exclusive: Bool) {
        if !driven { super.activate(exclusive) }
    }

    // Space belongs to the well. Other keys still traverse AppKit's
    // responder chain during a spec.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            if driven { return }
            retainNativeKey(event)
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if !driven || event.keyCode != 49 { super.keyUp(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if !driven { super.mouseDown(with: event) }
    }

    override func performClick(_ sender: Any?) {
        if !driven { super.performClick(sender) }
    }
}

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

/// A line drawn around a surface.
enum Stroke {
    case none
    case solid(NSColor, Double)
    case dashed(NSColor, Double)
}

/// `ui-box`: one child inside `insets`, over a rounded fill with a border.
/// It draws with `NSColor`s in `draw(_:)`, where AppKit has set the view's
/// appearance, so a semantic or adaptive colour follows light and dark mode.
@MainActor
class Surface: NSView {
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var border: Stroke = .none {
        didSet {
            // Drawn from here on: the layer stops drawing its own fill.
            if case .dashed = border, let layer {
                layer.backgroundColor = nil
                layer.borderWidth = 0
                layer.cornerRadius = 0
            }
            needsDisplay = true
        }
    }
    var radius: Double = 8 { didSet { needsDisplay = true } }
    private(set) var child: NSView?
    private var pins: [NSLayoutConstraint] = []
    /// Top, leading, bottom, trailing. No admissible evidence identifies
    /// the macOS 15 library exporting the CGFloat descriptor that NSEdgeInsets needs.
    var insets: [Double] = [12, 12, 12, 12] {
        didSet { place() }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatal("Surface is not archived") }

    /// Hold `view` (or nothing) as the child.
    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        guard let view else { pins = []; return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        place()
    }

    private func place() {
        NSLayoutConstraint.deactivate(pins)
        guard let view = child else { pins = []; return }
        pins = insetPins(for: view, in: self, insets)
        NSLayoutConstraint.activate(pins)
    }

    /// A fill and a solid border are the layer's own properties: no
    /// backing store to draw into, which at 100,000 boxes was 1.5 GB of
    /// Core Animation memory and most of the first frame's time. A dashed
    /// border is drawn (`draw(_:)`).
    override var wantsUpdateLayer: Bool {
        if case .dashed = border { return false }
        return true
    }

    override func updateLayer() {
        guard let layer else { return }
        var lineWidth: Double = 0
        var stroke = NSColor.clear
        if case let .solid(color, width) = border {
            lineWidth = width
            stroke = color
        }
        // As `draw(_:)` strokes a path inset by half the line: the outer
        // corner radius is the radius plus half the line.
        layer.cornerRadius = radius + lineWidth / 2
        layer.backgroundColor = fill.cgColor
        layer.borderWidth = lineWidth
        layer.borderColor = stroke.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var lineWidth: Double = 0
        switch border {
        case .none: break
        case let .solid(_, width), let .dashed(_, width): lineWidth = width
        }
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        switch border {
        case .none:
            break
        case let .solid(color, width):
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        case let .dashed(color, width):
            path.lineWidth = width
            path.setLineDash([6, 4], count: 2, phase: 0)
            color.setStroke()
            path.stroke()
        }
    }
}

@MainActor
private func insetPins(for child: NSView, in parent: NSView, _ insets: [Double]) -> [NSLayoutConstraint] {
    [
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets[0]),
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets[1]),
        parent.trailingAnchor.constraint(equalTo: child.trailingAnchor, constant: insets[3]),
        parent.bottomAnchor.constraint(equalTo: child.bottomAnchor, constant: insets[2]),
    ]
}

/// A native titled border with one inset child in the box's content view.
@MainActor
final class GroupBox: NSBox {
    private var child: NSView?
    private var pins: [NSLayoutConstraint] = []
    var insets: [Double] = [12, 12, 12, 12] {
        didSet { place() }
    }

    init() {
        super.init(frame: .zero)
        boxType = .primary
        contentViewMargins = .zero
        setHeading("")
    }

    required init?(coder: NSCoder) { fatal("GroupBox is not archived") }

    func setHeading(_ text: String) {
        title = text
        titlePosition = text.isEmpty ? .noTitle : .atTop
        setAccessibilityLabel(text.isEmpty ? nil : text)
    }

    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        if let view, let contentView {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        place()
    }

    private func place() {
        NSLayoutConstraint.deactivate(pins)
        guard let child, let contentView else { pins = []; return }
        pins = insetPins(for: child, in: contentView, insets)
        NSLayoutConstraint.activate(pins)
    }
}

/// A window's bottom bar, with its own inset stack and native separator.
@MainActor
final class StatusBarView: NSView {
    private let stack = NSStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        // AppKit gives a separator a five-point frame around its line.
        // Center it in a one-point band so the frame takes no extra room.
        let separatorBand = NSView()
        separatorBand.clipsToBounds = true
        let separator = NSBox()
        separator.boxType = .separator
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        // Keep the bar at its natural height when the page has room to grow.
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        separatorBand.translatesAutoresizingMaskIntoConstraints = false
        separator.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        separatorBand.addSubview(separator)
        addSubview(separatorBand)
        addSubview(stack)
        // The display or an explicit window limit can be narrower than a
        // fixed-width child. Keep the bar at the window's actual edges.
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        trailing.priority = .init(499)
        NSLayoutConstraint.activate([
            separatorBand.topAnchor.constraint(equalTo: topAnchor),
            separatorBand.leadingAnchor.constraint(equalTo: leadingAnchor),
            separatorBand.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorBand.heightAnchor.constraint(equalToConstant: 1),
            separator.centerYAnchor.constraint(equalTo: separatorBand.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: separatorBand.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: separatorBand.trailingAnchor),
            stack.topAnchor.constraint(equalTo: separatorBand.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailing,
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatal("StatusBarView is not archived") }

    func hold(_ child: NSView) {
        guard stack.arrangedSubviews.first !== child else { return }
        for previous in stack.arrangedSubviews {
            stack.removeArrangedSubview(previous)
            previous.removeFromSuperview()
        }
        stack.addArrangedSubview(child)
    }
}

/// A native button with link semantics and the pointing-hand cursor.
@MainActor
final class LinkButton: InputButton {
    override var acceptsFirstResponder: Bool { isEnabled }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

// Even a nil description lets AppKit supply a name such as "trash".
// Only the button title or the image's explicit label should be spoken.
@MainActor
private func symbolImage(_ name: String) -> NSImage? {
    let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    icon?.accessibilityDescription = ""
    return icon
}

// AppKit exposes the cell as AXImage. Exposing its parent too produces
// a second, AXUnknown element with the same name. Keep both labels current
// after symbol replacement and expose just the image.
private extension NSImageView {
    func describeSymbol(_ text: String) {
        let label = text.isEmpty ? nil : text
        setAccessibilityLabel(label)
        if cell == nil { setAccessibilityRole(.image) }
        setAccessibilityElement(cell == nil && label != nil)
        cell?.setAccessibilityLabel(label)
        cell?.setAccessibilityElement(label != nil)
    }
}

extension Host {
    // MARK: Views

    static let namedFieldKinds = ["ui-secure-field", "ui-search-field", "ui-combo-box", "ui-token-field"]

    /// Give an element its AppKit view, decided once by its name.
    func makeView(_ n: Node) {
        // These wrappers use their child's view (Hover.swift).
        guard n.view == nil, let name = n.name,
              name != "ui-hover", name != "ui-tooltip", name != "ui-popover",
              name != "ui-popover-anchor", name != "ui-form-row", name != "ui-window" else { return }
        let view: NSView
        switch name {
        case "ui-row" where columnList(of: n) != nil:
            return
        case "ui-outline-row" where n.parent?.view is OutlineBox && (n.parent?.attrs["columns"] ?? "one") != "one":
            return
        case "ui-labeled":
            view = Stack()
        case "ui-hstack", "ui-vstack", "ui-form", "ui-row", "ui-outline-row", "ui-tile", "ui-sheet":
            let stack = Stack()  // Frames.swift
            let horizontal = name == "ui-hstack" || name == "ui-row" || name == "ui-outline-row"
            stack.orientation = horizontal ? .horizontal : .vertical
            stack.alignment = horizontal ? .centerY : .leading
            stack.spacing = 8
            view = stack
        case "ui-status-bar":
            view = StatusBarView()
            markChildren(n)
        case "ui-wrap":
            view = Flow(.wrap(.leading))
        case "ui-grid":
            view = Flow(.autoFill(220))
        case "ui-box":
            view = Surface()
        case "ui-group-box":
            view = GroupBox()
        case "ui-form-grid":
            view = GridBox(frame: .zero)
            markChildren(n)
        case "ui-split":
            let split = SplitBox()
            split.handlesCollapse = { [weak self, weak n, weak split] in
                guard let self, let n, let split, !self.turnQueue.applying, self.canTurn() else { return false }
                return self.byView[ObjectIdentifier(split)] === n && n.listeners["collapse"] != nil
            }
            split.onCollapse = { [weak self, weak n] state in
                guard let self, let n else { return }
                self.dispatch("collapse", at: n, text: state.rawValue)
            }
            markChildren(n)
            view = split
        case "ui-scroll":
            let box = ScrollBox()
            box.focusOwner = window(of: n)
            box.setContentHuggingPriority(.init(1), for: .vertical)
            view = box
        case "ui-list", "ui-outline", "ui-tiles":
            switch name {
            case "ui-list": view = makeListView()
            case "ui-outline": view = OutlineBox(host: self)
            default: view = TilesBox(host: self)
            }
            if !n.children.isEmpty, let box = view as? RowContainer {
                // Templates already have their cloned rows when the native view is created.
                box.rowModel.cleared()
            }
            if name != "ui-list" { markChildren(n) }
        case "ui-text", "ui-status-text":
            view = Label(labelWithString: "")
        case "ui-editable-text":
            let field = EditableLabel(labelWithString: "")
            field.connect(host: self, node: n)
            view = field
        case "ui-button":
            view = InputButton(title: "", target: self, action: #selector(pressed(_:)))
        case "ui-link":
            let link = LinkButton(frame: .zero)
            link.target = self
            link.action = #selector(pressed(_:))
            link.isBordered = false
            link.contentTintColor = .linkColor
            // Expose the button itself. Its default NSButtonCell would
            // otherwise take precedence and report the button role.
            link.setAccessibilityElement(true)
            link.setAccessibilityRole(.link)
            view = link
        case "ui-text-field":
            let field = NSTextField(string: "")
            field.delegate = self
            view = field
        case "ui-secure-field":
            let field = NSSecureTextField(frame: .zero)
            field.delegate = self
            view = field
        case "ui-search-field":
            let field = NSSearchField(frame: .zero)
            field.delegate = self
            // Edits arrive through the delegate. Keep the action available
            // for the cancel button without an extra search action per edit.
            field.sendsWholeSearchString = true
            field.target = self
            field.action = #selector(searchAction(_:))
            view = field
        case "ui-combo-box":
            let field = NSComboBox(frame: .zero)
            field.delegate = self
            field.usesDataSource = false
            field.completes = true
            view = field
        case "ui-token-field":
            let field = TokenField(frame: .zero)
            field.delegate = self
            view = field
        case "ui-text-area":
            let scroll = NSTextView.scrollableTextView()
            scroll.borderType = .bezelBorder
            if let text = scroll.documentView as? NSTextView {
                text.isRichText = false
                text.allowsUndo = true
                text.font = .systemFont(ofSize: NSFont.systemFontSize)
                text.textContainerInset = NSSize(width: 4, height: 6)
                text.delegate = self
                byView[ObjectIdentifier(text)] = n
            }
            view = scroll
        case "ui-switch":
            let toggle = InputSwitch()
            toggle.target = self
            toggle.action = #selector(switched(_:))
            view = toggle
        case "ui-radio-group":
            view = RadioGroup(frame: .zero)
        case "ui-checkbox":
            view = InputButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
        case "ui-disclosure":
            let triangle = InputButton(title: "", target: self, action: #selector(toggled(_:)))
            triangle.setButtonType(.pushOnPushOff)
            triangle.bezelStyle = .disclosure
            // AppKit draws this bezel but does not expose it to accessibility.
            triangle.setAccessibilityElement(true)
            triangle.setAccessibilityRole(.disclosureTriangle)
            view = triangle
        case "ui-slider":
            let slider = InputSlider(value: 0, minValue: 0, maxValue: 100, target: self, action: #selector(slid(_:)))
            slider.isContinuous = true
            view = slider
        case "ui-stepper":
            let stepper = InputStepper()
            stepper.autorepeat = true
            stepper.focusRingType = .exterior
            stepper.setAccessibilityElement(true)
            stepper.setAccessibilityRole(.incrementor)
            stepper.target = self
            stepper.action = #selector(stepped(_:))
            view = stepper
        case "ui-level":
            let level = InputLevelIndicator()
            level.levelIndicatorStyle = .continuousCapacity
            level.isEditable = false
            level.focusRingType = .exterior
            level.setAccessibilityElement(true)
            level.setAccessibilityRole(.levelIndicator)
            level.target = self
            level.action = #selector(levelChanged(_:))
            view = level
        case "ui-date-picker", "ui-time-picker":
            let picker = CivilPicker.make(showsDate: name == "ui-date-picker")
            picker.target = self
            picker.action = #selector(pickerChanged(_:))
            view = picker
        case "ui-color-well":
            let well = InputColorWell(frame: .zero)
            well.driven = specSteps != nil
            well.supportsAlpha = false
            well.isContinuous = true
            well.target = self
            well.action = #selector(colorChanged(_:))
            view = well
        case "ui-dropdown":
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.target = self
            popup.action = #selector(chose(_:))
            view = popup
        case "ui-segmented":
            let control = InputSegments()
            control.trackingMode = .selectOne
            control.target = self
            control.action = #selector(segmentChanged(_:))
            view = control
        case "ui-image":
            let image = NSImageView()
            image.symbolConfiguration = NSImage.SymbolConfiguration(textStyle: .body, scale: .medium)
            image.describeSymbol("")
            view = image
        case "ui-asset-image":
            view = Picture()  // Assets.swift
        case "ui-progress", "ui-spinner":
            view = ProgressIndicator(style: name == "ui-spinner" ? .spinning : .bar)
        case let name where Menus.elementNames.contains(name) || ToolbarDelegate.elementNames.contains(name):
            return
        case "ui-alert", "ui-alert-button", "ui-dock-tile":
            return
        case "ui-shortcut", "ui-announce":
            // These declarations take no room in a stack.
            view = NSView()
            view.isHidden = true
        case "ui-divider":
            let box = NSBox()
            box.boxType = .separator
            view = box
        case "ui-spacer":
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            spacer.setContentHuggingPriority(.init(1), for: .vertical)
            view = spacer
        case "ui-file-button", "ui-drop-zone":
            view = makeFileView(name)  // Files.swift
        case "ui-surface":
            let surface = DrawingSurface()  // Drawing.swift
            surface.host = self
            // The shader status, as the surface's `shader` event, after the
            // turn or frame that changed it.
            surface.onShaderStatus = { [weak self, weak n] status in
                self?.post { [weak self, weak n] in
                    guard let self, self.canTurn(), let n, let view = n.view,
                          self.byView[ObjectIdentifier(view)] === n else { return }
                    self.dispatch("shader", at: n, text: status)
                }
            }
            view = surface
            watchSurfaceSources()
        case "ui-overlay":
            view = Overlay()  // Drawing.swift
        default:
            fatal("<\(name)> is not a native element this host knows")
        }
        // What the view hugs and resists with before any `width`, `height`
        // or `squeeze` attribute, so `auto` and `standard` can return to it.
        n.natural = Natural(
            hugWidth: view.contentHuggingPriority(for: .horizontal),
            hugHeight: view.contentHuggingPriority(for: .vertical),
            resist: view.contentCompressionResistancePriority(for: .horizontal))
        n.view = view
        window(of: n).work.viewCreate += 1
        byView[ObjectIdentifier(view)] = n
        switch name {
        case "ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-text-area":
            mountTextControl(n)
        default: break
        }
    }

    func setAttr(_ n: Node, _ name: String, _ value: String?, record: Bool = true) {
        if record { recordNodeWrite(n) }
        if let value { n.attrs[name] = value } else { n.attrs.removeValue(forKey: name) }
        if let element = n.name, Menus.elementNames.contains(element) {
            menuMirror.attribute(n, name)
            return
        }
        if let element = n.name, ToolbarDelegate.elementNames.contains(element) {
            if record { window(of: n).toolbar.mark(n) }
            return
        }
        if (n.name == "ui-row" && ListBox.rowStateAttributes.contains(name)) || (n.name == "ui-tile" && name == "selected") {
            if name == "selected" { _ = RowModel.wantsSelection(value) }
            else { _ = ListBox.isSectionWord(value) }
            markListSelection(above: n)
            return
        }
        if n.name == "ui-outline-row", OutlineBox.rowStateAttributes.contains(name) {
            markListSelection(above: n)
            return
        }
        let paintValue = name == "value" && ["ui-color-well", "ui-stepper", "ui-level"].contains(n.name ?? "")
        let announcementOnly = n.name == "ui-announce" || (n.name == "ui-status-text" && name == "announcement")
        let statusText = n.name == "ui-status-text" && name == "text"
        if n.name != "ui-dock-tile", !announcementOnly,
           statusText || (!Host.paintOnly(name) && !paintValue) {
            window(of: n).relayout = true
            remeasureFlows(above: n)
        }
        applyAttr(n, name, value)
    }

    /// Mark a list when a held row or a viewless wrapper's row state changes.
    func markListSelection(above row: Node) {
        var cursor = row.parent
        while let parent = cursor {
            if parent.view is RowContainer {
                markChildren(parent)
                return
            }
            switch parent.name {
            case "ui-hover", "ui-tooltip", "ui-popover", "ui-popover-anchor":
                cursor = parent.parent
            default: return
            }
        }
    }

    /// Attributes that change how a view draws but never its size or place:
    /// a batch that only sets these needs a display, not a layout pass.
    static func paintOnly(_ name: String) -> Bool {
        switch name {
        case "fill", "border", "radius", "color", "text", "selection", "progress", "sort": return true
        // A drawing surface's scene and look redraw it alone (Drawing.swift).
        case "scene", "background", "pacing", "trail", "reset", "space", "label", "details", "regions": return true
        default: return false
        }
    }

    /// Roc sends an empty attribute for a blank control label.
    static func controlLabel(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    func applyAnnouncementAttr(_ node: Node, _ name: String, _ value: String?) {
        guard let id = node.announcementID else { return }
        switch (node.name, name) {
        case (_, "text"):
            let text = value ?? ""
            announcer.setText(id, text)
            if let label = node.view as? Label, label.stringValue != text { label.stringValue = text }
        case ("ui-announce", "seq"):
            guard let seq = UInt64(value ?? "0") else { fatal("ui-announce: invalid seq") }
            announcer.setSeq(id, seq)
        case ("ui-status-text", "announcement"), ("ui-announce", "politeness"):
            let word = value ?? "polite"
            guard let level = Announcer.Level(rawValue: word), level != .quiet || node.name == "ui-status-text" else {
                fatal("\(node.name ?? "announcement"): unknown \(name) \(word)")
            }
            announcer.setPoliteness(id, level)
        default: break
        }
    }

    /// Apply one attribute to the live control. A control's own state
    /// (`value`, `checked`) is only written when it differs, so an edit in
    /// progress is not disturbed by the engine echoing it back. Look
    /// attributes use the closed grammar in docs/architecture-views.adoc; a word
    /// outside it is a fatal error.
    func applyAttr(_ n: Node, _ name: String, _ value: String?) {
        if n.announcementID != nil { applyAnnouncementAttr(n, name, value) }
        if n.name == "ui-announce" { return }
        if n.name == "ui-dock-tile" {
            if dockTile.node === n { dockTile.setAttribute(name, value) }
            return
        }
        if n.name == "ui-popover", name == "presentation" {
            switch value ?? "dismissed" {
            case "dismissed": break
            case "presented": markChildren(n)
            case let word: fatal("ui-popover: unknown presentation \(word)")
            }
            return
        }
        if n.name == "ui-tooltip", name == "text" {
            refreshTooltip(n)
            return
        }
        if n.view != nil { window(of: n).work.attrApply += 1 }
        // Drawing surfaces and overlays (Drawing.swift).
        if applyDrawingAttr(n, name, value) { return }
        switch (n.view, name) {
        // Frame: any element
        case (let view?, "width"):
            setLength(view, n, .horizontal, value)
        case (let view?, "height"):
            setLength(view, n, .vertical, value)
        case (let view?, "squeeze"):
            let natural = n.natural?.resist ?? .init(750)
            let priority: NSLayoutConstraint.Priority
            switch value ?? "standard" {
            case "standard": priority = natural
            case "yield": priority = .init(250)
            case "resist": priority = .init(999)
            case let other: fatal("squeeze \(other) is not standard, yield or resist")
            }
            view.setContentCompressionResistancePriority(priority, for: .horizontal)
            if view is Stack { markChildren(n) }
        // Layout
        case (let stack as Stack, "placement") where n.name == "ui-labeled":
            configureLabelPlacement(stack, value)
            markChildren(n)
        case (let stack as NSStackView, "spacing"), (let stack as NSStackView, "padding"),
             (let stack as NSStackView, "align"), (let stack as NSStackView, "distribution"):
            configure(stack, n)
        case (let flow as Flow, "spacing-x"), (let flow as Flow, "spacing-y"),
             (let flow as Flow, "padding"),
             (let flow as Flow, "align") where n.name == "ui-wrap",
             (let flow as Flow, "columns") where n.name == "ui-grid":
            configure(flow, n)
        case (let box as ScrollBox, "spacing"), (let box as ScrollBox, "padding"):
            configure(box.stack, n)
        case (let box as ScrollBox, "axis"):
            let word = value ?? "vertical"
            guard let axis = ScrollAxis(rawValue: word) else { fatal("scroll axis \(word) is not vertical, horizontal or both") }
            if axis != box.axis {
                // A cross-axis fill is a constraint on the old orientation.
                for view in box.stack.arrangedSubviews { setFill(view, in: box.stack, false) }
                box.setAxis(axis)
                configure(box.stack, n)
                window(of: n).loopDirty = true
                setScrollOpeningWidth(box, n)
            }
        case (let box as ScrollBox, "opening-width"):
            setScrollOpeningWidth(box, n)
        case (is OutlineBox, "columns"), (is OutlineBox, "style"),
             (is ListBox, "columns"), (is ListBox, "column-order"), (is ListBox, "remember"),
             (is ListBox, "style"), (is ListBox, "stripes"), (is ListBox, "section-headers"):
            markChildren(n)
        case (let box as ListBox, "selection"):
            box.configureSelection(value ?? "one")
            markChildren(n)
        case (let box as RowContainer, "window-start") where box is ListBox || box is TilesBox:
            // A windowed list (`Ui.table_list`) and where its window starts.
            let text = value ?? ""
            guard let at = UInt32(text) else { fatal("list window-start \(text) is not a row number") }
            box.rowModel.windowStart(Int(at), owner: n)
            markChildren(n)
        case (let box as RowContainer, "view-rows") where box is ListBox || box is TilesBox:
            // How many rows the windowed list's view keeps.
            let text = value ?? ""
            guard let count = UInt32(text) else { fatal("list view-rows \(text) is not a row count") }
            box.rowModel.viewRows(Int(count))
            markChildren(n)
        case (let box as Box, "opening-height"):
            setSize(box, "opening-height", value.map { Host.points($0, name) }, priority: .init(box.settled ? 49 : 300))
        case (is GridBox, "columns"), (is GridBox, "baseline"),
             (is GridBox, "row-spacing"), (is GridBox, "column-spacing"):
            markChildren(n)
        case (let split as SplitBox, "axis"), (let split as SplitBox, "divider"),
             (let split as SplitBox, "opening-primary"), (let split as SplitBox, "min-primary"),
             (let split as SplitBox, "min-secondary"), (let split as SplitBox, "remember"),
             (let split as SplitBox, "collapsed"):
            if name == "collapsed", let state = SplitCollapse(rawValue: value ?? "expanded"), split.wants != state {
                let owner = window(of: n)
                // Preserve the old responder order before hiding the pane.
                switch state {
                case .first: owner.focusWillChange(in: split.arrangedSubviews[0])
                case .second: owner.focusWillChange(in: split.arrangedSubviews[1])
                case .expanded: owner.loopDirty = true
                }
            }
            split.setAttribute(name, value, inSpec: specSteps != nil)
        // Surfaces
        case (let surface as Surface, "fill"):
            surface.fill = Host.color(value ?? "clear")
        case (let surface as Surface, "border"):
            surface.border = Host.stroke(value ?? "none")
        case (let surface as Surface, "radius"):
            surface.radius = Host.points(value ?? "0", name)
        case (let surface as Surface, "padding"):
            let e = Host.insets(value ?? "0 0 0 0")
            surface.insets = [e.top, e.left, e.bottom, e.right]
        case (let box as GroupBox, "title"):
            box.setHeading(value ?? "")
        case (let box as GroupBox, "padding"):
            let e = Host.insets(value ?? "0 0 0 0")
            box.insets = [e.top, e.left, e.bottom, e.right]
        case (let button as NSButton, "label") where n.name == "ui-disclosure":
            button.setAccessibilityLabel(value)
        // Text
        case (let field as EditableLabel, "value"):
            field.write(value ?? "")
        case (let field as EditableLabel, "editing"):
            field.setEditingMode(value ?? "editable")
        case (let label as NSTextField, "font") where n.name == "ui-text" || n.name == "ui-status-text":
            label.font = Host.font(n.attrs)
        case (let label as NSTextField, "text-style"), (let label as NSTextField, "font-size"),
             (let label as NSTextField, "weight"), (let label as NSTextField, "design"):
            label.font = Host.font(n.attrs)
        case (let label as NSTextField, "color"):
            label.textColor = Host.color(value ?? "label")
        case (let label as NSTextField, "overflow"):
            setOverflow(label, value ?? "truncate-tail")
        case (let label as NSTextField, "text-align"):
            label.alignment = Host.textAlignment(value ?? "natural")
        // Symbols
        case (let image as NSImageView, "color"):
            image.contentTintColor = Host.color(value ?? "label")
        case (let image as NSImageView, "symbol"):
            image.image = value.flatMap { symbolImage($0) }
            image.describeSymbol(n.attrs["label"] ?? "")
        case (let image as NSImageView, "label"):
            image.describeSymbol(value ?? "")
        case (let image as NSImageView, "text-style"), (let image as NSImageView, "scale"):
            image.symbolConfiguration = NSImage.SymbolConfiguration(
                textStyle: Host.textStyle(n.attrs["text-style"] ?? "body"),
                scale: Host.symbolScale(n.attrs["scale"] ?? "medium"))
        // Asset images (Assets.swift)
        case (let picture as Picture, "asset"):
            picture.show(value ?? "")
        case (let picture as Picture, "scaling"):
            picture.scaling = Host.imageScaling(value ?? "fit")
        case (let picture as Picture, "label"):
            picture.label(value ?? "")
        // Name the AppKit element exposed to accessibility.
        case (let list as ListBox, "label"):
            list.setTableLabel(Host.controlLabel(value))
        case (let outline as OutlineBox, "label"):
            let label = value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            outline.table.setAccessibilityLabel(label)
        case (let box as TilesBox, "label"):
            box.setLabel(value)
        case (let list as ListBox, "sort"):
            list.applySort(n)
        case (let scroll as NSScrollView, "label") where n.name == "ui-text-area":
            (scroll.documentView as? NSTextView)?.setAccessibilityLabel(Host.controlLabel(value))
        case (let bar as NSProgressIndicator, "label"):
            bar.setAccessibilityLabel(Host.controlLabel(value))
        case (let control as NSControl, "label")
            where n.name == "ui-text-field" || Host.namedFieldKinds.contains(n.name ?? "")
                || control is NSSlider || control is NSPopUpButton
                || control is NSSegmentedControl || control is NSColorWell
                || control is InputStepper || control is InputLevelIndicator || control is CivilPicker:
            let label = Host.controlLabel(value)
            control.setAccessibilityLabel(label)
            // AppKit can expose a control's cell in its accessibility tree.
            control.cell?.setAccessibilityLabel(label)
        case (let group as RadioGroup, "label"):
            group.setAccessibilityLabel(Host.controlLabel(value))
        case (let toggle as NSSwitch, "label"):
            toggle.setAccessibilityLabel(Host.controlLabel(value))
        // Choices
        case (let group as RadioGroup, "choices"):
            window(of: n).focusWillChange(in: group)
            group.setChoices(Host.choices(value), target: self, action: #selector(radioChanged(_:)))
            applyAttr(n, "size", n.attrs["size"])
            applyAttr(n, "enabled", n.attrs["enabled"])
            group.select(n.attrs["value"])
        case (let group as RadioGroup, "direction"):
            switch value ?? "vertical" {
            case "vertical":
                group.orientation = .vertical
                group.alignment = .leading
            case "horizontal":
                group.orientation = .horizontal
                group.alignment = .firstBaseline
            case let other: fatal("radio group direction \(other) is not vertical or horizontal")
            }
        case (let group as RadioGroup, "size"):
            let size = Host.controlSize(value ?? "regular")
            for button in group.buttons {
                button.controlSize = size
                button.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
            }
        case (let group as RadioGroup, "enabled"):
            let enabled = controlEnabled(value)
            if enabled { window(of: n).loopDirty = true }
            else { window(of: n).focusWillChange(in: group) }
            group.setAccessibilityEnabled(enabled)
            for button in group.buttons { button.isEnabled = enabled }
        case (let group as RadioGroup, "value"):
            group.select(value)
            window(of: n).loopDirty = true
        case (let popup as NSPopUpButton, "choices"):
            popup.menu?.removeAllItems()
            for label in Host.choices(value) {
                popup.menu?.addItem(NSMenuItem(title: label, action: nil, keyEquivalent: ""))
            }
            selectPopup(popup, n.attrs["value"])
        case (let popup as NSPopUpButton, "value"):
            selectPopup(popup, value)
        case (let control as NSSegmentedControl, "choices"):
            let labels = Host.choices(value)
            control.segmentCount = labels.count
            for (i, label) in labels.enumerated() { control.setLabel(label, forSegment: i) }
            selectSegment(control, n.attrs["value"])
        case (let control as NSSegmentedControl, "value"):
            selectSegment(control, value)
        // Progress
        case (let indicator as ProgressIndicator, "progress"):
            let word = value ?? "idle"
            guard let state = TaskProgress(indicatorWord: word) else {
                fatal("\(n.name ?? "progress"): invalid progress \(Host.quote(word))")
            }
            indicator.apply(state)
        case (let bar as NSProgressIndicator, "size"):
            bar.controlSize = Host.controlSize(value ?? "regular")
        // Text area
        case (_ as NSScrollView, "value") where n.name == "ui-text-area":
            updateText(n)
        case (let scroll as NSScrollView, "design") where n.name == "ui-text-area":
            let size = NSFont.systemFontSize
            (scroll.documentView as? NSTextView)?.font = (value ?? "proportional") == "proportional"
                ? .systemFont(ofSize: size) : .monospacedSystemFont(ofSize: size, weight: .regular)
        // Controls
        case (let field as TokenField, "tokens"):
            field.applyTokens(value, driven: specSteps != nil)
        case (_ as NSTextField, "value"), (_ as NSTextField, "selection"):
            updateText(n)
        case (let field as NSTextField, "placeholder"):
            field.placeholderString = value
        case (let combo as NSComboBox, "suggestions") where n.name == "ui-combo-box":
            combo.removeAllItems()
            let items = Host.suggestions(value)
            if !items.isEmpty { combo.addItems(withObjectValues: items) }
        case (let field as NSTextField, "bezel"):
            field.isBezeled = true
            switch value ?? "square" {
            case "square": field.bezelStyle = .squareBezel
            case "rounded": field.bezelStyle = .roundedBezel
            case let other: fatal("text field bezel \(other) is not square or rounded")
            }
        case (let toggle as NSSwitch, "checked"):
            toggle.state = checkValue(value)
        case (let button as NSButton, "checked"):
            setChecked(button, value, mixed: n.name == "ui-checkbox")
            if n.name == "ui-disclosure" {
                let checked = button.state == .on
                button.setAccessibilityExpanded(checked)
                button.setAccessibilityValue(NSNumber(value: checked))
            }
        case (let button as NSButton, "title"):
            if button.bezelStyle != .helpButton { button.title = value ?? "" }
        case (let button as NSButton, "bezel"):
            let wasHelp = button.bezelStyle == .helpButton
            setBezel(button, value ?? "push")
            if button.bezelStyle == .helpButton {
                setHelpTitle(button, n)
            } else if wasHelp {
                button.setAccessibilityLabel(nil)
                button.title = n.textContent
            }
        case (let button as NSButton, "role"):
            setRole(button, n, value ?? "normal")
        case (let button as NSButton, "submit"):
            setRole(button, n, n.attrs["role"] ?? "normal")
        case (let button as NSButton, "icon"):
            let icon = value ?? "none"
            if icon == "none" {
                button.image = nil
            } else if icon.hasPrefix("symbol:") {
                let symbol = String(icon.dropFirst("symbol:".count))
                button.image = symbolImage(symbol)
            } else {
                fatal("icon \(icon) is not none or symbol:NAME")
            }
            setTitleDisplay(button, n.attrs["title-display"] ?? "visible")
        case (let button as NSButton, "title-display"):
            setTitleDisplay(button, value ?? "visible")
        case (let control as NSControl, "size"):
            let size = Host.controlSize(value ?? "regular")
            control.controlSize = size
            if !(control is NSSlider || control is InputStepper || control is InputLevelIndicator || control is NSSwitch) {
                control.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
            }
        case (let control as NSControl, "enabled"):
            let enabled = controlEnabled(value)
            if control.isEnabled != enabled {
                if enabled { window(of: n).loopDirty = true }
                else { window(of: n).focusWillChange(in: control) }
                control.isEnabled = enabled
            }
        case (let picker as CivilPicker, "style"):
            picker.setStyle(value)
            picker.applyValue(n.attrs)
        case (let picker as CivilPicker, "precision") where !picker.showsDate:
            picker.setPrecision(value)
            picker.applyValue(n.attrs)
        case (let picker as CivilPicker, "min") where picker.showsDate,
             (let picker as CivilPicker, "max") where picker.showsDate:
            picker.applyValue(n.attrs)
        case (let picker as CivilPicker, "value"):
            picker.applyValue(n.attrs)
        case (let well as NSColorWell, "value"):
            if Host.colorWellText(well.color) != value {
                well.color = colorWellValue(n)
            }
        case (let well as NSColorWell, "style"):
            switch value ?? "standard" {
            case "standard": well.colorWellStyle = .default
            case "minimal": well.colorWellStyle = .minimal
            case "expanded": well.colorWellStyle = .expanded
            case let other: fatal("colour well style \(other) is not standard, minimal or expanded")
            }
        case (let stepper as InputStepper, _) where ["min", "max", "value", "step", "ends"].contains(name):
            applyStepper(stepper, n)
        case (let level as InputLevelIndicator, _) where ["min", "max", "value", "warning", "critical", "editable", "style"].contains(name):
            applyLevel(level, n, attribute: name)
        // A slider clamps its value to its range, and attributes arrive in
        // any order: a new range applies the engine's value again, as a new
        // pop-up's choices select its value again.
        case (let slider as NSSlider, "min"), (let slider as NSSlider, "max"):
            let bounds = Host.sliderBounds(n)
            let min = Double(bounds.lowerBound)
            let max = Double(bounds.upperBound)
            // Keep the native range valid even between the two writes.
            if min > slider.maxValue { slider.maxValue = max }
            slider.minValue = min
            if slider.maxValue != max { slider.maxValue = max }
            applyAttr(n, "value", n.attrs["value"])
        case (let slider as NSSlider, "value"):
            let v = Double(Host.sliderValue(n, in: Host.sliderBounds(n)))
            if slider.doubleValue != v { slider.doubleValue = v }
        default:
            break
        }
        // Setting a titled button's title, bezel or size can move its image.
        // Apply its title display last. Pop-up buttons have a separate label.
        if let button = n.view as? NSButton, n.name != "ui-dropdown",
           ["title", "bezel", "size", "icon", "title-display"].contains(name) {
            setTitleDisplay(button, n.attrs["title-display"] ?? "visible")
        }
    }

    /// A stack's `spacing`, `padding`, `align` and `distribution` attributes.
    func configure(_ stack: NSStackView, _ n: Node) {
        stack.spacing = Host.points(n.attrs["spacing"] ?? "8", "spacing")
        stack.edgeInsets = Host.insets(n.attrs["padding"] ?? "0 0 0 0")
        let align = n.attrs["align"]
        if stack.orientation == .vertical {
            switch align ?? "leading" {
            case "leading", "fill": stack.alignment = .leading
            case "center": stack.alignment = .centerX
            case "trailing": stack.alignment = .trailing
            case let other: fatal("vertical stack align \(other) is not leading, center, trailing or fill")
            }
        } else {
            switch align ?? "center" {
            case "top", "fill": stack.alignment = .top
            case "center": stack.alignment = .centerY
            case "bottom": stack.alignment = .bottom
            case "first-baseline": stack.alignment = .firstBaseline
            case let other: fatal("horizontal stack align \(other) is not top, center, bottom, first-baseline or fill")
            }
        }
        // `gravity` may become `.fill` in `layoutPass` (a stack holding a scroll area).
        switch n.attrs["distribution"] ?? "gravity" {
        case "gravity": break
        case "fill": stack.distribution = .fill
        case "fill-equally": stack.distribution = .fillEqually
        case "fill-proportionally": stack.distribution = .fillProportionally
        case "equal-spacing": stack.distribution = .equalSpacing
        case "equal-centering": stack.distribution = .equalCentering
        case let other: fatal("distribution \(other) is not in the grammar")
        }
        markChildren(n)
    }

    static func choices(_ value: String?) -> [String] {
        guard let value else { return [] }
        return value.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func suggestions(_ value: String?) -> [String] {
        choices(value).filter { !$0.isEmpty }
    }

    static func choiceSelection(_ value: String?, count: Int) -> Int {
        guard let value, value != "none" else { return -1 }
        guard let index = Int(value), index >= 0 else {
            fatal("choice value \(value) is not a non-negative index or none")
        }
        return index < count ? index : -1
    }

    func selectPopup(_ popup: NSPopUpButton, _ value: String?) {
        let index = Host.choiceSelection(value, count: popup.numberOfItems)
        if popup.indexOfSelectedItem != index { popup.selectItem(at: index) }
    }

    func selectSegment(_ control: NSSegmentedControl, _ value: String?) {
        let index = Host.choiceSelection(value, count: control.segmentCount)
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    // MARK: Look grammar (docs/architecture-views.adoc)

    /// A whole number of points.
    static func points(_ text: String, _ what: String) -> CGFloat {
        guard let n = UInt32(text) else { fatal("\(what) \(text) is not a whole number of points") }
        return CGFloat(Double(n))
    }

    /// `TOP LEADING BOTTOM TRAILING`.
    static func insets(_ text: String) -> NSEdgeInsets {
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count == 4 else { fatal("padding \(text) is not four numbers") }
        return NSEdgeInsets(
            top: points(parts[0], "padding"), left: points(parts[1], "padding"),
            bottom: points(parts[2], "padding"), right: points(parts[3], "padding"))
    }

    static func textStyle(_ word: String) -> NSFont.TextStyle {
        switch word {
        case "large-title": return .largeTitle
        case "title1": return .title1
        case "title2": return .title2
        case "title3": return .title3
        case "headline": return .headline
        case "subheadline": return .subheadline
        case "body": return .body
        case "callout": return .callout
        case "footnote": return .footnote
        case "caption1": return .caption1
        case "caption2": return .caption2
        default: fatal("text style \(word) is not one of AppKit's")
        }
    }

    /// The font a text's `text-style`, `font-size`, `weight` and `design`
    /// name. The style's own font when nothing overrides it; otherwise the
    /// system face at the style's (or the fixed) size, in the named weight
    /// (`standard` being the style's: bold for a headline, else regular).
    static func font(_ attrs: [String: String]) -> NSFont {
        let styleWord = attrs["text-style"] ?? "body"
        let base = NSFont.preferredFont(forTextStyle: textStyle(styleWord))
        let sizeWord = attrs["font-size"] ?? "standard"
        let size = sizeWord == "standard" ? base.pointSize : points(sizeWord, "font-size")
        if let packaged = attrs["font"] { return PackagedFonts.font(packaged, size: size) }
        let weightWord = attrs["weight"] ?? "standard"
        let design = attrs["design"] ?? "proportional"
        if weightWord == "standard" && design == "proportional" && sizeWord == "standard" { return base }
        let weight: NSFont.Weight
        switch weightWord {
        case "standard": weight = styleWord == "headline" ? .bold : .regular
        case "light": weight = .light
        case "regular": weight = .regular
        case "medium": weight = .medium
        case "semibold": weight = .semibold
        case "bold": weight = .bold
        case "heavy": weight = .heavy
        default: fatal("weight \(weightWord) is not in the grammar")
        }
        switch design {
        case "proportional": return .systemFont(ofSize: size, weight: weight)
        case "monospaced-digits": return .monospacedDigitSystemFont(ofSize: size, weight: weight)
        case "monospaced": return .monospacedSystemFont(ofSize: size, weight: weight)
        default: fatal("design \(design) is not proportional, monospaced-digits or monospaced")
        }
    }

    static func textAlignment(_ word: String) -> NSTextAlignment {
        switch word {
        case "natural": return .natural
        case "leading": return NSApp.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        case "center": return .center
        case "trailing": return NSApp.userInterfaceLayoutDirection == .rightToLeft ? .left : .right
        case "justified": return .justified
        default: fatal("text align \(word) is not in the grammar")
        }
    }

    func setOverflow(_ label: NSTextField, _ word: String) {
        var lines = 1
        switch word {
        case "clip": label.lineBreakMode = .byClipping
        case "truncate-head": label.lineBreakMode = .byTruncatingHead
        case "truncate-middle": label.lineBreakMode = .byTruncatingMiddle
        case "truncate-tail": label.lineBreakMode = .byTruncatingTail
        case "wrap": label.lineBreakMode = .byWordWrapping; lines = 0
        default:
            guard word.hasPrefix("wrap:"), let n = Int(word.dropFirst("wrap:".count)), n > 0 else { fatal("overflow \(word) is not in the grammar") }
            label.lineBreakMode = .byWordWrapping
            lines = n
        }
        label.maximumNumberOfLines = lines
        label.cell?.wraps = lines != 1
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
    }

    static func symbolScale(_ word: String) -> NSImage.SymbolScale {
        switch word {
        case "small": return .small
        case "medium": return .medium
        case "large": return .large
        default: fatal("symbol scale \(word) is not small, medium or large")
        }
    }

    private func controlEnabled(_ value: String?) -> Bool {
        switch value ?? "true" {
        case "true": return true
        case "false": return false
        case let other: fatal("enabled \(other) is not true or false")
        }
    }

    static func controlSize(_ word: String) -> NSControl.ControlSize {
        switch word {
        case "mini": return .mini
        case "small": return .small
        case "regular": return .regular
        case "large": return .large
        default: fatal("control size \(word) is not mini, small, regular or large")
        }
    }

    /// A semantic colour, `clear`, or `adaptive:RRGGBB:RRGGBB` (light, dark).
    static func color(_ word: String) -> NSColor {
        switch word {
        case "label": return .labelColor
        case "secondary-label": return .secondaryLabelColor
        case "tertiary-label": return .tertiaryLabelColor
        case "quaternary-label": return .quaternaryLabelColor
        case "accent": return .controlAccentColor
        case "link": return .linkColor
        case "placeholder-text": return .placeholderTextColor
        case "separator": return .separatorColor
        case "window-background": return .windowBackgroundColor
        case "control-background": return .controlBackgroundColor
        case "under-page-background": return .underPageBackgroundColor
        case "text-background": return .textBackgroundColor
        case "selected-content-background": return .selectedContentBackgroundColor
        case "red": return .systemRed
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "green": return .systemGreen
        case "mint": return .systemMint
        case "teal": return .systemTeal
        case "cyan": return .systemCyan
        case "blue": return .systemBlue
        case "indigo": return .systemIndigo
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "brown": return .systemBrown
        case "gray": return .systemGray
        case "clear": return .clear
        default:
            let parts = word.split(separator: ":").map(String.init)
            guard parts.count == 3, parts[0] == "adaptive", let light = rgb(parts[1]), let dark = rgb(parts[2]) else {
                fatal("colour \(word) is not a semantic colour or adaptive:RRGGBB:RRGGBB")
            }
            return NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            }
        }
    }

    /// Six hexadecimal digits as an sRGB colour.
    static func rgb(_ hex: String) -> NSColor? {
        guard hex.utf8.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let value = UInt32(hex, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xff) / 255, green = Double((value >> 8) & 0xff) / 255, blue = Double(value & 0xff) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// `none`, `line:WIDTH:COLOUR` or `dashed:WIDTH:COLOUR`.
    static func stroke(_ word: String) -> Stroke {
        if word == "none" { return .none }
        let parts = word.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { fatal("border \(word) is not none, line:W:COLOUR or dashed:W:COLOUR") }
        let width = points(parts[1], "border width")
        switch parts[0] {
        case "line": return .solid(color(parts[2]), width)
        case "dashed": return .dashed(color(parts[2]), width)
        default: fatal("border \(word) is not none, line:W:COLOUR or dashed:W:COLOUR")
        }
    }

    func setBezel(_ button: NSButton, _ word: String) {
        button.isBordered = word != "borderless"
        switch word {
        case "push", "borderless": button.bezelStyle = .push
        case "flexible-push": button.bezelStyle = .flexiblePush
        case "toolbar": button.bezelStyle = .toolbar
        case "accessory-bar": button.bezelStyle = .accessoryBarAction
        case "badge": button.bezelStyle = .badge
        case "circular": button.bezelStyle = .circular
        case "small-square": button.bezelStyle = .smallSquare
        case "help": button.bezelStyle = .helpButton
        default: fatal("bezel \(word) is not in the grammar")
        }
    }

    /// `default` answers Return (as a form's submit button does), `cancel`
    /// answers Escape, `destructive` is drawn as destructive.
    func setRole(_ button: NSButton, _ n: Node, _ word: String) {
        let submits = n.attrs["submit"] != nil
        switch word {
        case "normal": button.keyEquivalent = submits ? "\r" : ""
        case "default": button.keyEquivalent = "\r"
        case "cancel": button.keyEquivalent = "\u{1b}"
        case "destructive": button.keyEquivalent = submits ? "\r" : ""
        default: fatal("role \(word) is not normal, default, cancel or destructive")
        }
        button.hasDestructiveAction = word == "destructive"
    }

    private func setHelpTitle(_ button: NSButton, _ n: Node) {
        button.title = ""
        button.setAccessibilityLabel(n.textContent)
        button.cell?.setAccessibilityLabel(n.textContent)
    }

    /// A hidden title still names the control to VoiceOver; only its symbol
    /// (or a checkbox's box) is drawn.
    func setTitleDisplay(_ button: NSButton, _ word: String) {
        guard button.bezelStyle != .helpButton, button.bezelStyle != .disclosure else { return }
        let checkbox = byView[ObjectIdentifier(button)]?.name == "ui-checkbox"
        switch word {
        case "visible":
            button.imagePosition = checkbox || button.image != nil ? .imageLeading : .noImage
            button.setAccessibilityLabel(nil)
            button.cell?.setAccessibilityLabel(nil)
        case "hidden":
            // AppKit can expose the cell instead of its button. A system
            // symbol supplies its own name even with a nil description.
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(button.title)
            button.cell?.setAccessibilityLabel(button.title)
        default: fatal("title display \(word) is not visible or hidden")
        }
    }

    // MARK: Constraints the host owns

    /// A side's `Length`: its size constraints, and how it hugs. `fill` hugs
    /// least, so the view takes its stack's spare room along the stack, and
    /// is stretched to the stack across it (`arrange`).
    func setLength(_ view: NSView, _ n: Node, _ axis: NSLayoutConstraint.Orientation, _ value: String?) {
        let word = value ?? "auto"
        let side = axis == .horizontal ? "width" : "height"
        var exact: CGFloat?
        var least: CGFloat?
        var most: CGFloat?
        var fills = false
        let parts = word.split(separator: ":").map(String.init)
        switch parts.first ?? "" {
        case "auto" where parts.count == 1: break
        case "fill" where parts.count == 1: fills = true
        case "fill-at-least" where parts.count == 2: fills = true; least = Host.points(parts[1], side)
        case "fixed" where parts.count == 2: exact = Host.points(parts[1], side)
        case "at-least" where parts.count == 2: least = Host.points(parts[1], side)
        case "at-most" where parts.count == 2: most = Host.points(parts[1], side)
        case "between" where parts.count == 3:
            least = Host.points(parts[1], side)
            most = Host.points(parts[2], side)
        default: fatal("\(side) \(word) is not in the grammar")
        }
        setSize(view, "\(side)-exact", exact)
        setSize(view, "\(side)-least", least)
        setSize(view, "\(side)-most", most)
        let natural = axis == .horizontal ? n.natural?.hugWidth : n.natural?.hugHeight
        view.setContentHuggingPriority(fills ? .init(1) : natural ?? .init(250), for: axis)
        if let parent = n.parent { markChildren(parent) }
        // Whether a stack is framed depends on its own lengths.
        if view is Stack { markChildren(n) }
    }

    func setScrollOpeningWidth(_ box: ScrollBox, _ n: Node) {
        let width = Host.points(n.attrs["opening-width"] ?? "320", "opening-width")
        let opening = width > 0 && box.axis != .vertical
            ? min(width, window(of: n).windowRoom().width) : nil
        setSize(box, "opening-width", opening, priority: .init(box.settled ? 49 : 300))
    }

    /// Set (or, for nil, drop) one of a view's size constraints, by purpose:
    /// `KEY-exact`, `KEY-least` and `KEY-most` bound a side; opening sizes
    /// are preferences for a scroll area's starting dimensions.
    func setSize(_ view: NSView, _ key: String, _ value: CGFloat?, priority: NSLayoutConstraint.Priority = .required) {
        let id = ObjectIdentifier(view)
        constraints[id]?[key]?.isActive = false
        constraints[id]?[key] = nil
        guard let value else { return }
        let anchor = (key.hasPrefix("width") || key == "opening-width") ? view.widthAnchor : view.heightAnchor
        let c: NSLayoutConstraint
        if key.hasSuffix("-least") {
            c = anchor.constraint(greaterThanOrEqualToConstant: value)
        } else if key.hasSuffix("-most") {
            c = anchor.constraint(lessThanOrEqualToConstant: value)
        } else {
            c = anchor.constraint(equalToConstant: value)
        }
        c.priority = priority
        // A view its stack places by frame keeps the constraint for when
        // it is arranged again (Frames.swift).
        c.isActive = !framedViews.contains(id)
        constraints[id, default: [:]][key] = c
    }

    /// Stretch `view` across `stack` (its width in a vertical stack, its
    /// height in a horizontal one), inside the stack's padding, or stop.
    func setFill(_ view: NSView, in stack: NSStackView, _ on: Bool) {
        let id = ObjectIdentifier(view)
        if let c = constraints[id]?["fill"], !on || c.secondItem !== stack {
            c.isActive = false
            constraints[id]?["fill"] = nil
        }
        guard on else { return }
        let vertical = stack.orientation == .vertical
        let inset = vertical ? -(stack.edgeInsets.left + stack.edgeInsets.right) : -(stack.edgeInsets.top + stack.edgeInsets.bottom)
        if let c = constraints[id]?["fill"] {
            c.constant = inset
            c.isActive = true
        } else {
            let c = vertical
                ? view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inset)
                : view.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: inset)
            c.isActive = true
            constraints[id, default: [:]]["fill"] = c
        }
    }

    /// Note that `n`'s children or text changed, once per layout pass
    /// however many of them did (a list's million rows).
    func markChildren(_ n: Node, structure: Bool = false) {
        if structure {
            let owner = window(of: n)
            owner.loopDirty = true
            if trackingWork { owner.syncChanges.changeChildren(of: n) }
        }
        if n.marked { return }
        n.marked = true
        dirty.append(n)
    }

    func markText(_ n: Node) { markChildren(n) }

    func recordNodeWrite(_ node: Node) {
        if trackingWrites { window(of: node).syncChanges.write(node) }
    }

    /// Bring every view touched by the batch up to date: a text-bearing
    /// control shows its subtree's text, a stack arranges its children's
    /// views, a list applies its row changes. Then size the window: to fit
    /// its content exactly, or, once it holds a scroll area or list, never
    /// smaller than its content needs (the scroll areas take the slack).
    /// A batch that changed no structure, text or layout attribute (a
    /// colour change, the common case of a hover or a timer) skips all of
    /// it: measuring the window rebuilds a constraint solver over every
    /// view, which at 10,000 views takes seconds.
    func syncWindows() {
        let tick = observation
        let syncStart = trackingWork || bench != nil ? HostClock.now() : nil
        let started: Int64?
        if trackingWork, let syncStart {
            started = Int64(HostClock.elapsed(from: tick?.session.origin ?? 0, to: syncStart))
        } else {
            started = nil
        }
        defer {
            if let syncStart {
                let duration = HostClock.elapsed(from: syncStart, to: HostClock.now())
                tick?.syncNs += Int64(duration)
                if bench != nil { probes.report { $0.windowsSynced(duration: duration) } }
            }
        }
        var passes: [ObjectIdentifier: (SyncChanges, WindowHost.WorkSpan)] = [:]
        var arrangeNs: [ObjectIdentifier: Int64] = [:]
        if started != nil {
            // Refresh and measure can reenter the host. This pass owns
            // the batches already applied; a nested sync starts afresh.
            for window in windows {
                passes[ObjectIdentifier(window)] = (window.takeSyncChanges(), window.beginSyncWork())
            }
        }
        // A trace alone needs only the change count. A capture or sentry
        // also needs a work span for each window.
        let interval = Signposts.begin(.sync(changed: started == nil
            ? windows.reduce(0) { $0 + $1.takeSyncChanges().changed }
            : passes.values.reduce(0) { $0 + $1.0.changed }))
        defer { interval?.end() }
        let singleArrangeStart = windows.count == 1 && !dirty.isEmpty ? tick?.session.now() : nil
        let measureOwnerRefresh = tick != nil && windows.count > 1
        // Deepest first, so a stack is arranged after the stacks inside it
        // have decided whether they are framed and how big they are; one
        // that changes marks its parent, which a later round arranges.
        while !dirty.isEmpty {
            var seen = Set<ObjectIdentifier>()
            var owners: [(depth: Int, node: Node)] = []
            let pending = dirty
            dirty = []
            for start in pending { start.marked = false }
            func markOwner(_ owner: Node) {
                guard seen.insert(ObjectIdentifier(owner)).inserted else { return }
                var depth = 0
                var up = owner.parent
                while let u = up { depth += 1; up = u.parent }
                owners.append((depth, owner))
            }
            for start in pending {
                // The nearest view owns the layout. Tooltips and wrapped
                // list rows also need a refresh after their children change.
                var cursor: Node? = start
                while let c = cursor, c.view == nil || c.name == nil {
                    if columnList(of: c) != nil { break }
                    if c.name == "ui-outline-row", c.parent?.view is OutlineBox { break }
                    if c.name == "ui-tooltip" || c.name == "ui-popover" || (c.name == "ui-hover" && c.parent?.view is RowContainer) { markOwner(c) }
                    cursor = c.parent
                }
                if let owner = cursor { markOwner(owner) }
            }
            owners.sort { $0.depth > $1.depth }
            for (_, owner) in owners {
                let window = window(of: owner)
                window.relayout = true
                let refreshStart = measureOwnerRefresh ? tick?.session.now() : nil
                refresh(owner)
                remeasureFlows(above: owner)
                if let tick, let refreshStart {
                    arrangeNs[ObjectIdentifier(window), default: 0] += tick.session.now() - refreshStart
                }
            }
        }
        if let started {
            if let tick, let singleArrangeStart {
                arrangeNs[ObjectIdentifier(primaryWindow)] = tick.session.now() - singleArrangeStart
            }
            for window in windows {
                let key = ObjectIdentifier(window)
                if let (changes, work) = passes[key] {
                    window.sync((tick, changes, work, started, arrangeNs[key] ?? 0))
                }
            }
        } else {
            for window in windows { window.sync() }
        }
        if !turnQueue.retired {
            for window in windows { window.syncSheets(using: self) }
            for window in windows { window.syncAlerts(using: self) }
        }
    }

    func refresh(_ owner: Node) {
        window(of: owner).work.refresh += 1
        if let (list, row) = columnList(of: owner) {
            list.refreshCell(row)
            return
        }
        if owner.name == "ui-outline-row", let box = owner.parent?.view as? OutlineBox, box.hasColumns {
            box.refreshCell(owner)
            return
        }
        if owner.name == "ui-tooltip" { refreshTooltip(owner) }
        if owner.name == "ui-popover", owner.parent != nil { window(of: owner).mountPopover(owner) }
        if owner.name == "ui-tooltip" || owner.name == "ui-hover" || owner.name == "ui-popover" {
            if let list = owner.parent?.view as? RowContainer {
                list.refreshCell(owner)
                markListSelection(above: owner)
            }
            return
        }
        switch owner.view {
        case is RadioGroup:
            break // The group's native buttons come from its choices attribute.
        case let stack as NSStackView:
            arrange(stack, owner)
            if owner.name == "ui-labeled" { linkControlTitle(owner) }
        case let bar as StatusBarView:
            guard owner.parent != nil else { return }
            let children = owner.children.compactMap(shownView)
            guard children.count == 1 else {
                fatal("Ui.window status_bar requires exactly one view-bearing child, got \(children.count)")
            }
            let window = window(of: owner)
            window.work.arrange += 1
            bar.hold(children[0])
            window.setStatusBar(owner)
        case let flow as Flow:
            arrange(flow, owner)
        case let box as ScrollBox:
            arrange(box.stack, owner, fillAll: box.axis == .vertical, fillAcross: box.axis != .both)
        case let box as ListBox:
            box.configure(owner)
            box.rowModel.finish(owner)
        case let box as OutlineBox:
            box.configure(owner)
            box.rowModel.finish(owner)
        case let box as TilesBox:
            box.configure(owner)
            box.rowModel.finish(owner)
        case let surface as Surface:
            surface.hold(owner.children.first { $0.layoutName != nil }.flatMap(shownView))
            // A framed box that gains or loses its child changes how its
            // stack places it (Frames.swift).
            if framedViews.contains(ObjectIdentifier(surface)), let parent = owner.parent { markChildren(parent) }
        case let box as GroupBox:
            box.hold(owner.children.first { $0.layoutName != nil }.flatMap(shownView))
            if framedViews.contains(ObjectIdentifier(box)), let parent = owner.parent { markChildren(parent) }
        case let grid as GridBox:
            guard byView[ObjectIdentifier(grid)] === owner else { return }
            arrangeGrid(grid, owner)
        case let split as SplitBox:
            guard byView[ObjectIdentifier(split)] === owner else { return }
            let children = owner.children.filter(\.isLayoutSlot)
            guard children.count == 2 else {
                fatal("ui-split: expected exactly 2 element children, got \(children.count)")
            }
            split.hold(shownView(children[0]), shownView(children[1]))
        case let overlay as Overlay:
            let kids = owner.children.filter(\.isLayoutSlot)
            overlay.hold(kids.first.flatMap(shownView), kids.dropFirst().first.flatMap(shownView))
        case let link as LinkButton:
            link.title = owner.textContent
        case let button as NSButton where owner.name == "ui-button" || owner.name == "ui-file-button":
            if button.bezelStyle == .helpButton { setHelpTitle(button, owner) } else {
                button.title = owner.textContent
                setTitleDisplay(button, owner.attrs["title-display"] ?? "visible")
            }
        case let label as NSTextField where owner.name == "ui-text":
            label.stringValue = owner.textContent
        default:
            break
        }
    }

    private func linkControlTitle(_ owner: Node) {
        guard let children = owner.labeledChildren,
              let label = children.label.view as? NSTextField,
              let control = children.control.controlAccessibilityView else {
            fatal("ui-labeled: expected a text label and a control")
        }
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        control.setAccessibilityLabel(nil)
        control.setAccessibilityTitleUIElement(label)
        // Some controls expose their cell, or expose both view and cell.
        if let cell = (control as? NSControl)?.cell {
            cell.setAccessibilityLabel(nil)
            cell.setAccessibilityTitleUIElement(label)
        }
        refreshTooltips(around: owner)
    }

    /// Make `stack`'s arranged views exactly its node's children's views,
    /// and stretch across the stack each child that fills that way: every
    /// child when the stack's `align` is `fill`, else each whose `width` (in
    /// a vertical stack) or `height` (in a horizontal one) is a fill.
    func arrange(_ stack: NSStackView, _ owner: Node, fillAll: Bool = false, fillAcross: Bool = true) {
        let window = window(of: owner)
        window.work.arrange += 1
        // Fixed-size children are placed by frame (Frames.swift).
        if let stack = stack as? Stack {
            if let plan = framePlan(stack, owner) { placeByFrame(stack, owner, plan); return }
            unframe(stack, owner)
        }
        var fills: [ObjectIdentifier: Bool] = [:]
        var spacers: [NSView] = []
        let across = stack.orientation == .vertical ? "width" : "height"
        let all = fillAll || owner.attrs["align"] == "fill"
        let views: [NSView] = owner.children.compactMap { child in
            switch child.kind {
            case .element:
                guard let shown = shownNode(child), let v = shown.view else { return nil }
                fills[ObjectIdentifier(v)] = all || (shown.attrs[across] ?? "auto").hasPrefix("fill")
                if shown.name == "ui-spacer" { spacers.append(v) }
                return v
            case .comment: return nil
            case .text:
                if child.text.isEmpty { return nil }
                if child.view == nil {
                    child.view = NSTextField(labelWithString: "")
                    window.work.viewCreate += 1
                }
                (child.view as? NSTextField)?.stringValue = child.text
                return child.view
            }
        }
        if stack.arrangedSubviews != views {
            let keep = Set(views.map(ObjectIdentifier.init))
            for old in stack.arrangedSubviews where !keep.contains(ObjectIdentifier(old)) {
                stack.removeArrangedSubview(old)
                old.removeFromSuperview()
            }
            for (i, v) in views.enumerated() {
                if stack.arrangedSubviews.count > i, stack.arrangedSubviews[i] === v { continue }
                if v.superview === stack { stack.removeArrangedSubview(v) }
                stack.insertArrangedSubview(v, at: i)
            }
        }
        for v in views { setFill(v, in: stack, fillAcross && (fills[ObjectIdentifier(v)] ?? all)) }
        // Spacers in one stack share its spare room equally, so two of them
        // centre what is between them.
        for (i, v) in spacers.enumerated() {
            let id = ObjectIdentifier(v)
            constraints[id]?["share"]?.isActive = false
            constraints[id]?["share"] = nil
            guard i > 0 else { continue }
            let c = stack.orientation == .horizontal
                ? v.widthAnchor.constraint(equalTo: spacers[0].widthAnchor)
                : v.heightAnchor.constraint(equalTo: spacers[0].heightAnchor)
            c.isActive = true
            constraints[id, default: [:]]["share"] = c
        }
    }

    // MARK: AppKit events

    @objc func pressed(_ sender: NSButton) {
        guard let n = byView[ObjectIdentifier(sender)] else { return }
        if n.attrs["submit"] != nil {
            submit(from: n)
        } else {
            dispatch("click", at: n)
        }
    }

    @objc func toggled(_ sender: NSButton) {
        guard let n = byView[ObjectIdentifier(sender)] else { return }
        let checked = n.attrs["checked"]
        let checkbox = n.name == "ui-checkbox"
        let next = checkbox ? checked != "true" : sender.state == .on
        // Keep showing the engine's state until it answers.
        setChecked(sender, checked, mixed: checkbox)
        dispatch("change", at: n, flag: next)
    }

    static func sliderBounds(_ n: Node) -> ClosedRange<Int64> {
        let min = n.attrs["min"].flatMap { Int64($0) } ?? 0
        let max = n.attrs["max"].flatMap { Int64($0) } ?? 100
        return min...Swift.max(min, max)
    }

    static func sliderValue(_ n: Node, in bounds: ClosedRange<Int64>) -> Int64 {
        let value = n.attrs["value"].flatMap { Int64($0) } ?? 0
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    /// Recover the exact engine value when it still agrees with the thumb.
    /// A native drag can move the thumb ahead of the last engine value.
    static func sliderDisplayedEngineValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let controlled = sliderValue(n, in: sliderBounds(n))
        return Double(controlled) == slider.doubleValue ? controlled : nil
    }

    static func sliderDisplayedValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        sliderDisplayedEngineValue(slider, n) ?? sliderNativeValue(slider, n)
    }

    private static func sliderNativeValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let value = slider.doubleValue
        guard value.isFinite else { return nil }
        let bounds = sliderBounds(n)
        let lower = slider.minValue
        let upper = slider.maxValue
        if lower == upper { return sliderValue(n, in: bounds) }
        // Keep the exact wire endpoints even when Double cannot represent them.
        if value <= lower { return bounds.lowerBound }
        if value >= upper { return bounds.upperBound }
        let rounded = value.rounded()
        let integer = Int64(exactly: rounded) ?? (rounded < 0 ? Int64.min : Int64.max)
        return min(max(integer, bounds.lowerBound), bounds.upperBound)
    }

    @objc func slid(_ sender: NSSlider) {
        guard let n = byView[ObjectIdentifier(sender)], let value = Host.sliderNativeValue(sender, n) else { return }
        dispatch("input", at: n, text: String(value))
    }

    /// Quantize only after converting to sRGB, including wide-gamut colours.
    static func colorWellText(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        let bytes = components.map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "%02x%02x%02x", bytes[0], bytes[1], bytes[2])
    }

    private func colorWellValue(_ node: Node) -> NSColor {
        let word = node.attrs["value"] ?? ""
        guard let color = Host.rgb(word) else { fatal("colour well value \(Host.quote(word)) must be six hexadecimal digits") }
        return color
    }

    @objc func colorChanged(_ sender: NSColorWell) {
        guard let node = byView[ObjectIdentifier(sender)] else { return }
        let chosen = Host.colorWellText(sender.color)
        sender.color = colorWellValue(node)
        if let chosen { dispatch("change", at: node, text: chosen) }
    }

    @objc func chose(_ sender: NSPopUpButton) {
        guard let n = byView[ObjectIdentifier(sender)] else { return }
        let index = sender.indexOfSelectedItem
        // Keep showing the engine's choice until it answers.
        selectPopup(sender, n.attrs["value"])
        if index >= 0 { dispatch("change", at: n, text: String(index)) }
    }

    @objc func segmentChanged(_ sender: NSSegmentedControl) {
        guard let n = byView[ObjectIdentifier(sender)] else { return }
        let index = sender.selectedSegment
        selectSegment(sender, n.attrs["value"])
        if index >= 0 { dispatch("change", at: n, text: String(index)) }
    }

    @objc func searchAction(_ field: NSSearchField) {
        guard let n = byView[ObjectIdentifier(field)], n.name == "ui-search-field",
              field.isEnabled, field.stringValue.isEmpty else { return }
        textEditing(n)?.changed(host: self, replacement: "")
    }

    func comboBoxSelectionDidChange(_ note: Notification) {
        guard let combo = note.object as? NSComboBox, let n = byView[ObjectIdentifier(combo)],
              n.name == "ui-combo-box", combo.isEnabled, !turnQueue.applying else { return }
        let index = combo.indexOfSelectedItem
        guard index >= 0, index < combo.numberOfItems else { return }
        // AppKit changes the selection before updating the text field.
        let text = combo.itemObjectValue(at: index) as? String ?? combo.stringValue
        textEditing(n)?.chose(text, host: self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // AppKit can translate a text binding such as Control-N into the
        // same command as Down. Keep the popup closed on the spec path.
        if control is NSComboBox, let steps = specSteps,
           selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
            steps.nativeInteractionFailure = "use (choose …) to select a combo box suggestion in a spec"
            return true
        }
        if let field = control as? TokenField,
           selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
            field.commitBeforeTab(in: textView)
            return false
        }
        guard selector == #selector(NSResponder.insertNewline(_:)), let n = byView[ObjectIdentifier(control)] else { return false }
        if let field = control as? TokenField, field.isTyping { return false }
        submit(from: n)
        // Let AppKit commit the highlighted combo-box item to the editor.
        return n.name != "ui-combo-box"
    }

    func submit(from n: Node) {
        var cursor: Node? = n
        while let c = cursor, c.name != "ui-form" {
            if c.name == "ui-sheet" { return }
            cursor = c.parent
        }
        if let form = cursor { dispatch("submit", at: form) }
    }
}

extension Node {
    var labeledChildren: (label: Node, control: Node)? {
        guard name == "ui-labeled" else { return nil }
        let views = children.filter(\.isLayoutSlot)
        guard views.count == 2, views[0].name == "ui-text" else { return nil }
        return (views[0], views[1])
    }

    /// The document view owns the accessibility role and value of a text area.
    var controlAccessibilityView: NSView? {
        if name == "ui-text-area", let scroll = view as? NSScrollView { return scroll.documentView }
        return view
    }

    /// The normalized control name used in dumps and locators.
    var controlLabel: String {
        if let labeled = parent?.labeledChildren, labeled.control === self { return labeled.label.textContent }
        return attrs["label"] ?? ""
    }
}
