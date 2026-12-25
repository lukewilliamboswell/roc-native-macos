import AppKit
import HostCore
import HostObserve

/// A view whose origin is its top-left, so a scroll area's content starts at the top.
@MainActor
final class FlippedView: NSView {
    nonisolated override var isFlipped: Bool { true }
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
class Box: RoomScrollView {
    var settled = false { didSet { if settled != oldValue { onRule?() } } }
    /// The opening height of an area that the app gives none.
    class var usualOpeningHeight: Double { 320 }
    lazy var openingHeight: Double = type(of: self).usualOpeningHeight { didSet { if openingHeight != oldValue { onRule?() } } }
    /// Runs when the area's own layout rule changes.
    var onRule: (() -> Void)?
}

extension Host {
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
        let showing = followVisibility()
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
        // Deepest first, so that a new view is complete before its container
        // asks for its size.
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
                if keepsLayout(of: start) { continue }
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
            func arrange(_ window: WindowHost, _ work: () -> Void) {
                let start = measureOwnerRefresh ? tick?.session.now() : nil
                LayoutCounts.charging(window, work)
                if let tick, let start { arrangeNs[ObjectIdentifier(window), default: 0] += tick.session.now() - start }
            }
            holdingOutermostFirst(arrange) {
                for (_, owner) in owners {
                    guard let window = window(of: owner) else {
                        // App-level declarations update without a layout owner.
                        refresh(owner)
                        continue
                    }
                    let layout = laidOut.contains(ObjectIdentifier(owner))
                    if layout { window.relayout = true }
                    arrange(window) { refresh(owner, layout: layout) }
                }
            }
        }
        if !opened.isEmpty { for window in windows { window.settleInChosenSize() } }
        LayoutCounts.charging(primaryWindow) { layoutResized() }
        defer {
            keepOpened()
            reportOverflow()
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
        showWindows(showing)
        if !turnQueue.retired, !lifecycle.leaving {
            for window in windows { window.syncSheets(using: self) }
            for window in windows { window.syncAlerts(using: self) }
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
}
