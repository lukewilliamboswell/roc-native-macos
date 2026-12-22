import AppKit
import HostCore

@MainActor
final class WindowKind: ElementHandler, ElementKind {
    static let names = ["ui-window", "ui-windows"]

    func isPaintOnly(_ attr: String) -> Bool { attr == "background" }

    func mount(_ n: Node) {
        guard let host else { return }
        if n.name == "ui-windows" {
            guard n.parent === host.root else { fatal("Ui.windows must be the outermost element") }
            host.beginWindowGroup()
            return
        }
        if n.parent?.name == "ui-windows" {
            host.openDocument(n)
        } else if n.parent !== host.root {
            var cursor = n.parent
            while let parent = cursor {
                if parent.name == "ui-window" || parent.name == "ui-sheet" {
                    fatal("Ui.window cannot be nested inside another window or sheet")
                }
                cursor = parent.parent
            }
            fatal("Ui.window must be the outermost element")
        }
        host.declaredWindowGeneration += 1
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let stack = n.view as? NSStackView, ["padding", "align", "spacing"].contains(name) else { return false }
        host?.configure(stack, n)
        return true
    }

    func refresh(_ n: Node) {
        if let stack = n.view as? NSStackView { host?.arrange(stack, n) }
    }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        n.view is NSStackView ? .stack(of: n) : .content
    }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }
}
