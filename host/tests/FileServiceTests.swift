import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FileServiceTests {
    static let cases: [Case] = readCases + panelCases

    private static let readCases: [Case] = [
        Case("FileServiceTests.cancelInBatchAndReuseFileRequest") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let content: [UInt8] = [1, 2, 3, 4]
            try Data(content).write(to: url)
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                let entry = try require(host.fileEntry(url.path), "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                let token = RocBoxU64.value(of: box)
                @MainActor func read(start: UInt64) -> [UInt8] {
                    var body: [UInt8] = [1]
                    Wire.putU64(&body, start)
                    Wire.putU64(&body, 2)
                    Wire.putU64(&body, 2)
                    return ServiceTableTests.effect(3, kind: 11, handles: [token], body: body)
                }

                var submitted: [UInt64] = []
                files.didSubmitRead = { submitted.append($0.sequence) }
                host.apply([0] + read(start: 0) + ServiceTableTests.cancel(3) + read(start: 2), layout: false)
                try check(host.pending.requests == 1, "Reusing the ID leaked or undercounted a pending claim.")
                try MainLoop.wait { host.pending.requests == 0 }
                let reply = Wire.serviceAnswer(tag: 16, [3, 4], handleCount: 0, last: true)
                try check(submitted == [2] && ServiceTableTests.received == [.init(id: 3, bytes: reply)] && host.request(3) == nil,
                          "The cancelled read started on the file queue, answered, or kept its flight.")
            }
        },
    ]
    private static let panelCases: [Case] = [
        Case("FileServiceTests.retiredSheetDropsDeferredFilesBeforeSendingHandles") {
            try ServiceTableTests.recording(.core) { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.elem("ui-file-button", 11, in: 10)
                host.apply(batch)
                let retired = host.node(11)
                retired.listeners["change"] = (handler: 86, kind: 2, policies: 0)
                let path = "host/tests/corpus/todos-declarations.bin"
                host.turnQueue.beginApply()
                host.deliverFiles([path], type: "change", at: retired)
                host.turnQueue.endApply()
                host.apply([0] + AlertTests.remove(10))
                // Retain the old node and reuse its engine ID before the
                // posted retry runs. The original view is no longer mounted.
                host.apply(batch)
                try MainLoop.wait { host.pending.posted == 0 }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(!calls.prefix(count).contains(ROC_TEST_HANDLES),
                          "A file callback sent handles from a retired sheet to the replacement.")
                try check(host.node(11) !== retired, "The test did not reuse the file button's engine ID.")
            }
        },
        Case("FileServiceTests.nativeFilePanelsUseTheOriginAndPendingSaveFollowsItsOwner", instantSheets: true) {
            try ServiceTableTests.recording(.core) { host in
                let owner = host.primaryWindow
                let files = try require(host.fileService, "Missing file service.")
                owner.showsNativeSheetsForTests = true
                owner.window.makeKeyAndOrderFront(nil)
                defer { owner.window.orderOut(nil) }

                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.elem("ui-file-button", 11, in: 10)
                host.apply(batch)
                let sheet = try require(owner.drivenSheet?.content, "Missing sheet.")
                try waitForPanel("The form sheet did not attach.") { owner.window.attachedSheet === sheet.window }
                let picker = try require(host.node(11).view as? NSButton, "Missing file button.")
                var opening: NSOpenPanel?
                files.didShowOpenPanel = { opening = $0 }
                try check(picker.sendAction(picker.action, to: picker.target), "The file button lost its target.")
                let openPanel = try require(opening, "The file button did not open its panel.")
                try waitForPanel("The open panel did not attach to its originating sheet.") { openPanel.sheetParent === sheet.window }
                try check(owner.window.attachedSheet === sheet.window, "The open panel bypassed its originating sheet.")

                let entry = try require(host.fileEntry("host/tests/corpus/todos-declarations.bin"), "Missing test file.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, entry.size)
                Wire.putStr(&body, "Export")
                let command = ServiceTableTests.command(107, handles: [RocBoxU64.value(of: box)], body: body)
                var saving: NSSavePanel?
                files.didShowSavePanel = { saving = $0 }
                let input = QueuedEvent(node: 11, handler: 86, payload: [], sheetID: sheet.sheetID)
                openPanel.cancel(nil)
                try waitForPanel("The first open panel did not close.") { sheet.window.sheets.isEmpty }
                host.timed(.event, event: input) { [0] + command }
                try waitForPanel("The save panel did not attach to its originating sheet.") { saving?.sheetParent === sheet.window }
                saving?.cancel(nil)
                try waitForPanel("The first save panel did not close.") { sheet.window.sheets.isEmpty }
                saving = nil
                opening = nil
                try check(picker.sendAction(picker.action, to: picker.target), "The file button lost its target.")
                let secondOpen = try require(opening, "Missing the second open panel.")
                try waitForPanel("The second open panel did not attach.") { secondOpen.sheetParent === sheet.window }

                host.timed(.event, event: input) { [0] + command + AlertTests.remove(10) }
                try waitForPanel("The pending save did not attach to the surviving owner.") { saving?.sheetParent === owner.window }
                try check(secondOpen.sheetParent == nil && sheet.window.sheets.isEmpty,
                          "Retirement left the sheet's open panel attached.")
                let savePanel = try require(saving, "The save was lost when the sheet closed.")
                savePanel.cancel(nil)
                try waitForPanel("The final save panel did not close.") { owner.window.sheets.isEmpty }
            }
        },
    ]
    private static func waitForPanel(_ message: String, until done: () -> Bool) throws {
        do { try MainLoop.wait(until: done) }
        catch { throw CheckFailure(message: message, file: #filePath, line: #line) }
    }
}
