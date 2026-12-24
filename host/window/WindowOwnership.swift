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
    private(set) weak var lastActivated: WindowHost?
    var active: WindowHost? {
        guard lastActivated == nil, let first = windows.first,
              let shown = first.tabs?.selectedWindow, shown !== first.window else { return lastActivated ?? windows.first }
        return window(for: shown) ?? first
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
    }

    func remove(_ owner: WindowHost) {
        guard let index = windows.firstIndex(where: { $0 === owner }) else { return }
        resign(owner)
        windows.remove(at: index)
    }

    @discardableResult
    func activate(_ owner: WindowHost) -> Bool {
        guard lastActivated !== owner, window(for: owner.identity) === owner else { return false }
        lastActivated = owner
        return true
    }

    func resign(_ owner: WindowHost) {
        if lastActivated === owner { lastActivated = nil }
    }

    func window(for identity: WindowIdentity) -> WindowHost? {
        windows.first { $0.identity == identity }
    }

    func window(for native: NSWindow) -> WindowHost? {
        windows.first { $0.window === native }
    }

    func dirtyWindows(containing windowIDs: Set<UInt64>) -> [WindowHost] {
        windows.filter { windowIDs.contains($0.windowID) }
    }
}
