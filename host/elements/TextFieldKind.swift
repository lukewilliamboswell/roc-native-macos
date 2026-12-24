import AppKit
import HostCore

@MainActor
final class TextFieldKind: ElementHandler, ElementKind, NSComboBoxDelegate, NSSearchFieldDelegate {
    static let names = ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", ToolbarDelegate.searchName]

    func make(_ n: Node) -> NSView? {
        switch n.name {
        case "ui-secure-field":
            let field = NSSecureTextField(frame: .zero)
            field.delegate = self
            return field
        case "ui-search-field", ToolbarDelegate.searchName:
            let field = NSSearchField(frame: .zero)
            field.delegate = self
            // Edits arrive through the delegate. Keep the action available
            // for the cancel button without an extra search action per edit.
            field.sendsWholeSearchString = true
            field.target = self
            field.action = #selector(searchAction(_:))
            return field
        case "ui-combo-box":
            let field = NSComboBox(frame: .zero)
            field.delegate = self
            field.usesDataSource = false
            field.completes = true
            return field
        default:
            let field = NSTextField(string: "")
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
        case "label", "selection": return true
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
        case "placeholder": field.placeholderString = value
        case "size": applyControlSize(field, value)
        case "enabled": applyControlEnabled(field, n, value)
        case "bezel":
            field.isBezeled = true
            switch value ?? (field is NSSearchField ? "rounded" : "square") {
            case "square": field.bezelStyle = .squareBezel
            case "rounded": field.bezelStyle = .roundedBezel
            case let other: fatal("text field bezel \(other) is not square or rounded")
            }
        default: return false
        }
        return true
    }
}
