import AppKit

@MainActor
final class InputSegments: NSSegmentedControl, ChoiceControl {
    let choosing = Choosing()
    private(set) var offered: [Choice] = []
    var chosenIndex: Int? { offered.indices.contains(selectedSegment) ? selectedSegment : nil }

    func offer(_ choices: [Choice]) {
        if segmentCount != choices.count { segmentCount = choices.count }
        for (index, choice) in choices.enumerated() where index >= offered.count || !offered[index].has(label: choice.label) {
            setLabel(choice.label, forSegment: index)
        }
        offered = choices
    }

    func choose(_ index: Int?) { selectedSegment = index ?? -1 }

    var tint: NSColor? {
        didSet { showTint() }
    }

    /// AppKit can draw the light form of a colour in a dark window, so it gets the form for this one.
    /// While the control can't be used, AppKit would draw the colour in full strength, but its own
    /// segment as faint as the checkboxes and radio buttons beside it, so that one is shown.
    private func showTint() {
        guard let tint, isEnabled else { return selectedSegmentBezelColor = nil }
        effectiveAppearance.performAsCurrentDrawingAppearance { selectedSegmentBezelColor = NSColor(cgColor: tint.cgColor) }
    }

    override var isEnabled: Bool { didSet { if tint != nil, isEnabled != oldValue { showTint() } } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if tint != nil { showTint() }
    }

    override func mouseDown(with event: NSEvent) {
        whileChoosing { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        retainHorizontalGesture(event)
        super.keyDown(with: event)
    }
}

@MainActor
final class SegmentedKind: ElementHandler, ElementKind {
    static let names = ["ui-segmented"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let control = InputSegments()
        control.trackingMode = .selectOne
        control.target = self
        control.action = #selector(segmentChanged(_:))
        return control
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let control = n.view as? InputSegments else { return false }
        switch name {
        case "choices":
            host.applyChoices(n, control)
        case "value":
            host.applyChoice(control, value)
        case "tint": control.tint = Host.tint(value)
        case "size":
            host.applyControlSize(control, n, value)
        case "enabled":
            host.applyControlEnabled(control, n, value)
        case "label":
            host.applyControlLabel(control, value)
        case "tabs": break  // Read by Host.noteEdit.
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func segmentChanged(_ sender: InputSegments) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)], let choice = sender.chosen else { return }
        host.choose(n, choice)
    }
}
