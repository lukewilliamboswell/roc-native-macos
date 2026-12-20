// Spec mode's effects: HTTP requests, timers and intervals the app issues
// are held by default. Spec steps answer them and move the virtual clock
// that determines when timers and HTTP timeouts are due. Worker jobs and file
// operations stay real: `await-work` waits for them.
//
// Everything here is main-thread state, and an answer enters the engine
// through `Host.deliverHeld` from a step, never from inside a turn.

extension Host {
    /// Whether spec mode held the effect instead of letting its handler run it.
    func hold(id: UInt32, _ what: HeldEffect.Kind) -> Bool {
        guard let held, serviceTable[what.service]?.holds(what.service) == true,
              let effect = held.hold(id: id, what) else { return false }
        trace("HELD \(id) as effect #\(effect.number)")
        return true
    }

    func cancelHeld(id: UInt32) -> Bool { held?.cancelHeld(id: id) ?? false }

    func deliverHeld(_ reply: HeldEffects.Delivery) {
        guard let request = request(reply.id) else { return }
        let delivery = ServiceDelivery(request: request, last: reply.last, handles: [], timer: reply.timer)
        enqueueAnswer(delivery, payload: reply.payload)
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
            if let problem = held.advanceTime(by: ms, deliver: deliverHeld) { return .failed(problem, nil) }
        case "run-effect":
            guard let k = Int(f.first ?? "") else {
                return .failed("there is no effect #\(f.first ?? "") yet: the app has issued \(held.issued.count)", nil)
            }
            if let problem = held.runEffect(index: k, spelling: f.first, deliver: deliverHeld) { return .failed(problem, nil) }
        case "await-work":
            return .awaitWork
        case "metrics":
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
