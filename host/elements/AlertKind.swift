import AppKit
import HostCore

@MainActor
final class AlertKind: ElementHandler, ElementKind {
    static let names = ["ui-alert", "ui-alert-button"]

    func mount(_ n: Node) {
        guard let host else { return }
        if n.name == "ui-alert" {
            host.controlWindow(of: n).alerts.mount(n)
        } else if n.parent?.name != "ui-alert" {
            fatal("ui-alert-button: expected a ui-alert parent")
        }
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard n.name == "ui-alert" else { return }
        window.alerts.unmount(n)
        host?.drivenQuitAlert?.left(n)
    }
}
