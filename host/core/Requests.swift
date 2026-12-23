import Foundation

@MainActor
package protocol RequestOwner: AnyObject {
    func cancel(_ id: UInt64) -> Bool
}

@MainActor
package protocol RequestObservation: AnyObject, Sendable {
    func answer(_ payload: [UInt8], last: Bool)
    func requestCancelled()
    func requestTornDown()
    /// What the request did, or what was still done for it after its end.
    nonisolated func requestWorked(_ part: RequestWork.Part, _ work: WorkCounters)
    func requestDelivered(_ delivery: ServiceDelivery, payload: [UInt8])
    func requestFinished()
}

/// The page's requests in flight, by the id that the engine gave each. Every
/// later request has a larger one.
@MainActor
package final class Requests {
    package struct Flight {
        package let request: ServiceRequest
        let kind: UInt16
        weak var handler: (any RequestOwner)?
        let startedAt: UInt64
        let allowsUpdates: Bool
        /// It tells the app of something until the app cancels it, such as a clock.
        let watches: Bool
        package let observation: (any RequestObservation)?
        package let work: RequestWork?
        var recordEnd: ((String) -> Void)? = nil
        var updateRead: (() -> Void)? = nil
        var task: Task<Void, Never>? = nil
        var holdsPending = false
        /// Its last answer has run, and its turn has yet to end.
        var collectedLast = false
    }

    private let pending: Pending
    private let probes: Probes
    private let effectCountChanged: (Int) -> Void
    private var flights: [UInt64: Flight] = [:]
    /// How many flights of each kind have a task.
    private var tasks: [UInt16: Int] = [:]
    private var lastID: UInt64 = 0
    /// Whether a recording wants the work of each request.
    private let recordsWork: Bool
    /// Where a spec wants the work of all requests.
    package var specWork: RequestCounts?
    package private(set) var closed = false

    package init(pending: Pending, probes: Probes = .empty, recordsWork: Bool = false,
                 effectCountChanged: @escaping (Int) -> Void = { _ in }) {
        self.pending = pending
        self.recordsWork = recordsWork
        self.probes = probes
        self.effectCountChanged = effectCountChanged
    }

    package subscript(id: UInt64) -> Flight? { flights[id] }

    /// The number of the last request that began.
    package var latest: UInt64 { lastID }

    /// The requests that began after this number, are still open and end by
    /// themselves, besides those of one kind.
    package func open(since number: UInt64, besides kind: UInt16? = nil) -> [ServiceRequest] {
        flights.values.filter { $0.request.id > number && !$0.watches && $0.kind != kind }.map(\.request)
    }

    package func contains(_ request: ServiceRequest) -> Bool { flights[request.id] != nil }

    package func begin(_ id: UInt64, kind: UInt16, handler: (any RequestOwner)?, allowsUpdates: Bool,
               watches: Bool = false, observe: (ServiceRequest) -> (any RequestObservation)? = { _ in nil }) {
        precondition(!closed)
        guard id > lastID else { fatal("the engine used the request id \(id) again") }
        lastID = id
        let request = ServiceRequest(id: id)
        let startedAt = HostClock.now(), observation = observe(request)
        flights[id] = Flight(request: request, kind: kind, handler: handler, startedAt: startedAt,
                             allowsUpdates: allowsUpdates, watches: watches, observation: observation, work: countedWork(for: observation))
        effectCountChanged(1)
        probes.report { $0.requestStarted(id: id, kind: kind, at: startedAt) }
    }

    package func recordEnd(_ request: ServiceRequest, _ record: @escaping (String) -> Void) {
        guard contains(request) else { return }
        flights[request.id]?.recordEnd = record
    }

    /// Call `body` after each turn that had an answer of `request` but its last one.
    package func whenRead(_ request: ServiceRequest, _ body: @escaping () -> Void) {
        guard contains(request) else { return }
        flights[request.id]?.updateRead = body
    }

    /// Nil when nothing wants the counts. A command has no flight, so its
    /// service keeps the object and ends it.
    package func countedWork(for observation: (any RequestObservation)?) -> RequestWork? {
        let recorded = recordsWork ? observation : nil
        guard recorded != nil || specWork != nil else { return nil }
        return RequestWork(total: specWork, record: recorded?.requestWorked)
    }

    /// Work that can outlive a wire flight, or starts from a command.
    package func claimWork() -> Pending.Request { Pending.Request(pending) }

    /// Claims that are still held.
    package var claims: Int { pending.requests }

    /// Whether nothing is under way that holds no claim (`Pending.isQuiet`).
    package var isQuiet: Bool { pending.isQuiet }

    package func holdPending(_ request: ServiceRequest) {
        guard let flight = flights[request.id], !flight.holdsPending else { return }
        pending.begin(.requests)
        flights[request.id]?.holdsPending = true
    }

    package func start(_ request: ServiceRequest, awaitingWork: Bool = false,
               _ operation: @escaping @MainActor @Sendable () async -> Void) {
        guard let flight = flights[request.id] else { return }
        precondition(flight.task == nil)
        if awaitingWork { holdPending(request) }
        tasks[flight.kind, default: 0] += 1
        flights[request.id]?.task = Task { @MainActor [work = flight.work] in
            work?.count(.mainWake)
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    /// Run `operation` without the main thread, which it wakes itself when it has
    /// an answer.
    package func start(offMain request: ServiceRequest, _ operation: @escaping @Sendable () async -> Void) {
        guard let flight = flights[request.id] else { return }
        precondition(flight.task == nil)
        tasks[flight.kind, default: 0] += 1
        flights[request.id]?.task = Task.detached { await operation() }
    }

    package func stopTask(_ request: ServiceRequest) {
        guard let flight = flights[request.id] else { return }
        taskLeft(flight)
        flights[request.id]?.task = nil
        flight.task?.cancel()
    }

    package func taskCount(for kinds: [UInt16]) -> Int {
        kinds.reduce(0) { $0 + (tasks[$1] ?? 0) }
    }

    private func taskLeft(_ flight: Flight) {
        if flight.task != nil { tasks[flight.kind]! -= 1 }
    }

    package func permits(_ delivery: ServiceDelivery) -> Bool {
        guard let flight = flights[delivery.request.id], !flight.collectedLast else { return false }
        guard delivery.last || flight.allowsUpdates else { fatal("effect \(delivery.request.id) does not allow an update") }
        return true
    }

    /// The last answer of `request` has run. No other one may.
    package func collectedLast(_ request: ServiceRequest) {
        guard contains(request) else { return }
        flights[request.id]!.collectedLast = true
    }

    package func answered(_ request: ServiceRequest, payload: [UInt8], last: Bool) {
        guard let flight = flights[request.id] else { return }
        if last { flight.work?.end() }
        flight.observation?.answer(payload, last: last)
        probes.report { $0.requestAnswered(id: request.id, last: last, bytes: payload.count, at: $1) }
    }

    package func delivered(_ delivery: ServiceDelivery, payload: [UInt8]) {
        guard let flight = flights[delivery.request.id] else { return }
        flight.observation?.requestDelivered(delivery, payload: payload)
        if !delivery.last { flight.updateRead?() }
    }

    package func finish(_ request: ServiceRequest) {
        guard contains(request), let flight = take(request.id) else { return }
        flight.observation?.requestFinished()
        reportEnd(flight, outcome: .delivered)
        flight.recordEnd?("turn")
    }

    package func cancel(_ id: UInt64, cancelHeld: (UInt64) -> Bool, drop: (ServiceRequest) -> Void) {
        guard let flight = take(id) else { return }
        flight.recordEnd?("cancelEffect")
        flight.work?.end()
        flight.observation?.requestCancelled()
        reportEnd(flight, outcome: .cancelled)
        drop(flight.request)
        flight.task?.cancel()
        if !cancelHeld(id) { _ = flight.handler?.cancel(id) }
    }

    package func teardown() {
        guard !closed else { return }
        closed = true
        let active = flights
        flights.removeAll()
        tasks.removeAll()
        effectCountChanged(-active.count)
        for flight in active.values {
            flight.recordEnd?("cancelEffect")
            flight.work?.end()
            flight.observation?.requestTornDown()
            reportEnd(flight, outcome: .tornDown)
            flight.task?.cancel()
            if flight.holdsPending { pending.end(.requests) }
        }
    }

    private func reportEnd(_ flight: Flight, outcome: RequestEnd) {
        probes.report {
            $0.requestEnded(id: flight.request.id, kind: flight.kind, outcome: outcome,
                            elapsed: HostClock.elapsed(from: flight.startedAt, to: $1), at: $1)
        }
    }

    private func take(_ id: UInt64) -> Flight? {
        guard let flight = flights.removeValue(forKey: id) else { return nil }
        effectCountChanged(-1)
        taskLeft(flight)
        if flight.holdsPending { pending.end(.requests) }
        return flight
    }
}
