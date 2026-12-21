import AppKit

@MainActor
final class ShortcutKind: ElementHandler, ElementKind {
    static let names = ["ui-shortcut"]

    func make(_ n: Node) -> NSView? {
        let view = NSView()
        view.isHidden = true
        return view
    }
}
