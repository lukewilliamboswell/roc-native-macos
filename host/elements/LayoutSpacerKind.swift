import AppKit

@MainActor
final class LayoutSpacerKind: ElementHandler, ElementKind {
    static let names = ["ui-divider", "ui-spacer"]

    func stackPlacement(_ n: Node) -> StackPlacement {
        n.name == "ui-spacer" ? .spacer : .standard
    }

    func make(_ n: Node) -> NSView? {
        if n.name == "ui-divider" {
            let box = NSBox()
            box.boxType = .separator
            return box
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentHuggingPriority(.init(1), for: .vertical)
        return spacer
    }
}
