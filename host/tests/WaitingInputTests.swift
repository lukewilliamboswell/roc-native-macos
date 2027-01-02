import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// Input that waits for a row reaches the same view, in the same order and with
/// the same text as if every row had been there and nothing had waited. Each
/// sequence runs twice in a real host, once with rows that load late and once
/// with all of them, and the app must hear the same in each window.
@MainActor
enum WaitingInputTests {
    static let cases: [Case] = parts + sequences + searches

    private static let parts: [Case] = [
        Case("WaitingInputTests.keyOfAWindowThatClosed") { try keyOfAWindowThatClosed() },
        Case("WaitingInputTests.keyBeforeAnAlertThatThePersonUses") { try withWorld { try $0.useAnAlert() } },
        Case("WaitingInputTests.keyThatRemovesAnOpenLabel") { try withWorld { try $0.removeAnOpenLabel() } },
        Case("WaitingInputTests.keysAfterInlineValidation") { try withWorld { try $0.validateAnOpenLabel() } },
        Case("WaitingInputTests.partsThatTakeTheFocusInAList") { try compareFocus(in: .list) },
        Case("WaitingInputTests.partsThatTakeTheFocusInAnOutline") { try compareFocus(in: .outline) },
        Case("WaitingInputTests.partsThatTakeTheFocusInTiles") { try compareFocus(in: .tiles) },
        Case("WaitingInputTests.partsThatTakeTheFocusInAText") { try compareFocus(in: .text) },
    ]

    /// Each sequence has windows, and so its limits, of its own.
    private static let groups: [(name: String, sequences: [[Step]])] = [
        ("focusMovesBetweenLists", lists),
        ("focusIsThereAlready", places),
        ("menusOfTexts", menus),
        ("answersThatAreReady", answers),
        ("pressesWithoutFocus", presses),
        ("editsAroundThePlace", edits),
        ("keysForTheWindowInFront", front),
        ("keysBeforeInputInTheOtherWindow", crossing),
        ("keysBeforeALabelOpens", labels),
        ("rowsThatComeDuringADrag", drags),
        ("textThatTheAppWrites", writes),
        ("otherWindowsHaveTheKeyboard", windows),
        ("anotherWindowWaitsForNothing", others),
        // These open a sheet or an alert. AppKit takes a quarter of a second to
        // move one, whatever a test asks for.
        ("sheets", sheets),
        ("alerts", alerts),
        ("keysRightAfterAClick", quick),
        ("keysForThePanelInFront", panelsInFront),
        ("keysBeforeALabelAndASheet", labelsAndSheets),
    ]
    private static var sequences: [Case] {
        groups.flatMap { name, sequences in
            sequences.enumerated().map { index, steps in Case("WaitingInputTests.\(name)\(index + 1)") { try compare(steps) } }
        }
    }

    /// The person can edit a label in each document window. The other one has tokens
    /// too, and the last three are in it.
    private enum Text: CaseIterable { case field, area, popover, label, last, name, tags }
    /// The last one is in the popover.
    private enum List: Int, CaseIterable { case first, other, second, inner }

    /// One thing that the person does, or the moment when a list gets its rows.
    private enum Step: CustomStringConvertible {
        case click(List, Int)
        /// A click before a capital letter of the text.
        case place(Text, String = "B")
        /// An input method composes in a text of the other window.
        case compose(Text)
        /// The key of Select All.
        case selectAll
        /// Text that no key types, such as dictation, shows at once.
        case dictate(Text)
        /// A drag from there over one letter, while a list gets its rows.
        case drag(Text, List)
        /// The app refuses a digit in a text, and puts a dash before another text.
        case digit
        case letter, tab, down, backspace, enter
        /// The key of a command that the app has in the menu bar.
        case command
        /// The button that closes the sheet.
        case ok
        /// The next step comes before the app has heard of the one in front.
        case atOnce
        /// A button beside the lists, and one in a row.
        case button, rowButton(List)
        /// The head of the first list. It takes no focus either.
        case header
        /// The right button below the rows of the first list.
        case rightClick
        case edit(String)
        case menu(Text)
        case load(List)
        /// The rows are there, and nothing that waits for them has run when the
        /// person does the next thing.
        case arrive(List)

        var description: String {
            switch self {
            case .click(let list, let row): "click(.\(list), \(row))"
            case .place(let text, let letter): letter == "B" ? "place(.\(text))" : "place(.\(text), \"\(letter)\")"
            case .drag(let text, let list): "drag(.\(text), .\(list))"
            case .digit: "digit"
            case .edit(let title): "edit(\"\(title)\")"
            case .menu(let text): "menu(.\(text))"
            case .load(let list): "load(.\(list))"
            case .arrive(let list): "arrive(.\(list))"
            case .rowButton(let list): "rowButton(.\(list))"
            case .enter: "enter"
            case .command: "command"
            case .ok: "ok"
            case .atOnce: "atOnce"
            case .header: "header"
            case .rightClick: "rightClick"
            case .letter: "letter"
            case .tab: "tab"
            case .down: "down"
            case .backspace: "backspace"
            case .button: "button"
            case .compose(let text): "compose(.\(text))"
            case .selectAll: "selectAll"
            case .dictate(let text): "dictate(.\(text))"
            }
        }
    }

    // Rows 2 and 3 of a list load late. Rows 0 and 1 are there from the start.
    private static let lists: [[Step]] = [
        [.place(.field), .click(.first, 2), .place(.field), .letter, .letter, .click(.other, 0), .letter],
        // Keys that run before a later press find another place for the focus.
        [.click(.first, 2), .tab, .tab, .down, .down, .down, .backspace, .load(.first), .button, .backspace],
        [.click(.first, 2), .tab, .tab, .click(.other, 2), .backspace, .load(.first), .click(.other, 1), .backspace],
    ]
    private static let places: [[Step]] = [
        [.click(.first, 2), .tab, .letter, .click(.first, 1), .backspace],
        [.place(.field), .click(.first, 2), .place(.field), .tab, .place(.field), .letter],
    ]
    private static let menus: [[Step]] = [
        [.click(.first, 2), .place(.field), .tab, .menu(.field), .letter],
        // The menu of another text, and of the same one.
        [.place(.field), .click(.first, 2), .place(.field), .letter, .menu(.area), .letter],
        [.click(.first, 2), .place(.field), .letter, .menu(.field), .letter],
        [.click(.first, 2), .place(.area), .letter, .menu(.area)],
    ]
    private static let answers: [[Step]] = [
        // The answer is there when the person presses, but the keys before the press have not run.
        [.click(.first, 2), .letter, .click(.other, 2), .tab, .arrive(.first), .place(.field), .letter],
        [.place(.field), .click(.first, 2), .place(.field), .letter, .tab, .arrive(.first), .place(.area), .letter],
    ]
    private static let presses: [[Step]] = [
        // The button of a row takes no focus.
        [.click(.first, 2), .tab, .rowButton(.first), .letter],
        [.click(.first, 2), .tab, .header, .letter],
        [.click(.first, 2), .tab, .rightClick, .backspace],
    ]
    private static let edits: [[Step]] = [
        // Undo changes the text behind the insertion point.
        [.place(.area, "C"), .letter, .click(.first, 2), .place(.area, "A"), .edit("Undo"), .place(.area), .letter],
        // It changes the text in front of it, and so does a letter.
        [.place(.area, "A"), .letter, .click(.first, 2), .place(.area, "C"), .edit("Undo"), .place(.area), .letter],
        [.click(.first, 2), .place(.field, "A"), .letter, .place(.field, "C"), .letter],
    ]
    private static let drags: [[Step]] = [
        // The rows of the first wait come during the drag, and those of the second after it.
        [.click(.first, 2), .letter, .click(.other, 2), .drag(.area, .first), .letter],
        [.click(.first, 2), .place(.field, "C"), .letter, .drag(.field, .first), .letter],
    ]
    private static let writes: [[Step]] = [
        // The app takes back what was typed before the place.
        [.place(.field, "A"), .click(.first, 2), .place(.field, "A"), .digit, .place(.field, "C"), .letter],
        // It writes a text that has no focus.
        [.click(.first, 2), .place(.field, "A"), .digit, .place(.area, "C"), .letter],
        [.click(.first, 2), .place(.area, "A"), .digit, .place(.field, "C"), .letter],
    ]
    private static let sheets: [[Step]] = [
        // A key before the click opens a sheet over the window.
        [.click(.first, 2), .enter, .place(.field), .letter],
        // So can the click itself.
        [.click(.other, 3), .letter],
    ]
    private static let alerts: [[Step]] = [
        // An alert that a key or a click opens gets the keys after it.
        [.click(.other, 2), .enter, .enter, .letter],
        [.click(.second, 2), .enter, .letter],
    ]
    private static let quick: [[Step]] = [
        // The key comes while the click that opens an alert or a sheet is still in front of it.
        [.click(.second, 2), .arrive(.second), .enter],
        [.click(.other, 3), .arrive(.other), .letter],
    ]
    private static let front: [[Step]] = [
        // The app brings the other window to the front, where a click waits too.
        [.click(.second, 3), .click(.first, 3), .arrive(.first), .backspace],
        [.click(.second, 3), .click(.first, 3), .backspace],
        // The person has clicked there before the app does it.
        [.click(.first, 3), .tab, .menu(.last)],
    ]
    private static let panelsInFront: [[Step]] = [
        // The click closes the sheet, and the key is for the window below.
        [.click(.other, 3), .load(.other), .ok, .atOnce, .backspace],
        // Return closes an alert. What the person types in the popover later stays there.
        [.click(.other, 2), .load(.other), .enter, .atOnce, .enter, .click(.inner, 2), .backspace],
        // A command of the app is there over an alert too.
        [.click(.second, 2), .arrive(.second), .command],
        [.click(.second, 2), .command],
    ]
    private static let crossing: [[Step]] = [
        // The person works in the other window before the app brings it to the front.
        [.click(.first, 3), .backspace, .click(.second, 1)],
        [.place(.last, "C"), .click(.first, 3), .letter, .place(.last, "A"), .letter],
        [.click(.first, 3), .letter, .place(.name), .letter, .load(.first), .letter],
        [.click(.first, 3), .letter, .place(.tags), .letter, .load(.first), .letter],
        [.click(.first, 3), .letter, .compose(.last), .load(.first)],
        [.click(.first, 3), .tab, .compose(.name), .load(.first)],
        // A command for what has the focus is for the same window.
        [.click(.first, 3), .place(.field), .selectAll, .backspace, .place(.last), .load(.first)],
        // Another row keeps the key after the app has brought the window to the front.
        [.click(.first, 3), .click(.other, 2), .backspace, .load(.first), .click(.second, 1), .load(.other)],
    ]
    private static let labels: [[Step]] = [
        // The older key must not end the edit, or the app hears the text before its time.
        [.click(.first, 2), .backspace, .place(.label), .dictate(.label), .letter, .enter],
        [.click(.first, 2), .letter, .place(.label), .letter, .letter],
        [.place(.field), .click(.first, 2), .place(.field), .letter, .place(.label), .letter, .load(.first), .enter],
        [.click(.first, 2), .tab, .backspace, .place(.label), .letter, .place(.area), .letter],
        // The person goes on in the other window, and that ends the edit in its order.
        [.click(.first, 2), .place(.label), .letter, .click(.second, 3)],
        [.click(.first, 2), .compose(.last), .place(.label), .letter, .place(.tags)],
        // An older command that does something ends no edit that began after it.
        [.click(.first, 2), .menu(.popover), .place(.name), .letter],
    ]
    private static let labelsAndSheets: [[Step]] = [
        // An older key that opens a sheet ends no edit that began after it.
        [.click(.first, 2), .enter, .place(.name, "C"), .letter],
        [.click(.first, 2), .enter, .compose(.last)],
    ]
    private static let windows: [[Step]] = [
        [.place(.field), .click(.first, 2), .place(.field), .letter, .place(.popover), .letter, .menu(.area), .letter],
        [.click(.first, 2), .place(.popover), .letter, .edit("Select All"), .letter, .place(.field), .letter],
    ]
    private static let others: [[Step]] = [
        [.click(.first, 2), .letter, .place(.last), .letter, .click(.second, 3), .down, .place(.field), .letter, .backspace],
    ]

    /// Every run tries the same few random sequences. `check -- --bench` runs the
    /// builds with a sanitizer, and only those search long.
    private static var searches: [Case] {
        #if HOST_TEST_SANITIZED
        let seeds: [UInt64] = [0x5EED], count = 50, process: OwnProcess? = .own
        #else
        let seeds: [UInt64] = [0x5EED, 0x5EEE, 0x5EEF, 0x5EF0, 0x5EF2], count = 1, process: OwnProcess? = nil
        #endif
        return seeds.enumerated().map { index, seed in
            Case("WaitingInputTests.randomSequences\(index + 1)", process: process) { try search(count, from: seed) }
        }
    }

    private static func compare(_ steps: [Step]) throws {
        try withJudge { judge in
            let verdict = try judge(steps)
            try check(verdict.done.count == steps.count, "Nobody can do more of \(steps) than \(verdict.done).")
            try check(verdict.problem == nil, verdict.problem ?? "")
        }
    }

    /// The person works in the other window when the app closes the one of the key.
    /// It has no window then, and must not act on what the person has there.
    private static func keyOfAWindowThatClosed() throws {
        for works in [true, false] {
            try withWorld { world in try world.closeWindow(whileTheyWork: works) }
        }
    }

    private static func search(_ count: Int, from start: UInt64) throws {
        var problems: [String] = [], seed = start
        func below(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(limit))
        }
        try withJudge { judge in
            for _ in 0..<count where problems.count < 8 {
                let steps = [.click(.first, 2)] + (0..<(3 + below(7))).map { _ in randomStep(below) }
                if let problem = try judge(steps).problem, !problems.contains(problem) { problems.append(problem) }
            }
        }
        try check(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The steps that the person could do in both runs, and how these differ.
    private typealias Verdict = (done: [Step], problem: String?)

    private static func withWorld(_ body: (World) throws -> Void) throws {
        let app = try require(KeyWindowApplication.shared as? KeyWindowApplication, "Expected the application of the tests.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        let menus = (app.mainMenu, app.servicesMenu, app.windowsMenu)
        app.delegate = delegate
        defer {
            app.delegate = nil
            (app.mainMenu, app.servicesMenu, app.windowsMenu) = menus
        }
        Menus.buildStandardBar(delegate: delegate)
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            delegate.host = host
            defer {
                delegate.host = nil
                app.testKeyWindow = nil
            }
            let world = try World(host, app)
            defer { world.end() }
            try body(world)
        }
    }

    private static func withJudge(_ body: (_ judge: ([Step]) throws -> Verdict) throws -> Void) throws {
        try withWorld { world in
            let first = windowsByKind()
            // A closed window goes with its pool, as after an event in the app.
            // AppKit keeps some of its own,
            // such as the list that fills in passwords. A long search has six of those
            // after a few sequences, and then no more.
            try body { steps in
                let found = try autoreleasepool {
                    let found = try problem(of: steps, in: world)
                    try world.clear()
                    return found
                }
                for (kind, count) in windowsByKind() {
                    try check(count <= max(first[kind] ?? 0, 6), "\(steps) left \(count) windows of the kind \(kind).")
                }
                return found
            }
        }
    }

    private static func windowsByKind() -> [String: Int] {
        NSApp.windows.reduce(into: [:]) { $0["\(Swift.type(of: $1))", default: 0] += 1 }
    }

    private static func randomStep(_ below: (Int) -> Int) -> Step {
        switch below(36) {
        case 0, 1: .click(List.allCases[below(4)], below(2))
        case 2, 3: .click(List.allCases[below(4)], 2 + below(2))
        case 4, 5, 28: .place(Text.allCases[below(7)])
        case 6, 7, 8: .letter
        case 9: .tab
        case 10: .down
        case 11: .backspace
        case 12: .edit("Select All")
        case 13: .edit("Delete")
        case 14: .menu([.field, .area, .popover, .last][below(4)])
        case 29: .compose([.last, .name][below(2)])
        case 30: .selectAll
        case 15: .button
        case 16: .rowButton(List.allCases[below(4)])
        case 17: .place(Text.allCases[below(7)], "C")
        case 18: .edit("Undo")
        case 19: .enter
        case 21: .header
        case 23: .command
        case 24: .ok
        case 25, 26, 27: .atOnce
        case 22: .rightClick
        case 33: .drag(Text.allCases[below(4)], List.allCases[below(4)])
        case 34, 35: .digit
        case 20: .arrive(List.allCases[below(4)])
        default: .load(List.allCases[below(4)])
        }
    }

    /// The problem is that of the shortest part of the sequence that still has one.
    private static func problem(of steps: [Step], in world: World) throws -> Verdict {
        let verdict = try difference(steps, in: world)
        guard var problem = verdict.problem else { return verdict }
        var steps = verdict.done, index = 0
        while index < steps.count {
            var fewer = steps
            fewer.remove(at: index)
            if case (let done, let found?) = try difference(fewer, in: world) {
                (steps, problem, index) = (done, found, 0)
            } else {
                index += 1
            }
        }
        return (verdict.done, "\(steps): \(problem)")
    }

    /// Where the person can't do a step, such as a click under a sheet, both runs
    /// go without it.
    private static func difference(_ steps: [Step], in world: World) throws -> Verdict {
        let early = try world.outcome(of: steps, late: false)
        guard early.done.count == steps.count else { return try difference(early.done, in: world) }
        let late = try world.outcome(of: steps, late: true)
        guard late.done.count == steps.count else { return try difference(late.done, in: world) }
        return (steps, late.heard == early.heard ? nil : "with rows that load late\n  \(late.heard)\nand without\n  \(early.heard)")
    }

    // MARK: Where a press moves the focus

    /// AppKit gets each press while a field has the focus, and says so whether the
    /// view takes it. When the view has the focus already and input waits, the
    /// press must have its place in the queue exactly for those.
    private static func compareFocus(in kind: PressedView) throws {
        let app = try require(KeyWindowApplication.shared as? KeyWindowApplication, "Expected the application of the tests.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        app.delegate = delegate
        app.testIsActive = true
        defer { (app.delegate, app.testIsActive) = (nil, false) }
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            delegate.host = host
            defer { delegate.host = nil }
            let owner = host.primaryWindow, window = owner.window
            // AppKit moves the focus to a row only in a window that can be key, so
            // this one keeps its title. Nobody sees it.
            window.alphaValue = 0
            host.apply(partsOfViews(kind))
            window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            window.layoutIfNeeded()
            try MainLoop.wait { host.pending.posted == 0 }
            let field = try require(host.node(2).view, "Missing field.")
            let parts = try parts(of: kind, in: host)
            var takes: [Bool] = []
            for part in parts {
                try check(window.makeFirstResponder(field), "The field took no focus.")
                try press(part, in: window, app)
                takes.append(window.focusResponder === part.focus)
            }
            let waits = try require(host.node(7).view as? ListBox, "Missing the list that waits.")
            host.requests.begin(901, kind: 0, handler: nil, allowsUpdates: false)
            host.loads[7] = Set(host.requests.open(since: 0))
            waits.select(row: 2, gesture: .plain)
            try check(host.holdsKeys(of: owner), "No input waits.")
            var wrong: [String] = []
            for (part, takes) in zip(parts, takes) {
                try check(window.makeFirstResponder(part.focus), "\(part.name) took no focus.")
                let before = owner.presses.count
                try press(part, in: window, app)
                try check(owner.presses.count == before + 1, "\(part.name): the press has no place.")
                if (owner.presses.last?.place?.view === part.focus) != takes { wrong.append("\(part.name): AppKit \(takes ? "moves" : "does not move") the focus") }
            }
            try check(takes.contains(true) && takes.contains(false), "AppKit answered every press alike: \(takes).")
            try check(wrong.isEmpty, wrong.joined(separator: "\n"))
        }
    }

    private enum PressedView: UInt32 { case list = 3, outline, tiles, text }

    private struct Part {
        let name: String
        /// The view that would take the focus, and the one that is pressed.
        let focus: NSView, view: NSView
        let place: NSPoint
        let type: NSEvent.EventType, flags: NSEvent.ModifierFlags
    }

    private static func partsOfViews(_ kind: PressedView) -> [UInt8] {
        func rows(_ list: String, _ row: String, _ id: UInt32, _ attrs: [(String, String)], _ more: [(String, String)] = []) -> [UInt8] {
            var batch = AlertTests.elem(list, id, in: 1)
            for (name, value) in [("height", "fixed:110"), ("width", "fixed:300")] + attrs { batch += AlertTests.attr(name, value, at: id) }
            for index in 0..<UInt32(2) {
                let node = id * 100 + index * 10
                batch += AlertTests.elem(row, node, in: id) + AlertTests.attr("selected", "false", at: node)
                for (name, value) in more { batch += AlertTests.attr(name, value, at: node) }
                if row == "ui-tile", index == 1 {
                    batch += AlertTests.elem("ui-button", node + 3, in: node) + AlertTests.text("Go", node + 4, in: node + 3)
                    continue
                }
                batch += AlertTests.elem("ui-text", node + 1, in: node) + AlertTests.text("Row", node + 2, in: node + 1)
                if row == "ui-tile" { continue }
                batch += AlertTests.elem("ui-button", node + 3, in: node) + AlertTests.text("Go", node + 4, in: node + 3)
            }
            return batch
        }
        let columns = ("columns", "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName\ngo\t80\t40\t180\tleading\tresizable\tunsortable\tGo")
        let outline = [("depth", "0"), ("disclosure", "collapsed")]
        var batch: [UInt8] = [0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem("ui-text-field", 2, in: 1)
        switch kind {
        case .list:
            batch += rows("ui-list", "ui-row", 3, [("window-start", "0"), ("view-rows", "2"), ("view-order", "1"), columns], [("kind", "item")])
        case .outline: batch += rows("ui-outline", "ui-outline-row", 4, [columns], outline)
        case .tiles: batch += rows("ui-tiles", "ui-tile", 5, [("tile-size", "80 40")])
        case .text:
            batch += AlertTests.elem("ui-text-area", 6, in: 1) + AlertTests.attr("height", "fixed:60", at: 6) + AlertTests.attr("value", "ABC", at: 6)
        }
        batch += rows("ui-list", "ui-row", 7, [("window-start", "0"), ("view-rows", "4"), ("view-order", "1")], [("kind", "item")])
        return batch
    }

    private static func parts(of kind: PressedView, in host: Host) throws -> [Part] {
        var parts: [Part] = []
        func add(_ name: String, _ focus: NSView, _ view: NSView, _ place: NSPoint? = nil, text: Bool = false) {
            let place = place ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            // A right click on a text opens its menu, which waits for the person.
            // `menu` is that step.
            for (press, type, flags) in [("left", NSEvent.EventType.leftMouseDown, NSEvent.ModifierFlags()), ("Control-left", .leftMouseDown, .control),
                                         ("right", .rightMouseDown, []), ("middle", .otherMouseDown, [])] where !text || flags.isEmpty && type != .rightMouseDown {
                parts.append(Part(name: "\(press), \(name)", focus: focus, view: view, place: place, type: type, flags: flags))
            }
        }
        let name = "\(kind)", id = kind.rawValue
        let scroll = try require(host.node(id).view as? NSScrollView, "The \(name) does not scroll.")
        let focus = try require(scroll.documentView, "The \(name) is empty.")
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.hasVerticalScroller = true
        scroll.tile()
        scroll.layoutSubtreeIfNeeded()
        add("scroller of the \(name)", focus, try require(scroll.verticalScroller, "The \(name) has no scroller."))
        let seen = focus.visibleRect.intersection(focus.bounds)
        add("empty part of the \(name)", focus, focus, NSPoint(x: seen.midX, y: seen.maxY - 3), text: kind == .text)
        if kind == .text {
            add("text", focus, focus, NSPoint(x: seen.minX + 8, y: seen.minY + 8), text: true)
            return parts
        }
        add("label in the \(name)", focus, try require(host.node(id * 100 + 1).view, "Missing label."))
        add("button in the \(name)", focus, try require(host.node(id * 100 + (kind == .tiles ? 13 : 3)).view, "Missing button."))
        guard let table = focus as? NSTableView else { return parts }
        let header = try require(table.headerView, "The \(name) has no header.")
        let row = table.rect(ofRow: 0)
        add("row beside the cells of the \(name)", focus, table, NSPoint(x: row.maxX - 6, y: row.midY))
        add("header of the \(name)", focus, header, NSPoint(x: 40, y: header.bounds.midY))
        add("empty part of the header of the \(name)", focus, header, NSPoint(x: header.bounds.maxX - 6, y: header.bounds.midY))
        add("corner of the \(name)", focus, scroll, NSPoint(x: scroll.bounds.maxX - 4, y: scroll.isFlipped ? 4 : scroll.bounds.maxY - 4))
        if let outline = table as? NSOutlineView { add("triangle of the \(name)", focus, outline, NSPoint(x: outline.frameOfOutlineCell(atRow: 0).midX, y: row.midY)) }
        return parts
    }

    private static func press(_ part: Part, in window: NSWindow, _ app: NSApplication) throws {
        let ups: [NSEvent.EventType: NSEvent.EventType] = [.leftMouseDown: .leftMouseUp, .rightMouseDown: .rightMouseUp, .otherMouseDown: .otherMouseUp]
        func event(_ type: NSEvent.EventType, _ pressure: Float) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: part.view.convert(part.place, to: nil), modifierFlags: part.flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: pressure), "Could not make a press.")
        }
        let up = try require(ups[part.type], "No button is pressed.")
        app.postEvent(try event(up, 0), atStart: false)
        app.sendEvent(try event(part.type, 1))
        while app.nextEvent(matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp], until: .distantPast, inMode: .default, dequeue: true) != nil {}
    }

    /// Two windows, one of them with a popover, and an app that follows them.
    @MainActor
    private final class World {
        private let host: Host, app: KeyWindowApplication
        private var waiting: Set<List> = []
        private var heard: [Int: [String]] = [:]
        private let command = Command()
        private var keys = 0
        /// What AppKit does with the press that it sends now.
        private var press: (() throws -> Void)?
        private var problem: (any Error)?
        private var requests: UInt64 = 900
        /// The app asks for the other window at the step that `turn` found.
        private var raisesLater = false, raises = false
        private var closes = false, removesLabel = false
        private var monitor: Any?

        private static let first: UInt32 = 10, second: UInt32 = 20, sheet: UInt32 = 30, pop: UInt32 = 40
        /// Each window has its own, because no order holds between the windows.
        private static let alerts: [UInt32] = [60, 70]

        private func id(_ list: List) -> UInt32 { UInt32(100 * (list.rawValue + 1)) }
        private func id(_ text: Text) -> UInt32 {
            switch text {
            case .field: 50
            case .area: 51
            case .popover: 52
            case .last: 53
            case .label: 54
            case .name: 55
            case .tags: 56
            }
        }

        init(_ host: Host, _ app: KeyWindowApplication) throws {
            (self.host, self.app) = (host, app)
            AlertTests.answer = { [unowned self] in answer($0) }
            var batch: [UInt8] = [0, 25, 1] + AlertTests.elem("ui-windows", 1, in: 0)
            for window in [Self.first, Self.second] {
                batch += AlertTests.elem("ui-window", window, in: 1) + AlertTests.attr("window-title", "text:W", at: window)
                    + listen("close-request", 7, at: window) + AlertTests.elem("ui-vstack", window + 1, in: window)
            }
            host.apply(batch)
            for owner in host.documentWindows {
                // AppKit follows no press in a titled window that is not key.
                owner.window.styleMask = [.borderless]
                owner.sheetPresenter = NativeSheets()
                owner.window.setFrame(NSRect(x: -2400, y: -1600, width: 360, height: 600), display: false)
                owner.window.orderFront(nil)
            }
            // They are on the screen, so the host now brings one forward when the app asks.
            host.awaitingPresentation = []
            host.presentingWindows = true
            // A popover opens only from a window that is on the screen.
            batch = [0] + AlertTests.elem("ui-popover", Self.pop, in: Self.first + 1) + AlertTests.attr("presentation", "presented", at: Self.pop)
            batch += AlertTests.elem("ui-popover-anchor", Self.pop + 1, in: Self.pop) + AlertTests.elem("ui-button", Self.pop + 2, in: Self.pop + 1)
            batch += AlertTests.elem("ui-vstack", Self.pop + 3, in: Self.pop)
            // `begin` puts others in the place of these.
            for node in [Self.first + 2, Self.second + 2, Self.pop + 4] { batch += AlertTests.elem("ui-vstack", node, in: node - 1) }
            host.apply(batch + text(.popover, in: Self.pop + 3))
            let menu = NSMenu(title: "Test"), item = NSMenuItem(title: "Test", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Count", action: #selector(Command.run(_:)), keyEquivalent: "k").target = command
            item.submenu = menu
            app.mainMenu?.addItem(item)
            // AppKit selects a row in a popover only while its window is key.
            app.testPopover = try popoverWindow()
            NSWindow.switchWhoSaysWhatIsKey()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [unowned self] _ in
                do { try press?() } catch { problem = error }
                return nil
            }
        }

        private func windows() throws -> [NSWindow] {
            let documents = host.documentWindows.map(\.window)
            return [documents[0], try popoverWindow(), documents[1]]
        }

        private func contents(loaded: Bool) -> [UInt8] {
            let first = Self.first + 2, second = Self.second + 2
            var batch = AlertTests.elem("ui-vstack", first, in: Self.first + 1)
            batch += rows(of: .first, in: first) + (loaded ? lateRows(of: .first) : [])
            batch += text(.field, in: first)
            batch += rows(of: .other, in: first) + (loaded ? lateRows(of: .other) : [])
            batch += text(.area, in: first) + text(.label, in: first)
            batch += AlertTests.elem("ui-vstack", second, in: Self.second + 1)
            batch += rows(of: .second, in: second) + (loaded ? lateRows(of: .second) : [])
            batch += text(.last, in: second) + text(.name, in: second) + text(.tags, in: second)
            batch += AlertTests.elem("ui-vstack", Self.pop + 4, in: Self.pop + 3)
            batch += rows(of: .inner, in: Self.pop + 4) + (loaded ? lateRows(of: .inner) : [])
            return batch
        }

        /// What the app heard, and the steps that the person could do.
        func outcome(of steps: [Step], late: Bool) throws -> (heard: String, done: [Step]) {
            try begin(late: late)
            var done: [Step] = []
            let turn = late ? nil : turn(of: steps)
            (raisesLater, raises) = (turn != nil, false)
            let before = (sent: keys, given: host.keysGiven, ignored: host.keysIgnored)
            for (index, step) in steps.enumerated() {
                if try take(step, letter: String(UnicodeScalar(UInt8(97 + index)))) { done.append(step) }
                if case .arrive = step { continue }
                if late, index + 1 < steps.count, case .atOnce = steps[index + 1] { continue }
                if late, case .atOnce = step { continue }
                try settle()
                if index == turn { try raise() }
            }
            if turn == steps.count { try raise() }
            load(List.allCases)
            try settle()
            try check(host.turnQueue.queued.isEmpty, "\(steps) left input in the queue.")
            let sent = keys - before.sent, given = host.keysGiven - before.given, ignored = host.keysIgnored - before.ignored
            try check(sent == given + ignored, "\(steps): of \(sent) keys, \(given) went to a window and \(ignored) were ignored.")
            return (try outcome() + "\n  \(ignored) keys ignored", done)
        }

        /// A key belongs to the window that the person saw, once they work in another.
        /// So when they do something in the other window before the click that brings it
        /// to the front has its turn, the app brings it there only then. This is the step
        /// where the click has its turn, or nil when the person did nothing there.
        private func turn(of steps: [Step]) -> Int? {
            guard let click = steps.firstIndex(where: { if case .click(.first, 3) = $0 { true } else { false } }) else { return nil }
            var missing: Set<List> = [], loaded: Set<List> = []
            for step in steps[...click] {
                switch step {
                case .click(let list, 2...) where list != .second && !loaded.contains(list): missing.insert(list)
                case .load(let list), .arrive(let list):
                    loaded.insert(list)
                    missing.remove(list)
                default: break
                }
            }
            var works = false
            for (index, step) in steps.enumerated().dropFirst(click + 1) where !missing.isEmpty {
                switch step {
                case .click(.second, _), .rowButton(.second), .menu(.last), .compose: works = true
                case .place(let text, _): works = works || [.last, .name, .tags].contains(text)
                case .load(let list), .arrive(let list):
                    missing.remove(list)
                    if missing.isEmpty { return works ? index : nil }
                default: break
                }
            }
            return works && !missing.isEmpty ? steps.count : nil
        }

        private func raise() throws {
            guard raises else { return }
            raises = false
            app.testKeyWindow = host.documentWindows[1].window
            host.apply(bringForward())
            try settle()
        }

        private func bringForward() -> [UInt8] {
            var batch: [UInt8] = [0, 18, 1]
            Wire.putU32(&batch, Self.second)
            return batch
        }

        /// A key waits behind a click whose answer closes the window.
        func closeWindow(whileTheyWork: Bool) throws {
            try begin(late: true)
            closes = true
            _ = try take(.click(.first, 3), letter: "")
            try settle()
            _ = try take(.backspace, letter: "")
            if whileTheyWork {
                _ = try take(.click(.second, 1), letter: "")
                try settle()
            }
            let ignored = host.keysIgnored
            load([.first])
            try settle()
            let backspaces = (heard[1] ?? []).filter { $0.hasPrefix("backspace") }.count
            try check(host.documentWindows.count == 1, "The window did not close.")
            try check(host.keysIgnored - ignored == (whileTheyWork ? 1 : 0), "\(host.keysIgnored - ignored) keys were ignored.")
            try check(!whileTheyWork || backspaces == 0, "The key acted on the row that the person clicked later.")
        }

        private func take(all steps: [Step]) throws {
            for step in steps {
                try check(try take(step, letter: "x"), "Nobody can do \(step).")
                try settle()
            }
        }

        /// The first row opens an alert. The second Return is older than what the
        /// person does there, and must not answer it.
        func useAnAlert() throws {
            try begin(late: true)
            try take(all: [.click(.other, 2), .enter, .click(.first, 2), .enter, .load(.other)])
            try check(host.nodes[Self.alerts[0]] != nil, "No alert opened.")
            try take(all: [.tab, .load(.first)])
            try check(host.nodes[Self.alerts[0]] != nil, "An older Return answered the alert.")
        }

        /// The person dictates in a label that an older key takes away.
        func removeAnOpenLabel() throws {
            try begin(late: true)
            removesLabel = true
            try take(all: [.click(.first, 2), .backspace, .place(.label), .dictate(.label), .load(.first)])
            try check(host.nodes[id(Text.label)] == nil, "The label is still there.")
            try check(host.lostEdits.first?.draft.text == "AxBC", "The dictated text is lost.")
        }

        /// Both Returns and the letter between them arrive before input is
        /// released. The second Return must see the letter in the editor.
        func validateAnOpenLabel() throws {
            try begin(late: true)
            let node = id(Text.label)
            let field = try require(host.node(node).view as? EditableLabel, "Missing inline field.")
            host.apply([0] + listen("edit-departure", 13, at: node))
            let editor = try edit(.label)
            editor.selectedRange = NSRange(location: 3, length: 0)
            let list = try require(host.node(id(List.first)).view as? ListBox, "Missing the list that waits.")
            let wait = try require(host.keepPlace(of: list, {}), "Input did not wait.")
            defer {
                load(List.allCases)
                if wait.waits { host.release(wait) }
            }
            try key("\r", 36)
            try check(wait.waits, "The wait ended after the first Return.")
            try key("x")
            try check(wait.waits, "The wait ended after the letter.")
            try key("\r", 36)
            try check(wait.waits, "The wait ended after the second Return.")
            try check(heard[0]?.isEmpty != false, "An event overtook the wait.")
            load(List.allCases)
            host.release(wait)
            try settle()
            try check(heard[0] == ["commit \(node) ABC", "commit \(node) ABCx"], "Unexpected turns: \(heard[0] ?? []).")
            try check(field.editor == nil && field.stringValue == "ABCx", "The accepted edit did not close.")
        }

        /// Close what the steps opened.
        func clear() throws {
            for id in [Self.sheet] + Self.alerts where host.nodes[id] != nil { host.apply([0] + AlertTests.remove(id)) }
            try MainLoop.wait { self.host.documentWindows.allSatisfy { $0.attachedSheet == nil } }
        }

        /// New lists and texts in the same windows, with the focus nowhere.
        private func begin(late: Bool) throws {
            try clear()
            for window in try windows() { window.makeFirstResponder(nil) }
            try settle()
            host.apply(commandBatch(AlertTests.remove(Self.first + 2), AlertTests.remove(Self.second + 2),
                                    AlertTests.remove(Self.pop + 4), contents(loaded: !late),
                                    AlertTests.attr("value", "ABC", at: id(Text.popover))))
            for owner in host.documentWindows {
                owner.window.layoutIfNeeded()
                owner.window.recalculateKeyViewLoop()
            }
            for list in List.allCases where late {
                requests += 1
                let before = host.requests.latest
                host.requests.begin(requests, kind: 0, handler: nil, allowsUpdates: false)
                host.loads[id(list)] = Set(host.requests.open(since: before))
                waiting.insert(list)
            }
            try settle()
            heard = [:]
            command.count = 0
            app.testKeyWindow = host.documentWindows[0].window
        }

        func end() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NSWindow.switchWhoSaysWhatIsKey()
            app.testPopover = nil
            for owner in host.documentWindows { owner.window.orderOut(nil) }
        }

        private func rows(of list: List, in parent: UInt32) -> [UInt8] {
            let node = id(list)
            var batch = AlertTests.elem("ui-list", node, in: parent)
            for (name, value) in [("window-start", "0"), ("view-rows", "4"), ("view-order", "1"), ("height", "fixed:120"), ("width", "fixed:200"),
                                  ("keymap-down", "ka-----9:Backspace")] {
                batch += AlertTests.attr(name, value, at: node)
            }
            if list == .first {
                batch += AlertTests.attr("columns", "many\nname\t110\t40\t180\tleading\tresizable\tunsortable\tName", at: node)
                batch += AlertTests.attr("height", "fixed:190", at: node)
            }
            batch += listen("keydown", 9, at: node, kind: 4)
            batch += listen("deselect", 3, at: node)
            batch += row(0, of: list)
            batch += row(1, of: list)
            return batch
        }

        private func row(_ index: UInt32, of list: List) -> [UInt8] {
            let node = id(list) + 1 + index
            var batch = AlertTests.elem("ui-row", node, in: id(list)) + AlertTests.attr("kind", "item", at: node)
            batch += AlertTests.attr("selected", "false", at: node) + listen("select", 1, at: node) + listen("activate", 2, at: node)
            if index == 0 {
                batch += AlertTests.elem("ui-button", node + 10, in: node) + AlertTests.text("Go", node + 20, in: node + 10)
                batch += listen("click", 4, at: node + 10, kind: 10)
            } else {
                batch += AlertTests.elem("ui-text", node + 10, in: node) + AlertTests.text("Row", node + 20, in: node + 10)
            }
            return batch
        }

        /// The person clicks beside a capital letter. What they type has none.
        private func text(_ text: Text, in parent: UInt32) -> [UInt8] {
            if text == .tags { return AlertTests.elem("ui-token-field", id(text), in: parent) + listen("change", 10, at: id(text)) + listen("typing", 11, at: id(text)) }
            if text == .label || text == .name {
                return AlertTests.elem("ui-editable-text", id(text), in: parent) + AlertTests.attr("value", "ABC", at: id(text)) + listen("commit", 12, at: id(text))
            }
            return AlertTests.elem(text == .area ? "ui-text-area" : "ui-text-field", id(text), in: parent)
                + (text == .area ? AlertTests.attr("height", "fixed:50", at: id(text)) : []) + AlertTests.attr("value", "ABC", at: id(text)) + listen("input", 8, at: id(text), kind: 1)
        }

        private func listen(_ type: String, _ handler: UInt32, at id: UInt32, kind: UInt8 = 0) -> [UInt8] {
            var bytes: [UInt8] = [11]
            Wire.putU32(&bytes, id)
            Wire.putU32(&bytes, handler)
            Wire.putStr(&bytes, type)
            bytes.append(kind)
            Wire.putU32(&bytes, 0)
            return bytes
        }

        private func answer(_ event: QueuedEvent) -> [UInt8] {
            let node = event.node
            let window = [.last, .name, .tags].map(id).contains(node) || node / 100 == 3 || node / 10 == Self.alerts[1] / 10 ? 1 : 0
            let payload = [8, 10, 11, 12].contains(event.handler) ? String(decoding: event.payload, as: UTF8.self) : ""
            let name = [1: "select", 2: "activate", 3: "deselect", 4: "click", 8: "input", 9: "backspace", 10: "tokens", 11: "typing", 12: "commit"][event.handler] ?? "handler \(event.handler)"
            heard[window, default: []].append("\(name) \(node) \(payload)")
            switch event.handler {
            case 12:
                if host.nodes[node]?.listeners["edit-departure"] != nil {
                    if payload == "ABC" { return [0] + AlertTests.attr("invalid", "true", at: node) }
                    return [0] + AlertTests.attr("invalid", "false", at: node) + AlertTests.attr("value", payload, at: node)
                }
                return [0] + AlertTests.attr("value", payload, at: node)
            case 10: return [0] + AlertTests.attr("tokens", payload, at: node)
            case 8:
                guard payload.contains("1") else { return [0] + AlertTests.attr("value", payload, at: node) }
                let other = id(node == id(.field) ? Text.area : .field)
                let value = host.nodes[other]?.attrs["value"] ?? ""
                return [0] + AlertTests.attr("value", payload.filter { $0 != "1" }, at: node) + AlertTests.attr("value", "-" + value, at: other)
            case 2: return node / 100 == 1 ? openSheet() : openAlert(in: window)
            case 5: return [0] + AlertTests.remove(Self.sheet)
            case 9 where removesLabel: return [0] + AlertTests.remove(id(Text.label))
            case 162, 164, 172, 174: return [0] + AlertTests.remove(Self.alerts[window])
            case 1, 3:
                guard let list = List(rawValue: Int(node / 100) - 1) else { return [] }
                let opened = opened(by: event)
                // The rows went with their window.
                if closes, event.node == id(List.first) + 4 { return opened }
                return opened + (1...(waiting.contains(list) ? 2 : 4)).reduce(into: []) { batch, row in
                    batch += AlertTests.attr("selected", id(list) + row == node ? "true" : "false", at: id(list) + row)
                }
            default: return []
            }
        }

        /// What the click on some rows opens.
        private func opened(by event: QueuedEvent) -> [UInt8] {
            switch event.node {
            case id(List.first) + 4 where event.handler == 1:
                // The app gives the other window the focus.
                if raisesLater {
                    raises = true
                    return [0]
                }
                app.testKeyWindow = host.documentWindows[1].window
                return closes ? [0] + AlertTests.remove(Self.first) : bringForward()
            case id(List.other) + 4 where event.handler == 1: return openSheet()
            case id(List.second) + 3 where event.handler == 1: return openAlert(in: 1)
            default: return [0]
            }
        }

        private func openAlert(in window: Int) -> [UInt8] {
            guard host.nodes[Self.alerts[window]] == nil else { return [0] }
            return [0] + AlertTests.alert("Delete?", id: Self.alerts[window], in: [Self.first, Self.second][window] + 1)
        }

        private func openSheet() -> [UInt8] {
            guard host.nodes[Self.sheet] == nil else { return [0] }
            return commandBatch(AlertTests.elem("ui-sheet", Self.sheet, in: Self.first + 1), AlertTests.elem("ui-vstack", Self.sheet + 2, in: Self.sheet),
                                AlertTests.elem("ui-text-field", Self.sheet + 1, in: Self.sheet + 2),
                                AlertTests.elem("ui-button", Self.sheet + 3, in: Self.sheet + 2), AlertTests.text("OK", Self.sheet + 4, in: Self.sheet + 3),
                                listen("click", 5, at: Self.sheet + 3, kind: 10),
                                AlertTests.attr("value", "ABC", at: Self.sheet + 1), listen("input", 8, at: Self.sheet + 1, kind: 1))
        }

        func load(_ lists: [List]) {
            let late = lists.filter { waiting.remove($0) != nil }
            guard !late.isEmpty else { return }
            host.apply(late.reduce(into: [0]) { $0 += lateRows(of: $1) })
            for request in late.compactMap({ host.loads[id($0)] }).joined() { host.requests.finish(request) }
        }

        private func lateRows(of list: List) -> [UInt8] { row(2, of: list) + row(3, of: list) }

        func settle() throws {
            try MainLoop.wait { self.host.pending.posted == 0 }
            if let problem { throw problem }
        }

        private func table(_ list: List) throws -> NSTableView {
            try require(host.node(id(list)).view as? ListBox, "Missing list.").table
        }

        private func view(_ text: Text) throws -> NSView {
            let view = try require(host.node(id(text)).view, "Missing text.")
            return (view as? NSScrollView)?.documentView ?? view
        }

        private func popoverWindow() throws -> NSWindow {
            try require(host.window(of: host.node(Self.pop))?.popover(host.node(Self.pop))?.nativeWindow, "The popover did not attach.")
        }

        /// False when the person could not do this here.
        func take(_ step: Step, letter: String) throws -> Bool {
            switch step {
            case .click(let list, let row):
                // Without a sheet on the screen the click is for the row, whatever a key opens before its turn.
                if try table(list).window?.attachedSheet != nil { return false }
                let table = try table(list), rect = table.rect(ofRow: row).intersection(table.visibleRect)
                try check(!rect.isEmpty, "Row \(row) is out of sight.")
                try click(in: table, at: NSPoint(x: rect.midX, y: rect.midY)) { [app] event in
                    if event.window?.firstResponder !== table { event.window?.makeFirstResponder(table) }
                    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: event.locationInWindow, modifierFlags: [], timestamp: 0,
                                                windowNumber: event.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
                    app.postEvent(try require(up, "Could not make a mouse event."), atStart: true)
                    table.mouseDown(with: event)
                }
            case .place(let text, let letter):
                guard let place = try place(of: letter, in: text) else { return false }
                try click(in: view(text)) { _ in try self.edit(text).selectedRange = NSRange(location: place, length: 0) }
            case .drag(let text, let list):
                guard let place = try place(of: "B", in: text) else { return false }
                try click(in: view(text)) { [unowned self] _ in
                    let editor = try edit(text)
                    editor.selectedRange = NSRange(location: place, length: 0)
                    // AppKit's loop lets the page go on, and holds on to its text.
                    load([list])
                    try settle()
                    editor.selectedRange = NSRange(location: place, length: 1)
                }
            case .rowButton(let list):
                if try table(list).window?.attachedSheet != nil { return false }
                let button = try require(host.node(id(list) + 11).view as? NSButton, "Missing the button of a row.")
                try click(in: button) { _ in button.performClick(nil) }
            case .header:
                let table = try table(.first)
                if table.window?.attachedSheet != nil { return false }
                try click(in: try require(table.headerView, "The list has no header.")) { _ in }
            case .rightClick:
                let table = try table(.first), seen = table.visibleRect.intersection(table.bounds)
                let place = NSPoint(x: seen.midX, y: seen.maxY - 4)
                if table.window?.attachedSheet != nil { return false }
                try check(table.row(at: place) < 0, "The first list has no room below its rows.")
                try click(in: table, at: place, .rightMouseDown) { _ in }
            case .menu(let text):
                if try view(text).window?.attachedSheet != nil { return false }
                guard let place = try place(of: "C", in: text) else { return false }
                let menu = NSMenu()
                menu.autoenablesItems = false
                menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
                try click(in: view(text), .rightMouseDown) { _ in
                    try self.edit(text).selectedRange = NSRange(location: place, length: 1)
                    menu.performActionForItem(at: 0)
                }
            // AppKit gives a button no focus here, so the press leaves it where it is.
            case .button: try click(in: try require(host.node(Self.pop + 2).view, "Missing button.")) { _ in }
            case .letter: try key(letter)
            case .digit: try key("1")
            case .tab: try key("\t", 48)
            case .down: try key(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125)
            case .backspace: try key("\u{7f}", 51)
            case .enter: try key("\r", 36)
            case .command: try key("k", 40, .command)
            case .selectAll: try key("a", 0, .command)
            case .dictate(let text):
                let editor = try require(self.edit(text) as? NSTextView, "The text has no editor.")
                editor.insertText("x", replacementRange: editor.selectedRange())
            case .compose(let text):
                // The keys of an input method wait like all others.
                guard let owner = host.window(for: try view(text).window), !host.holdsKeys(of: owner), owner.window.attachedSheet == nil else { return false }
                try click(in: view(text)) { _ in
                    let editor = try require(self.edit(text) as? NSTextView, "The text has no editor.")
                    editor.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
                }
            case .ok:
                guard let button = host.nodes[Self.sheet + 3]?.view as? NSButton, button.window?.sheetParent != nil else { return false }
                try click(in: button) { _ in button.performClick(nil) }
            case .atOnce: break
            case .edit(let title):
                let menu = try require(app.mainMenu?.item(withTitle: "Edit")?.submenu, "Missing the Edit menu.")
                // The title of Undo goes on with what it undoes.
                let index = try require(menu.items.firstIndex { $0.title.hasPrefix(title) }, "The Edit menu has no \(title).")
                // AppKit dims it for what has the focus on the screen now.
                guard let item = menu.item(at: index), Menus.isAvailable(item, in: app.keyWindow, main: host.window(for: app.keyWindow)?.window) else { return false }
                menu.performActionForItem(at: index)
            case .load(let list), .arrive(let list): load([list])
            }
            return true
        }

        private func edit(_ text: Text) throws -> NSText {
            let view = try view(text), window = try require(view.window, "The text is in no window.")
            if let label = view as? EditableLabel { try check(label.begin(), "The label did not open.") }
            if window.focusResponder !== view { try check(window.makeFirstResponder(view), "The text took no focus.") }
            return try require(view as? NSText ?? (view as? NSTextField)?.currentEditor(), "The text has no editor.")
        }

        private func place(of letter: String, in text: Text) throws -> Int? {
            let view = try view(text)
            let shown = (view as? NSText)?.string ?? (view as? NSTextField)?.currentEditor()?.string ?? (view as? NSTextField)?.stringValue ?? ""
            let found = (shown as NSString).range(of: letter)
            if text == .tags { return (shown as NSString).length }
            return found.location == NSNotFound ? nil : found.location
        }

        private func click(in view: NSView, at point: NSPoint? = nil, _ type: NSEvent.EventType = .leftMouseDown,
                           _ body: @escaping (NSEvent) throws -> Void) throws {
            let window = try require(view.window, "The view is in no window.")
            // The visible part can be larger than the view.
            let seen = view.visibleRect.intersection(view.bounds)
            try check(!seen.isEmpty, "The \(Swift.type(of: view)) is out of sight.")
            let point = view.convert(point ?? NSPoint(x: seen.midX, y: seen.midY), to: nil)
            let event = try require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not make a click.")
            let content = try require(window.contentView, "The window is empty.")
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            try check(hit?.isDescendant(of: view) == true, "The click at \(point) is on \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing"), not on \(Swift.type(of: view)).")
            app.testKeyWindow = window.sheetParent ?? window
            // AppKit gives a window under a sheet no press.
            press = {
                _ = self.host.receive(event)
                if window.attachedSheet == nil { try body(event) }
            }
            defer { press = nil }
            if monitor != nil { app.sendEvent(event) }
        }

        private func key(_ characters: String, _ code: UInt16 = .max, _ flags: NSEvent.ModifierFlags = []) throws {
            let window = try require(app.keyWindow, "No window has the keyboard.")
            let event = try require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code), "Could not make a key event.")
            keys += 1
            guard let event = host.receive(event) else { return }
            // `NSApplication` asks the window and the menu bar first.
            if flags.contains(.command), window.performKeyEquivalent(with: event) || app.mainMenu?.performKeyEquivalent(with: event) == true { return }
            window.sendEvent(event)
        }

        /// What the app heard in each window, and what the person sees there.
        private func outcome() throws -> String {
            var lines = [0, 1].map { "window \($0) heard \(heard[$0] ?? [])" }
            for window in try windows() {
                let node = window.focusResponder.flatMap { host.documentWindows[0].focusNode($0) }
                lines.append("focus \((node?.id).map { String($0) } ?? "nowhere")")
            }
            for text in Text.allCases {
                // Only the text with the focus shows an insertion point.
                let view = try view(text), focused = view.window?.focusResponder === view
                let editor = view as? NSText ?? (view as? NSTextField)?.currentEditor()
                let shown = editor?.string ?? (view as? NSTextField)?.stringValue ?? ""
                lines.append("\(text) \"\(shown)\"" + (focused ? editor.map { " at \($0.selectedRange)" } ?? "" : "")
                    + ((editor as? NSTextView)?.hasMarkedText() == true ? " composing" : ""))
            }
            if let field = host.nodes[Self.sheet + 1]?.view as? NSTextField { lines.append("sheet \"\(field.currentEditor()?.string ?? field.stringValue)\"") }
            lines.append("\(command.count) commands")
            for (window, id) in Self.alerts.enumerated() where host.nodes[id] != nil { lines.append("window \(window) has an alert") }
            for list in List.allCases { lines.append("\(list) row \(try table(list).selectedRow)") }
            return lines.joined(separator: "\n  ")
        }
    }
}

extension NSWindow {
    /// The test answers for the windows, and after a second call AppKit does again.
    fileprivate static func switchWhoSaysWhatIsKey() {
        guard let real = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow)),
              let test = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.isKeyInTheTest)) else { return }
        method_exchangeImplementations(real, test)
    }

    @objc fileprivate func isKeyInTheTest() -> Bool {
        let app = NSApp as? KeyWindowApplication
        return (app?.testPopover === self && app?.testKeyWindow === self) || isKeyInTheTest()
    }
}

/// A command of the app in the menu bar.
@MainActor
private final class Command: NSObject {
    var count = 0
    @objc func run(_ sender: Any?) { count += 1 }
}

/// Tests say which window has the keyboard, without activating the test app.
class KeyWindowApplication: HostApplication {
    weak var testKeyWindow: NSWindow?
    weak var testPopover: NSWindow?
    /// Some of AppKit's views take the focus only in the app in front.
    var testIsActive = false
    override var isActive: Bool { testIsActive || super.isActive }
    override var keyWindow: NSWindow? {
        guard let testKeyWindow else { return super.keyWindow }
        return testKeyWindow.attachedSheet ?? testKeyWindow
    }

    override func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        guard target == nil, testKeyWindow != nil, let window = keyWindow, let item = sender as? NSMenuItem else {
            return super.target(forAction: action, to: target, from: sender)
        }
        return Menus.target(of: item, in: window, main: (delegate as? AppDelegate)?.host?.window(for: window)?.window)
    }
}
