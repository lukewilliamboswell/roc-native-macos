import AppKit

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

/// All fields of a window share an editor, on which AppKit sets the colour of the selection anew for
/// each edit, but not that of the caret. So a field gives it both when an edit begins and takes them back at its end.
/// The cells have no colour of their own, because AppKit copies a cell byte by byte.
@MainActor
private func lend(_ editor: NSText, _ view: NSView?) {
    guard let tint = (view as? any EditorTinted)?.editorTint else { return }
    (editor as? NSTextView)?.showTint(tint)
}

@MainActor
private func takeBack(_ editor: NSText, _ view: NSView?) {
    guard (view as? any EditorTinted)?.editorTint != nil else { return }
    (editor as? NSTextView)?.showTint(nil)
}

extension EditorTinted {
    /// The new colour in an edit that runs.
    func showEditorTint() { (currentEditor() as? NSTextView)?.showTint(editorTint) }
}

final class TextField: NSTextField, EditorTinted {
    override class var cellClass: AnyClass? {
        get { TextFieldCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
}

private final class TextFieldCell: NSTextFieldCell {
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

final class ComboBox: NSComboBox, EditorTinted {
    override class var cellClass: AnyClass? {
        get { ComboBoxCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
}

private final class ComboBoxCell: NSComboBoxCell {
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

/// AppKit's search field, whose editor keeps to the place of the text also without a bezel.
final class SearchField: NSSearchField, EditorTinted {
    override class var cellClass: AnyClass? {
        get { SearchCell.self }
        set { super.cellClass = newValue }
    }
    var editorTint: NSColor? { didSet { showEditorTint() } }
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

/// The cell of `TokenField`.
final class TokenFieldCell: NSTokenFieldCell {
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
