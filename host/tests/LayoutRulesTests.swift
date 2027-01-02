import Foundation
@testable import HostCore
@testable import HostTestSupport

/// The layout rules over generated trees. No AppKit is involved.
@MainActor
enum LayoutRulesTests {
    static let cases: [Case] = [
        Case("LayoutRulesTests.controlWithoutAWidthTakesTheRoom") { try controlWithoutAWidthTakesTheRoom() },
        Case("LayoutRulesTests.generatedTreesKeepTheRules") { try generatedTreesKeepTheRules() },
        Case("LayoutRulesTests.changesMatchAFreshMeasurement") { try changesMatchAFreshMeasurement() },
        Case("LayoutRulesTests.visibilitySwapsMatchFreshPlacement") { try visibilitySwapsMatchFreshPlacement() },
        Case("LayoutRulesTests.hiddenOverlaySlotsKeepTheirRoles") { try hiddenOverlaySlotsKeepTheirRoles() },
        Case("LayoutRulesTests.changeAsksOnlyItsOwnPath") { try changeAsksOnlyItsOwnPath() },
        Case("LayoutRulesTests.changePlacesOnlyWhatMoves") { try changePlacesOnlyWhatMoves() },
        Case("LayoutRulesTests.containersKeepTheRules") { try containersKeepTheRules() },
        Case("LayoutRulesTests.manyChangesAskAContainerOnce") { try manyChangesAskAContainerOnce() },
        Case("LayoutRulesTests.scrollAreaOpensThenYields") { try scrollAreaOpensThenYields() },
        Case("LayoutRulesTests.sharesSpareRoom") { try sharesSpareRoom() },
        Case("LayoutRulesTests.fillsUpToALimit") { try fillsUpToALimit() },
        Case("LayoutRulesTests.shrinksByClass") { try shrinksByClass() },
        Case("LayoutRulesTests.wrappingTextKeepsAFloor") { try wrappingTextKeepsAFloor() },
        Case("LayoutRulesTests.wrapsThenAligns") { try wrapsThenAligns() },
    ]

    private static func hiddenOverlaySlotsKeepTheirRoles() throws {
        let back = LayoutItem(.leaf { _ in LayoutAnswer(width: 80, height: 50) })
        let front = LayoutItem(.leaf { _ in LayoutAnswer(width: 20, height: 10) })
        for byFront in [false, true] {
            var rule = LayoutOverlay(insets: LayoutInsets(top: 5, leading: 7, bottom: 3, trailing: 2), across: .start, down: .start)
            rule.sizedByFront = byFront
            back.hidden = true
            front.hidden = false
            let size = rule.measure([back, front], width: nil)
            try check(size.width == 29 && size.height == 18, "The foreground lost its padding when the back hid.")
            let frames = rule.place([back, front], width: 80, height: 50)
            try check(frames == [nil, LayoutFrame(x: 7, y: 5, width: 20, height: 10)], "The foreground became the background.")

            back.hidden = false
            front.hidden = true
            let other = rule.measure([back, front], width: nil)
            try check(other.width == (byFront ? 9 : 80) && other.height == (byFront ? 8 : 50),
                      "Hiding the foreground substituted the background in foreground sizing.")
            try check(rule.place([back, front], width: 80, height: 50) == [LayoutFrame(width: 80, height: 50), nil],
                      "A hidden foreground changed which slot fills the overlay.")
        }
    }

    private static func visibilitySwapsMatchFreshPlacement() throws {
        for vertical in [true, false] {
            let rule = LayoutStack(vertical: vertical, spacing: 7, align: vertical ? .fill : .baseline,
                                   top: 3, leading: 4, bottom: 5, trailing: 6)
            let root = LayoutItem(.stack(rule))
            func section() -> LayoutItem {
                let section = LayoutItem(.stack(LayoutStack()))
                section.hold([LayoutItem(.leaf { _ in LayoutAnswer(width: 20, height: 12, baseline: 8) })])
                section.width.fills = true
                section.height.fills = true
                return section
            }
            let first = section(), second = section(), neighbor = section()
            second.hidden = true
            root.hold([first, second, neighbor])
            let size = LayoutFrame(width: 180, height: 120)
            let usual = root.measure()
            root.place(size, scale: 2, mirrored: false) { _ in }
            for toggled in [[first, second], [second, neighbor], [first], [first, second, neighbor]] {
                for item in toggled { item.hidden.toggle() }
                for top in LayoutItem.changed(toggled + [root]) { top.placeAgain { _ in } }
                let visible = root.children.filter { !$0.hidden }
                let fresh = LayoutItem(.stack(rule))
                fresh.hold(visible.map { _ in section() })
                fresh.place(size, scale: 2, mirrored: false) { _ in }
                try check(root.measure() == fresh.measure() && visible.map(\.frame) == fresh.children.map(\.frame),
                          "A visibility change diverged from a fresh stack of visible items.")
            }
            try check(usual.height > rule.top + rule.bottom, "The original stack had no content.")
        }
    }

    private struct Random {
        var state: UInt64
        mutating func below(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
    }

    @MainActor
    private final class Leaf {
        var width: Double, height: Double, baseline: Double?
        let wraps: Bool
        var asks = 0
        init(_ width: Double, _ height: Double, baseline: Double? = nil, wraps: Bool = false) {
            self.width = width
            self.height = height
            self.baseline = baseline
            self.wraps = wraps
        }

        func answer(_ proposed: Double?) -> LayoutAnswer {
            asks += 1
            let lines = wraps ? max(1, (width / max(1, proposed ?? width)).rounded(.up)) : 1
            return LayoutAnswer(width: width, height: height * lines, leastWidth: wraps ? min(width, 104) : 0, leastHeight: height * lines, baseline: baseline)
        }
    }

    @MainActor
    private final class Tree {
        let root: LayoutItem
        var leaves: [(item: LayoutItem, leaf: Leaf)] = []
        /// The parts to place again, as the host collects them.
        var moved: [LayoutItem] = []
        var visits = 0
        let containers: Bool
        /// The width of the native view that holds the children of a container
        /// with one of its own, as AppKit would give it.
        private var inside: [ObjectIdentifier: (LayoutFrame) -> Double] = [:]
        private var bars: Set<ObjectIdentifier> = []
        init(_ random: inout Random, depth: Int, containers: Bool = false) {
            self.containers = containers
            root = LayoutItem(.stack(LayoutStack()))
            fill(root, &random, depth)
        }

        private func fill(_ item: LayoutItem, _ random: inout Random, _ depth: Int) {
            var stack = LayoutStack()
            stack.vertical = random.below(2) == 0
            stack.spacing = Double(random.below(12))
            stack.top = Double(random.below(9)); stack.bottom = Double(random.below(9))
            stack.leading = Double(random.below(9)); stack.trailing = Double(random.below(9))
            stack.align = [.start, .center, .end, stack.vertical ? .fill : .baseline, .fill][random.below(5)]
            stack.distribution = [.gravity, .gravity, .gravity, .fill, .equal, .proportional, .spacing, .centering][random.below(8)]
            item.content = .stack(stack)
            var children: [LayoutItem] = []
            let form = containers ? random.below(12) : 11
            let count = form < 2 || form == 5 || form == 6 ? 1 : form == 4 ? 2 : random.below(5)
            for _ in 0..<count {
                let child: LayoutItem
                if depth > 0, random.below(2) == 0 {
                    child = LayoutItem(.stack(stack))
                    fill(child, &random, depth - 1)
                } else {
                    let leaf = Leaf(Double(random.below(300)), Double(1 + random.below(40)),
                                    baseline: random.below(3) == 0 ? nil : Double(random.below(12)), wraps: random.below(3) == 0)
                    child = LayoutItem(.leaf(leaf.answer))
                    child.wraps = leaf.wraps
                    child.growsTaller = random.below(2) == 0
                    leaves.append((child, leaf))
                }
                switch random.below(8) {
                case 0: child.width.fills = true
                case 1: child.width.exact = Double(random.below(200))
                case 2: child.width.least = Double(random.below(200))
                case 3: child.width.most = Double(random.below(200))
                case 4: child.height.fills = true
                default: break
                }
                child.squeeze = [.yield, .standard, .resist][random.below(3)]
                child.hidden = random.below(8) == 0
                children.append(child)
            }
            item.hold(children)
            let insets = LayoutInsets(top: stack.top, leading: stack.leading, bottom: stack.bottom, trailing: stack.trailing)
            switch form {
            case 0: item.content = .container(LayoutFrameContainer(insets: insets))
            case 1: item.content = .container(LayoutViewport(scrollsAcross: random.below(2) == 0, scrollsDown: random.below(2) == 0, openingWidth: 200, openingHeight: 90))
            case 2:
                children.dropFirst(2).forEach { $0.hidden = true }
                let across = random.below(4), down = random.below(8)
                var overlay = LayoutOverlay(insets: insets, across: [.start, .center, .end, .fill][across], down: [.start, .center, .end, .fill][down % 4])
                overlay.sizedByFront = down > 3
                item.content = .container(overlay)
            case 3 where !children.isEmpty:
                let columns = 1 + random.below(3)
                var grid = LayoutGrid()
                grid.columns = (0..<columns).map { _ in [.start, .center, .end, .fill][random.below(4)] }
                grid.cells = children.indices.map { .init(row: $0 / columns, column: $0 % columns, spans: false) }
                if let last = grid.cells.last { grid.cells[grid.cells.count - 1].spans = last.column < columns - 1 }
                grid.rows = (children.count + columns - 1) / columns
                grid.across = stack.spacing
                grid.down = stack.spacing
                item.content = .container(grid)
            case 4:
                let vertical = random.below(2) == 0, divider = 1.0 + Double(random.below(8)), part = 0.2 + 0.1 * Double(random.below(6))
                func pane(_ frame: LayoutFrame, _ i: Int) -> (width: Double, height: Double) {
                    let room = max(0, (vertical ? frame.height : frame.width) - divider), first = (room * part).rounded(), length = i == 0 ? first : room - first
                    return vertical ? (frame.width, length) : (length, frame.height)
                }
                item.content = .container(LayoutSplit(vertical: vertical, minimums: [40, 40], divider: divider) { [weak item] in
                    item.map { item in (0..<2).map { pane(item.frame, $0) } } ?? []
                })
                for (i, child) in children.enumerated() { inside[ObjectIdentifier(child)] = { pane($0, i).width } }
            case 5:
                let chrome = LayoutInsets(top: 20, leading: Double(random.below(9)), bottom: 4, trailing: Double(random.below(9)))
                item.content = .container(LayoutTitledContainer(chrome: chrome, padding: insets))
                inside[ObjectIdentifier(children[0])] = { max(0, $0.width - chrome.leading - chrome.trailing) }
            case 6:
                // A scroll bar that takes room.
                let bar = 11.0 + Double(random.below(6))
                bars.insert(ObjectIdentifier(children[0]))
                item.content = .container(LayoutViewport(scrollsAcross: random.below(2) == 0, openingWidth: 200, openingHeight: 90,
                                                         clip: { (max(0, $0 - bar), $1) }))
                inside[ObjectIdentifier(children[0])] = { max(0, $0.width - bar) }
            default: break
            }
        }

        /// A view's room is known only after a scroll bar has taken its part,
        /// so each bar around a view can ask it once more.
        func askedAtMost(_ item: LayoutItem) -> Int {
            var most = 2, cursor: LayoutItem? = item
            while let view = cursor {
                if bars.contains(ObjectIdentifier(view)) { most += 1 }
                cursor = view.parent
            }
            return most
        }

        /// Every view that is shown, with the width of what it is placed in.
        func rooms() -> [(view: LayoutItem, room: Double)] {
            var all: [(LayoutItem, Double)] = []
            func walk(_ item: LayoutItem) {
                for child in item.children where !child.hidden {
                    all.append((child, inside[ObjectIdentifier(child)]?(item.frame) ?? item.frame.width))
                    walk(child)
                }
            }
            walk(root)
            return all
        }

        /// `share` is how much of the height it needs the tree gets.
        func place(_ width: Double?, share: Double = 1, scale: Double = 2, mirrored: Bool = false) -> [LayoutFrame] {
            var frames: [LayoutFrame] = []
            let size = root.measure(width ?? root.measure().width)
            root.place(LayoutFrame(width: size.width, height: (size.height * share).rounded()), scale: scale, mirrored: mirrored) { _ in visits += 1 }
            for item in moved { item.placeAgain { _ in visits += 1 } }
            moved = []
            func walk(_ item: LayoutItem) {
                frames.append(item.frame)
                for child in item.children where !child.hidden { walk(child) }
            }
            walk(root)
            return frames
        }

        /// The layouts that a walk must have placed at least once.
        static let stacks: [String] = {
            let steps: [String] = [
                "# in a row", "# in a column", "# with too little room", "# with room to spare", "# with a hidden child",
                "# sharing by gravity", "# sharing by fill", "# sharing by equal", "# sharing by proportional",
                "# sharing by spacing", "# sharing by centering",
                "# aligned by start", "# aligned by center", "# aligned by end", "# aligned by fill",
                "natural width in a #", "fill width in a #", "exact width in a #", "minimum width in a #", "maximum width in a #",
                "# with wrapping text", "# with a view that fills down",
            ]
            var all: [String] = ["row aligned by baseline"]
            for stack in ["row", "column"] {
                for step in steps { all.append(step.replacingOccurrences(of: "#", with: stack)) }
            }
            return all
        }()
        static let containers = ["LayoutFrameContainer", "LayoutSplit", "LayoutTitledContainer", "LayoutViewport", "LayoutOverlay", "LayoutGrid", "several columns", "cell across columns"]

        /// Name what the tree shows, once it has been placed.
        func note(_ walk: inout Coverage) {
            func look(_ item: LayoutItem) {
                let shown = item.children.filter { !$0.hidden }
                for child in shown { look(child) }
                guard !shown.isEmpty else { return }
                switch item.content {
                case .leaf: break
                case let .container(container):
                    walk.reach("\(type(of: container))")
                    guard let grid = container as? LayoutGrid else { break }
                    if grid.columns.count > 1, shown.count > 1 { walk.reach("several columns") }
                    if zip(grid.cells, item.children).contains(where: { $0.spans && !$1.hidden }) { walk.reach("cell across columns") }
                case let .stack(stack):
                    let kind = stack.vertical ? "column" : "row"
                    walk.reach("\(kind) aligned by \(stack.align)")
                    if shown.count < item.children.count { walk.reach("\(kind) with a hidden child") }
                    if shown.count > 1 {
                        walk.reach("\(kind) sharing by \(stack.distribution)")
                        let answers = shown.map { $0.measure(stack.vertical ? $0.frame.width : nil) }
                        let used = answers.reduce(stack.spacing * Double(shown.count - 1)) { $0 + (stack.vertical ? $1.height : $1.width) }
                        let room = stack.vertical ? item.frame.height - stack.top - stack.bottom : item.frame.width - stack.leading - stack.trailing
                        if used > room + 1 { walk.reach("\(kind) with too little room") }
                        if used < room - 1 { walk.reach("\(kind) with room to spare") }
                    }
                    for child in shown {
                        let width = child.width
                        let length = width.exact != nil ? "exact" : width.fills ? "fill" : width.least > 0 ? "minimum"
                            : width.most < .infinity ? "maximum" : "natural"
                        walk.reach("\(length) width in a \(kind)")
                        if child.wraps { walk.reach("\(kind) with wrapping text") }
                        if child.height.fills { walk.reach("\(kind) with a view that fills down") }
                        if case let .stack(inner) = child.content { walk.reach("\(inner.vertical ? "column" : "row") in a \(kind)") }
                    }
                }
            }
            look(root)
        }

        func visit(_ body: (LayoutItem, LayoutStack, [LayoutItem]) throws -> Void) rethrows {
            func walk(_ item: LayoutItem) throws {
                guard case let .stack(stack) = item.content else {
                    for child in item.children where !child.hidden { try walk(child) }
                    return
                }
                let shown = item.children.filter { !$0.hidden }
                try body(item, stack, shown)
                for child in shown { try walk(child) }
            }
            try walk(root)
        }
    }

    private static func generatedTreesKeepTheRules() throws {
        var walk = Coverage()
        for seed in 1...80 {
            var random = Random(state: UInt64(seed))
            let tree = Tree(&random, depth: 4)
            let width: Double? = random.below(3) == 0 ? nil : Double(random.below(900))
            let share = [0.5, 1, 1.5][random.below(3)]
            let frames = tree.place(width, share: share)
            for (_, leaf) in tree.leaves { try check(leaf.asks <= 2, "Seed \(seed) asked one view \(leaf.asks) times.") }
            tree.note(&walk)
            try tree.visit { item, stack, views in
                let frame = item.frame
                // A length can hold a stack below what its children need.
                let least = views.map { $0.measure().leastWidth }
                let needs = (stack.vertical ? least.max() ?? 0 : least.reduce(0, +) + stack.spacing * Double(max(0, views.count - 1)))
                    + stack.leading + stack.trailing
                for (i, view) in views.enumerated() {
                    let next = view.frame
                    let at = stack.vertical ? next.y : next.x
                    let start = stack.vertical ? stack.top : stack.leading
                    // Half a pixel on each edge is rounding.
                    try check(at >= start - 0.51, "Seed \(seed) placed a view in the padding.")
                    if i > 0 {
                        let before = views[i - 1].frame
                        let end = stack.vertical ? before.y + before.height : before.x + before.width
                        try check(at >= end + stack.spacing - 0.51, "Seed \(seed) placed views closer than the spacing.")
                    }
                    if needs <= frame.width {
                        try check(next.x >= stack.leading - 0.51 && next.x + next.width <= frame.width - stack.trailing + 0.51,
                                  "Seed \(seed) broke the padding across \(frame.width): \(next).")
                    }
                    try check((next.x * 2).rounded() == next.x * 2 && (next.width * 2).rounded() == next.width * 2,
                              "Seed \(seed) left an edge between pixels.")
                }
            }
            var starts: [ObjectIdentifier: Double] = [:]
            tree.visit { _, _, views in for view in views { starts[ObjectIdentifier(view)] = view.frame.x } }
            let mirrored = tree.place(width, share: share, mirrored: true)
            try tree.visit { item, _, views in
                for view in views {
                    let start = starts[ObjectIdentifier(view)] ?? .nan
                    try check(view.frame.x == item.frame.width - start - view.frame.width, "Seed \(seed) did not mirror a view.")
                }
            }
            try check(mirrored.count == frames.count && zip(frames, mirrored).allSatisfy {
                $0.y == $1.y && $0.height == $1.height && $0.width == $1.width
            }, "Seed \(seed) changed sizes when mirrored.")
        }
        try walk.requireAll(Tree.stacks)
    }

    private static func changesMatchAFreshMeasurement() throws {
        var walk = Coverage()
        let changes = ["visibility", "length", "size"]
        for seed in 1...45 {
            var random = Random(state: UInt64(seed) &* 77)
            let tree = Tree(&random, depth: 4, containers: seed % 2 == 0)
            guard !tree.leaves.isEmpty else { continue }
            for step in 0..<12 {
                let width: Double? = random.below(3) == 0 ? nil : Double(200 + random.below(3) * 150)
                let share = [0.5, 1, 1.5][random.below(3)]
                let before = tree.place(width, share: share)
                tree.note(&walk)
                let (item, leaf) = tree.leaves[random.below(tree.leaves.count)]
                let change = min(2, random.below(4))
                switch change {
                case 0: item.hidden.toggle()
                    if let parent = item.parent { tree.moved += LayoutItem.changed([parent]) }
                case 1: item.width = LayoutBound(least: Double(random.below(90)), fills: random.below(2) == 0)
                    // A length can matter to the parent when the size is the same.
                    tree.moved += LayoutItem.changed([item])
                    if let parent = item.parent { tree.moved += LayoutItem.changed([parent]) }
                default: leaf.width = Double(random.below(300))
                    tree.moved += LayoutItem.changed([item])
                }
                let kept = tree.place(width, share: share)
                walk.reach("\(changes[change]) that moves \(kept == before ? "nothing" : "a view")")
                tree.root.forgetAll()
                try check(kept == tree.place(width, share: share), "Seed \(seed), step \(step) kept an answer that was no longer true.")
            }
        }
        try walk.requireAll(Tree.stacks + Tree.containers + changes.flatMap { ["\($0) that moves nothing", "\($0) that moves a view"] })
    }

    private static func changePlacesOnlyWhatMoves() throws {
        for count in [256, 1_024, 4_096] {
            let leaves = (0..<count).map { _ in Leaf(40, 16) }
            let page = LayoutItem(.stack(LayoutStack()))
            let rows = leaves.map { leaf in
                let row = LayoutItem(.stack(LayoutStack(vertical: false)))
                row.hold([LayoutItem(.leaf(leaf.answer)), LayoutItem(.leaf(Leaf(30, 16).answer))])
                return row
            }
            page.hold(rows)
            var visits = 0
            func place(_ moved: LayoutItem?) {
                let size = page.measure()
                page.place(LayoutFrame(width: 900, height: size.height), scale: 2, mirrored: false) { _ in visits += 1 }
                moved?.placeAgain { _ in visits += 1 }
            }
            place(nil)
            try check(visits == 1 + 3 * count, "Placing \(count) rows visited \(visits) views.")
            visits = 0
            leaves[count / 2].width = 60
            place(LayoutItem.changed([rows[count / 2].children[0]]).first)
            try check(visits <= 5, "A wider text among \(count) rows visited \(visits) views.")
            visits = 0
            leaves[count - 2].height = 32
            place(LayoutItem.changed([rows[count - 2].children[0]]).first)
            try check(visits <= count + 5, "A taller text visited \(visits) views: more than the rows and its own.")
        }
    }

    private static func manyChangesAskAContainerOnce() throws {
        final class Counting: LayoutContainer {
            var asks = 0
            func measure(_ children: [LayoutItem], width: Double?) -> LayoutAnswer {
                asks += 1
                return children.reduce(into: LayoutAnswer()) { $0.width = max($0.width, $1.measure().width); $0.height += $1.measure().height }
            }
            func place(_ children: [LayoutItem], width: Double, height: Double) -> [LayoutFrame?] { children.map { _ in nil } }
        }
        for count in [256, 1_024, 4_096] {
            let leaves = (0..<count).map { _ in Leaf(40, 16) }, container = Counting()
            let page = LayoutItem(.container(container))
            page.hold(leaves.map { LayoutItem(.leaf($0.answer)) })
            _ = page.measure()
            for leaf in leaves { leaf.height = 20; leaf.asks = 0 }
            container.asks = 0
            try check(LayoutItem.changed(page.children).count == 1 && page.measure().height == Double(20 * count), "A change was lost.")
            try check(container.asks == 1 && leaves.allSatisfy { $0.asks == 1 }, "\(count) changes asked their container \(container.asks) times.")
        }
    }

    private static func scrollAreaOpensThenYields() throws {
        let text = LayoutItem(.leaf(Leaf(80, 16).answer)), content = LayoutItem(.leaf(Leaf(60, 900).answer))
        let area = LayoutItem(.container(LayoutViewport(openingHeight: 200)))
        area.hold([content])
        area.growsDown = true
        let inner = LayoutItem(.stack(LayoutStack())), page = LayoutItem(.stack(LayoutStack()))
        inner.hold([area])
        page.hold([text, inner])
        try check(page.measure().firmTall == 224, "The page opened at \(page.measure().firmTall).")
        area.content = .container(LayoutViewport(openingHeight: 200, settled: true))
        _ = LayoutItem.changed([area])
        try check(page.measure().height == 224 && page.measure().firmTall == 24, "The page still asked for \(page.measure()).")
        page.place(LayoutFrame(width: 300, height: 600), scale: 1, mirrored: false) { _ in }
        try check(area.frame.height == 576 && content.frame.height == 900, "The area took \(area.frame.height) of the spare height.")
        // AppKit draws the rows of a list, which has no items.
        let list = LayoutItem(.container(LayoutViewport(scrollsAcross: true, openingHeight: 405)))
        list.growsDown = true
        page.hold([text, list])
        _ = LayoutItem.changed([page])
        try check(page.measure().firmTall == 429 && page.grows, "A page with a list opened at \(page.measure().firmTall).")
        list.height = LayoutBound(exact: 190)
        _ = LayoutItem.changed([list])
        try check(page.measure().firmTall == 214 && list.tall == LayoutItem.Tall(area: true, fixed: true) && page.tall == LayoutItem.Tall(area: true), "A page with a list of a fixed height can use more: \(page.tall).")
        text.height = LayoutBound(fills: true)
        _ = LayoutItem.changed([text])
        try check(page.tall == LayoutItem.Tall(area: true, stretches: true), "A page with a view that fills cannot use more height.")
    }

    private static func containersKeepTheRules() throws {
        var walk = Coverage()
        for seed in 1...40 {
            var random = Random(state: UInt64(seed) &* 131)
            let tree = Tree(&random, depth: 4, containers: true)
            let width: Double? = random.below(3) == 0 ? nil : Double(random.below(900))
            let share = [0.5, 1, 1.5][random.below(3)]
            let frames = tree.place(width, share: share)
            for (item, leaf) in tree.leaves { try check(leaf.asks <= tree.askedAtMost(item), "Seed \(seed) asked one view \(leaf.asks) times.") }
            tree.note(&walk)
            try check(frames.allSatisfy { $0.width >= 0 && $0.height >= 0 && $0.x.isFinite && $0.y.isFinite }, "Seed \(seed) placed a view nowhere.")
            let starts = tree.rooms().map(\.view.frame)
            _ = tree.place(width, share: share, mirrored: true)
            for (start, (view, room)) in zip(starts, tree.rooms()) {
                try check(view.frame.width == start.width && abs(view.frame.x - (room - start.x - start.width)) < 0.51,
                          "Seed \(seed) placed a view at \(view.frame.x) from right to left, and at \(start.x) of \(room) from left to right.")
            }
        }
        try walk.requireAll(Tree.stacks + Tree.containers)
        // A trailing label column, a filling field, and a wide last row.
        let label = Leaf(60, 16, baseline: 12), name = Leaf(90, 16, baseline: 12), field = Leaf(100, 22, baseline: 15), note = Leaf(260, 16)
        let items = [label, field, name, field, note].map { LayoutItem(.leaf($0.answer)) }
        let grid = LayoutItem(.container(LayoutGrid(
            cells: [.init(row: 0, column: 0, spans: false), .init(row: 0, column: 1, spans: false), .init(row: 1, column: 0, spans: false),
                    .init(row: 1, column: 1, spans: false), .init(row: 2, column: 0, spans: true)],
            rows: 3, columns: [.end, .fill])))
        grid.hold(items)
        try check(grid.measure() == LayoutAnswer(width: 260, height: 76, leastWidth: 8, leastHeight: 76, firmWidth: 260, firmHeight: 76, baseline: 15), "The grid asked for \(grid.measure()).")
        grid.place(LayoutFrame(width: 400, height: 76), scale: 1, mirrored: false) { _ in }
        try check(items.map(\.frame) == [
            LayoutFrame(x: 30, y: 3, width: 60, height: 16), LayoutFrame(x: 98, y: 0, width: 302, height: 22),
            LayoutFrame(x: 0, y: 33, width: 90, height: 16), LayoutFrame(x: 98, y: 30, width: 302, height: 22),
            LayoutFrame(x: 140, y: 60, width: 260, height: 16),
        ], "The grid placed its cells at \(items.map(\.frame)).")
        // A filling field over two columns leaves the spare width to the filling one.
        let wide = LayoutItem(.leaf(field.answer)), short = [label, field, name, name].map { LayoutItem(.leaf($0.answer)) }
        wide.width = .init(fills: true)
        let form = LayoutItem(.container(LayoutGrid(
            cells: [.init(row: 0, column: 0, spans: false), .init(row: 0, column: 1, spans: false), .init(row: 0, column: 2, spans: false),
                    .init(row: 1, column: 0, spans: false), .init(row: 1, column: 1, spans: true)],
            rows: 2, columns: [.end, .fill, .start])))
        form.hold(short + [wide])
        form.place(LayoutFrame(width: 400, height: 60), scale: 1, mirrored: false) { _ in }
        try check((short[1].frame.width, short[2].frame.x, wide.frame.width) == (204, 310, 302), "The form gave its widths as \(short.map(\.frame)) and \(wide.frame).")
        try lastLinesLineUp()
    }

    /// A view tells its last line when that counts and only then, also in a box
    /// and when the grid begins to ask for it.
    private static func lastLinesLineUp() throws {
        var last = 12.0, told = 0
        let text = LayoutItem(.leaf { _ in LayoutAnswer() })
        text.content = .leaf { [unowned text] _ in
            guard text.lastLineCounts else { return LayoutAnswer(width: 60, height: last + 4, baseline: 12) }
            told += 1
            return LayoutAnswer(width: 60, height: last + 4, baseline: 12, lastBaseline: last)
        }
        // The least height keeps the size when the text gains a line.
        text.height.least = 60
        let box = LayoutItem(.container(LayoutFrameContainer(insets: LayoutInsets(top: 5)))), beside = leaf(60, 16, baseline: 12)
        box.hold([text])
        var rule = LayoutGrid(cells: [.init(row: 0, column: 0, spans: false), .init(row: 0, column: 1, spans: false)], rows: 1, columns: [.start, .start])
        let grid = LayoutItem(.container(rule))
        grid.hold([box, beside])
        func place() -> Double {
            grid.place(LayoutFrame(width: 128, height: grid.measure(128).height), scale: 1, mirrored: false) { _ in }
            return beside.frame.y
        }
        try check(place() == 5 && told == 0, "On first lines, the view beside is at \(beside.frame.y), after \(told) questions for the last.")
        last = 28
        _ = LayoutItem.changed([text])
        try check(place() == 5 && told == 0, "Another last line moved a row of first lines to \(beside.frame.y).")
        rule.baseline = .last
        grid.content = .container(rule)
        _ = LayoutItem.changed([grid])
        try check(place() == 21 && told == 1, "On last lines, the view beside is at \(beside.frame.y), after \(told) questions.")
        last = 44
        let tops = LayoutItem.changed([text])
        try check(tops.count == 1 && tops[0] === grid && place() == 37, "The text gained a line, and the view beside is at \(beside.frame.y).")
        // The box answers outside the grid, and joins it again.
        grid.hold([])
        _ = LayoutItem.changed([text])
        _ = box.measure()
        grid.hold([box, beside])
        _ = LayoutItem.changed([grid])
        try check(place() == 37, "The box joined the grid, and the view beside is at \(beside.frame.y).")
    }

    private static func row(_ views: [LayoutItem], _ width: Double, _ change: (inout LayoutStack) -> Void = { _ in }) -> [LayoutFrame] {
        var stack = LayoutStack()
        stack.vertical = false
        stack.spacing = 10
        change(&stack)
        let item = LayoutItem(.stack(stack))
        item.hold(views)
        item.place(LayoutFrame(width: width, height: item.measure(width).height), scale: 1, mirrored: false) { _ in }
        return views.map(\.frame)
    }

    private static func leaf(_ width: Double, _ height: Double = 20, baseline: Double? = nil) -> LayoutItem {
        LayoutItem(.leaf(Leaf(width, height, baseline: baseline).answer))
    }

    private static func changeAsksOnlyItsOwnPath() throws {
        for count in [256, 1_024, 4_096] {
            let page = LayoutItem(.stack(LayoutStack()))
            let leaves = (0..<count).map { _ in Leaf(80, 20) }
            let rows = leaves.map { leaf -> LayoutItem in
                let row = LayoutItem(.stack(LayoutStack(vertical: false)))
                row.hold([LayoutItem(.leaf(leaf.answer))])
                return row
            }
            page.hold(rows)
            func place() { page.place(LayoutFrame(width: 400, height: page.measure(400).height), scale: 2, mirrored: false) { _ in } }
            place()
            let before = leaves.reduce(0) { $0 + $1.asks }
            leaves[count / 2].width = 120
            _ = LayoutItem.changed([rows[count / 2].children[0]])
            place()
            let asked = leaves.reduce(0) { $0 + $1.asks } - before
            try check(before == count && asked == 1, "\(count) rows asked \(before), then \(asked) for one change.")
        }
    }

    private static func sharesSpareRoom() throws {
        let views = [leaf(20), leaf(60), leaf(40)]
        views[0].width.fills = true
        views[1].width.fills = true
        views[1].width.most = 70
        // 60 to spare: the capped view takes 10, and the other the rest.
        try check(row(views, 200).map(\.width) == [70, 70, 40], "Spare room was not shared up to the maximum.")
        let filled = [leaf(20), leaf(40), leaf(30)]
        filled[1].width.exact = 40
        filled[2].width.most = 35
        try check(row(filled, 200) { $0.distribution = .fill }.map(\.width) == [105, 40, 35], "Fill did not share among the children that can grow.")
        filled[0].width.most = 20
        try check(row(filled, 200) { $0.distribution = .fill }.map(\.width) == [20, 40, 35], "Room that nobody can take was not left at the end.")
        try check(row([leaf(10), leaf(90)], 110) { $0.distribution = .equal }.map(\.width) == [50, 50], "Equal lengths differ.")
        try check(row([leaf(10), leaf(10), leaf(10)], 110) { $0.distribution = .spacing }.map(\.x) == [0, 50, 100], "Gaps differ.")
    }

    /// `FillAtMost`: the room up to a limit, and the alignment places what is left over.
    private static func fillsUpToALimit() throws {
        let places: [(LayoutStack.Align, Double, Double)] = [(.start, 0, 0), (.center, 100, 40), (.end, 200, 80), (.fill, 0, 0)]
        for (align, x, y) in places {
            for (room, width) in [(300.0, 100.0), (60, 60)] {
                let view = leaf(20), column = LayoutItem(.stack(LayoutStack(vertical: true, align: align)))
                view.width = LayoutBound(most: 100, fills: true)
                column.hold([view])
                column.place(LayoutFrame(width: room, height: 100), scale: 2, mirrored: false) { _ in }
                try check(view.frame.width == width && view.frame.x == (width < room ? x : 0),
                          "In \(room) points aligned at \(align) the view is \(view.frame.width) wide at \(view.frame.x).")
                try check(column.measure().width == 20, "The limit made the content \(column.measure().width) wide.")
            }
            let tall = LayoutItem(.stack(LayoutStack(vertical: true))), line = LayoutItem(.stack(LayoutStack(vertical: false, align: align)))
            tall.hold([leaf(20)])
            tall.height = LayoutBound(most: 40, fills: true)
            line.hold([tall])
            line.place(LayoutFrame(width: 100, height: 120), scale: 2, mirrored: false) { _ in }
            try check(tall.frame.height == 40 && tall.frame.y == y, "Aligned at \(align) the view is \(tall.frame.height) high at \(tall.frame.y).")
        }
        let views = [leaf(20), leaf(20), leaf(20)]
        for view in views { view.width.fills = true }
        views[1].width.most = 50
        try check(row(views, 270).map(\.width) == [100, 50, 100], "The others did not share what the limit leaves.")
    }

    /// A text field or a slider has a height and no width.
    private static func controlWithoutAWidthTakesTheRoom() throws {
        @MainActor func field() -> LayoutItem { LayoutItem(.leaf { _ in var answer = LayoutAnswer(width: 0, height: 20); answer.takesWidth = true; return answer }) }
        let fields = (0..<3).map { _ in field() }
        fields[1].width.exact = 50
        fields[2].width.least = 30
        try check(row([leaf(20)] + fields, 230).map(\.width) == [20, 100, 50, 30],
                  "In a row, only the field that the author gave no width takes the room.")
        let column = LayoutItem(.stack(LayoutStack(vertical: true, align: .start))), alone = field()
        column.hold([alone, leaf(20)])
        column.place(LayoutFrame(width: 200, height: 100), scale: 2, mirrored: false) { _ in }
        try check(alone.frame.width == 200, "A field in a column got the width \(alone.frame.width) of 200.")
    }

    private static func shrinksByClass() throws {
        let title = LayoutItem(.leaf(Leaf(600, 16).answer)), page = LayoutItem(.stack(LayoutStack(vertical: false)))
        page.hold([title, LayoutItem(.leaf(Leaf(100, 16).answer))])
        try check(page.measure().firmWide == 708, "The page asked for \(page.measure().firmWide).")
        title.squeeze = .yield
        _ = LayoutItem.changed([title])
        try check(page.measure().firmWide == 108 + title.measure().leastWidth && page.measure().width == 708,
                  "A title that yields made the window \(page.measure().firmWide) wide.")
        let views = [leaf(100), leaf(100), leaf(200), leaf(100)]
        views[0].squeeze = .yield
        views[0].width.least = 40
        views[3].width.exact = 100
        // 150 too much: the first gives 60, then the next two give 30 and 60.
        try check(row(views, 380).map(\.width) == [40, 70, 140, 100], "The room was not taken in order and in proportion.")
    }

    private static func wrappingTextKeepsAFloor() throws {
        for (least, expected) in [(0.0, [76.0, 104.0]), (150.0, [30.0, 150.0])] {
            let text = LayoutItem(.leaf(Leaf(900, 10, wraps: true).answer))
            text.wraps = true
            text.width = LayoutBound(least: least, fills: true)
            let widths = row([leaf(200), text], 190).map(\.width)
            try check(widths == expected, "Wrapping text got \(widths) in a crowded row.")
        }
    }

    private static func wrapsThenAligns() throws {
        let text = Leaf(300, 10, baseline: 8, wraps: true)
        let body = LayoutItem(.leaf(text.answer))
        body.wraps = true
        body.width.fills = true
        let label = leaf(50, 16, baseline: 12)
        let frames = row([label, body], 170) { $0.align = .baseline }
        try check(frames == [LayoutFrame(x: 0, y: 0, width: 50, height: 16), LayoutFrame(x: 60, y: 4, width: 110, height: 30)],
                  "Text was not wrapped before its baseline was aligned: \(frames).")
    }
}
