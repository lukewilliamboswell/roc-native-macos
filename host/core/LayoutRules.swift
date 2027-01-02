/// How the host measures and places a page, without AppKit. Each view has a
/// `LayoutItem`. A leaf asks AppKit for one control's size; a stack adds up
/// its children's answers. The rules are in docs/architecture-views.adoc.
///
/// All positions run from the top and from the leading edge.
package struct LayoutAnswer: Equatable {
    package var width = 0.0
    package var height = 0.0
    /// The smallest width and height the view can shrink to.
    package var leastWidth = 0.0
    package var leastHeight = 0.0
    /// What the view asks of its window, or nil for its width or height. A
    /// scroll area opens at a size that the window need not keep.
    package var firmWidth: Double?
    var firmHeight: Double?
    /// From the top to the first baseline, or nil for a view without text.
    package var baseline: Double?
    /// The same for the last line, or nil if it is the first or doesn't count.
    package var lastBaseline: Double?
    /// Whether the view has no width of its own, as a text field or a slider.
    package var takesWidth = false

    package init(width: Double = 0, height: Double = 0, leastWidth: Double = 0, leastHeight: Double = 0,
         firmWidth: Double? = nil, firmHeight: Double? = nil, baseline: Double? = nil, lastBaseline: Double? = nil) {
        self.width = width; self.height = height; self.leastWidth = leastWidth; self.leastHeight = leastHeight
        self.firmWidth = firmWidth; self.firmHeight = firmHeight; self.baseline = baseline; self.lastBaseline = lastBaseline
    }

    package var firmWide: Double { firmWidth ?? width }
    package var firmTall: Double { firmHeight ?? height }
}

/// A side's `Length`.
package struct LayoutBound: Equatable {
    package var exact: Double?
    package var least = 0.0
    package var most = Double.infinity
    package var fills = false

    package init(exact: Double? = nil, least: Double = 0, most: Double = .infinity, fills: Bool = false) {
        self.exact = exact; self.least = least; self.most = most; self.fills = fills
    }

    package func clamp(_ value: Double) -> Double { exact ?? max(least, min(most, value)) }
    var floor: Double { exact ?? least }
    package var ceiling: Double { exact ?? max(least, most) }
}

package struct LayoutFrame: Equatable {
    package var x = 0.0, y = 0.0, width = 0.0, height = 0.0

    package init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

package struct LayoutStack: Equatable {
    package enum Align { case start, center, end, baseline, fill }
    package enum Distribution { case gravity, fill, equal, proportional, spacing, centering }

    package var vertical = true
    package var spacing = 8.0
    package var align = Align.start
    package var distribution = Distribution.gravity
    package var top = 0.0, leading = 0.0, bottom = 0.0, trailing = 0.0

    package init(vertical: Bool = true, spacing: Double = 8, align: Align = .start, distribution: Distribution = .gravity,
         top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.vertical = vertical; self.spacing = spacing; self.align = align; self.distribution = distribution
        self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
    }
}

/// A container that is not a stack. It gets all of its children, hidden ones
/// too, so that it can keep them by position.
@MainActor
package protocol LayoutContainer {
    /// Whether the height follows from the width even if no child's does.
    var wraps: Bool { get }
    func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer
    /// The frame of each child in a container of this size, or nil for a
    /// child that gets no place.
    func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?]
    /// How wide the native view is that this child is placed in, for a
    /// container of this size. Right to left counts from its other edge.
    func room(of child: Int, width: Double, height: Double) -> Double
    /// Run `place`, and again if that changed the room there is.
    func settle(_ place: () -> Void)
    /// Whether the native view crops what does not fit, as a scroll area does.
    var crops: Bool { get }
}

extension LayoutContainer {
    package var wraps: Bool { false }
    package func room(of child: Int, width: Double, height: Double) -> Double { width }
    package func settle(_ place: () -> Void) { place() }
    package var crops: Bool { false }
}

/// What the content of a view needs along one side, and the length that its
/// author gave it.
package struct LayoutOverflow: Equatable {
    package let down: Bool
    package let needs: Double
    package let has: Double
}

@MainActor
package final class LayoutItem {
    package enum Squeeze: Int { case scroll, yield, standard, resist }
    /// What a view and the views inside it do with spare height.
    package struct Tall: Equatable {
        /// It holds a scroll area, a list or a split pane.
        package var area = false
        /// It takes spare height without being asked to.
        package var grows = false
        /// Something in it can use spare height, by itself or by its length.
        package var stretches = false
        /// Every height in it is exact or a control's own, so it can only be
        /// as tall as it is, at any width.
        package var fixed = false
    }

    package enum Content {
        /// Answers for a given width, or for none.
        case leaf((Double?) -> LayoutAnswer)
        case stack(LayoutStack)
        case container(any LayoutContainer)
    }

    package var content: Content {
        didSet { if passesLastLine(content) != passesLastLine(oldValue) { for child in children { child.forgetAll() } } }
    }
    /// The native view that gets this item's frame.
    package weak var view: AnyObject?
    /// What gives a root item its size, and hears when its answer changes.
    package weak var region: AnyObject?
    package private(set) weak var parent: LayoutItem?
    package private(set) var children: [LayoutItem] = []
    package var width = LayoutBound()
    package var height = LayoutBound()
    package var squeeze = Squeeze.standard
    package var hidden = false
    /// A spacer, or a scroll area or list, takes spare room along a stack
    /// without a `fill` length.
    package var spacer = false
    /// Whether the view takes spare height wherever it is: a scroll area, a
    /// list or a split pane. A container around one grows with it.
    package var growsDown = false
    /// Whether a leaf can be drawn taller than its own height.
    package var growsTaller = true
    /// Whether the height follows from the width, as for wrapping text. Such
    /// a view with a `fill` width asks for its floor alone and takes the room
    /// the others leave. The leaf answers that floor as its least width.
    package var wraps = false
    package private(set) var frame = LayoutFrame()
    /// The exact frames of the last placement, before rounding, of the view
    /// and of its container. Nil until the view has been placed.
    private var placed: (own: LayoutFrame, outer: LayoutFrame, scale: Double, mirrored: Bool)?
    /// Whether something inside must be placed again even at the same size.
    private var stale = true
    /// Whether what is inside is being placed.
    package private(set) var placing = false
    /// Set while the content needs more than the author's own length for the
    /// view. The native view then crops it.
    package private(set) var overflow: LayoutOverflow?
    /// Whether the cell of a grid or a wrap is narrower than what is in it. The
    /// native view then crops it too, and nobody is told.
    package var isWiderThanCell = false
    /// The least height in which a leaf's text stays inside its frame. Text
    /// with room for a line ends in an ellipsis by itself.
    package var lineHeight: (() -> Double)?
    /// Whether the host made the native view crop its content for that.
    package var cropped = false
    /// Whether AppKit answers for the control. Outside a window it does not know
    /// the pixels of the screen, and its answer can be another one.
    package var asksWindow = false
    /// Whether the host has this item in its list of overflows to report.
    package var isListed = false
    /// Whether the region gives this page one size, whatever it needs.
    package var regionIsFixed = false

    private var natural: LayoutAnswer?
    private var fitted: (width: Double, answer: LayoutAnswer)?
    private var widthMatters: Bool?
    private var takesHeight: Tall?

    package init(_ content: Content) { self.content = content }

    package func hold(_ next: [LayoutItem]) {
        // A child may have answered before anything asked for its last line.
        let joined = passesLastLine(content) ? next.filter { $0.parent !== self } : []
        for child in children where child.parent === self { child.parent = nil }
        children = next
        for child in next { child.parent = self }
        for child in joined { child.forgetAll() }
    }

    /// Whether a grid lines this view up on its last line, by itself or in a
    /// box. A control works that line out for nothing else.
    package var lastLineCounts: Bool { parent.map { $0.passesLastLine($0.content) } ?? false }

    private func passesLastLine(_ content: Content) -> Bool {
        guard case let .container(container) = content else { return false }
        return (container as? LayoutGrid).map { $0.baseline == .last } ?? lastLineCounts
    }

    // MARK: Measuring

    /// Whether the view takes the width that is there: by its `Length`, or
    /// because neither AppKit nor the author gives it one.
    package var fillsWidth: Bool {
        width.fills || (isLeaf && width.exact == nil && width.least == 0 && measure().takesWidth)
    }

    private var shown: [LayoutItem] { children.filter { !$0.hidden } }

    package var dependsOnWidth: Bool {
        if let widthMatters { return widthMatters }
        let value: Bool
        switch content {
        case .leaf: value = wraps
        case .stack: value = children.contains { !$0.hidden && $0.dependsOnWidth }
        case let .container(container): value = container.wraps || children.contains { !$0.hidden && $0.dependsOnWidth }
        }
        widthMatters = value
        return value
    }

    /// Whether the view takes spare height without a `fill` length.
    package var grows: Bool { tall.grows }

    package var tall: Tall {
        guard !hidden else { return Tall(fixed: true) }
        if let takesHeight { return takesHeight }
        var value = Tall(area: growsDown, grows: growsDown, stretches: growsDown || height.fills)
        var vertical = false
        if case let .stack(stack) = content { vertical = stack.vertical }
        value.fixed = !growsDown && !height.fills && !spacer && (isLeaf ? !growsTaller : !dependsOnWidth)
        for child in children where !child.hidden {
            let inside = child.tall
            value.fixed = value.fixed && inside.fixed
            value.area = value.area || inside.area
            value.grows = value.grows || inside.grows
            value.stretches = value.stretches || inside.stretches || (vertical && child.spacer)
        }
        if height.exact != nil { value = Tall(area: value.area, fixed: true) }
        takesHeight = value
        return value
    }

    /// The view's size at a width, or, for none, its natural width. Both
    /// answers are kept until something in the view changes. The height of a
    /// view that wraps is only right at a width, so a natural answer gives
    /// its width and an estimate of its height.
    package func measure(_ proposed: Double? = nil) -> LayoutAnswer {
        guard !hidden else { return LayoutAnswer() }
        let own: LayoutAnswer
        if let natural { own = natural } else {
            own = bounded(ask(nil), width: nil)
            natural = own
        }
        guard let proposed else { return own }
        guard dependsOnWidth else {
            var answer = own
            answer.width = proposed
            return answer
        }
        if let fitted, fitted.width == proposed { return fitted.answer }
        // An exact width was already the one asked about.
        if case .leaf = content, proposed == width.exact { return own }
        let answer = bounded(ask(proposed), width: proposed)
        fitted = (proposed, answer)
        return answer
    }

    private func bounded(_ raw: LayoutAnswer, width proposed: Double?) -> LayoutAnswer {
        var answer = raw
        answer.width = proposed ?? width.clamp(isLeaf && wraps && width.fills ? (width.least > 0 ? width.least : raw.leastWidth) : raw.width)
        answer.height = height.clamp(raw.height)
        // A minimum that the author gives replaces the view's own.
        answer.leastWidth = width.exact ?? min(width.ceiling, isLeaf && width.least > 0 ? width.least : max(width.least, raw.leastWidth))
        answer.leastHeight = height.exact ?? min(answer.height, max(height.least, raw.leastHeight))
        // What yields is cut short before it makes the window wider.
        answer.firmWidth = squeeze == .yield ? answer.leastWidth : raw.firmWidth.map(width.clamp) ?? answer.width
        answer.firmHeight = raw.firmHeight.map(height.clamp) ?? answer.height
        return answer
    }

    private var isLeaf: Bool {
        if case .leaf = content { return true }
        return false
    }

    private func ask(_ proposed: Double?) -> LayoutAnswer {
        switch content {
        case let .leaf(measure): return measure(proposed ?? (wraps ? width.exact : nil))
        case let .stack(stack): return total(stack, proposed)
        case let .container(container): return container.measure(children, width: proposed ?? width.exact)
        }
    }

    private func total(_ stack: LayoutStack, _ proposed: Double?) -> LayoutAnswer {
        let views = shown
        let sideways = stack.leading + stack.trailing, upright = stack.top + stack.bottom
        // A width of its own counts here, so that text wraps to it.
        let room = proposed ?? width.exact
        let widths = childWidths(stack, views, room.map { max(0, $0 - sideways) })
        let answers = zip(views, widths).map { $0.measure($1) }
        let gaps = stack.spacing * Double(max(0, views.count - 1))
        var answer = LayoutAnswer()
        if stack.vertical {
            answer.width = (answers.map(\.width).max() ?? 0) + sideways
            answer.leastWidth = (answers.map(\.leastWidth).max() ?? 0) + sideways
            answer.height = answers.reduce(0) { $0 + $1.height } + gaps + upright
            answer.leastHeight = answers.reduce(0) { $0 + $1.leastHeight } + gaps + upright
            answer.firmWidth = (answers.map(\.firmWide).max() ?? 0) + sideways
            answer.firmHeight = answers.reduce(0) { $0 + $1.firmTall } + gaps + upright
            answer.baseline = answers.first?.baseline.map { $0 + stack.top }
        } else {
            answer.width = answers.reduce(0) { $0 + $1.width } + gaps + sideways
            answer.leastWidth = answers.reduce(0) { $0 + $1.leastWidth } + gaps + sideways
            answer.firmWidth = answers.reduce(0) { $0 + $1.firmWide } + gaps + sideways
            let line = Self.line(stack, answers)
            answer.height = line.above + line.below + upright
            answer.leastHeight = answers.contains { $0.leastHeight < $0.height }
                ? (answers.map(\.leastHeight).max() ?? 0) + upright : answer.height
            answer.firmHeight = answers.contains { $0.firmTall < $0.height }
                ? (answers.map(\.firmTall).max() ?? 0) + upright : answer.height
            answer.baseline = answers.compactMap(\.baseline).max().map { $0 + stack.top }
        }
        return answer
    }

    /// The largest parts above and below the line that children share.
    private static func line(_ stack: LayoutStack, _ answers: [LayoutAnswer]) -> (above: Double, below: Double) {
        guard stack.align == .baseline else { return (0, answers.map(\.height).max() ?? 0) }
        var above = 0.0, below = 0.0
        for answer in answers {
            let line = answer.baseline ?? answer.height
            above = max(above, line)
            below = max(below, answer.height - line)
        }
        return (above, below)
    }

    private func childWidths(_ stack: LayoutStack, _ views: [LayoutItem], _ inner: Double?) -> [Double?] {
        guard let inner else { return views.map { _ in nil } }
        if !stack.vertical { return Self.share(stack, views, inner) }
        return views.map { view in
            let own = view.measure()
            if stack.align == .fill || view.fillsWidth { return view.width.clamp(max(inner, view.width.floor)) }
            return max(own.leastWidth, min(own.width, inner))
        }
    }

    // MARK: Sharing the room along a stack

    private static func share(_ stack: LayoutStack, _ views: [LayoutItem], _ inner: Double,
                              heights: [LayoutAnswer]? = nil) -> [Double] {
        let answers = heights ?? views.map { $0.measure() }
        let along = stack.vertical
        let bounds = views.map { along ? $0.height : $0.width }
        var sizes = answers.map { along ? $0.height : $0.width }
        guard !views.isEmpty else { return [] }
        let room = inner - stack.spacing * Double(views.count - 1)
        // Text and controls keep their heights when a page is short.
        let least = answers.map { along ? $0.leastHeight : $0.leastWidth }
        switch stack.distribution {
        case .equal:
            sizes = level(Array(repeating: 0, count: views.count), room,
                          floors: least, ceilings: bounds.map(\.ceiling))
            return sizes
        case .proportional where sizes.contains { $0 > 0 }:
            return level(Array(repeating: 0, count: views.count), room, weights: sizes,
                         floors: least, ceilings: bounds.map(\.ceiling))
        default: break
        }
        let used = sizes.reduce(0, +)
        if used < room {
            var takers = views.indices.filter { (along ? bounds[$0].fills : views[$0].fillsWidth) || views[$0].spacer || (along && views[$0].grows) }
            if takers.isEmpty, stack.distribution == .fill { takers = Array(views.indices) }
            guard !takers.isEmpty else { return sizes }
            let grown = level(takers.map { sizes[$0] }, room - used,
                              floors: takers.map { sizes[$0] }, ceilings: takers.map { max(sizes[$0], bounds[$0].ceiling) })
            for (i, size) in zip(takers, grown) { sizes[i] = size }
        } else if used > room {
            var over = used - room
            for kind in [Squeeze.scroll, .yield, .standard, .resist] where over > 0 {
                let givers = views.indices.filter { views[$0].squeeze == kind && sizes[$0] > least[$0] }
                let before = givers.reduce(0) { $0 + sizes[$1] }
                let cut = shrink(givers.map { sizes[$0] }, over, least: givers.map { least[$0] })
                for (i, size) in zip(givers, cut) { sizes[i] = size }
                over -= before - cut.reduce(0, +)
            }
        }
        return sizes
    }

    /// `start` plus `room` shared by weight. A view that reaches its floor or
    /// ceiling stops there, and the others share what is left. The size of
    /// each view only grows with its share, so one walk over the shares at
    /// which a view starts or stops growing finds the right one.
    package static func level(_ start: [Double], _ room: Double, weights: [Double]? = nil,
                              floors: [Double], ceilings: [Double]) -> [Double] {
        func weight(_ i: Int) -> Double { weights?[i] ?? 1 }
        func size(_ i: Int, _ share: Double) -> Double { max(floors[i], min(ceilings[i], start[i] + share * weight(i))) }
        let movable = start.indices.filter { weight($0) > 0 }
        var events: [(share: Double, view: Int, stops: Bool)] = []
        for i in movable {
            let top = max(floors[i], ceilings[i])
            events.append(((floors[i] - start[i]) / weight(i), i, false))
            if top < .infinity { events.append(((top - start[i]) / weight(i), i, true)) }
        }
        events.sort { $0.share != $1.share ? $0.share < $1.share : !$0.stops && $1.stops }
        // What the views that stand still hold, and the start and weight of
        // those that grow.
        var held = 0.0, moving = (start: 0.0, weight: 0.0, count: 0)
        for i in start.indices { held += weight(i) > 0 ? floors[i] : size(i, 0) }
        let wanted = start.reduce(0, +) + room
        var share = events.first?.share ?? 0
        for event in events {
            if held + moving.start + moving.weight * event.share >= wanted { break }
            share = event.share
            let i = event.view
            if event.stops {
                held += max(floors[i], ceilings[i])
                moving = moving.count == 1 ? (0, 0, 0) : (moving.start - start[i], moving.weight - weight(i), moving.count - 1)
            } else {
                held -= floors[i]
                moving = (moving.start + start[i], moving.weight + weight(i), moving.count + 1)
            }
        }
        if moving.count > 0 { share = max(share, (wanted - held - moving.start) / moving.weight) }
        return start.indices.map { size($0, share) }
    }

    /// Take `over` from the views in proportion to their sizes. One that
    /// reaches its least stops there, and the others give the rest. Those
    /// that can give the smallest part of themselves stop first.
    package static func shrink(_ sizes: [Double], _ over: Double, least: [Double]) -> [Double] {
        func part(_ i: Int) -> Double { 1 - least[i] / sizes[i] }
        var result = sizes, left = over, total = sizes.reduce(0, +)
        let order = sizes.indices.filter { sizes[$0] > 0 }.sorted { part($0) < part($1) }
        for (place, i) in order.enumerated() {
            if left < part(i) * total {
                for i in order[place...] { result[i] = sizes[i] - left * sizes[i] / total }
                break
            }
            result[i] = least[i]
            left -= sizes[i] - least[i]
            total -= sizes[i]
        }
        return result
    }

    // MARK: Placing

    /// Give the view its frame in its parent, and place what is inside it.
    /// `next` is exact, and its position is from the page's corner. Only the
    /// frame is rounded to pixels, edge by edge, so neighbours leave no gap
    /// and what is inside is placed at the width it was measured for. The
    /// frame can be up to a pixel narrower than that width.
    /// `visit` gets each view whose frame can have changed.
    package func place(_ next: LayoutFrame, scale: Double, mirrored: Bool, visit: (LayoutItem) -> Void) {
        place(next, in: LayoutFrame(), scale: scale, mirrored: mirrored, visit: visit)
    }

    private func place(_ next: LayoutFrame, in outer: LayoutFrame, scale: Double, mirrored: Bool, visit: (LayoutItem) -> Void) {
        guard !hidden else { return }
        func snap(_ value: Double) -> Double { (value * scale).rounded() / scale }
        let left = snap(next.x), right = snap(next.x + next.width)
        let top = snap(next.y), bottom = snap(next.y + next.height)
        let outerLeft = snap(outer.x), outerRight = snap(outer.x + outer.width)
        let before = frame
        frame = LayoutFrame(x: mirrored && parent != nil ? outerRight - right : left - outerLeft, y: top - snap(outer.y),
                            width: right - left, height: bottom - top)
        let settled = !stale && placed.map { Self.rounds(next, like: $0.own, scale) && $0.scale == scale && $0.mirrored == mirrored } ?? false
        placed = (next, outer, scale, mirrored)
        stale = false
        if settled {
            if frame != before { visit(self) }
            return
        }
        let outerPlacing = placing
        placing = true
        defer { placing = outerPlacing }
        overflow = findOverflow(in: next)
        visit(self)
        if case let .container(container) = content {
            container.settle {
                for (i, spot) in container.place(children, width: next.width, height: next.height).enumerated() {
                    guard var spot else { continue }
                    spot.x += next.x
                    spot.y += next.y
                    var room = next
                    room.width = container.room(of: i, width: next.width, height: next.height)
                    children[i].place(spot, in: room, scale: scale, mirrored: mirrored, visit: visit)
                }
            }
            return
        }
        guard case let .stack(stack) = content else { return }
        let views = shown
        guard !views.isEmpty else { return }
        let inner = LayoutFrame(x: stack.leading, y: stack.top,
                                width: max(0, next.width - stack.leading - stack.trailing),
                                height: max(0, next.height - stack.top - stack.bottom))
        let widths = childWidths(stack, views, inner.width).map { $0 ?? 0 }
        let answers = zip(views, widths).map { $0.measure($1) }
        let lengths = stack.vertical ? Self.share(stack, views, inner.height, heights: answers) : widths
        let starts = Self.starts(stack, lengths, inner: stack.vertical ? inner.height : inner.width)
        let line = Self.line(stack, answers)
        for (i, view) in views.enumerated() {
            var spot = LayoutFrame()
            if stack.vertical {
                spot = LayoutFrame(x: inner.x, y: inner.y + starts[i], width: widths[i], height: lengths[i])
                let slack = inner.width - spot.width
                switch stack.align {
                case .center: spot.x += max(0, slack / 2)
                case .end: spot.x += max(0, slack)
                case .start, .fill, .baseline: break
                }
            } else {
                let own = answers[i]
                let fills = stack.align == .fill || view.height.fills || view.grows
                let room = max(inner.height, view.height.floor)
                var height = fills ? view.height.clamp(room) : max(own.leastHeight, min(own.height, own.leastHeight < own.height ? inner.height : own.height))
                if fills, !view.growsTaller { height = min(height, own.height) }
                spot = LayoutFrame(x: inner.x + starts[i], y: inner.y, width: widths[i], height: height)
                let slack = inner.height - height
                switch stack.align {
                case .center: spot.y += slack / 2
                case .end: spot.y += slack
                case .baseline: spot.y += line.above - (own.baseline ?? height)
                case .fill: if !view.growsTaller { spot.y += slack / 2 }
                case .start: break
                }
            }
            spot.x += next.x
            spot.y += next.y
            view.place(spot, in: next, scale: scale, mirrored: mirrored, visit: visit)
        }
    }

    /// Only a length that the author gives can be less than the content needs.
    /// Without one, a parent gives at least that, and a page scrolls.
    private func findOverflow(in frame: LayoutFrame) -> LayoutOverflow? {
        switch content {
        case .leaf:
            guard height.ceiling < .infinity, let needs = lineHeight?(), needs > frame.height + 0.5 else { return nil }
            return LayoutOverflow(down: true, needs: needs, has: frame.height)
        case let .container(container) where container.crops: return nil
        default: break
        }
        guard width.ceiling < .infinity || height.ceiling < .infinity || regionIsFixed else { return nil }
        let needs = ask(frame.width)
        if height.ceiling < .infinity || regionIsFixed, needs.leastHeight > frame.height + 0.5 {
            return LayoutOverflow(down: true, needs: needs.leastHeight, has: frame.height)
        }
        if width.ceiling < .infinity || regionIsFixed, needs.leastWidth > frame.width + 0.5 {
            return LayoutOverflow(down: false, needs: needs.leastWidth, has: frame.width)
        }
        return nil
    }

    /// Whether what is inside a view keeps its frames when the view goes from
    /// `last` to `next`: the same size, moved by whole pixels.
    private static func rounds(_ next: LayoutFrame, like last: LayoutFrame, _ scale: Double) -> Bool {
        func whole(_ value: Double) -> Bool { abs(value - value.rounded()) < 1e-6 }
        return next.width == last.width && next.height == last.height
            && whole((next.x - last.x) * scale) && whole((next.y - last.y) * scale)
    }

    /// Place the view again where it was, after a change inside it.
    package func placeAgain(_ visit: (LayoutItem) -> Void) {
        guard stale, let placed else { return }
        place(placed.own, in: placed.outer, scale: placed.scale, mirrored: placed.mirrored, visit: visit)
    }

    private static func starts(_ stack: LayoutStack, _ lengths: [Double], inner: Double) -> [Double] {
        let spare = max(0, inner - lengths.reduce(0, +) - stack.spacing * Double(lengths.count - 1))
        var gaps = Array(repeating: stack.spacing, count: max(0, lengths.count - 1))
        if !gaps.isEmpty, spare > 0 {
            switch stack.distribution {
            case .spacing: gaps = gaps.map { $0 + spare / Double(gaps.count) }
            case .centering:
                // Equal steps between centres, but never less than the spacing.
                let halves = zip(lengths, lengths.dropFirst()).map { ($0 + $1) / 2 }
                let room = inner - (lengths[0] + lengths[lengths.count - 1]) / 2
                let steps = level(Array(repeating: 0, count: halves.count), room,
                                  floors: halves.map { $0 + stack.spacing }, ceilings: halves.map { _ in .infinity })
                gaps = zip(steps, halves).map { $0 - $1 }
            default: break
            }
        }
        var at = 0.0
        return lengths.indices.map { i in
            defer { at += lengths[i] + (i < gaps.count ? gaps[i] : 0) }
            return at
        }
    }

    // MARK: Changes

    /// Forget the answers of `items`, and of the views above them that change
    /// with them. A container is asked again once, however many of its children
    /// changed. Returns the highest views to place again, outermost first.
    package static func changed(_ items: [LayoutItem]) -> [LayoutItem] {
        var levels: [[LayoutItem]] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ item: LayoutItem, _ depth: Int) {
            guard seen.insert(ObjectIdentifier(item)).inserted else { return }
            while levels.count <= depth { levels.append([]) }
            levels[depth].append(item)
        }
        for item in items { add(item, item.depth) }
        var tops: [LayoutItem] = []
        for depth in levels.indices.reversed() {
            for item in levels[depth] {
                let before = (item.natural, item.fitted, item.widthMatters, item.takesHeight)
                item.natural = nil
                item.fitted = nil
                item.widthMatters = nil
                item.takesHeight = nil
                item.stale = true
                guard let parent = item.parent else { tops.append(item); continue }
                // A view that was never asked can be new there, so the
                // question goes on.
                if let natural = before.0, item.measure() == natural, item.dependsOnWidth == before.2 ?? item.dependsOnWidth,
                   item.tall == before.3 ?? item.tall,
                   before.1.map({ item.measure($0.width) == $0.answer }) ?? true {
                    tops.append(item)
                } else {
                    add(parent, depth - 1)
                }
            }
        }
        return tops.reversed()
    }

    /// Something inside must be placed again, at the same size.
    package func changedInside() { stale = true }

    package var root: LayoutItem {
        var item = self
        while let parent = item.parent { item = parent }
        return item
    }

    private var depth: Int {
        var depth = 0, cursor = parent
        while let item = cursor { depth += 1; cursor = item.parent }
        return depth
    }

    /// Forget every answer inside, after a change that all controls can feel.
    package func forgetAll() {
        forget()
        for child in children { child.forgetAll() }
    }

    /// Forget the answers that a window can change, and what followed from
    /// them. Tell whether there were any.
    package func forgetForWindow() -> Bool {
        var found = isLeaf && asksWindow
        for child in children where child.forgetForWindow() { found = true }
        if found { forget() }
        return found
    }

    package func forget() {
        natural = nil
        fitted = nil
        widthMatters = nil
        takesHeight = nil
        stale = true
    }
}
