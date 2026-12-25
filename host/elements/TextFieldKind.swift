import AppKit
import HostCore

@MainActor
final class TextFieldKind: ElementHandler, ElementKind, NSComboBoxDelegate, NSSearchFieldDelegate {
    static let names = ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", ToolbarDelegate.searchName]

    /// The toolbar has the font of the system in all its items.
    func takesFont(_ n: Node) -> Bool { n.name != ToolbarDelegate.searchName }

    func make(_ n: Node) -> NSView? {
        switch n.name {
        case "ui-secure-field":
            let field = SecureField(frame: .zero)
            field.delegate = self
            return field
        case "ui-search-field", ToolbarDelegate.searchName:
            let field = n.name == ToolbarDelegate.searchName ? NSSearchField(frame: .zero) : SearchField(frame: .zero)
            field.delegate = self
            // Edits arrive through the delegate. Keep the action available
            // for the cancel button without an extra search action per edit.
            field.sendsWholeSearchString = true
            field.target = self
            field.action = #selector(searchAction(_:))
            return field
        case "ui-combo-box":
            let field = ComboBox(frame: .zero)
            field.delegate = self
            field.usesDataSource = false
            field.completes = true
            return field
        default:
            let field = TextField(string: "")
            field.delegate = self
            return field
        }
    }

    func attach(_ n: Node) {
        guard let host else { return }
        host.mountTextControl(n)
        // The toolbar places its field, so the page has no layout for it.
        if n.name == ToolbarDelegate.searchName { n.item = nil }
    }

    func mount(_ n: Node) {
        if n.name == ToolbarDelegate.searchName { host?.controlWindow(of: n).toolbar.mount(n) }
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "selection", "color", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let field = n.view as? NSTextField else { return false }
        if name == "suggestions", let combo = field as? NSComboBox {
            combo.removeAllItems()
            let items = Host.suggestions(value)
            if !items.isEmpty { combo.addItems(withObjectValues: items) }
            return true
        }
        // Its item in the toolbar has the label too.
        if name == "label", n.name == ToolbarDelegate.searchName { host.window(of: n)?.toolbar.mark(n) }
        return host.applyField(field, n, name, value)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        host?.forgetEdit(of: n, named: host?.textEditing(n)?.unheard, in: window)
        if n.name == ToolbarDelegate.searchName { window.toolbar.forget(n) }
    }

    func recycle(_ n: Node, in window: WindowHost) { unmount(n, in: window) }

    func detach(_ n: Node) {
        guard let host else { return }
        host.forgetTextControl(n)
        guard let field = n.view as? NSTextField else { return }
        field.delegate = nil
        field.target = nil
        field.action = nil
    }

    @objc func searchAction(_ field: NSSearchField) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(field)], field.isEnabled, field.stringValue.isEmpty else { return }
        host.textEditing(n)?.changed(host: host, replacement: "")
    }

    func comboBoxSelectionDidChange(_ note: Notification) {
        guard let host else { return }
        guard let combo = note.object as? NSComboBox, let n = host.byView[ObjectIdentifier(combo)],
              n.name == "ui-combo-box", combo.isEnabled, !host.turnQueue.applying else { return }
        let index = combo.indexOfSelectedItem
        guard index >= 0, index < combo.numberOfItems else { return }
        // AppKit changes the selection before updating the text field.
        let text = combo.itemObjectValue(at: index) as? String ?? combo.stringValue
        host.textEditing(n)?.chose(text, host: host)
    }

    func controlTextDidBeginEditing(_ note: Notification) {
        host?.fieldChange(note)?.begin()
    }

    func controlTextDidChange(_ note: Notification) {
        guard let host else { return }
        host.fieldChange(note)?.changed(host: host)
    }

    func controlTextDidEndEditing(_ note: Notification) {
        guard let host else { return }
        host.fieldChange(note)?.end(host: host)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let host else { return false }
        // A native binding such as Control-N can translate to Down.
        if control is NSComboBox, let steps = host.specSteps,
           selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
            steps.nativeInteractionFailure = "use (choose …) to select a combo box suggestion in a spec"
            return true
        }
        guard selector == #selector(NSResponder.insertNewline(_:)),
              let n = host.byView[ObjectIdentifier(control)] else { return false }
        host.submit(from: n)
        // Let AppKit commit the highlighted combo-box item to the editor.
        return n.name != "ui-combo-box"
    }
}

extension Host {
    func applyField(_ field: NSTextField, _ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "value", "selection": updateText(n)
        case "label": applyControlLabel(field, value)
        case "placeholder": showPlaceholder(field, n)
        case "border":
            showBorder(field, n)
            showPlaceholder(field, n)
            (field as? TokenField)?.forgetLines()
        case "color":
            showBorder(field, n)
            showPlaceholder(field, n)
        case "background": showBorder(field, n)
        case "tint": (field as? any EditorTinted)?.editorTint = Self.tint(value)
        case "size":
            applyControlSize(field, n, value)
            showPlaceholder(field, n)
        case "enabled":
            applyControlEnabled(field, n, value)
            guard !Self.hasBezel(n) else { break }
            showBorder(field, n)
            showPlaceholder(field, n)
        case "bezel":
            switch value ?? (field is NSSearchField ? "rounded" : "square") {
            case "square": field.bezelStyle = .squareBezel
            case "rounded": field.bezelStyle = .roundedBezel
            case let other: fatal("text field bezel \(other) is not square or rounded")
            }
            showBorder(field, n)
        default: return false
        }
        return true
    }

    /// Whether an app leaves the bezel of a field out. Only then does it give colours.
    static func hasBezel(_ n: Node) -> Bool {
        switch n.attrs["border"] ?? "bezel" {
        case "bezel": return true
        case "none": return false
        case let other: fatal("field border \(other) is not bezel or none")
        }
    }

    private func showBorder(_ field: NSTextField, _ n: Node) {
        let combo = field as? NSComboBox
        if Self.hasBezel(n) {
            guard !field.isBezeled else { return }
            combo?.isButtonBordered = true
            field.isBezeled = true
            field.drawsBackground = !(field is NSSearchField)
            field.backgroundColor = field is NSSecureTextField ? .controlBackgroundColor : .textBackgroundColor
            field.textColor = .controlTextColor
        } else {
            let background = n.attrs["background"] ?? "clear"
            combo?.isButtonBordered = false
            field.isBezeled = false
            field.isBordered = false
            // AppKit draws none behind a search field, whatever it is told.
            field.drawsBackground = background != "clear" && !(field is NSSearchField)
            field.backgroundColor = Self.color(background)
            let own = n.attrs["color"].map(Self.color)
            // AppKit fades its own colour itself, but not that of tokens.
            field.textColor = !field.isEnabled && (own != nil || field is TokenField) ? Self.faded(own ?? .controlTextColor, in: field) : own ?? .controlTextColor
        }
    }

    /// AppKit's placeholder can't be read on every background, so with a colour for the
    /// text it has that colour, as faint as a secondary label is beside a label.
    private func showPlaceholder(_ field: NSTextField, _ n: Node) {
        let text = n.attrs["placeholder"]
        guard !Self.hasBezel(n), let color = n.attrs["color"].map(Self.color), let text, let font = field.font else {
            field.placeholderString = text
            return
        }
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: field.isEnabled ? Self.faint(color) : Self.faded(color)])
    }

    private static func faint(_ color: NSColor) -> NSColor { asFaint(as: .secondaryLabelColor, color) }

    /// The colour that shows the text of a field that can't be used as faint as `fadedTitle` shows a title.
    /// Without a bezel AppKit draws a text twice, over itself, but that of a combo box once. It halves a
    /// colour in a field that can't be used, but not in tokens.
    private static func faded(_ color: NSColor, in field: NSTextField) -> NSColor {
        switch field {
        case is NSComboBox: faint(color) { CGFloat(ButtonFace.disabledOpacity * 2) }
        case is TokenField: faint(color) { twice / 2 }
        default: fadedTwice(color)
        }
    }

    private nonisolated static let twice = CGFloat(2 * (1 - (1 - ButtonFace.disabledOpacity).squareRoot()))

    /// The colour that shows a text as faint as `fadedTitle` where AppKit halves the colour and draws the text
    /// over itself. It does so in a control without a bezel that can't be used.
    static func fadedTwice(_ color: NSColor) -> NSColor { faint(color) { twice } }

    /// The colour of a placeholder in a field that can't be used, as faint as AppKit makes a text.
    private static func faded(_ color: NSColor) -> NSColor { asFaint(as: .disabledControlTextColor, color) }

    /// The colour of a title whose control can't be used. AppKit fades a title less than a text.
    static func fadedTitle(_ color: NSColor) -> NSColor { faint(color) { CGFloat(ButtonFace.disabledOpacity) } }

    private static func asFaint(as usual: NSColor, _ color: NSColor) -> NSColor {
        faint(color) { usual.usingColorSpace(.sRGB)?.alphaComponent ?? 1 }
    }

    private static func faint(_ color: NSColor, by share: @escaping @Sendable () -> CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var shown = color
            appearance.performAsCurrentDrawingAppearance {
                guard let own = color.usingColorSpace(.sRGB) else { return }
                shown = own.withAlphaComponent(own.alphaComponent * share())
            }
            return shown
        }
    }
}
