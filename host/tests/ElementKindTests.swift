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
            Case("ElementKindTests." + fixture.name) { try exercise(fixture) }
        }
        cases.append(Case("ElementKindTests.stackKeepsReadingOrder") { try stackKeepsReadingOrder() })
        cases.append(Case("ElementKindTests.fixedChildrenGoBackToTheStack") { try fixedChildrenGoBackToTheStack() })
        cases.append(Case("ElementKindTests.stackReorderKeepsTheFieldBeingEdited") { try stackReorderKeepsTheFieldBeingEdited() })
        cases.append(Case("ElementKindTests.registryCoversUiBuilders") {
            let host = HostSplitTests.makeHost()
            let secondHost = HostSplitTests.makeHost()
            defer {
                secondHost.stop()
                host.stop()
            }
            let names = Set(fixtures.map(\.name))
            let registered = Set(host.elements.kinds.keys)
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
            try check(missing.isEmpty, "Unregistered Ui.roc names: \(missing.sorted()).")
        })
        cases.append(Case("ElementKindTests.sharedFrameAttributes") { try sharedFrameAttributes() })
        cases.append(Case("ElementKindTests.lateAppKitCallbacks") { try lateAppKitCallbacks() })
        cases.append(Case("ElementKindTests.unknownName", fatalMessage: "<ui-unregistered> is not a native element this host knows") {
            let host = HostSplitTests.makeHost()
            host.apply([0] + AlertTests.elem("ui-unregistered", 1, in: 0), layout: false)
        })
        return cases
    }()

    /// Follow the two helpers that forward a tag argument to Engine.element.
    /// Accept only a literal or the known forwarding parameter at each call.
    private static func uiNames() throws -> Set<String> {
        let source = try String(contentsOf: checkout.appendingPathComponent("platform/Ui.roc"), encoding: .utf8)
        let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: "\n")
        let tag = #/"(ui-[a-z][a-z0-9-]*)"/#
        let calls = try NSRegularExpression(pattern: #"\b(Engine\.element|wrap_labeled|labelled_field)\s*\(\s*([^,]+?)\s*,"#)
        let range = NSRange(code.startIndex..<code.endIndex, in: code)
        var names: Set<String> = []
        var forwarding: [String: Int] = [:]
        for call in calls.matches(in: code, range: range) {
            let calleeRange = try require(Range(call.range(at: 1), in: code), "Missing Ui builder name.")
            let argumentRange = try require(Range(call.range(at: 2), in: code), "Missing Ui builder tag.")
            let callee = String(code[calleeRange])
            let argument = String(code[argumentRange])
            if let match = argument.wholeMatch(of: tag) {
                names.insert(String(match.1))
            } else {
                try check((callee == "Engine.element" && argument == "tag")
                          || (callee == "wrap_labeled" && argument == "name"),
                          "Follow the first argument of \(callee)(\(argument), …) to its wire names.")
                forwarding[callee, default: 0] += 1
            }
        }
        try check(forwarding == ["Engine.element": 2, "wrap_labeled": 1], "Ui.roc's tag forwarding changed.")
        return names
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
        case "ui-status-bar": return insert(host, "ui-window")
        case "ui-menu": return insert(host, "ui-menu-bar")
        case "ui-menu-item", "ui-menu-separator":
            return insert(host, "ui-menu", in: insert(host, "ui-menu-bar"))
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space":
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

    private static let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static func fixedChildrenGoBackToTheStack() throws {
        try AlertTests.withHost { host in
            @MainActor func box(_ id: UInt32, in parent: UInt32) -> [UInt8] {
                AlertTests.elem("ui-box", id, in: parent) + AlertTests.attr("width", "fixed:40", at: id)
                    + AlertTests.attr("height", "fixed:20", at: id)
            }
            // Children of a fixed size are placed by frame.
            host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem("ui-vstack", 2, in: 1)
                       + box(3, in: 2) + box(4, in: 2))
            let outer = try require(host.node(1).view as? NSStackView, "Missing outer stack.")
            let inner = try require(host.node(2).view as? NSStackView, "Missing inner stack.")
            try check(inner.arrangedSubviews.isEmpty && inner.subviews.count == 2, "The boxes were not placed by frame.")
            // A child without a fixed size hands them back.
            host.apply([0] + AlertTests.elem("ui-text", 5, in: 2) + AlertTests.text("Name", 6, in: 5))
            let views = [3, 4, 5].map { host.node($0).view }
            try check(inner.arrangedSubviews.elementsEqual(views, by: { $0 === $1 }), "The stack does not arrange its children.")
            host.apply([0] + AlertTests.remove(5))
            try check(inner.arrangedSubviews.isEmpty && inner.subviews.count == 2, "The boxes were not placed by frame again.")
            // An empty stack has no size to be placed by, so its parent arranges it.
            host.apply([0] + AlertTests.remove(3) + AlertTests.remove(4))
            try check(inner.subviews.isEmpty && outer.arrangedSubviews == [inner], "The outer stack does not arrange the empty one.")
        }
    }

    /// VoiceOver reads subviews in order, so a view that arrives or moves
    /// later must take its place among them, in both kinds of stack.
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
            try check(view.framed == fixed, "The stack placed its children the other way.")
            for order in [[0, 1, 2], [0, 2], [0, 1, 2], [2, 0, 1]] {
                for node in nodes { node.detach() }
                for index in order { stack.append(nodes[index]) }
                host.refresh(stack)
                try check(view.subviews == order.compactMap { nodes[$0].view },
                          "VoiceOver would not read the children in the order \(order).")
            }
        }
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

    private static func exercise(_ fixture: Fixture) throws {
        let assetPath: String?
        switch fixture.name {
        case "ui-asset-image": assetPath = "examples/counter/assets"
        case "ui-text", "ui-status-text": assetPath = "tests/apps/windows/assets"
        default: assetPath = nil
        }
        // Asset lookup is fixed at process startup. Set it for these cases
        // alone so the main test process never caches their asset directories.
        if let assetPath {
            let assets = checkout.appendingPathComponent(assetPath).path
            if Settings.current.assetsDir != assets {
                let child = try ChildRun.run(["ROC_ASSETS=\(assets)", CommandLine.arguments[0], "--case",
                                              "ElementKindTests." + fixture.name], executable: URL(fileURLWithPath: "/usr/bin/env"))
                try check(!child.timedOut && child.reason == .exit && child.status == 0,
                          "Asset fixture \(fixture.name) did not finish successfully (status \(child.status)).\n\(child.errorText)")
                return
            }
        }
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
        let view = try require(node.view, "Missing button.")
        host.primaryWindow.relayout = false
        host.setAttr(node, "width", "fixed:123")
        try check(host.primaryWindow.relayout, "A fixed width must request layout.")
        host.setAttr(node, "height", "fixed:37")
        host.setAttr(node, "squeeze", "resist")
        let id = ObjectIdentifier(view)
        try check(host.constraints[id]?["width-exact"]?.constant == 123
                  && host.constraints[id]?["height-exact"]?.constant == 37
                  && view.contentCompressionResistancePriority(for: .horizontal).rawValue == 999,
                  "Shared frame attributes did not reach the view.")
        host.setAttr(node, "width", nil)
        host.setAttr(node, "height", nil)
        host.setAttr(node, "squeeze", nil)
        try check(host.constraints[id]?["width-exact"] == nil && host.constraints[id]?["height-exact"] == nil
                  && view.contentCompressionResistancePriority(for: .horizontal) == node.natural?.resist,
                  "Removing frame props did not restore the view's defaults.")
    }

    private static let stackLayout: Words = [("spacing", "19"), ("padding", "1 2 3 4"), ("align", "center"),
                                              ("distribution", "fill-equally")]

    private static func stack(_ name: String, _ orientation: NSUserInterfaceLayoutOrientation, model: Words = []) -> Fixture {
        Fixture(name, Stack.self, layout: stackLayout, model: model) { host, node, view in
            let child = text(host, "Stack child", in: node)
            host.refresh(node)
            return view.orientation == orientation && view.spacing == 19 && view.edgeInsets.left == 2
                && view.distribution == .fillEqually && view.arrangedSubviews.first === child.view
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
        Fixture("wrap", Flow.self, layout: [("align", "trailing"), ("spacing-x", "14"), ("spacing-y", "15"), ("padding", "1 2 3 4")]) { _, _, view in
            guard case .wrap(.trailing) = view.metrics.mode else { return false }
            return view.metrics.spacingX == 14 && view.metrics.spacingY == 15 && view.metrics.padding.leading == 2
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
            return view.numberOfRows == 1 && view.nativeGrid.numberOfColumns == 2
                && view.nativeGrid.rowSpacing == 17 && view.nativeGrid.columnSpacing == 18
        },
        Fixture("form-row") { host, node in
            _ = text(host, "Cell", in: node)
            let parent = try require(node.parent, "Missing form grid.")
            host.refresh(parent)
            return (parent.view as? GridBox)?.numberOfRows == 1
        },
        Fixture("box", Surface.self, layout: [("padding", "1 2 3 4")],
                paint: [("fill", "blue"), ("border", "line:2:red"), ("radius", "17")]) { host, node, view in
            let child = text(host, "Boxed", in: node)
            host.refresh(node)
            return view.fill == .systemBlue && view.radius == 17 && view.insets == [1, 2, 3, 4] && view.child === child.view
        },
        Fixture("group-box", GroupBox.self, layout: [("title", "Group"), ("padding", "1 2 3 4")]) { _, _, view in
            view.title == "Group" && view.insets == [1, 2, 3, 4]
        },
        Fixture("overlay", Overlay.self, layout: [("horizontal", "trailing"), ("vertical", "bottom"), ("padding", "1 2 3 4")]) { host, node, view in
            let back = text(host, "Back", in: node)
            let front = text(host, "Front", in: node)
            host.refresh(node)
            return view.back === back.view && view.front === front.view
        },
        Fixture("split", SplitBox.self, layout: [("axis", "stacked"), ("divider", "thick"), ("opening-primary", "140"),
                                                ("min-primary", "60"), ("min-secondary", "70"), ("remember", "forget"),
                                                ("collapsed", "second")]) { _, _, view in
            !view.isVertical && view.dividerStyle == .thick && view.openingPrimary == 140 && view.minPrimary == 60
                && view.minSecondary == 70 && view.wants == .second
        },
        Fixture("scroll", ScrollBox.self, layout: [("axis", "both"), ("spacing", "17"), ("padding", "1 2 3 4"),
                                                  ("opening-width", "130"), ("opening-height", "90")]) { _, _, view in
            view.axis == .both && view.hasHorizontalScroller && view.hasVerticalScroller && view.stack.spacing == 17
        },
        Fixture("list", ListBox.self,
                layout: [("columns", "one"), ("column-order", "fixed"), ("remember", "forget"), ("style", "plain"),
                         ("stripes", "striped"), ("section-headers", "scrolling"), ("opening-height", "91"),
                         ("window-start", "0"), ("view-rows", "3")],
                paint: [("label", "List"), ("selection", "many"), ("sort", "none")]) { host, node, view in
            host.refresh(node)
            return view.table.style == .plain && view.table.usesAlternatingRowBackgroundColors
                && view.table.allowsMultipleSelection && view.table.accessibilityLabel() == "List"
        },
        Fixture("outline", OutlineBox.self, layout: [("columns", "one"), ("style", "plain"), ("opening-height", "91")],
                paint: [("label", "Outline")]) { host, node, view in
            host.refresh(node)
            return view.table.style == .plain && view.table.accessibilityLabel() == "Outline"
        },
        Fixture("tiles", TilesBox.self, layout: [("opening-height", "91"), ("window-start", "0"), ("view-rows", "3")],
                paint: [("label", "Tiles")],
                model: [("tile-size", "80 48"), ("spacing", "10"), ("line-spacing", "11"), ("padding", "1 2 3 4")]) { host, node, view in
            host.refresh(node)
            let layout = view.collection.collectionViewLayout as? NSCollectionViewFlowLayout
            return layout?.itemSize == NSSize(width: 80, height: 48) && layout?.minimumLineSpacing == 11
                && view.collection.accessibilityLabel() == "Tiles"
        },
        Fixture("divider", NSBox.self) { _, _, view in view.boxType == .separator },
        Fixture("spacer", NSView.self) { _, _, view in
            view.contentHuggingPriority(for: .horizontal).rawValue == 1 && view.contentHuggingPriority(for: .vertical).rawValue == 1
        },
    ]

    private static let textLayout: Words = [("text-style", "headline"), ("font-size", "21"),
                                             ("weight", "semibold"), ("design", "monospaced"),
                                             ("overflow", "wrap"), ("text-align", "center")]
    private static let packagedFont: Words = [("font", "regular\nfonts/IBMPlexMono-Regular.otf\nIBM Plex Mono")]

    private static let textAndImages: [Fixture] = [
        Fixture("text", Label.self, layout: textLayout + packagedFont, paint: [("color", "red")]) { host, node, view in
            let child = Node(.text)
            child.text = "Label from a child"
            node.append(child)
            host.refresh(node)
            return view.wraps && view.alignment == .center && view.textColor == .systemRed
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
                paint: [("color", "red")]) { _, _, view in
            view.locked && !view.isEnabled && view.stringValue == "Editable name" && view.textColor == .systemRed
        },
        Fixture("image", NSImageView.self, layout: [("symbol", "star"), ("text-style", "headline"), ("scale", "large")],
                paint: [("color", "red"), ("label", "Favorite")]) { _, _, view in
            view.image != nil && view.symbolConfiguration != nil && view.contentTintColor == .systemRed
                && view.cell?.accessibilityLabel() == "Favorite"
        },
        Fixture("asset-image", Picture.self, layout: [("asset", "icon.png"), ("scaling", "stretch")],
                paint: [("label", "App icon")]) { _, _, view in
            view.name == "icon.png" && view.image != nil && view.scaling == "stretch" && view.accessibilityLabel() == "App icon"
        },
        Fixture("surface", DrawingSurface.self,
                layout: [("shader-warp", ""), ("shader-composite", ""), ("shader-params", "")],
                paint: [("scene", "fill blue rect 0 0 14 16"), ("space", "fit 100 120"), ("background", "window-background"),
                        ("pacing", "on-demand"), ("trail", "trail 100 1 0 0 0"), ("reset", "1"),
                        ("label", "Drawing"), ("details", "One rectangle"), ("regions", "")]) { host, _, view in
            view.host === host && view.onShaderStatus != nil && view.label == "Drawing" && !view.displayPaced
        },
    ]

    private static let controlLayout: Words = [("size", "small"), ("enabled", "false")]
    private static let controlLabel: Words = [("label", "Control label")]
    private static let buttonLayout: Words = [("title", "Send"), ("bezel", "borderless"), ("role", "normal"),
                                               ("submit", ""), ("icon", "symbol:star"), ("title-display", "visible")]
    private static let buttons: [Fixture] = [
        Fixture("button", InputButton.self, layout: buttonLayout + controlLayout) { _, _, view in
            view.title == "Send" && view.image != nil && view.keyEquivalent == "\r" && !view.isBordered
                && view.controlSize == .small && !view.isEnabled
        },
        Fixture("checkbox", InputButton.self, layout: [("title", "Options"), ("title-display", "visible"), ("checked", "mixed")] + controlLayout) { _, _, view in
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
                paint: [("fill", "teal"), ("radius", "15"), ("border", "dashed:2:teal")]) { host, node, view in
            let child = text(host, "Drop files here", in: node)
            host.refresh(node)
            return view.host === host && view.child === child.view && view.radius == 15 && view.insets == [1, 2, 3, 4]
        },
        Fixture("switch", NSSwitch.self, layout: [("checked", "true")] + controlLayout, paint: controlLabel) { _, _, view in
            view.state == .on && view.accessibilityLabel() == "Control label" && !view.isEnabled
        },
        Fixture("disclosure", NSButton.self, layout: [("checked", "true")] + controlLayout, paint: controlLabel) { _, _, view in
            view.state == .on && view.accessibilityLabel() == "Control label"
        },
    ]

    private static let fieldLayout: Words = textLayout + [("value", "New value"), ("placeholder", "Placeholder"), ("bezel", "rounded")]
        + controlLayout
    private static let fieldPaint: Words = controlLabel + [("color", "red"), ("selection", "0,2")]

    private static func field<V: NSTextField>(_ name: String, _ type: V.Type, extra: Words = [],
                                               verify: @escaping (V) -> Bool = { _ in true }) -> Fixture {
        Fixture(name, type, layout: fieldLayout + extra, paint: fieldPaint) { host, node, view in
            host.reconcileText()
            return view.stringValue == "New value" && view.placeholderString == "Placeholder"
                && view.bezelStyle == .roundedBezel && view.textColor == .systemRed
                && view.accessibilityLabel() == "Control label" && !view.isEnabled && verify(view)
        }
    }

    private static let fields: [Fixture] = [
        field("text-field", NSTextField.self) { type(of: $0) == NSTextField.self },
        field("secure-field", NSSecureTextField.self),
        field("search-field", NSSearchField.self) { $0.sendsWholeSearchString },
        field("combo-box", NSComboBox.self, extra: [("suggestions", "First\nSecond")]) {
            $0.objectValues as? [String] == ["First", "Second"]
        },
        Fixture("text-area", NSScrollView.self, layout: [("value", "First line\nSecond line"), ("design", "monospaced")],
                paint: controlLabel) { host, _, view in
            host.reconcileText()
            let editor = view.documentView as? NSTextView
            return editor?.string == "First line\nSecond line" && editor?.isRichText == false
                && editor?.accessibilityLabel() == "Control label"
        },
        Fixture("token-field", TokenField.self, layout: [("placeholder", "Add tags"), ("tokens", "Blue\nGreen")] + controlLayout,
                paint: controlLabel, model: [("completions", "Brown\nBlack")]) { _, _, view in
            view.committed == ["Blue", "Green"] && view.placeholderString == "Add tags" && !view.isEnabled
                && view.accessibilityLabel() == "Control label"
        },
    ]

    private static let choiceLayout: Words = [("choices", "First\nSecond"), ("value", "1")] + controlLayout
    private static let numberLayout: Words = [("min", "2"), ("max", "18")] + controlLayout
    private static let progressPaint: Words = [("progress", "3/8")] + controlLabel

    private static func progress(_ name: String, _ style: NSProgressIndicator.Style) -> Fixture {
        Fixture(name, ProgressIndicator.self, layout: [("size", "small")], paint: progressPaint) { _, _, view in
            view.style == style && view.doubleValue == 3 && view.maxValue == 8 && view.controlSize == .small
                && view.accessibilityLabel() == "Control label"
        }
    }

    private static let choices: [Fixture] = [
        Fixture("dropdown", NSPopUpButton.self, layout: choiceLayout, paint: controlLabel) { _, _, view in
            view.itemTitles == ["First", "Second"] && view.indexOfSelectedItem == 1 && view.controlSize == .small
                && view.accessibilityLabel() == "Control label" && !view.isEnabled
        },
        Fixture("segmented", NSSegmentedControl.self, layout: choiceLayout, paint: controlLabel) { _, _, view in
            view.segmentCount == 2 && view.label(forSegment: 1) == "Second" && view.selectedSegment == 1 && !view.isEnabled
        },
        Fixture("radio-group", RadioGroup.self, layout: choiceLayout + [("direction", "horizontal")], paint: controlLabel) { _, _, view in
            view.orientation == .horizontal && view.buttons.map(\.title) == ["First", "Second"]
                && view.selectedButton === view.buttons.last && view.buttons.allSatisfy { !$0.isEnabled }
        },
        Fixture("slider", InputSlider.self, layout: numberLayout + [("value", "12")], paint: controlLabel) { _, _, view in
            view.minValue == 2 && view.maxValue == 18 && view.doubleValue == 12 && !view.isEnabled
        },
        Fixture("stepper", InputStepper.self, layout: numberLayout + [("step", "3"), ("ends", "wraps")],
                paint: controlLabel + [("value", "12")]) { _, _, view in
            view.number.value == 12 && view.step == 3 && view.wraps && !view.isEnabled
        },
        Fixture("level", InputLevelIndicator.self, layout: numberLayout + [("warning", "13"), ("critical", "16"),
                                                                           ("editable", "true"), ("style", "discrete")],
                paint: controlLabel + [("value", "12")]) { _, _, view in
            view.number.value == 12 && view.warningValue == 11 && view.criticalValue == 14
                && view.levelIndicatorStyle == .discreteCapacity && view.isEditable
        },
        Fixture("date-picker", CivilPicker.self,
                layout: [("min", "2024-02-28"), ("max", "2024-03-02"), ("value", "2024-02-29"), ("style", "field")] + controlLayout,
                paint: controlLabel) { _, _, view in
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
        Fixture("status-bar", StatusBarView.self) { host, node, view in
            let child = text(host, "Ready", in: node)
            host.refresh(node)
            return host.primaryWindow.statusBar === node && node.layoutName == nil
                && child.view?.isDescendant(of: view) == true
        },
        Fixture("sheet", Stack.self, layout: stackLayout, model: [("label", "Change title")]) { host, node, view in
            let child = text(host, "Sheet body", in: node)
            host.refresh(node)
            return host.primaryWindow.sheets.ordered.first?.node === node && node.sheetWindow?.root === node
                && host.shownView(node) == nil && view.arrangedSubviews.first === child.view && view.spacing == 19
        },
        Fixture("alert", model: [("style", "critical"), ("detail", "This action removes the file.")]) { host, node in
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
            return alerts.choose(entry, button: node) && alerts.dispatchAnswer(parent, id: entry.id) === node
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
        Fixture("popover", layout: [("presentation", "presented")], model: [("label", "Details"), ("edge", "trailing")]) { host, node in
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
            return view.isHidden && host.documentKeys.contains { $0 === node }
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
        Fixture("menu-bar") { host, node in host.menuMirror.activeBar === node },
        Fixture("menu", model: [("title", "Testing"), ("slot", "file")]) { host, node in
            let native = host.menuMirror.item(node)
            return native?.title == "Testing" && native?.submenu?.title == "Testing"
        },
        Fixture("menu-item", model: commandWords + [("checked", "true"), ("keymap-down", "pa----P1:q")]) { host, node in
            let item = host.menuMirror.item(node)
            return item?.title == "Run" && item?.state == .on && item?.isEnabled == false
                && item?.image != nil && item?.keyEquivalent == "q"
        },
        Fixture("menu-separator") { host, node in host.menuMirror.item(node)?.isSeparatorItem == true },
        Fixture("toolbar", model: [("style", "expanded"), ("display", "icon-and-label")]) { host, node in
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
        toolbarSpace("toolbar-space", .space),
        toolbarSpace("toolbar-flexible-space", .flexibleSpace),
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
           ["ui-editable-text", "ui-text-field", "ui-search-field", "ui-secure-field", "ui-combo-box", "ui-token-field"].contains(name) {
            if name == "ui-editable-text" {
                try check(field.delegate === field, "The editable label did not attach its delegate.")
            } else {
                try check(field.delegate === node.elementKind, "The field did not attach its kind as delegate.")
            }
            if name == "ui-search-field" {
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
        case "ui-alert":
            return { try check(window.alerts.ordered.isEmpty, "Removal retained an alert presentation.") }
        case "ui-sheet":
            return { try check(host.primaryWindow.sheets.ordered.isEmpty, "Removal retained a sheet presentation.") }
        case "ui-popover":
            return { try check(window.popovers.isEmpty, "Removal retained a popover presentation.") }
        case "ui-status-bar":
            return { try check(window.statusBar == nil, "Removal retained the status bar.") }
        case "ui-tooltip":
            let child = try require(host.shownView(node), "Missing help target.")
            return {
                try check(child.toolTip == nil && host.tooltipTargets[ObjectIdentifier(node)] == nil,
                          "Removing a tooltip retained help on its former view.")
            }
        case "ui-shortcut":
            return { try check(!host.documentKeys.contains { $0 === node }, "Removal retained the document shortcut.") }
        case "ui-menu-bar":
            return { try check(host.menuMirror.activeBar == nil, "Removal retained the active menu bar.") }
        case "ui-menu", "ui-menu-item", "ui-menu-separator":
            return { try check(host.menuMirror.item(node) == nil, "Removal retained the native menu item.") }
        case "ui-toolbar":
            return {
                window.toolbar.reconcile()
                try check(window.toolbar.node == nil && window.window.toolbar == nil, "Removal retained the toolbar.")
            }
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space":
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
            host.setAttr(groupNode, "choices", "First\nSecond")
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
