import AppKit

@MainActor
enum AccessibilityProbeTests {
    static let cases: [Case] = [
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
