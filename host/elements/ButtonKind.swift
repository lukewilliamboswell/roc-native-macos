import AppKit
import HostCore

@MainActor
class InputButton: NSButton {
    private var press: NSEvent?
    private var pressInterrupted = false
    private var displayObserver: DisplayOptionsObserver?

    /// The colour of a checkbox or radio button that is on. AppKit draws the title of a tinted
    /// one in the light form of its colour, also in a dark window, so it gets the form for this one.
    var tint: NSColor? {
        didSet {
            contentTintColor = tint
            updateDisplayObserver()
            if tint != nil { colorTitle() }
            // A plain title has no colour of its own.
            else if oldValue != nil { title = String(title) }
        }
    }

    override var title: String { didSet { colorTitle() } }
    override var font: NSFont? { didSet { colorTitle() } }
    override var isEnabled: Bool { didSet { colorTitle() } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDisplayObserver()
        if window != nil { colorTitle() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorTitle()
    }

    private func updateDisplayObserver() {
        if tint != nil && window != nil {
            if displayObserver == nil {
                displayObserver = DisplayOptionsObserver { [weak self] in self?.colorTitle() }
            }
        } else {
            displayObserver = nil
        }
    }

    private func colorTitle() {
        let title = title
        guard tint != nil, !title.isEmpty else { return }
        var look = attributedTitle.attributes(at: 0, effectiveRange: nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = isEnabled ? NSColor.controlTextColor : .disabledControlTextColor
            look[.foregroundColor] = NSColor(cgColor: color.cgColor)
        }
        attributedTitle = NSAttributedString(string: title, attributes: look)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { retainNativeKey(event) }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let previous = (press, pressInterrupted)
        (press, pressInterrupted) = (event, false)
        defer { (press, pressInterrupted) = previous }
        super.mouseDown(with: event)
    }

    override func viewDidHide() {
        super.viewDidHide()
        if press != nil { pressInterrupted = true }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        !isHiddenOrHasHiddenAncestor && super.performKeyEquivalent(with: event)
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard !pressInterrupted, !isHiddenOrHasHiddenAncestor else { return false }
        return sendTrackedAction(press, continuous: false) { super.sendAction(action, to: target) }
    }
}

@MainActor
final class ButtonKind: ElementHandler, ElementKind {
    static let names = ["ui-button"]

    func takesFont(_ n: Node) -> Bool { true }

    func make(_ n: Node) -> NSView? {
        let button = InputButton(title: "", target: self, action: #selector(pressed(_:)))
        button.bezelStyle = .push
        return button
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        return host.applyButton(button, n, name, value)
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let button = n.view as? NSButton { host.showTitle(button, n) }
    }

    func detach(_ n: Node) { detachControl(n) }

    @objc func pressed(_ sender: NSButton) {
        guard let host, !sender.isHiddenOrHasHiddenAncestor else { return }
        guard let n = host.byView[ObjectIdentifier(sender)] else { return }
        if n.attrs["submit"] != nil {
            host.submit(from: n)
        } else {
            host.dispatch("click", at: n)
        }
    }
}

extension Host {
    func applyButton(_ button: NSButton, _ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "title": break
        case "bezel":
            setBezel(button, value ?? "push")
            setTint(button, n)
        case "tint": setTint(button, n)
        case "role":
            setRole(button, n, value ?? "normal")
        case "submit":
            setRole(button, n, n.attrs["role"] ?? "normal")
        case "icon":
            button.image = Self.iconImage(value)
        case "title-display":
            Self.validateTitleDisplay(value)
        case "size":
            applyControlSize(button, n, value)
        case "enabled":
            applyControlEnabled(button, n, value)
        default: return false
        }
        // Changing the title, bezel or size may move the image.
        switch name {
        case "title", "bezel", "size", "icon", "title-display": showTitle(button, n)
        default: break
        }
        return true
    }

    func setBezel(_ button: NSButton, _ word: String) {
        if word.hasPrefix("face;") { return button.show(ButtonFace(word)) }
        button.show(nil)
        button.isBordered = word != "borderless"
        switch word {
        case "push", "borderless": button.bezelStyle = .push
        case "flexible-push": button.bezelStyle = .flexiblePush
        case "toolbar": button.bezelStyle = .toolbar
        case "accessory-bar": button.bezelStyle = .accessoryBarAction
        case "badge": button.bezelStyle = .badge
        case "circular": button.bezelStyle = .circular
        case "small-square": button.bezelStyle = .smallSquare
        case "help": button.bezelStyle = .helpButton
        default: fatal("bezel \(word) is not in the grammar")
        }
        fadeBadge(button)
    }

    /// AppKit tints the bezel of a button that has one, and otherwise the title and symbol.
    /// It chooses the colour of a title on a tinted bezel. AppKit leaves most bezels of a pop-up button
    /// as they are, and keeps a dark title on those that it does tint, so only one without a bezel takes the colour.
    func setTint(_ button: NSButton, _ n: Node) {
        let tint = Host.tint(n.attrs["tint"]) ?? (n.name == "ui-link" ? .linkColor : nil)
        if !(button is NSPopUpButton) { button.bezelColor = button.isBordered ? tint : nil }
        button.contentTintColor = button.isBordered ? nil : button.isEnabled ? tint : tint.map(Self.fadedTwice)
    }

    /// `default` answers Return (as a form's submit button does), `cancel`
    /// answers Escape, `destructive` is drawn as destructive.
    func setRole(_ button: NSButton, _ n: Node, _ word: String) {
        let submits = n.attrs["submit"] != nil
        switch word {
        case "normal": button.keyEquivalent = submits ? "\r" : ""
        case "default": button.keyEquivalent = "\r"
        case "cancel": button.keyEquivalent = "\u{1b}"
        case "destructive": button.keyEquivalent = submits ? "\r" : ""
        default: fatal("role \(word) is not normal, default, cancel or destructive")
        }
        button.hasDestructiveAction = word == "destructive"
    }

    /// A hidden title still names the control to VoiceOver, and only its symbol (or a
    /// checkbox's box) is drawn. The button doesn't get that title, because AppKit
    /// lays out the text of every title, also of one that it doesn't draw.
    func showTitle(_ button: NSButton, _ n: Node) {
        guard button.bezelStyle != .disclosure else { return }
        let title = n.buttonTitle, names = Self.hidesTitle(button, n)
        button.title = names ? "" : title
        // AppKit can expose the cell instead of its button. A system
        // symbol supplies its own name even with a nil description.
        button.setAccessibilityLabel(names ? title : nil)
        button.cell?.setAccessibilityLabel(names ? title : nil)
        guard button.bezelStyle != .helpButton else { return }
        button.imagePosition = names ? .imageOnly : n.name == "ui-checkbox" || button.image != nil ? .imageLeading : .noImage
    }

    /// The title that the app gave a button, whether the button shows it or not.
    static func title(of button: NSButton, _ n: Node) -> String { hidesTitle(button, n) ? n.buttonTitle : button.title }

    static func iconImage(_ value: String?) -> NSImage? {
        let icon = value ?? "none"
        if icon == "none" { return nil }
        if icon.hasPrefix("symbol:") { return symbolImage(String(icon.dropFirst("symbol:".count))) }
        fatal("icon \(icon) is not none or symbol:NAME")
    }

    static func validateTitleDisplay(_ value: String?) {
        let word = value ?? "visible"
        guard word == "visible" || word == "hidden" else { fatal("title display \(word) is not visible or hidden") }
    }

    static func hidesTitle(_ button: NSButton, _ n: Node) -> Bool {
        button.bezelStyle == .helpButton || n.attrs["title-display"] == "hidden"
    }
}

private extension Node {
    var buttonTitle: String { attrs["title"] ?? textContent }
}
