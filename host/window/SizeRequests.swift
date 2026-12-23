import AppKit

/// The views that asked for a new size, counted by the kind of their element
/// and their class. The names are made once for each kind.
struct SizeRequests {
    private struct Asker: Hashable {
        let element: String
        let view: ObjectIdentifier
    }

    private struct Count {
        let path: String
        let view: String
        var count: Int64 = 0
    }

    private var askers: [Asker: Count] = [:]

    var isEmpty: Bool { askers.isEmpty }

    /// What the recording keeps, in an order that is the same in every run.
    var rows: [(path: String, view: String, count: Int64)] {
        askers.values.map { ($0.path, $0.view, $0.count) }.sorted { ($0.path, $0.view) < ($1.path, $1.view) }
    }

    /// `node` is the element that the view belongs to, and nil for a view
    /// that has none yet.
    @MainActor
    mutating func add(_ view: NSView, of node: Node?) {
        let kind = type(of: view)
        let asker = Asker(element: node?.name ?? "", view: ObjectIdentifier(kind))
        askers[asker, default: Count(path: node.flatMap(SyncChanges.path) ?? "", view: String(describing: kind))].count += 1
    }

    mutating func add(_ other: Self) {
        askers.merge(other.askers) { mine, theirs in
            var sum = mine
            sum.count += theirs.count
            return sum
        }
    }

    mutating func take() -> Self {
        defer { askers = [:] }
        return self
    }
}
