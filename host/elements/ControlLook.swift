import AppKit
import HostCore
import HostObserve

/// AppKit controls can retrieve events inside mouseDown and send actions
/// without returning those events through NSApplication.sendEvent.
@MainActor
func sendTrackedAction(_ press: NSEvent?, continuous: Bool, send: () -> Bool) -> Bool {
    guard let press, let session = Observe.current, let loop = session.runLoop else { return send() }
    let tracked = NSApp.currentEvent.flatMap { event -> NSEvent? in
        guard event.windowNumber == press.windowNumber, event.timestamp >= press.timestamp else { return nil }
        switch event.type {
        case .leftMouseUp: return event
        case .leftMouseDragged where continuous: return event
        case .leftMouseDown where continuous && event.eventNumber == press.eventNumber && event.timestamp == press.timestamp:
            return press
        default: return nil
        }
    }
    return loop.controlAction(tracked, at: session.now(), send)
}

extension NSControl {
    /// Switches and segmented controls handle Left and Right even with
    /// Shift or Option, but use Space only without modifiers.
    func retainHorizontalGesture(_ event: NSEvent) {
        switch event.keyCode {
        case 123, 124:
            retainNativeKey(event)
        case 49 where Menus.keyFlags(event.modifierFlags) == 0:
            retainNativeKey(event)
        default:
            break
        }
    }

    /// Some cells forward key-down while processing their keyboard gesture
    /// through AppKit's window handling or the matching key-up.
    func retainNativeKey(_ event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.command, .control]).isEmpty,
              let owner = (target as? ElementHandler)?.host?.window(for: window), owner.responderShortcut?.event === event else { return }
        owner.responderShortcut = nil
    }
}

extension Host {
    static let namedFieldKinds = ["ui-secure-field", "ui-search-field", "ui-combo-box", "ui-token-field"]

    /// Roc sends an empty attribute for a blank control label.
    static func controlLabel(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func choices(_ value: String?) -> [String] {
        guard let value else { return [] }
        return value.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func suggestions(_ value: String?) -> [String] {
        choices(value).filter { !$0.isEmpty }
    }

    static func choiceSelection(_ value: String?, count: Int) -> Int {
        guard let value, value != "none" else { return -1 }
        guard let index = Int(value), index >= 0 else {
            fatal("choice value \(value) is not a non-negative index or none")
        }
        return index < count ? index : -1
    }

    func controlEnabled(_ value: String?) -> Bool {
        switch value ?? "true" {
        case "true": return true
        case "false": return false
        case let other: fatal("enabled \(other) is not true or false")
        }
    }

    func applyControlSize(_ control: NSControl, _ value: String?, font: Bool = true) {
        let size = Host.controlSize(value ?? "regular")
        control.controlSize = size
        if font { control.font = .systemFont(ofSize: NSFont.systemFontSize(for: size)) }
    }

    func applyControlEnabled(_ control: NSControl, _ n: Node, _ value: String?) {
        let enabled = controlEnabled(value)
        guard control.isEnabled != enabled else { return }
        if enabled { controlWindow(of: n).loopDirty = true }
        else {
            // AppKit drops the text that an input method composes in it.
            commitComposedText(in: control)
            controlWindow(of: n).focusWillChange(in: control)
        }
        control.isEnabled = enabled
    }

    func applyControlLabel(_ control: NSControl, _ value: String?) {
        let label = Host.controlLabel(value)
        control.setAccessibilityLabel(label)
        control.cell?.setAccessibilityLabel(label)
    }
}
