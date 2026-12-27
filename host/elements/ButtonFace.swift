import AppKit
import HostCore

/// What the app draws in place of AppKit's bezel, with the title and the symbol in
/// one colour. Its size, its press, its keys and its focus stay AppKit's.
struct ButtonFace {
    struct Look {
        var fill: Fill
        var border: Stroke
        var color: NSColor

        /// The look in a window that is behind another one. AppKit takes the accent colour out of its
        /// controls there, so a strong colour turns into a grey on which the title can be read as well.
        var behind: Look {
            guard fill.colors.contains(where: ButtonFace.isStrong) else { return self }
            var look = self
            switch fill {
            case let .color(fill): look.fill = .color(ButtonFace.grey(fill, under: color))
            case let .gradient(colors, direction): look.fill = .gradient(colors.map { ButtonFace.grey($0, under: color) }, direction)
            }
            return look
        }
    }

    enum Fill {
        case color(NSColor)
        case gradient([NSColor], GradientDirection)

        var colors: [NSColor] {
            switch self {
            case let .color(color): [color]
            case let .gradient(colors, _): colors
            }
        }
    }

    var look: Look
    /// How it looks while it is held, or nil for the same look with a shade over it.
    var pressed: Look?
    var radius: Double

    /// `face;RADIUS;FILL;BORDER;COLOUR`, and `;FILL;BORDER;COLOUR` for the look while it is held.
    @MainActor
    init(_ word: String) {
        let parts = word.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5 || parts.count == 8, let radius = UInt32(parts[1]) else {
            fatal("bezel \(word) is not face;RADIUS;FILL;BORDER;COLOUR, with FILL;BORDER;COLOUR for the look while it is held")
        }
        func look(_ first: Int) -> Look {
            let fill: Fill
            switch Host.backing(parts[first]) {
            case nil: fill = .color(Host.color(parts[first]))
            case let .gradient(colors, direction): fill = .gradient(colors, direction)
            case .material: fatal("a button can't be filled with \(parts[first])")
            }
            return Look(fill: fill, border: Host.stroke(parts[first + 1]), color: Host.color(parts[first + 2]))
        }
        self.radius = Double(radius)
        self.look = look(2)
        pressed = parts.count == 8 ? look(5) : nil
    }

    init(look: Look, pressed: Look?, radius: Double) {
        self.look = look
        self.pressed = pressed
        self.radius = radius
    }

    /// The part that stays visible of a button that can't be used.
    static let disabledOpacity = 0.45

    @MainActor
    func color(for cell: NSButtonCell) -> NSColor {
        let color = cell.isHighlighted ? (pressed ?? look).color : look.color
        return cell.isEnabled ? color : color.withAlphaComponent(color.alphaComponent * Self.disabledOpacity)
    }

    /// The outline of the face, whose line lies inside it as that of a box does.
    @MainActor
    func outline(in rect: NSRect, _ border: Stroke) -> NSBezierPath { Self.round(rect, corner(border)) }

    private func corner(_ border: Stroke) -> Double {
        switch border {
        case .none, .sides: return radius
        case let .solid(_, width), let .dashed(_, width): return radius > 0 ? radius + width / 2 : 0
        }
    }

    /// A radius that is too large makes a capsule.
    @MainActor
    private static func round(_ rect: NSRect, _ radius: Double) -> NSBezierPath {
        let radius = Surface.fitting(radius, in: rect)
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    @MainActor
    func draw(in rect: NSRect, _ cell: NSButtonCell, _ view: NSView) {
        guard let context = NSGraphicsContext.current?.cgContext, rect.width > 0, rect.height > 0 else { return }
        let held = cell.isHighlighted, own = held ? pressed ?? look : look
        let look = Self.isBehind(view) ? own.behind : own
        let mirrored = view.userInterfaceLayoutDirection == .rightToLeft
        context.saveGState()
        defer { context.restoreGState() }
        if !cell.isEnabled { context.setAlpha(Self.disabledOpacity) }
        // One picture, so that the parts of a faded face don't show through each other.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        context.saveGState()
        let outline = outline(in: rect, look.border)
        outline.addClip()
        switch look.fill {
        case let .color(color):
            color.setFill()
            outline.fill()
        case let .gradient(colors, direction): Self.gradient(colors, direction, rect, context, mirrored: mirrored, flipped: view.isFlipped)
        }
        if case let .sides(colors, widths) = look.border {
            for (color, path) in colors.shapes(widths, in: rect, mirrored: mirrored, flipped: view.isFlipped) {
                color.setFill()
                path.fill()
            }
        }
        if held, pressed == nil {
            Self.shade(over: look, in: view.effectiveAppearance).setFill()
            outline.fill()
        }
        context.restoreGState()
        var line = look.border
        // A button without a line gets one with increased contrast, as those of AppKit do.
        if case .none = line, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { line = .solid(look.color, 1) }
        let width: Double
        switch line {
        case .none, .sides: return
        case let .solid(color, points): (width, _) = (points, color.setStroke())
        case let .dashed(color, points): (width, _) = (points, color.setStroke())
        }
        let path = Self.round(rect.insetBy(dx: width / 2, dy: width / 2), max(0, corner(line) - width / 2))
        path.lineWidth = width
        if case .dashed = line { path.setLineDash([6, 4], count: 2, phase: 0) }
        path.stroke()
    }

    /// Whether the window of a button is behind another one. A window with a sheet or a popover is not.
    @MainActor
    static func isBehind(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        return !window.isKeyWindow && !window.isMainWindow
    }

    /// Dark in a light window and light in a dark one, as AppKit shades its own buttons,
    /// or the other way where the title could no longer be read.
    static func shade(over look: Look, in appearance: NSAppearance) -> NSColor {
        let black = NSColor.black.withAlphaComponent(0.14), white = NSColor.white.withAlphaComponent(0.18)
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let (usual, other) = isDark ? (white, black) : (black, white)
        let readable = least(look, under: usual)
        return readable < 3 && least(look, under: other) > readable ? other : usual
    }

    /// The least contrast of the title to the colours of the fill under a shade.
    static func least(_ look: Look, under shade: NSColor) -> Double {
        let title = luminance(look.color)
        return look.fill.colors.map { color in
            let ground = luminance(color.usingColorSpace(.sRGB)?.blended(withFraction: shade.alphaComponent, of: shade.withAlphaComponent(1)) ?? color)
            return (max(title, ground) + 0.05) / (min(title, ground) + 0.05)
        }.min() ?? 21
    }

    /// Whether a colour stands out as the accent colour does. A pastel or a dark shade of one does not.
    static func isStrong(_ color: NSColor) -> Bool {
        guard let color = color.usingColorSpace(.sRGB) else { return false }
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        return ((parts.max() ?? 0) - (parts.min() ?? 0)) * color.alphaComponent > 0.35
    }

    /// The grey as light as `color`, or a lighter one under a light title that has contrast to spare.
    static func grey(_ color: NSColor, under title: NSColor) -> NSColor {
        let light = max(luminance(color), (luminance(title) + 0.05) / 4.6 - 0.05)
        let part = luminance(title) > luminance(color) ? light : luminance(color)
        let shown = part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
        return NSColor(srgbRed: shown, green: shown, blue: shown, alpha: color.usingColorSpace(.sRGB)?.alphaComponent ?? 1)
    }

    /// The relative luminance of a colour, by WCAG 2.
    static func luminance(_ color: NSColor) -> Double {
        guard let color = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    private static func gradient(_ colors: [NSColor], _ direction: GradientDirection, _ rect: NSRect, _ context: CGContext, mirrored: Bool, flipped: Bool) {
        guard let first = colors.first,
              let gradient = CGGradient(colorsSpace: nil, colors: (colors.count == 1 ? [first, first] : colors).map(\.cgColor) as CFArray, locations: nil) else { return }
        let (start, end) = direction.ends(mirrored: mirrored)
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + (flipped ? 1 - point.y : point.y) * rect.height) }
        context.drawLinearGradient(gradient, start: place(start), end: place(end), options: [])
    }

    static func title(_ title: NSAttributedString, _ color: NSColor) -> NSAttributedString {
        guard title.length > 0 else { return title }
        return NSAttributedString(string: title.string, attributes: title.attributes(at: 0, effectiveRange: nil).merging([.foregroundColor: color]) { $1 })
    }

    /// A template has only a shape, which takes the colour.
    static func image(_ image: NSImage, _ color: NSColor) -> NSImage {
        guard image.isTemplate else { return image }
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setBlendMode(.sourceIn)
            context.setFillColor(color.cgColor)
            context.fill(rect)
            return true
        }
    }
}

@MainActor
private protocol FacedCell: NSButtonCell {
    var face: ButtonFace? { get set }
    var watch: FaceWatch? { get set }
}

/// Draws a face again when its window goes behind another one or comes back.
@MainActor
private final class FaceWatch: NSObject {
    private weak var button: NSButton?

    init(_ button: NSButton) {
        self.button = button
        super.init()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowMoved(_:)), name: name, object: nil)
        }
    }

    @objc private func windowMoved(_ note: Notification) {
        guard let button, let window = button.window, note.object as? NSWindow === window else { return }
        button.needsDisplay = true
    }
}

extension NSButton {
    /// Draws `face`, or AppKit's bezel again without one. The first face gives the button
    /// another cell, because AppKit asks the cell for the bezel, and the cell holds most
    /// of what the app has said of the button. At its first layout a button decides whether
    /// the cell draws the bezel. A face arrives before that, in the batch that makes the button.
    func show(_ face: ButtonFace?) {
        if let cell = cell as? any FacedCell {
            cell.face = face
            return needsDisplay = true
        }
        guard let face, let old = cell as? NSButtonCell else { return }
        let new: any FacedCell
        if let popup = old as? NSPopUpButtonCell {
            let cell = FacePopupCell(textCell: "", pullsDown: popup.pullsDown), chosen = popup.indexOfSelectedItem
            cell.menu = popup.menu
            cell.autoenablesItems = popup.autoenablesItems
            cell.selectItem(at: chosen)
            new = cell
        } else {
            new = FaceCell(textCell: old.title)
            new.setButtonType(.momentaryPushIn)
            new.image = old.image
            new.keyEquivalent = old.keyEquivalent
            new.keyEquivalentModifierMask = old.keyEquivalentModifierMask
        }
        new.bezelStyle = .push
        new.isBordered = true
        new.face = face
        new.watch = FaceWatch(self)
        replace(old, with: new)
    }

    /// Gives the button another cell, which keeps what the app has said of the button.
    func replace(_ old: NSButtonCell, with new: NSButtonCell) {
        let refuses = refusesFirstResponder, isDestructive = hasDestructiveAction
        new.imagePosition = old.imagePosition
        new.controlSize = old.controlSize
        new.font = old.font
        new.isEnabled = old.isEnabled
        new.lineBreakMode = old.lineBreakMode
        new.target = old.target
        new.action = old.action
        new.setAccessibilityLabel(old.accessibilityLabel())
        cell = new
        refusesFirstResponder = refuses
        hasDestructiveAction = isDestructive
    }
}

/// AppKit's cell with another bezel: AppKit still lays out the title and the symbol.
final class FaceCell: NSButtonCell, FacedCell {
    var face: ButtonFace?
    fileprivate var watch: FaceWatch?

    override func drawBezel(withFrame frame: NSRect, in view: NSView) {
        guard let face else { return super.drawBezel(withFrame: frame, in: view) }
        face.draw(in: Self.place(frame, view), self, view)
    }

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in view: NSView) -> NSRect {
        super.drawTitle(face.map { ButtonFace.title(title, $0.color(for: self)) } ?? title, withFrame: frame, in: view)
    }

    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        guard let face, image.isTemplate else { return super.drawImage(image, withFrame: frame, in: view) }
        ButtonFace.image(image, face.color(for: self)).draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func drawFocusRingMask(withFrame frame: NSRect, in view: NSView) {
        guard let face else { return super.drawFocusRingMask(withFrame: frame, in: view) }
        face.outline(in: Self.place(frame, view), face.look.border).fill()
    }

    override func focusRingMaskBounds(forFrame frame: NSRect, in view: NSView) -> NSRect {
        face == nil ? super.focusRingMaskBounds(forFrame: frame, in: view) : Self.place(frame, view)
    }

    /// A bezel can be smaller than the frame of its button, which has room for a shadow.
    static func place(_ frame: NSRect, _ view: NSView) -> NSRect { view.alignmentRect(forFrame: frame) }
}

/// The same for a button that opens a menu, whose arrows belong to AppKit's bezel.
final class FacePopupCell: NSPopUpButtonCell, FacedCell {
    var face: ButtonFace?
    fileprivate var watch: FaceWatch?

    override func drawBorderAndBackground(withFrame frame: NSRect, in view: NSView) {
        guard let face else { return super.drawBorderAndBackground(withFrame: frame, in: view) }
        let place = FaceCell.place(frame, view)
        face.draw(in: place, self, view)
        let points: CGFloat = switch controlSize {
        case .mini: 7
        case .small: 8
        default: 10
        }
        guard let arrows = NSImage(systemSymbolName: pullsDown ? "chevron.down" : "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: points, weight: .semibold)) else { return }
        let size = arrows.size, inset = place.height / 2 + 2
        let x = view.userInterfaceLayoutDirection == .rightToLeft ? place.minX + inset - size.width / 2 : place.maxX - inset - size.width / 2
        ButtonFace.image(arrows, face.color(for: self)).draw(in: NSRect(x: x, y: place.midY - size.height / 2, width: size.width, height: size.height),
                                                             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in view: NSView) -> NSRect {
        super.drawTitle(face.map { ButtonFace.title(title, $0.color(for: self)) } ?? title, withFrame: frame, in: view)
    }

    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in view: NSView) {
        guard let face, image.isTemplate else { return super.drawImage(image, withFrame: frame, in: view) }
        ButtonFace.image(image, face.color(for: self)).draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func drawFocusRingMask(withFrame frame: NSRect, in view: NSView) {
        guard let face else { return super.drawFocusRingMask(withFrame: frame, in: view) }
        face.outline(in: FaceCell.place(frame, view), face.look.border).fill()
    }

    override func focusRingMaskBounds(forFrame frame: NSRect, in view: NSView) -> NSRect {
        face == nil ? super.focusRingMaskBounds(forFrame: frame, in: view) : FaceCell.place(frame, view)
    }
}
