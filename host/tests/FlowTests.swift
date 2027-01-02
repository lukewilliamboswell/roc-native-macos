import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FlowTests {
    static let cases: [Case] = [
        Case("FlowTests.wrapPlacement") { try randomized(grid: false) },
        Case("FlowTests.hitsFollowVisibleChildrenAcrossWraps") { try hitsFollowVisibleChildrenAcrossWraps() },
        Case("FlowTests.gridPlacement") { try randomized(grid: true) },
        Case("FlowTests.widthChangesMeasureNativeChildren") { try widthChangesMeasureNativeChildren() },
        Case("FlowTests.wrapMeasuresWidthDependentChildren") { try wrapMeasuresWidthDependentChildren() },
        Case("FlowTests.measuresWrappingLabelInsideCell") { try measuresWrappingLabelInsideCell() },
        Case("FlowTests.alertAppearsOnlyAtWindowLevel") { try alertAppearsOnlyAtWindowLevel() },
        Case("FlowTests.clipsOversizedConstrainedChildren") { try clipsOversizedConstrainedChildren() },
        Case("FlowTests.clipsOverlayChildrenAddedAfterMount") { try clipsOverlayChildrenAddedAfterMount() },
        Case("FlowTests.fixedButtonUsesItsFrame") { try fixedButtonUsesItsFrame() },
        Case("FlowTests.fixedControlsUseTheirCellFrames") { try fixedControlsUseTheirCellFrames() },
        Case("FlowTests.rejectsSignedColumns", fatalMessage: "ui-grid: columns fixed:+1 must give a positive count or minimum width") {
            let host = HostSplitTests.makeHost()
            let grid = Node(.element("ui-grid"))
            grid.attrs["columns"] = "fixed:+1"
            host.configure(Flow(.fixedColumns(1)), grid)
        },
    ]

    static func element(_ name: String, _ id: UInt32, in parent: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    static func attr(_ name: String, _ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }

    static func text(_ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    static func apply(_ host: Host, _ commands: [UInt8]...) {
        host.apply([0] + commands.flatMap { $0 })
    }

    private static func hitsFollowVisibleChildrenAcrossWraps() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let ids: [UInt32] = [2, 3, 4, 5]
        apply(host, element("ui-wrap", 1), attr("width", "fixed:60", at: 1), attr("height", "fixed:120", at: 1),
              ids.flatMap { element("ui-hstack", $0, in: 1) + attr("width", "fixed:25", at: $0) + attr("height", "fixed:20", at: $0) })
        let flow = try require(host.node(1).view as? Flow, "Missing wrap.")
        let item = try require(host.node(1).item, "Missing wrap layout item.")
        let children = try ids.map { try require(host.node($0).view, "Missing item.") }
        func verify(_ visible: [Int]) throws {
            let directions: [NSUserInterfaceLayoutDirection] = [.leftToRight, .rightToLeft]
            for direction in directions {
                flow.userInterfaceLayoutDirection = direction
                item.place(LayoutFrame(width: 60, height: 120), scale: 2, mirrored: direction == .rightToLeft, visit: Host.applyFrame)
                try check(flow.placement.frames.count == visible.count, "The wrap placed hidden items.")
                for index in visible {
                    let view = children[index], point = NSPoint(x: view.frame.midX, y: view.frame.midY)
                    try check(flow.hitTest(flow.convert(point, to: flow.superview)) === view, "The native hit missed item \(index).")
                }
                let gap = NSPoint(x: 30, y: 10)
                try check(flow.hitTest(flow.convert(gap, to: flow.superview)) === flow, "A gap hit a wrap child.")
            }
        }
        try verify([0, 1, 2, 3])
        apply(host, attr("visibility", "hidden", at: 2), attr("visibility", "hidden", at: 4))
        try verify([1, 3])
        var move: [UInt8] = [4]
        Wire.putU32(&move, 5)
        Wire.putU32(&move, 2)
        apply(host, move)
        try verify([3, 1])
        apply(host, AlertTests.remove(3), attr("visibility", "hidden", at: 5))
        try verify([])
        apply(host, attr("visibility", "visible", at: 4))
        try verify([2])
    }

    private static func alertAppearsOnlyAtWindowLevel() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, element("ui-wrap", 1), element("ui-alert", 2, in: 1), text("Confirm?", at: 2),
              element("ui-alert-button", 3, in: 2), text("OK", at: 3))
        let owner = host.primaryWindow
        let flow = try require(host.node(1).view as? Flow, "The wrap did not mount.")
        let dump = owner.dumpWindow()
        try check(owner.alerts.drivenAlert?.node === host.node(2), "The alert did not become active.")
        try check(flow.subviews.isEmpty && flow.placement.lines.isEmpty, "The alert took up space in the wrap.")
        try check(dump.filter { $0.contains("(alert ") } == ["  (alert \"Confirm?\" :style informational"],
                  "Expected just the window's alert. \(dump)")
    }

    private static func clipsOversizedConstrainedChildren() throws {
        for kind in ["ui-grid", "ui-wrap"] {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            apply(host, attr("align", "leading", at: 0), element(kind, 1), attr("width", "fixed:100", at: 1))
            if kind == "ui-grid" { apply(host, attr("columns", "fixed:1", at: 1)) }
            apply(host, element("ui-box", 2, in: 1), element("ui-button", 3, in: 2),
                  attr("width", "fixed:200", at: 3), text("Wide button", at: 3))
            let flow = try require(host.node(1).view as? Flow, "The \(kind) did not mount.")
            let box = try require(host.node(2).view as? Surface, "The box did not mount.")
            let button = try require(host.node(3).view as? NSButton, "The button did not mount.")
            for width in [100, 300, 100] {
                apply(host, attr("width", "fixed:\(width)", at: 1))
                host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
                let frame = try require(flow.placement.frames.first, "The \(kind) did not place the box.")
                let cellWidth = kind == "ui-grid" ? width : min(width, 224)
                try check(frame.width == CGFloat(cellWidth) && flow.placement.lines.count == 1,
                          "The box was given the wrong space in the \(kind).")
                // A bezel can reach out of the place that the button has.
                let place = button.alignmentRect(forFrame: button.frame)
                try check(place.minX == 12 && place.width == 200 && box.frame.width == CGFloat(cellWidth),
                          "The \(kind) broke the box's required width or insets. \(box.frame) \(button.frame)")
                try check(box.superview === flow && !flow.clipsToBounds && box.clipsToBounds == (cellWidth < 224),
                          "The \(kind) did not keep the box attached and clipped only at a cell that is too narrow.")
                try check(host.primaryWindow.dumpWindow().contains { $0.contains("(box :frame (0 0 \(cellWidth) ") },
                          "The dump did not report the width allocated to the box.")
            }
        }
    }

    private static func fixedButtonUsesItsFrame() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, element("ui-wrap", 1), element("ui-button", 2, in: 1), text("Fixed", at: 2),
              attr("width", "fixed:90", at: 2), attr("height", "fixed:42", at: 2))
        let flow = try require(host.node(1).view as? Flow, "The wrap did not mount.")
        let button = try require(host.node(2).view as? NSButton, "The button did not mount.")
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        try check(button.alignmentRect(forFrame: button.frame).size == NSSize(width: 90, height: 42), "The fixed button has the wrong frame.")
        try check(flow.hitTest(flow.convert(NSPoint(x: 45, y: 21), to: flow.superview)) === button,
                  "The fixed button did not receive hit testing.")
        apply(host, attr("width", "auto", at: 2))
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        try check(button.alignmentRect(forFrame: button.frame).width == button.intrinsicContentSize.width.rounded(.up),
                  "Changing to natural sizing did not restore the button's intrinsic width.")
    }

    private static func clipsOverlayChildrenAddedAfterMount() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, attr("align", "leading", at: 0), element("ui-grid", 1), attr("width", "fixed:100", at: 1),
              attr("columns", "fixed:1", at: 1), element("ui-overlay", 2, in: 1))
        let flow = try require(host.node(1).view as? Flow, "The grid did not mount.")
        let overlay = try require(host.node(2).view as? Overlay, "The overlay did not mount.")

        apply(host, element("ui-box", 3, in: 2), attr("width", "fixed:200", at: 3), attr("height", "fixed:32", at: 3))
        host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
        let background = try require(host.node(3).view as? Surface, "The overlay background did not mount.")
        try check(host.node(1).view === flow && overlay.superview === flow,
                  "Adding a background replaced or moved the existing views.")
        try check(overlay.clipsToBounds && flow.placement.frames.first?.size == NSSize(width: 100, height: 32),
                  "The overlay's cell did not keep the grid width and pick up the new background height.")
        try check(background.frame.size == NSSize(width: 200, height: 32) && overlay.frame.size == NSSize(width: 100, height: 32),
                  "The grid broke the late-mounted background's required size. \(overlay.frame) \(background.frame)")
    }

    private static func fixedControlsUseTheirCellFrames() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        apply(host, attr("align", "leading", at: 0), element("ui-grid", 1), attr("width", "fixed:100", at: 1),
              attr("columns", "fixed:1", at: 1))
        let kinds = ["ui-text", "ui-text-field", "ui-slider"]
        for (index, kind) in kinds.enumerated() {
            let id = UInt32(index + 2)
            apply(host, element(kind, id, in: 1), attr("width", "fixed:160", at: id), attr("height", "fixed:42", at: id))
        }
        apply(host, text("Fixed label", at: 2), attr("value", "Fixed field", at: 3))
        let flow = try require(host.node(1).view as? Flow, "The grid did not mount.")
        for width in [100.0, 180.0, 100.0] {
            apply(host, attr("width", "fixed:\(Int(width))", at: 1))
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
            for (index, kind) in kinds.enumerated() {
                let control = try require(host.node(UInt32(index + 2)).view as? NSControl, "The \(kind) did not mount.")
                let frame = NSRect(x: 0, y: index * 50, width: Int(width), height: 42)
                try check(control.superview === flow && control.alignmentRect(forFrame: control.frame) == frame,
                          "AppKit changed the fixed \(kind)'s frame from \(frame) to \(control.frame).")
            }
        }
    }

    private struct Generator {
        var state: UInt64 = 1304

        mutating func next(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 32) % UInt64(limit))
        }
    }

    private static func randomized(grid: Bool) throws {
        var random = Generator()
        for trial in 0..<60 {
            let count = trial == 0 ? 0 : random.next(81)
            let width = Double(trial < 3 ? trial : random.next(1300))
            let sizes = (0..<count).map { _ in
                NSSize(width: Double(random.next(600)), height: Double(random.next(100)))
            }
            let minimum = Double(random.next(160) + 1)
            let fixed = trial.isMultiple(of: 2) ? random.next(30) + 1 : 0
            let align: FlowLayout.Alignment = [.leading, .center, .trailing][trial % 3]
            let mode: FlowLayout.Mode = grid ? (fixed > 0 ? .fixedColumns(fixed) : .autoFill(minimum)) : .wrap(align)
            let pad = FlowLayout.Padding(top: Double(random.next(12)), leading: Double(random.next(12)),
                                         bottom: Double(random.next(12)), trailing: Double(random.next(12)))
            let xGap = Double(random.next(20)), yGap = Double(random.next(20))
            let lineAlign: FlowLayout.LineAlignment = grid ? .top : [.top, .center, .bottom, .firstBaseline][trial % 4]
            // Every third child has no text, and stands on the line with its lower edge.
            let baselines = sizes.enumerated().map { $0.offset % 3 == 0 ? nil : Double($0.element.height) * 0.7 }
            let metrics = FlowLayout.Metrics(mode: mode, spacingX: xGap, spacingY: yGap, padding: pad, lineAlign: lineAlign)
            let layout = metrics.place(width: width, count: count) { i, _, _ in
                LayoutAnswer(width: sizes[i].width, height: sizes[i].height, baseline: baselines[i])
            }
            let inner = max(0, width - pad.leading - pad.trailing)
            let leading = min(width, pad.leading)
            let label = "trial \(trial), width \(width), count \(count), mode \(mode)"
            let columns = fixed > 0 ? fixed : max(1, Int((inner + xGap) / (minimum + xGap)))

            try check(layout.frames.count == count, "Missing or extra frame in \(label).")
            try check(layout.lines.flatMap { Array($0) } == Array(sizes.indices), "Reading order changed in \(label).")
            try check(layout.columns == (grid ? columns : 0), "Wrong number of columns in \(label).")

            var y = pad.top
            let epsilon = 1e-8
            for line in layout.lines {
                let first = layout.frames[line.lowerBound]
                let last = layout.frames[line.upperBound - 1]
                let used = last.maxX - first.minX
                let offset = !grid ? (inner - used) * align.fraction : 0
                try check(abs(first.minX - leading - offset) < epsilon, "Wrong line alignment in \(label).")
                if grid {
                    try check(line.count == min(columns, count - line.lowerBound), "Wrong row length in \(label).")
                } else if sizes[line.lowerBound].width > inner {
                    try check(line.count == 1, "An oversized child shares a line in \(label).")
                } else if line.upperBound < count {
                    try check(used + xGap + sizes[line.upperBound].width > inner - epsilon,
                              "A child was unnecessarily moved to the next line in \(label).")
                }
                var previous = first.minX
                let ascents = line.map { baselines[$0] ?? Double(sizes[$0].height) }
                let above = ascents.max() ?? 0
                let rowHeight = lineAlign == .firstBaseline
                    ? above + (zip(line, ascents).map { Double(sizes[$0].height) - $1 }.max() ?? 0)
                    : Double(line.map { sizes[$0].height }.max() ?? 0)
                for index in line {
                    let frame = layout.frames[index]
                    try check(frame.minX >= previous - epsilon && frame.maxX <= leading + inner + epsilon,
                              "A frame overlaps or runs past the available width in \(label).")
                    let down: Double
                    switch lineAlign {
                    case .top: down = 0
                    case .center: down = (rowHeight - Double(frame.height)) / 2
                    case .bottom: down = rowHeight - Double(frame.height)
                    case .firstBaseline: down = above - ascents[index - line.lowerBound]
                    }
                    try check(abs(frame.minY - y - down) < epsilon && frame.height == sizes[index].height,
                              "A frame has the wrong y or height in \(label).")
                    if grid {
                        let cellWidth = max(0, (inner - Double(columns - 1) * xGap) / Double(columns))
                        try check(abs(frame.width - cellWidth) < epsilon, "Column widths differ in \(label).")
                        if fixed == 0 && inner >= minimum {
                            try check(frame.width >= minimum - epsilon, "A column is narrower than requested in \(label).")
                        }
                    } else {
                        try check(frame.width == min(sizes[index].width, inner), "A wrap child changed width in \(label).")
                    }
                    if frame.width > 0 && frame.height > 0 {
                        let left = NSPoint(x: frame.midX, y: frame.midY)
                        let right = NSPoint(x: width - frame.midX, y: frame.midY)
                        try check(layout.child(at: left, fromRight: false, width: width) == index,
                                  "The hit test missed a child in \(label).")
                        try check(layout.child(at: right, fromRight: true, width: width) == index,
                                  "The right-to-left hit test missed a child in \(label).")
                    }
                    previous = frame.maxX
                }
                y += rowHeight + yGap
            }
            let height = y + pad.bottom - (count == 0 ? 0 : yGap)
            try check(abs(layout.height - height) < epsilon, "Wrong padded intrinsic height in \(label).")
        }
    }

    /// A flow in a page of its own, with its height at each width.
    private static func page(_ host: Host, _ kind: String, _ attrs: [(String, String)], _ children: [[UInt8]]) throws
        -> (page: RegionView, flow: Flow, height: (Double) -> Double) {
        apply(host, element(kind, 1), attrs.flatMap { attr($0.0, $0.1, at: 1) }, children.flatMap { $0 })
        let flow = try require(host.node(1).view as? Flow, "The \(kind) did not mount.")
        let item = try require(host.node(1).item, "The \(kind) has no layout item.")
        flow.removeFromSuperview()
        host.root.item?.hold([])
        let page = RegionView(frame: NSRect(x: 0, y: 0, width: 440, height: 400))
        page.hold(flow, item)
        return (page, flow, { width in
            page.setFrameSize(NSSize(width: width, height: 400))
            page.place()
            return item.measure(width).height
        })
    }

    private static let words = String(repeating: "Native wrapping label ", count: 8)

    private static func widthChangesMeasureNativeChildren() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let (page, flow, height) = try page(host, "ui-grid", [("columns", "auto-fill:120")], [
            element("ui-text", 2, in: 1), attr("overflow", "wrap", at: 2), text(words, at: 2),
            element("ui-box", 3, in: 1), attr("height", "fixed:24", at: 3)])
        let label = try require(host.node(2).view, "Missing label."), box = try require(host.node(3).view, "Missing box.")
        let wide = height(440)
        try check(flow.placement.columns == 3 && label.frame.width > 120, "A wide flow did not fit three columns.")
        try check(label.frame.height > 30 && flow.placement.lines.count == 1, "The native label did not wrap in its column.")
        let narrow = height(100)
        try check(flow.placement.columns == 1 && flow.placement.lines.count == 2, "The flow did not reflow on resize.")
        try check(narrow > wide && label.alignmentRect(forFrame: label.frame).width == 100,
                  "The narrower native label did not update the flow height.")
        try check(flow.hitTest(NSPoint(x: 50, y: box.frame.midY)) === box, "The hit test missed the second flow row.")
        try check(flow.hitTest(NSPoint(x: 50, y: box.frame.minY - 1)) === flow, "The row spacing hit a child.")
        withExtendedLifetime(page) {}
    }

    private static func wrapMeasuresWidthDependentChildren() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let (page, _, height) = try page(host, "ui-wrap", [], [
            element("ui-text", 2, in: 1), attr("overflow", "wrap", at: 2), attr("width", "fill", at: 2), text(words, at: 2),
            element("ui-grid", 3, in: 1), attr("columns", "auto-fill:110", at: 3),
            element("ui-button", 4, in: 3), text("First card", at: 4), element("ui-button", 5, in: 3), text("Second card", at: 5)])
        let label = try require(host.node(2).view, "Missing label.")
        let nested = try require(host.node(3).view as? Flow, "Missing nested grid.")
        var heights: [Double] = []
        for width in [440.0, 160.0, 440.0] {
            heights.append(height(width))
            try check(label.frame.width > 0 && label.frame.height > 20, "A wrapping label collapsed to \(label.frame) at \(width).")
            try check(nested.placement.columns == (width == 440 ? 3 : 1), "A nested grid did not reflow at \(width).")
            try check(nested.frame.height == host.node(3).item?.measure(Double(nested.frame.width)).height, "The outer wrap used a stale nested height.")
        }
        try check(heights[1] > heights[0] && heights[2] == heights[0], "Wrapping height drifted after resizing. \(heights)")
        withExtendedLifetime(page) {}
    }

    private static func measuresWrappingLabelInsideCell() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let (page, _, height) = try page(host, "ui-grid", [("columns", "fixed:1")], [
            element("ui-box", 2, in: 1), element("ui-text", 3, in: 2), attr("overflow", "wrap", at: 3), text(words, at: 3)])
        let label = try require(host.node(3).view, "Missing label.")
        var heights: [Double] = []
        for width in [440.0, 160.0, 440.0] {
            heights.append(height(width))
            try check(label.alignmentRect(forFrame: label.frame).width == width - 24, "The label did not receive the cell's inner width.")
        }
        try check(heights[0] > 24 && heights[1] > heights[0] && heights[2] == heights[0],
                  "The grid measured stale wrapping heights. \(heights)")
        withExtendedLifetime(page) {}
    }
}
