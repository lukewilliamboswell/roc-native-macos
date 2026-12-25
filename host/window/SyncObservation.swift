/// Mutation counts for one window, accumulated until its next sync.
struct SyncChanges {
    private(set) var turns = 0
    private(set) var bytes = 0
    private(set) var mount = false
    private(set) var changed = 0
    private(set) var structure = 0
    private(set) var removed = 0
    private(set) var paths: [String] = []
    private var written = Set<ObjectIdentifier>()
    private var rearranged = Set<ObjectIdentifier>()

    mutating func addBatch(bytes: Int, mount: Bool) {
        turns += 1
        self.bytes += bytes
        self.mount = self.mount || mount
    }

    @MainActor
    mutating func write(_ node: Node) {
        if written.insert(ObjectIdentifier(node)).inserted {
            changed += 1
            addPath(to: node)
        }
    }

    @MainActor
    mutating func changeChildren(of node: Node) {
        if rearranged.insert(ObjectIdentifier(node)).inserted {
            structure += 1
            addPath(to: node)
        }
    }

    mutating func remove(_ node: Node) {
        // Its identity can be reused before a later batch in this sync.
        let id = ObjectIdentifier(node)
        written.remove(id)
        rearranged.remove(id)
        removed += 1
    }

    @MainActor
    mutating func addPath(to node: Node) {
        guard paths.count < 8, let path = Self.path(to: node) else { return }
        if !paths.contains(path) { paths.append(path) }
    }

    @MainActor
    static func path(to node: Node) -> String? {
        var names: [String] = []
        var cursor: Node? = node
        while let current = cursor {
            if let name = current.name {
                guard isElementName(name) else { return nil }
                names.append(name)
            }
            cursor = current.parent
        }
        var path = ""
        while let name = names.popLast() {
            if !path.isEmpty { path += "/" }
            path += name
        }
        return path.isEmpty ? nil : path
    }

    // Only element names from platform/Ui.roc can enter a capture.
    private static func isElementName(_ name: String) -> Bool {
        switch name {
        case "ui-alert", "ui-alert-button", "ui-announce", "ui-asset-image", "ui-backdrop", "ui-box", "ui-button", "ui-checkbox", "ui-color-well", "ui-context-menu",
             "ui-date-picker", "ui-disclosure", "ui-divider", "ui-dock-tile",
             "ui-drag-source", "ui-drop-zone", "ui-dropdown", "ui-edit-command", "ui-editable-text", "ui-file-button", "ui-file-image", "ui-font", "ui-form", "ui-form-grid", "ui-form-row", "ui-grid", "ui-hover",
             "ui-group-box", "ui-hstack", "ui-image", "ui-labeled", "ui-level", "ui-link", "ui-list", "ui-list-question", "ui-outline", "ui-outline-row",
             "ui-menu-button", "ui-menu-bar", "ui-menu", "ui-menu-item", "ui-menu-separator", "ui-overlay", "ui-pane", "ui-panes", "ui-paste-files", "ui-paste-text", "ui-popover", "ui-popover-anchor",
             "ui-progress", "ui-radio-group", "ui-row", "ui-tiles", "ui-tile",
             "ui-scroll", "ui-segmented", "ui-sheet", "ui-shortcut", "ui-slider", "ui-spacer", "ui-spinner", "ui-split", "ui-status-bar", "ui-status-item", "ui-status-text", "ui-stepper",
             "ui-surface", "ui-switch", "ui-text", "ui-text-area", "ui-text-field", "ui-time-picker", "ui-tooltip", "ui-vstack",
             "ui-toolbar", "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space", "ui-toolbar-search",
             "ui-toolbar-toggle-sidebar", "ui-toolbar-sidebar-separator", "ui-toolbar-toggle-inspector", "ui-toolbar-inspector-separator",
             "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-token-field", "ui-window", "ui-windows", "ui-wrap":
            return true
        default:
            return false
        }
    }
}
