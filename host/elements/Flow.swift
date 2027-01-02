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

    /// Where a child that is lower than its line stands in it.
    enum LineAlignment: String {
        case top, center, bottom
        case firstBaseline = "first-baseline"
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
        var lineAlign = LineAlignment.top

        /// The second argument of `measure` is the assigned width, or nil
        /// when looking up a wrap child's natural size. The third argument
        /// is the inner width, which a child with no natural width may use.
        func place(width: Double, count: Int, measure: (Int, Double?, Double) -> LayoutAnswer) -> FlowLayout {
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
            // The largest part above the baseline in the line, and how far down
            // each child has its own.
            var above = 0.0, below = 0.0
            var baselines: [Double] = []

            func finishLine(_ end: Int) {
                if lineAlign == .firstBaseline { lineHeight = above + below }
                for i in start..<end {
                    switch lineAlign {
                    case .top: break
                    case .center: result.frames[i].origin.y += (lineHeight - result.frames[i].height) / 2
                    case .bottom: result.frames[i].origin.y += lineHeight - result.frames[i].height
                    case .firstBaseline: result.frames[i].origin.y += above - baselines[i - start]
                    }
                }
                if lineAlign == .firstBaseline, start == 0 { result.baseline = y + above }
                let offset = leading + (innerWidth - lineWidth) * alignment.fraction
                if offset != 0 {
                    for i in start..<end { result.frames[i].origin.x += offset }
                }
                result.lines.append(start..<end)
                result.tops.append(y)
                start = end
                y += lineHeight + spacingY
                lineWidth = 0
                lineHeight = 0
                (above, below) = (0, 0)
                baselines.removeAll(keepingCapacity: true)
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
                if lineAlign == .firstBaseline {
                    let line = assigned.baseline ?? height
                    baselines.append(line)
                    (above, below) = (max(above, line), max(below, height - line))
                }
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
    /// The upper edge of each line. A child can stand lower.
    var tops: [Double] = []
    /// The first baseline of the first line, where the children stand on one.
    var baseline: Double?

    /// Last row and then last item starting at or before the pointer.
    func child(at point: NSPoint, fromRight: Bool, width: Double) -> Int? {
        let line = upperBound(0..<lines.count) { tops[$0] <= point.y } - 1
        guard line >= 0 else { return nil }
        let items = lines[line]
        let x = fromRight ? width - point.x : point.x
        let i = upperBound(items) { fromRight ? frames[$0].origin.x < x : frames[$0].origin.x <= x } - 1
        guard i >= items.lowerBound else { return nil }
        let frame = frames[i]
        let endX = frame.origin.x + frame.width
        let spansX = fromRight ? x <= endX : x < endX
        return spansX && point.y >= frame.origin.y && point.y < frame.origin.y + frame.height ? i : nil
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

/// `ui-wrap` and `ui-grid`: children in lines. The layout rules place them.
@MainActor
final class Flow: NSView {
    var metrics: FlowLayout.Metrics
    /// Where the children are, for dumps and hit testing.
    fileprivate(set) var placement = FlowLayout()
    private var placedIndices: [Int]?

    fileprivate func placed(_ layout: FlowLayout, indices: [Int]?) {
        placement = layout
        placedIndices = indices
    }

    init(_ mode: FlowLayout.Mode) {
        metrics = FlowLayout.Metrics(mode: mode)
        super.init(frame: .zero)
        // A control's shadow lies outside its frame.
        clipsToBounds = false
    }

    override func accessibilityLabel() -> String? {
        if let label = super.accessibilityLabel(), !label.isEmpty { return label }
        return (menu as? LocalMenu)?.contents?()
    }

    required init?(coder: NSCoder) { fatal("Flow is not archived") }

    nonisolated override var isFlipped: Bool { true }

    func frame(of view: NSView) -> NSRect? { view.superview === self && !view.isHidden ? view.alignmentRect(forFrame: view.frame) : nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard local.x >= 0, local.x < bounds.width, local.y >= 0, local.y < bounds.height else { return nil }
        if let index = placement.child(at: local, fromRight: userInterfaceLayoutDirection == .rightToLeft, width: bounds.width) {
            let views = subviews, nativeIndex = placedIndices?[index] ?? index
            if views.indices.contains(nativeIndex), !views[nativeIndex].isHidden, let hit = views[nativeIndex].hitTest(local) { return hit }
        }
        return self
    }
}

/// The lines of a flow. Its height always follows from its width.
struct LayoutFlow: LayoutContainer {
    var metrics: FlowLayout.Metrics
    var placed: (FlowLayout, [Int]?) -> Void = { _, _ in }
    var wraps: Bool { true }

    private func lay(_ children: [LayoutItem], _ width: Double) -> FlowLayout {
        metrics.place(width: width, count: children.count) { index, column, room in
            let item = children[index]
            let own = item.measure()
            let wide: Double
            if let column {
                wide = column
            } else if item.width.exact == nil, item.fillsWidth || item.dependsOnWidth {
                wide = min(room, item.width.ceiling)
            } else {
                wide = own.width
            }
            var answer = item.measure(wide)
            answer.width = wide
            return answer
        }
    }

    func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        let views = children.filter { !$0.hidden }, sides = metrics.padding.leading + metrics.padding.trailing
        guard let width else {
            // A flow has no width of its own: it wraps to the room it gets.
            return LayoutAnswer(width: sides, height: metrics.padding.top + metrics.padding.bottom, leastWidth: sides)
        }
        let layout = lay(views, width), height = layout.height
        return LayoutAnswer(width: width, height: height, leastWidth: sides, leastHeight: height, baseline: layout.baseline)
    }

    func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        let layout = lay(children.filter { !$0.hidden }, width)
        var indices: [Int]? = layout.frames.count == children.count ? nil : []
        var index = 0
        let frames: [LayoutFrame?] = children.enumerated().map { nativeIndex, child in
            guard !child.hidden else { return nil }
            indices?.append(nativeIndex)
            defer { index += 1 }
            let frame = layout.frames[index]
            child.isWiderThanCell = child.measure(Double(frame.width)).leastWidth > Double(frame.width) + 0.5
            return LayoutFrame(x: Double(frame.minX), y: Double(frame.minY), width: Double(frame.width), height: Double(frame.height))
        }
        placed(layout, indices)
        return frames
    }
}

extension Host {
    func configure(_ flow: Flow, _ n: Node) {
        let mode: FlowLayout.Mode
        var lineAlign = FlowLayout.LineAlignment.top
        if n.name == "ui-wrap" {
            let align = n.attrs["align"] ?? "leading"
            guard let value = FlowLayout.Alignment(rawValue: align) else {
                fatal("ui-wrap: align \(align) is not leading, center or trailing")
            }
            mode = .wrap(value)
            let line = n.attrs["line-align"] ?? "top"
            guard let value = FlowLayout.LineAlignment(rawValue: line) else {
                fatal("ui-wrap: line-align \(line) is not top, center, bottom or first-baseline")
            }
            lineAlign = value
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
            padding: .init(top: padding.top, leading: padding.left, bottom: padding.bottom, trailing: padding.right),
            lineAlign: lineAlign)
        n.item?.content = .container(LayoutFlow(metrics: flow.metrics) { [weak flow] layout, indices in
            flow?.placed(layout, indices: indices)
        })
        sizeChanged(n)
    }

    func arrange(_ flow: Flow, _ owner: Node) {
        guard let item = owner.item else { return }
        let children = owner.children.compactMap(layoutChild)
        hold(children, in: flow, of: item)
    }
}
