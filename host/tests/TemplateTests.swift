import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum TemplateTests {
    static let cases: [Case] = [
        Case("TemplateTests.recordedTodosRow") {
            let template = Host.decodeTemplate(try corpusBytes("todos-row-template.bin"))
            defer { template.root.walk { $0.parent = nil } }
            guard case .element("ui-hstack") = template.root.kind else {
                throw CheckFailure(message: "Expected a horizontal stack at the template root.", file: #filePath, line: #line)
            }
            let children = template.root.children
            try check(children.count == 4, "Expected the checkbox, title, spacer and remove button.")
            try check(template.root.attrs["padding"] == "6 8 6 8", "The stack lost its fixed padding.")

            let kinds: [UInt8] = [2, 2, 3] + Array(repeating: 2, count: 10) + [1, 3]
            let paths = Array(repeating: [0], count: 3) + Array(repeating: [1], count: 10) + [[1, 0], [3]]
            let attributes: [String?] = [
                "title", "checked", nil, "text-style", "font-size", "weight", "design", "color",
                "overflow", "text-align", "width", "height", "squeeze", nil, nil,
            ]
            try check(template.holes.map(\.kind) == kinds, "The row's attribute, listener and text holes changed.")
            try check(template.holes.map(\.path) == paths, "The row's holes target the wrong paths.")
            try check(template.holes.map(\.attr) == attributes, "The row's holes target the wrong attributes.")
            try check(template.deferrable, "The row has no ID or ref holes that require immediate instantiation.")

            let change = children[0].listeners["change"]
            let click = children[3].listeners["click"]
            try check(change?.handler == 0 && change?.kind == 5 && change?.policies == 0, "The checkbox listener was decoded incorrectly.")
            try check(click?.handler == 1 && click?.kind == 10 && click?.policies == 0, "The remove button listener was decoded incorrectly.")
            try check(children[3].children.first?.text == "Remove", "The button lost its fixed text.")
        },
        Case("TemplateTests.removedRowsAreFreed") {
            try removedRowsAreFreed(in: "ui-vstack")
            try removedRowsAreFreed(in: "ui-list")
            try removedRowsAreFreed(in: "ui-list", shown: false)
            try removedRowsAreFreed(in: "ui-vstack", anchored: true)
        },
    ]

    /// A row in a stack is built at once, and one in a list when it is
    /// shown. The engine can remove an anchor in a row before the row.
    private static func removedRowsAreFreed(in parent: String, shown: Bool = true, anchored: Bool = false) throws {
        @MainActor final class Seen {
            weak var node: Node?
            weak var view: NSView?
            init(_ node: Node?) { (self.node, view) = (node, node?.view) }
        }
        try AlertTests.withHost { host in
            let list = parent == "ui-list"
            host.apply([0] + AlertTests.elem("ui-vstack", 1, in: 0) + AlertTests.elem(parent, 10, in: 1)
                       // Without a height the list shows no row by itself.
                       + (list ? AlertTests.attr("opening-height", "0", at: 10) : []))
            func name(_ word: String) -> [UInt8] {
                var bytes: [UInt8] = [0]
                Wire.putStr(&bytes, "")
                Wire.putStr(&bytes, word)
                return bytes
            }
            var empty: [UInt8] = [2]
            Wire.putStr(&empty, "")
            let slots: [UInt8] = [0, 0, anchored ? 2 : 1], label: [UInt8] = [0, 0, 1]
            var template: [UInt8] = [1]
            template += name(list ? "ui-row" : "ui-box")
            template += slots
            template.append(1)
            template += name("ui-text")
            template += label
            template += empty
            if anchored { template += empty }
            // The label's text, two values of the row itself, and the anchor's id.
            template += [anchored ? 4 : 3, 1, 2, 1, 0, 1, 0]
            for word in list ? ["selected", "kind"] : ["border", "radius"] { template += [2, 0] + name(word) }
            if anchored { template += [4, 1, 1, 1] }
            var batch: [UInt8] = [0, 7]
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, UInt32(template.count))
            host.apply(batch + template)

            var seen: [Seen] = []
            for id in UInt32(100)..<110 {
                try autoreleasepool {
                    var batch: [UInt8] = [0, 1]
                    for field in [id, 10, 0, 1] { Wire.putU32(&batch, field) }
                    Wire.putStr(&batch, "Name")
                    for value in list ? ["false", "item"] : ["none", "3"] {
                        batch.append(1)
                        Wire.putStr(&batch, value)
                    }
                    if anchored { Wire.putU32(&batch, id + 100) }
                    host.apply(batch)
                    let row = host.node(id)
                    if list {
                        try check(row.lazy != nil, "The row was built before the list showed it.")
                        if shown { host.realize(row) }
                    }
                    if anchored {
                        seen.append(Seen(host.node(id + 100)))
                        var write: [UInt8] = [0] + AlertTests.remove(id + 100) + [2]
                        Wire.putU32(&write, id)
                        write.append(0)
                        Wire.putStr(&write, "New name")
                        host.apply(write)
                    }
                    seen += [Seen(row), Seen(row.children.first)]
                    if shown {
                        let label = row.children.first
                        try check(label?.view != nil && label?.textContent == (anchored ? "New name" : "Name"),
                                  "The row in \(parent) has no label with its text.")
                    }
                    host.apply([0] + AlertTests.remove(id))
                }
            }
            let nodes = seen.count { $0.node != nil }, views = seen.count { $0.view != nil }
            try check(nodes == 0 && views == 0,
                      "After 10 rows of \(parent) were removed, \(nodes) of their nodes and \(views) of their views are still alive.")
        }
    }
}
