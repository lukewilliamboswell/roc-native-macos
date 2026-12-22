/// Totals updated only by the instance that owns the Roc allocation.
/// Requested sizes include zero. Usable sizes describe the live Roc payload.
package struct AllocTally: Equatable {
    package var allocs: Int64 = 0
    package var reallocs: Int64 = 0
    package var frees: Int64 = 0
    package var allocatedBytes: Int64 = 0
    package var releasedBytes: Int64 = 0
    // Five inline counters, avoiding shared storage or an allocation.
    package private(set) var class64: Int64 = 0
    package private(set) var class1K: Int64 = 0
    package private(set) var class64K: Int64 = 0
    package private(set) var class1M: Int64 = 0
    package private(set) var classLarge: Int64 = 0

    package init(allocs: Int64 = 0, reallocs: Int64 = 0, frees: Int64 = 0, allocatedBytes: Int64 = 0,
                 releasedBytes: Int64 = 0, class64: Int64 = 0, class1K: Int64 = 0, class64K: Int64 = 0,
                 class1M: Int64 = 0, classLarge: Int64 = 0) {
        self.allocs = allocs
        self.reallocs = reallocs
        self.frees = frees
        self.allocatedBytes = allocatedBytes
        self.releasedBytes = releasedBytes
        self.class64 = class64
        self.class1K = class1K
        self.class64K = class64K
        self.class1M = class1M
        self.classLarge = classLarge
    }

    package var isEmpty: Bool { allocs == 0 && reallocs == 0 && frees == 0 }

    package mutating func allocate(_ requested: Int) {
        allocs += 1
        request(requested)
    }

    package mutating func reallocate(_ requested: Int, replacing usable: Int) {
        reallocs += 1
        releasedBytes += Int64(usable)
        request(requested)
    }

    package mutating func deallocate(_ usable: Int) {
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

    package static func += (total: inout Self, part: Self) {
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

    package func delta(since old: Self) -> Self {
        Self(allocs: allocs - old.allocs, reallocs: reallocs - old.reallocs, frees: frees - old.frees,
             allocatedBytes: allocatedBytes - old.allocatedBytes, releasedBytes: releasedBytes - old.releasedBytes,
             class64: class64 - old.class64, class1K: class1K - old.class1K, class64K: class64K - old.class64K,
             class1M: class1M - old.class1M, classLarge: classLarge - old.classLarge)
    }
}

/// What one call into a worker instance asked of its heap.
package struct AllocationCost: Equatable {
    package static let none = Self(calls: 0, bytes: 0)
    package let calls: Int64
    package let bytes: Int64

    package init(calls: Int64, bytes: Int64) {
        self.calls = calls
        self.bytes = bytes
    }
}

/// The live payload and its high water mark since the last observation.
package struct AllocLive {
    package private(set) var bytes = 0
    private(set) var peak = 0

    package mutating func change(by delta: Int) {
        bytes = max(0, bytes + delta)
        peak = max(peak, bytes)
    }

    package mutating func checkpoint(since previous: Int) -> (delta: Int, peakDelta: Int) {
        let change = (bytes - previous, peak - previous)
        peak = bytes
        return change
    }
}
