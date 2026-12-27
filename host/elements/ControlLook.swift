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

@MainActor
func detachControl(_ n: Node) {
    guard let control = n.view as? NSControl else { return }
    control.target = nil
    control.action = nil
}

extension Host {
    static let namedFieldKinds = ["ui-secure-field", "ui-search-field", "ui-combo-box", "ui-token-field"]

    /// Roc sends an empty attribute for a blank control label.
    static func controlLabel(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func suggestions(_ value: String?) -> [String] {
        value?.split(separator: "\n").map(String.init) ?? []
    }

    func controlEnabled(_ value: String?) -> Bool {
        switch value ?? "true" {
        case "true": return true
        case "false": return false
        case let other: fatal("enabled \(other) is not true or false")
        }
    }

    func applyControlSize(_ control: NSControl, _ n: Node, _ value: String?, font: Bool = true) {
        let size = Host.controlSize(value ?? "regular"), changed = control.controlSize != size
        control.controlSize = size
        if font {
            let usual = control is NSTextField && size == .regular ? Self.fieldFont : .systemFont(ofSize: NSFont.systemFontSize(for: size))
            control.font = fonts(of: n).font(usual)
        }
        if changed, !(control is NSButton) { Self.takeControlSize(control) }
    }

    /// The font that AppKit gives a new field. The system font of the same name and
    /// size is another one, with which the text of a field stands one point higher.
    private static let fieldFont = NSTextField(string: "").font ?? .systemFont(ofSize: NSFont.systemFontSize)

    /// Never shown. AppKit lays out a view only in a window.
    private static let stage = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)

    /// A switch, a slider, a search field and others answer with their old
    /// size until their own next layout. Buttons do not.
    private static func takeControlSize(_ control: NSControl) {
        if control.window != nil { return control.layoutSubtreeIfNeeded() }
        // Only the control goes there and back to its place. With its parents
        // it would take their other controls along, once for each control.
        let parent = control.superview, place = parent?.subviews.firstIndex(of: control) ?? 0
        stage.contentView?.addSubview(control)
        control.layoutSubtreeIfNeeded()
        control.removeFromSuperview()
        guard let parent else { return }
        if place == 0 { parent.addSubview(control, positioned: .below, relativeTo: nil) }
        else { parent.addSubview(control, positioned: .above, relativeTo: parent.subviews[place - 1]) }
    }

    func applyControlEnabled(_ control: NSControl, _ n: Node, _ value: String?) {
        let enabled = controlEnabled(value)
        guard control.isEnabled != enabled else { return }
        if enabled { controlWindow(of: n).loopDirty = true }
        else {
            // AppKit drops the text that an input method composes in it.
            commitComposedText(in: control.currentEditor() as? NSTextView)
            // It also shows the text from before the edit, which the app has heard.
            if let control = control as? any TypedControl { giveUp(control) }
            else if let label = control as? EditableLabel { label.end() }
            else if control is NSTextField, control.currentEditor() != nil { control.validateEditing() }
            controlWindow(of: n).focusWillChange(in: control)
        }
        control.isEnabled = enabled
        if let level = control as? NSLevelIndicator { fadeLevel(level) }
        if let button = control as? NSButton {
            fadeBadge(button)
            switch n.name {
            case "ui-button", "ui-file-button", "ui-link", "ui-menu-button", "ui-dropdown": setTint(button, n)
            default: break
            }
        }
        if !enabled { leavePopover(control, n) }
    }

    /// AppKit draws a level that can't be used like one that can.
    private func fadeLevel(_ level: NSLevelIndicator) {
        let shown = level.isEnabled ? 1 : CGFloat(ButtonFace.disabledOpacity)
        if level.alphaValue != shown { level.alphaValue = shown }
    }

    /// AppKit draws a badge that can't be used like one that can.
    func fadeBadge(_ button: NSButton) {
        let shown: CGFloat = button.bezelStyle == .badge && !button.isEnabled ? 0.5 : 1
        if button.alphaValue != shown { button.alphaValue = shown }
    }

    /// The focus of a document's window goes on to its next control. A popover has a
    /// window and a focus of its own, and gives the keyboard up.
    private func leavePopover(_ view: NSView, _ n: Node) {
        guard let own = view.window, own !== controlWindow(of: n).window,
              (own.firstResponder as? NSView)?.isDescendant(of: view) == true else { return }
        own.makeFirstResponder(nil)
    }

    /// A text view has no switch of its own. Disabled, it looks and acts like a text
    /// field: nobody can type in it, select in it or give it the focus.
    func applyTextEnabled(_ text: NSTextView, _ n: Node, _ value: String?) {
        let enabled = controlEnabled(value)
        guard text.isEditable != enabled else { return }
        if enabled { controlWindow(of: n).loopDirty = true }
        else {
            commitComposedText(in: text)
            controlWindow(of: n).focusWillChange(in: text)
        }
        text.isEditable = enabled
        text.isSelectable = enabled
        showTextColor(text, n)
        text.setAccessibilityEnabled(enabled)
        if !enabled { leavePopover(text, n) }
    }

    /// The text of a text area is in the colour that AppKit has for it, unless the app gives one.
    func showTextColor(_ text: NSTextView, _ n: Node) {
        let word = n.attrs["color"] ?? "label"
        let color = word == "label" ? nil : Self.color(word)
        text.textColor = text.isEditable ? color ?? .textColor : color.map(Self.fadedTitle) ?? .disabledControlTextColor
    }

    func applyControlLabel(_ control: NSControl, _ value: String?) {
        let label = Host.controlLabel(value)
        control.setAccessibilityLabel(label)
        control.cell?.setAccessibilityLabel(label)
    }
}
