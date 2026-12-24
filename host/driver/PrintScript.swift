// A spec's steps for printing (cli/Spec.roc, docs/specs.adoc, "Steps").

import AppKit
import HostCore

/// Holds each print until a step answers it. One that is printed draws the same
/// view as for a person, into a PDF in memory. Nothing here starts an operation of
/// AppKit, because that could reach a printer (docs/architecture-services.adoc,
/// "Printing").
@MainActor
final class ScriptedPrintPanels: PrintPanels {
    final class Panel: WindowPanel {
        let job: PrintJob
        fileprivate(set) weak var window: NSWindow?
        fileprivate var closed: (@MainActor (_ prints: Bool) -> Void)?
        fileprivate let ended: @MainActor (PrintEnd) -> Void

        /// As the panel of macOS, once it is on the screen.
        var closes = false
        fileprivate var remove: () -> Void = {}
        func cancel(_ sender: Any?) {
            guard closes else { return }
            remove()
            close(prints: false)
            ended(.canceled)
        }

        fileprivate init(_ job: PrintJob, over window: NSWindow, closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) {
            (self.job, self.window, self.closed, self.ended) = (job, window, closed, ended)
        }

        fileprivate func close(prints: Bool) {
            let closed = closed
            self.closed = nil
            closed?(prints)
        }
    }

    fileprivate(set) var open: [Panel] = []
    private let drawing = DispatchQueue(label: "roc-native-macos.print-script")
    struct Printed: Sendable {
        let title: String
        let layout: PrintLayout
        let pdf: Data
    }

    /// The last document that was printed, as its pages were drawn.
    fileprivate(set) var printed: Printed?

    func show(_ job: PrintJob, over window: NSWindow, opened: @escaping @MainActor () -> Void, closed: @escaping @MainActor (_ prints: Bool) -> Void, ended: @escaping @MainActor (PrintEnd) -> Void) -> any WindowPanel {
        let panel = Panel(job, over: window, closed: closed, ended: ended)
        open.append(panel)
        opened()
        panel.remove = { [weak self, weak panel] in self?.open.removeAll { $0 === panel } }
        return panel
    }

    /// Close the oldest panel without printing.
    func end(_ end: PrintEnd) -> Bool {
        guard !open.isEmpty else { return false }
        let panel = open.removeFirst()
        panel.close(prints: end != .canceled)
        panel.ended(end)
        return true
    }

    /// Press Print in the oldest one. What it gives draws the pages into a PDF, off the
    /// main thread as AppKit does. The app has its turns before that.
    func press(on size: NSSize, work: Pending.Request? = nil) -> (@MainActor () -> Void)? {
        guard !open.isEmpty else { return nil }
        let panel = open.removeFirst(), job = panel.job, margins = PrintRun.margins
        let sheet = job.isLandscape ? NSSize(width: size.height, height: size.width) : size
        let view = PrintView(job.document, on: PrintLayout.Paper(width: sheet.width - margins.left - margins.right,
                                                                 height: sheet.height - margins.top - margins.bottom, scale: 1), counting: job.work, telling: job.progress)
        panel.close(prints: true)
        return { [self] in
            drawing.async {
                let pdf = Self.pdf(of: view, sheet)
                MainActorHop.post { [self] in
                    if let pdf { printed = Printed(title: job.title, layout: view.laidOut(), pdf: pdf) }
                    panel.ended(pdf == nil ? .failed : .printed)
                    work?.finish()
                }
            }
        }
    }

    func print(on size: NSSize) -> Bool {
        guard let draw = press(on: size) else { return false }
        draw()
        return true
    }

    /// Ask the view for its pages as AppKit does.
    private nonisolated static func pdf(of view: PrintView, _ sheet: NSSize) -> Data? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: sheet), range = NSRange()
        guard view.knowsPageRange(&range), let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let earlier = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = earlier }
        for page in range.location..<NSMaxRange(range) {
            let rect = view.rectForPage(page)
            context.beginPDFPage(nil)
            // The view's origin is at the top of its paper, and a PDF's at the bottom.
            context.translateBy(x: PrintRun.margins.left, y: sheet.height - PrintRun.margins.top)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -rect.minX, y: -rect.minY)
            context.clip(to: rect)
            view.draw(rect)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

extension Host {
    var printService: PrintService? { serviceTable[216] as? PrintService }
}

extension PrintService {
    /// What draws the pages of the prints since the last `await-work`. A reload doesn't
    /// lose them, as it doesn't stop AppKit.
    private static var due: [@MainActor () -> Void] = []

    static func drawPages() {
        let pages = due
        due = []
        for draw in pages { draw() }
    }

    var isAsking: Bool { (printPanels as? ScriptedPrintPanels)?.open.isEmpty == false }
    func isOpen(over window: NSWindow) -> Bool { (printPanels as? ScriptedPrintPanels)?.open.contains { $0.window === window } == true }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard ["print-to-pdf", "cancel-print", "fail-print", "observe-printed"].contains(line.verb) else { return nil }
        guard let panels = printPanels as? ScriptedPrintPanels else { return .failed("the spec would open a print panel", nil) }
        let f = line.fields
        switch line.verb {
        case "print-to-pdf":
            let papers = ["letter": NSSize(width: 612, height: 792), "a4": NSSize(width: 595, height: 842)]
            guard f.count == 1, let paper = papers[f[0]] else { return .failed("print-to-pdf needs a paper", nil) }
            guard let draw = panels.press(on: paper, work: host.requests.claimWork()) else { return .failed("no print panel is open", nil) }
            Self.due.append(draw)
        case "cancel-print", "fail-print":
            guard panels.end(line.verb == "cancel-print" ? .canceled : .failed) else { return .failed("no print panel is open", nil) }
        default:
            // The number of a page, or none for the title and how many there are.
            host.emit("@\(line.k) obs")
            guard let printed = panels.printed else { break }
            let layout = printed.layout
            if let page = f.first.flatMap(Int.init) {
                guard (1...layout.pages).contains(page) else {
                    host.emit("|pages \(layout.pages)")
                    break
                }
                for text in layout.lines(ofPage: page - 1).lines { host.emit("|item \(SpecSteps.escape(layout.document.string(text.bytes)))") }
            } else {
                host.emit("|title \(SpecSteps.escape(printed.title))")
                host.emit("|pages \(layout.pages)")
            }
        }
        return .next
    }
}
