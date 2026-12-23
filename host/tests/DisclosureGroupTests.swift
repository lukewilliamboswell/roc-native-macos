import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum DisclosureGroupTests {
    private static var events: [QueuedEvent] = []

    static let cases: [Case] = [
        Case("DisclosureGroupTests.disclosureUsesNativeBezelAndEngineState") {
            var stub = HostSplitTests.mountStub()
            stub.eventCall = { node, handler, payload in
                MainActor.assumeIsolated {
                    DisclosureGroupTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
                }
                payload.releaseBytes()
            }
            defer {
                stub.keys.releaseBytes()
                events.removeAll()
            }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.start()

            let node = Node(.element("ui-disclosure"))
            node.id = 1
            node.listeners["change"] = (21, 5, 0)
            host.nodes[1] = node
            host.timed {
                host.makeView(node)
                host.insert(node, parent: 0, before: 0)
                return []
            }
            let triangle = try require(node.view as? NSButton, "Expected a native disclosure triangle.")
            // As for every button, assistive apps read the cell.
            let exposed = try require(NSAccessibility.unignoredDescendant(of: triangle) as? NSButtonCell,
                                      "AppKit should expose the triangle through its cell.")
            host.setAttr(node, "size", "small")
            host.setAttr(node, "label", "Bands")
            host.setAttr(node, "checked", "true")
            try check(triangle.bezelStyle == .disclosure && triangle.title.isEmpty,
                      "AppKit should draw the triangle without drawing a title.")
            try check(exposed.accessibilityRole() == .disclosureTriangle && exposed.accessibilityLabel() == "Bands" &&
                      exposed.isAccessibilityExpanded() && (exposed.accessibilityValue() as? NSNumber)?.boolValue == true,
                      "Accessibility should expose the disclosure role and its label.")
            try check(triangle.state == .on, "The engine's checked attribute should expand the triangle.")
            let window = host.primaryWindow.window
            try check(triangle.window === window && window.makeFirstResponder(triangle) && window.firstResponder === triangle,
                      "The mounted disclosure triangle should take keyboard focus.")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let space = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
                window.sendEvent(try require(space, "Could not make a Space key event."))
            }
            try check(events == [QueuedEvent(node: 1, handler: 21, payload: [0])],
                      "Space should send the new collapsed state to the engine exactly once.")
            try check(triangle.state == .on, "The triangle should keep the engine's last state until it responds.")
            host.setAttr(node, "checked", "false")
            host.setAttr(node, "label", "Filters")
            try check(triangle.state == .off && exposed.accessibilityLabel() == "Filters" && triangle.title.isEmpty &&
                      !exposed.isAccessibilityExpanded() && (exposed.accessibilityValue() as? NSNumber)?.boolValue == false,
                      "The engine can collapse and rename a live triangle.")
            try check(window.firstResponder === triangle, "An engine update should keep keyboard focus on the triangle.")
            host.setAttr(node, "enabled", "false")
            try check(!triangle.isEnabled, "The engine can disable the triangle.")
        },
        Case("DisclosureGroupTests.groupBoxPinsFourEdgesAndReleasesItsChild") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let node = Node(.element("ui-group-box"))
            let child = Node(.element("ui-text"))
            let empty = Node(.text)
            host.makeView(node)
            host.makeView(child)
            let box = try require(node.view as? GroupBox, "Expected a native group box.")
            let label = try require(child.view, "Expected a native child.")
            let container = try require(box.contentView, "Expected the box's content view.")
            host.setAttr(node, "title", "Equalizer")
            try check(box.boxType == .primary && box.titlePosition == .atTop && box.title == "Equalizer" &&
                      box.accessibilityRole() == .group && box.accessibilityLabel() == "Equalizer",
                      "The title should use the primary box's native title position.")
            host.setAttr(node, "title", "")
            try check(box.titlePosition == .noTitle, "An empty title should reserve no space.")
            host.setAttr(node, "padding", "3 7 5 11")
            node.append(child)
            host.refresh(node)
            let item = try require(node.item, "Expected the box's layout item.")
            box.setFrameSize(NSSize(width: 200, height: 100))
            item.place(LayoutFrame(width: 200, height: 100), scale: 1, mirrored: false, visit: { if $0 !== item { Host.applyFrame($0) } })
            let frame = label.alignmentRect(forFrame: label.frame), room = container.bounds
            try check(label.superview === container && box.contentViewMargins == .zero && frame.minX == 7 && frame.minY == 3
                      && room.maxX - frame.maxX == 11 && room.maxY - frame.maxY == 5,
                      "All four asymmetric insets should hold inside the native content view. \(frame) in \(room)")
            node.removeAllChildren()
            node.append(empty)
            host.refresh(node)
            try check(label.superview == nil && item.children.isEmpty,
                      "Replacing the child with an empty branch should remove its view and its place.")
        },
    ]
}
