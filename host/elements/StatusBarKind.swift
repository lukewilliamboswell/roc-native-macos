import AppKit
import HostCore

/// A window's bottom bar, with its own inset stack and native separator.
@MainActor
final class StatusBarView: NSView {
    private let stack = NSStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        // AppKit gives a separator a five-point frame around its line.
        // Center it in a one-point band so the frame takes no extra room.
        let separatorBand = NSView()
        separatorBand.clipsToBounds = true
        let separator = NSBox()
        separator.boxType = .separator
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        // Keep the bar at its natural height when the page has room to grow.
        stack.setHuggingPriority(.defaultHigh, for: .vertical)
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        separatorBand.translatesAutoresizingMaskIntoConstraints = false
        separator.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        separatorBand.addSubview(separator)
        addSubview(separatorBand)
        addSubview(stack)
        // The display or an explicit window limit can be narrower than a
        // fixed-width child. Keep the bar at the window's actual edges.
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        trailing.priority = .init(499)
        NSLayoutConstraint.activate([
            separatorBand.topAnchor.constraint(equalTo: topAnchor),
            separatorBand.leadingAnchor.constraint(equalTo: leadingAnchor),
            separatorBand.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorBand.heightAnchor.constraint(equalToConstant: 1),
            separator.centerYAnchor.constraint(equalTo: separatorBand.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: separatorBand.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: separatorBand.trailingAnchor),
            stack.topAnchor.constraint(equalTo: separatorBand.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailing,
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatal("StatusBarView is not archived") }

    func hold(_ child: NSView) {
        guard stack.arrangedSubviews.first !== child else { return }
        for previous in stack.arrangedSubviews {
            stack.removeArrangedSubview(previous)
            previous.removeFromSuperview()
        }
        stack.addArrangedSubview(child)
    }
}

@MainActor
final class StatusBarKind: ElementHandler, ElementKind {
    static let names = ["ui-status-bar"]

    func mount(_ n: Node) {
        guard let host else { return }
        guard n.parent?.name == "ui-window", n.parent?.parent === host.root || n.parent?.parent?.name == "ui-windows" else {
            fatal("Ui.window status_bar must be a direct child of the outermost Ui.window")
        }
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        host.markChildren(n)
        return StatusBarView()
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let bar = n.view as? StatusBarView, n.parent != nil else { return }
        let children = n.children.compactMap(host.shownView)
        guard children.count == 1 else {
            fatal("Ui.window status_bar requires exactly one view-bearing child, got \(children.count)")
        }
        let window = host.controlWindow(of: n)
        window.work.arrange += 1
        bar.hold(children[0])
        window.setStatusBar(n)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        if n === window.statusBar { window.setStatusBar(nil) }
    }
}
