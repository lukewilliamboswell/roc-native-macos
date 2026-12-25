// Keys that a person typed for a control that has left the page since.

import AppKit
import HostCore

/// A key can come after the control that it was typed for has gone: it waited behind a gesture, or a
/// turn took so long that the person was ahead of it. The next control has the focus then, but nobody
/// chose it, so the key does nothing there. What it changes in the text that has gone, a sheet shows.
@MainActor
final class MissedKeys: NSObject, NSTextViewDelegate {
    private static let edits = ["insert", "delete", "move", "transpose", "yank"]
    private let old: EditableLabel.DraftSnapshot?
    private let inRow: Bool
    fileprivate let isText: Bool
    fileprivate let hasLines: Bool
    /// Does what the keys mean in a text, without a window.
    private var copy: NSTextView?

    init(of control: Node, _ editor: NSTextView?) {
        isText = editor != nil
        hasLines = control.name == "ui-text-area"
        inRow = LostEdit.isInRow(control)
        // Nobody may read what stands in a secure field, and the names in a token field are the app's already.
        switch control.name {
        case "ui-secure-field": old = nil
        case "ui-token-field": old = .init(finished: "")
        default: old = editor.map { .init($0) }
        }
    }

    /// No other command has a meaning without a window, and AppKit makes the alert sound for some.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let name = NSStringFromSelector(selector)
        return !Self.edits.contains(where: name.hasPrefix) || !textView.responds(to: selector)
    }

    /// False when nothing of the text can show the key.
    fileprivate func hear(_ event: NSEvent) -> Bool {
        guard let old else { return false }
        let text = copy ?? {
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 96))
            text.delegate = self
            text.isRichText = false
            text.isContinuousSpellCheckingEnabled = false
            text.isAutomaticTextCompletionEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            text.string = old.text
            text.setSelectedRange(old.selection)
            copy = text
            return text
        }()
        text.interpretKeyEvents([event])
        return true
    }

    /// What the keys made of the text, once. Nil if that is what it was, but for new lines.
    fileprivate func take() -> (draft: EditableLabel.DraftSnapshot, inRow: Bool)? {
        guard let old, let copy else { return nil }
        self.copy = nil
        func words(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "") }
        return words(copy.string).utf8.elementsEqual(words(old.text).utf8) ? nil : (.init(copy), inRow)
    }
}

extension Host {
    /// The person typed this key for a control that has lost the focus since, and they have chosen no
    /// other one. The commands of the window and the app go on. Nil for a key that goes on as any other.
    func missKey(_ event: NSEvent, name: String, code: String, flags: UInt8, for missed: MissedKeys?, in owner: WindowHost,
                 modal: Bool, menu: NSMenu?, using commands: any MenuCommands) -> KeyDelivery? {
        let chord = flags & 15, isText = missed?.isText == true
        if chord & 8 != 0 || name == "Escape" { return nil }
        if name == "Tab", chord != 0 || missed?.hasLines != true {
            guard chord == 0, owner.focusResponder != nil else { return nil }
            // It leads to the control behind the one that has gone, and that has the focus by now.
            if event.type == .keyDown { owner.keyFocus.choose() }
            return .prevented
        }
        let result = dispatchKey(event, name: name, code: code, flags: flags, target: nil, inText: isText, in: owner,
                                 modal: modal, menu: menu, using: commands)
        guard result == .appKit, event.type == .keyDown else { return result == .appKit ? .prevented : result }
        if !isText, hearInDocument(down: true, key: name, code: code, flags: flags, inText: false, scope: .afterResponder, in: owner) != nil {
            return .prevented
        }
        if let missed, name != "Enter" || missed.hasLines, missed.hear(event) {
            if !owner.missedKeys.contains(where: { $0 === missed }) { owner.missedKeys.append(missed) }
            showMissedKeysLater()
        } else {
            ignore("keydown", missed == nil ? .unavailable : .elementLeft, in: owner)
        }
        return .prevented
    }

    /// When AppKit has done with the key, and with those before it.
    func showMissedKeysLater() {
        guard windows.contains(where: { !$0.missedKeys.isEmpty }) else { return }
        post { [weak self] in
            guard let self, showMissedKeys() else { return }
            sync()
        }
    }

    /// The keys that wait can be for another control, so the sheet comes after them.
    /// Whether there is a text to show.
    @discardableResult func showMissedKeys() -> Bool {
        var shows = false
        for owner in windows where !owner.missedKeys.isEmpty && owner.pendingKeys.isEmpty {
            let all = owner.missedKeys
            owner.missedKeys = []
            for missed in all {
                guard let (draft, inRow) = missed.take() else { continue }
                lostEdit(draft, inRow: inRow, from: owner.window)
                shows = true
            }
        }
        return shows
    }
}

extension WindowHost {
    /// A press on the control that has the focus says that the person means it.
    func choosesFocus(_ event: NSEvent) {
        guard event.window === window, let view = focusResponder, let content = window.contentView,
              let hit = (content.superview ?? content).hitTest(event.locationInWindow) else { return }
        if hit.isDescendant(of: view) { keyFocus.choose() }
    }
}
