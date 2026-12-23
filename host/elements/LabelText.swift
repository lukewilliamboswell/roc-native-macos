import AppKit

/// Lays out a label's text a few paragraphs at a time. AppKit typesets the
/// rest of a text again for each of its paragraphs, so a whole text at once
/// costs its length times its paragraphs.
///
/// Each part has two or three paragraphs, because AppKit places a text of
/// one line in its own way when it clips.
@MainActor
final class LabelText {
    /// What a part's place depends on, besides the text.
    struct Look: Equatable {
        let font: NSFont?
        let lineBreakMode: NSLineBreakMode
        /// AppKit makes centered text wider than text at an edge.
        let alignment: NSTextAlignment
        let wraps: Bool
        /// Of the whole cell. A text that does not wrap has the same height at any width.
        let width: CGFloat
    }

    private struct Part {
        let from: Int, to: Int
        let top: CGFloat, height: CGFloat
        /// The widest line of this part and of those above it.
        let width: CGFloat
    }

    static let unbounded: CGFloat = 10_000_000

    let source: NSString
    let look: Look
    /// The height of one line, which is the same in every script.
    let line: CGFloat
    /// Where each paragraph starts, in UTF-16 units.
    private let starts: [Int]
    private let measurer: NSTextFieldCell
    private var parts: [Part] = []
    private var drawing = false

    private var bottom: CGFloat { parts.last.map { $0.top + $0.height } ?? 0 }

    /// Where each paragraph starts, or nil for the few that one part holds.
    static func paragraphs(of text: NSString) -> [Int]? {
        var starts = [0], next = 0
        while next < text.length {
            var end = 0, contents = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: next, length: 0))
            if end > contents { starts.append(end) }
            next = end
        }
        return starts.count > 3 ? starts : nil
    }

    /// `cell` is a copy of the label's own, which this keeps.
    init(_ source: NSString, starts: [Int], look: Look, cell: NSTextFieldCell) {
        self.source = source
        self.starts = starts
        self.look = look
        measurer = cell
        line = Self.size("x", in: cell, width: Self.unbounded).height
    }

    /// The height of the text in `lines` lines, or in all of them for 0.
    func height(lines: Int) -> CGFloat {
        let limit = lines > 0 ? CGFloat(lines) * line : .infinity
        layOut(to: limit)
        return min(bottom, limit)
    }

    /// The widest line of the whole text, with the space that a cell keeps
    /// beside it.
    var width: CGFloat {
        layOut(to: .infinity)
        return parts.last?.width ?? 0
    }

    /// Draw what `area` shows of the text in `bounds`. `cell` is a copy of
    /// the label's own.
    func draw(in bounds: NSRect, lines: Int, area: NSRect, cell: NSTextFieldCell, view: NSView) {
        drawing = true
        defer { drawing = false }
        let height = min(bounds.height, lines > 0 ? CGFloat(lines) * line : .infinity)
        for piece in pieces(height: height, from: area.minY - bounds.minY, to: area.maxY - bounds.minY) {
            count(piece.text)
            cell.stringValue = piece.text
            cell.draw(withFrame: NSRect(x: bounds.minX, y: bounds.minY + piece.top, width: bounds.width, height: piece.height), in: view)
        }
    }

    struct Piece {
        let top: CGFloat, height: CGFloat
        /// What AppKit draws there, which is only a few paragraphs.
        let text: String
    }

    /// The text that a label of this height shows between `from` and `to`.
    func pieces(height limit: CGFloat, from: CGFloat, to: CGFloat) -> [Piece] {
        layOut(to: limit)
        // The part that ends the text, or has the last line there is room for.
        guard limit > 0, let last = first(where: { $0.to == self.starts.count || $0.top + $0.height + self.line > limit }),
              let seen = first(where: { $0.top + $0.height > from }) else { return [] }
        var pieces: [Piece] = []
        for part in parts[min(seen, last)..<last] {
            guard part.top < to else { return pieces }
            pieces.append(Piece(top: part.top, height: part.height, text: text(part.from, part.to)))
        }
        let part = parts[last], ends = part.to == starts.count
        guard part.top < to, limit > from else { return pieces }
        // More text than fits makes AppKit mark the last line. It marks no
        // line of a text that begins with a blank one, so that line gets a
        // character that has no width. A blank line has no mark of its own,
        // so there must be room for another below it.
        let marked = (!ends || bottom > limit) && limit - part.top >= 2 * line && text(part.from, part.from + 1).isEmpty
        pieces.append(Piece(top: part.top, height: limit - part.top,
                            text: (marked ? "\u{200B}" : "") + text(part.from, ends ? part.to : end(after: part.to))))
        return pieces
    }

    /// The first part for which `isReached` holds, as it then does for every
    /// part below. A label can show the end of a text with many parts.
    private func first(where isReached: (Part) -> Bool) -> Int? {
        var low = 0, high = parts.count
        while low < high {
            let middle = (low + high) / 2
            if isReached(parts[middle]) { high = middle } else { low = middle + 1 }
        }
        return low < parts.count ? low : nil
    }

    /// Lay out parts until one more line cannot fit below them.
    private func layOut(to limit: CGFloat) {
        var next = parts.last?.to ?? 0
        while next < starts.count, bottom + line <= limit || parts.isEmpty {
            let to = end(after: next), size = measure(next, to)
            parts.append(Part(from: next, to: to, top: bottom, height: size.height, width: max(size.width, parts.last?.width ?? 0)))
            next = to
        }
    }

    private func end(after paragraph: Int) -> Int {
        starts.count - paragraph <= 3 ? starts.count : paragraph + 2
    }

    /// AppKit lays out each text it is given. What it does for a drawing is
    /// counted apart, since the time of a drawing is AppKit's to choose.
    private func count(_ text: String) {
        guard LayoutCounts.installed, let label = measurer.controlView else { return }
        let units = text.utf16.count
        if drawing { LayoutCounts.countDrawing(label, by: units) } else { LayoutCounts.count(.textLayout, label, by: units) }
    }

    private func measure(_ from: Int, _ to: Int) -> NSSize {
        let part = text(from, to)
        count(part)
        return Self.size(part, in: measurer, width: look.width)
    }

    /// These paragraphs, without what separates them from the next one.
    private func text(_ from: Int, _ to: Int) -> String {
        guard to < starts.count else { return source.substring(from: starts[from]) }
        var contents = 0
        source.getParagraphStart(nil, end: nil, contentsEnd: &contents, for: NSRange(location: starts[to - 1], length: 0))
        return source.substring(with: NSRange(location: starts[from], length: contents - starts[from]))
    }

    /// The widest paragraph on one line, with the space that a cell keeps
    /// beside it, or at least `limit` once one is that wide. A long line is
    /// measured only as far as it takes to know.
    static func width(of text: NSString, upTo limit: CGFloat, cell: NSTextFieldCell) -> CGFloat {
        var widest: CGFloat = 0, next = 0
        while next < text.length, widest < limit {
            var end = 0, contents = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: next, length: 0))
            var units = limit == .infinity ? contents - next : min(32, contents - next)
            while units > 0 {
                let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: next, length: units))
                if let label = cell.controlView { LayoutCounts.count(.textLayout, label, by: range.length) }
                widest = max(widest, size(text.substring(with: range), in: cell, width: unbounded).width)
                if range.length >= contents - next || widest >= limit { break }
                units = min(2 * range.length, contents - next)
            }
            next = end
        }
        return widest
    }

    private static func size(_ text: String, in cell: NSTextFieldCell, width: CGFloat) -> NSSize {
        cell.stringValue = text
        return cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: unbounded))
    }
}
