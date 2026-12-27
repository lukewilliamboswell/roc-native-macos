// Spec mode's effects: HTTP requests, timers and intervals the app issues
// are held by default. Spec steps answer them and move the virtual clock
// that determines when timers and HTTP timeouts are due. Worker jobs and file
// operations stay real: `await-work` waits for them.
//
// Everything here is main-thread state, and an answer enters the engine
// through `Host.deliverHeld` from a step, never from inside a turn.

import HostCore
import HostObserve
import RocABI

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
        switch reply.content {
        case .http(let staged, let asked): serviceTable[1]?.answerHeld(request, asked, with: staged)
        case .frame(let payload, let end):
            enqueueAnswer(ServiceDelivery(request: request, end, handles: [], timer: reply.timer), payload: payload)
        }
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

    /// The requests whose answers this spec holds, in the order in which the app
    /// asked, or nil when it holds none.
    private func heldRow() -> [(held: HeldRequest, by: any ServiceHandler)]? {
        let held = serviceTable.handlers.compactMap { handler in handler.heldRequests().map { $0.map { (held: $0, by: handler) } } }
        return held.isEmpty ? nil : held.joined().sorted { $0.held.request.id < $1.held.request.id }
    }

    /// One hold can go on through several `hold-answers`.
    func holdBegins() {
        if heldRow() == nil { held?.holdBegins() }
    }

    /// `(await-work N)`: wait for one held answer, give it to the app and keep the
    /// others (docs/specs.adoc, "Effects").
    func giveHeldAnswer(_ number: Int) async -> Performed {
        let step = "(await-work \(number))"
        guard let row = heldRow() else { return .failed("\(step) gives one held answer, and no (hold-answers) is on", nil) }
        guard held?.holdCameLate != true else {
            return .failed("\(step) can't count the requests, because the app asked for work before (hold-answers) and no step waited for it: put (await-work) before (hold-answers), or hold the answers before that work is asked for", nil)
        }
        guard row.indices.contains(number - 1) else {
            return .failed("\(step) found \(HeldAnswerText.found(row.map(\.held.name)))", nil)
        }
        let (chosen, handler) = row[number - 1]
        let began = HostClock.now()
        let gone = Performed.failed("\(step) waited for \(chosen.name), and the app cancelled it or its time ran out", nil)
        let late = { Performed.failed("\(step) \(HeldAnswerText.late(for: chosen.name)): \(handler.updatedJobSummary())", nil) }
        while true {
            guard let state = handler.heldRequests()?.first(where: { $0.request.id == chosen.request.id })?.state else { return gone }
            if state == .ready { break }
            guard state != .waitsForClock else { return .failed("\(step) can't give \(chosen.name): \(Host.onlyClockIsLeftText)", nil) }
            guard !HeldAnswerText.isLate(HostClock.now() - began) else { return late() }
            try? await ContinuousClock().sleep(for: .milliseconds(1))
            guard !Task.isCancelled else { return .next }
        }
        specSteps?.measureAgain()
        switch await handler.giveHeld(chosen.request, host: self) {
        case .given: return .next
        case .gone: return gone
        case .late: return late()
        }
    }

    /// `(await-work :computing N)`: wait until N jobs compute and nothing else changes
    /// until the clock moves. Nil for any number. Answers what is wrong.
    private func awaitComputing(_ number: Int?) async -> String? {
        let deadline = HostClock.now() + 30_000_000_000
        while let pool = serviceTable[8] {
            let found = pool.computing()
            if let found, number == nil || found == number { return nil }
            guard HostClock.now() < deadline else {
                let state = found.map { "\($0) worker jobs compute" } ?? "worker jobs still started, ended or changed"
                return "\(state) after 30 s\(number.map { ", and the step waits for \($0) that compute" } ?? ""): \(pool.updatedJobSummary())"
            }
            try? await ContinuousClock().sleep(for: .milliseconds(1))
            guard !Task.isCancelled else { return nil }
        }
        return number ?? 0 == 0 ? nil : "the app has no worker jobs"
    }

    /// Move the clock while `computing` jobs compute, and wait until nothing changes.
    private func advanceTime(by ms: Int64, held: HeldEffects, computing: Int?) async -> Performed {
        // Jobs compute in real time, so let each get to its wait first.
        if let problem = await awaitComputing(computing ?? 0) {
            return .failed("the time can't advance, because \(problem)", nil)
        }
        guard !Task.isCancelled else { return .next }
        serviceTable[8]?.watchComputing()
        // A job that the page asks for in one of these turns starts at the new time.
        guard serviceTable[8]?.moveClock(by: UInt64(ms)) ?? true else { return .failed("advance-time moves the clock of worker jobs by at most 146 years in all", nil) }
        if let problem = held.advanceTime(by: ms, deliver: deliverHeld) { return .failed(problem, nil) }
        serviceTable[8]?.endOverdue()
        endOverdueDecisions()
        guard computing != nil else { return .next }
        if let problem = await awaitComputing(nil) { return .failed(problem, nil) }
        if serviceTable[8]?.watchedEnded == true {
            return .failed("a job that this step counted as computing has answered, so how many compute depends on the Mac: count only jobs that compute until they are cancelled", nil)
        }
        return .next
    }

    /// The effect steps, or nil for a verb that is not one.
    func performEffect(_ line: SpecSteps.Line) -> Performed? {
        guard let held else { return nil }
        let f = line.fields
        switch line.verb {
        case "require-slices":
            // The rest needs jobs that give way after their slice.
            if serviceTable[8]?.givesWay != true { return .skipped("jobs do not give way on this Mac") }
        case "advance-time":
            guard (1...2).contains(f.count), let ms = Int64(f[0]), ms >= 0 else {
                return .failed("advance-time needs a non-negative 64-bit integer", nil)
            }
            let computing = f.count == 2 ? Int(f[1]) : nil
            guard f.count == 1 || computing != nil else { return .failed("advance-time counts the jobs that compute with an integer", nil) }
            return .later { [self] in await advanceTime(by: ms, held: held, computing: computing) }
        case "run-effect":
            guard let k = Int(f.first ?? "") else {
                return .failed("there is no effect #\(f.first ?? "") yet: the app has issued \(held.issued.count)", nil)
            }
            if let problem = held.runEffect(index: k, spelling: f.first, deliver: deliverHeld) { return .failed(problem, nil) }
        case "await-work" where f.first == "computing":
            guard f.count == 2, let number = Int(f[1]), number > 0 else { return .failed("await-work counts the jobs that compute from 1", nil) }
            return .later { [self] in
                specSteps?.measureAgain()
                return await awaitComputing(number).map { .failed($0, nil) } ?? .next
            }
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
            emit("|work \(hex.withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) })")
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
                    if let upload = request.upload {
                        emit("|request \(effect.number) file \(SpecSteps.escape(upload.name))")
                        emit("|request \(effect.number) size \(upload.length)")
                    } else {
                        emit("|request \(effect.number) body \(SpecSteps.escape(request.body))")
                    }
                    emit("|request \(effect.number) timeout \(request.timeoutMs)")
                }
            }
            emit("|work \(serviceTable[8]?.jobsInFlight ?? 0)")
            emit("|files \(fileService?.jobsInFlight ?? 0)")
            emit("|waiting \(waiting.count)")
        default:
            return nil
        }
        return .next
    }
}

/// What `(await-work N)` says of the requests that it found.
enum HeldAnswerText {
    static let mostSeconds: UInt64 = 30
    private static let mostNamed = 20

    static func isLate(_ nanoseconds: UInt64) -> Bool { nanoseconds >= mostSeconds * 1_000_000_000 }
    static func late(for name: String) -> String { "waited \(mostSeconds) s for \(name)" }

    static func found(_ names: [String]) -> String {
        guard !names.isEmpty else { return "no open request that the hold covers" }
        let shown = names.prefix(mostNamed).enumerated().map { "\($0 + 1) \($1)" }.joined(separator: ", ")
        let rest = names.count > mostNamed ? " and \(names.count - mostNamed) more" : ""
        return "\(names.count) open request\(names.count == 1 ? "" : "s"): \(shown)\(rest)"
    }
}
