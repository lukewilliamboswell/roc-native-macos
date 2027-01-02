import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum NativeFieldsTests {
    private static var events: [QueuedEvent] = []
    private static var replies: [RocList] = []
    private static var clearsOnSubmit = false
    private static let form: UInt32 = 1
    private static let secure: UInt32 = 2
    private static let search: UInt32 = 3
    private static let combo: UInt32 = 4

    static let cases: [Case] = [
        Case("NativeFieldsTests.selectableLabelKeepsAndClearsSelection") {
            try AlertTests.withHost(deferredWindow: false) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-vstack", 3, in: 0)
                batch += AlertTests.elem("ui-text", 1, in: 3)
                batch += AlertTests.text("\u{00E9}clair", 2, in: 1)
                host.apply(batch)
                let node = host.node(1)
                let label = try require(node.view as? Label, "Missing the label.")
                let window = host.primaryWindow.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                try check(!label.isSelectable && !label.isEditable, "Ordinary text must remain a label.")
                host.setAttr(node, "selectable", "true")
                try check(label.isSelectable && !label.isEditable && label.acceptsFirstResponder && label.canBecomeKeyView,
                          "Selectable text must remain read-only and accept keyboard focus.")
                host.primaryWindow.syncFocus()
                try check(host.primaryWindow.keyViewLoop().contains { $0 === label }, "Selectable text is absent from the key loop.")
                try check(host.primaryWindow.focus(node), "Selectable text did not accept focus.")
                let editor = try require(label.currentEditor() as? NSTextView, "Missing the field editor.")
                try check(!editor.isEditable, "The field editor must be read-only.")
                editor.setSelectedRange(NSRange(location: 0, length: 1))
                let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
                let cut = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
                try check(Menus.target(of: copy, in: window) === editor, "Copy did not target the active field editor.")
                try check(Menus.isAvailable(copy, in: window) && !Menus.isAvailable(cut, in: window),
                          "A selection must enable Copy but not Cut.")
                let board = Clipboard.ownBoard()
                defer { board.releaseGlobally() }
                try check(editor.writeSelection(to: board, types: editor.writablePasteboardTypes),
                          "The editor did not export its selection.")
                let exported = try require(board.string(forType: .string), "The selection has no plain text.")
                try check(Array(exported.utf16) == Array("\u{00E9}".utf16), "The exported selection differs.")
                editor.selectAll(nil)
                try check(editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count),
                          "Select All must select the entire text.")
                editor.setSelectedRange(NSRange(location: 0, length: 1))
                host.setAttr(node, "color", "red")
                _ = label.show("\u{00E9}clair")
                try check(editor.selectedRange() == NSRange(location: 0, length: 1), "Equal text lost its selection.")
                _ = label.show("e\u{0301}clair")
                try check(Array(editor.string.utf16) == Array("e\u{0301}clair".utf16)
                          && editor.selectedRange().length == 0 && window.firstResponder === editor,
                          "A changed Unicode representation must clear the selection without moving focus.")
                editor.setSelectedRange(NSRange(location: 0, length: 2))
                host.setAttr(node, "selectable", nil)
                try check(!label.isSelectable && label.currentEditor() == nil,
                          "Disabling selection must end the field editor.")
            }
        },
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
                          "The native cancel button must send exactly one empty edit.")

                host.setAttr(node, "value", "east")
                try step(host, "clear", ["1", "search-field", "Find cities"])
                try step(host, "clear", ["1", "search-field", ""])
                try check(field.stringValue.isEmpty &&
                          events == [event(search, "north"), event(form, ""), event(search, ""), event(search, "")],
                          "The two spec clears should send only one edit.")
            }
        },
        Case("NativeFieldsTests.aPlainSearchFieldTypesBesideItsSymbol") {
            for size in ["mini", "small", "regular", "large"] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }
                host.apply([[0], AlertTests.elem("ui-vstack", 3, in: 0), AlertTests.elem("ui-search-field", 1, in: 3), AlertTests.attr("label", "Find", at: 1),
                            AlertTests.attr("size", size, at: 1), AlertTests.attr("border", "none", at: 1), AlertTests.attr("value", "teapot", at: 1)].flatMap { $0 })
                let window = host.primaryWindow.window
                window.contentView?.layoutSubtreeIfNeeded()
                let field = try require(host.node(1).view as? NSSearchField, "Missing the search field."), cell = try require(field.cell as? NSSearchFieldCell, "Missing its cell.")
                try check(window.makeFirstResponder(field), "The search field takes no focus.")
                window.contentView?.layoutSubtreeIfNeeded()
                let editor = try require(field.currentEditor(), "Missing the editor.")
                let place = editor.convert(editor.visibleRect, to: field)
                let (symbol, clear) = (cell.searchButtonRect(forBounds: field.bounds), cell.cancelButtonRect(forBounds: field.bounds))
                try check(place.minX >= symbol.maxX - 2 && place.maxX <= clear.minX + 3 && place.width > 0, "At \(size) the editor is \(place), between \(symbol) and \(clear).")
            }
        },
        Case("NativeFieldsTests.fieldsWithoutABezelStartTheirTextAtOnePlace") {
            let kinds = ["text-field", "secure-field", "combo-box", "token-field", "text-area"]
            for size in ["mini", "small", "regular", "large"] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }
                var page: [[UInt8]] = [[0], AlertTests.elem("ui-vstack", 9, in: 0)]
                for (index, kind) in kinds.enumerated() {
                    let id = UInt32(index + 1)
                    page += [AlertTests.elem("ui-" + kind, id, in: 9), AlertTests.attr("width", "fixed:200", at: id), AlertTests.attr("border", "none", at: id), AlertTests.attr("background", "clear", at: id),
                             AlertTests.attr("color", "adaptive:ff0000:ff0000", at: id), AlertTests.attr(kind == "token-field" ? "tokens" : "value", "HHHH", at: id)]
                    if kind == "token-field" { page.append(AlertTests.attr("style", "plain-squared", at: id)) }
                    page.append(kind == "text-area" ? AlertTests.attr("height", "fixed:60", at: id) : AlertTests.attr("size", size, at: id))
                }
                host.apply(page.flatMap { $0 })
                let content = try require(host.primaryWindow.window.contentView, "Missing the content.")
                content.layoutSubtreeIfNeeded()
                /// The ink in a part of a field, from the edge by which the host places it.
                @MainActor func ink(_ view: NSView, from start: CGFloat, to end: CGFloat) throws -> NSRect {
                    let placed = view.alignmentRect(forFrame: view.bounds)
                    let part = NSRect(x: placed.minX + start, y: placed.minY, width: end - start, height: min(placed.height, 24))
                    let bitmap = try require(view.bitmapImageRepForCachingDisplay(in: part), "No bitmap.")
                    view.cacheDisplay(in: part, to: bitmap)
                    let scale = CGFloat(bitmap.pixelsWide) / part.width
                    var (left, right, top, bottom) = (bitmap.pixelsWide, -1, bitmap.pixelsHigh, -1)
                    for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
                        (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                    } }
                    return NSRect(x: start + CGFloat(left) / scale, y: CGFloat(top) / scale, width: CGFloat(right + 1 - left) / scale, height: CGFloat(bottom + 1 - top) / scale)
                }
                let text = try require(host.node(1).view, "Missing the text field."), usual = try ink(text, from: 0, to: 30)
                for id in 2...5 as ClosedRange<UInt32> {
                    let kind = kinds[Int(id) - 1], view = try require(host.node(id).view, "Missing the \(kind).")
                    if kind == "text-area" { guard size == "regular" else { continue } }
                    let shown = try ink(view, from: 0, to: 30)
                    let pixel = 1.0 / max(1.0, host.primaryWindow.window.backingScaleFactor)
                    try check(abs(shown.minX - usual.minX) <= pixel && (kind == "secure-field" || abs(shown.maxY - usual.maxY) <= pixel), "The text of a \(size) \(kind) is at \(shown), and that of a text field at \(usual).")
                    guard kind != "text-area" else { continue }
                    try check(view.alignmentRect(forFrame: view.frame).height == text.alignmentRect(forFrame: text.frame).height && view.firstBaselineOffsetFromTop == text.firstBaselineOffsetFromTop,
                              "A \(size) \(kind) is \(view.alignmentRect(forFrame: view.frame).height) high, with its line at \(view.firstBaselineOffsetFromTop).")
                    if kind == "combo-box" {
                        let arrows = try ink(view, from: 180, to: 200)
                        try check(arrows.width > 2 && abs(arrows.midY - shown.midY) <= max(0.75, pixel), "The arrows of a \(size) combo box are at \(arrows), beside the text at \(shown).")
                    }
                }
                // A background fills the room, and a bezel needs it.
                for (name, value) in [("background", "teal"), ("border", nil)] as [(String, String?)] {
                    for id in [3, 4] as [UInt32] {
                        host.setAttr(host.node(id), name, value)
                        let field = try require(host.node(id).view as? NSTextField, "Missing the field.")
                        try check(field.alignmentRectInsets.left <= 3, "With \(name) \(value ?? "usual") a \(kinds[Int(id) - 1]) has its room outside: \(field.alignmentRectInsets).")
                    }
                }
            }
        },
        Case("NativeFieldsTests.disabledTextIsAsFaintInEveryField") {
            for (kind, value) in [("text-field", "value"), ("secure-field", "value"), ("search-field", "value"), ("combo-box", "value"), ("token-field", "tokens"), ("text-area", "value")] {
                let host = HostSplitTests.makeHost()
                defer { host.stop() }
                host.apply([[0], AlertTests.elem("ui-vstack", 3, in: 0), AlertTests.elem("ui-" + kind, 1, in: 3), AlertTests.attr("label", "Name", at: 1), AlertTests.attr("size", "large", at: 1),
                            AlertTests.attr("width", "fixed:300", at: 1), AlertTests.attr("border", "none", at: 1), AlertTests.attr("background", "clear", at: 1), AlertTests.attr("color", "adaptive:ff0000:ff0000", at: 1),
                            AlertTests.attr(value, "HHHHHHHH", at: 1)].flatMap { $0 })
                if kind == "token-field" { host.setAttr(host.node(1), "style", "plain-squared") }
                if kind == "text-area" { host.apply([0] + AlertTests.attr("height", "fixed:60", at: 1)) }
                let content = try require(host.primaryWindow.window.contentView, "Missing the content."), field = try require(host.node(1).view, "Missing the \(kind).")
                // Between the symbol of a search field and the arrows of a combo box.
                let part = NSRect(x: 30, y: 0, width: 24, height: 24)
                /// The most that a pixel has of the text.
                @MainActor func shown() throws -> Double {
                    content.layoutSubtreeIfNeeded()
                    let bitmap = try require(field.bitmapImageRepForCachingDisplay(in: part), "No bitmap.")
                    field.cacheDisplay(in: part, to: bitmap)
                    return (0..<bitmap.pixelsHigh).flatMap { y in (0..<bitmap.pixelsWide).map { x in Double(bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) } }.max() ?? 0
                }
                let usual = try shown()
                host.setAttr(host.node(1), "enabled", "false")
                let share = try shown() / usual
                try check(usual > 0.6 && abs(share - ButtonFace.disabledOpacity) < 0.08, "A disabled \(kind) shows \(share) of its text, of which \(usual) shows else.")
                host.setAttr(host.node(1), "enabled", "true")
                try check(try shown() == usual, "The text of a \(kind) stays faint.")
            }
        },
        Case("NativeFieldsTests.specReportsClippedUntilScrollTo") {
            try withFields(searchInScroll: true) { host in
                let target = ["1", "search-field", "Find cities"]
                let before = try specObservation(host, "find", target)
                try check(before.contains("|count 1") && before.contains("|clipped true"),
                          "The native driver must report the mounted search field as clipped.")
                try step(host, "scroll-to", target)
                let after = try specObservation(host, "find", target)
                try check(after.contains("|count 1") && !after.contains("|clipped true"),
                          "The native driver must report the same search field as visible after scrolling.")
                try check(!after.contains("|detached true"), "The search field is on the window.")
                try require(host.node(search).view, "Expected a native search field.").removeFromSuperview()
                try check(specObservation(host, "find", target).contains("|detached true"), "The driver must report a field that is on no window.")
            }
        },
        Case("NativeFieldsTests.textScrollIsAKeyboardStop") {
            try withFields(textInScroll: true) { host in
                let owner = host.primaryWindow
                let scroll = try require(host.node(6).view as? ScrollBox, "Expected a native scroll area.")
                try check(owner.keyViewLoop().contains { $0 === scroll } && owner.setFocus(scroll),
                          "The overflowing text-only scroll area must accept focus.")
                try check(AccessibilityProbe.role(scroll.accessibilityRole()?.rawValue) == "scroll-area",
                          "The native scroll area must retain its AppKit accessibility role.")
                try check(scroll.focusRingType == .exterior && scroll.focusRingMaskBounds == scroll.bounds,
                          "The native scroll area's focus ring must outline the viewport.")
                try step(host, "press", ["ArrowDown"])
                try check(scroll.documentVisibleRect.minY == 32 && owner.focusResponder === scroll,
                          "Arrow Down must move the viewport while preserving focus.")
                try step(host, "press", ["PageDown"])
                try check(scroll.documentVisibleRect.minY == 112, "Page Down must advance one viewport.")
            }
        },
        Case("NativeFieldsTests.nestedScrollKeysReachEnclosingArea") {
            try withFields(textInScroll: true, wrapScroll: true) { host in
                let owner = host.primaryWindow
                let inner = try require(host.node(6).view as? ScrollBox, "Expected the inner scroll area.")
                let outer = try require(host.node(10).view as? ScrollBox, "Expected the outer scroll area.")
                let stops = owner.keyViewLoop().compactMap { $0 as? ScrollBox }
                try check(stops.count == 1 && stops.first === inner && owner.setFocus(inner),
                          "Only the inner scroll area must supply a Tab stop.")
                let innerEnd = inner.document.bounds.height - inner.documentVisibleRect.height
                let outerEnd = outer.document.bounds.height - outer.documentVisibleRect.height
                try check(innerEnd > 32 && outerEnd > 80 && outer.document.bounds.width > outer.documentVisibleRect.width + 32,
                          "Both viewports must overflow vertically, with room to scroll sideways in the outer area.")

                try step(host, "press", ["ArrowDown"])
                try check(inner.documentVisibleRect.minY == 32 && outer.documentVisibleRect.minY == 0,
                          "Arrow Down must move the inner viewport first.")
                inner.scrollDocument(to: NSPoint(x: 0, y: innerEnd - 16))
                try step(host, "press", ["ArrowDown"])
                try check(inner.documentVisibleRect.minY == innerEnd && outer.documentVisibleRect.minY == 0,
                          "A partial move at the inner boundary must stay in the inner viewport.")
                try step(host, "press", ["ArrowDown"])
                try check(outer.documentVisibleRect.minY == 32 && inner.documentVisibleRect.minY == innerEnd,
                          "Arrow Down at the inner bottom must move the outer viewport.")
                try step(host, "press", ["PageDown"])
                try check(outer.documentVisibleRect.minY == 32 + outer.documentVisibleRect.height,
                          "Page Down at the inner bottom must advance the outer viewport by one page.")
                try step(host, "press", ["End"])
                try check(outer.documentVisibleRect.minY == outerEnd,
                          "End at the inner bottom must reach the outer bottom.")

                inner.scrollDocument(to: .zero)
                try step(host, "press", ["ArrowUp"])
                try check(outer.documentVisibleRect.minY == outerEnd - 32 && inner.documentVisibleRect.minY == 0,
                          "Arrow Up at the inner top must move the outer viewport.")
                try step(host, "press", ["PageUp"])
                try check(outer.documentVisibleRect.minY == outerEnd - 32 - outer.documentVisibleRect.height,
                          "Page Up at the inner top must move the outer viewport back by one page.")
                try step(host, "press", ["Home"])
                try check(outer.documentVisibleRect.minY == 0,
                          "Home at the inner top must reach the outer top.")

                try step(host, "press", ["ArrowRight"])
                try check(outer.documentVisibleRect.minX == 32 && inner.documentVisibleRect.minX == 0,
                          "Arrow Right must reach the outer viewport from a vertical-only inner area.")
                try step(host, "press", ["shift+PageDown"])
                let expectedX = min(32 + outer.documentVisibleRect.width,
                                    outer.document.bounds.width - outer.documentVisibleRect.width)
                try check(outer.documentVisibleRect.minX == expectedX,
                          "Shift-Page Down must page the outer viewport sideways.")
                try step(host, "press", ["shift+PageUp"])
                try step(host, "press", ["ArrowLeft"])
                try check(outer.documentVisibleRect.minX == 0 && owner.focusResponder === inner,
                          "Leftward scrolling must reach the outer start while focus stays on the inner area.")
            }
        },
        Case("NativeFieldsTests.nativeFocusReferences", process: .own) {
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
                try check(!scroll.acceptsFirstResponder && !owner.keyViewLoop().contains { $0 === scroll },
                          "The field must supply the key stop for its scroll area.")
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
                try MainLoop.wait { host.pending.posted == 0 }
                try step(host, "choose-at", ["1", "combo-box#", "1", "North Sydney"])
                try check(host.shown(node) == "North Sydney" && events.last == event(combo, "North Sydney"),
                          "A located choose should display and send the matching suggestion.")
                try MainLoop.wait { host.pending.posted == 0 }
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
        Case("NativeFieldsTests.submitButtonAction") {
            try withFields(clearComboOnSubmit: true) { host in
                let button = try require(host.node(5).view as? NSButton, "Expected a submit button.")
                let selector = try require(button.action, "Expected a native submit action.")
                let previous = events.count
                try check(button.sendAction(selector, to: button.target), "The submit button lost its action target.")
                try check(Array(events.dropFirst(previous)) == [event(form, "")],
                          "Activating a submit button should submit the form exactly once.")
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

    static func specObservation(_ host: Host, _ verb: String, _ fields: [String]) throws -> [String] {
        let pipe = Pipe()
        let original = dup(STDOUT_FILENO)
        try check(original >= 0, "Could not save standard output.")
        defer { close(original) }
        fflush(__stdoutp)
        try check(dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO) >= 0,
                  "Could not capture spec output.")
        do {
            defer {
                fflush(__stdoutp)
                dup2(original, STDOUT_FILENO)
                pipe.fileHandleForWriting.closeFile()
            }
            try step(host, verb, fields)
        }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").map(String.init)
    }

    private static func step(_ host: Host, _ verb: String, _ fields: [String]) throws {
        guard case .next = host.perform(.init(k: 1, verb: verb, fields: fields)) else {
            throw ItfProblem("The spec \(verb) step failed.")
        }
    }

    private static func event(_ node: UInt32, _ text: String) -> QueuedEvent {
        QueuedEvent(node: node, handler: node + 10, payload: Array(text.utf8))
    }

    private static func withFields(
        secureValue: String? = nil, clearComboOnSubmit: Bool = false, searchInScroll: Bool = false,
        textInScroll: Bool = false, wrapScroll: Bool = false, _ body: (Host) throws -> Void
    ) throws {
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
        let outerScroll: UInt32 = 10
        if wrapScroll {
            element(outerScroll, form, "ui-scroll")
            attr(outerScroll, "axis", "both")
            attr(outerScroll, "width", "fixed:160")
            attr(outerScroll, "height", "fixed:80")
        }
        if searchInScroll || textInScroll {
            element(innerScroll, wrapScroll ? outerScroll : form, "ui-scroll")
            attr(innerScroll, "height", "fixed:80")
            if wrapScroll { attr(innerScroll, "width", "fixed:120") }
            element(7, innerScroll, "ui-box")
            attr(7, "height", "fixed:200")
        }
        if textInScroll {
            element(8, innerScroll, "ui-text")
            batch.append(10)
            for word in [9, 8, 0] as [UInt32] { Wire.putU32(&batch, word) }
            Wire.putStr(&batch, "Below the viewport")
        }
        if wrapScroll {
            element(11, outerScroll, "ui-box")
            attr(11, "width", "fixed:400")
            attr(11, "height", "fixed:240")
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
        // These tests exercise accepted edits. An empty reply would refuse
        // the edit and put the old value back into the active editor.
        clearsOnSubmit = clearComboOnSubmit
        stub.eventCommands = { node, handler, payload, out in
            MainActor.assumeIsolated {
                let event = QueuedEvent(node: node, handler: handler, payload: payload.bytes)
                NativeFieldsTests.events.append(event)
                let command: [UInt8]
                if node == NativeFieldsTests.form {
                    guard NativeFieldsTests.clearsOnSubmit else { return }
                    command = AlertTests.attr("value", "", at: NativeFieldsTests.combo)
                } else {
                    command = AlertTests.attr("value", String(decoding: payload.bytes, as: UTF8.self), at: node)
                }
                let reply = RocList.ownedBytes([0] + command)
                NativeFieldsTests.replies.append(reply)
                out.pointee = reply
            }
        }
        stub.eventCall = { _, _, payload in payload.releaseBytes() }
        let host = HostSplitTests.makeHost()
        defer {
            host.stop()
            clearsOnSubmit = false
            for reply in replies { reply.releaseBytes() }
            replies.removeAll()
            events.removeAll()
            stub.keys.releaseBytes()
            stub.`init`.cmds.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        host.start()
        try body(host)
    }
}
