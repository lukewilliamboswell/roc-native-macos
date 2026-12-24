import AppKit
@testable import HostCore
@testable import HostHttp
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum EffectSpanTests {
    private static let saves = OwnProcess(directory: "TMPDIR")

    static let cases: [Case] = [
        Case("EffectSpanTests.transferCapture", process: saves, driveTransfers),
        Case("EffectSpanTests.saveCutOffByReload", process: saves, driveCutOffSave),
        Case("EffectSpanTests.appCommandsFinishTheirCapture", process: saves, driveAppCommands),
        Case("EffectSpanTests.asyncSaveOnQuitWaitsThenQuitsTest", process: saves, driveQuitSaves),
    ]

    /// The child's own folder. `FileManager` gives one that children share.
    private static func folder() throws -> String {
        String(cString: try require(getenv("TMPDIR"), "The child has no folder of its own."))
    }

    /// Chooses a place at once, as a user who presses Return does.
    private struct ChosenPlaces: FilePanels {
        let folder: String

        func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel {
            ScriptedFilePanels().open(choice, over: window, chosen: chosen)
        }

        func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
            ScriptedFilePanels().openFolder(over: window, chosen: chosen)
        }

        func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
            let panel = ScriptedFilePanels.Panel(.save(name), over: window) { chosen($0?.first.map { GivenFile(withoutAccessTo: $0) }) }
            MainActorHop.post { panel.choose([folder + "/" + name]) }
            return panel
        }
    }

    /// Holds each file until the test opens the gate.
    private struct GatedDisk: Disk {
        let started = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0), fails: Bool

        func flush(_ descriptor: Int32, _ name: String) throws(FileWriter.Failure) {
            if name != "." {
                started.signal()
                gate.wait()
            }
            try SystemDisk().flush(descriptor, name)
        }

        func rename(_ part: String, in parts: Int32, to name: String, in folder: Int32) throws(FileWriter.Failure) {
            if fails { throw .system(EIO) }
            try SystemDisk().rename(part, in: parts, to: name, in: folder)
        }
    }

    private static func driveAppCommands() throws {
        let path = try folder()
        Observe.start(.init(lossless: true, destination: path))
        let capture = try require(Observe.current, "The app command capture did not start.")
        defer { capture.stop() }
        let commands = WindowLifecycle.Command.allCases.flatMap {
            ServiceTableTests.command($0.rawValue, body: [])
        }
        try ServiceTableTests.recording(.files, firstEventBatch: [0] + commands) { host in
            var terminated = false
            host.terminateApplication = { [weak host] in
                host?.stopForExit()
                capture.stop()
                terminated = true
            }
            host.send(51, 73, [])
            try check(!host.canTurn() && !terminated, "Exit ran before the delivering turn finished its tick.")
            try MainLoop.wait { terminated }
        }
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        let foreignKeys = try db.prepare("PRAGMA foreign_key_check")
        try check(try !foreignKeys.step(), "The exit capture has an invalid reference.")
        let tick = try db.prepare("""
            SELECT ticks.end_ns > ticks.start_ns, ticks.turns, ticks.end_ns >= turns.end_ns
            FROM turns JOIN ticks ON ticks.id = turns.tick_id WHERE turns.node = 51 AND turns.handler = 73
            """)
        try check(try tick.step() && tick.integer(0) == 1 && tick.integer(1) == 1 && tick.integer(2) == 1,
                  "The exit turn did not finish its parent tick.")
        let effectRows = try db.prepare("""
            SELECT kind, group_concat(event, ' ')
            FROM (SELECT kind, event FROM effects WHERE kind BETWEEN 231 AND 233 ORDER BY id)
            GROUP BY kind ORDER BY kind
            """)
        for kind in [231, 232, 233] {
            try check(try effectRows.step() && effectRows.integer(0) == Int64(kind)
                      && effectRows.text(1) == "requested completed", "App command \(kind) lost its completion record.")
        }
        try check(try !effectRows.step(), "The capture recorded an extra app command.")
    }

    /// The page goes while its save is copied. The copy goes on, and its work
    /// is counted, whether or not a recording listens.
    private static func driveCutOffSave() throws {
        let path = try folder()
        let source = URL(fileURLWithPath: path).appendingPathComponent("source")
        try Data("file contents".utf8).write(to: source)
        let work = RequestCounts()
        @MainActor func cutOff() throws {
            let before = work.read()
            try ServiceTableTests.recording(.files) { host in
                host.requests.specWork = work
                let files = try require(host.fileService, "Missing file service."), disk = GatedDisk(fails: false)
                files.filePanels = ChosenPlaces(folder: path)
                files.saveDisk = disk
                let entry = try require(FileEntry.open(source.path).file, "Missing file fixture.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Could not mint the file.")
                // A part of the file, which no volume can clone.
                var body: [UInt8] = []
                Wire.putU64(&body, 1)
                Wire.putU64(&body, entry.size - 1)
                Wire.putStr(&body, "copy")
                host.apply([0] + ServiceTableTests.effect(9, kind: 65, handles: [RocBoxU64.value(of: box)], body: body), layout: false)
                host.pageHandles.releaseUnsent(box)
                try MainLoop.wait { files.saving.load.running == 1 && host.pending.posted == 0 }
                disk.started.wait()
                host.stop()
                disk.gate.signal()
                try MainLoop.wait { host.pending.requests == 0 }
            }
            let done = WorkCounters.delta(from: before, to: work.read())
            try check(done.fileOpen == 2 && done.fileRead == 1 && done.fileReadBytes == 12 && done.mainWake == 2,
                      "The cut off save counted \(done.fileOpen) opens, \(done.fileRead) reads, \(done.fileReadBytes) bytes and \(done.mainWake) wakes.")
        }
        try cutOff()
        Observe.start(.init(lossless: true, destination: path))
        let capture = try require(Observe.current, "The capture did not start.")
        defer { capture.stop() }
        try cutOff()
        try check(capture.writer.stop() == .complete, "The capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        let rows = try db.prepare("SELECT group_concat(part || ' ' || op || ' ' || count) FROM (SELECT * FROM request_work ORDER BY part, op)")
        let found = try rows.step() ? rows.text(0) ?? "" : ""
        try check(found == "after-end file-open 1,after-end main-wake 1,request file-open 1,request file-read 1,request file-read-bytes 12,request main-wake 1,request request-bytes 24",
                  "The capture has \(found).")
    }

    private static func driveQuitSaves() throws {
        let path = try folder()
        let directory = URL(fileURLWithPath: path)
        let input = directory.appendingPathComponent("source")
        let contents = Data("Save before quitting.".utf8)
        try contents.write(to: input)
        for name in ["exported", "failed"] {
            try ServiceTableTests.recording(.files) { host in
                let fileService = try require(host.fileService, "Missing file service.")
                let file = try require(FileEntry.open(input.path).file, "Missing save fixture.")
                let box = try require(host.pageHandles.mint(file, as: .file), "Missing save handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, file.size)
                Wire.putStr(&body, name)
                let save = ServiceTableTests.effect(9, kind: 65, handles: [RocBoxU64.value(of: box)], body: body)
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + AlertTests.elem("ui-window", 1, in: 0))
                host.node(1).listeners["close-request"] = (handler: 71, kind: 0, policies: 0)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                let disk = GatedDisk(fails: name == "failed")
                fileService.filePanels = ChosenPlaces(folder: path)
                fileService.saveDisk = disk
                host.post { host.apply([0] + save) }
                try MainLoop.wait { host.pending.requests == 1 && host.pending.posted == 0 }
                disk.started.wait()
                try check(fileService.hasSaveWork && host.lifecycle.terminationPending && replies.isEmpty,
                          "Quit ended before the submitted save had a chance to write.")
                disk.gate.signal()
                try MainLoop.wait { host.pending.requests == 0 && !replies.isEmpty }
                try check(replies == [false] && !host.lifecycle.terminationPending && host.canTurn(),
                          "A save that the app did nothing about failed to release the held quit.")
                try check(ServiceTableTests.received.map(\.id) == [9], "The app did not hear what came of its save.")
                let output = directory.appendingPathComponent(name)
                if name == "exported" {
                    let saved = String(decoding: try Data(contentsOf: output), as: UTF8.self)
                    try check(saved == "Save before quitting.", "The saved file holds \(saved).")
                    var terminated = false
                    host.terminateApplication = { terminated = true }
                    host.apply([0] + ServiceTableTests.command(WindowLifecycle.Command.continueQuit.rawValue, body: []))
                    try MainLoop.wait { terminated }
                    try check(replies == [false] && !host.canTurn(), "Quit now repeated a refused native reply.")
                } else {
                    try check(!FileManager.default.fileExists(atPath: output.path), "A rejected write created a file.")
                }
            }
        }
    }

    private static func driveTransfers() throws {
        let path = try folder()
        let directory = URL(fileURLWithPath: path)
        let source = directory.appendingPathComponent("source")
        let data = Data("file contents".utf8)
        try data.write(to: source)
        Observe.start(.init(lossless: true, destination: path))
        let capture = try require(Observe.current, "The transfer capture did not start.")
        defer { capture.stop() }

        var services = ServiceRegistry.core
        services.register(teardownOrder: 1, HttpService.init)
        try ServiceTableTests.recording(services, grants: GrantIntegrationTests.all) { host in
            let http = try require(host.serviceTable[1] as? HttpService, "Missing HTTP handler.")
            http.transport.configuration = SilentServer.configuration
            var finished = 0
            let finish = http.transport.finished
            http.transport.finished = { id, task, payload, result in
                finished += 1
                finish(id, task, payload, result)
            }
            let body = HttpGrantTests.requestBody("https://example.test/")
            host.apply([0] + ServiceTableTests.effect(1, kind: 1, body: body)
                           + ServiceTableTests.effect(2, kind: 1, body: body), layout: false)
            http.transport.queue.waitUntilAllOperationsAreFinished()
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            http.expireHttp(id: 2)
            try MainLoop.wait { finished == 2 }

            let entry = try require(FileEntry.open(source.path).file, "Missing file fixture.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Could not mint the file.")
            let token = RocBoxU64.value(of: box)
            var range: [UInt8] = []
            Wire.putU64(&range, 0)
            Wire.putU64(&range, entry.size)
            @MainActor func reading(_ id: UInt64) -> [UInt8] {
                ServiceTableTests.effect(id, kind: 13, handles: [token], body: [1] + range)
            }
            let files = try require(host.fileService, "Missing file service.")
            files.queue.suspend()
            do {
                defer { files.queue.resume() }
                host.apply([0] + reading(3) + reading(4), layout: false)
                try check(files.jobsInFlight == 2, "The host did not take both digests.")
                host.apply([0] + ServiceTableTests.cancel(3), layout: false)
            }
            files.queue.sync(flags: .barrier) {}
            // The producer posted the digest for 4. Its main actor
            // task has not resumed yet, so CANCEL still wins.
            host.apply([0] + ServiceTableTests.cancel(4) + reading(5), layout: false)
            try MainLoop.wait { host.pending.requests == 0 }
            let wanted = [
                ServiceTableTests.Frame(id: 2, bytes: Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true)),
                .init(id: 5, bytes: FileServiceTests.digestAnswer(Array(data))),
            ]
            try check(ServiceTableTests.received == wanted, "A discarded transfer reached Roc or a valid reply was lost.")

            @MainActor func saving(_ id: UInt64, _ name: String) -> [UInt8] {
                var body = range
                Wire.putStr(&body, name)
                return ServiceTableTests.effect(id, kind: 65, handles: [token], body: body)
            }
            files.filePanels = ChosenPlaces(folder: path)
            host.apply([0] + saving(6, "copied"), layout: false)
            try MainLoop.wait { ServiceTableTests.received.count == 3 }
            files.filePanels = ChosenPlaces(folder: path + "/missing")
            host.apply([0] + saving(7, "failed"), layout: false)
            try MainLoop.wait { host.pending.posted == 0 && host.pending.requests == 0 }
            let saved = ServiceTableTests.received.dropFirst(2)
            try check(saved.map(\.id) == [6, 7] && saved.last?.bytes == Wire.serviceAnswer(tag: 13, [3], handleCount: 0, last: true),
                      "The page did not hear what came of its saves.")
            try check(try Data(contentsOf: directory.appendingPathComponent("copied")) == data,
                      "The copy changed the file contents.")

            let disk = GatedDisk(fails: false)
            files.filePanels = ChosenPlaces(folder: path)
            files.saveDisk = disk
            host.apply([0] + saving(8, "late"), layout: false)
            try MainLoop.wait { host.pending.requests == 1 }
            disk.started.wait()
            host.apply([0] + saving(9, "abandoned"), layout: false)
            host.stop()
            disk.gate.signal()
            try MainLoop.wait { host.pending.requests == 0 }
            try check(ServiceTableTests.received.count == 4, "A save answered a page that has gone.")
            try check(try Data(contentsOf: directory.appendingPathComponent("late")) == data,
                      "Teardown interrupted the submitted copy.")
            try check(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("abandoned").path),
                      "Teardown wrote a save whose place nobody chose.")
        }
        try check(capture.writer.stop() == .complete, "The transfer capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        try checkCapture(db)
    }

    private static func checkCapture(_ db: SqliteLibrary) throws {
        // Cancelled before its work got a thread, 3 never started.
        try checkEffect(db, 1, "requested cancelled", outcome: "cancelled")
        try checkEffect(db, 2, "requested timed-out delivered", outcome: "timeout")
        try checkEffect(db, 3, "requested queued cancelled", outcome: "cancelled", measured: false)
        try checkEffect(db, 4, "requested queued started cancelled", outcome: "cancelled", postedOutcome: .ok)
        try checkEffect(db, 5, "requested queued started completed delivered", outcome: "ok", accepted: true)
        try checkEffect(db, 6, "requested queued started completed delivered", outcome: "ok", accepted: true)
        try checkEffect(db, 7, "requested queued started completed delivered", outcome: "failed", accepted: true)
        try checkEffect(db, 8, "requested queued started cancelled", outcome: "cancelled")
        try checkEffect(db, 9, "requested cancelled", outcome: "cancelled", measured: false)
        let gaps = try db.prepare("SELECT 1 FROM gaps")
        try check(try !gaps.step(), "The lossless transfer capture has gaps.")
    }

    /// What a recording of `body` has of these requests, each step with its outcome's number.
    static func recordedSteps(_ ids: ClosedRange<UInt64>, _ body: () throws -> Void) throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        Observe.start(.init(lossless: true, destination: folder.path))
        let capture = try require(Observe.current, "The capture did not start.")
        defer { capture.stop() }
        try body()
        try check(capture.writer.stop() == .complete, "The capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        return try ids.map { id in
            let found = try db.prepare("""
                SELECT group_concat(action || ' ' || replace(args, rtrim(args, '0123456789'), ''), ', ')
                FROM (SELECT action, args FROM transitions WHERE model = 'effect_records' AND kind = 'step' AND args LIKE '\(id) %' ORDER BY seq)
                """)
            return try found.step() ? found.text(0) ?? "" : ""
        }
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
                try check(crossing.text(3) == "\(id) 13 \(postedOutcome.rawValue)",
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
