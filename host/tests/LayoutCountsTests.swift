import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum LayoutCountsTests {
    static let cases: [Case] = [
        Case("LayoutCountsTests.countingChangesNoLayout") {
            final class Probe: NSTextField {
                var requests = 0, passes = 0
                override func invalidateIntrinsicContentSize() { requests += 1; super.invalidateIntrinsicContentSize() }
                override func updateConstraints() { passes += 1; super.updateConstraints() }
            }
            @MainActor func layout() -> (own: [Int], frames: [NSRect], work: WorkCounters) {
                let host = HostSplitTests.makeHost(deferredWindow: true)
                defer { host.stop() }
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-vstack", 1, in: 0)
                batch += AlertTests.elem("ui-text", 2, in: 1)
                batch += AlertTests.text("Name", 3, in: 2)
                host.apply(batch)
                let probe = Probe(string: "a")
                (host.node(1).view as? NSStackView)?.addArrangedSubview(probe)
                let window = host.primaryWindow, content = window.window.contentView
                let before = window.work, early = (probe.requests, probe.passes)
                for text in ["b", "a longer value", ""] {
                    probe.stringValue = text
                    probe.font = .systemFont(ofSize: text.isEmpty ? 11 : 22)
                    content?.layoutSubtreeIfNeeded()
                }
                let frames: [NSRect] = probe.superview?.subviews.map(\.frame) ?? []
                return ([probe.requests - early.0, probe.passes - early.1], frames, WorkCounters.delta(from: before, to: window.work))
            }
            let wasInstalled = LayoutCounts.installed
            defer { if wasInstalled { LayoutCounts.install() } else { LayoutCounts.remove() } }
            LayoutCounts.remove()
            let plain = layout()
            try check(!LayoutCounts.installed && plain.work.sizeRequest == 0 && plain.work.constraintPass == 0,
                      "A run without a spec or recording must not count.")
            LayoutCounts.install()
            let counted = layout()
            try check(plain.own == counted.own && plain.frames == counted.frames,
                      "Counting changed the layout: \(plain.own) \(plain.frames), then \(counted.own) \(counted.frames).")
            // The page's other views count too.
            try check(counted.own[0] > 0 && counted.work.sizeRequest >= Int64(counted.own[0])
                      && counted.own[1] > 0 && counted.work.constraintPass >= Int64(counted.own[1]),
                      "The probe made \(counted.own) requests and passes, but the window counted \(counted.work.sizeRequest) and \(counted.work.constraintPass).")
        },
        Case("LayoutCountsTests.measuringCountsEachViewBelow") {
            let wasInstalled = LayoutCounts.installed
            defer { if wasInstalled { LayoutCounts.install() } else { LayoutCounts.remove() } }
            let host = HostSplitTests.makeHost(deferredWindow: true)
            defer { host.stop() }
            // Four views: the root, two children, and a view inside one of them.
            let root = NSView(), child = NSView()
            child.addSubview(NSView())
            root.addSubview(child)
            root.addSubview(NSView())
            let window = host.primaryWindow
            @MainActor func counted(_ times: Int, _ view: NSView) -> Int64 {
                let before = window.work.viewMeasure
                for _ in 0..<times { _ = view.measuredFit(for: window) }
                return window.work.viewMeasure - before
            }
            LayoutCounts.install()
            let once = counted(1, root), twice = counted(2, root), part = counted(1, child)
            try check(once == 4 && twice == 8 && part == 2, "Four views counted \(once) once and \(twice) twice, and two of them \(part).")
            LayoutCounts.remove()
            let plain = counted(1, root)
            try check(plain == 0, "A run without a spec or recording counted \(plain).")
        },
        Case("LayoutCountsTests.newDocumentCountsForItself") {
            try opensForItself { host in
                let declaration = Node(.element("ui-window"))
                host.openDocument(declaration)
                return try require(declaration.documentWindow, "The document has no window.")
            } close: { host, new in host.closeDocument(new) }
        },
        Case("LayoutCountsTests.newSheetCountsForItself") {
            try opensForItself { host in
                let sheet = Node(.element("ui-sheet"))
                sheet.parent = host.root
                host.mountSheet(sheet)
                return try require(sheet.sheetWindow, "The sheet has no window.")
            } close: { host, _ in host.unmountSheets(host.primaryWindow.sheets.ordered, from: host.primaryWindow) }
        },
        Case("LayoutCountsTests.offMainThreadCallsGoThrough") {
            // A count must never trap in a view called from another thread.
            let wasInstalled = LayoutCounts.installed
            defer { if !wasInstalled { LayoutCounts.remove() } }
            LayoutCounts.install()
            let view = NSView()
            nonisolated(unsafe) let method = class_getMethodImplementation(NSView.self, #selector(NSView.invalidateIntrinsicContentSize))
            typealias Call = @convention(c) (NSView, Selector) -> Void
            let call = unsafeBitCast(try require(method, "NSView lost its method."), to: Call.self)
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                call(view, #selector(NSView.invalidateIntrinsicContentSize))
                done.signal()
            }
            try check(done.wait(timeout: .now() + 5) == .success, "The call off the main thread did not return.")
        },
    ]

    /// Open and close a window while the primary window's nodes change.
    private static func opensForItself(_ open: (Host) throws -> WindowHost, close: (Host, WindowHost) -> Void) throws {
        let wasInstalled = LayoutCounts.installed
        defer { if !wasInstalled { LayoutCounts.remove() } }
        LayoutCounts.install()
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let opener = host.primaryWindow, before = opener.work.sizeRequest
        var made: WindowHost?
        try LayoutCounts.charging(opener) { made = try open(host) }
        let new = try require(made, "The window did not open."), opened = new.work.sizeRequest
        try check(opened > 0 && opener.work.sizeRequest == before,
                  "The new window counted \(opened) size requests for itself and \(opener.work.sizeRequest - before) for the one that opened it.")
        LayoutCounts.charging(opener) { close(host, new) }
        try check(new.work.sizeRequest > opened && opener.work.sizeRequest == before,
                  "Closing it counted \(new.work.sizeRequest - opened) size requests for itself and \(opener.work.sizeRequest - before) for the one that opened it.")
    }
}
