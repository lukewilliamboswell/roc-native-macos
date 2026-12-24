import Dispatch
import HostCore
import Synchronization

/// The files on their way: from a person to the page, and from the app to the
/// disk. The jobs that save are here too, and quitting waits for them all
/// (`QuitWait`), so nothing is lost. So are calls to the system that the process must not end
/// in. It belongs to the process, because a file is still written after its page
/// has gone.
package final class InFlight: Sendable {
    package static let current = InFlight()

    package enum Item: Sendable {
        /// Files that a person dropped or picked, until the page has had
        /// its turn for them.
        case given
        /// Files that a person dropped and another app still has to send, or
        /// that wait behind such a drop.
        case promised
        /// A save panel that has no answer or is about to open, with the
        /// name that it proposes.
        case asked(String)
        /// A file that a person saves, by its name.
        case saved(String)
        /// A file that the page stores between launches. Its key means
        /// nothing to a person.
        case stored
        /// The same for a job, which can go on doing so. If the job saves, it hears
        /// how this ended, and what it answers says whether something is lost.
        case storedByJob(saves: Bool)
        /// A job whose task says that a quit lets it finish (`on_quit`), from
        /// its request until the page has had its turn for the answer.
        case saving
        /// A save whose request waits until another one ends, by the name that
        /// the person knows.
        case waits(String?)
        /// Something that the app copies, until it is on the clipboard and the page
        /// has had its turn for the answer. With Cut, that turn takes the rows out.
        case copied
        /// A link or a file that the app opens in another app, until macOS has answered.
        case opening
        /// A document that a person prints, by its title, until macOS has every page.
        case printing(String?)
        /// A call to the system that must not be cut off, such as one that
        /// starts or stops the audio output. Nothing is lost with it.
        case systemCall
    }

    package enum End: Sendable {
        case done
        /// The person closed the panel.
        case cancelled
        /// It is not on the disk, for the reason that the app was answered with.
        case failed(UInt8)

        /// The app has made no file for somebody who waits for one.
        static let notMade = End.failed(0)
    }

    private struct State {
        var next: UInt64 = 0
        /// An item stays here until the main thread has heard how it ended.
        var active: [UInt64: (item: Item, job: FileJob?, ended: Bool)] = [:]
        /// How a quit that waits for an item has it go before others.
        var hurries: [UInt64: Hurry] = [:]
        /// A quit waits, so what begins now goes first too.
        var quitWaits = false
        #if HOST_TEST
        var lists = 0
        var callWaits = 0
        #endif
        var ended: (@MainActor @Sendable (UInt64, Item, End) -> Void)?
        /// Told when no call to the system runs any more.
        var callsEnded: DispatchSemaphore?

        var hasCall: Bool {
            active.values.contains {
                if case .systemCall = $0.item { !$0.ended } else { false }
            }
        }
    }

    private let state = Mutex(State())

    init() {}

    /// Items are numbered from zero, in the order in which they began.
    var next: UInt64 { state.withLock { $0.next } }

    func begin(_ item: Item, _ job: FileJob? = nil) -> UInt64 {
        state.withLock { state in
            defer { state.next += 1 }
            state.active[state.next] = (item, job, false)
            return state.next
        }
    }

    /// The item is known better now, and keeps its number.
    func become(_ item: Item, _ job: FileJob?, _ id: UInt64) {
        state.withLock { if $0.active[id] != nil { $0.active[id]?.item = item; $0.active[id]?.job = job } }
    }

    package typealias Hurry = @MainActor @Sendable () -> Void

    /// `hurry` runs once, when a quit waits for the item.
    @MainActor
    fileprivate func hurry(_ id: UInt64, with hurry: @escaping Hurry) {
        let isNow = state.withLock { state in
            if !state.quitWaits { state.hurries[id] = hurry }
            return state.quitWaits
        }
        if isNow { hurry() }
    }

    /// A quit begins to wait, or it was taken back.
    @MainActor
    func quitWaits(_ waits: Bool) {
        let hurries = state.withLock { state in
            state.quitWaits = waits
            guard waits else { return [Hurry]() }
            defer { state.hurries = [:] }
            return state.hurries.sorted { $0.key < $1.key }.map(\.value)
        }
        for hurry in hurries { hurry() }
    }

    package func beginCall() -> UInt64 { begin(.systemCall) }
    package func endCall(_ id: UInt64) { end(id) }

    /// Block this thread until no call to the system runs, or for `seconds`.
    /// A call must not wait for the main thread, because this can be it.
    func waitForCalls(_ seconds: Double) {
        let ended = DispatchSemaphore(value: 0)
        let waits = state.withLock { state in
            guard state.hasCall else { return false }
            state.callsEnded = ended
            #if HOST_TEST
            state.callWaits += 1
            #endif
            return true
        }
        if waits { _ = ended.wait(timeout: .now() + seconds) }
    }

    /// Only the first end counts. A quit that begins before the main thread
    /// knows of a failure still waits for the item, and so hears of it.
    func end(_ id: UInt64, _ end: End = .done) {
        let first = state.withLock { state in
            guard state.active[id]?.ended == false else { return false }
            state.active[id]?.ended = true
            state.hurries[id] = nil
            if let waiter = state.callsEnded, !state.hasCall {
                state.callsEnded = nil
                waiter.signal()
            }
            return true
        }
        guard first else { return }
        // After the turn in which the page hears of it, because that can begin
        // another file. A turn that answers share closes with its pass.
        MainActorFIFO.shared.post {
            MainActorHop.post { [self] in
                // The job can go with it, and that records counts, so not under the lock.
                let (ended, call) = state.withLock { ($0.active.removeValue(forKey: id), $0.ended) }
                if let ended { call?(id, ended.item, end) }
            }
        }
    }

    /// The items in `range` that have not ended, and how far each has come.
    func active(in range: Range<UInt64>) -> [(id: UInt64, item: Item, progress: UInt64)] {
        state.withLock { state in
            #if HOST_TEST
            state.lists += 1
            #endif
            return state.active.filter { range.contains($0.key) }.sorted { $0.key < $1.key }.map { ($0.key, $0.value.item, $0.value.job?.progress ?? 0) }
        }
    }

    #if HOST_TEST
    var lists: Int { state.withLock { $0.lists } }
    /// How often a thread was blocked until the calls ended.
    var callWaits: Int { state.withLock { $0.callWaits } }
    #endif

    /// Hear of each item that ends from now on, on the main thread.
    func watch(_ ended: @escaping @MainActor @Sendable (UInt64, Item, End) -> Void) {
        state.withLock { $0.ended = ended }
    }
}

/// An item that also ends when nothing is left that could end it: files a
/// person gave, or a job that saves.
package final class InFlightClaim: Sendable {
    private let files: InFlight
    let id: UInt64
    /// False once another holder ends the item.
    private let owned = Mutex(true)

    package init(_ item: InFlight.Item, in files: InFlight, _ job: FileJob? = nil) {
        self.files = files
        id = files.begin(item, job)
    }

    package func end(_ end: InFlight.End = .done) { if owned.withLock({ $0 }) { files.end(id, end) } }

    /// The item goes on as `item` under the same number, which the caller ends.
    func pass(on item: InFlight.Item, _ job: FileJob? = nil) -> UInt64 {
        owned.withLock { $0 = false }
        files.become(item, job, id)
        return id
    }

    /// `hurry` runs once a quit waits for the item, which can then go before others.
    @MainActor
    package func whenQuitWaits(_ hurry: @escaping InFlight.Hurry) { files.hurry(id, with: hurry) }

    deinit { end() }
}
