import Foundation
import HostCore

/// Names what the start of the app spends the main thread's time on, until its
/// first window is drawn. The phases follow each other without a gap. Inside
/// the first mount, whatever happens for the first time has a span as well,
/// because AppKit prepares much when it first makes a control or a window.
/// See docs/captures.adoc, "How the app started".
@MainActor
package final class LaunchSpans {
    package enum Phase: String {
        /// From the start of the process to the first line of the host.
        case process
        /// Reading the settings and starting the recording.
        case host
        case application
        case menus
        /// From `NSApplication.run` until AppKit has finished launching.
        case appkit
        /// The page's services, before the engine starts.
        case page
        /// The first turn.
        case mount
        /// Showing the window.
        case present
        /// The rest of that run loop pass, in which AppKit draws the window.
        case draw
    }

    private let record: (String, Int64, Int64) -> Void
    private let now: () -> Int64
    private var phase: Phase
    private var began: Int64
    private var seen: Set<String> = []
    private var measuring = false

    init(from start: Int64, _ phase: Phase, now: @escaping () -> Int64, record: @escaping (String, Int64, Int64) -> Void) {
        self.phase = phase
        began = start
        self.now = now
        self.record = record
    }

    package func enter(_ next: Phase, at: Int64? = nil) {
        let at = at ?? now()
        record("launch-\(phase.rawValue)", began, at)
        phase = next
        began = at
    }

    /// Only a window that is shown can have been drawn.
    func end(at: Int64) -> Bool {
        guard phase == .draw else { return false }
        record("launch-\(phase.rawValue)", began, at)
        return true
    }

    /// Do `work`, with a span when it is the first of its name in the first
    /// turn. One inside another belongs to the outer one.
    package func first<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard phase == .mount, !measuring, seen.insert(name).inserted else { return try work() }
        measuring = true
        let start = now()
        defer {
            measuring = false
            record("first-\(name)", start, now())
        }
        return try work()
    }

    /// The process's start on the host's clock.
    static func processStart() -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let started = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        let ago = Date().timeIntervalSince1970 - started
        let now = HostClock.now()
        // The wall clock may have been set since.
        guard ago >= 0, ago < 60, UInt64(ago * 1_000_000_000) <= now else { return nil }
        return now - UInt64(ago * 1_000_000_000)
    }
}

extension Observe {
    /// Record the phases from here on. `launched` is the time of the host's
    /// first line.
    @MainActor package func beginLaunch(at launched: UInt64) {
        func relative(_ time: UInt64) -> Int64 { Int64(time) - Int64(origin) }
        let main = relative(launched)
        let process = LaunchSpans.processStart().map(relative)
        let spans = LaunchSpans(from: process.map { min($0, main) } ?? main, process == nil ? .host : .process,
                                now: { [unowned self] in now() }) { [unowned self] name, start, end in
            writer.record(.spans, ObserveRecord([ui, start, nextID(), 0, end], [name]).bytes)
        }
        if process != nil { spans.enter(.host, at: main) }
        launch = spans
    }

    @MainActor package func endLaunch(at: Int64? = nil) {
        guard let launch else { return }
        if launch.end(at: at ?? now()) { self.launch = nil }
    }

    @MainActor package static func first<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard let launch = current?.launch else { return try work() }
        return try launch.first(name, work)
    }
}
