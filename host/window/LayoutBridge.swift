import AppKit
import HostCore
import HostObserve

// The bridge between AppKit and the layout rules (LayoutRules.swift). Each
// node with a view has a `LayoutItem`. AppKit answers for single controls,
// and the views below a page get the frames that the rules work out.

/// What gives a page of items its size: a window's page, a popover, a list
/// cell, a tile or a status bar.
@MainActor
protocol LayoutRegion: NSView {
    /// Where the page's controls were measured.
    var measuredIn: LayoutEnvironment? { get set }
    /// The page's answer changed. Place it again, in a new size if needed.
    func layoutChanged(_ root: LayoutItem)
}

/// A leaf that knows its own size better than its AppKit class does.
@MainActor
protocol LayoutMeasuring: NSView {
    func layoutAnswer(width: Double?) -> LayoutAnswer
}

/// What AppKit's answer for a control depends on besides the control. It is
/// the same in every appearance.
struct LayoutEnvironment: Equatable {
    let scale: CGFloat
    let direction: NSUserInterfaceLayoutDirection

    @MainActor
    init(_ view: NSView) {
        scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        direction = view.userInterfaceLayoutDirection
    }
}

extension LayoutRegion {
    /// Ask every control again if this region joined a window that differs
    /// from where they were measured, or if its window changed.
    func checkEnvironment(_ item: LayoutItem?) {
        guard window != nil, let item else { return }
        let now = LayoutEnvironment(self), before = measuredIn
        measuredIn = now
        guard let before, before != now else { return }
        item.forgetAll()
        (window?.contentView as? ContentView)?.windowHost?.layoutAsked(item)
    }
}

/// A scroll view that places its content in the room inside its scroll bars.
/// A bar can take some of that room, and it comes and goes with the content.
@MainActor
class RoomScrollView: NSScrollView {
    /// Places the content again when the room changed by itself, such as with
    /// another style of scroll bar.
    var onRoom: (() -> Void)?
    /// The room that the content was last placed in.
    private var placedIn: NSSize?
    private var settling = false

    var room: NSSize {
        let size = contentView.bounds.size, insets = contentView.contentInsets
        return NSSize(width: size.width - insets.left - insets.right, height: size.height - insets.top - insets.bottom)
    }

    /// Run `place` until the scroll bars leave the room as it was. Each of the
    /// two bars can come once.
    func settle(_ place: () -> Void) {
        let outer = settling
        settling = true
        defer { settling = outer }
        for _ in 0..<3 {
            let before = room, size = documentView?.frame.size
            placedIn = before
            place()
            if documentView?.frame.size != size { tile() }
            if room == before { break }
        }
    }

    override func tile() {
        super.tile()
        if !settling, let placedIn, placedIn != room { onRoom?() }
    }
}

extension LayoutBound {
    /// A side's `Length` attribute.
    @MainActor
    init(_ word: String?, _ side: String) {
        self.init()
        guard let word else { return }
        let parts = word.split(separator: ":").map(String.init)
        func points(_ index: Int) -> Double { Double(Host.points(parts[index], side)) }
        switch (parts.first ?? "", parts.count) {
        case ("auto", 1): break
        case ("fill", 1): fills = true
        case ("fill-at-least", 2): fills = true; least = points(1)
        case ("fixed", 2): exact = points(1)
        case ("at-least", 2): least = points(1)
        case ("at-most", 2): most = points(1)
        case ("between", 3): least = points(1); most = points(2)
        default: fatal("\(side) \(word) is not in the grammar")
        }
    }
}

extension LayoutInsets {
    @MainActor
    init(_ word: String?, usual: String = "0 0 0 0") {
        let e = Host.insets(word ?? usual)
        self.init(top: Double(e.top), leading: Double(e.left), bottom: Double(e.bottom), trailing: Double(e.right))
    }
}

extension NSView {
    /// Hold exactly `views`, in this order, which is also the order VoiceOver
    /// reads. A view that stays is never detached, so it keeps its focus and
    /// its open field editor.
    func holdSubviews(_ views: [NSView]) {
        let current = subviews
        if current.elementsEqual(views, by: ===) { return }
        let wanted = Set(views.map(ObjectIdentifier.init))
        var held = Set<ObjectIdentifier>()
        for view in current {
            if wanted.contains(ObjectIdentifier(view)) { held.insert(ObjectIdentifier(view)) } else { view.removeFromSuperview() }
        }
        orderSubviews(as: views.filter { held.contains(ObjectIdentifier($0)) })
        var previous: NSView?
        for view in views {
            if !held.contains(ObjectIdentifier(view)) {
                if let previous { addSubview(view, positioned: .above, relativeTo: previous) }
                else { addSubview(view, positioned: .below, relativeTo: subviews.first) }
            }
            previous = view
        }
    }
}

extension Host {
    // MARK: Items

    /// The item of a new view: a leaf that asks AppKit, until its kind gives
    /// it other content.
    func makeItem(for n: Node, _ view: NSView) -> LayoutItem {
        let item = LayoutItem(.leaf { [weak self, weak view] width in
            guard let self, let view else { return LayoutAnswer() }
            return self.ask(view, width: width)
        })
        item.view = view
        if let label = view as? Label { item.lineHeight = { [weak label] in label?.lineHeight ?? 0 } }
        item.growsTaller = !(view is NSControl)
        item.hidden = view.isHidden
        return item
    }

    /// AppKit's answer for one control, or the control's own.
    private func ask(_ view: NSView, width: Double?) -> LayoutAnswer {
        let window = (view.window?.contentView as? ContentView)?.windowHost ?? byView[ObjectIdentifier(view)].flatMap(window(of:))
        var answer: LayoutAnswer
        if let view = view as? any LayoutMeasuring {
            if LayoutCounts.installed { window?.work.viewMeasure += 1 }
            answer = view.layoutAnswer(width: width)
        } else {
            var size = view.intrinsicContentSize
            if size.height == NSView.noIntrinsicMetric {
                let fit = view.measuredFit(for: window)
                size.height = fit.height
                // What a text area asks for across is only its border.
                if size.width == NSView.noIntrinsicMetric, !(view is NSScrollView) { size.width = fit.width }
            } else if LayoutCounts.installed {
                window?.work.viewMeasure += 1
            }
            answer = LayoutAnswer(width: max(0, Double(size.width.rounded(.up))), height: Double(size.height.rounded(.up)))
            answer.takesWidth = size.width == NSView.noIntrinsicMetric
        }
        answer.leastHeight = answer.height
        if view is NSControl {
            let first = Double(view.firstBaselineOffsetFromTop), last = Double(view.lastBaselineOffsetFromBottom)
            if first > 0, first <= answer.height { answer.baseline = first }
            if last > 0, last < answer.height { answer.lastBaseline = answer.height - last }
        }
        return answer
    }

    /// The item and view a child takes part with, or nil for one that has none.
    /// Bare text gets a label.
    func layoutChild(_ child: Node) -> (view: NSView, item: LayoutItem)? {
        switch child.kind {
        case .comment: return nil
        case .element:
            guard let shown = shownNode(child), let view = shown.view, let item = shown.item else { return nil }
            return (view, item)
        case .text:
            if child.text.isEmpty { return nil }
            if child.view == nil {
                let label = Label(labelWithString: "")
                setOverflow(label, "truncate-tail")
                child.view = label
                child.item = makeItem(for: child, label)
                window(of: child)?.work.viewCreate += 1
            }
            guard let label = child.view as? Label, let item = child.item else { return nil }
            if label.show(child.text) { resized.append(item) }
            return (label, item)
        }
    }

    /// Make `owner`'s container hold these children, in `view`.
    func hold(_ children: [(view: NSView, item: LayoutItem)], in view: NSView, of owner: LayoutItem) {
        controlWindow(of: view).work.arrange += 1
        for child in children where child.view.superview !== view {
            // It was placed in another container, or has a frame of its own.
            child.item.changedInside()
            settle(child.view, child.item)
            if LayoutEnvironment(child.view) != LayoutEnvironment(view) { resized.append(child.item) }
        }
        if holds == nil { view.holdSubviews(children.map(\.view)) } else { holds?.append((view, children.map(\.view))) }
        let items = children.map(\.item)
        if !owner.children.elementsEqual(items, by: ===) { owner.hold(items) }
        resized.append(owner)
    }

    /// Refresh containers, and fill them once all are known, the outermost
    /// first. AppKit goes through everything inside a view that gets a
    /// parent, and for each view up through all of its parents, so a page
    /// built from the inside out would cost its depth twice over. `arrange`
    /// does the work for the window it belongs to.
    func holdingOutermostFirst(_ arrange: (WindowHost, () -> Void) -> Void, _ refresh: () -> Void) {
        let outer = holds
        holds = []
        refresh()
        let all = holds ?? []
        holds = outer
        for (view, children) in all.reversed() {
            arrange(controlWindow(of: view)) { view.holdSubviews(children) }
        }
    }

    /// Give a new control its size and first layout before it joins its
    /// container. AppKit adds the control's inner views then, and orders them
    /// against every view drawn after it.
    private func settle(_ view: NSView, _ item: LayoutItem) {
        guard view.superview == nil, view is NSTextField else { return }
        let answer = item.measure()
        view.setFrameSize(NSSize(width: answer.width, height: answer.height))
        view.layoutSubtreeIfNeeded()
    }

    private func controlWindow(of view: NSView) -> WindowHost {
        byView[ObjectIdentifier(view)].map(controlWindow(of:)) ?? primaryWindow
    }

    /// The one place where a node reports that its own size can have changed.
    func sizeChanged(_ n: Node) {
        guard let item = n.item else { return }
        resized.append(item)
        if !realizing { window(of: n)?.relayout = true }
    }

    /// AppKit asks for a new size outside a turn, such as while the user
    /// types. The layout follows once, after the event.
    func sizeAsked(_ n: Node) {
        guard !layingOut, n.item != nil else { return }
        sizeChanged(n)
        layoutLater()
    }

    /// Lay out what changed outside a turn.
    func layoutLater() {
        guard !turnQueue.applying, !sizePosted else { return }
        sizePosted = true
        post { [weak self] in
            guard let self else { return }
            self.sizePosted = false
            if !self.resized.isEmpty { self.syncWindows() }
        }
    }

    /// A length, `squeeze` or visibility matters to the container even when
    /// the view's own answer stays the same.
    func placeChanged(_ item: LayoutItem) {
        resized.append(item)
        if let parent = item.parent { resized.append(parent) }
    }

    /// A scroll area, or a list whose rows AppKit draws. It asks its window
    /// for an opening size once. `rule` gives its rule, now and after each
    /// change.
    func layoutViewport(_ n: Node, _ item: LayoutItem, _ rule: ((Box) -> LayoutViewport)? = nil) {
        guard let box = n.view as? Box else { return }
        let rule = rule ?? { LayoutViewport(scrollsAcross: true, openingHeight: $0.openingHeight, settled: $0.settled) }
        item.growsDown = true
        item.squeeze = .scroll
        item.content = .container(rule(box))
        opened.append(box)
        box.onRule = { [weak self, weak n, weak box, weak item] in
            guard let self, let n, let box, let item else { return }
            item.content = .container(rule(box))
            self.sizeChanged(n)
        }
    }

    // MARK: Changes

    /// Measure what changed, and place again what moved.
    func layoutResized() {
        let outer = layingOut
        layingOut = true
        defer { layingOut = outer }
        while !resized.isEmpty {
            let items = resized
            resized.removeAll(keepingCapacity: true)
            for item in LayoutItem.changed(items) {
                if item.parent == nil, let region = item.region as? any LayoutRegion {
                    region.layoutChanged(item)
                } else {
                    item.placeAgain(Self.applyFrame)
                }
            }
        }
    }

    /// Give a view the frame that the rules worked out, if it has another.
    static func applyFrame(_ item: LayoutItem) {
        guard let view = item.view as? NSView, view.superview != nil else { return }
        let frame = view.frame(forAlignmentRect: NSRect(x: item.frame.x, y: item.frame.y, width: item.frame.width, height: item.frame.height))
        if view.frame != frame { view.frame = frame }
        if item.overflow != nil {
            if !view.clipsToBounds {
                view.clipsToBounds = true
                item.cropped = true
            }
            if !item.isListed {
                item.isListed = true
                overflowed.append(WeakItem(item: item))
            }
        } else if item.cropped {
            view.clipsToBounds = false
            item.cropped = false
        }
    }

    struct WeakItem { weak var item: LayoutItem? }
    /// The views placed since the last pass whose content needs more than
    /// their own length. Some fit again once the window has its size.
    static var overflowed: [WeakItem] = []

    /// Tell the author once for each path whose content is cut off.
    func reportOverflow() {
        guard !Self.overflowed.isEmpty else { return }
        let items = Self.overflowed
        Self.overflowed = []
        for case let item? in items.map(\.item) { item.isListed = false }
        guard Observe.current != nil || WorkSentry.current != nil else { return }
        for case let item? in items.map(\.item) {
            guard let overflow = item.overflow, let view = item.view as? NSView, let node = byView[ObjectIdentifier(view)],
                  let path = SyncChanges.path(to: node) else { continue }
            let side = overflow.down ? "height" : "width"
            guard toldOverflow.insert(path + " " + side).inserted else { continue }
            func points(_ value: Double) -> String { String(Int(value.rounded(.up))) }
            let line = "The content of \(path) is cut off: it needs \(points(overflow.needs)) points of \(side) and has \(points(overflow.has))."
            Observe.current?.log("notice", line)
            WorkSentry.current?.tell(line)
        }
    }
}

extension LayoutItem {
    /// Place a whole page in `size`, from the view that shows it.
    func place(in size: NSSize, of view: NSView) {
        let scale = Double(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        place(LayoutFrame(width: Double(size.width), height: Double(size.height)), scale: scale,
              mirrored: view.userInterfaceLayoutDirection == .rightToLeft, visit: Host.applyFrame)
        // A change can be inside a page that keeps its size.
        placeAgain(Host.applyFrame)
    }
}

/// A flipped view that holds one page of items and gives it the view's size.
@MainActor
class RegionView: NSView, LayoutRegion {
    private(set) var item: LayoutItem?
    var measuredIn: LayoutEnvironment?
    /// Whether the size stays the same, whatever the page needs.
    var isFixed: Bool { false }
    /// Runs when the page asks for another size.
    var onChange: (() -> Void)?

    nonisolated override var isFlipped: Bool { true }

    func hold(_ view: NSView?, _ item: LayoutItem?) {
        guard self.item !== item || view?.superview !== self else { return }
        self.item?.region = nil
        self.item?.regionIsFixed = false
        self.item = item
        item?.region = self
        item?.regionIsFixed = isFixed
        measuredIn = LayoutEnvironment(self)
        holdSubviews(view.map { [$0] } ?? [])
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        checkEnvironment(item)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        checkEnvironment(item)
    }

    func layoutChanged(_ root: LayoutItem) {
        if let onChange { onChange() } else { place() }
    }

    override func layout() {
        super.layout()
        place()
    }

    func place() {
        guard let item, bounds.width > 0, bounds.height > 0 else { return }
        item.place(in: NSSize(width: item.width.clamp(Double(bounds.width)), height: item.height.clamp(Double(bounds.height))), of: self)
    }
}

/// The page of a window, a sheet or a popover: a region that is at least as
/// large as its content needs, and scrolls where the window has less room.
@MainActor
final class PageView: RoomScrollView {
    let document = RegionView()

    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        documentView = document
        onRoom = { [weak self] in self?.place() }
    }

    required init?(coder: NSCoder) { fatal("PageView is not archived") }

    /// The width in which nothing is cut short and no text wraps.
    var naturalWidth: CGFloat { CGFloat(document.item?.measure().width ?? 0) }

    /// What the content asks for in `width`, or in its own.
    func fit(width: Double? = nil) -> NSSize {
        guard let item = document.item else { return .zero }
        let own = item.measure().firmWide
        let wide = max(own, width.map(item.width.clamp) ?? 0)
        return NSSize(width: own, height: item.measure(wide).firmTall)
    }

    func place() {
        guard let item = document.item, frame.width > 0, frame.height > 0 else { return }
        settle {
            let width = max(Double(room.width), item.measure().firmWide)
            let size = NSSize(width: width, height: max(Double(room.height), item.measure(item.width.clamp(width)).firmTall))
            if document.frame.size != size { document.setFrameSize(size) }
        }
        document.place()
    }

    override func layout() {
        super.layout()
        place()
    }
}

/// A list's cell. AppKit asks for the row's height through one constraint,
/// a minimum, because every cell of a row is as tall as the tallest.
@MainActor
class RegionCell: NSTableCellView, LayoutRegion {
    private(set) var item: LayoutItem?
    var measuredIn: LayoutEnvironment?
    private var alignment = NSTextAlignment.natural
    private lazy var tall = heightAnchor.constraint(greaterThanOrEqualToConstant: 16)
    private static let inset = 4.0

    nonisolated override var isFlipped: Bool { true }

    /// `width` is the column's, for a cell that AppKit has not sized yet.
    func hold(_ view: NSView, _ item: LayoutItem, alignment: NSTextAlignment, width: CGFloat) {
        self.item?.region = nil
        self.item = item
        self.alignment = alignment
        item.region = self
        measuredIn = LayoutEnvironment(self)
        if frame.width == 0 { setFrameSize(NSSize(width: width, height: frame.height)) }
        holdSubviews([view])
        fit()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        checkEnvironment(item)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        checkEnvironment(item)
    }

    func release() {
        item?.region = nil
        item = nil
        holdSubviews([])
        tall.isActive = false
    }

    /// The height of the content at the cell's width.
    var contentHeight: Double {
        guard let item else { return 0 }
        return item.measure(contentWidth(item)).height + 2 * Self.inset
    }

    private func contentWidth(_ item: LayoutItem) -> Double {
        let room = max(0, Double(bounds.width) - 2 * Self.inset)
        return alignment == .natural ? item.width.clamp(room) : item.measure(offered: room).width
    }

    private func fit() {
        let height = CGFloat(contentHeight)
        if tall.constant != height { tall.constant = height }
        if !tall.isActive { tall.isActive = true }
    }

    func layoutChanged(_ root: LayoutItem) {
        fit()
        place()
    }

    override func layout() {
        super.layout()
        if item != nil { fit() }
        place()
    }

    private func place() {
        guard let item, bounds.width > 0, bounds.height > 0 else { return }
        let width = contentWidth(item), room = Double(bounds.width) - 2 * Self.inset
        let mirrored = userInterfaceLayoutDirection == .rightToLeft
        let slack = max(0, room - width)
        let before: Double = switch alignment {
        case .left: mirrored ? slack : 0
        case .right: mirrored ? 0 : slack
        case .center: slack / 2
        default: 0
        }
        let height = item.height.clamp(max(0, Double(bounds.height) - 2 * Self.inset))
        item.place(LayoutFrame(x: Self.inset + before, y: Self.inset, width: width, height: height),
                   scale: Double(window?.backingScaleFactor ?? 2), mirrored: mirrored, visit: Host.applyFrame)
        item.placeAgain(Host.applyFrame)
    }
}
