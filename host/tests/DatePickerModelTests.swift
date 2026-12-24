import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum DatePickerModelTests {
    static let model = "date_picker"
    private static let none = -9_999_999

    private static func listen(_ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, id + 100)
        Wire.putStr(&bytes, "change")
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    static let cases: [Case] = [
        Case("DatePickerModelTests.raiseMinAboveValueTest") {
            try withWalk { run in
                try run.step("applyValue", 1)
                try run.step("applyMin", 21243)
                try check(run.shown == 21243 && AlertTests.events.isEmpty, "Raising the minimum did not silently clamp the value.")
            }
        },
        Case("DatePickerModelTests.maxBeforeValueTest") {
            try withWalk { run in
                try run.step("applyMax", -1)
                try run.step("applyValue", 1)
                try check(run.shown == -1 && AlertTests.events.isEmpty, "An earlier maximum did not constrain an incoming value.")
            }
        },
        Case("DatePickerModelTests.minExceedsMaxClampsTest") {
            try withWalk { run in
                try run.step("applyMax", -1)
                try run.step("applyMin", 1)
                try check(run.lower == 1 && run.upper == 1 && run.shown == 1, "The minimum did not win over the maximum.")
            }
        },
        Case("DatePickerModelTests.ignoredPickTest") {
            try withWalk { run in
                try run.step("dateChanged", 21243)
                try check(run.shown == 0 && run.dispatched == 21243, "The control changed before the engine accepted the pick.")
                try run.step("engineIgnores")
                try run.step("dateChanged", 21243)
                try check(run.shown == 0 && AlertTests.events.count == 2, "Ignoring a date suppressed a later attempt to select it.")
            }
        },
        Case("DatePickerModelTests.aClickHearsTheDigitThatAppKitHolds") {
            // A part starts again after the click. AppKit makes the first year that
            // it has of one digit, so the second one changes nothing.
            for (kind, value, part, heard) in [
                ("ui-date-picker", "2026-05-24", 0, ["2026-05-01", "2026-05-02"]),
                ("ui-date-picker", "2026-05-24", 1, ["2026-01-24", "2026-02-24"]),
                ("ui-date-picker", "2026-05-24", 2, ["1583-01-01"]),
                ("ui-time-picker", "09:15:00", 1, ["09:01:00", "09:02:00"]),
            ] {
                try withPicker(kind, value, part: part) { host, picker, press in
                    try press("1")
                    try check(picker.holdsTyped && AlertTests.events.isEmpty, "AppKit told of the first digit.")
                    try click(host)
                    try settle(host)
                    try check(host.primaryWindow.window.firstResponder === picker, "The click took the focus from the picker.")
                    try press("2")
                    try click(host)
                    try settle(host)
                    let seen = AlertTests.events.map { $0.node == 21 ? "click" : String(decoding: $0.payload, as: UTF8.self) }
                    try check(seen == [heard[0], "click"] + heard.dropFirst() + ["click"], "\(kind), part \(part): the app saw \(seen).")
                }
            }
        },
        Case("DatePickerModelTests.twoDigitsAreOneNumber") {
            try withPicker("ui-date-picker", "2026-05-24", part: 0) { host, picker, press in
                try press("1")
                try press("2")
                try click(host)
                try settle(host)
                let seen = AlertTests.events.map { $0.node == 21 ? "click" : String(decoding: $0.payload, as: UTF8.self) }
                try check(!picker.holdsTyped && seen == ["2026-05-12", "click"], "The app saw \(seen).")
            }
        },
        Case("DatePickerModelTests.removedOrDisabledPickerKeepsItsDigit") {
            try withPicker("ui-date-picker", "2026-05-24", part: 0) { host, _, press in
                try press("1")
                host.apply([0] + AlertTests.remove(20))
                try settle(host)
                try check(AlertTests.events.isEmpty && host.lostEdits.map(\.draft.text) == ["2026-05-01"],
                          "The app heard \(AlertTests.events), and \(host.lostEdits.map(\.draft.text)) is kept.")
            }
            try withPicker("ui-date-picker", "2026-05-24", part: 0) { host, _, _ in
                host.apply([0] + AlertTests.remove(20))
                try check(host.lostEdits.isEmpty, "A picker in which nobody typed opened a sheet.")
            }
            try withPicker("ui-date-picker", "2026-05-24", part: 0) { host, _, press in
                try press("1")
                host.apply([0] + AlertTests.attr("enabled", "false", at: 20))
                try settle(host)
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["2026-05-01"], "The app heard \(AlertTests.events).")
            }
        },
        Case("DatePickerModelTests.aNewRegionHearsTheDigitThatAppKitHolds") {
            try withPicker("ui-date-picker", "2026-05-24", part: 0) { host, _, press in
                try press("1")
                NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
                try settle(host)
                try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["2026-05-01"], "The app heard \(AlertTests.events).")
            }
        },
        // AppKit has no use for the key, and the picker shows less than the app's value.
        Case("DatePickerModelTests.removedPickerWithoutAChangeOpensNoSheet") {
            for (kind, value, limit) in [("ui-time-picker", "09:15:30", ""), ("ui-date-picker", "2026-05-24", "2026-06-01")] {
                try withPicker(kind, value, part: 0) { host, _, press in
                    if !limit.isEmpty { host.apply([0] + AlertTests.attr("min", limit, at: 20)) }
                    try press("x")
                    host.apply([0] + AlertTests.remove(20))
                    try settle(host)
                    try check(AlertTests.events.isEmpty && host.lostEdits.isEmpty,
                              "\(kind): \(host.lostEdits.map(\.draft.text)) is kept, although nobody changed it.")
                }
            }
        },
        Case("DatePickerModelTests.seededWalk") { try seededWalk() },
        Case("DatePickerModelTests.civilConversion") { try civilConversion() },
        Case("DatePickerModelTests.nativeActionsAndSpecValidation") { try nativeActionsAndSpecValidation() },
        Case("DatePickerModelTests.invalidDateIsFatal", fatalMessage: "ui-date-picker: invalid value") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + AlertTests.elem("ui-date-picker", 10, in: 0)
                       + AlertTests.attr("value", "2027-02-29", at: 10))
        },
        Case("DatePickerModelTests.invalidTimeIsFatal", fatalMessage: "ui-time-picker: invalid value") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + AlertTests.elem("ui-time-picker", 10, in: 0)
                       + AlertTests.attr("value", "09:15:47.", at: 10))
        },
    ]

    @MainActor
    private final class Walk {
        let host: Host
        let picker: CivilPicker
        var pendingAttrs = false
        var dispatched = none

        init(_ host: Host) throws {
            self.host = host
            host.apply(commandBatch(AlertTests.elem("ui-date-picker", 10, in: 0),
                                    AlertTests.attr("label", "Due date", at: 10), listen(10)))
            picker = try require(host.node(10).view as? CivilPicker, "Missing AppKit date picker.")
        }

        var shown: Int { Int(PickerWire.day(at: picker.dateValue)) }
        var lower: Int { picker.minDate.map({ Int(PickerWire.day(at: $0)) }) ?? Int.min }
        var upper: Int { picker.maxDate.map({ Int(PickerWire.day(at: $0)) }) ?? Int.max }

        func step(_ action: String, _ pick: Int? = nil) throws {
            let before = AlertTests.events.count
            switch action {
            case "init":
                break
            case "applyValue", "applyMin", "applyMax", "engineAccepts":
                let value = try require(action == "engineAccepts" ? dispatched : pick, "Missing incoming picker value.")
                let key = action == "applyMin" ? "min" : action == "applyMax" ? "max" : "value"
                let text = value == none ? "none" : PickerWire.dateText(Int64(value))
                host.apply([0] + AlertTests.attr(key, text, at: 10))
                pendingAttrs = true
                dispatched = none
            case "dateChanged":
                let value = try require(pick, "Missing picked day.")
                picker.dateValue = PickerWire.date(Int64(value))
                try check(picker.sendAction(picker.action, to: picker.target), "The picker lost its target.")
                try check(AlertTests.events.count == before + 1, "A native pick did not dispatch exactly once.")
                let event = try require(AlertTests.events.last, "Missing picker event.")
                try check(event.handler == 110, "Picker called the wrong handler.")
                let day = try require(PickerWire.day(String(decoding: event.payload, as: UTF8.self)), "Invalid event date.")
                dispatched = Int(day)
                pendingAttrs = false
            case "engineIgnores":
                dispatched = none
                pendingAttrs = false
            default:
                throw ItfProblem("Unknown picker action \(action).")
            }
            if action != "dateChanged" {
                try check(AlertTests.events.count == before, "An attribute change dispatched an event.")
            }
        }

        var observed: ItfValue {
            let attrs = host.node(10).attrs
            func number(_ attr: String, fallback: Int) -> ItfValue {
                .int(attrs[attr].flatMap(PickerWire.day).map(Int.init) ?? fallback)
            }
            return .record([
                "valueAttr": number("value", fallback: 0),
                "minAttr": number("min", fallback: none),
                "maxAttr": number("max", fallback: none),
                "pickerDate": .int(shown),
                "pickerMin": .int(lower),
                "pickerMax": .int(upper),
                "pendingAttrs": .bool(pendingAttrs),
                "dispatched": .int(dispatched),
            ])
        }
    }

    /// A picker that has the keys, with one of its parts selected, and a button.
    private static func withPicker(_ kind: String, _ value: String, part: Int,
                                   _ run: (Host, CivilPicker, (String) throws -> Void) throws -> Void) throws {
        try AlertTests.withHost { host in
            host.primaryWindow.sheetPresenter = QueuedSheets()
            AlertTests.answer = { event in
                guard event.node == 20 else { return [] }
                return [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: 20)
            }
            defer { AlertTests.answer = nil }
            var batch: [UInt8] = [0] + AlertTests.elem(kind, 20, in: 0)
            batch += AlertTests.attr("value", value, at: 20) + listen(20)
            batch += AlertTests.elem("ui-button", 21, in: 0) + InputOrderTests.listen("click", at: 21)
            host.apply(batch)
            let picker = try require(host.node(20).view as? CivilPicker, "Missing picker."), window = host.primaryWindow.window
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try check(window.makeFirstResponder(picker), "The picker took no focus.")
            @MainActor func press(_ text: String) throws {
                let isArrow = text == "right"
                let characters = isArrow ? String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!) : text
                let flags: NSEvent.ModifierFlags = isArrow ? [.function, .numericPad] : []
                let codes: [String: UInt16] = ["right": 124, "1": 18, "2": 19, "x": 7]
                let code = try require(codes[text], "No key for \(text).")
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                picker.keyDown(with: try require(event, "No key."))
            }
            for _ in 0..<part { try press("right") }
            try run(host, picker, press)
        }
    }

    private static func click(_ host: Host) throws {
        let button = try require(host.node(21).view as? NSButton, "Missing button.")
        try check(button.sendAction(button.action, to: button.target), "The button sent no action.")
    }

    private static func settle(_ host: Host) throws { try MainLoop.wait { host.pending.posted == 0 } }

    private static func withWalk(_ use: (Walk) throws -> Void) throws {
        try AlertTests.withHost { host in try use(Walk(host)) }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try withWalk { run in
            for index in trace.states.indices {
                var expected = String(describing: trace.states[index])
                do {
                    let step = try trace.state(at: index)
                    guard case .record(let envelope) = step.values, let wanted = envelope["state"] else {
                        throw ItfProblem("Missing date picker state.")
                    }
                    expected = wanted.description
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected,
                                                   observed: run.observed, stopped: true).description))
                    try run.step(step.action, step.picks["picked"]?.int)
                    try check(run.observed == wanted, "Picker state differs after \(step.action).")
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index,
                                        problem: String(describing: error), expected: expected, observed: run.observed)
                }
            }
        }
        return trace.states.count - 1
    }

    private static func seededWalk() throws {
        try withWalk { run in
            var seed: UInt64 = 106
            var value = 0
            var min = Int(PickerWire.firstDay)
            var max = Int(PickerWire.lastDay)
            for _ in 0..<600 {
                seed = seed &* 6364136223846793005 &+ 1
                let pick = Int(seed >> 16) % 3_400_000 - 160_000
                let clamped = Swift.min(Int(PickerWire.lastDay), Swift.max(Int(PickerWire.firstDay), pick))
                let action = Int(seed >> 32) % 4
                switch action {
                case 0: value = pick; try run.step("applyValue", pick)
                case 1: min = clamped; try run.step("applyMin", pick)
                case 2: max = clamped; try run.step("applyMax", pick)
                default:
                    try run.step("dateChanged", pick)
                    try check(run.dispatched == Swift.min(Swift.max(min, max), Swift.max(min, pick)), "Dispatch escaped the current limits.")
                    if seed & 1 == 0 {
                        value = run.dispatched
                        try run.step("engineAccepts")
                    } else {
                        try run.step("engineIgnores")
                    }
                }
                try check(run.lower == min && run.upper == Swift.max(min, max) &&
                          run.shown == Swift.min(Swift.max(min, max), Swift.max(min, value)), "The native date differs from the engine's clamped value.")
            }
        }
    }

    private static func civilConversion() throws {
        let references: [(String, Int64)] = [
            ("1583-01-01", -141349), ("1900-03-01", -25508), ("1969-12-31", -1),
            ("1970-01-01", 0), ("2000-02-29", 11016), ("2028-02-29", 21243), ("9999-12-31", 2932896),
        ]
        for (text, day) in references {
            try check(PickerWire.day(text) == day && PickerWire.dateText(day) == text, "Incorrect civil reference day \(text).")
        }
        // The calendar repeats every 400 years, which are 146,097 days. Read each
        // day of one period, and a few of every year up to the last.
        let period = PickerWire.firstDay...(PickerWire.firstDay + 146_096)
        let later = stride(from: PickerWire.lastDay, to: period.upperBound, by: -97)
        for day in Array(period) + Array(later) {
            let (y, m, d) = PickerWire.civilFromDays(day)
            if PickerWire.daysFromCivil(y, m, d) != day { throw ItfProblem("Civil conversion failed at day \(day).") }
        }
        let malformed = ["2027-02-29", "1900-02-29", "2000-00-20", "2028-02-00", "2028-2-29", "2028-02-29 ",
                         "10000-01-01", "+012345-01-01", "-0000-01-01", "٢٠٢٨-02-29"]
        try check(malformed.allSatisfy { PickerWire.day($0) == nil }, "An invalid date reached the calendar.")
        try check(PickerWire.day("-0005-03-01") != nil && PickerWire.day("+10000-01-01") != nil, "Valid expanded years were rejected.")
        try check(PickerWire.day(at: Date(timeIntervalSince1970: -0.25)) == -1, "A pre-1970 edit rounded toward zero.")
    }

    private static func nativeActionsAndSpecValidation() throws {
        try withWalk { run in
            let host = run.host
            for (text, wanted) in [("1200-01-01", "1583-01-01"), ("-0005-03-01", "1583-01-01"), ("+10000-01-01", "9999-12-31")] {
                host.apply([0] + AlertTests.attr("value", text, at: 10))
                try check(run.picker.observation() == wanted, "The picker did not display the nearest supported date.")
            }
            try run.step("applyValue", 0)
            run.picker.dateValue = Date(timeIntervalSince1970: -57.5)
            try check(run.picker.sendAction(run.picker.action, to: run.picker.target), "The picker lost its target.")
            try check(AlertTests.events.last?.payload == Array("1969-12-31".utf8) && run.shown == 0, "A native pre-epoch edit used the wrong day.")
            let locator = ["1", "date-picker", "Due date"]
            for verb in ["set-date", "observe-date"] {
                guard case .failed = host.perform(.init(k: 1, verb: verb, fields: locator + ["2027-02-29"])) else {
                    throw ItfProblem("The spec driver accepted an impossible date.")
                }
            }
            host.apply([0] + AlertTests.attr("enabled", "false", at: 10))
            let count = AlertTests.events.count
            guard case .failed = host.perform(.init(k: 1, verb: "set-date", fields: locator + ["2028-02-29"])) else {
                throw ItfProblem("The spec driver edited a disabled picker.")
            }
            try check(AlertTests.events.count == count, "Invalid or disabled edits reached Roc.")
            // Use AppKit's date value and target-action under another calendar,
            // with an ordinary DST gap in the process's default zone.
            let savedZone = NSTimeZone.default
            NSTimeZone.default = try require(TimeZone(identifier: "America/Los_Angeles"), "Time zone missing.")
            defer { NSTimeZone.default = savedZone }
            host.apply([0] + AlertTests.elem("ui-time-picker", 20, in: 0)
                       + AlertTests.attr("value", "09:15:47.123456", at: 20) + listen(20))
            let time = try require(host.node(20).view as? CivilPicker, "Missing native time picker.")
            time.locale = Locale(identifier: "th_TH")
            time.calendar = Calendar(identifier: .buddhist)
            NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
            try check(time.locale?.identifier == Region.locale.identifier && time.calendar?.identifier == Region.locale.calendar.identifier, "A picker kept its region when the user's changed.")
            time.calendar = Calendar(identifier: .buddhist)
            run.picker.calendar = Calendar(identifier: .japanese)
            try check(time.timeZone?.secondsFromGMT() == 0 && run.picker.timeZone?.secondsFromGMT() == 0, "A picker followed the process time zone.")
            try check(time.observation() == "09:15", "Minutes showed hidden seconds.")
            try check(time.enter("02:30:19.9"), "The DST-gap time was refused.")
            _ = time.sendAction(time.action, to: time.target)
            try check(AlertTests.events.last?.payload == Array("02:30:00".utf8)
                      && time.observation() == "09:15", "A minute pick lost its civil time or failed to restore the model.")
            host.apply([0] + AlertTests.attr("precision", "seconds", at: 20))
            try check(time.observation() == "09:15:47", "Second precision kept a fraction or lost whole seconds.")
            try check(time.enter("23:59:59.00001"), "A fractional time could not be set.")
            _ = time.sendAction(time.action, to: time.target)
            try check(AlertTests.events.last?.payload == Array("23:59:59".utf8), "Second precision did not deliver whole seconds.")
        }
    }
}
