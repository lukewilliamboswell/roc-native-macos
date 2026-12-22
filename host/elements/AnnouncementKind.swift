import AppKit
import HostCore

@MainActor
final class AnnouncementKind: ElementHandler, ElementKind {
    static let names = ["ui-announce"]

    func mount(_ n: Node) {
        guard let host else { return }
        host.mountAnnouncement(n, as: .announce)
    }

    func make(_ n: Node) -> NSView? {
        let view = NSView()
        view.isHidden = true
        return view
    }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func isPaintOnly(_ attr: String) -> Bool {
        true
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        switch name {
        case "text", "seq", "politeness":
            host.applyAnnouncementAttr(n, name, value)
            return true
        default: return false
        }
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host else { return }
        host.unmountAnnouncement(n)
    }
}

extension Host {
    func applyAnnouncementAttr(_ node: Node, _ name: String, _ value: String?) {
        guard let id = node.announcementID else { return }
        switch (node.name, name) {
        case (_, "text"):
            let text = value ?? ""
            announcer.setText(id, text)
            if let label = node.view as? Label, label.stringValue != text { label.stringValue = text }
        case ("ui-announce", "seq"):
            guard let seq = UInt64(value ?? "0") else { fatal("ui-announce: invalid seq") }
            announcer.setSeq(id, seq)
        case ("ui-status-text", "announcement"), ("ui-announce", "politeness"):
            let word = value ?? "polite"
            guard let level = Announcer.Level(rawValue: word), level != .quiet || node.name == "ui-status-text" else {
                fatal("\(node.name ?? "announcement"): unknown \(name) \(word)")
            }
            announcer.setPoliteness(id, level)
        default: break
        }
    }
}
