/// The clock sample taken for one logical surface frame. Display-link
/// values use system uptime, while a stepped frame can use virtual time.
package struct SurfaceFrameTiming {
    package let label: String
    package let time: Double
    package let link: (tick: Double, target: Double)?

    package init(label: String, time: Double, link: (tick: Double, target: Double)?) {
        self.label = label
        self.time = time
        self.link = link
    }
}

/// Metal callbacks carry a token and their raw times. Only the main actor
/// joins the two deliveries and writes the frame.
package struct ObservedMetalFrame: Sendable {
    fileprivate let session: Observe
    let id: Int64
    let surface: Int64
    var instance: String { "frame-\(id)" }

    package func step(_ action: FrameRecords.Action, mayWait: Bool = true) {
        session.step("frame_records", instance, action.rawValue, [id, surface], mayWait: mayWait)
    }

    @MainActor
    package func presented(at time: Double) {
        session.frames.receive(self, .presented, value: FrameRecords.presentation(time, origin: session.origin))
    }

    @MainActor
    package func gpu(duration: Int64?) {
        session.frames.receive(self, .gpu, value: duration)
    }
}

@MainActor
package final class FrameRecords {
    package enum Action: String {
        case frame, skippedFrame, noDrawable
        case presentedPosted, gpuPosted, presented, gpu
        case retire, stop
    }

    /// Arrival and validity are separate. A callback with an unavailable
    /// time still completes its half of the record.
    struct Completion {
        private(set) var started = false
        private(set) var hasPresented = false
        private(set) var hasGPU = false
        private(set) var presented: Int64?
        private(set) var gpu: Int64?
        private(set) var written = false
        private(set) var skipped = false

        /// Returns true once, when there is a row to write.
        mutating func apply(_ action: Action, value: Int64? = nil) -> Bool {
            guard !written else { return false }
            switch action {
            case .frame, .skippedFrame:
                guard !started else { return false }
                started = true
                skipped = action == .skippedFrame
            case .presented, .noDrawable:
                guard started, !hasPresented else { return false }
                hasPresented = true
                presented = action == .presented ? value : nil
            case .gpu:
                guard started, !hasGPU else { return false }
                hasGPU = true
                gpu = value
            case .retire, .stop:
                guard started else { return false }
                written = true
            case .presentedPosted, .gpuPosted:
                return false
            }
            written = written || skipped || (hasPresented && hasGPU)
            return written
        }
    }

    package struct Draw {
        let tick: Int64
        let tickStart: Int64
        let window: Int64
        let label: String
        let refresh: Int64
        let target: Int64
        let drawnFor: Int64
        let started: Int64
        package unowned let session: Observe

        @MainActor
        package init(_ tick: ObserveTick, timing: SurfaceFrameTiming, manualUsesUptime: Bool = false) {
            self.tick = tick.id
            tickStart = tick.start
            window = tick.window
            label = timing.label
            session = tick.session
            started = session.now()
            if let link = timing.link {
                refresh = FrameRecords.relative(link.tick, origin: session.origin) ?? 0
                target = FrameRecords.relative(link.target, origin: session.origin) ?? 0
                drawnFor = FrameRecords.relative(timing.time, origin: session.origin) ?? 0
            } else {
                // A fresh manual clock starts at zero. Switching from a live
                // display to steps instead seeds it from system uptime.
                refresh = (manualUsesUptime ? FrameRecords.relative(timing.time, origin: session.origin)
                                             : FrameRecords.nanoseconds(timing.time)) ?? 0
                target = refresh
                drawnFor = refresh
            }
        }

        @MainActor
        func record(_ id: Int64, surface: Int64, duration: Int64, metal: Bool, completion: Completion = .init(), mayWait: Bool = true) {
            session.surfaceFrame(id: id, tick: tick, tickStart: tickStart, window: window, surface: surface, label: label,
                                 metal: metal, refresh: refresh, target: target, drawnFor: drawnFor,
                                 draw: duration, presented: completion.presented, gpu: completion.gpu,
                                 skipped: completion.skipped, mayWait: mayWait)
        }
    }

    private struct Pending {
        let draw: Draw
        let duration: Int64
        let surface: Int64
        var completion = Completion()
    }

    private unowned let session: Observe
    private var pending: [Int64: Pending] = [:]
    private var stopped = false

    init(_ session: Observe) {
        self.session = session
    }

    package func coreGraphics(_ draw: Draw, surface: Int64) {
        guard !stopped else { return }
        draw.record(session.nextID(), surface: surface, duration: session.now() - draw.started, metal: false)
    }

    /// Register before committing, so posting a callback cannot race the
    /// frame's start transition.
    package func metal(_ draw: Draw, surface: Int64, skipped: Bool = false) -> ObservedMetalFrame? {
        guard !stopped else { return nil }
        let duration = session.now() - draw.started
        let frame = ObservedMetalFrame(session: session, id: session.nextID(), surface: surface)
        session.step("frame_records", frame.instance, "", [1, frame.id, surface])
        pending[frame.id] = Pending(draw: draw, duration: duration, surface: surface)
        receive(frame, skipped ? .skippedFrame : .frame)
        return frame
    }

    fileprivate func receive(_ frame: ObservedMetalFrame, _ action: Action, value: Int64? = nil, mayWait: Bool = true) {
        frame.step(action, mayWait: mayWait)
        guard var entry = pending[frame.id] else { return }
        if entry.completion.apply(action, value: value) {
            pending.removeValue(forKey: frame.id)
            entry.draw.record(frame.id, surface: entry.surface, duration: entry.duration, metal: true, completion: entry.completion, mayWait: mayWait)
        } else {
            pending[frame.id] = entry
        }
    }

    package func noDrawable(_ frame: ObservedMetalFrame) {
        receive(frame, .noDrawable)
    }

    package func retire(_ surface: Int64, mayWait: Bool = true) {
        for id in pending.keys.sorted() where pending[id]?.surface == surface {
            receive(ObservedMetalFrame(session: session, id: id, surface: surface), .retire, mayWait: mayWait)
        }
    }

    func stop() {
        stopped = true
        for id in pending.keys.sorted() {
            guard let entry = pending[id] else { continue }
            receive(ObservedMetalFrame(session: session, id: id, surface: entry.surface), .stop, mayWait: false)
        }
    }

    nonisolated static func nanoseconds(_ seconds: Double) -> Int64? {
        let nanos = (seconds * 1_000_000_000).rounded()
        guard seconds >= 0, nanos < Double(Int64.max) else { return nil }
        return Int64(nanos)
    }

    nonisolated static func relative(_ seconds: Double, origin: UInt64) -> Int64? {
        guard let time = nanoseconds(seconds), let start = Int64(exactly: origin) else { return nil }
        return time - start
    }

    nonisolated static func presentation(_ time: Double, origin: UInt64) -> Int64? {
        guard time > 0 else { return nil }
        return relative(time, origin: origin)
    }

    package nonisolated static func gpuDuration(start: Double, end: Double) -> Int64? {
        guard start > 0, end > start else { return nil }
        return nanoseconds(end - start)
    }
}
