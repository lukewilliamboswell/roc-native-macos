import HostCore
import Synchronization

/// One wire-ID use, shared with its producer. The lock keeps the periodic
/// snapshots in the same order as the producer and main-actor events.
package final class ServiceRequestCapture: Sendable {
    package enum Action: String, Sendable {
        case effect, cancelEffect, teardownEffects
        case progressHttpPosted, finishHttpPosted, deliverWorkPosted, fileAnswerPosted, storageAnswerPosted
        case progressHttp, finishHttp, expireHttp, deliverWork, fileAnswer, storageAnswer, fire, answer
    }

    private struct State {
        var steps = 0
        var phase: Int64 = 0
        var posted: Int64 = 0
        var progress: Int64 = 0
    }

    private let session: Observe
    private let instance: String
    private let identity: [Int64]
    private let prefix: [Int64]
    private let state = Mutex(State())

    init(_ session: Observe, key: Int64, request: ServiceRequest, kind: UInt16, allowsUpdates: Bool) {
        self.session = session
        instance = "request-\(key)"
        identity = [Int64(request.id), Int64(request.sequence)]
        prefix = [1, 1] + identity + [Int64(kind), allowsUpdates ? 1 : 0]
        snapshot(State())
        record(.effect)
    }

    private func snapshot(_ current: State) {
        session.step("service_requests", instance, "", prefix + [current.phase, current.posted, current.progress])
    }

    package func record(_ action: Action, args: [Int64] = []) {
        state.withLock { current in
            session.step("service_requests", instance, action.rawValue, identity + args)
            switch action {
            case .effect: current.phase = 1
            case .cancelEffect: current.phase = 3
            case .teardownEffects: current.phase = 4
            case .progressHttpPosted: current.progress = 1
            case .finishHttpPosted, .deliverWorkPosted, .fileAnswerPosted, .storageAnswerPosted:
                current.posted = 1
            case .progressHttp, .finishHttp, .expireHttp, .deliverWork, .fileAnswer, .storageAnswer, .fire, .answer:
                if args[1] == 1 { current.phase = args[0] == 7 ? 5 : 2 }
            }
            current.steps += 1
            if current.steps == 200 {
                snapshot(current)
                current.steps = 0
            }
        }
    }

    package func delivery(_ delivery: ServiceDelivery, kind: UInt16, tag: UInt16) {
        let action: Action
        switch (kind, tag) {
        case (1, 26): action = .progressHttp
        case (1, 7): action = .expireHttp
        case (1, _): action = .finishHttp
        case (8, _): action = .deliverWork
        case (11, _), (13, _), (14, _): action = .fileAnswer
        case (2, _), (17, _): action = .storageAnswer
        case (3, _), (4, _): action = .fire
        default: action = .answer
        }
        record(action, args: [Int64(tag), delivery.last ? 1 : 0, Int64(delivery.handles.count),
                              Int64(delivery.request.id), Int64(delivery.request.sequence)])
    }
}
