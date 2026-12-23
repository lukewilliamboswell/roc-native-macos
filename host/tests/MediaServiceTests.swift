import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum MediaServiceTests {
    private static let motion = "(prefers-reduced-motion: reduce)"
    private static let light = "(prefers-color-scheme: light)"

    private static func keys(_ queries: [String], _ stub: inout EngineStubResults) {
        var reader = Reader(stub.keys.bytes)
        var keys: [UInt8] = []
        while !reader.done {
            let tag = reader.u8()
            var body = reader.raw(Int(reader.u32()))
            if tag == 6 {
                body = []
                Wire.putU32(&body, UInt32(queries.count))
                for query in queries { Wire.putStr(&body, query) }
            }
            keys.append(tag)
            Wire.putU32(&keys, UInt32(body.count))
            keys += body
        }
        stub.keys.releaseBytes()
        stub.keys = .ownedBytes(keys)
    }

    private static func subscribe(_ id: UInt32, _ query: String) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, query)
        return ServiceTableTests.effect(id, kind: 16, body: body)
    }

    private static func set(_ query: String, _ value: String, on host: Host) throws {
        let result = host.perform(.init(k: 1, verb: "set-media", fields: [query, value]))
        guard case .next = result else { throw ItfProblem("set-media rejected a declared query.") }
    }

    static let cases: [Case] = [
        Case("MediaServiceTests.systemFactQueries") {
            let allOn = MediaFacts(dark: true, increaseContrast: true, reduceMotion: true,
                                   reduceTransparency: true, invertColors: true)
            let allOff = MediaFacts(dark: false, increaseContrast: false, reduceMotion: false,
                                    reduceTransparency: false, invertColors: false)
            for (enabled, disabled) in [
                ("(PREFERS-color-scheme: Dark )", light),
                ("(prefers-contrast: more)", "(prefers-contrast: no-preference)"),
                (motion, "(prefers-reduced-motion: no-preference)"),
                ("(prefers-reduced-transparency: reduce)", "(prefers-reduced-transparency: no-preference)"),
                ("(inverted-colors: inverted)", "(inverted-colors: none)"),
            ] {
                try check(allOn.matches(enabled) == true && allOn.matches(disabled) == false,
                          "The enabled system setting did not match \(enabled).")
                try check(allOff.matches(enabled) == false && allOff.matches(disabled) == true,
                          "The disabled system setting did not match \(disabled).")
            }
        },
        Case("MediaServiceTests.specSubscriptionsAndSnapshot") {
            _ = NSApplication.shared
            let appearance = NSApp.appearance
            defer { NSApp.appearance = appearance }
            NSApp.appearance = NSAppearance(named: .aqua)
            let spec = SpecSteps("roc-spec 1\n0\tinitial-media\t\(motion)\ttrue\n")
            try ServiceTableTests.recording(spec: spec, configure: { keys([motion, light], &$0) }) { host in
                host.apply([0] + subscribe(7, motion) + subscribe(8, motion), layout: false)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ServiceTableTests.received.isEmpty, "Mount resent a seeded value.")
                let work = try require(host.requests.specWork, "A spec counts no work.")
                try set(motion, "false", on: host)
                host.cancelEffect(id: 7)
                host.apply([0] + subscribe(7, light) + ServiceTableTests.effect(9, kind: 22), layout: false)
                try MainLoop.wait { host.pending.posted == 0 }
                let frames = ServiceTableTests.received
                try check(frames.map(\.id) == [8, 9], "A stale update answered a cancelled or re-used id.")
                try check(frames[0].bytes == Wire.serviceAnswer(tag: 22, [0], handleCount: 0, last: false),
                          "A media update used the wrong tag, terminal flag or value.")
                var answer = Reader(frames[1].bytes)
                try check(answer.u8() == 32 && answer.u8() == 1 && answer.u16() == 31 && answer.u32() == 0,
                          "An environment snapshot used the wrong envelope.")
                var sections = Reader(answer.raw(Int(answer.u32())))
                var tags: [UInt8] = []
                while !sections.done {
                    let tag = sections.u8()
                    tags.append(tag)
                    let bytes = sections.raw(Int(sections.u32()))
                    if tag == 6 {
                        try check(bytes == [0, 0], "A driven snapshot missed a change or read the system appearance.")
                    }
                }
                try check(tags == [1, 2, 3, 4, 6, 7, 8, 9, 10, 11] && answer.done,
                          "An environment snapshot included mount-only sections or trailing bytes.")
                try check(host.request(8) != nil && host.request(9) == nil,
                          "The update closed a subscription or the snapshot left its request open.")
                try set(motion, "false", on: host)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ServiceTableTests.received == frames, "Setting the same value emitted another update.")
                try check(work.read().mainWake == 2, "The update and the snapshot are not one wake each: \(work.read().mainWake).")
                // This one hears first that the value changed since the start.
                host.apply([0] + subscribe(10, motion), layout: false)
                try MainLoop.wait { host.pending.posted == 0 }
                let before = work.read().mainWake
                try set(motion, "true", on: host)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(ServiceTableTests.received.dropFirst(2).map(\.id) == [10, 8, 10] && work.read().mainWake == before + 1,
                          "An update that two subscriptions share is not one wake.")
            }
        },
        Case("MediaServiceTests.liveAppearanceAndBootGap") {
            _ = NSApplication.shared
            let appearance = NSApp.appearance
            defer { NSApp.appearance = appearance }
            NSApp.appearance = NSAppearance(named: .aqua)
            try ServiceTableTests.recording(configure: { keys([light], &$0) }) { host in
                NSApp.appearance = NSAppearance(named: .darkAqua)
                host.apply([0] + subscribe(4, light), layout: false)
                try check(ServiceTableTests.received.isEmpty, "A boot-gap update entered Roc during subscription.")
                try MainLoop.wait { host.pending.posted == 0 }
                let dark = ServiceTableTests.Frame(id: 4, bytes: Wire.serviceAnswer(tag: 22, [0], handleCount: 0, last: false))
                try check(ServiceTableTests.received == [dark], "A light-to-dark change before subscription was lost.")

                let window = host.primaryWindow.window
                window.appearance = NSAppearance(named: .darkAqua)
                NSApp.appearance = NSAppearance(named: .aqua)
                try MainLoop.wait { ServiceTableTests.received.count >= 2 && host.pending.posted == 0 }
                let bright = ServiceTableTests.Frame(id: 4, bytes: Wire.serviceAnswer(tag: 22, [1], handleCount: 0, last: false))
                try check(ServiceTableTests.received == [dark, bright],
                          "An application appearance change should update a subscription even when its window stays dark.")
                try check(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                          "The app's media fact and the explicitly dark window should remain independent.")
            }
        },
        Case("MediaServiceTests.unknownQueryWithNUL", fatalMessage: "unsupported media query \"bad\\0query\", supported queries are (prefers-color-scheme: dark)") {
            try ServiceTableTests.recording(
                spec: SpecSteps("roc-spec 1\n"), configure: { keys(["bad\0query"], &$0) }
            ) { _ in }
        },
        Case("MediaServiceTests.unknownQuery", fatalMessage: "unsupported media query \"(min-width: 600px)\"") {
            try ServiceTableTests.recording(
                spec: SpecSteps("roc-spec 1\n"), configure: { keys(["(min-width: 600px)"], &$0) }
            ) { _ in }
        },
    ]
}
