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
    /// Where the page's controls were measured, or nil outside a window.
    var measuredIn: LayoutEnvironment? { get set }
    /// Some controls have another answer now, which the page has not asked for.
    func layoutForgotten(_ root: LayoutItem)
    /// The page's answer changed. Place it again, in a new size if needed.
    func layoutChanged(_ root: LayoutItem)
}

/// A leaf that knows its own size better than its AppKit class does.
@MainActor
protocol LayoutMeasuring: NSView {
    /// Whether the answer is made of AppKit's own, so that the window counts.
    var asksWindow: Bool { get }
    func layoutAnswer(width: Double?) -> LayoutAnswer
}

extension LayoutMeasuring {
    var asksWindow: Bool { false }
}

/// What AppKit's answer for a control depends on besides the control. It is
/// the same in every appearance.
struct LayoutEnvironment: Equatable {
    let scale: CGFloat
    let direction: NSUserInterfaceLayoutDirection

    /// Nil outside a window.
    @MainActor
    init?(_ view: NSView) {
        guard let window = view.window else { return nil }
        scale = window.backingScaleFactor
        direction = view.userInterfaceLayoutDirection
    }
}

extension LayoutRegion {
    /// Ask every control again if this region joined a window that differs
    /// from where they were measured, or if its window changed. In its first
    /// window, ask only those whose answer differs outside one.
    func checkEnvironment(_ item: LayoutItem?) {
        guard let now = LayoutEnvironment(self), let item else { return }
        let before = measuredIn
        measuredIn = now
        if let before {
            guard before != now else { return }
            item.forgetAll()
        } else if !item.forgetForWindow() { return }
        layoutForgotten(item)
    }

    func layoutForgotten(_ root: LayoutItem) {
        needsLayout = true
        (window?.contentView as? ContentView)?.windowHost?.layoutAsked(root)
    }
}

/// A scroll view that places its content in the room inside its scroll bars.
/// A bar can take some of that room, and it comes and goes with the content.
@MainActor
class RoomScrollView: NSScrollView {
    /// Places the content again when the room changed by itself, such as with
    /// another style of scroll bar.
    var onRoom: (() -> Void)?
    /// The room inside the bars when the content was last placed.
    private var placedIn: NSSize?
    private var settling = false
    /// What a bar that came has left, for as long as the content settles.
    private var kept = unlimited
    private static let unlimited = NSSize(width: CGFloat.infinity, height: CGFloat.infinity)

    /// The room inside the bars that AppKit shows now.
    private var inside: NSSize {
        let size = contentView.bounds.size, insets = contentView.contentInsets
        return NSSize(width: size.width - insets.left - insets.right, height: size.height - insets.top - insets.bottom)
    }

    /// The room to place the content in.
    var room: NSSize { NSSize(width: min(inside.width, kept.width), height: min(inside.height, kept.height)) }

    /// Run `place` until the scroll bars leave the room as it was. Content can
    /// need a bar only in the room without one, such as a picture that is
    /// lower when it is narrower. So once a bar has come, its room stays free
    /// even if it goes again. Each side can then grow once and shrink once.
    func settle(_ place: () -> Void) {
        guard !settling else { return place() }
        settling = true
        defer { settling = false }
        kept = Self.unlimited
        while true {
            let before = room, open = inside, size = documentView?.frame.size
            place()
            if documentView?.frame.size != size { tile() }
            if inside.width < open.width { kept.width = inside.width }
            if inside.height < open.height { kept.height = inside.height }
            if room == before { break }
        }
        placedIn = inside
    }

    override func tile() {
        super.tile()
        if !settling, let placedIn, placedIn != inside { onRoom?() }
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
        case ("fill-at-most", 2): fills = true; most = points(1)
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
        let item = LayoutItem(.leaf { _ in LayoutAnswer() })
        item.content = .leaf { [weak self, weak view, weak item] width in
            guard let self, let view, let item else { return LayoutAnswer() }
            return self.ask(view, width: width, last: item.lastLineCounts)
        }
        item.view = view
        item.asksWindow = (view as? any LayoutMeasuring)?.asksWindow ?? true
        if let label = view as? Label { item.lineHeight = { [weak label] in label?.lineHeight ?? 0 } }
        item.growsTaller = !(view is NSControl)
        item.hidden = view.isHidden
        return item
    }

    /// AppKit's answer for one control, or the control's own. Its last baseline
    /// is asked for only if it counts, because AppKit measures the control again.
    private func ask(_ view: NSView, width: Double?, last: Bool) -> LayoutAnswer {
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
        if let line = Self.barLine(view, height: answer.height) {
            answer.baseline = line
        } else if let scroll = view as? NSScrollView, let text = scroll.documentView as? NSTextView, let font = text.font {
            // A scroll view has no baseline, and the label of a text area would stand at its lower edge.
            answer.baseline = Double(scroll.contentView.frame.minY + text.textContainerInset.height + font.ascender.rounded(.up))
        } else if view is NSControl {
            let first = Double(view.firstBaselineOffsetFromTop)
            if first > 0, first <= answer.height { answer.baseline = first }
            if last {
                let below = Double(view.lastBaselineOffsetFromBottom)
                if below > 0, below < answer.height { answer.lastBaseline = answer.height - below }
            }
        }
        return answer
    }

    /// The line of text that a bar, a row of stars, a spinner or a checkbox without its title stands on. AppKit gives
    /// their lower edge, so they would stand above the words beside them. With this
    /// line their middle is that of a capital letter in the font of their size.
    private static func barLine(_ view: NSView, height: Double) -> Double? {
        let size: NSControl.ControlSize
        switch view {
        case let level as NSLevelIndicator: size = level.controlSize
        case let progress as NSProgressIndicator: size = progress.controlSize
        case let toggle as NSSwitch: size = toggle.controlSize
        case let button as InputButton where button.imagePosition == .imageOnly && button.target is CheckboxKind: size = button.controlSize
        default: return nil
        }
        return ((height + Double(NSFont.systemFont(ofSize: NSFont.systemFontSize(for: size)).capHeight)) / 2).rounded()
    }

    /// The item and view a child takes part with, or nil for one that has none.
    /// Bare text gets a label.
    func layoutChild(_ child: Node) -> (view: NSView, item: LayoutItem)? {
        switch child.kind {
        case .comment: return nil
        case .element:
            // A window places its status bar itself.
            guard child.layoutName != nil, let shown = shownNode(child), let view = shown.view, let item = shown.item else { return nil }
            return (view, item)
        case .text:
            if child.text.isEmpty { return nil }
            if child.view == nil {
                let label = Label(labelWithString: "")
                setOverflow(label, "truncate-tail")
                child.view = label
                child.item = makeItem(for: child, label)
                window(of: child)?.work.viewCreate += 1
                joinFonts(child)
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
            if let from = LayoutEnvironment(child.view), let to = LayoutEnvironment(view), from != to { resized.append(child.item) }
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
        // A control that AppKit measures can have another answer in the window.
        if view.window == nil { _ = item.forgetForWindow() }
    }

    private func controlWindow(of view: NSView) -> WindowHost {
        byView[ObjectIdentifier(view)].map(controlWindow(of:)) ?? primaryWindow
    }

    /// The one place where a node reports that its own size can have changed.
    func sizeChanged(_ n: Node) {
        guard let item = n.item else { return }
        measureAgain(item)
        // A row that AppKit asks for is placed before the next turn, and `settle`
        // measured its controls before they had their content.
        if realizing { item.forget() } else { window(of: n)?.relayout = true }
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
        measureAgain(item)
        if let parent = item.parent { measureAgain(parent) }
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
        if item.placing, let stack = view as? Stack { stack.updateHitOrder(item.children) }
        let frame = view.frame(forAlignmentRect: NSRect(x: item.frame.x, y: item.frame.y, width: item.frame.width, height: item.frame.height))
        if view.frame != frame {
            view.frame = frame
            if !frame.isEmpty, let scroll = view as? NSScrollView, scroll.enclosingScrollView != nil,
               (scroll as? RoomScrollView)?.onRoom == nil {
                scroll.tile()
            }
        }
        // A control draws inside its own frame, and only its shadow outside.
        if item.overflow != nil || item.isWiderThanCell && !(view is NSControl) {
            if !view.clipsToBounds {
                view.clipsToBounds = true
                item.cropped = true
            }
            if item.overflow != nil, !item.isListed {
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

    /// Tell the author once for each view whose content is cut off, and once
    /// for all rows of a list where the same view in the row is.
    func reportOverflow() {
        guard !Self.overflowed.isEmpty else { return }
        guard Observe.current != nil || WorkSentry.current != nil else {
            for item in Self.overflowed { item.item?.isListed = false }
            return Self.overflowed = []
        }
        for line in overflowSentences() {
            Observe.current?.log("notice", line)
            WorkSentry.current?.tell(line)
        }
    }

    func overflowSentences() -> [String] {
        let items = Self.overflowed.compactMap(\.item)
        Self.overflowed = []
        for item in items { item.isListed = false }
        var found: [(place: String, node: Node, overflow: LayoutOverflow, rows: Set<ObjectIdentifier>)] = [], known: [String: Int] = [:]
        for item in items {
            guard let overflow = item.overflow, let view = item.view as? NSView, let node = byView[ObjectIdentifier(view)],
                  overflow.down ? !node.toldOverflow.down : !node.toldOverflow.across else { continue }
            if overflow.down { node.toldOverflow.down = true } else { node.toldOverflow.across = true }
            guard let path = SyncChanges.path(to: node) else { continue }
            let place = path + (overflow.down ? " down" : " across")
            // The rows of a list are alike, and more of them come with a scroll.
            var row = node, list = node.parent
            while let above = list, !(above.view is any RowContainer) { (row, list) = (above, above.parent) }
            guard let list, let model = (list.view as? any RowContainer)?.rowModel else {
                found.append((path, node, overflow, []))
                continue
            }
            if let at = known[place], found[at].node === list { found[at].rows.insert(ObjectIdentifier(row)) }
            guard model.toldRows.insert(place).inserted else { continue }
            known[place] = found.count
            found.append((path, list, overflow, [ObjectIdentifier(row)]))
        }
        return found.compactMap { place, node, overflow, rows in
            guard let id = route(node) else { return nil }
            func points(_ value: Double) -> String { String(Int(value.rounded(.up))) }
            let what = rows.isEmpty ? "The content of node \(id) (\(place)) is cut off"
                : "The content of \(place) is cut off in \(rows.count == 1 ? "a row" : "\(rows.count) rows") of node \(id)"
            return "\(what): it needs \(points(overflow.needs)) points of \(overflow.down ? "height" : "width") and has \(points(overflow.has))."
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

    func layoutForgotten(_ root: LayoutItem) {
        needsLayout = true
        // What is inside changes nothing around a region of a fixed size.
        if !isFixed { (window?.contentView as? ContentView)?.windowHost?.layoutAsked(root) }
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

/// A list's cell. It says how high its content has to be, and gets the height
/// of the tallest cell in its row.
@MainActor
class RegionCell: NSTableCellView, LayoutRegion {
    private(set) var item: LayoutItem?
    var measuredIn: LayoutEnvironment?
    private var alignment = NSTextAlignment.natural
    /// The height that the content needs at the cell's width, or 0 before the
    /// table asked.
    private(set) var height: CGFloat = 0
    /// Hears of another height.
    var onHeight: (() -> Void)?
    /// Hears that the app changed what is in the cell, or that the cell knows its
    /// height for the first time.
    var onContent: (() -> Void)?
    /// The least height that the app gave the rows, for a cell of a named column.
    /// The content is in the middle of a row that is no higher than that.
    var leastRow: CGFloat = 0
    /// Whether AppKit draws a line under the row, which begins at the text of its cell.
    /// Without one it takes any text in the row.
    var hasLine = false
    /// Whether the table looks at this cell's height in its next layout.
    var checksHeight = false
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
        height = 0
        onHeight?()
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
        height = 0
    }

    private func contentWidth(_ item: LayoutItem) -> Double {
        let room = max(0, Double(bounds.width) - 2 * Self.inset)
        return alignment == .natural ? item.width.clamp(room) : item.measure(offered: room).width
    }

    /// Say how high the content has to be.
    func measure() {
        guard let item else { return }
        // The next window has to ask again for what is asked outside one.
        if window == nil { measuredIn = nil }
        let scale = window?.backingScaleFactor ?? 2
        let needs = ((CGFloat(item.measure(contentWidth(item)).height) + 2 * Self.inset) * scale).rounded(.up) / scale
        guard needs != height else { return }
        if height == 0 { onContent?() }
        height = needs
        onHeight?()
    }

    func layoutChanged(_ root: LayoutItem) {
        onContent?()
        measure()
        place()
    }

    /// The cell's own layout measures and places, and tells the row's height.
    func layoutForgotten(_ root: LayoutItem) { needsLayout = true }

    override func layout() {
        if hasLine, textField?.isDescendant(of: self) != true { textField = Self.firstText(in: self) }
        super.layout()
        measure()
        place()
    }

    private static func firstText(in view: NSView) -> NSTextField? {
        for child in view.subviews {
            if let found = child as? NSTextField ?? firstText(in: child) { return found }
        }
        return nil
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
        let deep = max(0, Double(bounds.height) - 2 * Self.inset)
        let isCentred = bounds.height <= leastRow && !item.height.fills
        let height = item.height.clamp(isCentred ? min(deep, Double(self.height) - 2 * Self.inset) : deep)
        let above = isCentred ? max(0, deep - height) / 2 : 0
        item.place(LayoutFrame(x: Self.inset + before, y: Self.inset + above, width: width, height: height),
                   scale: Double(window?.backingScaleFactor ?? 2), mirrored: mirrored, visit: Host.applyFrame)
        item.placeAgain(Host.applyFrame)
    }
}
