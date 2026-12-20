import AppKit

@MainActor
enum NativeFieldsTests {
    private static var events: [QueuedEvent] = []
    private static var submitResponse: EngineStubResults?
    private static let form: UInt32 = 1
    private static let secure: UInt32 = 2
    private static let search: UInt32 = 3
    private static let combo: UInt32 = 4

    static let cases = [
        Case("NativeFieldsTests.secureFieldRedactsWhileEditing") {
            try withFields { host in
                let node = host.node(secure)
                let field = try require(node.view as? NSSecureTextField, "Expected a native secure text field.")
                let window = host.primaryWindow.window
                let fixture = "sample apricot"
                try check(host.primaryWindow.form(node).0 == #"secure-field "Password" :filled #f"#,
                          "An empty secure field should report its label and filled flag.")
                let editor = try startEditing(field, in: window)
                editor.insertText(fixture, replacementRange: editor.selectedRange())
                try check(events == [event(secure, fixture)], "The engine should get a secure edit exactly once.")
                try check(host.primaryWindow.form(node).0 == #"secure-field "Password" :filled #t"# &&
                          !host.primaryWindow.dumpWindow().joined().contains(fixture) && host.shown(node).isEmpty,
                          "Tree, dump and shown text must redact the secure edit.")
                let accessibility = try AccessibilityProbe.element(field).get()
                let tree = try AccessibilityProbe.window(window).joined()
                try check(accessibility.contains(#"text-field "Password""#) && !accessibility.contains(":value") &&
                          !tree.contains(fixture), "Accessibility observations must keep the label and redact the secure edit.")
                let exposed = try require(NSAccessibility.unignoredDescendant(of: field) as? NSAccessibilityProtocol,
                                          "Expected an accessible secure field.")
                try check(exposed.accessibilitySubrole()?.rawValue == "AXSecureTextField",
                          "The native field must retain its secure accessibility subrole.")
                let value = exposed.accessibilityValue() as? String ?? ""
                // AppKit uses a private glyph for the mask on some macOS versions.
                try check(value.isEmpty || (value.count == fixture.count && Set(value).count == 1 && !value.contains(fixture)),
                          "The native secure accessibility value must be absent or masked.")
                try check(host.locate("secure-field", "Password", in: host.root).nodes.first === node &&
                          host.locate("secure-field#", "1", in: host.root).nodes.first === node &&
                          host.locate("text", fixture, in: host.root).nodes.isEmpty,
                          "Secure fields should be locatable by their label or position.")
                try submit(editor, after: secure)
            }
        },
        Case("NativeFieldsTests.nativeSearchClearAndReturnFireOnce") {
            try withFields { host in
                let node = host.node(search)
                let field = try require(node.view as? NSSearchField, "Expected a native search field.")
                let window = host.primaryWindow.window
                let editor = try startEditing(field, in: window)
                editor.insertText("north", replacementRange: editor.selectedRange())
                try check(events == [event(search, "north")], "Native search typing must send the full query once.")
                try submit(editor, after: search)
                try clickCancel(field, in: window)
                try check(field.stringValue.isEmpty && events == [event(search, "north"), event(form, ""), event(search, "")],
                          "The native cancel button must send exactly one empty edit even without an engine echo.")

                host.setAttr(node, "value", "east")
                try step(host, "clear", ["1", "search-field", "Find cities"])
                try step(host, "clear", ["1", "search-field", ""])
                try check(field.stringValue.isEmpty &&
                          events == [event(search, "north"), event(form, ""), event(search, ""), event(search, "")],
                          "The two spec clears should send only one edit.")
            }
        },
        Case("NativeFieldsTests.nativeFocusReferences") {
            try withFields(searchInScroll: true) { host in
                let owner = host.primaryWindow
                let window = owner.window
                let searchNode = host.node(search)
                let searchField = try require(searchNode.view as? NSSearchField, "Expected a native search field.")
                @MainActor func ref(_ operation: UInt8, _ reference: UInt32) {
                    var batch: [UInt8] = [0, 18, operation]
                    Wire.putU32(&batch, reference)
                    host.apply(batch)
                }

                let scroll = try require(searchField.enclosingScrollView as? ScrollBox, "Expected the search field inside its own scroll view.")
                let document = try require(scroll.documentView, "Expected a scrollable document.")
                @MainActor func fieldIsVisible() -> Bool {
                    scroll.documentVisibleRect.contains(searchField.convert(searchField.bounds, to: document))
                }
                try check(!fieldIsVisible(), "The search field should start below the viewport.")
                host.setAttr(searchNode, "value", "Paris café")
                ref(1, search)
                try check(owner.focusResponder === searchField && fieldIsVisible(),
                          "Focus must reveal the field within the nested scroll view.")
                let editor = try require(searchField.currentEditor() as? NSTextView, "Expected the search field's native editor.")
                editor.setSelectedRange(NSRange(location: 1, length: 2))
                ref(3, search)
                try check(owner.focusResponder === searchField && editor.selectedRange() == NSRange(location: 0, length: 10),
                          "SelectText must select the entire native field editor, even when it already has focus.")

                ref(2, combo)
                try check(owner.focusResponder === searchField, "Blur must leave another control's field editor focused.")
                ref(2, search)
                try check(owner.focusResponder == nil, "Blur must resign the target's field editor.")
                ref(5, search)
                try check(owner.focusResponder === searchField, "REF op 5 must focus the target.")

                let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                     styleMask: [.titled], backing: .buffered, defer: true)
                window.orderFront(nil)
                window.beginSheet(sheet, completionHandler: nil)
                defer {
                    window.endSheet(sheet)
                    window.orderOut(nil)
                }
                let before = owner.focusResponder
                try check(window.attachedSheet === sheet && !window.isKeyWindow,
                          "Expected an attached sheet on the non-key owner window.")
                ref(1, combo)
                ref(2, search)
                try check(owner.focusResponder === before, "REF must preserve the owner window's responder while a sheet is attached.")
            }
        },
        Case("NativeFieldsTests.nativeComboSelectionAndFreeText") {
            try withFields { host in
                let node = host.node(combo)
                let field = try require(node.view as? NSComboBox, "Expected a native combo box.")
                try check(field.completes && !field.usesDataSource && field.numberOfItems == 2,
                          "Suggestions should be installed in the native combo box with completion enabled.")
                host.setAttr(node, "value", "Old")
                field.selectItem(at: 1)
                try check(events == [event(combo, "Paris")], "Selection should send the item text even before AppKit changes stringValue.")
                try step(host, "choose-at", ["1", "combo-box#", "1", "North Sydney"])
                try check(host.shown(node) == "North Sydney" && events.last == event(combo, "North Sydney"),
                          "A located choose should display and send the matching suggestion.")
                switch host.perform(.init(k: 1, verb: "choose-at", fields: ["1", "combo-box", "City", "Missing"])) {
                case .failed(_, let located):
                    try check(located?.candidates == ["North Sydney", "Paris"], "The failure should list available suggestions.")
                default:
                    throw ItfProblem("Choosing a missing suggestion should fail.")
                }

                host.setAttr(node, "value", "North Sydney")
                host.setAttr(node, "suggestions", "")
                try check(field.numberOfItems == 0 && field.stringValue == "North Sydney" && events.count == 2,
                          "An empty suggestion list should preserve the editable value without sending an edit.")
                let editor = try startEditing(field, in: host.primaryWindow.window)
                editor.selectAll(nil)
                editor.insertText("Kyoto", replacementRange: editor.selectedRange())
                try check(events.last == event(combo, "Kyoto") && events.count == 3,
                          "Native combo typing should accept text absent from the suggestions.")
                try submit(editor, after: combo)
            }
        },
        Case("NativeFieldsTests.keyboardEditsAndSubmits") {
            try withFields { host in
                let window = host.primaryWindow.window
                let searchField = try require(host.node(search).view as? NSSearchField, "Expected a native search field.")
                let searchEditor = try startEditing(searchField, in: window)
                searchEditor.insertText("north", replacementRange: searchEditor.selectedRange())
                window.sendEvent(try key("\u{1b}", code: 53, in: window))
                try check(searchField.stringValue.isEmpty && events == [event(search, "north"), event(search, "")],
                          "Escape should clear the focused search field once and leave its editor active.")
                try check(searchField.currentEditor() === searchEditor, "Escape should keep focus in the search field.")

                let secureField = try require(host.node(secure).view as? NSSecureTextField, "Expected a native secure field.")
                let secureEditor = try startEditing(secureField, in: window)
                let fixture = "sample"
                secureEditor.insertText(fixture, replacementRange: secureEditor.selectedRange())
                window.sendEvent(try key("\r", code: 36, in: window))
                try check(events == [event(search, "north"), event(search, ""), event(secure, fixture), event(form, "")],
                          "Return should submit the focused secure field's form once.")
            }
        },
        Case("NativeFieldsTests.keyboardCompletesAndChoosesComboSuggestion") {
            try withFields { host in
                let window = host.primaryWindow.window
                let node = host.node(combo)
                let field = try require(node.view as? NSComboBox, "Expected a native combo box.")
                host.setAttr(node, "suggestions", "North Sydney\nParis\nRome")
                let editor = try startEditing(field, in: window)
                window.sendEvent(try key("P", code: 35, in: window))
                try check(field.stringValue == "Paris" && editor.selectedRange() == NSRange(location: 1, length: 4) &&
                          events.last == event(combo, "Paris"), "Typing P should complete Paris and select the suggested suffix.")

                window.sendEvent(try key("\r", code: 36, in: window))
                try check(events.last == event(form, ""), "Return should submit the form with the completed suggestion.")
                let previous = events.count
                host.specSteps = SpecSteps("roc-spec 1\n")
                for arrow in ["ArrowDown", "ArrowUp", "ctrl+n", "ctrl+p", "\u{f701}"] {
                    guard case .failed(let reason, _) = host.perform(.init(k: 1, verb: "press", fields: [arrow])),
                          reason.contains("choose") else {
                        throw ItfProblem("A spec must not open a live suggestion popup with \(arrow).")
                    }
                }
                host.specSteps = nil
                try chooseNextSuggestion(in: window)
                try check(Array(events.dropFirst(previous)) == [event(combo, "Rome"), event(form, "")],
                          "Down and Return should send the selected item and submit the form once.")
                try check(field.indexOfSelectedItem == 2 && field.stringValue == "Rome",
                          "Return should commit the highlighted suggestion to the native editor.")
            }
        },
        Case("NativeFieldsTests.comboSubmitCanClearTheEditor") {
            try withFields(clearComboOnSubmit: true) { host in
                let window = host.primaryWindow.window
                let field = try require(host.node(combo).view as? NSComboBox, "Expected a native combo box.")
                let button = try require(host.node(5).view as? NSButton, "Expected the form's submit button.")
                try check(button.keyEquivalent == "\r", "The submit button should be the default button.")
                host.setAttr(host.node(combo), "suggestions", "North Sydney\nParis\nRome")
                _ = try startEditing(field, in: window)
                window.sendEvent(try key("P", code: 35, in: window))
                let previous = events.count
                try chooseNextSuggestion(in: window)
                try check(Array(events.dropFirst(previous)) == [event(combo, "Rome"), event(form, "")],
                          "A form with a default button should submit exactly once after the selection.")
                try check(field.stringValue.isEmpty && (field.currentEditor()?.string ?? "").isEmpty,
                          "AppKit must keep the value returned by the submit handler.")
            }
        },
        Case("NativeFieldsTests.captureCountsSecureEdits") {
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".db")
            let capture = try Observe(options: .init(detail: .full, lossless: true, destination: output.path),
                                      onFailure: { print($0) }, onLimit: {})
            defer {
                capture.stop()
                try? FileManager.default.removeItem(at: output)
            }
            let initialValue = "seeded sample text"
            let fixture = "orchard sample text"
            try capture.withTestRecording {
                try withFields(secureValue: initialValue) { host in
                    try step(host, "fill", ["1", "secure-field", "Password", fixture])
                    try check(events == [event(secure, fixture)], "The captured secure input should reach the engine.")
                }
            }
            capture.stop()
            let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.reader)
            let turns = try db.prepare("SELECT payload_bytes FROM turns WHERE kind='event' AND node=2")
            try check(try turns.step() && turns.integer(0) == Int64(fixture.utf8.count) && !turns.step(),
                      "The capture should have just the input byte count.")
            let paths = try db.prepare("SELECT changed_paths FROM syncs WHERE instr(changed_paths, 'ui-secure-field') > 0")
            try check(try paths.step() && paths.text(0)?.contains("ui-form/ui-secure-field") == true &&
                      paths.text(0)?.contains("ui-form/ui-search-field") == true &&
                      paths.text(0)?.contains("ui-form/ui-combo-box") == true,
                      "Capture paths should include the new allowlisted field names.")
            let bytes = try Data(contentsOf: output)
            try check(bytes.range(of: Data(fixture.utf8)) == nil && bytes.range(of: Data(initialValue.utf8)) == nil,
                      "Capture bytes must omit the secure input and command value.")
        },
    ]

    private static func startEditing(_ field: NSTextField, in window: NSWindow) throws -> NSTextView {
        window.makeKeyAndOrderFront(nil)
        try check(window.makeFirstResponder(field), "The native field must accept keyboard focus.")
        return try require(field.currentEditor() as? NSTextView, "Expected the field to have an active editor.")
    }

    private static func submit(_ editor: NSTextView, after field: UInt32) throws {
        let previous = events.count
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try check(events.count == previous + 1 && events.last == event(form, ""),
                  "Return in field \(field) should submit the form once without an extra input.")
    }

    private static func key(
        _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                    "Could not make a native key event.")
    }

    private static func chooseNextSuggestion(in window: NSWindow) throws {
        let down = try key("\u{f701}", code: 125, modifiers: [.function, .numericPad], in: window)
        let enter = try key("\r", code: 36, in: window)
        let dismiss = Timer(timeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated {
                if let escape = try? key("\u{1b}", code: 53, in: window) {
                    NSApp.postEvent(escape, atStart: false)
                }
            }
        }
        RunLoop.current.add(dismiss, forMode: .eventTracking)
        RunLoop.current.add(dismiss, forMode: .common)
        defer { dismiss.invalidate() }
        // The first Down opens the popup. Its tracking loop reads the queued Down and Return.
        NSApp.postEvent(enter, atStart: true)
        NSApp.postEvent(down, atStart: true)
        window.sendEvent(down)
    }

    private static func clickCancel(_ field: NSSearchField, in window: NSWindow) throws {
        let cell = try require(field.cell as? NSSearchFieldCell, "Expected native search cell.")
        let rect = cell.cancelButtonRect(forBounds: field.bounds)
        try check(!rect.isEmpty, "The native search field should lay out the cancel button.")
        let position = field.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, pressure: Float) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: position, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: pressure),
                        "Could not make a native mouse event.")
        }
        let down = try mouse(.leftMouseDown, pressure: 1)
        let up = try mouse(.leftMouseUp, pressure: 0)
        NSApp.postEvent(up, atStart: true)
        field.mouseDown(with: down)
    }

    private static func step(_ host: Host, _ verb: String, _ fields: [String]) throws {
        guard case .next = host.perform(.init(k: 1, verb: verb, fields: fields)) else {
            throw ItfProblem("The spec \(verb) step failed.")
        }
    }

    private static func event(_ node: UInt32, _ text: String) -> QueuedEvent {
        QueuedEvent(node: node, handler: node + 10, payload: Array(text.utf8))
    }

    private static func withFields(secureValue: String? = nil, clearComboOnSubmit: Bool = false, searchInScroll: Bool = false, _ body: (Host) throws -> Void) throws {
        var batch: [UInt8] = [0]
        func element(_ id: UInt32, _ parent: UInt32, _ name: String) {
            batch.append(8)
            for word in [id, parent, 0] { Wire.putU32(&batch, word) }
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, name)
            batch.append(0)
        }
        func attr(_ id: UInt32, _ name: String, _ value: String) {
            batch.append(9)
            Wire.putU32(&batch, id)
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, name)
            batch.append(1)
            Wire.putStr(&batch, value)
        }
        func listen(_ id: UInt32, _ name: String) {
            batch.append(11)
            Wire.putU32(&batch, id)
            Wire.putU32(&batch, id + 10)
            Wire.putStr(&batch, name)
            batch.append(0)
            Wire.putU32(&batch, 0)
        }
        element(form, 0, "ui-form")
        listen(form, "submit")
        let innerScroll: UInt32 = 6
        if searchInScroll {
            element(innerScroll, form, "ui-scroll")
            attr(innerScroll, "height", "fixed:80")
            element(7, innerScroll, "ui-box")
            attr(7, "height", "fixed:200")
        }
        for (id, kind, label) in [(secure, "secure-field", "Password"), (search, "search-field", "Find cities"), (combo, "combo-box", "City")] {
            element(id, searchInScroll && id == search ? innerScroll : form, "ui-\(kind)")
            attr(id, "label", label)
            attr(id, "width", "at-least:220")
            listen(id, "input")
        }
        if clearComboOnSubmit {
            element(5, form, "ui-button")
            attr(5, "role", "default")
            attr(5, "submit", "")
        }
        if let secureValue { attr(secure, "value", secureValue) }
        attr(combo, "suggestions", "North Sydney\nParis")

        var stub = HostSplitTests.mountStub(batch: batch)
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                let event = QueuedEvent(node: node, handler: handler, payload: payload.bytes)
                NativeFieldsTests.events.append(event)
                // The stub snapshots its result before this callback. Prepare the next
                // turn to clear the field when the selected suggestion is submitted.
                if let response = NativeFieldsTests.submitResponse, event == NativeFieldsTests.event(NativeFieldsTests.combo, "Rome") {
                    roc_test_engine_set_results(response)
                }
            }
            payload.releaseBytes()
        }
        batch = [0]
        attr(combo, "value", "")
        let reset = RocList.ownedBytes(batch)
        if clearComboOnSubmit {
            var response = stub
            response.event.cmds = reset
            submitResponse = response
        }
        let host = HostSplitTests.makeHost()
        defer {
            host.stop()
            submitResponse = nil
            reset.releaseBytes()
            events.removeAll()
            stub.keys.releaseBytes()
            stub.`init`.cmds.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        host.start()
        try body(host)
    }
}
