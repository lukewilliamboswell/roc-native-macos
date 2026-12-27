@testable import HostCore
@testable import HostTestSupport

@MainActor
enum ShortcutIndexTests {
    private struct Handler {
        let order: UInt64
        var map: Keymap
        var down: Bool
        var filing: ShortcutIndex.Filing
    }

    private static func press(_ index: inout ShortcutIndex, _ map: Keymap, _ key: String) -> (UInt64?, Int64) {
        let before = index.visits
        let chords = Keymap.chords(hearing: key, code: "", flags: 8, down: true)
        let heard = index.newest(of: chords) { _ in map.match(key: key, code: "", flags: 8, inText: false) != nil }
        return (heard, index.visits - before)
    }

    static let cases: [Case] = [
        Case("ShortcutIndexTests.hearsWhatAWalkHears") {
            let maps = ["pa----P1:k", "pa----P1:K", "ka-----1:k", "pa----P1:1", "ka-----1:1", "pa----P1:/", "pa--S-P1:/",
                        "pa----P1:?", "po-----6:Escape", "pa---M-1:k", "paC---P1:k", "pa----P1:kpa----P1:jka-----1:k",
                        "a*", "o*", "pa----P1:ka*", "", "ka-----2:Ж", "pa-A--P1:7"].map { Keymap($0) }
            let keys = [("k", "KeyK"), ("K", "KeyK"), ("л", "KeyK"), ("j", "KeyJ"), ("1", "Digit1"), ("!", "Digit1"), ("&", "Digit1"),
                        ("/", "Slash"), ("?", "Slash"), ("Escape", "Escape"), ("Ж", ""), ("7", "Digit7"), ("¶", "Digit7"), ("", "")]
            var index = ShortcutIndex()
            var handlers: [Handler] = []
            var seed: UInt64 = 0x5c17, order: UInt64 = 0, heardSome = 0
            func pick(_ bound: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int((seed >> 32) % UInt64(bound))
            }
            for _ in 0..<20_000 {
                let map = maps[pick(maps.count)], down = pick(4) != 0
                switch pick(6) {
                case 0, 1:
                    guard handlers.count < 60 else { continue }
                    order += 1
                    handlers.append(Handler(order: order, map: map, down: down,
                                            filing: index.file(order, chords: map.chords(down: down))))
                case 2:
                    guard !handlers.isEmpty else { continue }
                    index.remove(handlers.remove(at: pick(handlers.count)).filing)
                case 3:
                    guard !handlers.isEmpty else { continue }
                    let at = pick(handlers.count)
                    index.remove(handlers[at].filing)
                    handlers[at].map = map
                    handlers[at].down = down
                    handlers[at].filing = index.file(handlers[at].order, chords: map.chords(down: down))
                default:
                    let (key, code) = keys[pick(keys.count)], flags = UInt8(pick(16) | (pick(8) == 0 ? 32 : 0)), inText = pick(2) == 0
                    // A handler can hear a chord and still leave it to an older one.
                    let deaf = UInt64(pick(4))
                    func hears(_ handler: Handler) -> Bool {
                        handler.down == down && handler.order % 4 != deaf
                            && handler.map.match(key: key, code: code, flags: flags, inText: inText) != nil
                    }
                    let expected = handlers.last(where: hears)?.order
                    let found = index.newest(of: Keymap.chords(hearing: key, code: code, flags: flags, down: down)) { asked in
                        handlers.contains { $0.order == asked && hears($0) }
                    }
                    if expected != nil { heardSome += 1 }
                    try check(found == expected, "\(key) at \(code) with \(flags) reached \(String(describing: found)), expected \(String(describing: expected)).")
                }
            }
            try check(heardSome > 1000, "Only \(heardSome) keys were heard.")
            for handler in handlers { index.remove(handler.filing) }
            try check(index.isEmpty, "The index keeps handlers that left.")
        },
        Case("ShortcutIndexTests.costsOnlyWhatMatches") {
            let map = Keymap("pa----P1:k")
            for size in [64, 4096] {
                var index = ShortcutIndex()
                let first = index.file(1, chords: map.chords(down: true))
                let others = (0..<size).map { n in
                    index.file(UInt64(n + 2), chords: Keymap("ka-----\("F\(n)".utf8.count):F\(n)").chords(down: true))
                }
                try check(index.visits == Int64(size + 1), "Mounting \(size) handlers went over \(index.visits).")
                try check(press(&index, map, "k") == (1, 1), "A press went over the handlers of other chords.")
                let before = index.visits
                index.remove(others[size / 2])
                try check(index.visits - before <= 2, "A release went over \(index.visits - before) handlers.")
                index.remove(first)
                try check(press(&index, map, "k") == (nil, 0), "A key that nobody hears went over handlers.")
            }
        },
        Case("ShortcutIndexTests.releasesManyOfOneChordInAnyOrder") {
            let map = Keymap("pa----P1:k"), size = 4096
            for order in ["oldest first", "newest first", "inside out"] {
                var index = ShortcutIndex()
                var filings = (1...size).map { index.file(UInt64($0), chords: map.chords(down: true)) }
                if order == "newest first" { filings.reverse() }
                if order == "inside out" { filings = Array(filings[(size / 2)...]) + filings[..<(size / 2)].reversed() }
                let before = index.visits
                for filing in filings { index.remove(filing) }
                try check(index.isEmpty && index.visits - before <= 4 * size,
                          "Releasing \(size) handlers \(order) went over \(index.visits - before).")
            }
        },
    ]
}
