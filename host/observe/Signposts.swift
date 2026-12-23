import os

/// Installed once at launch, before the first worker. A signpost never
/// carries a label, file name, task name, payload or other app-supplied text.
package final class Signposts: Sendable {
    package enum Event: Equatable, Sendable {
        case turn(id: Int64, kind: UInt8, node: UInt32, handler: Int64)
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
    private let poster: any SignpostPoster

    init(poster: any SignpostPoster = SystemSignposts()) { self.poster = poster }

    package static var active: Bool { current != nil }
    @MainActor static func start() {
        precondition(current == nil)
        install(Signposts())
    }
    @MainActor static func install(_ signposts: Signposts) { current = signposts }

    package struct Interval {
        fileprivate let poster: any SignpostPoster
        fileprivate let event: Event
        fileprivate let state: OSSignpostIntervalState

        package func end() { poster.end(event, state) }
    }

    package static func measure<T>(_ event: @autoclosure () -> Event, _ work: () throws -> T) rethrows -> T {
        let interval = begin(event())
        defer { interval?.end() }
        return try work()
    }

    package static func begin(_ event: @autoclosure () -> Event) -> Interval? {
        guard let current else { return nil }
        let event = event()
        return Interval(poster: current.poster, event: event, state: current.poster.begin(event))
    }
}

/// Where the intervals go. Only a class, so that keeping one needs no box.
protocol SignpostPoster: AnyObject, Sendable {
    func begin(_ event: Signposts.Event) -> OSSignpostIntervalState
    func end(_ event: Signposts.Event, _ state: OSSignpostIntervalState)
}

final class SystemSignposts: SignpostPoster {
    private let poster = OSSignposter(subsystem: "roc-native-macos", category: "observatory")

    func begin(_ event: Signposts.Event) -> OSSignpostIntervalState {
        let id = poster.makeSignpostID()
        switch event {
        case .turn(let turn, let kind, let node, let handler):
            return poster.beginInterval("turn", id: id,
                "id=\(turn, privacy: .public) kind=\(kind, privacy: .public) node=\(node, privacy: .public) handler=\(handler, privacy: .public)")
        case .sync(let changed):
            return poster.beginInterval("sync", id: id, "changed=\(changed, privacy: .public)")
        case .job(let job):
            return poster.beginInterval("job", id: id, "id=\(job, privacy: .public)")
        case .frame:
            return poster.beginInterval("frame", id: id)
        }
    }

    func end(_ event: Signposts.Event, _ state: OSSignpostIntervalState) {
        poster.endInterval(event.name, state)
    }
}
