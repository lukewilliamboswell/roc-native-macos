import AppKit

@MainActor
final class RadioButton: InputButton {
    weak var group: RadioGroup?

    override var acceptsFirstResponder: Bool {
        isEnabled && group?.keyboardButton === self
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, let key = Host.keyName(event), group?.move(from: self, key: key) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor
final class RadioGroup: NSStackView {
    private(set) var buttons: [RadioButton] = []
    private weak var focusing: RadioButton?

    var selectedButton: RadioButton? { buttons.first { $0.state == .on } }

    var keyboardButton: RadioButton? {
        if let focusing { return focusing }
        if let focused = window?.firstResponder as? RadioButton, focused.group === self { return focused }
        return selectedButton ?? buttons.first
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .vertical
        alignment = .leading
        distribution = .fill
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }

    required init?(coder: NSCoder) { fatalError("RadioGroup is created by the host.") }

    func setChoices(_ labels: [String], target: AnyObject, action: Selector) {
        for button in buttons {
            removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        buttons = labels.map { label in
            let button = RadioButton(radioButtonWithTitle: label, target: target, action: action)
            button.group = self
            addArrangedSubview(button)
            return button
        }
    }

    func select(_ value: String?) {
        let index = value.flatMap(Int.init)
        for (position, button) in buttons.enumerated() { button.state = position == index ? .on : .off }
    }

    func move(from button: RadioButton, key: String) -> Bool {
        let offset: Int
        switch key {
        case "ArrowLeft", "ArrowUp": offset = -1
        case "ArrowRight", "ArrowDown": offset = 1
        default: return false
        }
        guard let index = buttons.firstIndex(where: { $0 === button }) else { return false }
        let next = buttons[(index + offset + buttons.count) % buttons.count]
        focusing = next
        defer { focusing = nil }
        if window?.makeFirstResponder(next) == true { next.performClick(nil) }
        return true
    }
}

extension Host {
    static func checkWord(_ state: NSControl.StateValue) -> String {
        switch state {
        case .on: "true"
        case .mixed: "mixed"
        default: "false"
        }
    }

    func checkValue(_ word: String?, mixed: Bool = false) -> NSControl.StateValue {
        switch word ?? "false" {
        case "true": return .on
        case "false": return .off
        case "mixed" where mixed: return .mixed
        case let other: fatal("checked \(other) is not a valid state for this control")
        }
    }

    func setChecked(_ button: NSButton, _ word: String?, mixed: Bool) {
        let state = checkValue(word, mixed: mixed)
        if mixed { button.allowsMixedState = state == .mixed }
        button.state = state
    }

    @objc func switched(_ sender: NSSwitch) {
        guard let n = byView[ObjectIdentifier(sender)], sender.isEnabled else { return }
        let next = sender.state == .on
        sender.state = checkValue(n.attrs["checked"])
        dispatch("change", at: n, flag: next)
    }

    @objc func radioChanged(_ sender: RadioButton) {
        guard sender.isEnabled, let group = sender.group, let n = byView[ObjectIdentifier(group)],
              let index = group.buttons.firstIndex(where: { $0 === sender }) else { return }
        group.select(n.attrs["value"])
        dispatch("change", at: n, text: String(index))
    }
}
