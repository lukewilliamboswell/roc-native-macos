import Darwin
import Foundation
import HostCore
import Synchronization

/// Tells programs that they have ended and that a pipe is ready, from one thread for all
/// of them. It starts with the first program and then stays. No job's thread waits.
enum ProcessWatch {
    private struct Shared {
        var queue: Int32 = -1
        /// Every program whose end the host has yet to take, by its number.
        var children: [pid_t: ChildProcess] = [:]
        /// The app quits. A program that starts now ends at once.
        var isEnding = false
    }

    private static let shared = Mutex(Shared())
    /// macOS tells of an end a moment before `waitid` has it.
    private static let again = 1

    /// Have the thread, or leave the system's error to say why there is none.
    static func begin() -> Bool {
        shared.withLock { shared in
            if shared.queue >= 0 { return true }
            let queue = kqueue()
            guard queue >= 0 else { return false }
            shared.queue = queue
            let thread = Thread { watch(queue) }
            thread.name = "roc-native-macos.programs"
            thread.qualityOfService = .userInitiated
            thread.start()
            return true
        }
    }

    static func add(_ child: ChildProcess) {
        // In one step, so that a quit finds a program that it can end, or this ends it.
        shared.withLock { shared in
            shared.children[child.number] = child
            child.isWatched(isEnding: shared.isEnding)
        }
        // One that has ended already can't be watched, and only its end is left to take.
        if !change(UInt(child.number), EVFILT_PROC, UInt32(NOTE_EXIT), 0, child.number) { lookAgain(child.number) }
    }

    /// Set the program's event once when this end of a pipe is ready, or the other end has gone.
    static func ask(_ end: Int32, _ filter: Int32, of number: pid_t) { _ = change(UInt(end), filter, 0, 0, number) }

    static func forget(_ number: pid_t) { shared.withLock { _ = $0.children.removeValue(forKey: number) } }

    /// The app starts, or a page after a reload.
    static func open() { shared.withLock { $0.isEnding = false } }

    /// The app quits, and does not wait for its jobs. End every program.
    static func endAll() {
        let children = shared.withLock { shared in
            shared.isEnding = true
            return Array(shared.children.values)
        }
        for child in children { child.kill() }
    }

    #if HOST_TEST
    /// The programs whose end the host has yet to take.
    static var count: Int { shared.withLock { $0.children.count } }
    #endif

    private static func lookAgain(_ number: pid_t) { _ = change(UInt(number), EVFILT_TIMER, 0, again, number) }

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
                case EVFILT_PROC, EVFILT_TIMER: if !child.look() { lookAgain(number) }
                default: child.changed.set()
                }
            }
        }
    }
}
