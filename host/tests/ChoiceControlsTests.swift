import AppKit

@MainActor
enum ChoiceControlsTests {
    private static var events: [QueuedEvent] = []

    static let cases = [
        Case("ChoiceControlsTests.popupUsesLabelAndRestoresIndex") {
            try withControl("dropdown", listens: "change") { host, node in
                let popup = try require(node.view as? NSPopUpButton, "Expected a native pop-up.")
                host.setAttr(node, "value", "1")
                host.setAttr(node, "choices", "Same\nSame\nOther")
                try check(popup.itemTitles == ["Same", "Same", "Other"] && popup.indexOfSelectedItem == 1,
                          "The pop-up should keep duplicate menu items and select the second by index.")
                try check(host.primaryWindow.form(node).0 == #"dropdown "Same" :items ("Same" "Same" "Other")"#,
                          "The pop-up dump should print labels.")
                let accessibility = try AccessibilityProbe.element(popup).get()
                try check(accessibility.hasPrefix(#"(pop-up-button :value "Same""#),
                          "Accessibility should report the pop-up role and selected label. \(accessibility)")

                host.setAttr(node, "value", "0")
                let menu = try require(popup.menu, "Expected the pop-up's native menu.")
                try check(menu.items.map(AccessibilityProbe.name) == ["Same", "Same", "Other"],
                          "Accessibility should use the labels for both duplicate menu items.")
                menu.performActionForItem(at: 1)
                try check(popup.indexOfSelectedItem == 0, "The pop-up should restore the engine's first item.")
                try check(events == [event("1")], "The native action should deliver the second item index.")

                host.setAttr(node, "value", "2")
                try choose(host, ["Same"])
                try check(popup.indexOfSelectedItem == 2, "The spec should leave the engine's selection in place.")
                try check(events == [event("1"), event("0")], "A label-based spec should choose the first matching item.")

                host.setAttr(node, "value", "none")
                try check(popup.indexOfSelectedItem == -1 && host.shown(node).isEmpty, "An unmatched key should clear the pop-up.")
                let cleared = try AccessibilityProbe.element(popup).get()
                try check(cleared.hasPrefix("(pop-up-button") && !cleared.contains(":value"),
                          "A cleared pop-up should expose no selected value. \(cleared)")
                _ = popup.sendAction(popup.action, to: popup.target)
                host.setAttr(node, "value", "100")
                try check(popup.indexOfSelectedItem == -1 && events.count == 2,
                          "Out-of-bounds and absent selections should stay clear without dispatching.")
            }
        },
        Case("ChoiceControlsTests.segmentedUsesLabelAndRestoresIndex") {
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                host.setAttr(node, "choices", "Same\nSame\nOther")
                host.setAttr(node, "value", "2")
                try check(host.primaryWindow.form(node).0 == #"segmented :items ("Same" "Same" "Other") :selected "Other""#,
                          "The segmented dump should print labels.")
                try check(host.shown(node) == "Other", "The driver should report the selected label.")
                host.setAttr(node, "value", "1")
                let accessibility = try AccessibilityProbe.window(host.primaryWindow.window)
                let buttons = accessibility.map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { $0.hasPrefix("(radio-button ") }
                try check(accessibility.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("(radio-group") }),
                          "Accessibility should expose the segmented control as a radio group. \(accessibility)")
                let states = [#"(radio-button "Same" :value 0"#, #"(radio-button "Same" :value 1"#, #"(radio-button "Other" :value 0"#]
                try check(buttons.count == states.count && zip(buttons, states).allSatisfy { $0.hasPrefix($1) },
                          "Accessibility should expose each segment label and the second duplicate as selected. \(buttons)")
                host.setAttr(node, "value", "2")

                control.selectedSegment = 1
                try check(control.sendAction(control.action, to: control.target), "The segment should send a native action.")
                try choose(host, ["1", "segmented#", "1", "Same"], located: true)
                try check(control.selectedSegment == 2 && events == [event("1"), event("0")],
                          "Segment actions should dispatch indices and restore the engine's selection.")

                host.setAttr(node, "choices", "Replacement")
                try check(control.selectedSegment == -1 && host.shown(node).isEmpty, "Shrinking choices should clear an out-of-range selection.")
                host.setAttr(node, "value", "0")
                host.setAttr(node, "value", "none")
                _ = control.sendAction(control.action, to: control.target)
                try check(control.selectedSegment == -1 && events.count == 2, "An unmatched key should clear the segment without dispatching.")
            }
        },
        Case("ChoiceControlsTests.absentChoicesAndBlankLabels") {
            try withControl("dropdown", listens: "change") { host, node in
                let popup = try require(node.view as? NSPopUpButton, "Expected a native pop-up.")
                host.setAttr(node, "value", "0")
                try check(popup.numberOfItems == 0 && popup.indexOfSelectedItem == -1, "Absent choices should leave the pop-up empty.")
                host.setAttr(node, "choices", "")
                try check(popup.itemTitles == [""] && popup.indexOfSelectedItem == 0, "A present empty string should create one blank item.")
                try choose(host, [""])
                try check(events == [event("0")], "The driver should be able to choose a blank label.")
                host.setAttr(node, "choices", nil)
                try check(popup.numberOfItems == 0 && popup.indexOfSelectedItem == -1 && events.count == 1,
                          "Removing choices should clear the pop-up without echoing a change.")
            }
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                try check(control.segmentCount == 0, "Absent choices should leave the segmented control empty.")
                host.setAttr(node, "choices", "")
                host.setAttr(node, "value", "0")
                try check(control.segmentCount == 1 && control.label(forSegment: 0) == "" && control.selectedSegment == 0,
                          "A present empty string should create one blank segment.")
                host.setAttr(node, "choices", "\nNamed\n")
                try check(control.segmentCount == 3 && control.label(forSegment: 2) == "" && events.isEmpty,
                          "Multiple choices should retain empty labels and apply without echoing a change.")
            }
        },
        Case("ChoiceControlsTests.sliderRoundsAndClampsWholeNumbers") {
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? NSSlider, "Expected a native slider.")
                host.setAttr(node, "value", "27")
                host.setAttr(node, "min", "120")
                try check(slider.minValue == 120 && slider.maxValue == 120 && slider.doubleValue == 120,
                          "An inverted range should collapse to its minimum while attributes arrive.")
                host.setAttr(node, "max", "100")
                try slide(slider, to: 130)
                try check(events == [event("120")], "The inverted range should only send its minimum.")

                host.setAttr(node, "min", String(Int64.min))
                host.setAttr(node, "max", String(Int64.max))
                try check(slider.doubleValue == 27 && events.count == 1, "Applying expanded bounds should restore the engine value without echoing it.")
                try slide(slider, to: Double(Int64.min))
                try slide(slider, to: Double(Int64.max))
                try slide(slider, to: -1.5)
                try slide(slider, to: 1.5)
                try check(events == [event("120"), event(String(Int64.min)), event(String(Int64.max)), event("-2"), event("2")],
                          "The action should send both I64 extrema and round fractional input.")

                let lower = Int64.min + 1
                let upper = Int64.max - 1
                host.setAttr(node, "min", String(lower))
                host.setAttr(node, "max", String(upper))
                try slide(slider, to: Double(lower))
                try slide(slider, to: Double(upper))
                try check(events.suffix(2) == [event(String(lower)), event(String(upper))],
                          "The action should preserve exact wire bounds when Double rounds them outward.")

                let narrowLower: Int64 = 9_007_199_254_740_992
                let narrowUpper = narrowLower + 1
                host.setAttr(node, "min", String(narrowLower))
                host.setAttr(node, "max", String(narrowUpper))
                host.setAttr(node, "value", String(narrowUpper))
                try slide(slider, to: Double(narrowUpper))
                try check(events.last == event(String(narrowUpper)), "A range that rounds to one native value should preserve the controlled value.")
            }
        },
        Case("ChoiceControlsTests.nativeKeyboardChangesSegmentAndSlider") {
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                host.setAttr(node, "choices", "First\nSecond\nThird")
                host.setAttr(node, "value", "1")
                try focus(control, in: host)
                try key("\u{F703}", code: 124, in: host)
                try check(events.isEmpty && control.selectedSegment == 1, "Right Arrow should move focus without selecting a segment.")
                try key(" ", code: 49, in: host)
                try check(events == [event("2")] && control.selectedSegment == 1,
                          "Space should dispatch the focused segment and restore the engine's selection.")
            }
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? NSSlider, "Expected a native slider.")
                host.setAttr(node, "value", "40")
                let accessibility = try AccessibilityProbe.element(slider).get()
                try check(accessibility.hasPrefix("(slider :value 40"),
                          "Accessibility should expose the native slider's numeric value. \(accessibility)")
                try focus(slider, in: host)
                try key("\u{F703}", code: 124, in: host)
                let increased = try require(events.last, "Right Arrow should send a slider action.")
                let number = Int64(String(decoding: increased.payload, as: UTF8.self))
                try check(events.count == 1 && (number ?? 0) > 40, "Right Arrow should dispatch a higher whole value.")
                try key("\u{F702}", code: 123, in: host)
                try check(events.count == 2 && events.last == event("40"), "Left Arrow should dispatch the preceding whole value.")
            }
        },
    ]

    private static func withControl(_ name: String, listens: String, _ body: (Host, Node) throws -> Void) throws {
        var batch: [UInt8] = [0, 8]
        for id: UInt32 in [1, 0, 0] { Wire.putU32(&batch, id) }
        batch.append(0)
        Wire.putStr(&batch, "")
        Wire.putStr(&batch, "ui-\(name)")
        batch += [0, 11]
        Wire.putU32(&batch, 1)
        Wire.putU32(&batch, 11)
        Wire.putStr(&batch, listens)
        batch.append(0)
        Wire.putU32(&batch, 0)

        var stub = HostSplitTests.mountStub(batch: batch)
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                ChoiceControlsTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        defer {
            stub.keys.releaseBytes()
            stub.`init`.cmds.releaseBytes()
            events.removeAll()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.start()
        try body(host, host.node(1))
    }

    private static func event(_ text: String) -> QueuedEvent {
        QueuedEvent(node: 1, handler: 11, payload: Array(text.utf8))
    }

    private static func choose(_ host: Host, _ fields: [String], located: Bool = false) throws {
        let step = SpecSteps.Line(k: 1, verb: located ? "choose-at" : "choose", fields: fields)
        guard case .next = host.perform(step) else { throw ItfProblem("The spec choose step failed.") }
    }

    private static func slide(_ slider: NSSlider, to value: Double) throws {
        slider.doubleValue = value
        try check(slider.sendAction(slider.action, to: slider.target), "The slider should send a native action.")
    }

    private static func focus(_ control: NSControl, in host: Host) throws {
        let window = host.primaryWindow.window
        try check(window.makeFirstResponder(control) && window.firstResponder === control,
                  "The mounted native control should accept keyboard focus.")
    }

    private static func key(_ characters: String, code: UInt16, in host: Host) throws {
        let owner = host.primaryWindow
        let window = owner.window
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                                    "Could not create a keyboard event.")
            if !host.key(event, in: owner) { window.sendEvent(event) }
        }
    }
}
