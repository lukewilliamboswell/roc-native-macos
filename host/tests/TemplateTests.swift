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
    ]
}
