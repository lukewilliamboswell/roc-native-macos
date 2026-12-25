import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// What is in a `ui-font` has its design, whenever it is made and wherever AppKit puts it.
@MainActor
enum FontTests {
    static let cases: [Case] = [
        Case("FontTests.everyControlFollows") { try everyControlFollows() },
        Case("FontTests.areaTextIsAsLargeAsInAField") { try areaTextIsAsLargeAsInAField() },
        Case("FontTests.theNearestDesignWins") { try theNearestDesignWins() },
        Case("FontTests.rowsFollow") { try rowsFollow("ui-list", row: "ui-row") },
        Case("FontTests.outlineRowsFollow") { try rowsFollow("ui-outline", row: "ui-outline-row") },
        Case("FontTests.sheetsAndPopoversFollow") { try sheetsAndPopoversFollow() },
        Case("FontTests.whatWentIsFreed") { try whatWentIsFreed() },
        Case("FontTests.onlyWhatStaysIsTold") { try onlyWhatStaysIsTold() },
        Case("FontTests.panesCanBeInside") { try panesCanBeInside() },
        Case("FontTests.rejectsDigits", fatalMessage: "ui-font: design monospaced-digits is not inherited, proportional, rounded, serif or monospaced") {
            try AlertTests.withHost { $0.apply([0] + font("monospaced-digits", 1, in: 0)) }
        },
    ]

    private typealias Part = (name: String, id: UInt32, parent: UInt32, attrs: [(String, String)])

    private static func make(_ parts: [Part]) -> [UInt8] {
        var batch: [UInt8] = [0]
        for part in parts {
            batch += AlertTests.elem(part.name, part.id, in: part.parent)
            for (name, value) in part.attrs { batch += AlertTests.attr(name, value, at: part.id) }
        }
        return batch
    }

    private static func font(_ design: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        AlertTests.elem("ui-font", id, in: parent) + AlertTests.attr("design", design, at: id)
    }

    private static func removed(_ name: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    /// AppKit draws the font of the title of a head, and not that of its cell.
    private static func headFont(_ table: NSTableView) -> NSFont? {
        guard let title = table.tableColumns.first?.headerCell.attributedStringValue, title.length > 0 else { return nil }
        return title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    }

    /// The font in which AppKit draws the words of a view.
    private static func shown(_ host: Host, _ id: UInt32) throws -> NSFont {
        let font: NSFont? = switch host.node(id).view {
        case let box as NSBox: box.titleFont
        case let group as RadioGroup: group.buttons.first?.font
        case let list as ListBox: headFont(list.table)
        case let outline as OutlineBox: headFont(outline.table)
        case let scroll as NSScrollView: (scroll.documentView as? NSTextView)?.font
        case let control as NSControl: control.font
        default: nil
        }
        return try require(font, "\(host.node(id).name ?? "The text") has no font.")
    }

    private static func has(_ design: String, _ host: Host, _ id: UInt32, _ what: String) throws {
        let font = try shown(host, id)
        let expected = FontWords.font(size: font.pointSize, weight: "regular", design: design)
        // AppKit has the usual font under two names.
        let isUsual = design == "proportional" && [".AppleSystemUIFont", ".SFNS-Regular"].contains(font.fontName)
        try check(isUsual || font.fontName == expected.fontName, "\(what), \(host.node(id).name ?? "the text") has the font \(font.fontName), not \(expected.fontName).")
    }

    private static func everyControlFollows() throws {
        let columns = "many\nname\t150\t40\t400\tleading\tresizable\tunsortable\tName"
        let kinds: [(String, [(String, String)])] = [
            ("ui-text", []), ("ui-text", [("size", "small")]), ("ui-editable-text", []), ("ui-status-text", []), ("ui-button", []), ("ui-button", [("size", "large"), ("title", "Export")]),
            ("ui-checkbox", [("tint", "purple")]), ("ui-link", []), ("ui-menu-button", []), ("ui-dropdown", [("choices", "a\nA")]), ("ui-segmented", [("choices", "a\nA")]),
            ("ui-radio-group", [("choices", "a\nA")]), ("ui-text-field", [("placeholder", "Name")]), ("ui-text-field", [("size", "mini")]), ("ui-secure-field", []),
            ("ui-search-field", []), ("ui-combo-box", []), ("ui-token-field", []), ("ui-date-picker", []), ("ui-time-picker", []), ("ui-text-area", []), ("ui-text-area", [("size", "small")]),
            ("ui-group-box", [("title", "Paper")]), ("ui-list", [("columns", columns)]), ("ui-outline", [("columns", columns)]),
        ]
        try AlertTests.withHost { host in
            // The same controls in a `ui-font` and beside it.
            var parts: [Part] = [("ui-vstack", 1, 0, []), ("ui-font", 2, 1, [("design", "rounded")]), ("ui-vstack", 3, 2, [])]
            for (index, (name, attrs)) in kinds.enumerated() {
                parts.append((name, UInt32(100 + index), 3, attrs))
                parts.append((name, UInt32(200 + index), 1, attrs))
            }
            host.apply(make(parts))
            let ids = kinds.indices.map { UInt32(100 + $0) }
            for id in ids {
                try has("rounded", host, id, "At first")
                try has("proportional", host, id + 100, "Outside")
            }
            host.apply([0] + AlertTests.attr("design", "serif", at: 2))
            for id in ids { try has("serif", host, id, "After a change") }
            host.apply([0] + removed("design", at: 2))
            for id in ids {
                try has("proportional", host, id, "Without a design")
                let height = host.node(id).item?.measure().height, wanted = host.node(id + 100).item?.measure().height
                try check(height == wanted, "\(host.node(id).name ?? "") kept the height of another font.")
            }
        }
    }

    private static func areaTextIsAsLargeAsInAField() throws {
        try AlertTests.withHost { host in
            host.apply(make([("ui-font", 1, 0, [("design", "rounded")]), ("ui-vstack", 2, 1, []), ("ui-text-field", 3, 2, []), ("ui-text-area", 4, 2, [])]))
            for size in ["mini", "small", "regular", "large"] {
                host.apply([0] + AlertTests.attr("size", size, at: 3) + AlertTests.attr("size", size, at: 4))
                let field = try shown(host, 3).pointSize, area = try shown(host, 4).pointSize
                try check(area == field, "Text of size \(size) has \(area) points in an area and \(field) in a field.")
                try has("rounded", host, 4, "In size \(size)")
            }
        }
    }

    private static func theNearestDesignWins() throws {
        try AlertTests.withHost { host in
            host.apply(make([
                ("ui-font", 1, 0, [("design", "serif")]), ("ui-vstack", 2, 1, []),
                ("ui-text", 3, 2, [("design", "proportional")]), ("ui-text", 4, 2, [("design", "monospaced-digits")]),
                ("ui-font", 5, 2, []), ("ui-button", 6, 5, []), ("ui-font", 7, 2, [("design", "rounded")]), ("ui-button", 8, 7, []),
                ("ui-text", 9, 2, [("design", "proportional-monospaced-digits")]),
            ]))
            for (outer, digits) in [("serif", "serif-monospaced-digits"), ("monospaced", "monospaced"), ("proportional", "monospaced-digits"), ("rounded", "rounded-monospaced-digits")] {
                host.apply([0] + AlertTests.attr("design", outer, at: 1))
                try has("proportional", host, 3, "In \(outer)")
                try has(digits, host, 4, "In \(outer)")
                try has(outer, host, 6, "In \(outer)")
                try has("rounded", host, 8, "In \(outer)")
                try has("monospaced-digits", host, 9, "In \(outer)")
            }
            host.apply([0] + removed("design", at: 7) + AlertTests.attr("design", "serif", at: 1))
            try has("serif", host, 8, "Without a design of its own")
        }
    }

    /// Only the rows that have views are told of a new design, and the others have it
    /// when they come in sight. Each row is as high as its text needs.
    private static func rowsFollow(_ kind: String, row: String) throws {
        try AlertTests.withHost { host in
            var parts: [Part] = [("ui-font", 1, 0, [("design", "rounded")]), (kind, 10, 1, [("height", "fixed:200")])]
            for index in 0..<UInt32(500) {
                parts.append((row, 1000 + index, 10, kind == "ui-outline" ? [("depth", "0"), ("disclosure", "leaf")] : []))
                parts.append(("ui-text", 2000 + index, 1000 + index, [("text-style", "large-title")]))
            }
            var batch = make(parts)
            for index in 0..<UInt32(500) { batch += AlertTests.text("Élodie", 3000 + index, in: 2000 + index) }
            host.apply(batch)
            let table = try require((host.node(10).view as? ListBox)?.table ?? (host.node(10).view as? OutlineBox)?.table, "Missing the table.")
            @MainActor func rows() -> [UInt32] { (0..<UInt32(500)).map { 2000 + $0 }.filter { host.node($0).view != nil } }
            @MainActor func look(_ design: String, _ what: String) throws {
                table.window?.contentView?.layoutSubtreeIfNeeded()
                let made = rows()
                try check(!made.isEmpty && made.count < 100, "\(what), \(made.count) rows have views.")
                for id in made { try has(design, host, id, what) }
                let sight = table.rows(in: table.visibleRect)
                for index in sight.location..<sight.location + sight.length {
                    let node = host.node(2000 + UInt32(index)), needs = node.item?.measure().height ?? 0
                    let has = Double(node.view?.frame.height ?? 0)
                    try check(has >= needs, "\(what), the text of row \(index) has \(has) of \(needs) points.")
                }
            }
            try look("rounded", "At first")
            let made = rows().count, before = host.primaryWindow.work.attrApply
            host.apply([0] + AlertTests.attr("design", "serif", at: 1))
            let told = host.primaryWindow.work.attrApply - before
            try check(told <= Int64(made + 2), "\(told) views were told of a design, and \(made) rows have views.")
            try look("serif", "After a change")
            table.scrollRowToVisible(400)
            try check(host.node(2400).view == nil || rows().contains(2400), "No row came in sight.")
            try look("serif", "After a scroll")
            host.apply([0] + AlertTests.attr("design", "rounded", at: 1))
            table.scrollRowToVisible(0)
            try look("rounded", "Back at the top")
        }
    }

    private static func sheetsAndPopoversFollow() throws {
        try AlertTests.withHost { host in
            host.apply(make([
                ("ui-font", 1, 0, [("design", "serif")]), ("ui-vstack", 2, 1, []), ("ui-sheet", 10, 2, []), ("ui-button", 11, 10, []),
                ("ui-popover", 20, 2, []), ("ui-popover-anchor", 21, 20, []), ("ui-button", 22, 21, []), ("ui-vstack", 23, 20, []), ("ui-text", 24, 23, []),
            ]))
            for id: UInt32 in [11, 22, 24] { try has("serif", host, id, "At first") }
            host.apply([0] + AlertTests.attr("design", "monospaced", at: 1))
            for id: UInt32 in [11, 22, 24] { try has("monospaced", host, id, "After a change") }
        }
    }

    private static func whatWentIsFreed() throws {
        // The usual design gives the views nothing, and they join all the same.
        for design in ["serif", "inherited"] { try AlertTests.withHost { host in
            weak var gone: Node?
            try autoreleasepool {
                host.apply(make([
                    ("ui-font", 1, 0, [("design", design)]), ("ui-vstack", 2, 1, []), ("ui-button", 3, 2, []),
                    ("ui-font", 4, 2, [("design", "rounded")]), ("ui-button", 5, 4, []),
                ]))
                gone = host.node(5)
                let fonts = host.fonts(of: host.node(1))
                try check(fonts.nodes.count == 2, "The font knows \(fonts.nodes.count) nodes, not the button and the font in it.")
                host.apply(commandBatch(AlertTests.remove(3), AlertTests.remove(4)))
                try check(fonts.nodes.isEmpty, "The font still knows \(fonts.nodes.count) nodes that went.")
            }
            try check(gone == nil, "The font still holds a button that went.")
        } }
    }

    /// A theme changes the design and makes much of the page anew in one batch.
    private static func onlyWhatStaysIsTold() throws {
        try AlertTests.withHost { host in
            var parts: [Part] = [("ui-font", 1, 0, [("design", "serif")]), ("ui-vstack", 2, 1, []), ("ui-button", 3, 2, [])]
            parts += [("ui-font", 4, 2, []), ("ui-button", 5, 4, [])]
            for id in UInt32(100)..<120 { parts.append(("ui-button", id, 2, [])) }
            host.apply(make(parts))
            let before = host.primaryWindow.work.attrApply
            var batch: [UInt8] = [0]
            batch += AlertTests.attr("design", "rounded", at: 1)
            for id in UInt32(100)..<120 {
                batch += AlertTests.remove(id)
                batch += AlertTests.elem("ui-button", id + 100, in: 2)
            }
            host.apply(batch)
            for id: UInt32 in [3, 5, 200, 219] { try has("rounded", host, id, "After a change") }
            // The design itself, the two buttons that stay, and each new one once.
            let told = host.primaryWindow.work.attrApply - before
            try check(told <= 23, "\(told) attributes were applied for 2 buttons that stay and 20 new ones.")
        }
    }

    private static func panesCanBeInside() throws {
        try AlertTests.withHost { host in
            host.apply(make([
                ("ui-window", 1, 0, []), ("ui-font", 2, 1, [("design", "serif")]), ("ui-panes", 3, 2, []),
                ("ui-pane", 4, 3, [("role", "sidebar")]), ("ui-button", 5, 4, []), ("ui-pane", 6, 3, []), ("ui-button", 7, 6, []),
            ]))
            try check(host.primaryWindow.panes?.node === host.node(3), "The window has no panes.")
            for id: UInt32 in [5, 7] { try has("serif", host, id, "In a pane") }
        }
    }
}
