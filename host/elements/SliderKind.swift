import AppKit
import HostCore

@MainActor
final class InputSlider: NSSlider {
    /// AppKit counts a slider's last baseline from the wrong edge, so it is
    /// right only in a frame of the slider's own height, and its first one also
    /// depends on the window. Both follow from the last in its own height.
    override var lastBaselineOffsetFromBottom: CGFloat {
        super.lastBaselineOffsetFromBottom - alignmentRect(forFrame: frame).height + intrinsicContentSize.height
    }
    override var firstBaselineOffsetFromTop: CGFloat { alignmentRect(forFrame: frame).height - super.lastBaselineOffsetFromBottom }

    /// AppKit arranges the slider's parts again at each change of a property. A
    /// slider that is in no window yet is arranged once, when it is laid out.
    override func updateCell(_ cell: NSCell) {
        if window == nil { needsLayout = true } else { super.updateCell(cell) }
    }

    private var press: NSEvent?
    /// What the value belongs to. A drag that began with another one counts for
    /// nothing from here on.
    var valueOf = "" {
        didSet { if valueOf != oldValue { dragEnded = press != nil } }
    }
    private(set) var dragEnded = false
    /// The app's text for the value. It can change less often than the value, and
    /// VoiceOver then hears of it only when it does.
    var spoken = "" {
        didSet { if spoken != oldValue, window != nil { NSAccessibility.post(element: self, notification: .valueChanged) } }
    }
    var isTracking: Bool { press != nil && !dragEnded }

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
    // A mark can lie between two whole numbers, and VoiceOver hears the one that the app gets.
    override func accessibilityValue() -> Any? { NSNumber(value: (target as? SliderKind)?.whole(self) ?? 0) }
    override func accessibilityValueDescription() -> String? { spoken.isEmpty ? nil : spoken }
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

    func trackingPress(_ event: NSEvent, perform: () throws -> Void) rethrows {
        let previous = (press, dragEnded)
        (press, dragEnded) = (event, false)
        defer { (press, dragEnded) = previous }
        try perform()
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
        case "label", "spoken", "value-of": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let slider = n.view as? InputSlider else { return false }
        switch name {
        case "range":
            let bounds = Host.range(n)
            let min = Double(bounds.lowerBound)
            let max = Double(bounds.upperBound)
            let dragged = slider.doubleValue
            // Keep the native range valid even between the two writes.
            if min > slider.maxValue { slider.maxValue = max }
            slider.minValue = min
            if slider.maxValue != max { slider.maxValue = max }
            if slider.isTracking { slider.doubleValue = Swift.min(Swift.max(dragged, min), max) }
            else { host.applyAttr(n, "value", n.attrs["value"]) }
        case "ticks":
            let ticks = Host.sliderTicks(n)
            slider.numberOfTickMarks = Int(ticks.map { $0.last + 1 } ?? 0)
            slider.allowsTickMarkValuesOnly = ticks?.stops == true
            // A value between two marks shows at the nearest one.
            host.applyAttr(n, "value", n.attrs["value"])
        case "spoken": slider.spoken = value ?? ""
        case "value-of":
            slider.valueOf = value ?? ""
            if slider.dragEnded { host.applyAttr(n, "value", n.attrs["value"]) }
        case "value":
            if slider.isTracking { break }
            let bounds = Host.range(n)
            let wanted = Host.sliderValue(host.shown(n, "value"), in: bounds)
            let number = WholeControlValue(min: bounds.lowerBound, max: bounds.upperBound, value: wanted)
            let v = Double(Host.sliderTicks(n).map { $0.stops ? number.atMark(of: $0.last) : wanted } ?? wanted)
            let before = slider.doubleValue
            // The marks can have moved under a value that stays.
            if before != v || slider.allowsTickMarkValuesOnly {
                slider.doubleValue = v
                if slider.doubleValue != before, slider.spoken.isEmpty, slider.window != nil { NSAccessibility.post(element: slider, notification: .valueChanged) }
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

    /// The value is meant for what the slider was about when the person set it.
    @objc func slid(_ sender: InputSlider) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)] else { return }
        if !sender.dragEnded, let value = Host.sliderNativeValue(sender, n) {
            let valueOf = sender.valueOf
            host.dispatch("input", at: n, edit: host.turnQueue.edit(n, "value") { [unowned n] _ in
                (n.attrs["value-of"] ?? "") == valueOf ? String(value) : nil
            })
        }
        show(sender)
    }

    /// A step goes from the value that the app has at its turn. At a limit there
    /// is none, unless steps wait that the app can refuse.
    func step(_ slider: NSSlider, up: Bool) -> Bool {
        guard let host, let n = host.byView[ObjectIdentifier(slider)] else { return false }
        guard host.waits(n) || Host.sliderStep(n, from: n.attrs["value"], up: up) != nil else { return false }
        let valueOf = n.attrs["value-of"]
        host.edit(n, "value", event: "input") { [unowned n] in
            n.attrs["value-of"] == valueOf ? Host.sliderStep(n, from: $0, up: up) : nil
        }
        return true
    }

    /// The number that the app gets for the place of the thumb.
    func whole(_ slider: NSSlider) -> Int64? {
        host?.byView[ObjectIdentifier(slider)].flatMap { Host.sliderNativeValue(slider, $0) }
    }

    /// The app decides about the value. The thumb stays where the person drags it
    /// until the drag ends.
    func show(_ slider: NSSlider) {
        guard let host, let n = host.byView[ObjectIdentifier(slider)], (slider as? InputSlider)?.isTracking != true else { return }
        host.show(n, "value")
    }
}

extension Host {
    static func sliderValue(_ word: String?, in bounds: ClosedRange<Int64>) -> Int64 {
        let value = word.flatMap { Int64($0) } ?? 0
        return min(max(value, bounds.lowerBound), bounds.upperBound)
    }

    /// The number of the last mark, counted from 0, and whether the thumb stops only at marks.
    static func sliderTicks(_ n: Node) -> (last: UInt64, stops: Bool)? {
        guard let word = n.attrs["ticks"], word != "none" else { return nil }
        let parts = word.split(separator: " ")
        guard parts.count == 2, parts[0] == "marks" || parts[0] == "stops", let count = UInt32(parts[1]), count > 1 else {
            fatal("ui-slider: \(quote(word)) says no marks")
        }
        return (UInt64(count) - 1, parts[0] == "stops")
    }

    /// The value after a step of a twentieth of the range, as AppKit has it, but of
    /// one or more, or to the next mark if the thumb stops at them. Nil if the slider
    /// stays where it is.
    static func sliderStep(_ n: Node, from word: String?, up: Bool) -> String? {
        let bounds = range(n)
        let number = WholeControlValue(min: bounds.lowerBound, max: bounds.upperBound, value: sliderValue(word, in: bounds))
        let next = if let ticks = sliderTicks(n), ticks.stops { number.movedToMark(up: up, of: ticks.last) }
            else { number.moved(up: up, step: Int64(number.span / 20 + (number.span % 20 >= 10 ? 1 : 0))) }
        return next == number.value ? nil : String(next)
    }

    /// Recover the exact engine value when it still agrees with the thumb.
    /// A native drag can move the thumb ahead of the last engine value.
    static func sliderDisplayedEngineValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let controlled = sliderValue(n.attrs["value"], in: range(n))
        return Double(controlled) == slider.doubleValue ? controlled : nil
    }

    static func sliderDisplayedValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        sliderDisplayedEngineValue(slider, n) ?? sliderNativeValue(slider, n)
    }

    fileprivate static func sliderNativeValue(_ slider: NSSlider, _ n: Node) -> Int64? {
        let value = slider.doubleValue
        guard value.isFinite else { return nil }
        let bounds = range(n)
        let lower = slider.minValue
        let upper = slider.maxValue
        if lower == upper { return sliderValue(n.attrs["value"], in: bounds) }
        // Keep the exact wire endpoints even when Double cannot represent them.
        if value <= lower { return bounds.lowerBound }
        if value >= upper { return bounds.upperBound }
        let rounded = value.rounded()
        let integer = Int64(exactly: rounded) ?? (rounded < 0 ? Int64.min : Int64.max)
        let number = WholeControlValue(min: bounds.lowerBound, max: bounds.upperBound, value: integer)
        if let ticks = sliderTicks(n), ticks.stops { return number.atMark(of: ticks.last) }
        return number.value
    }
}
