import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// Requests for files and the panels of two windows, with scripted panels.
@MainActor
enum FilePanelsModelTests {
    static let model = "file_panels"
    private static let file = "host/tests/corpus/todos-declarations.bin"

    /// A window with a file button in it.
    static func window(_ number: Int) -> UInt32 { UInt32(number * 10) }

    static func twoWindows() -> [UInt8] {
        var batch: [UInt8] = [0, 25, 1] + AlertTests.elem("ui-windows", 1, in: 0)
        for number in 1...2 {
            batch += AlertTests.elem("ui-window", window(number), in: 1) + AlertTests.elem("ui-file-button", window(number) + 1, in: window(number))
            batch += WindowOwnershipModelTests.listener(window(number), handler: 90, type: "close-request")
        }
        return batch
    }

    static func pick(_ id: Int, several: Bool = false, filters: String = "") -> [UInt8] {
        var body: [UInt8] = [several ? 1 : 0]
        Wire.putStr(&body, filters)
        return ServiceTableTests.effect(UInt64(id), kind: 59, body: body)
    }

    /// Ask as a turn of the window does.
    static func ask(_ batch: [UInt8], in number: Int, of host: Host) throws {
        let owner = try require(host.window(of: host.node(window(number))), "Window \(number) has gone.")
        host.eventWindow = owner
        defer { host.eventWindow = nil }
        host.apply([0] + batch)
    }

    @MainActor
    private final class Replay {
        private let host: Host
        private let files: FileService
        private let panels = ScriptedFilePanels()
        private var asked = 0
        private var cancelled: Set<Int> = []
        /// The files of a request open once the test lets them.
        private var gates: [(id: Int, gate: DispatchSemaphore)] = []

        init(_ host: Host) throws {
            self.host = host
            files = try require(host.fileService, "Missing file service.")
            files.filePanels = panels
            // No opening counts as stalled, however slow the test is.
            files.opening = FileJobs(on: DispatchQueue(label: "roc-native-macos.files.test"), places: 1, later: FileJobTests.Timer().later)
            host.apply(twoWindows())
        }

        /// The files that still wait open, so no thread is left behind.
        func finish() { for (_, gate) in gates { gate.signal() } }

        private func settle() throws {
            try MainLoop.wait { [host, files] in host.turnQueue.isEmpty && host.pending.posted == files.openSelections }
        }

        private func native(_ number: Int) -> NSWindow? { host.nodes[window(number)].flatMap(host.window(of:))?.window }

        private func panel(_ number: Int) throws -> ScriptedFilePanels.Panel {
            try require(panels.opens.first { $0.window === native(number) }, "Window \(number) shows no panel.")
        }

        /// A request is told by its filter. The panel of a button has none.
        private func request(of panel: ScriptedFilePanels.Panel) -> Int {
            guard case .open(let choice) = panel.question, let filter = choice.filters.first else { return 0 }
            return Int(filter.dropFirst(4)) ?? -1
        }

        func perform(_ step: ItfTrace.State) throws {
            @MainActor func number(_ name: String) throws -> Int { try require(step.picks[name]?.int, "Missing \(name) in \(step.action).") }
            switch step.action {
            case "init": break
            case "ask":
                asked += 1
                try ask(pick(asked, filters: ".ask\(asked)"), in: number("window"), of: host)
            case "press":
                let button = try require(host.node(window(number("window")) + 1).view as? NSButton, "Missing file button.")
                try check(button.sendAction(button.action, to: button.target), "The file button lost its target.")
            case "choose":
                let shown = try panel(number("window")), gate = DispatchSemaphore(value: 0)
                gates.append((request(of: shown), gate))
                files.opening.add { _ in gate.wait() }
                shown.choose([file])
            case "pressCancel": try panel(number("window")).cancel(nil)
            case "opened":
                gates.removeFirst().gate.signal()
                let left = gates.count
                try MainLoop.wait { [files] in files.openSelections == left }
            case "cancel":
                let id = try number("id")
                cancelled.insert(id)
                host.apply([0] + ServiceTableTests.cancel(UInt64(id)))
                if let index = gates.firstIndex(where: { $0.id == id }) { gates.remove(at: index).gate.signal() }
            case "close": host.apply([0] + AlertTests.remove(window(try number("window"))))
            default: throw ItfProblem("Unknown panel action \(step.action).")
            }
            try settle()
        }

        var state: ItfValue {
            func ids(_ values: [Int]) -> ItfValue { .list(values.map(ItfValue.int)) }
            let open = (1...2).filter { host.nodes[window($0)] != nil }
            let shown = open.compactMap { number in
                panels.opens.first { $0.window === native(number) }.map { (ItfValue.int(number), ItfValue.int(request(of: $0))) }
            }
            let picked = Wire.serviceAnswer(tag: 75, [], handleCount: 1, last: true).prefix(2)
            let answers = (0..<asked).map { index in
                let id = index + 1, received = ServiceTableTests.received.filter { $0.id == UInt64(id) }
                return (ItfValue.int(id), ItfValue.list(received.map { .text($0.bytes.starts(with: picked) && $0.handles.count == 1 ? "picked"
                    : $0.bytes == Wire.serviceAnswer(tag: 42, [], handleCount: 0, last: true) ? "canceled" : "something else") }))
            }
            let opening = gates.map(\.id), done = Set(ServiceTableTests.received.map { Int($0.id) })
            let waiting = asked == 0 ? [] : (1...asked).filter { id in
                !done.contains(id) && !cancelled.contains(id) && !opening.contains(id) && !shown.contains { $0.1 == .int(id) }
            }
            return .record([
                "open": .set(Set(open.map(ItfValue.int))), "waiting": ids(waiting), "shown": .map(Dictionary(uniqueKeysWithValues: shown)),
                "opening": ids(opening), "cancelled": .set(Set(cancelled.map(ItfValue.int))),
                "answers": .map(Dictionary(uniqueKeysWithValues: answers)),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try ServiceTableTests.recording(.files) { host in
            let run = try Replay(host)
            defer { run.finish() }
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let values) = step.values, let expected = values["state"] else { throw ItfProblem("No state.") }
                @MainActor func failure(_ problem: String, stopped: Bool = false) -> ReplayFailure {
                    ReplayFailure(model: model, trace: file.path, step: index, problem: problem,
                                  expected: expected.description, observed: run.state, stopped: stopped)
                }
                try report(.step(failure("Swift stopped during \(step.action)", stopped: true).description))
                do { try run.perform(step) } catch { throw failure(String(describing: error)) }
                if run.state != expected { throw failure("The panels differ after \(step.action).") }
            }
        }
        return trace.states.count - 1
    }

    private static func withPick(filters: String = "", _ body: (Host, FileService, ScriptedFilePanels) throws -> Void) throws {
        try ServiceTableTests.recording(.files) { host in
            let files = try require(host.fileService, "Missing file service."), panels = ScriptedFilePanels()
            files.filePanels = panels
            files.inFlight = InFlight()
            host.apply(twoWindows())
            try ask(pick(1, several: true, filters: filters), in: 1, of: host)
            try MainLoop.wait { !panels.opens.isEmpty }
            try body(host, files, panels)
        }
    }

    static let cases: [Case] = [
        Case("FilePanelsModelTests.whatCannotBeReadIsCounted") {
            for paths in [["host/tests/corpus", "host/tests/none"], []] {
                try withPick { host, _, panels in
                    panels.opens[0].choose(paths)
                    try MainLoop.wait { !ServiceTableTests.received.isEmpty }
                    var record: [UInt8] = []
                    Wire.putU32(&record, 0)
                    Wire.putU32(&record, UInt32(paths.count))
                    try check(ServiceTableTests.received.map(\.bytes) == [Wire.serviceAnswer(tag: 75, record, handleCount: 0, last: true)],
                              "The choice of \(paths) came as \(ServiceTableTests.received).")
                }
            }
        },
        // Only what the person chose holds back a quit and a step that waits for work.
        Case("FilePanelsModelTests.quitWaitsForChosenFiles") {
            try withPick { host, files, panels in
                let gate = DispatchSemaphore(value: 0)
                files.opening.add { _ in gate.wait() }
                defer { gate.signal() }
                @MainActor func held() -> [Bool] { [!files.inFlight.active(in: 0..<files.inFlight.next).isEmpty, host.pending.requests != 0] }
                try check(held() == [false, false], "An open panel is work to wait for.")
                panels.opens[0].choose([file])
                try check(held() == [true, true] && !files.hasSaveWork, "Nothing waits for the files that the user chose.")
                gate.signal()
                try MainLoop.wait { !ServiceTableTests.received.isEmpty && held() == [false, false] }
            }
        },
        Case("FilePanelsModelTests.answersWaitForTheClickBeforeThem") {
            for chosen in [[file], nil] {
                try withPick { host, files, panels in
                    host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
                    host.loads[window(1) + 1] = [try require(host.request(900), "The load did not begin.")]
                    let click = try require(host.keepPlace(of: try require(host.node(window(1) + 1).view, "Missing button.")) {}, "The click did not wait.")
                    panels.opens[0].choose(chosen)
                    try MainLoop.wait { files.openSelections == 0 && host.pending.posted == 0 }
                    try check(ServiceTableTests.received.isEmpty, "The answer came before the click.")
                    host.release(click)
                    try MainLoop.wait { !ServiceTableTests.received.isEmpty }
                    try check(ServiceTableTests.received.map(\.id) == [1], "The answers were \(ServiceTableTests.received).")
                }
            }
        },
        // As with a file button, so that a waiting key goes to the window in front.
        Case("FilePanelsModelTests.aChoiceIsInputOfItsWindow") {
            try withPick { host, _, panels in
                let owner = try require(host.window(of: host.node(window(1))), "Missing window."), before = host.lastInput
                panels.opens[0].choose([file])
                try MainLoop.wait { !ServiceTableTests.received.isEmpty }
                try check(host.lastInput > before && owner.lastInput == host.lastInput, "The window did not hear of the choice.")
            }
        },
        Case("FilePanelsModelTests.stepsTakeWhatThePanelTakes") {
            try withPick(filters: ".csv") { host, _, panels in
                guard case .failed(let reason, _) = host.perform(.init(k: 1, verb: "files", fields: ["a.csv", "b.txt"])) else {
                    throw CheckFailure(message: "The panel took a file that its filter dims.", file: #filePath, line: #line)
                }
                try check(reason == "the files panel takes only .csv files, and b.txt is not one" && panels.opens.count == 1, reason)
            }
        },
    ]
}
