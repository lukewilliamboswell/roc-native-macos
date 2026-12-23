import AppKit

/// The app answered an edit with another text. Undo then has to go back past
/// both, and never to a text that the app would only correct again.
@MainActor
struct TextCorrection {
    let editor: NSTextView
    /// The texts that the app heard since the control last showed the app's.
    let heard: [String]

    /// Whether the editor shows `value` and its history fits that. If not, the
    /// caller writes the text and drops the history.
    func show(_ value: String) -> Bool {
        guard let undo = editor.undoManager, let storage = editor.textStorage,
              undo.isUndoRegistrationEnabled, !undo.isUndoing, !undo.isRedoing else { return false }
        editor.breakUndoCoalescing()
        if value.utf16.count == editor.string.utf16.count {
            // Every range in the history still fits, so the steps stay as they are.
            undo.disableUndoRegistration()
            defer { undo.enableUndoRegistration() }
            return replace(with: value)
        }
        // To take back or redo a step moves the caret and ends a composition in
        // every control that it reaches, so the person has to be in this one.
        // `undo` closes the group of the event that made the edit, but no group within it.
        guard editor.window?.firstResponder === editor, undo.groupingLevel <= 1 else { return false }
        repeat {
            guard undo.canUndo else { return false }
            // The controls of a window share the history, and one event can edit
            // several, as a drag from one to another does.
            guard ChangedStorages.during({ undo.undo() }) == [ObjectIdentifier(storage)] else {
                undo.redo()
                return false
            }
        } while !Self.same(editor.string, value) && heard.contains { Self.same($0, editor.string) }
        if Self.same(editor.string, value) { return true }
        undo.beginUndoGrouping()
        defer {
            undo.endUndoGrouping()
            editor.breakUndoCoalescing()
        }
        return replace(with: value)
    }

    private static func same(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }

    /// Replace only what differs, as an edit of the editor's.
    private func replace(with value: String) -> Bool {
        guard let storage = editor.textStorage else { return false }
        let old = editor.string as NSString, new = value as NSString, shorter = min(old.length, new.length)
        var start = 0, end = 0
        while start < shorter, old.character(at: start) == new.character(at: start) { start += 1 }
        while end < shorter - start,
              old.character(at: old.length - 1 - end) == new.character(at: new.length - 1 - end) { end += 1 }
        // Both halves of a surrogate pair stay together.
        if start > 0, old.character(at: start - 1) & 0xFC00 == 0xD800 { start -= 1 }
        if end > 0, old.character(at: old.length - end) & 0xFC00 == 0xDC00 { end -= 1 }
        let range = NSRange(location: start, length: old.length - start - end)
        let written = NSRange(location: start, length: new.length - start - end)
        guard editor.shouldChangeText(in: range, replacementString: new.substring(with: written)) else { return false }
        storage.replaceCharacters(in: range, with: new.substring(with: written))
        storage.setAttributes(editor.typingAttributes, range: written)
        editor.didChangeText()
        return Self.same(editor.string, value)
    }
}

/// The texts that change while something runs.
@MainActor
private final class ChangedStorages {
    private var changed: Set<ObjectIdentifier> = []

    static func during(_ run: () -> Void) -> Set<ObjectIdentifier> {
        let storages = ChangedStorages()
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: nil
        ) { note in
            // A storage off the main thread belongs to no editor.
            guard Thread.isMainThread, let storage = note.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            let id = ObjectIdentifier(storage)
            MainActor.assumeIsolated { _ = storages.changed.insert(id) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        run()
        return storages.changed
    }
}

/// Drops the steps of one editor. The controls of a window share the history.
/// A step in the group of an event that isn't over goes when AppKit closes
/// that. Closed here, the group would be missing for the next edit of the event.
@MainActor
final class ForgottenSteps {
    private let editor: NSTextView
    private let storage: NSTextStorage
    private let undo: UndoManager
    private var observer: (any NSObjectProtocol)?

    private init(_ editor: NSTextView, _ storage: NSTextStorage, _ undo: UndoManager) {
        (self.editor, self.storage, self.undo) = (editor, storage, undo)
    }

    /// An editor asks its window for its history, and has none while the view around
    /// it is out of the window. `history` is the one that it had last.
    static func drop(of editor: NSTextView, in history: UndoManager?) {
        guard let undo = editor.undoManager ?? history, let storage = editor.textStorage else { return }
        let steps = ForgottenSteps(editor, storage, undo)
        editor.breakUndoCoalescing()
        guard undo.groupingLevel > 0 else { return steps.drop() }
        // The observer keeps `steps` until the group has closed.
        steps.observer = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidCloseUndoGroup, object: undo, queue: nil
        ) { _ in MainActor.assumeIsolated { steps.drop() } }
    }

    private func drop() {
        guard undo.groupingLevel == 0 else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        editor.breakUndoCoalescing()
        undo.removeAllActions(withTarget: storage)
    }
}
