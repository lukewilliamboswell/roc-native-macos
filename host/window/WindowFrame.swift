import AppKit
import HostCore

/// Content sizes are independent of the title bar and the window's position.
struct WindowFrame {
    static let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    let minimum: NSSize
    let maximum: NSSize

    init(fit: NSSize, minimum: NSSize, maximum: NSSize, room: NSSize) {
        func limits(_ fit: CGFloat, _ minSize: CGFloat, _ maxSize: CGFloat, _ room: CGFloat) -> (CGFloat, CGFloat) {
            let lower = min(room, max(1, min(fit, maxSize), minSize))
            return (lower, min(room, max(lower, maxSize)))
        }
        let (minWidth, maxWidth) = limits(fit.width, minimum.width, maximum.width, room.width)
        let (minHeight, maxHeight) = limits(fit.height, minimum.height, maximum.height, room.height)
        self.minimum = NSSize(width: minWidth, height: minHeight)
        self.maximum = NSSize(width: maxWidth, height: maxHeight)
    }

    func clamp(_ size: NSSize) -> NSSize {
        NSSize(width: min(maximum.width, max(minimum.width, size.width)),
               height: min(maximum.height, max(minimum.height, size.height)))
    }

    func sync(fit: NSSize, current: NSSize, opening: NSSize?, keepCurrent: Bool) -> NSSize {
        if let opening { return clamp(opening) }
        if keepCurrent {
            return clamp(NSSize(width: max(fit.width, current.width), height: max(fit.height, current.height)))
        }
        return clamp(fit)
    }

    /// The first four fields of AppKit's descriptor are the original frame,
    /// in screen coordinates. Driven runs clamp that frame to a virtual screen.
    static func savedRect(_ descriptor: String) -> NSRect? {
        let fields = descriptor.split(whereSeparator: \.isWhitespace)
        guard fields.count == 8, fields.allSatisfy({ Int32($0) != nil }),
              let x = Int32(fields[0]), let y = Int32(fields[1]),
              let width = Int32(fields[2]), let height = Int32(fields[3]),
              width > 0, height > 0 else { return nil }
        return NSRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height))
    }

    static func nearestScreen(to point: NSPoint, frames: [NSRect]) -> Int? {
        func distance(_ frame: NSRect) -> CGFloat {
            let dx = max(0, frame.minX - point.x, point.x - frame.maxX)
            let dy = max(0, frame.minY - point.y, point.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    static func clampTopLeft(_ point: NSPoint, frame: NSSize, visible: NSRect) -> NSPoint {
        NSPoint(x: max(visible.minX, min(point.x, visible.maxX - frame.width)),
                y: min(visible.maxY, max(point.y, visible.minY + frame.height)))
    }
}

enum WindowState: String {
    case normal, minimized, zoomed
    case fullScreen = "full-screen"
}

/// AppKit's standard frame can equal a content-fit window's resting frame.
/// Track presentation independently from NSWindow.isZoomed.
@MainActor
struct WindowPresentation {
    var minimized = false
    var zoomed = false
    var fullScreen = false
    var fullScreenTransitionInFlight = false
    private(set) var startupApplied = false
    private(set) var lastReportedState: WindowState?

    var state: WindowState {
        if minimized { return .minimized }
        if fullScreen { return .fullScreen }
        return zoomed ? .zoomed : .normal
    }

    var canFit: Bool { state == .normal && !fullScreenTransitionInFlight }

    mutating func takeStartup(_ requested: WindowState) -> WindowState? {
        guard !startupApplied else { return nil }
        startupApplied = true
        return requested
    }

    mutating func zoom(canZoom: Bool) {
        if canZoom || zoomed { zoomed.toggle() }
    }

    mutating func resize(inLiveResize: Bool) {
        if inLiveResize { zoomed = false }
    }

    mutating func finishFullScreen(_ entered: Bool) {
        fullScreen = entered
        fullScreenTransitionInFlight = false
    }

    mutating func takeReport() -> WindowState? {
        let next = state
        guard startupApplied, !fullScreenTransitionInFlight, next != lastReportedState else { return nil }
        lastReportedState = next
        return next
    }

    mutating func resetReport() { lastReportedState = nil }
}

/// The root element has no view. Its attributes configure the NSWindow.
struct WindowDeclaration {
    enum Position {
        case system, centered, at(NSPoint)
    }

    let title: String
    let subtitle: String
    let minimum: NSSize
    let maximum: NSSize
    let position: Position
    let size: NSSize?
    let resizable: Bool
    let state: WindowState
    let hidden: Bool
    let appearance: WindowAppearance

    @MainActor
    init(_ attrs: [String: String]) {
        let title = attrs["window-title"] ?? "app"
        let literalPrefix = "text:".utf8
        if title == "app" {
            self.title = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? ProcessInfo.processInfo.processName
        } else if title.utf8.starts(with: literalPrefix) {
            self.title = String(decoding: title.utf8.dropFirst(literalPrefix.count), as: UTF8.self)
        } else {
            fatal("ui-window: invalid window-title \(Host.quote(title))")
        }
        subtitle = attrs["subtitle"] ?? ""
        minimum = Self.bounds("min-size", attrs, open: 0)
        maximum = Self.bounds("max-size", attrs, open: CGFloat.greatestFiniteMagnitude)
        let position = attrs["startup-position"] ?? "system"
        switch position {
        case "system": self.position = .system
        case "centered": self.position = .centered
        default:
            let axes = position.split(separator: ",", omittingEmptySubsequences: false)
            guard axes.count == 2, Self.decimal(axes[0], signed: true), Self.decimal(axes[1], signed: true),
                  let x = Int32(axes[0]), let y = Int32(axes[1]) else {
                fatal("ui-window: invalid startup-position \(Host.quote(position))")
            }
            self.position = .at(NSPoint(x: CGFloat(x), y: CGFloat(y)))
        }
        let size = attrs["startup-size"] ?? "fit"
        if size == "fit" {
            self.size = nil
        } else {
            let axes = size.split(separator: ",", omittingEmptySubsequences: false)
            guard axes.count == 2, let width = Self.points(axes[0]), let height = Self.points(axes[1]) else {
                fatal("ui-window: invalid startup-size \(Host.quote(size))")
            }
            self.size = NSSize(width: width, height: height)
        }
        switch attrs["resizing"] ?? "resizable" {
        case "resizable": resizable = true
        case "fixed": resizable = false
        case let word: fatal("ui-window: invalid resizing \(Host.quote(word))")
        }
        switch attrs["visibility"] ?? "visible" {
        case "visible": hidden = false
        case "hidden": hidden = true
        case let word: fatal("ui-window: invalid visibility \(Host.quote(word))")
        }
        let word = attrs["startup-state"] ?? "normal"
        guard let state = WindowState(rawValue: word) else {
            fatal("ui-window: invalid startup-state \(Host.quote(word))")
        }
        self.state = state
        appearance = WindowAppearance(attrs)
    }

    @MainActor
    private static func bounds(_ name: String, _ attrs: [String: String], open: CGFloat) -> NSSize {
        let word = attrs[name] ?? "unbounded"
        if word == "unbounded" { return NSSize(width: open, height: open) }
        let axes = word.split(separator: ",", omittingEmptySubsequences: false)
        func bound(_ axis: Substring) -> CGFloat? { axis == "unconstrained" ? open : points(axis) }
        guard axes.count == 2, let width = bound(axes[0]), let height = bound(axes[1]) else {
            fatal("ui-window: invalid \(name) \(Host.quote(word))")
        }
        return NSSize(width: width, height: height)
    }

    private static func points(_ word: Substring) -> CGFloat? {
        guard decimal(word, signed: false), let value = UInt32(word) else { return nil }
        return max(1, CGFloat(value))
    }

    private static func decimal(_ word: Substring, signed: Bool) -> Bool {
        let digits = signed && word.hasPrefix("-") ? word.dropFirst() : word
        return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
    }
}
