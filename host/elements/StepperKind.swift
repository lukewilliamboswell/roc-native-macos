import AppKit

@MainActor
final class StepperKind: ElementHandler, ElementKind {
    static let names = ["ui-stepper"]

    func make(_ n: Node) -> NSView? {
        let stepper = InputStepper()
        stepper.autorepeat = true
        stepper.focusRingType = .exterior
        stepper.setAccessibilityElement(true)
        stepper.setAccessibilityRole(.incrementor)
        stepper.target = self
        stepper.action = #selector(stepped(_:))
        return stepper
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "value": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let stepper = n.view as? InputStepper else { return false }
        switch name {
        case "min", "max", "value", "step", "ends":
            host.applyStepper(stepper, n)
        case "size":
            host.applyControlSize(stepper, value, font: false)
        case "enabled":
            host.applyControlEnabled(stepper, n, value)
        case "label":
            host.applyControlLabel(stepper, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func stepped(_ sender: InputStepper) {
        guard let host else { return }
        let direction = sender.doubleValue
        sender.doubleValue = 0
        guard sender.isEnabled, direction.isFinite, direction != 0,
              let node = host.byView[ObjectIdentifier(sender)] else { return }
        let next = sender.number.moved(up: direction > 0, step: sender.step, wraps: sender.wraps)
        if next != sender.number.value { host.dispatch("change", at: node, text: String(next)) }
    }
}
