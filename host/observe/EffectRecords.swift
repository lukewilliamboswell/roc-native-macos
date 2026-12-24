import HostCore
import Synchronization

/// The lifecycle of one request or command. The main actor moves it, except
/// that file work says itself when it starts (`EffectObservation.begin`). A late
/// result describes a queue crossing without reopening a cancelled one.
package struct EffectRecords {
    enum Phase: String {
        case fresh, waiting, asked, queued, running, answered, timedOut, cancelled, delivered
    }

    package enum Action: String {
        case wait, effect, startWork, post, progress, finishHttp, complete, workerReplied
        case timedOut, cancelEffect, send, teardownEffects, resultPosted, resultDelivered
    }

    private(set) var phase: Phase = .fresh

    /// Return the new author-facing row, if any. Cancelling a reply already
    /// queued for Roc drops the delivery but never supplies a second outcome.
    mutating func apply(_ action: Action) -> ObservedEffect.Event? {
        switch (phase, action) {
        case (.fresh, .wait):
            phase = .waiting
            return .waiting
        case (.fresh, .effect), (.waiting, .effect):
            phase = .asked
            return .requested
        case (.asked, .startWork):
            phase = .queued
            return .queued
        case (.queued, .post):
            phase = .running
            return .started
        case (.asked, .progress), (.running, .progress):
            return .progress
        case (.asked, .complete), (.queued, .complete), (.running, .complete),
             (.asked, .finishHttp), (.running, .finishHttp), (.running, .workerReplied):
            phase = .answered
            return .completed
        case (.asked, .timedOut), (.queued, .timedOut), (.running, .timedOut):
            phase = .timedOut
            return .timedOut
        case (.answered, .send), (.timedOut, .send):
            phase = .delivered
            return .delivered
        case (.waiting, .cancelEffect), (.waiting, .teardownEffects),
             (.asked, .cancelEffect), (.queued, .cancelEffect), (.running, .cancelEffect),
             (.asked, .teardownEffects), (.queued, .teardownEffects), (.running, .teardownEffects):
            phase = .cancelled
            return .cancelled
        case (.answered, .cancelEffect), (.timedOut, .cancelEffect),
             (.answered, .teardownEffects), (.timedOut, .teardownEffects):
            phase = .cancelled
            return nil
        default:
            return nil
        }
    }
}

extension ObservedEffect {
    func transition(_ action: EffectRecords.Action, outcome: ObserveOutcome) {
        session.step("effect_records", instance, action.rawValue, [id, Int64(modelled), outcome.rawValue])
    }

    /// Taken on the producing thread, before hopping to the main actor.
    package func resultPosted(_ outcome: ObserveOutcome) {
        transition(.resultPosted, outcome: outcome)
        switch modelled {
        case 1: requestCapture?.record(.finishHttpPosted)
        case 8: requestCapture?.record(.deliverWorkPosted)
        case 13: requestCapture?.record(.fileAnswerPosted)
        default: break
        }
    }
}

/// The producer takes both timestamps on its own queue. Its interval and
/// posted result exist even if the main actor can no longer accept them.
package struct EffectJob: Sendable {
    package let token: ObservedEffect
    let start: Int64

    package init(_ token: ObservedEffect) { self.init(token, start: token.now()) }

    fileprivate init(_ token: ObservedEffect, start: Int64) {
        self.token = token
        self.start = start
    }

    package struct Result: Sendable {
        let key: Int64
        let outcome: ObserveOutcome
        let end: Int64
    }

    /// Record this part of a job that goes on elsewhere.
    @discardableResult
    package func pause() -> Int64 {
        let end = token.now()
        token.span(.job, thread: Observe.threadID(), start: start, end: end)
        return end
    }

    package func finish(_ outcome: ObserveOutcome) -> Result {
        let end = pause()
        return Self.end(token, outcome, at: end)
    }

    /// The outcome of a job whose parts were recorded with `pause`.
    package static func end(_ token: ObservedEffect, _ outcome: ObserveOutcome, at end: Int64? = nil) -> Result {
        let end = end ?? token.now()
        token.resultPosted(outcome)
        return Result(key: token.key, outcome: outcome, end: end)
    }
}

package final class EffectObservation: Sendable {
    package let token: ObservedEffect
    /// Held while a row is written, so that rows and transitions have one order.
    private let records: Mutex<EffectRecords>
    /// When the work of an accepted result ended.
    @MainActor private var workEnded: Int64?

    @MainActor package init(_ session: Observe, id: UInt64?, kind: UInt16, request: ServiceRequest? = nil, allowsUpdates: Bool = false) {
        records = Mutex(EffectRecords())
        token = ObservedEffect(session, id: id, kind: kind, request: request, allowsUpdates: allowsUpdates)
        session.step("effect_records", token.instance, "", [1, token.id, Int64(token.modelled)])
        step(.effect)
    }

    /// A posted request waits for a slot from now on.
    @MainActor package init(_ session: Observe, ticket: UInt64, kind: UInt16) {
        records = Mutex(EffectRecords())
        token = ObservedEffect(session, ticket: ticket, kind: kind)
        session.step("effect_records", token.instance, "", [1, token.id, Int64(token.modelled)])
        step(.wait)
    }

    /// The request of `waited` is sent now.
    @MainActor package init(sending waited: EffectObservation, request: ServiceRequest, allowsUpdates: Bool) {
        let state = waited.records.withLock { $0 }
        records = Mutex(state)
        token = ObservedEffect(sending: waited.token, request: request, allowsUpdates: allowsUpdates)
        step(.effect)
    }

    @MainActor
    package func step(_ action: EffectRecords.Action, at: Int64? = nil, outcome: ObserveOutcome = .ok, bytes: Int = 0) {
        records.withLock { records in
            token.transition(action, outcome: outcome)
            guard let event = records.apply(action) else { return }
            let turn = event == .waiting || event == .requested || event == .delivered ? token.session.currentTurn : 0
            let terminal = event == .completed || event == .cancelled || event == .timedOut
            token.record(event, at: at, turn: turn, bytes: bytes, outcome: terminal ? outcome : nil)
        }
    }

    /// The work starts on this thread, now that it has its place. A recording
    /// of a hang then shows what was running. Nil when the request was
    /// cancelled first.
    package func begin() -> EffectJob? {
        records.withLock { records in
            guard records.phase == .queued else { return nil }
            let start = token.now()
            token.transition(.post, outcome: .ok)
            guard let event = records.apply(.post) else { return nil }
            token.record(event, thread: Observe.threadID(), at: start)
            return EffectJob(token, start: start)
        }
    }

    @MainActor
    package func accept(_ result: EffectJob.Result) {
        guard result.key == token.key else { return }
        accept(result.outcome, ended: result.end)
    }

    /// The wait from `ended` to this call is part of the delivery.
    @MainActor
    package func accept(_ outcome: ObserveOutcome, ended: Int64?) {
        workEnded = ended
        step(.resultDelivered, outcome: outcome)
    }

    /// The same envelope is used by real services and held spec answers.
    /// Status depends only on the answer tag and the worker fault byte.
    @MainActor
    package func answer(_ payload: [UInt8], last: Bool) {
        if !last {
            // Every other update is of something that the app watches.
            if token.modelled == 1 || token.kind == 8 { step(.progress, bytes: payload.count) }
            return
        }
        let outcome = ObserveOutcome.answer(payload)
        let isRunning = records.withLock { $0.phase } == .running
        let action: EffectRecords.Action
        switch (token.modelled, outcome) {
        case (_, .timeout): action = .timedOut
        case (1, _): action = .finishHttp
        case (8, _) where isRunning, (184, _) where isRunning: action = .workerReplied
        default: action = .complete
        }
        step(action, at: workEnded, outcome: outcome, bytes: payload.count)
    }
}

extension ObserveOutcome {
    static func answer(_ payload: [UInt8]) -> Self {
        guard payload.count >= 12, payload[0] == 32 else { return .failed }
        switch UInt16(payload[2]) | UInt16(payload[3]) << 8 {
        case 2, 12, 13, 30, 33, 194, 195, 243, 249, 253, 261, 266: return .failed
        case 7: return .timeout
        case 11: return payload.count > 12 ? fault(payload[12]) : .failed
        default: return .ok
        }
    }
}
