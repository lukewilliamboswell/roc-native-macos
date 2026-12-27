// In-process AppKit accessibility facts for spec observations.

import AppKit

@MainActor
struct AccessibilityProbe {
    enum Failure: Error {
        case ignored
        case depth
        case nodes

        var message: String {
            switch self {
            case .ignored: "element is ignored by accessibility"
            case .depth: "accessibility tree exceeds 256 levels"
            case .nodes: "accessibility tree exceeds 4096 nodes"
            }
        }
    }

    private var remaining = 4096

    static func role(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "unknown" }
        guard raw.hasPrefix("AX") else { return raw.lowercased() }
        let suffix = raw.utf8.dropFirst(2)
        var words: [UInt8] = []
        var followsLowercase = false
        for byte in suffix {
            if followsLowercase && (65...90).contains(byte) { words.append(45) }
            words.append(byte)
            followsLowercase = (97...122).contains(byte) || (48...57).contains(byte)
        }
        return words.isEmpty ? "unknown" : String(decoding: words, as: UTF8.self).lowercased()
    }

    static func name(_ element: NSAccessibilityProtocol) -> String? {
        if let title = element.accessibilityTitle(), !title.isEmpty { return title }
        if let label = element.accessibilityLabel(), !label.isEmpty { return label }
        guard let titleElement = element.accessibilityTitleUIElement() as? NSAccessibilityProtocol,
              (titleElement as AnyObject) !== (element as AnyObject) else { return nil }
        if !isSecureField(titleElement),
           let value = value(titleElement.accessibilityValue())?.text, !value.isEmpty { return value }
        return titleElement.accessibilityTitle()
    }

    private static func value(_ value: Any?, cell: NSDatePickerCell? = nil) -> (text: String, printed: String)? {
        if let cell, let date = value as? Date {
            let elements = cell.datePickerElements
            let text: String
            if elements.contains(.yearMonthDay) {
                text = PickerWire.dateText(PickerWire.day(at: date))
            } else {
                let seconds = elements == .hourMinuteSecond
                text = PickerWire.timeText(PickerWire.timeOfDay(date, includeSeconds: seconds), includeSeconds: seconds)
            }
            return (text, quote(text))
        }
        if let text = value as? String { return (text, quote(text)) }
        if let number = value as? NSNumber {
            let raw = number.stringValue
            let text = raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
            return (text, text)
        }
        return nil
    }

    private static func quote(_ text: String) -> String {
        // CR has a spec escape as well, but it is not a wire separator.
        Host.quote(text).replacingOccurrences(of: "\r", with: "\\r")
    }

    private static func isSecureField(_ element: NSAccessibilityProtocol) -> Bool {
        element is NSSecureTextField || element.accessibilitySubrole()?.rawValue == "AXSecureTextField"
    }

    private static func head(_ element: NSAccessibilityProtocol) -> String {
        let role = Self.role(element.accessibilityRole()?.rawValue)
        let bareRole = role != "more" && role != "placeholder"
            && role.utf8.allSatisfy { (97...122).contains($0) || $0 == 45 }
        var line = bareRole ? role : quote(role)
        if let name = name(element), !name.isEmpty { line += " \(quote(name))" }
        if !isSecureField(element),
           let value = value((element as? InputSlider)?.accessibilityValueDescription() ?? element.accessibilityValue(), cell: element as? NSDatePickerCell) { line += " :value \(value.printed)" }
        if let help = element.accessibilityHelp(), !help.isEmpty { line += " :help \(quote(help))" }
        if !element.isAccessibilityEnabled() { line += " :enabled #f" }
        if element.isAccessibilitySelected() { line += " :selected #t" }
        if element.isAccessibilityFocused() { line += " :focused #t" }
        if let heading = element as? NSTableHeaderCell {
            switch heading.accessibilitySortDirection() {
            case .ascending: line += " :sort ascending"
            case .descending: line += " :sort descending"
            default: break
            }
        }
        return line
    }

    /// A targeted expectation reads just the element the locator identifies.
    static func element(_ object: Any) -> Result<String, Failure> {
        guard let exposed = NSAccessibility.unignoredDescendant(of: object) as? NSAccessibilityProtocol else {
            return .failure(.ignored)
        }
        return .success("(\(head(exposed)))")
    }

    /// NSToolbarItem is the action source. AppKit exposes the visible controls
    /// as direct children of the window's accessibility toolbar, in item order.
    static func toolbarItem(_ item: NSToolbarItem, in window: NSWindow) -> Result<String, Failure> {
        guard let toolbar = window.toolbar, toolbar.isVisible, let visible = toolbar.visibleItems else {
            return .failure(.ignored)
        }
        let items = visible.filter { $0.itemIdentifier != .space && $0.itemIdentifier != .flexibleSpace }
        guard let index = items.firstIndex(where: { $0 === item }) else { return .failure(.ignored) }
        let children = (window.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
        guard let bar = children.first(where: { $0.accessibilityRole()?.rawValue == "AXToolbar" }) else {
            return .failure(.ignored)
        }
        let buttons = (bar.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
        // When items overflow AppKit appends a pop-up button for the
        // remaining commands. It has no corresponding visible item.
        let overflow = buttons.count == items.count + 1
            && buttons.last?.accessibilityRole()?.rawValue == "AXPopUpButton"
            && toolbar.items.filter { $0.itemIdentifier != .space && $0.itemIdentifier != .flexibleSpace }.count > items.count
        guard buttons.count == items.count || overflow else { return .failure(.ignored) }
        return .success("(\(head(buttons[index])))")
    }

    /// Query the real window's title and the content's AppKit hierarchy.
    static func window(_ window: NSWindow) throws -> [String] {
        let children = window.contentView?.accessibilityChildren() ?? []
        var probe = Self()
        var lines: [String] = []
        try probe.append(window, children: NSAccessibility.unignoredChildren(from: children), depth: 1, to: &lines)
        return lines
    }

    mutating func append(
        _ element: NSAccessibilityProtocol,
        children suppliedChildren: [Any]? = nil,
        depth: Int = 1,
        to lines: inout [String]
    ) throws {
        try consumeNode(depth)
        let indent = String(repeating: "  ", count: depth - 1)
        var head = Self.head(element)
        if let table = element as? NSTableView {
            // accessibilityChildren() can realize table rows. Ask only for
            // views that already exist in the visible range.
            let rows = table.numberOfRows
            let visible = table.rows(in: table.visibleRect)
            let count = visible.location < rows ? min(visible.length, rows - visible.location) : 0
            head += " :rows \(rows)"
            lines.append("\(indent)(\(head)")
            if let header = table.headerView {
                // Query the native cells in displayed order. Asking the
                // table for its children can also create offscreen rows.
                try append(header, children: table.tableColumns.map { $0.headerCell },
                           depth: depth + 1, to: &lines)
            }
            if count > 0 {
                for index in visible.location..<(visible.location + count) {
                    if let row = table.rowView(atRow: index, makeIfNecessary: false) {
                        try append(row, depth: depth + 1, to: &lines)
                    } else {
                        try consumeNode(depth + 1)
                        lines.append("\(indent)  (placeholder)")
                    }
                }
            }
            if rows > count {
                try consumeNode(depth + 1)
                lines.append("\(indent)  (more)")
            }
        } else {
            let children = Self.isSecureField(element) ? [] : suppliedChildren ?? element.accessibilityChildren() ?? []
            lines.append("\(indent)(\(head)")
            for case let child as NSAccessibilityProtocol in children {
                try append(child, depth: depth + 1, to: &lines)
            }
        }
        lines[lines.count - 1] += ")"
    }

    private mutating func consumeNode(_ depth: Int) throws {
        guard depth <= 256 else { throw Failure.depth }
        guard remaining > 0 else { throw Failure.nodes }
        remaining -= 1
    }
}
