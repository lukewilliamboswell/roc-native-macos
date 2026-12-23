import Darwin
import Foundation
import HostCore
import RocABI
import Synchronization

/// Tells programs that they have ended and that a pipe is ready, from one thread for all
/// of them. It starts with the first program and then stays. No job's thread waits.
enum ProcessWatch {
    private struct Shared {
        var queue: Int32 = -1
        /// Every program whose end the host has yet to take, by its number.
        var children: [pid_t: ChildProcess] = [:]
        /// Programs that are being started and are not in the list yet.
        var starting = 0
        /// The app quits, and nothing starts any more.
        var isEnding = false
        /// A quit waits here for the last of `starting`.
        var startsEnded: DispatchSemaphore?

        mutating func started() {
            starting -= 1
            if starting == 0 { startsEnded?.signal() }
        }
    }

    private static let shared = Mutex(Shared())
    /// The longest that a quit waits for the system to start a program, or fail to, and
    /// then for the programs to end.
    private static let patience = 1.0

    /// A program is about to start. `add` or `failed` follows. Otherwise the answer is the
    /// system's error.
    static func begin() -> Int32 {
        shared.withLock { shared in
            if shared.isEnding { return ECANCELED }
            if shared.queue >= 0 {
                shared.starting += 1
                return 0
            }
            roc_programs_begin()
            let queue = kqueue()
            guard queue >= 0 else { return __error().pointee }
            shared.queue = queue
            let thread = Thread { watch(queue) }
            thread.name = "roc-native-macos.programs"
            thread.qualityOfService = .userInitiated
            thread.start()
            shared.starting += 1
            return 0
        }
    }

    /// The system did not start it.
    static func failed() { shared.withLock { $0.started() } }

    static func add(_ child: ChildProcess) {
        // In one step, so that a quit finds a program that it can end, or this ends it.
        shared.withLock { shared in
            shared.children[child.number] = child
            child.isWatched(isEnding: shared.isEnding)
            shared.started()
        }
        // One that has ended already can't be watched, and only its end is left to take.
        if !change(UInt(child.number), EVFILT_PROC, UInt32(NOTE_EXIT), 0, child.number) { lookAgain(child.number, after: 1) }
    }

    /// Set the program's event once when this end of a pipe is ready, or the other end has gone.
    /// False when the system did not take it, and its error says why.
    static func ask(_ end: Int32, _ filter: Int32, of number: pid_t) -> Bool { change(UInt(end), filter, 0, 0, number) }

    /// The host took the end of this program. macOS can have given its number to another one
    /// by now, which stays.
    static func forget(_ child: ChildProcess) {
        shared.withLock { shared in
            if shared.children[child.number] === child { shared.children[child.number] = nil }
        }
    }

    /// The app starts, or a page after a reload.
    static func open() { shared.withLock { ($0.isEnding, $0.startsEnded) = (false, nil) } }

    /// The app quits, and does not wait for its jobs. End every program.
    static func endAll() {
        let last = DispatchSemaphore(value: 0)
        let isStarting = shared.withLock { shared in
            shared.isEnding = true
            shared.startsEnded = last
            return shared.starting > 0
        }
        // The app can be gone before a program that starts now is in the list.
        if isStarting { _ = last.wait(timeout: .now() + patience) }
        let children = shared.withLock { Array($0.children.values) }
        for child in children { child.kill() }
        // The watch ends what a group started while it was signalled.
        var looks = Int(patience * 1000)
        while looks > 0, children.contains(where: { $0.isEnding }) {
            Thread.sleep(forTimeInterval: 0.001)
            looks -= 1
        }
    }

    #if HOST_TEST
    /// The programs whose end the host has yet to take.
    static var count: Int { shared.withLock { $0.children.count } }
    #endif

    static func lookAgain(_ number: pid_t, after milliseconds: Int) {
        _ = change(UInt(number), EVFILT_TIMER, 0, milliseconds, number)
    }

    private static func change(_ ident: UInt, _ filter: Int32, _ notes: UInt32, _ data: Int, _ number: pid_t) -> Bool {
        var change = kevent(ident: ident, filter: Int16(filter), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: notes, data: data,
                            udata: UnsafeMutableRawPointer(bitPattern: Int(number)))
        return kevent(shared.withLock { $0.queue }, &change, 1, nil, 0, nil) == 0
    }

    private static func watch(_ queue: Int32) {
        var events = Array(repeating: kevent(), count: 16)
        while true {
            let count = kevent(queue, nil, 0, &events, Int32(events.count), nil)
            for event in events.prefix(max(0, Int(count))) {
                let number = pid_t(Int(bitPattern: event.udata))
                // An event of a pipe can come after its program has gone.
                guard let child = shared.withLock({ $0.children[number] }) else { continue }
                switch Int32(event.filter) {
                // macOS tells of an end a moment before `waitid` has it.
                case EVFILT_PROC, EVFILT_TIMER: if !child.look() { lookAgain(number, after: 1) }
                default: child.changed.set()
                }
            }
        }
    }
}
