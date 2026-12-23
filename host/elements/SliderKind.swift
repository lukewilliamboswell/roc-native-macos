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

    override func keyDown(with event: NSEvent) {
        if [123, 124, 125, 126].contains(event.keyCode) { retainNativeKey(event) }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        trackingPress(event) { super.mouseDown(with: event) }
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
            let v = Double(Host.sliderValue(n, in: Host.sliderBounds(n)))
            if slider.doubleValue != v { slider.doubleValue = v }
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
        host.dispatch("input", at: n, text: String(value))
    }
}

extension Host {
    static func sliderBounds(_ n: Node) -> ClosedRange<Int64> {
        let min = n.attrs["min"].flatMap { Int64($0) } ?? 0
        let max = n.attrs["max"].flatMap { Int64($0) } ?? 100
        return min...Swift.max(min, max)
    }

    static func sliderValue(_ n: Node, in bounds: ClosedRange<Int64>) -> Int64 {
        let value = n.attrs["value"].flatMap { Int64($0) } ?? 0
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    /// Recover the exact engine value when it still agrees with the thumb.
    /// A native drag can move the thumb ahead of the last engine value.
    static func sliderDisplayedEngineValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let controlled = sliderValue(n, in: sliderBounds(n))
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
        if lower == upper { return sliderValue(n, in: bounds) }
        // Keep the exact wire endpoints even when Double cannot represent them.
        if value <= lower { return bounds.lowerBound }
        if value >= upper { return bounds.upperBound }
        let rounded = value.rounded()
        let integer = Int64(exactly: rounded) ?? (rounded < 0 ? Int64.min : Int64.max)
        return min(max(integer, bounds.lowerBound), bounds.upperBound)
    }
}
