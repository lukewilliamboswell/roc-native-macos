import Foundation

@MainActor
enum EffectSpanTests {
    static let cases = [
        Case("EffectSpanTests.transferCapture") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let previous = getenv("ROC_SAVE_DIR").map { String(cString: $0) }
            defer {
                if let previous { setenv("ROC_SAVE_DIR", previous, 1) }
                else { unsetenv("ROC_SAVE_DIR") }
            }
            try check(setenv("ROC_SAVE_DIR", directory.path, 1) == 0, "Could not set the test save directory.")
            let child = try ChildRun.run(["--case", "EffectSpanTests.driveTransfers"], timeout: 25)
            try check(!child.timedOut && child.reason == .exit && child.status == 0,
                      "Transfer capture child failed.\n\(child.errorText)")
        },
    ]

    static let childCases = [Case("EffectSpanTests.driveTransfers", driveTransfers)]

    private static func driveTransfers() throws {
        guard case .directory(let path) = Settings.current.saves else {
            throw CheckFailure(message: "Missing test save directory.", file: #filePath, line: #line)
        }
        let directory = URL(fileURLWithPath: path)
        let source = directory.appendingPathComponent("source")
        let data = Data("file contents".utf8)
        try data.write(to: source)
        Observe.start(.init(lossless: true, destination: path))
        let capture = try require(Observe.current, "The transfer capture did not start.")
        defer { capture.stop() }

        var services = ServiceRegistry.core
        services.register(teardownOrder: 1, HttpService.init)
        try ServiceTableTests.recording(services, grants: HttpGrantTests.table()) { host in
            let http = try require(host.serviceTable[1] as? HttpService, "Missing HTTP handler.")
            http.transport.startsSuspended = true
            var finished = 0
            let finish = http.transport.finished
            http.transport.finished = { id, task, payload in
                finished += 1
                finish(id, task, payload)
            }
            let body = HttpGrantTests.requestBody("https://example.test/")
            host.apply([0] + ServiceTableTests.effect(1, kind: 1, body: body)
                           + ServiceTableTests.effect(2, kind: 1, body: body), layout: false)
            http.transport.queue.waitUntilAllOperationsAreFinished()
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            http.expireHttp(id: 2)
            try ServiceTableTests.wait { finished == 2 }

            let entry = try require(host.fileEntry(source.path), "Missing file fixture.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Could not mint the file.")
            let token = RocBoxU64.value(of: box)
            var range: [UInt8] = []
            Wire.putU64(&range, 0)
            Wire.putU64(&range, entry.size)
            var read = [UInt8(1)] + range
            Wire.putU64(&read, entry.size)
            @MainActor func reading(_ id: UInt32) -> [UInt8] {
                ServiceTableTests.effect(id, kind: 11, handles: [token], body: read)
            }
            let files = try require(host.fileService, "Missing file service.")
            var submitted: [UInt32] = []
            files.didSubmitRead = { submitted.append($0.id) }
            files.queue.suspend()
            do {
                defer { files.queue.resume() }
                host.apply([0] + reading(3) + reading(4), layout: false)
                try ServiceTableTests.wait { Set(submitted) == [3, 4] }
                host.apply([0] + ServiceTableTests.cancel(3), layout: false)
            }
            files.queue.sync(flags: .barrier) {}
            // The producer posted the successful read for 4. Its main actor
            // task has not resumed yet, so CANCEL still wins.
            host.apply([0] + ServiceTableTests.cancel(4) + reading(5), layout: false)
            try ServiceTableTests.wait { host.pending.requests == 0 }
            let wanted = [
                ServiceTableTests.Frame(id: 2, bytes: Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true)),
                .init(id: 5, bytes: Wire.serviceAnswer(tag: 16, Array(data), handleCount: 0, last: true)),
            ]
            try check(ServiceTableTests.received == wanted, "A discarded transfer reached Roc or a valid reply was lost.")

            @MainActor func saving(_ name: String) -> [UInt8] {
                var body = range
                Wire.putStr(&body, name)
                return ServiceTableTests.command(107, handles: [token], body: body)
            }
            host.apply([0] + saving("copied") + saving("missing/failed"), layout: false)
            try ServiceTableTests.wait { host.pending.posted == 0 && host.pending.requests == 0 }
            try check(try Data(contentsOf: directory.appendingPathComponent("copied")) == data,
                      "The copy changed the file contents.")

            do {
                files.queue.suspend()
                defer { files.queue.resume() }
                host.apply([0] + saving("late"), layout: false)
                try ServiceTableTests.wait { host.pending.requests == 1 }
                host.apply([0] + saving("abandoned"), layout: false)
                host.stop()
            }
            try ServiceTableTests.wait { host.pending.requests == 0 }
            try check(ServiceTableTests.received == wanted, "A save command sent a Roc reply.")
            try check(try Data(contentsOf: directory.appendingPathComponent("late")) == data,
                      "Teardown interrupted the submitted copy.")
            try check(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("abandoned").path),
                      "Teardown submitted a queued save.")
        }
        try check(capture.writer.stop() == .complete, "The transfer capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        try checkCapture(db)
    }

    private static func checkCapture(_ db: SqliteLibrary) throws {
        let commands = try db.prepare("SELECT effect_id FROM effects WHERE kind = 107 AND event = 'requested' ORDER BY id")
        var saves: [Int64] = []
        while try commands.step() { saves.append(try require(commands.integer(0), "Missing save command identity.")) }
        try check(saves.count == 4 && saves.allSatisfy { $0 < 0 }, "The capture did not preserve the four save command identities.")

        try checkEffect(db, 1, "requested cancelled", outcome: "cancelled")
        try checkEffect(db, 2, "requested timed-out delivered", outcome: "timeout")
        try checkEffect(db, 3, "requested queued started cancelled", outcome: "cancelled", postedOutcome: .cancelled)
        try checkEffect(db, 4, "requested queued started cancelled", outcome: "cancelled", postedOutcome: .ok)
        try checkEffect(db, 5, "requested queued started completed delivered", outcome: "ok", accepted: true)
        try checkEffect(db, saves[0], "requested queued started completed", outcome: "ok", accepted: true)
        try checkEffect(db, saves[1], "requested queued started completed", outcome: "failed", accepted: true)
        try checkEffect(db, saves[2], "requested queued started cancelled", outcome: "cancelled")
        try checkEffect(db, saves[3], "requested cancelled", outcome: "cancelled", measured: false)
        let gaps = try db.prepare("SELECT 1 FROM gaps")
        try check(try !gaps.step(), "The lossless transfer capture has gaps.")
    }

    private static func checkEffect(_ db: SqliteLibrary, _ id: Int64, _ events: String, outcome: String,
                                    accepted: Bool = false, measured: Bool = true, postedOutcome: ObserveOutcome? = nil) throws {
        let rows = try db.prepare("""
            SELECT group_concat(event, ' '), max(outcome)
            FROM (SELECT event, outcome FROM effects WHERE effect_id = \(id) ORDER BY id)
            """)
        try check(try rows.step() && rows.text(0) == events && rows.text(1) == outcome,
                  "Unexpected lifecycle for transfer \(id).")
        let crossing = try db.prepare("""
            SELECT action, thread_id, at_ns, args FROM transitions
            WHERE model = 'effect_records' AND args LIKE '\(id) %'
              AND action IN ('resultPosted', 'resultDelivered')
            ORDER BY seq
            """)
        let spans = try db.prepare("SELECT thread_id, start_ns, end_ns FROM spans WHERE span = 'effect-job' AND arg = \(id)")
        if measured {
            try check(try crossing.step() && crossing.text(0) == "resultPosted", "Transfer \(id) did not post its result.")
            if let postedOutcome {
                try check(crossing.text(3) == "\(id) 11 \(postedOutcome.rawValue)",
                          "File transfer \(id) posted the wrong producer outcome.")
            }
            try check(try spans.step(), "Transfer \(id) lost its off-main interval.")
            let thread = try require(crossing.integer(1), "Missing result producer thread.")
            let start = try require(spans.integer(1), "Missing transfer start time.")
            let end = try require(spans.integer(2), "Missing transfer end time.")
            let posted = try require(crossing.integer(2), "Missing result post time.")
            try check(thread == spans.integer(0) && thread != Observe.current?.ui && start < end && end <= posted,
                      "Transfer \(id) did not use the producer's thread and clock.")
            if accepted {
                try check(try crossing.step() && crossing.text(0) == "resultDelivered" && crossing.integer(1) == Observe.current?.ui,
                          "Transfer \(id) did not cross from its producer to the main actor.")
            }
        }
        try check(try !crossing.step(), "Unexpected result crossing for transfer \(id).")
        try check(try !spans.step(), "Unexpected span for transfer \(id).")
    }
}
