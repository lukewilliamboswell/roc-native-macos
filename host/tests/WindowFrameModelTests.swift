import AppKit
import EngineStub
import Synchronization
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum WindowFrameModelTests {
    static let model = "window_frame"

    @MainActor
    private struct Replay {
        var fit = 1
        var minSize = 0
        var maxSize = 80
        var room = 80
        var contentSize = 1
        var opening = 1
        var mode = "FitContent"
        var flexible = false
        var mounted = false
        var startupApplied = false
        var startups = 0
        var fitSynced = false
        var presentation = WindowPresentation()
        var startupState = WindowState.normal
        var startupExpected: WindowState?
        var startupReport: WindowState?
        var lastDelivered: WindowState?
        var duplicateReports = 0
        let turnQueue = TurnQueue()
        var needsRefit = false
        var fitWrites = 0
        var fitWritesAtPresentation = 0
        var frameName = ""
        var otherFrameName = ""
        var savedFrames: [String: String] = [:]
        var position = 0
        var attachedScreens = [0, 160]
        var restoredFromSavedFrame = false
        var sizeIsChosen = false
        var heldSize = -1
        var justRestored = false
        var usedStartup = false
        var driven = true
        var defaultsWrites = 0

        var canZoom: Bool { mode == "Size" || sizeIsChosen || flexible || restoredFromSavedFrame }

        var screens: [NSRect] {
            attachedScreens.map { NSRect(x: $0, y: 0, width: room, height: room) }
        }

        mutating func place(_ frame: NSRect) {
            let center = NSPoint(x: CGFloat(Int(frame.midX)), y: 0)
            let visible = screens[WindowFrame.nearestScreen(to: center, frames: screens)!]
            let size = limits.clamp(frame.size)
            let topLeft = NSPoint(x: frame.minX, y: 0)
            position = Int(WindowFrame.clampTopLeft(topLeft, frame: size, visible: visible).x)
            contentSize = Int(size.width)
            restoredFromSavedFrame = true
            if contentSize != Int(limits.clamp(square(fit)).width) { sizeIsChosen = true }
            justRestored = true
            fitSynced = false
            usedStartup = false
        }

        mutating func restoreFrame(_ name: String, driven: Bool) throws {
            try check(name != otherFrameName && !name.isEmpty, "The mounted name must be available.")
            frameName = name
            self.driven = driven
            restore()
        }

        mutating func restore() {
            if let descriptor = savedFrames[frameName], let saved = WindowFrame.savedRect(descriptor) { place(saved) }
        }

        mutating func saveFrame(_ position: Int) {
            savedFrames[frameName] = "\(position) 0 \(contentSize) \(contentSize) 0 0 240 80 "
            self.position = position
            justRestored = false
            if !driven { defaultsWrites += 1 }
        }

        mutating func detachScreen() {
            attachedScreens = [0]
            if justRestored { place(NSRect(x: position, y: 0, width: contentSize, height: contentSize)) }
        }

        func square(_ n: Int) -> NSSize { NSSize(width: n, height: n) }

        var limits: WindowFrame {
            WindowFrame(fit: square(fit), minimum: square(minSize), maximum: square(maxSize), room: square(room))
        }

        mutating func mount(_ opening: Int, mode: String, room: Int) {
            self.opening = opening
            self.mode = mode
            self.room = room
            mounted = true
        }

        mutating func applyStartup() {
            guard !startupApplied else { return }
            if !restoredFromSavedFrame {
                let requested = mode == "Size" ? square(opening) : nil
                contentSize = Int(limits.sync(fit: square(fit), current: square(contentSize),
                                              opening: requested, keepCurrent: false).width)
                fitSynced = mode == "FitContent"
                usedStartup = true
            }
            startups += 1
            startupApplied = true
        }

        mutating func sync() {
            guard presentation.canFit else {
                fitSynced = false
                return
            }
            guard heldSize == -1 else {
                needsRefit = true
                return
            }
            fitSynced = mode == "FitContent" && !flexible && !sizeIsChosen
            justRestored = false
            contentSize = Int(limits.sync(fit: square(fit), current: square(contentSize), opening: nil,
                                          keepCurrent: !fitSynced).width)
            fitWrites += 1
            needsRefit = false
        }

        mutating func resize(_ requested: Int) {
            contentSize = Int(limits.clamp(square(requested)).width)
            heldSize = contentSize
            sizeIsChosen = true
            fitSynced = false
            justRestored = false
            change { $0.resize(inLiveResize: true) }
        }

        /// A new size without a drag.
        mutating func sized(_ requested: Int, byPerson: Bool) {
            contentSize = Int(limits.clamp(square(requested)).width)
            if byPerson { sizeIsChosen = true }
            fitSynced = false
            justRestored = false
        }

        mutating func releaseEdge() {
            heldSize = -1
            if needsRefit && !turnQueue.applying { sync() }
        }

        mutating func reload(_ opening: Int) {
            self.opening = opening
            if presentation.canFit { contentSize = Int(limits.clamp(square(contentSize)).width) }
            restoredFromSavedFrame = false
            justRestored = false
            restore()
            fitSynced = false
            presentation.resetReport()
            lastDelivered = nil
            report()
        }

        mutating func applyStartupState() {
            let zoom = canZoom
            let requested = startupState
            if !presentation.startupApplied { startupExpected = requested == .zoomed && !zoom ? .normal : requested }
            change {
                switch $0.takeStartup(requested) {
                case .minimized: $0.minimized = true
                case .zoomed: $0.zoom(canZoom: zoom)
                case .fullScreen: $0.fullScreenTransitionInFlight = true
                case .normal, nil: break
                }
            }
        }

        mutating func change(_ update: (inout WindowPresentation) -> Void) {
            let couldFit = presentation.canFit
            update(&presentation)
            if couldFit && !presentation.canFit {
                fitWritesAtPresentation = fitWrites
                fitSynced = false
                justRestored = false
            } else if !couldFit && presentation.canFit {
                needsRefit = true
            }
            if needsRefit && !turnQueue.applying { sync() }
            report()
        }

        mutating func report() {
            guard let state = presentation.takeReport() else { return }
            let event = QueuedEvent(node: 1, handler: 1, payload: Array(state.rawValue.utf8))
            if !turnQueue.applying && !turnQueue.queued.isEmpty {
                turnQueue.enqueue(event)
            } else if turnQueue.send(event) == .run {
                deliver(state)
            }
        }

        mutating func deliver(_ state: WindowState) {
            if startupReport == nil { startupReport = state }
            if lastDelivered == state { duplicateReports += 1 }
            lastDelivered = state
        }

        mutating func dispatchWindowState() throws {
            let event = try require(turnQueue.drain(), "Missing queued window state.")
            let value = try require(WindowState(rawValue: String(decoding: event.payload, as: UTF8.self)),
                                    "Invalid queued window state.")
            deliver(value)
        }

        mutating func perform(_ step: ItfTrace.State) throws {
            func int(_ name: String) throws -> Int {
                try require(step.picks[name]?.int, "Missing \(name) in \(step.action).")
            }
            switch step.action {
            case "init": self = Replay()
            case "mountWindow":
                guard case .text(let mode) = step.picks["mode"] else { throw ItfProblem("Missing window size mode") }
                try mount(int("opening"), mode: mode, room: int("room"))
            case "restoreFrame":
                guard case .text(let name) = step.picks["name"], case .bool(let driven) = step.picks["driven"] else {
                    throw ItfProblem("Missing restored name or storage mode")
                }
                try restoreFrame(name, driven: driven)
            case "saveFrame": try saveFrame(int("position"))
            case "tryOpenOther":
                guard case .text(let name) = step.picks["name"] else { throw ItfProblem("Missing other window name") }
                if name != frameName { otherFrameName = name }
            case "detachScreen": detachScreen()
            case "applyStartup": applyStartup()
            case "sync":
                guard case .bool(let flex) = step.picks["flex"] else { throw ItfProblem("Missing flexible flag") }
                fit = try int("nextFit")
                flexible = flex
                sync()
            case "setLimits":
                minSize = try int("lo")
                maxSize = try int("hi")
                sync()
            case "userResize": try resize(int("requested"))
            case "releaseEdge": releaseEdge()
            case "tile": try sized(int("requested"), byPerson: true)
            case "displaysResize": try sized(int("requested"), byPerson: false)
            case "refit":
                room = try int("nextRoom")
                sync()
            case "reload": try reload(int("newOpening"))
            case "chooseStartupState":
                guard case .text(let word) = step.picks["word"], let next = WindowState(rawValue: word) else {
                    throw ItfProblem("Missing startup window state")
                }
                startupState = next
            case "applyStartupState": applyStartupState()
            case "userZoom":
                let allowed = canZoom
                change { $0.zoom(canZoom: allowed) }
            case "userMiniaturize": change { $0.minimized = true }
            case "userDeminiaturize": change { $0.minimized = false }
            case "toggleFullScreen": change { $0.fullScreenTransitionInFlight = true }
            case "windowDidEnterFullScreen": change { $0.finishFullScreen(true) }
            case "windowDidExitFullScreen": change { $0.finishFullScreen(false) }
            case "beginBatch": turnQueue.beginApply()
            case "endBatch":
                if needsRefit { sync() }
                turnQueue.endApply()
            case "dispatchWindowState": try dispatchWindowState()
            default: throw ItfProblem("Unknown action \(step.action)")
            }
        }

        var state: ItfValue {
            let reports: [ItfValue] = turnQueue.queued.map { .text(String(decoding: $0.payload, as: UTF8.self)) }
            var frames: [ItfValue: ItfValue] = [:]
            for (name, descriptor) in savedFrames {
                guard let rect = WindowFrame.savedRect(descriptor) else { continue }
                frames[.text(name)] = .record(["position": .int(Int(rect.minX)), "size": .int(Int(rect.width))])
            }
            func word(_ state: WindowState?) -> ItfValue { .text(state?.rawValue ?? "") }
            let attached: Set<ItfValue> = Set(attachedScreens.map { .int($0) })
            let fields: [String: ItfValue] = [
                "fit": .int(fit), "minSize": .int(minSize), "maxSize": .int(maxSize),
                "room": .int(room), "contentSize": .int(contentSize), "opening": .int(opening),
                "mode": .text(mode), "flexible": .bool(flexible), "mounted": .bool(mounted),
                "startupApplied": .bool(startupApplied), "startups": .int(startups), "fitSynced": .bool(fitSynced),
                "minimized": .bool(presentation.minimized), "zoomed": .bool(presentation.zoomed),
                "fullScreen": .bool(presentation.fullScreen),
                "fullScreenTransitionInFlight": .bool(presentation.fullScreenTransitionInFlight),
                "startupState": .text(startupState.rawValue), "startupReport": word(startupReport),
                "startupExpected": word(startupExpected),
                "presentationStarted": .bool(presentation.startupApplied),
                "lastReportedState": word(presentation.lastReportedState),
                "lastDelivered": word(lastDelivered), "duplicateReports": .int(duplicateReports),
                "pendingReports": .list(reports),
                "applying": .bool(turnQueue.applying), "needsRefit": .bool(needsRefit),
                "fitWrites": .int(fitWrites), "fitWritesAtPresentation": .int(fitWritesAtPresentation),
                "frameName": .text(frameName), "otherFrameName": .text(otherFrameName),
                "savedFrames": .map(frames),
                "position": .int(position), "attachedScreens": .set(attached),
                "restoredFromSavedFrame": .bool(restoredFromSavedFrame), "sizeIsChosen": .bool(sizeIsChosen),
                "heldSize": .int(heldSize),
                "justRestored": .bool(justRestored), "usedStartup": .bool(usedStartup),
                "driven": .bool(driven), "defaultsWrites": .int(defaultsWrites),
            ]
            return .record(["state": .record(fields)])
        }

        func checkInvariants() throws {
            let size = CGFloat(contentSize)
            if justRestored {
                try check(screens.contains { $0.minX <= CGFloat(position) && CGFloat(position) + size <= $0.maxX },
                          "The restored frame must be on an attached display.")
                try check(size == limits.clamp(square(contentSize)).width, "The restored frame must obey size limits.")
            }
            try check(!restoredFromSavedFrame || !usedStartup, "The saved frame must win over startup.")
            try check(frameName.isEmpty || frameName != otherFrameName, "A name can belong to only one open window.")
            try check(!driven || defaultsWrites == 0, "A driven run must leave defaults alone.")
            if presentation.canFit && !needsRefit {
                try check(size >= limits.minimum.width && size <= limits.maximum.width, "Size outside window limits.")
            }
            try check(limits.maximum.width >= limits.minimum.width, "Maximum fell below minimum.")
            try check(limits.maximum.width <= CGFloat(room), "Window maximum exceeded the available room.")
            try check(startups == (startupApplied ? 1 : 0), "Startup ran more than once.")
            try check(heldSize == -1 || heldSize == contentSize, "A turn resized a window whose edge is held.")
            if fitSynced {
                try check(!sizeIsChosen, "A window with a chosen size followed its content.")
                try check(size == limits.clamp(square(fit)).width, "FitContent did not follow the natural size.")
            }
            if !presentation.canFit {
                try check(fitWrites == fitWritesAtPresentation, "Fitting must stay paused while presented.")
            } else if !turnQueue.applying && heldSize == -1 {
                try check(!needsRefit, "Normal windows must refit when their turn settles.")
            }
            if presentation.startupApplied && !presentation.fullScreenTransitionInFlight && !turnQueue.applying && turnQueue.queued.isEmpty {
                try check(lastDelivered == presentation.state, "Reported state disagrees with presentation at rest.")
            }
            try check(duplicateReports == 0, "Consecutive events must report different states.")
            if let startupReport {
                try check(startupReport == startupExpected, "The first event must match the effective startup state.")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Replay()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step)
                guard run.state == step.values else { throw ItfProblem("State differs after \(step.action)") }
                try run.checkInvariants()
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    private static func opened(_ opening: Int, room: Int = 80, mode: String = "Size") -> Replay {
        var run = Replay()
        run.mount(opening, mode: mode, room: room)
        run.applyStartup()
        return run
    }

    static let cases: [Case] = frameCases + savedFrameCases + presentationCases + statusBarCases

    private static let frameCases: [Case] = [
        Case("WindowFrameModelTests.contentOutgrowsMaximumTest") {
            var run = opened(40)
            run.maxSize = 50
            run.fit = 60
            run.sync()
            try check(run.contentSize == 50, "Tall content should scroll above the maximum.")
        },
        Case("WindowFrameModelTests.minimumAboveMaximumTest") {
            var run = opened(40)
            run.minSize = 60
            run.maxSize = 50
            run.sync()
            try check(run.contentSize == 60 && run.limits.maximum.width == 60, "The explicit minimum should win.")
        },
        Case("WindowFrameModelTests.limitTightensUnderOpenWindowTest") {
            var run = opened(60)
            run.maxSize = 40
            run.sync()
            try check(run.contentSize == 40, "The window should shrink when its upper limit drops.")
        },
        Case("WindowFrameModelTests.smallScreenClampsStartupSizeTest") {
            try check(opened(60, room: 30).contentSize == 30, "The screen should cap the opening size.")
        },
        Case("WindowFrameModelTests.reloadKeepsUserSizeTest") {
            var run = opened(40)
            run.resize(55)
            run.releaseEdge()
            run.reload(75)
            run.applyStartup()
            try check(run.contentSize == 55 && run.startups == 1, "Reload should keep the user's size.")
        },
        Case("WindowFrameModelTests.seededWalk") {
            var seed: UInt64 = 396
            func next(_ bound: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Int((seed >> 32) % UInt64(bound))
            }
            for mode in ["FitContent", "Size"] {
                var run = Replay()
                run.mount(40, mode: mode, room: 80)
                try run.restoreFrame("main", driven: true)
                run.applyStartup()
                run.startupState = .zoomed
                run.applyStartupState()
                for _ in 0..<2_000 {
                    switch next(12) {
                    case 0: run.fit = next(80) + 1; run.flexible = next(2) == 0; run.sync()
                    case 1: run.minSize = next(81); run.maxSize = next(80) + 1; run.sync()
                    case 2:
                        if !run.presentation.minimized && !run.presentation.fullScreen && !run.presentation.fullScreenTransitionInFlight {
                            run.resize(next(80) + 1)
                            if next(2) == 0 { run.fit = next(80) + 1; run.sync(); try run.checkInvariants() }
                            run.releaseEdge()
                        }
                    case 3: run.room = next(80) + 1; run.sync()
                    case 4:
                        if run.presentation.canFit { run.reload(next(80) + 1) }
                    case 5:
                        if !run.presentation.fullScreenTransitionInFlight {
                            let zoom = run.canZoom
                            run.change { $0.zoom(canZoom: zoom) }
                        }
                    case 6:
                        if !run.presentation.fullScreenTransitionInFlight { run.change { $0.minimized.toggle() } }
                    case 7: run.change { $0.fullScreenTransitionInFlight = true }
                    case 8:
                        if run.presentation.fullScreenTransitionInFlight {
                            run.change { $0.finishFullScreen(!$0.fullScreen) }
                        }
                    case 9:
                        if run.presentation.canFit { run.saveFrame(next(241)) }
                    case 10:
                        run.detachScreen()
                    default:
                        run.turnQueue.beginApply()
                        if !run.presentation.fullScreenTransitionInFlight { run.change { $0.minimized.toggle() } }
                        run.turnQueue.endApply()
                        if run.needsRefit { run.sync() }
                        while !run.turnQueue.queued.isEmpty { try run.dispatchWindowState() }
                    }
                    try run.checkInvariants()
                }
            }
        },
        Case("WindowFrameModelTests.positionClampsOnNearestDisplay") {
            let primary = NSRect(x: 0, y: 0, width: 800, height: 600)
            let secondary = NSRect(x: -600, y: 0, width: 600, height: 500)
            let frames = [primary, secondary]
            let point = NSPoint(x: -850, y: 620)
            try check(WindowFrame.nearestScreen(to: point, frames: frames) == 1, "Use the nearest display for negative coordinates.")
            let visible = NSRect(x: -600, y: 30, width: 600, height: 450)
            try check(WindowFrame.clampTopLeft(point, frame: NSSize(width: 400, height: 200), visible: visible)
                      == NSPoint(x: -600, y: 480), "Clamp the frame into that display's visible area.")
            try check(WindowFrame.nearestScreen(to: point, frames: []) == nil, "Allow a headless host.")
        },
        Case("WindowFrameModelTests.nativeStyleAndReload") {
            let window = HostWindow(contentRect: NSRect(x: 50, y: 100, width: 360, height: 200),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = HostSplitTests.makeHost(window: window)
            let owner = host.primaryWindow
            let root = element("ui-window", 1, 0)
            host.apply([0] + root + attr("startup-size", "520,460", 1) + attr("resizing", "fixed", 1))
            try check(!window.styleMask.contains(.resizable), "FixedSize should remove the native resize handle.")
            try check(window.collectionBehavior.contains(.fullScreenNone), "FixedSize should disallow a full-screen Space.")
            try check(window.contentView?.frame.size == NSSize(width: 520, height: 460), "Apply opening dimensions on mount.")
            window.setContentSize(NSSize(width: 560, height: 480))
            window.setFrameOrigin(NSPoint(x: 130, y: 120))
            let chosen = window.frame
            host.retire()
            let fresh = Host(windowHost: owner, services: ServiceRegistry())
            defer { fresh.retire() }
            fresh.apply([0] + root + attr("startup-size", "670,580", 1) + attr("startup-position", "centered", 1))
            try check(window.frame == chosen, "Reload should preserve the user's frame.")
            try check(window.styleMask.contains(.resizable), "Reload should still apply the current style.")
            try check(window.collectionBehavior.contains(.fullScreenPrimary), "Resizable should allow a full-screen Space.")
        },
        Case("WindowFrameModelTests.nativeTitleDecodesUTF8AfterPrefix") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let literal = "\u{0301}東京"
            host.apply([0] + element("ui-window", 1, 0) + attr("window-title", "text:\(literal)", 1))
            try check(host.primaryWindow.window.title.utf8.elementsEqual(literal.utf8),
                      "The title should retain the exact UTF-8 sequence after the wire prefix.")
        },
        Case("WindowFrameModelTests.reloadFromPlainRootPreservesFrame") {
            let host = HostSplitTests.makeHost()
            let owner = host.primaryWindow
            let window = owner.window
            host.apply([0] + element("ui-vstack", 1, 0))
            owner.resizeForSpec(NSSize(width: 510, height: 370))
            window.setFrameOrigin(NSPoint(x: 130, y: 120))
            let chosen = window.frame
            host.retire()
            let fresh = Host(windowHost: owner, services: ServiceRegistry())
            defer { fresh.retire() }
            fresh.apply([0] + element("ui-window", 1, 0) + attr("startup-size", "670,580", 1)
                        + attr("startup-position", "centered", 1) + attr("window-title", "text:Declared", 1))
            try check(window.frame == chosen, "Adding a declaration on reload should preserve the user's frame.")
            try check(window.title == "Declared", "The reloaded page should still apply its title.")
        },
        Case("WindowFrameModelTests.directPresentationsStayOutOfLayoutDump") {
            for (elementName, form, count) in [("ui-alert", "(alert ", 1), ("ui-sheet", "(sheet ", 0)] {
                let host = HostSplitTests.makeHost()
                defer { host.retire() }
                host.apply([0] + element("ui-window", 1, 0) + element(elementName, 2, 1), layout: false)
                let dump = host.primaryWindow.dumpWindow()
                try check(dump.filter { $0.contains(form) }.count == count,
                          "A directly wrapped presentation should appear only through the presentation list. \(dump)")
            }
        },
        Case("WindowFrameModelTests.rejectsNestedWindow", fatalMessage: "Ui.window must be the outermost element") {
            HostSplitTests.makeHost().apply([0] + element("ui-vstack", 1, 0) + element("ui-window", 2, 1))
        },
        Case("WindowFrameModelTests.rejectsSiblingWindow", fatalMessage: "Ui.window must be the outermost element") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + element("ui-vstack", 2, 0))
        },
        Case("WindowFrameModelTests.rejectsInvalidBound", fatalMessage: "ui-window: invalid max-size") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + attr("max-size", "-1,2", 1))
        },
    ]

    private final class PresentationWindow: NSWindow {
        var miniaturizedForTest = false
        var visibleForTest = true
        var occludedForTest = false
        var liveResizeForTest = false
        override var isZoomed: Bool { true }
        override var isMiniaturized: Bool { miniaturizedForTest }
        override var isVisible: Bool { visibleForTest }
        override var inLiveResize: Bool { liveResizeForTest }
        override var occlusionState: NSWindow.OcclusionState { occludedForTest ? [] : .visible }
    }

    private static var reports: [QueuedEvent] = []
    private static var reportWords: [String] { reports.map { String(decoding: $0.payload, as: UTF8.self) } }

    private static func withPresentationHost(_ run: (Host, PresentationWindow, AppDelegate) throws -> Void) rethrows {
        _ = NSApplication.shared
        let initialHeap = pageHeap
        let initialLive = pageLive
        defer {
            pageHeap = initialHeap
            pageLive = initialLive
        }
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                WindowFrameModelTests.reports.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        let window = PresentationWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        let host = HostSplitTests.makeHost(window: window)
        let app = AppDelegate(spec: nil)
        app.host = host
        window.delegate = app
        defer {
            window.delegate = nil
            host.stop()
            window.close()
            stub.keys.releaseBytes()
            reports.removeAll()
        }
        host.start()
        try run(host, window, app)
    }

    /// A setup of Metal that ends only when the test lets it.
    private final class HeldSetup: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        private let count = Atomic(0)
        var runs: Int { count.load(ordering: .sequentiallyConsistent) }

        func release() { gate.signal() }
        func wait() {
            count.wrappingAdd(1, ordering: .sequentiallyConsistent)
            gate.wait()
        }
    }

    private static func hasContents(_ surface: DrawingSurface) -> Bool {
        if case .some = surface.layer?.contents { return true }
        return false
    }

    /// Two surfaces with a trail on a stepped clock, the second with a
    /// shader, in a window, and a setup of Metal that waits. The setup stays installed
    /// when the test gives its own hold.
    private static func withHeldSetup(_ make: @escaping @Sendable () throws -> MetalRenderer?, held given: HeldSetup? = nil,
                                      _ run: (Host, [DrawingSurface], HeldSetup) throws -> Void) throws {
        let held = given ?? HeldSetup()
        let setup = MetalSetup.shared, renderer = SurfaceRenderer.choice, clock = FrameClock.shared, manual = clock.manual
        MetalSetup.use(MetalSetup {
            held.wait()
            return try make()
        })
        SurfaceRenderer.choice = .metal
        clock.use(manual: true)
        defer {
            clock.use(manual: manual)
            SurfaceRenderer.choice = renderer
            if given == nil {
                held.release()
                MetalSetup.use(setup)
            }
        }
        try withPresentationHost { host, _, _ in
            var batch = [UInt8(0)] + element("ui-window", 1, 0) + element("ui-vstack", 4, 1)
            for id: UInt32 in [2, 3] {
                batch += element("ui-surface", id, 4) + attr("width", "fixed:40", id) + attr("height", "fixed:30", id)
                batch += attr("scene", "fill adaptive:ff0000:ff0000 rect 20 20 10 10", id) + attr("trail", "trail 100 1 0 0 0", id)
                batch += attr("pacing", "display", id)
            }
            batch += attr("shader-composite", "float4 composite(Frame f, Params p) { return sample(f, f.uv); }", 3)
            host.apply(batch)
            host.primaryWindow.shown()
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
            let surfaces = try [2, 3].map { try require(host.node($0).view as? DrawingSurface, "Missing surface \($0).") }
            try check(surfaces.allSatisfy(\.ticking), "The surfaces are not on the clock.")
            try check(surfaces.allSatisfy { $0.bounds.size == NSSize(width: 40, height: 30) }, "The surfaces have the sizes \(surfaces.map(\.bounds.size)).")
            try run(host, surfaces, held)
        }
    }

    private static func listen(_ name: String, handler: UInt32, on node: UInt32) -> [UInt8] {
        var command: [UInt8] = [11]
        Wire.putU32(&command, node)
        Wire.putU32(&command, handler)
        Wire.putStr(&command, name)
        command.append(0)
        Wire.putU32(&command, 0)
        return command
    }

    private static func mountWindow(_ host: Host, startupSize: String = "fit", startupState: String = "normal",
                                    child: String = "ui-vstack") {
        var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", startupSize, 1)
        batch += attr("startup-state", startupState, 1) + listen("window-state", handler: 7, on: 1) + element(child, 2, 1)
        batch += attr("width", "fixed:320", 2) + attr("height", "fixed:240", 2)
        host.apply(batch)
    }

    private final class FrameWindow: NSWindow {
        var calls: [String] = []
        var savedFrame: NSRect?

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func setFrameUsingName(_ name: NSWindow.FrameAutosaveName) -> Bool {
            calls.append("restore \(name)")
            guard let savedFrame else { return false }
            setFrame(savedFrame, display: false)
            return true
        }

        override func setFrameAutosaveName(_ name: NSWindow.FrameAutosaveName) -> Bool {
            calls.append("autosave \(name)")
            return true
        }
    }

    private static func withFrameHost(storage: LocalStorage? = nil,
                                      run: (Host, FrameWindow) throws -> Void) rethrows {
        let oldRoom = SpecScreen.room
        SpecScreen.room = NSSize(width: 900, height: 700)
        let window = FrameWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let owner = WindowHost(window, frameStorage: storage)
        let host = Host(windowHost: owner)
        if storage != nil { host.drive(SpecSteps("roc-spec 1")) }
        defer {
            host.retire()
            window.close()
            SpecScreen.room = oldRoom
        }
        try run(host, window)
    }

    private static let frameKey = LocalStorage.windowFramePrefix + "main"

    private static func frameBatch(_ name: String, size: String = "fit", startupState: String = "normal") -> [UInt8] {
        commandBatch(element("ui-window", 1, 0), attr("frame-name", name, 1),
                     attr("startup-size", size, 1), attr("startup-position", "27,31", 1),
                     attr("startup-state", startupState, 1),
                     element("ui-vstack", 2, 1), attr("height", "fixed:240", 2))
    }

    private static func moveAndResize(_ host: Host) throws {
        let move = SpecSteps.Line(k: 1, verb: "move-window", fields: ["101", "113"])
        let resize = SpecSteps.Line(k: 2, verb: "window-size", fields: ["540", "430"])
        guard case .next = host.perform(move), case .next = host.perform(resize) else {
            throw ItfProblem("The driven window could not move and resize.")
        }
    }

    private static func checkLiveFrameRestore(_ name: String, storage: LocalStorage? = nil,
                                              save: (NSWindow) -> Void) throws {
        _ = NSApplication.shared
        let display = try require(NSScreen.screens.first, "The live frame test needs a display.")
        let visible = display.visibleFrame
        let width = min(480, visible.width)
        let height = min(360, visible.height)
        let target = NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                            width: width, height: height)
        let window = NSWindow(contentRect: target, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setFrame(target, display: false)
        let saved = window.frame
        save(window)
        window.setFrame(saved.insetBy(dx: 20, dy: 20), display: false)

        let owner = WindowHost(window, frameStorage: storage)
        let host = Host(windowHost: owner)
        defer { host.retire() }
        host.apply(frameBatch(name))
        try check(owner.restoredFromSavedFrame, "The host must restore the saved frame.")
        try check(window.frame == saved, "Restore the saved frame on the live display. \(window.frame) versus \(saved)")
        owner.refit()
        try check(window.frame == saved, "FitContent must preserve the restored frame.")
        let autosaveName = storage == nil ? name : ""
        try check(window.frameAutosaveName == autosaveName, "Use AppKit autosave only for standard storage.")
        host.retire()
        try check(window.frameAutosaveName.isEmpty, "Retirement must release the AppKit autosave name.")
    }

    private static let savedFrameCases: [Case] = [
        Case("WindowFrameModelTests.firstLaunchUsesStartupTest") {
            try withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, window in
                host.apply(frameBatch("main", size: "450,400"))
                try check(!host.primaryWindow.restoredFromSavedFrame, "A new name has no saved frame.")
                try check(window.contentView?.frame.size == NSSize(width: 450, height: 400), "First launch must use the startup size.")
                try check(window.frame.minX == 27 && window.frame.maxY == SpecScreen.frame(for: window).maxY - 31,
                          "First launch must use the startup position.")
                try check(window.calls.isEmpty && !window.isRestorable, "A driven window must opt out of AppKit restoration.")
            }
        },
        Case("WindowFrameModelTests.secondLaunchRestoresTest") {
            let storage = LocalStorage(storage: .ephemeral)
            var saved = NSRect.zero
            try withFrameHost(storage: storage) { host, window in
                host.apply(frameBatch("main", size: "450,400"))
                try moveAndResize(host)
                saved = window.frame
                let position = NSPoint(x: 101, y: SpecScreen.frame(for: window).maxY - 113)
                try check(position == NSPoint(x: saved.minX, y: saved.maxY), "Move and resize must preserve the top-left point.")
                try check(storage.get(frameKey) == window.frameDescriptor, "Driven steps must save the native descriptor.")
            }
            try withFrameHost(storage: storage) { host, window in
                host.apply(frameBatch("main"))
                host.primaryWindow.refit()
                try check(host.primaryWindow.restoredFromSavedFrame && window.frame == saved,
                          "The saved frame must win over startup positioning and FitContent. \(window.frame) versus \(saved)")
                try check(window.calls.isEmpty, "An ephemeral restore must use only LocalStorage.")
            }
            try withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, _ in
                host.apply(frameBatch("main"))
                try check(!host.primaryWindow.restoredFromSavedFrame, "A fresh ephemeral run must not inherit the previous frame.")
            }
        },
        Case("WindowFrameModelTests.drivenSuiteIsolatesSavedFrames") {
            let suite = "org.roc-native-macos.frame-test.\(UUID().uuidString)"
            let defaults = try require(UserDefaults(suiteName: suite), "Could not create the test's defaults suite.")
            defer { defaults.removePersistentDomain(forName: suite) }
            var saved = NSRect.zero
            try withFrameHost(storage: LocalStorage(storage: .suite(suite))) { host, window in
                host.apply(frameBatch("main"))
                try moveAndResize(host)
                saved = window.frame
                try check(window.calls.isEmpty, "Suite runs must avoid AppKit's standard defaults.")
            }
            try withFrameHost(storage: LocalStorage(storage: .suite(suite))) { host, window in
                host.apply(frameBatch("main"))
                try check(host.primaryWindow.restoredFromSavedFrame && window.frame == saved,
                          "The same suite must make its saved frame available to a new run.")
                try check(window.calls.isEmpty, "Suite restoration must avoid AppKit's standard defaults.")
            }
            try withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, _ in
                host.apply(frameBatch("main"))
                try check(!host.primaryWindow.restoredFromSavedFrame, "A separate store must not see the named suite.")
            }
        },
        Case("WindowFrameModelTests.liveSuiteUsesRealDisplay") {
            let name = UUID().uuidString
            let suite = "org.roc-native-macos.frame-test.\(name)"
            let defaults = try require(UserDefaults(suiteName: suite), "Could not create the test's defaults suite.")
            let oldRoom = SpecScreen.room
            defer {
                defaults.removePersistentDomain(forName: suite)
                SpecScreen.room = oldRoom
            }
            SpecScreen.room = NSSize(width: 360, height: 280)
            let settings = Settings(environment: ["ROC_STORAGE_SUITE": suite])
            let storage = LocalStorage(storage: settings.storage, fallback: settings.storageFallback)
            try checkLiveFrameRestore(name, storage: storage) { window in
                storage.set(LocalStorage.windowFramePrefix + name, window.frameDescriptor)
            }
        },
        Case("WindowFrameModelTests.appKitAutosaveRestoresFrame") {
            let name = "roc-native-macos-frame-test-\(UUID().uuidString)"
            defer { NSWindow.removeFrame(usingName: name) }
            try checkLiveFrameRestore(name) { window in
                window.saveFrame(usingName: name)
            }
        },
        Case("WindowFrameModelTests.savedOnDetachedScreenOpensOnScreenTest") {
            let storage = LocalStorage(storage: .ephemeral)
            storage.set(frameKey, "1600 1200 620 440 0 0 2400 1800 ")
            try withFrameHost(storage: storage) { host, window in
                SpecScreen.room = NSSize(width: 500, height: 350)
                host.apply(frameBatch("main", size: "410,305"))
                let screen = SpecScreen.frame(for: window)
                try check(host.primaryWindow.restoredFromSavedFrame && window.frame == screen,
                          "A saved frame from a larger screen must fit the driven screen. \(window.frame) versus \(screen)")
            }
        },
        Case("WindowFrameModelTests.savedSmallerThanContentGrowsTest") {
            let storage = LocalStorage(storage: .ephemeral)
            storage.set(frameKey, "100 100 200 100 0 0 900 728 ")
            try withFrameHost(storage: storage) { host, window in
                host.apply(frameBatch("main", size: "600,500") + attr("min-size", "450,320", 1)
                           + attr("max-size", "500,400", 1))
                try check(window.contentView?.frame.size == NSSize(width: 450, height: 320),
                          "The current fitting minimum and explicit limits must clamp the saved size.")
                try check(window.frame.minX == 100 && window.frame.maxY == window.frame.height,
                          "Keep the saved top-left, adjusting only when the larger frame would extend beyond the screen.")
            }
        },
        Case("WindowFrameModelTests.reloadRestoresTest") {
            let storage = LocalStorage(storage: .ephemeral)
            try withFrameHost(storage: storage) { host, window in
                host.apply(frameBatch("main", size: "450,400"))
                try moveAndResize(host)
                let saved = window.frame
                let owner = host.primaryWindow
                host.retire()
                let replacement = Host(windowHost: owner)
                defer { replacement.retire() }
                replacement.drive(SpecSteps("roc-spec 1"), reloading: true)
                replacement.apply(frameBatch("main", size: "750,530"))
                try check(owner.restoredFromSavedFrame && window.frame == saved,
                          "Release the retired page's claim and restore its stored frame when the same name mounts again.")
                try check(window.calls.isEmpty, "Reload in a driven run must avoid AppKit defaults.")
            }
        },
        Case("WindowFrameModelTests.restoresBeforeAttachingLiveAutosave") {
            try withFrameHost { host, window in
                window.savedFrame = NSRect(x: 100, y: 100, width: 430, height: 390)
                host.apply(frameBatch("main"))
                try check(window.calls == ["restore main", "autosave main"] && host.primaryWindow.restoredFromSavedFrame,
                          "Check for a saved frame before reserving the AppKit autosave name.")
                host.apply([0] + attr("frame-name", "other", 1))
                try check(window.calls == ["restore main", "autosave main"], "Read the name once when the window mounts.")
                let owner = host.primaryWindow
                host.retire()
                let replacement = Host(windowHost: owner)
                defer { replacement.retire() }
                replacement.apply(frameBatch("main"))
                try check(window.calls == ["restore main", "autosave main", "autosave ", "restore main", "autosave main"],
                          "Detach the autosave name before the next page restores it.")
            }
        },
        Case("WindowFrameModelTests.remembersNormalFrameBeforePresentation") {
            for state in ["full-screen", "zoomed"] {
                let storage = LocalStorage(storage: .ephemeral)
                storage.set(frameKey, "100 200 500 400 0 0 900 728 ")
                try withFrameHost(storage: storage) { host, window in
                    host.apply(frameBatch("main", startupState: state))
                    let remembered = window.frame
                    host.primaryWindow.shown()
                    try check(host.primaryWindow.state.rawValue == state, "The startup presentation must follow restore.")
                    try check(window.frame == SpecScreen.frame(for: window),
                              "A presented window must fill the driven screen at its top-left.")
                    host.primaryWindow.setSpecWindowState(.normal)
                    try check(window.frame == remembered, "Leaving presentation must return to the remembered normal frame.")
                }
            }
        },
        Case("WindowFrameModelTests.rejectsEmptyFrameName", fatalMessage: "Ui.window: frame name must not be empty") {
            withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, _ in host.apply(frameBatch("")) }
        },
        Case("WindowFrameModelTests.rejectsDuplicateSiblingFrameName", fatalMessage: "Ui.window: frame name \"main\" is already in use") {
            withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, _ in
                host.apply(frameBatch("main") + element("ui-window", 3, 0) + attr("frame-name", "main", 3))
            }
        },
        Case("WindowFrameModelTests.rejectsDuplicateFrameName", fatalMessage: "Ui.window: frame name \"main\" is already in use") {
            withFrameHost(storage: LocalStorage(storage: .ephemeral)) { host, _ in
                host.apply(frameBatch("main"))
                withFrameHost(storage: LocalStorage(storage: .ephemeral)) { other, _ in other.apply(frameBatch("main")) }
            }
        },
    ]

    private static let presentationCases: [Case] = [
        Case("WindowFrameModelTests.opensZoomedThenContentGrowsTest") {
            try withPresentationHost { host, window, _ in
                let virtualRoom = SpecScreen.room
                defer { SpecScreen.room = virtualRoom }
                SpecScreen.room = NSSize(width: 580, height: 440)
                host.drive(SpecSteps("roc-spec 1"))
                mountWindow(host, startupSize: "420,300", startupState: "zoomed")
                let owner = host.primaryWindow
                owner.shown()
                owner.shown()
                let resizes = owner.work.windowResize
                host.apply([0] + attr("height", "fixed:500", 2))
                try check(owner.state == .zoomed && reportWords == ["zoomed"], "Apply and report Zoomed once.")
                try check(host.root.item?.stack?.top == 20, "Zoom should retain the window margin.")
                try check(owner.dumpWindow().first?.contains(" :height 440 :state zoomed") == true,
                          "Dump the virtual zoomed state and frame.")
                try check(window.contentView?.frame.size == SpecScreen.room && owner.work.windowResize == resizes,
                          "Content growth must leave the zoomed frame alone. Saw \(String(describing: window.contentView?.frame.size)).")
                try check(owner.document.frame.height > owner.page.contentView.frame.height,
                          "Content taller than the zoomed window should scroll.")
                try check(window.contentMinSize.height >= 440, "Keep updating content limits while zoomed.")
                let step = SpecSteps.Line(k: 1, verb: "set-window-state", fields: ["normal"])
                guard case .next = host.perform(step) else { throw ItfProblem("Spec could not restore the window.") }
                try check(owner.state == .normal && reportWords == ["zoomed", "normal"], "The spec step must restore and report Normal.")
            }
        },
        Case("WindowFrameModelTests.fullScreenExitRefitsTest") {
            try withPresentationHost { host, window, app in
                mountWindow(host)
                let owner = host.primaryWindow
                owner.shown()
                let original = window.contentView?.frame.size
                let resizes = owner.work.windowResize
                let page = try require(host.root.item, "Missing the window's layout stack.")
                let note = Notification(name: NSWindow.didResizeNotification, object: window)
                app.windowWillEnterFullScreen(note)
                host.apply([0] + attr("height", "fixed:380", 2))
                try check(owner.work.windowResize == resizes, "Fitting must wait through full-screen entry.")
                // AppKit changes the native frame before confirming the move into full screen.
                let fullScreen = NSSize(width: 580, height: 440)
                window.setContentSize(fullScreen)
                app.windowDidEnterFullScreen(note)
                app.windowDidEnterFullScreen(note)
                try check(page.stack?.top == 0 && page.stack?.leading == 0, "Remove the window margin in full screen.")
                app.windowWillExitFullScreen(note)
                host.apply([0] + attr("height", "fixed:420", 2))
                try check(window.contentView?.frame.size == fullScreen && owner.work.windowResize == resizes,
                          "Fitting must wait through full-screen exit. Saw \(String(describing: window.contentView?.frame.size)).")
                app.windowDidExitFullScreen(note)
                try check(page.stack?.top == 20 && page.stack?.leading == 20, "Restore the window margin after full screen.")
                try check(window.contentView?.frame.height == (original?.height ?? 0) + 180,
                          "A normal window must refit after the transition.")
                try check(reportWords == ["normal", "full-screen", "normal"], "Report each completed full-screen transition once.")
            }
        },
        Case("WindowFrameModelTests.zoomedThenMinimizedThenRestoredTest") {
            try withPresentationHost { host, window, app in
                mountWindow(host, startupSize: "420,300")
                host.primaryWindow.shown()
                let note = Notification(name: NSWindow.didResizeNotification, object: window)
                _ = app.windowShouldZoom(window, toFrame: window.frame)
                try MainLoop.wait { reportWords.last == "zoomed" }
                app.windowDidResize(note)
                try check(host.primaryWindow.state == .zoomed, "An animated resize must leave explicit zoom state set.")
                window.miniaturizedForTest = true
                app.windowDidMiniaturize(note)
                try check(host.primaryWindow.state == .minimized, "Miniaturization must take precedence over zoom.")
                window.miniaturizedForTest = false
                app.windowDidDeminiaturize(note)
                try check(host.primaryWindow.state == .zoomed, "Restore the underlying zoom state.")
                window.liveResizeForTest = true
                app.windowDidResize(note)
                try MainLoop.wait { reportWords.last == "normal" }
                try check(host.primaryWindow.state == .normal, "A live user resize should clear zoom.")
                window.liveResizeForTest = false
                _ = app.windowShouldZoom(window, toFrame: window.frame)
                try MainLoop.wait { reportWords.last == "zoomed" }
                app.windowDidEndLiveResize(note)
                try MainLoop.wait { reportWords.last == "normal" }
                try check(reportWords == ["normal", "zoomed", "minimized", "zoomed", "normal", "zoomed", "normal"],
                          "Native callbacks must report zoom, minimization and both ways of ending a live resize.")
            }
        },
        Case("WindowFrameModelTests.draggedWindowKeepsItsSizeTest") {
            for declared in [true, false] {
                try withPresentationHost { host, window, app in
                    let page: UInt32 = declared ? 2 : 1
                    var batch: [UInt8] = [0] + (declared ? element("ui-window", 1, 0) : [])
                    batch += element("ui-vstack", page, declared ? 1 : 0)
                    batch += element("ui-vstack", 3, page) + attr("width", "fixed:400", 3) + attr("height", "fixed:240", 3)
                    host.apply(batch)
                    let owner = host.primaryWindow
                    owner.shown()
                    @MainActor func turn(width: Int) { host.apply([0] + attr("width", "fixed:\(width)", 3)) }
                    turn(width: 420)
                    let fit = owner.usableContentSize
                    try check(fit.width == 460, "Until a drag the window follows its content, but it is \(fit).")
                    window.liveResizeForTest = true
                    app.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: window))
                    var asked = fit
                    for more in [40.0, 90, 160, 120, 30] {
                        asked = NSSize(width: fit.width + more, height: fit.height + (declared ? more : 0))
                        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: asked)).size
                        window.setFrame(NSRect(origin: window.frame.origin, size: app.windowWillResize(window, to: frame)), display: false)
                        for width in [380, 420] {
                            turn(width: width)
                            try check(owner.usableContentSize == asked,
                                      "In a drag to \(asked), a turn gave the window the size \(owner.usableContentSize).")
                        }
                    }
                    turn(width: 600)
                    try check(owner.usableContentSize == asked, "A turn sized a window whose edge is held to \(owner.usableContentSize).")
                    window.liveResizeForTest = false
                    app.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
                    try MainLoop.wait { owner.usableContentSize == NSSize(width: 640, height: asked.height) }
                    turn(width: 380)
                    // Without a declaration the window goes back to the width that the person gave it.
                    try check(owner.usableContentSize == NSSize(width: declared ? 640 : asked.width, height: asked.height),
                              "After the drag, content that shrank gave the window the size \(owner.usableContentSize).")
                }
            }
        },
        Case("WindowFrameModelTests.tiledWindowKeepsItsSizeTest") {
            try withPresentationHost { host, window, app in
                var batch: [UInt8] = [0] + element("ui-window", 1, 0) + element("ui-vstack", 2, 1)
                batch += attr("width", "fixed:400", 2) + attr("height", "fixed:240", 2)
                host.apply(batch)
                let owner = host.primaryWindow
                owner.shown()
                let displays = owner.displays, screen = Notification(name: NSWindow.didEnterFullScreenNotification, object: window)
                let note = Notification(name: NSApplication.didChangeScreenParametersNotification)
                // AppKit's setFrame tells the delegate of a new size without a live resize.
                @MainActor func resize(_ width: CGFloat, _ height: CGFloat) {
                    window.setFrame(window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height)), display: false)
                }
                @MainActor func turn(width: Int) { host.apply([0] + attr("width", "fixed:\(width)", 2)) }
                @MainActor func follows(after what: String) throws {
                    for width in [410, 400] {
                        turn(width: width)
                        try check(owner.usableContentSize == NSSize(width: width + 40, height: 280),
                                  "After \(what) the window no longer follows its content: \(owner.usableContentSize).")
                    }
                }
                try follows(after: "it opened")
                owner.zoomStarts()
                resize(700, 500)
                owner.zoomEnded()
                try follows(after: "a zoom")
                app.windowWillEnterFullScreen(screen)
                resize(700, 500)
                app.windowDidEnterFullScreen(screen)
                app.windowWillExitFullScreen(screen)
                resize(690, 490)
                app.windowDidExitFullScreen(screen)
                try MainLoop.wait { owner.state == .normal && owner.usableContentSize == NSSize(width: 440, height: 280) }
                try follows(after: "full screen")
                owner.displays = []
                resize(700, 500)
                app.applicationDidChangeScreenParameters(note)
                try MainLoop.wait { owner.displays == displays }
                try follows(after: "a change of displays")

                resize(700, 500)
                turn(width: 410)
                try check(owner.usableContentSize == NSSize(width: 700, height: 500), "A turn took the size of a tile back: \(owner.usableContentSize).")
                turn(width: 760)
                try check(owner.usableContentSize == NSSize(width: 800, height: 500), "A tiled window did not grow for its content: \(owner.usableContentSize).")
            }
        },
        Case("WindowFrameModelTests.zoomLeavesFitContentWindowTest") {
            try withPresentationHost { host, window, app in
                mountWindow(host)
                host.primaryWindow.shown()
                let originalHeight = window.contentView?.frame.height ?? 0
                let standard = app.windowWillUseStandardFrame(window, defaultFrame: NSRect(x: 0, y: 0, width: 700, height: 600))
                try check(window.isZoomed && standard.size == window.frame.size, "At rest the returned standard frame equals the fit frame.")
                _ = app.windowShouldZoom(window, toFrame: standard)
                app.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
                host.apply([0] + attr("height", "fixed:370", 2))
                try check(host.primaryWindow.state == .normal && reportWords == ["normal"], "Content-fit zoom should report only Normal.")
                try check(window.contentView?.frame.height == originalHeight + 130, "Content-fit windows must keep fitting after zoom.")
            }
        },
        Case("WindowFrameModelTests.chosenSizeHoldsForNewScrollAreas") {
            // The size of the app, and one of a person, on a page that then gets two scroll areas.
            for byPerson in [false, true] {
                try withPresentationHost { host, window, _ in
                    mountWindow(host, startupSize: byPerson ? "fit" : "500,300")
                    let owner = host.primaryWindow
                    owner.shown()
                    if byPerson { window.setContentSize(NSSize(width: 500, height: 300)) }
                    var next: [UInt8] = [0] + AlertTests.remove(2)
                    next += element("ui-vstack", 4, 1)
                    next += attr("height", "fill", 4)
                    next += element("ui-scroll", 3, 4)
                    next += attr("opening-height", "400", 3)
                    next += attr("height", "fill", 3)
                    host.apply(next)
                    try check(owner.usableContentSize == NSSize(width: 500, height: 300),
                              "A new scroll area made the window \(owner.usableContentSize.height) points high, \(byPerson ? "after a person" : "after the app") chose 300.")
                    host.apply([0] + attr("height", "fixed:350", 4))
                    try check(owner.usableContentSize.height >= 350, "The window did not grow for content that needs more room.")
                }
            }
        },
        Case("WindowFrameModelTests.chosenSizeHoldsAtOpening") {
            var page: [UInt8] = element("ui-vstack", 2, 1)
            page += attr("height", "fill", 2)
            page += element("ui-scroll", 3, 2)
            page += attr("opening-height", "400", 3)
            page += attr("height", "fill", 3)
            for (size, saved) in [("fit", true), ("500,300", false), ("fit", false)] {
                try withFrameHost { host, window in
                    if saved { window.savedFrame = NSRect(x: 100, y: 100, width: 500, height: 300) }
                    host.apply(commandBatch(element("ui-window", 1, 0), attr("frame-name", "main", 1), attr("startup-size", size, 1),
                                            page))
                    let height = host.primaryWindow.usableContentSize.height
                    if saved {
                        try check(window.frame.height == 300, "A remembered window of 300 points came back \(window.frame.height) points high.")
                    } else {
                        try check(size == "fit" ? height >= 400 : height == 300, "With the size \(size) the window opened \(height) points high.")
                    }
                }
            }
        },
        Case("WindowFrameModelTests.restoresAfterFitContentBecomesRigidTest") {
            try withPresentationHost { host, window, app in
                mountWindow(host, child: "ui-scroll")
                let owner = host.primaryWindow
                owner.shown()
                try check(owner.flexible && app.windowShouldZoom(window, toFrame: window.frame),
                          "FitContent with a scroll area should allow zoom.")
                host.apply([0] + AlertTests.remove(2) + element("ui-vstack", 3, 1) + attr("height", "fixed:270", 3))
                try check(!owner.flexible && owner.state == .zoomed, "Replacing the scroll area should keep the window zoomed.")
                try check(app.windowShouldZoom(window, toFrame: window.frame), "A zoomed window must let the user restore it after the layout changes.")
                try MainLoop.wait { reportWords == ["normal", "zoomed", "normal"] }
                try check(owner.state == .normal && reportWords == ["normal", "zoomed", "normal"], "Report both sides of the zoom transition.")
                try check(window.contentView?.frame.height == owner.page.fit().height,
                          "After restore the now rigid page should fit its new content.")
            }
        },
        Case("WindowFrameModelTests.repeatZoomAfterSpecWindowBecomesRigid") {
            try withPresentationHost { host, window, _ in
                host.drive(SpecSteps("roc-spec 1"))
                mountWindow(host, startupState: "zoomed", child: "ui-scroll")
                let owner = host.primaryWindow
                owner.shown()
                let frame = window.frame
                host.apply([0] + AlertTests.remove(2) + element("ui-vstack", 3, 1) + attr("height", "fixed:270", 3))
                try check(!owner.flexible && owner.state == .zoomed, "A rigid replacement must leave the spec window zoomed.")
                let again = SpecSteps.Line(k: 1, verb: "set-window-state", fields: ["zoomed"])
                guard case .next = host.perform(again) else { throw ItfProblem("Could not repeat a zoom request.") }
                try check(owner.state == .zoomed && reportWords == ["zoomed"] && window.frame == frame,
                          "Requesting the current zoom must retain its frame without another report.")
                owner.setSpecWindowState(.normal)
                owner.setSpecWindowState(.zoomed)
                try check(owner.state == .normal && reportWords == ["zoomed", "normal"],
                          "After restoration a rigid FitContent page must decline a fresh zoom.")
            }
        },
        Case("WindowFrameModelTests.fullScreenOnlyRemovesSyntheticPadding") {
            try withPresentationHost { host, window, _ in
                let virtualRoom = SpecScreen.room
                defer { SpecScreen.room = virtualRoom }
                SpecScreen.room = NSSize(width: 580, height: 440)
                host.drive(SpecSteps("roc-spec 1"))
                mountWindow(host, startupSize: "420,300")
                var batch = [UInt8(0)] + attr("width", "fill", 2) + attr("height", "fill", 2)
                batch += attr("padding", "8 9 10 11", 2) + element("ui-surface", 3, 2)
                batch += attr("width", "fill", 3) + attr("height", "fill", 3)
                host.apply(batch)
                host.primaryWindow.shown()
                let stack = try require(host.node(2).view as? Stack, "Missing the app's padded stack.")
                let surface = try require(host.node(3).view as? DrawingSurface, "Missing the app's drawing surface.")
                for (state, margin) in [("full-screen", 0.0), ("zoomed", 40.0), ("normal", 40.0)] {
                    let step = SpecSteps.Line(k: 1, verb: "set-window-state", fields: [state])
                    guard case .next = host.perform(step) else { throw ItfProblem("Spec could not set \(state).") }
                    window.contentView?.layoutSubtreeIfNeeded()
                    let width = window.contentView?.frame.width ?? 0
                    try check(stack.frame.width == width - margin, "The synthetic margin must follow presentation in \(state).")
                    try check(host.node(2).item?.stack?.leading == 9 && surface.frame.width == stack.frame.width - 20,
                              "The app's own padding must still inset the surface in \(state).")
                }
            }
        },
        Case("WindowFrameModelTests.stateChangesDuringBatchTest") {
            try withPresentationHost { host, window, app in
                mountWindow(host, startupSize: "420,300")
                host.primaryWindow.shown()
                let note = Notification(name: NSWindow.didResizeNotification, object: window)
                host.turnQueue.beginApply()
                _ = app.windowShouldZoom(window, toFrame: window.frame)
                app.windowDidMiniaturize(note)
                app.windowDidMiniaturize(note)
                app.windowDidDeminiaturize(note)
                let queued = host.turnQueue.queued
                host.turnQueue.endApply()
                try check(reportWords == ["normal"] && queued.count == 3, "Native changes during a batch must queue once per transition.")
                app.windowDidMiniaturize(note)
                try check(reportWords == ["normal", "zoomed", "minimized", "zoomed", "minimized"] && reports.allSatisfy { $0.node == 1 && $0.handler == 7 },
                          "Deliver the queued UTF-8 states to the window listener in order.")
            }
        },
        Case("WindowFrameModelTests.displayLinksPauseAndResume") {
            try withPresentationHost { host, window, app in
                let renderer = SurfaceRenderer.choice
                SurfaceRenderer.choice = .cg
                defer { SurfaceRenderer.choice = renderer }
                mountWindow(host, child: "ui-surface")
                host.apply([0] + attr("pacing", "display", 2))
                let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                let note = Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window)
                host.primaryWindow.shown()
                try check(surface.ticking, "The visible display-paced surface should start its clock.")
                window.miniaturizedForTest = true
                app.windowDidMiniaturize(note)
                try check(!surface.ticking, "Minimization should stop display pacing.")
                window.miniaturizedForTest = false
                app.windowDidDeminiaturize(note)
                try check(surface.ticking, "Deminiaturization should resume display pacing.")
                window.occludedForTest = true
                app.windowDidChangeOcclusionState(note)
                try check(!surface.ticking, "Occlusion should stop interactive display pacing.")
                window.occludedForTest = false
                app.windowDidChangeOcclusionState(note)
                try check(surface.ticking, "Visible occlusion state should resume display pacing.")
                host.drive(SpecSteps("roc-spec 1"))
                window.occludedForTest = true
                app.windowDidChangeOcclusionState(note)
                try check(surface.ticking, "A driven surface should keep ticking while occluded.")
                window.visibleForTest = false
                app.windowDidChangeOcclusionState(note)
                try check(!surface.ticking, "Even driven surfaces must pause in an invisible window.")
            }
        },
        Case("WindowFrameModelTests.ambientSurfacesStandStill") {
            try withPresentationHost { host, window, app in
                let renderer = SurfaceRenderer.choice, facts = AmbientMotion.shared.facts
                SurfaceRenderer.choice = .cg
                defer {
                    SurfaceRenderer.choice = renderer
                    AmbientMotion.shared.set(facts)
                }
                AmbientMotion.shared.set(.init())
                mountWindow(host, child: "ui-surface")
                host.apply([0] + attr("pacing", "ambient", 2))
                let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                host.primaryWindow.shown()
                for (reduces, saves) in [(false, false), (true, false), (true, true), (false, true), (false, false)] {
                    AmbientMotion.shared.set(.init(reducesMotion: reduces, savesPower: saves))
                    try check(surface.ticking == !(reduces || saves), "Reduce Motion \(reduces) and Low Power Mode \(saves): ticks \(surface.ticking).")
                }
                try check(surface.frameRate == 30, "An ambient surface draws \(String(describing: surface.frameRate)) frames a second.")
                window.occludedForTest = true
                app.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
                AmbientMotion.shared.set(.init(savesPower: true))
                AmbientMotion.shared.set(.init())
                try check(!surface.ticking, "The end of Low Power Mode started a surface that nobody sees.")
                window.occludedForTest = false
                app.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
                AmbientMotion.shared.set(.init(reducesMotion: true))
                host.apply([0] + attr("pacing", "display", 2))
                try check(surface.ticking && surface.frameRate == nil, "Display pacing does not follow Reduce Motion.")
            }
        },
        Case("WindowFrameModelTests.metalDrawsAgainAfterOcclusion") {
            guard let made = try SurfaceMetalTests.readyRenderer() else { return }
            try withPresentationHost { host, window, app in
                let renderer = SurfaceRenderer.choice
                SurfaceRenderer.choice = .metal
                let layers = HeldLayers(), setup = MetalSetup.shared
                MetalSetup.use(MetalSetup(makeLayer: layers.make) { made })
                defer {
                    SurfaceRenderer.choice = renderer
                    MetalSetup.use(setup)
                }
                mountWindow(host, child: "ui-surface")
                host.apply([0] + attr("pacing", "display", 2))
                let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                surface.setFrameSize(NSSize(width: 40, height: 30))
                host.primaryWindow.shown()
                try MainLoop.wait { !MetalSetup.shared.isMaking }
                try check(surface.metal != nil, "The visible surface did not choose Metal.")
                // The display's own ticks may come between the test's.
                @MainActor func sendFrame(_ time: Double) throws {
                    try MainLoop.wait {
                        surface.tick(at: time, link: (time - 0.016, time))
                        return surface.metal?.awaiting == 1 && surface.metal?.inFlight == 0
                    }
                }
                try sendFrame(1)
                try require(layers.last.held.last, "The first frame used no drawable.").release()
                try MainLoop.wait { surface.metal?.hasShown == true }
                try sendFrame(1.005)
                surface.tick(at: 1.01, link: (1, 1.01))
                try check(surface.metal?.target?.hasHistory == true, "A skipped frame took the last picture with it.")
                // A new size has its frame in the same transaction, also while the last frame is on its way.
                let layer = layers.last
                for step in 1...3 {
                    let held = layer.held.count
                    surface.setFrameSize(NSSize(width: 40 + 10 * step, height: 30))
                    surface.updateLayer()
                    let isDrawn = surface.metal?.target?.hasHistory == true && surface.metal?.target?.width == (40 + 10 * step) * Int(surface.metal?.target?.scale ?? 0)
                    if step == 1 {
                        try check(isDrawn && layer.held.count == held + 1 && layer.presentsWithTransaction, "The new size had no frame of its own in its transaction.")
                    } else {
                        try check(!isDrawn && layer.held.count == held, "A third frame was queued for size \(step), where the main thread could wait.")
                    }
                    try check(surface.metal?.awaiting == 2 && layer.waitedOnMain == 0, "Size \(step) has \(surface.metal?.awaiting ?? 0) frames on their way, not 2.")
                }
                // The later frame says that the display is done with the earlier one too.
                try require(layer.held.last, "The new size used no drawable.").release()
                try MainLoop.wait { surface.metal?.isSettled == true }
                try sendFrame(1.02)
                try check(!layer.presentsWithTransaction, "A frame of the clock waited for a transaction.")
                let note = Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window)
                window.occludedForTest = true
                app.windowDidChangeOcclusionState(note)
                try check(surface.metal == nil, "A covered surface kept its layer.")
                window.occludedForTest = false
                app.windowDidChangeOcclusionState(note)
                // Each of these may mean that the display let go of a frame
                // that it never reports.
                var time = 2.0
                @MainActor func drawsAgain(after name: String, _ returned: () -> Void) throws {
                    try sendFrame(time)
                    let count = layers.all.count
                    returned()
                    try check(layers.all.count == count, "The surface gave up a frame at once after \(name).")
                    try MainLoop.wait {
                        surface.tick(at: time, link: (time - 0.016, time))
                        return layers.all.count > count
                    }
                    try check(layers.all.count == count + 1, "The surface took \(layers.all.count - count) layers after \(name).")
                    time += 1
                }
                let center = NSWorkspace.shared.notificationCenter
                try drawsAgain(after: "the window changed its screen") { app.windowDidChangeScreen(note) }
                try drawsAgain(after: "the screens changed") { app.applicationDidChangeScreenParameters(note) }
                try drawsAgain(after: "the app became active") { app.applicationDidBecomeActive(note) }
                try drawsAgain(after: "a live resize ended") { surface.viewDidEndLiveResize() }
                try drawsAgain(after: "the displays woke") { center.post(name: NSWorkspace.screensDidWakeNotification, object: nil) }
                try drawsAgain(after: "the session came back") { center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil) }
                try sendFrame(time)
                let clock = FrameClock.shared
                try check(!clock.manual, "The test needs the display's clock.")
                clock.use(manual: true)
                defer { clock.use(manual: false) }
                try check(surface.metal?.awaiting == 0, "The stepped clock waits for a frame of the display.")
            }
        },
        Case("WindowFrameModelTests.aTextLeavesMetalAndIsDrawn") {
            guard let made = try SurfaceMetalTests.readyRenderer() else { return }
            for pacing in ["on-demand", "display"] {
                try withPresentationHost { host, _, _ in
                    let renderer = SurfaceRenderer.choice, layers = HeldLayers(), setup = MetalSetup.shared
                    SurfaceRenderer.choice = .metal
                    MetalSetup.use(MetalSetup(makeLayer: layers.make) { made })
                    defer {
                        SurfaceRenderer.choice = renderer
                        MetalSetup.use(setup)
                    }
                    mountWindow(host, child: "ui-surface")
                    host.apply([0] + attr("shader-composite", "float4 composite(Frame f, Params p) { return opaque(float3(1.0, 0.0, 0.0)); }", 2) + attr("pacing", pacing, 2))
                    let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                    surface.setFrameSize(NSSize(width: 40, height: 30))
                    host.primaryWindow.shown()
                    try MainLoop.wait { surface.metal != nil && surface.shaderWord == "running" }
                    // A full block covers the middle of its box.
                    host.apply([0] + attr("scene", "text 20 15 20 any regular proportional center adaptive:0000ff:0000ff \u{2588}", 2))
                    try MainLoop.wait { surface.shaderWord == "fallback" }
                    try check(surface.metal == nil, "Metal still draws a scene with a text, \(pacing).")
                    if surface.ticking { surface.tick(at: 1) }
                    let found = surface.probe(20, 15)
                    try check(found[2] > 90 && found[0] < 10 && found[3] > 90, "The text is \(found), \(pacing).")
                    host.apply([0] + attr("scene", "", 2))
                    try MainLoop.wait { surface.metal != nil && surface.shaderWord == "running" }
                }
            }
        },
        Case("WindowFrameModelTests.metalDrawsOnDemand") {
            guard let made = try SurfaceMetalTests.readyRenderer() else { return }
            try withPresentationHost { host, window, app in
                let renderer = SurfaceRenderer.choice
                SurfaceRenderer.choice = .metal
                let layers = HeldLayers(), setup = MetalSetup.shared
                MetalSetup.use(MetalSetup(makeLayer: layers.make) { made })
                defer {
                    SurfaceRenderer.choice = renderer
                    MetalSetup.use(setup)
                }
                mountWindow(host, child: "ui-surface")
                host.apply([0] + attr("shader-composite", "float4 composite(Frame f, Params p) { return opaque(float3(1.0, 0.0, 0.0)); }", 2))
                let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                surface.setFrameSize(NSSize(width: 40, height: 30))
                host.primaryWindow.shown()
                /// The repaint that AppKit makes when one was asked for.
                @MainActor func repaint() {
                    // A window that was never on a screen does not clear this.
                    if surface.needsDisplay { surface.display() }
                }
                @MainActor func drawn(_ count: Int, _ what: String) throws {
                    try MainLoop.wait {
                        repaint()
                        return surface.frames >= count && surface.metal?.inFlight == 0
                    }
                    MainLoop.turn()
                    repaint()
                    try check(surface.frames == count, "\(what): \(surface.frames) frames, not \(count).")
                }
                @MainActor func arrives(shown: Bool = true) throws {
                    let frame = try require(layers.last.held.last, "The frame used no drawable.")
                    layers.last.forget()
                    frame.release(shown: shown)
                    try MainLoop.wait { surface.metal?.awaiting == 0 }
                }
                @MainActor func change() { host.apply([0] + attr("scene", "fill adaptive:ff0000:ff0000 rect 0 0 \(surface.frames + 1) 10", 2)) }
                try drawn(1, "The first picture")
                try check(!surface.ticking && surface.shaderWord == "running", "The surface is \(surface.shaderWord ?? "without a shader").")

                // The change comes while the display holds the last frame.
                let asked = layers.asked
                surface.setFrameSize(NSSize(width: 50, height: 30))
                try drawn(1, "A frame that has to wait")
                try check(layers.asked == asked, "The surface asked for a drawable while the last frame was on its way.")
                try arrives()
                try drawn(2, "The frame that waited")
                let size = Int(50 * (surface.metal?.target?.scale ?? 0))
                try check(layers.last.held.last?.texture.width == size, "The frame is \(layers.last.held.last?.texture.width ?? 0) pixels wide, not \(size).")
                try arrives()
                surface.needsDisplay = true
                try drawn(2, "A repaint")

                // One lost frame is drawn again, and a second waits.
                change()
                try drawn(3, "A change")
                try arrives(shown: false)
                try drawn(4, "A lost frame")
                try arrives(shown: false)
                try drawn(4, "A frame lost twice")
                app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
                try drawn(5, "The display that is back")

                // Nobody sees a covered window. Its layer never says what
                // became of the frame on its way.
                let note = Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window)
                window.occludedForTest = true
                app.windowDidChangeOcclusionState(note)
                change()
                try drawn(5, "A covered window")
                try check(surface.metal != nil, "A covered surface let go of its picture.")
                window.occludedForTest = false
                app.windowDidChangeOcclusionState(note)
                try drawn(6, "An uncovered window")
                try check(layers.waitedOnMain == 0, "The main thread waited for a drawable.")

                // The GPU stopped the shader. The same source stays away.
                try arrives()
                surface.metal?.onShaderFault?("the test's fault")
                try drawn(7, "The picture without its shader")
                host.apply([0] + attr("shader-params", "level 0.5", 2))
                MainLoop.turn()
                surface.updateTicking()
                try check(surface.shaderWord == "failed", "A shader that the GPU stopped is \(surface.shaderWord ?? "gone").")
            }
        },
        Case("WindowFrameModelTests.aCoveredSurfaceDrawsWithoutMetal") {
            try withPresentationHost { host, window, app in
                let renderer = SurfaceRenderer.choice, setup = MetalSetup.shared
                SurfaceRenderer.choice = .metal
                MetalSetup.use(MetalSetup { nil })
                defer {
                    SurfaceRenderer.choice = renderer
                    MetalSetup.use(setup)
                }
                window.occludedForTest = true
                mountWindow(host, child: "ui-surface")
                host.apply([0] + attr("shader-composite", "float4 composite(Frame f, Params p) { return sample(f, f.uv); }", 2))
                let surface = try require(host.node(2).view as? DrawingSurface, "Missing native drawing surface.")
                surface.setFrameSize(NSSize(width: 40, height: 30))
                host.primaryWindow.shown()
                try MainLoop.wait { !MetalSetup.shared.isMaking }
                surface.needsDisplay = false
                window.occludedForTest = false
                app.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
                try check(surface.needsDisplay && surface.shaderWord == "fallback", "The uncovered surface asks for no picture.")
                surface.display()
                try check(surface.frames == 1, "The uncovered surface drew \(surface.frames) frames.")
            }
        },
        Case("WindowFrameModelTests.aLongSurfaceFitsATexture") {
            let scale = DrawingSurface.metalScale
            try check(scale(800, 600, 2) == 2 && scale(8_192, 10, 2) == 2 && scale(0, 0, 2) == 2, "A surface that fits lost pixels.")
            for (width, height) in [(9_000.0, 40.0), (40.0, 9_000.0), (100_000.0, 70_000.0)] {
                let fits = scale(width, height, 2)
                try check(fits < 2 && (max(width, height) * fits).rounded() == 16_384, "\(width) x \(height) points draw at \(fits).")
            }
        },
        Case("WindowFrameModelTests.surfacesDrawWhileMetalIsSetUp") {
            guard let renderer = try SurfaceMetalTests.readyRenderer() else { return }
            try withHeldSetup({ renderer }) { host, surfaces, held in
                // The trail of a figure that is no longer in the scene.
                for surface in surfaces { surface.tick(at: 1) }
                for (id, _) in surfaces.enumerated() { host.apply([0] + attr("scene", "fill adaptive:0000ff:0000ff rect 0 0 10 10", UInt32(id + 2))) }
                for surface in surfaces { surface.tick(at: 1.1) }
                try check(surfaces.allSatisfy { $0.metal == nil } && surfaces[0].frames == 2, "The surface did not draw while Metal was set up.")
                try check(surfaces[1].frames == 0 && surfaces[1].shaderWord == "pending", "The surface drew before its shader was ready.")
                try check(!surfaces[1].wantsUpdateLayer, "The surface does not show its background.")
                let points = [(5.0, 5.0), (25.0, 25.0), (29.0, 21.0), (38.0, 5.0)]
                let before = points.map { surfaces[0].probe($0.0, $0.1) }
                try check(before[1][3] > 20 && before[1][3] < 80, "The picture has no trail to hand over: \(before).")
                surfaces[0].updateLayer()
                try check(hasContents(surfaces[0]), "The view does not show what Core Graphics drew.")
                held.release()
                try MainLoop.wait { surfaces.allSatisfy { $0.metal != nil } }
                surfaces[0].updateLayer()
                try check(hasContents(surfaces[0]), "The view dropped its picture before Metal had one.")
                try check(held.runs == 1, "Two surfaces set Metal up \(held.runs) times.")
                try check(MetalSetup.shared.renderer === surfaces[1].metal?.renderer, "The surfaces do not share the renderer.")
                surfaces[0].tick(at: 1.1)
                try check(surfaces[0].frames == 3, "The surface did not draw with Metal.")
                let after = points.map { surfaces[0].probe($0.0, $0.1) }
                let unlike = zip(before, after).contains { zip($0, $1).contains { abs($0 - $1) > 2 } }
                try check(!unlike, "The picture changed with the renderer, from \(before) to \(after).")
                try MainLoop.wait { surfaces[0].metal?.hasShown == true }
                surfaces[0].updateLayer()
                try check(!hasContents(surfaces[0]), "The view kept the old picture under Metal's.")
                try MainLoop.wait { surfaces[1].shaderWord == "running" }
                surfaces[1].tick(at: 1.2)
                try check(surfaces[1].frames == 1, "The surface did not draw with its shader.")
            }
        },
        // An app says nothing of a reset until its first one.
        Case("WindowFrameModelTests.firstResetClearsTheTrail") {
            try withHeldSetup({ nil }) { host, surfaces, _ in
                let surface = surfaces[0]
                surface.tick(at: 1)
                host.apply([0] + attr("scene", "fill adaptive:0000ff:0000ff rect 0 0 10 10", 2))
                surface.tick(at: 1.1)
                let trail = surface.probe(25, 25)
                try check(trail[3] > 20, "The figure left no trail: \(trail).")
                host.apply([0] + attr("reset", "1", 2))
                surface.tick(at: 1.2)
                let after = surface.probe(25, 25)
                try check(after[3] == 0, "The first reset kept the trail: \(after).")
            }
        },
        // The setup ends only when the test lets it, so nothing here can wait for it.
        Case("WindowFrameModelTests.theAppRunsWhileMetalIsSetUp") {
            guard let renderer = try SurfaceMetalTests.readyRenderer() else { return }
            try withHeldSetup({ renderer }) { host, surfaces, held in
                host.apply([0] + listen("shader", handler: 7, on: 3) + listen("hover", handler: 8, on: 3))
                let window = host.primaryWindow
                let middle = surfaces[1].convert(NSPoint(x: 20, y: 15), to: nil)
                for (round, word) in ["enter", "leave", "enter"].enumerated() {
                    if word == "enter" { window.pointer(at: middle) } else { window.pointerLeft() }
                    try check(reportWords.count == round + 1 && reportWords.last == word && reports.last?.handler == 8,
                              "The surface did not take the pointer while Metal was set up: \(reportWords).")
                    surfaces[1].tick(at: Double(round + 1))
                    MainLoop.turn()
                }
                try check(MetalSetup.shared.isMaking, "The setup ended before the test let it.")
                try check(surfaces[1].frames == 0, "The surface drew a frame before its shader was ready.")
                try check(!reports.contains { $0.handler == 7 }, "The app heard of the shader before its outcome: \(reportWords).")
                held.release()
                try MainLoop.wait { reports.contains { $0.handler == 7 } }
                surfaces[1].tick(at: 4)
                let heard = reports.filter { $0.handler == 7 }.map { String(decoding: $0.payload, as: UTF8.self) }
                try check(heard == ["running"], "The app heard \(heard) of the shader.")
                try check(surfaces[1].frames == 1, "The first frame did not have the shader.")
            }
        },
        Case("WindowFrameModelTests.surfacesDrawWithoutMetal") {
            for failure in [nil, "the test's fault"] {
                try withHeldSetup({
                    if let failure { throw MetalRenderer.Failure(failure) }
                    return nil
                }) { _, surfaces, held in
                    held.release()
                    try MainLoop.wait { !MetalSetup.shared.isMaking }
                    try check(MetalSetup.shared.failure == failure, "The setup lost why it failed.")
                    try check(surfaces[1].shaderWord == "fallback", "The surface did not say that its shader can't run.")
                    for surface in surfaces { surface.tick(at: 1) }
                    try check(surfaces.allSatisfy { $0.metal == nil && $0.frames == 1 }, "The surfaces stopped without Metal.")
                }
            }
        },
        Case("WindowFrameModelTests.aSurfaceGoesWhileItsShaderCompiles") {
            guard let renderer = try SurfaceMetalTests.readyRenderer() else { return }
            weak var gone: DrawingSurface?
            var isSuspended = false
            defer { if isSuspended { MetalSetup.queue.resume() } }
            try autoreleasepool {
                try withHeldSetup({ renderer }) { host, surfaces, held in
                    let setup = MetalSetup.shared
                    host.apply([0] + listen("shader", handler: 7, on: 3))
                    // The setup that runs still ends, and the compile waits.
                    try MainLoop.wait { held.runs == 1 }
                    MetalSetup.queue.suspend()
                    isSuspended = true
                    held.release()
                    try MainLoop.wait { surfaces[1].metal != nil }
                    try check(!setup.isSettled && surfaces[1].shaderWord == "pending", "The shader is not compiling.")
                    gone = surfaces[1]
                    var remove = [UInt8(0), 5]
                    Wire.putU32(&remove, 3)
                    host.apply(remove)
                    MetalSetup.queue.resume()
                    isSuspended = false
                    try MainLoop.wait { setup.isSettled }
                    MainLoop.turn()
                    try check(!reports.contains { $0.handler == 7 }, "A removed surface told the app of its shader: \(reportWords).")
                    surfaces[0].tick(at: 1)
                    try check(surfaces[0].frames == 1, "The surface that stayed does not draw.")
                }
            }
            try MainLoop.wait { gone == nil }
        },
        Case("WindowFrameModelTests.aSurfaceGoesBeforeMetalIsSetUp") {
            let held = HeldSetup()
            let before = MetalSetup.shared
            defer { MetalSetup.use(before) }
            weak var gone: DrawingSurface?
            try autoreleasepool {
                try withHeldSetup({ nil }, held: held) { host, surfaces, _ in
                    gone = surfaces[1]
                    var remove = [UInt8(0), 5]
                    Wire.putU32(&remove, 3)
                    host.apply(remove)
                    try check(surfaces[1].window == nil && !surfaces[1].ticking, "The removed surface is still on the clock.")
                }
            }
            // The page is gone too, and the setup ends after both.
            held.release()
            try MainLoop.wait { !MetalSetup.shared.isMaking }
            try MainLoop.wait { gone == nil }
        },
        Case("WindowFrameModelTests.rejectsFixedFullScreenStartup", fatalMessage: "a FixedSize window cannot open in FullScreen") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0)
                + attr("resizing", "fixed", 1) + attr("startup-state", "full-screen", 1))
        },
    ]

    private static let statusBarCases: [Case] = [
        Case("WindowFrameModelTests.nativeStatusBarMeasuresAndStaysPinned") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let owner = host.primaryWindow
            let window = owner.window
            var batch = [0] + element("ui-window", 1, 0)
            batch += element("ui-vstack", 2, 1) + attr("height", "fixed:420", 2)
            batch += element("ui-text", 3, 2) + text("Page", 3)
            batch += element("ui-status-bar", 4, 1) + element("ui-hover", 5, 4)
            batch += element("ui-text", 6, 5) + text("Ready", 6)
            batch += attr("width", "at-least:410", 6) + attr("height", "fixed:24", 6)
            host.apply(batch)
            let content = try require(window.contentView, "Missing window content.")
            let bar = try require(host.node(4).view, "Missing status bar view.")
            let label = try require(host.node(6).view, "Missing status label view.")
            content.layoutSubtreeIfNeeded()
            try check(bar.superview === content && owner.page.superview === content,
                      "The page and bar must be siblings.")
            let separator = try require(bar.subviews.compactMap { $0 as? NSBox }.first, "Missing separator.")
            let line = separator.alignmentRect(forFrame: separator.frame)
            try check(separator.boxType == .separator && line == NSRect(x: 0, y: 0, width: bar.bounds.width, height: 1),
                      "The native separator must draw its line in the bar's first point. Saw \(line).")
            let labelFrame = bar.convert(label.alignmentRect(forFrame: label.frame), from: label.superview)
            try check(labelFrame.minX == 8 && bar.bounds.maxX - labelFrame.maxX == 8
                      && labelFrame.minY == 5 && bar.bounds.maxY - labelFrame.maxY == 4,
                      "Inset the label inside the native bar.")
            try check(window.contentMinSize.width == 426,
                      "Include the bar's natural minimum width. Saw \(window.contentMinSize).")
            try check(window.contentMinSize.height == owner.page.fit().height + 33,
                      "Add the bar's height to the document's fit. Saw \(window.contentMinSize).")

            host.apply([0] + attr("max-size", "unconstrained,300", 1))
            owner.resizeForSpec(NSSize(width: 370, height: 200))
            try check(content.frame.width == 426 && content.frame.height == 300,
                      "A resize must clamp to limits that include the bar. Saw \(content.frame).")
            try check(bar.frame.minY == content.bounds.minY && owner.page.frame.minY == bar.frame.maxY
                      && owner.page.frame.maxY == content.bounds.maxY && bar.frame.width == content.bounds.width,
                      "The bar must occupy the bottom edge and the page must fill the space above it.")
            let pinned = bar.frame
            let clip = owner.page.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: 100), size: clip.bounds.size)).origin)
            owner.page.reflectScrolledClipView(clip)
            let scrolled = clip.bounds.origin
            try check(scrolled.y > 0, "The shorter page must actually scroll. Saw \(clip.bounds).")

            let hover = host.node(5)
            hover.listeners["hover"] = (1, 0, 0)
            let pointer = label.convert(NSPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil)
            let parent = try require(content.superview, "Missing native frame view.")
            let hit = content.hitTest(parent.convert(pointer, from: nil))
            let chain = owner.chain(under: hit, pointer: pointer)
            try check(chain.count == 1 && chain.first === hover,
                      "Hit testing must reach elements in the bar after the page scrolls.")
            let fittingBefore = owner.work.fittingSize
            host.apply([0] + text("Synced", 6))
            content.layoutSubtreeIfNeeded()
            try check(owner.work.fittingSize - fittingBefore == 1,
                      "A text update must measure the document and the bar together, once.")
            try check(bar.frame == pinned && clip.bounds.origin == scrolled,
                      "Updating the label must leave the bar and the scroll position in place.")
            let located = host.locate("status-bar", "", in: host.node(1))
            try check(located.nodes.first === host.node(4) && located.nodes.count == 1,
                      "The locator should find the status bar in the window's scope.")
            try check(host.locate("status-bar", "", in: host.node(2)).nodes.isEmpty,
                      "The page's scope excludes the status bar.")
            host.apply([0] + attr("max-size", "360,300", 1))
            content.layoutSubtreeIfNeeded()
            try check(content.frame.width == 360 && bar.frame.width == 360 && separator.alignmentRect(forFrame: separator.frame).width == 360,
                      "The bar and separator must remain within the window even if a child needs more width.")
            for parts in [["1", "status-bar", ""], ["1", "text", "Synced"]] {
                try check(!NativeFieldsTests.specObservation(host, "find", parts).contains("|detached true"), "The bar is on the window.")
            }
            bar.removeFromSuperview()
            for parts in [["1", "status-bar", ""], ["1", "text", "Synced"]] {
                try check(NativeFieldsTests.specObservation(host, "find", parts).contains("|detached true"),
                          "The driver must report a bar that is on no window, and what is in it.")
            }
        },
        Case("WindowFrameModelTests.eachWindowPlacesItsStatusBar") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            // With Ui.windows, the window's own stack arranges the page beside the bar.
            var batch: [UInt8] = [0, 25, 1] + element("ui-windows", 1, 0)
            for window: UInt32 in [10, 20] {
                batch += element("ui-window", window, 1) + WindowOwnershipModelTests.listener(window, handler: 90, type: "close-request")
                batch += element("ui-text", window + 1, window) + text("Page", window + 1)
                batch += element("ui-status-bar", window + 2, window) + element("ui-button", window + 3, window + 2) + text("Sync", window + 3)
            }
            host.apply(batch)
            for owner in host.documentWindows {
                let content = try require(owner.window.contentView, "Missing window content.")
                content.layoutSubtreeIfNeeded()
                let bar = try require(owner.statusBar?.view, "Missing status bar view.")
                try check(bar.superview === content && bar.frame.minY == 0 && owner.page.frame.minY == bar.frame.maxY,
                          "The bar must be in its window, below the page. Saw \(bar.frame) and the page at \(owner.page.frame).")
                try check(owner.keyViewLoop().contains { $0.isDescendant(of: bar) }, "Tab must reach the bar's button.")
            }
        },
        Case("WindowFrameModelTests.replacesAndRemovesNativeStatusBar") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let owner = host.primaryWindow
            var batch = [0] + element("ui-window", 1, 0) + element("ui-text", 2, 1) + text("Page", 2)
            batch += element("ui-status-bar", 3, 1) + element("ui-text", 4, 3) + text("Old", 4)
            host.apply(batch)
            let content = try require(owner.window.contentView, "Missing window content.")
            let original = try require(host.node(3).view, "Missing original bar.")
            host.apply([0] + element("ui-status-bar", 5, 1) + element("ui-text", 6, 5) + text("New", 6)
                        + AlertTests.remove(3))
            content.layoutSubtreeIfNeeded()
            let current = try require(host.node(5).view, "Missing replacement bar.")
            try check(original.superview == nil && current.superview === content && owner.statusBar === host.node(5),
                      "Replacement must retire the old bar and attach the new instance.")
            try check(owner.page.frame.minY == current.frame.maxY,
                      "The page must connect to the replacement bar.")
            host.apply([0] + AlertTests.remove(6) + element("ui-text", 7, 5) + text("Refreshed", 7))
            try check(owner.dumpWindow().contains { $0.contains("(text \"Refreshed\")") },
                      "A mounted bar must replace its content. \(owner.dumpWindow())")
            host.apply([0] + AlertTests.remove(5))
            content.layoutSubtreeIfNeeded()
            try check(current.superview == nil && owner.statusBar == nil && owner.page.frame == content.bounds,
                      "Removing the bar must restore the page's full height and detach the native view.")
        },
        Case("WindowFrameModelTests.rejectsRootStatusBar", fatalMessage: "Ui.window status_bar must be a direct child") {
            HostSplitTests.makeHost().apply([0] + element("ui-status-bar", 1, 0))
        },
        Case("WindowFrameModelTests.rejectsSheetStatusBar", fatalMessage: "Ui.window status_bar must be a direct child") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0)
                                            + element("ui-sheet", 2, 1) + element("ui-status-bar", 3, 2))
        },
        Case("WindowFrameModelTests.rejectsTemplatedStatusBar", fatalMessage: "Ui.window status_bar must be a direct child") {
            var encoding: [UInt8] = [1, 0]
            Wire.putStr(&encoding, "")
            Wire.putStr(&encoding, "ui-status-bar")
            encoding += [0, 0, 0, 0]
            var batch = [0] + element("ui-vstack", 1, 0) + [7]
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, UInt32(encoding.count))
            batch += encoding + [1]
            for value: UInt32 in [2, 1, 0, 1] { Wire.putU32(&batch, value) }
            HostSplitTests.makeHost().apply(batch)
        },
        Case("WindowFrameModelTests.rejectsDuplicateStatusBars", fatalMessage: "Ui.window status_bar allows only one bar") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0)
                                            + element("ui-status-bar", 2, 1) + element("ui-status-bar", 3, 1))
        },
        Case("WindowFrameModelTests.rejectsEmptyStatusBar", fatalMessage: "Ui.window status_bar requires exactly one view-bearing child, got 0") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + element("ui-status-bar", 2, 1))
        },
        Case("WindowFrameModelTests.rejectsTwoStatusBarChildren", fatalMessage: "Ui.window status_bar requires exactly one view-bearing child, got 2") {
            HostSplitTests.makeHost().apply([0] + element("ui-window", 1, 0) + element("ui-status-bar", 2, 1)
                                            + element("ui-text", 3, 2) + element("ui-text", 4, 2))
        },
    ]

    private static func element(_ name: String, _ id: UInt32, _ parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    private static func text(_ value: String, _ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func attr(_ name: String, _ value: String, _ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }
}
