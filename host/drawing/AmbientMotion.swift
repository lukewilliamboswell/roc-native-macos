import AppKit

/// What asks for a surface's next frame.
enum SurfacePacing: String {
    case onDemand = "on-demand", display, ambient

    var isAmbient: Bool {
        switch self {
        case .ambient: true
        case .onDemand, .display: false
        }
    }
}

/// Whether pictures that are only there for their looks may move. They stand
/// still with Reduce Motion and in Low Power Mode, and a change applies at once.
@MainActor
package final class AmbientMotion {
    package static let shared = AmbientMotion()

    package struct Facts: Equatable {
        package var reducesMotion = false
        package var savesPower = false

        package init(reducesMotion: Bool = false, savesPower: Bool = false) {
            self.reducesMotion = reducesMotion
            self.savesPower = savesPower
        }

        var isStill: Bool { reducesMotion || savesPower }
    }

    /// The most frames a second.
    static let rate: Float = 30

    package private(set) var facts = Facts()
    package var isStill: Bool { facts.isStill }
    private var surfaces: [DrawingSurface] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Follow this Mac's settings. A driven app has only those of its spec.
    package func followSystem() {
        guard observers.isEmpty else { return }
        let changes = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
            (NotificationCenter.default, Notification.Name("NSProcessInfoPowerStateDidChangeNotification")),
        ]
        observers = changes.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AmbientMotion.shared.set(Self.system()) }
            })
        }
        set(Self.system())
    }

    private static func system() -> Facts {
        Facts(reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              savesPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    package func set(_ next: Facts) {
        let wasStill = isStill
        facts = next
        guard isStill != wasStill else { return }
        for surface in surfaces { surface.ambientMotionChanged() }
    }

    func keep(_ surface: DrawingSurface, _ isKept: Bool) {
        let index = surfaces.firstIndex { $0 === surface }
        if isKept, index == nil { surfaces.append(surface) }
        if !isKept, let index { surfaces.remove(at: index) }
    }
}
