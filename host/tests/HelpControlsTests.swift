import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum HelpControlsTests {
    private static var events: [QueuedEvent] = []

    private static func withRecordingHost(services: ServiceRegistry = ServiceRegistry(), deferredWindow: Bool = true, nativeKeys: Bool = false,
                                          _ body: (Host) throws -> Void) throws {
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                HelpControlsTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        defer {
            stub.keys.releaseBytes()
            events.removeAll()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost(services: services, deferredWindow: deferredWindow, nativeKeys: nativeKeys)
        defer { host.stop() }
        host.start()
        try body(host)
    }

    private static func listener(_ name: String, kind: UInt8, handler: UInt32, at id: UInt32, policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, name)
        bytes.append(kind)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    private static func element(_ kind: String, _ id: UInt32, in parent: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, kind)
        bytes.append(0)
        return bytes
    }

    private static func attr(_ name: String, _ value: String?, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        if let value {
            bytes.append(1)
            Wire.putStr(&bytes, value)
        } else {
            bytes.append(0)
        }
        return bytes
    }

    private static func text(_ value: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [10]
        for field in [id, parent, 0] { Wire.putU32(&bytes, field) }
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func setText(_ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func remove(_ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [5]
        Wire.putU32(&bytes, id)
        return bytes
    }

    private static func batch(_ commands: [UInt8]...) -> [UInt8] {
        [0] + commands.flatMap { $0 }
    }

    private static func hasHelp(_ view: NSView, _ text: String?) throws {
        try check(view.toolTip == text && view.accessibilityHelp() == text,
                  "Expected the same tooltip and accessibility help: \(text ?? "nil").")
    }

    private static func referenceTemplate(_ name: String, _ id: UInt32) -> [UInt8] {
        var body: [UInt8] = [1, 0]
        Wire.putStr(&body, "")
        Wire.putStr(&body, name)
        body += [0, 0, 0, 1, 5, 0]  // Element with a focus reference hole on its root.
        var command: [UInt8] = [7]
        Wire.putU32(&command, id)
        Wire.putU32(&command, UInt32(body.count))
        return command + body
    }

    private static func instantiate(_ id: UInt32, template: UInt32, reference: UInt32) -> [UInt8] {
        var command: [UInt8] = [1]
        for value in [id, 0, 0, template, reference] { Wire.putU32(&command, value) }
        return command
    }

    private static func ref(_ op: UInt8, _ id: UInt32) -> [UInt8] {
        var command: [UInt8] = [18, op]
        Wire.putU32(&command, id)
        return command
    }

    private static func pressFailure(_ host: Host, _ chord: String) throws -> String {
        let step = SpecSteps.Line(k: 1, verb: "press", fields: [chord, "observe"])
        guard case .failed(let reason, _) = host.perform(step) else {
            try check(false, "The driven press should have reported a failure.")
            return ""
        }
        return reason
    }

    static let cases: [Case] = [
        Case("HelpControlsTests.refCommandsWaitForMountedViews") {
            try withRecordingHost { host in
                host.timed { batch(element("ui-button", 1)) }
                let owner = host.primaryWindow
                try check(owner.focus(host.node(1)), "Could not focus the starting button.")
                host.timed(layout: false) {
                    batch(referenceTemplate("ui-text-area", 60), instantiate(2, template: 60, reference: 90), ref(1, 90),
                          referenceTemplate("ui-button", 61), instantiate(3, template: 61, reference: 91))
                }
                try check(owner.focusResponder === host.node(1).view && host.node(2).view?.window == nil,
                          "A REF changed focus before the native views were attached.")
                host.sync()
                let editor = try require((host.node(2).view as? NSScrollView)?.documentView, "Missing native editor.")
                try check(editor.window === owner.window && owner.focusResponder === editor,
                          "A REF could not focus an inner text view mounted in the same turn.")

                host.timed { batch(ref(2, 90), ref(5, 91)) }
                try check(owner.focusResponder === host.node(3).view, "Blur ran after a later focus request.")
                host.timed { batch(ref(1, 90), ref(2, 90)) }
                try check(owner.window.firstResponder === owner.window, "A later blur did not focus the window.")
                try check(owner.focus(host.node(1)), "Could not restore the starting button.")
                host.timed { batch(ref(1, 90), remove(2)) }
                try check(owner.focusResponder === host.node(1).view, "A removed view regained focus.")
            }
        },
        Case("HelpControlsTests.refAliasReusedBeforeSync") {
            try withRecordingHost { host in
                let owner = host.primaryWindow
                host.timed {
                    batch(element("ui-button", 1), referenceTemplate("ui-button", 60),
                          instantiate(2, template: 60, reference: 90), instantiate(3, template: 60, reference: 91))
                }
                try check(owner.focus(host.node(1)), "Expected the first button to receive focus.")
                host.timed(layout: false) { batch(ref(1, 90)) }
                host.timed(layout: false) { batch(remove(2)) }
                try check(host.refs[90] == nil && host.refs[91] === host.node(3),
                          "Removing one control lost another alias or retained its own.")
                host.timed { batch(instantiate(4, template: 60, reference: 90)) }
                try check(owner.focusResponder === host.node(1).view,
                          "A queued request followed a reused reference to a new control.")
                host.timed { batch(ref(1, 90)) }
                try check(owner.focusResponder === host.node(4).view,
                          "A new request could not reach the replacement control.")
                host.timed { batch(remove(3), remove(4)) }
                try check(host.refs.isEmpty, "Removing the last named views left a stale reference.")
            }
        },
        Case("HelpControlsTests.specTabUsesTheWholeKeyViewLoop") {
            try withRecordingHost { host in
                host.drive(SpecSteps("roc-spec 1\n"))
                host.timed {
                    batch(element("ui-button", 1), element("ui-button", 2), attr("enabled", "false", at: 2),
                          element("ui-text-field", 3))
                }
                let owner = host.primaryWindow
                let loop = owner.keyViewLoop()
                try check(loop.count == 2, "Only enabled controls belong to the Tab order.")
                try check(owner.setFocus(nil), "Could not clear focus before Tab.")
                @MainActor func press(_ chord: String, _ index: Int) throws {
                    _ = host.perform(SpecSteps.Line(k: 1, verb: "press", fields: [chord]))
                    try check(owner.focusResponder === loop[index], "The key press did not reach the expected control.")
                }
                try press("Tab", 0)
                try press("Tab", 1)
                try press("Tab", 0)
                try press("shift+Tab", 1)
                try press("shift+Tab", 0)
                try check(owner.setFocus(nil), "Could not clear focus before Shift-Tab.")
                try press("shift+Tab", 1)
            }
        },
        Case("HelpControlsTests.specPressUsesTheSamePhysicalCodeWithOrWithoutFocus") {
            try withRecordingHost { host in
                host.drive(SpecSteps("roc-spec 1\n"))
                host.timed {
                    batch(element("ui-text-area", 1),
                          element("ui-shortcut", 2), attr("keymap-down", "pa----P1:/", at: 2),
                          listener("keydown", kind: 4, handler: 3, at: 2, policies: 16))
                }
                let owner = host.primaryWindow
                let step = SpecSteps.Line(k: 1, verb: "press", fields: ["cmd+/"])
                _ = host.perform(step)
                try check(owner.focus(host.node(1)), "Could not focus the editor.")
                _ = host.perform(step)
                var payload: [UInt8] = [8]
                Wire.putStr(&payload, "/")
                Wire.putStr(&payload, "Slash")
                payload.append(16)
                Wire.putStr(&payload, "/")
                try check(events == Array(repeating: QueuedEvent(node: 2, handler: 3, payload: payload), count: 2),
                          "Command-Slash changed its key or code according to which view held focus.")
            }
        },
        Case("HelpControlsTests.specPressKeepsModalControlsClosed") {
            try withRecordingHost(services: .core) { host in
                host.drive(SpecSteps("roc-spec 1\n"))
                host.timed {
                    batch(element("ui-file-button", 1), text("Open", 2, in: 1),
                          element("ui-dropdown", 3), attr("choices", ChoiceControlsTests.indexed("One", "Two"), at: 3))
                }
                let service = try require(host.fileService, "Missing file service.")
                let panels = NotedFilePanels(ScriptedFilePanels())
                service.filePanels = panels

                let owner = host.primaryWindow
                try check(owner.focus(host.node(1)), "Could not focus the file button.")
                if case .failed(let reason, _) = host.perform(.init(k: 1, verb: "press", fields: [" ", "observe"])) { try check(false, reason) }
                try check(panels.opens.count == 1 && owner.window.attachedSheet == nil, "Pressing Space did not ask the panels of the spec for files.")
                panels.opens[0].panel.cancel(nil)
                try MainLoop.wait { !service.hasPanel(owner) }

                let popup = try require(host.node(3).view as? NSPopUpButton, "Missing dropdown.")
                try check(owner.focus(host.node(3)), "Could not focus the dropdown.")
                let choiceFailure = try pressFailure(host, " ")
                try check(choiceFailure.contains("(choose …)") && panels.opens.count == 1,
                          "Pressing Space reached modal menu tracking or lost its guidance.")
                let choose = host.perform(SpecSteps.Line(k: 2, verb: "choose", fields: ["Two"]))
                if case .failed(let reason, _) = choose { try check(false, reason) }
                try check(owner.window.attachedSheet == nil, "A driven choose step showed a sheet.")
            }
        },

        Case("HelpControlsTests.focusedControlKeepsItsKeys") {
            try withRecordingHost(deferredWindow: false, nativeKeys: true) { host in
                host.timed {
                    batch(element("ui-link", 1), text("Licence", 2, in: 1),
                          listener("click", kind: 10, handler: 21, at: 1),
                          element("ui-shortcut", 3), attr("keymap-down", "pa----P1:l", at: 3),
                          listener("keydown", kind: 4, handler: 31, at: 3, policies: 16),
                          element("ui-shortcut", 4), attr("keymap-down", "pa-----1: pa-----10:ArrowRight", at: 4),
                          listener("keydown", kind: 4, handler: 41, at: 4, policies: 16))
                }
                let owner = host.primaryWindow
                let window = owner.window
                let link = try require(host.node(1).view, "Expected a native link button.")
                try check(window.makeFirstResponder(link) && window.firstResponder === link, "The native button must take focus.")

                @MainActor
                func key(_ type: NSEvent.EventType, _ characters: String, _ code: UInt16,
                         modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
                    try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: code), "Could not create a keyboard event.")
                }

                let spaceDown = try key(.keyDown, " ", 49)
                let spaceUp = try key(.keyUp, " ", 49)
                // Route through the monitor decision, then through the real window as AppKit would.
                for event in [spaceDown, spaceUp] where host.key(event) != nil {
                    window.sendEvent(event)
                }
                try check(events.map(\.handler) == [21], "Space must activate the focused native button.")
                events.removeAll()

                let command = try key(.keyDown, "l", 37, modifiers: .command)
                try check(host.key(command) == nil && events.map(\.handler) == [31],
                          "An ordinary Command shortcut must still run with a button focused.")
                events.removeAll()

                let right = try key(.keyDown, "\u{F703}", 124)
                if host.key(right) != nil { window.sendEvent(right) }
                try check(events.map(\.handler) == [41],
                          "The focused button must leave the right arrow available to a shortcut.")
                events.removeAll()

                host.timed {
                    batch(element("ui-hstack", 5), attr("keymap-down", "pa-----1: ", at: 5),
                          listener("keydown", kind: 4, handler: 51, at: 5, policies: 16))
                }
                try check(host.key(spaceDown) == nil && events.map(\.handler) == [51],
                          "A document keymap outside Ui.shortcut must retain its existing priority.")
                events.removeAll()

                host.timed {
                    batch(remove(5), attr("keymap-down", "pa-----1: ", at: 1),
                          listener("keydown", kind: 4, handler: 22, at: 1))
                }
                try check(host.key(spaceDown) == nil && events.map(\.handler) == [22],
                          "An element keymap must keep its priority over document shortcuts.")
                events.removeAll()

                try check(window.makeFirstResponder(nil), "Could not clear keyboard focus.")
                if host.key(spaceDown) != nil { window.sendEvent(spaceDown) }
                try check(events.map(\.handler) == [41],
                          "Space should reach the playback shortcut with no control focused.")
            }
        },
        Case("HelpControlsTests.tooltipFollowsItsShownChild") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.timed(.mount) { [0] + element("ui-tooltip", 1) + attr("text", "Remove this item", at: 1) + element("ui-hover", 2, in: 1) }
            try check(host.shownView(host.node(1)) == nil, "A tooltip without a child has no view.")

            host.timed { [0] + element("ui-button", 3, in: 2) + text("Remove", 4, in: 3) }
            let first = try require(host.node(3).view, "The button should have a view.")
            try check(host.shownView(host.node(1)) === first, "Nested wrappers should show the button.")
            try hasHelp(first, "Remove this item")

            let layouts = host.primaryWindow.work[.layoutPass]
            host.timed { [0] + attr("text", "Remove this row", at: 1) }
            try hasHelp(first, "Remove this row")
            try check(host.primaryWindow.work[.layoutPass] == layouts, "Updating tooltip text should skip layout.")

            host.timed { [0] + remove(3) + element("ui-button", 5, in: 2) }
            let replacement = try require(host.node(5).view, "The replacement should have a view.")
            try hasHelp(first, nil)
            try hasHelp(replacement, "Remove this row")
            host.timed { [0] + attr("text", "", at: 1) }
            try hasHelp(replacement, nil)
            host.timed { [0] + attr("text", "Temporary", at: 1) }
            host.timed { [0] + remove(5) + text("", 6, in: 2) }
            try hasHelp(replacement, nil)
            try check(host.shownView(host.node(1)) == nil, "An empty text node should have no view.")

            host.timed { [0] + remove(6) + element("ui-text", 7, in: 2) }
            let label = try require(host.node(7).view, "The label should have a view.")
            try hasHelp(label, "Temporary")
            host.timed { [0] + text("", 8, in: 1) + remove(1) }
            try hasHelp(label, nil)
            try check(host.tooltipTargets.isEmpty, "A pending refresh should not retain removed views.")
        },
        Case("HelpControlsTests.tooltipFollowsTheLabeledControl") { try tooltipFollowsTheLabeledControl() },
        Case("HelpControlsTests.tooltipTextCanArriveAfterTheChild") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.timed(.mount) { [0] + element("ui-tooltip", 1) + element("ui-text", 2, in: 1) }
            let label = try require(host.node(2).view, "The label should have a view.")
            try hasHelp(label, nil)
            host.timed { [0] + attr("text", "Useful details", at: 1) }
            try hasHelp(label, "Useful details")
            host.timed { [0] + attr("text", nil, at: 1) }
            try hasHelp(label, nil)
        },
        Case("HelpControlsTests.hiddenTitleNamesTheIconButton") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.timed(.mount) {
                [0] + element("ui-button", 1) + attr("title-display", "hidden", at: 1)
                    + text("Remove tea", 2, in: 1) + attr("icon", "symbol:trash", at: 1)
            }
            let button = try require(host.node(1).view as? NSButton, "Expected an icon button.")
            try check(button.image != nil && button.imagePosition == .imageOnly, "The button draws only its symbol.")
            try check(button.title.isEmpty && host.shown(host.node(1)) == "Remove tea", "AppKit lays out a title that isn't drawn.")
            let exposed = try require(NSAccessibility.unignoredDescendant(of: button) as? NSAccessibilityProtocol,
                                      "The icon button must expose a native accessibility element.")
            try check(AccessibilityProbe.name(exposed) == "Remove tea", "The task title must name the icon button.")
            host.timed { [0] + setText("Remove milk", at: 2) }
            try check(AccessibilityProbe.name(exposed) == "Remove milk", "The hidden name must track the task.")
            host.timed { [0] + attr("title-display", "visible", at: 1) + setText("Keep milk", at: 2) }
            try check(button.title == "Keep milk" && AccessibilityProbe.name(exposed) == "Keep milk",
                      "Showing a title must clear the previous accessibility label.")
            host.timed { [0] + attr("title-display", "hidden", at: 1) }
            try check(button.title.isEmpty && AccessibilityProbe.name(exposed) == "Keep milk", "Hiding the title must leave the name.")
        },
        Case("HelpControlsTests.hiddenTitleChangesNoPlace") { try hiddenTitleChangesNoPlace() },
        Case("HelpControlsTests.helpUsesTheEngineTitleAsItsLabel") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.timed(.mount) { [0] + element("ui-button", 1) + attr("bezel", "help", at: 1) + text("Help", 2, in: 1) }
            let n = host.node(1)
            let button = try require(n.view as? NSButton, "Expected a native button.")
            try check(button.bezelStyle == .helpButton && button.title.isEmpty, "The help glyph needs a title-free help bezel.")
            try check(button.accessibilityLabel() == "Help" && host.shown(n) == "Help", "The help title must remain accessible and testable.")
            host.timed { [0] + setText("More help", at: 2) }
            try check(button.title.isEmpty, "Updating the help label should still leave an empty native title.")
            try check(button.accessibilityLabel() == "More help" && host.shown(n) == "More help", "The help label must follow the engine.")
            host.timed { [0] + attr("bezel", "push", at: 1) }
            try check(button.bezelStyle == .push && button.title == "More help", "Leaving the help bezel should restore the visible title.")
        },
        Case("HelpControlsTests.tooltipRowKeepsItsCellAndSelection") { try tooltipRowKeepsItsCellAndSelection() },
        Case("HelpControlsTests.tooltipRowReceivesDeferredSelection") { try tooltipRowReceivesDeferredSelection(replace: false) },
        Case("HelpControlsTests.tooltipRowDropsSelectionForDetachedChild") { try tooltipRowReceivesDeferredSelection(replace: true) },
        Case("HelpControlsTests.tooltipSpacersShareTheSameWidth") { try tooltipSpacersShareTheSameWidth() },
        Case("HelpControlsTests.linkHasNativeRoleAndFocus") { try linkHasNativeRoleAndFocus() },
    ]

    /// A button with a hidden title has the size and the place that AppKit gives it with
    /// the title.
    private static func hiddenTitleChangesNoPlace() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.timed(.mount) { [0] + element("ui-vstack", 1) }
        var id: UInt32 = 10
        let bezels = ["ui-button": ["push", "borderless", "toolbar", "accessory-bar", "circular"], "ui-menu-button": ["push", "borderless", "toolbar"]]
        for name in ["ui-button", "ui-menu-button", "ui-checkbox"] {
            for bezel in bezels[name] ?? [""] {
                for size in ["mini", "small", "regular", "large"] {
                    id += 2
                    var made: [UInt8] = [0] + element(name, id, in: 1)
                    made += attr("size", size, at: id)
                    made += attr("title-display", "hidden", at: id)
                    if name == "ui-button" {
                        made += attr("bezel", bezel, at: id)
                        made += attr("icon", "symbol:trash", at: id)
                        made += text("Remove tea", id + 1, in: id)
                    } else { made += attr("title", "Remove tea", at: id) }
                    if name == "ui-menu-button" {
                        made += attr("bezel", bezel, at: id)
                        made += attr("icon", "symbol:trash", at: id)
                    }
                    host.timed { made }
                    let button = try require(host.node(id).view as? NSButton, "Expected a button.")
                    @MainActor func place() -> [CGFloat] {
                        let size = button.intrinsicContentSize, insets = button.alignmentRectInsets
                        return [size.width, size.height, button.firstBaselineOffsetFromTop, insets.top, insets.left, insets.bottom, insets.right]
                    }
                    let without = place()
                    // A new title makes AppKit show it.
                    if let popup = button as? NSPopUpButton {
                        popup.item(at: 0)?.title = "Remove tea"
                        popup.synchronizeTitleAndSelectedItem()
                    } else { button.title = "Remove tea" }
                    button.imagePosition = .imageOnly
                    try check(place() == without, "\(name) \(bezel) \(size) has the place \(without), and \(place()) with its title.")
                }
            }
        }
    }

    private static func tooltipFollowsTheLabeledControl() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }

        host.timed(.mount) {
            batch(element("ui-tooltip", 1), attr("text", "Outer help", at: 1),
                  element("ui-hover", 2, in: 1),
                  element("ui-tooltip", 3, in: 2), attr("text", "Inner help", at: 3),
                  element("ui-labeled", 4, in: 3), attr("placement", "leading", at: 4),
                  element("ui-text", 5, in: 4), text("Name", 6, in: 5),
                  element("ui-text-field", 7, in: 4))
        }
        let stack = try require(host.node(4).view, "Expected a visible label stack.")
        let label = try require(host.node(5).view, "Expected a visible label.")
        let field = try require(host.node(7).view as? NSTextField, "Expected a titled field.")
        try check(host.shownView(host.node(1)) === stack, "Tooltips and hover should keep the labeled stack in layout.")
        host.node(2).listeners["hover"] = (handler: 1, kind: 0, policies: 0)
        for view in [stack, label, field] {
            try check(view.toolTip == "Inner help", "The tooltip should cover the stack and its children.")
            try check(host.primaryWindow.chain(under: view).first === host.node(2), "The original hover wrapper should own the hit.")
        }
        try check(NSAccessibility.unignoredChildren(from: [label]).isEmpty, "The label should stay out of the accessibility stops.")
        try hasHelp(field, "Inner help")
        let layouts = host.primaryWindow.work[.layoutPass]
        host.timed { batch(attr("text", "New outer help", at: 1), attr("text", "New inner help", at: 3)) }
        try hasHelp(field, "New inner help")
        try check(host.primaryWindow.work[.layoutPass] == layouts, "Tooltip changes should skip layout.")
        let namedField = try AccessibilityProbe.element(field).get()
        try check(namedField.hasPrefix(#"(text-field "Name""#) && namedField.contains(#":help "New inner help""#),
                  "The field should expose both its linked title and the innermost help.")

        host.timed { batch(remove(7), element("ui-text-area", 8, in: 4)) }
        let scroll = try require(host.node(8).view as? NSScrollView, "Expected a text area.")
        let document = try require(scroll.documentView, "Expected a text area's document view.")
        try hasHelp(field, nil)
        try check(field.cell?.accessibilityHelp() == nil, "The detached cell kept its help.")
        try check(scroll.toolTip == "New inner help", "The text area's scroll view should show the tooltip.")
        try hasHelp(document, "New inner help")
        try check(host.primaryWindow.chain(under: document).first === host.node(2), "The text area's hover owner changed.")

        host.timed { batch(attr("text", "", at: 3)) }
        try hasHelp(document, nil)
        try check(stack.toolTip == nil && label.toolTip == nil && scroll.toolTip == nil,
                  "Blank inner help should clear every tooltip even if an outer tooltip has text.")
        host.timed { batch(attr("text", "Temporary", at: 3)) }
        host.timed { batch(remove(1)) }
        try hasHelp(document, nil)
        try check(stack.toolTip == nil && label.toolTip == nil && scroll.toolTip == nil && host.tooltipTargets.isEmpty,
                  "Removing the wrappers should release the tooltip targets.")
    }

    private static func tooltipRowKeepsItsCellAndSelection() throws {
        try withRecordingHost { host in
            host.timed {
                batch(element("ui-list", 1), element("ui-hover", 2, in: 1),
                      element("ui-tooltip", 3, in: 2), attr("text", "Select this row", at: 3),
                      element("ui-row", 4, in: 3), listener("select", kind: 0, handler: 11, at: 4),
                      element("ui-text", 5, in: 4), text("Original", 6, in: 5))
            }
            let owner = host.node(1)
            let box = try require(owner.view as? ListBox, "Expected a list.")
            let row = host.node(2)
            let cell = try require(box.tableView(box.table, viewFor: nil, row: 0), "Expected the table cell.")
            let original = try require(host.node(4).view, "Expected a realized row view.")
            try check(box.rowModel.node(at: 0) === row && cell.subviews.first === original,
                      "The table should index the wrapper and present the wrapped row.")
            try hasHelp(original, "Select this row")
            try check(host.primaryWindow.form(owner).0.contains(":with-views 1"), "The dump must count the realized row.")
            let byText = host.locate("list-row", "Original", in: owner).nodes
            let byIndex = host.locate("list-row#", "1", in: owner).nodes
            try check(byText.count == 1 && byText.first === row && byIndex.count == 1 && byIndex.first === row,
                      "Text and numeric locators should both return the stored row wrapper.")
            let step = SpecSteps.Line(k: 1, verb: "select", fields: ["1", "list-row", "Original"])
            guard case .next = host.perform(step) else { throw ItfProblem("The spec could not select the row wrapper.") }
            try check(events == [QueuedEvent(node: 4, handler: 11, payload: [])], "Selection should reach the wrapped row's handler.")

            host.timed {
                batch(remove(4), element("ui-row", 7, in: 3),
                      element("ui-text", 8, in: 7), text("Replacement", 9, in: 8))
            }
            let replacement = try require(host.node(7).view, "Expected a replacement row view.")
            try check(box.rowModel.node(at: 0) === row && cell.subviews.first === replacement &&
                      box.tableView(box.table, viewFor: nil, row: 0) === cell,
                      "The existing table cell should show the replacement.")
            try hasHelp(original, nil)
            try hasHelp(replacement, "Select this row")

            host.timed { [0] + remove(7) }
            try check(cell.subviews.isEmpty && box.rowModel.node(at: 0) === row, "An empty wrapper should clear the cell and keep its index.")
            try check(host.primaryWindow.form(owner).0.contains(":with-views 0"), "The dump must report the cleared row.")
            try hasHelp(replacement, nil)

            host.timed { [0] + element("ui-row", 10, in: 3) }
            let added = try require(host.node(10).view, "Expected the new row view.")
            try check(cell.subviews.first === added && box.tableView(box.table, viewFor: nil, row: 0) === cell,
                      "A wrapper that gains a child should update its existing cell.")
            try hasHelp(added, "Select this row")
        }
    }

    private static func tooltipRowReceivesDeferredSelection(replace: Bool) throws {
        try withRecordingHost { host in
            host.timed {
                batch(element("ui-list", 1), attr("window-start", "2", at: 1), attr("view-rows", "3", at: 1),
                      element("ui-row", 5, in: 1))
            }
            let box = try require(host.node(1).view as? ListBox, "Expected a windowed list.")
            box.select(row: 0)
            try check(events.isEmpty, "A placeholder must wait for the row.")
            host.timed {
                batch(remove(5), attr("window-start", "0", at: 1),
                      element("ui-tooltip", 2, in: 1), attr("text", "Select this row", at: 2),
                      element("ui-row", 3, in: 2), listener("select", kind: 0, handler: 15, at: 3))
            }
            try check(events.isEmpty, "A deferred selection should wait for the list update to finish.")
            let selected = host.node(3)
            if replace {
                host.timed { batch(remove(3), element("ui-row", 4, in: 2), listener("select", kind: 0, handler: 16, at: 4)) }
            }
            try MainLoop.wait { host.pending.posted == 0 }
            if replace {
                try check(selected.parent == nil && events.isEmpty, "Selection should reach neither the detached row nor its replacement.")
            } else {
                try check(events == [QueuedEvent(node: 3, handler: 15, payload: [])],
                          "The deferred selection should reach the wrapped row's handler exactly once.")
            }
        }
    }

    private static func tooltipSpacersShareTheSameWidth() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.timed(.mount) {
            batch(element("ui-hstack", 1), element("ui-tooltip", 2, in: 1), element("ui-spacer", 3, in: 2),
                  element("ui-text", 4, in: 1), text("Centered", 5, in: 4), element("ui-spacer", 6, in: 1))
        }
        let wrapped = try require(host.node(3).view, "Expected the wrapped spacer.")
        let plain = try require(host.node(6).view, "Expected the plain spacer.")
        try check(plain.frame.width > 0 && abs(plain.frame.width - wrapped.frame.width) <= 1,
                  "The plain and wrapped spacers must share space equally.")
    }

    private static func linkHasNativeRoleAndFocus() throws {
        try withRecordingHost { host in
            host.timed {
                batch(element("ui-text-field", 3), element("ui-link", 1), text("Licence", 2, in: 1),
                      listener("click", kind: 10, handler: 21, at: 1))
            }
            let button = try require(host.node(1).view as? LinkButton, "Expected a native link button.")
            try check(button.accessibilityLabel() == "Licence" && button.accessibilityRole() == .link,
                      "VoiceOver should get the native link role and title.")
            let exposed = try require(NSAccessibility.unignoredDescendant(of: button) as? NSAccessibilityProtocol,
                                      "The link needs a visible accessibility element.")
            try check(exposed.accessibilityRole() == .link && exposed.accessibilityLabel() == "Licence",
                      "The accessibility hierarchy must expose the link role and title.")
            try check(button.contentTintColor == .linkColor && !button.isBordered, "A link uses the system link colour and no border.")
            let window = host.primaryWindow.window
            let field = try require(host.node(3).view, "Expected the preceding text field.")
            window.recalculateKeyViewLoop()
            // AppKit can insert a control's internal views into this loop.
            var next = field.nextKeyView
            var visited: Set<ObjectIdentifier> = [ObjectIdentifier(field)]
            while let view = next, view !== button, visited.insert(ObjectIdentifier(view)).inserted {
                next = view.nextKeyView
            }
            try check(next === button, "The link must join the key-view loop.")
            if NSApp.isFullKeyboardAccessEnabled {
                window.selectKeyView(following: field)
                try check(window.firstResponder === button, "Tab should reach the link with full keyboard access.")
            }
            try check(button.acceptsFirstResponder && window.makeFirstResponder(button), "The link must accept keyboard focus.")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let space = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
                window.sendEvent(try require(space, "Could not make a Space key event."))
            }
            try check(events == [QueuedEvent(node: 1, handler: 21, payload: [0, 0])],
                      "Space should reach the link's actual engine handler exactly once.")
            host.timed { [0] + attr("enabled", "false", at: 1) }
            try check(!button.isEnabled && !button.acceptsFirstResponder, "A disabled link should stop accepting focus.")
        }
    }
}
