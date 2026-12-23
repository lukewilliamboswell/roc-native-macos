import AppKit
import HostCore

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
final class RadioGroup: NSView, LayoutMeasuring {
    /// AppKit measures the buttons.
    var asksWindow: Bool { true }
    var vertical = true { didSet { needsLayout = true } }
    private static let spacing = 8.0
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
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityEnabled(true)
    }

    required init?(coder: NSCoder) { fatalError("RadioGroup is created by the host.") }

    func setChoices(_ labels: [String], target: AnyObject, action: Selector) {
        for button in buttons { button.removeFromSuperview() }
        buttons = labels.map { label in
            let button = RadioButton(radioButtonWithTitle: label, target: target, action: action)
            button.group = self
            addSubview(button)
            return button
        }
        needsLayout = true
    }

    nonisolated override var isFlipped: Bool { true }

    private var sizes: [NSSize] { buttons.map(\.intrinsicContentSize) }

    func layoutAnswer(width: Double?) -> LayoutAnswer {
        let sizes = sizes, gaps = Self.spacing * Double(max(0, sizes.count - 1))
        let across = sizes.map { Double($0.width) }, down = sizes.map { Double($0.height) }
        var answer = LayoutAnswer(width: (vertical ? across.max() ?? 0 : across.reduce(gaps, +)).rounded(.up),
                                  height: (vertical ? down.reduce(gaps, +) : down.max() ?? 0).rounded(.up))
        answer.leastWidth = answer.width
        if let first = buttons.first { answer.baseline = Double(first.firstBaselineOffsetFromTop) }
        return answer
    }

    override func layout() {
        super.layout()
        var along = 0.0
        for (button, size) in zip(buttons, sizes) {
            let start = vertical ? 0 : userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - along - Double(size.width) : along
            let x = vertical && userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width - size.width) : start
            button.frame = button.frame(forAlignmentRect: NSRect(x: x, y: vertical ? along : 0, width: Double(size.width), height: Double(size.height)))
            along += Double(vertical ? size.height : size.width) + Self.spacing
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

    /// The person picked one of the control's choices, also if it is the one that
    /// the app has already.
    func choose(_ n: Node, _ index: Int) {
        edit(n, "value") { [unowned n] _ in
            index >= 0 && index < Host.choices(n.attrs["choices"]).count ? String(index) : nil
        }
    }

    /// The person clicked a control that is on or off. It turns to the other
    /// state from the one that it has when the click has its turn.
    func flip(_ n: Node) {
        dispatch("change", at: n, edit: flipping(n))
        show(n, "checked")
    }

    func flipping(_ n: Node) -> ControlEdit {
        turnQueue.edit(n, "checked") { $0 == "true" ? "false" : "true" }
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
}
