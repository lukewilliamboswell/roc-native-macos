import AppKit
import HostCore
import HostDrawing

@MainActor
final class MediaService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(16), .byItself(22)]
    private let context: ServiceContext
    private static let reducedMotion = "(prefers-reduced-motion: reduce)"
    private var media = MediaQueries()
    private var initial: [String: Bool] = [:]
    private var live = false
    /// Messages from the system that changed none of the app's settings.
    private var idleWakes: Int64 = 0
    private var observer: NSObjectProtocol?
    private var appearanceObserver: NSKeyValueObservation?

    init(_ context: ServiceContext) { self.context = context }

    func boot(_ queries: [String], driven: Bool) -> [UInt8] {
        guard queries.count <= 32 else { fatal("an app can declare at most 32 media queries") }
        for query in queries where !MediaFacts.supports(query) {
            fatal("unsupported media query \(Self.quote(query)), supported queries are \(MediaFacts.supported)")
        }
        let declared = Set(queries)
        for query in initial.keys.sorted() where !declared.contains(query) && query != Self.reducedMotion {
            fatal("spec input: media query \(Self.quote(query)) was not declared")
        }

        if driven {
            AmbientMotion.shared.set(.init(reducesMotion: initial[Self.reducedMotion] ?? false))
        } else {
            AmbientMotion.shared.followSystem()
        }
        live = !driven && !declared.isEmpty
        if live {
            // A fixed window appearance won't change with the system.
            // Observe the application independently of any window.
            appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActorHop.post { [weak self] in self?.systemDidChange() }
            }
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemDidChange() }
            }
        }
        let facts = live ? Self.readFacts() : nil
        media.boot(declared.reduce(into: [:]) { values, query in
            values[query] = facts?.matches(query) ?? initial[query] ?? false
        })
        return media.environment(queries)
    }

    private static func quote(_ query: String) -> String {
        SpecSteps.quote(query).replacingOccurrences(of: "\0", with: "\\0")
    }

    private static func readFacts() -> MediaFacts {
        let workspace = NSWorkspace.shared
        return MediaFacts(
            dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            invertColors: workspace.accessibilityDisplayShouldInvertColors)
    }

    /// The system says that a setting changed, perhaps one the app does not ask for.
    private func systemDidChange() {
        let before = media.settings
        settingsDidChange()
        if media.settings == before { idleWakes += 1 }
    }

    func takeWork(into work: inout WorkCounters) {
        work.wakeWithoutTurn += idleWakes
        idleWakes = 0
    }

    func settingsDidChange() {
        guard live, context.canTurn(), !context.requests.closed else { return }
        let wasInFlight = media.inFlight
        let facts = Self.readFacts()
        for query in Array(media.settings.keys) {
            if let matches = facts.matches(query) {
                media.settingChanged(query, matches: matches)
            }
        }
        postChange(wasInFlight: wasInFlight)
    }

    private func postChange(wasInFlight: Bool) {
        guard media.inFlight, !wasInFlight else { return }
        context.postAnswer { [weak self] in self?.deliverChange() }
    }

    private func deliverChange() {
        guard context.canTurn(), !context.requests.closed else { return }
        // Capture every ticket before the first update can enter Roc.
        let answers = media.deliverChange().compactMap { update in
            context.requests[update.id].map { ($0.request, update.matches) }
        }
        if let first = answers.first { context.woke(first.0) }
        for (request, matches) in answers where context.requests.contains(request) {
            context.answer(request, tag: 22, [matches ? 1 : 0], .update)
        }
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 16 }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("an environment request expects no handles or progress") }
        guard let request = context.requests[id]?.request else { return }
        if kind == 16 {
            let query = r.str()
            // Read again in case a change since boot has yet to be announced.
            settingsDidChange()
            let wasInFlight = media.inFlight
            guard media.subscribe(id, query: query) else {
                fatal("media query \(Self.quote(query)) was not declared")
            }
            postChange(wasInFlight: wasInFlight)
        } else {
            // It reads what the app stored, so what earlier answers wrote has
            // to be applied first: `post` ends their group.
            context.post(for: context.requests[id]?.work) { [weak self] in
                guard let self, self.context.canTurn(), self.context.requests.contains(request),
                      let declarations = self.context.declarations() else { return }
                self.settingsDidChange()
                let bytes = bootBytes(declarations, media: self.media.environment(declarations.mediaQueries),
                                      now: self.context.specTime(), mounting: false)
                self.context.answer(request, tag: 31, bytes, .last(.ok))
            }
        }
    }

    func cancel(_ id: UInt64) -> Bool { media.cancelEffect(id) }

    func teardown() {
        appearanceObserver?.invalidate()
        appearanceObserver = nil
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        live = false
        media.cancelAll()
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        switch line.verb {
        case "initial-media" where line.k == 0, "set-media" where line.k > 0:
            guard line.fields.count == 2, (1...256).contains(line.fields[0].utf8.count),
                  let matches = Bool(line.fields[1]) else {
                return .failed("\(line.verb) expects a query of 1 to 256 UTF-8 bytes and true or false", nil)
            }
            let query = line.fields[0]
            if line.k == 0 {
                guard initial.updateValue(matches, forKey: query) == nil else {
                    return .failed("media query \(Self.quote(query)) appears twice in setup", nil)
                }
            } else {
                let wasInFlight = media.inFlight
                // The host follows Reduce Motion too, whatever the app declares.
                if query == Self.reducedMotion { AmbientMotion.shared.set(.init(reducesMotion: matches)) }
                guard media.settingChanged(query, matches: matches) || query == Self.reducedMotion else {
                    return .failed("media query \(Self.quote(query)) was not declared", nil)
                }
                postChange(wasInFlight: wasInFlight)
            }
        case "media-subscriptions" where line.k > 0:
            guard line.fields.count == 1, let query = line.fields.first else {
                return .failed("media-subscriptions expects a query", nil)
            }
            guard media.settings[query] != nil else {
                return .failed("media query \(Self.quote(query)) was not declared", nil)
            }
            host.emit("@\(line.k) obs")
            host.emit("|subscriptions \(media.subs.values.count { $0.query == query })")
        default:
            return nil
        }
        return .next
    }
}
