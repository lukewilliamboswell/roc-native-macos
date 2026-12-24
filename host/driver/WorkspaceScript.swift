// A spec's steps for what the app opens in other apps (cli/Spec.roc, docs/specs.adoc, "Steps").

import Foundation
import HostCore
import Synchronization

/// Keeps what the app asks macOS to open or show, and opens nothing.
final class RecordedOpener: Opener {
    private struct State {
        var opened: [String] = [], shown: [String] = []
        var failsNext = false
    }

    private let state = Mutex(State())

    /// The next URL or file does not open.
    func failNext() { state.withLock { $0.failsNext = true } }

    func open(_ url: URL, _ done: @escaping @Sendable (Bool) -> Void) {
        let given = url as NSURL
        let name = given.isFileURL ? given.lastPathComponent : given.absoluteString
        done(state.withLock {
            if $0.failsNext {
                $0.failsNext = false
                return false
            }
            $0.opened.append(name ?? "")
            return true
        })
    }

    func show(_ files: [URL]) {
        let names = files.map { ($0 as NSURL).lastPathComponent ?? "" }
        state.withLock { $0.shown += names }
    }

    /// What was opened, or shown, since the last call.
    func takeOpened() -> [String] {
        state.withLock { state in
            defer { state.opened = [] }
            return state.opened
        }
    }

    func takeShown() -> [String] {
        state.withLock { state in
            defer { state.shown = [] }
            return state.shown
        }
    }
}

extension WorkspaceService {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard ["fail-open", "observe-opened", "observe-shown"].contains(line.verb) else { return nil }
        guard line.fields.isEmpty else { return .failed("\(line.verb) takes no arguments", nil) }
        guard let recorded = opener as? RecordedOpener else { return .failed("the spec would open other apps", nil) }
        if line.verb == "fail-open" {
            recorded.failNext()
            return .next
        }
        host.emit("@\(line.k) obs")
        for name in line.verb == "observe-opened" ? recorded.takeOpened() : recorded.takeShown() { host.emit("|item \(SpecSteps.escape(name))") }
        return .next
    }
}
