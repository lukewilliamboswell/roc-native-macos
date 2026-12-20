enum TurnKind {
    case mount, event, hover, timer, scroll

    var name: String {
        switch self {
        case .mount: "mount"
        case .event: "event"
        case .hover: "hover"
        case .timer: "timer"
        case .scroll: "scroll"
        }
    }
}

enum RequestEnd: String {
    case delivered, cancelled
    case tornDown = "torn down"
}

@MainActor
protocol Probe: AnyObject {
    func turnBegan(_ kind: TurnKind, at: UInt64)
    func engineReturned(batchBytes: Int, at: UInt64)
    func batchApplied(commands: Int, nodesChanged: Int, at: UInt64)
    func layoutEnded(measured: Bool, at: UInt64)
    func windowsSynced(duration: UInt64)
    func turnEnded(at: UInt64)
    func requestStarted(id: UInt32, kind: UInt16, at: UInt64)
    func requestAnswered(id: UInt32, last: Bool, bytes: Int, at: UInt64)
    func requestEnded(id: UInt32, kind: UInt16, outcome: RequestEnd, elapsed: UInt64, at: UInt64)
    func pointerMoved(eventTime: Double, at: UInt64)
    func scrolled(duration: UInt64, at: UInt64)
    func windowShown(layout: UInt64, display: UInt64, at: UInt64)
    func note(_ line: () -> String)

    func hoverDispatched(eventTime: Double)
    func timerCountChanged(_ count: Int)
}

extension Probe {
    func turnBegan(_ kind: TurnKind, at: UInt64) {}
    func engineReturned(batchBytes: Int, at: UInt64) {}
    func batchApplied(commands: Int, nodesChanged: Int, at: UInt64) {}
    func layoutEnded(measured: Bool, at: UInt64) {}
    func windowsSynced(duration: UInt64) {}
    func turnEnded(at: UInt64) {}
    func requestStarted(id: UInt32, kind: UInt16, at: UInt64) {}
    func requestAnswered(id: UInt32, last: Bool, bytes: Int, at: UInt64) {}
    func requestEnded(id: UInt32, kind: UInt16, outcome: RequestEnd, elapsed: UInt64, at: UInt64) {}
    func pointerMoved(eventTime: Double, at: UInt64) {}
    func scrolled(duration: UInt64, at: UInt64) {}
    func windowShown(layout: UInt64, display: UInt64, at: UInt64) {}
    func note(_ line: () -> String) {}
    func hoverDispatched(eventTime: Double) {}
    func timerCountChanged(_ count: Int) {}
}

/// The process supplies the same observers to every page. Reports run inline
/// on the main actor, including when AppKit calls back during a layout pass.
@MainActor
final class Probes {
    static let empty = Probes([])
    let observers: [any Probe]

    init(_ observers: [any Probe]) { self.observers = observers }

    func report(at instant: UInt64? = nil, _ notify: (any Probe, UInt64) -> Void) {
        guard !observers.isEmpty else { return }
        let now = instant ?? HostClock.now()
        for observer in observers { notify(observer, now) }
    }

    func report(_ notify: (any Probe) -> Void) {
        for observer in observers { notify(observer) }
    }

    func note(_ line: () -> String) {
        for observer in observers { observer.note(line) }
    }
}
