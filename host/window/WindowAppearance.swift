import AppKit
import HostCore

extension Settings.Appearance {
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    func appearanceName(overriddenBy override: Self) -> NSAppearance.Name? {
        // Leave the window inheriting NSApp when the launch forces a look.
        override == .system ? appearanceName : nil
    }
}

enum WindowTitleBar: String {
    case standard, transparent
    case overContent = "over-content"

    func contentInset(_ contentHeight: CGFloat, layoutHeight: CGFloat) -> CGFloat {
        self == .transparent ? max(0, contentHeight - layoutHeight) : 0
    }
}

enum WindowMaterial: String {
    case underWindowBackground = "under-window-background"
    case windowBackground = "window-background"
    case contentBackground = "content-background"
    case underPageBackground = "under-page-background"
    case sidebar
    case headerView = "header-view"
    case titlebar, menu, popover, sheet
    case hudWindow = "hud-window"
    case fullScreenUI = "full-screen-ui"
    case toolTip = "tool-tip"
    case selection

    var native: NSVisualEffectView.Material {
        switch self {
        case .underWindowBackground: .underWindowBackground
        case .windowBackground: .windowBackground
        case .contentBackground: .contentBackground
        case .underPageBackground: .underPageBackground
        case .sidebar: .sidebar
        case .headerView: .headerView
        case .titlebar: .titlebar
        case .menu: .menu
        case .popover: .popover
        case .sheet: .sheet
        case .hudWindow: .hudWindow
        case .fullScreenUI: .fullScreenUI
        case .toolTip: .toolTip
        case .selection: .selection
        }
    }
}

struct WindowAppearance {
    var scheme: Settings.Appearance = .system
    var material: WindowMaterial?
    /// The word of the app's own colour behind everything in the window.
    var fill: String?
    var titleBar: WindowTitleBar = .standard

    init() {}

    @MainActor
    init(_ attrs: [String: String]) {
        let scheme = attrs["scheme"] ?? "system"
        guard let windowScheme = Settings.Appearance(rawValue: scheme) else {
            fatal("ui-window: invalid scheme \(Host.quote(scheme))")
        }
        self.scheme = windowScheme
        let background = attrs["background"] ?? "opaque"
        if background.hasPrefix("solid:") {
            fill = String(background.dropFirst("solid:".count))
        } else if background != "opaque" {
            guard let material = WindowMaterial(rawValue: background) else {
                fatal("ui-window: invalid background \(Host.quote(background))")
            }
            self.material = material
        }
        let titleBar = attrs["title-bar"] ?? "standard"
        guard let windowTitleBar = WindowTitleBar(rawValue: titleBar) else {
            fatal("ui-window: invalid title-bar \(Host.quote(titleBar))")
        }
        // A backdrop reaches the top, and the page stays below the title bar.
        let reachesTop = attrs["backdrop"] == "true" && windowTitleBar.rawValue == WindowTitleBar.standard.rawValue
        self.titleBar = reachesTop ? .transparent : windowTitleBar
    }
}

/// The colour behind everything in a window.
@MainActor
enum WindowFill {
    /// A window is opaque, so AppKit's usual colour is under one that lets some through.
    static func color(_ word: String?) -> NSColor {
        guard let word else { return .windowBackgroundColor }
        let color = Host.color(word)
        guard [NSAppearance.Name.aqua, .darkAqua].contains(where: { opacity(of: color, in: $0) < 1 }) else { return color }
        return NSColor(name: nil) { _ in
            guard let resolved = color.usingColorSpace(.sRGB) else { return .windowBackgroundColor }
            return NSColor.windowBackgroundColor.blended(withFraction: resolved.alphaComponent, of: resolved.withAlphaComponent(1))
                ?? .windowBackgroundColor
        }
    }

    private static func opacity(of color: NSColor, in name: NSAppearance.Name) -> CGFloat {
        var opacity = CGFloat(1)
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            opacity = color.usingColorSpace(.sRGB)?.alphaComponent ?? 1
        }
        return opacity
    }
}
