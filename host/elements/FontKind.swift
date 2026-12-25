import AppKit
import HostCore
import HostDrawing

/// The font design that a `ui-font`, or the page without one, gives what is in it.
/// It knows the views that show text in it, so that a new design goes to them alone,
/// wherever AppKit has put them.
@MainActor
final class FontScope {
    /// The one around it, or nil for that of the page, whose design never changes.
    let outer: FontScope?
    fileprivate(set) var word: String
    /// The nodes that take their font from here, among them each `ui-font` in it.
    var nodes: [Node] { members.values.map(\.node) }
    /// Each with the design that it shows.
    private var members: [ObjectIdentifier: (node: Node, design: String)] = [:]

    init(outer: FontScope?, word: String) {
        self.outer = outer
        self.word = word
    }

    fileprivate func join(_ n: Node) { members[ObjectIdentifier(n)] = (n, design) }
    fileprivate func leave(_ n: Node) { members.removeValue(forKey: ObjectIdentifier(n)) }

    /// The nodes that show another design than that of now, which they are to take.
    fileprivate func takeOutdated() -> [Node] {
        let design = design
        let outdated = members.filter { $0.value.design != design }
        for (id, member) in outdated { members[id] = (member.node, design) }
        return outdated.values.map(\.node)
    }

    /// One of the designs of the system font, never `inherited`.
    var design: String { word == FontKind.inherited ? outer?.design ?? "proportional" : word }

    /// The design of a view in it, with its digits, as `FontWords` names them.
    func design(_ word: String?) -> String {
        switch word ?? FontKind.inherited {
        case FontKind.inherited: return design
        case "monospaced-digits":
            switch design {
            case "proportional": return "monospaced-digits"
            case "monospaced": return "monospaced"
            default: return design + "-monospaced-digits"
            }
        case "proportional-monospaced-digits": return "monospaced-digits"
        case let own: return own
        }
    }

    /// A font of AppKit's in this design, with the same size.
    func font(_ usual: NSFont) -> NSFont {
        let design = design
        return design == "proportional" ? usual : FontWords.font(size: usual.pointSize, weight: "regular", design: design)
    }
}

/// `ui-font`: the font of what is in it. It has no view.
@MainActor
final class FontKind: ElementHandler, ElementKind {
    static let names = ["ui-font"]
    static let inherited = "inherited"

    func takesFont(_ n: Node) -> Bool { true }

    /// A new design moves the views that take it, and each asks for its own layout.
    func isPaintOnly(_ attr: String) -> Bool { attr == "design" }

    func refreshOwner(_ n: Node) -> RefreshOwner {
        n.parent?.view is RowContainer ? .selfAndAncestor : .ancestor
    }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let list = n.parent?.view as? RowContainer {
            list.refreshCell(n)
            host.markListSelection(above: n)
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard name == "design", let host else { return false }
        let word = value ?? Self.inherited
        guard [Self.inherited, "proportional", "rounded", "serif", "monospaced"].contains(word) else {
            fatal("ui-font: design \(word) is not inherited, proportional, rounded, serif or monospaced")
        }
        let scope = host.fonts(of: n), before = scope.design
        scope.word = word
        guard scope.design != before else { return true }
        // Much of what is in it can leave in the same batch, or come with the new design.
        if host.turnQueue.applying { host.changedFonts.append(scope) } else { host.spread(scope) }
        return true
    }

    func applyFont(_ n: Node) {
        guard let scope = host?.fonts(of: n), scope.word == Self.inherited else { return }
        host?.spread(scope)
    }
}

extension Host {
    /// The fonts around a node, or for a `ui-font` its own. Each node asks its parent
    /// once and keeps the answer, because no node gets another parent.
    func fonts(of n: Node) -> FontScope {
        if let known = n.fonts { return known }
        let around = n.parent.map(fonts(of:)) ?? pageFonts
        let own = n.name == "ui-font" ? FontScope(outer: around, word: n.attrs["design"] ?? FontKind.inherited) : around
        if n.parent != nil { n.fonts = own }
        return own
    }

    /// The scope that a node joins and leaves: for a `ui-font` the one around its own.
    private func scope(around n: Node) -> FontScope {
        let own = fonts(of: n)
        return n.name == "ui-font" ? own.outer ?? own : own
    }

    /// Give a new view the design around it, and tell it of the next one.
    func joinFonts(_ n: Node) {
        let scope = scope(around: n)
        guard scope !== pageFonts else { return }
        scope.join(n)
        if scope.design != "proportional" { applyFont(n) }
    }

    func leaveFonts(_ n: Node) {
        // One that was never asked for its fonts joined none.
        if n.fonts != nil { scope(around: n).leave(n) }
    }

    /// Give the views that stay after a batch the designs that it changed.
    func spreadFonts() {
        let scopes = changedFonts
        changedFonts = []
        for scope in scopes { spread(scope) }
    }

    fileprivate func spread(_ scope: FontScope) {
        for node in scope.takeOutdated() { applyFont(node) }
    }

    fileprivate func applyFont(_ n: Node) {
        if case .text = n.kind {
            (n.view as? Label)?.font = fonts(of: n).font(Self.labelFont)
        } else {
            elementKind(for: n)?.applyFont(n)
        }
        if n.view != nil { window(of: n)?.work.attrApply += 1 }
        sizeChanged(n)
    }

    /// The heads of the columns of a list or an outline. AppKit draws one without the font
    /// of its cell unless its title has the font too, and then not bold for the sorted column.
    func applyHeadFont(_ table: NSTableView, _ n: Node) {
        let scope = fonts(of: n)
        guard scope !== pageFonts, let head = table.headerView else { return }
        let sorted = table.sortDescriptors.first?.key
        for column in table.tableColumns {
            let title = column.headerCell.attributedStringValue
            guard title.length > 0 else { continue }
            let isSorted = sorted != nil && column.sortDescriptorPrototype?.key == sorted
            var look = title.attributes(at: 0, effectiveRange: nil)
            look[.font] = FontWords.font(size: Self.headFont.pointSize, weight: isSorted ? "bold" : "regular", design: scope.design)
            column.headerCell.attributedStringValue = NSAttributedString(string: title.string, attributes: look)
        }
        head.needsDisplay = true
    }

    private static let headFont = NSTableHeaderCell(textCell: "").font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)

    /// The font of a label that AppKit makes.
    private static let labelFont = NSTextField(labelWithString: "").font ?? .systemFont(ofSize: NSFont.systemFontSize)
}
