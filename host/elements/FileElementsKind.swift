import AppKit
import HostCore

@MainActor
final class FileElementsKind: ElementHandler, ElementKind {
    static let names = ["ui-file-button", "ui-drop-zone"]

    func takesFont(_ n: Node) -> Bool { n.name == "ui-file-button" }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        guard host.grants.contains(.files) else {
            fatal("\(n.name == "ui-file-button" ? "Ui.file_button" : "Ui.drop_zone") needs Grants.files in the app's grants")
        }
        if n.name == "ui-file-button" {
            let button = NSButton(title: "", target: self, action: #selector(pickFiles(_:)))
            button.bezelStyle = .push
            return button
        }
        let zone = DropZoneView()
        zone.host = host
        return zone
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "fill", "border", "radius", "outline": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        // Read when the person gives something.
        if name == "multiple" || name == "filters" || name == "folders" { return true }
        if let button = n.view as? NSButton { return host.applyButton(button, n, name, value) }
        guard let surface = n.view as? DropZoneView else { return false }
        if name == "padding" { host.setPadding(n) }
        if name == "outline" {
            switch value ?? "always" {
            case "always": surface.border = surface.usualBorder
            case "while-dragging": surface.border = .none
            default: fatal("outline \(value ?? "") is not always or while-dragging")
            }
            return true
        }
        return host.applyBox(surface, name, value)
    }

    func layout(_ n: Node, _ item: LayoutItem) {
        if let host, n.view is DropZoneView { item.content = .container(LayoutFrameContainer(insets: host.boxInsets(n))) }
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let button = n.view as? NSButton { host.showTitle(button, n) }
        if let box = n.view as? DropZoneView {
            host.holdOne(n, in: box.hold)
            // The view of a zone that was out of sight is new.
            host.showDrops(at: n)
        }
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host else { return }
        for _ in 0..<(host.fileService?.cancelDrops(at: n) ?? 0) { host.ignore("drop", .elementLeft, in: window) }
    }

    func detach(_ n: Node) {
        (n.view as? DropZoneView)?.host = nil
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func pickFiles(_ sender: NSButton) {
        guard let host else { return }
        guard !host.turnQueue.retired, let n = host.byView[ObjectIdentifier(sender)] else { return }
        let owner = host.window(of: n)
        host.fileService?.pickFiles(FileChoice(of: n), in: ServiceWindow(owner), opener: sender) { [weak host, weak n, weak owner] files in
            guard let host, let n, let owner, host.filesTargetIsMounted(n, in: owner) else { return }
            host.deliverFiles({ files }, type: "change", at: n)
        }
    }
}
