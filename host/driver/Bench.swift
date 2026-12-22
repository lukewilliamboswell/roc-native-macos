// `ROC_BENCH=1`: how long each turn's phases take, for bench/ harnesses.
//
// Off by default: with the variable unset no bench probe is installed and nothing
// here runs. On, every operation (a mount, an event's turns, a pointer move's
// turns, a timer's turn) is one sample of four phases: the engine call(s),
// applying their commands to the views, laying the window out (`sync`), and
// a forced `displayIfNeeded`, so drawing is counted where it happens rather
// than on the next runloop pass. A spec's `(stats)` step prints them to
// stdout with the view count and peak RSS.

import AppKit
import HostCore

@MainActor
final class Bench: Probe {
    /// One operation's phases, in seconds.
    private struct Sample {
        var engine = 0.0, apply = 0.0, layout = 0.0, display = 0.0, turns = 0, at = 0.0
    }

    private struct Turn {
        let kind: TurnKind
        let start: UInt64
        var engineDone: UInt64 = 0
        var synced = false
        var sample = Sample()
        var eventTime: Double?
    }

    private let launched: UInt64
    private weak var host: Host?
    private var turns: [Turn] = []
    /// A hover group shares one layout pass and one sample at its own depth.
    private var deferred: [Int: Turn] = [:]
    private var hoverTime: Double?

    /// What the HUD summarises over its last second: when each sample
    /// ended, each event's latency to its paint, each pointer move and
    /// whether it lagged, and each operation that drew.
    private var recent: [Sample] = []
    private var latencies: [(at: Double, seconds: Double)] = []
    private var moves: [(at: Double, late: Bool)] = []
    private var draws: [Double] = []
    private weak var hudOwner: WindowHost?
    private var hud: NSTextField?
    private var hudTimer: Timer?
    private var structureChanged = true
    private var targets = 0

    /// The samples by operation, under `KIND` or, once a script has named
    /// a phase (`phase:NAME`), `KIND/NAME`, in the order first seen.
    private var samples: [String: [Sample]] = [:]
    private var order: [String] = []
    /// The spec's phase the samples belong to ("" for none).
    var phase = ""
    /// The most timers alive at once.
    private(set) var peakTimers = 0
    private var firstShown: Double?
    private var firstDisplay = (layout: UInt64(0), display: UInt64(0))

    init(launched: UInt64 = HostClock.now()) { self.launched = launched }

    func attach(_ host: Host) {
        self.host = host
        structureChanged = true
    }

    func turnBegan(_ kind: TurnKind, at: UInt64) {
        var turn = Turn(kind: kind, start: at)
        if kind == .hover {
            if let saved = deferred.removeValue(forKey: turns.count) {
                turn.sample = saved.sample
                turn.eventTime = saved.eventTime
            } else {
                turn.eventTime = hoverTime
            }
            hoverTime = nil
        }
        turns.append(turn)
    }

    func engineReturned(batchBytes: Int, at: UInt64) {
        let current = turns.count - 1
        turns[current].engineDone = at
        turns[current].sample.engine += seconds(from: turns[current].start, to: at)
        turns[current].sample.turns += 1
    }

    func batchApplied(commands: Int, nodesChanged: Int, at: UInt64) {
        guard !turns.isEmpty else { return }
        let current = turns.count - 1
        turns[current].sample.apply += seconds(from: turns[current].engineDone, to: at)
    }

    func layoutEnded(measured: Bool, at: UInt64) {
        if measured { structureChanged = true }
        if !turns.isEmpty { turns[turns.count - 1].synced = true }
    }

    func windowsSynced(duration: UInt64) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].sample.layout += HostClock.seconds(duration)
    }

    func turnEnded(at: UInt64) {
        guard let turn = turns.popLast() else { return }
        let depth = turns.count
        // Ending the owner also discards any unfinished group it entered.
        deferred.removeValue(forKey: depth + 1)
        guard let host, !host.turnQueue.retired else { return }
        if !turn.synced {
            if turn.kind == .hover { deferred[depth] = turn }
            return
        }
        record(turn.sample, kind: turn.kind, eventTime: turn.eventTime, host: host, ended: at)
    }

    func scrolled(duration: UInt64, at: UInt64) {
        guard let host else { return }
        let sample = Sample(layout: HostClock.seconds(duration), turns: 1)
        record(sample, kind: .scroll, eventTime: nil, host: host, ended: at)
    }

    /// Draw at the end of the operation, and keep the completed sample.
    private func record(_ sample: Sample, kind: TurnKind, eventTime: Double?, host: Host, ended: UInt64) {
        var sample = sample
        if sample.layout > 0.0005 { structureChanged = true }
        var at = HostClock.seconds(ended)
        if let owner = host.eventWindow ?? host.activeWindow, owner.window.isVisible {
            let display = owner.displayForBench()
            sample.display = HostClock.seconds(display.duration)
            at = HostClock.seconds(display.end)
            if display.drawing { draws.append(at) }
        }
        sample.at = at
        let key = phase.isEmpty || kind == .mount ? kind.name : "\(kind.name)/\(phase)"
        if samples[key] == nil { order.append(key) }
        samples[key, default: []].append(sample)
        recent.append(sample)
        if let eventTime { latencies.append((at, max(0, at - eventTime))) }
        timerCountChanged(host.liveTimerCount)
    }

    /// A move lagged if it waited more than a 60 Hz frame for the main thread.
    func pointerMoved(eventTime: Double, at: UInt64) {
        let now = HostClock.seconds(at)
        moves.append((now, now - eventTime > 1.0 / 60))
    }

    func hoverDispatched(eventTime: Double) { hoverTime = eventTime }
    func timerCountChanged(_ count: Int) { peakTimers = max(peakTimers, count) }

    private func seconds(from start: UInt64, to end: UInt64) -> Double {
        HostClock.seconds(HostClock.elapsed(from: start, to: end))
    }

    // MARK: Live HUD

    /// A small panel over the window's top-right corner, refreshed twice a
    /// second from a host timer: the engine is never asked, so the HUD does
    /// not perturb what it shows. It is a borderless child window ordered
    /// above the app's, which never becomes key and lets the mouse through,
    /// so it is outside the content's layout and hit testing, and never
    /// takes focus. (AppKit does not support views added to a window's
    /// frame view.)
    func startHUD() {
        guard let host, hud == nil else { return }
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .white
        label.drawsBackground = true
        label.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.72)
        label.maximumNumberOfLines = 0
        let panel = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = label
        let owner = host.activeWindow ?? host.primaryWindow
        hudOwner = owner
        owner.window.addChildWindow(panel, ordered: .above)
        hud = label
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self, weak host] _ in
            MainActor.assumeIsolated {
                guard let self, let host else { return }
                self.refreshHUD(host)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hudTimer = timer
        refreshHUD(host)
    }

    func follow(_ owner: WindowHost) {
        guard let panel = hud?.window, let host, hudOwner !== owner else { return }
        hudOwner?.window.removeChildWindow(panel)
        hudOwner = owner
        owner.window.addChildWindow(panel, ordered: .above)
        refreshHUD(host)
    }

    func detach(_ host: Host) {
        guard self.host === host else { return }
        self.host = nil
        deferred.removeAll()
        hoverTime = nil
        hudTimer?.invalidate()
        hudTimer = nil
        if let panel = hud?.window {
            hudOwner?.window.removeChildWindow(panel)
            hudOwner = nil
            panel.orderOut(nil)
        }
        hud = nil
    }

    private func refreshHUD(_ host: Host) {
        guard let label = hud, let panel = label.window, let owner = hudOwner else { return }
        let since = HostClock.seconds(HostClock.now()) - 1
        recent.removeAll { $0.at < since }
        latencies.removeAll { $0.at < since }
        moves.removeAll { $0.at < since }
        draws.removeAll { $0 < since }
        if structureChanged {
            // Recounted only after a batch that laid the window out.
            structureChanged = false
            targets = 0
            host.root.walk { if $0.listeners["hover"] != nil { self.targets += 1 } }
        }
        var side = 0
        while (side + 1) * (side + 1) <= targets { side += 1 }
        let grid = side * side == targets && side > 0 ? " (\(side)×\(side))" : ""
        let views = (host.activeWindow ?? host.primaryWindow).work.liveViews
        var lines = ["\(targets) hover targets\(grid) · \(views) views · first display \(firstShown.map { ms($0) } ?? "–") ms"]
        if recent.isEmpty {
            lines.append("idle: nothing changed, nothing drawn")
        } else {
            let paint = latencies.map { $0.seconds }
            lines.append("event→paint ms  p50 \(paint.isEmpty ? "–" : pick(paint, 0.5))  p95 \(paint.isEmpty ? "–" : pick(paint, 0.95))")
            let ops = recent.filter { $0.turns > 0 }
            lines.append("draws/s \(draws.count) · moves/s \(moves.count) (lagging \(moves.filter { $0.late }.count)) · turns/s \(ops.reduce(0) { $0 + $1.turns })")
            lines.append("p95 ms  engine \(pick(ops.map { $0.engine }, 0.95))  apply \(pick(ops.map { $0.apply }, 0.95))  layout \(pick(ops.map { $0.layout }, 0.95))  display \(pick(ops.map { $0.display }, 0.95))")
        }
        lines.append("timers \(host.liveTimerCount) · RSS \(f1(Bench.residentMB())) MB")
        label.stringValue = lines.joined(separator: "\n")
        label.sizeToFit()
        let size = label.frame.size
        // The content area's top-right corner, below the title bar.
        let content = owner.window.contentLayoutRect, window = owner.window.frame
        panel.setFrame(NSRect(x: window.origin.x + content.origin.x + content.size.width - size.width - 8,
                              y: window.origin.y + content.origin.y + content.size.height - size.height - 8,
                              width: size.width, height: size.height), display: true)
    }

    /// One quantile of `seconds`, in milliseconds.
    private func pick(_ seconds: [Double], _ q: Double) -> String {
        guard !seconds.isEmpty else { return "–" }
        let s = seconds.map { Int(($0 * 1_000_000).rounded()) }.sorted()
        return f1(Double(s[min(s.count - 1, Int(Double(s.count - 1) * q + 0.5))]) / 1000)
    }

    /// The resident set size now, in MiB (`task_info`).
    static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(12)  // MACH_TASK_BASIC_INFO_COUNT: 48 bytes of natural_t
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 12) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    /// Report when the window finished its first forced display.
    func windowShown(layout: UInt64, display: UInt64, at: UInt64) {
        if firstShown == nil {
            firstDisplay = (layout, display)
            firstShown = seconds(from: launched, to: at)
        }
        startHUD()
    }

    // MARK: Report

    func report(_ emit: (String) -> Void = { print($0) }) {
        guard let host else { return }
        let views = (host.activeWindow ?? host.primaryWindow).work.liveViews
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let rss = Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
        let size = (host.activeWindow ?? host.primaryWindow).window.contentView?.frame.size ?? .zero
        emit("bench: views \(views) window \(Int(size.width))x\(Int(size.height)) rss-peak-mb \(f1(rss)) timers-peak \(peakTimers) timers-live \(host.liveTimerCount)")
        if let list = host.firstList() {
            // The first list: the table's rows, the rows the host holds
            // nodes for (a windowed list's window) and those with views.
            let columnList = (list as? ListBox).flatMap { $0.hasColumns ? $0 : nil }
            let realized = list.rowModel.rows.filter { row in
                if let outline = list as? OutlineBox { return outline.isRealized(row) }
                return columnList?.isRealized(row) ?? (host.shownView(row) != nil)
            }.count
            emit("bench: list rows \(list.rowCount) drawn \(list.rowModel.rows.count) with-views \(realized)")
        }
        if let shown = firstShown {
            let m = samples["mount"]?.first ?? Sample()
            emit("bench: first-display \(ms(shown)) ms after launch: mount engine \(ms(m.engine)) apply \(ms(m.apply)) layout \(ms(m.layout)) | shown layout \(Self.displayMilliseconds(firstDisplay.layout)) display \(Self.displayMilliseconds(firstDisplay.display))")
        }
        for key in order {
            guard let list = samples[key], !list.isEmpty else { continue }
            let turns = list.reduce(0) { $0 + $1.turns }
            emit("bench: \(key) n \(list.count) turns \(turns)"
                + " | engine \(spread(list.map { $0.engine }))"
                + " | apply \(spread(list.map { $0.apply }))"
                + " | layout \(spread(list.map { $0.layout }))"
                + " | display \(spread(list.map { $0.display }))"
                + " | total \(spread(list.map { $0.engine + $0.apply + $0.layout + $0.display }))")
        }
    }

    /// `p50/p95/max` in milliseconds, sorted as whole microseconds.
    private func spread(_ seconds: [Double]) -> String {
        // Round the phase sum back to clock ticks before rounding to
        // microseconds. Floating-point sums can fall just below a half.
        let s = seconds.map { (Int(($0 * 1_000_000_000).rounded()) + 500) / 1_000 }.sorted()
        func at(_ q: Double) -> String {
            let us = s[Int(Double(s.count - 1) * q + 0.5)]
            let tenths = (us + 50) / 100
            return "\(tenths / 10).\(tenths % 10)"
        }
        return "\(at(0.5))/\(at(0.95))/\(at(1))"
    }

    /// The two presentation intervals come straight from the shared clock.
    /// Round their nanoseconds once so exact half-tenths also match SQLite.
    static func displayMilliseconds(_ ns: UInt64) -> String {
        let tenths = ns / 100_000 + (ns % 100_000 >= 50_000 ? 1 : 0)
        return "\(tenths / 10).\(tenths % 10)"
    }

    private func ms(_ seconds: Double) -> String { f1(seconds * 1000) }

    /// One decimal place, without Foundation's formatters.
    private func f1(_ x: Double) -> String {
        let tenths = Int((x * 10).rounded())
        return "\(tenths / 10).\(abs(tenths % 10))"
    }
}
