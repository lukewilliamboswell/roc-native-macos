import AppKit
import HostCore

extension WindowHost {
    var identity: WindowIdentity { WindowIdentity(windowID: windowID, generation: generation) }
}

/// Live top-level windows in mount order. Sheets belong to one of these windows.
@MainActor
final class WindowOwnership {
    enum Mode { case bare, singleWindow, multiWindow }

    private(set) var mode: Mode?
    private(set) var windows: [WindowHost] = []
    /// The main window, unless another app is in front.
    private(set) weak var lastActivated: WindowHost?
    /// The shown window that was main last. The person comes back to it from another app.
    private(set) weak var lastMain: WindowHost?
    /// How many of them the page hides.
    private(set) var hidden = 0
    /// The window that commands and new questions go to. A hidden one gets none.
    var active: WindowHost? {
        guard lastActivated == nil, let usual = lastMain ?? firstShown,
              let shown = usual.tabs?.selectedWindow, shown !== usual.window else { return lastActivated ?? lastMain ?? firstShown }
        return window(for: shown) ?? usual
    }

    private var firstShown: WindowHost? { hidden == 0 ? windows.first : windows.first(where: \.isPresented) }

    enum Step { case stay, hide, show }

    /// What brings the window to where the page wants it. What covers it goes first.
    func follow(_ owner: WindowHost) -> Step {
        let shown = !owner.wantsHidden || (owner.isPresented && owner.hasAttachedSheet)
        return shown == owner.isPresented ? .stay : shown ? .show : .hide
    }

    func present(_ owner: WindowHost, _ shown: Bool) {
        guard owner.isPresented != shown, window(for: owner.identity) === owner else { return }
        owner.isPresented = shown
        hidden += shown ? -1 : 1
        if !shown { leave(owner) }
    }

    @discardableResult
    func selectMode(_ requested: Mode) -> Bool {
        if let mode { return mode == requested }
        mode = requested
        return true
    }

    func add(_ owner: WindowHost) {
        precondition(owner.sheetOwner == nil)
        precondition(!windows.contains { $0.windowID == owner.windowID || $0.window === owner.window })
        windows.append(owner)
        if !owner.isPresented { hidden += 1 }
    }

    func remove(_ owner: WindowHost) {
        guard let index = windows.firstIndex(where: { $0 === owner }) else { return }
        leave(owner)
        windows.remove(at: index)
        if !owner.isPresented { hidden -= 1 }
    }

    @discardableResult
    func activate(_ owner: WindowHost) -> Bool {
        guard lastActivated !== owner, owner.isPresented, window(for: owner.identity) === owner else { return false }
        lastActivated = owner
        lastMain = owner
        return true
    }

    func resign(_ owner: WindowHost) {
        if lastActivated === owner { lastActivated = nil }
    }

    private func leave(_ owner: WindowHost) {
        resign(owner)
        if lastMain === owner { lastMain = nil }
    }

    func window(for identity: WindowIdentity) -> WindowHost? {
        windows.first { $0.identity == identity }
    }

    func window(for native: NSWindow) -> WindowHost? {
        windows.first { $0.window === native }
    }

    func dirtyWindows(containing windowIDs: Set<UInt64>) -> [WindowHost] {
        windows.filter { $0.isPresented && windowIDs.contains($0.windowID) }
    }
}
