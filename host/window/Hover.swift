// Hover: `Ui.hover`'s enter and leave, from one window-level tracking area.
//
// No view gets a tracking area of its own. The window's content view owns
// one (`.mouseMoved`, `.activeInActiveApp`, `.inVisibleRect`); each mouse move
// AppKit delivers is hit-tested once, from the deepest view under the pointer
// up to the nearest node, and up the node tree to collect the elements that
// listen for `hover`. Leave and enter go only to the elements that left or
// joined that chain, as a browser's `mouseleave`/`mouseenter` do, so a move
// costs the depth of the tree, not its size, and a move within one element
// costs no turn at all. The turns of one move share one layout pass.
//
// A drawing surface that listens for `surface-hover` is in the chain too. It hears where
// the pointer is through `SurfaceMovement`, at most once a refresh, and once that it left.
//
// `ui-hover` has no view of its own: its one child's view stands in its
// place in the parent's layout (`shownView`), so wrapping an element adds a
// node to the tree but no view.

import AppKit
import HostCore
import HostDrawing

/// The window's content view: the one tracking area every hover comes from.
@MainActor
class ContentView: NSView {
    weak var windowHost: WindowHost?
    /// Places the views inside, after AppKit gives this one its size.
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    private var pointerTracking: NSTrackingArea?

    init(tracksPointer: Bool = true) {
        super.init(frame: .zero)
        trackPointer(tracksPointer)
    }

    func trackPointer(_ enable: Bool) {
        if enable, pointerTracking == nil {
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self, userInfo: nil)
            pointerTracking = area
            addTrackingArea(area)
        } else if !enable, let pointerTracking {
            removeTrackingArea(pointerTracking)
            self.pointerTracking = nil
        }
    }

    required init?(coder: NSCoder) { fatal("ContentView is not archived") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.didResignMainNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(windowLeftPointer), name: name, object: window) }
        }
        if window == nil { windowHost?.pointerLeft() }
    }

    @objc private func windowLeftPointer() {
        if live { windowHost?.pointerLeft() }
    }

    // A spec run is driven by its steps alone (`move`, `hover`, `leave`),
    // never by wherever the person's pointer happens to be.
    private var live: Bool { Settings.current.pointer == .live }

    private var acceptsLivePointer: Bool {
        guard live, let windowHost, let window else { return false }
        let active = window.isKeyWindow || windowHost.window.isKeyWindow
        return active && windowHost.attachedSheet == nil && !windowHost.hasAttachedSheet && !windowHost.isHidden && !windowHost.window.isMiniaturized
    }

    override func mouseMoved(with event: NSEvent) {
        guard live else { return }
        guard acceptsLivePointer else {
            windowHost?.pointerLeft()
            return
        }
        windowHost?.host?.movement.pointerIsFree()
        windowHost?.pointer(at: event.locationInWindow, time: event.timestamp, in: self)
    }
    override func mouseEntered(with event: NSEvent) {
        guard live else { return }
        guard acceptsLivePointer else {
            windowHost?.pointerLeft()
            return
        }
        windowHost?.pointer(at: event.locationInWindow, time: event.timestamp, in: self)
    }
    override func mouseExited(with event: NSEvent) { if live { windowHost?.pointerLeft() } }
}

extension WindowHost {
    /// The pointer is at `point`, in window coordinates, moved by an event
    /// at `time` (`systemUptime`; a driven move is now).
    func pointer(at point: NSPoint, time: Double = HostClock.seconds(HostClock.now()), in source: NSView? = nil) {
        guard attachedSheet == nil, !hasAttachedSheet, !isHidden, !window.isMiniaturized else {
            pointerLeft()
            return
        }
        probes.report { $0.pointerMoved(eventTime: time, at: $1) }
        guard let content = source ?? window.contentView, let frame = content.superview else { return }
        let hit = content.hitTest(frame.convert(point, from: nil))
        hover(chain(under: hit, pointer: point), time: time)
        // A turn of the hover can have taken the surface away.
        if let surface = hovered.last?.view as? DrawingSurface, surface.window != nil { surface.pointerIs(at: surface.convert(point, from: nil)) }
    }

    /// The pointer has left the window.
    func pointerLeft() { hover([], time: HostClock.seconds(HostClock.now())) }

    /// The elements listening for the pointer at or above the node whose view is
    /// at or above `view`, outermost first.
    func chain(under view: NSView?, pointer: NSPoint? = nil) -> [Node] {
        var cursor = view
        var node: Node?
        while let v = cursor, node == nil {
            let row = (v.enclosingScrollView as? ListBox)?.anchoredNode(at: v, pointer: pointer)
            node = row ?? host?.byView[ObjectIdentifier(v)]
            cursor = v.superview
        }
        var chain: [Node] = []
        while let n = node, let host, host.window(of: n) === self {
            if n.listeners["hover"] != nil || n.listeners[SurfaceInput.hover.rawValue] != nil { chain.append(n) }
            node = n.parent
        }
        return chain.reversed()
    }

    /// Move the hover to `next`: leave what it no longer holds, innermost
    /// first, then enter what it newly holds, outermost first.
    func hover(_ next: [Node], time: Double) {
        var kept = 0
        while kept < hovered.count, kept < next.count, hovered[kept] === next[kept] { kept += 1 }
        if kept == hovered.count, kept == next.count { return }
        guard let host, !host.turnQueue.retired else { return }
        var events: [QueuedEvent] = []
        func event(_ n: Node, _ told: (name: String, word: String)) {
            guard let listener = n.listeners[told.name], let id = host.route(n) else { return }
            events.append(QueuedEvent(node: id, handler: listener.handler, payload: Array(told.word.utf8), sheetID: sheetID))
        }
        var i = hovered.count
        while i > kept { i -= 1; event(hovered[i], leaving(hovered[i])) }
        for j in kept..<next.count { event(next[j], ("hover", "enter")) }
        hovered = next
        if !events.isEmpty { probes.report { $0.hoverDispatched(eventTime: time) } }
        host.send(events, as: .hover)
    }

    /// What an element hears when the pointer leaves it. A surface that was told a place hears it once.
    private func leaving(_ n: Node) -> (name: String, word: String) {
        if let surface = n.view as? DrawingSurface, surface.pointerLeft() { return (SurfaceInput.hover.rawValue, DrawingSurface.outside) }
        return ("hover", "leave")
    }

    /// The view of `node` goes away and its element stays in the page. Those
    /// in it that the pointer was in hear it leave when this turn is over.
    func leaveHover(_ node: Node) {
        func isInside(_ inner: Node) -> Bool {
            var cursor: Node? = inner
            while let current = cursor, current !== node { cursor = current.parent }
            return cursor != nil
        }
        guard let host, let first = hovered.firstIndex(where: { isInside($0) || host.shownNode($0) === node }) else { return }
        let left = hovered[first...]
        hovered.removeSubrange(first...)
        for n in left.reversed() {
            let told = leaving(n)
            guard let listener = n.listeners[told.name], let id = host.route(n) else { continue }
            host.send(id, listener.handler, Array(told.word.utf8), sheetID: sheetID, event: .passing, order: .nextTurn)
        }
    }
}

/// A labeled control keeps its tooltip over the whole stack while AppKit
/// reads the help from the control that carries the title.
struct TooltipTargets: Equatable {
    let pointerViews: [NSView]
    let element: NSView
    let cell: (any NSAccessibilityProtocol)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pointerViews == rhs.pointerViews && lhs.element === rhs.element && lhs.cell === rhs.cell
    }

    @MainActor
    func setHelp(_ help: String?) {
        for view in pointerViews { view.toolTip = help }
        element.setAccessibilityHelp(help)
        cell?.setAccessibilityHelp(help)
    }
}

extension Host {
    /// A driven run has one pointer across documents and sheets.
    func moveSpecPointer(to point: NSPoint, in owner: WindowHost) {
        if specPointerWindow !== owner {
            leaveSpecPointer()
            // A leave handler may have closed the destination or retired
            // the page before the move could enter.
            guard canTurn(), window(for: owner.window) === owner else { return }
            specPointerWindow = owner
        }
        owner.pointer(at: point)
    }

    func leaveSpecPointer() {
        let previous = specPointerWindow
        specPointerWindow = nil
        previous?.pointerLeft()
    }

    /// The node whose view shows `n` in its parent: `n`, or for a viewless
    /// wrapper, its element child's (`nil` without one).
    func shownNode(_ n: Node) -> Node? {
        guard let kind = elementKind(for: n) else { return n }
        return kind.shownNode(n)
    }

    func shownView(_ n: Node) -> NSView? { shownNode(n)?.view }

    /// A view supplying geometry or help, including an AppKit-owned table row.
    func presentationView(_ n: Node, visibleRow: Bool = false) -> NSView? {
        guard let shown = shownNode(n) else { return nil }
        if let (list, row) = columnList(of: shown) { return list.rowAnchor(for: row, visible: visibleRow) }
        if let (outline, row) = rowOutline(of: shown) { return outline.rowView(for: row, visible: visibleRow) }
        return shown.view
    }

    private func tooltipTargets(for node: Node) -> TooltipTargets? {
        guard let presentation = presentationView(node) else { return nil }
        if let labeled = node.labeledChildren, let label = labeled.label.view,
           let control = labeled.control.view, let element = labeled.control.controlAccessibilityView {
            var views = [presentation, label, control]
            if element !== control { views.append(element) }
            return TooltipTargets(pointerViews: views, element: element, cell: (element as? NSControl)?.cell)
        }
        return TooltipTargets(pointerViews: [presentation], element: presentation, cell: nil)
    }

    private func enclosingTooltip(of node: Node) -> Node? {
        var parent = node.parent
        while let current = parent {
            switch current.name {
            case "ui-tooltip": return current
            case "ui-font", "ui-hover", "ui-context-menu", "ui-popover", "ui-popover-anchor": parent = current.parent
            default: return nil
            }
        }
        return nil
    }

    /// Retarget help when the labeled stack stays mounted and its control changes.
    func refreshTooltips(around node: Node) {
        var wrapper = enclosingTooltip(of: node)
        while let current = wrapper {
            refreshTooltip(current)
            wrapper = enclosingTooltip(of: current)
        }
    }

    func refreshTooltip(_ wrapper: Node) {
        // A wrapper can still be marked dirty after the batch removed it.
        guard wrapper.parent != nil else { return }
        let node = shownNode(wrapper)
        let targets = node.flatMap { tooltipTargets(for: $0) }
        let key = ObjectIdentifier(wrapper)
        if let previous = tooltipTargets[key], previous != targets { previous.setHelp(nil) }
        tooltipTargets[key] = targets
        guard let node, let targets else { return }
        // Adjacent wrappers can share a view. The innermost tooltip owns
        // its help, regardless of which wrapper refreshed last.
        let text = enclosingTooltip(of: node)?.attrs["text"] ?? ""
        targets.setHelp(text.isEmpty ? nil : text)
    }

    func forgetTooltip(_ wrapper: Node) {
        tooltipTargets.removeValue(forKey: ObjectIdentifier(wrapper))?.setHelp(nil)
    }
}
