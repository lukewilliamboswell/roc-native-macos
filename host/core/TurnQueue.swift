/// A request that the app made. A page never uses an id again, so a service
/// that posts a reply captures this, and a late one answers nothing else.
package struct ServiceRequest: Hashable, Sendable {
    package let id: UInt64

    package init(id: UInt64) { self.id = id }

    /// The derived one links a runtime symbol that the catalog doesn't have.
    package func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Service results cross queues as integer tags. Only the owning main
/// actor writes author-facing lifecycle events, once it accepts a result.
package enum ObserveOutcome: Int64, Sendable {
    case ok, cancelled, timeout, failed, lostCrash, lostMemory

    package static func fault(_ code: UInt8) -> Self {
        switch code {
        case 3: .lostMemory
        case 4, 5: .lostCrash
        default: .failed
        }
    }
}

/// Whether more answers follow. The service that gives the last one says how the
/// request ended, because nothing else can tell it from the bytes.
package enum AnswerEnd: Equatable, Sendable {
    case update
    case last(ObserveOutcome)

    package var isLast: Bool { self != .update }
}

package struct ServiceDelivery: Equatable {
    package let request: ServiceRequest
    package let end: AnswerEnd
    package let handles: [UnsafeMutableRawPointer]
    package let timer: Bool
    /// It shares its turn with no other answer, and `Requests.whenHeard` tells of it.
    package let alone: Bool

    package var last: Bool { end.isLast }

    package init(request: ServiceRequest, _ end: AnswerEnd, handles: [UnsafeMutableRawPointer], timer: Bool, alone: Bool = false) {
        self.request = request
        self.end = end
        self.handles = handles
        self.timer = timer
        self.alone = alone
    }
}

package struct WindowIdentity: Hashable, Sendable {
    package let windowID: UInt64
    package let generation: UInt64

    package init(windowID: UInt64, generation: UInt64) {
        self.windowID = windowID
        self.generation = generation
    }
}

package struct WindowEvent: Equatable, Sendable {
    package let identity: WindowIdentity
    package let name: String
    package let declaration: UInt64

    package init(identity: WindowIdentity, name: String, declaration: UInt64) {
        self.identity = identity
        self.name = name
        self.declaration = declaration
    }
}

/// What the host does about some input, in the order of the input but not as a
/// turn: AppKit has to return first, or an earlier event has to run.
package final class InputStep: Equatable, Sendable {
    package let body: @MainActor @Sendable () -> Void
    /// A gesture on a row that has not loaded keeps its place until the row is
    /// here, and holds back the later input of its window.
    @MainActor package fileprivate(set) var waits: Bool
    /// The list whose rows it waits for.
    package let list: UInt32?
    /// The window whose input it waits for.
    package let window: ObjectIdentifier?
    /// Give a key that waited to AppKit, as if the person pressed it now.
    package let givesKey: Bool

    @MainActor package init(waits: Bool = false, for list: UInt32? = nil, after window: ObjectIdentifier? = nil, givesKey: Bool = false,
                            _ body: @escaping @MainActor @Sendable () -> Void) {
        self.waits = waits
        self.givesKey = givesKey
        self.list = list
        self.window = window
        self.body = body
    }

    package static func == (one: InputStep, other: InputStep) -> Bool { one === other }
}

/// What the person did in a text control: an edit with the text that the
/// control then showed, or a new selection.
package struct TextInput: Equatable {
    package let node: AnyObject
    package let edited: String?

    package init(at node: AnyObject, edited: String?) {
        self.node = node
        self.edited = edited
    }

    package static func == (one: TextInput, other: TextInput) -> Bool {
        one.node === other.node && one.edited == other.edited
    }
}

// An event with everything the engine needs to run it, resolved when it arrived.
package struct QueuedEvent: Equatable {
    package let node: UInt32
    package let handler: UInt32
    package var payload: [UInt8]
    package let service: ServiceDelivery?
    package let popoverDismissalID: UInt64?
    package var input: Int64?
    package let sheetID: UInt64?
    package let windowEvent: WindowEvent?
    package let step: InputStep?
    package let textInput: TextInput?
    /// What the person did to a control. The payload comes from it at its turn.
    package let edit: ControlEdit?
    /// The window whose input this is. Nil for what never waits for a gesture
    /// there, such as the answer of a service.
    package var window: ObjectIdentifier?
    /// The list asks for rows here, so the requests of this turn load them.
    package var asksRows = false
    /// One thing that a person did, such as a press of an alert's button.
    package var isAction = false
    /// From the menu bar or a status item. These belong to the app, so `window` is the
    /// one that was in front then, and not the one that declares them.
    package var isAppCommand = false
    /// Chosen in a status item, so what its turn opens goes in front of other apps.
    package var fromStatusItem = false

    package init(_ step: InputStep, in window: ObjectIdentifier? = nil) {
        self.window = window
        node = Wire.effectNode
        handler = 0
        payload = []
        service = nil
        popoverDismissalID = nil
        sheetID = nil
        windowEvent = nil
        textInput = nil
        edit = nil
        self.step = step
    }

    package init(node: UInt32, handler: UInt32, payload: [UInt8], service: ServiceDelivery? = nil, input: Int64? = nil,
         sheetID: UInt64? = nil, popoverDismissalID: UInt64? = nil, windowEvent: WindowEvent? = nil,
         textInput: TextInput? = nil, edit: ControlEdit? = nil) {
        self.node = node
        self.handler = handler
        self.payload = payload
        self.service = service
        self.popoverDismissalID = popoverDismissalID
        self.input = input
        self.sheetID = sheetID
        self.windowEvent = windowEvent
        self.textInput = textInput
        self.edit = edit
        step = nil
    }

    /// An answer of a service. It goes to its request and has no handler.
    package var isAnswer: Bool { service != nil }

    /// What a recording names as the handler: for an answer, its request.
    package var recipient: Int64 { service.map { Int64($0.request.id) } ?? Int64(handler) }

    @MainActor static let startupAcknowledgement = QueuedEvent(node: Wire.effectNode, handler: 0, payload: [254])
}

/// The one order in which turns run. An event that arrives during a turn, or
/// while an older event waits, is appended, so that nothing overtakes. The
/// host drains the queue after every turn. A step waits in the same order, and
/// what it sends runs at once, before the events behind it. Answers of services
/// that follow one another share a turn: it begins with the first `collect`, and
/// `settle` ends it before any other event has its turn. A step that waits
/// for a row holds its window: what else arrives for that window stays behind
/// it, and everything else passes, answers included. A key that waited there
/// acts as if the person pressed it when its turn comes, so what is behind it
/// is set aside until the queue has run all that the key asked for.
@MainActor
package final class TurnQueue {

    package init() {}
    package enum Disposition {
        case run, queued, deferred, dropped
    }

    package private(set) var applying = false
    package private(set) var performing = false
    /// A turn that answers share is open. The host settles it before it asks for
    /// a turn of another kind.
    package private(set) var collecting = false
    private var waiting = CountedQueue()
    /// How many answers of each request wait.
    private var waitingAnswers: [UInt64: Int] = [:]
    /// How many events of each node wait.
    private var waitingEvents: [UInt32: Int] = [:]
    /// How many wait for each text control.
    private var waitingText: [ObjectIdentifier: Int] = [:]
    package private(set) var retired = false
    /// Answers that this turn gave to its own requests. They come right after it.
    package private(set) var given: [QueuedEvent] = []
    /// This turn is for such an answer. If it could give one too, a page that asks
    /// again at each answer would never let input in.
    package private(set) var hearsGiven = false
    /// The requests of the answers in `given`, until each has its turn or leaves.
    private var givenRequests: Set<UInt64> = []
    /// How many events the current step has put in front of those behind it.
    private var placed = 0
    /// The windows of the gestures that the current step has put there.
    private var placedWindows: [ObjectIdentifier] = []
    /// The gestures that wait for a row, wherever they are.
    private var gestures: [(step: InputStep, window: ObjectIdentifier?)] = []
    /// What the next event has passed: gestures that wait, and what they hold.
    /// It is older than all that is in `waiting`.
    private var held: [QueuedEvent] = []
    private var heldWindows: [ObjectIdentifier] = []
    /// What came after the key that runs now, with the gestures in it.
    private var behind = CountedQueue()
    package private(set) var givingKey = false
    /// Counts the steps and the keys, to tell what each of them did.
    private var origin = 0
    package private(set) var keyOrigin = 0
    /// The controls with edits that wait.
    package private(set) var edited: [ObjectIdentifier: any EditedControl] = [:]
    private var gesturesBehind: [(step: InputStep, window: ObjectIdentifier?)] = []
    /// A gesture was released, so what is held can run.
    private var returnsHeld = false

    package var isEmpty: Bool { given.isEmpty && waiting.isEmpty && held.isEmpty && behind.isEmpty }
    /// The next event that can run. None can during a step.
    package var next: QueuedEvent? {
        guard !performing else { return nil }
        passHeld()
        // A key of another window waits until AppKit has done with this one.
        if givingKey, waiting.first?.step?.givesKey == true { return nil }
        return waiting.first
    }
    /// Everything that waits but `given`. Each entry counts as looked at.
    package var queued: [QueuedEvent] { held + waiting.all() + behind.all() }
    package func takeVisits() -> Int64 { waiting.takeVisits() + behind.takeVisits() }

    package func send(_ event: QueuedEvent) -> Disposition {
        guard !retired else { return .dropped }
        precondition(!collecting, "settle the collected answers before another event")
        guard mustWait(in: event.window) else { return .run }
        arrive(event)
        return .queued
    }

    /// Input has come that must wait. During a turn it is newer than all that waits,
    /// also when a step has that turn.
    package func arrive(_ event: QueuedEvent) {
        if applying { enqueue(event) } else { place(event) }
    }

    /// Whether an event that arrives now runs after another.
    package func mustWait(in window: ObjectIdentifier? = nil) -> Bool {
        if applying || holds(window) { return true }
        passHeld()
        return performing ? placed > 0 : !waiting.isEmpty
    }

    /// Whether an event can run now, or is about to.
    package var hasReady: Bool { next != nil || !behind.isEmpty }

    /// Whether a gesture that waits for its row holds this window. What a step
    /// sends is older than the gestures behind that step.
    package func holds(_ window: ObjectIdentifier?) -> Bool {
        guard let window else { return false }
        return gestures.contains { $0.window == window } && (!performing || isAhead(window) || placedWindows.contains(window))
    }

    /// The gestures that wait for a row, in one window or in all.
    package func waiting(in window: ObjectIdentifier? = nil) -> [InputStep] {
        (gestures + gesturesBehind).filter { window == nil || $0.window == window }.map(\.step)
    }

    /// The gesture runs when its turn comes, with its row or without.
    package func release(_ step: InputStep) {
        guard step.waits else { return }
        step.waits = false
        gestures.removeAll { $0.step == step }
        gesturesBehind.removeAll { $0.step == step }
        returnsHeld = true
    }

    /// The key that was just drained goes to AppKit. What came after it has not
    /// happened yet, for all that the key does.
    package func beginKey() {
        precondition(!applying && !performing && !collecting && !givingKey, "cannot give a key to AppKit now")
        givingKey = true
        origin += 1
        keyOrigin = origin
        swap(&behind, &waiting)
        gesturesBehind = gestures.filter { !isAhead($0.window) }
        gestures.removeAll { !isAhead($0.window) }
    }

    private func isAhead(_ window: ObjectIdentifier?) -> Bool { window.map(heldWindows.contains) == true }

    /// Also when a run loop inside the key reports new input, which comes last.
    package func endKey() {
        guard givingKey else { return }
        givingKey = false
        behind.prepend(waiting)
        waiting = behind
        behind = CountedQueue()
        gestures += gesturesBehind
        gesturesBehind.removeAll()
    }

    /// Take what a waiting gesture holds out of the way of the next event. Each
    /// entry moves once, and back once when a gesture is released.
    private func passHeld() {
        guard !performing else { return }
        if returnsHeld {
            returnsHeld = false
            waiting.prepend(held)
            held.removeAll()
            heldWindows.removeAll()
        }
        guard !gestures.isEmpty else { return }
        while let event = waiting.first, isHeld(event) {
            held.append(waiting.removeFirst())
            if event.step?.waits == true, let window = event.window { heldWindows.append(window) }
        }
    }

    private func isHeld(_ event: QueuedEvent) -> Bool {
        event.step?.waits == true || isAhead(event.window)
    }

    /// Take the place in the order that a gesture has. What a step asks for
    /// comes where the step was: behind what is older, before what is newer.
    package func place(_ event: QueuedEvent) {
        guard performing else { return enqueue(event) }
        precondition(!retired, "cannot enqueue a turn on a retired page")
        waiting.insert(event, at: placed)
        placed += 1
        hasCome(event, placed: true)
        if event.step?.waits == true, let window = event.window { placedWindows.append(window) }
    }

    /// Whether something that the person did in this text control still waits
    /// for its turn.
    package func holdsText(at node: AnyObject) -> Bool {
        waitingText[ObjectIdentifier(node)] != nil
    }

    /// Take the event's place in the order. The host drains the queue later.
    package func enqueue(_ event: QueuedEvent) {
        precondition(!retired, "cannot enqueue a turn on a retired page")
        waiting.append(event)
        hasCome(event)
    }

    /// The person did this to a control now.
    package func edit(_ control: any EditedControl, _ attr: String, payload: @escaping @MainActor (String) -> String = { $0 },
                      _ change: @escaping @MainActor (String?) -> String?) -> ControlEdit {
        ControlEdit(control, attr, origin: origin, payload: payload, change)
    }

    /// The control has its edits in the order of the queue. What a step or a key
    /// does comes before what stands behind it.
    private func insert(_ edit: ControlEdit, placed: Bool) {
        edited[ObjectIdentifier(edit.control)] = edit.control
        let first = placed ? origin : keyOrigin
        let edits = edit.control.edits ?? WaitingEdits()
        edit.control.edits = edits
        edits.insert(edit, behind: placed || givingKey ? { $0.origin >= first } : nil)
    }

    /// This turn asked for something that is already done. The page hears the answer
    /// before any input that waits, as if the turn had not ended.
    package func answerNext(_ event: QueuedEvent) {
        precondition(applying && !retired && event.isAnswer, "only a turn can answer its own request")
        given.append(event)
        if let id = event.service?.request.id { givenRequests.insert(id) }
        hasCome(event)
    }

    /// Put them in front of what waits, but not of input that a gesture holds.
    private func placeGiven() {
        guard !given.isEmpty else { return }
        passHeld()
        for (index, event) in given.enumerated() { waiting.insert(event, at: index) }
        if performing { placed += given.count }
        given.removeAll()
    }

    private func hasCome(_ event: QueuedEvent, placed: Bool = false) {
        if let edit = event.edit { insert(edit, placed: placed) }
        if let control = event.textInput?.node { waitingText[ObjectIdentifier(control), default: 0] += 1 }
        waitingEvents[event.node, default: 0] += 1
        if let id = event.service?.request.id { waitingAnswers[id, default: 0] += 1 }
        if let step = event.step, step.waits { gestures.append((step, event.window)) }
    }

    package func removeServiceEvents(for request: ServiceRequest?) -> [QueuedEvent] {
        if let request, waitingAnswers[request.id] == nil { return [] }
        return remove { event in
            guard let delivery = event.service else { return false }
            return request == nil || request == delivery.request
        }
    }

    private func remove(where leaves: (QueuedEvent) -> Bool) -> [QueuedEvent] {
        // A turn in a step can take out what that step has put there.
        if performing, placed > 0 { placed -= waiting.all().prefix(placed).count(where: leaves) }
        let removed = held.filter(leaves) + given.filter(leaves) + waiting.removeAll(where: leaves) + behind.removeAll(where: leaves)
        held.removeAll(where: leaves)
        given.removeAll(where: leaves)
        for event in removed { hasLeft(event) }
        return removed
    }

    private func hasLeft(_ event: QueuedEvent, hasTurn: Bool = false) {
        func one<ID: Hashable>(fewer counts: inout [ID: Int], _ id: ID) {
            let left = counts[id]! - 1
            counts[id] = left == 0 ? nil : left
        }
        if let edit = event.edit {
            edit.control.edits?.remove(edit, hasTurn: hasTurn)
            if edit.control.edits?.isEmpty != false { edited[ObjectIdentifier(edit.control)] = nil }
        }
        if let control = event.textInput?.node { one(fewer: &waitingText, ObjectIdentifier(control)) }
        one(fewer: &waitingEvents, event.node)
        if let id = event.service?.request.id {
            one(fewer: &waitingAnswers, id)
            givenRequests.remove(id)
        }
        if let step = event.step { release(step) }
    }

    /// The engine can give a removed node's id to another node. Take out the
    /// events that wait for the one that left.
    package func forget(node: UInt32) -> [QueuedEvent] {
        guard waitingEvents[node] != nil else { return [] }
        return remove { $0.node == node }
    }

    /// Mount and handles-kind turns run directly. The caller retries a deferred
    /// files turn on the main queue, before minting any handles for it.
    package func sendDirect() -> Disposition {
        if retired { return .dropped }
        precondition(!collecting, "settle the collected answers before another turn")
        return mustWait() ? .deferred : .run
    }

    /// The answer that was just drained joins the turn that answers share.
    package func collect() {
        precondition(!applying && !retired, "cannot collect an answer on this queue")
        collecting = true
    }

    /// End the turn that answers share. Its batch is applied next.
    package func settle() {
        precondition(collecting && !applying, "no collected answers to settle")
        collecting = false
    }

    package func beginApply() {
        precondition(!applying && !collecting && !retired, "cannot begin a turn on this queue")
        applying = true
    }

    package func endApply() {
        precondition(applying, "no turn to end")
        applying = false
        hearsGiven = false
        placeGiven()
    }

    package func beginStep() {
        precondition(!applying && !performing && !retired, "cannot begin a step on this queue")
        performing = true
        origin += 1
        placed = 0
        placedWindows.removeAll()
    }

    /// Also when a run loop inside the step reports new input. That comes after
    /// what waits, and so does the rest of the step.
    package func endStep() { performing = false }

    package func acknowledge() {
        guard !retired else { return }
        passHeld()
        waiting.prepend(.startupAcknowledgement)
        waitingEvents[Wire.effectNode, default: 0] += 1
    }

    package func drain() -> QueuedEvent? {
        guard !applying, !performing, !retired, let next else { return nil }
        precondition(!collecting || next.isAnswer, "settle the collected answers before another event")
        if let id = next.service?.request.id, givenRequests.contains(id) { hearsGiven = true }
        hasLeft(next, hasTurn: true)
        return waiting.removeFirst()
    }

    package func retire() {
        retired = true
        givingKey = false
        waiting = CountedQueue()
        behind = CountedQueue()
        held.removeAll()
        given.removeAll()
        givenRequests.removeAll()
        heldWindows.removeAll()
        gestures.removeAll()
        gesturesBehind.removeAll()
        waitingAnswers.removeAll()
        waitingEvents.removeAll()
        waitingText.removeAll()
        for control in edited.values { control.edits = nil }
        edited.removeAll()
    }
}
