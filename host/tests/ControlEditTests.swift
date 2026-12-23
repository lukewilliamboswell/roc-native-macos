@testable import HostCore
@testable import HostTestSupport

/// Edits of a control that wait in the queue, without a control to show them.
@MainActor
enum ControlEditTests {
    private final class Counter: EditedControl {
        var edits: WaitingEdits?
        var number: String? = "0"
        /// How often an edit was made to a value.
        var made = 0
        func value(of attr: String) -> String? { number }

        func add(_ word: String, to queue: TurnQueue) {
            let edit = queue.edit(self, "value") { value in
                self.made += 1
                return (value ?? "") + word
            }
            queue.enqueue(QueuedEvent(node: 1, handler: 1, payload: [], edit: edit))
        }
    }

    static let cases: [Case] = [
        Case("ControlEditTests.shownFollowsTheAppsValue") {
            let queue = TurnQueue(), counter = Counter()
            counter.add("a", to: queue)
            counter.add("b", to: queue)
            try check(counter.edits?.shown == "0ab", "The control shows \(counter.edits?.shown ?? "nothing").")
            counter.edits?.rebase("7")
            try check(counter.edits?.shown == "7ab", "Another value from the app gave \(counter.edits?.shown ?? "nothing").")
            _ = queue.drain()
            counter.edits?.rebase("7")
            try check(counter.edits?.shown == "7b", "A refused edit left \(counter.edits?.shown ?? "nothing").")
            _ = queue.drain()
            try check(counter.edits?.isEmpty == true && counter.edits?.attr == nil, "An edit stayed after its turn.")
        },
        Case("ControlEditTests.aKeysEditComesBeforeThoseBehindIt") {
            let queue = TurnQueue(), counter = Counter()
            queue.beginStep()
            queue.endStep()
            counter.add("a", to: queue)
            queue.beginKey()
            counter.add("1", to: queue)
            counter.add("2", to: queue)
            queue.endKey()
            counter.add("b", to: queue)
            try check(counter.edits?.shown == "012ab", "The edits are in the order \(counter.edits?.shown ?? "nothing").")
            counter.number = "0"
            for edit in ["1", "2", "a", "b"] {
                let next = try require(queue.drain()?.edit, "An edit left the queue without its turn.")
                counter.number = next.change(counter.number)
                try check(counter.number?.hasSuffix(edit) == true, "The turn of \(edit) gave \(counter.number ?? "nothing").")
            }
        },
        Case("ControlEditTests.refusedEditsAreMadeAFewTimesEach") {
            for count in [250, 500, 1000] {
                let queue = TurnQueue(), counter = Counter()
                for _ in 0..<count {
                    counter.add("a", to: queue)
                    _ = counter.edits?.shown
                }
                for _ in 0..<count {
                    _ = queue.drain()
                    counter.edits?.rebase("refused")
                    counter.edits?.rebase("0")
                }
                _ = counter.edits?.shown
                try check(counter.made <= 2 * count, "\(count) edits were made \(counter.made) times.")
            }
        },
    ]
}
