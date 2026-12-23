// Spec mode's effects: HTTP requests, timers and intervals the app issues
// are held by default. Spec steps answer them and move the virtual clock
// that determines when timers and HTTP timeouts are due. Worker jobs and file
// operations stay real: `await-work` waits for them.
//
// Everything here is main-thread state, and an answer enters the engine
// through `Host.deliverHeld` from a step, never from inside a turn.

import HostCore
import HostObserve

extension Host {
    /// Whether spec mode held the effect instead of letting its handler run it.
    func hold(id: UInt64, _ what: HeldEffect.Kind) -> Bool {
        guard let held, serviceTable[what.service]?.holds(what.service) == true,
              let effect = held.hold(id: id, what) else { return false }
        trace("HELD \(id) as effect #\(effect.number)")
        return true
    }

    func cancelHeld(id: UInt64) -> Bool { held?.cancelHeld(id: id) ?? false }

    func deliverHeld(_ reply: HeldEffects.Delivery) {
        guard let request = request(reply.id) else { return }
        let delivery = ServiceDelivery(request: request, last: reply.last, handles: [], timer: reply.timer)
        enqueueAnswer(delivery, payload: reply.payload)
    }

    /// What the host did in this spec, without the work of requests.
    func specWork(_ steps: SpecSteps) -> WorkCounters {
        collectServiceWork()
        var total = steps.retiredWork
        total.add(pendingTurnWork)
        for window in windows { total.add(window.work) }
        return total
    }

    private func measureSpecWork(_ line: SpecSteps.Line) -> Performed? {
        let compact = line.verb == "work"
        // Without fields, `metrics` asks for the engine's counters alone.
        guard let steps = specSteps, compact || !line.fields.isEmpty else { return nil }
        let work = steps.measure(specWork(steps))

        let omitted = SpecSteps.omittedWorkSource
        let position = line.fields.dropLast(compact ? 0 : 1)
        if !position.isEmpty {
            guard position.count == (compact ? 2 : 3), let row = Int64(position[0]), row >= 0,
                  let column = Int64(position[1]), column >= 0 else {
                return .failed("metrics expects the position and source of the measured action", nil)
            }
            let text = compact ? (row == 0 ? "mount" : omitted) : position[2]
            steps.measuredSource = (row, column, text)
        }
        let source = steps.workSource ?? (file: omitted, test: omitted)
        let action: (line: Int64, column: Int64, text: String)
        if let measured = steps.measuredSource {
            action = measured
        } else if compact {
            action = (0, 0, steps.hasWorkAction ? omitted : "mount")
        } else {
            return .failed("metrics requires the source position for the first measurement of a step", nil)
        }
        if let start = steps.capturedWorkStart {
            let expectation = compact ? omitted : (line.fields.last ?? omitted)
            Observe.current?.recordSpecStep(from: start, file: source.file, test: source.test, line: action.line,
                                             column: action.column, text: action.text, expectation: expectation, work: work)
        }
        return nil
    }

    func emitSteps(_ work: WorkCounters) {
        for op in WorkOp.allCases where work[op] > 0 { emit("|step \(op.name) \(work[op])") }
    }

    /// The effect steps, or nil for a verb that is not one.
    func performEffect(_ line: SpecSteps.Line) -> Performed? {
        guard let held else { return nil }
        let f = line.fields
        switch line.verb {
        case "advance-time":
            guard f.count == 1, let ms = Int64(f[0]), ms >= 0 else {
                return .failed("advance-time needs a non-negative 64-bit integer", nil)
            }
            return .later { [self] in
                // Jobs compute in real time, so let each get to its wait first.
                let deadline = HostClock.now() + 30_000_000_000
                while let pool = serviceTable[8], !pool.isAtRest() {
                    guard HostClock.now() < deadline else { return .failed("a worker job still ran after 30 s, so the time cannot advance: \(pool.updatedJobSummary())", nil) }
                    try? await ContinuousClock().sleep(for: .milliseconds(1))
                    guard !Task.isCancelled else { return .next }
                }
                // A job that the page asks for in one of these turns starts at the new time.
                guard serviceTable[8]?.moveClock(by: UInt64(ms)) ?? true else { return .failed("advance-time moves the clock of worker jobs by at most 146 years in all", nil) }
                if let problem = held.advanceTime(by: ms, deliver: deliverHeld) { return .failed(problem, nil) }
                serviceTable[8]?.endOverdue()
                return .next
            }
        case "run-effect":
            guard let k = Int(f.first ?? "") else {
                return .failed("there is no effect #\(f.first ?? "") yet: the app has issued \(held.issued.count)", nil)
            }
            if let problem = held.runEffect(index: k, spelling: f.first, deliver: deliverHeld) { return .failed(problem, nil) }
        case "await-work":
            return .awaitWork
        case "metrics", "work":
            if let failed = measureSpecWork(line) { return failed }
            // The work record's bytes, which the tool decodes (Spec.roc).
            let digits = Array("0123456789abcdef".utf8)
            var hex: [UInt8] = []
            for b in engine.workRecord {
                hex.append(digits[Int(b >> 4)])
                hex.append(digits[Int(b & 15)])
            }
            emit("@\(line.k) obs")
            emit("|work \(String(decoding: hex, as: UTF8.self))")
            // The page heap's counts so far (Runtime.swift).
            emit("|heap allocations \(pageHeap.allocs)")
            emit("|heap reallocations \(pageHeap.reallocs)")
            emit("|heap deallocations \(pageHeap.frees)")
            emit("|heap allocated_bytes \(pageHeap.allocatedBytes)")
            if let work = specSteps?.measuredWork {
                emit("|native-work")
                emitSteps(work)
            }
        case "handles":
            emit("@\(line.k) obs")
            for kind in HandleKind.allCases { emit("|\(kind.name) \(kind.open)") }
        case "effects":
            emit("@\(line.k) obs")
            for effect in held.issued {
                emit("|effect \(effect.number) \(effect.kindName) \(effect.stateName) \(effect.ms)")
                if case .http(let request) = effect.kind {
                    emit("|request \(effect.number) method \(SpecSteps.escape(request.method))")
                    emit("|request \(effect.number) url \(SpecSteps.escape(request.url))")
                    emit("|request \(effect.number) body \(SpecSteps.escape(request.body))")
                    emit("|request \(effect.number) timeout \(request.timeoutMs)")
                }
            }
            emit("|work \(serviceTable[8]?.jobsInFlight ?? 0)")
            emit("|files \(fileService?.jobsInFlight ?? 0)")
        default:
            return nil
        }
        return .next
    }
}
