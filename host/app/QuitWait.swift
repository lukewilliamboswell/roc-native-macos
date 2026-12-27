import AppKit
import HostCore

/// What a person is told about files and prints when the app quits.
struct QuitNotice: Equatable {
    struct Failure {
        enum What { case file, print, changes }

        let name: String?, reason: UInt8
        var what = What.file
        /// What a job didn't save. The page alone knows why.
        static let changes = Failure(name: nil, reason: 0, what: .changes)
    }

    var title: String
    var detail: String
    var buttons: [Choice]

    enum Choice: String { case cancel = "Cancel", stay = "Don’t Quit", quitAnyway = "Quit Anyway", ok = "OK" }

    private static let app = ProcessInfo.processInfo.processName

    /// What to say while `items` are on their way, or nil when the panel on
    /// screen says it.
    static func waiting(for items: [InFlight.Item], responding: Bool, canStay: Bool) -> QuitNotice? {
        var given = 0, saves = false, waits = false, copies = false, opens = false, prints = false, writes = false
        var written: [String?] = []
        for item in items {
            switch item {
            case .given: given += 1
            case .promised:
                given += 1
                waits = true
            case .asked, .systemCall: break
            case .saved(let name): written.append(name)
            case .waits(let name):
                written.append(name)
                waits = true
            case .stored, .storedByJob(saves: false): written.append(nil)
            case .saving: saves = true
            case .storedByJob(saves: true): (saves, writes) = (true, true)
            case .copied: copies = true
            case .opening: opens = true
            case .printing: prints = true
            }
        }
        guard given > 0 || saves || copies || opens || prints || !written.isEmpty else { return nil }
        let title: String, done: String, lost: String
        if saves {
            let what = written.isEmpty ? "Your changes" : "\(files(written)) and other changes"
            (title, done, lost) = ("\(what) are still being saved.", "they are saved", "they are not saved")
        } else if written.isEmpty, given == 0, !copies, prints {
            (title, done, lost) = ("The app is still printing.", "macOS has every page", "some pages may not print")
        } else if written.isEmpty, given == 0, !copies {
            (title, done, lost) = ("The app is still opening something in another app.", "it is open", "it may not open")
        } else if written.isEmpty, given == 0 {
            (title, done, lost) = ("The app is still copying.", "it is on the clipboard", "it is not copied")
        } else if written.isEmpty {
            (title, done, lost) = ("The files that you added are still on their way.", "they are open", "they are not added")
        } else if written.count == 1 {
            (title, done, lost) = ("\(files(written)) is still being saved.", "it is saved", "the file is not saved")
        } else {
            (title, done, lost) = ("\(files(written)) are still being saved.", "they are saved", "the files are not saved")
        }
        let late = waits || (saves || opens || prints) && written.isEmpty && !writes ? "This has taken more than half a minute." : "The disk has not responded for half a minute."
        let state = responding ? "\(app) quits when \(done)." : late
        return .init(title: title, detail: "\(state) If you quit now, \(lost).", buttons: canStay ? [.quitAnyway, .cancel] : [.quitAnyway])
    }

    static func failed(_ failures: [Failure], canStay: Bool) -> QuitNotice {
        let unsaved = failures.filter { $0.what == .file }, unprinted = failures.filter { $0.what == .print }
        let changes = failures.contains { $0.what == .changes }
        let reason = switch unsaved.last?.reason {
        case nil where changes: "The app could not save them."
        case nil: "macOS could not print \(unprinted.count == 1 ? "it" : "them")."
        case 0: "The app made no file."
        case 1: "The file that it comes from has changed or can’t be read."
        case 5: "The disk is full."
        case 7: "Too many files are open."
        case 9: "You don’t have permission to save there."
        default: "The disk did not accept it."
        }
        let lost = switch (unsaved.count, unprinted.count) {
        case (_, 0) where changes: "they are lost"
        case (1, 0): "the file is not saved"
        case (_, 0): "the files are not saved"
        case (0, 1): "it is not printed"
        case (0, _): "they are not printed"
        default: "nothing more is saved or printed"
        }
        let named = unsaved.isEmpty ? nil : files(unsaved.map(\.name))
        let what = changes ? named.map { "\($0) and other changes" } ?? "Your changes" : named
        let said = [what.map { "\($0) could not be saved" },
                    unprinted.isEmpty ? nil : "\(files(unprinted.map(\.name), "document")) could not be printed"]
        // The first button is the one that Return presses.
        return .init(title: "\(said.compactMap { $0 }.joined(separator: ", and ")).",
                     detail: canStay ? "\(reason) If you quit now, \(lost)." : reason, buttons: canStay ? [.stay, .quitAnyway] : [.ok])
    }

    private static func files(_ names: [String?], _ kind: String = "file") -> String {
        guard names.count == 1 else { return "\(names.count) \(kind)s" }
        return names[0].map { "“\($0)”" } ?? "A \(kind)"
    }
}

/// A notice on the screen. It calls back once when it has gone, with nil if
/// `end` took it away.
@MainActor
protocol QuitAlert: AnyObject {
    func update(_ notice: QuitNotice)
    func end()
}

/// Holds a quit while files are on their way to the page or the disk, or a job
/// saves. If that takes noticeably long, the person is told and can quit anyway
/// or stay. They are asked the same about a file that could not be saved, a document
/// that could not be printed, or a job that did not save. So nothing is lost without a word, and an app whose every save fails can
/// still quit. A cancelled save panel keeps the app open, also one that opened
/// meanwhile. A spec waits in the same way and answers by the name of a button.
///
/// Once the end is certain, it also waits for the calls to the system that are
/// running, for two seconds at most and without a word.
@MainActor
final class QuitWait {
    typealias Ask = @MainActor (QuitNotice, _ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) -> any QuitAlert

    /// Looks, so about seconds.
    private static let patience = 2, unresponsive = 30
    /// Seconds that the end of the process waits for calls to the system.
    private nonisolated static let callLimit = 2.0
    private nonisolated static let clock = DispatchQueue(label: "roc-native-macos.quit-wait")

    private struct Wait {
        var items: Range<UInt64>
        /// False when the last window has closed, so there is nothing to
        /// come back to.
        var canStay: Bool
        var finish: (Bool) -> Void
        /// The quit is given back once the person has heard what failed.
        var staying = false
        /// How many of `items` it still waits for.
        var left: Int
        var looks = 0, still = 0
        var progress: [UInt64] = []
        var phase = Phase.waiting
    }

    private enum Phase: Equatable {
        case waiting
        /// The person is told of so many of the first in `untold`, and has not answered.
        case reporting(Int)
        /// It is decided. The alert goes first.
        case leaving
    }

    private let files: InFlight
    private let later: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let callsLate: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let ask: Ask?
    /// A quit is going on, also while nothing is awaited, such as while the page asks.
    var isQuitting: () -> Bool = { false }
    /// What failed while a quit was going on, until the person was told. A quit has two
    /// ends, and `begin` and `giveBack` hold both until nothing is left to tell. Without a
    /// quit it is empty, because a failure is then the page's to show.
    private var untold: [QuitNotice.Failure] = []
    private var wait: Wait?
    private var alert: (any QuitAlert)?
    /// Runs when the alert that was told to end has gone.
    private var afterAlert: (() -> Void)?
    private var looking = false
    /// This quit has waited for the files before this one, or was told not to.
    private(set) var settled: UInt64 = 0
    /// The app is certain to end, and nothing more is accepted.
    private var ending = false
    private var callsGivenUp = false
    /// The person gave up the jobs that saved before this one began. They are
    /// told of changes, and not of each job.
    private var savesGivenUp: UInt64 = 0
    /// The person quits although something failed or goes on.
    private(set) var quitsAnyway = false
    /// They were told that what the page saves as its answer to the quit is lost.
    var gaveUpAnswer: () -> Void = {}
    /// The first item that can be a save of the page's answer to the quit, and
    /// whether one has ended.
    private var asked: UInt64?
    private var hasSaved = false

    init(for files: InFlight = .current, later: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil,
         callsLate: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil, ask: Ask?) {
        self.files = files
        self.later = later ?? { Self.clock.asyncAfter(deadline: .now() + 1.0, execute: $0) }
        self.callsLate = callsLate ?? { Self.clock.asyncAfter(deadline: .now() + Self.callLimit, execute: $0) }
        self.ask = ask
        files.watch { [weak self] in self?.ended($0, $1, $2) }
    }

    /// Call `finish` once every file so far has ended: with true to go on
    /// and quit, or false to stay. False, without keeping `finish`, when none
    /// is active. A quit that already waits goes on waiting, for this
    /// `finish` instead. One that goes on asks again before it ends, for what
    /// began since. Jobs can go on storing, so it waits for theirs once, and
    /// again in `finish`.
    func begin(canStay: Bool, _ finish: @escaping (Bool) -> Void) -> Bool {
        let items = (wait?.items.lowerBound ?? settled)..<files.next, left = active(in: items).count
        if var wait {
            wait.items = items
            wait.left = left
            wait.canStay = wait.canStay && canStay
            wait.finish = finish
            wait.staying = false
            self.wait = wait
        } else {
            guard left > 0 || !untold.isEmpty else { return false }
            wait = Wait(items: items, canStay: canStay, finish: finish, left: left)
        }
        files.quitWaits(true)
        lookLater()
        if left == 0 { MainActorHop.post { [weak self] in self?.settle() } }
        return true
    }

    /// The app is certain to end, and no file is accepted any more. Call
    /// `action` once those accepted before have ended, also the jobs', or the
    /// person gave them up. False, without keeping `action`, when none is
    /// active.
    func finish(_ action: @escaping () -> Void) -> Bool {
        ending = true
        guard begin(canStay: false, { _ in action() }) else { return false }
        callsLate { [weak self] in MainActorHop.post { self?.giveUpCalls() } }
        return true
    }

    /// The process ends when this returns, so no later pass of the main thread
    /// could hear that a call has ended.
    func waitForCalls() {
        if !callsGivenUp { files.waitForCalls(Self.callLimit) }
    }

    private func giveUpCalls() {
        guard !callsGivenUp, let items = wait?.items else { return }
        callsGivenUp = true
        wait?.left = active(in: items).count
        settle()
    }

    /// The app stays open. The person hears first what failed, and then `then` runs. It
    /// doesn't run without a window, because that quit can't be taken back.
    func giveBack(_ then: @escaping () -> Void) {
        guard wait?.canStay != false else { return }
        guard !untold.isEmpty else {
            cancel()
            return then()
        }
        let isNew = wait?.staying != true, isLeaving = wait?.phase == .leaving
        if wait == nil { wait = Wait(items: settled..<files.next, canStay: true, finish: { _ in }, left: 0) }
        wait?.finish = { _ in then() }
        wait?.staying = true
        if isNew, !isLeaving { report() }
    }

    /// Forget a quit that the app or the end of its page took back, also one
    /// that is decided while its alert still closes. False when it can't be
    /// taken back.
    @discardableResult
    func cancel(evenIfGone: Bool = false) -> Bool {
        guard wait?.canStay != false || evenIfGone else { return false }
        forget()
        guard wait != nil else { return true }
        wait = nil
        closeAlert {}
        return true
    }

    private func forget() {
        files.quitWaits(false)
        untold.removeAll()
        settled = 0
        savesGivenUp = 0
        quitsAnyway = false
        asked = nil
        hasSaved = false
    }

    var isWaiting: Bool { wait != nil }
    /// The quit is given back, and the person hears first what failed.
    var isStaying: Bool { wait?.staying == true }
    /// Whether a quit that waits can still be given back.
    var canStay: Bool { wait?.canStay != false }

    /// The page is asked about the quit now, or hears what the person answered. A
    /// save that it begins from here on can end before anything looks for it.
    func pageIsAsked() {
        asked = files.next
        quitsAnyway = false
        hasSaved = false
    }

    /// Whether a save that began since then runs or has ended.
    var pageAnsweredWithSave: Bool {
        guard let asked else { return false }
        return hasSaved || isSaving(from: max(settled, asked))
    }

    /// Whether a job saves that the person has not given up, or has failed to and
    /// nobody was told.
    var hasSaves: Bool { !untold.isEmpty || isSaving(from: settled) }

    private func isSaving(from first: UInt64) -> Bool {
        active(in: first..<files.next).contains { if case .saving = $0.item { true } else { false } }
    }

    /// What this quit waits for, as the person is told it.
    var unfinished: String? {
        guard let wait else { return nil }
        return QuitNotice.waiting(for: active(in: wait.items).map(\.item), responding: true, canStay: false)?.title
    }

    /// Whether a quit that waits for `items` waits for this one. A call counts
    /// whenever it began, because only the end of the process cuts it off.
    private func counts(_ id: UInt64, _ item: InFlight.Item, in items: Range<UInt64>) -> Bool {
        switch item {
        case .systemCall: ending && !callsGivenUp && id < items.upperBound
        case .saving: id >= max(items.lowerBound, savesGivenUp)
        case .storedByJob: id >= items.lowerBound && (items.lowerBound == 0 || ending)
        default: id >= items.lowerBound
        }
    }

    /// This makes a list of every file, so it is for the start of a wait and
    /// for a look, and not for the end of each file.
    private func active(in items: Range<UInt64>) -> [(id: UInt64, item: InFlight.Item, progress: UInt64)] {
        files.active(in: 0..<items.upperBound).filter { counts($0.id, $0.item, in: items) }
    }

    private func ended(_ id: UInt64, _ item: InFlight.Item, _ end: InFlight.End) {
        if case .saving = item, let asked, id >= asked { hasSaved = true }
        if case (.failed, .saving) = (end, item), id >= savesGivenUp, wait != nil || isQuitting() { untold.append(.changes) }
        guard let wait, counts(id, item, in: wait.items) else { return }
        let isAwaited = id < wait.items.upperBound
        if isAwaited { self.wait?.left -= 1 }
        switch (end, item) {
        case (.done, _), (.failed, .given), (.failed, .promised), (.failed, .systemCall), (.failed, .waits), (.failed, .copied), (.failed, .opening): break
        case (.cancelled, _): if wait.canStay, wait.phase == .waiting { return conclude(false) }
        // It is in `untold`, also without a wait.
        case (.failed, .saving): break
        // Its job can still save in another way, and tells of the changes if it doesn't.
        case (.failed, .storedByJob(saves: true)): break
        // A job heard of it. The end waits for the last of its files.
        case (.failed, .storedByJob) where !isAwaited: break
        // A file that began later is told of too. Once it has ended, no
        // other wait can hear of it.
        case (.failed(let reason), .saved(let name)), (.failed(let reason), .asked(let name)): untold.append(.init(name: name, reason: reason))
        case (.failed(let reason), .printing(let title)): untold.append(.init(name: title, reason: reason, what: .print))
        case (.failed(let reason), .stored), (.failed(let reason), .storedByJob): untold.append(.init(name: nil, reason: reason))
        }
        settle()
    }

    /// Tell of what failed, or end the wait, when it is time.
    private func settle() {
        guard let wait, wait.phase == .waiting else { return }
        if wait.staying { return untold.isEmpty ? conclude(false) : report() }
        // Someone who can stay is asked at once. The other files go on.
        if !untold.isEmpty, wait.canStay { return report() }
        guard wait.left == 0, !waitForNextSave() else { return }
        if untold.isEmpty { conclude(true) } else { report() }
    }

    private func report() {
        guard ask != nil else {
            untold.removeAll()
            return conclude(wait?.canStay == false && wait?.staying == false)
        }
        self.wait?.phase = .reporting(untold.count)
        closeAlert { [self] in
            guard let wait = self.wait, case .reporting = wait.phase else { return }
            self.wait?.phase = .reporting(untold.count)
            present(.failed(untold, canStay: wait.canStay && !wait.staying))
        }
    }

    /// The page had its turn for the last save, and began another one in it. So
    /// this is still the same wait, and an alert stays.
    private func waitForNextSave() -> Bool {
        guard var wait, files.next > wait.items.upperBound, isSaving(from: settled) else { return false }
        wait.items = wait.items.lowerBound..<files.next
        wait.left = active(in: wait.items).count
        self.wait = wait
        return true
    }

    private func lookLater() {
        guard !looking else { return }
        looking = true
        later { [weak self] in MainActorHop.post { self?.look() } }
    }

    private func look() {
        looking = false
        guard var wait, wait.phase == .waiting else { return }
        let active = self.active(in: wait.items), progress = active.map(\.progress)
        wait.still = progress == wait.progress ? wait.still + 1 : 0
        wait.progress = progress
        wait.looks += 1
        self.wait = wait
        show(active, wait)
        lookLater()
    }

    private func show(_ active: [(id: UInt64, item: InFlight.Item, progress: UInt64)], _ wait: Wait) {
        guard wait.looks >= Self.patience, afterAlert == nil,
              let notice = QuitNotice.waiting(for: active.map(\.item), responding: wait.still < Self.unresponsive, canStay: wait.canStay) else { return }
        if let alert { alert.update(notice) } else { present(notice) }
    }

    private func present(_ notice: QuitNotice) {
        alert = ask?(notice) { [weak self] in self?.answered($0) }
    }

    private func answered(_ choice: QuitNotice.Choice?) {
        alert = nil
        if let next = afterAlert {
            afterAlert = nil
            return next()
        }
        guard let choice, let wait else { return }
        // The answer is about what the alert named: what failed, or what still runs.
        var saves = asked.map { isSaving(from: max(settled, $0)) } ?? false
        if case .reporting(let told) = wait.phase {
            saves = untold.prefix(told).contains { $0.what == .changes }
            untold.removeFirst(told)
        }
        if choice == .quitAnyway {
            quitsAnyway = true
            if saves { gaveUpAnswer() }
        }
        if choice == .cancel || choice == .stay, wait.canStay { return conclude(false) }
        switch (wait.phase, choice) {
        case (.waiting, .quitAnyway):
            self.wait?.items = wait.items.upperBound..<wait.items.upperBound
            if ending { callsGivenUp = true }
            savesGivenUp = files.next
            self.wait?.left = 0
        // Without a window left, it asks again.
        default: break
        }
        self.wait?.phase = .waiting
        settle()
        if self.wait != nil { lookLater() }
    }

    /// End the wait. The alert goes first, because AppKit runs it in a loop
    /// of its own.
    private func conclude(_ quit: Bool) {
        wait?.phase = .leaving
        closeAlert { [self] in
            guard let wait else { return }
            // Another file was accepted, or failed, while the alert closed.
            let stays = !quit || wait.staying
            if !untold.isEmpty || !stays && wait.left > 0 {
                self.wait?.staying = stays
                self.wait?.phase = .waiting
                settle()
                if self.wait != nil { lookLater() }
                return
            }
            if stays { forget() } else { settled = wait.items.upperBound }
            self.wait = nil
            wait.finish(!stays)
        }
    }

    /// Run `then` without an alert on the screen. Only the last one runs.
    private func closeAlert(_ then: @escaping () -> Void) {
        guard let alert else { return then() }
        let closing = afterAlert != nil
        afterAlert = then
        if !closing { alert.end() }
    }
}

/// An alert of the app and not of one window, as the quit is.
@MainActor
final class NativeQuitAlert: QuitAlert {
    let alert = NSAlert()
    private var running = false, ended = false
    private var escape: Any?

    init(_ notice: QuitNotice, _ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) {
        update(notice)
        for choice in notice.buttons {
            let button = alert.addButton(withTitle: choice.rawValue)
            switch choice {
            case .quitAnyway:
                // Return must not lose a file.
                button.hasDestructiveAction = true
                button.keyEquivalent = ""
            case .stay:
                // The first button has Return. A button has one key, and
                // AppKit gives Escape only to one that is named Cancel.
                escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak button] event in
                    guard event.keyCode == 53, let button else { return event }
                    button.performClick(nil)
                    return nil
                }
            case .cancel, .ok: break
            }
        }
        // A modal loop started inside a turn or a posted callback would hold
        // back the callbacks that end it.
        MainActorHop.post { [self] in
            defer { if let escape { NSEvent.removeMonitor(escape) } }
            guard !ended else { return answered(nil) }
            running = true
            NSApp.comeForward()
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            running = false
            answered(!ended && notice.buttons.indices.contains(index) ? notice.buttons[index] : nil)
        }
    }

    func update(_ notice: QuitNotice) {
        guard alert.messageText != notice.title || alert.informativeText != notice.detail else { return }
        alert.messageText = notice.title
        alert.informativeText = notice.detail
        if running { alert.layout() }
    }

    func end() {
        ended = true
        guard running else { return }
        NSApp.stopModal()
        // The loop looks whether it was stopped after its next event.
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) else { return }
        NSApp.postEvent(event, atStart: true)
    }
}

/// The same question in a spec, which presses a button of it by name. It is an alert of a
/// window there, made of the nodes that the page's own alerts have, without engine ids.
/// Without a window on the screen nobody can press one, so the first button counts.
@MainActor
final class DrivenQuitAlert: QuitAlert {
    private weak var host: Host?
    private var notice: QuitNotice
    private var answered: (@MainActor (QuitNotice.Choice?) -> Void)?
    private var node: Node?

    init(_ notice: QuitNotice, in host: Host, _ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) {
        (self.host, self.notice, self.answered) = (host, notice, answered)
        host.drivenQuitAlert = self
        host.post { [self] in open() }
    }

    private func open() {
        guard answered != nil, let host else { return }
        guard !host.lifecycle.windowClosed, let owner = host.activeWindow, let page = owner.declarationNode ?? owner.root else {
            return close(notice.buttons.first)
        }
        let buttons = notice.buttons.map { choice in
            let role = switch choice {
            case .quitAnyway: "destructive"
            case .stay, .cancel: "cancel"
            case .ok: "normal"
            }
            return LostEdit.element("ui-alert-button", ["role": role], [LostEdit.text(choice.rawValue)])
        }
        let node = LostEdit.element("ui-alert", ["style": "warning", "detail": notice.detail], [LostEdit.text(notice.title)] + buttons)
        self.node = node
        page.append(node)
        node.walk(host.mountPresentationNode)
        host.sync()
    }

    func answers(_ button: Node) -> Bool {
        guard let node, button.parent === node, let choice = QuitNotice.Choice(rawValue: button.textContent) else { return false }
        // The app's alert answers from the run loop too, and never within a turn.
        host?.post { [self] in close(choice) }
        return true
    }

    func update(_ notice: QuitNotice) { self.notice = notice }

    func end() { close(nil) }

    /// The window that shows it has gone, so another one asks.
    func left(_ gone: Node) {
        guard gone === node else { return }
        node = nil
        host?.post { [self] in open() }
    }

    private func close(_ choice: QuitNotice.Choice?) {
        guard let answered else { return }
        self.answered = nil
        if let node {
            self.node = nil
            host?.remove(node)
            // Until the layout, the window counts as one whose question is up.
            host?.sync()
        }
        answered(choice)
    }
}
