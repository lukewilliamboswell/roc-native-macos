import AppKit
@testable import RocHost

extension FileEntry {
    /// An entry with no file behind it, for tests that never read it.
    convenience init(testSize size: UInt64, name: String, mime: String = "") {
        var info = stat()
        info.st_size = off_t(size)
        self.init(-1, info, place: "", name: name, mime: mime, backing: nil, given: nil, isAppsOwn: false) { _, _, _, _ in -1 }
    }
}

/// Notes each panel and the window that it opens over. `panels` makes them.
@MainActor
final class NotedFilePanels: FilePanels {
    private let panels: any FilePanels
    private(set) var opens: [(panel: any FilePanel, window: NSWindow)] = []
    private(set) var saves: [(panel: any FilePanel, window: NSWindow)] = []

    init(_ panels: any FilePanels) { self.panels = panels }

    func open(_ choice: FileChoice, over window: NSWindow, chosen: @escaping @MainActor ([GivenFile]?) -> Void) -> FilePanel {
        let panel = panels.open(choice, over: window, chosen: chosen)
        opens.append((panel, window))
        return panel
    }

    func openFolder(over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = panels.openFolder(over: window, chosen: chosen)
        opens.append((panel, window))
        return panel
    }

    func save(_ name: String, over window: NSWindow, chosen: @escaping @MainActor (GivenFile?) -> Void) -> FilePanel {
        let panel = panels.save(name, over: window, chosen: chosen)
        saves.append((panel, window))
        return panel
    }
}
