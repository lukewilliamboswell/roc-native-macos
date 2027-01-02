import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ElementKindTests {
    private typealias Words = [(String, String)]

    @MainActor
    private struct Fixture {
        let name: String
        let layout: Words
        let paint: Words
        let model: Words
        let verify: (Host, Node) throws -> Void

        init<V: NSView>(_ name: String, _ type: V.Type, layout: Words = [], paint: Words = [], model: Words = [],
                        verify: @escaping (Host, Node, V) throws -> Bool) {
            self.name = "ui-" + name
            self.layout = layout
            self.paint = paint
            self.model = model
            self.verify = { host, node in
                let view = try require(node.view as? V, "Expected \(type) for \(name).")
                try check(try verify(host, node, view), "\(name) did not reflect its wire attributes in AppKit.")
            }
        }

        init(_ name: String, layout: Words = [], paint: Words = [], model: Words = [],
             verify: @escaping (Host, Node) throws -> Bool) {
            self.name = "ui-" + name
            self.layout = layout
            self.paint = paint
            self.model = model
            self.verify = { host, node in
                try check(node.view == nil, "\(name) must not create a view.")
                try check(try verify(host, node), "\(name) did not update its presentation or shown child.")
            }
        }
    }

    static let cases: [Case] = {
        let fixtures = containers + textAndImages + buttons + fields + choices + presentations + commands
        var cases = fixtures.map { fixture in
            Case("ElementKindTests." + fixture.name, process: assets(for: fixture.name)) { try exercise(fixture) }
        }
        for fixture in fixtures {
            // Both compare with the same elements, so one page shows them once.
            cases.append(Case("ElementKindTests.leftOut." + fixture.name, process: assets(for: fixture.name)) {
                let page = Page()
                defer { page.close() }
                try usualWordsChangeNothing(fixture, page)
                try removedAttributesGoBack(fixture, page)
            })
        }
        for fixture in fixtures {
            cases.append(Case("ElementKindTests.answersAsInItsWindow." + fixture.name, process: assets(for: fixture.name)) { try answersAsInItsWindow(fixture) })
        }
        for kind in SizedKind.allCases {
            cases.append(Case("ElementKindTests.reportsItsSize." + kind.rawValue, process: assets(for: kind.rawValue)) { try reportsItsSize(kind) })
        }
        cases.append(Case("ElementKindTests.stackKeepsReadingOrder") { try stackKeepsReadingOrder() })
        cases.append(Case("ElementKindTests.fixedAndMeasuredChildrenShareAStack") { try fixedAndMeasuredChildrenShareAStack() })
        cases.append(Case("ElementKindTests.stackReorderKeepsTheFieldBeingEdited") { try stackReorderKeepsTheFieldBeingEdited() })
        cases.append(Case("ElementKindTests.stackPlacement") { try stackPlacement() })
        cases.append(Case("ElementKindTests.stackPlacementArity", fatalMessage: "stack placement trailing needs an alignment and a distribution") {
            try invalidStackPlacement("trailing")
        })
        cases.append(Case("ElementKindTests.stackPlacementAlign", fatalMessage: "vertical stack align bottom is not leading, center, trailing or fill") {
            try invalidStackPlacement("bottom gravity")
        })
        cases.append(Case("ElementKindTests.stackPlacementDistribution", fatalMessage: "distribution stretch is not in the grammar") {
            try invalidStackPlacement("trailing stretch")
        })
        cases.append(Case("ElementKindTests.hiddenStacksAreRetained") { try hiddenStacksAreRetained() })
        cases.append(Case("ElementKindTests.hiddenStackKeepsScrollOrigin") { try hiddenStackKeepsScrollOrigin() })
        cases.append(Case("ElementKindTests.stackHitsFollowVisiblePlacement") { try stackHitsFollowVisiblePlacement() })
        cases.append(Case("ElementKindTests.registryCoversUiBuilders") {
            let host = HostSplitTests.makeHost()
            let secondHost = HostSplitTests.makeHost()
            defer {
                secondHost.stop()
                host.stop()
            }
            let names = Set(fixtures.map(\.name))
            let registered = Set(host.elements.kinds.keys)
            try check(Set(SizedKind.allCases.map(\.rawValue)) == registered,
                      "Say in SizedKind what changes the size of \(registered.symmetricDifference(SizedKind.allCases.map(\.rawValue)).sorted()).")
            try check(names.count == fixtures.count, "Two fixtures exercise the same name.")
            try check(registered == names,
                      "Missing fixtures: \(registered.subtracting(names).sorted()). Unknown fixtures: \(names.subtracting(registered).sorted()).")
            for (name, kind) in host.elements.kinds {
                try check(kind !== secondHost.elements.kinds[name], "\(name) shares a handler across hosts.")
                let aliases = type(of: kind).names
                try check(aliases.allSatisfy { host.elements.kinds[$0] === kind }, "\(name)'s aliases do not share its handler.")
            }
            let emitted = try uiNames()
            let missing = emitted.subtracting(registered)
            try check(missing.isEmpty, "Unregistered SignalsUi.roc / TeaUi.roc names: \(missing.sorted()).")
        })
        cases.append(Case("ElementKindTests.usualWordsHaveAFixture") {
            var named: Set<String> = ["length", "squeeze"]
            for fixture in fixtures {
                for (name, _) in fixture.layout + fixture.paint + fixture.model { usualKey(fixture.name, name).map { _ = named.insert($0) } }
            }
            let keys = Set(try usualWords.get().keys)
            try check(named == keys, "No fixture has the attribute of these usual words in Look.roc, or Look.roc has no such word: \(named.symmetricDifference(keys).sorted()).")
        })
        cases.append(Case("ElementKindTests.sharedFrameAttributes") { try sharedFrameAttributes() })
        cases.append(Case("ElementKindTests.lateAppKitCallbacks") { try lateAppKitCallbacks() })
        cases.append(Case("ElementKindTests.unknownName", fatalMessage: "<ui-unregistered> is not a native element this host knows") {
            let host = HostSplitTests.makeHost()
            host.apply([0] + AlertTests.elem("ui-unregistered", 1, in: 0), layout: false)
        })
        return cases
    }()

    /// Every `ui-` text in SignalsUi.roc and TeaUi.roc is the name of an element.
    private static func uiNames() throws -> Set<String> {
        var names: Set<String> = []
        for file in ["platform/SignalsUi.roc", "platform/TeaUi.roc"] {
            let source = try String(contentsOf: checkout.appendingPathComponent(file), encoding: .utf8)
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                .joined(separator: "\n")
            let found = Set(code.matches(of: #/"(ui-[^"]*)"/#).map { String($0.1) })
            try check(!found.isEmpty, "\(file) names no element.")
            names.formUnion(found)
        }
        return names
    }

    /// The `usual` record of Look.roc: the words that a builder doesn't send.
    private static let usualWords = Result { () throws -> [String: String] in
        let source = try String(contentsOf: checkout.appendingPathComponent("platform/Look.roc"), encoding: .utf8)
        let record = try require(source.firstMatch(of: #/\n\tusual = \{\n([^}]*)\t\}/#), "Look.roc has no record of usual words.").1
        let fields = record.matches(of: #/\t\t(\w+): "([^"]*)",\n/#).map { (String($0.1), String($0.2)) }
        try check(fields.count == record.split(separator: "\n").count, "A usual word in Look.roc is not a plain text.")
        return Dictionary(uniqueKeysWithValues: fields)
    }

    /// The name in `usual` of what `element` takes without `attribute`, or nil if
    /// Ui.roc always sends the attribute.
    private static let fieldNames: Set = ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-token-field", "ui-date-picker", "ui-time-picker"]

    private static func usualKey(_ element: String, _ attribute: String) -> String? {
        switch (element, attribute) {
        case (_, "width"), (_, "height"): "length"
        case ("ui-vstack", "visibility"), ("ui-hstack", "visibility"): "stack_visibility"
        case ("ui-hstack", "align"), ("ui-row", "align"), ("ui-outline-row", "align"): "align_across"
        case ("ui-vstack", "align"), ("ui-form", "align"), ("ui-wrap", "align"): "align_down"
        case ("ui-split", "divider-tint"): "tint"
        case ("ui-wrap", "line-align"): "line_align"
        case ("ui-sheet", "resizable"): "sheet_resizable"
        case ("ui-tile", _), ("ui-sheet", _), ("ui-status-item", _): nil
        case ("ui-labeled", "placement"): "placement"
        case ("ui-labeled", _): nil
        case (_, "spacing-x"), (_, "spacing-y"), (_, "row-spacing"), (_, "column-spacing"), (_, "line-spacing"), (_, "spacing"): "spacing"
        case ("ui-box", "padding"), ("ui-group-box", "padding"): "box_padding"
        case ("ui-drop-zone", "padding"): "drop_padding"
        case ("ui-overlay", "padding"): "overlay_padding"
        case ("ui-overlay", "horizontal"): "overlay_across"
        case ("ui-overlay", "sized-by"): "overlay_size"
        case ("ui-overlay", "vertical"): "overlay_down"
        case ("ui-box", "fill"): "box_fill"
        case ("ui-list", "border"), ("ui-outline", "border"), ("ui-tiles", "border"), ("ui-text-area", "border"): "area_border"
        case ("ui-list", "background"), ("ui-outline", "background"), ("ui-tiles", "background"): "list_background"
        case ("ui-text-area", "background"): "text_background"
        case (_, "grid"): "grid"
        case (_, "min-row-height"): "min_row_height"
        case (_, "selection-shape"): "selection_shape"
        case ("ui-box", "radius"): "box_radius"
        case ("ui-drop-zone", "radius"): "drop_radius"
        case ("ui-drop-zone", "outline"): "drop_outline"
        case ("ui-drop-zone", _): nil
        case (_, "border") where fieldNames.contains(element): "field_border"
        case ("ui-editable-text", "background"): "text_background"
        case (_, "background") where fieldNames.contains(element): "field_background"
        case ("ui-token-field", "style"): "token_style"
        case ("ui-grid", "columns"): "grid_columns"
        case ("ui-form-grid", "columns"): "form_columns"
        case ("ui-split", "axis"): "split_axis"
        case ("ui-pane", "opening"): "pane_opening"
        case ("ui-pane", "background"): "pane_background"
        case ("ui-split", "collapsed"): "collapse"
        case ("ui-scroll", "axis"): "scroll_axis"
        case ("ui-scroll", "opening-width"): "scroll_width"
        case ("ui-scroll", "opening-height"): "scroll_height"
        case (_, "opening-height"): "list_height"
        case ("ui-row", "kind"): "row_kind"
        case ("ui-image", "label"), ("ui-asset-image", "label"), ("ui-file-image", "label"): "description"
        case ("ui-image", "scale"): "symbol_scale"
        case ("ui-button", "bezel"), ("ui-file-button", "bezel"): "button_bezel"
        case ("ui-text-field", "bezel"): "field_bezel"
        case ("ui-date-picker", "min"), ("ui-date-picker", "max"), ("ui-level", "warning"), ("ui-level", "critical"): "limit"
        case ("ui-level", "style"): "level_style"
        case ("ui-color-well", "style"): "well_style"
        case ("ui-date-picker", "style"), ("ui-time-picker", "style"): "picker_style"
        case ("ui-toolbar", "style"): "toolbar_style"
        case ("ui-toolbar", "display"): "toolbar_display"
        case ("ui-toolbar", "id"): "toolbar_id"
        case ("ui-toolbar", "customizable"): "toolbar_customizable"
        case ("ui-menu-item", "always-enabled"): "always_enabled"
        case ("ui-window", "represented-url"): "represented_url"
        case ("ui-list", "allows-empty-selection"), ("ui-outline", "allows-empty-selection"): "allows_empty_selection"
        case ("ui-outline", "selection"): "outline_selection"
        case ("ui-alert", "style"): "alert_style"
        case ("ui-alert", "suppression"): "suppression"
        case ("ui-alert", "suppressed"): "suppressed"
        case (_, "grid-tint"): "tint"
        case ("ui-popover", "edge"): "popover_edge"
        case ("ui-popover", "behavior"): "popover_behavior"
        case ("ui-popover", "background"): "pane_background"
        case ("ui-surface", "shader-warp"), ("ui-surface", "shader-composite"), ("ui-surface", "shader-params"), ("ui-surface", "shader-colors"): "shader"
        case ("ui-surface", "background"): "background"
        case ("ui-stepper", "ends"): "stepper_ends"
        case (_, "text-style"), (_, "font-size"), (_, "text-align"), (_, "title-display"): attribute.replacing("-", with: "_")
        case (_, "padding"), (_, "distribution"), (_, "squeeze"), (_, "baseline"), (_, "border"), (_, "shadow"), (_, "opacity"), (_, "divider"), (_, "filter"), (_, "sort"),
             (_, "weight"), (_, "design"), (_, "color"), (_, "overflow"), (_, "editing"), (_, "announcement"), (_, "scaling"), (_, "enabled"),
             (_, "size"), (_, "role"), (_, "icon"), (_, "placeholder"), (_, "step"), (_, "precision"), (_, "direction"), (_, "detail"),
             (_, "spoken"), (_, "ticks"), (_, "tint"), (_, "substitutions"), (_, "regions"), (_, "space"), (_, "pacing"), (_, "trail"), (_, "reset"): attribute
        case ("ui-slider", "value-of"), ("ui-split", "opening-primary"), ("ui-split", "min-primary"), ("ui-split", "min-secondary"): attribute.replacing("-", with: "_")
        default: nil
        }
    }

    private static func insert(_ host: Host, _ name: String, in parent: Node? = nil) -> Node {
        let node = Node(.element(name))
        let id = (host.nodes.keys.max() ?? 0) + 1
        node.id = id
        host.nodes[id] = node
        host.insert(node, parent: parent?.id ?? 0, before: 0, createView: true)
        return node
    }

    private static func parent(of name: String, in host: Host) -> Node? {
        switch name {
        case "ui-alert-button": return insert(host, "ui-alert")
        case "ui-form-row": return insert(host, "ui-form-grid")
        case "ui-list-question": return insert(host, "ui-list")
        case "ui-popover-anchor": return insert(host, "ui-popover")
        case "ui-status-bar", "ui-backdrop": return insert(host, "ui-window")
        case "ui-pane":
            let panes = insert(host, "ui-panes")
            _ = text(host, "Page", in: insert(host, "ui-pane", in: panes))
            return panes
        case "ui-menu": return insert(host, "ui-menu-bar")
        case "ui-menu-item", "ui-menu-separator":
            return insert(host, "ui-menu", in: insert(host, "ui-menu-bar"))
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-search", "ui-toolbar-space", "ui-toolbar-flexible-space",
             "ui-toolbar-toggle-sidebar", "ui-toolbar-sidebar-separator", "ui-toolbar-toggle-inspector", "ui-toolbar-inspector-separator":
            return insert(host, "ui-toolbar")
        default: return nil
        }
    }

    private static func text(_ host: Host, _ value: String, in parent: Node) -> Node {
        let node = insert(host, "ui-text", in: parent)
        let child = Node(.text)
        child.text = value
        node.append(child)
        host.refresh(node)
        return node
    }

    static let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static func fixedAndMeasuredChildrenShareAStack() throws {
        try AlertTests.withHost { host in
            @MainActor func box(_ id: UInt32, in parent: UInt32) -> [UInt8] {
                AlertTests.elem("ui-box", id, in: parent) + AlertTests.attr("width", "fixed:40", at: id)
                    + AlertTests.attr("height", "fixed:20", at: id)
            }
            host.apply(commandBatch(AlertTests.elem("ui-vstack", 1, in: 0), AlertTests.elem("ui-vstack", 2, in: 1),
                                    box(3, in: 2), box(4, in: 2)))
            let inner = try require(host.node(2).view, "Missing inner stack.")
            @MainActor func holds(_ ids: [UInt32]) -> Bool { inner.subviews.elementsEqual(ids.map { host.node($0).view }, by: { $0 === $1 }) }
            let height = inner.frame.height
            try check(holds([3, 4]) && height >= 40, "Two boxes of 20 points are in a stack \(height) high.")
            // A child without a fixed size joins them and leaves again.
            host.apply([0] + AlertTests.elem("ui-text", 5, in: 2) + AlertTests.text("Name", 6, in: 5))
            try check(holds([3, 4, 5]) && inner.frame.height > height, "The stack does not make room for its text.")
            host.apply([0] + AlertTests.remove(5))
            try check(holds([3, 4]) && inner.frame.height == height, "The stack keeps room for a text that left.")
            host.apply([0] + AlertTests.remove(3) + AlertTests.remove(4))
            try check(inner.subviews.isEmpty && inner.frame.height == 0, "The empty stack is \(inner.frame.height) high.")
        }
    }

    /// VoiceOver reads subviews in order, so a view that arrives or moves
    /// later must take its place among them.
    private static func stackKeepsReadingOrder() throws {
        for fixed in [false, true] {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let stack = insert(host, "ui-vstack")
            func add() -> Node {
                guard fixed else { return text(host, "Text", in: stack) }
                let box = insert(host, "ui-box", in: stack)
                box.attrs["width"] = "fixed:20"
                box.attrs["height"] = "fixed:20"
                host.refresh(box)
                return box
            }
            let nodes = [add(), add(), add()]
            host.refresh(stack)
            let view = try require(stack.view as? Stack, "Expected a stack.")
            for order in [[0, 1, 2], [0, 2], [0, 1, 2], [2, 0, 1]] {
                for node in nodes { node.detach() }
                for index in order { stack.append(nodes[index]) }
                host.refresh(stack)
                try check(view.subviews == order.compactMap { nodes[$0].view },
                          "VoiceOver would not read the children in the order \(order).")
            }
        }
    }

    private static func stackPlacement() throws {
        try AlertTests.withHost { host in
            let down: UInt32 = 1, across: UInt32 = 2, legacyDown: UInt32 = 3, legacyAcross: UInt32 = 4
            var mount = [0] + AlertTests.elem("ui-vstack", down, in: 0) + AlertTests.attr("placement", "trailing fill-equally", at: down)
            mount += AlertTests.elem("ui-hstack", across, in: 0) + AlertTests.attr("placement", "first-baseline equal-spacing", at: across)
            mount += AlertTests.elem("ui-vstack", legacyDown, in: 0) + AlertTests.attr("align", "trailing", at: legacyDown)
            mount += AlertTests.attr("distribution", "fill-equally", at: legacyDown)
            mount += AlertTests.elem("ui-hstack", legacyAcross, in: 0) + AlertTests.attr("align", "first-baseline", at: legacyAcross)
            mount += AlertTests.attr("distribution", "equal-spacing", at: legacyAcross)
            host.apply(mount)
            let vertical = try require(host.node(down).item, "Missing vertical stack item.")
            let horizontal = try require(host.node(across).item, "Missing horizontal stack item.")
            try check(vertical.stack == LayoutStack(align: .end, distribution: .equal) && vertical.stack == host.node(legacyDown).item?.stack,
                      "Packed and static vertical placement differ.")
            try check(horizontal.stack == LayoutStack(vertical: false, align: .baseline, distribution: .spacing) && horizontal.stack == host.node(legacyAcross).item?.stack,
                      "Packed and static horizontal placement differ.")
            host.apply([0] + AlertTests.attr("visibility", "hidden", at: across) + AlertTests.attr("placement", "bottom equal-centering", at: across))
            try check(horizontal.hidden && horizontal.stack == LayoutStack(vertical: false, align: .end, distribution: .centering),
                      "A placement update did not reach both modes on the hidden stack.")
            host.setAttr(host.node(across), "visibility", nil)
            try check(!horizontal.hidden && horizontal.stack == LayoutStack(vertical: false, align: .end, distribution: .centering),
                      "Revealing the stack reset its placement.")
            host.setAttr(host.node(down), "placement", nil)
            host.setAttr(host.node(across), "placement", nil)
            try check(vertical.stack == LayoutStack() && horizontal.stack == LayoutStack(vertical: false, align: .center),
                      "Removing placement did not restore the defaults for both axes.")
        }
    }

    private static func invalidStackPlacement(_ word: String) throws {
        try AlertTests.withHost { host in
            host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.attr("placement", word, at: 1))
        }
    }

    private static func hiddenStacksAreRetained() throws {
        try AlertTests.withHost { host in
            let outer: UInt32 = 1, inner: UInt32 = 2, field: UInt32 = 3, sibling: UInt32 = 4
            var mount = [0] + AlertTests.elem("ui-vstack", outer, in: 0) + AlertTests.attr("visibility", "hidden", at: outer)
            mount += AlertTests.elem("ui-hstack", inner, in: outer) + AlertTests.elem("ui-text-field", field, in: inner)
            mount += AlertTests.elem("ui-box", sibling, in: 0)
            host.apply(mount)
            let stack = try require(host.node(outer).view, "Missing initially hidden stack.")
            let nested = try require(host.node(inner).view, "Missing nested stack.")
            let input = try require(host.node(field).view as? NSTextField, "Missing retained input.")
            let item = try require(host.node(outer).item, "Missing hidden stack layout item.")
            let box = try require(host.node(sibling).view, "Missing sibling.")
            let compactY = box.frame.minY
            try check(stack.isHidden && item.hidden && item.measure(300) == LayoutAnswer(),
                      "An initially hidden stack contributes size when measured directly.")
            try check(!nested.isHidden && input.isHiddenOrHasHiddenAncestor && input.superview === nested,
                      "The hidden stack did not mount its content with independent local visibility.")
            host.apply([0] + AlertTests.attr("visibility", "visible", at: outer))
            try check(box.frame.minY > compactY && !input.isHiddenOrHasHiddenAncestor, "The stack did not rejoin layout.")
            let lastFrame = stack.frame
            host.apply([0] + AlertTests.attr("visibility", "hidden", at: outer) + AlertTests.attr("visibility", "hidden", at: inner)
                + AlertTests.attr("value", "Updated while hidden", at: field))
            try check(box.frame.minY == compactY && stack.frame == lastFrame, "Hiding did not collapse layout while retaining the frame.")
            host.setAttr(host.node(outer), "visibility", nil)
            host.syncWindows()
            try check(!stack.isHidden && nested.isHidden && input.isHiddenOrHasHiddenAncestor, "Reveal overwrote a child's local visibility.")
            host.setAttr(host.node(inner), "visibility", nil)
            host.syncWindows()
            try check(!input.isHiddenOrHasHiddenAncestor && host.node(field).view === input && input.stringValue == "Updated while hidden",
                      "Removing visibility did not reveal the original, updated view.")
        }
    }

    private static func stackHitsFollowVisiblePlacement() throws {
        for (kind, count, mirrored) in [("ui-vstack", 32, false), ("ui-vstack", 33, false), ("ui-hstack", 41, false), ("ui-hstack", 41, true)] {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let ids = (0..<count).map { UInt32($0 + 2) }
            var mount: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
            for (name, value) in [("spacing", "2"), ("width", "fixed:520"), ("height", "fixed:520")] {
                mount += AlertTests.attr(name, value, at: 1)
            }
            for id in ids {
                mount += AlertTests.elem("ui-vstack", id, in: 1)
                mount += AlertTests.attr("width", "fixed:10", at: id) + AlertTests.attr("height", "fixed:10", at: id)
            }
            host.apply(mount)
            let stack = try require(host.node(1).view as? Stack, "Missing stack.")
            let item = try require(host.node(1).item, "Missing stack layout item.")
            let children = try ids.map { try require(host.node($0).view, "Missing hit target.") }
            if mirrored { stack.userInterfaceLayoutDirection = .rightToLeft }
            let size = LayoutFrame(width: 520, height: 520)
            func verify() throws {
                item.place(size, scale: 2, mirrored: mirrored, visit: Host.applyFrame)
                for offset in 0..<520 {
                    let along = CGFloat(offset) + 0.5
                    let p = stack.orientation == .vertical ? NSPoint(x: 5, y: along) : NSPoint(x: along, y: 260)
                    let expected = children.first { !$0.isHidden && $0.superview === stack && $0.frame.contains(p) } ?? stack
                    try check(stack.hitTest(stack.convert(p, to: stack.superview)) === expected,
                              "\(kind) with \(count) children missed at \(p).")
                }
            }
            try verify()
            let hidden = [ids[0], ids[16], ids[22], ids[23]]
            host.apply([0] + hidden.flatMap { AlertTests.attr("visibility", "hidden", at: $0) })
            try verify()
            var move: [UInt8] = [4]
            Wire.putU32(&move, ids.last!)
            Wire.putU32(&move, ids[1])
            host.apply([0] + move + AlertTests.remove(ids[5]))
            try verify()
            host.apply([0] + ids.filter { $0 != ids[5] }.flatMap { AlertTests.attr("visibility", "hidden", at: $0) })
            try verify()
            host.apply([0] + AlertTests.attr("visibility", "visible", at: ids[16]))
            try verify()
        }
    }

    private static func hiddenStackKeepsScrollOrigin() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        var mount = [0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem("ui-scroll", 2, in: 1)
        mount += AlertTests.attr("height", "fixed:100", at: 2) + AlertTests.attr("width", "fixed:220", at: 2)
        mount += AlertTests.elem("ui-box", 3, in: 2) + AlertTests.attr("height", "fixed:600", at: 3)
        host.apply(mount)
        let scroll = try require(host.node(2).view as? ScrollBox, "Missing scroll view.")
        let document = scroll.document
        try check(scroll.scrollDocument(to: NSPoint(x: 0, y: 120)), "The document did not scroll.")
        let origin = scroll.contentView.bounds.origin
        host.apply([0] + AlertTests.attr("visibility", "hidden", at: 1))
        host.primaryWindow.window.setContentSize(NSSize(width: 350, height: 300))
        host.apply([0] + AlertTests.attr("visibility", "visible", at: 1))
        try check(host.node(2).view === scroll && scroll.documentView === document && scroll.contentView.bounds.origin == origin,
                  "The original scroller did not keep its clip origin on return.")
    }

    private static func stackReorderKeepsTheFieldBeingEdited() throws {
        for fixed in [false, true] {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let stack = insert(host, "ui-vstack")
            let entry = insert(host, "ui-text-field", in: stack)
            entry.attrs["value"] = "Margaret"
            if fixed {
                entry.attrs["width"] = "fixed:200"
                entry.attrs["height"] = "fixed:24"
            }
            host.refresh(entry)
            func add() -> Node {
                let box = insert(host, "ui-box", in: stack)
                box.attrs["width"] = "fixed:20"
                box.attrs["height"] = "fixed:20"
                host.refresh(box)
                return box
            }
            let nodes = [entry, add(), add()]
            host.refresh(stack)
            host.sync()
            let window = host.primaryWindow
            let field = try require(entry.view as? NSTextField, "Expected a text field.")
            try check(window.setFocus(field), "The field did not take focus.")
            let editor = try require(field.currentEditor() as? NSTextView, "Expected a field editor.")
            // The field has no listener, so it returns to its declared value
            // after an edit. Declare the edited one, as an app's answer would.
            entry.attrs["value"] = "Margaret draft"
            editor.insertText(" draft", replacementRange: NSRange(location: 8, length: 0))
            try check(editor.string == "Margaret draft", "The field did not keep the edit.")
            let selection = NSRange(location: 2, length: 3)
            editor.setSelectedRange(selection)
            for order in [[1, 0, 2], [1, 2, 0], [0, 2, 1]] {
                for node in nodes { node.detach() }
                for index in order { stack.append(nodes[index]) }
                host.refresh(stack)
                host.sync()
                try check(stack.view?.subviews == order.compactMap { nodes[$0].view }, "The stack is not in the order \(order).")
                let kind = fixed ? "framed" : "native"
                try check(field.currentEditor() === editor && window.window.firstResponder === editor,
                          "Moving a field in a \(kind) stack to \(order) lost its focus.")
                try check(editor.string == "Margaret draft", "Moving a field in a \(kind) stack to \(order) changed its text to \(editor.string).")
                try check(editor.selectedRange() == selection, "Moving a field in a \(kind) stack to \(order) changed its selection to \(editor.selectedRange()).")
            }
        }
    }

    /// A process looks its assets up in one directory, which it reads at startup.
    private static func assets(for name: String) -> OwnProcess? {
        let path: String
        switch name {
        case "ui-asset-image": path = "tests/apps/assets/assets"
        case "ui-text", "ui-status-text": path = "tests/apps/windows/assets"
        default: return nil
        }
        return OwnProcess(environment: ["ROC_ASSETS": checkout.appendingPathComponent(path).path])
    }

    /// The size that the layout keeps for a view is the one it has now.
    private static func checkMeasured(_ host: Host, _ node: Node, _ when: String) throws {
        guard let item = node.item else { return }
        host.layoutResized()
        let kept = item.measure(), wide = item.measure(500)
        // AppKit can change its answer in the view's own layout.
        node.view?.layoutSubtreeIfNeeded()
        item.forgetAll()
        try check(item.measure() == kept && item.measure(500) == wide,
                  "\(node.name ?? "") kept the size \(kept) \(when), and it is \(item.measure()).")
    }

    /// Every element kind. The registry's test fails without a new one, and
    /// the switch below does not compile without what changes its size.
    private enum SizedKind: String, CaseIterable {
        case hstack = "ui-hstack", vstack = "ui-vstack", form = "ui-form", row = "ui-row", outlineRow = "ui-outline-row", tile = "ui-tile"
        case labeled = "ui-labeled", wrap = "ui-wrap", grid = "ui-grid", formGrid = "ui-form-grid", formRow = "ui-form-row"
        case box = "ui-box", groupBox = "ui-group-box", overlay = "ui-overlay", split = "ui-split", scroll = "ui-scroll"
        case list = "ui-list", listQuestion = "ui-list-question", outline = "ui-outline", tiles = "ui-tiles"
        case divider = "ui-divider", spacer = "ui-spacer", text = "ui-text", statusText = "ui-status-text", editableText = "ui-editable-text"
        case image = "ui-image", assetImage = "ui-asset-image", fileImage = "ui-file-image", surface = "ui-surface", button = "ui-button", checkbox = "ui-checkbox"
        case link = "ui-link", fileButton = "ui-file-button", dropZone = "ui-drop-zone", dragSource = "ui-drag-source", toggle = "ui-switch", disclosure = "ui-disclosure"
        case textField = "ui-text-field", secureField = "ui-secure-field", searchField = "ui-search-field", comboBox = "ui-combo-box"
        case textArea = "ui-text-area", tokenField = "ui-token-field", dropdown = "ui-dropdown", segmented = "ui-segmented"
        case radioGroup = "ui-radio-group", slider = "ui-slider", stepper = "ui-stepper", level = "ui-level"
        case datePicker = "ui-date-picker", timePicker = "ui-time-picker", colorWell = "ui-color-well", progress = "ui-progress", spinner = "ui-spinner"
        case windows = "ui-windows", window = "ui-window", statusBar = "ui-status-bar", backdrop = "ui-backdrop", sheet = "ui-sheet", alert = "ui-alert", alertButton = "ui-alert-button"
        case announce = "ui-announce", dockTile = "ui-dock-tile", statusItem = "ui-status-item", hover = "ui-hover", font = "ui-font", tooltip = "ui-tooltip", popoverAnchor = "ui-popover-anchor"
        case popover = "ui-popover", shortcut = "ui-shortcut", menuBar = "ui-menu-bar", menu = "ui-menu", menuItem = "ui-menu-item"
        case menuSeparator = "ui-menu-separator", toolbar = "ui-toolbar", toolbarItem = "ui-toolbar-item", toolbarMenu = "ui-toolbar-menu"
        case toolbarSearch = "ui-toolbar-search", toolbarSpace = "ui-toolbar-space", toolbarFlexibleSpace = "ui-toolbar-flexible-space"
        case editCommand = "ui-edit-command", pasteFiles = "ui-paste-files", pasteText = "ui-paste-text", contextMenu = "ui-context-menu", menuButton = "ui-menu-button"
        case toolbarToggleSidebar = "ui-toolbar-toggle-sidebar", toolbarSidebarSeparator = "ui-toolbar-sidebar-separator"
        case toolbarToggleInspector = "ui-toolbar-toggle-inspector", toolbarInspectorSeparator = "ui-toolbar-inspector-separator"
        case panes = "ui-panes", pane = "ui-pane"
    }

    private enum SizeChange {
        /// Another value of an attribute.
        case attribute(String, String, String)
        /// Longer text in a child.
        case child
        /// Its own longer text.
        case text
        /// The view takes any size, so only a length of the author gives one.
        case length
        /// The element has no view in the page's layout.
        case none
    }

    private static func sizeChange(of kind: SizedKind) -> SizeChange {
        switch kind {
        case .hstack, .vstack, .form, .row, .outlineRow, .tile, .labeled, .box, .groupBox, .overlay, .dropZone, .dragSource, .formGrid, .statusBar, .sheet: .child
        case .wrap, .grid: .attribute("padding", "0 0 0 0", "0 30 0 30")
        case .split: .attribute("min-primary", "100", "400")
        case .scroll, .list, .outline, .tiles: .attribute("opening-height", "80", "120")
        case .text, .link: .text
        case .statusText: .attribute("text", "Saved", "Saved a moment ago")
        case .editableText: .attribute("value", "Name", "A much longer name")
        case .image: .attribute("scale", "small", "large")
        case .assetImage: .attribute("asset", "icon.png", "mark.pdf")
        case .button, .checkbox, .fileButton, .menuButton: .attribute("title", "Go", "Go to the next page")
        case .dropdown, .segmented, .radioGroup: .attribute("choices", ChoiceControlsTests.indexed("One", "Two"), ChoiceControlsTests.indexed("One of these", "And two of the others"))
        case .toggle, .slider, .stepper, .textField, .secureField, .searchField, .comboBox, .tokenField, .colorWell, .datePicker, .timePicker, .spinner:
            .attribute("size", "mini", "regular")
        case .progress, .disclosure: .attribute("size", "mini", "regular")
        case .divider, .spacer, .surface, .textArea, .level, .fileImage: .length
        case .formRow, .listQuestion, .windows, .window, .alert, .alertButton, .announce, .dockTile, .statusItem, .hover, .font, .tooltip, .popoverAnchor, .popover, .backdrop,
             .shortcut, .editCommand, .pasteFiles, .pasteText, .menuBar, .menu, .menuItem, .menuSeparator, .toolbar, .toolbarItem, .toolbarMenu, .toolbarSearch, .toolbarSpace, .toolbarFlexibleSpace,
             .toolbarToggleSidebar, .toolbarSidebarSeparator, .toolbarToggleInspector, .toolbarInspectorSeparator, .panes, .pane, .contextMenu: .none
        }
    }

    private static func reportsItsSize(_ kind: SizedKind) throws {
        let host = HostSplitTests.makeHost(deferredWindow: kind != .toolbar), name = kind.rawValue
        defer { host.stop() }
        let node = insert(host, name, in: parent(of: name, in: host)), change = sizeChange(of: kind)
        if case .none = change {
            return try check(node.item == nil || node.item?.hidden == true, "\(name) takes part in the layout: say what changes its size.")
        }
        let item = try require(node.item, "\(name) has no layout item.")
        var texts: [Node] = []
        switch kind {
        case .tiles: host.setAttr(node, "tile-size", "40 20")
        case .image: host.setAttr(node, "symbol", "star")
        case .slider, .stepper: host.setAttr(node, "range", "0 9")
        case .split: for pane in ["One", "Two"] { _ = text(host, pane, in: node) }
        default: break
        }
        switch change {
        case let .attribute(word, value, _): host.setAttr(node, word, value)
        case .length: host.setAttr(node, "height", "fixed:20")
        case .text:
            node.append(Node(.text))
            node.children[0].text = "Go"
        case .child:
            let holder = kind == .formGrid ? insert(host, "ui-form-row", in: node) : node
            let views = kind == .labeled || kind == .overlay ? 2 : 1
            texts = (0..<views).map { _ in text(host, "Go", in: holder) }
        case .none: break
        }
        host.refresh(node)
        host.syncWindows()
        try checkMeasured(host, node, "at first")
        let before = item.measure()
        switch change {
        case let .attribute(word, _, value): host.setAttr(node, word, value)
        case .length: host.setAttr(node, "height", "fixed:40")
        case .text, .child:
            let owner = texts.first ?? node
            owner.children[0].text = "Go to the next page"
            host.markText(owner)
        case .none: break
        }
        host.syncWindows()
        try check(item.measure() != before, "\(name) still has the size \(before) after a change that gives it another.")
        try checkMeasured(host, node, "after its change")
    }

    /// A control that is measured before it joins a window, as in a new cell,
    /// has the size there that AppKit gives it in the window.
    private static func answersAsInItsWindow(_ fixture: Fixture) throws {
        let page = Page(), natural = fixture.layout.filter { $0.0 != "size" }
        defer { page.close() }
        for words in natural.count == fixture.layout.count ? [natural] : [fixture.layout, natural] {
            for scale in [1, 2] as [CGFloat] {
                let isLeaf = try page.show({ insert($0, fixture.name, in: parent(of: fixture.name, in: $0)) }) { host, node in
                    for (name, value) in words { host.setAttr(node, name, value) }
                    guard let view = node.view, let item = node.item, case .leaf = item.content else { return false }
                    view.removeFromSuperview()
                    item.forgetAll()
                    let region = RegionView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
                    region.hold(view, item)
                    let outside = [item.measure(), item.measure(200)]
                    let window = ScaledWindow(scale, width: 400, height: 200)
                    window.contentView?.addSubview(region)
                    region.layoutSubtreeIfNeeded()
                    let joined = [item.measure(), item.measure(200)]
                    item.forgetAll()
                    try check(joined == [item.measure(), item.measure(200)],
                              "\(fixture.name) kept \(joined) from outside its window (\(outside)), and it is \(item.measure()). AppKit answers for it, so it has to say that it asks its window.")
                    return true
                }
                if !isLeaf { return }
            }
        }
    }

    /// The attributes that Ui.roc always sends, because without one there is
    /// nothing to show.
    private static func always(_ name: String) -> Set<String> {
        switch name {
        case "ui-asset-image": ["asset"]
        case "ui-file-image": ["file"]
        case "ui-color-well", "ui-level", "ui-stepper": ["value"]
        case "ui-list": ["window-start", "view-rows"]
        case "ui-tiles": ["window-start", "view-rows", "tile-size"]
        case "ui-toolbar-item", "ui-toolbar-menu": ["key"]
        case "ui-pane": ["role"]
        case "ui-status-item": ["key", "opens", "label", "icon", "title"]
        default: []
        }
    }

    /// Words of a frame that are not the usual ones.
    private static let frame: Words = [("width", "fixed:90"), ("height", "fixed:30"), ("squeeze", "resist")]

    /// A word that is not the usual one, for an attribute whose fixture has that
    /// or a word that means the same on its own.
    private static func unusualWord(_ element: String, _ attribute: String) -> String? {
        switch (element, attribute) {
        case ("ui-labeled", "placement"): "above"
        case ("ui-list", "sort"): "ascending:name"
        case ("ui-toolbar", "display"): "icon-only"
        case ("ui-hstack", "align"), ("ui-row", "align"), ("ui-outline-row", "align"): "top"
        case ("ui-vstack", "visibility"), ("ui-hstack", "visibility"): "hidden"
        case ("ui-overlay", "vertical"): "top"
        case ("ui-overlay", "sized-by"): "foreground"
        case ("ui-surface", "pacing"): "display"
        case ("ui-surface", "regions"): "a\tFirst\t=10\t10 20 30 15"
        case ("ui-surface", "shader-params"): "zoom 1.5"
        case ("ui-surface", "shader-colors"): "sky blue"
        case ("ui-surface", "shader-warp"), ("ui-surface", "shader-composite"): "float4 warp(Frame f, Params p) { return sample(f, f.uv); }"
        case ("ui-pane", "role"): "inspector"
        case (_, "role"): "destructive"
        case (_, "title-display"): "hidden"
        default: nil
        }
    }

    /// Ui.roc leaves an attribute out when its word is the usual one, so an
    /// element with that word and one without the attribute are the same: beside
    /// the other attributes of the fixture, some of which show only together, and
    /// without them, because one can hide another. Another word must show, or the
    /// comparison would pass whatever the host takes for a missing attribute.
    private static func usualWordsChangeNothing(_ fixture: Fixture, _ page: Page) throws {
        let usual = try usualWords.get(), needed = always(fixture.name)
        let own = fixture.layout + fixture.paint + fixture.model
        let alone = own.filter { needed.contains($0.0) }
        let bare = try page.look(fixture, alone)
        let frame = bare.framed ? frame : []
        func usualWord(_ name: String) -> String? { usualKey(fixture.name, name).flatMap { usual[$0] } }
        func compare(_ rest: Words, _ words: Words, _ beside: String) throws {
            let what = "\(fixture.name) with " + words.map { "\($0.0) \(Host.quote($0.1))" }.joined(separator: ", ")
            // First, or it could show what the words left in the page.
            let absent = try page.look(fixture, rest)
            let present = try mounted(page, fixture, rest + words)
            // Each word alone names the one at fault. If none differs, what all of
            // them showed is still a failure.
            if words.count > 1, present != absent { for word in words { try compare(rest, [word], beside) } }
            try same(present, absent, what + beside, "without it")
        }
        // Without the others, one element has all usual words, except a word whose
        // effect depends on whether another attribute is there.
        var together: Words = [], unseen: [String] = []
        for (name, given) in own.filter({ !needed.contains($0.0) }) + frame {
            guard let word = usualWord(name) else { continue }
            let other = unusualWord(fixture.name, name) ?? (given == word ? nil : given)
            var few = alone, full = own
            // Regions are in the picture that the label names.
            if fixture.name == "ui-surface", name == "regions" { few.append(("label", "Drawing")) }
            if fixture.name == "ui-list", name == "sort" {
                // A list sorts by a column that it has.
                let columns = ("columns", "many\nname\t100\t40\t180\tleading\tresizable\tsortable\tName")
                few.append(columns)
                full = full.map { $0.0 == "columns" ? columns : $0 }
            }
            // A size sets the font only if no attribute of the font is there.
            let dependsOnOthers = fixture.name == "ui-editable-text" && name == "size"
            if few.count == alone.count, !dependsOnOthers { together.append((name, word)) } else { try compare(few, [(name, word)], " alone") }
            let others = full.filter { $0.0 != name }, isOwn = others.count < full.count
            if isOwn { try compare(others, [(name, word)], "") }
            guard let other else { unseen.append(name); continue }
            let absent = try page.look(fixture, others)
            // The whole fixture is the same for each of its attributes.
            let changed = isOwn && other == given ? try page.look(fixture, full) : try mounted(page, fixture, others + [(name, other)], unlike: absent)
            if changed != absent { continue }
            let without = try page.look(fixture, few)
            if try mounted(page, fixture, few + [(name, other)], unlike: without) == without { unseen.append(name) }
        }
        if !together.isEmpty { try compare(alone, together, " alone") }
        let usualFrame = frame.compactMap { name, _ in usualWord(name).map { (name, $0) } }
        if !usualFrame.isEmpty { try compare(own, usualFrame, "") }
        try check(unseen.isEmpty, "Another word for \(unseen) of \(fixture.name) shows nowhere, so say in Mounted.state what the host makes of it, or in unusualWord what the word is.")
    }

    /// Without one of its attributes, an element looks and measures as if it never
    /// had it. The others stay, because some show only together: a radius needs
    /// a fill.
    private static func removedAttributesGoBack(_ fixture: Fixture, _ page: Page) throws {
        let needed = always(fixture.name)
        // What a model reads is here too if Ui.roc can leave it out. A fixed frame
        // would hide what another attribute does to the size.
        let own = fixture.layout + fixture.paint + fixture.model.filter { needed.contains($0.0) || usualKey(fixture.name, $0.0) != nil }
        let framed = try page.look(fixture, own.filter { needed.contains($0.0) }).framed
        // What a builder takes as a plain value stays: the places of tiles, and the tint of a disclosure,
        // because AppKit decides only once whether the cell or a view of its own draws the triangle.
        let lasting: Set<String> = switch fixture.name {
        case "ui-tiles": ["spacing", "line-spacing", "padding"]
        case "ui-disclosure": ["tint"]
        default: []
        }
        for (name, word) in own + (framed ? frame : []) where !needed.contains(name) && !lasting.contains(name) {
            let others = own.filter { $0.0 != name }
            // First, or it could show what the attribute left in the page.
            let never = try page.look(fixture, others)
            // Each view is new and not drawn before, because AppKit moves some
            // controls from what they drew to their new state in steps.
            let removed = try mounted(page, fixture, others + [(name, word)]) { element in
                element.place()
                let buttons = element.view.map(shownButtons)
                element.host.setAttr(element.node, name, nil)
                guard let view = element.view as? NSSearchField, name == "value", let buttons else { return }
                element.place()
                try check(shownButtons(in: view) == buttons - 1, "The button that clears a search is there with \(buttons) buttons before and \(shownButtons(in: view)) after.")
            }
            try same(removed, never, "\(fixture.name) once \(name) is removed", "if it never had it")
        }
    }

    /// What an element shows and what the host holds for it.
    private struct Look: Equatable {
        var answers: [LayoutAnswer?], picture: Data?, words: [String]
        /// Whether the element takes part in a layout, so that it has a frame.
        var framed: Bool
    }

    /// The page that shows the elements of a case, one at a time. What an element
    /// did to the window ends with that page: the next element gets a new one, or
    /// it would show the same trace, and a comparison would miss it.
    @MainActor private final class Page {
        private(set) var host = HostSplitTests.makeHost()
        private var fresh: [String] = []
        /// Elements that others are compared with, by their words.
        private var looks: [[String]: Look] = [:]

        init() { fresh = traces }

        /// Give `look` the node that `insert` makes, and then remove it.
        func show<Answer>(_ insert: (Host) -> Node, _ look: (Host, Node) throws -> Answer) throws -> Answer {
            let host = host, node = insert(host)
            defer {
                var top = node
                while let parent = top.parent, parent !== host.root { top = parent }
                host.remove(top)
                host.primaryWindow.toolbar.reconcile()
                if traces != fresh {
                    host.stop()
                    self.host = HostSplitTests.makeHost()
                    fresh = traces
                }
            }
            return try look(host, node)
        }

        /// How the fixture's element looks with `words`. Several comparisons ask.
        func look(_ fixture: Fixture, _ words: Words) throws -> Look {
            let key = words.flatMap { [$0.0, $0.1] }
            if let look = looks[key] { return look }
            let look = try mounted(self, fixture, words)
            looks[key] = look
            return look
        }

        func close() { host.stop() }

        /// What an element could leave behind in the window.
        private var traces: [String] {
            let window = host.primaryWindow.window, view = window.contentView
            return [
                "nodes \(host.nodes.count) \(host.byView.count)", "size \(window.frame.size)",
                "content \(view.map { "\($0.frame) \($0.subviews.count) \($0.appearance?.name.rawValue ?? "")" } ?? "none")",
                "own first responder \(window.firstResponder === window)", "initial responder \(window.initialFirstResponder != nil)",
                "default button \(window.defaultButtonCell != nil)", "appearance \(window.appearance?.name.rawValue ?? "none")",
                "toolbar \(window.toolbar != nil) \(window.toolbarStyle.rawValue)",
                "title \(window.title) \(window.subtitle) \(window.titleVisibility.rawValue) \(window.titlebarAppearsTransparent)",
                "style \(window.styleMask.rawValue) \(window.level.rawValue) \(window.collectionBehavior.rawValue)",
                "limits \(window.minSize) \(window.maxSize) \(window.contentMinSize) \(window.contentMaxSize)",
                "look \(window.backgroundColor.map { "\($0)" } ?? "none") \(window.isOpaque) \(window.alphaValue) \(window.isVisible)",
                "windows on it \(window.sheets.count) \(window.childWindows?.count ?? 0)",
                "document \(window.representedURL?.path ?? "none") \(window.isDocumentEdited)",
            ]
        }
    }

    /// An element on its own in a page.
    @MainActor private struct Mounted {
        let host: Host, node: Node, view: NSView?

        func place() {
            host.layoutResized()
            // The window takes a toolbar's attributes here, so that it can lose them.
            if node.name == "ui-toolbar" { host.primaryWindow.toolbar.reconcile() }
            guard let view else { return }
            // A trail shows what was drawn before, until a reset.
            if node.attrs["trail"] != nil {
                let own = node.attrs["reset"]
                for word in ["again", own] { host.setAttr(node, "reset", word) }
            }
            // A control draws itself at another place in a frame of another size.
            let own = view is NSControl ? node.item?.measure(160) : nil
            let width = own.flatMap { $0.takesWidth ? nil : $0.firmWidth ?? $0.width } ?? 160
            view.frame = view.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: own?.height ?? 60))
            view.layoutSubtreeIfNeeded()
            // AppKit draws a small radio button half a point off after its first layout.
            if let group = view as? RadioGroup {
                for button in group.buttons { button.needsLayout = true }
                group.layoutSubtreeIfNeeded()
            }
        }

        /// It is only drawn if its size and words don't already tell it from `known`.
        func look(unlike known: Look? = nil) throws -> Look {
            if view != nil { host.refresh(node) }
            place()
            let state = try state()
            guard let view else { return Look(answers: [], picture: nil, words: state, framed: node.item != nil) }
            var look = Look(answers: [node.item?.measure(), node.item?.measure(300)], picture: nil,
                            words: state + ["\(view.accessibilityLabel() ?? "")", "\(view.isAccessibilityEnabled())"], framed: node.item != nil)
            if let known, look.answers != known.answers || look.words != known.words { return look }
            // Two pictures of one slider or search field can differ: the thumb
            // is still on its way, and AppKit changes the shade of the magnifier.
            guard view.alphaValue > 0, !(view is NSSlider), !(view is NSSearchField),
                  let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return look }
            view.cacheDisplay(in: view.bounds, to: picture)
            look.picture = picture.bitmapData.map { Data(bytes: $0, count: picture.bytesPerRow * picture.pixelsHigh) }
            return look
        }

        /// What the host and AppKit hold for the element, which its picture and
        /// size may not show: an empty stack has no spacing to see.
        func state() throws -> [String] {
            var words: [String] = []
            if let item = node.item {
                words = ["\(item.width) \(item.height) \(item.squeeze) \(String(describing: item.padding))", "\(String(describing: item.stack))", "\(String(describing: item.grid))"]
            }
            if node.name == "ui-font" { words.append(host.fonts(of: node).design) }
            if node.name == "ui-edit-command" {
                let item = NSMenuItem(title: "", action: #selector(EditAnswers.undo(_:)), keyEquivalent: "")
                words.append("\(host.primaryWindow.editAnswers.validateMenuItem(item)) \(item.title)")
            }
            if let control = view as? NSControl { words.append("\(control.isEnabled) \(control.controlSize.rawValue)") }
            if let field = view as? any TypedField { words.append("\(field.checks.isKept)") }
            switch view {
            case let label as Label:
                words.append("\(look(of: label.font)) \(String(describing: label.textColor?.usingColorSpace(.sRGB))) \(label.alignment.rawValue) \(label.lineBreakMode.rawValue) \(label.maximumNumberOfLines)")
                if let label = label as? EditableLabel { words.append("\(label.locked) \(label.ground ?? .textBackgroundColor) \(String(describing: label.editorTint))") }
            case let button as NSButton: words.append("\(button.imagePosition.rawValue) \(button.bezelStyle.rawValue) \(button.hasDestructiveAction) \(button.image != nil) \(String(describing: button.bezelColor)) \(String(describing: button.contentTintColor?.usingColorSpace(.sRGB)))")
            case let slider as InputSlider: words.append("\(slider.valueOf) \(slider.accessibilityValueDescription() ?? "") \(slider.minValue) \(slider.doubleValue) \(slider.maxValue) \(slider.numberOfTickMarks) \(slider.allowsTickMarkValuesOnly) \(String(describing: slider.trackFillColor))")
            case let stepper as InputStepper: words.append("\(stepper.step) \(stepper.wraps)")
            case let level as NSLevelIndicator: words.append("\(level.levelIndicatorStyle.rawValue) \(level.warningValue) \(level.criticalValue) \(String(describing: level.fillColor))")
            case let segments as InputSegments: words.append("\(String(describing: segments.selectedSegmentBezelColor))")
            case let picker as NSDatePicker:
                words.append("\(String(describing: picker.minDate)) \(String(describing: picker.maxDate)) \(picker.datePickerElements.rawValue) \(picker.datePickerStyle.rawValue) \(picker.isBezeled) \(picker.drawsBackground) \(picker.backgroundColor) \(picker.textColor)")
            case let well as NSColorWell: words.append("\(well.colorWellStyle.rawValue)")
            case let radio as RadioGroup: words.append("\(radio.vertical)")
            case let search as NSSearchField:
                words.append("\(search.stringValue) \(search.placeholderString ?? "") \(search.isBezeled) \(search.bezelStyle.rawValue) \(String(describing: (search as? any EditorTinted)?.editorTint))")
            case let field as TokenField: words.append("\(field.placeholderString ?? "") \(field.isBezeled) \(field.bezelStyle.rawValue) \(field.drawsBackground) \(String(describing: field.backgroundColor)) \(String(describing: field.textColor?.usingColorSpace(.sRGB))) \(field.tokenStyle.rawValue) \(String(describing: field.editorTint))")
            case let field as NSTextField: words.append("\(field.placeholderString ?? "") \(field.isBezeled) \(field.bezelStyle.rawValue) \(field.drawsBackground) \(String(describing: field.backgroundColor)) \(String(describing: field.textColor)) \(String(describing: (field as? any EditorTinted)?.editorTint))")
            case let image as NSImageView: words.append("\(String(describing: image.symbolConfiguration).replacing(#/0x[0-9a-f]+/#, with: "")) \(String(describing: image.contentTintColor))")
            case let picture as RocHost.Picture: words.append(picture.scaling)
            case let flow as Flow: words.append("\(flow.metrics)")
            case is Overlay: words.append("\(String(describing: node.item?.content))")
            case let split as SplitBox:
                words.append("\(split.isVertical) \(split.dividerStyle.rawValue) \(split.openingPrimary) \(split.minPrimary) \(split.minSecondary) \(split.wants) \(split.dividerColor)")
            case let scroll as ScrollBox: words.append("\(scroll.axis) \(String(describing: node.item?.children.first?.stack))")
            case let tiles as TilesBox:
                let flow = tiles.collection.collectionViewLayout as? NSCollectionViewFlowLayout
                words.append("\(String(describing: flow?.itemSize)) \(flow?.minimumInteritemSpacing ?? 0) \(flow?.minimumLineSpacing ?? 0) \(String(describing: flow?.sectionInset)) \(String(describing: tiles.tint)) \(tiles.shape)")
            case let scroll as NSScrollView where node.name == "ui-text-area":
                words.append(String(describing: (scroll.documentView as? NSTextView)?.textColor?.usingColorSpace(.sRGB)))
                words.append(String(describing: (scroll.documentView as? NSTextView)?.insertionPointColor))
                words.append("\((scroll.documentView as? NSTextView)?.enabledTextCheckingTypes == 0)")
            case let list as ListBox:
                words += ["\(String(describing: list.displayedSort))", "\(list.table.allowsEmptySelection)"] + (try kept(list, ["filter"]))
                words.append(rows(list.table, list.rowViews))
            case let outline as OutlineBox:
                words.append("\(outline.allowsMultipleSelection) \(outline.table.allowsEmptySelection) \(rows(outline.table, outline.rowViews))")
            case let surface as Surface: words.append("\(surface.radius) \(surface.fill) \(surface.alphaValue) \(surface.backdrop != nil)")
            case let surface as DrawingSurface:
                _ = surface.reconcileAccessibility()
                words += ["\(surface.displayPaced) \(surface.regionCount)"] + (try kept(surface, ["space", "background", "trail", "resetWord", "shaders"]))
            default: break
            }
            switch node.name {
            case "ui-status-text":
                host.announcer.endBatch { _, _, _ in }
                host.setAttr(node, "text", "\(node.attrs["text"] ?? "") again")
                host.announcer.endBatch { _, text, politeness in words.append("says \(text), \(politeness)") }
            case "ui-window":
                host.updateWindowDeclaration()
                words.append("\(host.primaryWindow.declaration?.representedURL?.absoluteString ?? "")")
            case "ui-sheet":
                words.append("\(node.sheetWindow?.window.styleMask.contains(.resizable) == true)")
            case "ui-alert", "ui-alert-button":
                let alert = node.name == "ui-alert" ? node : try require(node.parent, "Missing alert parent.")
                if alert.alertButtons.isEmpty { _ = insert(host, "ui-alert-button", in: alert) }
                let native = WindowHost.nativeAlert(alert, buttons: alert.alertButtons)
                let suppression = native.showsSuppressionButton ? "\(native.suppressionButton?.title ?? "") \(native.suppressionButton?.state.rawValue ?? -1)" : "hidden"
                words.append("\(native.alertStyle.rawValue) \(native.informativeText) \(native.buttons.map(\.hasDestructiveAction)) \(WindowHost.alertKeys(alert.alertButtons)) \(suppression)")
            case "ui-pane":
                host.updateWindowDeclaration()
                let panes = try require(host.primaryWindow.panes, "Missing panes.")
                words.append("\(panes.has("sidebar")) \(panes.has("inspector")) \(panes.isCollapsed(node)) \(panes.pane(of: node)?.fill?.description ?? "none")")
            case "ui-row": words.append("section \(ListBox.isSectionWord(node.attrs["kind"]))")
            case "ui-popover": words.append("\(node.popoverEdge(for: NSView()).rawValue) \(node.popoverFill ?? "none") \(node.popoverBehavior.rawValue)")
            case "ui-menu-item":
                let item = try require(host.menuMirror.item(node), "Missing menu item.")
                words.append("\(item.title) \(item.isEnabled) \(item.state.rawValue) \(item.image != nil) \(node.attrs["always-enabled"] == "true")")
            case "ui-toolbar":
                let owner = host.primaryWindow
                owner.toolbar.reconcile()
                let toolbar = owner.window.toolbar
                words.append("\(owner.window.toolbarStyle.rawValue) \(String(describing: toolbar?.displayMode.rawValue)) \(toolbar?.allowsUserCustomization == true) \(toolbar?.identifier == "main")")
            case "ui-toolbar-item", "ui-toolbar-menu":
                if node.name == "ui-toolbar-menu", node.children.isEmpty { _ = insert(host, "ui-menu", in: node) }
                let owner = host.primaryWindow
                owner.toolbar.reconcile()
                let item = try require(owner.toolbar.item(node), "Missing toolbar item.")
                words.append("\(item.label) \(item.isEnabled) \(item.image != nil)")
            default: break
            }
            return words
        }

        private func rows(_ table: NSTableView, _ views: RowViewPool) -> String {
            "\(String(describing: views.tint)) \(views.shape) \(table.gridStyleMask.rawValue) \(String(describing: (table as? any RowTable)?.lineTint)) \((table as? any RowTable)?.heights.least ?? 0)"
        }

        /// Two names that AppKit has for its own font are the same font.
        private func look(of font: NSFont?) -> String {
            guard let font else { return "no font" }
            let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            let own = font.fontName.hasPrefix(".") ? "" : font.fontName
            return "\(own) \(font.pointSize) \(traits?[.weight] ?? "") \(font.fontDescriptor.symbolicTraits.rawValue) \(font.ascender) \(font.maximumAdvancement.width)"
        }

        /// The values of private properties of `view`.
        private func kept(_ view: NSView, _ names: [String]) throws -> [String] {
            let fields = Mirror(reflecting: view).children
            return try names.map { name in
                String(describing: try require(fields.first { $0.label == name }, "\(type(of: view)) has no property \(name).").value)
            }
        }
    }

    private static func mounted(_ page: Page, _ fixture: Fixture, _ words: Words, unlike known: Look? = nil,
                                after change: (Mounted) throws -> Void = { _ in }) throws -> Look {
        try page.show({ insert($0, fixture.name, in: parent(of: fixture.name, in: $0)) }) { host, node in
            // Some elements are only complete with their children.
            switch fixture.name {
            case "ui-labeled":
                _ = text(host, "Name", in: node)
                _ = insert(host, "ui-checkbox", in: node)
            case "ui-split", "ui-overlay": for view in ["One", "Two"] { _ = text(host, view, in: node) }
            case "ui-status-bar", "ui-backdrop": _ = text(host, "Ready", in: node)
            case "ui-panes": _ = text(host, "Page", in: insert(host, "ui-pane", in: node))
            case "ui-pane": _ = text(host, "Side", in: node)
            default: break
            }
            for (name, value) in words { host.setAttr(node, name, value) }
            let element = Mounted(host: host, node: node, view: node.view)
            try change(element)
            return try element.look(unlike: known)
        }
    }

    private static func same(_ one: Look, _ other: Look, _ first: String, _ second: String) throws {
        try check(one.answers == other.answers, "\(first) measures \(one.answers), and \(second) \(other.answers).")
        try check(one.words == other.words, "\(first) is \(one.words), and \(second) \(other.words).")
        try check(one.picture == other.picture, "\(first) looks different than \(second).")
    }

    private static func shownButtons(in view: NSView) -> Int {
        view.subviews.filter { !$0.isHidden }.reduce(view is NSButton ? 1 : 0) { $0 + shownButtons(in: $1) }
    }

    private static func exercise(_ fixture: Fixture) throws {
        let host = HostSplitTests.makeHost(deferredWindow: fixture.name != "ui-toolbar")
        defer { host.stop() }
        let node = insert(host, fixture.name, in: parent(of: fixture.name, in: host))
        let kind = try require(node.elementKind, "makeView did not cache \(fixture.name)'s kind.")
        try check(kind === host.elements.kinds[fixture.name], "The node did not cache its host's registered kind.")
        let view = node.view
        host.makeView(node)
        try check(node.view === view, "makeView replaced an existing view.")
        if let view {
            try check(host.byView[ObjectIdentifier(view)] === node, "makeView did not register the native view.")
        }
        let owner = host.window(of: node) ?? host.primaryWindow
        for (words, relayout) in [(fixture.layout, true), (fixture.paint, false)] {
            for (name, value) in words {
                owner.relayout = false
                host.setAttr(node, name, value)
                try check(owner.relayout == relayout, "\(fixture.name).\(name) requested the wrong layout work.")
                try check(kind.isPaintOnly(name) == !relayout, "\(fixture.name).\(name) has the wrong paint classification.")
                try checkMeasured(host, node, "after \(name) became \(value)")
                // Reapplication is also how an existing node gets a newly realized view.
                try check(kind.set(node, name, value), "\(fixture.name) did not handle \(name).")
            }
        }
        // Some attributes are read from Node.attrs by a model, presenter or
        // refresh. They do not all take the native setter path.
        for (name, value) in fixture.model {
            owner.relayout = false
            host.setAttr(node, name, value)
            if name == "label" || name == "background" {
                try check(kind.isPaintOnly(name) && !owner.relayout,
                          "\(fixture.name).\(name) should update the presentation without measuring the window.")
            }
            try check(node.attrs[name] == value, "\(fixture.name) did not record \(name) for its presentation.")
        }
        try fixture.verify(host, node)
        let verifyDetached = try detachCheck(host, node)
        host.remove(node)
        try check(node.parent == nil && node.id.flatMap { host.nodes[$0] } == nil, "Removal left a registered node.")
        if let view {
            try check(host.byView[ObjectIdentifier(view)] == nil, "Removal left the view registered.")
        }
        try verifyDetached()
    }

    private static func sharedFrameAttributes() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let node = insert(host, "ui-button")
        let item = try require(node.item, "Missing the button's layout item.")
        host.primaryWindow.relayout = false
        host.setAttr(node, "width", "fixed:123")
        try check(host.primaryWindow.relayout, "A fixed width must request layout.")
        host.setAttr(node, "height", "fixed:37")
        host.setAttr(node, "squeeze", "resist")
        try check(item.width == LayoutBound(exact: 123) && item.height == LayoutBound(exact: 37) && item.squeeze == .resist,
                  "Shared frame attributes did not reach the view.")
        host.setAttr(node, "width", nil)
        host.setAttr(node, "height", nil)
        host.setAttr(node, "squeeze", nil)
        try check(item.width == LayoutBound() && item.height == LayoutBound() && item.squeeze == .standard,
                  "Removing frame props did not restore the view's defaults.")
    }

    private static let stackLayout: Words = [("spacing", "19"), ("padding", "1 2 3 4"), ("align", "center"),
                                              ("distribution", "fill-equally")]

    private static func stack(_ name: String, _ orientation: NSUserInterfaceLayoutOrientation, model: Words = []) -> Fixture {
        let visibility: Words = name == "vstack" || name == "hstack" ? [("visibility", "visible")] : []
        return Fixture(name, Stack.self, layout: stackLayout + visibility, model: model) { host, node, view in
            let child = text(host, "Stack child", in: node)
            host.refresh(node)
            let rule = node.item?.stack
            return view.orientation == orientation && rule?.spacing == 19 && rule?.leading == 2
                && rule?.distribution == .equal && view.arrangedSubviews.first === child.view
        }
    }

    private static let containers: [Fixture] = [
        stack("hstack", .horizontal),
        stack("vstack", .vertical),
        stack("form", .vertical),
        stack("row", .horizontal, model: [("kind", "section"), ("selected", "true")]),
        stack("outline-row", .horizontal, model: [("depth", "0"), ("disclosure", "leaf"), ("selected", "true")]),
        stack("tile", .vertical, model: [("selected", "true")]),
        Fixture("labeled", Stack.self, layout: [("placement", "leading")] + stackLayout) { host, node, view in
            let label = text(host, "Summary", in: node)
            let field = insert(host, "ui-text-field", in: node)
            host.refresh(node)
            return view.orientation == .horizontal && view.arrangedSubviews.count == 2
                && (field.view?.accessibilityTitleUIElement() as? NSView) === label.view
        },
        Fixture("wrap", Flow.self, layout: [("align", "trailing"), ("line-align", "center"), ("spacing-x", "14"), ("spacing-y", "15"), ("padding", "1 2 3 4")]) { _, _, view in
            guard case .wrap(.trailing) = view.metrics.mode else { return false }
            return view.metrics.spacingX == 14 && view.metrics.spacingY == 15 && view.metrics.padding.leading == 2 && view.metrics.lineAlign == .center
        },
        Fixture("grid", Flow.self, layout: [("columns", "fixed:3"), ("spacing-x", "14"), ("spacing-y", "15"), ("padding", "1 2 3 4")]) { _, _, view in
            guard case .fixedColumns(3) = view.metrics.mode else { return false }
            return view.metrics.spacingX == 14 && view.metrics.spacingY == 15 && view.metrics.padding.bottom == 3
        },
        Fixture("form-grid", GridBox.self, layout: [("columns", "leading trailing"), ("baseline", "unaligned"),
                                                    ("row-spacing", "17"), ("column-spacing", "18")]) { host, node, view in
            let row = insert(host, "ui-form-row", in: node)
            _ = text(host, "Name", in: row)
            _ = text(host, "Ada", in: row)
            host.refresh(node)
            let rule = node.item?.grid
            return view.numberOfRows == 1 && rule?.columns == [.start, .end]
                && rule?.down == 17 && rule?.across == 18
        },
        Fixture("form-row") { host, node in
            _ = text(host, "Cell", in: node)
            let parent = try require(node.parent, "Missing form grid.")
            host.refresh(parent)
            return (parent.view as? GridBox)?.numberOfRows == 1
        },
        Fixture("box", Surface.self, layout: [("padding", "1 2 3 4")],
                paint: [("fill", "blue"), ("border", "line:2:red"), ("shadow", "drop:8 0 2 0.25:accent"), ("opacity", "0.5"), ("radius", "17")]) { host, node, view in
            let child = text(host, "Boxed", in: node)
            host.refresh(node)
            return view.fill == .systemBlue && view.radius == 17 && node.item?.padding == LayoutInsets(top: 1, leading: 2, bottom: 3, trailing: 4) && view.child === child.view
        },
        Fixture("group-box", GroupBox.self, layout: [("title", "Group"), ("padding", "1 2 3 4")]) { _, node, view in
            view.title == "Group" && node.item?.padding == LayoutInsets(top: 1, leading: 2, bottom: 3, trailing: 4)
        },
        Fixture("overlay", Overlay.self, layout: [("horizontal", "trailing"), ("vertical", "bottom"), ("sized-by", "background"), ("padding", "1 2 3 4")]) { host, node, view in
            let back = text(host, "Back", in: node)
            let front = text(host, "Front", in: node)
            host.refresh(node)
            return view.back === back.view && view.front === front.view
        },
        Fixture("split", SplitBox.self, layout: [("axis", "stacked"), ("divider", "thick"), ("opening-primary", "140"),
                                                ("min-primary", "60"), ("min-secondary", "70"), ("remember", "forget"),
                                                ("collapsed", "second")],
                paint: [("divider-tint", "teal")]) { _, _, view in
            !view.isVertical && view.dividerStyle == .thick && view.openingPrimary == 140 && view.minPrimary == 60
                && view.minSecondary == 70 && view.wants == .second && view.dividerColor == .systemTeal
        },
        Fixture("scroll", ScrollBox.self, layout: [("axis", "both"), ("spacing", "17"), ("padding", "1 2 3 4"),
                                                  ("opening-width", "130"), ("opening-height", "90")]) { _, node, view in
            view.axis == .both && view.hasHorizontalScroller && view.hasVerticalScroller && node.item?.children.first?.stack?.spacing == 17
        },
        Fixture("list", ListBox.self,
                layout: [("columns", "one"), ("column-order", "fixed"), ("remember", "forget"), ("style", "plain"),
                         ("stripes", "striped"), ("section-headers", "scrolling"), ("opening-height", "91"), ("border", "none"), ("grid", "dashed none"), ("grid-tint", "purple"), ("min-row-height", "40"), ("tint", "purple"), ("selection-shape", "pill"), ("filter", "a"),
                         ("window-start", "0"), ("view-rows", "3")],
                paint: [("label", "List"), ("selection", "many"), ("allows-empty-selection", "false"), ("sort", "none"), ("background", "teal")]) { host, node, view in
            host.refresh(node)
            return view.table.style == .plain && view.table.usesAlternatingRowBackgroundColors
                && view.table.gridStyleMask == .dashedHorizontalGridLineMask && (view.table as? ListTable)?.heights.least == 40
                && view.borderType == .noBorder && view.backgroundColor == .systemTeal && view.table.backgroundColor == .systemTeal
                && view.table.allowsMultipleSelection && view.table.accessibilityLabel() == "List"
        },
        Fixture("outline", OutlineBox.self, layout: [("columns", "one"), ("style", "plain"), ("stripes", "striped"), ("opening-height", "91"), ("border", "none"),
                                                    ("grid", "solid none"), ("grid-tint", "purple"), ("min-row-height", "40"), ("tint", "purple"), ("selection-shape", "pill")],
                paint: [("label", "Outline"), ("selection", "many"), ("allows-empty-selection", "false"), ("background", "teal")]) { host, node, view in
            host.refresh(node)
            return view.table.style == .plain && view.table.accessibilityLabel() == "Outline" && view.borderType == .noBorder
                && view.table.backgroundColor == .systemTeal && view.table.usesAlternatingRowBackgroundColors
                && view.table.gridStyleMask == .solidHorizontalGridLineMask && view.table.heights.least == 40
        },
        Fixture("tiles", TilesBox.self, layout: [("opening-height", "91"), ("window-start", "0"), ("view-rows", "3"), ("border", "none")],
                paint: [("label", "Tiles"), ("background", "teal"), ("tint", "purple"), ("selection-shape", "rounded:3")],
                model: [("tile-size", "80 48"), ("spacing", "10"), ("line-spacing", "11"), ("padding", "1 2 3 4")]) { host, node, view in
            host.refresh(node)
            let layout = view.collection.collectionViewLayout as? NSCollectionViewFlowLayout
            return layout?.itemSize == NSSize(width: 80, height: 48) && layout?.minimumLineSpacing == 11 && view.tint == .systemPurple && view.shape == .rounded(3)
                && view.collection.accessibilityLabel() == "Tiles" && view.borderType == .noBorder
                && view.collection.backgroundColors == [.systemTeal]
        },
        Fixture("divider", NSBox.self) { _, _, view in view.boxType == .separator },
        Fixture("spacer", NSView.self) { _, node, _ in
            node.item?.spacer == true
        },
    ]

    private static let textLayout: Words = [("text-style", "headline"), ("font-size", "21"),
                                             ("weight", "semibold"), ("design", "monospaced"),
                                             ("overflow", "wrap"), ("text-align", "center")]
    private static let packagedFont: Words = [("font", "regular\nfonts/IBMPlexMono-Regular.otf\nIBM Plex Mono")]

    private static let textAndImages: [Fixture] = [
        Fixture("text", Label.self, layout: textLayout + packagedFont, paint: [("color", "red"), ("enabled", "false")]) { host, node, view in
            let child = Node(.text)
            child.text = "Label from a child"
            node.append(child)
            host.refresh(node)
            return view.wraps && view.alignment == .center && view.textColor?.usingColorSpace(.sRGB)?.alphaComponent ?? 1 < 0.5
                && view.font?.fontName == "IBMPlexMono" && view.font?.pointSize == 21
                && view.stringValue == "Label from a child"
        },
        Fixture("status-text", Label.self, layout: textLayout + packagedFont + [("text", "Report saved")],
                paint: [("color", "red"), ("announcement", "quiet")]) { _, node, view in
            node.announcementID != nil && view.wraps && view.stringValue == "Report saved"
                && view.textColor == .systemRed && view.font?.fontName == "IBMPlexMono"
        },
        Fixture("editable-text", EditableLabel.self, layout: textLayout + [("size", "small"), ("enabled", "false"),
                                                                           ("value", "Editable name"), ("editing", "locked")],
                paint: [("color", "red"), ("background", "teal"), ("tint", "purple")] + kept) { _, _, view in
            view.locked && view.editorTint == .systemPurple && view.ground == .systemTeal && !view.drawsBackground && !view.isEnabled && view.stringValue == "Editable name" && view.textColor == .systemRed
        },
        Fixture("image", NSImageView.self, layout: [("symbol", "person.crop.circle.badge.plus"), ("text-style", "headline"), ("scale", "large:light")],
                paint: [("color", "red"), ("label", "Favorite")]) { _, _, view in
            view.image != nil && view.symbolConfiguration != nil && view.contentTintColor == .systemRed
                && view.cell?.accessibilityLabel() == "Favorite"
        },
        Fixture("asset-image", Picture.self, layout: [("asset", "icon.png"), ("scaling", "stretch")],
                paint: [("label", "App icon")]) { _, _, view in
            view.name == "icon.png" && view.pixels.0 > 0 && view.scaling == "stretch" && view.accessibilityLabel() == "App icon"
        },
        // `AssetPicturesTests` has its files, because a page gives each a token of its own.
        Fixture("file-image", Picture.self, layout: [("file", ""), ("scaling", "stretch")], paint: [("label", "Photo")]) { _, _, view in
            view.scaling == "stretch" && view.accessibilityLabel() == "Photo" && !view.isRefused
        },
        Fixture("surface", DrawingSurface.self,
                paint: [("shader-warp", ""), ("shader-composite", ""), ("shader-params", ""), ("shader-colors", ""), ("scene", "fill blue rect 0 0 14 16"), ("space", "fit 0 0 100 120"), ("background", "window-background"),
                        ("pacing", "on-demand"), ("trail", "trail 100 1 0 0 0"), ("reset", "1"),
                        ("label", "Drawing"), ("details", "One rectangle"), ("regions", "")]) { host, _, view in
            view.host === host && view.onShaderStatus != nil && view.label == "Drawing" && !view.displayPaced
        },
    ]

    private static let controlLayout: Words = [("size", "small"), ("enabled", "false")]
    private static let controlLabel: Words = [("label", "Control label")]
    private static let buttonLayout: Words = [("title", "Send"), ("bezel", "borderless"), ("role", "normal"),
                                               ("submit", ""), ("icon", "symbol:star"), ("title-display", "visible"), ("tint", "purple")]
    private static let buttons: [Fixture] = [
        Fixture("button", InputButton.self, layout: buttonLayout + controlLayout) { _, _, view in
            view.title == "Send" && view.image != nil && view.keyEquivalent == "\r" && !view.isBordered
                && view.controlSize == .small && !view.isEnabled
        },
        Fixture("checkbox", InputButton.self, layout: [("title", "Options"), ("title-display", "visible"), ("checked", "mixed"), ("tint", "purple")] + controlLayout) { _, _, view in
            view.title == "Options" && view.allowsMixedState && view.state == .mixed && !view.isEnabled
        },
        Fixture("link", LinkButton.self, layout: controlLayout) { host, node, view in
            let child = Node(.text)
            child.text = "Read the manual"
            node.append(child)
            host.refresh(node)
            return view.title == "Read the manual" && view.accessibilityRole() == .link && !view.isEnabled
        },
        Fixture("file-button", NSButton.self, layout: buttonLayout + controlLayout) { _, node, view in
            view.title == "Send" && view.image != nil && view.target === node.elementKind && view.action != nil
        },
        Fixture("drop-zone", DropZoneView.self, layout: [("padding", "1 2 3 4")],
                paint: [("fill", "teal"), ("radius", "15"), ("outline", "while-dragging")]) { host, node, view in
            let child = text(host, "Drop files here", in: node)
            host.refresh(node)
            view.draggingExited(nil)
            guard case .none = view.shownBorder, view.shownFill == .systemTeal else { return false }
            return view.host === host && view.child === child.view && view.radius == 15 && node.item?.padding == LayoutInsets(top: 1, leading: 2, bottom: 3, trailing: 4)
        },
        Fixture("drag-source", DragSourceView.self, paint: [("drag-out", "Out.txt")]) { host, node, view in
            let child = text(host, "Drag this", in: node)
            host.refresh(node)
            return view.host === host && view.fileName == "Out.txt" && child.view?.superview === view
        },
        Fixture("switch", NSSwitch.self, layout: [("checked", "true")] + controlLayout, paint: controlLabel) { _, _, view in
            view.state == .on && view.accessibilityLabel() == "Control label" && !view.isEnabled
        },
        Fixture("disclosure", NSButton.self, layout: [("checked", "true")] + controlLayout, paint: controlLabel + [("tint", "purple")]) { _, _, view in
            view.state == .on && view.accessibilityLabel() == "Control label" && (view.cell as? TintedTriangleCell)?.tint == .systemPurple
        },
    ]

    private static let fieldLayout: Words = [("value", "New value"), ("placeholder", "Placeholder"), ("bezel", "rounded")]
        + controlLayout
    private static let bare: Words = [("border", "none")]
    private static let bareGround: Words = bare + [("background", "teal")]
    private static let kept: Words = [("substitutions", "off")]
    private static let fieldPaint: Words = controlLabel + [("selection", "0,2"), ("tint", "purple")]

    private static func field<V: NSTextField>(_ name: String, _ type: V.Type, extra: Words = [], paint: Words = [],
                                               verify: @escaping (V) -> Bool = { _ in true }) -> Fixture {
        Fixture(name, type, layout: fieldLayout + extra, paint: fieldPaint + paint) { host, node, view in
            host.reconcileText()
            return view.stringValue == "New value" && view.placeholderString == "Placeholder"
                && view.bezelStyle == .roundedBezel
                && view.accessibilityLabel() == "Control label" && !view.isEnabled && (view as? any EditorTinted)?.editorTint == .systemPurple && verify(view)
        }
    }

    private static let fields: [Fixture] = [
        field("text-field", NSTextField.self, paint: kept) { $0 is TextField },
        field("secure-field", NSSecureTextField.self, extra: bareGround) { !$0.isBezeled && $0.backgroundColor == .systemTeal },
        field("search-field", NSSearchField.self, paint: kept) { $0.sendsWholeSearchString },
        field("combo-box", NSComboBox.self, extra: [("suggestions", "First\nSecond")] + bareGround, paint: kept) {
            $0.objectValues as? [String] == ["First", "Second"]
        },
        Fixture("text-area", NSScrollView.self, layout: [("value", "First line\nSecond line"), ("design", "monospaced"), ("size", "small"), ("enabled", "false"), ("border", "none"), ("background", "teal")],
                paint: controlLabel + [("color", "purple"), ("tint", "purple")] + kept) { host, _, view in
            host.reconcileText()
            let editor = view.documentView as? NSTextView
            return editor?.string == "First line\nSecond line" && editor?.isRichText == false
                && editor?.isEditable == false && editor?.isSelectable == false && editor?.isAccessibilityEnabled() == false
                && editor?.accessibilityLabel() == "Control label" && view.borderType == .noBorder && editor?.backgroundColor == .systemTeal && editor?.insertionPointColor == .systemPurple
        },
        Fixture("token-field", TokenField.self, layout: [("placeholder", "Add tags"), ("tokens", "Blue\nGreen"), ("style", "squared")] + controlLayout + bareGround,
                paint: controlLabel + [("tint", "purple")] + kept, model: [("completions", "Brown\nBlack")]) { _, _, view in
            view.tokenStyle == .squared && view.committed == ["Blue", "Green"] && view.placeholderString == "Add tags" && !view.isEnabled
                && view.accessibilityLabel() == "Control label"
        },
    ]

    private static let choiceLayout: Words = [("choices", ChoiceControlsTests.indexed("First", "Second")), ("value", "1")] + controlLayout
    private static let numberLayout: Words = [("range", "2 18")] + controlLayout
    private static let progressPaint: Words = [("progress", "3/8"), ("tint", "purple")] + controlLabel

    private static func progress(_ name: String, _ style: NSProgressIndicator.Style) -> Fixture {
        Fixture(name, ProgressIndicator.self, layout: [("size", "small")], paint: progressPaint) { _, _, view in
            view.style == style && view.tint == .systemPurple && view.doubleValue == 3 && view.maxValue == 8 && view.controlSize == .small
                && view.accessibilityLabel() == "Control label"
        }
    }

    private static let choices: [Fixture] = [
        Fixture("dropdown", NSPopUpButton.self, layout: choiceLayout + [("bezel", "borderless")], paint: controlLabel + [("tint", "purple")]) { _, _, view in
            (view.contentTintColor?.usingColorSpace(.sRGB)?.alphaComponent ?? 1) < 0.6 && view.itemTitles == ["First", "Second"] && view.indexOfSelectedItem == 1 && view.controlSize == .small
                && view.accessibilityLabel() == "Control label" && !view.isEnabled
        },
        Fixture("segmented", NSSegmentedControl.self, layout: choiceLayout + [("tint", "purple")], paint: controlLabel) { _, _, view in
            view.segmentCount == 2 && view.label(forSegment: 1) == "Second" && view.selectedSegment == 1 && !view.isEnabled
        },
        Fixture("radio-group", RadioGroup.self, layout: choiceLayout + [("direction", "horizontal")], paint: controlLabel + [("tint", "purple")]) { _, _, view in
            !view.vertical && view.buttons.map(\.title) == ["First", "Second"]
                && view.selectedButton === view.buttons.last && view.buttons.allSatisfy { !$0.isEnabled }
        },
        Fixture("slider", InputSlider.self, layout: numberLayout + [("value", "14"), ("ticks", "stops 5")],
                paint: controlLabel + [("value-of", "A song"), ("spoken", "Twelve"), ("tint", "purple")]) { _, _, view in
            view.minValue == 2 && view.maxValue == 18 && view.doubleValue == 14 && !view.isEnabled
                && view.numberOfTickMarks == 5 && view.allowsTickMarkValuesOnly
        },
        Fixture("stepper", InputStepper.self, layout: numberLayout + [("step", "3"), ("ends", "wraps")],
                paint: controlLabel + [("value", "12")]) { _, _, view in
            view.number.value == 12 && view.step == 3 && view.wraps && !view.isEnabled
        },
        Fixture("level", InputLevelIndicator.self, layout: numberLayout + [("warning", "13"), ("critical", "16"),
                                                                           ("editable", "true"), ("style", "discrete")],
                paint: controlLabel + [("value", "12"), ("tint", "purple")]) { _, _, view in
            view.number.value == 12 && view.warningValue == 11 && view.criticalValue == 14
                && view.levelIndicatorStyle == .discreteCapacity && view.isEditable
        },
        Fixture("date-picker", CivilPicker.self,
                layout: [("min", "2024-02-28"), ("max", "2024-03-02"), ("value", "2024-02-29"), ("style", "field")] + controlLayout + bare,
                paint: controlLabel + [("background", "teal")]) { _, _, view in
            view.showsDate && PickerWire.dateText(PickerWire.day(at: view.dateValue)) == "2024-02-29"
                && view.minDate != nil && view.maxDate != nil && view.datePickerStyle == .textField && !view.isEnabled
        },
        Fixture("time-picker", CivilPicker.self, layout: [("precision", "seconds"), ("value", "09:15:47"), ("style", "field")] + controlLayout,
                paint: controlLabel) { _, _, view in
            !view.showsDate && view.datePickerElements == .hourMinuteSecond
                && PickerWire.timeOfDay(view.dateValue, includeSeconds: true) == 9 * 3600 + 15 * 60 + 47
                && view.datePickerStyle == .textField && !view.isEnabled
        },
        Fixture("color-well", InputColorWell.self, layout: [("style", "minimal")] + controlLayout,
                paint: controlLabel + [("value", "12ab34")]) { _, _, view in
            Host.colorWellText(view.color) == "12ab34" && view.colorWellStyle == .minimal && !view.isEnabled
        },
        progress("progress", .bar),
        progress("spinner", .spinning),
    ]

    private static let presentations: [Fixture] = [
        Fixture("windows") { host, node in
            let document = insert(host, "ui-window", in: node)
            document.listeners["close-request"] = (1, 0, 0)
            host.updateWindowDeclaration()
            return host.isMultiWindow && host.window(of: node) == nil
                && host.documentWindows.count == 1 && host.window(of: document) === host.documentWindows.first
        },
        Fixture("window", model: [("window-title", "text:Kind suite"), ("subtitle", "Window declaration"),
                                  ("represented-url", "file:///tmp/example.txt"),
                                  ("scheme", "dark"), ("background", "opaque"), ("title-bar", "standard"),
                                  ("min-size", "100,80"), ("max-size", "800,600"),
                                  ("startup-position", "centered"), ("startup-size", "320,200"),
                                  ("startup-state", "normal"), ("resizing", "fixed"), ("edited", "true")]) { host, node in
            let content = text(host, "Window content", in: node)
            host.updateWindowDeclaration()
            let owner = host.primaryWindow
            return host.declaredWindowGeneration == 1 && host.shownNode(node) === content
                && owner.declaration?.title == "Kind suite" && owner.declaration?.subtitle == "Window declaration"
                && owner.declaration?.size == NSSize(width: 320, height: 200) && owner.window.isDocumentEdited
        },
        Fixture("panes", model: [("remember", "Kind suite")]) { host, node in
            _ = text(host, "Page", in: insert(host, "ui-pane", in: node))
            host.updateWindowDeclaration()
            return host.primaryWindow.panes?.node === node
        },
        Fixture("pane", model: [("role", "sidebar"), ("opening", "collapsed"), ("min-width", "180"), ("max-width", "320"), ("background", "solid:red")]) { host, node in
            _ = text(host, "Side", in: node)
            host.updateWindowDeclaration()
            let panes = host.primaryWindow.panes
            return panes?.has("sidebar") == true && panes?.isCollapsed(node) == true
                && panes?.splitViewItems.map(\.maximumThickness).contains(320) == true
        },
        Fixture("status-bar", StatusBarView.self) { host, node, view in
            let child = text(host, "Ready", in: node)
            host.refresh(node)
            return host.primaryWindow.statusBar === node && node.layoutName == nil
                && child.view?.isDescendant(of: view) == true
        },
        Fixture("backdrop", BackdropView.self) { host, node, view in
            let child = text(host, "Behind", in: node)
            host.refresh(node)
            return host.primaryWindow.backdrop === view && node.layoutName == nil && child.view?.superview === view
        },
        Fixture("sheet", Stack.self, layout: stackLayout, paint: [("resizable", "true")], model: [("label", "Change title")]) { host, node, view in
            let child = text(host, "Sheet body", in: node)
            host.refresh(node)
            return host.primaryWindow.sheets.ordered.first?.node === node && node.sheetWindow?.root === node
                && host.shownView(node) == nil && view.arrangedSubviews.first === child.view && node.item?.stack?.spacing == 19
        },
        Fixture("alert", model: [("style", "critical"), ("detail", "This action removes the file."),
                                 ("suppression", "true"), ("suppressed", "true")]) { host, node in
            let child = Node(.text)
            child.text = "Delete file?"
            node.append(child)
            let button = insert(host, "ui-alert-button", in: node)
            let alerts = host.primaryWindow.alerts
            alerts.synchronize { _, _ in }
            return alerts.drivenAlert?.node === node && alerts.drivenAlert?.interruptsSheet == true
                && node.alertMessage == "Delete file?" && node.alertButtons.first === button
        },
        Fixture("alert-button", model: [("role", "cancel")]) { host, node in
            let parent = try require(node.parent, "Missing alert parent.")
            let alerts = host.primaryWindow.alerts
            alerts.synchronize { _, _ in }
            let entry = try require(alerts.drivenAlert, "Missing mounted alert.")
            return alerts.choose(entry, button: node) && alerts.answer(parent, id: entry.id).button === node
        },
        Fixture("list-question") { host, node in
            // It marks a change of question in the list and is not a row.
            guard let owner = node.parent, let box = owner.view as? ListBox else { return false }
            host.refresh(owner)
            return node.layoutName == nil && node.view == nil && box.rowModel.rows.isEmpty
        },
        Fixture("announce", NSView.self, paint: [("text", "Report ready"), ("seq", "27"), ("politeness", "assertive")]) { host, node, view in
            var messages: [String] = []
            host.announcer.endBatch { id, message, politeness in
                if id == node.announcementID && politeness == .assertive { messages.append(message) }
            }
            return view.isHidden && host.shownNode(node) == nil && messages == ["Report ready"]
        },
        Fixture("dock-tile", paint: [("badge", "text:2"), ("progress", "determinate 3 8")]) { host, node in
            host.dockTile.node === node && host.dockTile.badge == "2"
                && host.dockTile.progress == .determinate(completed: 3, total: 8)
        },
        Fixture("status-item", paint: [("key", "main"), ("opens", "press"), ("label", "Watch"), ("icon", "symbol:stopwatch"), ("title", "0:01")]) { host, node in
            let item = host.statusItems[node]
            return item?.key == "main" && item?.menu == nil && item?.place.button.title == "0:01" && item?.place.button.image != nil
        },
        Fixture("font", paint: [("design", "rounded")]) { host, node in
            let child = text(host, "Round", in: node)
            return host.shownNode(node) === child && (child.view as? NSTextField)?.font === FontWords.font(size: 13, weight: "regular", design: "rounded")
        },
        Fixture("hover") { host, node in
            let child = text(host, "Hover over this", in: node)
            return host.shownNode(node) === child
        },
        Fixture("tooltip", paint: [("text", "Helpful hint")]) { host, node in
            let child = text(host, "Help", in: node)
            host.refresh(node)
            return host.shownNode(node) === child && child.view?.toolTip == "Helpful hint"
        },
        Fixture("popover-anchor") { host, node in
            let child = text(host, "Show popover", in: node)
            let popover = try require(node.parent, "Missing popover.")
            return host.shownNode(node) === child && host.shownNode(popover) === child
        },
        Fixture("popover", paint: [("presentation", "presented"), ("background", "solid:teal"), ("behavior", "semitransient")], model: [("label", "Details"), ("edge", "trailing")]) { host, node in
            let anchor = insert(host, "ui-popover-anchor", in: node)
            let child = text(host, "Anchor", in: anchor)
            _ = text(host, "Popover content", in: node)
            host.refresh(node)
            return host.shownNode(node) === child && host.primaryWindow.popovers.first?.node === node
                && node.popoverLabel == "Details"
        },
        Fixture("shortcut", NSView.self, model: [("keymap-down", "pa----P1:q")]) { host, node, view in
            var listen: [UInt8] = [0, 11]
            Wire.putU32(&listen, try require(node.id, "Missing shortcut ID."))
            Wire.putU32(&listen, 1)
            Wire.putStr(&listen, "keydown")
            listen.append(4)
            Wire.putU32(&listen, 16)
            host.apply(listen, layout: false)
            return view.isHidden && host.documentKeys.contains(node)
        },
        Fixture("edit-command", NSView.self, paint: [("command", "undo"), ("title", "Undo Move"), ("enabled", "false")]) { host, node, view in
            view.isHidden && host.editCommands.last === node
        },
        Fixture("paste-files", NSView.self) { host, node, view in
            view.isHidden && host.editCommands.last === node
        },
        Fixture("paste-text", NSView.self) { host, node, view in
            view.isHidden && host.editCommands.last === node
        },
    ]

    private static let commandWords: Words = [("title", "Run"), ("enabled", "false"), ("icon", "symbol:star")]

    private static func toolbarItem(_ name: String) -> Fixture {
        Fixture(name, model: [("key", "run")] + commandWords) { host, node in
            if name == "toolbar-menu" {
                let menu = insert(host, "ui-menu", in: node)
                host.setAttr(menu, "title", "More")
                host.menuMirror.rebuildMarked()
            }
            let owner = host.primaryWindow
            owner.toolbar.reconcile()
            let item = owner.toolbar.item(node)
            return item?.label == "Run" && item?.isEnabled == false && item?.image != nil
                && (name != "toolbar-menu" || (item as? NSMenuToolbarItem)?.menu.title == "More")
        }
    }

    private static func toolbarSpace(_ name: String, _ identifier: NSToolbarItem.Identifier) -> Fixture {
        Fixture(name) { host, _ in
            let owner = host.primaryWindow
            owner.toolbar.reconcile()
            return owner.window.toolbar?.items.map(\.itemIdentifier) == [identifier]
        }
    }

    private static let commands: [Fixture] = [
        Fixture("context-menu") { host, node in
            let content = insert(host, "ui-text", in: node)
            let menu = insert(host, "ui-menu", in: node)
            let item = insert(host, "ui-menu-item", in: menu)
            for (name, value) in commandWords { host.setAttr(item, name, value) }
            host.refresh(node)
            guard let native = content.view?.menu, native.items.isEmpty, host.menuMirror.item(item) == nil else { return false }
            host.menuMirror.menuNeedsUpdate(native)
            return host.shownNode(node) === content && native.items.first === host.menuMirror.item(item)
                && native.items.first?.title == "Run" && native.items.first?.isEnabled == false
        },
        Fixture("menu-button", NSPopUpButton.self, layout: [
            ("title", "Options"), ("bezel", "borderless"), ("icon", "symbol:star"), ("title-display", "visible"), ("tint", "purple"),
        ] + controlLayout) { host, node, button in
            let menu = insert(host, "ui-menu", in: node)
            guard button.pullsDown, button.numberOfItems == 1, let native = button.menu,
                  button.item(at: 0)?.title == "Options", button.item(at: 0)?.image != nil,
                  button.controlSize == .small, !button.isEnabled, !button.isBordered else { return false }
            let item = insert(host, "ui-menu-item", in: menu)
            host.setAttr(item, "title", "The first of the options")
            host.setAttr(item, "keymap-down", "pa----P1:q")
            let closed = button.intrinsicContentSize
            guard button.numberOfItems == 1 else { return false }
            host.menuMirror.menuNeedsUpdate(native)
            guard button.intrinsicContentSize == closed else { return false }
            host.setAttr(node, "title", "More")
            guard button.numberOfItems == 2, button.item(at: 0)?.title == "More",
                  button.item(at: 1) === host.menuMirror.item(item),
                  button.item(at: 1)?.title == "The first of the options", button.item(at: 1)?.keyEquivalent == "" else { return false }
            host.remove(item)
            host.menuMirror.rebuildMarked()
            host.setAttr(node, "title-display", "hidden")
            guard button.item(at: 0)?.title == "", button.accessibilityLabel() == "More" else { return false }
            host.setAttr(node, "title-display", "visible")
            return button.numberOfItems == 1 && button.item(at: 0)?.title == "More"
        },
        Fixture("menu-bar") { host, node in host.menuMirror.activeBar === node },
        Fixture("menu", model: [("title", "Testing"), ("slot", "file")]) { host, node in
            let native = host.menuMirror.item(node)
            return native?.title == "Testing" && native?.submenu?.title == "Testing"
        },
        Fixture("menu-item", model: commandWords + [("checked", "true"), ("keymap-down", "pa----P1:q"), ("always-enabled", "true")]) { host, node in
            let item = host.menuMirror.item(node)
            return item?.title == "Run" && item?.state == .on && item?.isEnabled == false
                && item?.image != nil && item?.keyEquivalent == "q"
        },
        Fixture("menu-separator") { host, node in host.menuMirror.item(node)?.isSeparatorItem == true },
        Fixture("toolbar", model: [("id", "main"), ("customizable", "true"), ("style", "expanded"), ("display", "icon-and-label")]) { host, node in
            let owner = host.primaryWindow
            let item = insert(host, "ui-toolbar-item", in: node)
            host.setAttr(item, "key", "run")
            for (name, value) in commandWords { host.setAttr(item, name, value) }
            owner.toolbar.reconcile()
            let toolbar = try require(owner.window.toolbar, "The toolbar declaration did not install a native toolbar.")
            try check(owner.window.toolbarStyle == .expanded, "The native toolbar did not adopt the expanded style.")
            try check(toolbar.displayMode == .iconAndLabel, "The native toolbar did not adopt the icon-and-label display mode.")
            return owner.toolbar.node === node && toolbar.items.first?.label == "Run"
        },
        toolbarItem("toolbar-item"),
        toolbarItem("toolbar-menu"),
        // The toolbar places the field, so nothing here measures the page.
        Fixture("toolbar-search", NSSearchField.self, paint: controlLabel, model: [("value", "New value"), ("placeholder", "Placeholder")]) { host, node, view in
            let owner = host.primaryWindow
            owner.toolbar.reconcile()
            host.reconcileText()
            let item = owner.toolbar.item(node) as? NSSearchToolbarItem
            host.setAttr(node, "label", "Notes")
            owner.toolbar.reconcile()
            try check(item?.label == "Notes" && item?.paletteLabel == "Notes", "The item of the search field kept its old label.")
            host.setAttr(node, "label", "Control label")
            owner.toolbar.reconcile()
            return item?.searchField === view && item?.label == "Control label" && view.accessibilityLabel() == "Control label"
                && view.stringValue == "New value" && view.placeholderString == "Placeholder"
        },
        toolbarSpace("toolbar-space", .space),
        toolbarSpace("toolbar-flexible-space", .flexibleSpace),
        toolbarSpace("toolbar-toggle-sidebar", .toggleSidebar),
        toolbarSpace("toolbar-sidebar-separator", .sidebarTrackingSeparator),
        toolbarSpace("toolbar-toggle-inspector", .toggleInspector),
        toolbarSpace("toolbar-inspector-separator", .inspectorTrackingSeparator),
    ]

    private static let actionNames = [
        "ui-button", "ui-checkbox", "ui-color-well", "ui-date-picker", "ui-disclosure", "ui-dropdown",
        "ui-file-button", "ui-level", "ui-link", "ui-search-field", "ui-segmented", "ui-slider",
        "ui-stepper", "ui-switch", "ui-time-picker",
    ]

    private static func detachCheck(_ host: Host, _ node: Node) throws -> () throws -> Void {
        if let view = node.view as? DrawingSurface {
            return { try check(view.host == nil && view.onShaderStatus == nil, "The drawing surface retained its host callback.") }
        }
        if let view = node.view as? DropZoneView {
            return { try check(view.host == nil, "The drop zone retained its host.") }
        }
        if let view = node.view as? RadioGroup {
            let buttons = view.buttons
            try check(!buttons.isEmpty && buttons.allSatisfy { $0.target === node.elementKind && $0.action != nil },
                      "Radio buttons did not attach their kind.")
            return {
                try check(buttons.allSatisfy { $0.target == nil && $0.action == nil },
                          "Radio buttons retained their action targets.")
            }
        }
        if node.name == "ui-text-area", let scroll = node.view as? NSScrollView,
           let editor = scroll.documentView as? NSTextView {
            try check(editor.delegate === node.elementKind, "The text area's editor did not attach its kind.")
            return {
                try check(editor.delegate == nil && host.byView[ObjectIdentifier(editor)] == nil && host.textEditing(node) == nil,
                          "The text area retained its editor's routing.")
            }
        }
        if let field = node.view as? NSTextField, let name = node.name,
           ["ui-editable-text", "ui-text-field", "ui-search-field", "ui-toolbar-search", "ui-secure-field", "ui-combo-box", "ui-token-field"].contains(name) {
            if name == "ui-editable-text" {
                try check(field.delegate === field, "The editable label did not attach its delegate.")
            } else {
                try check(field.delegate === node.elementKind, "The field did not attach its kind as delegate.")
            }
            if name == "ui-search-field" || name == "ui-toolbar-search" {
                try check(field.target === node.elementKind && field.action != nil, "The search field did not attach its action.")
            }
            return {
                try check(field.delegate == nil && field.target == nil && field.action == nil && host.textEditing(node) == nil,
                          "The text field kept a delegate, action or editing state.")
            }
        }
        if actionNames.contains(node.name ?? "") {
            let control = try require(node.view as? NSControl, "An action kind did not create a native control.")
            try check(control.target === node.elementKind && control.action != nil, "The control did not attach its kind.")
            return { try check(control.target == nil && control.action == nil, "The control retained its action target.") }
        }
        if let id = node.announcementID {
            return {
                host.announcer.setPoliteness(id, .assertive)
                host.announcer.setText(id, "Retired announcement")
                host.announcer.setSeq(id, 88)
                var posted = false
                host.announcer.endBatch { element, _, _ in posted = posted || element == id }
                try check(!posted, "The removed announcement still emitted a message.")
            }
        }
        let window = host.window(of: node) ?? host.primaryWindow
        switch node.name {
        case "ui-dock-tile":
            return { try check(host.dockTile.node == nil && host.dockTile.badge == nil, "Removal retained Dock state.") }
        case "ui-status-item":
            let button = try require(host.statusItems[node]?.place.button, "Missing the status item.")
            return { try check(host.statusItems.all.isEmpty && button.target == nil && button.action == nil, "Removal retained the status item.") }
        case "ui-alert":
            return { try check(window.alerts.ordered.isEmpty, "Removal retained an alert presentation.") }
        case "ui-sheet":
            return { try check(host.primaryWindow.sheets.ordered.isEmpty, "Removal retained a sheet presentation.") }
        case "ui-popover":
            return { try check(window.popovers.isEmpty, "Removal retained a popover presentation.") }
        case "ui-backdrop":
            return { try check(window.backdrop == nil, "Removal retained the backdrop.") }
        case "ui-status-bar":
            return { try check(window.statusBar == nil, "Removal retained the status bar.") }
        case "ui-tooltip":
            let child = try require(host.shownView(node), "Missing help target.")
            return {
                try check(child.toolTip == nil && host.tooltipTargets[ObjectIdentifier(node)] == nil,
                          "Removing a tooltip retained help on its former view.")
            }
        case "ui-shortcut":
            return { try check(!host.documentKeys.contains(node), "Removal retained the document shortcut.") }
        case "ui-edit-command", "ui-paste-files", "ui-paste-text":
            return { try check(host.editCommands.isEmpty, "Removal retained the answer to an Edit command.") }
        case "ui-context-menu":
            let child = try require(host.shownView(node), "Missing context menu target.")
            return { try check(child.menu == nil, "Removal retained a context menu on its former view.") }
        case "ui-menu-button":
            let menu = try require((node.view as? NSPopUpButton)?.menu, "Missing pull-down menu.")
            return { try check(menu.items.count == 1 && host.menuMirror.openLocal == nil, "Removal retained the items of a menu button.") }
        case "ui-menu-bar":
            return { try check(host.menuMirror.activeBar == nil, "Removal retained the active menu bar.") }
        case "ui-menu", "ui-menu-item", "ui-menu-separator":
            return { try check(host.menuMirror.item(node) == nil, "Removal retained the native menu item.") }
        case "ui-toolbar":
            return {
                window.toolbar.reconcile()
                try check(window.toolbar.node == nil && window.window.toolbar == nil, "Removal retained the toolbar.")
            }
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-search", "ui-toolbar-space", "ui-toolbar-flexible-space",
             "ui-toolbar-toggle-sidebar", "ui-toolbar-sidebar-separator", "ui-toolbar-toggle-inspector", "ui-toolbar-inspector-separator":
            return {
                host.primaryWindow.toolbar.reconcile()
                try check(host.primaryWindow.window.toolbar?.items.isEmpty == true, "Removal retained a native toolbar item.")
            }
        default: return {}
        }
    }

    private static func lateAppKitCallbacks() throws {
        weak var released: Host?
        var callbacks: [() throws -> Void] = []
        try autoreleasepool {
            let host = HostSplitTests.makeHost()
            released = host
            defer { host.retire() }
            var senders: [NSControl] = []
            for name in actionNames {
                let node = insert(host, name)
                let sender = try require(node.view as? NSControl, "\(name) did not create a native sender.")
                senders.append(sender)
                let target = try require(sender.target as? ElementHandler, "\(name) did not bind its action to the kind.")
                let action = try require(sender.action, "\(name) has no native action.")
                try check(target.host === host, "\(name)'s action target cannot route to its host.")
                callbacks.append {
                    try check(target.host == nil, "\(name)'s retired target still refers to the host.")
                    try check(sender.sendAction(action, to: target), "AppKit did not invoke \(name)'s late action.")
                }
            }
            let groupNode = insert(host, "ui-radio-group")
            host.setAttr(groupNode, "choices", ChoiceControlsTests.indexed("First", "Second"))
            let group = try require(groupNode.view as? RadioGroup, "Missing radio group.")
            let radio = try require(group.buttons.first, "Missing radio button.")
            let radioTarget = try require(radio.target as? RadioGroupKind, "Missing radio target.")
            let radioAction = try require(radio.action, "Missing radio action.")
            callbacks.append {
                try check(radio.sendAction(radioAction, to: radioTarget), "AppKit did not invoke the late radio action.")
            }

            let search = try require(insert(host, "ui-search-field").view as? NSSearchField, "Missing search field.")
            let fieldDelegate = try require(search.delegate as? TextFieldKind, "Missing search delegate.")
            callbacks.append {
                fieldDelegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
                try check(!fieldDelegate.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))),
                          "A late field delegate consumed a command.")
            }
            let area = try require(insert(host, "ui-text-area").view as? NSScrollView, "Missing text area.")
            let editor = try require(area.documentView as? NSTextView, "Missing document editor.")
            let areaDelegate = try require(editor.delegate as? TextAreaKind, "Missing text-area delegate.")
            callbacks.append {
                areaDelegate.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
                try check(editor.string.isEmpty, "A late editor notification changed the retained view.")
            }
            let tokens = try require(insert(host, "ui-token-field").view as? TokenField, "Missing token field.")
            let tokenDelegate = try require(tokens.delegate as? TokenFieldKind, "Missing token delegate.")
            callbacks.append {
                try check(tokenDelegate.tokenField(tokens, shouldAdd: [TokenText("late")], at: 0).isEmpty
                          && tokens.committed.isEmpty, "A late token delegate accepted tokens.")
            }
            host.retire()
            try check(senders.allSatisfy { $0.target == nil && $0.action == nil }
                      && radio.target == nil && radio.action == nil,
                      "Reload left a native action installed on a retired control.")
            try check(search.delegate == nil && tokens.delegate == nil && editor.delegate == nil,
                      "Reload left an editor delegate installed.")
        }
        try check(released == nil, "An AppKit target or delegate retained its retired host.")
        for call in callbacks { try call() }
    }
}
