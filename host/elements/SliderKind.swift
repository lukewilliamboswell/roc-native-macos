import AppKit

@MainActor
final class InputSlider: NSSlider {
    /// AppKit counts a slider's last baseline from the wrong edge, so it is
    /// right only in a frame of the slider's own height, and its first one also
    /// depends on the window. Both follow from the last in its own height.
    override var lastBaselineOffsetFromBottom: CGFloat {
        super.lastBaselineOffsetFromBottom - alignmentRect(forFrame: frame).height + intrinsicContentSize.height
    }
    override var firstBaselineOffsetFromTop: CGFloat { intrinsicContentSize.height - lastBaselineOffsetFromBottom }

    private var press: NSEvent?
    var isTracking: Bool { press != nil }

    /// AppKit's own step is a part of the range that can be less than one, and a
    /// whole number then stays where it is. So the arrows take the host's step.
    override func keyDown(with event: NSEvent) {
        guard let up = direction(of: event) else { return super.keyDown(with: event) }
        retainNativeKey(event)
        _ = step(up: up)
    }

    /// AppKit gives the arrows no other meaning with a modifier.
    private func direction(of event: NSEvent) -> Bool? {
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        switch Host.keyName(event) {
        case "ArrowUp": return true
        case "ArrowDown": return false
        case "ArrowRight": return leftToRight
        case "ArrowLeft": return !leftToRight
        default: return nil
        }
    }

    private func step(up: Bool) -> Bool { isEnabled && (target as? SliderKind)?.step(self, up: up) == true }

    // The slider is the element that VoiceOver finds, and not its cell, whose
    // steps would be AppKit's.
    override func accessibilityValue() -> Any? { NSNumber(value: doubleValue) }
    override func accessibilityMinValue() -> Any? { NSNumber(value: minValue) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: maxValue) }
    override func setAccessibilityValue(_ value: Any?) {
        guard isEnabled, let value = value as? NSNumber else { return }
        doubleValue = value.doubleValue
        _ = sendAction(action, to: target)
    }
    override func accessibilityPerformIncrement() -> Bool { step(up: true) }
    override func accessibilityPerformDecrement() -> Bool { step(up: false) }

    override func mouseDown(with event: NSEvent) {
        trackingPress(event) { super.mouseDown(with: event) }
        (target as? SliderKind)?.show(self)
    }

    func trackingPress(_ event: NSEvent, perform: () -> Void) {
        let previous = press
        press = event
        defer { press = previous }
        perform()
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        sendTrackedAction(press, continuous: true) { super.sendAction(action, to: target) }
    }
}

@MainActor
final class SliderKind: ElementHandler, ElementKind {
    static let names = ["ui-slider"]

    func make(_ n: Node) -> NSView? {
        let slider = InputSlider(value: 0, minValue: 0, maxValue: 100, target: self, action: #selector(slid(_:)))
        slider.isContinuous = true
        slider.setAccessibilityElement(true)
        slider.setAccessibilityRole(slider.cell?.accessibilityRole())
        slider.setAccessibilityOrientation(.horizontal)
        return slider
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let slider = n.view as? NSSlider else { return false }
        switch name {
        case "min", "max":
            let bounds = Host.sliderBounds(n)
            let min = Double(bounds.lowerBound)
            let max = Double(bounds.upperBound)
            // Keep the native range valid even between the two writes.
            if min > slider.maxValue { slider.maxValue = max }
            slider.minValue = min
            if slider.maxValue != max { slider.maxValue = max }
            host.applyAttr(n, "value", n.attrs["value"])
        case "value":
            let v = Double(Host.sliderValue(host.shown(n, "value"), in: Host.sliderBounds(n)))
            if slider.doubleValue != v {
                slider.doubleValue = v
                if slider.window != nil { NSAccessibility.post(element: slider, notification: .valueChanged) }
            }
        case "size":
            host.applyControlSize(slider, value, font: false)
        case "enabled":
            host.applyControlEnabled(slider, n, value)
        case "label":
            host.applyControlLabel(slider, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func slid(_ sender: NSSlider) {
        guard let host else { return }
        guard let n = host.byView[ObjectIdentifier(sender)], let value = Host.sliderNativeValue(sender, n) else { return }
        host.dispatch("input", at: n, edit: host.turnQueue.edit(n, "value") { _ in String(value) })
        show(sender)
    }

    /// A step goes from the value that the app has at its turn. At a limit there
    /// is none, unless steps wait that the app can refuse.
    func step(_ slider: NSSlider, up: Bool) -> Bool {
        guard let host, let n = host.byView[ObjectIdentifier(slider)] else { return false }
        guard host.waits(n) || Host.sliderStep(n, from: n.attrs["value"], up: up) != nil else { return false }
        host.edit(n, "value", event: "input") { [unowned n] in Host.sliderStep(n, from: $0, up: up) }
        return true
    }

    /// The app decides about the value. The thumb stays where the person drags it
    /// until the drag ends.
    func show(_ slider: NSSlider) {
        guard let host, let n = host.byView[ObjectIdentifier(slider)], (slider as? InputSlider)?.isTracking != true else { return }
        host.show(n, "value")
    }
}

extension Host {
    static func sliderBounds(_ n: Node) -> ClosedRange<Int64> {
        let min = n.attrs["min"].flatMap { Int64($0) } ?? 0
        let max = n.attrs["max"].flatMap { Int64($0) } ?? 100
        return min...Swift.max(min, max)
    }

    static func sliderValue(_ word: String?, in bounds: ClosedRange<Int64>) -> Int64 {
        let value = word.flatMap { Int64($0) } ?? 0
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    /// The value after a step of a twentieth of the range, as AppKit has it, but of
    /// one or more. Nil if the slider stays where it is.
    static func sliderStep(_ n: Node, from word: String?, up: Bool) -> String? {
        let bounds = sliderBounds(n)
        let number = WholeControlValue(min: bounds.lowerBound, max: bounds.upperBound, value: sliderValue(word, in: bounds))
        let next = number.moved(up: up, step: Int64(number.span / 20 + (number.span % 20 >= 10 ? 1 : 0)))
        return next == number.value ? nil : String(next)
    }

    /// Recover the exact engine value when it still agrees with the thumb.
    /// A native drag can move the thumb ahead of the last engine value.
    static func sliderDisplayedEngineValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let controlled = sliderValue(n.attrs["value"], in: sliderBounds(n))
        return Double(controlled) == slider.doubleValue ? controlled : nil
    }

    static func sliderDisplayedValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        sliderDisplayedEngineValue(slider, n) ?? sliderNativeValue(slider, n)
    }

    fileprivate static func sliderNativeValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let value = slider.doubleValue
        guard value.isFinite else { return nil }
        let bounds = sliderBounds(n)
        let lower = slider.minValue
        let upper = slider.maxValue
        if lower == upper { return sliderValue(n.attrs["value"], in: bounds) }
        // Keep the exact wire endpoints even when Double cannot represent them.
        if value <= lower { return bounds.lowerBound }
        if value >= upper { return bounds.upperBound }
        let rounded = value.rounded()
        let integer = Int64(exactly: rounded) ?? (rounded < 0 ? Int64.min : Int64.max)
        return min(max(integer, bounds.lowerBound), bounds.upperBound)
    }
}
