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
    private var nextReplies = [RocList]()
    /// The app's text for each edit, in the turn of that edit.
    var answer: ((String) -> String)?
    var window: NSWindow { host.primaryWindow.window }
    var editor: NSTextView? { editing.editor }

    static func listener(_ name: String, id: UInt32, policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, 1)
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, name)
        bytes.append(0)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    /// `edited` pairs the value with its listener as `Engine.attr_edited` does.
    init(kind: String, value: String, selection: String?, edited: Bool = false) throws {
        precondition(Self.current == nil)
        let policies: UInt32 = edited ? 64 : 0
        var batch: [UInt8] = [0] + AlertTests.elem(kind, 1, in: 0)
        batch += AlertTests.attr("value", value, at: 1)
        batch += AlertTests.attr("enabled", "true", at: 1)
        if let selection {
            batch += AlertTests.attr("selection", selection, at: 1)
            batch += Self.listener("edit", id: 2, policies: policies)
            batch += Self.listener("select", id: 3)
        } else {
            batch += Self.listener("input", id: 1, policies: policies)
        }
        host = HostSplitTests.makeHost()
        stub = HostSplitTests.mountStub(batch: batch)
        // `eventCall` can only set the reply to the next turn.
        stub.eventCommands = { _, _, payload, commands in
            MainActor.assumeIsolated {
                guard let fixture = TextFieldFixture.current, let answer = fixture.answer else { return }
                let text = String(decoding: payload.bytes, as: UTF8.self), value = answer(text)
                // The engine sends a value only if it isn't the edit's.
                commands.pointee = value == text ? .empty : fixture.reply(fixture.attributes(value, nil, false))
            }
        }
        stub.eventCall = { _, handler, payload in
            MainActor.assumeIsolated {
                if let fixture = TextFieldFixture.current {
                    let name = handler == 1 ? "input" : (handler == 2 ? "edit" : "select")
                    fixture.events.append((name, String(decoding: payload.bytes, as: UTF8.self)))
                    fixture.stub.event.cmds = fixture.nextReplies.isEmpty ? .empty : fixture.nextReplies.removeFirst()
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
        stub.event.cmds = reply(attributes(value, selection, selectionFirst))
        roc_test_engine_set_results(stub)
    }

    /// One reply for each of the next turns. Nil leaves the value alone.
    func respondInTurn(_ values: [String?]) {
        nextReplies = values.map { reply(attributes($0, nil, false)) }
        stub.event.cmds = nextReplies.removeFirst()
        roc_test_engine_set_results(stub)
    }

    private func reply(_ bytes: [UInt8]) -> RocList {
        let reply = bytes.isEmpty ? RocList.empty : RocList.ownedBytes(bytes)
        replies.append(reply)
        return reply
    }

    /// What AppKit does when the person types in the focused control.
    func type(_ text: String, at location: Int) throws {
        let editor = try require(editor, "Typing needs an editor.")
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func compose(_ text: String, at location: Int) throws {
        let editor = try require(editor, "Composing needs an editor.")
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                             replacementRange: editor.selectedRange())
        try check(editor.hasMarkedText(), "The text system did not compose marked text.")
    }

    /// Until the main queue runs, each edit waits for its turn.
    func holdTurns() { host.afterInput {} }

    func settle() throws { try MainLoop.wait { self.host.pending.posted == 0 } }
}
