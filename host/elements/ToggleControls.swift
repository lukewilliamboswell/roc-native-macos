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

    override func mouseDown(with event: NSEvent) {
        guard let group else { return super.mouseDown(with: event) }
        group.whileChoosing { super.mouseDown(with: event) }
    }

    /// The app can answer the click without this button. AppKit then takes the
    /// focus from the group as the click ends.
    override func performClick(_ sender: Any?) {
        let hadFocus = window?.firstResponder === self
        super.performClick(sender)
        if hadFocus, superview == nil { group?.takeFocus() }
    }
}

@MainActor
final class RadioGroup: NSView, LayoutMeasuring, ChoiceControl {
    /// AppKit measures the buttons.
    var asksWindow: Bool { true }
    var vertical = true { didSet { needsLayout = true } }
    private static let spacing = 8.0
    let choosing = Choosing()
    private(set) var offered: [Choice] = []
    private(set) var buttons: [RadioButton] = []
    weak var kind: RadioGroupKind?
    var handler: ElementHandler? { kind }
    private weak var focusing: RadioButton?

    var selectedButton: RadioButton? { buttons.first { $0.state == .on } }

    var keyboardButton: RadioButton? {
        if let focusing, buttons.contains(where: { $0 === focusing }) { return focusing }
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

    /// The button of a key that stays goes to its new place, with the focus.
    func offer(_ choices: [Choice]) {
        var free: [ChoiceKey: RadioButton] = [:]
        for (choice, button) in zip(offered, buttons) where free[choice.key] == nil { free[choice.key] = button }
        let old = buttons, focused = window?.firstResponder as? RadioButton
        buttons = choices.map { choice in
            guard let button = free.removeValue(forKey: choice.key) else {
                let button = RadioButton(radioButtonWithTitle: choice.label, target: kind, action: #selector(RadioGroupKind.radioChanged(_:)))
                button.group = self
                return button
            }
            if !choice.has(label: button.title) { button.title = choice.label }
            return button
        }
        offered = choices
        let kept = Set(buttons.map(ObjectIdentifier.init))
        for button in old where !kept.contains(ObjectIdentifier(button)) {
            if button === focused { lostFocus = true }
            kind?.willRemove(button, from: self)
        }
        subviews = buttons.map { $0 as NSView }
        needsLayout = true
    }

    /// Whether the button with the focus has left. The focus goes to the button
    /// that the Tab key would find, once that is known.
    private var lostFocus = false

    var chosenIndex: Int? { buttons.firstIndex { $0.state == .on } }

    func choose(_ index: Int?) {
        for (position, button) in buttons.enumerated() { button.state = position == index ? .on : .off }
    }

    func keepFocus() {
        guard lostFocus else { return }
        lostFocus = false
        takeFocus()
    }

    func takeFocus() {
        if let button = keyboardButton { window?.makeFirstResponder(button) }
    }

    /// The button that is on, which is what VoiceOver reads of a group.
    override func accessibilityValue() -> Any? { selectedButton }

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

    func move(from button: RadioButton, key: String) -> Bool {
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let offset: Int
        switch key {
        case "ArrowUp": offset = -1
        case "ArrowDown": offset = 1
        case "ArrowLeft": offset = leftToRight ? -1 : 1
        case "ArrowRight": offset = leftToRight ? 1 : -1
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

    /// The person clicked a control that is on or off. It turns to the other
    /// state from the one that it has when the click has its turn.
    func flip(_ n: Node) {
        if n.view?.isHiddenOrHasHiddenAncestor == false {
            dispatch("change", at: n, edit: flipping(n))
        }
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
