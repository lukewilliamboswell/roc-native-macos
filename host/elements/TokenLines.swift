import AppKit

/// The lines of a token field, for its height. A cell typesets the rest of its
/// text again for each line, which costs the tokens times the lines. This
/// keeps one laid-out text and changes only the tokens that differ.
@MainActor
final class TokenLines {
    /// A token, which is one attachment in the text, or unfinished text.
    private enum Piece: Equatable {
        case token(TokenText)
        case typed(String)

        var length: Int {
            switch self {
            case .token: 1
            case .typed(let text): text.utf16.count
            }
        }

        static func == (a: Piece, b: Piece) -> Bool {
            switch (a, b) {
            case (.token(let a), .token(let b)): a === b || TokenField.sameToken(a.text, b.text)
            case (.typed(let a), .typed(let b)): TokenField.sameToken(a, b)
            default: false
            }
        }
    }

    let font: NSFont?
    /// A copy of the field's cell, which makes the attachments.
    private let maker: NSTextFieldCell
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container: NSTextContainer
    private var pieces: [Piece] = []

    /// `cell` is a copy of the field's own, which this keeps.
    init(cell: NSTextFieldCell) {
        font = cell.font
        maker = cell
        container = NSTextContainer(size: NSSize(width: 0, height: LabelText.unbounded))
        // A cell and its editor keep this room beside the text.
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    /// Show these tokens and the unfinished text among them, in lines of
    /// `width`. The answer is how many characters AppKit has to lay out for it.
    func show(_ contents: [Any], width: CGFloat) -> Int {
        let next: [Piece] = contents.compactMap { object in
            if let token = object as? TokenText { return .token(token) }
            return (object as? String).map(Piece.typed)
        }
        if next != pieces { replace(with: next) }
        if container.size.width != width { container.size.width = width }
        let unlaid = storage.length - manager.firstUnlaidCharacterIndex()
        manager.ensureLayout(for: container)
        return unlaid
    }

    var height: CGFloat { manager.usedRect(for: container).height }

    private func replace(with next: [Piece]) {
        let shared = min(pieces.count, next.count)
        var start = 0, end = 0
        while start < shared, pieces[start] == next[start] { start += 1 }
        while end < shared - start, pieces[pieces.count - 1 - end] == next[next.count - 1 - end] { end += 1 }
        var at = pieces[..<start].reduce(0) { $0 + $1.length }
        let removed = pieces[start..<(pieces.count - end)].reduce(0) { $0 + $1.length }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.deleteCharacters(in: NSRange(location: at, length: removed))
        for piece in next[start..<(next.count - end)] {
            switch piece {
            case .token(let token):
                maker.objectValue = [token]
                storage.insert(maker.attributedStringValue, at: at)
            case .typed(let text):
                let typed = NSTextStorage(string: text)
                typed.font = font
                storage.insert(typed, at: at)
            }
            at += piece.length
        }
        pieces = next
    }
}
