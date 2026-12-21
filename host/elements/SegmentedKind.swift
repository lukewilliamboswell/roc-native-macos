import AppKit

@MainActor
final class InputSegments: NSSegmentedControl {
    override func keyDown(with event: NSEvent) {
        retainHorizontalGesture(event)
        super.keyDown(with: event)
    }
}

@MainActor
final class SegmentedKind: ElementHandler, ElementKind {
    static let names = ["ui-segmented"]

    func make(_ n: Node) -> NSView? {
        let control = InputSegments()
        control.trackingMode = .selectOne
        control.target = self
        control.action = #selector(segmentChanged(_:))
        return control
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let control = n.view as? NSSegmentedControl else { return false }
        switch name {
        case "choices":
            let labels = Host.choices(value)
            control.segmentCount = labels.count
            for (i, label) in labels.enumerated() { control.setLabel(label, forSegment: i) }
            host.selectSegment(control, n.attrs["value"])
        case "value":
            host.selectSegment(control, value)
        case "size":
            host.applyControlSize(control, value)
        case "enabled":
            host.applyControlEnabled(control, n, value)
        case "label":
            host.applyControlLabel(control, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func segmentChanged(_ sender: NSSegmentedControl) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(sender)] else { return }
        let index = sender.selectedSegment
        host.selectSegment(sender, n.attrs["value"])
        if index >= 0 { host.dispatch("change", at: n, text: String(index)) }
    }
}

extension Host {
    func selectSegment(_ control: NSSegmentedControl, _ value: String?) {
        let index = Host.choiceSelection(value, count: control.segmentCount)
        if control.selectedSegment != index { control.selectedSegment = index }
    }
}
