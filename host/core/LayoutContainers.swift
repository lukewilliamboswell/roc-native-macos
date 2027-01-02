/// The rules of containers other than stacks, without AppKit. They are in
/// docs/architecture-views.adoc.

package struct LayoutInsets: Equatable {
    package var top = 0.0, leading = 0.0, bottom = 0.0, trailing = 0.0

    package init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
    }
    var across: Double { leading + trailing }
    var down: Double { top + bottom }
}

extension LayoutItem {
    /// The size at the width this view takes when offered `room`.
    package func measure(offered room: Double, stretched: Bool = false) -> LayoutAnswer {
        let own = measure()
        let wanted = stretched || fillsWidth ? width.clamp(max(room, width.floor)) : max(own.leastWidth, min(own.width, room))
        return measure(wanted)
    }
}

/// One child that fills the space inside the insets: a box or a group box.
package struct LayoutFrameContainer: LayoutContainer {
    var insets = LayoutInsets()

    package init(insets: LayoutInsets = LayoutInsets()) {
        self.insets = insets
    }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        guard let child = children.first, !child.hidden else {
            return LayoutAnswer(width: insets.across, height: insets.down, leastWidth: insets.across, leastHeight: insets.down)
        }
        var answer = width.map { child.measure(child.width.clamp(max(0, $0 - insets.across))) } ?? child.measure()
        answer.width += insets.across
        answer.height += insets.down
        answer.leastWidth += insets.across
        answer.leastHeight += insets.down
        answer.firmWidth = answer.firmWidth.map { $0 + insets.across }
        answer.firmHeight = answer.firmHeight.map { $0 + insets.down }
        answer.baseline = answer.baseline.map { $0 + insets.top }
        answer.lastBaseline = answer.lastBaseline.map { $0 + insets.top }
        return answer
    }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        guard let child = children.first, !child.hidden else { return children.map { _ in nil } }
        let wide = child.width.clamp(max(0, width - insets.across))
        var tall = child.height.clamp(max(0, height - insets.down))
        var y = insets.top
        if !child.growsTaller {
            let own = child.measure(wide).height
            y += max(0, (tall - own) / 2)
            tall = min(tall, own)
        }
        return [LayoutFrame(x: insets.leading, y: y, width: wide, height: tall)]
    }
}

/// A group box. Its child is placed in the box's content view, inside the
/// border and title.
package struct LayoutTitledContainer: LayoutContainer {
    var chrome = LayoutInsets()
    var padding = LayoutInsets()

    package init(chrome: LayoutInsets = LayoutInsets(), padding: LayoutInsets = LayoutInsets()) {
        self.chrome = chrome; self.padding = padding
    }

    private var all: LayoutFrameContainer {
        LayoutFrameContainer(insets: LayoutInsets(top: chrome.top + padding.top, leading: chrome.leading + padding.leading,
                                                  bottom: chrome.bottom + padding.bottom, trailing: chrome.trailing + padding.trailing))
    }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer { all.measure(children, width: width) }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        LayoutFrameContainer(insets: padding).place(children, width: max(0, width - chrome.across), height: max(0, height - chrome.down))
    }

    package func room(of child: Int, width: Double, height: Double) -> Double { max(0, width - chrome.across) }
}

/// A back view that fills the overlay, and a front view on it.
package struct LayoutOverlay: LayoutContainer {
    package enum Place { case start, center, end, fill }
    var insets = LayoutInsets()
    package var across = Place.center
    package var down = Place.center
    /// The size is that of the front, and the back fills it.
    package var sizedByFront = false

    package init(insets: LayoutInsets = LayoutInsets(), across: Place = .center, down: Place = .center) {
        self.insets = insets; self.across = across; self.down = down
    }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        guard let back = children.first else { return LayoutAnswer() }
        let frontSlot = children.dropFirst().first
        if sizedByFront { return LayoutFrameContainer(insets: insets).measure(frontSlot.map { [$0] } ?? [], width: width) }
        var answer = LayoutAnswer()
        if !back.hidden { answer = width.map { back.measure(back.width.clamp($0)) } ?? back.measure() }
        guard let frontSlot, !frontSlot.hidden else { return answer }
        let firm = (wide: answer.firmWide, tall: answer.firmTall)
        let front = width.map { frontSlot.measure(offered: max(0, $0 - insets.across), stretched: across == .fill) } ?? frontSlot.measure()
        answer.width = max(answer.width, front.width + insets.across)
        answer.height = max(answer.height, front.height + insets.down)
        answer.leastWidth = max(answer.leastWidth, front.leastWidth + insets.across)
        answer.leastHeight = max(answer.leastHeight, front.leastHeight + insets.down)
        answer.firmWidth = max(firm.wide, front.firmWide + insets.across)
        answer.firmHeight = max(firm.tall, front.firmTall + insets.down)
        return answer
    }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        children.enumerated().map { index, child in
            guard !child.hidden else { return nil }
            if index == 0, sizedByFront { return LayoutFrame(width: width, height: height) }
            if index == 0 { return LayoutFrame(width: child.width.clamp(width), height: child.height.clamp(height)) }
            let room = (across: max(0, width - insets.across), down: max(0, height - insets.down))
            let answer = child.measure(offered: room.across, stretched: across == .fill)
            let tall = down == .fill || child.height.fills ? child.height.clamp(room.down) : answer.height
            func start(_ place: Place, _ before: Double, _ slack: Double) -> Double {
                switch place {
                case .start, .fill: before
                case .center: before + slack / 2
                case .end: before + slack
                }
            }
            return LayoutFrame(x: start(across, insets.leading, room.across - answer.width),
                               y: start(down, insets.top, room.down - tall), width: answer.width, height: tall)
        }
    }
}

/// A scroll area. Its content keeps its own size along each axis that
/// scrolls, and takes the area's size along the other.
package struct LayoutViewport: LayoutContainer {
    var scrollsAcross = false
    var scrollsDown = true
    /// The size a new area asks for along an axis that scrolls.
    var openingWidth = 0.0
    var openingHeight = 0.0
    /// Whether the window has made room for the opening size.
    var settled = false
    /// The room inside the scroll bars, for an area of this size.
    var clip: (Double, Double) -> (width: Double, height: Double) = { ($0, $1) }
    /// Places the content until the scroll bars stay as they are.
    var settling: (() -> Void) -> Void = { $0() }

    package init(scrollsAcross: Bool = false, scrollsDown: Bool = true, openingWidth: Double = 0,
         openingHeight: Double = 0, settled: Bool = false, clip: @escaping (Double, Double) -> (width: Double, height: Double) = { ($0, $1) },
         settling: @escaping (() -> Void) -> Void = { $0() }) {
        self.scrollsAcross = scrollsAcross; self.scrollsDown = scrollsDown; self.openingWidth = openingWidth; self.openingHeight = openingHeight
        self.settled = settled; self.clip = clip; self.settling = settling
    }

    package var crops: Bool { true }
    package func room(of child: Int, width: Double, height: Double) -> Double { clip(width, height).width }
    package func settle(_ place: () -> Void) { settling(place) }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        // AppKit draws a list's rows, so a list has no content here.
        var own = LayoutAnswer(), room = LayoutAnswer()
        if let content = children.first {
            own = content.measure()
            room = width.map { content.measure(scrollsAcross ? own.width : content.width.clamp(max($0, own.leastWidth))) } ?? own
        }
        var answer = LayoutAnswer()
        answer.width = scrollsAcross ? openingWidth : own.width
        answer.leastWidth = scrollsAcross ? 0 : own.leastWidth
        answer.height = scrollsDown ? openingHeight : room.height
        answer.leastHeight = scrollsDown ? 0 : answer.height
        answer.firmWidth = scrollsAcross ? (settled ? 0 : openingWidth) : own.firmWide
        answer.firmHeight = scrollsDown ? (settled ? 0 : openingHeight) : room.firmTall
        return answer
    }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        guard let content = children.first else { return [] }
        let room = clip(width, height)
        let wide = scrollsAcross ? content.measure().width : content.width.clamp(max(room.width, content.measure().leastWidth))
        let tall = scrollsDown ? content.measure(wide).height : content.height.clamp(room.height)
        return [LayoutFrame(width: wide, height: tall)]
    }
}

/// Rows of cells in shared columns.
package struct LayoutGrid: LayoutContainer {
    package enum Place { case start, center, end, fill }
    package enum Baseline { case first, last, none }
    /// A cell is the child at the same position. The last cell of a row
    /// reaches the last column if `spans`.
    package struct Cell {
        var row: Int, column: Int, spans: Bool
        package init(row: Int, column: Int, spans: Bool) { self.row = row; self.column = column; self.spans = spans }
    }
    package var cells: [Cell] = []
    package var rows = 0
    package var columns: [Place] = []
    package var across = 8.0
    package var down = 8.0
    package var baseline = Baseline.first

    package init(cells: [Cell] = [], rows: Int = 0, columns: [Place] = [], across: Double = 8, down: Double = 8,
         baseline: Baseline = .first) {
        self.cells = cells; self.rows = rows; self.columns = columns
        self.across = across; self.down = down; self.baseline = baseline
    }

    private func fills(_ child: LayoutItem, _ cell: Cell) -> Bool { child.fillsWidth || columns[cell.column] == .fill }

    /// The width of each column, and the least it can shrink to.
    private func widths(_ children: [LayoutItem], _ width: Double?) -> (natural: [Double], least: [Double]) {
        var natural = columns.map { _ in 0.0 }, least = natural, fills = columns.map { $0 == .fill }
        for (child, cell) in zip(children, cells) where !child.hidden && !cell.spans {
            let own = child.measure()
            if child.fillsWidth { fills[cell.column] = true }
            natural[cell.column] = max(natural[cell.column], own.width)
            least[cell.column] = max(least[cell.column], own.leastWidth)
        }
        // A cell over several columns takes its width in one that fills, or else in the last.
        let growing = cells.map { cell in fills.indices.first { $0 >= cell.column && fills[$0] } ?? columns.count - 1 }
        for ((child, cell), column) in zip(zip(children, cells), growing) where !child.hidden && cell.spans {
            if child.fillsWidth { fills[column] = true }
            let own = child.measure(), before = across * Double(columns.count - 1 - cell.column)
            func widen(_ widths: inout [Double], _ wanted: Double) {
                let held = widths[cell.column...].reduce(0, +) + before
                widths[column] += max(0, wanted - held)
            }
            widen(&natural, own.width)
            widen(&least, own.leastWidth)
        }
        guard let width else { return (natural, least) }
        let room = width - across * Double(max(0, columns.count - 1)), used = natural.reduce(0, +)
        let filling = fills.indices.filter { fills[$0] }
        if used < room, !filling.isEmpty {
            for column in filling { natural[column] += (room - used) / Double(filling.count) }
        } else if used > room {
            let give = zip(natural, least).map { max(0, $0 - $1) }, all = give.reduce(0, +)
            let cut = min(used - room, all)
            if all > 0 { for i in natural.indices { natural[i] -= cut * give[i] / all } }
        }
        return (natural, least)
    }

    private func room(_ cell: Cell, _ widths: [Double]) -> Double {
        guard cell.spans else { return widths[cell.column] }
        return widths[cell.column...].reduce(0, +) + across * Double(columns.count - 1 - cell.column)
    }

    /// What each row holds above and below the line its cells share.
    private func lines(_ children: [LayoutItem], _ answers: [LayoutAnswer]) -> [(above: Double, below: Double)] {
        var lines = Array(repeating: (above: 0.0, below: 0.0), count: rows)
        for (i, cell) in cells.enumerated() where !children[i].hidden {
            let line = self.line(answers[i])
            lines[cell.row].above = max(lines[cell.row].above, line)
            lines[cell.row].below = max(lines[cell.row].below, answers[i].height - line)
        }
        return lines
    }

    private func line(_ answer: LayoutAnswer) -> Double {
        switch baseline {
        case .none: 0
        case .first: answer.baseline ?? answer.height
        case .last: answer.lastBaseline ?? answer.baseline ?? answer.height
        }
    }

    private func answers(_ children: [LayoutItem], _ widths: [Double]) -> [LayoutAnswer] {
        zip(children, cells).map { child, cell in
            child.hidden ? LayoutAnswer() : child.measure(offered: room(cell, widths), stretched: fills(child, cell))
        }
    }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        guard rows > 0, !columns.isEmpty else { return LayoutAnswer() }
        let (natural, least) = widths(children, width)
        // Without a width the heights are an estimate, as for any view.
        let lines = lines(children, width == nil ? children.map { $0.hidden ? LayoutAnswer() : $0.measure() } : answers(children, natural))
        let gaps = across * Double(columns.count - 1)
        let height = lines.reduce(0) { $0 + $1.above + $1.below } + down * Double(rows - 1)
        return LayoutAnswer(width: natural.reduce(0, +) + gaps, height: height, leastWidth: least.reduce(0, +) + gaps,
                            leastHeight: height, baseline: baseline == .none ? nil : lines[0].above)
    }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        guard rows > 0, !columns.isEmpty else { return children.map { _ in nil } }
        let (widths, _) = widths(children, width)
        let answers = answers(children, widths), lines = lines(children, answers)
        var lefts: [Double] = [], tops: [Double] = [], at = 0.0
        for wide in widths { lefts.append(at); at += wide + across }
        at = 0
        for line in lines { tops.append(at); at += line.above + line.below + down }
        return cells.indices.map { i in
            guard !children[i].hidden else { return nil }
            let cell = cells[i], answer = answers[i], slack = room(cell, widths) - answer.width
            var x = lefts[cell.column]
            switch columns[cell.column] {
            case .start, .fill: break
            case .center: x += max(0, slack / 2)
            case .end: x += max(0, slack)
            }
            return LayoutFrame(x: x, y: tops[cell.row] + lines[cell.row].above - line(answer), width: answer.width, height: answer.height)
        }
    }
}

/// Two panes with a divider that AppKit keeps. Each pane is placed in the
/// size it has now.
package struct LayoutSplit: LayoutContainer {
    var vertical = false
    var minimums = [0.0, 0.0]
    var divider = 1.0
    /// The size of each pane, once the split view has its own.
    var panes: () -> [(width: Double, height: Double)] = { [] }
    /// Hears for each pane, by its place, whether it must cut its content off.
    var cuts: (Int, Bool) -> Void = { _, _ in }

    package init(vertical: Bool = false, minimums: [Double] = [0, 0], divider: Double = 1,
                 panes: @escaping () -> [(width: Double, height: Double)] = { [] }, cuts: @escaping (Int, Bool) -> Void = { _, _ in }) {
        self.vertical = vertical; self.minimums = minimums; self.divider = divider; self.panes = panes; self.cuts = cuts
    }

    package var crops: Bool { true }
    package func room(of child: Int, width: Double, height: Double) -> Double {
        let sizes = panes()
        return child < sizes.count ? sizes[child].width : width
    }

    package func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
        // The panes' real widths are known only once the view has its size.
        let answers = children.map { $0.hidden ? LayoutAnswer() : $0.measure() }
        let along = zip(minimums, answers).reduce(divider) { $0 + max($1.0, vertical ? $1.1.firmTall : $1.1.firmWide) }
        let across = answers.map { vertical ? $0.firmWide : $0.firmTall }.max() ?? 0
        return vertical
            ? LayoutAnswer(width: across, height: along, leastWidth: 0, leastHeight: 0)
            : LayoutAnswer(width: along, height: across, leastWidth: 0, leastHeight: 0)
    }

    package func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] {
        let sizes = panes()
        return children.enumerated().map { index, child in
            guard index < sizes.count, !child.hidden, sizes[index].width > 0, sizes[index].height > 0 else { return nil }
            let wide = max(child.width.clamp(sizes[index].width), child.width.exact ?? child.measure().leastWidth)
            let high = max(child.height.clamp(sizes[index].height), child.measure(wide).leastHeight)
            cuts(index, wide > sizes[index].width + 0.5 || high > sizes[index].height + 0.5)
            return LayoutFrame(width: wide, height: high)
        }
    }
}
