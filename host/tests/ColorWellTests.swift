import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ColorWellTests {
    private static var events: [QueuedEvent] = []

    private static func mountWell(in host: Host) throws -> (Node, NSColorWell) {
        let node = Node(.element("ui-color-well"))
        node.id = 1
        node.listeners["change"] = (21, 0, 0)
        host.nodes[1] = node
        host.timed {
            host.insert(node, parent: 0, before: 0, createView: true)
            return []
        }
        host.setAttr(node, "value", "34c759")
        let well = try require(node.view as? NSColorWell, "Expected a native colour well.")
        return (node, well)
    }

    /// Supply converted components directly when AppKit would sanitize them during conversion.
    private class ConvertedColor: NSColor, @unchecked Sendable {
        override func usingColorSpace(_ space: NSColorSpace) -> NSColor? { space == .sRGB ? self : nil }
        override var redComponent: CGFloat { 1.25 }
        override var greenComponent: CGFloat { -0.25 }
        override var blueComponent: CGFloat { 0.5 }
    }

    private final class NonFiniteColor: ConvertedColor, @unchecked Sendable {
        override var redComponent: CGFloat { .infinity }
    }

    static let cases: [Case] = [
        Case("ColorWellTests.clampsFiniteComponentsAndRejectsNonFiniteComponents") {
            try check(Host.colorWellText(ConvertedColor()) == "ff0080",
                      "Clamp both ends of the sRGB range before rounding.")
            try check(Host.colorWellText(NonFiniteColor()) == nil,
                      "A non-finite converted component should reject the colour.")
        },
        Case("ColorWellTests.convertsWideGamutAndRestoresEngineValue") {
            var stub = HostSplitTests.mountStub()
            stub.eventCall = { node, handler, payload in
                MainActor.assumeIsolated {
                    ColorWellTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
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
            let (node, well) = try mountWell(in: host)
            try check(well.isContinuous && !well.supportsAlpha, "The colour well should report continuous alpha-free edits.")
            host.setAttr(node, "style", "minimal")
            try check(well.colorWellStyle == .minimal, "The native swatch style should be minimal.")
            host.setAttr(node, "style", "expanded")
            try check(well.colorWellStyle == .expanded, "The native swatch style should be expanded.")
            host.setAttr(node, "style", "standard")
            try check(well.colorWellStyle == .default, "The standard builder style should use AppKit's default.")
            host.setAttr(node, "label", "Ink")
            let axValue = try require(well.accessibilityValue() as? String, "The well should expose AppKit’s colour readout to accessibility.")
            try check(well.accessibilityRole() == .colorWell && well.accessibilityLabel() == "Ink" &&
                      !axValue.isEmpty, "Accessibility should expose the native role, label and colour.")

            well.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
            _ = well.sendAction(well.action, to: well.target)
            try check(events == [QueuedEvent(node: 1, handler: 21, payload: Array("ff0000".utf8))],
                      "Display P3 red exceeds sRGB bounds and should report clamped red exactly once.")
            try check(Host.colorWellText(well.color) == "34c759", "The well should restore the engine's colour.")

            let pattern = NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2)))
            try check(pattern.usingColorSpace(.sRGB) == nil, "The pattern should not convert to sRGB.")
            well.color = pattern
            _ = well.sendAction(well.action, to: well.target)
            try check(events.count == 1 && Host.colorWellText(well.color) == "34c759",
                      "A pattern should restore the engine's colour without dispatching.")
            try check(Host.colorWellText(NSColor(white: 0.5, alpha: 0.25)) == "808080",
                      "A grayscale colour should round to the nearest sRGB byte and omit alpha.")
        },
        Case("ColorWellTests.deactivatesPanelOnRemovalReloadAndStop") {
            let stub = HostSplitTests.mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let host = HostSplitTests.makeHost()
            app.host = host
            defer {
                app.host?.stop()
                NSColorPanel.shared.orderOut(nil)
            }
            host.start()

            let (removed, disappearing) = try mountWell(in: host)
            let window = host.primaryWindow.window
            window.makeKeyAndOrderFront(nil)
            try check(window.makeFirstResponder(disappearing) && window.firstResponder === disappearing,
                      "The colour well should take keyboard focus.")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)
                window.sendEvent(try require(event, "Could not make a Space key event."))
            }
            try check(disappearing.isActive, "Space should activate the focused colour well before removal.")
            host.timed {
                host.remove(removed)
                return []
            }
            try check(!disappearing.isActive, "Removing a colour well should deactivate its panel target.")

            let (_, replaced) = try mountWell(in: host)
            replaced.activate(true)
            try check(replaced.isActive, "The colour well should activate before reload.")
            let fresh = try require(app.reload(), "The delegate should reload the page.")
            try check(!replaced.isActive, "Reload should deactivate the previous page's colour well.")

            let (_, stopped) = try mountWell(in: fresh)
            stopped.activate(true)
            try check(stopped.isActive, "The colour well should activate before stop.")
            fresh.stop()
            try check(!stopped.isActive, "Stopping should deactivate the remaining colour well.")
        },
        Case("ColorWellTests.removingAnUnusedWellBuildsNoPanel") {
            // The colour panel lasts as long as its process, so ask in a new one.
            let child = try ChildRun.run(["--case", childCases[0].name])
            try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
        },
    ]

    static let childCases: [Case] = [
        Case("ColorWellTests.unusedWellChild") {
            let stub = HostSplitTests.mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost()
            host.start()
            let (node, well) = try mountWell(in: host)
            try check(!well.isActive && !NSColorPanel.sharedColorPanelExists, "Mounting a well should build no colour panel.")
            host.timed {
                host.remove(node)
                return []
            }
            try check(node.view?.superview == nil && !NSColorPanel.sharedColorPanelExists,
                      "Removing an unused well built the colour panel.")
            _ = try mountWell(in: host)
            host.stop()
            try check(!NSColorPanel.sharedColorPanelExists, "Stopping a page with an unused well built the colour panel.")
        },
    ]
}
