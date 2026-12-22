import AppKit
import HostCore

/// The layout is computed in reading order from the leading edge. A native
/// view mirrors the frames when the window reads right to left.
struct FlowLayout {
    enum Alignment: String {
        case leading, center, trailing

        var fraction: Double {
            switch self {
            case .leading: return 0
            case .center: return 0.5
            case .trailing: return 1
            }
        }
    }

    enum Mode {
        case wrap(Alignment)
        case fixedColumns(Int)
        case autoFill(Double)
    }

    struct Padding {
        var top = 0.0
        var leading = 0.0
        var bottom = 0.0
        var trailing = 0.0
    }

    struct Metrics {
        var mode: Mode
        var spacingX = 8.0
        var spacingY = 8.0
        var padding = Padding()

        /// The second argument of `measure` is the assigned width, or nil
        /// when looking up a wrap child's natural size. The third argument
        /// is the inner width, which a child with no natural width may use.
        func place(width: Double, count: Int, measure: (Int, Double?, Double) -> NSSize) -> FlowLayout {
            let innerWidth = max(0, width - padding.leading - padding.trailing)
            let leading = min(width, padding.leading)
            let columns: Int
            let alignment: Alignment
            switch mode {
            case let .wrap(align):
                columns = 0
                alignment = align
            case let .fixedColumns(count):
                columns = count
                alignment = .leading
            case let .autoFill(minWidth):
                let fit = ((innerWidth + spacingX) / (minWidth + spacingX)).rounded(.down)
                columns = max(1, Int(exactly: fit) ?? Int.max)
                alignment = .leading
            }
            let columnWidth = columns == 0 ? 0 : max(0, (innerWidth - Double(columns - 1) * spacingX) / Double(columns))

            var result = FlowLayout(columns: columns)
            result.frames.reserveCapacity(count)
            var start = 0
            var y = Double(padding.top)
            var lineWidth = 0.0
            var lineHeight = 0.0

            func finishLine(_ end: Int) {
                let offset = leading + (innerWidth - lineWidth) * alignment.fraction
                if offset != 0 {
                    for i in start..<end { result.frames[i].origin.x += offset }
                }
                result.lines.append(start..<end)
                start = end
                y += lineHeight + spacingY
                lineWidth = 0
                lineHeight = 0
            }

            for i in 0..<count {
                let size = measure(i, columns == 0 ? nil : columnWidth, innerWidth)
                let tooWide = columns == 0 && size.width > innerWidth
                let childWidth = columns == 0 ? min(size.width, innerWidth) : columnWidth
                if i > start, columns == 0, tooWide || lineWidth + spacingX + childWidth > innerWidth {
                    finishLine(i)
                }
                let fromLeading = i > start ? min(innerWidth, lineWidth + spacingX) : 0
                let assigned = tooWide ? measure(i, innerWidth, innerWidth) : size
                let height = max(0, assigned.height)
                result.frames.append(NSRect(x: fromLeading, y: y, width: childWidth, height: height))
                lineWidth = fromLeading + childWidth
                lineHeight = max(lineHeight, height)
                if tooWide || (columns > 0 && i - start + 1 == columns) { finishLine(i + 1) }
            }
            if start < count { finishLine(count) }
            result.height = y + padding.bottom - (count == 0 ? 0 : spacingY)
            return result
        }
    }

    var columns = 0
    var height = 0.0
    var frames: [NSRect] = []
    var lines: [Range<Int>] = []

    /// Last row and then last item starting at or before the pointer.
    func child(at point: NSPoint, fromRight: Bool, width: Double) -> Int? {
        let line = upperBound(0..<lines.count) { frames[lines[$0].lowerBound].origin.y <= point.y } - 1
        guard line >= 0 else { return nil }
        let items = lines[line]
        let x = fromRight ? width - point.x : point.x
        let i = upperBound(items) { fromRight ? frames[$0].origin.x < x : frames[$0].origin.x <= x } - 1
        guard i >= items.lowerBound else { return nil }
        let frame = frames[i]
        let endX = frame.origin.x + frame.width
        let spansX = fromRight ? x <= endX : x < endX
        return spansX && point.y < frame.origin.y + frame.height ? i : nil
    }

    private func upperBound(_ range: Range<Int>, while earlier: (Int) -> Bool) -> Int {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let mid = low + (high - low) / 2
            if earlier(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// Both flows retain their child views as the window resizes. Only the
/// outer view advertises an intrinsic height to its parent.
@MainActor
final class Flow: NSView {
    /// A container can require more space than its cell, for example a box
    /// whose child has a fixed width. Keep its required constraints intact
    /// and clip at the cell's edges.
    @MainActor
    final class Clip: NSView {
        init(_ view: NSView) {
            super.init(frame: .zero)
            clipsToBounds = true
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let trailing = trailingAnchor.constraint(equalTo: view.trailingAnchor)
            let bottom = bottomAnchor.constraint(equalTo: view.bottomAnchor)
            trailing.priority = .init(999)
            bottom.priority = .init(999)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor), trailing, bottom,
            ])
        }

        required init?(coder: NSCoder) { fatal("A flow cell is not archived") }
    }

    /// An intrinsic control can keep solving its own layout. Hold its two
    /// dimensions at the values the flow places, without translating its
    /// autoresizing mask into position and size constraints.
    @MainActor
    private final class FixedSize {
        let width: NSLayoutConstraint
        let height: NSLayoutConstraint

        init(_ view: NSView) {
            width = view.widthAnchor.constraint(equalToConstant: 0)
            height = view.heightAnchor.constraint(equalToConstant: 0)
        }

        func place(_ frame: NSRect, of view: NSView) {
            let alignment = view.alignmentRect(forFrame: frame)
            width.constant = alignment.width
            height.constant = alignment.height
            if !width.isActive { NSLayoutConstraint.activate([width, height]) }
        }

        func release() {
            NSLayoutConstraint.deactivate([width, height])
        }
    }

    struct Child {
        let view: NSView
        let width: Double?
        let height: Double?
        let sizes: [String: NSLayoutConstraint]
        var fillsWidth = false
        var clip: Clip?

        var placedView: NSView { clip ?? view }
        var fixed: Bool { width != nil && height != nil }

        @MainActor
        func measure(at proposedWidth: Double?, in availableWidth: Double) -> NSSize {
            if let width, let height { return NSSize(width: width, height: height) }
            let assignedWidth: Double?
            if proposedWidth == nil, width == nil, fillsWidth || view is Flow || (view as? Label)?.wraps == true {
                // Wrapping labels and nested flows have no intrinsic width.
                // Give them the line's width (subject to their upper bound)
                // before asking for their height.
                let limit = sizes["width-most"].map { Double($0.constant) } ?? availableWidth
                assignedWidth = min(availableWidth, limit)
            } else {
                assignedWidth = proposedWidth
            }
            if let nested = view as? Flow, let width = assignedWidth ?? width {
                return NSSize(width: width, height: height ?? nested.measure(at: width).height)
            }
            // Ask Auto Layout for the child's minimum fitting size. Grid
            // columns, and a clamped wrap child, supply the width for this
            // measurement in place of any natural width bounds.
            var constraints: [NSLayoutConstraint] = []
            for (name, constraint) in sizes where name != "fill" {
                if assignedWidth == nil || !name.hasPrefix("width-") { constraints.append(constraint) }
            }
            // The cell owns the child's declared size. A container's
            // internal constraints may require more space than that size.
            let preferredSizes = clip == nil ? [] : constraints.filter { $0.priority == .required }
            for constraint in preferredSizes { constraint.priority = .init(999) }
            if let assignedWidth {
                // The flow places a frame, and a constraint sizes the part of it that aligns.
                let frame = NSRect(x: 0, y: 0, width: assignedWidth, height: 0)
                let preferred = view.widthAnchor.constraint(equalToConstant: view.alignmentRect(forFrame: frame).width)
                if clip != nil { preferred.priority = .init(999) }
                constraints.append(preferred)
            }
            NSLayoutConstraint.activate(constraints)
            defer {
                NSLayoutConstraint.deactivate(constraints)
                for constraint in preferredSizes { constraint.priority = .required }
            }
            if let width = assignedWidth ?? width {
                placedView.frame.size.width = width
                (view as? Label)?.prepareWrapping(width: width)
                // A nested label or flow needs its share of this width before
                // it can report the height of the child's contents.
                placedView.layoutSubtreeIfNeeded()
            }
            let size = view.measuredFit(for: (view.window?.contentView as? ContentView)?.windowHost)
            let widest = sizes["width-most"]?.constant ?? size.width
            let tallest = sizes["height-most"]?.constant ?? size.height
            return NSSize(width: assignedWidth ?? width ?? min(size.width, widest),
                          height: height ?? min(size.height, tallest))
        }
    }

    var metrics: FlowLayout.Metrics { didSet { remeasure() } }
    private(set) var placement = FlowLayout()
    private var children: [Child] = []
    private var fixedSizes: [ObjectIdentifier: FixedSize] = [:]
    private var measuredWidth: Double?
    private var fromRight: Bool { userInterfaceLayoutDirection == .rightToLeft }

    init(_ mode: FlowLayout.Mode) {
        metrics = FlowLayout.Metrics(mode: mode)
        super.init(frame: .zero)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatal("Flow is not archived") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: placement.height)
    }

    func remeasure() {
        measuredWidth = nil
        needsLayout = true
    }

    func frame(of view: NSView) -> NSRect? {
        if view.superview === self { return view.frame }
        if let clip = view.superview as? Clip, clip.superview === self { return clip.frame }
        return nil
    }

    func hold(_ next: [Child]) {
        var next = next
        var sizes: [ObjectIdentifier: FixedSize] = [:]
        for i in next.indices {
            let view = next[i].view
            if let clip = view.superview as? Clip, clip.superview === self {
                next[i].clip = clip
            } else if needsClip(view) {
                next[i].clip = Clip(view)
            }
            let placed = next[i].placedView
            placed.translatesAutoresizingMaskIntoConstraints = !next[i].fixed
            if next[i].fixed, needsFixedSize(next[i]) {
                let id = ObjectIdentifier(placed)
                sizes[id] = fixedSizes.removeValue(forKey: id) ?? FixedSize(placed)
            }
        }
        for size in fixedSizes.values { size.release() }
        fixedSizes = sizes
        let views = next.map { $0.placedView }
        if children.isEmpty {
            for view in views { addSubview(view) }
        } else if views != children.map({ $0.placedView }) {
            let keep = Set(views.map(ObjectIdentifier.init))
            for child in children {
                let placed = child.placedView
                if placed.superview === self && !keep.contains(ObjectIdentifier(placed)) { placed.removeFromSuperview() }
            }
            // Keep views that are still here attached, including any
            // active field editor, while ordering children for accessibility.
            let current = subviews
            var old = 0
            var previous: NSView?
            for view in views {
                if old < current.count, current[old] === view {
                    old += 1
                } else {
                    addSubview(view, positioned: previous == nil ? .below : .above, relativeTo: previous ?? subviews.first)
                }
                previous = view
            }
        }
        children = next
        remeasure()
    }

    private func needsClip(_ view: NSView) -> Bool {
        switch view {
        // AppKit can add private subviews to controls after their first
        // layout. The flow still places the control directly.
        case is NSControl, is Flow: return false
        case let stack as Stack: return !stack.framed
        // An overlay can gain constrained children after it is placed.
        case is Overlay: return true
        case let surface as Surface: return surface.child != nil
        default: return !view.subviews.isEmpty
        }
    }

    private func needsFixedSize(_ child: Child) -> Bool {
        if child.clip != nil { return true }
        if child.view is Surface || (child.view as? Stack)?.framed == true { return false }
        let natural = child.view.intrinsicContentSize
        return natural.width != NSView.noIntrinsicMetric || natural.height != NSView.noIntrinsicMetric
    }

    private func measure(at width: Double) -> FlowLayout {
        metrics.place(width: width, count: children.count) { index, assignedWidth, availableWidth in
            children[index].measure(at: assignedWidth, in: availableWidth)
        }
    }

    override func layout() {
        super.layout()
        let width = Double(bounds.width)
        let right = fromRight
        if measuredWidth != width {
            let next = measure(at: width)
            let changedHeight = placement.height != next.height
            placement = next
            measuredWidth = width
            if changedHeight { invalidateIntrinsicContentSize() }
        }
        for (i, child) in children.enumerated() {
            var frame = placement.frames[i]
            if right { frame.origin.x = bounds.width - frame.origin.x - frame.width }
            let view = child.placedView
            if !fixedSizes.isEmpty { fixedSizes[ObjectIdentifier(view)]?.place(frame, of: view) }
            view.frame = frame
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard local.x >= 0, local.x < bounds.width, local.y >= 0, local.y < bounds.height else { return nil }
        if let index = placement.child(at: local, fromRight: fromRight, width: bounds.width),
           children.indices.contains(index), let hit = children[index].placedView.hitTest(local) { return hit }
        return self
    }
}

extension Host {
    func configure(_ flow: Flow, _ n: Node) {
        let mode: FlowLayout.Mode
        if n.name == "ui-wrap" {
            let align = n.attrs["align"] ?? "leading"
            guard let value = FlowLayout.Alignment(rawValue: align) else {
                fatal("ui-wrap: align \(align) is not leading, center or trailing")
            }
            mode = .wrap(value)
        } else {
            let word = n.attrs["columns"] ?? "auto-fill:220"
            let parts = word.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[1].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let count = UInt32(parts[1]), count > 0 else {
                fatal("ui-grid: columns \(word) must give a positive count or minimum width")
            }
            switch parts[0] {
            case "fixed": mode = .fixedColumns(Int(count))
            case "auto-fill": mode = .autoFill(Double(count))
            default: fatal("ui-grid: columns \(word) is not fixed or auto-fill")
            }
        }
        let padding = Host.insets(n.attrs["padding"] ?? "0 0 0 0")
        flow.metrics = FlowLayout.Metrics(
            mode: mode,
            spacingX: Double(Host.points(n.attrs["spacing-x"] ?? "8", "spacing-x")),
            spacingY: Double(Host.points(n.attrs["spacing-y"] ?? "8", "spacing-y")),
            padding: .init(top: padding.top, leading: padding.left, bottom: padding.bottom, trailing: padding.right))
    }

    func arrange(_ flow: Flow, _ owner: Node) {
        controlWindow(of: owner).work.arrange += 1
        var children: [Flow.Child] = []
        for child in owner.children {
            guard let shown = shownNode(child), let view = shown.view, !view.isHidden else { continue }
            let id = ObjectIdentifier(view)
            if framedViews.insert(id).inserted {
                for (_, constraint) in constraints[id] ?? [:] { constraint.isActive = false }
                view.autoresizingMask = []
            }
            let width = Host.fixed(shown.attrs["width"])
            let height = Host.fixed(shown.attrs["height"])
            children.append(Flow.Child(view: view, width: width, height: height, sizes: constraints[id] ?? [:],
                                       fillsWidth: shown.attrs["width"]?.hasPrefix("fill") == true))
        }
        flow.hold(children)
    }

    func remeasureFlows(above node: Node) {
        var parent = node.parent
        while let n = parent {
            (n.view as? Flow)?.remeasure()
            parent = n.parent
        }
    }
}
