import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum AccessibilityProbeTests {
    static let cases: [Case] = [
        Case("AccessibilityProbeTests.buttonSymbolsHaveNoDescription") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            for kind in ["ui-button", "ui-file-button"] {
                let node = Node(.element(kind))
                host.makeView(node)
                let button = try require(node.view as? NSButton, "Missing icon button.")
                for symbol in ["trash", "magnifyingglass"] {
                    host.setAttr(node, "icon", "symbol:" + symbol)
                    let icon = try require(button.image, "Missing button icon.")
                    try check((icon.accessibilityDescription ?? "").isEmpty, "AppKit supplied its own icon name.")
                }
            }
        },
        Case("AccessibilityProbeTests.symbolDescriptionSurvivesImageChanges") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let node = Node(.element("ui-image"))
            host.makeView(node)
            let image = try require(node.view as? NSImageView, "Missing symbol view.")
            host.setAttr(node, "symbol", "star")
            try check(!image.isAccessibilityElement(), "A symbol without a description needs to be ignored.")
            host.setAttr(node, "label", "Favourite")
            for symbol in ["star.fill", "heart"] {
                host.setAttr(node, "symbol", symbol)
                let cell = try require(image.cell, "Missing symbol cell.")
                let icon = try require(image.image, "Expected an SF Symbol.")
                try check((icon.accessibilityDescription ?? "").isEmpty, "A symbol must not supply another name.")
                try check(!image.isAccessibilityElement() && image.accessibilityLabel() == "Favourite", "Don't expose both the symbol and its cell.")
                let exposed = NSAccessibility.unignoredChildren(from: [image])
                try check(exposed.count == 1 && (exposed.first as AnyObject?) === cell, "Expected only the image cell.")
                let named = try AccessibilityProbe.element(image).get()
                try check(named.hasPrefix("(image \"Favourite\""), "Changing the symbol lost its role or name.")
                try check(cell.isAccessibilityElement() && cell.accessibilityLabel() == "Favourite", "The cell lost its name.")
            }
            for value in ["", nil] {
                host.setAttr(node, "label", value)
                host.setAttr(node, "symbol", "trash")
                let cell = try require(image.cell, "Missing decorative symbol cell.")
                try check(!image.isAccessibilityElement() && !cell.isAccessibilityElement(), "Decorative symbol must stay hidden.")
                try check(NSAccessibility.unignoredChildren(from: [image]).isEmpty, "The decorative image still has a child.")
                try check((image.accessibilityLabel() ?? "").isEmpty, "Decorative symbol retained its name.")
                try check((cell.accessibilityLabel() ?? "").isEmpty, "Decorative cell retained its name.")
            }
            try check(host.elementKind(for: node)?.isPaintOnly("label") == true, "A description must not trigger layout.")
        },
        Case("AccessibilityProbeTests.roles") {
            try check(AccessibilityProbe.role("AXStaticText") == "static-text", "Expected a hyphenated AppKit role.")
            try check(AccessibilityProbe.role("CustomRole") == "customrole", "A role without an AX prefix lost characters.")
            try check(AccessibilityProbe.role(nil) == "unknown", "A missing role did not fall back to unknown.")
        },
        Case("AccessibilityProbeTests.namePrecedence") {
            let element = NSAccessibilityElement()
            let caption = NSAccessibilityElement()
            caption.setAccessibilityValue("caption value")
            caption.setAccessibilityTitle("caption title")
            element.setAccessibilityTitleUIElement(caption)
            element.setAccessibilityLabel("label")
            element.setAccessibilityTitle("title")

            try check(AccessibilityProbe.name(element) == "title", "The title should take precedence.")
            element.setAccessibilityTitle("")
            try check(AccessibilityProbe.name(element) == "label", "The label should take precedence over a caption.")
            element.setAccessibilityLabel("")
            try check(AccessibilityProbe.name(element) == "caption value", "Expected the caption's value.")
            caption.setAccessibilityValue(nil)
            try check(AccessibilityProbe.name(element) == "caption title", "Expected the caption's title.")
        },
        Case("AccessibilityProbeTests.visibleControlTitles") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }

            let kinds = ["text-field", "secure-field", "search-field", "combo-box", "text-area",
                         "slider", "stepper", "level", "date-picker", "time-picker", "color-well",
                         "dropdown", "segmented", "switch", "radio-group", "progress", "spinner"]
            var commands: [UInt8] = [0]
            for (index, kind) in kinds.enumerated() {
                let wrapper = UInt32(index * 4 + 1)
                commands += AlertTests.elem("ui-labeled", wrapper, in: 0)
                commands += AlertTests.attr("placement", index == 0 ? "leading" : "above", at: wrapper)
                commands += AlertTests.elem("ui-text", wrapper + 1, in: wrapper)
                commands += AlertTests.text("Label \(kind)", wrapper + 2, in: wrapper + 1)
                commands += AlertTests.elem("ui-" + kind, wrapper + 3, in: wrapper)
                if kind == "spinner" || kind == "progress" {
                    commands += AlertTests.attr("progress", "3/8", at: wrapper + 3)
                }
            }
            host.apply(commands)
            for (index, kind) in kinds.enumerated() {
                let wrapper = UInt32(index * 4 + 1)
                let stack = try require(host.node(wrapper).view as? Stack, "Expected a label stack.")
                let rule = try require(host.node(wrapper).item?.stack, "Expected the label stack's rule.")
                if index == 0 {
                    try check(rule.vertical == false && rule.align == .baseline && rule.spacing == 8,
                              "Leading needs a horizontal first-baseline stack with 8 points between views.")
                } else {
                    try check(rule.vertical && rule.align == .start && rule.spacing == 4,
                              "Above needs a vertical leading-aligned stack with 4 points between views.")
                }
                let label = try require(host.node(wrapper + 1).view as? NSTextField, "Expected a visible text label.")
                let control = try require(host.node(wrapper + 3).controlAccessibilityView, "Expected an AppKit control.")
                try check(stack.arrangedSubviews.first === label, "The stack should draw the label first.")
                let exposed = try require(NSAccessibility.unignoredDescendant(of: control) as? NSAccessibilityProtocol,
                                          "Expected an accessible \(kind).")
                let titleElement = exposed.accessibilityTitleUIElement() as AnyObject?
                try check(titleElement === label, "The \(kind) title should refer to the visible label.")
                try check((exposed.accessibilityLabel() ?? "").isEmpty, "The \(kind) still has a separate name.")
                try check(AccessibilityProbe.name(exposed) == "Label \(kind)", "The \(kind) has the wrong accessible name.")
                try check(NSAccessibility.unignoredChildren(from: [label]).isEmpty, "The title is a separate accessibility stop.")
            }
        },
        Case("AccessibilityProbeTests.titleCycles") {
            let element = NSAccessibilityElement()
            element.setAccessibilityTitleUIElement(element)
            defer { element.setAccessibilityTitleUIElement(nil) }
            try check(AccessibilityProbe.name(element) == nil, "A self-reference should give no name.")

            let caption = NSAccessibilityElement()
            element.setAccessibilityTitleUIElement(caption)
            caption.setAccessibilityTitleUIElement(element)
            defer { caption.setAccessibilityTitleUIElement(nil) }
            try check(AccessibilityProbe.name(element) == nil, "The caption lookup should stop after one hop.")
        },
        Case("AccessibilityProbeTests.selectionAndQuotedRole") {
            let row = NSAccessibilityElement()
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.init(rawValue: ":Custom"))
            row.setAccessibilityTitle("Sample row")
            row.setAccessibilityEnabled(true)

            let unselected = try AccessibilityProbe.element(row).get()
            try check(unselected == #"(":custom" "Sample row")"#, "An unselected accessibility row should omit the flag.")
            row.setAccessibilitySelected(true)
            let selected = try AccessibilityProbe.element(row).get()
            try check(selected == #"(":custom" "Sample row" :selected #t)"#, "The selected accessibility row should report the flag.")
        },
        Case("AccessibilityProbeTests.ignoredElement") {
            let decoration = NSView()
            decoration.setAccessibilityElement(false)
            switch AccessibilityProbe.element(decoration) {
            case .success:
                try check(false, "An ignored view produced an accessibility observation.")
            case .failure(let failure):
                try check(failure.message == "element is ignored by accessibility", "Missing ignored-element diagnostic.")
            }
        },
        Case("AccessibilityProbeTests.depthLimit") {
            let node = NSAccessibilityElement()
            node.setAccessibilityChildren([node])
            defer { node.setAccessibilityChildren([]) }
            var probe = AccessibilityProbe()
            var lines: [String] = []
            do {
                try probe.append(node, to: &lines)
                try check(false, "The cyclic hierarchy did not reach the depth limit.")
            } catch AccessibilityProbe.Failure.depth {
                try check(lines.count == 256, "The probe should permit 256 levels.")
            }
        },
        Case("AccessibilityProbeTests.nodeLimit") {
            let root = NSAccessibilityElement()
            let leaf = NSAccessibilityElement()
            root.setAccessibilityChildren(Array(repeating: leaf, count: 4096))
            var probe = AccessibilityProbe()
            var lines: [String] = []
            do {
                try probe.append(root, to: &lines)
                try check(false, "The wide hierarchy did not reach the node limit.")
            } catch AccessibilityProbe.Failure.nodes {
                try check(lines.count == 4096, "The probe should permit 4096 nodes.")
            }
        },
    ]
}
