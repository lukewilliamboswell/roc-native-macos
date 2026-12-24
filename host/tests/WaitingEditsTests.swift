import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// What a person does to a control behind a click that waits for its row. The
/// app hears the same as when nothing waits, and the control ends the same.
@MainActor
enum WaitingEditsTests {
    private enum Answer: String, CaseIterable {
        case accepts, refuses, acceptsTheFirst

        func value(_ count: Int, _ asked: String) -> String? {
            switch self {
            case .accepts: asked
            case .refuses: nil
            case .acceptsTheFirst: count == 1 ? asked : nil
            }
        }
    }

    private struct Control {
        let name: String
        let attr: String
        let value: String
        var attrs: [(String, String)] = []
        let acts: [@MainActor (Host, NSView) throws -> Void]
        var event = "change"
        /// A menu item has no view.
        let shows: @MainActor (Host, NSView) -> String
    }

    @MainActor private final class Seen { var text = "" }

    private struct Outcome: Equatable {
        var heard: [String] = []
        var shown = ""
    }

    private static let id: UInt32 = 10

    private static func click(_ host: Host, _ view: NSView) throws {
        try require(view as? NSControl, "Missing control.").performClick(nil)
    }

    private static func up(_ host: Host, _ view: NSView) { _ = view.accessibilityPerformIncrement() }
    private static func down(_ host: Host, _ view: NSView) { _ = view.accessibilityPerformDecrement() }

    /// Up or Down, which waits as the keyboard's do.
    private static func arrow(up: Bool) -> @MainActor (Host, NSView) throws -> Void {
        { host, view in
            let text = String(UnicodeScalar(UInt16(up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey))!)
            let event = try require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: host.primaryWindow.window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: up ? 126 : 125), "Missing key.")
            if !host.keepKey(named: "keydown", in: host.primaryWindow, give: { view.keyDown(with: event) }) { view.keyDown(with: event) }
        }
    }

    private static func toggle(_ name: String) -> Control {
        Control(name: name, attr: "checked", value: "false", acts: [click, click, click]) { _, view in
            switch view {
            case let toggle as NSSwitch: Host.checkWord(toggle.state)
            case let button as NSButton: Host.checkWord(button.state)
            default: "none"
            }
        }
    }

    /// A step reaches the limit, which an app that refuses it never has.
    private static let stepper: [(String, String)] = [("value", "7"), ("range", "0 10"), ("step", "2")]
    private static let level: [(String, String)] = [("value", "3"), ("range", "0 5"), ("editable", "true"), ("style", "rating")]

    private static func number(_ host: Host, _ view: NSView) -> String {
        switch view {
        case let stepper as InputStepper: String(stepper.number.value)
        case let level as InputLevelIndicator: String(level.number.value)
        default: "none"
        }
    }

    private static func pick(_ value: Double) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            let level = try require(view as? InputLevelIndicator, "Missing level.")
            level.doubleValue = value
            try check(level.sendAction(level.action, to: level.target), "The level has no target.")
        }
    }

    private static func picker(_ view: NSView) throws -> CivilPicker { try require(view as? CivilPicker, "Missing picker.") }

    private static func calendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try require(TimeZone(secondsFromGMT: 0), "Missing time zone.")
        return calendar
    }

    private static func note(_ character: String, _ code: UInt16, in picker: CivilPicker) throws {
        let key = try require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "Missing key.")
        picker.note(key)
    }

    private static func send(_ picker: CivilPicker) throws {
        try check(picker.sendAction(picker.action, to: picker.target), "The picker has no target.")
    }

    /// The person types a number into one of the parts.
    private static func type(_ part: Calendar.Component, _ number: Int) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            let picker = try picker(view), calendar = try calendar()
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: picker.dateValue)
            parts.setValue(number, for: part)
            // A shorter month gets its last day.
            let day = parts.day ?? 1
            if part != .day { parts.day = 1 }
            let first = try require(calendar.date(from: parts), "Missing date.")
            let days = try require(calendar.range(of: .day, in: .month, for: first), "Missing month.")
            if part != .day { parts.day = min(day, days.count) }
            try note("2", 19, in: picker)
            picker.dateValue = try require(calendar.date(from: parts), "Missing date.")
            try send(picker)
        }
    }

    /// The person clicks a day in the calendar.
    private static func clickDay(_ word: String) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            let picker = try picker(view)
            picker.dateValue = PickerWire.date(try require(PickerWire.day(word), "Missing day."))
            try send(picker)
        }
    }

    /// The person clicks an arrow of the picker, or presses an arrow key.
    private static func change(_ part: Calendar.Component, by amount: Int) -> @MainActor (Host, NSView) throws -> Void {
        { host, view in
            let picker = try picker(view), calendar = try calendar()
            let next = try require(calendar.date(byAdding: part, value: amount, to: picker.dateValue), "Missing date.")
            // AppKit stops at the limits, and then sends nothing.
            let limited = min(max(next, picker.minDate ?? next), picker.maxDate ?? next)
            if limited == picker.dateValue { return }
            try note(String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), 126, in: picker)
            picker.dateValue = limited
            try send(picker)
        }
    }

    private static func shows(_ host: Host, _ view: NSView) -> String {
        switch view {
        case let picker as CivilPicker: picker.observation(fullTime: true)
        case let popup as NSPopUpButton: popup.titleOfSelectedItem ?? "none"
        case let group as RadioGroup: group.selectedButton?.title ?? "none"
        case let segments as NSSegmentedControl: String(segments.selectedSegment)
        case let well as NSColorWell: Host.colorWellText(well.color) ?? "none"
        case let slider as NSSlider: String(slider.integerValue)
        default: "none"
        }
    }

    private static func choose(_ index: Int) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            switch view {
            case let popup as NSPopUpButton:
                popup.selectItem(at: index)
                try check(popup.sendAction(popup.action, to: popup.target), "The pop-up has no target.")
            case let group as RadioGroup: group.buttons[index].performClick(nil)
            case let segments as NSSegmentedControl:
                segments.selectedSegment = index
                try check(segments.sendAction(segments.action, to: segments.target), "The segments have no target.")
            default: throw ItfProblem("Missing choices.")
            }
        }
    }

    private static func color(_ word: String) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            let well = try require(view as? NSColorWell, "Missing colour well.")
            well.color = try require(ColorWords.rgb(word), "Missing colour.")
            try check(well.sendAction(well.action, to: well.target), "The colour well has no target.")
        }
    }

    private static func slide(_ value: Double) -> @MainActor (Host, NSView) throws -> Void {
        { _, view in
            let slider = try require(view as? NSSlider, "Missing slider.")
            slider.doubleValue = value
            try check(slider.sendAction(slider.action, to: slider.target), "The slider has no target.")
        }
    }

    private static func tick(_ host: Host, _ view: NSView) throws {
        let item = try require(host.menuMirror.item(host.node(id)), "Missing menu item.")
        try check(host.menuMirror.choose(item), "The menu item is unavailable.")
    }

    private static let choices: [(String, String)] = [("choices", ChoiceControlsTests.indexed("One", "Two", "Three")), ("value", "0")]

    private static let picks: [(String, Control)] = [
        // Two months on from the last of January, and one that stops at a limit.
        ("dateSteps", Control(name: "ui-date-picker", attr: "value", value: "2026-01-31", attrs: [("value", "2026-01-31"), ("max", "2026-04-15")],
                              acts: [change(.month, by: 1), change(.month, by: 1), change(.day, by: 1), change(.month, by: 1), change(.month, by: 1)], shows: shows)),
        ("dateParts", Control(name: "ui-date-picker", attr: "value", value: "2026-01-31", attrs: [("value", "2026-01-31")],
                              acts: [type(.month, 2), type(.year, 2028), change(.day, by: 1)], shows: shows)),
        ("calendar", Control(name: "ui-date-picker", attr: "value", value: "2026-01-31", attrs: [("style", "calendar"), ("value", "2026-01-31")],
                             acts: [clickDay("2026-02-01"), clickDay("2026-02-08"), clickDay("2026-01-25")], shows: shows)),
        ("timeSteps", Control(name: "ui-time-picker", attr: "value", value: "10:59:00", attrs: [("value", "10:59:00")],
                              acts: [change(.minute, by: 1), change(.hour, by: 1), type(.minute, 5), change(.hour, by: -1)], shows: shows)),
        ("dropdown", Control(name: "ui-dropdown", attr: "value", value: "0", attrs: choices, acts: [choose(1), choose(1), choose(2)], shows: shows)),
        ("radio", Control(name: "ui-radio-group", attr: "value", value: "0", attrs: choices, acts: [choose(1), choose(2), choose(0)], shows: shows)),
        ("segmented", Control(name: "ui-segmented", attr: "value", value: "0", attrs: choices, acts: [choose(1), choose(1), choose(2)], shows: shows)),
        ("colour", Control(name: "ui-color-well", attr: "value", value: "ff0000", attrs: [("value", "ff0000")],
                           acts: [color("00ff00"), color("0000ff")], shows: shows)),
        ("slider", Control(name: "ui-slider", attr: "value", value: "10", attrs: [("value", "10")], acts: [slide(20), slide(30)], event: "input", shows: shows)),
        ("sliderKeys", Control(name: "ui-slider", attr: "value", value: "10", attrs: [("value", "10")],
                               acts: [slide(20), arrow(up: true), slide(40), arrow(up: false)], event: "input", shows: shows)),
        ("sliderSteps", Control(name: "ui-slider", attr: "value", value: "3", attrs: [("value", "3"), ("range", "0 5")],
                                acts: [up, up, up, down, down], event: "input", shows: shows)),
        ("menuItem", Control(name: "ui-menu-item", attr: "checked", value: "false", attrs: [("title", "Bold"), ("checked", "false")],
                             acts: [tick, tick, tick]) { host, _ in host.menuMirror.item(host.node(id)).map { Host.checkWord($0.state) } ?? "none" }),
    ]

    private static let controls: [(String, Control)] = picks + [
        ("checkbox", toggle("ui-checkbox")), ("switch", toggle("ui-switch")), ("disclosure", toggle("ui-disclosure")),
        ("stepper", Control(name: "ui-stepper", attr: "value", value: "7", attrs: stepper, acts: [up, up, up, down], shows: number)),
        ("stepperKeys", Control(name: "ui-stepper", attr: "value", value: "7", attrs: stepper,
                                acts: [down, arrow(up: true), up, arrow(up: true), arrow(up: false), down], shows: number)),
        ("level", Control(name: "ui-level", attr: "value", value: "3", attrs: level, acts: [down, pick(5), up, down], shows: number)),
        ("levelKeys", Control(name: "ui-level", attr: "value", value: "3", attrs: level,
                              acts: [pick(1), arrow(up: true), pick(1), arrow(up: false), up], shows: number)),
    ]

    private static func listen(_ type: String, _ handler: UInt32, kind: UInt8) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, type)
        bytes.append(kind)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    /// Mount the control, and give what it hears to `body`.
    private static func with(_ control: Control, _ answer: Answer,
                             _ body: (Host, NSView, @MainActor () -> [String]) throws -> Void) throws {
        try AlertTests.withHost { host in
            let menu = control.name == "ui-menu-item", flag = control.attr == "checked" && !menu
            var batch: [UInt8] = [0] + AlertTests.elem("ui-text", 1, in: 0)
            if menu { batch += AlertTests.elem("ui-menu-bar", 8, in: 0) + AlertTests.elem("ui-menu", 9, in: 8) + AlertTests.attr("title", "Format", at: 9) }
            batch += AlertTests.elem(control.name, id, in: menu ? 9 : 0)
            for (name, value) in control.attrs { batch += AlertTests.attr(name, value, at: id) }
            host.apply(batch + listen(control.event, 110, kind: flag ? 5 : 0))
            var heard: [String] = []
            AlertTests.answer = { event in
                guard event.handler == 110 else { return [] }
                heard.append(flag ? event.payload == [1] ? "true" : "false" : String(decoding: event.payload, as: UTF8.self))
                return answer.value(heard.count, heard.last!).map { [0] + AlertTests.attr(control.attr, $0, at: id) } ?? []
            }
            try body(host, try require(host.node(menu ? 1 : id).view, "Missing control."), { heard })
        }
    }

    /// A click on the text, whose row is still loading, holds what comes after it.
    private static func behindAGesture(_ host: Host, _ body: () throws -> Void) throws {
        let gesture = try require(host.keepPlace(of: try require(host.node(1).view, "Missing text.")) {}, "The gesture did not wait.")
        // This stands for the request that loads the row. A click on a disclosure
        // runs the main loop, so posted work would be done too early.
        host.pending.begin(.posted)
        try body()
        host.pending.end(.posted)
        host.release(gesture)
        try MainLoop.wait { host.pending.posted == 0 }
    }

    private static func outcome(_ control: Control, _ answer: Answer, waits: Bool) throws -> Outcome {
        var outcome = Outcome()
        try with(control, answer) { host, view, heard in
            @MainActor func takeSteps() throws { for act in control.acts { try act(host, view) } }
            if waits {
                try behindAGesture(host) {
                    try takeSteps()
                    try check(heard().isEmpty, "The app heard \(heard()) before the click.")
                    // The app's own value leaves the edits alone.
                    let before = control.shows(host, view)
                    host.apply([0] + AlertTests.attr(control.attr, control.value, at: id))
                    try check(control.shows(host, view) == before, "A write of the app replaced an edit.")
                }
            } else {
                try takeSteps()
            }
            outcome = Outcome(heard: heard(), shown: control.shows(host, view))
        }
        return outcome
    }

    private static let turns: [Case] = controls.flatMap { name, control in
        Answer.allCases.map { answer in
            Case("WaitingEditsTests.\(name)(\(answer))") {
                let direct = try outcome(control, answer, waits: false), waiting = try outcome(control, answer, waits: true)
                try check(direct.heard.count > 1, "The app heard only \(direct.heard).")
                try check(waiting == direct, "Behind a click: \(waiting). At once: \(direct).")
            }
        }
    }

    private static let whatWaits: [Case] = controls.filter { !$0.0.hasSuffix("Keys") }.map { name, control in
        Case("WaitingEditsTests.showsWhatWaits(\(name))") {
            let accepted = try outcome(control, .accepts, waits: false).shown
            try with(control, .accepts) { host, view, _ in
                try behindAGesture(host) {
                    for act in control.acts { try act(host, view) }
                    try check(control.shows(host, view) == accepted, "It shows \(control.shows(host, view)) while it waits, not \(accepted).")
                }
            }
        }
    }

    /// A tile that scrolls out of sight loses its views.
    private static let outOfSight: [Case] = controls.map { name, control in
        Case("WaitingEditsTests.editsNeedNoView(\(name))") {
            var known: [String] = []
            for leaves in [false, true] {
                try with(control, .accepts) { host, view, heard in
                    guard host.node(id).view != nil else { return }
                    try behindAGesture(host) {
                        try control.acts[0](host, view)
                        if leaves { host.releaseTileViews(host.node(id)) }
                    }
                    if leaves { try check(heard() == known, "The app heard \(heard()) from a control out of sight, not \(known).") } else { known = heard() }
                }
            }
        }
    }

    static let cases: [Case] = turns + whatWaits + outOfSight + [
        Case("WaitingEditsTests.clickTurnsOffWhatTheAppTurnedOn") {
            try with(toggle("ui-checkbox"), .accepts) { host, view, heard in
                try behindAGesture(host) {
                    try click(host, view)
                    host.apply([0] + AlertTests.attr("checked", "true", at: id))
                    try check((view as? NSButton)?.state == .off, "The click that waits isn't shown over the app's value.")
                }
                try check(heard() == ["false"], "The app heard \(heard()).")
            }
        },
        Case("WaitingEditsTests.laterEditsShowAgainAfterAKey") {
            let control = try require(controls.first { $0.0 == "stepper" }?.1, "Missing control.")
            try with(control, .accepts) { host, view, heard in
                // This stands for the requests that load the rows of both gestures.
                host.pending.begin(.posted)
                let text = try require(host.node(1).view, "Missing text.")
                let first = try require(host.keepPlace(of: text) {}, "The gesture did not wait.")
                let seen = Seen()
                try check(host.keepKey(named: "keydown", in: host.primaryWindow) { seen.text = number(host, view) }, "The key did not wait.")
                try arrow(up: false)(host, view)
                let second = try require(host.keepPlace(of: text) {}, "The second gesture did not wait.")
                up(host, view)
                up(host, view)
                host.release(first)
                try MainLoop.wait { !heard().isEmpty }
                try check(seen.text == "7", "The first key sees \(seen.text), and the app has 7.")
                try check(heard() == ["5"] && number(host, view) == "9", "The app heard \(heard()), and the stepper shows \(number(host, view)) after the key.")
                host.pending.end(.posted)
                host.release(second)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(heard() == ["5", "7", "9"] && number(host, view) == "9", "The app heard \(heard()), and the stepper shows \(number(host, view)).")
            }
        },
        // AppKit can send an action while the host applies a batch, such as when
        // a picker loses the focus.
        Case("WaitingEditsTests.editDuringABatch") {
            for (name, asked) in [("dateSteps", "2026-02-28"), ("timeSteps", "11:00:00")] {
                let control = try require(controls.first { $0.0 == name }?.1, "Missing control.")
                try with(control, .accepts) { host, view, heard in
                    host.turnQueue.beginApply()
                    try control.acts[0](host, view)
                    host.turnQueue.endApply()
                    host.post {}
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(heard() == [asked], "The app heard \(heard()) of an edit during a batch, not \(asked).")
                }
            }
        },
    ]
}
