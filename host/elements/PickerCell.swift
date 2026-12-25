import AppKit

extension NSCell {
    /// Runs `drawing` and shows the whole of it as faint as a title that can't be used.
    static func faded(_ drawing: () -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return drawing() }
        context.saveGState()
        context.setAlpha(ButtonFace.disabledOpacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        drawing()
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// The cell of `CivilPicker`. In a calendar that can't be used AppKit fades only the name of the month, and in
/// a clock nothing. So it draws them like ones that can, and the cell fades the whole.
final class PickerCell: NSDatePickerCell {
    private var drawsEnabled = false

    override var isEnabled: Bool {
        get { drawsEnabled || super.isEnabled }
        set { super.isEnabled = newValue }
    }

    override func draw(withFrame frame: NSRect, in view: NSView) {
        guard !isEnabled, datePickerStyle == .clockAndCalendar else { return super.draw(withFrame: frame, in: view) }
        drawsEnabled = true
        defer { drawsEnabled = false }
        Self.faded { super.draw(withFrame: frame, in: view) }
    }
}
