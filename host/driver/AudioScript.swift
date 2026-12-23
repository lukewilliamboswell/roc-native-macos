// A spec's steps for the playback session, so a spec drives and measures it
// without speakers (cli/Spec.roc, docs/specs.adoc, "Steps").

import AppKit
import HostCore
import HostDrawing
import RocHost
import class RocHost.Host

extension AudioService {
    /// The audio steps and expectations; nil for a verb that is not one.
    /// Each expectation prints its report as `name value` lines.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0 || line.verb == "audio-clock" else { return nil }
        let f = line.fields
        func report(_ pairs: [(String, String)]) {
            host.emit("@\(line.k) obs")
            for (name, value) in pairs { host.emit("|\(name) \(SpecSteps.escape(value))") }
        }
        switch line.verb {
        case "audio-clock" where line.k == 0:
            // The playback session renders offline at 48 kHz.
            manual = true
        case "render" where line.k > 0:
            guard manual else { return .failed("render needs (audio-clock manual) in the spec's setup", nil) }
            guard let ms = Int(f.first ?? ""), ms > 0 else { return .failed("render needs milliseconds", nil) }
            // The source can still be opening, or its engine starting. The
            // page may play it only once it hears that it is there.
            return .later { [self, weak host] in
                let loaded = await Host.withinTimeout { [self, weak host] in
                    repeat {
                        await loads.settled(.posted)
                        await host?.pending.settled(.posted)
                    } while state == .loading && !Task.isCancelled
                }
                guard loaded else { return .failed("the source was still loading after 30 s", nil) }
                guard canRender else { return .failed("render has nothing to play: no source is loaded", nil) }
                render(ms: ms)
                return .next
            }
        case "require-av-timing":
            // The rest plays to the real output and draws at the display's
            // pace, so it is judged only when ROC_AV_TIMING=1 asks for it.
            guard Settings.current.avTiming else {
                return .skipped("ROC_AV_TIMING is not 1")
            }
        case "mark-av-timing":
            AVTiming.shared.mark()
        case "av-timing":
            let lines = AVTiming.shared.summary()
            for l in lines { host.say("av-timing: \(l)") }
            host.emit("@\(line.k) obs")
            for l in lines { host.emit("|\(SpecSteps.escape(l))") }
        case "stall-analysis":
            stallAnalysis(f.first == "true")
        case "audio-status":
            report([("state", state.rawValue), ("position", "\(ms(frame()))"), ("duration", "\(ms(durationFrames))"), ("track", "\(track)"), ("ended", "\(endings)"), ("analysis", "\(analysis.isRunning)")])
        case "tone":
            guard let hz = Double(f.first ?? ""), hz > 0 else { return .failed("tone needs a frequency in Hz", nil) }
            let samples = rendered.suffix(4096)
            guard samples.count == 4096 else { return .failed("tone needs at least 86 ms rendered by the last (render MS)", nil) }
            let db = AudioService.toneLevel(Array(samples), hz: hz, rate: AudioService.manualRate)
            report([("level", db.isFinite ? "\(Int(db.rounded()))" : "silent")])
        case "snapshot":
            guard let s = analysis.latest() else { report([("present", "false")]); return .next }
            let finite = ([s.rmsDb, s.peakDb] + s.bandsDb + s.envelopeMin + s.envelopeMax).allSatisfy { $0.isFinite }
            let loud = s.bandsDb.enumerated().filter { $0.element > -60 }.sorted { $0.element > $1.element }.prefix(2).map { $0.offset }.sorted()
            let loudest = loud.isEmpty ? "none" : loud.map { "\($0) \(Int(s.bandsDb[$0].rounded()))" }.joined(separator: ", ")
            report([("present", "true"), ("at", AudioService.tenths(s.atMs)), ("rate", "\(Int(s.sampleRate))"), ("rms", "\(Int(s.rmsDb.rounded()))"), ("peak", "\(Int(s.peakDb.rounded()))"), ("finite", "\(finite)"), ("loudest", loudest)])
        case "history":
            let h = analysis.snapshots()
            let c = analysis.counters()
            let current = h.allSatisfy { $0.generation == generation }
            let ordered = zip(h, h.dropFirst()).allSatisfy { $0.centreFrame < $1.centreFrame }
            report([("count", "\(h.count)"), ("bound", "\(AudioAnalysis.historyBound)"), ("first", h.first.map { AudioService.tenths($0.atMs) } ?? "-"), ("last", h.last.map { AudioService.tenths($0.atMs) } ?? "-"), ("current", "\(current)"), ("ordered", "\(ordered)"), ("waiting", "\(c.waiting)"), ("slots", "\(AudioAnalysis.slotCount)"), ("skipped", "\(c.skipped > 0)")])
        case "eq":
            let gains = self.gains.map { g in Int(g.rounded()) == 0 ? "0" : "\(Int(g.rounded()))" }.joined(separator: " ")
            report([("bypass", "\(bypass)"), ("preamp", "\(Int(preamp.rounded()))"), ("bands", gains), ("volume", "\(Int((volume * 100).rounded()))")])
        case "sources":
            // What a drawing surface would read now from each audio source.
            report(surfaceSources.names.map { name -> (String, String) in
                let field = name.hasPrefix("audio.") ? String(name.dropFirst(6)) : name
                switch SurfaceSources.shared.source(name)?.latest(at: HostClock.seconds(HostClock.now())) {
                case .series(let v)?: return (field, "\(v.count) \(AudioService.hundredths(v.min() ?? 0)) \(AudioService.hundredths(v.max() ?? 0))")
                case .scalar(let v)?: return (field, AudioService.hundredths(v))
                case nil: return (field, "none")
                }
            })
        default:
            return nil
        }
        return .next
    }

    /// The level of the `hz` component of `x`, in dBFS (a full-scale sine
    /// reads 0): a Hann-windowed Goertzel filter.
    static func toneLevel(_ x: [Float], hz: Double, rate: Double) -> Double {
        let n = x.count
        let w = 2 * Double.pi * hz / rate, c = 2 * cos(w)
        var s1 = 0.0, s2 = 0.0
        for i in 0..<n {
            let win = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))
            let s = Double(x[i]) * win + c * s1 - s2
            s2 = s1
            s1 = s
        }
        let p = s1 * s1 + s2 * s2 - c * s1 * s2
        let amplitude = p.squareRoot() * 2 / (Double(n) * 0.5)
        return amplitude > 1e-7 ? 20 * log10(amplitude) : -.infinity
    }

    static func hundredths(_ v: Float) -> String {
        let t = Int((Double(v) * 100).rounded())
        let r = abs(t % 100)
        return "\(t < 0 ? "-" : "")\(abs(t / 100)).\(r < 10 ? "0" : "")\(r)"
    }

    static func tenths(_ v: Double) -> String {
        let t = Int((v * 10).rounded())
        return "\(t / 10).\(abs(t % 10))"
    }
}
