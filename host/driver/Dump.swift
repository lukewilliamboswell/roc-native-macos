// The window as an S-expression (`expect-dump`, `expect-tree`).

import AppKit
import HostCore
import HostDrawing

/// One item of a dumped node: a node, or a fixed form such as `(more)`.
@MainActor
enum DumpItem {
    case node(Node)
    case framed(Node, NSRect)
    case form(String)
}

extension WindowHost {
    /// The window and its view tree, one node a line, as the tool reads it
    /// (cli/Spec.roc): `(window :width 360 :height 237 (vstack :views 1 …))`.
    func dumpWindow() -> [String] {
        guard let root else { return [] }
        let size = usableContentSize
        let state = state == .normal ? "" : " :state \(state.rawValue)"
        let scheme = appearance.scheme == .system ? "" : " :scheme \(appearance.scheme.rawValue)"
        let material = appearance.material.map { " :material \($0.rawValue)" } ?? ""
        let fill = appearance.fill.map { " :background \($0)" } ?? ""
        let titleBar = appearance.titleBar == .standard ? "" : " :title-bar \(appearance.titleBar.rawValue)"
        let appearanceAttrs = scheme + material + fill + titleBar
        // A window too small for its content scrolls it: the content's own
        // size follows the window's, in whichever dimension it scrolls.
        let whole = document.frame.size
        // A window that nobody sees gets its size when it shows.
        let wider = !isUnseen && whole.width > size.width + 0.5 ? " :content-width \(Int(whole.width))" : ""
        let taller = !isUnseen && whole.height > page.frame.height + 0.5 ? " :content-height \(Int(whole.height))" : ""
        let title = hasWindowDeclaration ? " :title \(Host.quote(window.title))" : ""
        let subtitle = hasWindowDeclaration && !window.subtitle.isEmpty ? " :subtitle \(Host.quote(window.subtitle))" : ""
        let edited = window.isDocumentEdited ? " :edited #t" : ""
        let tabs = tabCount > 1 ? " :tabs \(tabCount)\(isBehindTab ? " :behind #t" : "")" : ""
        let hidden = isHidden ? " :hidden #t" : ""
        let position: String
        if case .at = declaration?.position, Settings.current.screen == .virtual {
            position = " :position (\(Int(window.frame.minX)) \(Int(SpecScreen.frame(for: window).maxY - window.frame.maxY)))"
        } else {
            position = ""
        }
        var out = ["(window :width \(Int(size.width)) :height \(Int(size.height))\(state)\(appearanceAttrs)\(wider)\(taller)\(title)\(subtitle)\(edited)\(tabs)\(hidden)\(position)"]
        tree(root, 1, &out)
        if let toolbar = toolbar.node { tree(toolbar, 1, &out) }
        if let backdrop = declarationNode?.children.first(where: { $0.name == "ui-backdrop" }) { tree(backdrop, 1, &out) }
        if let statusBar { tree(statusBar, 1, &out) }
        for entry in alerts.ordered { tree(entry.node, 1, &out) }
        if let entry = drivenSheet { entry.content.tree(entry.node, 1, &out) }
        if let host, host.primaryWindow === self, host.dockTile.node != nil {
            let tile = host.dockTile
            var form = "  (dock-tile"
            if let badge = tile.badge { form += " :badge \(Host.quote(badge))" }
            if tile.progress != .idle { form += " :progress \(Host.quote(tile.progress.dockWord))" }
            out.append(form + ")")
        }
        if let host, host.primaryWindow === self {
            for item in host.statusItems.all {
                let attrs = item.node.attrs, title = item.place.button.title
                var form = "  (status-item \(Host.quote(attrs["label"] ?? "")) :icon \(Host.quote(attrs["icon"] ?? ""))"
                if !title.isEmpty { form += " :title \(Host.quote(title))" }
                if item.key != "main" { form += " :key \(Host.quote(item.key))" }
                out.append(form + (item.menu == nil ? "" : " \(localMenuItems(item.node))") + ")")
            }
        }
        // The absolute path shown by a view can affect its natural size.
        // Preserve measurements for dumps whose size does not depend on it.
        if let specSteps = host?.specSteps, out.contains(where: { specSteps.normalize($0) != $0 }) {
            out[0] = "(window :width _ :height _\(state)\(appearanceAttrs)\(wider)\(taller)\(title)\(subtitle)\(position)"
        }
        out[out.count - 1] += ")"
        return out
    }

    /// One node as an S-expression, one node a line, indented two spaces a
    /// level; a node's closing parenthesis ends its last line.
    func tree(_ n: Node, _ depth: Int, _ out: inout [String], frame: NSRect? = nil) {
        let pad = String(repeating: "  ", count: depth)
        let (kind, items) = form(n)
        let head = frame.map { "\(kind) :frame (\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height)))" } ?? kind
        if items.isEmpty {
            out.append("\(pad)(\(head))")
            return
        }
        out.append("\(pad)(\(head)")
        for item in items {
            switch item {
            case .node(let child): tree(child, depth + 1, &out)
            case .framed(let child, let rect): tree(child, depth + 1, &out, frame: rect)
            case .form(let text): out.append("\(pad)  \(text)")
            }
        }
        out[out.count - 1] += ")"
    }

    /// A node's head (its kind, text and attributes) and what it holds.
    func form(_ n: Node) -> (String, [DumpItem]) {
        var name = n.name ?? "text"
        if name == "ui-window", n === root {
            // A document window uses its declaration as the root stack.
            name = "vstack"
        } else if name.hasPrefix("ui-") {
            name = String(name.dropFirst(3))
        }
        switch n.name {
        case "ui-toolbar":
            let style = n.attrs["style"] ?? "automatic"
            let display = n.attrs["display"] ?? "standard"
            let mode = display == "standard" ? "" : " :display \(display)"
            return ("toolbar :style \(style)\(mode)", n.children.filter { $0.name != nil }.map(DumpItem.node))
        case "ui-panes": return (name, n.children.filter { $0.name == "ui-pane" }.map(DumpItem.node))
        case "ui-pane":
            if panes?.isCollapsed(n) == true { return ("\(n.attrs["role"] ?? "content") :collapsed #t", []) }
            let background = n.attrs["background"].map { $0 == "standard" ? "" : " :background \($0.dropFirst("solid:".count))" } ?? ""
            return ((n.attrs["role"] ?? "content") + background, n.children.filter { $0.layoutName != nil }.map(DumpItem.node))
        case "ui-toolbar-space": return ("space", [])
        case "ui-toolbar-flexible-space": return ("flexible-space", [])
        case "ui-toolbar-toggle-sidebar", "ui-toolbar-sidebar-separator", "ui-toolbar-toggle-inspector", "ui-toolbar-inspector-separator":
            return (String((n.name ?? "").dropFirst("ui-toolbar-".count)), [])
        case "ui-toolbar-item":
            return ("item \(Host.quote(n.attrs["title"] ?? ""))", [])
        case ToolbarDelegate.searchName:
            let text = (n.view as? NSTextField)?.stringValue ?? ""
            let hint = n.attrs["placeholder"] ?? ""
            return ("search \(Host.quote(text))" + (hint == "Search" ? "" : " :placeholder \(Host.quote(hint))"), [])
        case "ui-toolbar-menu":
            let title = Host.quote(n.attrs["title"] ?? "")
            let items = n.children.first { $0.name == "ui-menu" }?.children ?? []
            let titles = items.compactMap { $0.attrs["title"].map(Host.quote) }
            return ("menu \(title) :items (\(titles.joined(separator: " ")))", [])
        case "ui-context-menu" where n.lazy == nil:
            return ("context-menu \(localMenuItems(n))", n.children.filter { $0.layoutName != nil }.map(DumpItem.node))
        case "ui-menu-button":
            let title = Host.quote(n.attrs["title"] ?? "")
            let enabled = (n.view as? NSControl)?.isEnabled ?? (n.attrs["enabled"] != "false")
            return ("menu-button \(title) \(localMenuItems(n))\(tint(n))\(enabled ? "" : " :enabled #f")", [])
        default: break
        }
        if n.name == "ui-editable-text" {
            let field = n.view as? EditableLabel
            let text = field?.editor?.string ?? n.attrs["value"] ?? ""
            let editing = field?.editing == true ? " :editing #t" : ""
            let locked = n.attrs["editing"] == "locked" ? " :locked #t" : ""
            return ("editable-text \(Host.quote(text))\(looks(n, ["tint": "standard", "substitutions": "system"]))\(editing)\(locked)", [])
        }
        let laidOut = n.children.flatMap { (child: Node) -> [Node] in child.name == "ui-window" ? child.children : [child] }
        let children = laidOut.filter { $0.layoutName != nil && $0.name != "ui-alert" && $0.name != "ui-sheet" }
        let named = children.map(DumpItem.node)
        if n.name == "ui-sheet" {
            let label = n.attrs["label"] ?? ""
            let name = label.isEmpty ? "sheet" : "sheet \(Host.quote(label))"
            let size = window.contentView?.frame.size ?? .zero
            var items = named
            if let toolbar = toolbar.node { items.append(.node(toolbar)) }
            items.append(contentsOf: alerts.ordered.map { .node($0.node) })
            return ("\(name) :width \(Int(size.width)) :height \(Int(size.height))", items)
        }
        if n.name == "ui-alert" {
            return ("alert \(Host.quote(n.alertMessage)) :style \(n.attrs["style"] ?? "informational")", named)
        }
        if n.name == "ui-alert-button" {
            return ("button \(Host.quote(n.textContent)) :role \(n.attrs["role"] ?? "normal")", [])
        }
        if n.name == "ui-popover" {
            let anchor = n.popoverAnchor?.children.first { $0.layoutName != nil }
            let children = [anchor, n.popoverContent].compactMap { $0 }.map(DumpItem.node)
            let background = n.attrs["background"].map { " :background \($0.dropFirst("solid:".count))" } ?? ""
            return ("popover :presentation \(n.attrs["presentation"] ?? "dismissed")\(background)", children)
        }
        if n.name == "ui-hover" {
            return (name + (hovered.contains { $0 === n } ? " :pointer-inside #t" : ""), named)
        }
        if n.name == "ui-font" { return ("\(name) :design \(n.attrs["design"] ?? "inherited")", named) }
        if n.name == "ui-tooltip" {
            return ("\(name) \(Host.quote(n.attrs["text"] ?? ""))", named)
        }
        if n.name == "ui-labeled", let label = children.first?.view as? NSTextField {
            return ("labeled \(Host.quote(label.stringValue)) :placement \(n.attrs["placement"] ?? "leading")",
                    children.dropFirst().map(DumpItem.node))
        }
        if n.name == "ui-form-row" || n.name == "ui-status-bar" || n.name == "ui-backdrop" { return (name, named) }
        var rowSelection = ""
        if n.name == "ui-row" {
            let selected = n.lazy == nil ? n.attrs["selected"] : (n.parent?.view as? ListBox)?.selectionWord(for: n)
            let section = (n.parent?.view as? ListBox)?.isSectionHeader(n) ?? ListBox.isSectionWord(n.attrs["kind"])
            if section { rowSelection = " :section #t" }
            else if selected == "true" { rowSelection = " :selected #t" }
            if let (list, _) = host?.columnList(of: n) {
                return (name + rowSelection, list.displayedChildren(of: n).map(DumpItem.node))
            }
        }
        if n.name == "ui-tile", let tiles = n.parent?.view as? TilesBox {
            let selected = tiles.isSelected(n) ? " :selected #t" : ""
            return (name + selected, named)
        }
        if let (outline, row) = host?.rowOutline(of: n) {
            let depth = outline.rowAttribute("depth", for: row) ?? "0"
            let disclosure = outline.rowAttribute("disclosure", for: row) ?? "leaf"
            let selected = outline.isSelected(row) ? " :selected #t" : ""
            return ("\(name) :depth \(depth) :disclosure \(disclosure)\(selected)", named)
        }
        switch n.view {
        case let grid as GridBox:
            let columns = grid.columns.joined(separator: " ")
            return ("\(name) :columns (\(columns)) :rows \(grid.numberOfRows) :height \(Int(grid.frame.height))", named)
        case let group as RadioGroup:
            let label = Host.quote(n.controlLabel)
            let items = group.buttons.map { Host.quote($0.title) }.joined(separator: " ")
            let selected = group.selectedButton.map { " :selected \(Host.quote($0.title))" } ?? ""
            let enabled = n.attrs["enabled"] == "false" ? " :enabled #f" : ""
            return ("\(name) \(label) :items (\(items))\(selected)\(tint(n))\(enabled)", [])
        case let s as Stack where n.name != nil:
            return ("\(name) :views \(s.arrangedSubviews.count)\(rowSelection)", named)
        case let flow as Flow:
            let geometry = n.name == "ui-wrap" ? ":lines \(flow.placement.lines.count)" : ":columns \(flow.placement.columns)"
            let items: [DumpItem] = children.map { child in
                guard let view = host?.shownView(child), let frame = flow.frame(of: view) else { return .node(child) }
                return .framed(child, frame)
            }
            return ("\(name) \(geometry)", items)
        case let split as SplitBox:
            return ("\(name) :axis \(split.axisWord) :primary \(split.primaryPoints) :collapsed \(split.actual.rawValue)\(looks(n, ["divider-tint": "standard"]))", named)
        case let box as ScrollBox:
            let size = box.document.bounds.size
            let visible = box.documentVisibleRect
            let rect = "\(Int(visible.minX)) \(Int(visible.minY)) \(Int(visible.width)) \(Int(visible.height))"
            let head = "\(name) :views \(box.stack.arrangedSubviews.count) :height \(Int(box.frame.height)) :axis \(box.axis.rawValue)"
            return ("\(head) :content-width \(Int(size.width)) :content-height \(Int(size.height)) :visible (\(rect))", named)
        case let box as RowContainer:
            let selected = box.selectedRow
            let shown = box.visibleRowRange()
            let columnList = (box as? ListBox).flatMap { $0.hasColumns ? $0 : nil }
            let realized = box.rowModel.rows.filter { row in
                if let columnList { return columnList.isRealized(row) }
                if let outline = box as? OutlineBox { return outline.isRealized(row) }
                return (host?.shownView(row) ?? row.view) != nil
            }.count
            var head: String
            if let tiles = box as? TilesBox {
                head = "\(name) :tiles \(box.rowCount) :with-views \(realized) :per-line \(tiles.perLine)"
            } else {
                head = "\(name) :rows \(box.rowCount) :with-views \(realized)"
            }
            if box.allowsMultipleSelection { head += " :selected-count \(box.selectedRows.count)" }
            else if selected >= 0 { head += " :selected \(selected)" }
            head += " :height \(Int(n.view?.frame.height ?? 0))"
            if !shown.isEmpty { head += " :visible-from \(shown.lowerBound) :visible-to \(shown.upperBound - 1)" }
            if let list = box as? ListBox, let index = list.floatingSectionIndex,
               let row = list.rowModel.node(at: index), let heading = host?.shownNode(row) {
                head += " :floating \(Host.quote(heading.textContent))"
            }
            if let columnList {
                let keys = columnList.displayedColumnKeys.map(Host.atom).joined(separator: " ")
                let headings = columnList.table.tableColumns.map { Host.quote($0.headerCell.title) }.joined(separator: " ")
                let widths = columnList.table.tableColumns.map { String(Int($0.width.rounded())) }.joined(separator: " ")
                head += " :columns (\(keys)) :headings (\(headings)) :widths (\(widths))"
                head += filling(columnList.table, columnList.widths)
                if let sort = columnList.displayedSort {
                    head += " :sort (\(Host.atom(sort.key)) \(sort.direction))"
                }
            }
            if let outline = box as? OutlineBox, outline.hasColumns {
                let keys = outline.displayedColumnKeys.map(Host.atom).joined(separator: " ")
                let headings = outline.table.tableColumns.map { Host.quote($0.headerCell.title) }.joined(separator: " ")
                let widths = outline.table.tableColumns.map { String(Int($0.width.rounded())) }.joined(separator: " ")
                head += " :columns (\(keys)) :headings (\(headings)) :widths (\(widths))"
                head += filling(outline.table, outline.widths)
            }
            head += looks(n, ["border": "bezel", "background": "control-background", "grid": "none none", "grid-tint": "standard", "min-row-height": "16", "tint": "standard", "selection-shape": "automatic"])
            var items: [DumpItem] = []
            for i in shown.lowerBound..<min(shown.lowerBound + 3, box.rowCount) {
                if let c = box.rowModel.node(at: i) { items.append(.node(c)) } else { items.append(.form("(placeholder)")) }
            }
            if box.rowCount > 3 { items.append(.form("(more)")) }
            return (head, items)
        case let popup as NSPopUpButton:
            return ("\(name) \(Host.quote(popup.titleOfSelectedItem ?? "")) :items (\(popup.itemTitles.map(Host.quote).joined(separator: " ")))\(looks(n, ["bezel": "push", "tint": "standard"]))", [])
        case let control as NSSegmentedControl:
            let titles = (0..<control.segmentCount).map { Host.quote(control.label(forSegment: $0) ?? "") }
            let chosen = control.selectedSegment >= 0 ? " :selected \(Host.quote(control.label(forSegment: control.selectedSegment) ?? ""))" : ""
            return ("\(name) :items (\(titles.joined(separator: " ")))\(chosen)\(tint(n))", [])
        case let toggle as NSSwitch:
            let label = Host.quote(n.controlLabel)
            return ("\(name) \(label) :checked \(toggle.state == .on ? "#t" : "#f")\(toggle.isEnabled ? "" : " :enabled #f")", [])
        case let b as NSButton:
            if n.name == "ui-checkbox" {
                let checked = b.state == .mixed ? "mixed" : b.state == .on ? "#t" : "#f"
                return ("\(name) \(Host.quote(Host.title(of: b, n))) :checked \(checked)\(tint(n))\(b.isEnabled ? "" : " :enabled #f")", [])
            }
            if n.name == "ui-disclosure" {
                let label = Host.quote(n.attrs["label"] ?? "")
                return ("\(name) \(label) :expanded \(b.state == .on ? "#t" : "#f")\(tint(n))\(b.isEnabled ? "" : " :enabled #f")", [])
            }
            return ("\(name) \(Host.quote(Host.title(of: b, n)))\(tint(n))\(b.isEnabled ? "" : " :enabled #f")", [])
        case let f as NSTextField where n.name == "ui-text" || n.name == "ui-status-text":
            let usual = ["text-style": "body", "font-size": "standard", "weight": "standard", "design": "inherited", "color": "label"]
            let font = n.attrs["font"].flatMap { _ in f.font }.map { " :font \(Host.quote($0.fontName))" } ?? ""
            let enabled = n.attrs["enabled"] == "false" ? " :enabled #f" : ""
            return ("\(name) \(Host.quote(f.stringValue))\(looks(n, usual))\(font)\(enabled)", [])
        case let field as TokenField:
            let label = Host.quote(n.controlLabel)
            let tokens = field.committed.map(Host.quote).joined(separator: " ")
            return ("\(name) \(label) :tokens (\(tokens))\(looks(n, Self.fieldLook.merging(["style": "standard"]) { own, _ in own }))\(field.isEnabled ? "" : " :enabled #f")", [])
        case let f as NSTextField where n.name == "ui-secure-field":
            let label = Host.quote(n.controlLabel)
            return ("\(name) \(label) :filled \(f.stringValue.isEmpty ? "#f" : "#t")\(looks(n, Self.fieldLook))", [])
        case let f as NSTextField:
            var selection = ""
            if n.attrs["selection"] != nil, let editor = f.currentEditor() as? NSTextView,
               editor === window.firstResponder {
                let range = ScalarSelection(range: editor.selectedRange(), in: editor.string)
                selection = " :selection (\(range.start) \(range.end))"
            }
            return ("\(name) \(Host.quote(f.stringValue))\(selection)\(looks(n, Self.fieldLook))", [])
        case let picker as CivilPicker:
            let label = Host.quote(n.controlLabel)
            let field = picker.showsDate ? "date" : "time"
            let disabled = picker.isEnabled ? "" : " :enabled #f"
            return ("\(name) \(label) :\(field) \(picker.observation())\(looks(n, Self.fieldLook))\(disabled)", [])
        case let well as NSColorWell:
            let label = Host.quote(n.controlLabel)
            let value = Host.colorWellText(well.color) ?? ""
            return ("\(name) \(label) :value \(value)\(well.isEnabled ? "" : " :enabled #f")", [])
        case let stepper as InputStepper:
            let label = Host.quote(n.controlLabel)
            let number = stepper.number
            return ("\(name) \(label) :value \(number.value) :min \(number.bounds.lowerBound) :max \(number.bounds.upperBound)\(stepper.isEnabled ? "" : " :enabled #f")", [])
        case let level as InputLevelIndicator:
            let label = Host.quote(n.controlLabel)
            let number = level.number
            let min = number.bounds.lowerBound == 0 ? "" : " :min \(number.bounds.lowerBound)"
            let style = n.attrs["style"] ?? "continuous"
            return ("\(name) \(label) :value \(number.value)\(min) :max \(number.bounds.upperBound) :style \(style)\(tint(n))\(level.isEnabled ? "" : " :enabled #f")", [])
        case let s as NSSlider:
            if let controlled = Host.sliderDisplayedEngineValue(s, n), Int64(exactly: s.doubleValue) != controlled {
                return ("\(name) :value \(controlled).0\(tint(n))", [])
            }
            return ("\(name) :value \(s.doubleValue)\(tint(n))", [])
        case let s as NSScrollView where n.name == "ui-text-area":
            let text = s.documentView as? NSTextView
            return ("\(name) \(Host.quote(text?.string ?? ""))\(text?.isEditable == false ? " :enabled #f" : "")\(looks(n, ["border": "bezel", "background": "text-background", "color": "label", "size": "regular", "tint": "standard", "substitutions": "system"]))", [])
        case let image as NSImageView:
            let label = looks(n, ["label": ""]) + SymbolKind.dump(n.attrs)
            return ("\(name) \(Host.atom(n.attrs["symbol"] ?? ""))\(image.image == nil ? " :missing #t" : "")\(label)", [])
        case let picture as Picture:
            let (wide, high) = picture.pixels
            let named = picture.name.isEmpty ? "" : " \(Host.atom(picture.name))"
            return ("\(name)\(named)\(picture.isRefused ? " :missing #t" : "")\(wide > 0 ? " :pixels \(wide)x\(high)" : "") :width \(Int(picture.frame.width)) :height \(Int(picture.frame.height))\(looks(n, ["scaling": "fit", "label": ""]))", [])
        case is NSProgressIndicator:
            let label = Host.quote(n.controlLabel)
            return ("\(name) \(label) \(Host.progressText(n))\(tint(n))", [])
        case let surface as DrawingSurface:
            // A drawing surface, and its last frame's scene (Drawing.swift).
            surface.produceIfDue()
            let regions = surface.regionCount > 0 ? " :regions \(surface.regionCount)" : ""
            let topOffset: CGFloat?
            if appearance.titleBar == .overContent, surface.window === window {
                let frame = surface.convert(surface.bounds, to: nil)
                topOffset = window.frame.height - frame.maxY
            } else {
                topOffset = nil
            }
            return ("\(name) \(surface.dumpHead(topOffset: topOffset))\(regions)", surface.sceneForms().map { DumpItem.form($0) })
        case is Overlay:
            return ("\(name)\(looks(n, ["horizontal": "fill", "vertical": "bottom"]))", named)
        case let box as GroupBox:
            return ("\(name) \(Host.quote(box.title))", named)
        case is DropZoneView:
            return ("\(name)\(looks(n, ["outline": "always"]))", named)
        case is Surface:
            return ("\(name)\(looks(n, ["fill": "control-background", "border": "none", "shadow": "none", "opacity": "1"]))", named)
        default:
            return (name + rowSelection, [])
        }
    }

    private func localMenuItems(_ n: Node) -> String {
        let children = ContextMenuKind.declaration(n)?.children ?? []
        let titles = children.compactMap { $0.attrs["title"].map(Host.quote) }
        return ":items (\(titles.joined(separator: " ")))"
    }

    /// The look attributes among `usual`'s keys whose value is not the
    /// usual one, as ` :name value …`, so a dump shows what the app styled.
    private static let fieldLook = ["border": "bezel", "color": "label", "background": "clear", "tint": "standard", "substitutions": "system"]

    /// The columns that take the room that is left.
    private func filling(_ table: NSTableView, _ widths: ColumnWidths) -> String {
        let keys = table.tableColumns.filter(widths.fills).map { Host.quote($0.headerCell.title) }
        return keys.isEmpty ? "" : " :fill (\(keys.joined(separator: " ")))"
    }

    private func tint(_ n: Node) -> String { looks(n, ["tint": "standard"]) }

    func looks(_ n: Node, _ usual: [String: String]) -> String {
        let changed = usual.keys.sorted().compactMap { key in
            n.attrs[key].flatMap { $0 == usual[key] ? nil : " :\(key) \(Host.atom($0))" }
        }
        return changed.joined()
    }

}

extension Host {
    /// Use the validated source counts. AppKit rounds them above 2^53.
    static func progressText(_ node: Node) -> String {
        let word = node.attrs["progress"] ?? "idle"
        return word == "indeterminate" ? "busy" : word
    }

    /// A string, quoted with the escapes a spec reads.
    static func quote(_ s: String) -> String {
        SpecSteps.quote(s)
    }

    static func atom(_ s: String) -> String { SpecSteps.atom(s) }
}

/// The host's menu structure, before AppKit adds system content and validates actions.
/// Undo, Redo and Delete have the title of the moment.
@MainActor
enum MenuBarDump {
    struct Label {
        let title: String
        let chord: String?

        @MainActor init(_ item: NSMenuItem) {
            title = item.title
            chord = item.keyEquivalent.isEmpty ? nil :
                Menus.chordName(item.keyEquivalent, flags: Menus.keyFlags(item.keyEquivalentModifierMask))
        }
    }

    static func lines(_ bar: NSMenu, originals: [ObjectIdentifier: Label], include: (NSMenuItem) -> Bool) -> [String] {
        var out = ["(menu-bar"]
        for item in bar.items where include(item) {
            append(item, depth: 1, originals: originals, include: include, to: &out)
        }
        out[out.count - 1] += ")"
        return out
    }

    private static func append(_ item: NSMenuItem, depth: Int, originals: [ObjectIdentifier: Label],
                               include: (NSMenuItem) -> Bool, to out: inout [String]) {
        let pad = String(repeating: "  ", count: depth)
        let label = EditCommand(item.action) == nil ? originals[ObjectIdentifier(item)] ?? Label(item) : Label(item)
        let title = Host.quote(label.title)
        if let submenu = item.submenu {
            out.append("\(pad)(menu \(title)")
            for child in submenu.items where include(child) {
                append(child, depth: depth + 1, originals: originals, include: include, to: &out)
            }
            out[out.count - 1] += ")"
        } else if item.isSeparatorItem {
            out.append("\(pad)(separator)")
        } else {
            var head = "\(pad)(item \(title)"
            if let key = label.chord { head += " :key \(Host.quote(key))" }
            if let node = (item as? AppMenuItem)?.node {
                if node.attrs["enabled"] == "false" { head += " :enabled #f" }
                if let checked = node.attrs["checked"] { head += checked == "true" ? " :checked #t" : " :checked #f" }
            }
            out.append(head + ")")
        }
    }
}
