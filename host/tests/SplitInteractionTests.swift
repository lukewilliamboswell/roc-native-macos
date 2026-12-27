import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum SplitInteractionTests {
    private static var events: [QueuedEvent] = []

    static let cases: [Case] = [
        Case("SplitInteractionTests.hiddenRowReferenceLeavesViewportAlone") { try hiddenRowReferenceLeavesViewportAlone() },
        Case("SplitInteractionTests.replacingSiblingPreservesFieldEditor") { try replacingSiblingPreservesFieldEditor() },
        Case("SplitInteractionTests.keyboardKeepsNativeNavigation") { try keyboardKeepsNativeNavigation() },
        Case("SplitInteractionTests.keysAndViewMenuBesideASidebar") { try keysAndViewMenu(besideASidebar: true) },
        Case("SplitInteractionTests.keysAndViewMenuWithoutPanes") { try keysAndViewMenu(besideASidebar: false) },
        Case("SplitInteractionTests.dragCollapseRecoversFocus") { try dragCollapseRecoversFocus() },
        Case("SplitInteractionTests.directFocusDuringDrag") { try newerFocusSurvivesDrag(.direct) },
        Case("SplitInteractionTests.referenceFocusDuringDrag") { try newerFocusSurvivesDrag(.reference) },
        Case("SplitInteractionTests.blurDuringDrag") { try newerFocusSurvivesDrag(.blur) },
        Case("SplitInteractionTests.nativeMouseCollapseRecoversFocus") { try nativeMouseCollapseRecoversFocus() },
        Case("SplitInteractionTests.keyboardCollapseFollowsEngine") { try keyboardCollapseFollowsEngine() },
        Case("SplitInteractionTests.nativeAccessibilityUsesLiveDivider") { try nativeAccessibilityUsesLiveDivider() },
    ]

    private static func element(_ name: String, id: UInt32, parent: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    private static func attr(_ name: String, _ value: String, at id: UInt32 = 1) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func listener(_ name: String, id: UInt32, handler: UInt32, kind: UInt8, policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, name)
        bytes.append(kind)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    private static func hiddenRowReferenceLeavesViewportAlone() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let owner = host.primaryWindow
        var batch: [UInt8] = [0] + element("ui-list", id: 1) + attr("height", "fixed:120")
        for number in 0..<32 {
            let row = UInt32(number) * 2 + 10
            batch += element("ui-row", id: row, parent: 1)
            batch += element("ui-text-field", id: row + 1, parent: row)
        }
        batch += element("ui-row", id: 100, parent: 1)
        batch += element("ui-split", id: 101, parent: 100)
        batch += attr("height", "fixed:48", at: 101)
        batch += attr("width", "fixed:270", at: 101)
        batch += attr("collapsed", "second", at: 101)
        batch += element("ui-text-field", id: 102, parent: 101)
        batch += element("ui-button", id: 103, parent: 101)
        host.timed(.mount) { batch }
        owner.window.contentView?.layoutSubtreeIfNeeded()
        let list = try require(host.node(1).view as? ListBox, "Expected a list of editable rows.")
        @MainActor func request(_ id: UInt32) {
            var commands: [UInt8] = [0, 18, 1]
            Wire.putU32(&commands, id)
            host.apply(commands)
        }
        request(102)
        try check(list.visibleRowRange().contains(32), "Focus on an eligible split child must reveal its row.")
        let hidden = try require(host.node(103).view, "Expected a button inside the collapsed pane.")
        try check(hidden.isHiddenOrHasHiddenAncestor, "Expected the second pane to be collapsed.")
        request(11)
        let initial = list.visibleRowRange()
        let field = try require(host.node(11).view as? NSTextField, "Expected a field in the first row.")
        try check(initial.contains(0) && !initial.contains(32) && owner.focusResponder === field,
                  "The first row must own focus while the split is offscreen.")
        request(103)
        try check(list.visibleRowRange() == initial && owner.focusResponder === field,
                  "Focusing a collapsed row control scrolled the list or changed the responder.")
    }

    private static func withSplit(axis: String = "side-by-side", handled: Bool = true, deferredWindow: Bool = true,
                                  _ check: (Host, SplitBox, (SplitCollapse?) -> Void) throws -> Void) throws {
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                SplitInteractionTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        var replies: [RocList] = []
        let host = HostSplitTests.makeHost(deferredWindow: deferredWindow, nativeKeys: true)
        defer {
            host.stop()
            roc_test_engine_reset()
            stub.keys.releaseBytes()
            for reply in replies { reply.releaseBytes() }
            events.removeAll()
        }
        host.start()
        var batch: [UInt8] = [0] + element("ui-split", id: 1)
        for (name, value) in [("axis", axis), ("width", "fixed:420"), ("height", "fixed:360"),
                              ("opening-primary", "150"), ("min-primary", "80"), ("min-secondary", "100")] {
            batch += attr(name, value)
        }
        if handled { batch += listener("collapse", id: 1, handler: 42, kind: 0) }
        batch += element("ui-text-field", id: 2, parent: 1) + attr("value", "First", at: 2)
        batch += element("ui-text-field", id: 3, parent: 1) + attr("value", "Second", at: 3)
        host.apply(batch)
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        let split = try require(host.node(1).view as? SplitBox, "Expected the mounted native split.")
        try check(host, split) { state in
            let reply = state.map { RocList.ownedBytes([0] + attr("collapsed", $0.rawValue)) } ?? .empty
            replies.append(reply)
            stub.event.cmds = reply
            roc_test_engine_set_results(stub)
        }
    }

    private static func key(_ code: UInt16, _ characters: String, in host: Host,
                            modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        let owner = host.primaryWindow
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                timestamp: 0, windowNumber: owner.window.windowNumber, context: nil,
                                                characters: characters, charactersIgnoringModifiers: characters,
                                                isARepeat: false, keyCode: code), "Could not create a keyboard event.")
        if host.key(event) == nil { return true }
        let fallback = owner.responderShortcut
        owner.window.sendEvent(event)
        return fallback?.prevented == true
    }

    private static func replacingSiblingPreservesFieldEditor() throws {
        for axis in ["side-by-side", "stacked"] {
            try withSplit(axis: axis) { host, split, _ in
                let window = host.primaryWindow.window
                let first = try require(host.node(2).view as? NSTextField, "Expected the primary field.")
                let wrapper = try require(first.superview, "Expected its pane wrapper.")
                try check(first.frame.width == wrapper.bounds.width, "Expected the field to fill its pane before editing.")
                try check(window.makeFirstResponder(first), "The primary text field must take focus.")
                let editor = try require(first.currentEditor() as? NSTextView, "Expected a live field editor.")
                editor.string = "in-progress text"
                editor.setSelectedRange(NSRange(location: 3, length: 4))

                var remove: [UInt8] = [5]
                Wire.putU32(&remove, 3)
                host.apply([0] + remove + element("ui-text-field", id: 4, parent: 1) + attr("value", "New", at: 4))
                let replacement = try require(host.node(4).view, "Expected the replacement field.")
                try check(first.superview === wrapper && window.firstResponder === editor &&
                          first.currentEditor() === editor && editor.string == "in-progress text" &&
                          editor.selectedRange() == NSRange(location: 3, length: 4),
                          "Replacing the sibling must preserve the field's place, field editor, text and selection.")
                try check(replacement.superview === split.arrangedSubviews[1], "The replacement must occupy the secondary pane.")

                split.dragDivider(to: 215)
                let before = split.primaryPoints
                var swap: [UInt8] = [0, 4]
                Wire.putU32(&swap, 4)
                Wire.putU32(&swap, 2)
                host.apply(swap)
                try check(replacement.superview === split.arrangedSubviews[0] && first.superview === split.arrangedSubviews[1] &&
                          first.superview === wrapper &&
                          first.currentEditor() === editor && editor.string == "in-progress text" &&
                          editor.selectedRange() == NSRange(location: 3, length: 4),
                          "Moving an editing pane must preserve its wrapper, field editor, draft and selection.")
                try check(split.primaryPoints == before && split.actual == .expanded,
                          "Moving an editing pane must preserve the divider position.")
                try check(window.makeFirstResponder(nil), "Expected to leave the editing pane.")
                split.setCollapsed(.first)
                var restore: [UInt8] = [0, 4]
                Wire.putU32(&restore, 2)
                Wire.putU32(&restore, 4)
                host.apply(restore)
                try check(first.superview === split.arrangedSubviews[0] && split.actual == .first &&
                          first.isHiddenOrHasHiddenAncestor && !replacement.isHiddenOrHasHiddenAncestor,
                          "The collapsed side must follow the position, not the moving field.")
                split.setCollapsed(.expanded)
                try check(split.primaryPoints == before, "The divider must return to its last expanded position.")
                split.handlesCollapse = { false }
                split.dragDivider(to: 0)
                try check(split.primaryPoints == 80, "The minimum of the first pane must survive reordering.")
                split.dragDivider(to: 500)
                try check(split.primaryPoints == Int((split.extent - split.dividerThickness - 100).rounded()),
                          "The minimum of the second pane must survive reordering.")
            }
        }
    }

    private static func keyboardKeepsNativeNavigation() throws {
        for axis in ["side-by-side", "stacked"] {
            try withSplit(axis: axis, handled: false, deferredWindow: false) { host, split, _ in
                let window = host.primaryWindow.window
                let horizontal = axis == "side-by-side"
                let parallel = horizontal ? "ArrowRight" : "ArrowDown"
                let other = horizontal ? "ArrowDown" : "ArrowRight"
                let keys = "pa-----\(parallel.count):\(parallel)pa-----\(other.count):\(other)pa----P\(parallel.count):\(parallel)"
                host.apply([0] + element("ui-shortcut", id: 4) + attr("keymap-down", keys, at: 4)
                           + listener("keydown", id: 4, handler: 44, kind: 4, policies: 16))
                try check(window.makeFirstResponder(split) && split.canBecomeKeyView && window.firstResponder === split,
                          "The divider should join the AppKit key-view loop.")
                let original = split.primaryPoints
                let arrow = (horizontal ? UInt16(124) : UInt16(125), horizontal ? "\u{F703}" : "\u{F701}")
                let perpendicular = (horizontal ? UInt16(125) : UInt16(124), horizontal ? "\u{F701}" : "\u{F703}")
                try check(try !key(arrow.0, arrow.1, in: host) && split.primaryPoints == original + 10 && events.isEmpty,
                          "A parallel arrow should resize only the divider and take precedence over a plain shortcut.")
                try check(split.focusRingMaskBounds.size == (horizontal ? NSSize(width: split.dividerThickness, height: split.bounds.height)
                                                                        : NSSize(width: split.bounds.width, height: split.dividerThickness)),
                          "The focus ring should outline the divider's native dimensions.")
                try check(try key(perpendicular.0, perpendicular.1, in: host) &&
                          key(arrow.0, arrow.1, in: host, modifiers: .command) && events.map(\.handler) == [44, 44],
                          "A perpendicular arrow and a modified shortcut must stay available.")
                try check(!split.usesPlainKey("Home") && !split.usesPlainKey("End"),
                          "An uncontrolled divider must leave Home and End available.")
                window.recalculateKeyViewLoop()
                window.selectNextKeyView(nil)
                try check(window.firstResponder is NSTextView && window.firstResponder !== split,
                          "Tab navigation must leave the divider and reach an editable pane.")
            }
        }
    }

    /// AppKit asks each view from the focus outwards who takes Show Sidebar, also a
    /// split in the page. A label is its own delegate, and its editor's too.
    private static func keysAndViewMenu(besideASidebar: Bool) throws {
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
            var batch: [UInt8] = [0]
            if besideASidebar {
                batch += element("ui-panes", id: 10)
                batch += element("ui-pane", id: 11, parent: 10) + attr("role", "sidebar", at: 11)
                batch += element("ui-text-field", id: 12, parent: 11)
                batch += element("ui-pane", id: 13, parent: 10)
            }
            batch += element("ui-split", id: 1, parent: besideASidebar ? 13 : 0)
            for (name, value) in [("axis", "stacked"), ("width", "fixed:420"), ("height", "fixed:360"), ("opening-primary", "150")] {
                batch += attr(name, value)
            }
            batch += element("ui-text-field", id: 2, parent: 1)
            batch += element("ui-editable-text", id: 3, parent: 1) + attr("value", "Label", at: 3)
            host.apply(batch)
            let owner = host.primaryWindow
            owner.window.contentView?.layoutSubtreeIfNeeded()
            delegate.host = host
            app.testKeyWindow = owner.window
            defer { (delegate.host, app.testKeyWindow) = (nil, nil) }
            let item = try require(Menus.standard?.sidebar, "The View menu has no item for the sidebar.")
            let menu = try require(item.menu, "The item is in no menu.")
            let split = try require(host.node(1).view as? SplitBox, "The page has no split.")
            let label = try require(host.node(3).view as? EditableLabel, "The page has no label.")
            for (id, opensEditor) in [(UInt32(2), false), (3, false), (3, true), (1, false)] {
                try check(owner.setFocus(host.node(id).view), "The view \(id) takes no focus.")
                if opensEditor { _ = try key(36, "\r", in: host) }
                try check(label.editing == opensEditor, "The label's editor is \(label.editing ? "open" : "closed").")
                let points = split.primaryPoints
                _ = try key(125, "\u{F701}", in: host)
                try check(id != 1 || split.primaryPoints == points + 10, "The arrow did not move the divider.")
                menu.update()
                try check(Menus.isAvailable(item, in: owner.window) == besideASidebar, "The item is wrong for this window.")
                _ = try key(1, "s", in: host, modifiers: [.command, .control])
            }
        }
    }

    private static func dragCollapseRecoversFocus() throws {
        try withSplit { host, split, reply in
            let owner = host.primaryWindow
            host.apply([0] + element("ui-button", id: 4) + attr("title", "After split", at: 4))
            let first = host.node(2)
            let second = host.node(3)
            let next = host.node(4)
            try check(owner.focus(second), "Expected focus on the secondary text field.")
            let pastSecond = split.extent + 30

            split.beginDividerDrag()
            split.moveDivider(to: pastSecond)
            try check(split.actual == .second && events.isEmpty, "AppKit must preview collapse inside tracking.")
            split.endDividerDrag()
            try check(events.map(\.payload) == [Array("second".utf8)] && split.actual == .expanded &&
                      owner.focusResponder === second.view,
                      "Declining a drag must reopen the pane and restore the focused field.")

            reply(.second)
            split.dragDivider(to: pastSecond)
            try check(events.map(\.payload).last == Array("second".utf8) && split.actual == .second &&
                      owner.focusResponder === next.view,
                      "Collapsing the focused second pane must focus the next control, beyond the split.")

            host.apply([0] + attr("collapsed", "expanded"))
            try check(owner.focus(first), "Expected focus on the primary text field.")
            reply(.first)
            split.dragDivider(to: -30)
            try check(events.map(\.payload).last == Array("first".utf8) && split.actual == .first &&
                      owner.focusResponder === second.view,
                      "Collapsing the focused first pane must focus the next pane's field.")
        }
    }

    private enum FocusChange {
        case direct, reference, blur
    }

    private static func newerFocusSurvivesDrag(_ change: FocusChange) throws {
        try withSplit { host, split, reply in
            let owner = host.primaryWindow
            host.apply([0] + element("ui-button", id: 4) + attr("title", "After split", at: 4))
            let first = host.node(2)
            let next = host.node(4)
            host.bindReference(90, to: first)
            host.bindReference(91, to: next)
            try check(owner.focus(first), "Expected focus on the primary text field.")
            split.beginDividerDrag()

            if change == .direct {
                try check(owner.focus(next), "The outside button must take focus during the drag.")
            } else {
                var command: [UInt8] = [0, 18, change == .blur ? 2 : 1]
                Wire.putU32(&command, change == .blur ? 90 : 91)
                host.apply(command)
            }
            let expected = change == .blur ? nil : next.view
            try check(owner.focusResponder === expected, "The new focus request must take effect before the drag ends.")

            let collapse: SplitCollapse = change == .direct ? .expanded : .first
            reply(collapse)
            split.moveDivider(to: collapse == .expanded ? 200 : -30)
            split.endDividerDrag()
            try check(split.actual == collapse, "The divider must settle in the requested state.")
            try check(owner.focusResponder === expected,
                      "Ending the drag must preserve the more recent focus request.")
        }
    }

    private static func nativeMouseCollapseRecoversFocus() throws {
        try withSplit { host, split, reply in
            let owner = host.primaryWindow
            let window = owner.window
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            @MainActor func drag(_ deliver: @MainActor (NSEvent) -> Void) throws {
                let divider = split.focusRingMaskBounds
                let start = split.convert(NSPoint(x: divider.midX, y: divider.midY), to: nil)
                let end = split.convert(NSPoint(x: -30, y: divider.midY), to: nil)
                let time = ProcessInfo.processInfo.systemUptime
                let windowNumber = window.windowNumber

                func mouse(_ type: NSEvent.EventType, at point: NSPoint, number: Int) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                   timestamp: time, windowNumber: windowNumber, context: nil,
                                                   eventNumber: number, clickCount: 1, pressure: 1),
                                "Could not create a divider mouse event.")
                }

                let down = try mouse(.leftMouseDown, at: start, number: 51)
                let drag = try mouse(.leftMouseDragged, at: end, number: 52)
                let up = try mouse(.leftMouseUp, at: end, number: 53)
                NSApp.postEvent(up, atStart: true)
                NSApp.postEvent(drag, atStart: true)
                deliver(down)
            }

            try check(owner.focus(host.node(2)), "Expected focus on the primary text field.")
            reply(.first)
            // Enter the native tracker with the field still focused.
            try drag { split.mouseDown(with: $0) }
            try check(events.map(\.payload) == [Array("first".utf8)] && split.actual == .first &&
                      owner.focusResponder === host.node(3).view,
                      "The native tracker must move focus from the collapsed first pane into the second.")

            host.apply([0] + attr("collapsed", "expanded"))
            try check(owner.focus(host.node(1)), "Expected focus on the divider.")
            try drag(window.sendEvent(_:))
            try check(events.map(\.payload) == [Array("first".utf8), Array("first".utf8)] &&
                      split.actual == .first && owner.focusResponder === split,
                      "A mouse drag must leave the focused divider in the key-view loop.")
        }
    }

    private static func keyboardCollapseFollowsEngine() throws {
        try withSplit { host, split, reply in
            let window = host.primaryWindow.window
            try check(window.makeFirstResponder(split), "Expected focus on the divider.")
            _ = try key(115, "\u{F729}", in: host)
            try check(events.map(\.payload) == [Array("first".utf8)] && split.actual == .expanded,
                      "A refused Home collapse must leave both panes expanded.")

            reply(.second)
            _ = try key(119, "\u{F72B}", in: host)
            try check(events.map(\.payload).last == Array("second".utf8) && split.actual == .second &&
                      split.arrangedSubviews[1].isHidden && window.firstResponder === split,
                      "An accepted End should hide the second pane and keep divider focus.")
            window.recalculateKeyViewLoop()
            try check(split.nextValidKeyView === host.node(2).view,
                      "The hidden pane should be skipped by the key-view loop.")

            reply(nil)
            _ = try key(123, "\u{F702}", in: host)
            try check(events.map(\.payload).last == Array("expanded".utf8) && split.actual == .second,
                      "A refused inward arrow must keep the pane hidden.")
            reply(.expanded)
            _ = try key(123, "\u{F702}", in: host)
            try check(events.map(\.payload).last == Array("expanded".utf8) && split.actual == .expanded &&
                      split.primaryPoints == 150 && window.firstResponder === split,
                      "An accepted inward arrow should reopen at the previous coordinate.")
        }
    }

    private static func nativeAccessibilityUsesLiveDivider() throws {
        try withSplit { host, split, reply in
            let window = host.primaryWindow.window
            let divider = try require(split.accessibilitySplitters()?.first as? NSAccessibilityProtocol,
                                      "Expected AppKit's native splitter accessibility element.")
            try check(split.accessibilityRole()?.rawValue == "AXSplitGroup" && split.isAccessibilityEnabled() &&
                      AccessibilityProbe.name(split) == "Split view" && divider.accessibilityRole()?.rawValue == "AXSplitter" &&
                      AccessibilityProbe.name(divider) == "Divider" && divider.isAccessibilityEnabled() &&
                      divider.isAccessibilityExpanded() && (divider.accessibilityValue() as? NSNumber)?.intValue == 150,
                      "The native split group and divider need names, roles and live state.")
            try check(window.makeFirstResponder(split) && divider.isAccessibilityFocused(),
                      "AppKit keyboard focus must be reflected on the divider's accessibility element.")

            divider.setAccessibilityValue(NSNumber(value: 175))
            host.apply([0] + attr("width", "fixed:470"))
            window.contentView?.layoutSubtreeIfNeeded()
            try check(split.bounds.width == 470 && split.primaryPoints == 175 && events.isEmpty,
                      "A native AX value adjustment should survive a real window layout without a Roc turn.")

            host.setAttr(host.node(1), "collapsed", "first")
            try check(!divider.isAccessibilityExpanded() && (divider.accessibilityValue() as? NSNumber)?.intValue == 0 &&
                      divider.accessibilityPreviousContents()?.isEmpty != false && divider.accessibilityNextContents()?.isEmpty == false,
                      "The hidden first pane should disappear from the divider's native accessibility relationship.")
            divider.setAccessibilityValue(NSNumber(value: 190))
            try check(split.actual == .first && events.map(\.payload) == [Array("expanded".utf8)],
                      "An AX value write should request reopening and restore a refused collapse.")
            reply(.expanded)
            divider.setAccessibilityValue(NSNumber(value: 195))
            try check(split.actual == .expanded && divider.isAccessibilityExpanded() && split.primaryPoints == 195 &&
                      events.map(\.payload) == [Array("expanded".utf8), Array("expanded".utf8)],
                      "An accepted native AX adjustment should reopen the pane at the new value.")
            try check(window.makeFirstResponder(nil) && !divider.isAccessibilityFocused(),
                      "Leaving the divider must clear its accessibility focus state.")
        }
    }
}
