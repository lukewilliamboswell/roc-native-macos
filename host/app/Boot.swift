// Boot facts: the program's declarations in, the boot sections out.

import AppKit
import HostCore

// MARK: - Local and session storage

/// Local storage persists in `UserDefaults`. A spec run
/// keeps it in memory instead, so a spec never sees what an
/// earlier run saved; `ROC_STORAGE_SUITE=<name>` gives a spec run a
/// named `UserDefaults` suite, to check persistence across runs.
@MainActor
final class LocalStorage {
    static let current = LocalStorage(storage: Settings.current.storage, fallback: Settings.current.storageFallback)
    /// The host's own keys. Each names what a person arranged.
    private static let hostPrefix = "__roc_"
    static let windowFramePrefix = hostPrefix + "window_frame__:"
    static let splitPrefix = hostPrefix + "split__:"
    /// By the role of a window's side pane.
    static let panePrefixes = ["sidebar": hostPrefix + "sidebar__:", "inspector": hostPrefix + "inspector__:"]
    static let listColumnsPrefix = hostPrefix + "list_columns__:"

    private let storage: Settings.Storage
    private let defaults: UserDefaults?
    private let fallback: Settings.Storage
    private var memory: [String: String] = [:]

    init(storage: Settings.Storage, fallback: Settings.Storage = .ephemeral) {
        self.storage = storage
        self.fallback = fallback
        switch storage {
        case .standard: defaults = .standard
        case .suite(let name): defaults = UserDefaults(suiteName: name)
        case .ephemeral: defaults = nil
        }
    }

    private func defaults(for key: String) -> UserDefaults? {
        if let defaults { return defaults }
        if fallback == .standard && !key.hasPrefix(Self.hostPrefix) { return .standard }
        return nil
    }

    func get(_ key: String) -> String? {
        if case .suite(let name) = storage, key.hasPrefix(Self.hostPrefix) {
            // Restoring a layout consults the spec suite's own domain.
            return (defaults?.persistentDomain(forName: name)?[key] as? String) ?? memory[key]
        }
        return defaults(for: key).map { $0.string(forKey: key) } ?? memory[key]
    }

    func set(_ key: String, _ value: String) {
        if let defaults = defaults(for: key) { defaults.set(value, forKey: key) } else { memory[key] = value }
    }

    func remove(_ key: String) {
        if let defaults = defaults(for: key) { defaults.removeObject(forKey: key) } else { memory.removeValue(forKey: key) }
    }
}

/// Session storage lasts for the process. Commands 104 and 105 write here,
/// while service 17 and boot section 11 read it back. Spec setup can seed it.
@MainActor
enum SessionStorage {
    static var values: [String: String] = [:]
}

// MARK: - Boot sections (roc_engine_init)

private let maxEnvironmentValueBytes = 32_768

private func processEnvironmentValue(_ name: String) -> String? {
    guard let value = getenv(name) else { return nil }
    var bytes: [UInt8] = []
    while value[bytes.count] != 0 {
        guard bytes.count < maxEnvironmentValueBytes else { return nil }
        bytes.append(UInt8(bitPattern: value[bytes.count]))
    }
    // An environment value is a byte string. Leading U+FEFF belongs
    // to that value and must survive UTF-8 validation.
    return String(validating: bytes, as: UTF8.self)
}

/// The boot bytes: sections 1–14 in ascending tag order.
@MainActor
func bootBytes(_ d: Declarations, media: [UInt8] = [], now: Int64? = nil, specEnvironment: [[UInt8]: String]? = nil, mounting: Bool = true) -> [UInt8] {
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
    let nowMs = now ?? Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))

    var url: [UInt8] = []
    Wire.putStr(&url, "/")
    section(1, url)
    section(2, pairs(d.localKeys) { LocalStorage.current.get($0) })
    section(3, [1])  // online
    section(4, [1])  // visible
    section(5, Region.bytes(Region.locale))
    section(6, media)
    var time: [UInt8] = []
    Wire.putI64(&time, nowMs)
    section(7, time)
    var seed = [UInt8](repeating: 0, count: 16)
    arc4random_buf(&seed, 16)
    section(8, seed)
    section(9, languages())
    section(10, zone(days: d.zoneDays, at: nowMs))
    section(11, pairs(d.sessionKeys) { SessionStorage.values[$0] })
    // Environment variables and startup framing belong to mount.
    guard mounting else { return out }
    section(12, pairs(d.envVars) { name in
        if let specEnvironment {
            guard let value = specEnvironment[Array(name.utf8)], value.utf8.count <= maxEnvironmentValueBytes else { return nil }
            return value
        }
        return processEnvironmentValue(name)
    })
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
    let (start, beforeRange) = nowMs.subtractingReportingOverflow(reach)
    let (end, afterRange) = nowMs.addingReportingOverflow(reach)
    let fromMs = beforeRange ? Int64.min : start
    var untilMs = afterRange ? Int64.max : end
    func minutes(_ ms: Int64) -> Int32 {
        Int32(tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000)) / 60)
    }
    var offsets: [(Int64, Int32)] = [(fromMs, minutes(fromMs))]
    var cursor = Date(timeIntervalSince1970: Double(fromMs) / 1000)
    while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
        guard let ms = Int64(exactly: (next.timeIntervalSince1970 * 1000).rounded(.down)), ms <= untilMs else { break }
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
