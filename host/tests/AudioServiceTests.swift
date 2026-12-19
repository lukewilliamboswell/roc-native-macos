import Foundation

@MainActor
enum AudioServiceTests {
    private typealias Services = ServiceTableTests
    private static let period: [UInt8] = [100, 0, 0, 0]

    private static func missingAsset(track: UInt8) -> [UInt8] {
        // "." is invalid regardless of the current assets directory.
        Services.command(340, body: [1, track, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 46])
    }

    private static func flush() throws {
        var done = false
        MainActorFIFO.shared.post { done = true }
        try Services.wait { done }
    }

    static let cases: [Case] = [
        Case("AudioServiceTests.statusWireAndCoalescing") {
            try Services.recording { host in
                var batch = [UInt8(0)] + Services.effect(5, kind: 342, body: period)
                batch += Services.command(340, body: [7, 0, 0, 0, 0])
                batch += Services.command(340, body: [7, 0, 0, 0, 63]) // 0.5
                batch += Services.command(340, body: [8, 2, 0, 0, 64, 193]) // -12 dB
                batch += Services.command(340, body: [10, 1])
                host.apply(batch, layout: false)
                try check(Services.received.isEmpty, "A status change re-entered the engine.")
                try flush()
                var status = [UInt8](repeating: 0, count: 98)
                status[36] = 63
                status[45] = 1
                status[60] = 64
                status[61] = 193
                let header: [UInt8] = [32, 0, 86, 1, 0, 0, 0, 0, 98, 0, 0, 0]
                try check(Services.received == [Services.Frame(id: 5, bytes: header + status)],
                          "Expected only the latest status, with a non-final tag and little-endian EQ values.")
                try check(host.request(5) != nil, "A status frame ended its subscription.")
            }
        },
        Case("AudioServiceTests.reentrantEventsShareTheBacklogBound") {
            var firstAnswer: [UInt8] = [0]
            firstAnswer += missingAsset(track: 65)
            firstAnswer += missingAsset(track: 66)
            try Services.recording(firstEventBatch: firstAnswer) { host in
                var batch: [UInt8] = [0]
                batch += Services.effect(5, kind: 341)
                for track in UInt8(1)...64 { batch += missingAsset(track: track) }
                host.apply(batch, layout: false)

                var firstDrainCount: Int?
                MainActorFIFO.shared.post { firstDrainCount = Services.received.count }
                try Services.wait { firstDrainCount != nil }
                try check(firstDrainCount == 64, "The drain did not yield before delivering newly queued events.")
                try flush()

                let frames = Services.received
                let tracks = frames.compactMap { $0.bytes.dropFirst(13).first }
                try check(frames.count == 65 && tracks == Array(UInt8(1)...65),
                          "The 63 initial events still waiting should leave room for only one new event.")
            }
        },
        Case("AudioServiceTests.cancelAndReuse") {
            try Services.recording { host in
                var batch = [UInt8(0)] + Services.effect(8, kind: 342, body: period)
                batch += Services.cancel(8)
                batch += Services.effect(8, kind: 341)
                batch += missingAsset(track: 9)
                batch += missingAsset(track: 4)
                host.apply(batch, layout: false)
                try flush()
                let frames = Services.received
                try check(frames.count == 2, "A cancelled status leaked or an event was lost.")
                for (frame, track) in zip(frames, [UInt8(9), UInt8(4)]) {
                    try check(frame.id == 8 && frame.bytes.count > 26 &&
                              frame.bytes.prefix(8).elementsEqual([32, 0, 85, 1, 0, 0, 0, 0]) &&
                              frame.bytes[12..<22].elementsEqual([1, track, 0, 0, 0, 0, 0, 0, 0, 0]),
                              "The unsupported asset events arrived out of order or with the wrong tag.")
                }
                host.apply([0] + missingAsset(track: 2) + Services.cancel(8), layout: false)
                try flush()
                try check(Services.received == frames && host.request(8) == nil, "Cancellation delivered a queued event.")
            }
        },
        Case("AudioServiceTests.teardownDropsQueuedData") {
            try Services.recording { host in
                host.apply([0] + Services.effect(1, kind: 342, body: period), layout: false)
                host.stop()
                try flush()
                try check(Services.received.isEmpty, "A status arrived after teardown.")
            }
        },
        Case("AudioServiceTests.analysisWire") {
            try Services.recording { host in
                let audio = try require(host.serviceTable[343] as? AudioService, "Missing analysis subscription.")
                let snap = AudioSnapshot(generation: 0, seq: 1, centreFrame: 48, sampleRate: 48000,
                                         rmsDb: -2, peakDb: -1, bandsDb: Array(repeating: 1, count: 24),
                                         envelopeMin: Array(repeating: -0.5, count: 32),
                                         envelopeMax: Array(repeating: 0.5, count: 32), waveform: [])
                var expected = [UInt8](repeating: 0, count: 14)
                expected += [240, 63, 0, 0, 0, 192, 0, 0, 128, 191] // 1 ms, -2 dB, -1 dB
                for _ in 0..<24 { expected += [0, 0, 128, 63] }
                for _ in 0..<32 { expected += [0, 0, 0, 191] }
                for _ in 0..<32 { expected += [0, 0, 0, 63] }
                try check(audio.snapshotBytes(snap) == expected, "The analysis frame changed its wire format.")
            }
        },
        Case("AudioServiceTests.missingFile", fatalMessage: "audio: command 0 has the wrong number of file handles") {
            Services.makeHost().apply([0] + Services.command(340, body: [0]), layout: false)
        },
        Case("AudioServiceTests.invalidBypass", fatalMessage: "audio: Bypass needs a Bool") {
            Services.makeHost().apply([0] + Services.command(340, body: [10, 2]), layout: false)
        },
        Case("AudioServiceTests.trailingSubscriptionBytes", fatalMessage: "audio: subscription 341 has extra operands") {
            Services.makeHost().apply([0] + Services.effect(4, kind: 341, body: [0]), layout: false)
        },
        Case("AudioServiceTests.unknownOpcode", fatalMessage: "audio: unknown command 14") {
            Services.makeHost().apply([0] + Services.command(340, body: [14]), layout: false)
        },
    ]
}
