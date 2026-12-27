import AppKit
import HostCore

@MainActor
final class LayoutSpacerKind: ElementHandler, ElementKind {
    static let names = ["ui-divider", "ui-spacer"]

    func layout(_ n: Node, _ item: LayoutItem) {
        if n.name == "ui-spacer" { item.spacer = true } else { item.growsTaller = false }
    }

    func make(_ n: Node) -> NSView? {
        if n.name == "ui-divider" {
            let box = NSBox()
            box.boxType = .separator
            return box
        }
        return NSView()
    }
}
