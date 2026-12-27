import Foundation
import Synchronization

package enum WorkOp: Int, CaseIterable {
    case rocTurn, commandBytes, viewCreate, viewRemove, attrApply, refresh, arrange
    case layoutPass, constraintPass, sizeRequest, fittingSize, viewMeasure, textLayout, windowResize, listReload, listRowReload, rowMaterialize, menuItemInsert, displayForced
    case analysisWake, textDraw, inputIgnored, gestureOverdue
    case fileOpen, fileRead, fileReadBytes, updateSent, updateGiven, updateWait, progressMade, progressGiven, mainWake, wakeWithoutTurn, windowClose, queueVisit, readersTested, pictureDecode, markDraw, requestBytes, shortcutVisit, rowHeight
    case databaseStep, databasePrepare, databaseRow
    case tcpReceive, tcpReceiveBytes, tcpSend, tcpSendBytes, lineCopyBytes, lineSearchBytes
    case entryScan, pasteboardRead
    case printWord, printPage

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
        case .gestureOverdue: "gesture-overdue"
        case .fileOpen: "file-open"
        case .fileRead: "file-read"
        case .fileReadBytes: "file-read-bytes"
        case .updateSent: "update-sent"
        case .updateGiven: "update-given"
        case .updateWait: "update-wait"
        case .progressMade: "progress-made"
        case .progressGiven: "progress-given"
        case .mainWake: "main-wake"
        case .wakeWithoutTurn: "wake-without-turn"
        case .windowClose: "window-close"
        case .queueVisit: "queue-visit"
        case .readersTested: "readers-tested"
        case .pictureDecode: "picture-decode"
        case .markDraw: "mark-draw"
        case .requestBytes: "request-bytes"
        case .shortcutVisit: "shortcut-visit"
        case .rowHeight: "row-height"
        case .databaseStep: "database-step"
        case .databasePrepare: "database-prepare"
        case .databaseRow: "database-row"
        case .tcpReceive: "tcp-receive"
        case .tcpReceiveBytes: "tcp-receive-bytes"
        case .tcpSend: "tcp-send"
        case .tcpSendBytes: "tcp-send-bytes"
        case .lineCopyBytes: "line-copy-bytes"
        case .lineSearchBytes: "line-search-bytes"
        case .entryScan: "entry-scan"
        case .printWord: "print-word"
        case .printPage: "print-page"
        case .pasteboardRead: "pasteboard-read"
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
    /// Gestures on a list that the app took too long to decide.
    package var gestureOverdue: Int64 = 0
    /// Files the host opened for the app.
    package var fileOpen: Int64 = 0
    /// Calls that read from a file.
    package var fileRead: Int64 = 0
    package var fileReadBytes: Int64 = 0
    /// Updates that streams sent, those that the page was given, and how often a
    /// job waited because the page had too many to read.
    package var updateSent: Int64 = 0
    package var updateGiven: Int64 = 0
    package var updateWait: Int64 = 0
    /// Reports of progress that jobs made, and those that the page was given.
    package var progressMade: Int64 = 0
    package var progressGiven: Int64 = 0
    /// Times the main thread ran something for a request after the turn that
    /// made it. A run that serves several requests counts for the first.
    package var mainWake: Int64 = 0
    /// Times a timer or a callback of the host ran and changed nothing.
    package var wakeWithoutTurn: Int64 = 0
    package var windowClose: Int64 = 0
    /// Events and answers taken from the queue of turns or from a group of
    /// answers, or looked at there (`CountedQueue`).
    package var queueVisit: Int64 = 0
    /// Readers that the engine went over to find those that a turn reached.
    package var readersTested: Int64 = 0
    /// Times a picture of an asset was decoded for a view.
    package var pictureDecode: Int64 = 0
    /// Marks that surfaces which draw on demand drew on the main thread.
    package var markDraw: Int64 = 0
    /// Bytes of the requests that the page sent to services, without their handles.
    package var requestBytes: Int64 = 0
    /// Document key handlers that the host went over to mount or release one,
    /// or to find those that hear a key (`ShortcutIndex`).
    package var shortcutVisit: Int64 = 0
    /// Times AppKit asked for the height of a row.
    package var rowHeight: Int64 = 0
    /// Steps of SQLite's machine in the app's statements.
    package var databaseStep: Int64 = 0
    /// Statements of the app that SQLite compiled.
    package var databasePrepare: Int64 = 0
    /// Rows read from a database.
    package var databaseRow: Int64 = 0
    /// Times a job asked macOS for bytes of a connection, and the bytes that it read.
    package var tcpReceive: Int64 = 0
    package var tcpReceiveBytes: Int64 = 0
    /// Pieces that a job gave macOS to send, and their bytes.
    package var tcpSend: Int64 = 0
    package var tcpSendBytes: Int64 = 0
    package var lineCopyBytes: Int64 = 0
    package var lineSearchBytes: Int64 = 0
    package var entryScan: Int64 = 0
    package var printWord: Int64 = 0
    package var printPage: Int64 = 0
    package var pasteboardRead: Int64 = 0

    package init(rocTurn: Int64 = 0, commandBytes: Int64 = 0, viewCreate: Int64 = 0, viewRemove: Int64 = 0,
                 attrApply: Int64 = 0, refresh: Int64 = 0, arrange: Int64 = 0, layoutPass: Int64 = 0,
                 constraintPass: Int64 = 0, sizeRequest: Int64 = 0, viewMeasure: Int64 = 0, textLayout: Int64 = 0,
                 fittingSize: Int64 = 0, windowResize: Int64 = 0,
                 listReload: Int64 = 0, listRowReload: Int64 = 0, rowMaterialize: Int64 = 0,
                 menuItemInsert: Int64 = 0, displayForced: Int64 = 0, analysisWake: Int64 = 0, textDraw: Int64 = 0,
                 fileOpen: Int64 = 0, fileRead: Int64 = 0, fileReadBytes: Int64 = 0,
                 updateSent: Int64 = 0, updateGiven: Int64 = 0, updateWait: Int64 = 0, progressMade: Int64 = 0, progressGiven: Int64 = 0, mainWake: Int64 = 0, requestBytes: Int64 = 0,
                 wakeWithoutTurn: Int64 = 0, databaseStep: Int64 = 0, databasePrepare: Int64 = 0,
                 databaseRow: Int64 = 0, tcpReceive: Int64 = 0, tcpReceiveBytes: Int64 = 0, tcpSend: Int64 = 0,
                 tcpSendBytes: Int64 = 0, lineCopyBytes: Int64 = 0, lineSearchBytes: Int64 = 0, entryScan: Int64 = 0,
                 pasteboardRead: Int64 = 0, printWord: Int64 = 0, printPage: Int64 = 0) {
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
        self.fileOpen = fileOpen
        self.fileRead = fileRead
        self.fileReadBytes = fileReadBytes
        self.updateSent = updateSent
        self.updateGiven = updateGiven
        self.updateWait = updateWait
        self.progressMade = progressMade
        self.progressGiven = progressGiven
        self.mainWake = mainWake
        self.wakeWithoutTurn = wakeWithoutTurn
        self.requestBytes = requestBytes
        self.databaseStep = databaseStep
        self.databasePrepare = databasePrepare
        self.databaseRow = databaseRow
        self.tcpReceive = tcpReceive
        self.tcpReceiveBytes = tcpReceiveBytes
        self.tcpSend = tcpSend
        self.tcpSendBytes = tcpSendBytes
        self.lineCopyBytes = lineCopyBytes
        self.lineSearchBytes = lineSearchBytes
        self.entryScan = entryScan
        self.printWord = printWord
        self.printPage = printPage
        self.pasteboardRead = pasteboardRead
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
            case .gestureOverdue: gestureOverdue
            case .fileOpen: fileOpen
            case .fileRead: fileRead
            case .fileReadBytes: fileReadBytes
            case .updateSent: updateSent
            case .updateGiven: updateGiven
            case .updateWait: updateWait
            case .progressMade: progressMade
            case .progressGiven: progressGiven
            case .mainWake: mainWake
            case .wakeWithoutTurn: wakeWithoutTurn
            case .windowClose: windowClose
            case .queueVisit: queueVisit
            case .readersTested: readersTested
            case .pictureDecode: pictureDecode
            case .markDraw: markDraw
            case .requestBytes: requestBytes
            case .shortcutVisit: shortcutVisit
            case .rowHeight: rowHeight
            case .databaseStep: databaseStep
            case .databasePrepare: databasePrepare
            case .databaseRow: databaseRow
            case .tcpReceive: tcpReceive
            case .tcpReceiveBytes: tcpReceiveBytes
            case .tcpSend: tcpSend
            case .tcpSendBytes: tcpSendBytes
            case .lineCopyBytes: lineCopyBytes
            case .lineSearchBytes: lineSearchBytes
            case .entryScan: entryScan
            case .printWord: printWord
            case .printPage: printPage
            case .pasteboardRead: pasteboardRead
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
            case .gestureOverdue: gestureOverdue = newValue
            case .fileOpen: fileOpen = newValue
            case .fileRead: fileRead = newValue
            case .fileReadBytes: fileReadBytes = newValue
            case .updateSent: updateSent = newValue
            case .updateGiven: updateGiven = newValue
            case .updateWait: updateWait = newValue
            case .progressMade: progressMade = newValue
            case .progressGiven: progressGiven = newValue
            case .mainWake: mainWake = newValue
            case .wakeWithoutTurn: wakeWithoutTurn = newValue
            case .windowClose: windowClose = newValue
            case .queueVisit: queueVisit = newValue
            case .readersTested: readersTested = newValue
            case .pictureDecode: pictureDecode = newValue
            case .markDraw: markDraw = newValue
            case .requestBytes: requestBytes = newValue
            case .shortcutVisit: shortcutVisit = newValue
            case .rowHeight: rowHeight = newValue
            case .databaseStep: databaseStep = newValue
            case .databasePrepare: databasePrepare = newValue
            case .databaseRow: databaseRow = newValue
            case .tcpReceive: tcpReceive = newValue
            case .tcpReceiveBytes: tcpReceiveBytes = newValue
            case .tcpSend: tcpSend = newValue
            case .tcpSendBytes: tcpSendBytes = newValue
            case .lineCopyBytes: lineCopyBytes = newValue
            case .lineSearchBytes: lineSearchBytes = newValue
            case .entryScan: entryScan = newValue
            case .printWord: printWord = newValue
            case .printPage: printPage = newValue
            case .pasteboardRead: pasteboardRead = newValue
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

    package var isZero: Bool { WorkOp.allCases.allSatisfy { self[$0] == 0 } }
}

/// Counts of what requests do, on whichever threads that is.
package final class RequestCounts: Sendable {
    private let fileOpen = Atomic<Int64>(0)
    private let fileRead = Atomic<Int64>(0)
    private let fileReadBytes = Atomic<Int64>(0)
    private let updateSent = Atomic<Int64>(0)
    private let updateGiven = Atomic<Int64>(0)
    private let updateWait = Atomic<Int64>(0)
    private let progressMade = Atomic<Int64>(0)
    private let progressGiven = Atomic<Int64>(0)
    private let mainWake = Atomic<Int64>(0)
    private let requestBytes = Atomic<Int64>(0)
    private let databaseStep = Atomic<Int64>(0)
    private let databasePrepare = Atomic<Int64>(0)
    private let databaseRow = Atomic<Int64>(0)
    private let tcpReceive = Atomic<Int64>(0)
    private let tcpReceiveBytes = Atomic<Int64>(0)
    private let tcpSend = Atomic<Int64>(0)
    private let tcpSendBytes = Atomic<Int64>(0)
    private let lineCopyBytes = Atomic<Int64>(0)
    private let lineSearchBytes = Atomic<Int64>(0)
    private let entryScan = Atomic<Int64>(0)
    private let printWord = Atomic<Int64>(0)
    private let printPage = Atomic<Int64>(0)

    package init() {}

    fileprivate func count(_ op: WorkOp, by amount: Int) {
        let amount = Int64(amount)
        switch op {
        case .fileOpen: fileOpen.add(amount, ordering: .relaxed)
        case .fileRead: fileRead.add(amount, ordering: .relaxed)
        case .fileReadBytes: fileReadBytes.add(amount, ordering: .relaxed)
        case .updateSent: updateSent.add(amount, ordering: .relaxed)
        case .updateGiven: updateGiven.add(amount, ordering: .relaxed)
        case .updateWait: updateWait.add(amount, ordering: .relaxed)
        case .progressMade: progressMade.add(amount, ordering: .relaxed)
        case .progressGiven: progressGiven.add(amount, ordering: .relaxed)
        case .mainWake: mainWake.add(amount, ordering: .relaxed)
        case .requestBytes: requestBytes.add(amount, ordering: .relaxed)
        case .databaseStep: databaseStep.add(amount, ordering: .relaxed)
        case .databasePrepare: databasePrepare.add(amount, ordering: .relaxed)
        case .databaseRow: databaseRow.add(amount, ordering: .relaxed)
        case .tcpReceive: tcpReceive.add(amount, ordering: .relaxed)
        case .tcpReceiveBytes: tcpReceiveBytes.add(amount, ordering: .relaxed)
        case .tcpSend: tcpSend.add(amount, ordering: .relaxed)
        case .tcpSendBytes: tcpSendBytes.add(amount, ordering: .relaxed)
        case .lineCopyBytes: lineCopyBytes.add(amount, ordering: .relaxed)
        case .lineSearchBytes: lineSearchBytes.add(amount, ordering: .relaxed)
        case .entryScan: entryScan.add(amount, ordering: .relaxed)
        case .printWord: printWord.add(amount, ordering: .relaxed)
        case .printPage: printPage.add(amount, ordering: .relaxed)
        default: fatal("a request does not count \(op.name)")
        }
    }

    fileprivate func add(_ work: WorkCounters) {
        for op in WorkOp.allCases where work[op] != 0 { count(op, by: Int(work[op])) }
    }

    package func read() -> WorkCounters {
        WorkCounters(fileOpen: fileOpen.load(ordering: .relaxed), fileRead: fileRead.load(ordering: .relaxed),
                     fileReadBytes: fileReadBytes.load(ordering: .relaxed), updateSent: updateSent.load(ordering: .relaxed),
                     updateGiven: updateGiven.load(ordering: .relaxed), updateWait: updateWait.load(ordering: .relaxed),
                     progressMade: progressMade.load(ordering: .relaxed), progressGiven: progressGiven.load(ordering: .relaxed), mainWake: mainWake.load(ordering: .relaxed), requestBytes: requestBytes.load(ordering: .relaxed),
                     databaseStep: databaseStep.load(ordering: .relaxed), databasePrepare: databasePrepare.load(ordering: .relaxed),
                     databaseRow: databaseRow.load(ordering: .relaxed),
                     tcpReceive: tcpReceive.load(ordering: .relaxed), tcpReceiveBytes: tcpReceiveBytes.load(ordering: .relaxed),
                     tcpSend: tcpSend.load(ordering: .relaxed), tcpSendBytes: tcpSendBytes.load(ordering: .relaxed),
                     lineCopyBytes: lineCopyBytes.load(ordering: .relaxed), lineSearchBytes: lineSearchBytes.load(ordering: .relaxed),
                     entryScan: entryScan.load(ordering: .relaxed), printWord: printWord.load(ordering: .relaxed), printPage: printPage.load(ordering: .relaxed))
    }

    /// The counts since the last call.
    fileprivate func take() -> WorkCounters {
        WorkCounters(fileOpen: fileOpen.exchange(0, ordering: .relaxed), fileRead: fileRead.exchange(0, ordering: .relaxed),
                     fileReadBytes: fileReadBytes.exchange(0, ordering: .relaxed), updateSent: updateSent.exchange(0, ordering: .relaxed),
                     updateGiven: updateGiven.exchange(0, ordering: .relaxed), updateWait: updateWait.exchange(0, ordering: .relaxed),
                     progressMade: progressMade.exchange(0, ordering: .relaxed), progressGiven: progressGiven.exchange(0, ordering: .relaxed), mainWake: mainWake.exchange(0, ordering: .relaxed), requestBytes: requestBytes.exchange(0, ordering: .relaxed),
                     databaseStep: databaseStep.exchange(0, ordering: .relaxed), databasePrepare: databasePrepare.exchange(0, ordering: .relaxed),
                     databaseRow: databaseRow.exchange(0, ordering: .relaxed),
                     tcpReceive: tcpReceive.exchange(0, ordering: .relaxed), tcpReceiveBytes: tcpReceiveBytes.exchange(0, ordering: .relaxed),
                     tcpSend: tcpSend.exchange(0, ordering: .relaxed), tcpSendBytes: tcpSendBytes.exchange(0, ordering: .relaxed),
                     lineCopyBytes: lineCopyBytes.exchange(0, ordering: .relaxed), lineSearchBytes: lineSearchBytes.exchange(0, ordering: .relaxed),
                     entryScan: entryScan.exchange(0, ordering: .relaxed), printWord: printWord.exchange(0, ordering: .relaxed),
                     printPage: printPage.exchange(0, ordering: .relaxed))
    }
}

/// The counts of one request. They exist only while a spec or a recording
/// wants them. Whatever works for the request holds this and lets go when that
/// work has stopped, which can be after the request's end.
package final class RequestWork: Sendable {
    package enum Part: String, Sendable {
        case request, prepare
        case afterEnd = "after-end"
    }
    package typealias Record = @Sendable (Part, WorkCounters) -> Void

    private let own = RequestCounts()
    private let prepare = RequestCounts()
    private let total: RequestCounts?
    private let known: RequestCounts?
    /// What `known` lacks because the main thread hasn't heard of it.
    private let unheard: RequestCounts?
    private let preparing = Atomic(false)
    private let ended = Atomic(false)
    private let record: Record?

    /// `total` adds up the work of every request of a spec when it is done, and
    /// `known` when the main thread hears of it. A step takes `known`, or the step
    /// that has the work of another thread would depend on time. `record` takes
    /// the counts of this one.
    package init(total: RequestCounts? = nil, known: RequestCounts? = nil, record: Record? = nil) {
        self.total = total
        self.known = known
        unheard = known.map { _ in RequestCounts() }
        self.record = record
    }

    deinit {
        heard()
        if ended.load(ordering: .relaxed) { recordLate() } else { recordParts() }
    }

    /// Record what was counted since the request ended, if it has. Whoever
    /// holds up the end of the recording for this work calls it first, because
    /// another thread can still hold the object.
    package func recordLate() {
        guard ended.load(ordering: .relaxed) else { return }
        var late = own.take()
        late.add(prepare.take())
        if !late.isZero { record?(.afterEnd, late) }
    }

    private func recordParts() {
        guard let record else { return }
        for (part, counts) in [(Part.request, own.take()), (.prepare, prepare.take())] where !counts.isZero {
            record(part, counts)
        }
    }

    /// `isKnown` says that the main thread counts it itself, so the step that runs now
    /// has it.
    package func count(_ op: WorkOp, by amount: Int = 1, isKnown: Bool = false) {
        let part = op != .mainWake && preparing.load(ordering: .relaxed) ? prepare : own
        part.count(op, by: amount)
        total?.count(op, by: amount)
        guard let known else { return }
        switch op {
        case .mainWake:
            heard()
            known.count(op, by: amount)
        case .requestBytes, .updateGiven, .progressGiven: known.count(op, by: amount)
        default: (isKnown ? known : unheard)?.count(op, by: amount)
        }
    }

    /// The main thread knows what was done for the request until now.
    package func heard() {
        if let known, let unheard { known.add(unheard.take()) }
    }

    /// The job prepares a state until it says otherwise. That depends on the
    /// pool, so what it reads then is a part of its own.
    package func setPreparing(_ on: Bool) { preparing.store(on, ordering: .relaxed) }

    /// The request ends. What is counted from now on was done after its end.
    /// Without this call, all of it is the request's.
    /// Another thread's `recordLate` must not take the request's own counts, so
    /// they go first.
    package func end() {
        guard !ended.load(ordering: .relaxed) else { return }
        heard()
        recordParts()
        ended.store(true, ordering: .relaxed)
    }
}

/// The same rules apply to a live pass and to its row in the writer.
package enum WorkBudget {
    static let judged: [WorkOp] = [
        .viewCreate, .viewRemove, .attrApply, .refresh, .arrange,
        .fittingSize, .viewMeasure, .windowResize, .listReload, .listRowReload, .rowMaterialize, .menuItemInsert,
    ]
    /// AppKit's own work. The manual gives its allowance and the reasons
    /// (docs/checking.adoc, "Watch a running app's budget").
    package static let layout: [WorkOp] = [.constraintPass, .sizeRequest]
    /// Work that no change in the app asks for. It has rows of its own.
    package static let idle: [WorkOp] = layout + ofNoUpdate + [.fileOpen, .pasteboardRead, .pictureDecode, .markDraw, .rowHeight]
    /// Work whose moment the app doesn't choose, so neither an update nor a
    /// step of a spec counts it.
    package static let ofNoUpdate: [WorkOp] = [.analysisWake, .textDraw, .wakeWithoutTurn]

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
            let (base, each): (Int64, Int64) = op == .sizeRequest ? (limit, 4) : (256, 1)
            let allowance = sum(base, held > .max / each ? .max : each * held)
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
