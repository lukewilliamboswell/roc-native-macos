// Boot facts: the program's declarations in, the boot sections out.

import AppKit

// MARK: - Local and session storage

/// Local storage persists in `UserDefaults`. A spec run
/// keeps it in memory instead, so a spec never sees what an
/// earlier run saved; `ROC_STORAGE_SUITE=<name>` gives a spec run a
/// named `UserDefaults` suite, to check persistence across runs.
@MainActor
enum LocalStorage {
    private static let defaults: UserDefaults? = {
        let settings = Settings.current
        switch settings.storage {
        case .standard: return .standard
        case .suite(let name):
            return UserDefaults(suiteName: name) ?? (settings.storageFallback == .standard ? .standard : nil)
        case .ephemeral: return nil
        }
    }()
    private static var memory: [String: String] = [:]

    static func get(_ key: String) -> String? { defaults.map { $0.string(forKey: key) } ?? memory[key] }

    /// A spec's `(local-storage KEY VALUE)`, before mount.
    static func seed(_ key: String, _ value: String) {
        if let defaults { defaults.set(value, forKey: key) } else { memory[key] = value }
    }

    static func set(_ key: String, _ value: String) {
        if let defaults { defaults.set(value, forKey: key) } else { memory[key] = value }
    }

    static func remove(_ key: String) {
        if let defaults { defaults.removeObject(forKey: key) } else { memory.removeValue(forKey: key) }
    }
}

/// Session storage lasts for the process: STORAGE ops 3 and 4 write here,
/// FX 17 and boot section 11 read it back.
@MainActor
enum SessionStorage {
    static var values: [String: String] = [:]
}

extension Host {
    /// STORAGE `op key [value]`: 1/2 local set/remove (`LocalStorage`), 3/4
    /// session set/remove.
    func storage(_ op: UInt8, _ key: String, _ r: inout Reader) {
        switch op {
        case 1: LocalStorage.set(key, r.str())
        case 2: LocalStorage.remove(key)
        case 3: SessionStorage.values[key] = r.str()
        case 4: SessionStorage.values.removeValue(forKey: key)
        default: fatal("STORAGE op \(op) is not supported by this host")
        }
    }
}

// MARK: - Boot sections (roc_engine_init)

/// The boot bytes: sections 1–4, 6–11, 13 and 14 in ascending tag order.
@MainActor
func bootBytes(_ d: Declarations, now: Date = Date()) -> [UInt8] {
    var out: [UInt8] = []
    func section(_ tag: UInt8, _ body: [UInt8]) {
        out.append(tag)
        Wire.putU32(&out, UInt32(body.count))
        out += body
    }
    func pairs(_ keys: [String], _ read: (String) -> String?) -> [UInt8] {
        // Only keys that exist; a key declared twice is read twice.
        let found = keys.compactMap { k in read(k).map { (k, $0) } }
        var b: [UInt8] = [1]
        Wire.putU32(&b, UInt32(found.count))
        for (k, v) in found { Wire.putStr(&b, k); Wire.putStr(&b, v) }
        return b
    }
    let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))

    var url: [UInt8] = []
    Wire.putStr(&url, "/")
    section(1, url)
    section(2, pairs(d.localKeys) { LocalStorage.get($0) })
    section(3, [1])  // online
    section(4, [1])  // visible
    section(6, d.mediaQueries.map { mediaMatches($0) ? 1 : 0 })
    var time: [UInt8] = []
    Wire.putI64(&time, nowMs)
    section(7, time)
    var seed = [UInt8](repeating: 0, count: 16)
    arc4random_buf(&seed, 16)
    section(8, seed)
    section(9, languages())
    section(10, zone(days: d.zoneDays, at: nowMs))
    section(11, pairs(d.sessionKeys) { SessionStorage.values[$0] })
    section(13, mountRoot(d.startup))
    // Profile 0 is the one byte; profile 1 mounts fresh, letting Roc pick
    // the entry from the pathname (or its fallback).
    section(14, d.startup.first == 1 ? [1, 0, 0xff, 0xff, 0xff, 0xff] : [0])
    return out
}

/// Section 13: an HTML `div` (namespace 0, no prefix), unless a profile-1
/// declaration names its own root, which the actual root must match.
@MainActor
private func mountRoot(_ startup: [UInt8]) -> [UInt8] {
    if startup.first == 1 {
        var r = Reader(startup)
        _ = r.u8()
        let start = r.at
        if r.u8() == 4 { _ = r.str() }
        _ = r.str(); _ = r.str()
        return Array(startup[start..<r.at])
    }
    var b: [UInt8] = [0]
    Wire.putStr(&b, "")
    Wire.putStr(&b, "div")
    return b
}

/// The few media queries the system answers directly; any other is false.
@MainActor
private func mediaMatches(_ query: String) -> Bool {
    let q = query.lowercased().filter { $0 != " " }
    // The system-wide setting (what a browser reports), not this window's.
    let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    switch q {
    case "(prefers-color-scheme:dark)": return dark
    case "(prefers-color-scheme:light)": return !dark
    default: return false
    }
}

/// Section 9: 1–16 BCP 47 tags of at most 64 bytes; `en-US` when none.
private func languages() -> [UInt8] {
    var tags = Locale.preferredLanguages.filter { !$0.isEmpty && $0.utf8.count <= 64 }
    tags = Array(tags.prefix(16))
    if tags.isEmpty { tags = ["en-US"] }
    var b: [UInt8] = []
    Wire.putU32(&b, UInt32(tags.count))
    for t in tags { Wire.putStr(&b, t) }
    return b
}

/// Section 10: the zone over `days` on each side of mount. The first offset
/// starts exactly at `from_ms`; later ones are the transitions inside the
/// span, strictly ascending, at most 128 in all (the span is cut short
/// before the 128th transition if it has more).
private func zone(days: UInt16, at nowMs: Int64) -> [UInt8] {
    let tz = Settings.current.timeZone
    let reach = Int64(days) * 86_400_000
    let fromMs = nowMs - reach
    var untilMs = nowMs + reach
    func minutes(_ ms: Int64) -> Int32 {
        Int32(tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000)) / 60)
    }
    var offsets: [(Int64, Int32)] = [(fromMs, minutes(fromMs))]
    var cursor = Date(timeIntervalSince1970: Double(fromMs) / 1000)
    while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
        let ms = Int64((next.timeIntervalSince1970 * 1000).rounded(.down))
        if ms > untilMs { break }
        cursor = next
        if ms <= offsets.last!.0 { continue }
        let m = minutes(ms)
        if m == offsets.last!.1 { continue }
        if offsets.count == 128 { untilMs = ms - 1; break }
        offsets.append((ms, m))
    }
    var name = tz.identifier
    if name.utf8.count > 64 { name = "" }
    var b: [UInt8] = []
    Wire.putStr(&b, name)
    Wire.putI64(&b, fromMs)
    Wire.putI64(&b, untilMs)
    Wire.putU32(&b, UInt32(offsets.count))
    for (ms, m) in offsets {
        Wire.putI64(&b, ms)
        Wire.putU32(&b, UInt32(bitPattern: m))
    }
    return b
}
