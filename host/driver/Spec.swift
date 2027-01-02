// Spec mode (`--spec DIR`): the steps of a `.scm` spec, which the `macos.roc`
// tool parses and lowers (cli/Spec.roc), performed on the real controls.

import AppKit
import HostCore
import HostDrawing
import HostObserve

private extension NSControl {
    /// Exercise the same target and action AppKit uses for this control.
    func sendSpecAction() -> Bool {
        guard let action, let target else { return false }
        return sendAction(action, to: target)
    }
}

/// The screen a spec's window is on, the same on every Mac: room for
/// 1440 x 840 points of content (a 1440 x 900 screen less its menu bar and
/// the window's title bar), or what a `(screen-size W H)` step gave
/// (WindowHost.swift, `windowRoom`). It outlives a reload, as a screen would.
@MainActor
enum SpecScreen {
    static var room = NSSize(width: 1440, height: 840)

    static func size(_ fields: [String]) -> NSSize? {
        guard fields.count == 2, let w = Int64(fields[0]), let h = Int64(fields[1]), w > 0, h > 0 else { return nil }
        return NSSize(width: CGFloat(w), height: CGFloat(h))
    }

    static func frame(for window: NSWindow) -> NSRect {
        let rect = NSRect(origin: .zero, size: room)
        // The same virtual screen has the same frame with or without full-size content.
        let frame = window.styleMask.contains(.fullSizeContentView) || window.toolbar != nil
            ? NSWindow.frameRect(forContentRect: rect, styleMask: window.styleMask.subtracting(.fullSizeContentView))
            : window.frameRect(forContentRect: rect)
        return NSRect(origin: .zero, size: frame.size)
    }
}

@MainActor
extension SpecSteps {
    /// Check the launch arguments and read bounded input before AppKit mounts
    /// a page. Spec input may come from a pipe, so a short read isn't EOF.
    static func launch(_ args: [String]) -> SpecSteps? {
        guard !args.isEmpty else { return nil }
        guard args.count == 2, args[0] == "--spec", !args[1].isEmpty, !args[1].hasPrefix("--") else {
            fatal("the program takes no arguments or exactly --spec DIR")
        }
        let files = FileManager.default
        guard files.changeCurrentDirectoryPath(args[1]) else {
            fatal("could not enter the spec directory \(quote(args[1]))")
        }
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!

        let limit = 1_048_576
        var bytes = [UInt8](repeating: 0, count: limit + 1)
        let length = bytes.withUnsafeMutableBytes { buffer in
            var length = 0
            while length < buffer.count {
                let count = read(STDIN_FILENO, buffer.baseAddress! + length, buffer.count - length)
                if count == 0 { break }
                if count < 0 {
                    if __error().pointee == EINTR { continue }
                    fatal("could not read spec steps from standard input")
                }
                length += count
            }
            return length
        }
        guard length > 0 else { fatal("standard input contains no spec steps") }
        guard length <= limit else { fatal("spec input exceeds 1 MiB") }
        guard let text = String(bytes: bytes.prefix(length), encoding: .utf8) else {
            fatal("spec input must be valid UTF-8")
        }
        return SpecSteps(text, appDirectory: files.currentDirectoryPath)
    }
}

/// One part of a locator: a kind (`button`, `list-row#`) and its text.
struct LocPart {
    let kind: String
    let text: String
}

/// What a locator found: the nodes, and when there is not exactly one, the
/// texts of the things of its kind, for the tool to name the nearest.
package struct Located {
    var nodes: [Node]
    var candidates: [String]
    var want: String
}

extension Host {
    /// Print a line of spec output on standard output. It is flushed before
    /// the next step, so a signal loses only the step that it ended.
    package func emit(_ line: String) { print(specSteps?.normalize(line) ?? line) }

    /// The person goes to another app, so AppKit would say that no window is main.
    package func personLeavesApp() {
        if let owner = ownership.lastActivated { ownership.resign(owner) }
    }

    var specWindow: WindowHost { activeWindow ?? primaryWindow }

    private var specScope: Node {
        let owner = specWindow
        return owner.drivenSheet?.node ?? owner.root ?? root
    }

    private func endSpec(_ status: Int32) -> Never {
        stopForExit()
        // Every end of a spec comes through here, and the page has just
        // begun to stop the audio output.
        quitWait.waitForCalls()
        specSteps?.scratch.remove()
        clipboard.discard()
        StoredFiles.current.removeTemporary()
        RememberedFiles.current.records.removeTemporary()
        Observe.current?.stop()
        fflush(__stdoutp)
        exit(status)
    }

    /// What `NSApp.terminate` does. AppKit refuses a quit without asking the app
    /// under a file panel and most alerts. Neither opens in a spec.
    func specTerminates(keyWindow: NSWindow?) {
        if scriptedPanels?.hasOpenPanel == true || windows.contains(where: \.drivenAlertRefusesQuit) { return }
        PrintService.drawPages()
        if shouldTerminate(keyWindow: keyWindow) == .terminateNow { cleanSpecExit() }
    }

    /// End as an app that a person quits does, once its last work is done.
    /// Nobody can give up what never ends, so after `limit` the spec fails and
    /// says what the app waits for.
    func cleanSpecExit(limit: Duration = .seconds(30)) {
        guard let steps = specSteps else { return }
        guard finishWork({ self.endQuitSpec() }) else { return endQuitSpec() }
        Task { @MainActor in
            do { try await ContinuousClock().sleep(for: limit) } catch { return }
            let line = steps.lines.dropFirst(steps.next).first { $0.k != 0 } ?? steps.lines.last
            emit("@\(line?.k ?? 0) fail the app did not end in time: \(quitWait.unfinished ?? "its last files are not written.")")
            failureScreenshot()
            endSpec(1)
        }
    }

    /// Only the final expectation may account for a lifecycle exit. The totals
    /// that `test --metrics` asks for after it are read here, while the
    /// engine still holds them.
    private func endQuitSpec() {
        guard let steps = specSteps else { return }
        let remaining = steps.lines.dropFirst(steps.next).filter { $0.k != 0 }
        if let line = remaining.first, line.verb == "expect-exit", line.fields.isEmpty,
           remaining.dropFirst().allSatisfy({ $0.verb == "metrics" && $0.fields.isEmpty }) {
            emit("@\(line.k) obs")
            emit("|clean-exit")
            for totals in remaining.dropFirst() { _ = performEffect(totals) }
            if specRecording != nil {
                Task { @MainActor in await finishSpec() }
                return
            }
            emitUnmeasuredWork()
            emit("@done")
        }
        endSpec(0)
    }

    /// Drive this window by `steps`: its effects are held, and its setup
    /// is applied, before mount.
    func drive(_ steps: SpecSteps, reloading: Bool = false) {
        specSteps = steps
        requests.specWork = steps.requestWork
        requests.knownWork = steps.knownWork
        held = HeldEffects(clock: steps.clock)
        // Which answers arrive together depends on the machine, so a spec says it.
        answerTurns.limit = 1
        fileService?.filePanels = ScriptedFilePanels()
        printService?.printPanels = ScriptedPrintPanels()
        if !(clipboard.board is ScriptedPasteboard) { clipboard.board = ScriptedPasteboard(clipboard.board) }
        setUp(steps, reloading: reloading)
        if let live = held?.live, live != .all, live != .timeOnly { serviceTable[8]?.holdClock() }
        if !reloading { giveJobs(steps, live: held?.live ?? .none) }
        if !reloading, steps.workSource != nil || steps.lines.contains(where: { $0.verb == "work" }) {
            steps.capturedWorkStart = Observe.current?.beginSpecStep()
        }
    }

    /// The clocks and random bytes that jobs read: the spec's, but where its
    /// effects are live.
    private func giveJobs(_ steps: SpecSteps, live: LiveEffects) {
        if live != .all && live != .timeOnly { JobTimes.give(clock: steps.clock.now) }
        if live != .all && live != .entropyOnly { JobTimes.give(seed: 0x726f_632d_7370_6563) }
        if live != .all && live != .tcpOnly { JobNetwork.isAbsent.store(true, ordering: .relaxed) }
        if live != .all && live != .cmdOnly { JobPrograms.isAbsent.store(true, ordering: .relaxed) }
    }

    /// Setup lines (`k` 0), before mount's first step.
    func setUp(_ steps: SpecSteps, reloading: Bool) {
        for line in steps.lines where line.k == 0 {
            switch line.verb {
            case "out":
                guard line.fields.count == 1, let dir = line.fields.first, !dir.isEmpty else {
                    fatal("spec input: out expects a directory")
                }
                steps.captureDirectory = dir
            case "record":
                guard line.fields.count == 2, let format = SpecRecording.Format(rawValue: line.fields[0]),
                      let width = Int(line.fields[1]), (16...3840).contains(width) else {
                    fatal("spec input: record expects gif or png and a width from 16 to 3840")
                }
                guard let directory = steps.captureDirectory, directory.hasPrefix("/") else {
                    fatal("spec input: record requires an absolute output directory")
                }
                if !reloading {
                    guard specRecording == nil else { fatal("spec input: duplicate record setup") }
                    specRecording = SpecRecording(directory: directory, format: format, width: width)
                }
            case "spec-source":
                guard line.fields.count == 2 else { fatal("spec input: spec-source expects a file and test name") }
                if !reloading {
                    guard steps.workSource == nil else { fatal("spec input: duplicate spec-source setup") }
                    steps.workSource = (line.fields[0], line.fields[1])
                }
            case "limit":
                guard line.fields.count == 4, let most = Double(line.fields[2]), most > 0 else {
                    fatal("spec input: limit expects a place, a measure, a ceiling and a fix")
                }
                if !reloading {
                    Observe.current?.specRule("limit", place: line.fields[0], measure: line.fields[1], most: line.fields[2], fix: line.fields[3])
                }
            case "most-for-each":
                guard line.fields.count == 3, let most = Int(line.fields[2]), most > 0 else {
                    fatal("spec input: most-for-each expects a place, a measure and a count")
                }
                if !reloading {
                    Observe.current?.specRule("most-for-each", place: line.fields[0], measure: line.fields[1], most: line.fields[2], fix: "")
                }
            case "spec-digest":
                guard line.fields.count == 1 else { fatal("spec input: spec-digest expects a digest") }
                if !reloading {
                    Observe.current?.specRule("digest", place: "", measure: line.fields[0], most: "1", fix: "")
                }
            case "expect-jobs":
                guard line.fields.count == 2, let count = Int(line.fields[1]), count > 0 else {
                    fatal("spec input: expect-jobs expects an outcome and a count")
                }
                if !reloading {
                    Observe.current?.specRule("jobs", place: "", measure: line.fields[0], most: line.fields[1], fix: "")
                }
            case "info-plist":
                guard line.fields.count == 1 else { fatal("spec input: info-plist expects a JSON object") }
                if Settings.isInBundle { break }
                do {
                    let info = try GrantTable.info(json: line.fields[0])
                    Grants.setSpecInfo(info)
                    try grants.check(infoDictionary: info, support: Settings.applicationSupport)
                    NSApp.setActivationPolicy(Grants.activationPolicy(info))
                    if !reloading, info["CFBundleName"] != nil, let delegate = NSApp.delegate as? AppDelegate {
                        Menus.buildStandardBar(delegate: delegate)
                    }
                } catch { fatal(String(describing: error)) }
            case "failure-shot":
                guard line.fields.isEmpty else { fatal("spec input: failure-shot takes no arguments") }
                steps.captureFailure = true
            case "time":
                if !reloading { steps.clock.now = Int64(line.fields.first ?? "") ?? 0 }
            case "time-zone":
                guard let name = line.fields.first, let zone = NSTimeZone(name: name) else {
                    fatal("(initial-time-zone \(Host.quote(line.fields.first ?? ""))) names no time zone that macOS knows")
                }
                NSTimeZone.default = zone as TimeZone
            // The region belongs to the Mac, which a reload leaves as it is.
            case "region" where reloading: break
            case "region":
                guard Region.setSpec(line.fields.first ?? "") else {
                    fatal("(initial-region \(Host.quote(line.fields.first ?? ""))) names no region that macOS knows")
                }
            case "screen-size":
                guard let size = SpecScreen.size(line.fields) else {
                    fatal("spec input: screen-size needs a positive width and height")
                }
                if !reloading { SpecScreen.room = size }
            // A reload keeps what the app has stored, and the disk that it is on.
            case "local-storage" where reloading, "session-storage" where reloading,
                 "open-url" where reloading, "open-files" where reloading,
                 "notifications" where reloading, "posted-notification" where reloading, "click-notification" where reloading,
                 "database" where reloading, "database-pages" where reloading:
                break
            case "env":
                guard line.fields.count == 2 else { fatal("spec input: env expects a name and value") }
                if !reloading {
                    let name = Array(line.fields[0].utf8)
                    guard !name.isEmpty, !name.contains(0), !name.contains(61) else {
                        fatal("spec input: invalid environment variable name")
                    }
                    guard steps.environment.updateValue(line.fields[1], forKey: name) == nil else {
                        fatal("spec input: duplicate environment variable name")
                    }
                }
            case "live":
                switch line.fields {
                case []: held?.live = .all
                case ["http"]: held?.live = .httpOnly
                case ["time"]: held?.live = .timeOnly
                case ["entropy"]: held?.live = .entropyOnly
                case ["tcp"]: held?.live = .tcpOnly
                case ["cmd"]: held?.live = .cmdOnly
                default: fatal("spec input: live expects http, time, entropy, tcp, cmd or no arguments")
                }
            default:
                guard let result = serviceSpecStep(line) else { fatal("spec input: unknown setup \(line.verb)") }
                switch result {
                case .next:
                    break
                case .failed(let reason, _):
                    fatal("spec input: \(reason)")
                case .wait, .awaitWork, .handedOver, .later, .skipped:
                    fatal("spec input: setup \(line.verb) returned a step-only result")
                }
            }
        }
    }

    func run(spec steps: SpecSteps) {
        let app = NSApp?.delegate as? AppDelegate
        let currentHost = { [weak self, weak app] in app?.host ?? self }
        Task { @MainActor in
            while let host = steps.atOnce > 0 ? currentHost() : await Host.settleSpec(currentHost, steps: steps) {
                fflush(__stdoutp)
                steps.atOnce = max(0, steps.atOnce - 1)
                while steps.next < steps.lines.count, steps.lines[steps.next].k == 0 { steps.next += 1 }
                if let problem = host.keyProblems.first, let line = steps.lines[min(steps.next, steps.lines.count)...].first ?? steps.lines.last {
                    host.emit("@\(line.k) fail \(problem)")
                    host.failureScreenshot()
                    host.endSpec(1)
                }
                guard steps.next < steps.lines.count else {
                    host.failureScreenshot()
                    await host.finishSpec()
                }
                host.startRecording()
                let line = steps.lines[steps.next]
                steps.next += 1
                if line.startsWork {
                    steps.hasWorkAction = true
                    steps.beginAction(host.specWork(steps))
                    if steps.capturedWorkStart != nil {
                        steps.capturedWorkStart = Observe.current?.beginSpecStep()
                    }
                }
                var performed = host.perform(line)
                while case .later(let work) = performed {
                    performed = await work()
                    guard !Task.isCancelled else { return }
                }
                switch performed {
                case .next, .later: break
                case .wait(let ms):
                    do { try await ContinuousClock().sleep(for: .seconds(ms / 1000)) }
                    catch { return }
                case .handedOver: return
                case .skipped(let why):
                    // The tool still judges the steps before the skip.
                    host.failureScreenshot()
                    host.emit("@\(line.k) skip \(why)")
                    await host.finishSpec()
                case .awaitWork:
                    steps.measureAgain()
                    let problem = await host.awaitedWork()
                    guard !Task.isCancelled else { return }
                    if let problem {
                        host.emit("@\(line.k) fail \(problem)")
                        host.failureScreenshot()
                        host.endSpec(1)
                    }
                case .failed(let message, let located):
                    host.emit("@\(line.k) fail \(message)")
                    if let located {
                        host.emit("|want \(SpecSteps.escape(located.want))")
                        for c in located.candidates { host.emit("|candidate \(SpecSteps.escape(c))") }
                    }
                    host.failureScreenshot()
                    host.endSpec(1)
                }
            }
        }
    }

    /// The tool judges the bounds of the last measured action with this too.
    private func emitUnmeasuredWork() {
        guard let work = specSteps?.unmeasuredWork(), !work.isZero else { return }
        emit("@late")
        emitSteps(work)
    }

    private func finishSpec() async -> Never {
        emitUnmeasuredWork()
        if let recording = specRecording {
            do {
                let (count, duration) = try await recording.finish()
                emit("@record\t\(count)\t\(duration)")
            } catch {
                recordingFailed(error)
            }
        }
        emit("@done")
        endSpec(0)
    }

    private func recordingFailed(_ error: Error) -> Never {
        say("roc-native-macos: \(Capture.reason(error))")
        endSpec(1)
    }

    private func startRecording() {
        guard let recording = specRecording, recording.start() else { return }
        let app = NSApp?.delegate as? AppDelegate
        let clock = ContinuousClock()
        let interval = Duration.milliseconds(100)
        let firstTick = clock.now + interval
        do { try recording.sample(specWindow.window) }
        catch { recordingFailed(error) }
        recording.sampler = Task { @MainActor [weak app, weak self, weak recording] in
            var tick = firstTick
            while !Task.isCancelled {
                do { try await clock.sleep(until: tick, tolerance: .milliseconds(0)) }
                catch { return }
                guard !Task.isCancelled, let recording, let host = app?.host ?? self,
                      host.canTurn(), host.specRecording === recording else { return }
                do { try recording.sample(host.specWindow.window) }
                catch { host.recordingFailed(error) }
                tick += interval
                // If capture missed a tick, continue without replaying it.
                if tick <= clock.now { tick = clock.now + interval }
            }
        }
    }

    /// What a person does reaches the app as an event, and AppKit ends the one before
    /// when it takes the next. Only then does it close that event's group of Undo, which
    /// passes of the run loop alone leave open. So each step comes with an event.
    static func nextPass() async {
        await withCheckedContinuation { next in StepEvents.shared.post { next.resume() } }
    }

    /// The entire engine can reload while callbacks run. Settle layout and
    /// any work it posts before observing the current windows. A person acts
    /// on a window that is drawn, and AppKit finishes some views, such as the
    /// background of a selected row, only once they are.
    static func settleSpec(_ currentHost: () -> Host?, steps: SpecSteps,
                           pass: @MainActor () async -> Void = nextPass) async -> Host? {
        while !Task.isCancelled, let host = currentHost(), host.specSteps === steps, host.canTurn() {
            await FrameClock.shared.settled()
            await Pictures.shared.settled()
            await host.pending.settled(.posted)
            await pass()
            guard !Task.isCancelled else { return nil }
            guard host.canTurn() else { continue }
            // A turn that ran in that pass is laid out here too.
            var draws = false
            for owner in host.windows where !owner.isHidden {
                let window = owner.window
                window.contentView?.layoutSubtreeIfNeeded()
                // AppKit does this for the views that the layout made in its
                // next display cycle, which can come after the step's counts.
                window.updateConstraintsIfNeeded()
                if window.isVisible, window.viewsNeedDisplay {
                    window.displayIfNeeded()
                    draws = true
                }
            }
            for owner in host.windows { await owner.panes?.settled() }
            // `displayIfNeeded` leaves the layers to the next commit, which
            // the run loop makes only when it is about to sleep.
            if draws {
                CATransaction.flush()
                Observe.current?.endLaunch()
            }
            if host.pending.isSettled(.posted), FrameClock.shared.isSettled, Pictures.shared.isSettled, host.canTurn() { return host }
        }
        return nil
    }

    package static let onlyClockIsLeftText = "worker jobs wait for time to pass, and only advance-time moves the clock"

    enum WorkEnd { case settled, waitsForClock, timedOut }

    func awaitWorkOrTimeout(_ duration: Duration = .seconds(30)) async -> WorkEnd {
        if pending.isSettled(.all) { return .settled }
        let clock = ContinuousClock()
        let deadline = clock.now + duration
        return await withTaskGroup(of: WorkEnd.self) { group in
            group.addTask { [pending] in
                await pending.settled(.all)
                return Task.isCancelled ? .timedOut : .settled
            }
            group.addTask {
                do { try await clock.sleep(until: deadline) }
                catch {}
                return .timedOut
            }
            group.addTask { await self.onlyJobsRest() }
            let end = await group.next() ?? .timedOut
            group.cancelAll()
            return end
        }
    }

    /// Whether `wait` ended in time. It must end when it is cancelled.
    package static func withinTimeout(_ duration: Duration = .seconds(30), _ wait: @escaping @MainActor @Sendable () async -> Void) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + duration
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await wait()
                return !Task.isCancelled
            }
            group.addTask {
                do { try await clock.sleep(until: deadline) }
                catch {}
                return false
            }
            let settled = await group.next() ?? false
            group.cancelAll()
            return settled
        }
    }

    /// Wait until the page waits only for jobs that rest, and tell which end that is.
    private func onlyJobsRest() async -> WorkEnd {
        while true {
            switch serviceTable[8]?.restingWork {
            case .streams: return .settled
            case .waitsForClock: return .waitsForClock
            case nil: break
            }
            do { try await ContinuousClock().sleep(for: .milliseconds(5)) }
            catch { return .timedOut }
        }
    }

    package enum Performed {
        case next
        case wait(Double)
        case awaitWork
        case handedOver
        /// Known when this has run, which does not hold the main thread.
        case later(@MainActor () async -> Performed)
        case skipped(String)
        case failed(String, Located?)
    }

    /// One step; its observation, if it makes one, is printed here.
    func perform(_ line: SpecSteps.Line) -> Performed {
        let result = performStep(line)
        if let steps = specSteps, let reason = steps.nativeInteractionFailure {
            steps.nativeInteractionFailure = nil
            return .failed(reason, nil)
        }
        return result
    }

    private func performStep(_ line: SpecSteps.Line) -> Performed {
        let f = line.fields
        if let menu = menuMirror.openLocal, Self.inputVerbs.contains(line.verb) {
            guard line.verb == "press", f.first == "Escape" else {
                return .failed("a menu is open, so choose from it with menu-item or press Escape before \(line.verb)", nil)
            }
            menuMirror.menuDidClose(menu)
            return .next
        }
        switch line.verb {
        case "files" where openPanel != nil: break
        case "folder": break
        case "files", "drop":
            if !isMultiWindow, let blocked = blockedInteraction(at: root) { return blocked }
        case "move", "sweep", "scroll":
            if let owner = specWindow.root, let blocked = blockedInteraction(at: owner) { return blocked }
        default: break
        }
        func one(_ what: String, observationOnly: Bool = true) -> (Node?, Performed) {
            let (node, miss) = locateOne(Host.locator(f).0, as: what)
            if let node, !observationOnly, let blocked = blockedInteraction(at: node) { return (nil, blocked) }
            return (node, miss)
        }
        switch line.verb {
        case "close-window", "activate-window":
            let owner: WindowHost
            if f.isEmpty, line.verb == "close-window" {
                guard documentWindows.count == 1, let only = documentWindows.first else {
                    return .failed("close-window needs a window locator unless exactly one window is open", nil)
                }
                owner = only
            } else {
                let (parts, rest) = Host.locator(f)
                guard parts.count == 1, parts.first?.kind == "window", rest.isEmpty else {
                    return .failed("\(line.verb) needs a window locator", nil)
                }
                let (node, miss) = locateOne(parts, as: "window")
                guard let node else { return miss }
                guard let matched = window(of: node) else {
                    return .failed("the window is no longer open", nil)
                }
                owner = matched
            }
            if owner.isHidden { return .failed(hiddenText(owner), nil) }
            if line.verb == "close-window" { requestClose(owner) }
            else { activateWindow(owner) }
            return .next
        case "merge-windows":
            guard f.isEmpty else { return .failed("merge-windows takes nothing", nil) }
            // The menu's command works only while the app lets windows be tabs.
            NSWindow.allowsAutomaticWindowTabbing = true
            defer { NSWindow.allowsAutomaticWindowTabbing = false }
            specWindow.window.mergeAllWindows(nil)
            guard specWindow.tabCount > 1 else {
                return .failed("no other window can be a tab beside \(Host.quote(specWindow.window.title)): the windows of one Engine.each can", nil)
            }
        case "move-tab-to-window":
            let (parts, rest) = Host.locator(f)
            guard parts.count == 1, parts.first?.kind == "window", rest.isEmpty else {
                return .failed("move-tab-to-window needs a window locator", nil)
            }
            let (node, miss) = locateOne(parts, as: "window")
            guard let node else { return miss }
            guard let owner = window(of: node), owner.tabCount > 1 else {
                return .failed("the window is not one of several tabs", nil)
            }
            owner.window.moveTabToNewWindow(nil)
            activateWindow(owner)
        case "move-window":
            guard line.fields.count == 2, let x = Int32(line.fields[0]), let y = Int32(line.fields[1]) else {
                return .failed("move-window needs two integer coordinates", nil)
            }
            specWindow.moveForSpec(NSPoint(x: CGFloat(x), y: CGFloat(y)))
        case "set-window-state":
            guard f.count == 1, let state = WindowState(rawValue: f[0]) else {
                return .failed("set-window-state expects normal, minimized, zoomed or full-screen", nil)
            }
            guard state != .fullScreen || specWindow.declaration?.resizable != false else {
                return .failed("a FixedSize window cannot enter FullScreen", nil)
            }
            specWindow.setSpecWindowState(state)
            return .next
        case "quit":
            guard line.fields.isEmpty else { return .failed("quit takes no arguments", nil) }
            specTerminates(keyWindow: specWindow.window)
            return .next
        case "expect-exit":
            return .failed("the app is still running", nil)
        case "dismiss":
            let (node, miss) = one("sheet or popover", observationOnly: false)
            guard let node else { return miss }
            guard let window = window(of: node) else { return .failed("the presentation has no window", nil) }
            if node.name == "ui-popover" {
                guard window.popover(node)?.requestDismissal() == true else {
                    return .failed("the popover is unavailable", nil)
                }
            } else {
                guard let owner = window.sheetOwner,
                      let entry = owner.drivenSheet, entry.node === node else {
                    return .failed("the sheet is unavailable", nil)
                }
                cancelSheet(entry.id, on: owner)
            }
        case "click":
            let (n, miss) = one("button")
            guard let n else { return miss }
            if let blocked = blockedInteraction(at: n) { return blocked }
            if ToolbarDelegate.isCommand(n), n.name != "ui-toolbar-menu" {
                guard window(of: n)?.toolbar.press(n) == true else { return .failed("the toolbar item is unavailable", nil) }
                return .next
            }
            if n.name == "ui-alert-button", let alert = n.parent {
                guard let owner = window(of: alert), let entry = owner.drivenAlert, entry.node === alert,
                      owner.alerts.choose(entry, button: n) else {
                    return .failed("the alert button is unavailable", nil)
                }
                owner.answerAlert(alert, id: entry.id, host: self)
                owner.closeAlert(alert, id: entry.id, host: self)
                return .next
            }
            if let item = statusItems[n] {
                let name = Host.describe(Host.locator(f).0)
                guard item.menu == nil else { return .failed("\(name) opens a menu, so choose from it with (menu-button \(name) \"item title\")", nil) }
                if let refusal = refusal(of: n, name) { return refusal }
                guard item.place.button.sendSpecAction() else { return .failed("\(name) has no active target", nil) }
                return .next
            }
            guard let b = n.view as? NSButton, n.name == "ui-button" || n.name == "ui-file-button" || n.name == "ui-checkbox" || n.name == "ui-link" else { return .failed("\(Host.describe(Host.locator(f).0)) is not a button", nil) }
            if !b.isEnabled { return .failed("\(Host.describe(Host.locator(f).0)) is disabled", nil) }
            if n.name == "ui-checkbox" { b.state = b.state == .on ? .off : .on }
            guard b.sendSpecAction() else { return .failed("the button has no active target", nil) }
        case "edit":
            let (n, miss) = one("editable text", observationOnly: false)
            guard let n else { return miss }
            let (parts, args) = Host.locator(f)
            guard n.name == "ui-editable-text" else {
                return .failed("\(Host.describe(parts)) is not editable text", nil)
            }
            guard let value = args.first, args.count == 1 || args.count == 2 && args.last == "cancel" else {
                return .failed("edit needs replacement text and optionally cancel", nil)
            }
            guard window(of: n)?.focus(n) == true, let field = n.view as? EditableLabel, let editor = field.editor else {
                return .failed("\(Host.describe(parts)) could not begin editing", nil)
            }
            field.replaceDraft(with: value, range: NSRange(location: 0, length: editor.string.utf16.count))
            let command = args.count == 2 ? #selector(NSResponder.cancelOperation(_:)) : #selector(NSResponder.insertNewline(_:))
            editor.doCommand(by: command)
        case "fill", "type", "compose", "commit", "select-text", "text-range":
            let observing = line.verb == "text-range"
            let (n, miss) = one("text field or area", observationOnly: observing)
            guard let n else { return miss }
            let (parts, rest) = Host.locator(f)
            if n.name == "ui-editable-text" {
                return editDraft(n, line: line, args: rest, description: Host.describe(parts))
            }
            guard let owner = window(of: n) else { return .failed("the control has no window", nil) }
            if let field = n.view as? TokenField {
                if line.verb == "fill" {
                    return .failed("\(Host.describe(parts)) takes tokens, so use (add-token …) to add one", nil)
                }
                guard line.verb == "type" else {
                    return .failed("\(Host.describe(parts)) uses (type …) to enter a draft token", nil)
                }
                guard field.isEnabled else { return .failed("\(Host.describe(parts)) is disabled", nil) }
                if field.editor == nil {
                    guard owner.focus(n), let editor = field.editor else {
                        return .failed("\(Host.describe(parts)) could not take keyboard focus", nil)
                    }
                    editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
                }
                if let editor = field.editor {
                    editor.insertText(rest.first ?? "", replacementRange: editor.selectedRange())
                }
                return .next
            }
            guard let editing = textEditing(n) else {
                return .failed("\(Host.describe(parts)) is not a text field or text area", nil)
            }
            if !observing {
                if (n.view as? NSTextField)?.isEnabled == false || (owner.focusView(n) as? NSTextView)?.isEditable == false {
                    return .failed("\(Host.describe(parts)) is disabled", nil)
                }
                // A driven popover's content has no window to lend it a
                // field editor. A whole-value fill still runs the same
                // controlled edit and reconciliation as a focused field.
                if line.verb == "fill", let view = n.view, view.window == nil, isInHeldPopover(view, of: owner) {
                    editing.changed(host: self, replacement: rest.first ?? "")
                    return .next
                }
                if owner.focusResponder !== owner.focusView(n), !owner.focus(n) {
                    return .failed("\(Host.describe(parts)) could not take keyboard focus", nil)
                }
            }
            guard let editor = editing.editor, editor === owner.window.firstResponder else {
                return .failed("\(Host.describe(parts)) is not being edited", nil)
            }
            let value = rest.first ?? ""
            switch line.verb {
            case "text-range":
                let range = ScalarSelection(range: editor.selectedRange(), in: editor.string)
                emit("@\(line.k) obs")
                emit("|selection \(range.start) \(range.end)")
            case "select-text":
                guard rest.count == 2, let a = UInt64(value), let last = rest.last, let b = UInt64(last) else {
                    return .failed("select-text needs two unsigned scalar offsets", nil)
                }
                editor.setSelectedRange(ScalarSelection(a, b).range(in: editor.string))
                editing.selected(editor, host: self)
            case "compose":
                if value.isEmpty {
                    if editor.hasMarkedText() {
                        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
                        if editor.hasMarkedText() { editor.unmarkText() }
                        // Removing a mark also removes what the mark
                        // replaced. Restore the app's text and selection.
                        editing.reconcile()
                    }
                } else {
                    let target = editor.hasMarkedText() ? editor.markedRange() : editor.selectedRange()
                    editor.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
                                         replacementRange: target)
                    editing.changed(host: self)
                }
            default:
                let target = line.verb == "fill" ? NSRange(location: 0, length: editor.string.utf16.count)
                    : (editor.hasMarkedText() ? editor.markedRange() : editor.selectedRange())
                editor.insertText(value, replacementRange: target)
            }
        case "add-token", "remove-token", "move-token", "tokens", "completions":
            let observing = line.verb == "tokens" || line.verb == "completions"
            let (n, miss) = one("token field", observationOnly: observing)
            guard let n else { return miss }
            let (parts, args) = Host.locator(f)
            let description = Host.describe(parts)
            guard let field = n.view as? TokenField else {
                return .failed("\(description) is not a token field", nil)
            }
            if observing {
                let items = line.verb == "tokens" ? field.committed : Host.suggestions(n.attrs["completions"])
                emit("@\(line.k) obs")
                emit("|\(line.verb)")
                for item in items { emit("|item \(SpecSteps.escape(item))") }
                return .next
            }
            guard field.isEnabled else { return .failed("\(description) is disabled", nil) }
            guard let text = args.first else { return .failed("a token edit needs text", nil) }
            var tokens = field.committed
            if line.verb == "add-token" {
                let token = TokenField.clean(text)
                guard !token.isEmpty else { return .failed("add-token needs nonblank text", nil) }
                tokens.append(token)
            } else {
                guard let from = tokens.firstIndex(where: { TokenField.sameToken($0, text) }) else {
                    return .failed("\(description) has no token \(Host.quote(text))",
                                   Located(nodes: [n], candidates: tokens, want: text))
                }
                let token = tokens.remove(at: from)
                if line.verb == "move-token" {
                    guard args.count == 2, let index = Int(args[1]), index >= 0, index <= tokens.count else {
                        return .failed("move-token needs an index from 0 through \(tokens.count)", nil)
                    }
                    tokens.insert(token, at: index)
                }
            }
            field.request(tokens, node: n, host: self)
        case "clear":
            let (n, miss) = one("search field", observationOnly: false)
            guard let n else { return miss }
            guard let field = n.view as? NSSearchField else {
                return .failed("\(Host.describe(Host.locator(f).0)) is not a search field", nil)
            }
            if !field.isEnabled { return .failed("\(Host.describe(Host.locator(f).0)) is disabled", nil) }
            if !field.stringValue.isEmpty {
                if let editor = field.currentEditor() as? NSTextView {
                    editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                } else {
                    field.stringValue = ""
                    _ = field.sendAction(field.action, to: field.target)
                }
            }
        case "submit":
            let (n, miss) = one("text field", observationOnly: false)
            guard let n else { return miss }
            if Host.namedFieldKinds.contains(n.name ?? ""), let field = n.view as? NSTextField, !field.isEnabled {
                return .failed("\(Host.describe(Host.locator(f).0)) is disabled", nil)
            }
            submit(from: n)
        case "toggle":
            let (n, miss) = one("checkbox, switch or disclosure", observationOnly: false)
            guard let n else { return miss }
            guard let control = n.view as? NSControl, Host.toggles.contains(n.name ?? "") else {
                return .failed("\(Host.describe(Host.locator(f).0)) is not a checkbox, switch or disclosure", nil)
            }
            if !control.isEnabled { return .failed("\(Host.describe(Host.locator(f).0)) is disabled", nil) }
            if let toggle = control as? NSSwitch {
                toggle.state = toggle.state == .on ? .off : .on
                guard toggle.sendSpecAction() else { return .failed("the switch has no active target", nil) }
            } else if let b = control as? NSButton {
                b.state = b.state == .on ? .off : .on
                guard b.sendSpecAction() else { return .failed("the button has no active target", nil) }
            }
        case "expand", "collapse", "expanded":
            let observes = line.verb == "expanded"
            let (row, miss) = one("outline row", observationOnly: observes)
            guard let row else { return miss }
            guard let (outline, row) = rowOutline(of: row) else {
                return .failed("\(Host.describe(Host.locator(f).0)) is not an outline row", nil)
            }
            if observes {
                emit("@\(line.k) obs")
                emit("|\(outline.isExpanded(row))")
            } else {
                outline.requestDisclosure(row, expand: line.verb == "expand")
            }
        case "at-once":
            // The wait before the first of them is over.
            guard let steps = specSteps, let count = f.first.flatMap({ Int($0) }) else { return .failed("at-once needs a number of steps", nil) }
            steps.atOnce = count
        case "select", "activate":
            let (parts, rest) = Host.locator(f)
            let gesture: RowSelectionGesture
            let holds = rest.first == "while"
            switch rest.first {
            case nil, "while": gesture = .plain
            case "command": gesture = .command
            case "shift": gesture = .shift
            default: return .failed("select accepts :command, :shift or :while", nil)
            }
            if let last = parts.last, last.kind == "list-row#" || last.kind == "tile#" {
                let (found, k, miss) = numberedRow(parts, last)
                guard let box = found else { return miss }
                let row = box.rowModel.node(at: k - 1)
                if line.verb == "select", (box as? ListBox)?.isSectionHeader(at: k - 1) == true {
                    return .failed("section headers cannot be selected", nil)
                }
                if let failed = focusRows(box) { return failed }
                finishEdit()
                // The turn of an edit that ends can move this row or take it out.
                var place = k - 1
                if let row {
                    guard let now = box.rowModel.index(of: row) else { return missRow(of: box) }
                    place = now
                }
                if holds { return press(place, of: box) }
                if line.verb == "select" { box.select(row: place, gesture: gesture) } else { box.activate(row: place) }
            } else {
                let (n, miss) = one(parts.last?.kind == "tile" ? "tile" : "list row", observationOnly: false)
                guard let n else { return miss }
                guard let box = rowContainer(containing: n) else { return .failed("\(Host.describe(parts)) is not a list row", nil) }
                if line.verb == "select", (box as? ListBox)?.isSectionHeader(n) == true {
                    return .failed("section headers cannot be selected", nil)
                }
                if let failed = focusRows(box) { return failed }
                finishEdit()
                guard rowContainer(containing: n) === box else { return missRow(of: box) }
                if holds { return press(box.rowModel.index(of: n) ?? n.parent.flatMap(box.rowModel.index(of:)), of: box) }
                if line.verb == "select" { box.select(n, gesture: gesture) } else { box.activate(n) }
            }
        case "deselect", "select-all":
            let scope = specScope
            if let blocked = blockedInteraction(at: scope) { return blocked }
            guard let box = focusedRows(in: scope) else {
                return .failed("(\(line.verb)) goes to the list that has the focus, and none has it; press into the list first with (focus (list 1))", nil)
            }
            if line.verb == "deselect" { box.deselectAll(); return .next }
            if let list = box as? ListBox, list.handlesSelectAll {
                list.requestSelectAll()
            } else if let outline = box as? OutlineBox, outline.handlesSelectAll {
                outline.requestSelectAll()
            } else {
                return .failed("Edit > Select All is dimmed, because the focus is not in a list or outline with multiple selection", nil)
            }
        case "move-column", "move-column-at", "press-column", "press-column-at", "list-sort", "list-sort-at":
            let located = line.verb.hasSuffix("-at")
            let base = located ? String(line.verb.dropLast(3)) : line.verb
            let observesSort = base == "list-sort"
            let box: ListBox
            let args: [String]
            if located {
                let (parts, rest) = Host.locator(f)
                let (node, miss) = locateOne(parts, as: "list")
                guard let node else { return miss }
                if !observesSort, let blocked = blockedInteraction(at: node) { return blocked }
                guard let found = node.view as? ListBox else {
                    return .failed("\(Host.describe(parts)) is not a list", nil)
                }
                guard found.hasColumns else {
                    return .failed("\(Host.describe(parts)) has no columns", nil)
                }
                box = found
                args = rest
            } else {
                let scope = specScope
                if !observesSort, let blocked = blockedInteraction(at: scope) { return blocked }
                let boxes = lists(in: scope).compactMap { $0 as? ListBox }
                let withColumns = boxes.enumerated().filter { $0.element.hasColumns }
                guard withColumns.count == 1, let only = withColumns.first?.element else {
                    let step = observesSort ? "(expect-sort)" : "(\(base))"
                    guard !withColumns.isEmpty else { return .failed("\(step) needs a list with columns, and the window has none", nil) }
                    let names = withColumns.map { index, box in
                        let label = box.table.accessibilityLabel() ?? ""
                        return "(list \(label.isEmpty ? "\(index + 1)" : SpecSteps.quote(label)))"
                    }
                    return .failed("\(step) needs one list with columns, and the window has \(names.joined(separator: " and "))", nil)
                }
                box = only
                args = f
            }
            if observesSort {
                emit("@\(line.k) obs")
                let sort = box.displayedSort.map { "\($0.direction) \($0.key)" } ?? "none"
                emit("|\(SpecSteps.escape(sort))")
                return .next
            }
            if base == "press-column" {
                guard args.count == 1 else { return .failed("press-column needs a column key", nil) }
                let index = box.columnIndex(for: args[0])
                guard index >= 0 else { return .failed("the list has no column \(Host.quote(args[0]))", nil) }
                box.pressColumn(at: index)
                return .next
            }
            guard box.table.allowsColumnReordering else { return .failed("the list has fixed column order", nil) }
            guard args.count == 2, let to = Int(args[1]), (0..<box.table.numberOfColumns).contains(to) else {
                return .failed("the column destination must be from 0 to \(box.table.numberOfColumns - 1)", nil)
            }
            let from = box.columnIndex(for: args[0])
            guard from >= 0 else { return .failed("the list has no column \(Host.quote(args[0]))", nil) }
            if from != to { box.table.moveColumn(from, toColumn: to) }
        case "hover":
            let (n, miss) = one("hover target", observationOnly: false)
            guard let n else { return miss }
            guard let owner = window(of: n) else { return .failed("the hover target has no window", nil) }
            // A row's locator finds what is around the row.
            var cursor: Node? = shownNode(n) ?? n
            while let c = cursor, window(of: c) === owner, c.listeners["hover"] == nil { cursor = c.parent }
            guard let target = cursor, window(of: target) === owner, let view = presentationView(target, visibleRow: true) else { return .failed("\(Host.describe(Host.locator(f).0)) is not inside anything that listens for hover", nil) }
            // A view that does not clip can report a visible rectangle beyond its bounds.
            let b = view.visibleRect.intersection(view.bounds)
            guard !b.isEmpty else { return .failed("\(Host.describe(Host.locator(f).0)) has no visible hover target", nil) }
            let center = view.convert(NSPoint(x: b.midX, y: b.midY), to: nil)
            moveSpecPointer(to: center, in: owner)
        case "choose", "choose-at":
            return choose(f, located: line.verb == "choose-at")
        case "focus", "focused":
            let (n, miss) = one("focusable control", observationOnly: line.verb != "focus")
            guard let n else { return miss }
            guard let owner = window(of: n) else { return .failed("the control has no window", nil) }
            if line.verb == "focus" {
                guard owner.focus(n) else { return .failed("\(Host.describe(Host.locator(f).0)) could not take keyboard focus", nil) }
            } else {
                emit("@\(line.k) obs")
                let focused: Bool
                if let responder = owner.focusResponder, let view = owner.focusView(n) {
                    focused = responder === view
                } else {
                    focused = false
                }
                emit("|focused \(focused)")
            }
        case "tab-order":
            return specTabOrder(f, number: line.k)
        case "leading-edges":
            return specLeadingEdges(f, number: line.k)
        case "press":
            let target = specScope
            if let blocked = blockedInteraction(at: target) { return blocked }
            switch press(f.first ?? "") {
            case .failed(let reason): return .failed(reason, nil)
            case .delivered(let heard):
                if f.count > 1, f[1] == "observe" {
                    guard let heard else { return .failed("The key waits for a row that has not loaded. Use (await-work) before it.", nil) }
                    emit("@\(line.k) obs")
                    emit("|heard \(heard)")
                }
            }
        case "scratch-file", "rename-scratch", "rewrite-scratch":
            guard let steps = specSteps, f.count == (line.verb == "scratch-file" ? 1 : 2) else {
                return .failed("\(line.verb) has the wrong number of values", nil)
            }
            let problem = switch line.verb {
            case "scratch-file": steps.scratch.copy(f[0])
            case "rename-scratch": steps.scratch.rename(f[0], to: f[1])
            default: steps.scratch.rewrite(f[0], f[1])
            }
            if let problem { return .failed(problem, nil) }
        case "files" where openPanel != nil: return specChoose(f)
        case "folder": return specChooseFolder(f)
        case "cancel-files":
            guard let openPanel else { return .failed("no panel for files or a folder is open", nil) }
            openPanel.cancel(nil)
            return .next
        case "deliver-promise", "fail-promise": return sendPromised(f, fails: line.verb == "fail-promise")
        case "stop-drop": return specStopDrop(f)
        case "files", "drop", "files-at", "drop-at":
            return specFiles(f, picking: line.verb.hasPrefix("files"), located: line.verb.hasSuffix("-at"))
        case "set-date", "set-time", "observe-date", "observe-time":
            let date = line.verb.hasSuffix("-date")
            let setting = line.verb.hasPrefix("set-")
            let kind = date ? "date picker" : "time picker"
            let (node, miss) = one(kind, observationOnly: !setting)
            guard let node else { return miss }
            guard let picker = node.view as? CivilPicker, picker.showsDate == date else {
                return .failed("\(line.verb) needs a \(kind)", nil)
            }
            let (_, rest) = Host.locator(f)
            guard rest.count == 1 else { return .failed("\(line.verb) needs a value", nil) }
            let valid = date ? PickerWire.day(rest[0]) != nil : PickerWire.seconds(rest[0]) != nil
            guard valid else { return .failed("\(Host.quote(rest[0])) is not a valid \(date ? "date" : "time")", nil) }
            if setting {
                guard picker.isEnabled else { return .failed("the \(kind) is disabled", nil) }
                _ = picker.enter(rest[0])
                guard picker.sendSpecAction() else { return .failed("the picker has no active target", nil) }
            } else {
                emit("@\(line.k) obs")
                emit("|" + picker.observation(fullTime: true))
            }
        case "pick":
            let (_, rest) = Host.locator(f)
            let (node, miss) = one("colour well", observationOnly: false)
            guard let node else { return miss }
            guard let well = node.view as? NSColorWell else {
                return .failed("pick needs a colour well", nil)
            }
            guard well.isEnabled else { return .failed("the colour well is disabled", nil) }
            guard rest.count == 1, let color = ColorWords.rgb(rest[0]) else {
                return .failed("pick needs six hexadecimal digits", nil)
            }
            well.color = color
            guard well.sendSpecAction() else { return .failed("the colour well has no active target", nil) }
        default:
            return performControlStep(line)
        }
        return .next
    }

    /// Steps of values, the pointer, menus and the app itself.
    private func performControlStep(_ line: SpecSteps.Line) -> Performed {
        let f = line.fields
        switch line.verb {
        case "increment", "decrement", "slide":
            let (parts, rest) = Host.locator(f)
            let sliding = line.verb == "slide"
            let (node, miss) = locateOne(parts, as: sliding ? "slider or editable level" : "stepper, slider or editable level")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            let description = Host.describe(parts)
            if let control = node.view as? NSControl, !control.isEnabled {
                return .failed("\(description) is disabled", nil)
            }
            let up = line.verb == "increment"
            let value = rest.first.flatMap { Int64($0) }
            if sliding, value == nil { return .failed("slide needs a whole number", nil) }
            switch node.view {
            case let stepper as InputStepper where !sliding:
                if up { _ = stepper.accessibilityPerformIncrement() }
                else { _ = stepper.accessibilityPerformDecrement() }
            case let level as InputLevelIndicator:
                guard level.isEditable else { return .failed("\(description) is read-only", nil) }
                if let value { setLevel(level) { $0.clamped(value) } }
                else if up { _ = level.accessibilityPerformIncrement() }
                else { _ = level.accessibilityPerformDecrement() }
            case let slider as NSSlider:
                if let value {
                    slider.doubleValue = Double(value)
                    guard slider.sendSpecAction() else { return .failed("the slider has no active target", nil) }
                } else if up { _ = slider.accessibilityPerformIncrement() }
                else { _ = slider.accessibilityPerformDecrement() }
            default:
                return .failed("\(description) does not support \(line.verb)", nil)
            }
        case "drag-row": return dragRow(f)
        case "drag-out": return dragOut(f)
        case "drag-divider":
            let (parts, rest) = Host.locator(f)
            let (node, result) = locateOne(parts, as: "split")
            guard let node else { return result }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard let split = node.view as? SplitBox else {
                return .failed("\(Host.describe(parts)) is not a split", nil)
            }
            guard rest.count == 1, let points = Int(rest[0]) else { return .failed("drag-divider needs a whole number of points", nil) }
            split.dragDivider(to: CGFloat(Double(points)))
        case "move":
            guard f.count == 2, let x = Double(f[0]), let y = Double(f[1]) else { return .failed("move needs x and y", nil) }
            let window = specWindow
            moveSpecPointer(to: window.windowPoint(NSPoint(x: x, y: y)), in: window)
        case "leave":
            leaveSpecPointer()
        case "sweep":
            let v = f.compactMap { Double($0) }
            guard v.count == 6, v[4] >= 1 else { return .failed("sweep needs x0 y0 x1 y1 moves ms", nil) }
            guard let steps = specSteps else { return .failed("sweep outside a spec", nil) }
            sweep(v) { $0.run(spec: steps) }
            return .handedOver
        case "scroll", "scroll-at":
            return specScroll(f, located: line.verb == "scroll-at")
        case "scroll-to":
            return specScrollTo(Host.locator(f).0)
        case "phase":
            guard let bench else { return .failed("phase needs ROC_BENCH=1", nil) }
            bench.phase = f.first ?? ""
        case "stats":
            guard let bench else { return .failed("stats needs ROC_BENCH=1", nil) }
            bench.report()
        case "screenshot":
            return screenshot(line)
        case "window":
            for owner in documentWindows {
                say("window \(owner.window.windowNumber) id \(owner.windowID)")
            }
        case "window-shown":
            let owner: WindowHost
            if f.isEmpty {
                guard documentWindows.count == 1, let only = documentWindows.first else {
                    return .failed("expect-window needs a window locator unless exactly one window is open", nil)
                }
                owner = only
            } else {
                let (node, miss) = locateOne(Host.locator(f).0, as: "window")
                guard let node else { return miss }
                guard let matched = window(of: node) else { return .failed("the window is no longer open", nil) }
                owner = matched
            }
            // What AppKit has, and not what the page asks for.
            let isUp = owner.window.isVisible || owner.window.isMiniaturized || owner.isBehindTab
            emit("@\(line.k) obs")
            emit("|window \(isUp ? "visible" : "hidden")")
        case "set-region":
            guard Region.setSpec(f.first ?? "") else { return .failed("\(Host.quote(f.first ?? "")) names no region that macOS knows", nil) }
            NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        case "wait":
            return .wait(Double(f.first ?? "") ?? 0)
        case "reload":
            guard let app = NSApp.delegate as? AppDelegate, let steps = specSteps else { return .failed("reload found no engine to reload", nil) }
            guard let fresh = app.reload() else {
                // The next steps answer the panel, and those after it find the new page.
                guard printService?.isAsking == true else { return .failed("reload found no engine to reload", nil) }
                break
            }
            fresh.run(spec: steps)
            return .handedOver
        case "dump":
            guard documentWindows.count == 1, let only = documentWindows.first else {
                return .failed("expect-dump needs exactly one open window; use expect-tree with a window locator", nil)
            }
            var lines: [String] = []
            Observe.excludingHarness { lines = only.dumpWindow() }
            emit("@\(line.k) obs")
            for l in lines { emit("|" + l) }
        case "menu":
            if let failure = menuMirror.choose(path: f) { return .failed(failure, nil) }
        case "context-menu", "menu-button":
            return chooseLocal(f, asContext: line.verb == "context-menu")
        case "menu-item":
            guard let menu = menuMirror.openLocal else { return .failed("no menu is open: open one first with (context-menu LOCATOR) or (menu-button LOCATOR). A menu closes when its element leaves the page", nil) }
            if let failure = menuMirror.choose(path: f, in: menu) { return .failed(failure, nil) }
        case "toolbar-menu":
            let (parts, rest) = Host.locator(f)
            let (node, miss) = locateOne(parts, as: "toolbar menu")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard rest.count == 1, let title = rest.first else { return .failed("toolbar-menu needs one item title", nil) }
            guard let owner = window(of: node) else { return .failed("the toolbar has no window", nil) }
            if let failure = owner.toolbar.choose(node, title: title) { return .failed(failure, nil) }
        case "menu-bar":
            emit("@\(line.k) obs")
            Menus.nameEditCommands(for: specWindow.drivenSheet?.content.window ?? specWindow.window)
            for row in menuMirror.dump() { emit("|" + row) }
        default:
            return performObservation(line)
        }
        return .next
    }

    /// Steps that only print what an expectation compares, and the steps of services.
    private func performObservation(_ line: SpecSteps.Line) -> Performed {
        let f = line.fields
        switch line.verb {
        case "announcements":
            let announcements = specSteps?.announcements ?? []
            emit("@\(line.k) obs")
            if f.isEmpty {
                emit("|count \(announcements.count)")
            } else {
                guard f.count == 1, let number = Int(f[0]), number > 0 else {
                    return .failed("an announcement number must be a positive integer", nil)
                }
                if number <= announcements.count {
                    let entry = announcements[number - 1]
                    // The expectation compares the exact text, including app paths.
                    print("|\(entry.politeness.rawValue) \(Host.quote(entry.text))")
                }
            }
            return .next
        case "accessible":
            let (parts, _) = Host.locator(f)
            let (node, miss) = locateOne(parts, as: "accessible element")
            guard let node else { return miss }
            var fact: Result<String, AccessibilityProbe.Failure> = .failure(.ignored)
            Observe.excludingHarness {
                let owner = window(of: node)
                if let item = statusItems[node] {
                    fact = AccessibilityProbe.element(item.place.button)
                } else if let holder = owner?.popover(node)?.presentedHolder {
                    fact = AccessibilityProbe.element(holder)
                } else if let owner, ToolbarDelegate.isCommand(node), let item = owner.toolbar.item(node) {
                    fact = AccessibilityProbe.toolbarItem(item, in: owner.window)
                } else if let alert = WindowHost.accessibleAlert(node) {
                    fact = alert
                } else if let owner, node.name == "ui-sheet" || parts.last?.kind == "window" {
                    fact = AccessibilityProbe.element(owner.window)
                } else {
                    let control: NSView? = switch node.view {
                    case let list as ListBox: list.table
                    case let outline as OutlineBox: outline.table
                    case let tiles as TilesBox: tiles.collection
                    case _ where node.parent?.view is TilesBox: (node.parent?.view as? TilesBox)?.cellView(for: node)
                    case _ where node.name == "ui-outline-row": rowOutline(of: node).flatMap { $0.0.rowView(for: $0.1) }
                    default: node.controlAccessibilityView
                    }
                    if let control { fact = AccessibilityProbe.element(control) }
                }
            }
            switch fact {
            case .success(let fact):
                emit("@\(line.k) obs")
                emit("|" + fact)
            case .failure(let failure):
                return .failed(failure.message, nil)
            }
        case "accessibility":
            do {
                let window = specWindow.drivenSheet?.content ?? specWindow
                var tree: [String] = []
                try Observe.excludingHarness { tree = try AccessibilityProbe.window(window.window) }
                emit("@\(line.k) obs")
                for row in tree { emit("|" + row) }
            } catch {
                fatal((error as? AccessibilityProbe.Failure)?.message ?? "could not read the accessibility tree")
            }
        case "tree":
            // The one node a locator finds, as an S-expression.
            let (parts, _) = Host.locator(f)
            let found = locate(parts)
            if let node = found.nodes.first, found.nodes.count == 1 {
                guard let owner = window(of: node) else { return .failed("the named element has no window", nil) }
                var out: [String] = []
                Observe.excludingHarness {
                    if parts.last?.kind == "window" {
                        out = owner.dumpWindow()
                    } else {
                        var tree: [String] = []
                        owner.tree(node, 0, &tree)
                        out = tree
                    }
                }
                emit("@\(line.k) obs")
                for l in out { emit("|" + l) }
            } else {
                emit("@\(line.k) obs")
                emit("|count \(found.nodes.count)")
                for c in found.candidates { emit("|candidate \(SpecSteps.escape(c))") }
            }
        case "find":
            let (parts, _) = Host.locator(f)
            let found = locate(parts)
            emit("@\(line.k) obs")
            emit("|count \(found.nodes.count)")
            if found.nodes.count == 1 {
                let n = found.nodes[0]
                let text = parts.last?.kind == "window" ? window(of: n)?.window.title ?? "" : shown(n)
                emit("|text \(SpecSteps.escape(text))")
                if let reason = unseen(n) { emit("|\(reason.rawValue) true") }
                if let toggle = n.view as? NSSwitch { emit("|checked \(Host.checkWord(toggle.state))") }
                if Host.toggles.contains(n.name ?? ""), let b = n.view as? NSButton { emit("|checked \(Host.checkWord(b.state))") }
                if let list = rowContainer(containing: n) { emit("|selected \(list.isSelected(n))") }
                if Host.controls.contains(n.name ?? ""), let c = n.view as? NSControl { emit("|disabled \(!c.isEnabled)") }
                if n.name == "ui-text-area", let text = window(of: n)?.focusView(n) as? NSTextView { emit("|disabled \(!text.isEditable)") }
                if n.view is RadioGroup { emit("|disabled \(n.attrs["enabled"] == "false")") }
                if let item = window(of: n)?.toolbar.item(n) { emit("|disabled \(!item.isEnabled)") }
                if let split = n.view as? SplitBox {
                    emit("|primary \(split.primaryPoints)")
                    emit("|collapsed \(split.actual.rawValue)")
                }
            } else {
                for c in found.candidates { emit("|candidate \(SpecSteps.escape(c))") }
            }
        default:
            if let done = drawingStep(line) { return done }
            if line.verb == "await-work", let number = f.first, number != "computing" {
                guard f.count == 1, let number = Int(number), number > 0 else { return .failed("await-work takes the number of a request", nil) }
                return .later { [self] in await giveHeldAnswer(number) }
            }
            if line.verb == "await-work", f.isEmpty { PrintService.drawPages() }
            if line.verb == "hold-answers" { holdBegins() }
            if let done = serviceSpecStep(line) { return done }
            if let done = performEffect(line) { return done }
            fatal("spec input: unknown step \(line.verb); this host and the macos.roc tool are from different releases")
        }
        return .next
    }

    /// How far each view begins from the leading side of their window, in points.
    private func specLeadingEdges(_ fields: [String], number: Int) -> Performed {
        var offset = 0
        var edges: [CGFloat] = []
        var owner: NSWindow?
        while offset < fields.count {
            let parts = Host.takeLocator(fields, at: &offset)
            let (node, miss) = locateOne(parts, as: "view to compare")
            guard let node else { return miss }
            switch unseen(node) {
            case .clipped: return .failed("\(Host.describe(parts)) is hidden, or outside the visible area", nil)
            case .hiddenWindow: return .failed("\(Host.describe(parts)) is in a window that is hidden", nil)
            case .behindTab: return .failed("\(Host.describe(parts)) is in a window that is a tab behind another", nil)
            case .detached, nil: break
            }
            guard let view = node.view, let window = view.window, let content = window.contentView else {
                return .failed("\(Host.describe(parts)) is not in a window", nil)
            }
            if let owner, owner !== window { return .failed("expect-aligned compares views of one window", nil) }
            owner = window
            content.layoutSubtreeIfNeeded()
            let frame = view.convert(view.alignmentRect(forFrame: view.bounds), to: content)
            edges.append(content.userInterfaceLayoutDirection == .rightToLeft ? content.bounds.maxX - frame.maxX : frame.minX)
        }
        emit("@\(number) obs")
        for edge in edges { emit("|edge \(Double(edge))") }
        return .next
    }

    private func specTabOrder(_ fields: [String], number: Int) -> Performed {
        var offset = 0
        var expected: [ObjectIdentifier: Int] = [:]
        var index = 0
        var owner: WindowHost?
        while offset < fields.count {
            let parts = Host.takeLocator(fields, at: &offset)
            guard !parts.isEmpty else { return .failed("missing locator in expect-tab-order", nil) }
            let (node, miss) = locateOne(parts, as: "control in Tab order")
            guard let node else { return miss }
            guard let targetWindow = window(of: node) else { return .failed("the control has no window", nil) }
            if let owner, owner !== targetWindow {
                return .failed("Tab order belongs to one window", nil)
            }
            owner = targetWindow
            guard let view = targetWindow.focusView(node) else {
                return .failed("\(Host.describe(parts)) has no mounted view", nil)
            }
            index += 1
            if expected.updateValue(index, forKey: ObjectIdentifier(view)) != nil {
                return .failed("\(Host.describe(parts)) names a control more than once in expect-tab-order", nil)
            }
        }
        guard let owner else { return .failed("missing controls in expect-tab-order", nil) }
        emit("@\(number) obs")
        for view in owner.keyViewLoop() {
            if let index = expected[ObjectIdentifier(view)] {
                emit("|tab \(index)")
            } else if let node = owner.focusNode(view) {
                emit("|tab other \(SpecSteps.escape(node.name ?? "control")) \(SpecSteps.escape(shown(node)))")
            } else {
                emit("|tab other control")
            }
        }
        return .next
    }

    private func editDraft(_ node: Node, line: SpecSteps.Line, args: [String], description: String) -> Performed {
        guard let field = node.view as? EditableLabel, let editor = field.editor else {
            return .failed("\(description) is not being edited", nil)
        }
        let value = args.first ?? ""
        switch line.verb {
        case "fill":
            field.replaceDraft(with: value, range: NSRange(location: 0, length: editor.string.utf16.count))
        case "type", "commit":
            let range = editor.hasMarkedText() ? editor.markedRange() : editor.selectedRange()
            field.replaceDraft(with: value, range: range)
        case "compose":
            let range = editor.hasMarkedText() ? editor.markedRange() : editor.selectedRange()
            editor.setMarkedText(value, selectedRange: NSRange(location: value.utf16.count, length: 0),
                                 replacementRange: range)
            if value.isEmpty, editor.hasMarkedText() { editor.unmarkText() }
        case "select-text":
            guard args.count == 2, let a = UInt64(value), let last = args.last, let b = UInt64(last) else {
                return .failed("select-text needs two unsigned scalar offsets", nil)
            }
            editor.setSelectedRange(ScalarSelection(a, b).range(in: editor.string))
        case "text-range":
            let range = ScalarSelection(range: editor.selectedRange(), in: editor.string)
            emit("@\(line.k) obs")
            emit("|selection \(range.start) \(range.end)")
        default: preconditionFailure("unexpected draft operation")
        }
        return .next
    }

    func locateOne(_ parts: [LocPart], as what: String) -> (Node?, Performed) {
        let found = locate(parts)
        if found.nodes.count == 1 { return (found.nodes[0], .next) }
        return (nil, .failed("found \(found.nodes.isEmpty ? "no" : "\(found.nodes.count) of") \(Host.describe(parts)), looking for a \(what); a step acts on exactly one", found))
    }

    private func hiddenText(_ owner: WindowHost) -> String {
        "\(Host.quote(owner.window.title)) is hidden: show it first, as with a status item, a menu command or (reopen)"
    }

    /// The menu bar and status items stay when the window is hidden.
    private func isBesideWindows(_ target: Node) -> Bool {
        var cursor: Node? = target
        while let node = cursor {
            if node.name == "ui-status-item" || node.name == "ui-menu-bar" { return true }
            cursor = node.parent
        }
        return false
    }

    func blockedInteraction(at target: Node) -> Performed? {
        guard let window = window(of: target) else { return nil }
        if let root = window.root {
            var child: Node?
            var cursor: Node? = target
            while let node = cursor {
                if StackKind.hides(node) { return .failed("the target is in a hidden stack", nil) }
                if let child, node.name == "ui-popover", child === node.popoverContent,
                   window.popover(node)?.presentedHolder == nil {
                    return .failed("the popover is unavailable", nil)
                }
                if node === root { break }
                child = node
                cursor = node.parent
            }
        }
        let owner = window.sheetOwner ?? window
        if window.isHidden, !isBesideWindows(target) { return .failed(hiddenText(owner), nil) }
        if owner.isBehindTab {
            return .failed("\(Host.quote(owner.window.title)) is a tab behind another: choose it with activate-window", nil)
        }
        if let entry = window.drivenAlert,
           !(target.name == "ui-alert-button" && target.parent === entry.node) {
            return .failed("an alert is up: \(Host.quote(entry.node.alertMessage))", nil)
        }
        if let owner = window.sheetOwner {
            guard owner.drivenSheet?.content === window else { return .failed("the sheet is waiting to present", nil) }
        } else if let entry = window.drivenSheet {
            return .failed("the window is under a sheet: \(Host.quote(entry.node.attrs["label"] ?? ""))", nil)
        }
        if fileService?.hasPanel(window) == true {
            if printService?.isOpen(over: window.window) == true {
                return .failed("a print panel is open; answer it with print-to-pdf, cancel-print or fail-print", nil)
            }
            let asksForFiles = scriptedPanels?.opens.contains { $0.window === window.window } == true
            return .failed(asksForFiles ? "a panel for files or a folder is open; answer it with files, folder or cancel-files"
                : "a save panel is open; answer it with save-file-at, cancel-save-file or fail-save-file", nil)
        }
        return nil
    }

    /// What a person can't do while a menu is open.
    private static let inputVerbs: Set<String> = [
        "click", "context-menu", "menu-button", "toolbar-menu", "menu", "dismiss", "fill", "edit", "add-token", "remove-token", "move-token",
        "type", "select-text", "compose", "commit", "clear", "submit", "toggle", "select", "select-all", "activate", "expand", "collapse",
        "deselect", "move-column", "move-column-at", "press-column", "press-column-at", "hover", "choose", "focus", "press", "drop", "files", "folder", "move", "sweep", "scroll",
        "drag-divider", "drag-row", "drag-out", "increment", "decrement", "set-date", "set-time", "slide", "pick", "choose-at", "drop-at", "files-at", "stop-drop", "scroll-at",
        "close-window", "window-size", "drag", "wheel", "pinch", "hover-at",
    ]

    /// Asks for the menu as AppKit does for a click, and chooses from it. Without
    /// a title it stays open. Only showing it is left out, which would wait for a person.
    private func chooseLocal(_ f: [String], asContext: Bool) -> Performed {
        let (parts, path) = Host.locator(f)
        if asContext, let row = parts.last, row.kind == "list-row#" {
            let scope = locate(Host.allButLast(parts))
            let target = scope.nodes.count == 1 ? scope.nodes[0].locatorScope : nil
            let boxes = target.map { lists(in: $0.root, excluding: $0.excluding).compactMap { $0 as? ListBox } } ?? []
            guard boxes.count == 1, let number = Int(row.text), (1...max(1, boxes[0].rowCount)).contains(number) else {
                return .failed("\(Host.describe(parts)) is not a row of exactly one list", nil)
            }
            if let blocked = blockedInteraction(at: scope.nodes[0]) { return blocked }
            return open(contextMenu(in: boxes[0].table, at: boxes[0].table.rect(ofRow: number - 1)), of: parts, path, waitsIn: boxes[0])
        }
        let (node, miss) = locateOne(parts, as: asContext ? "context menu" : "menu button")
        guard let node else { return miss }
        if let blocked = blockedInteraction(at: node) { return blocked }
        if asContext { return open(contextMenu(at: node), of: parts, path, waitsIn: shownNode(node).flatMap(rowList(of:))?.0) }
        if let item = statusItems[node] {
            let name = Host.describe(parts)
            guard let menu = item.menu else { return .failed("\(name) has no menu, so press it with (click \(name))", nil) }
            return refusal(of: node, name) ?? open(menu, of: parts, path, waitsIn: nil)
        }
        let menu = (node.view as? NSPopUpButton).flatMap { $0.isEnabled ? $0.menu : nil }
        guard let menu = menu as? LocalMenu else {
            let isDisabled = (node.view as? NSPopUpButton)?.menu is LocalMenu
            return .failed("\(Host.describe(parts)) is \(isDisabled ? "disabled" : "not a menu button")", nil)
        }
        return open(menu, of: parts, path, waitsIn: nil)
    }

    /// In an app with several windows an item is in none of them, so it is asked itself.
    private func refusal(of statusItem: Node, _ name: String) -> Performed? {
        refusesCommands(at: statusItem) ? .failed("\(name) waits for the sheet or alert that is open", nil) : nil
    }

    private func open(_ menu: NSMenu?, of parts: [LocPart], _ path: [String], waitsIn list: ListBox?) -> Performed {
        guard let menu = menu as? LocalMenu else {
            guard (list?.table as? ListTable)?.waitsForMenu == true else { return .failed("\(Host.describe(parts)) has no context menu", nil) }
            return path.isEmpty ? .next : .failed("the menu waits for an answer, so open it, let the answer come with await-work, and then choose with menu-item", nil)
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        if path.isEmpty { return .next }
        if let failure = menuMirror.choose(path: path, in: menu) { return .failed(failure, nil) }
        return .next
    }

    private func contextMenu(at node: Node) -> NSMenu? {
        var place: (view: NSView, rect: NSRect)?
        if let shown = shownNode(node), let (list, row) = rowList(of: shown), let index = list.rowModel.index(of: row) {
            place = (list.table, list.table.rect(ofRow: index))
        } else if let shown = shownNode(node), let (outline, row) = rowOutline(of: shown), let index = outline.rowModel.index(of: row) {
            place = (outline.table, outline.table.rect(ofRow: index))
        } else if let view = shownView(node) {
            place = (view, view.bounds)
        }
        return place.flatMap { contextMenu(in: $0.view, at: $0.rect) }
    }

    private func contextMenu(in view: NSView, at rect: NSRect) -> NSMenu? {
        guard let window = view.window else { return nil }
        let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return nil }
        for view in sequence(first: view, next: \.superview) {
            if let menu = view.menu(for: click) { return menu }
            if (view as? ListTable)?.waitsForMenu == true { return nil }
        }
        return nil
    }

    private func choose(_ f: [String], located: Bool) -> Performed {
        let (parts, rest) = located ? Host.locator(f) : ([], f)
        let arg = rest.first ?? ""
        let target: Node
        let index: Int
        if located {
            let (node, miss) = locateOne(parts, as: "dropdown, segmented control, radio group, combo box or token field")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            let choices: [String]
            switch node.name {
            case "ui-dropdown", "ui-segmented", "ui-radio-group":
                choices = (node.view as? any ChoiceControl)?.offered.map { $0.label } ?? []
            case "ui-combo-box":
                choices = Host.suggestions(node.attrs["suggestions"])
            case "ui-token-field":
                choices = Host.suggestions(node.attrs["completions"])
            default:
                return .failed("\(Host.describe(parts)) is not a dropdown, segmented control, radio group, combo box or token field", nil)
            }
            let match = node.name == "ui-token-field"
                ? choices.firstIndex { TokenField.sameToken($0, arg) }
                : choices.firstIndex(of: arg)
            guard let match else {
                return .failed("\(Host.describe(parts)) does not offer \(Host.quote(arg))", Located(nodes: [node], candidates: choices, want: arg))
            }
            target = node
            index = match
        } else {
            if !isMultiWindow, let blocked = blockedInteraction(at: root) { return blocked }
            var controls: [(node: Node, index: Int)] = []
            var choices: [String] = []
            walkSpecTree(root) { n in
                guard n.name == "ui-dropdown" || n.name == "ui-segmented" else { return }
                let these = (n.view as? any ChoiceControl)?.offered.map { $0.label } ?? []
                choices += these
                if let match = these.firstIndex(of: arg) { controls.append((n, match)) }
            }
            guard controls.count == 1, let choice = controls.first else {
                return .failed("found \(controls.isEmpty ? "no" : "\(controls.count)") dropdowns or segmented controls offering \(arg); a step acts on exactly one", Located(nodes: controls.map(\.node), candidates: choices, want: arg))
            }
            target = choice.node
            if let blocked = blockedInteraction(at: target) { return blocked }
            index = choice.index
        }
        if let popup = target.view as? NSPopUpButton {
            popup.selectItem(at: index)
            guard popup.sendSpecAction() else { return .failed("the dropdown has no active target", nil) }
        } else if let control = target.view as? NSSegmentedControl {
            control.selectedSegment = index
            guard control.sendSpecAction() else { return .failed("the segmented control has no active target", nil) }
        } else if let group = target.view as? RadioGroup, group.buttons.indices.contains(index) {
            let button = group.buttons[index]
            if !button.isEnabled { return .failed("\(Host.describe(parts)) is disabled", nil) }
            button.performClick(nil)
        } else if let field = target.view as? TokenField {
            guard field.isEnabled else { return .failed("\(Host.describe(parts)) is disabled", nil) }
            field.choose(arg, node: target, host: self)
        } else if let combo = target.view as? NSComboBox {
            if !combo.isEnabled { return .failed("\(Host.describe(parts)) is disabled", nil) }
            if combo.indexOfSelectedItem == index {
                // AppKit will not notify the delegate if the row was already selected.
                textEditing(target)?.changed(host: self, replacement: arg)
            } else {
                combo.selectItem(at: index)
                textEditing(target)?.reconcile()
            }
        } else {
            return .failed("the chosen control has no dropdown, segmented control, radio group, combo box or token field view", nil)
        }
        return .next
    }

    package func scratched(_ path: String) -> String { specSteps?.scratch.resolve(path) ?? path }

    private var scriptedPanels: ScriptedFilePanels? { fileService?.filePanels as? ScriptedFilePanels }

    /// The files panel of the window that the spec acts in or of its sheet, or else
    /// the only one that is open.
    private var openPanel: ScriptedFilePanels.Panel? {
        let panels = scriptedPanels?.opens ?? []
        let shown = [specWindow.drivenSheet?.content.window, specWindow.window]
        return shown.lazy.compactMap { window in panels.first { $0.window === window } }.first ?? (panels.count == 1 ? panels[0] : nil)
    }

    private func specChoose(_ files: [String]) -> Performed {
        guard let openPanel, case .open(let choice) = openPanel.question else { return .failed("no files panel is open", nil) }
        let paths = files.map(scratched)
        if let refusal = choice.refusal(of: paths) { return .failed("the files panel \(refusal)", nil) }
        openPanel.choose(paths)
        return .next
    }

    private func specChooseFolder(_ f: [String]) -> Performed {
        guard let openPanel, case .folder = openPanel.question else { return .failed("no folder panel is open", nil) }
        let path = f.first ?? ""
        var info = stat()
        let fileTypeMask: mode_t = 0o170000
        let directoryMode: mode_t = 0o040000
        guard stat(path, &info) == 0, info.st_mode & fileTypeMask == directoryMode else {
            return .failed("\(SpecSteps.quote(path)) is no folder, so nobody can choose it", nil)
        }
        guard f.count == 2 else { openPanel.choose([path]); return .next }
        let filled = f[1] == "odd" ? specSteps?.scratch.oddFolder(like: path) : Int(f[1]).flatMap { specSteps?.scratch.folder(like: path, times: $0) }
        guard let filled else {
            return .failed("could not fill a folder from \(SpecSteps.quote(path))", nil)
        }
        openPanel.choose([filled])
        return .next
    }

    private func specFiles(_ f: [String], picking: Bool, located: Bool) -> Performed {
        if located {
            let (parts, paths) = Host.locator(f)
            let kind = picking ? "file button" : "drop zone"
            let (node, miss) = locateOne(parts, as: kind)
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard node.name == (picking ? "ui-file-button" : "ui-drop-zone") else {
                return .failed("\(Host.describe(parts)) is not a \(kind)", nil)
            }
            guard node.view != nil else { return .failed("\(Host.describe(parts)) is not drawn, so scroll it into view first", nil) }
            if picking {
                guard let button = node.view as? NSButton, button.isEnabled else {
                    return .failed("\(Host.describe(parts)) is not an enabled file button", nil)
                }
                if let refusal = FileChoice(of: node).refusal(of: paths.map(scratched)) { return .failed("\(Host.describe(parts)) \(refusal)", nil) }
            }
            if picking { deliverFiles(withoutAccessTo: paths.map(scratched), type: "change", at: node) } else { specDrop(paths, at: node) }
        } else {
            // `files` picks on the one file button, or on the one drop zone
            // if there are no buttons. `drop` uses the one drop zone.
            var buttons: [Node] = [], zones: [Node] = []
            walkSpecTree(root) { n in
                if n.name == "ui-file-button" { buttons.append(n) }
                if n.name == "ui-drop-zone" { zones.append(n) }
            }
            let usesButton = picking && !buttons.isEmpty
            let controls = usesButton ? buttons : zones
            guard controls.count == 1, let node = controls.first else {
                return .failed("found \(controls.count) \(usesButton ? "file buttons" : "drop zones"); \(picking ? "files" : "drop") needs exactly one", nil)
            }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard node.view != nil else {
                return .failed("the \(usesButton ? "file button" : "drop zone") is not drawn, so scroll it into view first", nil)
            }
            if usesButton, let refusal = FileChoice(of: node).refusal(of: f.map(scratched)) { return .failed("the file button \(refusal)", nil) }
            if picking { deliverFiles(withoutAccessTo: f.map(scratched), type: usesButton ? "change" : "drop", at: node) } else { specDrop(f, at: node) }
        }
        return .next
    }

    private func specScroll(_ f: [String], located: Bool) -> Performed {
        let box: RowContainer
        let row: String
        let window: WindowHost
        if located {
            let (parts, rest) = Host.locator(f)
            let (node, miss) = locateOne(parts, as: "list")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            guard let list = node.view as? RowContainer else {
                return .failed("\(Host.describe(parts)) is not a list", nil)
            }
            box = list
            guard let owner = self.window(of: node) else { return .failed("the list has no window", nil) }
            window = owner
            row = rest.first ?? ""
        } else {
            guard let list = firstList(in: specScope) else { return .failed("no list to scroll", nil) }
            box = list
            window = specWindow
            row = f.first ?? ""
        }
        let count = box.rowCount
        guard let k = Int(row), k >= 0, k < count else {
            return .failed("the list has \(count) rows, so no row \(row) to scroll to", nil)
        }
        let previous = observeTick(window, activity: .scroll)
        defer { endTick(previous) }
        let started = bench != nil || observation != nil ? HostClock.now() : nil
        box.scroll(toRow: k)
        window.window.contentView?.layoutSubtreeIfNeeded()
        if let started {
            let ended = HostClock.now()
            let duration = HostClock.elapsed(from: started, to: ended)
            observation?.syncNs += Int64(duration)
            probes.report(at: ended) { $0.scrolled(duration: duration, at: $1) }
        }
        return .next
    }

    /// Why a person can't see an element, by the word that `expect-visible` reads.
    private enum Unseen: String {
        case detached, clipped
        case behindTab = "behind-tab"
        case hiddenWindow = "hidden-window"
    }

    /// Why a person could not see `n` if no other app's window covered it, or nil when
    /// they could. An element without a view of its own, such as a menu item, gives nil.
    private func unseen(_ n: Node) -> Unseen? {
        if let owner = window(of: n) {
            if owner.isHidden { return isBesideWindows(n) ? nil : .hiddenWindow }
            if (owner.sheetOwner ?? owner).isBehindTab { return .behindTab }
        }
        let view = presentationView(n, visibleRow: true)
        if let rows = (enclosingScroll(of: n, includingRows: true) as? RowContainer).flatMap(rowsView) {
            // A realized cell can be detached while offscreen.
            guard let view, view.isDescendant(of: rows), hasVisibleBounds(view) else { return .clipped }
            return nil
        }
        guard let view else { return nil }
        if view.window == nil, window(of: n).map({ isInHeldPopover(view, of: $0) }) != true { return .detached }
        return hasVisibleBounds(view) ? nil : .clipped
    }

    /// A presented popover holds its content. A spec run opens no window for it.
    private func isInHeldPopover(_ view: NSView, of owner: WindowHost) -> Bool {
        owner.popovers.contains { popover in
            popover.presentedHolder.map(view.isDescendant) == true
        }
    }

    private func hasVisibleBounds(_ view: NSView) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor else { return false }
        // AppKit may report the clip rectangle in the view's coordinates,
        // even when it falls entirely outside the view's own bounds.
        return !view.visibleRect.intersection(view.bounds).isEmpty
    }

    private func enclosingScroll(of target: Node, includingRows: Bool = false) -> Box? {
        var (child, node) = (target, target.parent)
        // The page of a sheet or a popover is in no scroll area of its window.
        while let ancestor = node, ancestor.name != "ui-sheet", ancestor.name != "ui-popover" || child === ancestor.popoverAnchor {
            if let box = ancestor.view as? ScrollBox { return box }
            if includingRows, let list = ancestor.view as? ListBox { return list }
            if includingRows, let outline = ancestor.view as? OutlineBox { return outline }
            if includingRows, let tiles = ancestor.view as? TilesBox { return tiles }
            (child, node) = (ancestor, ancestor.parent)
        }
        return nil
    }

    private func specScrollTo(_ parts: [LocPart]) -> Performed {
        let (node, miss) = locateOne(parts, as: "scroll target")
        guard let node else { return miss }
        if let blocked = blockedInteraction(at: node) { return blocked }
        let shown = shownView(node), box = enclosingScroll(of: node) as? ScrollBox
        // The page of a window, a sheet or a popover scrolls what has no area of its own.
        guard let area: NSScrollView = box ?? (shown?.enclosingScrollView as? PageView), let document = area.documentView else {
            return .failed("\(Host.describe(parts)) is outside a scroll area", nil)
        }
        guard let view = shown, view.isDescendant(of: document) else {
            return .failed("\(Host.describe(parts)) has no view in its scroll area", nil)
        }
        let description = Host.describe(parts)
        guard !view.isHiddenOrHasHiddenAncestor else {
            return .failed("\(description) is hidden in its scroll area", nil)
        }
        let clip = area.contentView
        let exposed = clip.visibleRect.intersection(clip.bounds)
        guard !exposed.isEmpty else {
            return .failed("\(description) cannot be reached because its nearest scroll area is clipped", nil)
        }
        let target = view.convert(view.bounds, to: document)
        let visible = area.documentVisibleRect
        let exposedDocument = document.convert(exposed, from: clip)
        // The two edges define a range of acceptable origins. If the
        // target is larger than the viewport, keep it across the viewport.
        // Fit the target into the exposed part of the viewport. For a
        // nested scroll area, the outer clip can cover part of the viewport.
        func offset(_ origin: CGFloat, _ exposedOrigin: CGFloat, _ exposedLength: CGFloat,
                    _ start: CGFloat, _ end: CGFloat) -> CGFloat {
            let trailing = end - exposedLength
            let nearest = min(max(exposedOrigin, min(start, trailing)), max(start, trailing))
            return origin + (nearest - exposedOrigin)
        }
        let x = offset(visible.minX, exposedDocument.minX, exposedDocument.width, target.minX, target.maxX)
        let y = offset(visible.minY, exposedDocument.minY, exposedDocument.height, target.minY, target.maxY)
        if let box { box.scrollDocument(to: NSPoint(x: x, y: y)) } else { document.scroll(NSPoint(x: x, y: y)) }
        guard hasVisibleBounds(view) else {
            return .failed("\(description) cannot be brought into view by its nearest scroll area", nil)
        }
        return .next
    }

    /// The elements that can be disabled.
    static let toggles: [String] = ["ui-checkbox", "ui-switch", "ui-disclosure"]
    static let controls = ["ui-button", "ui-menu-button", "ui-link", "ui-checkbox", "ui-switch", "ui-disclosure", "ui-text-field",
                           "ui-dropdown", "ui-segmented", "ui-slider", "ui-stepper", "ui-level", "ui-color-well", "ui-date-picker", "ui-time-picker", "ui-file-button"] + namedFieldKinds

    /// A locator's parts from a step's fields (`n kind text …`), and the
    /// fields after it.
    static func locator(_ f: [String]) -> ([LocPart], [String]) {
        var offset = 0
        let parts = takeLocator(f, at: &offset)
        var rest: [String] = []
        for index in offset..<f.count { rest.append(f[index]) }
        return (parts, rest)
    }

    static func takeLocator(_ fields: [String], at offset: inout Int) -> [LocPart] {
        guard offset < fields.count, let count = Int(fields[offset]),
              count >= 0, count <= (fields.count - offset - 1) / 2 else { return [] }
        offset += 1
        var parts: [LocPart] = []
        parts.reserveCapacity(count)
        for _ in 0..<count {
            parts.append(LocPart(kind: fields[offset], text: fields[offset + 1]))
            offset += 2
        }
        return parts
    }

    static func allButLast(_ parts: [LocPart]) -> [LocPart] {
        var out: [LocPart] = []
        for i in 0..<max(parts.count - 1, 0) { out.append(parts[i]) }
        return out
    }

    /// A locator as a spec writes it, for a message.
    static func describe(_ parts: [LocPart]) -> String {
        var shown: [String] = []
        for p in parts {
            if p.kind == "nth#", let last = shown.popLast() {
                // `(button "Remove" 2)`: the K-th of the part before.
                shown.append("\(last.dropLast()) \(p.text))")
                continue
            }
            if p.kind == "sheet-only" {
                shown.append("(sheet)")
                continue
            }
            if p.kind == "sheet" || p.kind == "window" {
                shown.append("(\(p.kind) \(Host.quote(p.text)))")
                continue
            }
            if p.kind == "text-label" || p.kind == "editable-text-label" {
                let base = String(p.kind.dropLast("-label".count))
                shown.append("(\(base) :label \(Host.quote(p.text)))")
                continue
            }
            shown.append(p.kind.hasSuffix("#") ? "(\(p.kind.dropLast()) \(p.text))" : p.text.isEmpty ? "(\(p.kind))" : "(\(p.kind) \(Host.quote(p.text)))")
        }
        guard var inner = shown.last else { return "nothing" }
        var i = shown.count - 1
        while i > 0 { i -= 1; inner = "(within \(shown[i]) \(inner))" }
        return inner
    }

    /// Everything a locator matches, each part looked for inside the one
    /// thing the part before it found.
    func locate(_ parts: [LocPart]) -> Located {
        var scope = root
        var excluded: Node? = nil
        var result = Located(nodes: [root], candidates: [], want: "")
        for (i, part) in parts.enumerated() {
            if part.kind == "nth#" {
                // `(button "Remove" 2)`: the K-th of what the part before found.
                guard let k = Int(part.text), k >= 1, k <= result.nodes.count else { return Located(nodes: [], candidates: result.candidates, want: part.text) }
                result = Located(nodes: [result.nodes[k - 1]], candidates: [], want: part.text)
                if i < parts.count - 1 {
                    let next = result.nodes[0].locatorScope
                    scope = next.root
                    excluded = next.excluding
                }
                continue
            }
            if i < parts.count - 1, parts[i + 1].kind == "nth#" {
                result = locate(part.kind, part.text, in: scope, excluding: excluded)
                continue
            }
            result = locate(part.kind, part.text, in: scope, excluding: excluded)
            if i < parts.count - 1 {
                guard result.nodes.count == 1 else { return result }
                let next = result.nodes[0].locatorScope
                scope = next.root
                excluded = next.excluding
            }
        }
        return result
    }

    func locate(_ kind: String, _ text: String, in scope: Node, excluding: Node? = nil) -> Located {
        var nodes: [Node] = []
        var candidates: [String] = []
        func note(_ s: String) { if !s.isEmpty, candidates.count < 200, !candidates.contains(s) { candidates.append(s) } }
        switch kind {
        case "window":
            for owner in documentWindows {
                guard let node = owner.root, scope === root || scope.contains({ $0 === node }) else { continue }
                let title = owner.window.title
                if title == text { nodes.append(node) } else { note(title) }
            }
        case "status-bar":
            for owner in documentWindows {
                if let bar = owner.statusBar, scope === root || scope.contains({ $0 === bar }) { nodes.append(bar) }
            }
        case "sheet", "sheet-only":
            let presented = windows.compactMap { $0.drivenSheet }
            for entry in presented where scope.contains({ $0 === entry.node }) {
                let label = entry.node.attrs["label"] ?? ""
                candidates.append(label)
                if kind == "sheet-only" || text == label { nodes.append(entry.node) }
            }
        case "alert":
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == "ui-alert" else { return }
                if n.alertMessage == text { nodes.append(n) } else { note(n.alertMessage) }
            }
        case "editable-text":
            materializeRows(in: lists(in: scope, excluding: excluding)) { n in
                guard n.name == "ui-editable-text" else { return false }
                let value = n.attrs["value"] ?? ""
                if value.utf8.elementsEqual(text.utf8) { return true }
                note(value)
                return false
            }
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == "ui-editable-text" else { return }
                let value = n.attrs["value"] ?? ""
                if value.utf8.elementsEqual(text.utf8) { nodes.append(n) } else { note(value) }
            }
        case "status-item":
            // They belong to the app, so no window's tree has them.
            for item in statusItems.all where scope.contains({ $0 === item.node }) {
                let name = item.node.attrs["label"] ?? ""
                if name == text { nodes.append(item.node) } else { note(name) }
            }
        case "toolbar-item":
            walkSpecTree(scope, excluding: excluding) { n in
                guard ToolbarDelegate.isCommand(n), let toolbar = window(of: n)?.toolbar,
                      toolbar.isShown, let item = toolbar.item(n) else { return }
                if item.label == text { nodes.append(n) } else { note(item.label) }
            }
        case "toolbar-search":
            walkSpecTree(scope, excluding: excluding) { n in
                if n.name == ToolbarDelegate.searchName, window(of: n)?.toolbar.isShown == true { nodes.append(n) }
            }
        case "button", "checkbox", "menu-button":
            let name = "ui-\(kind)"
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == name || (scope.name == "ui-alert" && n.name == "ui-alert-button" && kind == "button") else { return }
                let title = kind == "button" ? n.textContent : n.attrs["title"] ?? ""
                if title == text { nodes.append(n) } else { note(title) }
            }
        case "editable-text-label":
            materializeRows(in: lists(in: scope, excluding: excluding)) { n in
                guard n.name == "ui-editable-text" else { return false }
                let label = Host.controlLabel(n.attrs["label"]) ?? ""
                if label == text { return true }
                note(label)
                return false
            }
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == "ui-editable-text" else { return }
                let label = Host.controlLabel(n.attrs["label"]) ?? ""
                if label == text { nodes.append(n) } else { note(label) }
            }
        case "text-label":
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == "ui-text" || n.name == "ui-status-text", !waitsForSight(n),
                      !isMultiWindow || window(of: n) != nil else { return }
                let label = Host.controlLabel(n.attrs["label"]) ?? ""
                if label == text { nodes.append(n) } else { note(label) }
            }
        case "text":
            // The title of a button says little about a text that is missing.
            var titles: [String] = []
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name != nil, n.name != "ui-secure-field", n.lazy == nil, !waitsForSight(n),
                      !isMultiWindow || window(of: n) != nil else { return }
                let t = n.name == "ui-text-field" ? (n.view as? NSTextField)?.stringValue ?? "" : specTextContent(n)
                let leaf = !n.children.contains { $0.name != nil && isInSpecTree($0) && specTextContent($0) == t }
                guard leaf else { return }
                if t == text { nodes.append(n) } else if n.name == "ui-button" { titles.append(t) } else if !n.children.contains(where: { $0.name != nil }) { note(t) }
            }
            if candidates.isEmpty { titles.forEach(note) }
        case "outline", "outline#", "tiles", "tiles#":
            walkSpecTree(scope, excluding: excluding) { n in
                let view: NSView? = kind.hasPrefix("tiles") ? (n.view as? TilesBox)?.collection : (n.view as? OutlineBox)?.table
                guard let view else { return }
                let label = view.accessibilityLabel() ?? ""
                if kind.hasSuffix("#") || text.isEmpty || label == text { nodes.append(n) } else { note(label) }
            }
            if kind.hasSuffix("#") {
                if let k = Int(text), k >= 1, k <= nodes.count { nodes = [nodes[k - 1]] }
                else { nodes = [] }
            }
        case "outline-row#", "tile#":
            let boxes = lists(in: scope, excluding: excluding).filter { kind == "tile#" ? $0 is TilesBox : $0 is OutlineBox }
            if boxes.count == 1, let k = Int(text), k >= 1, let row = boxes[0].rowModel.node(at: k - 1) {
                materialize(row)
                nodes.append(row)
            }
        case "list-row", "outline-row", "tile":
            func matchesKind(_ box: any RowContainer) -> Bool {
                switch kind {
                case "tile": box is TilesBox
                case "outline-row": box is OutlineBox
                default: box is ListBox
                }
            }
            materializeRows(in: lists(in: scope, excluding: excluding).filter(matchesKind)) {
                guard $0.name != nil, $0.name != "ui-sheet" else { return false }
                let shown = specTextContent($0)
                if shown == text { return true }
                if !$0.children.contains(where: { $0.name != nil }) { note(shown) }
                return false
            }
            walkSpecTree(scope, excluding: excluding) { n in
                guard let box = n.parent?.view as? RowContainer, matchesKind(box), n.name != nil else { return }
                var matches = false
                walkSpecTree(n) { child in
                    if child.name != nil, child.name != "ui-sheet", specTextContent(child) == text { matches = true }
                }
                if matches {
                    nodes.append(n)
                } else {
                    walkSpecTree(n) { child in
                        if child.name != nil, !child.children.contains(where: { $0.name != nil }) { note(specTextContent(child)) }
                    }
                }
            }
        case "list-row#":
            let boxes = lists(in: scope, excluding: excluding).compactMap { $0 as? ListBox }
            if boxes.count == 1, let k = Int(text), k >= 1, let row = boxes[0].rowModel.node(at: k - 1) {
                materialize(row)
                nodes.append(row)
            }
        case "text-field", "text-field#", "text-area", "text-area#", "dropdown", "dropdown#", "segmented", "segmented#", "slider", "slider#",
             "switch", "switch#", "radio-group", "radio-group#", "stepper", "stepper#", "level", "level#",
             "date-picker", "date-picker#", "time-picker", "time-picker#",
             "color-well", "color-well#", "progress", "progress#", "spinner", "spinner#", "status-text", "status-text#", "image", "image#", "file-button", "file-button#",
             "drop-zone", "drop-zone#", "list", "list#", "scroll", "scroll#", "link", "link#",
             "disclosure", "disclosure#", "group-box", "group-box#", "split", "split#", "popover", "popover#",
             "secure-field", "secure-field#", "search-field", "search-field#", "combo-box", "combo-box#", "token-field", "token-field#":
            let indexed = kind.hasSuffix("#")
            let control = indexed ? String(kind.dropLast()) : kind
            let name = "ui-\(control)"
            walkSpecTree(scope, excluding: excluding) { n in
                guard n.name == name || (control == "image" && n.view is Picture)
                    || (control == "list" && n.view is ListBox) else { return }
                if control == "popover", window(of: n)?.popover(n)?.presentedHolder == nil { return }
                if indexed || text.isEmpty {
                    nodes.append(n)
                } else {
                    let label = switch control {
                    case "file-button", "link": n.textContent
                    case "group-box": n.attrs["title"] ?? ""
                    default: n.controlLabel
                    }
                    if label == text { nodes.append(n) } else { note(label) }
                }
            }
            if indexed {
                if let k = Int(text), k >= 1, k <= nodes.count {
                    nodes = [nodes[k - 1]]
                } else {
                    candidates = ["\(nodes.count) matching controls"]
                    nodes = []
                }
            }
        case "surface":
            walkSpecTree(scope, excluding: excluding) { n in
                guard let s = n.view as? DrawingSurface else { return }
                if s.label == text { nodes.append(n) } else { note(s.label) }
            }
        case "hover-target#":
            var targets: [Node] = []
            walkSpecTree(scope, excluding: excluding) { if $0.listeners["hover"] != nil { targets.append($0) } }
            if let k = Int(text), k >= 1, k <= targets.count { nodes.append(targets[k - 1]) }
        default:
            fatal("spec input: unknown locator \(kind); this host and the macos.roc tool are from different releases")
        }
        return Located(nodes: nodes, candidates: nodes.count == 1 ? [] : candidates, want: text)
    }

    /// Make the rows that a step names, and leave the others deferred as the
    /// app has them. Each is compared as a copy that is in no window.
    private func materializeRows(in boxes: [any RowContainer], holding matches: (Node) -> Bool) {
        for box in boxes {
            for row in box.rowModel.rows {
                guard let lazy = row.lazy else { continue }
                let copy = Node(row.kind)
                copy.attrs = row.attrs
                Self.fill(copy, from: lazy)
                var found = false
                walkSpecTree(copy) { if matches($0) { found = true } }
                if found { materialize(row) }
            }
        }
    }

    private func isInSpecTree(_ node: Node) -> Bool {
        if node.name == "ui-pane", window(of: node)?.panes?.isCollapsed(node) == true { return false }
        if node.name == "ui-sheet" {
            return window(of: node)?.sheetOwner?.drivenSheet?.node === node
        }
        if isMultiWindow, node.name == "ui-menu-bar" || node.name == "ui-dock-tile" || node.name == "ui-status-item" {
            return false
        }
        return true
    }

    func walkSpecTree(_ node: Node, excluding: Node? = nil, _ visit: (Node) -> Void) {
        guard node !== excluding, isInSpecTree(node) else { return }
        visit(node)
        for child in node.children { walkSpecTree(child, excluding: excluding, visit) }
    }

    private func specTextContent(_ node: Node) -> String {
        if !isMultiWindow, primaryWindow.sheets.ordered.isEmpty { return node.textContent }
        var text = ""
        walkSpecTree(node) { child in
            if case .text = child.kind { text += child.text }
            if child.name == "ui-status-text" || child.name == "ui-editable-text" { text += child.textContent }
        }
        return text
    }

    private func rowContainer(containing node: Node) -> (any RowContainer)? {
        var row = node
        while let parent = row.parent {
            if let container = parent.view as? RowContainer {
                return (row === node || shownNode(row) === node) ? container : nil
            }
            row = parent
        }
        return nil
    }

    /// The list, outline or tile grid at or under `scope` that gets the keys.
    private func focusedRows(in scope: Node) -> RowContainer? {
        guard let focus = window(of: scope)?.focusResponder else { return nil }
        return lists(in: scope).first { rowsView($0) === focus }
    }

    /// The view of a list, outline or tile grid that has its rows and takes its keys.
    private func rowsView(_ box: RowContainer) -> NSView? {
        (box as? ListBox)?.table ?? (box as? OutlineBox)?.table ?? (box as? TilesBox)?.collection
    }

    /// A press on a row gives its list the focus first. Gives the failure when the
    /// list can't have it. A held popover has no window, and so no focus.
    func focusRows(_ box: RowContainer) -> Performed? {
        guard let rows = rowsView(box), let window = rows.window, window.focusResponder !== rows else { return nil }
        return window.makeFirstResponder(rows) ? nil : .failed("the list could not take the focus", nil)
    }

    /// The edit that the press ended took the row out, so the press reaches nothing.
    private func missRow(of box: RowContainer) -> Performed {
        (box as? ListBox)?.ignoreClick()
        return .next
    }

    /// The list or grid of `(list-row K)` or `(tile K)`, and K.
    private func numberedRow(_ parts: [LocPart], _ last: LocPart) -> (box: (any RowContainer)?, k: Int, miss: Performed) {
        let scope = locate(Host.allButLast(parts))
        guard parts.count == 1 || scope.nodes.count == 1 else {
            return (nil, 0, .failed("found \(scope.nodes.count) of \(Host.describe(Host.allButLast(parts))); a step acts on exactly one", scope))
        }
        let target = parts.count == 1 ? (root: specScope, excluding: nil) : scope.nodes[0].locatorScope
        if let blocked = blockedInteraction(at: target.root) { return (nil, 0, blocked) }
        let tiles = last.kind == "tile#"
        let boxes = lists(in: target.root, excluding: target.excluding).filter { tiles ? $0 is TilesBox : $0 is ListBox }
        guard boxes.count == 1, let box = boxes.first else {
            return (nil, 0, .failed("found \(boxes.count) \(tiles ? "tiles grids" : "lists"); (\(tiles ? "tile" : "list-row") K) needs exactly one", nil))
        }
        guard let k = Int(last.text), k >= 1, k <= box.rowCount else {
            let place = tiles ? "the grid has \(box.rowCount) tiles, so no tile" : "the list has \(box.rowCount) rows, so no row"
            return (nil, 0, .failed("\(place) \(last.text)", nil))
        }
        if let row = box.rowModel.node(at: k - 1), let blocked = blockedInteraction(at: row) { return (nil, 0, blocked) }
        return (box, k, .next)
    }

    /// The list that holds a row, and the row's place in it.
    private func rowOfList(_ parts: [LocPart]) -> (box: ListBox?, row: Int, miss: Performed) {
        if let last = parts.last, last.kind == "list-row#" {
            let (box, k, miss) = numberedRow(parts, last)
            return (box as? ListBox, k - 1, miss)
        }
        let (node, miss) = locateOne(parts, as: "list row")
        guard let node else { return (nil, 0, miss) }
        if let blocked = blockedInteraction(at: node) { return (nil, 0, blocked) }
        guard let box = rowContainer(containing: node) as? ListBox,
              let index = box.rowModel.index(of: node) ?? node.parent.flatMap(box.rowModel.index(of:)) else {
            return (nil, 0, .failed("\(Host.describe(parts)) is not a list row", nil))
        }
        return (box, index, .next)
    }

    /// A drag of a row, from where AppKit tells the list that it began and ended.
    private func dragRow(_ fields: [String]) -> Performed {
        var at = 0
        let (from, row, miss) = rowOfList(Host.takeLocator(fields, at: &at))
        guard let from else { return miss }
        guard at < fields.count else { return .failed("drag-row needs a destination", nil) }
        let place = fields[at]
        at += 1
        let into: ListBox, below: Int
        if place == "before" {
            let (box, row, miss) = rowOfList(Host.takeLocator(fields, at: &at))
            guard let box else { return miss }
            (into, below) = (box, row)
        } else if place == "last" {
            if at == fields.count {
                (into, below) = (from, from.rowCount)
            } else {
                let (node, miss) = locateOne(Host.takeLocator(fields, at: &at), as: "list")
                guard let node else { return miss }
                if let blocked = blockedInteraction(at: node) { return blocked }
                guard let box = node.view as? ListBox else { return .failed("only a list takes rows", nil) }
                (into, below) = (box, box.rowCount)
            }
        } else {
            return .failed("drag-row destination must be 'before' or 'last', not \(SpecSteps.quote(place))", nil)
        }
        let lifted = ListPlace(row, in: from.rowModel), gap = ListPlace(below, in: into.rowModel, aboveRow: true)
        guard from.canLift(row) else { return .failed("the row can't be dragged: its list has no on_move, or the row can't be selected", nil) }
        guard into.takesRows(of: from) else { return .failed("the list doesn't take the row: both lists need on_move and the same table", nil) }
        if let failed = focusRows(from) { return failed }
        from.lift(lifted)
        into.drop(from: from, into: gap)
        return .next
    }

    /// A drag out of the app, by what AppKit asks the view and what a receiver then
    /// asks of the promise. The file lands beside those that a save panel saves.
    private func dragOut(_ fields: [String]) -> Performed {
        let (parts, rest) = Host.locator(fields)
        let promise: NSFilePromiseProvider?
        if parts.last?.kind.hasPrefix("list-row") == true {
            let (list, row, miss) = rowOfList(parts)
            guard let list else { return miss }
            if let failed = focusRows(list) { return failed }
            promise = list.tableView(list.table, pasteboardWriterForRow: row) as? NSFilePromiseProvider
            if promise != nil { list.dragBegan() }
        } else {
            let (node, miss) = locateOne(parts, as: "drag source")
            guard let node else { return miss }
            if let blocked = blockedInteraction(at: node) { return blocked }
            var view = node.view
            while let above = view, !(above is DragSourceView) { view = above.superview }
            promise = (view as? DragSourceView)?.promise()
        }
        guard let promise, let source = promise.delegate else { return .failed("\(Host.describe(parts)) can't be dragged out of the app", nil) }
        if rest == ["cancel"] { return .next }
        guard let folder = specSteps?.scratch.saves() else { return .failed("drag-out could not make its folder", nil) }
        let place = URL(fileURLWithPath: folder + "/" + source.filePromiseProvider(promise, fileNameForType: promise.fileType))
        let queue = source.operationQueue?(for: promise) ?? .main
        let asked = Receiver(promise: promise, source: source, place: place, waits: requests.claimWork())
        queue.addOperation { asked.ask() }
        return .next
    }

    /// macOS asks for the file away from the main thread.
    private struct Receiver: @unchecked Sendable {
        let promise: NSFilePromiseProvider, source: any NSFilePromiseProviderDelegate, place: URL
        let waits: Pending.Request

        func ask() {
            source.filePromiseProvider(promise, writePromiseTo: place) { [waits] _ in
                MainActorFIFO.shared.post { waits.finish() }
            }
        }
    }

    /// The lists at or under `scope`.
    func lists(in scope: Node, excluding: Node? = nil) -> [RowContainer] {
        var found: [RowContainer] = []
        func search(_ n: Node) {
            guard n !== excluding, isInSpecTree(n) else { return }
            if let box = n.view as? RowContainer { found.append(box); return }
            for child in n.children { search(child) }
        }
        search(scope)
        return found
    }

    /// The text a node shows: a control's title or value, a text's string.
    func shown(_ n: Node) -> String {
        if n.name == "ui-alert" { return n.alertMessage }
        if n.name == "ui-popover" { return n.popoverLabel }
        if n.name == "ui-menu-button" { return n.attrs["title"] ?? "" }
        if let item = statusItems[n] { return item.place.button.title }
        if ToolbarDelegate.isCommand(n) { return n.attrs["title"] ?? window(of: n)?.toolbar.item(n)?.label ?? "" }
        switch n.view {
        case let popup as NSPopUpButton: return popup.titleOfSelectedItem ?? ""
        case let group as RadioGroup: return group.selectedButton?.title ?? ""
        case let control as NSSegmentedControl: return control.selectedSegment >= 0 ? control.label(forSegment: control.selectedSegment) ?? "" : ""
        case is NSButton where n.name == "ui-disclosure": return n.attrs["label"] ?? ""
        case let b as NSButton: return Self.title(of: b, n)
        case let box as GroupBox: return box.title
        case let well as NSColorWell: return Host.colorWellText(well.color) ?? ""
        case let slider as NSSlider:
            return Host.sliderDisplayedValue(slider, n).map(String.init) ?? ""
        case let stepper as InputStepper: return String(stepper.number.value)
        case let level as InputLevelIndicator: return String(level.number.value)
        case let field as TokenField: return field.committed.joined(separator: ", ")
        case is NSTextField where n.name == "ui-secure-field": return ""
        case let f as NSTextField: return f.stringValue
        case let s as NSScrollView where n.name == "ui-text-area": return (s.documentView as? NSTextView)?.string ?? ""
        case is NSProgressIndicator: return Host.progressText(n)
        default: return n.textContent
        }
    }
}


extension Node {
    /// A popover scope contains its presented controls, beside its anchor;
    /// a disclosure scope contains its expanded body, excluding its header row.
    fileprivate var locatorScope: (root: Node, excluding: Node?) {
        if name == "ui-popover" {
            return (popoverContent ?? Node(.comment), nil)
        }
        if name == "ui-disclosure",
           let row = parent, row.name == "ui-hstack",
           let group = row.parent, group.name == "ui-vstack",
           group.children.first === row {
            return (group, row)
        }
        return (self, nil)
    }
}

/// Events without a meaning of their own, which wait in AppKit's queue like a person's.
@MainActor
private final class StepEvents {
    static let shared = StepEvents()
    private var waiting: [Int: () -> Void] = [:]
    private var last = 0
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { [weak self] event in
            guard let self, event.windowNumber == 0, let arrived = self.waiting.removeValue(forKey: event.data1) else { return event }
            arrived()
            return nil
        }
    }

    func post(_ arrived: @escaping () -> Void) {
        last += 1
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: last, data2: 0) else {
            fatal("AppKit did not make the event that a step comes with")
        }
        waiting[last] = arrived
        NSApp.postEvent(event, atStart: false)
    }
}
