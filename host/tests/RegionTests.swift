import AppKit
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum RegionTests {
    private static let sample = "a\tFirst\t=10\t10 20 30 15"
    private static let second = "b\tSecond\t\t40 35 0 10"

    static let cases: [Case] = [
        Case("RegionTests.allBatchOrders") { try allBatchOrders() },
        Case("RegionTests.identityAndNotifications") { try identityAndNotifications() },
        Case("RegionTests.regionLabelAndArea") { try regionLabelAndArea() },
        Case("RegionTests.screenFramesFollowSpaceAndSize") { try screenFramesFollowSpaceAndSize() },
        Case("RegionTests.detailsWithTooltip") { try detailsWithTooltip() },
        Case("RegionTests.textEscapingAndByteKeys") { try textEscapingAndByteKeys() },
        Case("RegionTests.regionLimit") { try regionLimit() },
        Case("RegionTests.tooManyRegions", fatalMessage: "surface has 1025 regions, at most 1024 are supported") {
            invalid(wire: manyRegions(1025))
        },
        Case("RegionTests.duplicateKey", fatalMessage: "duplicate surface region key a") {
            invalid(wire: sample + "\n" + sample)
        },
        Case("RegionTests.emptyKey", fatalMessage: "surface region key is empty") {
            invalid(wire: "\tFirst\t=10\t0 0 1 1")
        },
        Case("RegionTests.decorativeRegions", fatalMessage: "decorative surface cannot declare regions") {
            invalid(wire: sample, label: "")
        },
        Case("RegionTests.negativeWidth", fatalMessage: "region a has invalid area (0.0, 0.0, -1.0, 1.0)") {
            invalid(area: "0 0 -1 1")
        },
        Case("RegionTests.negativeHeight", fatalMessage: "region a has invalid area (0.0, 0.0, 1.0, -1.0)") {
            invalid(area: "0 0 1 -1")
        },
        Case("RegionTests.notANumber", fatalMessage: "region a has invalid area (nan, 0.0, 1.0, 1.0)") {
            invalid(area: "NaN 0 1 1")
        },
        Case("RegionTests.infiniteOrigin", fatalMessage: "region a has invalid area (0.0, inf, 1.0, 1.0)") {
            invalid(area: "0 Inf 1 1")
        },
        Case("RegionTests.infiniteHeight", fatalMessage: "region a has invalid area (0.0, 0.0, 1.0, inf)") {
            invalid(area: "0 0 1 Inf")
        },
    ]

    private static func allBatchOrders() throws {
        // All 24 permutations include regions before the surface's label
        // and before its fitted coordinate space.
        let attrs = [attr("regions", sample), attr("label", "Plot"), attr("space", "fit 0 0 100 100"), attr("details", "Total 10")]
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        for first in attrs.indices {
            for second in attrs.indices where second != first {
                for third in attrs.indices where third != first && third != second {
                    let last = try require(attrs.indices.first { ![first, second, third].contains($0) },
                                           "The permutation needs a fourth attribute.")
                    host.apply(mount + [first, second, third, last].flatMap { attrs[$0] })
                    let view = try surface(host)
                    let child = try require(children(view).first, "The surface's child was not mounted.")
                    let fact = try AccessibilityProbe.element(view).get()
                    try check(fact == #"(group "Plot" :help "Total 10" :enabled #f)"#, "Unexpected native plot. \(fact)")
                    try checkFrame(child, in: view, local: NSRect(x: 60, y: 20, width: 30, height: 15))
                    host.apply([0] + AlertTests.remove(1))
                }
            }
        }
    }

    private static func identityAndNotifications() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply(mount + attr("label", "Plot") + attr("regions", sample + "\n" + second))
        let view = try surface(host)
        let original = children(view)
        try check(original.count == 2, "Both regions should be exposed.")
        try check(original.allSatisfy {
            !$0.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                && !$0.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.setAccessibilityValue(_:)))
        }, "A region's accessibility value must be read-only and the region must have no actions.")
        try check(host.primaryWindow.form(host.node(1)).0.contains(":regions 2"), "The surface dump needs its region count.")
        try check(host.locate("surface", "Plot", in: host.root).nodes.first === host.node(1), "The surface locator lost the plot.")
        let posted = view.accessibilityLayoutPosts
        var notifications: Int { view.accessibilityLayoutPosts - posted }

        let changed = "a\tFirst\t=14\t10 20 30 15"
        host.apply([0] + attr("regions", changed + "\n" + second) + attr("details", "Total 14"))
        let updated = children(view)
        try check(updated.count == 2 && updated[0] === original[0] && updated[1] === original[1],
                  "Updating the value should keep both native objects.")
        try check(notifications == 0, "A value or help update should leave layout alone.")
        try check((updated[0].accessibilityValue() as? String) == "14" && updated[1].accessibilityValue() == nil,
                  "Region values did not reach AppKit.")
        let tree = try AccessibilityProbe.window(host.primaryWindow.window).joined(separator: "\n")
        let first = try require(tree.range(of: #"(image "First" :value "14")"#), "The changed value is missing from the tree. \(tree)")
        let secondIndex = try require(tree.range(of: #"(image "Second")"#), "The unvalued region is missing from the tree. \(tree)")
        try check(tree.contains(#"(group "Plot" :help "Total 14""#) && first.lowerBound < secondIndex.lowerBound,
                  "The native tree should contain the live help and ordered images. \(tree)")

        let moved = "a\tJanuary\t=\t12 20 30 15"
        host.apply(commandBatch(attr("regions", second + "\n" + moved), attr("label", "Quarter"), attr("space", "fit 0 0 200 100")))
        let reordered = children(view)
        try check(reordered.count == 2 && reordered[0] === original[1] && reordered[1] === original[0],
                  "Reordering children must preserve identities.")
        try check(notifications == 1 && reordered[1].accessibilityLabel() == "January",
                  "Three layout changes in one batch should post one notification.")
        try check((reordered[1].accessibilityValue() as? String) == "", "An empty value must still be present.")
        host.apply([0] + attr("regions", moved))
        try check(children(view).count == 1 && children(view).first === original[0] && original[1].accessibilityParent() == nil,
                  "A removed key should leave the native tree and drop its parent.")
        try check(notifications == 2, "Removing one child must post one notification.")

        host.apply([0] + attr("regions", "") + attr("details", ""))
        let image = try AccessibilityProbe.element(view).get()
        try check(image == #"(image "Quarter" :enabled #f)"# && children(view).isEmpty,
                  "Clearing the regions and details should leave a plain image. \(image)")
        try check(notifications == 3, "Changing from a group to an image should post once.")

        host.apply([0] + attr("regions", moved) + attr("label", "Restored"))
        host.apply([0] + attr("label", "") + attr("regions", ""))
        let decorativeTree = try AccessibilityProbe.window(host.primaryWindow.window).joined(separator: "\n")
        try check(notifications == 5 && !view.isAccessibilityElement() && children(view).isEmpty,
                  "Making a previously described group decorative must clear its children and notify once.")
        try check(!decorativeTree.contains("Restored") && !decorativeTree.contains("January") && !decorativeTree.contains("(image"),
                  "A decorative surface was exposed in the native tree. \(decorativeTree)")
        try check(host.locate("surface", "", in: host.root).nodes.first === host.node(1),
                  "Pixel probes need a locator for a decorative surface.")
        try check(host.primaryWindow.form(host.node(1)).0.hasPrefix(#"surface """#),
                  "The decorative surface dump should use its empty label.")
    }

    private static func regionLabelAndArea() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply(mount + attr("label", "Plot") + attr("regions", sample))
        let view = try surface(host)
        let original = children(view).first
        let posted = view.accessibilityLayoutPosts
        var notifications: Int { view.accessibilityLayoutPosts - posted }

        let renamed = "a\tJanuary\t=10\t10 20 30 15"
        host.apply([0] + attr("regions", renamed))
        try check(notifications == 1 && original?.accessibilityLabel() == "January",
                  "Renaming just one region should update its existing element and post once.")
        host.apply([0] + attr("regions", renamed))
        try check(notifications == 1, "Repeating a region description should be silent.")
        host.apply([0] + attr("regions", "a\tJanuary\t=10\t11 20 30 15"))
        try check(notifications == 2 && children(view).first === original,
                  "Changing just the area should post once and keep the same native element.")
    }

    private static func screenFramesFollowSpaceAndSize() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply(mount + attr("label", "Plot") + attr("regions", sample + "\n" + second))
        let view = try surface(host)
        try check(view.isFlipped && view.bounds.size == NSSize(width: 200, height: 100), "The test needs a flipped 200 by 100 view. \(view.bounds)")
        let parts = children(view)
        try check(parts.count == 2, "The test needs two native regions.")
        try checkFrame(parts[0], in: view, local: NSRect(x: 10, y: 20, width: 30, height: 15))
        try checkFrame(parts[1], in: view, local: NSRect(x: 40, y: 35, width: 0, height: 10))

        let posted = view.accessibilityLayoutPosts
        var notifications: Int { view.accessibilityLayoutPosts - posted }
        host.apply([0] + attr("space", "fit 0 0 100 100"))
        try check(notifications == 1, "A new space that moves the parts should post once.")
        try checkFrame(parts[0], in: view, local: NSRect(x: 60, y: 20, width: 30, height: 15))
        try checkFrame(parts[1], in: view, local: NSRect(x: 90, y: 35, width: 0, height: 10))
        host.apply([0] + attr("height", "fixed:160"))
        try check(notifications == 1, "Resizing alone should leave the region list in place.")
        try check(view.bounds.size == NSSize(width: 200, height: 160), "The surface did not resize. \(view.bounds)")
        try checkFrame(parts[0], in: view, local: NSRect(x: 36, y: 32, width: 48, height: 24))
        try checkFrame(parts[1], in: view, local: NSRect(x: 84, y: 56, width: 0, height: 16))

        let window = host.primaryWindow.window
        let origin = window.frame.origin
        window.setFrameOrigin(NSPoint(x: origin.x + 23, y: origin.y + 37))
        try checkFrame(parts[0], in: view, local: NSRect(x: 36, y: 32, width: 48, height: 24))
        try checkFrame(parts[1], in: view, local: NSRect(x: 84, y: 56, width: 0, height: 16))
    }

    private static func detailsWithTooltip() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        var batch: [UInt8] = [0]
        batch += AlertTests.elem("ui-tooltip", 2, in: 0)
        batch += AlertTests.elem("ui-surface", 1, in: 2)
        batch += attr("label", "Plot")
        batch += attr("details", "Total 10")
        batch += AlertTests.attr("text", "Open report", at: 2)
        host.apply(batch)
        let view = try surface(host)
        try check(view.toolTip == "Open report" && view.accessibilityHelp() == "Total 10",
                  "The wrapper should preserve the surface's explicit description.")
        host.apply([0] + AlertTests.attr("text", "See the report", at: 2))
        try check(view.toolTip == "See the report" && view.accessibilityHelp() == "Total 10",
                  "Updating the tooltip should leave the description in the tree.")
        host.apply([0] + attr("details", ""))
        try check(view.accessibilityHelp() == "See the report", "Removing details should restore the tooltip's accessibility text.")
    }

    private static func textEscapingAndByteKeys() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let escaped = "a\\t\\n\\r\\\\\t\\nTabs\\tCR\\r\\\\🎶\t==\\r\\n\\t\\\\\t-2 -1 10 0"
        let two = "\u{e9}\tNFC\t\t0 0 1 1\ne\u{301}\tNFD\t=\t1 1 1 1"
        host.apply(mount + attr("label", "Plot") + attr("regions", escaped + "\n" + two))
        let view = try surface(host)
        let parts = children(view)
        try check(parts.count == 3 && parts[1] !== parts[2], "Canonically equivalent Unicode keys must stay distinct.")
        try check(parts[0].accessibilityLabel() == "\nTabs\tCR\r\\🎶" &&
                  (parts[0].accessibilityValue() as? String) == "=\r\n\t\\",
                  "The host should decode escapes and preserve Unicode and a leading '='.")
        try check(parts[1].accessibilityValue() == nil && (parts[2].accessibilityValue() as? String) == "",
                  "No value and an explicit empty value must stay distinct.")
        try checkFrame(parts[0], in: view, local: NSRect(x: -2, y: -1, width: 10, height: 0))
    }

    private static func regionLimit() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply(mount + attr("label", "Plot") + attr("regions", manyRegions(1024)))
        let parts = try children(surface(host))
        try check(parts.count == 1024 && parts.last?.accessibilityLabel() == "Region 1023",
                  "A surface must expose all 1024 regions in wire order.")
    }

    private static func manyRegions(_ count: Int) -> String {
        (0..<count).map { "\($0)\tRegion \($0)\t\t0 0 1 1" }.joined(separator: "\n")
    }

    private static func invalid(area: String) {
        invalid(wire: "a\tFirst\t\t" + area)
    }

    private static func invalid(wire: String, label: String = "Plot") {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.apply(mount + attr("regions", wire) + attr("label", label))
    }

    private static var mount: [UInt8] {
        var batch: [UInt8] = [0]
        batch += AlertTests.attr("align", "leading", at: 0)
        batch += AlertTests.elem("ui-surface", 1, in: 0)
        batch += attr("width", "fixed:200")
        batch += attr("height", "fixed:100")
        return batch
    }

    private static func attr(_ name: String, _ value: String) -> [UInt8] {
        AlertTests.attr(name, value, at: 1)
    }

    private static func surface(_ host: Host) throws -> DrawingSurface {
        try require(host.node(1).view as? DrawingSurface, "The drawing surface did not mount.")
    }

    private static func children(_ surface: DrawingSurface) -> [NSAccessibilityElement] {
        (surface.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
    }

    private static func checkFrame(_ child: NSAccessibilityElement, in surface: DrawingSurface, local: NSRect) throws {
        let window = try require(surface.window, "The drawing surface needs a real window.")
        let expected = window.convertToScreen(surface.convert(local, to: nil))
        let relative = NSRect(x: local.minX, y: surface.bounds.height - local.maxY, width: local.width, height: local.height)
        let actual = child.accessibilityFrame()
        try check(actual == expected, "Incorrect AppKit screen frame \(actual), expected \(expected).")
        try check(child.accessibilityFrameInParentSpace() == relative,
                  "Incorrect parent-space frame \(child.accessibilityFrameInParentSpace()), expected \(relative).")
    }
}
