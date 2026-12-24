import Foundation
import HostCore

/// When the page gets the reports of requests that say how far they have come
/// (models/job_progress.qnt). Each request has at most one that is due. Requests
/// with the same interval are due together, so they share a turn. One timer serves
/// all of them, and it runs only while a report is due.
@MainActor
package final class ProgressReports {
    /// Takes the newest report from where the producer puts them.
    package typealias Source = @MainActor () -> ProgressSlot.Newest?
    typealias Later = (_ wait: UInt64, _ body: @escaping @MainActor @Sendable () -> Void) -> Timer?

    /// A report that was taken and that the page has yet to get.
    package struct Taken {
        let request: ServiceRequest
        let interval: UInt64
        let newest: ProgressSlot.Newest
    }
    private struct Due {
        let request: ServiceRequest
        let interval: UInt64
        let source: Source
    }
    /// What one interval gives next, by the id of the request.
    private struct Tick {
        let at: UInt64
        var due: [UInt64: Due] = [:]
    }

    private let context: ServiceContext
    private let now: () -> UInt64
    private let later: Later
    /// By interval, in nanoseconds of `now`.
    private var ticks: [UInt64: Tick] = [:]
    /// The interval of each request with a report that is due.
    private var intervals: [UInt64: UInt64] = [:]
    /// When each interval last gave reports.
    private var last: [UInt64: UInt64] = [:]
    private(set) var timer: Timer?
    private var timerAt: UInt64 = 0
    /// A spec holds the clock and gives what is due itself.
    private var isHeld = false

    package init(_ context: ServiceContext, now: @escaping () -> UInt64 = HostClock.now) {
        (self.context, self.now, later) = (context, now, Self.onTimer)
    }

    init(_ context: ServiceContext, now: @escaping () -> UInt64, later: @escaping Later) {
        (self.context, self.now, self.later) = (context, now, later)
    }

    /// When the page gets the next report of `request`, if one is due.
    func dueTime(of request: ServiceRequest) -> UInt64? { intervals[request.id].map { ticks[$0]!.at } }

    /// `source` has a report, and had none before. The page gets the newest when the
    /// interval is over.
    package func heard(from request: ServiceRequest, every milliseconds: UInt32, _ source: @escaping Source) {
        guard context.requests.contains(request), intervals[request.id] == nil else { return }
        let interval = UInt64(milliseconds) * 1_000_000
        if ticks[interval] == nil {
            let now = now()
            // Two reports are never closer than the interval, also after one that was late.
            let next = last[interval].map { $0 + interval } ?? 0
            ticks[interval] = Tick(at: next > now ? next : now + interval)
        }
        ticks[interval]!.due[request.id] = Due(request: request, interval: interval, source: source)
        intervals[request.id] = interval
        setTimer()
    }

    /// The page gets the newest report of `request` in this turn, and not when an
    /// interval is over.
    package func giveNow(_ request: ServiceRequest, _ source: Source) {
        drop(request)
        if let newest = source() { deliver(Taken(request: request, interval: 0, newest: newest)) }
    }

    /// The last answer of `request` comes now. What the page has not read of its
    /// reports comes before it, and shares its turn. `last` closes the source.
    package func end(_ request: ServiceRequest, _ last: Source, _ answer: () -> Void) {
        drop(request)
        guard let newest = last() else { return answer() }
        context.together {
            deliver(Taken(request: request, interval: 0, newest: newest))
            answer()
        }
    }

    /// The request has gone, and with it the report that was due.
    package func drop(_ request: ServiceRequest) {
        guard forget(request) else { return }
        setTimer()
    }

    private func forget(_ request: ServiceRequest) -> Bool {
        guard let interval = intervals.removeValue(forKey: request.id) else { return false }
        ticks[interval]!.due[request.id] = nil
        if ticks[interval]!.due.isEmpty { ticks[interval] = nil }
        return true
    }

    /// Take the reports that are due by `time`, in the order of their requests. A
    /// producer that goes on can't change these. `ending` has the requests that end
    /// by then, each with what closes its source, and their reports come too.
    package func take(dueBy time: UInt64, ending: [(ServiceRequest, Source)] = []) -> [Taken] {
        var ready: [Due] = []
        for (interval, tick) in ticks where tick.at <= time {
            ready += tick.due.values
            ticks[interval] = nil
        }
        for item in ready { intervals[item.request.id] = nil }
        var taken = ready.compactMap { item in
            item.source().map { Taken(request: item.request, interval: item.interval, newest: $0) }
        }
        for (request, last) in ending {
            _ = forget(request)
            if let newest = last() { taken.append(Taken(request: request, interval: 0, newest: newest)) }
        }
        return taken.sorted { $0.request.id < $1.request.id }
    }

    /// Give the page these in one turn. One whose request has gone meanwhile is dropped.
    package func give(_ reports: [Taken]) {
        let now = now()
        last = last.filter { $0.value + $0.key > now }
        for item in reports where item.interval > 0 { last[item.interval] = now }
        if !reports.isEmpty {
            context.woke(reports[0].request)
            context.fromTimer { context.together { reports.forEach(deliver) } }
        }
        setTimer()
    }

    private func deliver(_ item: Taken) {
        guard context.requests.contains(item.request) else { return }
        let work = context.requests[item.request.id]?.work
        // These are the ones before this, or a step's count would depend on how far
        // the job has gone on since.
        work?.count(.progressMade, by: item.newest.made, isKnown: true)
        work?.count(.progressGiven)
        // The page knows of the marks that the job read before it.
        JobTimes.answered(item.newest.time)
        context.answer(item.request, tag: ProgressReport.tag, item.newest.report.body, last: false)
    }

    /// From now on a spec moves the clock, and takes and gives what is due.
    package func hold() {
        isHeld = true
        setTimer()
    }

    package func teardown() {
        (ticks, intervals) = ([:], [:])
        setTimer()
    }

    /// Set the timer for the earliest report. One that is set for a later time, or
    /// for nothing, stops.
    private func setTimer() {
        let at = isHeld ? nil : ticks.values.map { $0.at }.min()
        if let at, timer != nil, timerAt == at { return }
        timer?.invalidate()
        timer = nil
        guard let at else { return }
        timerAt = at
        timer = later(HostClock.elapsed(from: now(), to: at)) { [weak self] in self?.fired() }
    }

    private func fired() {
        timer = nil
        give(take(dueBy: now()))
    }

    private static func onTimer(_ wait: UInt64, _ body: @escaping @MainActor @Sendable () -> Void) -> Timer? {
        let timer = Timer(timeInterval: HostClock.seconds(wait), repeats: false) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
