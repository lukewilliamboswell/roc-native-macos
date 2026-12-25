import AppKit
import HostCore

/// A field whose caret and selected text can have a colour of the app's.
@MainActor
protocol EditorTinted: NSTextField {
    var editorTint: NSColor? { get set }
}

extension NSTextView {
    /// The caret and the selected text in one colour, or in those of AppKit. Behind another
    /// window AppKit draws both looks in the same grey.
    func showTint(_ tint: NSColor?) {
        insertionPointColor = tint ?? .textInsertionPointColor
        selectedTextAttributes = tint.map { [.backgroundColor: Self.selection($0)] }
            ?? [.backgroundColor: NSColor.selectedTextBackgroundColor, .foregroundColor: NSColor.selectedTextColor]
    }

    /// The tint behind selected text, as pale as AppKit makes the accent colour, so that the text keeps its own.
    private static func selection(_ tint: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var shown = tint
            appearance.performAsCurrentDrawingAppearance { shown = tint.usingColorSpace(.sRGB) ?? tint }
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return shown.withAlphaComponent(shown.alphaComponent * (isDark ? 0.4 : 0.3))
        }
    }
}

/// What AppKit may change by itself in the text that a person types.
@MainActor
struct TextChecks {
    private let types: NSTextCheckingTypes
    private let spaces: Bool
    private let predictions: NSTextInputTraitType
    private let sums: NSTextInputTraitType

    private init(types: NSTextCheckingTypes, spaces: Bool, predictions: NSTextInputTraitType, sums: NSTextInputTraitType) {
        (self.types, self.spaces, self.predictions, self.sums) = (types, spaces, predictions, sums)
    }

    /// Those of a text now, which AppKit takes from the person's settings.
    init(of text: NSTextView) {
        self.init(types: text.enabledTextCheckingTypes, spaces: text.smartInsertDeleteEnabled,
                  predictions: text.inlinePredictionType, sums: text.mathExpressionCompletionType)
    }

    static let none = TextChecks(types: 0, spaces: false, predictions: .no, sums: .no)

    func apply(to text: NSTextView) {
        text.enabledTextCheckingTypes = types
        text.smartInsertDeleteEnabled = spaces
        text.inlinePredictionType = predictions
        text.mathExpressionCompletionType = sums
    }

    static func isOff(_ word: String?) -> Bool {
        switch word ?? "system" {
        case "system": return false
        case "off": return true
        case let other: fatal("substitutions \(other) are not system or off")
        }
    }
}

/// Whether a text stays as typed, and what to give back to its editor afterwards.
@MainActor
struct TypedText {
    var isKept = false
    private var usual: TextChecks?

    mutating func show(in editor: NSTextView) {
        if isKept, usual == nil {
            usual = TextChecks(of: editor)
            TextChecks.none.apply(to: editor)
        } else if !isKept {
            takeBack(from: editor)
        }
    }

    mutating func takeBack(from editor: NSTextView) {
        usual?.apply(to: editor)
        usual = nil
    }
}

/// A field in which AppKit can change what a person types. It never does in a secure one.
@MainActor
protocol TypedField: NSTextField {
    var checks: TypedText { get set }
}

extension TypedField {
    /// The change holds in an edit that runs too.
    func keepTyped(_ isKept: Bool) {
        checks.isKept = isKept
        if let editor = currentEditor() as? NSTextView { checks.show(in: editor) }
    }
}

/// All fields of a window share an editor, on which AppKit sets the colour of the selection anew for
/// each edit, but not that of the caret. So a field gives it both, and the checks of its text, when an edit begins and takes them back at its end.
/// The cells have no colour of their own, because AppKit copies a cell byte by byte.
@MainActor
private func lend(_ editor: NSText, _ view: NSView?) {
    guard let editor = editor as? NSTextView else { return }
    if let tint = (view as? any EditorTinted)?.editorTint { editor.showTint(tint) }
    (view as? any TypedField)?.checks.show(in: editor)
}

@MainActor
private func takeBack(_ editor: NSText, _ view: NSView?) {
    guard let editor = editor as? NSTextView else { return }
    if (view as? any EditorTinted)?.editorTint != nil { editor.showTint(nil) }
    (view as? any TypedField)?.checks.takeBack(from: editor)
}

extension EditorTinted {
    /// The new colour in an edit that runs.
    func showEditorTint() { (currentEditor() as? NSTextView)?.showTint(editorTint) }
}

final class TextField: NSTextField, EditorTinted, TypedField {
    override class var cellClass: AnyClass? {
        get { TextFieldCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
    var checks = TypedText()
}

/// Also the cell of `EditableLabel`.
final class TextFieldCell: NSTextFieldCell {
    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: frame, in: view, editor: editor, delegate: delegate, event: event)
        lend(editor, view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: frame, in: view, editor: editor, delegate: delegate, start: start, length: length)
        lend(editor, view)
    }

    override func endEditing(_ editor: NSText) {
        super.endEditing(editor)
        takeBack(editor, controlView)
    }
}

final class SecureField: NSSecureTextField, EditorTinted {
    override class var cellClass: AnyClass? {
        get { SecureFieldCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
}

private final class SecureFieldCell: NSSecureTextFieldCell {
    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: frame, in: view, editor: editor, delegate: delegate, event: event)
        lend(editor, view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: frame, in: view, editor: editor, delegate: delegate, start: start, length: length)
        lend(editor, view)
    }

    override func endEditing(_ editor: NSText) {
        super.endEditing(editor)
        takeBack(editor, controlView)
    }
}

final class ComboBox: NSComboBox, EditorTinted, TypedField {
    override class var cellClass: AnyClass? {
        get { ComboBoxCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
    var checks = TypedText()

    /// The room that AppKit keeps for a bezel around the text, beyond that of a text field.
    private var spare: BareRoom { isBezeled || drawsBackground ? .none : .comboBox(controlSize) }
    override var alignmentRectInsets: NSEdgeInsets { spare.beside(super.alignmentRectInsets, userInterfaceLayoutDirection) }
    // AppKit takes the insets out of the size itself, but not out of the lines of text.
    override var firstBaselineOffsetFromTop: CGFloat { super.firstBaselineOffsetFromTop - spare.line }
    override var lastBaselineOffsetFromBottom: CGFloat { super.lastBaselineOffsetFromBottom + spare.line - spare.top - spare.bottom }
}

private final class ComboBoxCell: NSComboBoxCell {
    /// How far below the middle of the text AppKit draws the arrows without a bezel.
    private var drop: CGFloat {
        guard !isBezeled else { return 0 }
        return switch controlSize {
        case .mini: 0
        case .small: 1
        default: 2
        }
    }

    /// AppKit draws the text and the arrows at once, so it draws them twice, the arrows higher.
    override func draw(withFrame frame: NSRect, in view: NSView) {
        guard drop > 0 else { return super.draw(withFrame: frame, in: view) }
        let wide = min(22, frame.width), mirrored = view.userInterfaceLayoutDirection == .rightToLeft
        let arrows = NSRect(x: mirrored ? frame.minX : frame.maxX - wide, y: frame.minY, width: wide, height: frame.height)
        let text = NSRect(x: mirrored ? arrows.maxX : frame.minX, y: frame.minY, width: frame.width - wide, height: frame.height)
        for (part, up) in [(text, 0), (arrows, drop)] {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: part).addClip()
            NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: view.isFlipped ? -up : up)
            super.draw(withFrame: frame, in: view)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Without a bezel AppKit moves the text down by a point while a person edits it.
    private func place(_ frame: NSRect) -> NSRect {
        let isLow = !isBezeled && (controlSize == .regular || controlSize == .large)
        return isLow ? frame.offsetBy(dx: 0, dy: -1) : frame
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: place(frame), in: view, editor: editor, delegate: delegate, event: event)
        lend(editor, view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: place(frame), in: view, editor: editor, delegate: delegate, start: start, length: length)
        lend(editor, view)
    }

    override func endEditing(_ editor: NSText) {
        super.endEditing(editor)
        takeBack(editor, controlView)
    }
}

/// AppKit's search field, whose editor keeps to the place of the text also without a bezel.
final class SearchField: NSSearchField, EditorTinted, TypedField {
    override class var cellClass: AnyClass? {
        get { SearchCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
    var checks = TypedText()
}

/// Without a bezel AppKit gives the editor the whole field, so that what a person types lies over
/// the symbol. At rest it draws the same text beside it.
private final class SearchCell: NSSearchFieldCell {
    private func place(_ frame: NSRect, in view: NSView) -> NSRect { isBezeled ? frame : searchTextRect(forBounds: view.bounds) }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: place(frame, in: view), in: view, editor: editor, delegate: delegate, event: event)
        lend(editor, view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: place(frame, in: view), in: view, editor: editor, delegate: delegate, start: start, length: length)
        lend(editor, view)
    }

    override func endEditing(_ editor: NSText) {
        super.endEditing(editor)
        takeBack(editor, controlView)
    }
}

/// The cell of `TokenField`. AppKit fades the text of a token that can't be used and not its fill, and without a
/// bezel it fades neither the colour of the app's own. So it draws the tokens like ones that can be used,
/// and the cell fades them. Plain tokens in a bezel stay as faint as the text of the other fields in one.
final class TokenFieldCell: NSTokenFieldCell {
    private var drawsEnabled = false

    override var isEnabled: Bool {
        get { drawsEnabled || super.isEnabled }
        set { super.isEnabled = newValue }
    }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        guard !isEnabled, !(isBezeled && tokenStyle == .plainSquared) else { return super.drawInterior(withFrame: frame, in: view) }
        drawsEnabled = true
        defer { drawsEnabled = false }
        Self.faded { super.drawInterior(withFrame: frame, in: view) }
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: frame, in: view, editor: editor, delegate: delegate, event: event)
        lend(editor, view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: frame, in: view, editor: editor, delegate: delegate, start: start, length: length)
        lend(editor, view)
    }

    override func endEditing(_ editor: NSText) {
        super.endEditing(editor)
        takeBack(editor, controlView)
    }
}
