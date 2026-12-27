import AppKit
import HostCore

/// Exact task counts shared by the Dock and native progress controls.
enum TaskProgress: Equatable {
    case idle, indeterminate
    case determinate(completed: UInt64, total: UInt64)

    var dockWord: String {
        switch self {
        case .idle: return "idle"
        case .indeterminate: return "indeterminate"
        case let .determinate(completed, total): return "determinate \(completed) \(total)"
        }
    }

    init?(dockWord word: String) {
        switch word {
        case "idle": self = .idle
        case "indeterminate": self = .indeterminate
        default:
            let parts = word.utf8.split(separator: 32, omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].elementsEqual("determinate".utf8) else { return nil }
            self.init(parts[1], parts[2])
        }
    }

    init?(indicatorWord word: String) {
        switch word {
        case "idle": self = .idle
        case "indeterminate": self = .indeterminate
        default:
            let parts = word.utf8.split(separator: 47, omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.count == 1 || $0.first != 48 }) else { return nil }
            self.init(parts[0], parts[1])
        }
    }

    private init?(_ numerator: String.UTF8View.SubSequence, _ denominator: String.UTF8View.SubSequence) {
        func count(_ bytes: String.UTF8View.SubSequence) -> UInt64? {
            guard !bytes.isEmpty, bytes.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return UInt64(String(decoding: bytes, as: UTF8.self))
        }
        guard let completed = count(numerator), let total = count(denominator),
              total > 0, completed <= total else { return nil }
        self = .determinate(completed: completed, total: total)
    }
}

@MainActor
class ProgressIndicator: NSProgressIndicator {
    private let reduceMotion: () -> Bool
    private let notifications: NotificationCenter
    private var observingMotion = false
    private var animating = false

    var tint: NSColor? {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirty: NSRect) {
        guard let tint else { return super.draw(dirty) }
        AccentSwap.draw(tint, in: self) { super.draw(bounds) }
    }

    init(style: Style, reduceMotion: @escaping () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }, notifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.reduceMotion = reduceMotion
        self.notifications = notifications
        super.init(frame: .zero)
        self.style = style
        apply(.idle)
    }

    required init?(coder: NSCoder) { fatal("ProgressIndicator is not archived") }

    func apply(_ progress: TaskProgress) {
        // AppKit draws a determinate ring even at zero with isDisplayedWhenStopped
        // turned off. Keep the view in the stack at its usual size while idle.
        if style == .spinning { alphaValue = progress == .idle ? 0 : 1 }
        switch progress {
        case .indeterminate:
            isIndeterminate = true
        case .idle, .determinate:
            animate(false)
            isIndeterminate = false
            minValue = 0
            if case let .determinate(completed, total) = progress {
                maxValue = Double(total)
                doubleValue = Double(completed)
            } else {
                maxValue = 1
                doubleValue = 0
            }
            // A counted ring is drawn while stopped, but AppKit omits it from
            // the accessibility tree unless it is marked as displayed.
            displayWhenStopped(style == .bar || progress != .idle)
        }
        updateAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAnimation()
    }

    @objc private nonisolated func displayOptionsChanged(_: Notification) {
        MainActorHop.post { [weak self] in self?.updateAnimation() }
    }

    private func updateAnimation() {
        let busy = isIndeterminate && window != nil
        if busy != observingMotion {
            observingMotion = busy
            let name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
            if busy {
                notifications.addObserver(self, selector: #selector(displayOptionsChanged(_:)), name: name, object: nil)
            } else {
                notifications.removeObserver(self, name: name, object: nil)
            }
        }
        let reduced = busy && reduceMotion()
        if isIndeterminate { displayWhenStopped(style == .bar || reduced) }
        animate(busy && !reduced)
    }

    private func displayWhenStopped(_ shown: Bool) {
        if isDisplayedWhenStopped != shown { isDisplayedWhenStopped = shown }
    }

    private func animate(_ shouldAnimate: Bool) {
        guard animating != shouldAnimate else { return }
        animating = shouldAnimate
        if shouldAnimate {
            startAnimation(nil)
        } else {
            stopAnimation(nil)
        }
    }
}
