import AppKit
import HostCore

enum SplitCollapse: String {
    case expanded, first, second
}

/// Two stable wrappers let AppKit move the divider without changing the
/// node tree or remounting either pane.
@MainActor
final class SplitBox: NSSplitView, NSSplitViewDelegate {
    private var primary = NSView()
    private var secondary = NSView()
    private var primaryView: NSView?
    private var secondaryView: NSView?
    private var primaryPins: [NSLayoutConstraint] = []
    private var secondaryPins: [NSLayoutConstraint] = []
    private var minimums: [NSLayoutConstraint] = []
    private var quiet = false
    private var tracking = false
    private var dragFocus: KeyFocus.Recovery?
    private var lastExtent: CGFloat?
    private var lastExpanded: CGFloat?
    private var remember: String?

    var openingPrimary: CGFloat = 260
    private(set) var minPrimary: CGFloat = 140
    private(set) var minSecondary: CGFloat = 180
    private(set) var wants: SplitCollapse = .expanded
    var handlesCollapse: (() -> Bool)?
    var onCollapse: ((SplitCollapse) -> Void)?

    init() {
        super.init(frame: .zero)
        isVertical = true
        dividerStyle = .thin
        arrangesAllSubviews = false
        addArrangedSubview(primary)
        addArrangedSubview(secondary)
        configurePanes()
        delegate = self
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
        NSLayoutConstraint.deactivate(minimums)
        let first = isVertical ? primary.widthAnchor : primary.heightAnchor
        let second = isVertical ? secondary.widthAnchor : secondary.heightAnchor
        minimums = [first.constraint(greaterThanOrEqualToConstant: minPrimary),
                    second.constraint(greaterThanOrEqualToConstant: minSecondary)]
        for constraint in minimums { constraint.priority = .init(490) }
        NSLayoutConstraint.activate(minimums)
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
                swap(&primaryPins, &secondaryPins)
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
            NSLayoutConstraint.deactivate(primaryPins)
            primaryView?.removeFromSuperview()
        }
        if replaceSecondary {
            NSLayoutConstraint.deactivate(secondaryPins)
            secondaryView?.removeFromSuperview()
        }
        if replacePrimary {
            primaryView = first
            primaryPins = attach(first, in: primary)
        }
        if replaceSecondary {
            secondaryView = second
            secondaryPins = attach(second, in: secondary)
        }
    }

    private func attach(_ child: NSView?, in pane: NSView) -> [NSLayoutConstraint] {
        guard let child else { return [] }
        child.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(child)
        let trailing = pane.trailingAnchor.constraint(equalTo: child.trailingAnchor)
        let bottom = pane.bottomAnchor.constraint(equalTo: child.bottomAnchor)
        // A pane can be narrower than an explicit child size. Keep the
        // leading and top edges pinned and let that child clip at the pane.
        trailing.priority = .init(999)
        bottom.priority = .init(999)
        let pins = [child.topAnchor.constraint(equalTo: pane.topAnchor),
                    child.leadingAnchor.constraint(equalTo: pane.leadingAnchor), trailing, bottom]
        NSLayoutConstraint.activate(pins)
        pane.clipsToBounds = true
        return pins
    }

    private var limits: ClosedRange<CGFloat> {
        if available < minPrimary + minSecondary { return 0...available }
        return minPrimary...(available - minSecondary)
    }

    private func clamp(_ position: CGFloat) -> CGFloat {
        min(limits.upperBound, max(limits.lowerBound, position))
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
        // The person's last position comes before the app's opening one, and
        // stays theirs when this window is too narrow to show it.
        if lastExtent == nil {
            lastExtent = extent
            silently {
                show(.expanded)
                let openingMinimum = min(minPrimary, available)
                let openingMaximum = max(openingMinimum, available - minSecondary)
                let saved = savedPrimary
                setPosition(min(openingMaximum, max(openingMinimum, saved ?? openingPrimary)), ofDividerAt: 0)
                lastExpanded = saved ?? size(of: primary)
                show(wants)
            }
        } else if lastExtent != extent {
            lastExtent = extent
            silently { show(wants) }
        }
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
        if state == .expanded, let lastExpanded {
            let position = clamp(lastExpanded)
            if size(of: primary) != position { setPosition(position, ofDividerAt: 0) }
        }
        updateDividerAccessibility()
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        !quiet && tracking && handlesCollapse?() == true
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        limits.lowerBound
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        limits.upperBound
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        if window?.firstResponder === self { noteFocusRingMaskChanged() }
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
