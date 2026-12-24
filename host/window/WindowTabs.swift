import AppKit
import HostCore

/// The windows that one `Engine.each` makes can be tabs of one another. AppKit
/// holds each group, so the host asks it and keeps no list of its own.
extension WindowHost {
    func canBeTab(besideRowsOf template: UInt32) {
        window.tabbingIdentifier = "roc.each.\(template)"
        window.tabbingMode = .automatic
    }

    /// AppKit makes a group, and lays out the title bar for it, when someone
    /// asks a window that has none.
    var tabs: NSWindowTabGroup? {
        window.tabbingMode == .disallowed || window.tabbedWindows == nil ? nil : window.tabGroup
    }
    var tabCount: Int { tabs?.windows.count ?? 1 }
    var showsTabBar: Bool { tabs?.isTabBarVisible ?? false }

    /// AppKit gives a tab the size of the others when it shows it, so one that
    /// is behind neither sizes itself nor opens anything over the window.
    var isBehindTab: Bool {
        guard let shown = tabs?.selectedWindow else { return false }
        return shown !== window && !window.isMainWindow
    }

    func selectTab() {
        if isBehindTab { tabs?.selectedWindow = window }
    }

    /// The person sees the window from here on. What waited is done before the
    /// first frame, or at the end of the turn that is running.
    func cameForward() {
        let waited = tabWait != nil
        tabWait = nil
        askedToClose = nil
        let fitted = takeStateOfTabs()
        if waited, !fitted, host?.turnQueue.applying == false { refit() }
    }

    /// Something of this tab waits until it shows. Another tab can leave the
    /// front without this one becoming main, so its group tells it.
    func waitForTab() {
        guard !isHidden, let tabs, tabWait?.group !== tabs else { return }
        tabWait = TabWait(for: tabs) { [weak self] in
            if self?.isBehindTab == false { self?.cameForward() }
        }
    }

    /// An alert or a sheet waits for the tab. The person who asked it to close,
    /// and did nothing since, gets the question at once.
    func waitForTabToAsk() {
        guard !isHidden else { return }
        waitForTab()
        guard let asked = askedToClose else { return }
        askedToClose = nil
        host?.post { [weak self] in
            guard let self, let host, host.lastInput == asked else { return }
            host.activateWindow(self)
        }
    }

    /// The bar takes its room from the page and leaves the frame as it is.
    func noticeTabBar() {
        guard showsTabBar != hadTabBar else { return }
        hadTabBar.toggle()
        relayout = true
        guard !isUnseen else { return waitForTab() }
        host?.post { [weak self] in
            if self?.relayout == true { self?.host?.sync() }
        }
    }
}

/// Hears when a group shows another of its tabs, before the next frame.
@MainActor
final class TabWait: NSObject {
    private nonisolated static let shown = "selectedWindow"
    let group: NSWindowTabGroup
    private nonisolated(unsafe) let watched: NSObject
    private let changed: () -> Void

    init(for group: NSWindowTabGroup, changed: @escaping () -> Void) {
        self.group = group
        watched = group
        self.changed = changed
        super.init()
        watched.addObserver(self, forKeyPath: Self.shown, options: [], context: nil)
    }

    deinit { watched.removeObserver(self, forKeyPath: Self.shown) }

    override nonisolated func observeValue(forKeyPath: String?, of: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        // What it calls can let go of it.
        withExtendedLifetime(self) { MainActor.assumeIsolated { changed() } }
    }
}
