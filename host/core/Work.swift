import Foundation

package enum WorkOp: Int, CaseIterable {
    case rocTurn, commandBytes, viewCreate, viewRemove, attrApply, refresh, arrange
    case layoutPass, constraintPass, sizeRequest, fittingSize, viewMeasure, textLayout, windowResize, listReload, listRowReload, rowMaterialize, menuItemInsert, displayForced
    case analysisWake, textDraw, inputIgnored

    package var name: String {
        switch self {
        case .rocTurn: "roc-turn"
        case .commandBytes: "command-bytes"
        case .viewCreate: "view-create"
        case .viewRemove: "view-remove"
        case .attrApply: "attr-apply"
        case .refresh: "refresh"
        case .arrange: "arrange"
        case .layoutPass: "layout-pass"
        case .constraintPass: "constraint-pass"
        case .sizeRequest: "size-request"
        case .fittingSize: "fitting-size"
        case .viewMeasure: "view-measure"
        case .textLayout: "text-layout"
        case .windowResize: "window-resize"
        case .listReload: "list-reload"
        case .listRowReload: "list-row-reload"
        case .rowMaterialize: "row-materialize"
        case .menuItemInsert: "menu-item-insert"
        case .displayForced: "display-forced"
        case .analysisWake: "analysis-wake"
        case .textDraw: "text-draw"
        case .inputIgnored: "input-ignored"
        }
    }
}

/// Inline, main-thread totals. Taking a snapshot copies only the counters.
package struct WorkCounters {
    package var rocTurn: Int64 = 0
    package var commandBytes: Int64 = 0
    package var viewCreate: Int64 = 0
    package var viewRemove: Int64 = 0
    package var attrApply: Int64 = 0
    package var refresh: Int64 = 0
    package var arrange: Int64 = 0
    package var layoutPass: Int64 = 0
    /// Counted for a spec, a recording or the sentry (`LayoutCounts`).
    var constraintPass: Int64 = 0
    var sizeRequest: Int64 = 0
    /// Views AppKit solved for a fitting size: the measured view and every
    /// view below it.
    package var viewMeasure: Int64 = 0
    /// UTF-16 units of label text given to AppKit for their size.
    var textLayout: Int64 = 0
    package var fittingSize: Int64 = 0
    package var windowResize: Int64 = 0
    package var listReload: Int64 = 0
    package var listRowReload: Int64 = 0
    package var rowMaterialize: Int64 = 0
    package var menuItemInsert: Int64 = 0
    package var displayForced: Int64 = 0
    package var analysisWake: Int64 = 0
    /// UTF-16 units of long labels given to AppKit to draw them.
    package var textDraw: Int64 = 0
    /// What a person did that the app could not hear any more.
    package var inputIgnored: Int64 = 0

    package init(rocTurn: Int64 = 0, commandBytes: Int64 = 0, viewCreate: Int64 = 0, viewRemove: Int64 = 0,
                 attrApply: Int64 = 0, refresh: Int64 = 0, arrange: Int64 = 0, layoutPass: Int64 = 0,
                 constraintPass: Int64 = 0, sizeRequest: Int64 = 0, viewMeasure: Int64 = 0, textLayout: Int64 = 0,
                 fittingSize: Int64 = 0, windowResize: Int64 = 0,
                 listReload: Int64 = 0, listRowReload: Int64 = 0, rowMaterialize: Int64 = 0,
                 menuItemInsert: Int64 = 0, displayForced: Int64 = 0, analysisWake: Int64 = 0, textDraw: Int64 = 0) {
        self.rocTurn = rocTurn
        self.commandBytes = commandBytes
        self.viewCreate = viewCreate
        self.viewRemove = viewRemove
        self.attrApply = attrApply
        self.refresh = refresh
        self.arrange = arrange
        self.layoutPass = layoutPass
        self.constraintPass = constraintPass
        self.sizeRequest = sizeRequest
        self.viewMeasure = viewMeasure
        self.textLayout = textLayout
        self.fittingSize = fittingSize
        self.windowResize = windowResize
        self.listReload = listReload
        self.listRowReload = listRowReload
        self.rowMaterialize = rowMaterialize
        self.menuItemInsert = menuItemInsert
        self.displayForced = displayForced
        self.analysisWake = analysisWake
        self.textDraw = textDraw
    }

    package subscript(op: WorkOp) -> Int64 {
        get {
            switch op {
            case .rocTurn: rocTurn
            case .commandBytes: commandBytes
            case .viewCreate: viewCreate
            case .viewRemove: viewRemove
            case .attrApply: attrApply
            case .refresh: refresh
            case .arrange: arrange
            case .layoutPass: layoutPass
            case .constraintPass: constraintPass
            case .sizeRequest: sizeRequest
            case .fittingSize: fittingSize
            case .viewMeasure: viewMeasure
            case .textLayout: textLayout
            case .windowResize: windowResize
            case .listReload: listReload
            case .listRowReload: listRowReload
            case .rowMaterialize: rowMaterialize
            case .menuItemInsert: menuItemInsert
            case .displayForced: displayForced
            case .analysisWake: analysisWake
            case .textDraw: textDraw
            case .inputIgnored: inputIgnored
            }
        }
        set {
            switch op {
            case .rocTurn: rocTurn = newValue
            case .commandBytes: commandBytes = newValue
            case .viewCreate: viewCreate = newValue
            case .viewRemove: viewRemove = newValue
            case .attrApply: attrApply = newValue
            case .refresh: refresh = newValue
            case .arrange: arrange = newValue
            case .layoutPass: layoutPass = newValue
            case .constraintPass: constraintPass = newValue
            case .sizeRequest: sizeRequest = newValue
            case .fittingSize: fittingSize = newValue
            case .viewMeasure: viewMeasure = newValue
            case .textLayout: textLayout = newValue
            case .windowResize: windowResize = newValue
            case .listReload: listReload = newValue
            case .listRowReload: listRowReload = newValue
            case .rowMaterialize: rowMaterialize = newValue
            case .menuItemInsert: menuItemInsert = newValue
            case .displayForced: displayForced = newValue
            case .analysisWake: analysisWake = newValue
            case .textDraw: textDraw = newValue
            case .inputIgnored: inputIgnored = newValue
            }
        }
    }

    package var liveViews: Int64 { max(0, viewCreate - viewRemove) }

    package static func delta(from before: Self, to after: Self) -> Self {
        var result = Self()
        for op in WorkOp.allCases {
            result[op] = max(0, after[op] - before[op])
        }
        return result
    }

    package mutating func add(_ other: Self) {
        for op in WorkOp.allCases { self[op] += other[op] }
    }
}

/// The same rules apply to a live pass and to its row in the writer.
package enum WorkBudget {
    static let judged: [WorkOp] = [
        .viewCreate, .viewRemove, .attrApply, .refresh, .arrange,
        .fittingSize, .windowResize, .listReload, .listRowReload, .rowMaterialize, .menuItemInsert,
    ]
    /// AppKit's own work. The manual gives its allowance and the reasons
    /// (docs/checking.adoc, "Watch a running app's budget").
    package static let layout: [WorkOp] = [.constraintPass, .sizeRequest]
    /// Work that no change in the app asks for. It has rows of its own.
    package static let idle: [WorkOp] = layout + ofNoUpdate
    /// Work whose moment the app doesn't choose, so neither an update nor a
    /// step of a spec counts it.
    package static let ofNoUpdate: [WorkOp] = [.analysisWake, .textDraw]

    package struct Finding: Equatable {
        package let op: WorkOp
        package let value: Int64
        package let allowance: Int64
    }

    package static func judge(_ work: WorkCounters, changed: Int64, removed: Int64 = 0, views: Int64, mount: Bool) -> [Finding] {
        guard !mount else { return [] }
        func sum(_ a: Int64, _ b: Int64) -> Int64 { a > .max - b ? .max : a + b }
        let nodes = sum(changed, removed)
        func each(_ count: Int64) -> Int64 { nodes > .max / count ? .max : max(256, count * nodes) }
        let limit = each(16)
        var findings: [Finding] = []
        for op in judged {
            let allowance = op == .attrApply ? each(8) : limit
            if work[op] > allowance {
                findings.append(Finding(op: op, value: work[op], allowance: allowance))
            }
        }
        let held = sum(views, work.viewRemove)
        for op in layout {
            let base = op == .sizeRequest ? limit : 256
            let allowance = sum(base, held > .max / 4 ? .max : 4 * held)
            if work[op] > allowance {
                findings.append(Finding(op: op, value: work[op], allowance: allowance))
            }
        }
        return findings
    }

    /// A line reports the worst counter. Count only findings that the reader
    /// did not see.
    package struct Limiter {
        private var last: UInt64?
        private var held = 0

        package init(last: UInt64? = nil, held: Int = 0) {
            self.last = last
            self.held = held
        }

        package mutating func report(at now: UInt64, count: Int) -> Int? {
            guard count > 0 else { return nil }
            if let last, now < last || now - last < 1_000_000_000 {
                held += count
                return nil
            }
            let previous = held
            last = now
            held = count - 1
            return previous
        }
    }
}

/// Cumulative main-thread phase timings sampled at the start of a spec action.
package struct SpecStepStart {
    package let time: Int64
    package let engine: Int64
    package let apply: Int64
    package let layout: Int64

    package init(time: Int64, engine: Int64, apply: Int64, layout: Int64) {
        self.time = time
        self.engine = engine
        self.apply = apply
        self.layout = layout
    }
}
