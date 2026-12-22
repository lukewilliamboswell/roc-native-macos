/// Totals updated only by the instance that owns the Roc allocation.
/// Requested sizes include zero. Usable sizes describe the live Roc payload.
struct AllocTally: Equatable {
    var allocs: Int64 = 0
    var reallocs: Int64 = 0
    var frees: Int64 = 0
    var allocatedBytes: Int64 = 0
    var releasedBytes: Int64 = 0
    // Five inline counters, avoiding shared storage or an allocation.
    private(set) var class64: Int64 = 0
    private(set) var class1K: Int64 = 0
    private(set) var class64K: Int64 = 0
    private(set) var class1M: Int64 = 0
    private(set) var classLarge: Int64 = 0

    var isEmpty: Bool { allocs == 0 && reallocs == 0 && frees == 0 }

    mutating func allocate(_ requested: Int) {
        allocs += 1
        request(requested)
    }

    mutating func reallocate(_ requested: Int, replacing usable: Int) {
        reallocs += 1
        releasedBytes += Int64(usable)
        request(requested)
    }

    mutating func deallocate(_ usable: Int) {
        frees += 1
        releasedBytes += Int64(usable)
    }

    private mutating func request(_ requested: Int) {
        allocatedBytes += Int64(requested)
        switch requested {
        case ...64: class64 += 1
        case ...1024: class1K += 1
        case ...(64 << 10): class64K += 1
        case ...(1 << 20): class1M += 1
        default: classLarge += 1
        }
    }

    static func += (total: inout Self, part: Self) {
        total.allocs += part.allocs
        total.reallocs += part.reallocs
        total.frees += part.frees
        total.allocatedBytes += part.allocatedBytes
        total.releasedBytes += part.releasedBytes
        total.class64 += part.class64
        total.class1K += part.class1K
        total.class64K += part.class64K
        total.class1M += part.class1M
        total.classLarge += part.classLarge
    }

    func delta(since old: Self) -> Self {
        Self(allocs: allocs - old.allocs, reallocs: reallocs - old.reallocs, frees: frees - old.frees,
             allocatedBytes: allocatedBytes - old.allocatedBytes, releasedBytes: releasedBytes - old.releasedBytes,
             class64: class64 - old.class64, class1K: class1K - old.class1K, class64K: class64K - old.class64K,
             class1M: class1M - old.class1M, classLarge: classLarge - old.classLarge)
    }
}

/// What one call into a worker instance asked of its heap.
struct AllocationCost: Equatable {
    static let none = Self(calls: 0, bytes: 0)
    let calls: Int64
    let bytes: Int64
}

/// The live payload and its high water mark since the last observation.
struct AllocLive {
    private(set) var bytes = 0
    private(set) var peak = 0

    mutating func change(by delta: Int) {
        bytes = max(0, bytes + delta)
        peak = max(peak, bytes)
    }

    mutating func checkpoint(since previous: Int) -> (delta: Int, peakDelta: Int) {
        let change = (bytes - previous, peak - previous)
        peak = bytes
        return change
    }
}
