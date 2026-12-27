import AppKit
import HostCore

@MainActor
final class StatusTextKind: ElementHandler, ElementKind {
    static let names = ["ui-status-text"]

    func takesFont(_ n: Node) -> Bool { true }
    func applyFont(_ n: Node) { _ = set(n, "design", n.attrs["design"]) }

    func mount(_ n: Node) {
        guard let host else { return }
        host.mountAnnouncement(n, as: .statusText)
    }

    func make(_ n: Node) -> NSView? {
        let label = Label(labelWithString: "")
        host?.setOverflow(label, "truncate-tail")
        label.updateAccessibility()
        return label
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "color", "announcement": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        if name == "text" || name == "announcement" {
            host.applyAnnouncementAttr(n, name, value)
            return true
        }
        guard let label = n.view as? Label else { return false }
        if name == "font" {
            label.font = Host.font(n.attrs, in: host.fonts(of: n))
            return true
        }
        return host.applyTextLook(label, n, name, value)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host else { return }
        host.unmountAnnouncement(n)
    }
}
