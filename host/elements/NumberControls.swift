// Integer values belong to the engine. AppKit draws the controls and
// supplies pointer input, but cannot represent every Int64 as a Double.
import AppKit
import HostCore

struct WholeControlValue {
    let bounds: ClosedRange<Int64>
    let value: Int64

    init(min: Int64 = 0, max: Int64 = 100, value: Int64 = 0) {
        bounds = min...Swift.max(min, max)
        self.value = Swift.min(Swift.max(value, bounds.lowerBound), bounds.upperBound)
    }

    func clamped(_ number: Int64) -> Int64 {
        min(max(number, bounds.lowerBound), bounds.upperBound)
    }

    func moved(up: Bool, step: Int64 = 1, wraps: Bool = false) -> Int64 {
        let amount = max(1, step)
        let (next, overflow) = up ? value.addingReportingOverflow(amount) : value.subtractingReportingOverflow(amount)
        if !overflow && bounds.contains(next) { return next }
        return up == wraps ? bounds.lowerBound : bounds.upperBound
    }

    func rounded(_ native: Double) -> Int64 {
        guard native.isFinite else { return value }
        let min = Double(bounds.lowerBound)
        let max = Double(bounds.upperBound)
        if min == max { return value }
        if native <= min { return bounds.lowerBound }
        if native >= max { return bounds.upperBound }
        let rounded = native.rounded()
        return clamped(Int64(exactly: rounded) ?? (rounded < 0 ? Int64.min : Int64.max))
    }

    /// The value of the mark that is nearest. `last` is the number of the mark at the
    /// upper end, counted from 0, and fits in 32 bits.
    func atMark(of last: UInt64) -> Int64 {
        let here = offset(of: value), above = firstMark(atLeast: here, of: last)
        guard above > 0 else { return at(offset: markOffset(0, of: last)) }
        let (low, high) = (markOffset(above - 1, of: last), markOffset(above, of: last))
        return at(offset: here - low < high - here ? low : high)
    }

    /// The value of the mark after the one where the value shows, or that one at an end.
    func movedToMark(up: Bool, of last: UInt64) -> Int64 {
        let shown = atMark(of: last), here = offset(of: shown)
        if here == (up ? span : 0) { return shown }
        if up { return at(offset: markOffset(firstMark(atLeast: here + 1, of: last), of: last)) }
        return at(offset: markOffset(firstMark(atLeast: here, of: last) - 1, of: last))
    }

    /// How far a mark is from the lower end, as a whole number. The two parts of the
    /// product each fit in 64 bits.
    private func markOffset(_ index: UInt64, of last: UInt64) -> UInt64 {
        let rest = span % last * index
        return span / last * index + rest / last + (rest % last >= last - rest % last ? 1 : 0)
    }

    private func firstMark(atLeast offset: UInt64, of last: UInt64) -> UInt64 {
        var low: UInt64 = 0, high = last
        while low < high {
            let middle = (low + high) / 2
            if markOffset(middle, of: last) < offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    var span: UInt64 { offset(of: bounds.upperBound) }

    func offset(of number: Int64) -> UInt64 {
        UInt64(bitPattern: number) &- UInt64(bitPattern: bounds.lowerBound)
    }

    func at(offset: UInt64) -> Int64 {
        Int64(bitPattern: UInt64(bitPattern: bounds.lowerBound) &+ offset)
    }
}

@MainActor
private func arrowDirection(_ event: NSEvent) -> Bool? {
    let modifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
    guard event.modifierFlags.intersection(modifiers).isEmpty else { return nil }
    switch Host.keyName(event) {
    case "ArrowUp", "ArrowRight": return true
    case "ArrowDown", "ArrowLeft": return false
    default: return nil
    }
}

private struct NumberPress {
    let event: NSEvent
    var interrupted = false
}

@MainActor
final class InputStepper: NSStepper {
    private(set) var number = WholeControlValue()
    private(set) var step: Int64 = 1
    private(set) var wraps = false
    /// Whether steps wait. The app can refuse them, so a number at its limit
    /// says nothing yet about the next step.
    private var waits = false
    private var press: NumberPress?

    override var acceptsFirstResponder: Bool { isEnabled }
    private var acceptsCallback: Bool { !isHiddenOrHasHiddenAncestor && press?.interrupted != true }
    var acceptsValueInput: Bool { isEnabled && acceptsCallback }

    func apply(_ number: WholeControlValue, step: Int64, wraps: Bool, waits: Bool) {
        let previous = self.number.value
        self.number = number
        self.step = max(1, step)
        self.wraps = wraps
        self.waits = waits
        // The native cell tracks directions on either side of zero.
        // A stopped arrow has nowhere to move, even in AppKit.
        doubleValue = 0
        minValue = !waits && number.moved(up: false, step: step, wraps: wraps) == number.value ? 0 : -1
        maxValue = !waits && number.moved(up: true, step: step, wraps: wraps) == number.value ? 0 : 1
        increment = 1
        valueWraps = false
        if previous != number.value, window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsValueInput else { return }
        let previous = press
        press = NumberPress(event: event)
        defer {
            if press?.interrupted == true { doubleValue = 0 }
            press = previous
        }
        super.mouseDown(with: event)
    }

    override func viewDidHide() {
        super.viewDidHide()
        press?.interrupted = true
        doubleValue = 0
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard acceptsCallback else { doubleValue = 0; return false }
        return sendTrackedAction(press?.event, continuous: true) { super.sendAction(action, to: target) }
    }

    override func keyDown(with event: NSEvent) {
        if let up = arrowDirection(event) {
            _ = sendStep(up: up)
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityValue() -> Any? { NSNumber(value: number.value) }
    override func accessibilityMinValue() -> Any? { NSNumber(value: number.bounds.lowerBound) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: number.bounds.upperBound) }
    override func setAccessibilityValue(_ value: Any?) {
        if acceptsValueInput { super.setAccessibilityValue(value) }
    }
    override func accessibilityPerformIncrement() -> Bool { sendStep(up: true) }
    override func accessibilityPerformDecrement() -> Bool { sendStep(up: false) }

    private func sendStep(up: Bool) -> Bool {
        guard acceptsValueInput, waits || number.moved(up: up, step: step, wraps: wraps) != number.value else { return false }
        doubleValue = up ? 1 : -1
        return sendAction(action, to: target)
    }
}

@MainActor
final class InputLevelIndicator: NSLevelIndicator {
    private(set) var number = WholeControlValue()
    private var press: NumberPress?

    override var acceptsFirstResponder: Bool { isEditable && isEnabled }
    private var acceptsCallback: Bool { !isHiddenOrHasHiddenAncestor && press?.interrupted != true }
    var acceptsValueInput: Bool { isEditable && isEnabled && acceptsCallback }

    // Native ranges can use offsets from the lower endpoint.
    private var offsetMaximum: Double?

    func apply(_ number: WholeControlValue, style: NSLevelIndicator.Style, warning: Int64?, critical: Int64?) {
        let previous = self.number.value
        self.number = number
        let segmented = style == .rating || style == .discreteCapacity
        let exactLimit: Int64 = 1 << 53
        let needsOffset = number.span > 0 && number.span <= UInt64(exactLimit)
            && (number.bounds.lowerBound < -exactLimit || number.bounds.upperBound > exactLimit)
        // AppKit draws one star or segment per unit. A bounded offset scale
        // also keeps narrow ranges near either Int64 limit distinguishable.
        offsetMaximum = if segmented { Double(min(number.span, 100)) }
            else if needsOffset { Double(number.span) }
            else { nil }
        let min = offsetMaximum == nil ? Double(number.bounds.lowerBound) : 0
        let max = offsetMaximum ?? Double(number.bounds.upperBound)
        // Before expanding an AppKit range, leave any style that would
        // try to allocate a glyph for every value in it.
        if !segmented, levelIndicatorStyle != style { levelIndicatorStyle = style }
        if min > maxValue { maxValue = max }
        minValue = min
        maxValue = max
        if segmented, levelIndicatorStyle != style { levelIndicatorStyle = style }
        warningValue = threshold(warning)
        criticalValue = threshold(critical)
        restoreValue()
        if previous != number.value, window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    private func display(_ value: Int64) -> Double {
        guard let offsetMaximum else { return Double(value) }
        let span = Double(number.span)
        let offset = Double(number.offset(of: value))
        if offsetMaximum == span { return offset }
        return offset / span * offsetMaximum
    }

    private func threshold(_ threshold: Int64?) -> Double {
        // Adding one at a large maximum can round back to the same number.
        let above = max(maxValue + 1, maxValue.nextUp)
        guard let threshold else { return above }
        guard number.bounds.contains(threshold) else {
            return threshold > number.bounds.upperBound ? above : minValue
        }
        let displayed = display(number.value)
        let limit = display(threshold)
        // Preserve the threshold comparison even when the two integers
        // round to the same native value.
        return number.value < threshold && displayed == limit ? displayed.nextUp : limit
    }

    func chosenValue() -> Int64 {
        guard let offsetMaximum else { return number.rounded(doubleValue) }
        let native = doubleValue
        guard offsetMaximum > 0 && native.isFinite else { return number.value }
        if native <= 0 { return number.bounds.lowerBound }
        if native >= offsetMaximum { return number.bounds.upperBound }
        let span = Double(number.span)
        let offset = offsetMaximum == span ? native : native / offsetMaximum * span
        return number.at(offset: min(UInt64(exactly: offset.rounded()) ?? number.span, number.span))
    }

    func restoreValue() {
        let displayed = display(number.value)
        if doubleValue != displayed { doubleValue = displayed }
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsValueInput else { return }
        let previous = press
        press = NumberPress(event: event)
        defer {
            if press?.interrupted == true { restoreValue() }
            press = previous
        }
        super.mouseDown(with: event)
    }

    override func viewDidHide() {
        super.viewDidHide()
        press?.interrupted = true
        restoreValue()
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard acceptsCallback else { restoreValue(); return false }
        return sendTrackedAction(press?.event, continuous: isContinuous) { super.sendAction(action, to: target) }
    }

    override func keyDown(with event: NSEvent) {
        if isEditable, let up = arrowDirection(event) {
            _ = sendStep(up: up)
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityValue() -> Any? { NSNumber(value: number.value) }
    override func accessibilityMinValue() -> Any? { NSNumber(value: number.bounds.lowerBound) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: number.bounds.upperBound) }
    override func setAccessibilityValue(_ value: Any?) {
        if acceptsValueInput { super.setAccessibilityValue(value) }
    }
    override func accessibilityPerformIncrement() -> Bool { sendStep(up: true) }
    override func accessibilityPerformDecrement() -> Bool { sendStep(up: false) }

    private func sendStep(up: Bool) -> Bool {
        (target as? LevelKind)?.host?.setLevel(self) { $0.moved(up: up) } ?? false
    }
}

extension Host {
    /// The control's limits, with what it shows.
    func wholeValue(_ node: Node) -> WholeControlValue { wholeValue(node, shown(node, "value")) }

    private func wholeValue(_ node: Node, _ value: String?) -> WholeControlValue {
        let range = Host.range(node)
        return WholeControlValue(min: range.lowerBound, max: range.upperBound, value: number(node, "value", value) ?? 0)
    }

    /// Both ends come in one word, so that a control never has a range that the
    /// app did not give.
    static func range(_ node: Node) -> ClosedRange<Int64> {
        guard let word = node.attrs["range"] else { return 0...100 }
        let ends = word.split(separator: " ").compactMap { Int64(String($0)) }
        guard ends.count == 2 else { fatal("\(node.name ?? "control") range \(quote(word)) must be two whole numbers") }
        return ends[0]...Swift.max(ends[0], ends[1])
    }

    private func numberAttr(_ node: Node, _ attr: String) -> Int64? { number(node, attr, node.attrs[attr]) }

    private func number(_ node: Node, _ attr: String, _ word: String?) -> Int64? {
        guard let word else { return nil }
        if (attr == "warning" || attr == "critical") && word == "none" { return nil }
        guard let value = Int64(word) else {
            fatal("\(node.name ?? "control") \(attr) \(Host.quote(word)) must be a whole number")
        }
        return value
    }

    private func stepSize(_ node: Node) -> (step: Int64, wraps: Bool) {
        let step = numberAttr(node, "step") ?? 1
        switch node.attrs["ends"] ?? "stops" {
        case "stops": return (step, false)
        case "wraps": return (step, true)
        case let word: fatal("stepper ends \(Host.quote(word)) must be stops or wraps")
        }
    }

    func applyStepper(_ stepper: InputStepper, _ node: Node) {
        let (step, wraps) = stepSize(node)
        stepper.apply(wholeValue(node), step: step, wraps: wraps, waits: waits(node))
    }

    /// The person took a step. A limit can stop that at its turn, and the stepper
    /// can be out of sight then, without a view.
    func step(_ node: Node, up: Bool) {
        setWhole(node) { [unowned self, unowned node] number in
            let (step, wraps) = stepSize(node)
            return number.moved(up: up, step: step, wraps: wraps)
        }
    }

    private func setWhole(_ node: Node, _ move: @escaping @MainActor (WholeControlValue) -> Int64) {
        edit(node, "value") { [unowned self, unowned node] value in
            let number = wholeValue(node, value), next = move(number)
            return next == number.value ? nil : String(next)
        }
    }

    func applyLevel(_ indicator: InputLevelIndicator, _ node: Node, attribute: String) {
        if attribute == "editable" {
            let editable = node.attrs["editable"] != nil
            if indicator.isEditable != editable {
                if editable { controlWindow(of: node).loopDirty = true }
                else { controlWindow(of: node).focusWillChange(in: indicator) }
                indicator.isEditable = editable
            }
        }
        let style: NSLevelIndicator.Style
        switch node.attrs["style"] ?? "continuous" {
        case "continuous": style = .continuousCapacity
        case "discrete": style = .discreteCapacity
        case "rating": style = .rating
        case "relevancy": style = .relevancy
        case let word: fatal("level style \(Host.quote(word)) must be continuous, discrete, rating or relevancy")
        }
        indicator.apply(wholeValue(node), style: style, warning: numberAttr(node, "warning"), critical: numberAttr(node, "critical"))
    }

    @discardableResult
    func setLevel(_ sender: InputLevelIndicator, _ move: @escaping @MainActor (WholeControlValue) -> Int64) -> Bool {
        sender.restoreValue()
        guard sender.acceptsValueInput, let node = byView[ObjectIdentifier(sender)] else { return false }
        if waits(node) || move(sender.number) != sender.number.value { setWhole(node, move) }
        return true
    }
}
