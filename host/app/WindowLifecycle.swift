import AppKit

/// The decisions shared by native and driven window and application callbacks.
struct WindowLifecycle {
    struct Candidate {
        let id: UInt32
        let edited: Bool
        let hasHandler: Bool
        let hasSheet: Bool
    }

    enum Quit: Equatable { case now, cancel, ask(UInt32) }
    enum Close: Equatable { case native, blocked, dispatch }
    enum Command: UInt16, CaseIterable { case cancel = 231, quit = 232, quitNow = 233 }
    private enum Hold { case waiting(UInt32), asking }

    var guardOn = false
    private var hold: Hold?
    private(set) var exiting = false
    var terminationPending: Bool { hold != nil }

    static func close(_ candidate: Candidate?) -> Close {
        if candidate?.hasSheet == true { return .blocked }
        return candidate?.hasHandler == true ? .dispatch : .native
    }

    mutating func quit(key: UInt32?, windows: [Candidate]) -> Quit {
        if exiting { return .now }
        if terminationPending { return .cancel }
        if !guardOn { return .now }
        let edited = windows.filter(\.edited)
        let eligible = (edited.isEmpty ? windows : edited).filter(\.hasHandler)
        guard let target = eligible.first(where: { $0.id == key }) ?? eligible.first else { return .now }
        guard !target.hasSheet else { return .cancel }
        hold = .waiting(target.id)
        return .ask(target.id)
    }

    mutating func beginAsk(_ id: UInt32) -> Bool {
        guard case .waiting(let target) = hold, target == id else { return false }
        hold = .asking
        return true
    }

    func shouldCancel(hasSheet: Bool, saving: Bool) -> Bool {
        if case .asking = hold { return !hasSheet && !saving }
        return false
    }

    mutating func beginExit() { exiting = true }

    /// Take the one outstanding native reply before calling AppKit.
    mutating func finish(allow: Bool) -> Bool {
        let reply = terminationPending
        hold = nil
        if allow { exiting = true }
        return reply
    }
}

extension Host {
    private var windowDeclaration: Node? {
        root.children.first { $0.name == "ui-window" }
    }

    private func closeCandidate(_ owner: WindowHost, node: Node?) -> WindowLifecycle.Candidate {
        .init(id: node?.id ?? 0, edited: node?.attrs["edited"] == "true",
              hasHandler: node?.listeners["close-request"] != nil, hasSheet: owner.hasAttachedSheet)
    }

    func shouldClose(_ native: NSWindow) -> Bool {
        guard canTurn() else { return false }
        guard let owner = window(for: native), owner.window === native, owner.sheetOwner == nil else { return true }
        let declaration = windowDeclaration
        switch WindowLifecycle.close(closeCandidate(owner, node: declaration)) {
        case .native: return true
        case .blocked: return false
        case .dispatch:
            if let declaration { sendWindowClose(declaration) }
            return false
        }
    }

    private func sendWindowClose(_ node: Node) {
        guard windowDeclaration === node, let id = node.id,
              let listener = node.listeners["close-request"] else { return }
        send(id, listener.handler, [], windowClose: declaredWindowGeneration)
    }

    func canDeliverWindowClose(_ event: QueuedEvent) -> Bool {
        guard event.windowClose == declaredWindowGeneration, let node = windowDeclaration, node.id == event.node,
              node.listeners["close-request"]?.handler == event.handler else { return false }
        return !primaryWindow.hasAttachedSheet
    }

    func shouldTerminate(keyWindow: NSWindow?) -> NSApplication.TerminateReply {
        if halted { return .terminateNow }
        if lifecycle.exiting { return lifecycle.terminationPending ? .terminateCancel : .terminateNow }
        if !lifecycleCanSettle {
            quitAfterTurn = true
            return .terminateCancel
        }
        let declaration = windowDeclaration
        let candidates = declaration.map { [closeCandidate(primaryWindow, node: $0)] } ?? []
        let key = keyWindow === primaryWindow.window ? declaration?.id : nil
        switch lifecycle.quit(key: key, windows: candidates) {
        case .now:
            _ = lifecycle.finish(allow: true)
            return .terminateNow
        case .cancel: return .terminateCancel
        case .ask(let id):
            // AppKit must receive terminateLater before the close handler can reply.
            // This delivery and subsequent sheet and disk callbacks run in its modal mode.
            post { [weak self, weak declaration] in
                guard let self, self.lifecycle.beginAsk(id) else { return }
                guard let declaration, self.windowDeclaration === declaration,
                      !self.primaryWindow.hasAttachedSheet else {
                    self.finishTermination(allow: false)
                    return
                }
                if self.specSteps == nil { self.primaryWindow.window.makeKeyAndOrderFront(nil) }
                self.sendWindowClose(declaration)
            }
            return .terminateLater
        }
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
                if self.shouldTerminate(keyWindow: self.primaryWindow.window) == .terminateNow { self.cleanSpecExit() }
            }
        } else {
            MainActorHop.post { [weak self] in
                guard let self else { return }
                self.quitScheduled = false
                if self.canTurn(), !self.lifecycle.terminationPending { self.terminateApplication?() }
            }
        }
    }

    func finishTermination(allow: Bool, closeWindow: Bool = false) {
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
                    terminateApplication?()
                }
            }
        } else if lifecycle.finish(allow: false), specSteps == nil {
            replyToTermination?(false)
        }
    }

    func cancelHeldTermination() {
        lifecycle.guardOn = false
        primaryWindow.window.isDocumentEdited = false
        if lifecycle.finish(allow: false), specSteps == nil { replyToTermination?(false) }
    }

    func allowTerminationOnFatal() {
        if lifecycle.finish(allow: true), specSteps == nil { replyToTermination?(true) }
    }

    func updateWindowDeclaration() {
        primaryWindow.configure(root.children)
        if let node = windowDeclaration {
            let edited = node.attrs["edited"] ?? "false"
            guard edited == "true" || edited == "false" else { fatal("ui-window: invalid edited state") }
            if primaryWindow.window.isDocumentEdited != (edited == "true") {
                primaryWindow.window.isDocumentEdited = edited == "true"
            }
        } else if primaryWindow.window.isDocumentEdited != lifecycle.guardOn {
            primaryWindow.window.isDocumentEdited = lifecycle.guardOn
        }
    }

    /// The default native close has already committed when AppKit posts willClose.
    func windowDidCommitClose(_ native: NSWindow) {
        guard native === primaryWindow.window else { return }
        let close: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.canTurn() else { return }
            self.finishTermination(allow: true)
        }
        if specSteps == nil { MainActorHop.post(close) } else { post(close) }
    }

    func settleWindowLifecycle() {
        guard !turnQueue.retired, !lifecycle.exiting, lifecycleCanSettle else { return }
        if declaredWindowGeneration != 0, windowDeclaration == nil {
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
                if lifecycle.terminationPending { finishTermination(allow: false) }
            case .quit: requestNativeQuit()
            case .quitNow:
                finishTermination(allow: true)
                return
            }
        }
        // The alert's dismissal can post its answer before that answer starts a save.
        guard pending.posted == 0, turnQueue.queued.isEmpty else { return }
        if lifecycle.shouldCancel(hasSheet: windows.contains(where: \.hasAttachedSheet),
                                  saving: fileService?.hasSaveWork == true) {
            finishTermination(allow: false)
        }
    }
}

@MainActor
final class AppLifecycleService: ServiceHandler {
    let kinds = WindowLifecycle.Command.allCases.map(\.rawValue)
    private let window: ServiceWindow

    init(_ window: ServiceWindow) { self.window = window }

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard let command = WindowLifecycle.Command(rawValue: kind), handles.isEmpty, r.done else {
            fatal("an app lifecycle command takes no handles or body")
        }
        window.owner?.host?.lifecycleCommands.append(command)
        observation?.step(.complete)
    }
}
