import HostCore
import Synchronization

/// The files on their way: from a person to the page, and from the app to the
/// disk. Quitting waits for them (`QuitWait`), so none is lost. It belongs to
/// the process, because a file is still written after its page has gone.
package final class FilesInFlight: Sendable {
    package static let current = FilesInFlight()

    enum Item: Sendable {
        /// Files that a person dropped or picked, until the page has had
        /// its turn for them.
        case given
        /// A save panel that has no answer or is about to open, with the
        /// name that it proposes.
        case asked(String)
        /// A file that a person saves, by its name.
        case saved(String)
        /// A file that the page stores between launches. Its key means
        /// nothing to a person.
        case stored
        /// The same for a job, which can go on doing so.
        case storedByJob
    }

    enum End: Sendable {
        case done
        /// The person closed the panel.
        case cancelled
        /// It is not on the disk, for the reason that the app was answered with.
        case failed(UInt8)
    }

    private struct State {
        var next: UInt64 = 0
        /// An item stays here until the main thread has heard how it ended.
        var active: [UInt64: (item: Item, job: FileJob?, ended: Bool)] = [:]
        #if HOST_TEST
        var lists = 0
        #endif
        var ended: (@MainActor @Sendable (UInt64, Item, End) -> Void)?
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

    /// Only the first end counts. A quit that begins before the main thread
    /// knows of a failure still waits for the item, and so hears of it.
    func end(_ id: UInt64, _ end: End = .done) {
        let first = state.withLock { state in
            guard state.active[id]?.ended == false else { return false }
            state.active[id]?.ended = true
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
    func active(in range: Range<UInt64>) -> [(item: Item, progress: UInt64)] {
        state.withLock { state in
            #if HOST_TEST
            state.lists += 1
            #endif
            return state.active.filter { range.contains($0.key) }.sorted { $0.key < $1.key }.map { ($0.value.item, $0.value.job?.progress ?? 0) }
        }
    }

    #if HOST_TEST
    var lists: Int { state.withLock { $0.lists } }
    #endif

    /// Hear of each item that ends from now on, on the main thread.
    func watch(_ ended: @escaping @MainActor @Sendable (UInt64, Item, End) -> Void) {
        state.withLock { $0.ended = ended }
    }
}

/// Files a person gave, until the page has had them. They also end when
/// nothing is left that could deliver them.
final class GivenFiles: Sendable {
    private let files: FilesInFlight
    private let id: UInt64

    init(in files: FilesInFlight, _ job: FileJob) {
        self.files = files
        id = files.begin(.given, job)
    }

    func end() { files.end(id) }

    deinit { end() }
}
