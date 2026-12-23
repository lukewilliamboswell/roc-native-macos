import RocABI

/// What a connection's line reads hold, in one piece of memory that doubles, so
/// that a peer that sends a byte at a time costs no object for each. The
/// connection's lock guards it.
struct LineBuffer: ~Copyable {
    private var memory: UnsafeMutableRawPointer?
    private var capacity = 0
    private var start = 0
    private(set) var count = 0

    deinit { memory?.deallocate() }

    /// Room for `more` bytes behind the others. `copied` counts those that it moves.
    mutating func grow(by more: Int, copied: inout Int) -> UnsafeMutableRawPointer {
        let needed = count + more
        if start + needed > capacity {
            let old = memory
            // What is at the front stays there while it fits. Lines before it have gone.
            if needed > capacity {
                capacity = max(256, 2 * capacity, needed)
                memory = .allocate(byteCount: capacity, alignment: 1)
            }
            if count > 0 { memory!.copyMemory(from: old! + start, byteCount: count) }
            copied += count
            if old != memory { old?.deallocate() }
            start = 0
        }
        defer { count = needed }
        return memory! + (start + count)
    }

    /// The next line starts behind the first `\n` of the range.
    func ending(_ range: Range<Int>) -> Int? {
        let found = zl_find(memory! + (start + range.lowerBound), UInt64(range.count), UInt8(ascii: "\n"))
        return found == range.count ? nil : range.lowerBound + Int(found) + 1
    }

    /// The first bytes, which stay as they are until the next `grow` or `clear`.
    func bytes(_ count: Int) -> UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: memory! + start, count: count) }

    /// The first bytes were read. Nothing is kept for a connection that holds none.
    mutating func drop(_ taken: Int) {
        start += taken
        count -= taken
        if count == 0 { clear() }
    }

    mutating func clear() {
        memory?.deallocate()
        memory = nil
        (capacity, start, count) = (0, 0, 0)
    }
}
