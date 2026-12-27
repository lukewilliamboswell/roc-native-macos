/// Which answers share a turn (models/job_progress.qnt). An answer opens a turn, and
/// later ones join it until one of these says that it ends.
package struct AnswerTurns {
    /// The most answers in a turn that no caller gives together. A spec gives each a
    /// turn of its own, so that what a step does never depends on when a worker was ready.
    package var limit = Int.max
    /// How many callers are giving answers together now.
    private var givers = 0
    private var members = 0
    private var endsWithPass = false

    package init() {}

    package var isGiving: Bool { givers > 0 }

    /// Whether more answers can follow now: a caller gives more, or this pass of the
    /// main queue has others to run.
    package var staysOpen: Bool { givers > 0 || endsWithPass }

    /// `endsWithPass` says that someone ends this turn with the pass of the main queue.
    package mutating func open(endsWithPass: Bool) { (members, self.endsWithPass) = (0, endsWithPass) }

    /// The turn has one more answer. True when it ends with that one.
    package mutating func join() -> Bool {
        members += 1
        return members >= limit
    }

    package mutating func close() { (members, endsWithPass) = (0, false) }

    /// A caller gives answers together, at most `most` in a turn. What this returns goes
    /// to `endTogether`.
    package mutating func beginTogether(_ most: Int?) -> Int {
        let previous = limit
        givers += 1
        if let most { limit = most }
        return previous
    }

    /// True when the open turn ends with what the caller gave. One that is as full as
    /// the limit from before takes no other answer, also when the pass goes on.
    package mutating func endTogether(_ previous: Int) -> Bool {
        givers -= 1
        limit = previous
        return members >= limit || !staysOpen
    }
}
