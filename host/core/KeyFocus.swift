import Foundation

/// The responder and raw key loop are provided by the window. The policy
/// neither interprets native key events nor retains unmounted controls.
@MainActor
package protocol FocusWindow: AnyObject {
    var currentFocus: NSObject? { get }
    func focusOrder() -> [NSObject]
    func canRestoreFocus(_ view: NSObject) -> Bool
    func selectFocusedText()
    @discardableResult func restoreFocus(_ view: NSObject?) -> Bool
}

@MainActor
package final class KeyFocus {

    package init() {}
    fileprivate struct Reference {
        weak var view: NSObject?
    }

    package struct Recovery {
        fileprivate let responder: Reference
        fileprivate let following: [Reference]
        fileprivate let focusRevision: UInt64
    }

    package enum Operation {
        case focus, blur, selectText

        package init?(wire: UInt8) {
            switch wire {
            case 1, 5: self = .focus
            case 2: self = .blur
            case 3: self = .selectText
            default: return nil
            }
        }
    }

    private struct Request {
        let operation: Operation
        let target: () -> NSObject?
    }

    private var pending: [Request] = []
    private var removal: Recovery?
    private var sheet: Recovery?
    package private(set) var focusRevision: UInt64 = 0

    var fallback: NSObject? { (sheet ?? removal)?.following.first?.view }

    /// Save the old order before AppKit detaches or disables the responder.
    /// Keep the whole suffix so later edits in the batch can take out the
    /// first candidate as well. Wrap once to the beginning of the loop.
    package func forget(in window: any FocusWindow, contains: (NSObject) -> Bool) {
        guard sheet == nil, removal == nil, let responder = window.currentFocus, contains(responder) else { return }
        removal = recovery(responder, in: window, excluding: contains)
    }

    /// A native divider previews collapse before Roc accepts or declines it.
    /// Keep its snapshot separate from recovery for a running Roc turn.
    package func capture(in window: any FocusWindow, contains: (NSObject) -> Bool) -> Recovery? {
        guard sheet == nil, let responder = window.currentFocus, contains(responder) else { return nil }
        return recovery(responder, in: window, excluding: { _ in false })
    }

    package func resume(_ recovery: Recovery) {
        guard sheet == nil, removal == nil, recovery.focusRevision == focusRevision else { return }
        removal = recovery
    }

    /// What has the keyboard, or gets it back when a sheet or this turn ends.
    package func holder(in window: any FocusWindow) -> NSObject? {
        if let sheet { return sheet.responder.view }
        return removal?.responder.view ?? window.currentFocus
    }

    /// The page has built the control anew, so the focus goes back to that one.
    package func passOn(from old: NSObject, to new: NSObject) {
        func follow(_ recovery: Recovery?) -> Recovery? {
            guard let recovery, recovery.responder.view === old else { return recovery }
            return Recovery(responder: Reference(view: new), following: recovery.following, focusRevision: recovery.focusRevision)
        }
        (sheet, removal) = (follow(sheet), follow(removal))
    }

    package func request(_ operation: Operation, target: @escaping () -> NSObject?) {
        pending.append(Request(operation: operation, target: target))
    }

    package func sync(in window: any FocusWindow) {
        let requests = pending
        pending.removeAll()
        guard sheet == nil else { return }
        if let removal {
            self.removal = nil
            restore(removal, in: window)
        }
        for request in requests {
            guard let target = request.target() else { continue }
            switch request.operation {
            case .focus, .selectText:
                guard window.restoreFocus(target) else { continue }
                cancelRecovery()
                if request.operation == .selectText { window.selectFocusedText() }
            case .blur:
                if window.currentFocus === target, window.restoreFocus(nil) { cancelRecovery() }
            }
        }
    }

    package func beginSheet(in window: any FocusWindow, opener: NSObject? = nil) {
        guard sheet == nil else { return }
        if let opener {
            sheet = recovery(opener, in: window, excluding: { _ in false })
        } else if let removal {
            sheet = removal
        } else if let responder = window.currentFocus {
            sheet = recovery(responder, in: window, excluding: { _ in false })
        } else {
            sheet = Recovery(responder: Reference(view: nil), following: [], focusRevision: focusRevision)
        }
        cancelRecovery()
    }

    package func endSheet(in window: any FocusWindow) {
        guard let sheet else { return }
        self.sheet = nil
        restore(sheet, in: window)
    }

    package func cancelRecovery() {
        removal = nil
        // A successful explicit action also supersedes a divider snapshot.
        focusRevision &+= 1
    }

    package func reset() {
        pending.removeAll()
        cancelRecovery()
        sheet = nil
    }

    private func recovery(_ responder: NSObject, in window: any FocusWindow,
                          excluding: (NSObject) -> Bool) -> Recovery {
        let loop = window.focusOrder()
        var split = 0
        for (index, view) in loop.enumerated() where view === responder {
            split = index + 1
            break
        }
        var following: [Reference] = []
        for offset in loop.indices {
            let view = loop[(split + offset) % loop.count]
            if view !== responder, !excluding(view) { following.append(Reference(view: view)) }
        }
        return Recovery(responder: Reference(view: responder), following: following, focusRevision: focusRevision)
    }

    private func restore(_ state: Recovery, in window: any FocusWindow) {
        if let view = state.responder.view, window.canRestoreFocus(view) {
            if let current = window.currentFocus, current === view { return }
            if window.restoreFocus(view) { return }
        }
        for reference in state.following {
            if let view = reference.view, window.canRestoreFocus(view), window.restoreFocus(view) { return }
        }
        window.restoreFocus(nil)
    }
}
