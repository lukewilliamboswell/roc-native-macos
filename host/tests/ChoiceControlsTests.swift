import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum ChoiceControlsTests {
    private static var events: [QueuedEvent] = []
    private static var answers: (@MainActor () -> Void)?

    static let cases: [Case] = [
        Case("ChoiceControlsTests.hiddenChoiceTrackingKeepsOnlyAcceptedInput") {
            for name in ["segmented", "dropdown"] {
                try withControl(name, listens: "change", retained: true) { host, node in
                    let control = try require(node.view as? any ChoiceControl, "Missing native choices.")
                    let native = try require(node.view as? NSControl, "Missing native control.")
                    let action = try require(native.action, "Missing native action.")
                    @MainActor func pick(_ index: Int) {
                        control.choose(index)
                        NSApp.sendAction(action, to: native.target, from: native)
                    }
                    @MainActor func visibility(_ word: String) { host.apply([0] + AlertTests.attr("visibility", word, at: 2)) }
                    host.setAttr(node, "choices", indexed("First", "Second", "Third"))
                    host.setAttr(node, "value", "0")
                    // Keep the earlier gesture waiting even while the menu-close post runs.
                    host.requests.begin(901, kind: 0, handler: nil, allowsUpdates: false)
                    let loads = Set(host.requests.open(since: 0))
                    host.loads[1] = loads
                    let waiting = try require(host.keepPlace(of: native) {}, "The earlier gesture did not wait.")
                    pick(1)
                    try check(host.waits(node) && events.isEmpty, "The accepted choice did not wait.")
                    @MainActor func hideAndReturn() {
                        visibility("hidden")
                        pick(2)
                        visibility("visible")
                        pick(2)
                    }
                    if let popup = native as? Popup {
                        let menu = try require(popup.menu, "Missing popup menu.")
                        popup.menuWillOpen(menu)
                        // The close callback can precede AppKit's final action.
                        popup.menuDidClose(menu)
                        hideAndReturn()
                    } else {
                        control.whileChoosing { hideAndReturn() }
                    }
                    try MainLoop.wait { !control.choosing.isActive }
                    try check(control.chosenIndex == 1 && host.waits(node) && events.isEmpty,
                              "The interrupted \(name) did not restore the accepted pending choice.")
                    for request in loads { host.requests.finish(request) }
                    host.release(waiting)
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(events == [event("1")], "Hiding dropped an accepted choice or let the interrupted choice through.")
                    pick(2)
                    try check(events == [event("1"), event("2")], "A fresh choice after reveal was refused.")
                }
            }
        },
        Case("ChoiceControlsTests.ineligibleNumberCallbacks") {
            try withControl("level", listens: "change") { host, node in
                let level = try require(node.view as? InputLevelIndicator, "Missing level.")
                host.setAttr(node, "value", "5")
                for disabled in [false, true] {
                    host.setAttr(node, "editable", disabled ? "" : nil)
                    host.setAttr(node, "enabled", disabled ? "false" : nil)
                    level.doubleValue = 7
                    try check(level.sendAction(level.action, to: level.target), "The ineligible level callback did not reach its handler.")
                    try check(level.doubleValue == 5 && events.isEmpty, "The ineligible level callback changed its value or sent an event.")
                }
                host.setAttr(node, "enabled", nil)
                host.setAttr(node, "editable", "")
                level.doubleValue = 7
                try check(level.sendAction(level.action, to: level.target), "The eligible level callback did not reach its handler.")
                try check(level.doubleValue == 5 && events == [event("7")], "The eligible level callback did not deliver its event.")
            }
            try withControl("stepper", listens: "change") { host, node in
                let stepper = try require(node.view as? InputStepper, "Missing stepper.")
                host.setAttr(node, "value", "5")
                host.setAttr(node, "enabled", "false")
                stepper.doubleValue = 1
                try check(stepper.sendAction(stepper.action, to: stepper.target), "The disabled stepper callback did not reach its handler.")
                try check(stepper.doubleValue == 0 && events.isEmpty, "The disabled stepper callback changed its value or sent an event.")
                host.setAttr(node, "enabled", nil)
                stepper.doubleValue = 1
                try check(stepper.sendAction(stepper.action, to: stepper.target), "The enabled stepper callback did not reach its handler.")
                try check(stepper.doubleValue == 0 && events == [event("6")], "The enabled stepper callback did not deliver its event.")
            }
        },
        Case("ChoiceControlsTests.hiddenNumberActionsDoNotChangeTheControl") {
            for name in ["slider", "stepper", "level"] {
                try withControl(name, listens: name == "slider" ? "input" : "change", retained: true) { host, node in
                    host.setAttr(node, "value", "10")
                    if name == "level" { host.setAttr(node, "editable", "") }
                    let control = try require(node.view as? NSControl, "Missing number control.")
                    let initial = control.doubleValue
                    host.apply([0] + AlertTests.attr("visibility", "hidden", at: 2))
                    try check(!control.accessibilityPerformIncrement() && !control.accessibilityPerformDecrement(),
                              "\(name) responded to hidden increments or decrements.")
                    control.setAccessibilityValue(NSNumber(value: 20))
                    try check(control.doubleValue == initial && events.isEmpty, "\(name) accepted a hidden accessibility value.")
                    let action = try require(control.action, "Missing number action.")
                    control.doubleValue = name == "stepper" ? 1 : 20
                    NSApp.sendAction(action, to: control.target, from: control)
                    try check(control.doubleValue == initial && events.isEmpty, "\(name) accepted a direct native action while hidden.")
                    host.apply([0] + AlertTests.attr("visibility", "visible", at: 2))
                    try check(control.accessibilityPerformIncrement() && events.count == 1, "\(name) refused a new visible increment.")
                }
            }
        },
        Case("ChoiceControlsTests.hidingInterruptsSliderTrackingAcrossReveal") {
            try withControl("slider", listens: "input", retained: true) { host, node in
                let slider = try require(node.view as? InputSlider, "Expected a native slider.")
                host.setAttr(node, "value", "10")
                let press = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                            windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                            eventNumber: 1, clickCount: 1, pressure: 1), "Missing press.")
                try slider.trackingPress(press) {
                    try slide(slider, to: 80)
                    host.apply([0] + AlertTests.attr("visibility", "hidden", at: 2))
                    try check(slider.doubleValue == 10, "Hiding left the interrupted thumb ahead of the app's value.")
                    host.apply([0] + AlertTests.attr("visibility", "visible", at: 2))
                    try slide(slider, to: 40)
                    try check(events == [event("80")] && slider.doubleValue == 10, "An interrupted drag went on after reveal.")
                }
                try slide(slider, to: 20)
                try check(events == [event("80"), event("20")], "Releasing the old drag did not allow a new one.")
            }
        },
        Case("ChoiceControlsTests.radioRestoresIndexAndAppliesGroupAttributes") {
            try withControl("radio-group", listens: "change") { host, node in
                let group = try require(node.view as? RadioGroup, "Expected a native radio group.")
                host.setAttr(node, "label", "Method")
                host.setAttr(node, "direction", "horizontal")
                host.setAttr(node, "size", "small")
                host.setAttr(node, "value", "1")
                host.setAttr(node, "choices", indexed("Same", "Same", "Last"))
                try check(!group.vertical && group.buttons.map(\.controlSize) == [.small, .small, .small],
                          "Radio buttons should inherit layout and size even when choices arrive last.")
                try check(group.buttons.map(\.state) == [.off, .on, .off], "The second duplicate should be selected.")
                let accessibility = try AccessibilityProbe.element(group).get()
                try check(accessibility == #"(radio-group "Method")"#, "The radio group should expose its native name. \(accessibility)")
                let roles = (group.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityRole()?.rawValue }
                try check(roles == Array(repeating: "AXRadioButton", count: 3),
                          "The group should directly expose all three native radio buttons.")
                group.buttons[2].performClick(nil)
                try check(group.buttons.map(\.state) == [.off, .on, .off] && events == [event("2")],
                          "A radio click should send its key and restore the engine's selection.")
                host.setAttr(node, "enabled", "false")
                try check(group.buttons.allSatisfy { !$0.isEnabled }, "Disabling the radio group should disable every button.")
                group.buttons[0].performClick(nil)
                try check(events == [event("2")], "A disabled button should send no event.")
                host.setAttr(node, "value", "99")
                try check(group.selectedButton == nil, "An unknown key should clear the selection.")
                host.setAttr(node, "choices", nil)
                try check(group.buttons.isEmpty && group.subviews.isEmpty, "Removing choices should remove every native button.")
            }
        },
        Case("ChoiceControlsTests.checkboxRestoresMixedAndRequestsBoolean") {
            try withControl("checkbox", listens: "change", kind: 5) { host, node in
                let button = try require(node.view as? NSButton, "Expected a native checkbox.")
                host.setAttr(node, "checked", "mixed")
                try check(button.allowsMixedState && button.state == .mixed, "The native checkbox should show mixed.")
                button.state = .off
                try check(button.sendAction(button.action, to: button.target), "The checkbox should send its action.")
                try check(button.state == .mixed && events.map(\.payload) == [[1]],
                          "The checkbox should restore mixed and request true regardless of AppKit's transition.")
                host.setAttr(node, "checked", "true")
                button.performClick(nil)
                try check(!button.allowsMixedState && button.state == .on && events.map(\.payload) == [[1], [0]],
                          "The checkbox should restore checked and request false.")
            }
        },
        Case("ChoiceControlsTests.hiddenSwitchRejectsNewActionsButKeepsItsWaitingEdit") {
            try withControl("switch", listens: "change", kind: 5, retained: true) { host, node in
                let toggle = try require(node.view as? NSSwitch, "Expected a native switch.")
                let handler = try require(toggle.target as? SwitchKind, "Missing switch action target.")
                host.setAttr(node, "checked", "false")
                let waiting = try require(host.keepPlace(of: toggle) {}, "The earlier gesture did not wait.")
                toggle.state = .on
                handler.switched(toggle)
                try check(host.waits(node) && toggle.state == .on && events.isEmpty, "The visible edit did not wait.")

                host.apply([0] + AlertTests.attr("visibility", "hidden", at: 2))
                toggle.state = .off
                handler.switched(toggle)
                try check(toggle.state == .on && events.isEmpty, "The hidden callback replaced the displayed pending value.")
                host.release(waiting)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(events.map(\.payload) == [[1]], "Hiding dropped the accepted edit or queued the refused one.")

                host.apply([0] + AlertTests.attr("visibility", "visible", at: 2))
                host.setAttr(node, "checked", "true")
                toggle.state = .off
                handler.switched(toggle)
                try check(events.map(\.payload) == [[1], [0]] && toggle.state == .on, "A fresh visible action did not recover.")
            }
        },
        Case("ChoiceControlsTests.switchRestoresEngineState") {
            try withControl("switch", listens: "change", kind: 5) { host, node in
                let toggle = try require(node.view as? NSSwitch, "Expected a native switch.")
                host.setAttr(node, "checked", "false")
                toggle.state = .on
                try check(toggle.sendAction(toggle.action, to: toggle.target), "The switch should send its native action.")
                try check(toggle.state == .off && events.map(\.payload) == [[1]],
                          "The switch should dispatch its next state and restore its engine state.")
                host.setAttr(node, "checked", "true")
                toggle.state = .off
                try check(toggle.sendAction(toggle.action, to: toggle.target), "The switch should send its native action.")
                try check(toggle.state == .on && events.map(\.payload) == [[1], [0]],
                          "The switch should restore its checked value and dispatch false.")
            }
        },
        Case("ChoiceControlsTests.popupUsesLabelAndRestoresIndex") {
            try withControl("dropdown", listens: "change") { host, node in
                let popup = try require(node.view as? NSPopUpButton, "Expected a native pop-up.")
                host.setAttr(node, "value", "1")
                host.setAttr(node, "choices", indexed("Same", "Same", "Other"))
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
                // To read the items, AppKit opens and closes the menu.
                try MainLoop.wait { host.pending.posted == 0 }
                menu.performActionForItem(at: 1)
                try check(popup.indexOfSelectedItem == 0, "The pop-up should restore the engine's first item.")
                try check(events == [event("1")], "The native action should deliver the key of the second item.")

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
                          "Unknown keys should leave the pop-up clear without dispatching.")
            }
        },
        Case("ChoiceControlsTests.segmentedUsesLabelAndRestoresIndex") {
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                host.setAttr(node, "choices", indexed("Same", "Same", "Other"))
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
                          "Segment actions should send keys and restore the engine's selection.")

                host.setAttr(node, "choices", indexed("Replacement"))
                try check(control.selectedSegment == -1 && host.shown(node).isEmpty, "A key that has left the choices should show no selection.")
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
                host.setAttr(node, "choices", indexed(""))
                try check(popup.itemTitles == [""] && popup.indexOfSelectedItem == 0, "A choice without a label should give one blank item.")
                try choose(host, [""])
                try check(events == [event("0")], "The driver should be able to choose a blank label.")
                host.setAttr(node, "choices", nil)
                try check(popup.numberOfItems == 0 && popup.indexOfSelectedItem == -1 && events.count == 1,
                          "Removing choices should clear the pop-up without echoing a change.")
            }
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                try check(control.segmentCount == 0, "Absent choices should leave the segmented control empty.")
                host.setAttr(node, "choices", indexed(""))
                host.setAttr(node, "value", "0")
                try check(control.segmentCount == 1 && control.label(forSegment: 0) == "" && control.selectedSegment == 0,
                          "A choice without a label should give one blank segment.")
                host.setAttr(node, "choices", indexed("", "Named", ""))
                try check(control.segmentCount == 3 && control.label(forSegment: 2) == "" && events.isEmpty,
                          "Multiple choices should retain empty labels and apply without echoing a change.")
            }
        },
        Case("ChoiceControlsTests.keysOfAnyTextComeBackAsTheyAre") {
            let keys = ["", "\\n", "\n", "\r\n", "\u{e9}", "e\u{301}", "\\", "👩‍🚀"]
            let lines = ["", "\\\\n", "\\n", "\\r\\n", "\u{e9}", "e\u{301}", "\\\\", "👩‍🚀"]
            for name in ["dropdown", "segmented", "radio-group"] {
                try withControl(name, listens: "change") { host, node in
                    host.setAttr(node, "choices", choices(lines.enumerated().map { ($1, "Choice \($0)") }))
                    let control = try require(node.view as? any ChoiceControl, "The control has no choices.")
                    for (index, key) in keys.enumerated() {
                        host.setAttr(node, "value", key)
                        try check(control.chosenIndex == index, "\(name) selects \(String(describing: control.chosenIndex)) for key \(index).")
                        try choose(host, ["1", "\(name)#", "1", "Choice \(index)"], located: true)
                    }
                    try check(events.map(\.payload) == keys.map { Array($0.utf8) }, "\(name) changed a key.")
                }
            }
        },
        Case("ChoiceControlsTests.anOpenMenuStaysAsThePersonSeesIt") {
            for closesFirst in [false, true] {
                try withControl("dropdown", listens: "change") { host, node in
                    let popup = try require(node.view as? Popup, "Expected a native pop-up."), menu = try require(popup.menu, "Missing menu.")
                    host.setAttr(node, "choices", choices([("a", "Apple"), ("b", "Banana"), ("c", "Cherry")]))
                    host.setAttr(node, "value", "a")
                    let cherry = menu.items[2]
                    menu.delegate?.menuWillOpen?(menu)
                    host.setAttr(node, "choices", choices([("d", "Damson"), ("c", "Cherry")]))
                    host.setAttr(node, "value", "c")
                    try check(popup.itemTitles == ["Apple", "Banana", "Cherry"] && popup.indexOfSelectedItem == 0, "The open menu changed.")
                    if closesFirst { menu.delegate?.menuDidClose?(menu) }
                    menu.performActionForItem(at: 1)
                    if !closesFirst { menu.delegate?.menuDidClose?(menu) }
                    try check(events == [event("b")], "The pick is not what the person saw. \(events)")
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(popup.itemTitles == ["Damson", "Cherry"] && popup.indexOfSelectedItem == 1, "The closed menu kept the old choices.")
                    try check(menu.items[1] === cherry, "An item that stays was replaced.")
                    host.setAttr(node, "choices", choices([("d", "Damson")]))
                    try check(popup.indexOfSelectedItem == -1, "A key without its choice shows a selection.")
                    host.setAttr(node, "choices", choices([("c", "Cherry"), ("d", "Damson")]))
                    try check(popup.indexOfSelectedItem == 0 && events.count == 1, "The key's choice came back without its selection.")
                }
            }
        },
        Case("ChoiceControlsTests.radioButtonsKeepTheFocusWhereTheirKeyGoes") {
            try withControl("radio-group", listens: "change") { host, node in
                let group = try require(node.view as? RadioGroup, "Expected a native radio group."), window = host.primaryWindow.window
                host.setAttr(node, "choices", choices([("a", "Apple"), ("b", "Banana"), ("c", "Cherry")]))
                host.setAttr(node, "value", "b")
                let banana = group.buttons[1]
                try check(window.makeFirstResponder(banana), "The selected button refused the focus.")
                host.setAttr(node, "choices", choices([("c", "Cherry"), ("d", "Damson"), ("b", "Bananas")]))
                try check(group.buttons[2] === banana && banana.title == "Bananas" && banana.state == .on && window.firstResponder === banana,
                          "The button of a key that stays lost its place, its selection or the focus.")
                try check(group.subviews == group.buttons, "VoiceOver reads the buttons in another order.")
                host.setAttr(node, "choices", choices([("c", "Cherry"), ("d", "Damson")]))
                try check(window.firstResponder === group.buttons[0] && group.selectedButton == nil && events.isEmpty,
                          "The group lost the focus with its button.")
            }
            // The app answers the arrow key without the choice that it picked.
            try withControl("radio-group", listens: "change", answer: { $0.setAttr($1, "choices", choices([("a", "Apple"), ("c", "Cherry")])) }) { host, node in
                let group = try require(node.view as? RadioGroup, "Expected a native radio group."), window = host.primaryWindow.window
                host.setAttr(node, "choices", choices([("a", "Apple"), ("b", "Banana"), ("c", "Cherry")]))
                host.setAttr(node, "value", "a")
                try check(window.makeFirstResponder(group.buttons[0]) && group.move(from: group.buttons[0], key: "ArrowDown"), "The arrow did nothing.")
                try check(events == [event("b")] && group.buttons.count == 2 && window.firstResponder === group.buttons[0],
                          "The focus isn't on the selected button after its own button left: \(events.count) events, \(group.buttons.map(\.title)), \(String(describing: window.firstResponder)).")
            }
        },
        Case("ChoiceControlsTests.aDragGoesOnInTheNewRangeUntilItsValueIsOfSomethingElse") {
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? InputSlider, "Expected a native slider.")
                host.setAttr(node, "value-of", "one")
                host.setAttr(node, "value", "10")
                let press = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                           eventNumber: 1, clickCount: 1, pressure: 1), "Missing press.")
                try slider.trackingPress(press) {
                    try slide(slider, to: 80)
                    host.setAttr(node, "value", "11")
                    try check(slider.doubleValue == 80, "The app's value moved the thumb that the person holds.")
                    host.setAttr(node, "range", "0 60")
                    try check(slider.doubleValue == 60 && events.count == 1, "The thumb is not at the nearest end, or a new range sent a value.")
                    try slide(slider, to: 40)
                    try check(events == [event("80"), event("40")], "The drag did not go on. \(events)")
                    host.setAttr(node, "value-of", "two")
                    try check(slider.doubleValue == 11, "The slider does not show the value of what it is about now.")
                    try slide(slider, to: 50)
                    try check(events.count == 2 && slider.doubleValue == 11, "A drag meant for something else changed the value.")
                }
                try slide(slider, to: 20)
                try check(events.last == event("20"), "The next drag sent nothing.")
                try focus(slider, in: host)
                host.setAttr(node, "value", "58")
                try key("\u{F703}", code: 124, in: host)
                try check(events.last == event("60") && host.primaryWindow.window.firstResponder === slider,
                          "An arrow left the range, or the slider lost the focus. \(events)")
            }
        },
        Case("ChoiceControlsTests.aNewSliderIsArrangedOnceItIsInAWindow") {
            try withControl("slider", listens: "input") { host, node in
                let old = try require(node.view as? InputSlider, "Expected a native slider.")
                let content = try require(host.primaryWindow.window.contentView, "Expected a window's content.")
                let new = InputSlider(frame: old.frame)
                @MainActor func parts(_ view: NSView) -> [NSRect] { view.subviews.flatMap { [$0.frame] + parts($0) } }
                @MainActor func picture(_ slider: NSSlider) throws -> Data? {
                    let image = try require(slider.bitmapImageRepForCachingDisplay(in: slider.bounds), "A slider has no picture.")
                    slider.cacheDisplay(in: slider.bounds, to: image)
                    return image.tiffRepresentation
                }
                let before = parts(new)
                for slider in [old, new] { slider.minValue = 0; slider.maxValue = 100; slider.doubleValue = 80 }
                try check(parts(new) == before, "A slider outside a window arranged its parts at a write.")
                content.addSubview(new)
                content.layoutSubtreeIfNeeded()
                let shown = try picture(old)
                try check(try picture(new) == shown && parts(new) == parts(old) && new.doubleValue == 80,
                          "The new slider's parts are at \(parts(new)), and the old one's at \(parts(old)).")
                new.doubleValue = 20
                content.layoutSubtreeIfNeeded()
                let moved = try picture(new)
                try check(moved != shown, "A slider in a window kept its thumb where it was: \(parts(new)).")
                // One that changes while it is out of its window.
                new.removeFromSuperview()
                new.doubleValue = 80
                content.addSubview(new)
                content.layoutSubtreeIfNeeded()
                try check(try picture(new) == shown && new.needsDisplay, "A slider came back with its thumb where it was: \(parts(new)).")
            }
        },
        Case("ChoiceControlsTests.theSpokenTextIsOfTheAppsValue") {
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? InputSlider, "Expected a native slider.")
                @MainActor func says(_ text: String?) -> Bool { slider.accessibilityValueDescription() == text }
                host.setAttr(node, "value", "10")
                try check(says(nil), "A slider without a text has one.")
                host.setAttr(node, "spoken", "Ten")
                let press = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                           eventNumber: 1, clickCount: 1, pressure: 1), "Missing press.")
                try slider.trackingPress(press) {
                    try slide(slider, to: 80)
                    try check(says("Ten"), "The thumb changed the text before the app did.")
                    host.setAttr(node, "spoken", "Eighty")
                    try check(says("Eighty") && slider.doubleValue == 80 && events == [event("80")],
                              "A new text during a drag was lost, moved the thumb or sent a value. \(events)")
                }
                host.setAttr(node, "value", "81")
                try check(says("Eighty") && slider.doubleValue == 81, "A new value changed the text, or the text kept the value.")
                host.setAttr(node, "value", "900")
                try check(says("Eighty") && slider.doubleValue == 100, "A value outside the range changed the text.")
                host.setAttr(node, "spoken", nil)
                try check(says(nil), "The text stayed.")
            }
        },
        Case("ChoiceControlsTests.sliderStopsAtItsMarks") {
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? InputSlider, "Expected a native slider.")
                host.setAttr(node, "range", "0 10")
                host.setAttr(node, "ticks", "stops 4")
                // The marks are at 0, 3, 7 and 10. The app can have a value between them, and
                // gets it back without them.
                host.setAttr(node, "value", "4")
                try check(slider.accessibilityValue() as? NSNumber == 3, "The slider shows \(slider.doubleValue), and not the nearest mark.")
                host.setAttr(node, "ticks", nil)
                try check(slider.doubleValue == 4 && slider.numberOfTickMarks == 0, "Without marks the slider shows \(slider.doubleValue).")
                host.setAttr(node, "ticks", "stops 4")
                for (to, sent) in [(1.0, "0"), (2, "3"), (4, "3"), (6, "7"), (9, "10")] {
                    try slide(slider, to: to)
                    try check(events.last == event(sent), "At \(to) the slider sent \(events), and not \(sent).")
                }
                @MainActor func steps(_ up: Bool) -> [String?] { ["0", "1", "3", "5", "9", "10"].map { Host.sliderStep(node, from: $0, up: up) } }
                try check(steps(true) == ["3", "3", "7", "10", "10", nil] && steps(false) == [nil, "0", "0", "3", "7", "7"],
                          "The steps go to \(steps(true)) and \(steps(false)).")
                // A mark at -2.5 gives VoiceOver the number that the app gets.
                host.setAttr(node, "range", "-5 5")
                host.setAttr(node, "ticks", "stops 5")
                try slide(slider, to: -2.5)
                host.setAttr(node, "value", "-2")
                try check(events.last == event("-2") && slider.accessibilityValue() as? NSNumber == -2,
                          "At -2.5 the slider sent \(events), and VoiceOver has \(String(describing: slider.accessibilityValue())).")
                // More marks than whole numbers, and a range that no Double holds.
                host.setAttr(node, "ticks", "stops 1000")
                try check(Host.sliderStep(node, from: "4", up: true) == "5", "A step between dense marks left out a number.")
                host.setAttr(node, "range", "\(Int64.min) \(Int64.max)")
                host.setAttr(node, "ticks", "stops 3")
                try check(Host.sliderStep(node, from: "\(Int64.min)", up: true) == "0" && Host.sliderStep(node, from: "0", up: true) == "\(Int64.max)",
                          "The widest range has its marks elsewhere.")
                // Marks that only show leave each value and step as they were.
                host.setAttr(node, "range", "0 100")
                host.setAttr(node, "ticks", "marks 3")
                try slide(slider, to: 41)
                try check(events.last == event("41") && Host.sliderStep(node, from: "41", up: true) == "46" && slider.numberOfTickMarks == 3,
                          "A slider with marks that only show sent \(events).")
            }
        },
        Case("ChoiceControlsTests.sliderRoundsAndClampsWholeNumbers") {
            try withControl("slider", listens: "input") { host, node in
                let slider = try require(node.view as? NSSlider, "Expected a native slider.")
                host.setAttr(node, "value", "27")
                host.setAttr(node, "range", "120 100")
                try check(slider.minValue == 120 && slider.maxValue == 120 && slider.doubleValue == 120,
                          "An inverted range should collapse to its minimum.")
                try slide(slider, to: 130)
                try check(events == [event("120")], "The inverted range should only send its minimum.")

                host.setAttr(node, "range", "\(Int64.min) \(Int64.max)")
                try check(slider.doubleValue == 27 && events.count == 1, "Applying expanded bounds should restore the engine value without echoing it.")
                try slide(slider, to: Double(Int64.min))
                try slide(slider, to: Double(Int64.max))
                try slide(slider, to: -1.5)
                try slide(slider, to: 1.5)
                try check(events == [event("120"), event(String(Int64.min)), event(String(Int64.max)), event("-2"), event("2")],
                          "The action should send both I64 extrema and round fractional input.")

                let lower = Int64.min + 1
                let upper = Int64.max - 1
                host.setAttr(node, "range", "\(lower) \(upper)")
                try slide(slider, to: Double(lower))
                try slide(slider, to: Double(upper))
                try check(events.suffix(2) == [event(String(lower)), event(String(upper))],
                          "The action should preserve exact wire bounds when Double rounds them outward.")

                let narrowLower: Int64 = 9_007_199_254_740_992
                let narrowUpper = narrowLower + 1
                host.setAttr(node, "range", "\(narrowLower) \(narrowUpper)")
                host.setAttr(node, "value", String(narrowUpper))
                try slide(slider, to: Double(narrowUpper))
                try check(events.last == event(String(narrowUpper)), "A range that rounds to one native value should preserve the controlled value.")
            }
        },
        Case("ChoiceControlsTests.nativeKeyboardChangesSegmentAndSlider") {
            try withControl("segmented", listens: "change") { host, node in
                let control = try require(node.view as? NSSegmentedControl, "Expected a native segmented control.")
                host.setAttr(node, "choices", indexed("First", "Second", "Third"))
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
                try check(slider.doubleValue == 40, "The slider should show the app's value until the app takes the new one.")
                host.setAttr(node, "value", number.map(String.init))
                try key("\u{F702}", code: 123, in: host)
                try check(events.count == 2 && events.last == event("40"), "Left Arrow should dispatch the preceding whole value.")
            }
        },
        Case("ChoiceControlsTests.arrowsMoveASliderByWholeNumbers") {
            for (max, step) in [(5, 1), (10, 1), (30, 2), (100, 5)] {
                try withControl("slider", listens: "input") { host, node in
                    let slider = try require(node.view as? NSSlider, "Expected a native slider.")
                    host.setAttr(node, "range", "0 \(max)")
                    host.setAttr(node, "value", String(step * 2))
                    try focus(slider, in: host)
                    let exposed = try require(NSAccessibility.unignoredDescendant(of: slider) as? NSAccessibilityProtocol,
                                              "Expected an accessible slider.")
                    let acts: [(Int, @MainActor () throws -> Void)] = [
                        (3, { try key("\u{F703}", code: 124, in: host) }), (4, { try key("\u{F700}", code: 126, in: host) }),
                        (3, { try key("\u{F702}", code: 123, in: host) }), (2, { try key("\u{F701}", code: 125, in: host) }),
                        (1, { _ = exposed.accessibilityPerformDecrement() }), (2, { _ = exposed.accessibilityPerformIncrement() }),
                    ]
                    for (index, (steps, act)) in acts.enumerated() {
                        try act()
                        try check(events.count == index + 1 && events.last == event(String(steps * step)),
                                  "With 0 to \(max), step \(index) should give \(steps * step). \(events.map { String(decoding: $0.payload, as: UTF8.self) })")
                        host.setAttr(node, "value", String(steps * step))
                    }
                    host.setAttr(node, "value", String(max))
                    try key("\u{F703}", code: 124, in: host)
                    try check(events.count == acts.count, "A step past the maximum should send nothing.")
                }
            }
        },
        Case("ChoiceControlsTests.stepperKeepsExactValuesAcrossNativeActions") {
            try withControl("stepper", listens: "change") { host, node in
                let stepper = try require(node.view as? InputStepper, "Expected a native stepper.")
                host.setAttr(node, "range", "\(Int64.min) \(Int64.max)")
                host.setAttr(node, "step", "-9")
                host.setAttr(node, "label", "Timeout")
                host.setAttr(node, "value", String(Int64.max - 1))
                let ax = try AccessibilityProbe.element(stepper).get()
                try check(ax.hasPrefix(#"(incrementor "Timeout" :value 9223372036854775806"#),
                          "Accessibility should name the native stepper and expose its exact value. \(ax)")
                try check(stepper.step == 1 && stepper.number.value == Int64.max - 1, "The engine's exact value must survive.")
                try focus(stepper, in: host)
                try key("\u{F700}", code: 126, in: host)
                try check(events == [event(String(Int64.max))] && stepper.doubleValue == 0,
                          "The native key should propose the next value and restore the unaccepted edit.")
                try check(host.primaryWindow.window.firstResponder === stepper, "The value change should keep focus.")

                host.setAttr(node, "value", String(Int64.max))
                try check(stepper.maxValue == 0 && !stepper.accessibilityPerformIncrement(),
                          "The stopping stepper should disable movement beyond its maximum.")
                host.setAttr(node, "ends", "wraps")
                try check(stepper.accessibilityPerformIncrement(), "The wrapping stepper should increment through accessibility.")
                try check(events.last == event(String(Int64.min)), "The upper endpoint should wrap exactly.")
                host.setAttr(node, "value", String(Int64.min))
                stepper.doubleValue = -1
                try check(stepper.sendAction(stepper.action, to: stepper.target), "Expected a native decrement action.")
                try check(events.last == event(String(Int64.max)), "The lower endpoint should wrap exactly.")
                host.setAttr(node, "range", "4 \(Int64.min)")
                try check(stepper.number.bounds == 4...4 && stepper.minValue == 0 && stepper.maxValue == 0,
                          "A reversed range should pin both directions.")
            }
        },
        Case("ChoiceControlsTests.levelKeepsEngineValueAndExactThresholds") {
            try withControl("level", listens: "change") { host, node in
                let level = try require(node.view as? InputLevelIndicator, "Expected a native level indicator.")
                host.setAttr(node, "label", "Level")
                host.setAttr(node, "warning", "none")
                host.setAttr(node, "critical", "none")
                host.setAttr(node, "range", "-5 5")
                host.setAttr(node, "value", "5")
                try check(level.warningValue == 6 && level.criticalValue == 6 && level.doubleValue == 5,
                          "An absent threshold should not tint a value at the maximum.")
                host.setAttr(node, "warning", "5")
                host.setAttr(node, "range", "-5 9")
                try check(level.warningValue == 5 && level.criticalValue == 10 && level.doubleValue == 5,
                          "A range update should keep the value and reapply both thresholds.")
                try check(!level.acceptsFirstResponder && !level.accessibilityPerformDecrement() && events.isEmpty,
                          "The read-only indicator must not focus or dispatch edits.")
                let ax = try AccessibilityProbe.element(level).get()
                try check(ax.hasPrefix(#"(level-indicator "Level" :value 5"#),
                          "Accessibility should expose the level name and value. \(ax)")
                let readOnly = SpecSteps.Line(k: 1, verb: "slide", fields: ["1", "level", "Level", "3"])
                guard case .failed = host.perform(readOnly) else { throw ItfProblem("A read-only level accepted a spec slide.") }

                host.setAttr(node, "editable", "true")
                try focus(level, in: host)
                level.doubleValue = 3.6
                try check(level.sendAction(level.action, to: level.target) && level.doubleValue == 5 && events == [event("4")],
                          "A native level action rounds its value and restores the engine's unmodified value.")
                try key("\u{F703}", code: 124, in: host)
                try check(events.last == event("6") && level.doubleValue == 5, "Right Arrow should step by one.")
                host.setAttr(node, "enabled", "false")
                let disabled = SpecSteps.Line(k: 1, verb: "increment", fields: ["1", "level", "Level"])
                guard case .failed = host.perform(disabled) else { throw ItfProblem("A disabled level accepted a spec step.") }

                host.setAttr(node, "range", "\(Int64.min) \(Int64.max)")
                host.setAttr(node, "value", String(Int64.max - 1))
                host.setAttr(node, "warning", String(Int64.max))
                try check(level.warningValue > level.doubleValue && level.criticalValue > level.maxValue,
                          "A threshold must distinguish equal Double representations of adjacent integers.")
                let number = level.number
                try check(number.rounded(Double(Int64.max)) == Int64.max && number.rounded(Double(Int64.min)) == Int64.min
                          && number.rounded(.nan) == number.value && number.rounded(.infinity) == number.value,
                          "Exact endpoints and non-finite conversions must stay within Int64.")
                host.setAttr(node, "value", String(Int64.max))
                try check(level.warningValue == level.doubleValue && level.criticalValue > level.doubleValue,
                          "An explicit maximum should tint at the endpoint, and an absent threshold should stay above it.")
                host.setAttr(node, "style", "rating")
                try check(level.minValue == 0 && level.maxValue == 100 && level.doubleValue == 100,
                          "A wide rating needs a bounded number of stars at its exact endpoint.")
                level.doubleValue = 50
                try check(level.chosenValue() == 0, "The midpoint of a wide native rating should map back to its whole range.")
                host.setAttr(node, "style", "discrete")
                try check(level.maxValue == 100 && level.warningValue == 100 && level.criticalValue == 101,
                          "Discrete capacity should bound its divisions and keep both endpoint thresholds.")
            }
        },
        Case("ChoiceControlsTests.narrowLevelsTrackBothNativeEndpoints") {
            try withControl("level", listens: "change") { host, node in
                let level = try require(node.view as? InputLevelIndicator, "Expected a native level indicator.")
                level.frame.size = NSSize(width: 100, height: 25)
                @MainActor func clickLevel(at fraction: CGFloat) throws {
                    let bounds = level.bounds
                    try pointerClick(level, at: NSPoint(x: bounds.minX + bounds.width * fraction, y: bounds.midY))
                }
                for (index, (style, lower)) in [("continuous", Int64.max - 1), ("relevancy", Int64.min)].enumerated() {
                    let upper = lower + 1
                    host.setAttr(node, "style", style)
                    host.setAttr(node, "range", "\(lower) \(upper)")
                    host.setAttr(node, "warning", String(upper))
                    host.setAttr(node, "value", String(lower))
                    try check(level.minValue == 0 && level.maxValue == 1 && level.doubleValue == 0 && level.warningValue == 1,
                              "The native scale must distinguish adjacent Int64 endpoints.")
                    host.setAttr(node, "editable", nil)
                    try clickLevel(at: 0.95)
                    host.setAttr(node, "editable", "true")
                    host.setAttr(node, "enabled", "false")
                    try clickLevel(at: 0.95)
                    try check(events.count == index * 2 && level.doubleValue == 0,
                              "The disabled or read-only level must ignore a pointer press.")
                    host.setAttr(node, "enabled", "true")
                    try clickLevel(at: 0.95)
                    try check(events.count == index * 2 + 1 && events.last == event(String(upper)) && level.doubleValue == 0,
                              "The native \(style) level must propose its exact upper endpoint and restore its value.")
                    host.setAttr(node, "value", String(upper))
                    try clickLevel(at: 0.05)
                    try check(events.count == index * 2 + 2 && events.last == event(String(lower)) && level.doubleValue == 1,
                              "The native \(style) level must propose its exact lower endpoint and restore its value.")
                }
            }
        },
        Case("ChoiceControlsTests.stepperTracksPointerAndIgnoresDisabledPress", process: .own) {
            try withControl("stepper", listens: "change") { host, node in
                let stepper = try require(node.view as? InputStepper, "Expected a native stepper.")
                let window = host.primaryWindow.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.setAttr(node, "value", "5")
                stepper.frame.size = stepper.intrinsicContentSize
                window.contentView?.layoutSubtreeIfNeeded()
                let lower = NSPoint(x: stepper.bounds.midX, y: stepper.bounds.height / 4)
                try pointerClick(stepper, at: lower, viaWindow: true)
                try check(events == [event("4")] && stepper.doubleValue == 0,
                          "The native lower arrow must propose a decrement and restore its tracking value (events=\(events.map { String(decoding: $0.payload, as: UTF8.self) }), doubleValue=\(stepper.doubleValue)).")
                host.setAttr(node, "enabled", "false")
                try pointerClick(stepper, at: lower, viaWindow: true)
                try check(events == [event("4")] && stepper.doubleValue == 0,
                          "A disabled stepper must ignore the pointer press.")
            }
        },
    ]

    /// Choices whose keys are their numbers.
    static func indexed(_ labels: String...) -> String { choices(labels.enumerated().map { (String($0), $1) }) }

    static func choices(_ pairs: [(key: String, label: String)]) -> String {
        pairs.map { "\($0.key)\n\($0.label)" }.joined(separator: "\n")
    }

    private static func withControl(_ name: String, listens: String, kind: UInt8 = 0, retained: Bool = false,
                                    answer: (@MainActor (Host, Node) -> Void)? = nil,
                                    _ body: (Host, Node) throws -> Void) throws {
        var batch: [UInt8] = [0]
        if retained { batch += AlertTests.elem("ui-vstack", 2, in: 0) }
        batch.append(8)
        for id: UInt32 in [1, retained ? 2 : 0, 0] { Wire.putU32(&batch, id) }
        batch.append(0)
        Wire.putStr(&batch, "")
        Wire.putStr(&batch, "ui-\(name)")
        batch += [0, 11]
        Wire.putU32(&batch, 1)
        Wire.putU32(&batch, 11)
        Wire.putStr(&batch, listens)
        batch.append(kind)
        Wire.putU32(&batch, 0)

        var stub = HostSplitTests.mountStub(batch: batch)
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                ChoiceControlsTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
                ChoiceControlsTests.answers?()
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
        defer { host.stop(); answers = nil }
        host.start()
        if let answer { answers = { answer(host, host.node(1)) } }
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

    private static func pointerClick(_ control: NSControl, at point: NSPoint, viaWindow: Bool = false) throws {
        let window = try require(control.window, "Expected a mounted native control.")
        let position = control.convert(point, to: nil)
        let windowNumber = window.windowNumber
        let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: position, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                               "Could not create the pointer press.")
        let release = Timer(timeInterval: 0.04, repeats: false) { _ in
            MainActor.assumeIsolated {
                if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: position, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                               context: nil, eventNumber: 2, clickCount: 1, pressure: 0) {
                    NSApp.postEvent(up, atStart: true)
                }
            }
        }
        RunLoop.main.add(release, forMode: .eventTracking)
        RunLoop.main.add(release, forMode: .common)
        defer { release.invalidate() }
        if viaWindow { window.sendEvent(down) } else { control.mouseDown(with: down) }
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
            if host.key(event) != nil { window.sendEvent(event) }
        }
    }
}
