import AppKit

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

        var canZoom: Bool { mode == "Size" || flexible }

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
            let requested = mode == "Size" ? square(opening) : nil
            contentSize = Int(limits.sync(fit: square(fit), current: square(contentSize),
                                          opening: requested, keepCurrent: false).width)
            startups += 1
            startupApplied = true
            fitSynced = mode == "FitContent"
        }

        mutating func sync() {
            guard presentation.canFit else {
                fitSynced = false
                return
            }
            fitSynced = mode == "FitContent" && !flexible
            contentSize = Int(limits.sync(fit: square(fit), current: square(contentSize), opening: nil,
                                          keepCurrent: !fitSynced).width)
            fitWrites += 1
            needsRefit = false
        }

        mutating func resize(_ requested: Int) {
            contentSize = Int(limits.clamp(square(requested)).width)
            fitSynced = false
            change { $0.resize(inLiveResize: true) }
        }

        mutating func reload(_ opening: Int) {
            self.opening = opening
            if presentation.canFit { contentSize = Int(limits.clamp(square(contentSize)).width) }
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
            .record(["state": .record([
                "fit": .int(fit), "minSize": .int(minSize), "maxSize": .int(maxSize),
                "room": .int(room), "contentSize": .int(contentSize), "opening": .int(opening),
                "mode": .text(mode), "flexible": .bool(flexible), "mounted": .bool(mounted),
                "startupApplied": .bool(startupApplied), "startups": .int(startups), "fitSynced": .bool(fitSynced),
                "minimized": .bool(presentation.minimized), "zoomed": .bool(presentation.zoomed),
                "fullScreen": .bool(presentation.fullScreen),
                "fullScreenTransitionInFlight": .bool(presentation.fullScreenTransitionInFlight),
                "startupState": .text(startupState.rawValue), "startupReport": .text(startupReport?.rawValue ?? ""),
                "startupExpected": .text(startupExpected?.rawValue ?? ""),
                "presentationStarted": .bool(presentation.startupApplied),
                "lastReportedState": .text(presentation.lastReportedState?.rawValue ?? ""),
                "lastDelivered": .text(lastDelivered?.rawValue ?? ""), "duplicateReports": .int(duplicateReports),
                "pendingReports": .list(turnQueue.queued.map { .text(String(decoding: $0.payload, as: UTF8.self)) }),
                "applying": .bool(turnQueue.applying), "needsRefit": .bool(needsRefit),
                "fitWrites": .int(fitWrites), "fitWritesAtPresentation": .int(fitWritesAtPresentation),
            ])])
        }

        func checkInvariants() throws {
            let size = CGFloat(contentSize)
            if presentation.canFit && !needsRefit {
                try check(size >= limits.minimum.width && size <= limits.maximum.width, "Size outside window limits.")
            }
            try check(limits.maximum.width >= limits.minimum.width, "Maximum fell below minimum.")
            try check(limits.maximum.width <= CGFloat(room), "Window maximum exceeded the available room.")
            try check(startups == (startupApplied ? 1 : 0), "Startup ran more than once.")
            if fitSynced {
                try check(size == limits.clamp(square(fit)).width, "FitContent did not follow the natural size.")
            }
            if !presentation.canFit {
                try check(fitWrites == fitWritesAtPresentation, "Fitting must stay paused while presented.")
            } else if !turnQueue.applying {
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

    static let cases = frameCases + presentationCases + statusBarCases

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
                var run = opened(40, mode: mode)
                run.startupState = .zoomed
                run.applyStartupState()
                for _ in 0..<2_000 {
                    switch next(10) {
                    case 0: run.fit = next(80) + 1; run.flexible = next(2) == 0; run.sync()
                    case 1: run.minSize = next(81); run.maxSize = next(80) + 1; run.sync()
                    case 2:
                        if !run.presentation.minimized && !run.presentation.fullScreen && !run.presentation.fullScreenTransitionInFlight {
                            run.resize(next(80) + 1)
                        }
                    case 3: run.room = next(80) + 1; run.sync()
                    case 4: run.reload(next(80) + 1)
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

    private static func mountWindow(_ host: Host, startupSize: String = "fit", startupState: String = "normal",
                                    child: String = "ui-vstack") {
        var listen: [UInt8] = [11]
        Wire.putU32(&listen, 1)
        Wire.putU32(&listen, 7)
        Wire.putStr(&listen, "window-state")
        listen.append(0)
        Wire.putU32(&listen, 0)
        var batch = [UInt8(0)] + element("ui-window", 1, 0) + attr("startup-size", startupSize, 1)
        batch += attr("startup-state", startupState, 1) + listen + element(child, 2, 1)
        batch += attr("width", "fixed:320", 2) + attr("height", "fixed:240", 2)
        host.apply(batch)
    }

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
                try check((host.root.view as? NSStackView)?.edgeInsets.top == 20, "Zoom should retain the window margin.")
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
                let stack = try require(host.root.view as? NSStackView, "Missing the window's layout stack.")
                let note = Notification(name: NSWindow.didResizeNotification, object: window)
                app.windowWillEnterFullScreen(note)
                host.apply([0] + attr("height", "fixed:380", 2))
                try check(owner.work.windowResize == resizes, "Fitting must wait through full-screen entry.")
                // AppKit changes the native frame before confirming the move into full screen.
                let fullScreen = NSSize(width: 580, height: 440)
                window.setContentSize(fullScreen)
                app.windowDidEnterFullScreen(note)
                app.windowDidEnterFullScreen(note)
                try check(stack.edgeInsets.top == 0 && stack.edgeInsets.left == 0, "Remove the window margin in full screen.")
                app.windowWillExitFullScreen(note)
                host.apply([0] + attr("height", "fixed:420", 2))
                try check(window.contentView?.frame.size == fullScreen && owner.work.windowResize == resizes,
                          "Fitting must wait through full-screen exit. Saw \(String(describing: window.contentView?.frame.size)).")
                app.windowDidExitFullScreen(note)
                try check(stack.edgeInsets.top == 20 && stack.edgeInsets.left == 20, "Restore the window margin after full screen.")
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
                HostSplitTests.waitUntil { reportWords.last == "zoomed" }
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
                HostSplitTests.waitUntil { reportWords.last == "normal" }
                try check(host.primaryWindow.state == .normal, "A live user resize should clear zoom.")
                window.liveResizeForTest = false
                _ = app.windowShouldZoom(window, toFrame: window.frame)
                HostSplitTests.waitUntil { reportWords.last == "zoomed" }
                app.windowDidEndLiveResize(note)
                HostSplitTests.waitUntil { reportWords.last == "normal" }
                try check(reportWords == ["normal", "zoomed", "minimized", "zoomed", "normal", "zoomed", "normal"],
                          "Native callbacks must report zoom, minimization and both ways of ending a live resize.")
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
                HostSplitTests.waitUntil { reportWords == ["normal", "zoomed", "normal"] }
                try check(owner.state == .normal && reportWords == ["normal", "zoomed", "normal"], "Report both sides of the zoom transition.")
                try check(window.contentView?.frame.height == owner.document.fittingSize.height,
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
                let stack = try require(host.node(2).view as? NSStackView, "Missing the app's padded stack.")
                let surface = try require(host.node(3).view as? DrawingSurface, "Missing the app's drawing surface.")
                for (state, margin) in [("full-screen", 0.0), ("zoomed", 40.0), ("normal", 40.0)] {
                    let step = SpecSteps.Line(k: 1, verb: "set-window-state", fields: [state])
                    guard case .next = host.perform(step) else { throw ItfProblem("Spec could not set \(state).") }
                    window.contentView?.layoutSubtreeIfNeeded()
                    let width = window.contentView?.frame.width ?? 0
                    try check(stack.frame.width == width - margin, "The synthetic margin must follow presentation in \(state).")
                    try check(stack.edgeInsets.left == 9 && surface.frame.width == stack.frame.width - 20,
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
            let separator = try require(bar.subviews.flatMap(\.subviews).compactMap { $0 as? NSBox }.first,
                                        "Missing separator.")
            let band = try require(separator.superview, "Missing separator's layout band.")
            try check(separator.boxType == .separator && band.frame.height == 1
                      && band.clipsToBounds && separator.frame.midY == band.bounds.midY,
                      "Center the native separator in a one-point band. Saw \(band.frame), \(separator.frame).")
            let labelFrame = bar.convert(label.alignmentRect(forFrame: label.frame), from: label.superview)
            try check(labelFrame.minX == 8 && bar.bounds.maxX - labelFrame.maxX == 8
                      && labelFrame.minY == 4 && band.frame.minY - labelFrame.maxY == 4,
                      "Inset the label inside the native bar.")
            try check(window.contentMinSize.width == 426,
                      "Include the bar's natural minimum width. Saw \(window.contentMinSize).")
            try check(window.contentMinSize.height == owner.document.fittingSize.height + 33,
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
            try check(owner.work.fittingSize - fittingBefore == 2,
                      "Report both the document and the bar fitting work on a text update.")
            try check(bar.frame == pinned && clip.bounds.origin == scrolled,
                      "Updating the label must leave the bar and the scroll position in place.")
            let located = host.locate("status-bar", "", in: host.node(1))
            try check(located.nodes.first === host.node(4) && located.nodes.count == 1,
                      "The locator should find the status bar in the window's scope.")
            try check(host.locate("status-bar", "", in: host.node(2)).nodes.isEmpty,
                      "The page's scope excludes the status bar.")
            host.apply([0] + attr("max-size", "360,300", 1))
            content.layoutSubtreeIfNeeded()
            try check(content.frame.width == 360 && bar.frame.width == 360 && band.frame.width == 360,
                      "The bar and separator must remain within the window even if a child needs more width.")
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
