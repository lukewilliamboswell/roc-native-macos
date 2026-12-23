import AppKit
import HostCore
import HostObserve

/// A view whose origin is its top-left, so a scroll area's content starts at the top.
@MainActor
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSView {
    /// Put `views` in this order among the subviews, which is the order
    /// VoiceOver reads them in. Each stays attached, so a field being edited
    /// keeps its editor.
    func orderSubviews(as views: [NSView]) {
        var next = 0
        for view in subviews where next < views.count && view === views[next] { next += 1 }
        guard next < views.count else { return }
        let places = SubviewPlaces(views)
        withExtendedLifetime(places) {
            sortSubviews({ first, second, context in
                guard let context else { return .orderedSame }
                let places = Unmanaged<SubviewPlaces>.fromOpaque(context).takeUnretainedValue()
                let a = places[first], b = places[second]
                return a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
            }, context: Unmanaged.passUnretained(places).toOpaque())
        }
    }
}

/// A view that AppKit added to the parent itself goes first.
private final class SubviewPlaces {
    private var places: [ObjectIdentifier: Int] = [:]

    init(_ views: [NSView]) {
        for (index, view) in views.enumerated() { places[ObjectIdentifier(view)] = index }
    }

    subscript(view: NSView) -> Int { places[ObjectIdentifier(view)] ?? -1 }
}

/// A scroll view that takes the window's slack. Once the window has been
/// sized for its opening preferences (`settled`), the window sizes it
/// within its frame bounds.
@MainActor
class Box: NSScrollView {
    var settled = false
}

@MainActor
func insetPins(for child: NSView, in parent: NSView, _ insets: [Double]) -> [NSLayoutConstraint] {
    [
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets[0]),
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets[1]),
        parent.trailingAnchor.constraint(equalTo: child.trailingAnchor, constant: insets[3]),
        parent.bottomAnchor.constraint(equalTo: child.bottomAnchor, constant: insets[2]),
    ]
}

extension Host {
    // MARK: Constraints the host owns

    /// A side's `Length`: its size constraints, and how it hugs. `fill` hugs
    /// least, so the view takes its stack's spare room along the stack, and
    /// is stretched to the stack across it (`arrange`).
    func setLength(_ view: NSView, _ n: Node, _ axis: NSLayoutConstraint.Orientation, _ value: String?) {
        let word = value ?? "auto"
        let side = axis == .horizontal ? "width" : "height"
        var exact: CGFloat?
        var least: CGFloat?
        var most: CGFloat?
        var fills = false
        let parts = word.split(separator: ":").map(String.init)
        switch parts.first ?? "" {
        case "auto" where parts.count == 1: break
        case "fill" where parts.count == 1: fills = true
        case "fill-at-least" where parts.count == 2: fills = true; least = Host.points(parts[1], side)
        case "fixed" where parts.count == 2: exact = Host.points(parts[1], side)
        case "at-least" where parts.count == 2: least = Host.points(parts[1], side)
        case "at-most" where parts.count == 2: most = Host.points(parts[1], side)
        case "between" where parts.count == 3:
            least = Host.points(parts[1], side)
            most = Host.points(parts[2], side)
        default: fatal("\(side) \(word) is not in the grammar")
        }
        setSize(view, "\(side)-exact", exact)
        setSize(view, "\(side)-least", least)
        setSize(view, "\(side)-most", most)
        (view as? Label)?.fix(axis, at: exact)
        let natural = axis == .horizontal ? n.natural?.hugWidth : n.natural?.hugHeight
        view.setContentHuggingPriority(fills ? .init(1) : natural ?? .init(250), for: axis)
        if let parent = n.parent { markChildren(parent) }
        // Whether a stack is framed depends on its own lengths.
        if view is Stack { markChildren(n) }
    }

    /// Set (or, for nil, drop) one of a view's size constraints, by purpose:
    /// `KEY-exact`, `KEY-least` and `KEY-most` bound a side; opening sizes
    /// are preferences for a scroll area's starting dimensions.
    func setSize(_ view: NSView, _ key: String, _ value: CGFloat?, priority: NSLayoutConstraint.Priority = .required) {
        let id = ObjectIdentifier(view)
        constraints[id]?[key]?.isActive = false
        constraints[id]?[key] = nil
        guard let value else { return }
        let anchor = (key.hasPrefix("width") || key == "opening-width") ? view.widthAnchor : view.heightAnchor
        let c: NSLayoutConstraint
        if key.hasSuffix("-least") {
            c = anchor.constraint(greaterThanOrEqualToConstant: value)
        } else if key.hasSuffix("-most") {
            c = anchor.constraint(lessThanOrEqualToConstant: value)
        } else {
            c = anchor.constraint(equalToConstant: value)
        }
        c.priority = priority
        // A view its stack places by frame keeps the constraint for when
        // it is arranged again (Frames.swift).
        c.isActive = !framedViews.contains(id)
        constraints[id, default: [:]][key] = c
    }

    /// Stretch `view` across `stack` (its width in a vertical stack, its
    /// height in a horizontal one), inside the stack's padding, or stop.
    func setFill(_ view: NSView, in stack: NSStackView, _ on: Bool) {
        let id = ObjectIdentifier(view)
        if let c = constraints[id]?["fill"], !on || c.secondItem !== stack {
            c.isActive = false
            constraints[id]?["fill"] = nil
        }
        guard on else { return }
        let vertical = stack.orientation == .vertical
        let inset = vertical ? -(stack.edgeInsets.left + stack.edgeInsets.right) : -(stack.edgeInsets.top + stack.edgeInsets.bottom)
        if let c = constraints[id]?["fill"] {
            c.constant = inset
            c.isActive = true
        } else {
            let c = vertical
                ? view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inset)
                : view.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: inset)
            c.isActive = true
            constraints[id, default: [:]]["fill"] = c
        }
    }

    /// Note that `n`'s children or text changed, once per layout pass
    /// however many of them did (a list's million rows).
    func markChildren(_ n: Node, structure: Bool = false) {
        if structure, let owner = window(of: n) {
            owner.loopDirty = true
            if trackingWork { owner.syncChanges.changeChildren(of: n) }
        }
        mark(n, .layout)
    }

    /// Note that `child` came or went. A list takes in a new question and moves
    /// nothing for it, so the window is not measured.
    func markChildren(_ n: Node, changed child: Node) {
        if child.name == "ui-list-question" { markState(n) } else { markChildren(n, structure: true) }
    }

    /// Note that `n`'s view has state to take in, such as which rows are
    /// selected, that can't move or resize anything. It is refreshed once in
    /// the pass, and the window is not measured for it.
    func markState(_ n: Node) { mark(n, .state) }

    private func mark(_ n: Node, _ mark: RefreshMark) {
        if n.marked == .none { dirty.append(n) }
        if n.marked != .layout { n.marked = mark }
    }

    func markText(_ n: Node) { markChildren(n) }

    func recordNodeWrite(_ node: Node) {
        if trackingWrites { window(of: node)?.recordWrite(node) }
    }

    /// Bring every view touched by the batch up to date: a text-bearing
    /// control shows its subtree's text, a stack arranges its children's
    /// views, a list applies its row changes. Then size the window: to fit
    /// its content exactly, or, once it holds a scroll area or list, never
    /// smaller than its content needs (the scroll areas take the slack).
    /// A batch that changed no structure, text or layout attribute (a
    /// colour change, the common case of a hover or a timer) skips all of
    /// it: measuring the window rebuilds a constraint solver over every
    /// view, which at 10,000 views takes seconds.
    func syncWindows() {
        let tick = observation
        let syncStart = trackingWork || bench != nil ? HostClock.now() : nil
        let started: Int64?
        if trackingWork, let syncStart {
            started = Int64(HostClock.elapsed(from: tick?.session.origin ?? 0, to: syncStart))
        } else {
            started = nil
        }
        defer {
            if let syncStart {
                let duration = HostClock.elapsed(from: syncStart, to: HostClock.now())
                tick?.syncNs += Int64(duration)
                if bench != nil { probes.report { $0.windowsSynced(duration: duration) } }
            }
        }
        var passes: [ObjectIdentifier: WindowHost.WorkSpan] = [:]
        var arrangeNs: [ObjectIdentifier: Int64] = [:]
        if started != nil {
            // Refresh and measure can reenter the host. This pass owns
            // the batches already applied; a nested sync starts afresh.
            for window in windows {
                recordIdleWork(of: window)
                passes[ObjectIdentifier(window)] = window.beginSyncWork()
            }
        }
        // A trace alone needs only the change count. A capture or sentry
        // also needs a work span for each window.
        let interval = Signposts.begin(.sync(changed: started == nil
            ? windows.reduce(0) { $0 + $1.takeSyncChanges().changed }
            : passes.values.reduce(0) { $0 + $1.changes.changed }))
        defer { interval?.end() }
        let singleArrangeStart = windows.count == 1 && !dirty.isEmpty ? tick?.session.now() : nil
        let measureOwnerRefresh = tick != nil && windows.count > 1
        // Deepest first, so a stack is arranged after the stacks inside it
        // have decided whether they are framed and how big they are; one
        // that changes marks its parent, which a later round arranges.
        while !dirty.isEmpty {
            var seen = Set<ObjectIdentifier>()
            var laidOut = Set<ObjectIdentifier>()
            var owners: [(depth: Int, node: Node)] = []
            let pending = dirty
            dirty = []
            func markOwner(_ owner: Node, _ mark: RefreshMark) {
                if mark == .layout { laidOut.insert(ObjectIdentifier(owner)) }
                guard seen.insert(ObjectIdentifier(owner)).inserted else { return }
                var depth = 0
                var up = owner.parent
                while let u = up { depth += 1; up = u.parent }
                owners.append((depth, owner))
            }
            for start in pending {
                let mark = start.marked
                start.marked = .none
                // The nearest view owns the layout. Tooltips and wrapped
                // list rows also need a refresh after their children change.
                var cursor: Node? = start
                while let c = cursor, c.view == nil || c.name == nil {
                    let owner = elementKind(for: c)?.refreshOwner(c) ?? .ancestor
                    if owner == .selfOnly { break }
                    if owner == .selfAndAncestor { markOwner(c, mark) }
                    cursor = c.parent
                }
                if let owner = cursor { markOwner(owner, mark) }
            }
            owners.sort { $0.depth > $1.depth }
            for (_, owner) in owners {
                guard let window = window(of: owner) else {
                    // App-level declarations update without a layout owner.
                    refresh(owner)
                    continue
                }
                let layout = laidOut.contains(ObjectIdentifier(owner))
                if layout { window.relayout = true }
                let refreshStart = measureOwnerRefresh ? tick?.session.now() : nil
                LayoutCounts.charging(window) {
                    refresh(owner)
                    if layout { remeasureFlows(above: owner) }
                }
                if let tick, let refreshStart {
                    arrangeNs[ObjectIdentifier(window), default: 0] += tick.session.now() - refreshStart
                }
            }
        }
        if let started {
            if let tick, let singleArrangeStart {
                arrangeNs[ObjectIdentifier(primaryWindow)] = tick.session.now() - singleArrangeStart
            }
            for window in windows {
                let key = ObjectIdentifier(window)
                if let work = passes[key] {
                    window.sync((tick, work, started, arrangeNs[key] ?? 0))
                }
            }
        } else {
            for window in windows { window.sync() }
        }
        if !turnQueue.retired, !lifecycle.leaving {
            for window in windows { window.syncSheets(using: self) }
            for window in windows { window.syncAlerts(using: self) }
        }
    }

    /// Make `stack`'s arranged views exactly its node's children's views,
    /// and stretch across the stack each child that fills that way: every
    /// child when the stack's `align` is `fill`, else each whose `width` (in
    /// a vertical stack) or `height` (in a horizontal one) is a fill.
    func arrange(_ stack: NSStackView, _ owner: Node, fillAll: Bool = false, fillAcross: Bool = true) {
        let window = controlWindow(of: owner)
        window.work.arrange += 1
        // Fixed-size children are placed by frame (Frames.swift).
        if let stack = stack as? Stack {
            if let plan = framePlan(stack, owner) { placeByFrame(stack, owner, plan); return }
            unframe(stack, owner)
        }
        var fills: [ObjectIdentifier: Bool] = [:]
        var spacers: [NSView] = []
        let across = stack.orientation == .vertical ? "width" : "height"
        let all = fillAll || owner.attrs["align"] == "fill"
        let views: [NSView] = owner.children.compactMap { child in
            switch child.kind {
            case .element:
                guard let shown = shownNode(child), let v = shown.view else { return nil }
                fills[ObjectIdentifier(v)] = all || (shown.attrs[across] ?? "auto").hasPrefix("fill")
                if shown.elementKind?.stackPlacement(shown) == .spacer { spacers.append(v) }
                return v
            case .comment: return nil
            case .text:
                if child.text.isEmpty { return nil }
                if child.view == nil {
                    let label = Label(labelWithString: "")
                    label.maximumNumberOfLines = 1
                    child.view = label
                    window.work.viewCreate += 1
                }
                (child.view as? Label)?.show(child.text)
                return child.view
            }
        }
        if stack.arrangedSubviews != views {
            let keep = Set(views.map(ObjectIdentifier.init))
            for old in stack.arrangedSubviews where !keep.contains(ObjectIdentifier(old)) {
                stack.removeArrangedSubview(old)
                old.removeFromSuperview()
            }
            // A child that was placed by frame is in the stack but not
            // arranged, and AppKit stops the app if it is taken out again.
            let arranged = Set(stack.arrangedSubviews.map(ObjectIdentifier.init))
            for (i, v) in views.enumerated() {
                if stack.arrangedSubviews.count > i, stack.arrangedSubviews[i] === v { continue }
                if arranged.contains(ObjectIdentifier(v)) { stack.removeArrangedSubview(v) }
                stack.insertArrangedSubview(v, at: i)
            }
            stack.orderSubviews(as: views)
        }
        for v in views { setFill(v, in: stack, fillAcross && (fills[ObjectIdentifier(v)] ?? all)) }
        // Spacers in one stack share its spare room equally, so two of them
        // centre what is between them.
        for (i, v) in spacers.enumerated() {
            let id = ObjectIdentifier(v)
            constraints[id]?["share"]?.isActive = false
            constraints[id]?["share"] = nil
            guard i > 0 else { continue }
            let c = stack.orientation == .horizontal
                ? v.widthAnchor.constraint(equalTo: spacers[0].widthAnchor)
                : v.heightAnchor.constraint(equalTo: spacers[0].heightAnchor)
            c.isActive = true
            constraints[id, default: [:]]["share"] = c
        }
    }
}

extension WindowHost {
    func sync(_ pass: (tick: ObserveTick?, work: WorkSpan,
                       started: Int64, arrange: Int64)? = nil) {
        let full = needsFullLayout
        let layoutStart = full ? pass?.tick?.session.now() : nil
        LayoutCounts.charging(self) {
            measureIfNeeded()
            syncFocus()
            syncPopovers(measure: full)
        }
        if let pass {
            let (tick, span, started, arrange) = pass
            let end = tick?.session.now() ?? Int64(HostClock.now())
            let layout = layoutStart.map { end - $0 } ?? 0
            tick?.layoutNs += layout
            let counts = endSyncWork(span)
            let changes = span.changes
            let id = tick?.recordSync(window: observationID, start: started, end: end, turns: changes.turns,
                                      bytes: changes.bytes, changed: changes.changed, structure: changes.structure,
                                      removed: changes.removed, full: full, mount: changes.mount, arrange: arrange,
                                      layout: layout, paths: changes.paths.joined(separator: "\n"), views: heldViews, work: counts)
            if let tick, let id { tick.session.recordSizeRequests(window: observationID, sync: id, at: end, span.sizeRequests.rows) }
            WorkSentry.current?.report(id: id, changed: changes.changed, removed: changes.removed, mount: changes.mount, paths: changes.paths,
                                        duration: end - started, views: heldViews, work: counts)
        }
        probes.report { $0.layoutEnded(measured: full, at: $1) }
    }

    /// Whether `n` holds a scroll area or list outside any other one. A
    /// vertical stack that does, and whose distribution is `gravity`, fills
    /// its height (`.fill`), so the scroll area, which hugs least, takes the
    /// slack; so does a stack with a child that fills along it. Any other
    /// keeps its children at their natural sizes (`.gravityAreas`).
    func layoutPass(_ n: Node, _ host: Host, _ unsettled: inout [Box], insideScroll: Bool = false) -> Bool {
        let layout = n.elementKind?.windowLayout(n, in: self) ?? .content
        var inside = insideScroll
        var any = false
        switch layout {
        case .branch(let child):
            guard let child else { return false }
            return layoutPass(child, host, &unsettled, insideScroll: insideScroll)
        case .viewport(let box, let measuresChildren):
            if !box.settled { unsettled.append(box) }
            // Rows in a virtualized viewport realize on demand.
            if !measuresChildren { return true }
            inside = true
            any = true
        case .flexible:
            any = true
        case .content, .stack:
            break
        }
        for child in n.children where child.layoutName != nil {
            if layoutPass(child, host, &unsettled, insideScroll: inside) { any = true }
        }
        if !inside, case .stack(let stack) = layout, (n.attrs["distribution"] ?? "gravity") == "gravity" {
            // A child that fills along the stack takes its spare room.
            let along = stack.orientation == .vertical ? "height" : "width"
            let grows = n.children.contains { child in
                guard let shown = host.shownNode(child) else { return false }
                return shown.elementKind?.stackPlacement(shown) == .spacer
                    || (shown.attrs[along] ?? "auto").hasPrefix("fill")
            }
            let distribution: NSStackView.Distribution = grows || (any && stack.orientation == .vertical) ? .fill : .gravityAreas
            if stack.distribution != distribution { stack.distribution = distribution }
        }
        return any
    }
}
