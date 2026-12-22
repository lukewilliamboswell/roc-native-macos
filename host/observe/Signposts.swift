import os

/// Installed once at launch, before the first worker. A signpost never
/// carries a label, file name, task name, payload or other app-supplied text.
package final class Signposts: Sendable {
    package enum Event: Equatable, Sendable {
        case turn(id: Int64, kind: UInt8, node: UInt32, handler: UInt32)
        case sync(changed: Int)
        case job(id: Int64)
        case frame

        var name: StaticString {
            switch self {
            case .turn: "turn"
            case .sync: "sync"
            case .job: "job"
            case .frame: "frame"
            }
        }
    }

    nonisolated(unsafe) private static var current: Signposts?
    private let poster = OSSignposter(subsystem: "roc-native-macos", category: "observatory")

    package static var active: Bool { current != nil }
    @MainActor static func start() {
        precondition(current == nil)
        current = Signposts()
    }

    #if HOST_TEST
    // Exercise real begin/end calls even with no instrument listening.
    typealias Listener = @Sendable (Event, Bool) -> Void
    private let listener: Listener?
    init(listener: Listener? = nil) { self.listener = listener }
    @MainActor static func installForTest(_ value: Signposts?) { current = value }
    #endif

    package struct Interval {
        fileprivate let sink: Signposts
        fileprivate let event: Event
        fileprivate let state: OSSignpostIntervalState

        package func end() {
            sink.poster.endInterval(event.name, state)
            #if HOST_TEST
            sink.listener?(event, false)
            #endif
        }
    }

    package static func measure<T>(_ event: @autoclosure () -> Event, _ work: () throws -> T) rethrows -> T {
        let interval = begin(event())
        defer { interval?.end() }
        return try work()
    }

    package static func begin(_ event: @autoclosure () -> Event) -> Interval? {
        guard let current else { return nil }
        return current.open(event())
    }

    private func open(_ event: Event) -> Interval {
        let intervalID = poster.makeSignpostID()
        let state: OSSignpostIntervalState
        switch event {
        case .turn(let id, let kind, let node, let handler):
            state = poster.beginInterval("turn", id: intervalID,
                "id=\(id, privacy: .public) kind=\(kind, privacy: .public) node=\(node, privacy: .public) handler=\(handler, privacy: .public)")
        case .sync(let changed):
            state = poster.beginInterval("sync", id: intervalID, "changed=\(changed, privacy: .public)")
        case .job(let id):
            state = poster.beginInterval("job", id: intervalID, "id=\(id, privacy: .public)")
        case .frame:
            state = poster.beginInterval("frame", id: intervalID)
        }
        #if HOST_TEST
        listener?(event, true)
        #endif
        return Interval(sink: self, event: event, state: state)
    }
}
