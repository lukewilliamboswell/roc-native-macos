import AppKit
import HostCore
import HostObserve
import Synchronization

/// How a print ended.
enum PrintEnd: Sendable { case printed, canceled, failed }

/// Asks the person how to print, and prints. A spec's steps answer instead.
@MainActor
protocol PrintPanels {
    /// `closed` runs once, when the panel has gone. It has false when the person is
    /// known to have cancelled. `ended` runs after it, once macOS has every page or the
    /// person has cancelled.
    func show(_ job: PrintJob, over window: NSWindow, opened: @escaping @MainActor () -> Void, closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) -> any WindowPanel
}

struct PrintJob: Sendable {
    let document: PrintDocument
    let title: String
    let isLandscape: Bool
    /// Counts the pages that are drawn, also for the preview.
    let work: RequestWork?
    /// Hears of each page, when the app asked for that.
    let progress: PrintProgress?
}

/// How far a print has come, from the moment when the person pressed Print. The
/// preview's pages before that don't count.
final class PrintProgress: Sendable {
    private let slot = ProgressSlot()
    private let hasBegun = Atomic(false)
    /// Runs on any thread, when there is a report and the main thread has read every other.
    private let heard: @Sendable () -> Void

    init(heard: @escaping @Sendable () -> Void) { self.heard = heard }

    /// The first report. How many pages there are is known once one is drawn.
    func begin() -> ProgressSlot.Newest? {
        _ = slot.put(ProgressReport(done: 0, total: nil))
        defer { hasBegun.store(true, ordering: .releasing) }
        return slot.take()
    }

    /// Nil for a page that the preview begins to draw.
    var begun: PrintProgress? { hasBegun.load(ordering: .acquiring) ? self : nil }

    func drew(page: Int, of pages: Int) {
        if slot.put(ProgressReport(done: UInt64(page), total: UInt64(pages))) == .first { heard() }
    }

    func take() -> ProgressSlot.Newest? { slot.take() }
    func finish() -> ProgressSlot.Newest? { slot.finish() }
}

/// Tells the service that a panel has gone and how its print ended, each once and in
/// that order.
@MainActor
final class PrintAnswer {
    private var closed: (@MainActor (_ prints: Bool) -> Void)?
    private var ended: (@MainActor (PrintEnd) -> Void)?

    init(closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) { (self.closed, self.ended) = (closed, ended) }

    func close(prints: Bool) {
        let closed = closed
        self.closed = nil
        closed?(prints)
    }

    /// A panel that never opened closes here, and nobody pressed Print in it.
    func end(_ end: PrintEnd) {
        close(prints: false)
        let ended = ended
        self.ended = nil
        ended?(end)
    }
}

/// The pages as AppKit asks for them, in the preview and on a thread of its own.
/// The document never changes, and the layout for the paper that the person chose
/// is behind a lock, so every thread draws the same.
class PrintView: NSView {
    private nonisolated let document: PrintDocument
    private nonisolated let work: RequestWork?
    private nonisolated let progress: PrintProgress?
    private nonisolated let layout: Mutex<PrintLayout?> = Mutex(nil)
    /// The paper of a print that has no operation.
    private nonisolated let fixed: PrintLayout.Paper?
    /// AppKit reads its settings on the thread that prints, too. It outlives the view's use.
    nonisolated(unsafe) weak var operation: NSPrintOperation?

    init(_ document: PrintDocument, on paper: PrintLayout.Paper? = nil, counting work: RequestWork? = nil, telling progress: PrintProgress? = nil) {
        (self.document, fixed, self.work, self.progress) = (document, paper, work, progress)
        // Larger than every document, because the number of pages follows the paper.
        super.init(frame: NSRect(x: 0, y: 0, width: 1e5, height: 1e8))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatal("a print view is not in a file") }

    /// The paper as the panel has it now.
    private nonisolated var paper: PrintLayout.Paper {
        if let fixed { return fixed }
        // The property belongs to the main thread for Swift, and to any thread for AppKit.
        guard let info = operation?.value(forKey: "printInfo") as? NSPrintInfo else { fatal("a page was drawn without its print") }
        return PrintLayout.Paper(width: max(1, info.paperSize.width - info.leftMargin - info.rightMargin),
                                 height: max(1, info.paperSize.height - info.topMargin - info.bottomMargin),
                                 scale: max(0.01, info.scalingFactor))
    }

    nonisolated func laidOut() -> PrintLayout {
        let paper = paper
        return layout.withLock { layout in
            if let layout, layout.paper == paper { return layout }
            let made = PrintLayout(document, on: paper)
            layout = made
            return made
        }
    }

    nonisolated override var isFlipped: Bool { true }

    nonisolated override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: laidOut().pages)
        return true
    }

    nonisolated override func rectForPage(_ page: Int) -> NSRect {
        let paper = laidOut().paper
        return NSRect(x: 0, y: Double(page - 1) * paper.height, width: paper.width, height: paper.height)
    }

    nonisolated override func draw(_ rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let layout = laidOut(), page = Int(rect.midY / layout.paper.height)
        guard page >= 0, page < layout.pages else { return }
        work?.count(.printPage)
        let progress = progress?.begun
        context.saveGState()
        context.translateBy(x: 0, y: Double(page) * layout.paper.height)
        layout.draw(page: page, in: context)
        context.restoreGState()
        progress?.drew(page: page + 1, of: layout.pages)
    }
}

/// A sheet that AppKit itself puts on a window. Other sheets come and go there too, so
/// this knows the sheet and not only that one has ended.
@MainActor
final class OwnSheet {
    private let window: NSWindow
    private var begin: (() -> Void)?
    private var ended: (() -> Void)?
    private var sheet: NSWindow?
    private var observers: [any NSObjectProtocol] = []

    /// `begin` has AppKit open the sheet. It runs once the window has no other one.
    /// `ended` runs once, when the sheet or the window has gone.
    init(on window: NSWindow, begin: @escaping () -> Void, ended: @escaping () -> Void) {
        (self.window, self.begin, self.ended) = (window, begin, ended)
        observe(NSWindow.didEndSheetNotification) { $0.aSheetEnded() }
        observe(NSWindow.willCloseNotification) { $0.end() }
        beginWhenFree()
    }

    var hasBegun: Bool { begin == nil }

    private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (OwnSheet) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        })
    }

    private func beginWhenFree() {
        guard let begin, window.attachedSheet == nil else { return }
        self.begin = nil
        begin()
        sheet = window.attachedSheet
    }

    private func aSheetEnded() {
        // Another sheet that waited comes first.
        guard hasBegun else { return MainActorHop.post { [weak self] in self?.beginWhenFree() } }
        if let sheet, !window.sheets.contains(sheet) { end() }
    }

    /// The sheet has gone, or it will never open.
    func end() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        begin = nil
        let ended = ended
        self.ended = nil
        ended?()
    }
}

/// One operation of AppKit, which lives until it has ended.
@MainActor
final class PrintRun: NSObject, WindowPanel {
    /// The header and the footer stand in them.
    nonisolated static let margins = NSEdgeInsets(top: 72, left: 54, bottom: 72, right: 54)

    /// AppKit does not keep its delegate.
    private static var running: [PrintRun] = []

    private let operation: NSPrintOperation
    let view: PrintView
    private let answer: PrintAnswer
    private var sheet: OwnSheet?

    /// macOS has no call for it. One that still waits for another sheet need not open.
    var closes: Bool { sheet?.hasBegun == false }
    func cancel(_ sender: Any?) {
        guard closes else { return }
        finish(.canceled)
        sheet?.end()
    }

    init(_ job: PrintJob, closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) {
        // A copy, so that nothing here changes the settings of a later print.
        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { fatal("internal: the print settings can't be copied") }
        info.orientation = job.isLandscape ? .landscape : .portrait
        let margins = Self.margins
        (info.leftMargin, info.rightMargin, info.topMargin, info.bottomMargin) = (margins.left, margins.right, margins.top, margins.bottom)
        info.dictionary().setObject(NSNumber(value: true), forKey: NSPrintInfo.AttributeKey.headerAndFooter.rawValue as NSString)
        view = PrintView(job.document, counting: job.work, telling: job.progress)
        operation = NSPrintOperation(view: view, printInfo: info)
        answer = PrintAnswer(closed: closed, ended: ended)
        super.init()
        view.operation = operation
        operation.jobTitle = job.title
        operation.canSpawnSeparateThread = true
        // The window is free once the panel has gone, and a second sheet would cover it.
        operation.showsProgressPanel = false
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
    }

    /// `opened` runs once the panel is there, which another sheet can hold up.
    func start(over window: NSWindow, opened: @escaping @MainActor () -> Void) {
        Self.running.append(self)
        // Nothing but the end of its sheet says that the person pressed Print.
        sheet = OwnSheet(on: window, begin: { [self] in
            operation.runModal(for: window, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
            opened()
        }, ended: { [weak self] in self?.panelClosed() })
    }

    private func panelClosed() { answer.close(prints: operation.printInfo.jobDisposition != .cancel) }

    /// AppKit calls it on the thread that printed.
    @objc private nonisolated func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        MainActorHop.post { self.didRun(success) }
    }

    private func didRun(_ success: Bool) {
        sheet?.end()
        // A failure must never pass for a cancel, which nobody hears of.
        finish(success ? .printed : operation.printInfo.jobDisposition == .cancel ? .canceled : .failed)
    }

    private func finish(_ end: PrintEnd) {
        Self.running.removeAll { $0 === self }
        answer.end(end)
    }
}

struct NativePrintPanels: PrintPanels {
    func show(_ job: PrintJob, over window: NSWindow, opened: @escaping @MainActor () -> Void, closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) -> any WindowPanel {
        let run = PrintRun(job, closed: closed, ended: ended)
        run.start(over: window, opened: opened)
        return run
    }
}

/// `Print.show` in Roc: kind 216.
@MainActor
final class PrintService: ServiceHandler {
    let kinds: [ServiceKind] = [.byPerson(216)]
    /// What `Print.of` in Roc allows, and what `Print.show` allows of a job's document.
    nonisolated static let maxDocument = 256 << 10, maxBuilt = 16 << 20

    private let context: ServiceContext
    /// Only an app that a person uses shows a panel or reaches a printer.
    var printPanels: any PrintPanels = Settings.current.opensOtherApps ? NativePrintPanels() : ScriptedPrintPanels()
    var inFlight = InFlight.current
    /// The documents are read and measured one after another.
    private let preparing = FileJobs(on: DispatchQueue(label: "roc-native-macos.print", qos: .userInitiated, attributes: .concurrent), places: 1)
    /// A request from its start until macOS has the pages.
    @MainActor
    private final class Asked {
        /// Its number among what holds a quit.
        let claim: UInt64
        /// Nil until the document is measured.
        var job: PrintJob?
        /// Stops the measuring.
        var stop: () -> Void = {}
        weak var owner: WindowHost?
        var printing: Pending.Request?
        let progress: PrintProgress?

        init(_ claim: UInt64, _ progress: PrintProgress?) { (self.claim, self.progress) = (claim, progress) }
    }

    /// The requests whose panel has not opened.
    private var waiting: [UInt64: Asked] = [:]
    /// Those whose panel has opened and that macOS has not ended.
    private var shown: [UInt64: Asked] = [:]

    /// A person prints in real time, also while a spec holds the clock of jobs.
    private let reports: ProgressReports

    init(_ context: ServiceContext) {
        self.context = context
        reports = ProgressReports(context)
    }

    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? { InFlightClaim(.printing(nil), in: inFlight) }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.count <= 1 else { fatal("a print expects at most one file") }
        guard let request = context.requests[id]?.request, let panels = context.fileService()?.panels else { return }
        let isLandscape = r.u8() != 0, title = Self.title(r.str()), bytes = r.raw(r.remaining)
        let built = handles.first.map(context.resolve), size = built.map { Int($0.size) } ?? bytes.count
        guard size <= (built == nil ? Self.maxDocument : Self.maxBuilt) else { fatal("contract: a print was sent a document of \(size) bytes") }
        let progress = progressMS == 0 ? nil : PrintProgress { [weak self] in MainActorHop.post { self?.hasProgress(request, every: progressMS) } }
        let asked = Asked((context.takeQuitClaim() ?? InFlightClaim(.printing(nil), in: inFlight)).pass(on: .printing(title)), progress)
        waiting[id] = asked
        panels.ask(request, isReady: false, { [self] window, closed in
            guard let job = asked.job else { fatal("internal: a print panel opened without its document") }
            waiting[id] = nil
            shown[id] = asked
            // Only now a panel on the screen asks the person, and a quit has nothing to say.
            return printPanels.show(job, over: window, opened: { self.inFlight.become(.asked(title), nil, asked.claim) }, closed: { closed($0 ? () : nil) }, ended: { self.ended(request, asked, $0) })
        }, unavailable: { [weak self] in
            guard let self, waiting.removeValue(forKey: id) != nil else { return }
            inFlight.end(asked.claim)
            context.answer(request, tag: 249, [1], .last(.failed))
        }, answered: { [context, inFlight, reports] (prints: Void?, owner) in
            // From here on a quit waits for macOS and not for the person.
            asked.owner = owner
            asked.printing = context.requests.claimWork()
            inFlight.become(.printing(title), nil, asked.claim)
            guard prints != nil, let progress = asked.progress else { return }
            PanelQueue.afterInput(in: owner) { reports.giveNow(request, progress.begin) }
        })
        let work = context.requests[id]?.work, claim = context.requests.claimWork()
        let done: @MainActor @Sendable () -> Void = {
            work?.recordLate()
            claim.finish()
        }
        let reading = FileJob(counting: work)
        asked.stop = { [preparing] in if preparing.cancel(reading) { done() } }
        preparing.add(reading) { [self] reading in
            let document = (built.map { Self.contents(of: $0, for: reading) } ?? bytes).map { PrintDocument($0, for: reading) }
            MainActorFIFO.shared.post { [weak self] in
                work?.count(.mainWake)
                defer { done() }
                guard let self, waiting[id] != nil else { return }
                guard let document else { return self.unreadable(request, asked) }
                asked.job = PrintJob(document: document, title: title, isLandscape: isLandscape, work: work, progress: asked.progress)
                panels.ready(id)
            }
        }
    }

    /// The pages have a report, and the main thread has read every one before.
    private func hasProgress(_ request: ServiceRequest, every milliseconds: UInt32) {
        guard let progress = shown[request.id]?.progress else { return }
        reports.heard(from: request, every: milliseconds, progress.take)
    }

    /// The document that a job built, or nil when it can't be read.
    private nonisolated static func contents(of file: FileEntry, for job: FileJob) -> [UInt8]? {
        var isWhole = false
        let bytes = [UInt8](unsafeUninitializedCapacity: Int(file.size)) { buffer, count in
            isWhole = file.fill(UnsafeMutableRawBufferPointer(buffer), from: 0, for: job)
            count = isWhole ? buffer.count : 0
        }
        return isWhole ? bytes : nil
    }

    private func unreadable(_ request: ServiceRequest, _ asked: Asked) {
        waiting[request.id] = nil
        context.fileService()?.panels.cancel(request.id)
        inFlight.end(asked.claim, .failed(2))
        context.answer(request, tag: 249, [2], .last(.failed))
    }

    /// The name of the job and of a PDF: one line, and never empty.
    private static func title(_ given: String) -> String {
        let line = String(decoding: given.utf8.map { $0 < 32 || $0 == 127 ? 32 : $0 }, as: UTF8.self)
        return line.utf8.allSatisfy { $0 == 32 } ? ProcessInfo.processInfo.processName : String(line.prefix(200))
    }

    private func ended(_ request: ServiceRequest, _ asked: Asked, _ end: PrintEnd) {
        shown[request.id] = nil
        let known: InFlight.End = switch end {
        case .printed: .done
        case .canceled: .cancelled
        case .failed: .failed(2)
        }
        inFlight.end(asked.claim, known)
        PanelQueue.afterInput(in: asked.owner) { [weak self] in
            defer { asked.printing?.finish() }
            guard let self, context.requests.contains(request) else { return }
            reports.end(request, { asked.progress?.finish() }) {
                switch end {
                case .printed: context.answer(request, tag: 248, [1], .last(.ok))
                case .canceled: context.answer(request, tag: 248, [2], .last(.ok))
                case .failed: context.answer(request, tag: 249, [2], .last(.failed))
                }
            }
        }
    }

    /// The page stopped waiting. A panel that is open stays, and still prints.
    func cancel(_ id: UInt64) -> Bool {
        let panels = context.fileService()?.panels
        if let request = context.requests[id]?.request { reports.drop(request) }
        _ = shown[id]?.progress?.finish()
        if let asked = waiting.removeValue(forKey: id) {
            asked.stop()
            inFlight.end(asked.claim)
        } else if let asked = shown[id], panels?.canClose(id) == true {
            // The app takes it back and not the person, so a quit that waits goes on.
            inFlight.end(asked.claim)
        }
        panels?.cancel(id)
        return true
    }

    func teardown() {
        for asked in waiting.values {
            asked.stop()
            inFlight.end(asked.claim)
        }
        waiting.removeAll()
        reports.teardown()
    }
}
