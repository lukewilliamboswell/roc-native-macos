import CommonCrypto
import HostCore
import HostObserve
import Synchronization

/// The digests of one request. Its files share the places of `jobs` with those
/// of other requests, in the order asked. The page takes the results that are
/// ready in one answer, so files that end while a turn runs share the next.
final class FileDigests: Sendable {
    /// The most results in one answer, so that the turn which takes them stays
    /// far under its target.
    static let perAnswer = 256

    struct File: Sendable {
        let entry: FileEntry
        let start: UInt64, length: UInt64
    }

    /// When the page may take a result. A spec can hold them all, and then lets
    /// them go once each file has its own, so that the answers never depend on
    /// the speed of the Mac.
    enum Gate { case open, whole, shut }

    struct Answer {
        let body: [UInt8]
        let last: Bool
        /// More results are ready for a later pass.
        let more: Bool
    }

    private struct State {
        /// The files that have not started. One that has is held by its work alone.
        /// Those of a cancelled request leave one by one, on `HandleClosing.files`.
        var files: [File?]
        /// Files without a result.
        var left: Int
        /// The bodies of the next answers, and how many results the last one has.
        var ready: [[UInt8]] = []
        var filled = 0
        /// The main thread is to take an answer, and has not yet.
        var posted = false
        var cancelled = false
        /// The recording heard that the work started, so it hears how it ended.
        var began = false
        var gate: Gate
        var end: EffectJob.Result?

        mutating func post() -> Bool {
            guard !posted, !cancelled, !ready.isEmpty, gate == .open || gate == .whole && left == 0 else { return false }
            posted = true
            return true
        }

        /// The outcome of the work once no file is left, for the recording.
        var outcome: ObserveOutcome? { began ? cancelled ? .cancelled : .ok : nil }

        /// A file has its result, or nil when its request was cancelled. True
        /// when the main thread is to hear of it.
        mutating func add(_ place: Int, _ result: FileOutcome?) -> Bool {
            left -= 1
            guard !cancelled, let result else { return cancelled && left == 0 }
            if ready.isEmpty || filled == FileDigests.perAnswer {
                ready.append([])
                ready[ready.count - 1].reserveCapacity(min(left + 1, FileDigests.perAnswer) * 37)
                filled = 0
            }
            FileDigests.put(place, result, into: &ready[ready.count - 1])
            filled += 1
            return post()
        }
    }

    let request: ServiceRequest
    private let jobs: FileJobs
    private let list: FileJob
    private let limit: UInt64
    private let observation: EffectObservation?
    private let state: Mutex<State>
    /// Runs on any thread when an answer is ready, or when the work of a
    /// cancelled request has ended.
    private let wake: @Sendable (FileDigests) -> Void
    /// The page has had an answer.
    @MainActor private(set) var isTaken = false
    /// Held while the files of a cancelled request are still being read.
    @MainActor private var claim: Pending.Request?

    var work: RequestWork? { list.work }

    init(_ request: ServiceRequest, of files: [File], in jobs: FileJobs, limit: UInt64, gate: Gate,
         counting work: RequestWork?, observing observation: EffectObservation?,
         wake: @escaping @Sendable (FileDigests) -> Void) {
        self.request = request
        self.jobs = jobs
        self.limit = limit
        self.observation = observation
        self.wake = wake
        list = FileJob(counting: work)
        state = Mutex(State(files: files, left: files.count, gate: gate))
    }

    /// A request for no files has its one answer at once, and it is empty.
    @MainActor func start() {
        observation?.step(.startWork)
        let count = state.withLock { $0.files.count }
        guard count > 0 else {
            let end = observation?.begin()?.finish(.ok)
            state.withLock {
                $0.ready = [[]]
                $0.end = end
            }
            return settle()
        }
        jobs.add(list, count: count) { [self] place, job in digest(place, job) }
    }

    @MainActor func setGate(_ gate: Gate) {
        state.withLock { $0.gate = gate }
        settle()
    }

    private func settle() {
        if state.withLock({ $0.post() }) { wake(self) }
    }

    private func digest(_ place: Int, _ job: FileJob) {
        let file = state.withLock { state -> File? in
            guard !state.cancelled else { return nil }
            return state.files[place].take()
        }
        guard let file else { return ended(place, nil) }
        // The first file starts the request, and each has a span of its own.
        let measurement = observation.map { observation in
            guard let first = observation.begin() else { return EffectJob(observation.token) }
            state.withLock { $0.began = true }
            return first
        }
        let outcome = file.length > limit ? .failed(FileService.tooLarge) : FileService.sha256(file.entry, file.start, file.length, job)
        measurement?.pause()
        ended(place, outcome)
    }

    /// `outcome` is nil for a file whose request was cancelled. The recording
    /// hears of the end before the page can take the last result.
    private func ended(_ place: Int, _ outcome: FileOutcome?) {
        var wakes = state.withLock { $0.left > 1 ? $0.add(place, outcome) : nil }
        if wakes == nil {
            // No other file is left, so nothing else can end the work.
            let end = recordEnd(state.withLock { $0.outcome })
            wakes = state.withLock {
                $0.end = end
                return $0.add(place, outcome)
            }
        }
        if wakes == true { wake(self) }
    }

    /// Outside the lock, because the recorder has its own.
    @discardableResult
    private func recordEnd(_ outcome: ObserveOutcome?) -> EffectJob.Result? {
        guard let outcome, let observation else { return nil }
        return EffectJob.end(observation.token, outcome)
    }

    /// The file's place in the list, then 0 and its digest, or the reason why it
    /// has none.
    fileprivate static func put(_ place: Int, _ outcome: FileOutcome, into body: inout [UInt8]) {
        Wire.putU32(&body, UInt32(place))
        switch outcome {
        case .bytes(let digest):
            body.append(0)
            body += digest
        case .failed(let reason): body.append(reason)
        }
    }

    /// The next answer for the page, on the wake for it.
    @MainActor func take() -> Answer {
        isTaken = true
        let (answer, end) = state.withLock { state in
            let body = state.ready.removeFirst()
            state.posted = false
            let last = state.left == 0 && state.ready.isEmpty
            return (Answer(body: body, last: last, more: state.post()), last ? state.end : nil)
        }
        if let end { observation?.accept(end) }
        return answer
    }

    /// Files that wait are dropped now, and the others at their next step.
    @MainActor func cancel(claiming requests: Requests) {
        let dropped = jobs.withdraw(list)
        let (count, working, outcome) = state.withLock { state in
            state.cancelled = true
            state.ready = []
            state.left -= dropped
            // Once every file has its result, none is left to let go of.
            let count = dropped > 0 || state.left > 0 ? state.files.count : 0
            // Without a file that waited, the last one that ran records the end.
            return (count, state.left > 0, dropped > 0 && state.left == 0 ? state.outcome : nil)
        }
        HandleClosing.files.add(count: count) { [self] place, _ in
            // The file leaves the list under the lock, and closes outside it.
            _ = state.withLock { $0.files[place].take() }
        }
        recordEnd(outcome)
        if working {
            claim = requests.claimWork()
        } else {
            // No wake comes that would tell the step and the recording of the last reads.
            work?.heard()
            work?.recordLate()
        }
    }

    /// The main thread has heard that no file of a cancelled request is read
    /// any more.
    @MainActor func finishClaim() {
        guard state.withLock({ $0.left }) == 0 else { return }
        work?.recordLate()
        claim?.finish()
        claim = nil
    }
}
