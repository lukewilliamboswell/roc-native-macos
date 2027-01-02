import AppKit
import HostCore

extension WindowHost: FocusWindow {
    var currentFocus: NSObject? { focusResponder }
    func focusOrder() -> [NSObject] {
        var order: [NSObject] = []
        for view in readKeyViews(visibleRowsOnly: false) { order.append(view) }
        return order
    }
    func canRestoreFocus(_ view: NSObject) -> Bool {
        guard let view = view as? NSView else { return false }
        return canFocus(view)
    }
    func restoreFocus(_ view: NSObject?) -> Bool {
        guard setFocus(view as? NSView) else { return false }
        ignoresHeldKey = true
        return true
    }

    func selectFocusedText() {
        switch focusResponder {
        case let field as EditableLabel where field.standalone && !field.editing: _ = field.begin()
        case let field as NSTextField: field.selectText(nil)
        case let editor as NSTextView: editor.selectAll(nil)
        default: break
        }
    }

    var focusResponder: NSView? { toolbar.focusElsewhere ?? window.focusResponder }

    /// The control associated with a Roc node can be inside a native scroll view.
    func focusView(_ node: Node) -> NSView? {
        if let list = node.view as? ListBox { return list.table }
        if let outline = node.view as? OutlineBox { return outline.table }
        if let tiles = node.view as? TilesBox { return tiles.collection }
        if let group = node.view as? RadioGroup { return group.keyboardButton }
        if node.name == "ui-text-area" { return (node.view as? NSScrollView)?.documentView }
        return node.view
    }

    private func isFocusControl(_ view: NSView) -> Bool {
        // AppKit can put the search field's own accessory on the raw
        // key-view chain. It belongs to the field's single Tab stop.
        if view is NSControl, let field = focusNode(view)?.view as? NSSearchField, field !== view { return false }
        switch view {
        case let field as EditableLabel: return field.keyboardFocusable
        case let text as NSTextField: return text.isEditable && text.isEnabled
        case let text as NSTextView: return text.isEditable && !text.isFieldEditor
        case is NSTableView, is NSCollectionView, is SplitBox: return true
        case let scroll as ScrollBox: return scroll.keyboardFocusable
        case is StopButton: return true
        case let level as InputLevelIndicator: return level.acceptsFirstResponder
        case let radio as RadioButton: return radio.acceptsFirstResponder
        case let control as NSControl: return control.isEnabled && Host.controls.contains(focusNode(view)?.name ?? "")
        default: return false
        }
    }

    func focusNode(_ view: NSView) -> Node? {
        var cursor: NSView? = view
        while let item = cursor {
            if let node = host?.byView[ObjectIdentifier(item)] { return node }
            cursor = item.superview
        }
        return nil
    }

    private func collectionRowIsVisible(_ view: NSView) -> Bool {
        var parent = view.superview
        while let item = parent {
            if let table = item as? NSTableView {
                let index = table.row(for: view)
                let visible = table.rows(in: table.visibleRect)
                if index >= 0, index < visible.location || index - visible.location >= visible.length { return false }
            }
            if let collection = item as? NSCollectionView, let tiles = collection.enclosingScrollView as? TilesBox,
               !tiles.tileContentIsVisible(view) { return false }
            parent = item.superview
        }
        return true
    }

    private func mountedFocusControl(_ view: NSView) -> Bool {
        (view.window === window || toolbar.shows(view)) && !view.isHiddenOrHasHiddenAncestor && isFocusControl(view)
            && panes?.hides(view) != true
    }

    func canFocus(_ view: NSView) -> Bool {
        // The active table editor can retain focus across a row change.
        // Its cell is still omitted from the ordinary key loop.
        let editing = (view as? EditableLabel)?.editor != nil && view.window === window && !view.isHiddenOrHasHiddenAncestor
        return (mountedFocusControl(view) || editing) && collectionRowIsVisible(view)
    }

    /// Read the raw links. nextValidKeyView also consults the system's
    /// Keyboard navigation setting, which varies between test machines.
    func keyViewLoop() -> [NSView] { readKeyViews(visibleRowsOnly: true) }

    private func readKeyViews(visibleRowsOnly: Bool) -> [NSView] {
        let (views, _) = keyLinks()
        var result: [NSView] = []
        for view in views where mountedFocusControl(view) && (!visibleRowsOnly || collectionRowIsVisible(view)) {
            result.append(view)
        }
        return result
    }

    private func focusChildren(of view: NSView) -> [NSView] {
        if let stack = view as? Stack { return stack.arrangedSubviews }
        if let split = view as? SplitBox { return split.arrangedSubviews }
        return view.subviews
    }

    private func keyLinks() -> ([NSView], repeated: NSView?) {
        func firstControl(_ view: NSView) -> NSView? {
            guard !view.isHidden else { return nil }
            if canFocus(view) { return view }
            for child in focusChildren(of: view) {
                if let first = firstControl(child) { return first }
            }
            return nil
        }
        let content = window.contentView
        let initial = window.initialFirstResponder
        let anchor = initial?.window === window ? initial : content?.nextKeyView
        var cursor = anchor ?? content.flatMap(firstControl)
        var visited: Set<ObjectIdentifier> = []
        var result: [NSView] = []
        while let view = cursor, visited.insert(ObjectIdentifier(view)).inserted {
            result.append(view)
            cursor = view.nextKeyView
        }
        return (result, cursor)
    }

    /// AppKit makes a table a single key stop even when its cells contain
    /// controls. Splice the visible cells into the native links after the
    /// table, keeping the next native view and the rest of the loop.
    private func linkListRows() {
        let (native, repeated) = keyLinks()
        var rowsByTable: [ObjectIdentifier: [NSView]] = [:]
        var rowControls: Set<ObjectIdentifier> = []
        func collect(_ view: NSView, into stops: inout [NSView]) {
            guard !view.isHidden else { return }
            if mountedFocusControl(view), rowControls.insert(ObjectIdentifier(view)).inserted {
                stops.append(view)
            }
            for child in focusChildren(of: view) { collect(child, into: &stops) }
        }
        for view in native {
            guard let scroll = view.enclosingScrollView, !scroll.isHiddenOrHasHiddenAncestor else { continue }
            let cells: [NSView]
            if let list = scroll as? ListBox, view === list.table {
                cells = list.visibleCells()
            } else if let outline = scroll as? OutlineBox, view === outline.table {
                cells = outline.visibleCells()
            } else if let tiles = scroll as? TilesBox, view === tiles.collection {
                cells = tiles.visibleCells()
            } else {
                continue
            }
            var controls: [NSView] = []
            for cell in cells { collect(cell, into: &controls) }
            if !controls.isEmpty { rowsByTable[ObjectIdentifier(view)] = controls }
        }
        guard !rowControls.isEmpty else { return }

        var linked: [NSView] = []
        for view in native where !rowControls.contains(ObjectIdentifier(view)) {
            linked.append(view)
            if let controls = rowsByTable[ObjectIdentifier(view)] {
                linked.append(contentsOf: controls)
            }
        }
        let tail = repeated.flatMap { rowControls.contains(ObjectIdentifier($0)) ? linked.first : $0 }
        for index in linked.indices {
            let view = linked[index]
            let next = index + 1 < linked.count ? linked[index + 1] : tail
            if view.nextKeyView !== next { view.nextKeyView = next }
        }
    }

    @discardableResult func setFocus(_ view: NSView?) -> Bool {
        guard attachedSheet == nil, view?.isHiddenOrHasHiddenAncestor != true else { return false }
        if let field = view as? EditableLabel, !field.standalone, let target = focusNode(field) {
            var row = target
            while let parent = row.parent {
                if let list = parent.view as? ListBox {
                    return list.window === window && list.beginEdit(target, in: row)
                }
                row = parent
            }
            return false
        }
        if let view {
            guard mountedFocusControl(view), view.window?.makeFirstResponder(view) == true, focusResponder === view else { return false }
            if let node = focusNode(view) { host?.textEditing(node)?.begin() }
            // Each enclosing scroller needs the focused rectangle, from the
            // text or row's scroller out to the page's own scroll view.
            var cursor = view
            while let scroll = cursor.enclosingScrollView, scroll !== cursor {
                if let document = scroll.documentView, document !== view {
                    document.scrollToVisible(view.convert(view.bounds, to: document))
                }
                cursor = scroll
            }
            return true
        }
        return window.makeFirstResponder(nil)
    }

    @discardableResult func focus(_ node: Node) -> Bool {
        if node.name == ToolbarDelegate.searchName { return toolbar.find() }
        guard let view = revealedFocusView(node) else { return false }
        if let field = view as? EditableLabel, field.standalone {
            guard field.window === window, field.begin() else { return false }
        } else {
            guard setFocus(view) else { return false }
        }
        keyFocus.cancelRecovery()
        return true
    }

    private func revealedFocusView(_ node: Node) -> NSView? {
        guard attachedSheet == nil, node.attrs["enabled"] != "false" else { return nil }
        var ancestor = node
        var reveal: (() -> Void)?
        while true {
            if StackKind.hides(ancestor) { return nil }
            guard ancestor !== root, let parent = ancestor.parent else { break }
            // An offscreen template row may not have views yet. Inspect
            // logical visibility all the way to the root before scrolling.
            if parent.name == "ui-split" {
                let state = parent.attrs["collapsed"]
                if state == "first" || state == "second" {
                    let first = parent.children.first(where: \.isLayoutSlot)
                    if (first === ancestor) == (state == "first") { return nil }
                }
            }
            if reveal == nil {
                let row = ancestor
                if let list = parent.view as? ListBox {
                    guard list.window === window, !list.isHiddenOrHasHiddenAncestor else { return nil }
                    reveal = { list.reveal(row, containing: node.name == "ui-editable-text" ? node : nil) }
                } else if let outline = parent.view as? OutlineBox {
                    guard outline.window === window, !outline.isHiddenOrHasHiddenAncestor else { return nil }
                    reveal = { outline.reveal(row) }
                } else if let tiles = parent.view as? TilesBox {
                    guard tiles.window === window, !tiles.isHiddenOrHasHiddenAncestor else { return nil }
                    reveal = { tiles.reveal(row) }
                }
            }
            ancestor = parent
        }
        reveal?()
        return focusView(node)
    }

    /// Resolve the native target only after layout has attached the view.
    func requestFocus(_ node: Node, _ operation: KeyFocus.Operation) {
        keyFocus.request(operation) { [weak self, weak node] in
            guard let self, let node else { return nil }
            if operation == .blur { return focusView(node) }
            return revealedFocusView(node)
        }
    }

    func focusWillChange(in subtree: NSView) {
        loopDirty = true
        keyFocus.forget(in: self) { containsFocusView($0, in: subtree) }
    }

    func captureFocus(in subtree: NSView) -> KeyFocus.Recovery? {
        keyFocus.capture(in: self) { containsFocusView($0, in: subtree) }
    }

    func resumeFocus(_ recovery: KeyFocus.Recovery) {
        loopDirty = true
        keyFocus.resume(recovery)
    }

    private func containsFocusView(_ item: NSObject, in subtree: NSView) -> Bool {
        guard let view = item as? NSView else { return false }
        return view === subtree || view.isDescendant(of: subtree)
    }

    /// Native clip layout can change during a resize without an engine turn.
    func scrollOverflowChanged() {
        if !loopDirty { focusLoopChanged() }
    }

    /// A stop of the Tab key came or went without an engine turn.
    func focusLoopChanged() {
        loopDirty = true
        host?.post { [weak self] in self?.syncFocus() }
    }

    /// Give an overflowing scroll area a key stop when its contents
    /// supply none. Read children first so a nested area can be that stop.
    private func updateScrollStops(_ view: NSView) -> Bool {
        guard !view.isHidden else { return false }
        var hasChildStop = false
        for child in focusChildren(of: view) {
            if updateScrollStops(child) { hasChildStop = true }
        }
        if let scroll = view as? ScrollBox {
            let allowed = scroll.overflows && !hasChildStop
            if scroll.keyboardFocusable && !allowed {
                keyFocus.forget(in: self) { $0 === scroll }
            }
            scroll.allowKeyboardFocus(allowed)
        }
        return hasChildStop || isFocusControl(view)
    }

    func syncFocus() {
        guard !isHidden else { return }
        if loopDirty {
            if let content = window.contentView { _ = updateScrollStops(content) }
            loopDirty = false
            // AppKit must not overwrite the spliced table-row links on later layout passes.
            if window.autorecalculatesKeyViewLoop { window.autorecalculatesKeyViewLoop = false }
            window.recalculateKeyViewLoop()
            linkListRows()
        }
        restoreAlertFocus()
        keyFocus.sync(in: self)
        landFocus()
    }

    func beginFocusSheet(opener: NSView? = nil) {
        if focusSheetCount == 0 {
            if !hovered.isEmpty {
                host?.post { [weak self] in
                    guard let self, self.hasAttachedSheet else { return }
                    self.pointerLeft()
                }
            }
            keyFocus.beginSheet(in: self, opener: opener)
        }
        focusSheetCount += 1
    }

    func endFocusSheet() {
        precondition(focusSheetCount > 0)
        focusSheetCount -= 1
        if focusSheetCount == 0 {
            keyFocus.endSheet(in: self)
            landFocus()
            hideLater()
        }
    }
}

extension NSWindow {
    /// The view that has the keyboard. For a field, that is not its editor.
    var focusResponder: NSView? {
        guard let view = firstResponder as? NSView else { return nil }
        if let text = view as? NSTextView, text.isFieldEditor { return text.delegate as? NSView }
        return view
    }
}
