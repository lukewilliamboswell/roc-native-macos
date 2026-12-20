import AppKit

@MainActor
enum WindowFrameModelTests {
    static let model = "window_frame"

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
            fitSynced = mode == "FitContent" && !flexible
            contentSize = Int(limits.sync(fit: square(fit), current: square(contentSize), opening: nil,
                                          keepCurrent: !fitSynced).width)
        }

        mutating func resize(_ requested: Int) {
            contentSize = Int(limits.clamp(square(requested)).width)
            fitSynced = false
        }

        mutating func reload(_ opening: Int) {
            self.opening = opening
            resize(contentSize)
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
            default: throw ItfProblem("Unknown action \(step.action)")
            }
        }

        var state: ItfValue {
            .record(["state": .record([
                "fit": .int(fit), "minSize": .int(minSize), "maxSize": .int(maxSize),
                "room": .int(room), "contentSize": .int(contentSize), "opening": .int(opening),
                "mode": .text(mode), "flexible": .bool(flexible), "mounted": .bool(mounted),
                "startupApplied": .bool(startupApplied), "startups": .int(startups), "fitSynced": .bool(fitSynced),
            ])])
        }

        func checkInvariants() throws {
            let size = CGFloat(contentSize)
            try check(size >= limits.minimum.width && size <= limits.maximum.width, "Size outside window limits.")
            try check(limits.maximum.width >= limits.minimum.width, "Maximum fell below minimum.")
            try check(limits.maximum.width <= CGFloat(room), "Window maximum exceeded the available room.")
            try check(startups == (startupApplied ? 1 : 0), "Startup ran more than once.")
            if fitSynced {
                try check(size == limits.clamp(square(fit)).width, "FitContent did not follow the natural size.")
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

    static let cases: [Case] = [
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
                for _ in 0..<2_000 {
                    switch next(5) {
                    case 0: run.fit = next(80) + 1; run.flexible = next(2) == 0; run.sync()
                    case 1: run.minSize = next(81); run.maxSize = next(80) + 1; run.sync()
                    case 2: run.resize(next(80) + 1)
                    case 3: run.room = next(80) + 1; run.sync()
                    default: run.reload(next(80) + 1)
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

    private static func element(_ name: String, _ id: UInt32, _ parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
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
