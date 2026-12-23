/// The unfinished operations on one stored file, in the order they were asked
/// for. Stores write their copies beside each other, and only one operation at
/// a time takes its place. A newer one that did ends every older store and
/// removal, so an old copy never comes back. One that failed ends only itself.
struct StoreOrder {
    enum Kind { case store, remove, read }

    struct Operation: Equatable {
        let id: UInt64
        let kind: Kind
        /// Nothing is left to write before it can take its place.
        var ready: Bool
    }

    private(set) var operations: [Operation] = []
    /// The operation that is taking its place.
    private(set) var placing: UInt64?

    mutating func add(_ id: UInt64, _ kind: Kind) {
        operations.append(Operation(id: id, kind: kind, ready: kind != .store))
    }

    /// The copy of a store is whole. False when a newer operation has ended
    /// the store, so nothing needs the copy.
    mutating func written(_ id: UInt64) -> Bool {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return false }
        operations[index].ready = true
        return true
    }

    /// The copy of a store failed. False when the store had already ended.
    mutating func failed(_ id: UInt64) -> Bool {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return false }
        operations.remove(at: index)
        return true
    }

    /// The oldest operation that can take its place now, if none is doing so.
    /// A read waits for the older stores and removals, and nothing else waits
    /// for a store that is still writing.
    mutating func next() -> UInt64? {
        guard placing == nil else { return nil }
        var changing = false
        for operation in operations {
            if operation.kind == .read ? !changing : operation.ready {
                placing = operation.id
                return placing
            }
            if operation.kind != .read { changing = true }
        }
        return nil
    }

    /// The operation taking its place is over. Returns the older stores and
    /// removals that it ended, if it did take the place.
    mutating func finish(placed: Bool) -> [UInt64] {
        guard let index = operations.firstIndex(where: { $0.id == placing }) else { return [] }
        placing = nil
        guard placed, operations[index].kind != .read else {
            operations.remove(at: index)
            return []
        }
        let older = operations[..<index]
        operations.replaceSubrange(...index, with: older.filter { $0.kind == .read })
        return older.filter { $0.kind != .read }.map(\.id)
    }
}
