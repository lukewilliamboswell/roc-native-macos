import AppKit
import HostCore

extension Node {
    // A stable slot keeps the popup content distinct when the anchor's
    // branch is empty or a batch swaps the view beneath the anchor.
    var popoverAnchor: Node? { children.first { $0.name == "ui-popover-anchor" } }
    var popoverContent: Node? { children.first { $0.layoutName != nil && $0.name != "ui-popover-anchor" } }
    var popoverPresented: Bool { attrs["presentation"] == "presented" }
    var popoverLabel: String { attrs["label"] ?? "" }

    /// The word of the colour that the app put behind the content, or nil for AppKit's material.
    var popoverFill: String? {
        let word = attrs["background"] ?? "standard"
        if word == "standard" { return nil }
        guard word.hasPrefix("solid:") else { fatal("ui-popover: unknown background \(word)") }
        return String(word.dropFirst("solid:".count))
    }

    var popoverBehavior: NSPopover.Behavior {
        switch attrs["behavior"] ?? "transient" {
        case "transient": return .transient
        case "semitransient": return .semitransient
        case "application-defined": return .applicationDefined
        case let word: fatal("ui-popover: unknown behavior \(word)")
        }
    }

    func popoverEdge(for anchor: NSView) -> NSRectEdge {
        let leftToRight = anchor.userInterfaceLayoutDirection == .leftToRight
        switch attrs["edge"] ?? "below" {
        case "above": return anchor.isFlipped ? .minY : .maxY
        case "below": return anchor.isFlipped ? .maxY : .minY
        case "leading": return leftToRight ? .minX : .maxX
        case "trailing": return leftToRight ? .maxX : .minX
        case let word: fatal("ui-popover: unknown edge \(word)")
        }
    }
}

/// The host owns the content view and the app owns presentation. The
/// presenter bridges to AppKit, or records show and close in model replays.
@MainActor
protocol PopoverPresenting: AnyObject {
    var window: NSWindow? { get }
    func show(anchor: NSView, edge: NSRectEdge, holder: NSView, animates: Bool, behavior: NSPopover.Behavior)
    func setBehavior(_ behavior: NSPopover.Behavior)
    func resize(_ size: NSSize)
    func close()
}

@MainActor
final class NativePopover: NSObject, PopoverPresenting, NSPopoverDelegate {
    private(set) var popover = NSPopover()
    var requestDismissal: (() -> Void)?

    var window: NSWindow? { popover.contentViewController?.view.window }

    func show(anchor: NSView, edge: NSRectEdge, holder: NSView, animates: Bool, behavior: NSPopover.Behavior) {
        let controller = NSViewController()
        controller.view = holder
        // The content view then reaches under the edges and the arrow, and its safe area ends at them.
        // A popover that was shown keeps its window, whose layout does not follow a change of this.
        let reachesEdges = (holder as? PopoverContentView)?.fill != nil
        if popover.hasFullSizeContent != reachesEdges { popover = NSPopover() }
        popover.hasFullSizeContent = reachesEdges
        popover.contentViewController = controller
        popover.behavior = behavior
        popover.animates = animates
        popover.delegate = self
        popover.contentSize = holder.frame.size
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }

    func setBehavior(_ behavior: NSPopover.Behavior) {
        if popover.behavior != behavior { popover.behavior = behavior }
    }

    func resize(_ size: NSSize) {
        if size != popover.contentSize { popover.contentSize = size }
    }

    func close() {
        popover.delegate = nil
        popover.close()
        popover.contentViewController = nil
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        requestDismissal?()
        return false
    }
}

@MainActor
final class PopoverHost {
    private static var nextDismissalID: UInt64 = 0
    private var showing = false
    private var driven = false
    private(set) var alive = true
    private(set) var dismissalID: UInt64?
    var awaitingAnswer: Bool { dismissalID != nil }
    private(set) weak var shownAnchor: NSView?
    /// Also when AppKit doesn't show the popover.
    private(set) weak var anchorView: NSView?
    private weak var shownWindow: NSWindow?
    private weak var windowRoot: Node?
    private var content: PopoverContentView?
    var holder: ContentView? { content }
    /// What the content needs, without the room that a filled holder has for the edges.
    private var size = NSSize.zero
    private var child: NSView?
    private var page: PageView?
    let node: Node
    let presenter: any PopoverPresenting
    private let dispatch: (PopoverHost, UInt64) -> Bool

    init(_ node: Node, presenter: (any PopoverPresenting)? = nil, dispatch: @escaping (PopoverHost, UInt64) -> Bool) {
        self.node = node
        self.presenter = presenter ?? NativePopover()
        self.dispatch = dispatch
        (self.presenter as? NativePopover)?.requestDismissal = { [weak self] in
            // AppKit also asks during removeFromSuperview, after clearing
            // the anchor's window. The next sync closes that presentation.
            _ = self?.requestDismissal()
        }
    }

    var nativeWindow: NSWindow? { showing ? presenter.window : nil }

    /// A driven presentation can be detached, but a hidden anchor is not presented.
    var presentedHolder: ContentView? {
        guard alive, node.popoverPresented, !anchorIsHidden, driven || hasAttachedAnchor else { return nil }
        return holder
    }

    func canDeliverDismissal(_ id: UInt64) -> Bool {
        dismissalID == id && presentedHolder != nil
    }

    private var hasAttachedAnchor: Bool {
        guard showing, let shownAnchor, let shownWindow else { return false }
        return shownAnchor.window === shownWindow && !shownAnchor.bounds.isEmpty
    }

    private var anchorIsHidden: Bool {
        if anchorView?.isHiddenOrHasHiddenAncestor == true { return true }
        guard let windowRoot else { return false }
        var cursor: Node? = node
        while let ancestor = cursor {
            if StackKind.hides(ancestor) { return true }
            if ancestor === windowRoot { break }
            cursor = ancestor.parent
        }
        return false
    }

    func requestDismissal() -> Bool {
        guard !awaitingAnswer, presentedHolder != nil else { return false }
        Self.nextDismissalID += 1
        let id = Self.nextDismissalID
        dismissalID = id
        if dispatch(self, id) { return true }
        answerDismissal(id)
        return false
    }

    func answerDismissal(_ id: UInt64) {
        if dismissalID == id { dismissalID = nil }
    }

    func sync(anchor: NSView?, content shown: (view: NSView, item: LayoutItem)?, owner: WindowHost, driven: Bool,
              measure: Bool) {
        self.driven = driven
        anchorView = anchor
        windowRoot = owner.root
        guard alive, node.popoverPresented, let content = shown else {
            dismissalID = nil
            close()
            unhold()
            return
        }
        let targetWindow = anchor?.window
        let hidden = anchorIsHidden
        let canShow = !driven && !hidden && targetWindow?.isVisible == true && anchor?.bounds.isEmpty == false
        let behavior = node.popoverBehavior
        let fill = node.popoverFill
        // AppKit decides how far the content reaches when it shows the popover.
        let refilled = self.content.map { ($0.fill == nil) != (fill == nil) } ?? false
        if shownAnchor !== anchor || shownWindow !== targetWindow || !canShow || refilled { close() }
        if hidden { dismissalID = nil }
        let holder = self.content ?? PopoverContentView(tracksPointer: false)
        // Nested driven anchors may be in this detached holder, not in the page.
        if holder.isHidden != hidden { holder.isHidden = hidden }
        holder.fill = fill
        let changed = child !== content.view
        if changed {
            unhold()
            self.content = holder
            child = content.view
            let page = PageView()
            page.document.hold(content.view, content.item)
            page.document.onChange = { [weak owner] in owner?.relayout = true }
            page.autoresizingMask = [.width, .height]
            page.frame = holder.bounds
            holder.addSubview(page)
            holder.page = page
            self.page = page
        }
        holder.setAccessibilityElement(true)
        holder.setAccessibilityRole(.popover)
        holder.setAccessibilityLabel(node.popoverLabel)
        if measure || changed, let page {
            owner.work.fittingSize += 1
            let room = owner.windowRoom()
            // Text wraps to the room, so the width comes first.
            let width = min(max(1, page.fit().width, page.naturalWidth), room.width)
            size = NSSize(width: width, height: min(max(1, page.fit(width: Double(width)).height), room.height))
            // A holder that was shown keeps its safe area for a while.
            let edges = showing ? holder.safeAreaInsets : NSEdgeInsets()
            holder.setFrameSize(NSSize(width: size.width + edges.left + edges.right, height: size.height + edges.top + edges.bottom))
            holder.placePage()
            page.place()
            if showing { presenter.resize(size) }
        }
        if showing { presenter.setBehavior(behavior) }
        guard canShow, let anchor, !showing else { return }
        showing = true
        shownAnchor = anchor
        shownWindow = targetWindow
        holder.windowHost = owner
        holder.trackPointer(true)
        presenter.show(anchor: anchor, edge: node.popoverEdge(for: anchor), holder: holder,
                       animates: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                       behavior: behavior)
    }

    func retire(host: Host? = nil) {
        alive = false
        dismissalID = nil
        if let holder, host?.deferTokenDetach(in: holder, { self.detach() }) == true { return }
        detach()
    }

    private func detach() {
        close()
        unhold()
    }

    /// The page still has it, and its window is hidden.
    func leaveScreen() { close() }

    private func close() {
        guard showing else { return }
        dismissalID = nil
        showing = false
        shownAnchor = nil
        shownWindow = nil
        if let content = node.popoverContent { holder?.windowHost?.leaveHover(content) }
        holder?.windowHost = nil
        holder?.trackPointer(false)
        presenter.close()
        // The next popover opens with the size of the content alone.
        content?.setFrameSize(size)
        content?.placePage()
    }

    private func unhold() {
        page?.removeFromSuperview()
        page?.document.hold(nil, nil)
        page = nil
        child?.removeFromSuperview()
        child = nil
        content = nil
    }
}

@MainActor
private final class PopoverContentView: ContentView {
    var fill: String? { didSet { if fill != oldValue { needsDisplay = true } } }
    weak var page: PageView?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let fill else { return }
        WindowFill.color(fill).setFill()
        NSBezierPath(rect: bounds).fill()
    }

    func placePage() {
        if let page, page.frame != safeAreaRect { page.frame = safeAreaRect }
    }

    override func layout() {
        placePage()
        super.layout()
    }

    // AppKit owns the native popover window. Its content view is our end
    // of the responder chain for keys that the popover's controls decline.
    override func keyDown(with event: NSEvent) {
        if windowHost?.hearAfterResponder(event) == true { return }
        super.keyDown(with: event)
    }

    /// An input method has the keys while it composes text.
    private var composing: Bool { (window?.firstResponder as? NSTextView)?.hasMarkedText() == true }

    override func cancelOperation(_ sender: Any?) {
        if composing { return }
        if windowHost?.hearAfterResponder(NSApp?.currentEvent) == true { return }
        super.cancelOperation(sender)
    }

    override func doCommand(by selector: Selector) {
        if !responds(to: selector), !composing, windowHost?.hearAfterResponder(NSApp?.currentEvent) == true { return }
        super.doCommand(by: selector)
    }
}
