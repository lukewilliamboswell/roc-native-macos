import AppKit
import HostCore
import HostObserve

/// The decisions shared by native and driven window and application callbacks.
struct WindowLifecycle {
    struct Candidate {
        let id: UInt64
        let edited: Bool
        let hasHandler: Bool
        let hasSheet: Bool
        /// The person changed something in a sheet of the window.
        let hasEditedSheet: Bool
    }

    /// `blocked` names the window whose sheet keeps the app open.
    enum Quit: Equatable { case now, cancel, blocked(UInt64), ask(UInt64) }
    enum Close: Equatable { case native, blocked, dispatch }
    enum Command: UInt16, CaseIterable { case cancel = 231, quit = 232, continueQuit = 233 }
    private enum Hold { case waiting(UInt64), asking, writing }

    var guardOn = false
    private var hold: Hold?
    /// The window that this quit asked last.
    private(set) var asked: UInt64?
    /// The windows that the person has answered for in this quit. What they put in one
    /// after that takes its answer back.
    private(set) var answered: Set<UInt64> = []
    /// The page let this quit go on, so the leave guard doesn't hold it any more.
    private(set) var passesGuard = false
    /// The person did something since the quit last asked, so it can ask again.
    private(set) var hasActed = false
    private(set) var exiting = false
    /// The app ends after the input that waits. Nobody could answer an alert,
    /// a sheet or a popover that a turn opens now.
    private(set) var leaving = false
    /// The last window has closed, so there is nothing to come back to.
    private(set) var windowClosed = false
    var terminationPending: Bool { hold != nil }
    var asking: Bool {
        if case .asking = hold { return true }
        return false
    }

    static func close(_ candidate: Candidate?) -> Close {
        if candidate?.hasSheet == true { return .blocked }
        return candidate?.hasHandler == true ? .dispatch : .native
    }

    /// A quit asks each window with changes until it has an answer, also one that opened
    /// or changed meanwhile, with a leave guard or without. The guard alone asks one window
    /// once. What the person entered in a sheet keeps the app open, because no window can
    /// ask about it while the sheet is up.
    mutating func quit(key: UInt64?, windows: [Candidate]) -> Quit {
        if exiting { return .now }
        if terminationPending { return .cancel }
        if let held = Self.editedSheet(key: key, windows: windows) {
            forgetAnswers()
            return .blocked(held)
        }
        guard let target = next(key: key, windows: windows) else {
            guard guardOn, asked != nil, !passesGuard else { return .now }
            forgetAnswers()
            return .cancel
        }
        guard !target.hasSheet else {
            forgetAnswers()
            return .blocked(target.id)
        }
        asked = target.id
        hasActed = false
        hold = .waiting(target.id)
        return .ask(target.id)
    }

    private func next(key: UInt64?, windows: [Candidate]) -> Candidate? {
        let edited = windows.filter { $0.edited && !answered.contains($0.id) }
        let asksForGuard = guardOn && !passesGuard && asked == nil && edited.isEmpty
        let eligible = (asksForGuard ? windows : edited).filter(\.hasHandler)
        return eligible.first { $0.id == key } ?? eligible.first
    }

    /// Whether a quit that the page lets go on still has something to ask.
    func hasToAsk(key: UInt64?, windows: [Candidate]) -> Bool {
        Self.editedSheet(key: key, windows: windows) != nil || next(key: key, windows: windows) != nil
    }

    /// The person has answered for this window, as it is now.
    mutating func answer(for window: UInt64) {
        answered.insert(window)
        passesGuard = true
    }

    /// *Quit Anyway* gives up what the asked window saves. A window that is still to be asked has no
    /// answer yet.
    mutating func quitAnyway() {
        if case .waiting = hold { return }
        if let asked { answer(for: asked) }
    }

    /// The person did something in the window. An answer covers only what was there before.
    mutating func changed(_ window: UInt64) {
        answered.remove(window)
        hasActed = true
    }

    /// The page marks the window as edited, which it was not.
    mutating func marked(_ window: UInt64) { answered.remove(window) }

    /// The page lets the quit go on, whether or not the person has answered.
    mutating func pass() { passesGuard = true }

    /// *Quit Anyway* was about something else, so the guard asks again too.
    mutating func askAgain() {
        asked = nil
        hasActed = true
    }

    /// Nobody did anything since this window was asked, so to ask it again could go on for
    /// ever, such as with a page that saves by itself on a full disk.
    func wouldRepeat(windows: [Candidate]) -> Bool {
        !hasActed && windows.contains { $0.id == asked && $0.edited && $0.hasHandler && !answered.contains($0.id) }
    }

    /// The quit has ended, and so have its answers.
    mutating func forgetAnswers() {
        asked = nil
        answered = []
        passesGuard = false
        hasActed = false
    }

    /// The window whose sheet has something that the person entered.
    static func editedSheet(key: UInt64?, windows: [Candidate]) -> UInt64? {
        (windows.first { $0.hasEditedSheet && $0.id == key } ?? windows.first(where: \.hasEditedSheet))?.id
    }

    mutating func beginAsk(_ id: UInt64) -> Bool {
        guard case .waiting(let target) = hold, target == id else { return false }
        hold = .asking
        return true
    }

    /// The decision to quit waits, for files or for the input before it. `held`
    /// when AppKit was told that its reply comes later.
    mutating func beginWriting(held: Bool) {
        if held || terminationPending { hold = .writing }
    }

    /// Decide again, for a reply that AppKit still waits for. False when the
    /// app decided meanwhile.
    mutating func endWriting() -> Bool {
        guard case .writing = hold, !exiting else { return false }
        hold = nil
        return true
    }

    func shouldCancel(hasSheet: Bool, saving: @autoclosure () -> Bool) -> Bool {
        if case .asking = hold { return !hasSheet && !saving() }
        return false
    }

    mutating func leave(windowClosed closed: Bool = false) {
        leaving = true
        if closed { windowClosed = true }
    }

    /// The quit waits for files, and the person can still turn back.
    mutating func stay() { leaving = windowClosed }

    mutating func beginExit() { exiting = true }

    /// Take the one outstanding native reply before calling AppKit.
    mutating func finish(allow: Bool) -> Bool {
        let reply = terminationPending
        hold = nil
        forgetAnswers()
        if allow { exiting = true }
        return reply
    }
}

extension Host {
    private func windowDeclaration(_ owner: WindowHost) -> Node? {
        owner.declarationNode
    }

    private func closeCandidate(_ owner: WindowHost, node: Node?) -> WindowLifecycle.Candidate {
        .init(id: owner.windowID, edited: node?.attrs["edited"] == "true",
              hasHandler: node?.listeners["close-request"] != nil, hasSheet: owner.hasAttachedSheet,
              hasEditedSheet: owner.sheets.ordered.contains { $0.content.wasEdited })
    }

    func shouldClose(_ native: NSWindow) -> Bool {
        guard canTurn() else { return false }
        guard let owner = window(for: native), owner.window === native, owner.sheetOwner == nil else { return true }
        finishInput(in: owner)
        guard canTurn() else { return false }
        let declaration = windowDeclaration(owner)
        switch WindowLifecycle.close(closeCandidate(owner, node: declaration)) {
        case .native: return true
        case .blocked: return false
        case .dispatch:
            owner.askedToClose = owner.isBehindTab ? lastInput : nil
            sendWindowEvent("close-request", "close", to: owner)
            return false
        }
    }

    /// A window is about to close, or the app to quit. Deliver what the
    /// person typed and did before that decides. A gesture whose row has not
    /// loaded ends without it, in one window or in all.
    func finishInput(in owner: WindowHost? = nil) {
        guard canTurn() else { return }
        // The keys behind such a gesture can type, so they come first.
        endWaits(in: owner)
        commitDrafts()
        settleInput()
    }

    /// The declaration generation also protects a single native window
    /// whose conditional declaration was replaced during this turn.
    func sendWindowEvent(_ name: String, _ text: String = "", to owner: WindowHost) {
        guard let node = owner.declarationNode, let id = node.id,
              let listener = node.listeners[name] else { return }
        let event = WindowEvent(identity: owner.identity, name: name,
                                declaration: isMultiWindow ? owner.generation : declaredWindowGeneration)
        send(id, listener.handler, Array(text.utf8), windowEvent: event, event: name == "activate" ? .passing : .action,
             order: !lifecycleCanSettle && !turnQueue.applying ? .nextTurn : .immediate)
    }

    func canDeliverWindowEvent(_ event: QueuedEvent) -> Bool {
        guard let target = event.windowEvent, let owner = ownership.window(for: target.identity),
              target.declaration == (isMultiWindow ? owner.generation : declaredWindowGeneration),
              let node = owner.declarationNode, node.id == event.node,
              node.listeners[target.name]?.handler == event.handler else { return false }
        return target.name != "close-request" || !owner.hasAttachedSheet
    }

    func shouldTerminate(keyWindow: NSWindow?) -> NSApplication.TerminateReply {
        if halted { return .terminateNow }
        finishInput()
        if lifecycle.exiting { return lifecycle.terminationPending ? .terminateCancel : .terminateNow }
        if !lifecycleCanSettle {
            quitAfterTurn = true
            return .terminateCancel
        }
        guard !lifecycle.terminationPending else { return .terminateCancel }
        if lostEditKeepsApp() { return .terminateCancel }
        // No save changes this answer, so the person need not wait for one.
        let (key, candidates) = quitCandidates(keyWindow)
        if let held = WindowLifecycle.editedSheet(key: key, windows: candidates) {
            showWhatKeepsApp(held)
            return .terminateCancel
        }
        if waitToQuit(keyWindow: keyWindow) { return .terminateLater }
        return decideQuit(keyWindow: keyWindow)
    }

    /// The page stays alive while its files are written, so it hears what
    /// became of them, and a person can still turn back.
    private func waitToQuit(keyWindow: NSWindow?) -> Bool {
        let waits = quitWait.begin(canStay: true) { [weak self, weak keyWindow] in
            self?.resumeQuit($0, keyWindow: keyWindow)
        }
        if waits { lifecycle.beginWriting(held: true) }
        return waits
    }

    private func resumeQuit(_ quit: Bool, keyWindow: NSWindow?) {
        guard canTurn() else { return }
        guard quit else { return finishTermination(allow: false) }
        guard lifecycleCanSettle else {
            MainActorHop.post { [weak self, weak keyWindow] in self?.resumeQuit(true, keyWindow: keyWindow) }
            return
        }
        // The person may have gone on typing while the app waited.
        finishInput()
        // That input can have given the quit back, which holds it until the person was told.
        guard canTurn(), !quitWait.isStaying, lifecycle.endWriting() else { return }
        // A drop that arrived can have begun a save.
        if waitToQuit(keyWindow: keyWindow) { return }
        let reply = decideQuit(keyWindow: keyWindow)
        switch reply {
        case .terminateLater: break
        case .terminateNow:
            // The process can end in the reply, so the callbacks unwind first.
            MainActorHop.post { [self] in
                if specSteps == nil { replyToTermination?(true) } else { cleanSpecExit() }
            }
        default: if specSteps == nil { replyToTermination?(false) }
        }
    }

    /// The window of a plain root has no declaration, and can have a sheet.
    private func quitCandidates(_ keyWindow: NSWindow?) -> (UInt64?, [WindowLifecycle.Candidate]) {
        let preferred = window(for: keyWindow)
        return ((preferred?.sheetOwner ?? preferred ?? activeWindow)?.windowID,
                documentWindows.map { closeCandidate($0, node: $0.declarationNode) })
    }

    private func decideQuit(keyWindow: NSWindow?) -> NSApplication.TerminateReply {
        if lostEditKeepsApp() {
            quitWait.cancel()
            return .terminateCancel
        }
        let (key, candidates) = quitCandidates(keyWindow)
        switch lifecycle.quit(key: key, windows: candidates) {
        case .now:
            _ = lifecycle.finish(allow: true)
            return .terminateNow
        case .cancel:
            // What the person said of this quit is not said of the next one.
            quitWait.cancel()
            return .terminateCancel
        case .blocked(let id):
            quitWait.cancel()
            showWhatKeepsApp(id)
            return .terminateCancel
        case .ask(let id):
            // AppKit must receive terminateLater before the close handler can reply,
            // and the handler must hear the request before the next click or key.
            // This delivery and subsequent sheet and disk callbacks run in its modal mode.
            let target = documentWindows.first { $0.windowID == id }
            terminationOwner = target
            let declaration = target?.declarationNode
            afterInput { [weak self, weak declaration, weak target] in
                guard let self, self.lifecycle.beginAsk(id) else { return }
                guard let declaration, let target, target.host === self, target.declarationNode === declaration,
                      declaration.listeners["close-request"] != nil, !target.hasAttachedSheet else {
                    self.finishTermination(allow: false)
                    return
                }
                self.askToClose(target, declaration: declaration) {
                    // The page shows it with its question, or answers without one.
                    if target.isPresented { self.activateWindow(target) }
                }
            }
            return .terminateLater
        }
    }

    private func showWhatKeepsApp(_ id: UInt64) {
        if let owner = documentWindows.first(where: { $0.windowID == id }) { showWhatKeepsApp(owner) }
    }

    /// The quit is refused because of what is in this window, so the person sees it.
    func showWhatKeepsApp(_ owner: WindowHost) {
        activateWindow(owner)
        callForPerson?()
    }

    /// Ordering the edited window front can synchronously run its activation
    /// handler. A cancellation, replacement or new sheet ends this request.
    func askToClose(_ target: WindowHost, declaration: Node, activate: () -> Void) {
        activate()
        guard lifecycle.asking, canTurn() else { return }
        guard ownership.window(for: target.identity) === target, target.declarationNode === declaration,
              declaration.listeners["close-request"] != nil, !target.hasAttachedSheet else {
            finishTermination(allow: false)
            return
        }
        quitWait.pageIsAsked()
        sendWindowEvent("close-request", "quit", to: target)
    }

    /// The page is about to hear what a person did in the window that a quit asked,
    /// such as a press in its alert. The answer to the quit is what the page does
    /// now. A save that began before this was for something else.
    func answersQuit(in owner: WindowHost?) {
        guard lifecycle.asking, let owner, let asked = terminationOwner, owner.sheetOwner ?? owner === asked else { return }
        quitWait.pageIsAsked()
    }

    /// Native terminate can enter a nested run loop. Enter it outside the turn
    /// and outside MainActorFIFO's drain so its close and save callbacks can run.
    func requestNativeQuit() {
        guard !quitScheduled, !lifecycle.terminationPending, !lifecycle.exiting else { return }
        quitScheduled = true
        if specSteps != nil {
            post { [weak self] in
                guard let self else { return }
                self.quitScheduled = false
                self.specTerminates(keyWindow: self.activeWindow?.window)
                self.forgetUnlessQuitting()
            }
        } else {
            MainActorHop.post { [weak self] in
                guard let self else { return }
                self.quitScheduled = false
                if self.canTurn(), !self.lifecycle.terminationPending { self.terminateApplication?() }
                self.forgetUnlessQuitting()
            }
        }
    }

    /// The page sent `App.continue_quit`. It speaks for the person only in the turn of what they
    /// did, or of the request to close, and only about that window. Sent later, such as
    /// when a file has been written, it lets the quit go on and answers for nothing.
    func continueQuit() {
        lifecycleCommands.append(.continueQuit)
        // The turn can have taken away the alert with the button already, and the window is still known.
        guard let event = turnEvent, event.isAction, event.windowEvent.map({ $0.name == "close-request" }) ?? true,
              let owner = eventWindow else { return }
        lifecycle.answer(for: (owner.sheetOwner ?? owner).windowID)
    }

    /// The person did this. It takes back what they answered before for the window, and for a
    /// command of the menu bar also for the window that declares it.
    func takesAnswerBack(_ event: QueuedEvent) {
        for owner in [origin(of: event), event.isAppCommand ? nodes[event.node].flatMap(window(of:)) : nil] {
            if let owner { lifecycle.changed((owner.sheetOwner ?? owner).windowID) }
        }
    }

    /// macOS can refuse the quit before the app hears of it.
    private func forgetUnlessQuitting() {
        if !quitAfterTurn, !lifecycle.terminationPending, !lifecycle.exiting, !quitWait.isWaiting { lifecycle.forgetAnswers() }
    }

    /// `canStay` is false when the last window has closed.
    func finishTermination(allow: Bool, closeWindow: Bool = false, canStay: Bool = true) {
        guard !lifecycle.exiting else { return }
        guard allow else {
            quitWait.giveBack { [weak self] in self?.commitTermination(allow: false) }
            if quitWait.isWaiting, !lifecycle.windowClosed {
                lifecycle.stay()
                lifecycle.beginWriting(held: false)
            }
            return
        }
        let waits = quitWait.begin(canStay: canStay && !closeWindow) { [weak self] quit in
            guard let self, self.canTurn() else { return }
            let reopened = !canStay && self.isMultiWindow && !self.documentWindows.isEmpty
            if quit, !reopened {
                // Decide again, after what was done meanwhile. The answer to a
                // save panel begins a save.
                self.quitGoesOn = true
                self.settleWindowLifecycle()
            } else {
                self.commitTermination(allow: false)
            }
        }
        if waits {
            lifecycle.stay()
            lifecycle.beginWriting(held: false)
        } else {
            commitTermination(allow: true, closeWindow: closeWindow)
        }
    }

    /// The page answered with a job that saves, and asks nothing more. The quit waits
    /// for it, unless it has ended by now, and goes on if nothing is unsaved then. It does not ask that
    /// window again, which could save for ever on a disk that is full.
    private func waitForSaves() -> Bool {
        guard quitWait.pageAnsweredWithSave else { return false }
        waitForRunningSaves()
        return true
    }

    private func waitForRunningSaves() {
        guard quitWait.hasSaves else { return goOnAfterSaves(true) }
        let waits = quitWait.begin(canStay: true) { [weak self] quit in
            guard let self, self.canTurn() else { return }
            // One can have begun while the alert closed.
            if quit, self.quitWait.hasSaves { self.waitForRunningSaves() } else { self.goOnAfterSaves(quit) }
        }
        if waits { lifecycle.beginWriting(held: false) } else { goOnAfterSaves(true) }
    }

    /// The window that the quit asked, if it is still open.
    private var askedWindow: WindowHost? { terminationOwner.flatMap { ownership.window(for: $0.identity) } }

    /// The page saved, so the quit goes on unless something is still unsaved.
    private func goOnAfterSaves(_ quit: Bool) {
        guard quit else { return finishTermination(allow: false) }
        if quitWait.quitsAnyway {
            if !lifecycle.passesGuard { lifecycle.askAgain() }
            return decideAgain()
        }
        let isEdited = askedWindow?.declarationNode?.attrs["edited"] == "true"
        if lifecycle.guardOn || isEdited { endAsking() } else { decideAgain() }
    }

    /// The person can have typed in a sheet of another window meanwhile.
    private func decideAgain() {
        // A turn of the input that comes first can settle too, and must not decide.
        lifecycle.beginWriting(held: false)
        resumeQuit(true, keyWindow: nil)
    }

    /// The asked window decided and nothing is pending. One that closed agreed, so
    /// the quit goes on, and asks the next window with changes. One that is still
    /// open kept the quit back.
    private func endAsking() {
        guard askedWindow == nil else { return finishTermination(allow: false) }
        decideAgain()
    }

    private func commitTermination(allow: Bool, closeWindow: Bool = false) {
        guard !lifecycle.exiting else { return }
        if allow {
            // Stop new turns now. Close and terminate after the delivery
            // has finished its observation tick and unwound AppKit callbacks.
            lifecycle.beginExit()
            MainActorHop.post { [self] in
                let reply = lifecycle.finish(allow: true)
                if closeWindow {
                    primaryWindow.detachFrameName()
                    primaryWindow.window.delegate = nil
                    primaryWindow.window.close()
                }
                if specSteps != nil {
                    cleanSpecExit()
                } else if reply {
                    replyToTermination?(true)
                } else {
                    // The app decided to end, so no sheet or panel may refuse it.
                    for owner in windows {
                        var sheet = owner.attachedSheet
                        while let attached = sheet {
                            attached.preventsApplicationTerminationWhenModal = false
                            sheet = attached.attachedSheet
                        }
                    }
                    terminateApplication?()
                }
            }
        } else if lifecycle.finish(allow: false), specSteps == nil {
            replyToTermination?(false)
        }
    }

    /// The app is certain to end. Start no job that waits, accept no further
    /// store, and run `action` once the accepted ones have ended, or the
    /// person gives them up. False when there are none, and then `action`
    /// does not run.
    func finishWork(_ action: @escaping @MainActor () -> Void) -> Bool {
        for handler in serviceTable.handlers { handler.stopStarting() }
        waiting.letQuit()
        StoredFiles.current.close()
        RememberedFiles.current.records.close()
        return quitWait.finish(action)
    }

    func cancelHeldTermination() {
        lifecycle.guardOn = false
        for owner in documentWindows { owner.window.isDocumentEdited = false }
        quitWait.cancel(evenIfGone: true)
        if lifecycle.finish(allow: false), specSteps == nil { replyToTermination?(false) }
    }

    func allowTerminationOnFatal() {
        if lifecycle.finish(allow: true), specSteps == nil { replyToTermination?(true) }
    }

    /// The default native close has already committed when AppKit posts willClose.
    func windowDidCommitClose(_ native: NSWindow) {
        guard !isMultiWindow, native === documentWindows.first?.window else { return }
        let close: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.canTurn() else { return }
            self.lifecycle.leave(windowClosed: true)
            self.finishInput()
            self.quitGoesOn = true
            self.settleWindowLifecycle()
        }
        if specSteps == nil { MainActorHop.post(close) } else { post(close) }
    }

    /// The page lets the quit go on, or a wait or the last window is over.
    private func goOn() {
        // The person can have typed until the app decided.
        lifecycle.leave()
        finishInput()
        if lostEditKeepsApp() {
            lifecycle.stay()
            finishTermination(allow: false)
            return sync()
        }
        if !lifecycle.windowClosed {
            let (key, candidates) = quitCandidates(nil)
            if lifecycle.terminationPending, lifecycle.wouldRepeat(windows: candidates) {
                lifecycle.stay()
                return finishTermination(allow: false)
            }
            if lifecycle.hasToAsk(key: key, windows: candidates) {
                lifecycle.stay()
                return lifecycle.terminationPending ? decideAgain() : requestNativeQuit()
            }
        }
        finishTermination(allow: true, canStay: !lifecycle.windowClosed)
    }

    func settleWindowLifecycle() {
        // What can run does so before the page can decide to exit. To quit ends
        // the gestures that wait for a row.
        guard !turnQueue.retired, !lifecycle.exiting, lifecycleCanSettle, !turnQueue.performing, !turnQueue.hasReady else { return }
        // The next layout opens a window for a text that has lost its own.
        if hasNoWindow, launched, !lostEdits.isEmpty, !lifecycle.windowClosed { return }
        if isMultiWindow, launched, documentWindows.isEmpty {
            finishTermination(allow: true, canStay: false)
            return
        }
        if !isMultiWindow, declaredWindowGeneration != 0, documentWindows.first?.declarationNode == nil {
            finishTermination(allow: true, closeWindow: true)
            return
        }
        if quitAfterTurn {
            quitAfterTurn = false
            requestNativeQuit()
        }
        let commands = lifecycleCommands
        lifecycleCommands.removeAll(keepingCapacity: true)
        for command in commands {
            switch command {
            case .cancel:
                quitGoesOn = false
                // `continue_quit` can wait for a save or a file without a hold.
                // Once that wait has ended nothing holds the quit, and its answers still end with it.
                if lifecycle.terminationPending || quitWait.isWaiting { finishTermination(allow: false) } else { lifecycle.forgetAnswers() }
            case .quit: requestNativeQuit()
            case .continueQuit:
                lifecycle.pass()
                quitGoesOn = true
            }
            if quitGoesOn { break }
        }
        if quitGoesOn {
            quitGoesOn = false
            return goOn()
        }
        // The alert's dismissal can post its answer before that answer starts a save.
        // Files that are still being opened can take for ever, and say nothing of
        // the quit. A page that is about to exit has nothing left to decide.
        guard pending.posted == fileService?.openSelections ?? 0, !lifecycle.leaving else { return }
        // A sheet in a different document cannot answer this request.
        if lifecycle.shouldCancel(hasSheet: askedWindow?.hasAttachedSheet == true,
                                  saving: fileService?.hasSaveWork == true || waiting.hasSaves(since: quitWait.settled)) {
            if let asked = askedWindow, asked.isHidden, !asked.alerts.ordered.isEmpty || !asked.sheets.ordered.isEmpty {
                sayHidden(asked, "nobody sees its question about quitting, and the app does not quit")
            }
            if !waitForSaves() { endAsking() }
        }
    }
}

@MainActor
final class AppLifecycleService: ServiceHandler {
    let kinds = WindowLifecycle.Command.allCases.map { ServiceKind.byItself($0.rawValue) }
    private let window: ServiceWindow

    init(_ window: ServiceWindow) { self.window = window }

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard let command = WindowLifecycle.Command(rawValue: kind), handles.isEmpty, r.done else {
            fatal("an app lifecycle command takes no handles or body")
        }
        if command == .continueQuit { window.host?.continueQuit() } else { window.host?.lifecycleCommands.append(command) }
        observation?.step(.complete)
    }
}
