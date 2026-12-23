import AppKit
@testable import HostCore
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
        let shows: @MainActor (NSView) -> String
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
            if !host.keepKey(pressed: true, in: host.primaryWindow, give: { view.keyDown(with: event) }) { view.keyDown(with: event) }
        }
    }

    private static func toggle(_ name: String) -> Control {
        Control(name: name, attr: "checked", value: "false", acts: [click, click, click]) { view in
            switch view {
            case let toggle as NSSwitch: Host.checkWord(toggle.state)
            case let button as NSButton: Host.checkWord(button.state)
            default: "none"
            }
        }
    }

    /// A step reaches the limit, which an app that refuses it never has.
    private static let stepper: [(String, String)] = [("value", "7"), ("max", "10"), ("step", "2")]
    private static let level: [(String, String)] = [("value", "3"), ("max", "5"), ("editable", "true"), ("style", "rating")]

    private static func number(_ view: NSView) -> String {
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

    private static let controls: [(String, Control)] = [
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
            let flag = control.attr == "checked"
            var batch: [UInt8] = [0] + AlertTests.elem("ui-text", 1, in: 0) + AlertTests.elem(control.name, id, in: 0)
            for (name, value) in control.attrs { batch += AlertTests.attr(name, value, at: id) }
            host.apply(batch + listen("change", 110, kind: flag ? 5 : 0))
            var heard: [String] = []
            AlertTests.answer = { event in
                guard event.handler == 110 else { return [] }
                heard.append(flag ? event.payload == [1] ? "true" : "false" : String(decoding: event.payload, as: UTF8.self))
                return answer.value(heard.count, heard.last!).map { [0] + AlertTests.attr(control.attr, $0, at: id) } ?? []
            }
            try body(host, try require(host.node(id).view, "Missing control."), { heard })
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
                    let before = control.shows(view)
                    host.apply([0] + AlertTests.attr(control.attr, control.value, at: id))
                    try check(control.shows(view) == before, "A write of the app replaced an edit.")
                }
            } else {
                try takeSteps()
            }
            outcome = Outcome(heard: heard(), shown: control.shows(view))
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
                    try check(control.shows(view) == accepted, "It shows \(control.shows(view)) while it waits, not \(accepted).")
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
                try check(host.keepKey(pressed: true, in: host.primaryWindow) { seen.text = number(view) }, "The key did not wait.")
                try arrow(up: false)(host, view)
                let second = try require(host.keepPlace(of: text) {}, "The second gesture did not wait.")
                up(host, view)
                up(host, view)
                host.release(first)
                try MainLoop.wait { !heard().isEmpty }
                try check(seen.text == "7", "The first key sees \(seen.text), and the app has 7.")
                try check(heard() == ["5"] && number(view) == "9", "The app heard \(heard()), and the stepper shows \(number(view)) after the key.")
                host.pending.end(.posted)
                host.release(second)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(heard() == ["5", "7", "9"] && number(view) == "9", "The app heard \(heard()), and the stepper shows \(number(view)).")
            }
        },
    ]
}
