// What a printed document says and where it stands on its pages. Plain values that
// never change, so any thread can lay them out and draw them.

import AppKit
import CoreText
import HostCore
import Synchronization

/// How a printed text looks.
enum PrintStyle: Sendable {
    case body, heading, title

    private var size: Double { self == .heading ? 14 : 10 }
    var lineHeight: Double { self == .heading ? 19 : 13 }
    /// From the top of a line to the baseline.
    var ascent: Double { self == .heading ? 14.5 : 10 }

    func attributes(rightToLeft: Bool? = nil) -> [NSAttributedString.Key: Any] {
        let font = NSFont.systemFont(ofSize: size, weight: self == .body ? .regular : .semibold)
        guard let rightToLeft else { return [.font: font] }
        // An embedding: a part of a paragraph keeps the direction of the whole.
        return [.font: font, .writingDirection: [NSNumber(value: rightToLeft ? 1 : 0)]]
    }
}

/// A document that was read and measured once.
struct PrintDocument: Sendable {
    /// The pieces of a text between places where a line can break.
    struct Piece: Sendable {
        /// Where it ends among the document's bytes.
        let end: Int
        let width: Float
        /// The part of the width that is spaces at the end.
        let spaces: Float
        /// Whether the text goes on in a new line after it.
        var endsLine = false
        var isRightToLeft = false
        /// Where a long word can be cut, among the document's `letters`.
        var letters = 0..<0
    }

    /// A character of a word: where it ends among the document's bytes, and how far
    /// from the start of the word.
    struct Letter: Sendable {
        let end: Int
        let offset: Double
    }

    struct Text: Sendable {
        let start: Int
        let pieces: Range<Int>
    }

    enum Align: UInt8, Sendable { case leading = 0, trailing }

    struct Column: Sendable {
        let title: Text
        let share: Double
        let align: Align
    }

    enum Item: Sendable {
        case text(Text, PrintStyle)
        case table(Int)
        /// A row of a table, by the place of its first cell in `cells`.
        case row(table: Int, cells: Int)
        case pageBreak
    }

    let bytes: [UInt8]
    private(set) var items: [Item] = []
    private(set) var tables: [[Column]] = []
    private(set) var cells: [Text] = []
    private(set) var pieces: [Piece] = []
    private(set) var letters: [Letter] = []

    /// A word that is at most this wide keeps no letters. A narrower column finds them again.
    private static let shortWord = 48.0
    #if HOST_TEST
    /// How often Core Text shaped something to measure it.
    static let shapings = Atomic(0)
    #endif

    /// Read the blocks as `platform/Print.roc` writes them, and measure every text. It is
    /// not whole when `job` must stop.
    init(_ bytes: [UInt8], for job: FileJob? = nil) {
        self.bytes = bytes
        var r = Reader(bytes), lastTable: [UInt8]?
        while !r.done, job?.next() != false {
            let kind = r.u8()
            if kind != 3 { lastTable = nil }
            switch kind {
            case 1: items.append(.text(text(&r, .heading), .heading))
            case 2: items.append(.text(text(&r, .body), .body))
            case 3:
                let head = r.at, count = Int(r.u32())
                var columns: [(share: UInt32, align: UInt8, title: Range<Int>)] = []
                for _ in 0..<count {
                    let share = r.u32(), align = r.u8()
                    columns.append((share, align, range(&r)))
                }
                let written = Array(bytes[head..<r.at])
                if written != lastTable {
                    lastTable = written
                    tables.append(columns.map {
                        guard let align = Align(rawValue: $0.align) else { fatal("contract: a printed column has no alignment \($0.align)") }
                        return Column(title: measure($0.title, .title), share: Double(max(1, $0.share)), align: align)
                    })
                    items.append(.table(tables.count - 1))
                }
                for _ in 0..<r.u32() where job?.next() != false {
                    items.append(.row(table: tables.count - 1, cells: cells.count))
                    for _ in 0..<count { cells.append(text(&r, .body)) }
                }
            case 4: items.append(.pageBreak)
            default: fatal("contract: a printed document has a block \(kind)")
            }
        }
        job?.work?.count(.printWord, by: pieces.count { !$0.endsLine })
    }

    private func range(_ r: inout Reader) -> Range<Int> {
        let count = Int(r.u32()), start = r.at
        r.skip(count)
        return start..<start + count
    }

    private mutating func text(_ r: inout Reader, _ style: PrintStyle) -> Text { measure(range(&r), style) }

    /// The text of some bytes. A tab or another control character is a space.
    func string(_ range: Range<Int>) -> String {
        String(decoding: bytes[range].map { $0 < 32 || $0 == 127 ? 32 : $0 }, as: UTF8.self)
    }

    private mutating func measure(_ range: Range<Int>, _ style: PrintStyle) -> Text {
        let first = pieces.count
        var start = range.lowerBound
        while start < range.upperBound {
            let end = bytes[start..<range.upperBound].firstIndex { $0 == 10 || $0 == 13 } ?? range.upperBound
            measureLine(start..<end, style)
            start = end
            guard start < range.upperBound else { break }
            start += bytes[start...].starts(with: [13, 10]) ? 2 : 1
            pieces.append(Piece(end: start, width: 0, spaces: 0, endsLine: true))
        }
        return Text(start: range.lowerBound, pieces: first..<pieces.count)
    }

    private static func setter(_ text: NSString, _ style: PrintStyle) -> CTTypesetter {
        #if HOST_TEST
        shapings.add(1, ordering: .relaxed)
        #endif
        return CTTypesetterCreateWithAttributedString(NSAttributedString(string: text as String, attributes: style.attributes()))
    }

    /// The characters of a word that Core Text has laid out in one line, by adding up
    /// the widths of their glyphs. The word is at `first` in the text of the line.
    private static func letters(of line: CTLine, _ word: NSString, at first: Int, from start: Int) -> [Letter] {
        var widths = [Double](repeating: 0, count: word.length)
        let runs = CTLineGetGlyphRuns(line) as NSArray
        for index in 0..<runs.count {
            let run = runs.object(at: index) as! CTRun
            let count = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: count)
            var places = [CFIndex](repeating: 0, count: count), advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, all, &places)
            CTRunGetAdvances(run, all, &advances)
            for (place, advance) in zip(places, advances) { widths[place - first] += advance.width }
        }
        var letters: [Letter] = [], at = 0, end = start, offset = 0.0
        while at < word.length {
            let next = NSMaxRange(word.rangeOfComposedCharacterSequence(at: at))
            end += word.substring(with: NSRange(location: at, length: next - at)).utf8.count
            offset += widths[at..<next].reduce(0, +)
            letters.append(Letter(end: end, offset: offset))
            at = next
        }
        return letters
    }

    /// The letters of a word, of which a line may hold only a part.
    func letters(of piece: Piece, from start: Int, _ style: PrintStyle) -> ArraySlice<Letter> {
        guard piece.letters.isEmpty else { return letters[piece.letters] }
        let word = string(start..<piece.end) as NSString
        return Self.letters(of: CTTypesetterCreateLine(Self.setter(word, style), CFRange(location: 0, length: word.length)), word, at: 0, from: start)[...]
    }

    /// Measure the pieces of a text without line breaks. Core Text shapes it once.
    private mutating func measureLine(_ range: Range<Int>, _ style: PrintStyle) {
        guard !range.isEmpty else { return }
        let text = string(range) as NSString, whole = CFRange(location: 0, length: text.length)
        let setter = Self.setter(text, style)
        // In a line that reads from the right, the first character does not stand at the left.
        let isRightToLeft = CTLineGetOffsetForStringIndex(CTTypesetterCreateLine(setter, CFRange(location: 0, length: min(256, text.length))), 0, nil) > 0.01
        let breaks = CFStringTokenizerCreate(nil, text, whole, kCFStringTokenizerUnitLineBreak, nil)
        var end = range.lowerBound, at = 0
        while at < text.length {
            _ = CFStringTokenizerAdvanceToNextToken(breaks)
            let token = CFStringTokenizerGetCurrentTokenRange(breaks)
            let next = token.length > 0 ? max(at + 1, token.location + token.length) : text.length
            let line = CTTypesetterCreateLine(setter, CFRange(location: at, length: next - at))
            let word = text.substring(with: NSRange(location: at, length: next - at)) as NSString, start = end
            end += (word as String).utf8.count
            let width = CTLineGetTypographicBounds(line, nil, nil, nil), known = letters.count
            if width > Self.shortWord { letters += Self.letters(of: line, word, at: at, from: start) }
            pieces.append(Piece(end: end, width: Float(width), spaces: Float(CTLineGetTrailingWhitespaceWidth(line)),
                                isRightToLeft: isRightToLeft, letters: known..<letters.count))
            at = next
        }
    }
}

/// The pages of a document on one paper.
struct PrintLayout: Sendable {
    /// The part of the paper that the document fills, in points, and how large the
    /// person wants the text, where 1 is the usual size.
    struct Paper: Equatable, Sendable {
        var width: Double, height: Double, scale: Double

        /// AppKit leaves the scale to a view that makes its own pages.
        fileprivate var column: Double { max(1, width / scale) }
        fileprivate var room: Double { max(1, height / scale) }
    }

    /// A line of text at its place on the page.
    struct Line {
        let bytes: Range<Int>
        let style: PrintStyle
        let isRightToLeft: Bool
        let x: Double, baseline: Double
    }

    /// Where a text goes on: a piece, and how many of its characters are printed.
    private struct Mark: Equatable, Sendable {
        var piece: Int
        var inside = 0
    }

    /// Where a page begins: an item, and in the middle of it each text's place.
    private struct Start: Sendable {
        var item: Int
        var marks: [Mark] = []
    }

    private typealias Cut = (bytes: Range<Int>, width: Double, isRightToLeft: Bool)

    private static let gap = 12.0, rowGap = 5.0

    let document: PrintDocument
    let paper: Paper
    private var starts = [Start(item: 0)]

    var pages: Int { starts.count }

    init(_ document: PrintDocument, on paper: Paper) {
        self.document = document
        self.paper = paper
        while let next = page(from: starts[starts.count - 1], nil) { starts.append(next) }
    }

    /// The lines of a page, counted from 0, and the heights of the rules under its titles.
    func lines(ofPage page: Int) -> (lines: [Line], rules: [Double]) {
        var lines: [Line] = [], rules: [Double] = []
        _ = self.page(from: starts[page]) { line, rule in
            if let line { lines.append(line) }
            if let rule { rules.append(rule) }
        }
        return (lines, rules)
    }

    /// Draw a page with its top left corner at the origin of a flipped context.
    func draw(page: Int, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: paper.scale, y: paper.scale)
        let (lines, rules) = lines(ofPage: page)
        for line in lines {
            context.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: line.x, ty: line.baseline)
            let text = NSAttributedString(string: document.string(line.bytes), attributes: line.style.attributes(rightToLeft: line.isRightToLeft))
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for rule in rules { context.fill(CGRect(x: 0, y: rule, width: paper.column, height: 0.5)) }
    }

    /// Fill a page and answer where the next one begins, or nil after the last.
    private func page(from start: Start, _ place: ((Line?, Double?) -> Void)?) -> Start? {
        var y = 0.0, at = start, titled: Int?
        while at.item < document.items.count {
            switch document.items[at.item] {
            case .pageBreak:
                return at.item + 1 < document.items.count ? Start(item: at.item + 1) : nil
            case .text(let text, let style):
                var mark = at.marks.first ?? Mark(piece: text.pieces.lowerBound)
                if y > 0 {
                    y += style == .heading ? 14 : 6
                    // A heading stays with what follows it.
                    if style == .heading, y + style.lineHeight + 40 > paper.room { return at }
                }
                repeat {
                    if y > 0, y + style.lineHeight > paper.room { return Start(item: at.item, marks: [mark]) }
                    let cut = line(of: text, style, at: &mark, within: paper.column)
                    place?(Line(bytes: cut.bytes, style: style, isRightToLeft: cut.isRightToLeft,
                                x: cut.isRightToLeft ? paper.column - cut.width : 0, baseline: y + style.ascent), nil)
                    y += style.lineHeight
                } while mark.piece < text.pieces.upperBound
            case .table(let table):
                // The first row brings the titles, so that they never stand alone.
                if at.item + 1 < document.items.count, case .row = document.items[at.item + 1] { break }
                let titles = self.titles(of: table)
                if y > 0, y + 6 + height(titles) > paper.room { return at }
                if y > 0 { y += 6 }
                put(titles, .title, table, at: &y, place)
            case .row(let table, let first):
                let texts = Array(document.cells[first..<first + document.tables[table].count])
                let titles = titled == table ? [] : self.titles(of: table)
                let row = cuts(texts, .body, at.marks, table)
                let above = titled == table || y == 0 ? 0 : 6.0, needed = above + height(titles) + height(row)
                if y > 0, y + needed > paper.room {
                    // It begins the next page if that can hold it, or if hardly a line fits here.
                    let usual = titled == table ? self.titles(of: table) : titles
                    let begun = y + above + height(titles) + 3 * PrintStyle.body.lineHeight
                    if height(usual) + height(row) <= paper.room || begun > paper.room { return at }
                }
                y += above
                if titled != table { put(titles, .title, table, at: &y, place) }
                titled = table
                guard y + height(row) > paper.room else {
                    put(row, .body, table, at: &y, place)
                    break
                }
                // At least one line, or the pages would never end.
                let fitting = max(1, Int((paper.room - y) / PrintStyle.body.lineHeight))
                put(row.map { (Array($0.lines.prefix(fitting)), $0.marks) }, .body, table, at: &y, place)
                guard row.contains(where: { $0.lines.count > fitting }) else { break }
                return Start(item: at.item, marks: row.map { $0.marks[min(fitting, $0.marks.count - 1)] })
            }
            at = Start(item: at.item + 1)
        }
        return nil
    }

    // MARK: Rows

    /// The lines of each cell, and where each line begins, with where the last one ends.
    private typealias Cell = (lines: [Cut], marks: [Mark])

    /// Break the cells of a row, each from its mark, for as many lines as a page can hold.
    private func cuts(_ texts: [PrintDocument.Text], _ style: PrintStyle, _ marks: [Mark], _ table: Int) -> [Cell] {
        let most = Int(paper.room / style.lineHeight) + 2, columns = places(of: table)
        return texts.indices.map { index in
            let text = texts[index]
            var mark = marks.isEmpty ? Mark(piece: text.pieces.lowerBound) : marks[index]
            var cell: Cell = ([], [mark])
            while mark.piece < text.pieces.upperBound, cell.lines.count < most {
                cell.lines.append(line(of: text, style, at: &mark, within: columns[index].width))
                cell.marks.append(mark)
            }
            return cell
        }
    }

    /// The titles of a table, or nothing when all are empty.
    private func titles(of table: Int) -> [Cell] {
        let texts = document.tables[table].map(\.title)
        return texts.allSatisfy { $0.pieces.lowerBound == $0.pieces.upperBound } ? [] : cuts(texts, .title, [], table)
    }

    private func height(_ cells: [Cell]) -> Double {
        cells.isEmpty ? 0 : Double(max(1, cells.map { $0.lines.count }.max() ?? 1)) * PrintStyle.body.lineHeight + Self.rowGap
    }

    private func put(_ cells: [Cell], _ style: PrintStyle, _ table: Int, at y: inout Double, _ place: ((Line?, Double?) -> Void)?) {
        guard !cells.isEmpty else { return }
        if let place {
            for (index, column) in places(of: table).enumerated() {
                for (number, cut) in cells[index].lines.enumerated() {
                    let x = column.align == .trailing ? column.width - cut.width : 0
                    place(Line(bytes: cut.bytes, style: style, isRightToLeft: cut.isRightToLeft, x: column.x + x,
                               baseline: y + Double(number) * style.lineHeight + style.ascent), nil)
                }
            }
            if style == .title { place(nil, y + height(cells) - 3) }
        }
        y += height(cells)
    }

    private func places(of table: Int) -> [(x: Double, width: Double, align: PrintDocument.Align)] {
        let columns = document.tables[table], shares = columns.reduce(0) { $0 + $1.share }
        let room = max(1, paper.column - Self.gap * Double(columns.count - 1))
        var x = 0.0
        return columns.map { column in
            let width = room * column.share / shares
            defer { x += width + Self.gap }
            return (x, width, column.align)
        }
    }

    // MARK: Lines

    /// The next line of a text, by adding up the widths of its pieces, or of the
    /// characters of a piece that is wider than the line.
    private func line(of text: PrintDocument.Text, _ style: PrintStyle, at mark: inout Mark, within width: Double) -> Cut {
        let pieces = document.pieces
        guard mark.piece < text.pieces.upperBound else { return (text.start..<text.start, 0, false) }
        let first = mark.piece > text.pieces.lowerBound ? pieces[mark.piece - 1].end : text.start
        let isRightToLeft = pieces[mark.piece].isRightToLeft
        var begin = first, sum = 0.0, shown = 0.0, end = begin
        if mark.inside > 0 || Double(pieces[mark.piece].width - pieces[mark.piece].spaces) > width {
            let piece = pieces[mark.piece], letters = document.letters(of: piece, from: first, style)
            let printed = mark.inside > 0 ? letters[letters.startIndex + mark.inside - 1] : .init(end: first, offset: 0)
            begin = printed.end
            // The spaces after a word need no line of their own.
            let left = Double(piece.width) - printed.offset - Double(piece.spaces)
            if left > width + 0.01 {
                // At least one character, or the pages would never end.
                var next = letters.startIndex + mark.inside + 1
                while next < letters.endIndex, letters[next].offset - printed.offset <= width { next += 1 }
                let cut = letters[next - 1]
                while next < letters.endIndex, document.bytes[letters[next - 1].end] <= 32 { next += 1 }
                if next < letters.endIndex {
                    mark.inside = next - letters.startIndex
                    return (begin..<cut.end, cut.offset - printed.offset, isRightToLeft)
                }
            }
            (sum, shown, end) = (left + Double(piece.spaces), left, piece.end)
            mark = Mark(piece: mark.piece + 1)
        }
        while mark.piece < text.pieces.upperBound {
            let piece = pieces[mark.piece]
            if piece.endsLine {
                mark = Mark(piece: mark.piece + 1)
                break
            }
            // Core Text rounds in its own way.
            guard sum + Double(piece.width - piece.spaces) <= width + 0.01 else { break }
            shown = sum + Double(piece.width - piece.spaces)
            sum += Double(piece.width)
            end = piece.end
            mark = Mark(piece: mark.piece + 1)
        }
        var last = end
        while last > begin, document.bytes[last - 1] <= 32 { last -= 1 }
        return (begin..<last, shown, isRightToLeft)
    }
}
