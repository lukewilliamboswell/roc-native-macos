import AppKit
import HostCore

@MainActor
final class PickerKind: ElementHandler, ElementKind {
    static let names = ["ui-date-picker", "ui-time-picker"]

    func takesFont(_ n: Node) -> Bool { true }

    override init(_ host: Host) {
        super.init(host)
        NotificationCenter.default.addObserver(self, selector: #selector(regionDidChange), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    }

    @objc nonisolated private func regionDidChange() {
        if Thread.isMainThread { MainActor.assumeIsolated { takeRegion() } } else { MainActorHop.post { [weak self] in self?.takeRegion() } }
    }

    private func takeRegion() {
        guard let host else { return }
        // An edit can have its turn here, which changes the views.
        for node in host.byView.values.filter({ $0.view is CivilPicker }) {
            guard let picker = node.view as? CivilPicker else { continue }
            // AppKit drops a typed digit that it holds when the locale changes.
            picker.giveUp(at: node, to: host)
            picker.takeRegion()
            host.sizeAsked(node)
        }
    }

    func make(_ n: Node) -> NSView? {
        let picker = CivilPicker.make(showsDate: n.name == "ui-date-picker")
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        return picker
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "color", "background": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let picker = n.view as? CivilPicker else { return false }
        switch name {
        case "style":
            picker.setStyle(value)
            show(n, picker)
        case "precision" where !picker.showsDate:
            picker.setPrecision(value)
            show(n, picker)
        case "min" where picker.showsDate, "max" where picker.showsDate, "value":
            show(n, picker)
        case "border", "color", "background": showBorder(n, picker)
        case "size":
            host.applyControlSize(picker, n, value)
        case "enabled":
            host.applyControlEnabled(picker, n, value)
        case "label":
            host.applyControlLabel(picker, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    private func showBorder(_ n: Node, _ picker: CivilPicker) {
        let hasBezel = Host.hasBezel(n)
        guard hasBezel != picker.isBezeled || !hasBezel else { return }
        let usual = NSDatePicker(frame: .zero)
        let background = hasBezel || n.attrs["background"] == "clear" ? nil : n.attrs["background"]
        // AppKit takes the bezel away with the border.
        picker.isBordered = false
        picker.isBezeled = hasBezel
        picker.drawsBackground = background != nil
        picker.backgroundColor = background.map(Host.color) ?? usual.backgroundColor
        picker.textColor = hasBezel ? usual.textColor : n.attrs["color"].map(Host.color) ?? usual.textColor
    }

    private func show(_ n: Node, _ picker: CivilPicker) {
        guard let host else { return }
        picker.applyValue(n.attrs, host.shown(n, "value"), waits: host.waits(n))
    }

    @objc func pickerChanged(_ sender: CivilPicker) {
        guard let host, let node = host.byView[ObjectIdentifier(sender)] else { return }
        let edit = sender.edit()
        guard sender.isEnabled else { return show(node, sender) }
        host.edit(node, "value") { [unowned node] in edit(node.attrs, $0) }
    }
}
