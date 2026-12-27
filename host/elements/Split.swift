import AppKit
import HostCore

enum SplitCollapse: String {
    case expanded, first, second
}

/// Two stable wrappers let AppKit move the divider without changing the
/// node tree or remounting either pane.
@MainActor
final class SplitBox: NSSplitView {
    private var primary: NSView = FlippedView()
    private var secondary: NSView = FlippedView()
    private var primaryView: NSView?
    private var secondaryView: NSView?
    private(set) var minimums = [140.0, 180.0]
    /// Runs when a pane has a new size, so that its page is placed again.
    var onResize: (() -> Void)?
    private let answers = SplitAnswers()
    private var quiet = false
    private var tracking = false
    private var dragFocus: KeyFocus.Recovery?
    private var lastExtent: CGFloat?
    /// Where the person left the divider. The app's opening position counts until then.
    private var lastExpanded: CGFloat? { didSet { chosenIn = extent } }
    /// The split's extent when the person moved the divider, nil for a saved position.
    private var chosenIn: CGFloat?
    private var remember: String?

    var openingPrimary: CGFloat = 260
    private(set) var minPrimary: CGFloat = 140
    private(set) var minSecondary: CGFloat = 180
    private(set) var wants: SplitCollapse = .expanded
    var handlesCollapse: (() -> Bool)?
    var onCollapse: ((SplitCollapse) -> Void)?

    /// The colour that the app gave the divider, or nil for AppKit's.
    var dividerTint: NSColor? { didSet { needsDisplay = true } }
    override var dividerColor: NSColor { dividerTint ?? super.dividerColor }

    init() {
        super.init(frame: .zero)
        isVertical = true
        dividerStyle = .thin
        arrangesAllSubviews = false
        addArrangedSubview(primary)
        addArrangedSubview(secondary)
        configurePanes()
        answers.split = self
        delegate = answers
        focusRingType = .exterior
        setAccessibilityLabel("Split view")
        setAccessibilityEnabled(true)
    }

    required init?(coder: NSCoder) { fatal("SplitBox is not archived") }

    private var focusWindow: WindowHost? { (window?.contentView as? ContentView)?.windowHost }

    var axisWord: String { isVertical ? "side-by-side" : "stacked" }
    var extent: CGFloat { isVertical ? bounds.width : bounds.height }
    private var available: CGFloat { max(0, extent - dividerThickness) }
    private func size(of pane: NSView) -> CGFloat { isVertical ? pane.frame.width : pane.frame.height }
    var actual: SplitCollapse {
        if primary.isHidden { return .first }
        if secondary.isHidden { return .second }
        return .expanded
    }
    var primarySize: CGFloat { actual == .first ? 0 : size(of: primary) }
    var paneSizes: [(width: Double, height: Double)] {
        [primary, secondary].map { $0.isHidden ? (0, 0) : (Double($0.frame.width), Double($0.frame.height)) }
    }
    /// A pane cuts off only what doesn't fit, so that the shadow of a control at its edge is whole.
    func cut(_ pane: Int, _ mustCut: Bool) {
        let view = pane == 0 ? primary : secondary
        if view.clipsToBounds != mustCut { view.clipsToBounds = mustCut }
    }
    var primaryPoints: Int { Int(primarySize.rounded()) }

    func setAttribute(_ name: String, _ value: String?) {
        switch name {
        case "axis":
            let word = value ?? "side-by-side"
            switch word {
            case "side-by-side": isVertical = true
            case "stacked": isVertical = false
            default: fatal("ui-split: unknown axis \(word)")
            }
            setMinimums()
        case "divider":
            switch value ?? "thin" {
            case "thin": dividerStyle = .thin
            case "thick": dividerStyle = .thick
            case "pane-splitter": dividerStyle = .paneSplitter
            case let word: fatal("ui-split: unknown divider \(word)")
            }
        case "opening-primary":
            openingPrimary = value.map { Host.points($0, name) } ?? 260
        case "min-primary":
            minPrimary = value.map { Host.points($0, name) } ?? 140
            setMinimums()
        case "min-secondary":
            minSecondary = value.map { Host.points($0, name) } ?? 180
            setMinimums()
        case "remember":
            remember = value
        case "collapsed":
            let word = value ?? "expanded"
            guard let state = SplitCollapse(rawValue: word) else { fatal("ui-split: unknown collapse state \(word)") }
            setCollapsed(state)
        default:
            break
        }
        needsLayout = true
    }

    private func configurePanes() {
        setHoldingPriority(.init(251), forSubviewAt: 0)
        setHoldingPriority(.init(250), forSubviewAt: 1)
        setMinimums()
    }

    private func setMinimums() {
        minimums = [Double(minPrimary), Double(minSecondary)]
        onResize?()
    }

    func hold(_ first: NSView?, _ second: NSView?) {
        // Move the wrappers themselves when a child changes sides. Removing
        // the editing field from its window would commit its unfinished text.
        if (first != nil && first === secondaryView) || (second != nil && second === primaryView) {
            silently {
                removeArrangedSubview(secondary)
                insertArrangedSubview(secondary, at: 0)
                swap(&primary, &secondary)
                swap(&primaryView, &secondaryView)
                configurePanes()
                if lastExtent != nil {
                    adjustSubviews()
                    show(wants)
                }
            }
        }
        let replacePrimary = primaryView !== first
        let replaceSecondary = secondaryView !== second
        if replacePrimary {
            primaryView?.removeFromSuperview()
        }
        if replaceSecondary {
            secondaryView?.removeFromSuperview()
        }
        if replacePrimary {
            primaryView = first
            if let first { primary.addSubview(first) }
        }
        if replaceSecondary {
            secondaryView = second
            if let second { secondary.addSubview(second) }
        }
    }

    fileprivate var limits: ClosedRange<CGFloat> {
        if available < minPrimary + minSecondary { return 0...available }
        return minPrimary...(available - minSecondary)
    }

    private func clamp(_ position: CGFloat) -> CGFloat {
        min(limits.upperBound, max(limits.lowerBound, position))
    }

    /// Where the person puts the divider, it stays. In other room their position, or
    /// else the app's, leaves the first pane its minimum when both don't fit.
    private var expandedPlace: CGFloat {
        if let lastExpanded, chosenIn == extent { return clamp(lastExpanded) }
        let least = min(minPrimary, available)
        return min(max(least, available - minSecondary), max(least, lastExpanded ?? openingPrimary))
    }

    private func silently(_ body: () -> Void) {
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        body()
    }

    override func layout() {
        super.layout()
        guard !quiet, extent > 0, extent >= dividerThickness else { return }
        // The person's last position comes before the app's opening one. Both
        // stay as they are while the window is too narrow to show them.
        if lastExtent == nil {
            lastExtent = extent
            silently {
                lastExpanded = savedPrimary
                chosenIn = nil
                show(.expanded)
                show(wants)
            }
        } else if lastExtent != extent {
            lastExtent = extent
            silently { show(wants) }
        }
    }

    /// AppKit shares the room out in proportion whenever it sets the frame, even at
    /// the same size. The divider stays in its place, and the second pane takes the change.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        guard lastExtent != nil, !quiet, !tracking, extent > 0, extent >= dividerThickness else { return }
        lastExtent = extent
        silently { show(wants) }
    }

    private var savedPrimary: CGFloat? {
        guard let remember, let text = LocalStorage.current.get(LocalStorage.splitPrefix + remember),
              let points = Double(text), points.isFinite, points >= 0 else { return nil }
        return CGFloat(points)
    }

    private func savePrimary() {
        guard let remember, let lastExpanded else { return }
        LocalStorage.current.set(LocalStorage.splitPrefix + remember, String(Double(lastExpanded)))
    }

    func setCollapsed(_ state: SplitCollapse) {
        wants = state
        guard lastExtent != nil else { return }
        silently { show(state) }
    }

    private func show(_ state: SplitCollapse) {
        if state != actual {
            primary.isHidden = state == .first
            secondary.isHidden = state == .second
            adjustSubviews()
        }
        if state == .expanded {
            let position = expandedPlace
            if size(of: primary) != position { setPosition(position, ofDividerAt: 0) }
        }
        updateDividerAccessibility()
    }

    /// Whether a drag past the minimum of a pane may close it.
    fileprivate var closesPanes: Bool { !quiet && tracking && handlesCollapse?() == true }

    fileprivate func resized() {
        if window?.firstResponder === self { noteFocusRingMaskChanged() }
        onResize?()
        if !quiet, tracking, actual == .expanded { lastExpanded = primarySize }
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        updateDividerAccessibility(focused: true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        updateDividerAccessibility(focused: false)
        return true
    }

    private func updateDividerAccessibility(focused: Bool? = nil) {
        // Keep AppKit's own AXSplitter and its pane relationships and value.
        guard let divider = accessibilitySplitters()?.first as? NSAccessibilityProtocol else { return }
        divider.setAccessibilityLabel("Divider")
        divider.setAccessibilityEnabled(true)
        divider.setAccessibilityExpanded(actual == .expanded)
        if let focused { divider.setAccessibilityFocused(focused) }
    }

    override var focusRingMaskBounds: NSRect {
        let thickness = min(dividerThickness, extent)
        let position = min(primarySize, max(0, extent - thickness))
        return isVertical
            ? NSRect(x: bounds.minX + position, y: bounds.minY, width: thickness, height: bounds.height)
            : NSRect(x: bounds.minX, y: bounds.minY + position, width: bounds.width, height: thickness)
    }

    override func drawFocusRingMask() {
        NSBezierPath(rect: focusRingMaskBounds).fill()
    }

    func usesPlainKey(_ key: String) -> Bool {
        if key == "Home" || key == "End" { return handlesCollapse?() == true }
        return step(for: key) != nil
    }

    private func step(for key: String) -> CGFloat? {
        switch (isVertical, key) {
        case (true, "ArrowLeft"), (false, "ArrowUp"): return -10
        case (true, "ArrowRight"), (false, "ArrowDown"): return 10
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty, let key = Host.keyName(event), usesPlainKey(key) else {
            super.keyDown(with: event)
            return
        }
        if key == "Home" || key == "End" {
            requestCollapse(key == "Home" ? .first : .second)
        } else if let step = step(for: key) {
            switch actual {
            case .first where step > 0, .second where step < 0:
                requestCollapse(.expanded)
            case .expanded:
                silently {
                    setPosition(clamp(primarySize + step), ofDividerAt: 0)
                    lastExpanded = primarySize
                }
                savePrimary()
            default:
                break
            }
        }
    }

    // AppKit's native AXSplitter sets AXValue through this method. Save it
    // just like a divider drag. Internal layout and engine updates are quiet.
    override func setPosition(_ position: CGFloat, ofDividerAt index: Int) {
        if quiet || tracking || lastExtent == nil {
            super.setPosition(position, ofDividerAt: index)
        } else {
            dragDivider(to: position)
        }
    }

    override func mouseDown(with event: NSEvent) {
        beginDividerDrag()
        super.mouseDown(with: event)
        // AppKit can call the delegate inside its tracking loop. Deliver the
        // final request after AppKit releases the divider and its subviews.
        _ = sendTrackedAction(event, continuous: false) {
            self.endDividerDrag()
            return true
        }
    }

    /// Perform the same divider move without a mouse for a spec.
    func dragDivider(to points: CGFloat) {
        guard lastExtent != nil else { return }
        beginDividerDrag()
        moveDivider(to: points)
        endDividerDrag()
    }

    func beginDividerDrag() {
        tracking = true
        if handlesCollapse?() == true {
            dragFocus = focusWindow?.captureFocus(in: self)
        }
    }

    func moveDivider(to points: CGFloat) { super.setPosition(points, ofDividerAt: 0) }

    func endDividerDrag() {
        tracking = false
        savePrimary()
        let proposed = actual
        let owner = focusWindow
        let recovery = dragFocus
        dragFocus = nil
        // AppKit has already hidden the proposed pane. Apply Roc's previous
        // choice before dispatch so focus recovers against the turn's result,
        // including an empty reply that leaves the pane open.
        if proposed != .expanded, proposed != wants {
            silently { show(wants) }
        }
        if let recovery { owner?.resumeFocus(recovery) }
        requestCollapse(proposed)
        // A drag can briefly hide a pane and return without sending an event.
        if recovery != nil { owner?.syncFocus() }
    }

    private func requestCollapse(_ state: SplitCollapse) {
        if state != wants, handlesCollapse?() == true { onCollapse?(state) }
        // Roc can decline a request or replace this view during the turn.
        // In either case the divider keeps the last state Roc requested.
        silently { show(wants) }
    }
}

/// Answers AppKit for a split. A split asks its delegate whether it takes the
/// commands of a sidebar, so one that is its own delegate never stops asking.
@MainActor
private final class SplitAnswers: NSObject, NSSplitViewDelegate {
    weak var split: SplitBox?

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        split?.closesPanes == true
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        split?.limits.lowerBound ?? proposed
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        split?.limits.upperBound ?? proposed
    }

    func splitViewDidResizeSubviews(_ notification: Notification) { split?.resized() }
}
