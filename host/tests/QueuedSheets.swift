import AppKit
@testable import RocHost

/// Keeps the order of a window's sheets as AppKit does, and opens none.
/// `AlertTests.nativeSheetsKeepTheSameOrder` compares the two.
@MainActor
final class QueuedSheets: SheetPresenting {
    private struct Sheet {
        let window: NSWindow
        let isCritical: Bool
        let ended: (NSApplication.ModalResponse) -> Void
    }

    private var queue: [Sheet] = []
    /// Every alert so far, also those that have ended.
    private(set) var alerts: [NSAlert] = []
    /// Runs while an alert opens, as the page can.
    var opening: ((NSAlert) -> Void)?
    var count: Int { queue.count }

    func attached(to owner: NSWindow) -> NSWindow? { (queue.last { $0.isCritical } ?? queue.first)?.window }

    func begin(_ sheet: NSWindow, on owner: NSWindow, ended: @escaping () -> Void) {
        queue.append(Sheet(window: sheet, isCritical: false) { _ in ended() })
    }

    func begin(_ alert: NSAlert, on owner: NSWindow, ended: @escaping (NSApplication.ModalResponse) -> Void) {
        alerts.append(alert)
        queue.append(Sheet(window: alert.window, isCritical: alert.alertStyle == .critical, ended: ended))
        opening?(alert)
    }

    func end(_ sheet: NSWindow, on owner: NSWindow) { end(sheet, .stop) }

    /// What a click on a button of the alert does.
    func answer(_ alert: NSAlert, button: Int = 0) {
        end(alert.window, NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + button))
    }

    /// AppKit also answers at once, before the sheet has moved away.
    private func end(_ window: NSWindow, _ response: NSApplication.ModalResponse) {
        guard let index = queue.firstIndex(where: { $0.window === window }) else { return }
        queue.remove(at: index).ended(response)
    }
}

/// Opens real sheets, and tells `QueuedSheets` the same.
@MainActor
final class ComparedSheets: SheetPresenting {
    private let native = NativeSheets()
    let queued = QueuedSheets()

    func attached(to owner: NSWindow) -> NSWindow? { native.attached(to: owner) }

    /// AppKit takes a moment to attach the next sheet.
    func agree(on owner: NSWindow) -> Bool { native.attached(to: owner) === queued.attached(to: owner) }

    func begin(_ sheet: NSWindow, on owner: NSWindow, ended: @escaping () -> Void) {
        queued.begin(sheet, on: owner) {}
        native.begin(sheet, on: owner, ended: ended)
    }

    func begin(_ alert: NSAlert, on owner: NSWindow, ended: @escaping (NSApplication.ModalResponse) -> Void) {
        queued.begin(alert, on: owner) { _ in }
        native.begin(alert, on: owner) { [queued] response in
            queued.end(alert.window, on: owner)
            ended(response)
        }
    }

    func end(_ sheet: NSWindow, on owner: NSWindow) {
        queued.end(sheet, on: owner)
        native.end(sheet, on: owner)
    }
}
