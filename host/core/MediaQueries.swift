import Foundation

struct MediaFacts {
    let dark: Bool
    let increaseContrast: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let invertColors: Bool

    private typealias Read = @Sendable (MediaFacts) -> Bool

    private static let options: [(String, String, String, Read)] = [
        ("prefers-color-scheme", "dark", "light", { $0.dark }),
        ("prefers-contrast", "more", "no-preference", { $0.increaseContrast }),
        ("prefers-reduced-motion", "reduce", "no-preference", { $0.reduceMotion }),
        ("prefers-reduced-transparency", "reduce", "no-preference", { $0.reduceTransparency }),
        ("inverted-colors", "inverted", "none", { $0.invertColors }),
    ]

    private static let queries: [String: (Read, Bool)] = {
        var result: [String: (Read, Bool)] = [:]
        for (feature, on, off, value) in options {
            result["(\(feature):\(on))"] = (value, true)
            result["(\(feature):\(off))"] = (value, false)
        }
        return result
    }()

    static var supported: String {
        options.flatMap { feature, on, off, _ in
            ["(\(feature): \(on))", "(\(feature): \(off))"]
        }.joined(separator: ", ")
    }

    private static func query(_ text: String) -> (Read, Bool)? {
        queries[text.lowercased().filter { $0 != " " }]
    }

    static func supports(_ text: String) -> Bool { query(text) != nil }

    func matches(_ text: String) -> Bool? {
        Self.query(text).map { read, wanted in read(self) == wanted }
    }
}

/// Per-page media settings and subscriptions. The host posts a delivery
/// when inFlight becomes true, then samples every subscriber once at delivery.
struct MediaQueries {
    struct Subscription: Equatable {
        let query: String
        var lastSent: Bool
    }

    struct Update: Equatable {
        let id: UInt32
        let matches: Bool
    }

    private(set) var settings: [String: Bool] = [:]
    private(set) var booted: [String: Bool] = [:]
    private(set) var subs: [UInt32: Subscription] = [:]
    private(set) var inFlight = false

    mutating func boot(_ initial: [String: Bool]) {
        settings = initial
        booted = initial
    }

    @discardableResult
    mutating func subscribe(_ id: UInt32, query: String) -> Bool {
        guard let mounted = booted[query], let current = settings[query] else { return false }
        subs[id] = Subscription(query: query, lastSent: mounted)
        if mounted != current { inFlight = true }
        return true
    }

    @discardableResult
    mutating func cancelEffect(_ id: UInt32) -> Bool { subs.removeValue(forKey: id) != nil }

    @discardableResult
    mutating func settingChanged(_ query: String, matches: Bool) -> Bool {
        guard let current = settings[query] else { return false }
        if current != matches {
            settings[query] = matches
            inFlight = true
        }
        return true
    }

    mutating func deliverChange() -> [Update] {
        guard inFlight else { return [] }
        inFlight = false
        return subs.keys.sorted().compactMap { id in
            guard var sub = subs[id], let current = settings[sub.query], sub.lastSent != current else {
                return nil
            }
            sub.lastSent = current
            subs[id] = sub
            return Update(id: id, matches: current)
        }
    }

    func environment(_ queries: [String]) -> [UInt8] {
        queries.map { settings[$0] == true ? 1 : 0 }
    }

    mutating func cancelAll() {
        subs.removeAll()
        inFlight = false
    }
}
