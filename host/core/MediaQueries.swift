import Foundation

package struct MediaFacts {
    package let dark: Bool
    package let increaseContrast: Bool
    package let reduceMotion: Bool
    package let reduceTransparency: Bool
    package let invertColors: Bool

    package init(dark: Bool, increaseContrast: Bool, reduceMotion: Bool, reduceTransparency: Bool,
                 invertColors: Bool) {
        self.dark = dark
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
        self.reduceTransparency = reduceTransparency
        self.invertColors = invertColors
    }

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

    package static var supported: String {
        options.flatMap { feature, on, off, _ in
            ["(\(feature): \(on))", "(\(feature): \(off))"]
        }.joined(separator: ", ")
    }

    private static func query(_ text: String) -> (Read, Bool)? {
        queries[text.lowercased().filter { $0 != " " }]
    }

    package static func supports(_ text: String) -> Bool { query(text) != nil }

    package func matches(_ text: String) -> Bool? {
        Self.query(text).map { read, wanted in read(self) == wanted }
    }
}

/// Per-page media settings and subscriptions. The host posts a delivery
/// when inFlight becomes true, then samples every subscriber once at delivery.
package struct MediaQueries {
    package struct Subscription: Equatable {
        package let query: String
        var lastSent: Bool
    }

    package struct Update: Equatable {
        package let id: UInt64
        package let matches: Bool
    }

    package private(set) var settings: [String: Bool] = [:]
    private(set) var booted: [String: Bool] = [:]
    package private(set) var subs: [UInt64: Subscription] = [:]
    package private(set) var inFlight = false

    package init(settings: [String: Bool] = [:], booted: [String: Bool] = [:], subs: [UInt64: Subscription] = [:],
                 inFlight: Bool = false) {
        self.settings = settings
        self.booted = booted
        self.subs = subs
        self.inFlight = inFlight
    }

    package mutating func boot(_ initial: [String: Bool]) {
        settings = initial
        booted = initial
    }

    @discardableResult
    package mutating func subscribe(_ id: UInt64, query: String) -> Bool {
        guard let mounted = booted[query], let current = settings[query] else { return false }
        subs[id] = Subscription(query: query, lastSent: mounted)
        if mounted != current { inFlight = true }
        return true
    }

    @discardableResult
    package mutating func cancelEffect(_ id: UInt64) -> Bool { subs.removeValue(forKey: id) != nil }

    @discardableResult
    package mutating func settingChanged(_ query: String, matches: Bool) -> Bool {
        guard let current = settings[query] else { return false }
        if current != matches {
            settings[query] = matches
            inFlight = true
        }
        return true
    }

    package mutating func deliverChange() -> [Update] {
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

    package func environment(_ queries: [String]) -> [UInt8] {
        queries.map { settings[$0] == true ? 1 : 0 }
    }

    package mutating func cancelAll() {
        subs.removeAll()
        inFlight = false
    }
}
