import AppKit
import HostCore
import QuickLookUI

/// The panel that shows one file to the person. A spec's stand-in keeps only its name.
@MainActor
protocol PreviewPanel: AnyObject {
    /// Show this file, in place of the one before it. `closed` runs once, when the
    /// person closes the panel. False when macOS has no panel for the app.
    func show(_ file: PreviewFile, for owner: WindowHost, closed: @escaping @MainActor () -> Void) -> Bool
    /// The app closes it. `closed` does not run.
    func close()
}

/// Where the panel finds a file. The entry can carry the app's access to the path.
final class PreviewFile: NSObject, QLPreviewItem, Sendable {
    let path: String
    let name: String
    private let entry: FileEntry

    /// Nil when the file has gone. Blocks, so it runs off the main thread.
    init?(_ entry: FileEntry) {
        guard let path = entry.namedPresentPath() else { return nil }
        name = entry.name
        self.entry = entry
        self.path = path
    }

    var previewItemURL: URL? { URL(fileURLWithPath: path) }
    var previewItemTitle: String? { name }
}

/// Quick Look's own panel, of which an app has one. It asks the windows of the app
/// for whoever controls it, and only that one may change it
/// (https://developer.apple.com/documentation/quicklookui/qlpreviewpanel).
@MainActor
final class SystemPreviewPanel: NSObject, PreviewPanel {
    static let shared = SystemPreviewPanel(.system)

    /// What this asks of AppKit and Quick Look.
    struct Native {
        /// Bring the panel to the front. False when there is none.
        var present: @MainActor () -> Bool
        var reload: @MainActor () -> Void
        var leave: @MainActor () -> Void
        var isAppActive: @MainActor () -> Bool
        /// Run after what AppKit does now.
        var later: @MainActor (@escaping @MainActor () -> Void) -> Void

        static let system = Native(
            present: {
                guard let panel = QLPreviewPanel.shared() else { return false }
                panel.makeKeyAndOrderFront(nil)
                return true
            },
            reload: { QLPreviewPanel.shared()?.reloadData() },
            leave: { if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared()?.orderOut(nil) } },
            isAppActive: { NSApp.isActive },
            later: { MainActorHop.nextPass($0) }
        )
    }

    private struct Shown {
        let file: PreviewFile
        weak var owner: WindowHost?
        let closed: @MainActor () -> Void
    }

    /// Whether a window of the app controls the panel.
    private enum Control {
        /// The panel is to look for one.
        case sought
        case held(by: ObjectIdentifier)
        /// The panel has ended it, and no window has taken it since.
        case ended
    }

    private let native: Native
    private var shown: Shown?
    private var control = Control.ended

    init(_ native: Native) {
        self.native = native
        super.init()
    }

    func show(_ file: PreviewFile, for owner: WindowHost, closed: @escaping @MainActor () -> Void) -> Bool {
        let isOpen = shown != nil
        shown = Shown(file: file, owner: owner, closed: closed)
        if isOpen, case .held = control {
            native.reload()
            return true
        }
        control = .sought
        guard native.present() else {
            shown = nil
            return false
        }
        return true
    }

    func close() {
        guard shown != nil else { return }
        shown = nil
        native.leave()
    }

    /// The person has closed it. Two signs say so, and the first one counts: the
    /// panel closes, or it ends the control of a window and no other window takes it.
    private func personClosed() {
        guard let was = shown else { return }
        close()
        was.closed()
    }

    // MARK: Control

    /// Every window of the app does, so the panel stays when the person goes to another one.
    var isWanted: Bool { shown != nil }

    func controlBegan(by window: NSWindow) { control = .held(by: ObjectIdentifier(window)) }

    func controlEnded() {
        control = .ended
        // Another window can take it in the same call.
        native.later { [weak self] in self?.settle() }
    }

    /// An app that is not in front has no window for the panel to ask, so that says
    /// nothing about the person.
    private func settle() {
        if case .ended = control, native.isAppActive() { personClosed() }
    }

    func appCameForward() { native.later { [weak self] in self?.settle() } }

    // MARK: Keys

    /// A key that the panel has no use for goes to the window that asked, as if the
    /// panel were not there. So the arrows move the selection of its list, and the app
    /// shows the next file. While another window is in front it gets none.
    func take(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp, let owner = shown?.owner, let host = owner.host,
              case .held(let window) = control, window == ObjectIdentifier(owner.window) else { return false }
        return host.takeKey(event, forWindow: owner)
    }
}

extension SystemPreviewPanel: @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { shown == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { shown?.file }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool { take(event) }
    func windowWillClose(_ notification: Notification) { personClosed() }
}

/// The panel sends these to the windows itself, on the main thread. Nothing else may call them.
extension HostWindow {
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { SystemPreviewPanel.shared.isWanted }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = SystemPreviewPanel.shared
            panel.delegate = SystemPreviewPanel.shared
            SystemPreviewPanel.shared.controlBegan(by: self)
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
            SystemPreviewPanel.shared.controlEnded()
        }
    }
}

/// `Files.quick_look` in Roc: kind 203. A request is open as long as the panel shows
/// its file.
@MainActor
final class QuickLookService: ServiceHandler {
    let kinds: [ServiceKind] = [.byPerson(203)]

    /// The byte of the answer with tag 33.
    enum Failure: UInt8, Sendable { case gone = 1, unavailable }

    @MainActor
    private final class Asked {
        let request: ServiceRequest
        weak var owner: WindowHost?
        /// Whether the turn that asked brings the app in front of others.
        let comesForward: Bool
        init(_ request: ServiceRequest, _ owner: WindowHost, comesForward: Bool) {
            (self.request, self.owner, self.comesForward) = (request, owner, comesForward)
        }
    }

    private let context: ServiceContext
    private let window: ServiceWindow
    let panel: any PreviewPanel
    /// The newest request. The panel can still show the file of the one before it,
    /// until this one's path is known.
    private var asked: Asked?
    private let finding = FileJobs(on: DispatchQueue(label: "roc-native-macos.quick-look", qos: .userInitiated, attributes: .concurrent), places: 1)

    init(_ context: ServiceContext, _ window: ServiceWindow, panel: (any PreviewPanel)? = nil) {
        self.context = context
        self.window = window
        self.panel = panel ?? (Settings.current.opensOtherApps ? SystemPreviewPanel.shared : RecordedPreviewPanel())
    }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.count == 1, progressMS == 0 else { fatal("a preview expects one file and no progress") }
        guard let request = context.requests[id]?.request else { return }
        let entry = context.resolve(handles[0])
        guard let owner = window.owner else { return fail(request, .unavailable) }
        let before = asked, asked = Asked(request, owner, comesForward: window.host?.comesForward == true)
        self.asked = asked
        // One place in the app takes the panel from another.
        if let before { answerClosed(before.request) }
        let work = context.requests[id]?.work, claim = context.requests.claimWork()
        finding.add(FileJob(counting: work)) { [self] _ in
            let file = PreviewFile(entry)
            MainActorFIFO.shared.post { [weak self] in
                work?.count(.mainWake)
                defer {
                    work?.recordLate()
                    claim.finish()
                }
                self?.found(file, for: asked)
            }
        }
    }

    private func found(_ file: PreviewFile?, for asked: Asked) {
        guard self.asked === asked else { return }
        guard let owner = asked.owner else { return end(asked) }
        guard let file else { return end(asked, .gone) }
        // No window of an app behind others can take control of the panel.
        owner.host?.comeForward(asked: asked.comesForward)
        guard panel.show(file, for: owner, closed: { [weak self] in self?.personClosed() }) else { return end(asked, .unavailable) }
    }

    /// Close the panel for good, and answer the request.
    private func end(_ asked: Asked, _ failure: Failure? = nil) {
        self.asked = nil
        panel.close()
        if let failure { fail(asked.request, failure) } else { answerClosed(asked.request) }
    }

    /// The answer comes after what the person did before it in the window.
    private func personClosed() {
        guard let asked else { return }
        self.asked = nil
        let claim = context.requests.claimWork()
        PanelQueue.afterInput(in: asked.owner) { [weak self] in
            defer { claim.finish() }
            self?.answerClosed(asked.request)
        }
    }

    /// The window goes, so close the panel that it asked for.
    func close(in owner: WindowHost) {
        guard let asked, asked.owner === owner else { return }
        self.asked = nil
        panel.close()
        context.post { [weak self] in self?.answerClosed(asked.request) }
    }

    private func answerClosed(_ request: ServiceRequest) {
        guard context.requests.contains(request) else { return }
        context.answer(request, tag: 32, [], .last(.ok))
    }

    private func fail(_ request: ServiceRequest, _ why: Failure) { context.answer(request, tag: 33, [why.rawValue], .last(.failed)) }

    /// The turn that cancels a request can ask for another file. Then the panel stays.
    func cancel(_ id: UInt64) -> Bool {
        guard asked?.request.id == id else { return true }
        asked = nil
        context.post { [weak self] in
            if let self, asked == nil { panel.close() }
        }
        return true
    }

    func teardown() {
        asked = nil
        panel.close()
    }
}

extension Host {
    var quickLook: QuickLookService? { serviceTable[203] as? QuickLookService }
}
