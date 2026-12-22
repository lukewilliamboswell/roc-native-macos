import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// A real field, editor and listener using one controlled reply per turn.
/// Tests keep the response buffers alive for the stub's borrowed results.
@MainActor
final class TextFieldFixture {
    private static weak var current: TextFieldFixture?
    let host: Host
    let node: Node
    let editing: TextEditing
    private(set) var events: [(name: String, payload: String)] = []
    private var stub: EngineStubResults
    private var replies = [RocList]()
    var window: NSWindow { host.primaryWindow.window }
    var editor: NSTextView? { editing.editor }

    private static func listener(_ name: String, id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, 1)
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, name)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    init(kind: String, value: String, selection: String?) throws {
        precondition(Self.current == nil)
        var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
        batch += AlertTests.attr("value", value, at: 1)
        batch += AlertTests.attr("enabled", "true", at: 1)
        if let selection {
            batch += AlertTests.attr("selection", selection, at: 1)
            batch += Self.listener("edit", id: 2)
            batch += Self.listener("select", id: 3)
        } else {
            batch += Self.listener("input", id: 1)
        }
        host = HostSplitTests.makeHost()
        stub = HostSplitTests.mountStub(batch: batch)
        stub.eventCall = { _, handler, payload in
            MainActor.assumeIsolated {
                if let fixture = TextFieldFixture.current {
                    let name = handler == 1 ? "input" : (handler == 2 ? "edit" : "select")
                    fixture.events.append((name, String(decoding: payload.bytes, as: UTF8.self)))
                    fixture.stub.event.cmds = .empty
                    roc_test_engine_set_results(fixture.stub)
                }
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        host.start()
        node = host.node(1)
        editing = try require(host.textEditing(node), "The field did not register for editing.")
        Self.current = self
    }

    func stop() {
        host.stop()
        Self.current = nil
        roc_test_engine_reset()
        for reply in replies { reply.releaseBytes() }
        stub.keys.releaseBytes()
        stub.`init`.cmds.releaseBytes()
    }

    @discardableResult
    func focus() throws -> NSTextView {
        try check(host.primaryWindow.focus(node), "The field did not accept focus.")
        return try require(editor, "A focused field needs an editor.")
    }

    func blur() { _ = window.makeFirstResponder(nil) }
    func remove() { host.apply([0] + AlertTests.remove(1)) }

    private func attributes(_ value: String?, _ selection: String?, _ selectionFirst: Bool) -> [UInt8] {
        let text = value.map { AlertTests.attr("value", $0, at: 1) } ?? []
        let range = selection.map { AlertTests.attr("selection", $0, at: 1) } ?? []
        return text.isEmpty && range.isEmpty ? [] : [0] + (selectionFirst ? range + text : text + range)
    }

    func apply(value: String? = nil, selection: String? = nil, selectionFirst: Bool = false) {
        host.apply(attributes(value, selection, selectionFirst))
    }

    func respond(value: String? = nil, selection: String? = nil, selectionFirst: Bool = false) {
        let bytes = attributes(value, selection, selectionFirst)
        let reply = bytes.isEmpty ? RocList.empty : RocList.ownedBytes(bytes)
        replies.append(reply)
        stub.event.cmds = reply
        roc_test_engine_set_results(stub)
    }
}
