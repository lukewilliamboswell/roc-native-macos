// The page's single, viewless Dock declaration and its live presentation.

import AppKit
import HostCore

@MainActor
final class DockTile {
    private let screen: Settings.Screen
    private(set) var node: Node?
    private(set) var badge: String?
    private(set) var progress: TaskProgress = .idle
    private(set) var timer: Timer?
    private var view: DockTileView?

    init(screen: Settings.Screen) { self.screen = screen }

    func mount(_ node: Node) {
        guard self.node == nil else { fatal("an app mounts at most one Ui.dock_tile") }
        self.node = node
        for (name, value) in node.attrs { decode(name, value) }
        display()
    }

    func setAttribute(_ name: String, _ value: String?) {
        let oldBadge = badge
        let oldProgress = progress
        decode(name, value)
        if oldBadge != badge || oldProgress != progress { display() }
    }

    private func decode(_ name: String, _ value: String?) {
        switch name {
        case "badge":
            let word = value ?? "none"
            if word == "none" {
                badge = nil
            } else {
                let prefix = "text:".utf8
                let bytes = word.utf8.dropFirst(prefix.count)
                guard word.utf8.starts(with: prefix), !bytes.isEmpty, !bytes.contains(0) else {
                    fatal("ui-dock-tile: invalid badge \(Host.quote(word))")
                }
                badge = String(decoding: bytes, as: UTF8.self)
            }
        case "progress":
            let word = value ?? "idle"
            guard let decoded = TaskProgress(dockWord: word) else {
                fatal("ui-dock-tile: invalid progress \(Host.quote(word))")
            }
            progress = decoded
        default:
            fatal("ui-dock-tile: unknown attribute \(Host.quote(name))")
        }
    }

    func unmount(_ node: Node) {
        if self.node === node { clear() }
    }

    func clear() {
        guard node != nil else { return }
        node = nil
        badge = nil
        progress = .idle
        display()
    }

    private func display() {
        guard screen == .live else { return }
        let tile = NSApp.dockTile
        tile.badgeLabel = badge
        if progress != .indeterminate {
            timer?.invalidate()
            timer = nil
        }
        switch progress {
        case .idle:
            view?.animate(false)
            tile.contentView = nil
            view = nil
        case .indeterminate, .determinate:
            let content = view ?? DockTileView(icon: NSApp.applicationIconImage)
            content.update(progress)
            if view == nil { tile.contentView = content }
            view = content
            if progress == .indeterminate, timer == nil {
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.redraw() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }
        tile.display()
    }

    private func redraw() {
        guard !halted, let view else { return }
        view.animate(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        NSApp.dockTile.display()
    }
}

@MainActor
final class DockTileView: NSView {
    let indicator = NSProgressIndicator()
    private var animating = false

    init(icon: NSImage?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        autoresizingMask = [.width, .height]
        let image = NSImageView(frame: bounds)
        image.autoresizingMask = [.width, .height]
        image.image = icon
        image.imageScaling = .scaleProportionallyUpOrDown
        addSubview(image)
        indicator.style = .bar
        indicator.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 14)
        indicator.autoresizingMask = [.width]
        indicator.minValue = 0
        addSubview(indicator)
    }

    required init?(coder: NSCoder) { fatalError("DockTileView is built in code") }

    func update(_ progress: TaskProgress) {
        switch progress {
        case .idle:
            animate(false)
        case .indeterminate:
            indicator.isIndeterminate = true
            animate(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        case let .determinate(completed, total):
            animate(false)
            indicator.isIndeterminate = false
            indicator.maxValue = Double(total)
            indicator.doubleValue = Double(completed)
        }
    }

    func animate(_ active: Bool) {
        guard animating != active else { return }
        animating = active
        if active { indicator.startAnimation(nil) } else { indicator.stopAnimation(nil) }
    }
}
