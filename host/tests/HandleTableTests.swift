enum HandleTableTests {
    private static let file = FileEntry(path: "/example.txt", size: 17, name: "example.txt", mime: "text/plain")

    static let cases: [Case] = [
        Case("HandleTableTests.mintedTokenResolves") {
            let table = HandleTable()
            let box = try require(table.mint(file), "Failed to mint a handle.")
            let entry = try require(table.entry(RocBoxU64.value(of: box)), "The token did not resolve.")
            try check(entry.path == file.path && entry.size == file.size &&
                      entry.name == file.name && entry.mime == file.mime, "The token resolved to the wrong file.")
        },
        Case("HandleTableTests.reusedSlotRejectsOldToken") {
            let table = HandleTable()
            let first = try require(table.mint(file), "Failed to mint the first handle.")
            let stale = RocBoxU64.value(of: first)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            _ = table.drainReleased()
            let next = try require(table.mint(file), "Failed to mint a replacement handle.")
            try check(next == first, "The test must reuse the same slot.")
            try check(RocBoxU64.value(of: next) != stale, "The reused slot issued the same token.")
            try check(table.entry(stale) == nil, "The old token still resolves.")
            try check(table.entry(RocBoxU64.value(of: next)) != nil, "The replacement token did not resolve.")
        },
        Case("HandleTableTests.fullAt64") {
            let table = HandleTable()
            for slot in 1...64 {
                try check(table.mint(file) != nil, "Failed to mint handle \(slot) of 64.")
            }
            try check(table.mint(file) == nil, "The table minted a 65th handle.")
        },
        Case("HandleTableTests.routeOutside") {
            let table = HandleTable()
            let outside = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
            defer { outside.deallocate() }
            try check(!table.route(outside), "The table claimed an outside allocation.")
        },
        Case("HandleTableTests.routeDead", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            _ = table.route(table.slots)
        },
        Case("HandleTableTests.drainReleasedOnce") {
            let table = HandleTable()
            let first = try require(table.mint(file), "Failed to mint the first handle.")
            let kept = try require(table.mint(file), "Failed to mint the kept handle.")
            let last = try require(table.mint(file), "Failed to mint the last handle.")
            let firstToken = RocBoxU64.value(of: first), lastToken = RocBoxU64.value(of: last)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            try check(table.route(RocBoxU64.allocation(of: last)), "Failed to retire the last handle.")
            try check(table.entry(firstToken) != nil, "Retired handle disappeared before draining.")

            let released = table.drainReleased()
            try check(released.count == 2 && Set(released) == [firstToken, lastToken], "Drain reported the wrong tokens.")
            try check(table.drainReleased().isEmpty, "A release was reported twice.")
            try check(table.entry(firstToken) == nil && table.entry(lastToken) == nil, "Released tokens still resolve.")
            try check(table.entry(RocBoxU64.value(of: kept)) != nil && table.liveCount == 1, "Drain retired a live handle.")
        },
    ]
}
