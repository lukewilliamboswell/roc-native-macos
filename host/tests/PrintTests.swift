import AppKit
import CoreText
import PDFKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost
import Synchronization

/// Documents on paper: what their pages say, and a print from the engine's request to a PDF.
@MainActor
enum PrintTests {
    private nonisolated static let letterSheet = NSSize(width: 612, height: 792)
    private nonisolated static let letter = PrintLayout.Paper(width: 504, height: 648, scale: 1)

    private nonisolated static func heading(_ text: String) -> [UInt8] { block(1, text) }
    private nonisolated static func text(_ text: String) -> [UInt8] { block(2, text) }

    private nonisolated static func block(_ kind: UInt8, _ text: String) -> [UInt8] {
        var bytes = [kind]
        Wire.putStr(&bytes, text)
        return bytes
    }

    private nonisolated static func table(_ titles: [String], align: UInt8 = 0, _ rows: [[String]]) -> [UInt8] {
        var bytes: [UInt8] = [3]
        Wire.putU32(&bytes, UInt32(titles.count))
        for title in titles {
            Wire.putU32(&bytes, 1)
            bytes.append(align)
            Wire.putStr(&bytes, title)
        }
        Wire.putU32(&bytes, UInt32(rows.count))
        for cell in rows.joined() { Wire.putStr(&bytes, cell) }
        return bytes
    }

    private nonisolated static func people(_ range: Range<Int>) -> [UInt8] {
        table(["Name", "City"], range.map { ["Person \($0)", "City \($0 % 7)"] })
    }

    /// The texts of each page, from the top.
    private nonisolated static func pages(_ bytes: [UInt8], _ paper: PrintLayout.Paper = letter) -> [[String]] {
        let layout = PrintLayout(PrintDocument(bytes), on: paper)
        return (0..<layout.pages).map { page in layout.lines(ofPage: page).lines.map { layout.document.string($0.bytes) } }
    }

    private nonisolated static func count(_ text: String, _ pages: [[String]]) -> Int { pages.joined().count { $0 == text } }

    /// Whether every line stands on the paper.
    private nonisolated static func fits(_ bytes: [UInt8], _ paper: PrintLayout.Paper = letter) -> Bool {
        let layout = PrintLayout(PrintDocument(bytes), on: paper)
        return (0..<layout.pages).allSatisfy { page in
            layout.lines(ofPage: page).lines.allSatisfy { $0.x >= -0.1 && $0.baseline * paper.scale <= paper.height }
        }
    }

    private static func request(_ id: UInt64, _ title: String, _ document: [UInt8], landscape: Bool = false, progressMS: UInt32 = 0) -> [UInt8] {
        var body: [UInt8] = [landscape ? 1 : 0]
        Wire.putStr(&body, title)
        return ServiceTableTests.effect(id, kind: 216, progressMS: progressMS, body: body + document)
    }

    private static func answered(_ id: UInt64, _ bytes: [UInt8]) -> Bool {
        ServiceTableTests.received.contains { $0.id == id && $0.bytes == Wire.serviceAnswer(tag: UInt16(bytes[0]), Array(bytes.dropFirst()), handleCount: 0, last: true) }
    }

    /// Window 1 declares a command with the key Command-J.
    private static func twoWindowsWithACommand(_ host: Host) throws -> (WindowHost, WindowHost) {
        var batch: [UInt8] = FilePanelsModelTests.twoWindows()
        batch += AlertTests.elem("ui-menu-bar", 500, in: FilePanelsModelTests.window(1))
        batch += AlertTests.elem("ui-menu", 501, in: 500)
        batch += AlertTests.attr("title", "Front Tests", at: 501)
        batch += AlertTests.elem("ui-menu-item", 502, in: 501)
        batch += AlertTests.attr("title", "Print", at: 502)
        batch += AlertTests.attr("keymap-down", "pa----P1:j", at: 502)
        batch += WindowOwnershipModelTests.listener(502, handler: 91, type: "select")
        host.apply(batch)
        let owners = try [1, 2].map { try require(host.window(of: host.node(FilePanelsModelTests.window($0))), "Missing window \($0).") }
        return (owners[0], owners[1])
    }

    /// A sheet on window 2, with a shortcut that has the key of the command.
    private static func openSheet(on host: Host) {
        var batch: [UInt8] = [0] + AlertTests.elem("ui-sheet", 510, in: FilePanelsModelTests.window(2))
        batch += AlertTests.elem("ui-vstack", 511, in: 510)
        batch += AlertTests.elem("ui-shortcut", 512, in: 511)
        batch += AlertTests.attr("keymap-down", "pa----P1:j", at: 512)
        batch += InputOrderTests.listen("keydown", at: 512, kind: 4, policies: 16)
        host.apply(batch)
    }

    private static func commandJ(in window: NSWindow) throws -> NSEvent {
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38), "No key event.")
        try check(event.window === window, "The key is not for its window.")
        return event
    }

    /// How far the page was told that this print of four pages is.
    private static func reports(_ id: UInt64) -> [ProgressReport] {
        let known = [ProgressReport(done: 0, total: nil)] + (1...4).map { ProgressReport(done: UInt64($0), total: 4) }
        return ServiceTableTests.received.filter { $0.id == id }.compactMap { frame in
            known.first { frame.bytes == Wire.serviceAnswer(tag: ProgressReport.tag, $0.body, handleCount: 0, last: false) }
        }
    }

    private struct Desk {
        let host: Host, panels: ScriptedPrintPanels, service: PrintService, inFlight: InFlight

        @MainActor func waitForPanel(_ count: Int = 1) throws { try MainLoop.wait { panels.open.count == count } }
    }

    private static func withDesk(_ body: (Desk) throws -> Void) throws {
        try ServiceTableTests.recording { host in
            let service = try require(host.printService, "No print service."), inFlight = InFlight()
            let panels = try require(service.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
            service.inFlight = inFlight
            try body(Desk(host: host, panels: panels, service: service, inFlight: inFlight))
        }
    }

    /// Whether the print system answers. When it doesn't, a list without printers says nothing.
    private static func printSystemAnswers() throws -> Bool {
        let ask = Process(), pipe = Pipe()
        ask.executableURL = URL(fileURLWithPath: "/usr/bin/lpstat")
        ask.arguments = ["-r"]
        ask.environment = ["LC_ALL": "C"]
        ask.standardOutput = pipe
        ask.standardError = FileHandle.nullDevice
        try ask.run()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ask.waitUntilExit()
        return ask.terminationStatus == 0 && said.contains("scheduler is running")
    }

    /// Draws only while the operation still saves into the file that the test made.
    private final class SavingView: PrintView {
        nonisolated(unsafe) var file = ""
        nonisolated let refused = Atomic(false)

        nonisolated func saves(_ info: NSPrintInfo?) -> Bool {
            info?.jobDisposition == .save && (info?.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] as? NSURL)?.path == file
        }

        nonisolated override func knowsPageRange(_ range: NSRangePointer) -> Bool {
            let info = operation?.value(forKey: "printInfo") as? NSPrintInfo
            if saves(info) { return super.knowsPageRange(range) }
            refused.store(true, ordering: .relaxed)
            info?.jobDisposition = .cancel
            range.pointee = NSRange(location: 1, length: 0)
            return true
        }

        nonisolated override func draw(_ rect: NSRect) {
            if !refused.load(ordering: .relaxed) { super.draw(rect) }
        }
    }

    private static func aKeyOfTheAppAsksInItsWindow() throws {
        _ = KeyWindowApplication.shared
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        for (waits, sheet) in [(true, false), (true, true), (false, false), (false, true)] {
            try ServiceTableTests.recording(firstEventBatch: [0] + request(902, "Front", text("a"))) { host in
                let panels = try require(host.printService?.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
                let (first, second) = try twoWindowsWithACommand(host)
                let key = try commandJ(in: first.window)
                host.ownership.activate(first)
                var gesture: InputStep?
                if waits {
                    host.requests.begin(901, kind: 0, handler: nil, allowsUpdates: false)
                    host.loads[11] = Set(host.requests.open(since: 0))
                    gesture = try require(host.keepPlace(of: try require(host.node(11).view, "Missing view.")) {}, "The gesture has no place.")
                    try check(host.keepKey(key, in: first), "The key did not wait.")
                }
                host.ownership.activate(second)
                if sheet {
                    openSheet(on: host)
                    try check(second.attachedSheet != nil || second.drivenSheet != nil, "Window 2 has no sheet.")
                }
                if let gesture {
                    host.release(gesture)
                } else {
                    // Quick Look's panel gives its keys to the window that asked for it.
                    try check(host.takeKey(key, forWindow: first), "Window 1 took no key.")
                }
                try MainLoop.wait { panels.open.count == 1 }
                try check(panels.open[0].window === first.window, "The panel is not on the window of the key (waits: \(waits), sheet: \(sheet)).")
                try check(panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { answered(902, [248, 2]) }
            }
        }
    }

    private static func aSheetInFrontDimsTheCommands() throws {
        _ = KeyWindowApplication.shared
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        ServiceTableTests.answersOnly = false
        try ServiceTableTests.recording { host in
            let (_, second) = try twoWindowsWithACommand(host)
            let item = try require(host.menuMirror.item(host.node(502)), "Missing native menu item.")
            host.ownership.activate(second)
            try check(host.menuMirror.validateMenuItem(item), "The command is dimmed without a sheet.")
            openSheet(on: host)
            try check(!host.menuMirror.validateMenuItem(item), "The command isn't dimmed under a sheet of the window in front.")
            let sheet = try require(host.window(of: host.node(511)), "Missing sheet.")
            let before = ServiceTableTests.received.count
            try check(host.key(try commandJ(in: sheet.window)) == nil, "The sheet didn't hear its shortcut.")
            let heard = ServiceTableTests.received.dropFirst(before).map(\.id)
            try check(heard == [512], "The app heard \(heard).")
        }
    }

    static let cases: [Case] = [
        Case("PrintTests.noPrinterIsInReach") {
            let server = ProcessInfo.processInfo.environment["CUPS_SERVER"] ?? "not set", printers = NSPrinter.printerNames.count
            print("PRINTERS \(printers), CUPS_SERVER \(server)")
            try check(server == "/nonexistent/no-printers" && printers == 0, "A host test can reach \(printers) printers.")
        },
        // The only print operation in any test, because AppKit can turn one that
        // saves into one that prints (docs/architecture-services.adoc, "Printing").
        Case("PrintTests.anOperationSavesEveryPage", process: OwnProcess(without: "CUPS_SERVER", directory: "PRINT_TEST_DIR")) {
            let environment = ProcessInfo.processInfo.environment
            try check(environment["CUPS_SERVER"] == nil, "The list of printers says nothing when their server is hidden.")
            guard NSPrinter.printerNames.isEmpty else { throw NotOnThisMac(why: "it has a printer.") }
            guard try printSystemAnswers() else { throw NotOnThisMac(why: "its print system does not answer.") }
            let file = try require(environment["PRINT_TEST_DIR"], "No folder.") + "/a.pdf"
            try Data().write(to: URL(fileURLWithPath: file))
            try check(FileManager.default.isWritableFile(atPath: file), "The file can't be written.")

            let view = SavingView(PrintDocument(heading("People") + people(0..<300)))
            view.file = file
            let info = NSPrintInfo(dictionary: [:])
            info.paperSize = letterSheet
            let margins = PrintRun.margins
            (info.leftMargin, info.rightMargin, info.topMargin, info.bottomMargin) = (margins.left, margins.right, margins.top, margins.bottom)
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = URL(fileURLWithPath: file)
            let operation = NSPrintOperation(view: view, printInfo: info)
            view.operation = operation
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            try check(view.saves(operation.printInfo), "The operation would not save into the file.")
            let succeeded = operation.run()
            try check(succeeded && !view.refused.load(ordering: .relaxed), "The operation did not save.")
            let pdf = try require(PDFDocument(url: URL(fileURLWithPath: file)), "There is no PDF."), layout = view.laidOut()
            try check(layout.pages > 3 && pdf.pageCount == layout.pages, "The PDF has \(pdf.pageCount) pages and the layout \(layout.pages).")
            for page in 0..<pdf.pageCount {
                let said = pdf.page(at: page)?.string ?? ""
                for line in layout.lines(ofPage: page).lines {
                    let text = layout.document.string(line.bytes)
                    try check(said.contains(text), "Page \(page + 1) of the PDF lacks \(text).")
                }
            }
        },
        Case("PrintTests.eachRowOnceUnderItsHeadings") {
            let pages = Self.pages(heading("People") + people(0..<200) + people(200..<300))
            try check(pages.count > 3 && pages[0].prefix(5) == ["People", "Name", "City", "Person 0", "City 0"], "The first page begins with \(pages[0].prefix(5)).")
            try check(pages.dropFirst().allSatisfy { $0.prefix(2) == ["Name", "City"] }, "A page lacks the headings.")
            try check(count("Name", pages) == pages.count, "The rows appended later began another table.")
            let names = pages.joined().filter { $0.hasPrefix("Person ") }
            try check(names == (0..<300).map { "Person \($0)" }, "A row is missing, repeated or out of order.")
            try check(fits(people(0..<300)), "A row stands below the paper.")
        },
        Case("PrintTests.emptyDocumentsAndTables") {
            try check(pages([]) == [[]], "An empty document has no page.")
            try check(pages(people(0..<0)) == [["Name", "City"]], "A table without rows lost its headings.")
            try check(pages(text("") + text("a\n\nb")) == [["", "a", "", "b"]], "An empty line was lost.")
            try check(pages(text("a") + [4] + text("b") + [4]) == [["a"], ["b"]], "A page break at the end made a page.")
        },
        Case("PrintTests.aRowTallerThanAPage") {
            // One line more than a page of 648 points holds under the headings.
            let tall = (0..<49).map { "line \($0)" }
            let pages = Self.pages(text("before") + table(["Note", "Other"], [[tall.joined(separator: "\n"), "short"], ["next", "last"]]))
            try check(pages.count == 2 && pages[0].first == "before", "The row takes \(pages.count) pages.")
            try check(pages.joined().filter { $0.hasPrefix("line ") } == tall, "A line of the row was lost.")
            try check(count("short", pages) == 1 && pages[1].suffix(2) == ["next", "last"], "What stands beside or after the row is wrong.")
            // A row that fits one page is never cut.
            let whole = Self.pages(people(0..<40) + table(["Note"], [[tall.prefix(20).joined(separator: "\n")]]))
            try check(whole.contains { page in tall.prefix(20).allSatisfy(page.contains) }, "A row that fits was cut.")
        },
        Case("PrintTests.longTextsAndWords") {
            let words = (0..<4000).map { "word\($0)" }, long = pages(text(words.joined(separator: " ")))
            try check(long.count > 1 && long.joined().joined(separator: " ").split(separator: " ").map(String.init) == words, "A long text lost a word.")
            // Nothing in it can break a line, and it is longer than one look at it.
            let word = String((0..<9000).map { Character(UnicodeScalar(UInt8(97 + $0 % 26))) })
            let cut = pages(table(["A", "B"], [[word, "b"]]))
            try check(cut.joined().filter { !["A", "B", "b"].contains($0) }.joined() == word, "A long word lost a letter.")
            try check(fits(table(["A", "B"], align: 1, [[word, "b"]])), "A long word stands outside its column.")
            // It is shaped once, and no paper and no page shapes it again.
            let before = PrintDocument.shapings.load(ordering: .relaxed), document = PrintDocument(text(word))
            for width in [504.0, 40, 5] {
                let layout = PrintLayout(document, on: .init(width: width, height: 648, scale: 1))
                let lines = (0..<layout.pages).flatMap { layout.lines(ofPage: $0).lines.map { layout.document.string($0.bytes) } }
                try check(lines.joined() == word, "A letter was lost at a width of \(width).")
            }
            let shapings = PrintDocument.shapings.load(ordering: .relaxed) - before
            try check(shapings == 1, "A long word was shaped \(shapings) times.")
            // A line can break in a word that is too short to keep its letters.
            let narrow = PrintLayout(PrintDocument(text("word and")), on: .init(width: 12, height: 648, scale: 1))
            let parts = narrow.lines(ofPage: 0).lines.map { narrow.document.string($0.bytes) }
            try check(parts.count > 2 && parts.joined() == "wordand", "A short word in a narrow column is \(parts).")
        },
        Case("PrintTests.aTrailingTextEndsWhereItsColumnDoes") {
            let rows = [["1", "22"], ["333", "4"]]
            func ends(_ align: UInt8) -> [Double] {
                let layout = PrintLayout(PrintDocument(table(["A", "B"], align: align, rows)), on: letter)
                return layout.lines(ofPage: 0).lines.map { line in
                    let text = NSAttributedString(string: layout.document.string(line.bytes), attributes: line.style.attributes())
                    return line.x + CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
                }
            }
            // Two columns of 246 points with 12 between them.
            try check(ends(1).enumerated().allSatisfy { abs($1 - ($0 % 2 == 0 ? 246 : 504)) < 0.1 }, "A text does not end with its column: \(ends(1)).")
            try check(ends(0).allSatisfy { $0 < 300 }, "A text at the start of its column stands at its end: \(ends(0)).")
        },
        Case("PrintTests.scriptsAndEmoji") {
            let family = "👩‍👩‍👧", hebrew = "שלום עולם"
            let shown = pages(text(hebrew) + table(["A"], [[String(repeating: family, count: 60)], ["日本語のとても長い文章です。" ]]))
            try check(shown.joined().contains(hebrew), "Hebrew was cut.")
            let families = shown.joined().filter { $0.contains(family) }
            try check(families.count > 1 && families.allSatisfy { $0.replacingOccurrences(of: family, with: "").isEmpty }, "A line broke inside an emoji.")
            let layout = PrintLayout(PrintDocument(text(hebrew) + text("12 " + hebrew) + text("hello")), on: letter), lines = layout.lines(ofPage: 0).lines
            try check(lines[0].x > 300 && lines[1].x > 300 && lines[2].x == 0, "Hebrew does not begin at the right.")
        },
        Case("PrintTests.paperAndScale") {
            let bytes = people(0..<300), usual = pages(bytes).count
            try check(pages(bytes, .init(width: 504, height: 648, scale: 0.5)).count <= usual / 2 + 1, "Half the size does not take half the pages.")
            try check(pages(bytes, .init(width: 648, height: 504, scale: 1)).count > usual, "Landscape has the pages of portrait.")
            try check(fits(bytes, .init(width: 504, height: 648, scale: 0.5)), "A small row stands below the paper.")
            // Even on paper that holds no line, the pages end.
            try check(pages(people(0..<5), .init(width: 5, height: 5, scale: 4)).count < 100, "Tiny paper has too many pages.")
        },
        Case("PrintTests.threadsLayOutTheSame") {
            let document = PrintDocument(people(0..<300)), found = Mutex<[Int]>([])
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                let layout = PrintLayout(document, on: letter)
                found.withLock { $0.append(layout.pages) }
            }
            try check(found.withLock { Set($0) } == [PrintLayout(document, on: letter).pages], "Two threads found other pages.")
        },
        Case("PrintTests.aPDFSaysWhatWasDescribed") {
            try withDesk { desk in
                desk.host.apply([0] + request(7, "My\npeople", heading("People") + people(0..<300)))
                try desk.waitForPanel()
                try check(desk.panels.print(on: letterSheet), "No panel was open.")
                try MainLoop.wait { answered(7, [248, 1]) }
                let printed = try require(desk.panels.printed, "Nothing was printed.")
                let pdf = try require(PDFDocument(data: printed.pdf), "There is no PDF.")
                try check(printed.title == "My people" && pdf.pageCount == printed.layout.pages, "The PDF has \(pdf.pageCount) pages and the layout \(printed.layout.pages).")
                for page in 0..<pdf.pageCount {
                    let said = pdf.page(at: page)?.string ?? ""
                    for line in printed.layout.lines(ofPage: page).lines {
                        let text = printed.layout.document.string(line.bytes)
                        try check(said.contains(text), "Page \(page + 1) of the PDF lacks \(text).")
                    }
                }
            }
        },
        Case("PrintTests.landscapeTurnsThePaper") {
            try withDesk { desk in
                for (id, landscape, size) in [(UInt64(1), true, NSSize(width: 792, height: 612)), (2, false, letterSheet)] {
                    desk.host.apply([0] + request(id, "Card", text("a"), landscape: landscape))
                    try desk.waitForPanel()
                    try check(desk.panels.print(on: letterSheet), "No panel was open.")
                    try MainLoop.wait { answered(id, [248, 1]) }
                    let page = desk.panels.printed.flatMap { PDFDocument(data: $0.pdf)?.page(at: 0)?.bounds(for: .mediaBox).size }
                    try check(page == size, "The page is \(String(describing: page)).")
                }
            }
        },
        Case("PrintTests.panelsWaitForEachOther") {
            try withDesk { desk in
                let files = try require(desk.host.fileService, "No file service."), filePanels = ScriptedFilePanels()
                files.filePanels = filePanels
                desk.host.apply([0] + request(1, "First", people(0..<2000)) + FilePanelsModelTests.pick(2) + request(3, "Third", text("c")))
                try desk.waitForPanel()
                try check(filePanels.opens.isEmpty && desk.panels.open[0].job.title == "First", "A panel came before one that was asked for earlier.")
                try check(desk.panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { answered(1, [248, 2]) && filePanels.opens.count == 1 }
                try check(desk.panels.open.isEmpty, "Two panels are over one window.")
                filePanels.opens[0].cancel(nil)
                try desk.waitForPanel()
                try check(desk.panels.end(.failed), "The third panel did not open.")
                try MainLoop.wait { answered(3, [249, 2]) }
            }
        },
        Case("PrintTests.aCancelledAskLeavesAnOpenPanel") {
            try withDesk { desk in
                desk.host.apply([0] + request(1, "First", text("a")) + request(2, "Second", text("b")))
                try desk.waitForPanel()
                desk.host.apply([0] + ServiceTableTests.cancel(1) + ServiceTableTests.cancel(2))
                try check(desk.panels.open.count == 1 && desk.host.fileService?.hasPanel(desk.host.primaryWindow) == true, "The app closed a panel that only the person can close.")
                try check(desk.panels.print(on: letterSheet), "No panel was open.")
                try MainLoop.wait { desk.panels.printed != nil && desk.inFlight.active(in: 0..<desk.inFlight.next).isEmpty }
                try check(desk.panels.printed?.title == "First" && desk.panels.open.isEmpty && ServiceTableTests.received.isEmpty,
                          "A print that nobody waits for was lost or answered, or a cancelled one opened its panel.")
            }
        },
        Case("PrintTests.aQuitWaitsForThePages") {
            try withDesk { desk in
                func items() -> [String] { desk.inFlight.active(in: 0..<desk.inFlight.next).map { "\($0.item)" } }
                desk.host.apply([0] + request(1, "First", people(0..<300)))
                try check(items() == ["printing(Optional(\"First\"))"], "A quit takes the measuring for an open panel: \(items()).")
                try desk.waitForPanel()
                try check(items() == ["asked(\"First\")"], "A quit would not wait for the person: \(items()).")
                try check(desk.panels.print(on: letterSheet), "No panel was open.")
                try check(items() == ["printing(Optional(\"First\"))"] && desk.host.fileService?.hasPanel(desk.host.primaryWindow) == false, "The window or the quit still waits for the panel: \(items()).")
                try MainLoop.wait { answered(1, [248, 1]) && items().isEmpty }
                // The person hears of a print that failed.
                var failed: [String] = []
                desk.inFlight.watch { _, item, end in if case .failed = end { failed.append("\(item)") } }
                desk.host.apply([0] + request(2, "Second", text("a")))
                try desk.waitForPanel()
                try check(desk.panels.end(.failed), "No panel was open.")
                try MainLoop.wait { items().isEmpty }
                try check(failed == ["printing(Optional(\"Second\"))"], "A quit does not hear of a print that failed: \(failed).")
                desk.host.apply([0] + request(3, "Third", people(0..<300)))
                desk.service.teardown()
                try MainLoop.wait { items().isEmpty }
            }
        },
        Case("PrintTests.aMenuCommandAsksInTheWindowInFront") {
            // Window 1 declares the bar, or the app does.
            for (parent, front) in [(1, 1), (1, 2), (0, 2)] {
                try ServiceTableTests.recording(firstEventBatch: [0] + request(1, "Front", text("a"))) { host in
                    let panels = try require(host.printService?.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
                    let bar = AlertTests.elem("ui-menu-bar", 500, in: parent == 0 ? 1 : FilePanelsModelTests.window(parent)) + AlertTests.elem("ui-menu", 501, in: 500)
                    let item = AlertTests.attr("title", "Front Tests", at: 501) + AlertTests.elem("ui-menu-item", 502, in: 501) + AlertTests.attr("title", "Print", at: 502)
                    host.apply(FilePanelsModelTests.twoWindows() + bar + item + WindowOwnershipModelTests.listener(502, handler: 91, type: "select"))
                    let owner = try require(host.window(of: host.node(FilePanelsModelTests.window(front))), "Missing window.")
                    host.ownership.activate(owner)
                    let command = try require(host.menuMirror.item(host.node(502)), "Missing native menu item."), menu = try require(command.menu, "The item has no menu.")
                    menu.performActionForItem(at: menu.index(of: command))
                    try MainLoop.wait { panels.open.count == 1 }
                    try check(panels.open[0].window === owner.window, "The panel is not on window \(front), which is in front.")
                    try check(panels.end(.canceled), "No panel was open.")
                    try MainLoop.wait { answered(1, [248, 2]) }
                }
            }
        },
        // The person pressed the key in window 1 and has gone to window 2 since.
        Case("PrintTests.aKeyOfTheAppAsksInItsWindow", process: .own) { try aKeyOfTheAppAsksInItsWindow() },
        Case("PrintTests.aSheetInFrontDimsTheCommands", process: .own) { try aSheetInFrontDimsTheCommands() },
        Case("PrintTests.aRemovedWindowWaitsForItsPanel") {
            try ServiceTableTests.recording { host in
                let panels = try require(host.printService?.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
                host.apply(FilePanelsModelTests.twoWindows())
                let owner = try require(host.window(of: host.node(FilePanelsModelTests.window(2))), "Missing window.")
                try FilePanelsModelTests.ask(request(1, "First", text("a")), in: 2, of: host)
                try MainLoop.wait { panels.open.count == 1 }
                host.apply([0] + AlertTests.remove(FilePanelsModelTests.window(2)))
                try check(owner.work.windowClose == 0, "The window closed under its print panel.")
                try check(panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { owner.work.windowClose == 1 }
            }
        },
        Case("PrintTests.aPanelOverASheetHoldsItsWindow") {
            try ServiceTableTests.recording { host in
                let panels = try require(host.printService?.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
                let window = FilePanelsModelTests.window(2)
                host.apply(FilePanelsModelTests.twoWindows() + AlertTests.elem("ui-sheet", 500, in: window) + AlertTests.elem("ui-vstack", 501, in: 500))
                let owner = try require(host.window(of: host.node(window)), "Missing window.")
                let sheet = try require(host.window(of: host.node(501)), "Missing sheet.")
                try check(sheet.sheetOwner === owner, "The sheet is not on the window.")
                host.eventWindow = sheet
                host.apply([0] + request(1, "First", text("a")))
                host.eventWindow = nil
                try MainLoop.wait { panels.open.count == 1 }
                try check(panels.open[0].window === sheet.window, "The panel is not on the sheet.")
                host.apply([0] + AlertTests.remove(window))
                try check(owner.work.windowClose == 0 && sheet.work.windowClose == 0, "A window closed under the print panel of its sheet.")
                try check(panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { owner.work.windowClose == 1 }
            }
        },
        Case("PrintTests.aReloadWaitsForThePanel") {
            try withDesk { desk in
                let app = AppDelegate(spec: nil)
                app.grants.seal([0, 0, 0, 0, 0], register: {})
                app.host = desk.host
                desk.host.apply([0] + request(1, "First", text("a")))
                try desk.waitForPanel()
                try check(app.reload() == nil && app.host === desk.host && desk.host.canTurn(), "A reload replaced the page under its print panel.")
                try check(desk.panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { app.host !== desk.host }
                app.host?.stop()
            }
        },
        Case("PrintTests.onlyTheEndOfItsOwnSheetCounts") {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            @MainActor func sheet() -> NSWindow {
                let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
                sheet.animationBehavior = .none
                return sheet
            }
            let before = sheet(), queued = sheet(), own = sheet(), after = sheet(), alert = NSAlert()
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            window.beginSheet(before, completionHandler: nil)
            window.beginSheet(queued, completionHandler: nil)
            var ended = 0
            let watch = OwnSheet(on: window, begin: { window.beginSheet(own, completionHandler: nil) }, ended: { ended += 1 })
            try check(!watch.hasBegun, "A panel was asked for under another sheet.")
            window.endSheet(before)
            try MainLoop.wait { window.attachedSheet === queued }
            window.endSheet(queued)
            try MainLoop.wait { watch.hasBegun && window.attachedSheet === own }
            // A sheet of the app waits behind it, and a critical alert goes on top.
            window.beginSheet(after, completionHandler: nil)
            alert.alertStyle = .critical
            alert.window.animationBehavior = .none
            alert.beginSheetModal(for: window, completionHandler: nil)
            window.endSheet(alert.window)
            window.endSheet(after)
            try MainLoop.wait { window.sheets == [own] }
            try check(ended == 0, "The end of another sheet counted as the end of the panel.")
            window.endSheet(own)
            try MainLoop.wait { ended == 1 }
            // A window that goes takes its sheet along, and nothing waits for ever.
            let last = OwnSheet(on: window, begin: {}, ended: { ended += 1 })
            try check(last.hasBegun && ended == 1, "It ended before its window did.")
            window.close()
            try check(ended == 2, "The panel outlived its window.")
        },
        Case("PrintTests.aTableWithoutHeadingsHasNoLineForThem") {
            let rows = [["Phone", "555"], ["City", "London"]]
            let layout = PrintLayout(PrintDocument(table(["", ""], rows)), on: letter), page = layout.lines(ofPage: 0)
            try check(page.lines.map { layout.document.string($0.bytes) } == rows.flatMap { $0 } && page.rules.isEmpty, "A table without headings has a line for them.")
            try check(page.lines[0].baseline == PrintStyle.body.ascent, "The first row leaves room for headings.")
            try check(PrintLayout(PrintDocument(table(["", "B"], rows)), on: letter).lines(ofPage: 0).rules.count == 1, "One heading is not enough for a line.")
        },
        Case("PrintTests.aJobsDocumentIsReadFromItsFile") {
            try withDesk { desk in
                @MainActor func built(_ bytes: [UInt8]) throws -> (token: UInt64, box: UnsafeMutableRawPointer, path: String) {
                    let (temp, stream) = try TempFile.create()
                    fclose(OpaquePointer(stream).map { UnsafeMutablePointer<FILE>($0) })
                    try Data(bytes).write(to: URL(fileURLWithPath: temp.path))
                    let entry = try require(FileEntry.open(temp, name: "document", mime: ""), "The document did not open.")
                    let box = try require(desk.host.pageHandles.mint(entry, as: .file), "The table is full.")
                    return (RocBoxU64.value(of: box), box, temp.path)
                }
                @MainActor func ask(_ id: UInt64, _ token: UInt64) {
                    var body: [UInt8] = [0]
                    Wire.putStr(&body, "Built")
                    desk.host.apply([0] + ServiceTableTests.effect(id, kind: 216, handles: [token], body: body))
                }
                @MainActor func drop(_ box: UnsafeMutableRawPointer) {
                    rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                    desk.host.apply([0])
                }
                // More than `Print.of` takes.
                let document = (0..<270).flatMap { text("\($0) " + String(repeating: "x", count: 1000)) }, whole = try built(document)
                try check(document.count > PrintService.maxDocument, "The document is short.")
                ask(1, whole.token)
                try desk.waitForPanel()
                try check(desk.panels.open[0].job.document.bytes == document, "The document is not what the job wrote.")
                try check(desk.panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { answered(1, [248, 2]) }
                drop(whole.box)
                try MainLoop.wait { !FileManager.default.fileExists(atPath: whole.path) }

                let changed = try built(text("a"))
                try Data(text("bcd")).write(to: URL(fileURLWithPath: changed.path))
                var failed: [String] = []
                desk.inFlight.watch { _, item, end in if case .failed = end { failed.append("\(item)") } }
                ask(2, changed.token)
                try MainLoop.wait { answered(2, [249, 2]) && !failed.isEmpty }
                try check(failed == ["printing(Optional(\"Built\"))"], "A quit hears of a document that can't be read as \(failed).")
                try check(desk.panels.open.isEmpty, "A document that can't be read opened a panel.")
                drop(changed.box)
            }
        },
        Case("PrintTests.aPrintIsCancelledWhileItIsMeasured") {
            try withDesk { desk in
                // The answer of the measuring comes with a turn of the run loop.
                desk.host.apply([0] + request(1, "First", people(0..<300)))
                desk.host.apply([0] + ServiceTableTests.cancel(1))
                try MainLoop.wait { desk.inFlight.active(in: 0..<desk.inFlight.next).isEmpty }
                desk.host.apply([0] + request(2, "Second", text("a")))
                try desk.waitForPanel()
                try check(desk.panels.open[0].job.title == "Second" && ServiceTableTests.received.isEmpty, "A print that was cancelled while it was measured opened its panel.")
            }
        },
        Case("PrintTests.aPrintSaysHowFarItIsFromThePressOn") {
            try withDesk { desk in
                let four: [UInt8] = ["a", "b", "c", "d"].flatMap { text($0) + [4] }
                desk.host.apply([0] + request(1, "Pages", four, progressMS: 16))
                try desk.waitForPanel()
                // The panel's preview draws them too.
                let preview = desk.panels.open[0].job
                try check(preview.progress != nil, "The pages can't say how far they are.")
                try check(preview.progress?.begun == nil && ServiceTableTests.received.isEmpty, "The preview counted as a print.")
                let draw = try require(desk.panels.press(on: letterSheet), "No panel was open.")
                try MainLoop.wait { reports(1) == [ProgressReport(done: 0, total: nil)] }
                draw()
                try MainLoop.wait { answered(1, [248, 1]) }
                let all = reports(1)
                try check(all.last == ProgressReport(done: 4, total: 4) && ServiceTableTests.received.count == all.count + 1, "The last page came after the answer, or not at all: \(all).")
                try check(ServiceTableTests.received.last?.bytes == Wire.serviceAnswer(tag: 248, [1], handleCount: 0, last: true), "A report came after the answer.")

                // Nobody pressed Print here, and nobody waits there.
                desk.host.apply([0] + request(2, "Canceled", four, progressMS: 16))
                try desk.waitForPanel()
                try check(desk.panels.end(.canceled), "No panel was open.")
                try MainLoop.wait { answered(2, [248, 2]) }
                desk.host.apply([0] + request(3, "Dropped", four, progressMS: 16))
                try desk.waitForPanel()
                desk.host.apply([0] + ServiceTableTests.cancel(3))
                try check(desk.panels.print(on: letterSheet), "No panel was open.")
                try MainLoop.wait { desk.inFlight.active(in: 0..<desk.inFlight.next).isEmpty }
                try check(reports(2).isEmpty && !ServiceTableTests.received.contains { $0.id == 3 }, "A print that was cancelled says how far it is.")
            }
            // A window that goes ends a print whose panel has yet to open.
            try ServiceTableTests.recording { host in
                let panels = try require(host.printService?.printPanels as? ScriptedPrintPanels, "A host test could open a print panel.")
                host.apply(FilePanelsModelTests.twoWindows())
                try FilePanelsModelTests.ask(request(1, "Waits", text("a"), progressMS: 16), in: 2, of: host)
                try MainLoop.wait { panels.open.count == 1 }
                panels.open[0].closes = true
                host.apply([0] + AlertTests.remove(FilePanelsModelTests.window(2)))
                try MainLoop.wait { answered(1, [248, 2]) }
                try check(reports(1).isEmpty, "A print whose panel never opened says that Print was pressed.")
            }
        },
        Case("PrintTests.theAppTakesBackAPrintAndNotTheQuit") {
            try withDesk { desk in
                // As while another sheet is on the window.
                for (id, byPage) in [(UInt64(1), true), (2, false)] {
                    var ends: [String] = []
                    desk.inFlight.watch { _, _, end in ends.append("\(end)") }
                    desk.host.apply([0] + request(id, "First", text("a")))
                    try desk.waitForPanel()
                    desk.panels.open[0].closes = true
                    if byPage { desk.host.apply([0] + ServiceTableTests.cancel(id)) } else { desk.panels.open[0].cancel(nil) }
                    try MainLoop.wait { !ends.isEmpty }
                    try check(desk.panels.open.isEmpty && ends == [byPage ? "done" : "cancelled"], "A print that ended by itself is \(ends) for a quit.")
                }
            }
        },
    ]
}
