import AppKit
import HostCore

/// A panel over a window that asks the person, or a spec's stand-in for one.
@MainActor
protocol WindowPanel: AnyObject {
    /// Whether the app can close it. macOS lets nobody but the person close a print panel.
    var closes: Bool { get }
    /// Close it as the person's Cancel does.
    func cancel(_ sender: Any?)
}

extension WindowPanel {
    var closes: Bool { true }
}

/// The panels of a page, for files and for printing: at most one over each
/// window, in the order in which they were asked for.
@MainActor
final class PanelQueue {
    /// A request that asks the person. `shown` is nil while it waits.
    private struct Question {
        let owner: ServiceWindow
        var isReady: Bool
        let comesForward: Bool
        let show: @MainActor (WindowHost) -> (any WindowPanel)?
        let unavailable: @MainActor () -> Void
        var shown: (panel: any WindowPanel, over: WindowHost)?
    }

    private let context: ServiceContext
    private let window: ServiceWindow
    /// Every question that the person has not answered, and the order in which
    /// those without a panel were asked.
    private var questions: [UInt64: Question] = [:]
    private var waiting: [UInt64] = []
    /// The panels on screen, at most one for each window.
    private var panels: [(panel: any WindowPanel, owner: WindowHost)] = []
    /// What waits until the panel of a window has gone. More than one can wait for it.
    private var afterPanel: [ObjectIdentifier: [() -> Void]] = [:]
    /// The part of it whose panel has gone.
    private var due: [() -> Void] = []
    private var closed = false

    init(_ context: ServiceContext, _ window: ServiceWindow) {
        self.context = context
        self.window = window
    }

    /// Show a panel over a window that has none. `answered` runs once, with nil
    /// when the person cancels or the window closes, and never for a request that
    /// was cancelled first and whose panel closed.
    func present<Answer>(
        over owner: WindowHost, opener: NSView? = nil,
        _ open: (NSWindow, @escaping @MainActor (Answer?) -> Void) -> any WindowPanel,
        answered: @escaping @MainActor (Answer?) -> Void
    ) -> (any WindowPanel)? {
        guard !closed else { return nil }
        owner.beginFocusSheet(opener: opener)
        weak var opened: (any WindowPanel)?
        let panel = open(owner.window) { [weak self, weak owner] answer in
            guard let self, let opened, take(opened) else { return }
            owner?.endFocusSheet()
            answered(answer)
            // A sheet may be ending as part of this turn. AppKit can
            // drop a new panel queued before that sheet has ended.
            context.post { [weak self] in self?.next() }
        }
        opened = panel
        panels.append((panel, owner))
        return panel
    }

    /// Ask in the window whose turn this is, after the questions before it. One
    /// that is not ready keeps its place until `ready`. `answered` is as for
    /// `present`. `unavailable` runs instead when no window is left for the panel.
    func ask<Answer>(
        _ request: ServiceRequest, isReady: Bool = true,
        _ open: @escaping @MainActor (NSWindow, @escaping @MainActor (Answer?) -> Void) -> any WindowPanel,
        unavailable: @escaping @MainActor () -> Void,
        answered: @escaping @MainActor (Answer?, WindowHost?) -> Void
    ) {
        let id = request.id, owner = window.host?.eventWindow ?? window.owner
        let show: @MainActor (WindowHost) -> (any WindowPanel)? = { [weak self] owner in
            self?.present(over: owner, open) { [weak self, weak owner] answer in
                self?.questions[id] = nil
                answered(answer, owner)
            }
        }
        questions[id] = Question(owner: ServiceWindow(owner), isReady: isReady,
                                 comesForward: window.host?.comesForward == true, show: show, unavailable: unavailable)
        waiting.append(id)
        // The panel opens after the turn, which may be closing a sheet.
        if isReady { context.post(for: context.requests[id]?.work) { [weak self] in self?.next() } }
    }

    func ready(_ id: UInt64) {
        questions[id]?.isReady = true
        next()
    }

    /// Show the panel of each question whose window has none.
    private func next() {
        guard !closed else { return }
        var next = 0, held: Set<ObjectIdentifier> = []
        while next < waiting.count {
            let id = waiting[next]
            guard let question = questions[id] else { waiting.remove(at: next); continue }
            guard let owner = panelWindow(for: question), let host = owner.host, !host.turnQueue.retired else {
                waiting.remove(at: next)
                questions[id] = nil
                question.unavailable()
                continue
            }
            // A question waits for the panel its window is showing, and for one that
            // was asked before it.
            if !question.isReady { held.insert(ObjectIdentifier(owner)) }
            if hasPanel(owner) || held.contains(ObjectIdentifier(owner)) {
                next += 1
                continue
            }
            waiting.remove(at: next)
            host.comeForward(asked: question.comesForward)
            if let shown = question.show(owner) { questions[id]?.shown = (shown, owner) }
        }
    }

    private func panelWindow(for question: Question) -> WindowHost? {
        question.owner.owner.flatMap { $0.host == nil || $0.isHidden ? nil : $0 } ?? window.owner
    }

    /// Whether a panel covers the window.
    func hasPanel(_ owner: WindowHost) -> Bool { panels.contains { $0.owner === owner } }

    /// Whether the panel was still on screen for this page.
    private func take(_ panel: any WindowPanel) -> Bool {
        guard let index = panels.firstIndex(where: { $0.panel === panel }) else { return false }
        let owner = panels.remove(at: index).owner
        if let after = afterPanel.removeValue(forKey: ObjectIdentifier(owner)) {
            due += after
            // Not inside AppKit's own call.
            context.post { [weak self] in self?.runDue() }
        }
        return true
    }

    private func runDue() {
        let actions = due
        due = []
        for action in actions { action() }
    }

    /// Whether the question has a panel that the app can close.
    func canClose(_ id: UInt64) -> Bool { questions[id]?.shown?.panel.closes == true }

    /// The page stopped waiting. A panel that nobody waits for closes, if the app
    /// can close it.
    func cancel(_ id: UInt64) {
        guard let question = questions.removeValue(forKey: id) else { return }
        waiting.removeAll { $0 == id }
        if let shown = question.shown {
            guard shown.panel.closes, take(shown.panel) else { return }
            shown.panel.cancel(nil)
            shown.over.endFocusSheet()
        } else if question.isReady { return }
        context.post { [weak self] in self?.next() }
    }

    /// The window goes, so close its panel. One that waited for this window goes to
    /// another.
    func close(in owner: WindowHost) {
        // A completion can ask the next question immediately. Reparent the
        // waiting ones before AppKit completes the current panel.
        for id in waiting where questions[id]?.owner.owner === owner { questions[id]?.owner.owner = nil }
        for shown in panels where shown.owner === owner && shown.panel.closes { shown.panel.cancel(nil) }
    }

    /// Whether `close` waits for a panel over the window, or over a sheet of it, that
    /// only the person can close. It then runs when the last such panel has gone.
    func holds(_ owner: WindowHost, _ close: @escaping () -> Void) -> Bool {
        waits(close) { $0 === owner || $0.sheetOwner === owner }
    }

    /// The same for what replaces the page, over any of its windows.
    func holdsPage(_ replace: @escaping () -> Void) -> Bool { waits(replace) { _ in true } }

    private func waits(_ action: @escaping () -> Void, over covers: @escaping (WindowHost) -> Bool) -> Bool {
        guard let shown = panels.first(where: { covers($0.owner) && !$0.panel.closes }) else { return false }
        afterPanel[ObjectIdentifier(shown.owner), default: []].append { [weak self] in
            if self?.waits(action, over: covers) != true { action() }
        }
        return true
    }

    /// An answer of the person comes after what they did before it in the window,
    /// also when that waits for a row.
    static func afterInput(in owner: WindowHost?, _ body: @escaping @MainActor @Sendable () -> Void) {
        guard let owner, let host = owner.host, host.turnQueue.holds(ObjectIdentifier(owner)) else { return body() }
        host.turnQueue.place(QueuedEvent(InputStep(body), in: ObjectIdentifier(owner)))
    }

    func teardown() {
        closed = true
        questions.removeAll()
        waiting.removeAll()
        let shown = panels
        panels = []
        for (panel, _) in shown where panel.closes { panel.cancel(nil) }
        due += afterPanel.values.joined()
        afterPanel = [:]
        runDue()
    }
}
