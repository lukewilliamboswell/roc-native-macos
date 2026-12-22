import Foundation

@MainActor
package protocol RequestOwner: AnyObject {
    func cancel(_ id: UInt32) -> Bool
}

@MainActor
package protocol RequestObservation: AnyObject {
    func answer(_ payload: [UInt8], last: Bool)
    func requestCancelled()
    func requestTornDown()
    func requestDelivered(_ delivery: ServiceDelivery, payload: [UInt8])
    func requestFinished()
}

/// Page-owned flights. Every asynchronous answer carries the ticket for
/// the specific use of its wire ID.
@MainActor
package final class Requests {
    package struct Flight {
        package let request: ServiceRequest
        let kind: UInt16
        weak var handler: (any RequestOwner)?
        let startedAt: UInt64
        let allowsUpdates: Bool
        package let observation: (any RequestObservation)?
        var recordEnd: ((String) -> Void)? = nil
        var task: Task<Void, Never>? = nil
        var holdsPending = false
    }

    private let pending: Pending
    private let probes: Probes
    private let effectCountChanged: (Int) -> Void
    private var flights: [UInt32: Flight] = [:]
    private var sequence: UInt64 = 0
    package private(set) var closed = false

    package init(pending: Pending, probes: Probes = .empty, effectCountChanged: @escaping (Int) -> Void = { _ in }) {
        self.pending = pending
        self.probes = probes
        self.effectCountChanged = effectCountChanged
    }

    package subscript(id: UInt32) -> Flight? { flights[id] }

    package func contains(_ request: ServiceRequest) -> Bool { flights[request.id]?.request == request }

    package func begin(_ id: UInt32, kind: UInt16, handler: (any RequestOwner)?, allowsUpdates: Bool,
               observe: (ServiceRequest) -> (any RequestObservation)? = { _ in nil }) {
        precondition(!closed)
        guard flights[id] == nil else { fatal("effect id \(id) is already in flight") }
        sequence += 1
        let request = ServiceRequest(id: id, sequence: sequence)
        let startedAt = HostClock.now()
        flights[id] = Flight(request: request, kind: kind, handler: handler, startedAt: startedAt,
                             allowsUpdates: allowsUpdates, observation: observe(request))
        effectCountChanged(1)
        probes.report { $0.requestStarted(id: id, kind: kind, at: startedAt) }
    }

    package func recordEnd(_ request: ServiceRequest, _ record: @escaping (String) -> Void) {
        guard contains(request) else { return }
        flights[request.id]?.recordEnd = record
    }

    /// Work that can outlive a wire flight, or starts from a command.
    package func claimWork() -> Pending.Request { Pending.Request(pending) }

    package func holdPending(_ request: ServiceRequest) {
        guard let flight = flights[request.id], flight.request == request, !flight.holdsPending else { return }
        pending.begin(.requests)
        flights[request.id]?.holdsPending = true
    }

    package func start(_ request: ServiceRequest, awaitingWork: Bool = false,
               _ operation: @escaping @MainActor @Sendable () async -> Void) {
        guard let flight = flights[request.id], flight.request == request else { return }
        precondition(flight.task == nil)
        if awaitingWork { holdPending(request) }
        flights[request.id]?.task = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    package func stopTask(_ request: ServiceRequest) {
        guard let flight = flights[request.id], flight.request == request else { return }
        flights[request.id]?.task = nil
        flight.task?.cancel()
    }

    package func taskCount(for kinds: [UInt16]) -> Int {
        flights.values.count { $0.task != nil && kinds.contains($0.kind) }
    }

    package func permits(_ delivery: ServiceDelivery) -> Bool {
        guard let flight = flights[delivery.request.id], flight.request == delivery.request else { return false }
        guard delivery.last || flight.allowsUpdates else { fatal("effect \(delivery.request.id) does not allow an update") }
        return true
    }

    package func answered(_ request: ServiceRequest, payload: [UInt8], last: Bool) {
        guard let flight = flights[request.id], flight.request == request else { return }
        flight.observation?.answer(payload, last: last)
        probes.report { $0.requestAnswered(id: request.id, last: last, bytes: payload.count, at: $1) }
    }

    package func delivered(_ delivery: ServiceDelivery, payload: [UInt8]) {
        flights[delivery.request.id]?.observation?.requestDelivered(delivery, payload: payload)
    }

    package func finish(_ request: ServiceRequest) {
        guard contains(request), let flight = take(request.id) else { return }
        flight.observation?.requestFinished()
        reportEnd(flight, outcome: .delivered)
        flight.recordEnd?("turn")
    }

    package func cancel(_ id: UInt32, cancelHeld: (UInt32) -> Bool, drop: (ServiceRequest) -> Void) {
        guard let flight = take(id) else { return }
        flight.recordEnd?("cancelEffect")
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
        effectCountChanged(-active.count)
        for flight in active.values {
            flight.recordEnd?("cancelEffect")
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

    private func take(_ id: UInt32) -> Flight? {
        guard let flight = flights.removeValue(forKey: id) else { return nil }
        effectCountChanged(-1)
        if flight.holdsPending { pending.end(.requests) }
        return flight
    }
}
