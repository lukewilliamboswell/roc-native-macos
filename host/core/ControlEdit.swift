/// A control whose value the app and the person both change.
@MainActor
package protocol EditedControl: AnyObject {
    /// Nil until the person does something to it. A list of many rows has many
    /// nodes, and almost none has edits.
    var edits: WaitingEdits? { get set }
    /// What the app has for `attr`.
    func value(of attr: String) -> String?
}

/// What the person did to a control: switched it, went a step up, took a token
/// out. What comes of that depends on the value at its turn, which earlier input
/// or the app can change until then. So the value isn't worked out before.
@MainActor
package final class ControlEdit: Equatable {
    package let control: any EditedControl
    package let attr: String
    /// The new value, or nil when what the person meant is gone.
    package let change: @MainActor (String?) -> String?
    /// What the listener hears of the new value, if that isn't the value itself.
    package let payload: @MainActor (String) -> String
    /// The value after this edit and those before it, as far as is known.
    package fileprivate(set) var expected: String?
    /// The step or the key in which the person did this.
    let origin: Int

    init(_ control: any EditedControl, _ attr: String, origin: Int,
         payload: @escaping @MainActor (String) -> String, _ change: @escaping @MainActor (String?) -> String?) {
        self.control = control
        self.attr = attr
        self.origin = origin
        self.payload = payload
        self.change = change
    }

    package nonisolated static func == (one: ControlEdit, other: ControlEdit) -> Bool { one === other }
}

/// The edits of one control that wait for their turns, in the order of the
/// queue. The queue keeps this up to date, so that nothing searches it.
@MainActor
package final class WaitingEdits {
    private var entries: [ControlEdit?] = []
    /// The first entry that waits.
    private var head = 0
    /// How many of the edits that wait have a value that follows from `base`.
    private var known = 0
    /// The app's value.
    private var base: String?

    package init() {}

    package var isEmpty: Bool { head == entries.count }
    /// The value that the edits that wait are made to.
    package var start: String? { base }
    /// What the last edit was of, also after its turn.
    package private(set) var attr: String?

    /// What the control shows while edits wait: the app's value with all of
    /// them made to it. Each edit is made once, until the app has another value.
    package var shown: String? { value(after: entries.count - head) }

    /// The value for the key that has its turn: with what this key did, and
    /// without what waits behind it.
    package func shown(withoutBehind origin: Int) -> String? {
        value(after: entries[head...].prefix { $0!.origin >= origin }.count)
    }

    private func value(after count: Int) -> String? {
        var value = known == 0 ? base : entries[head + known - 1]!.expected
        while known < count {
            let edit = entries[head + known]!
            value = edit.change(value) ?? value
            edit.expected = value
            known += 1
        }
        return count == 0 ? base : entries[head + count - 1]!.expected
    }

    /// Behind the edits at the front that `isEarlier` holds for, or behind all.
    func insert(_ edit: ControlEdit, behind isEarlier: ((ControlEdit) -> Bool)?) {
        if isEmpty { base = edit.control.value(of: edit.attr) }
        attr = edit.attr
        guard let isEarlier else { return entries.append(edit) }
        var place = head
        while place < entries.count, isEarlier(entries[place]!) { place += 1 }
        entries.replaceSubrange(place..<place, with: [edit])
        known = min(known, place - head)
    }

    func remove(_ edit: ControlEdit, hasTurn: Bool) {
        guard let place = entries[head...].firstIndex(of: edit) else { return }
        if place > head {
            entries.remove(at: place)
            known = min(known, place - head)
            return
        }
        // Its turn gives the value that was expected, or `rebase` tells another.
        if hasTurn, known > 0 {
            base = edit.expected
            known -= 1
        } else {
            known = 0
        }
        entries[head] = nil
        head += 1
        // An entry moves at most once for each one that has left.
        if head * 2 >= entries.count {
            entries.removeFirst(head)
            head = 0
        }
    }

    /// The app has this value.
    package func rebase(_ value: String?) {
        guard base != value else { return }
        base = value
        known = 0
    }

    /// What the edits come to can depend on more than the value, such as on a
    /// limit that the app has changed.
    package func reconsider() { known = 0 }

    // MARK: Showing them

    /// The turn that runs can change what the control shows.
    package var isTouched = false
    /// The control shows that before AppKit goes on.
    package var isLate = false
    /// An edit had its turn, so that the app's answer goes over what the
    /// control shows, also if the app still has the value that it had.
    package var hadTurn = false
}
