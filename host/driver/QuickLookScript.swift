// A spec's steps for Quick Look (cli/Spec.roc, docs/specs.adoc, "Steps").

import HostCore

/// Keeps which file the panel would show, and shows none.
@MainActor
final class RecordedPreviewPanel: PreviewPanel {
    private(set) var file: PreviewFile?
    private var closed: (@MainActor () -> Void)?

    func show(_ file: PreviewFile, for owner: WindowHost, closed: @escaping @MainActor () -> Void) -> Bool {
        (self.file, self.closed) = (file, closed)
        return true
    }

    func close() { (file, closed) = (nil, nil) }

    /// As the person does. False when no panel is open.
    func closeAsPerson() -> Bool {
        guard let closed else { return false }
        close()
        closed()
        return true
    }
}

extension QuickLookService {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard ["close-quick-look", "observe-quick-look"].contains(line.verb) else { return nil }
        guard line.fields.isEmpty else { return .failed("\(line.verb) takes no arguments", nil) }
        guard let recorded = panel as? RecordedPreviewPanel else { return .failed("the spec would open Quick Look", nil) }
        if line.verb == "close-quick-look" {
            return recorded.closeAsPerson() ? .next : .failed("Quick Look shows no file", nil)
        }
        host.emit("@\(line.k) obs")
        // The name that decides the format, which macOS sees.
        if let file = recorded.file { host.emit("|item \(SpecSteps.escape(FileEntry.name(at: file.path)))") }
        return .next
    }
}
