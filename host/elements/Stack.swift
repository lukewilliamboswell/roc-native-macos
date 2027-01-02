import AppKit
import HostCore

/// `ui-hstack`, `ui-vstack`, `ui-form`, `ui-row` and the page of a window or
/// a sheet. The layout rules place its children, so the view only holds them.
@MainActor
final class Stack: NSView {
    var orientation: NSUserInterfaceLayoutOrientation = .horizontal

    /// The stack's children, in order.
    var arrangedSubviews: [NSView] { subviews }

    /// Nil when all children take part. Otherwise these are the positions in
    /// `subviews` of the children placed by the layout rule, in reading order.
    private var placedIndices: [Int]?

    func updateHitOrder(_ children: [LayoutItem]) {
        guard children.count > 32, let first = children.firstIndex(where: \.hidden) else {
            placedIndices = nil
            return
        }
        var shown = Array(0..<first)
        for i in (first + 1)..<children.count where !children[i].hidden { shown.append(i) }
        placedIndices = shown
    }

    nonisolated override var isFlipped: Bool { true }

    init(_ orientation: NSUserInterfaceLayoutOrientation) {
        self.orientation = orientation
        super.init(frame: .zero)
        // A control's shadow lies outside its frame.
        clipsToBounds = false
    }

    override func accessibilityLabel() -> String? {
        if let label = super.accessibilityLabel(), !label.isEmpty { return label }
        return (menu as? LocalMenu)?.contents?()
    }

    required init?(coder: NSCoder) { fatal("Stack is not archived") }

    /// The child under `point` (in the superview's coordinates), found by a
    /// search along the stack rather than by trying every child.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview), views = subviews
        guard bounds.contains(local) else { return nil }
        guard views.count > 32 else { return super.hitTest(point) }
        let vertical = orientation == .vertical
        let mirrored = !vertical && userInterfaceLayoutDirection == .rightToLeft
        let along = vertical ? local.y : local.x
        // The last child that starts at or before the pointer.
        func child(_ i: Int) -> NSView? {
            let index = placedIndices?[i] ?? i
            return views.indices.contains(index) ? views[index] : nil
        }
        var low = 0, high = placedIndices?.count ?? views.count
        while low < high {
            let middle = (low + high) / 2
            guard let frame = child(middle)?.frame else { return self }
            let before = vertical ? frame.minY <= along : mirrored ? frame.maxX > along : frame.minX <= along
            if before { low = middle + 1 } else { high = middle }
        }
        if low > 0, let view = child(low - 1), !view.isHidden, let hit = view.hitTest(local) { return hit }
        return self
    }
}

extension Host {
    /// A stack's rule, from its attributes.
    func stackRule(_ n: Node, vertical: Bool, spacing: String = "8", align usual: String? = nil, padding: String = "0 0 0 0") -> LayoutStack {
        var rule = LayoutStack()
        rule.vertical = vertical
        rule.spacing = Double(Host.points(n.attrs["spacing"] ?? spacing, "spacing"))
        let insets = LayoutInsets(n.attrs["padding"], usual: padding)
        (rule.top, rule.leading, rule.bottom, rule.trailing) = (insets.top, insets.leading, insets.bottom, insets.trailing)
        let alignment: String, distribution: String
        if StackKind.isStack(n), let placement = n.attrs["placement"] {
            let words = placement.split(separator: " ", omittingEmptySubsequences: false)
            guard words.count == 2, !words[0].isEmpty, !words[1].isEmpty else {
                fatal("stack placement \(placement) needs an alignment and a distribution")
            }
            (alignment, distribution) = (String(words[0]), String(words[1]))
        } else {
            alignment = n.attrs["align"] ?? usual ?? (vertical ? "leading" : "center")
            distribution = n.attrs["distribution"] ?? "gravity"
        }
        switch (vertical, alignment) {
        case (true, "leading"), (false, "top"): rule.align = .start
        case (_, "center"): rule.align = .center
        case (true, "trailing"), (false, "bottom"): rule.align = .end
        case (_, "fill"): rule.align = .fill
        case (false, "first-baseline"): rule.align = .baseline
        case (true, let other): fatal("vertical stack align \(other) is not leading, center, trailing or fill")
        case (false, let other): fatal("horizontal stack align \(other) is not top, center, bottom, first-baseline or fill")
        }
        switch distribution {
        case "gravity": rule.distribution = .gravity
        case "fill": rule.distribution = .fill
        case "fill-equally": rule.distribution = .equal
        case "fill-proportionally": rule.distribution = .proportional
        case "equal-spacing": rule.distribution = .spacing
        case "equal-centering": rule.distribution = .centering
        case let other: fatal("distribution \(other) is not in the grammar")
        }
        return rule
    }

    /// Give the stack its rule again after one of its attributes changed.
    func configure(_ stack: Stack, _ n: Node) {
        guard let item = n.item else { return }
        item.content = .stack(stackRule(n, vertical: stack.orientation == .vertical))
        sizeChanged(n)
    }

    /// Make the stack hold its node's children.
    func arrange(_ stack: Stack, _ n: Node) {
        guard let item = n.item else { return }
        hold(n.children.compactMap(layoutChild), in: stack, of: item)
    }
}
