const std = @import("std");

// Which jobs have a thread (models/worker_turns.qnt). This part only decides: it starts
// no thread, wakes nobody and takes no lock. The caller holds the lock of `timers.zig`
// and carries out what `next` answers.

const allocator = std.heap.c_allocator;

/// What a task has here. Its place in line comes from outside. Its age is the first.
pub const Turn = struct {
    at: enum { away, queued, first, past, aside, leaving } = .away,
    place: u64 = 0,
    age: u64 = 0,
    /// Its thread does not count, because it is in a long call of the host or was stopped.
    lent: bool = false,
    /// It is to give way.
    asked: bool = false,
    /// Where it is in the heap or among those with a thread.
    index: usize = 0,

    pub fn hasThread(turn: *const Turn) bool {
        return turn.at == .first or turn.at == .past or turn.at == .leaving;
    }
};

pub const max_limit = 31;

pub const Turns = struct {
    limit: usize,
    /// Whether a job gives way after its slice.
    slices: bool,
    line: Heap("place") = .{},
    aside: Heap("age") = .{},
    threads: [2 * max_limit + 1]*Turn = undefined,
    count: usize = 0,
    lent: usize = 0,
    /// Those that are past their slice, on a thread that counts.
    past: usize = 0,

    pub const Change = union(enum) {
        /// It has a thread now, for a first slice or to go on.
        given: *Turn,
        /// It is to give way.
        asked: *Turn,
    };

    /// The threads that are given out at once. The runtime has one more than these and
    /// those that can be lent.
    fn most(turns: *const Turns) usize {
        return if (turns.slices) turns.limit + 1 else 2 * turns.limit + 1;
    }

    /// Put it in line. `age` is its place at its start.
    pub fn enter(turns: *Turns, turn: *Turn, place: u64, age: u64) void {
        std.debug.assert(turn.at == .away);
        turn.* = .{ .at = .queued, .place = place, .age = age };
        turns.line.add(turn);
    }

    /// It waits or has ended. Nothing changes when it has no thread and is not in line.
    pub fn leave(turns: *Turns, turn: *Turn) void {
        switch (turn.at) {
            .away => return,
            .queued => turns.line.remove(turn),
            .aside => turns.aside.remove(turn),
            .first, .past, .leaving => turns.free(turn),
        }
        turn.at = .away;
    }

    /// Its first slice is over.
    pub fn over(turns: *Turns, turn: *Turn) void {
        if (turn.at != .first) return;
        turn.at = .past;
        turns.past += 1;
    }

    /// It let its thread go, because it was asked to.
    pub fn gaveWay(turns: *Turns, turn: *Turn) void {
        std.debug.assert(turn.at == .past);
        turns.free(turn);
        turn.at = .aside;
        turns.aside.add(turn);
    }

    pub fn canLend(turns: *const Turns) bool {
        return turns.lent < turns.limit;
    }

    /// It was asked for a whole slice and cannot give way.
    pub fn lend(turns: *Turns, turn: *Turn) void {
        std.debug.assert(turn.asked and turns.canLend());
        turns.lent += 1;
        turns.past -= 1;
        turn.lent = true;
        turn.asked = false;
    }

    /// It was stopped. Whether it has a thread, and so is to be interrupted. One
    /// without a thread needs no turn to unwind.
    pub fn stop(turns: *Turns, turn: *Turn) bool {
        if (!turn.hasThread()) {
            turns.leave(turn);
            return false;
        }
        if (turn.at == .past and !turn.lent) turns.past -= 1;
        turn.at = .leaving;
        turn.asked = false;
        if (turns.slices and !turn.lent and turns.lent < turns.limit) {
            turn.lent = true;
            turns.lent += 1;
        }
        return true;
    }

    /// Give it another place and age. What follows from that is up to `next`.
    pub fn move(turns: *Turns, turn: *Turn, place: u64, age: u64) void {
        if (turn.at == .queued) turns.line.remove(turn);
        if (turn.at == .aside) turns.aside.remove(turn);
        turn.place = place;
        turn.age = age;
        if (turn.at == .queued) turns.line.add(turn);
        if (turn.at == .aside) turns.aside.add(turn);
    }

    /// The next thing to do, until there is none. Ask after every change.
    pub fn next(turns: *Turns) ?Change {
        if (turns.count - turns.lent < turns.most()) {
            if (turns.past < turns.limit) {
                if (turns.aside.first()) |turn| {
                    turns.aside.remove(turn);
                    turns.past += 1;
                    turns.give(turn, .past);
                    return .{ .given = turn };
                }
            }
            if (turns.line.first()) |turn| {
                turns.line.remove(turn);
                turns.give(turn, .first);
                return .{ .given = turn };
            }
        }
        for (turns.threads[0..turns.count]) |turn| {
            if (turn.at != .past or turn.lent) continue;
            const was = turn.asked;
            turn.asked = turns.older(turn) >= turns.limit;
            if (turn.asked and !was) return .{ .asked = turn };
        }
        return null;
    }

    /// How many jobs past their slice are older, up to the limit.
    fn older(turns: *const Turns, turn: *const Turn) usize {
        var found: usize = 0;
        for (turns.threads[0..turns.count]) |other| {
            if (other.at == .past and !other.lent and other.age < turn.age) found += 1;
        }
        return @min(turns.limit, found + turns.aside.before(turn.age, turns.limit));
    }

    fn give(turns: *Turns, turn: *Turn, at: @TypeOf(turn.at)) void {
        turn.at = at;
        turn.index = turns.count;
        turns.threads[turns.count] = turn;
        turns.count += 1;
    }

    fn free(turns: *Turns, turn: *Turn) void {
        if (turn.lent) turns.lent -= 1 else if (turn.at == .past) turns.past -= 1;
        turn.lent = false;
        turn.asked = false;
        turns.count -= 1;
        const last = turns.threads[turns.count];
        turns.threads[turn.index] = last;
        last.index = turn.index;
    }
};

/// The least of `key` first. A turn knows where it is, so any can be taken out.
fn Heap(comptime key: []const u8) type {
    return struct {
        items: std.ArrayList(*Turn) = .empty,
        const Self = @This();

        fn first(heap: *const Self) ?*Turn {
            return if (heap.items.items.len == 0) null else heap.items.items[0];
        }

        fn add(heap: *Self, turn: *Turn) void {
            heap.items.append(allocator, turn) catch @panic("could not allocate a place in line");
            turn.index = heap.items.items.len - 1;
            heap.rise(turn.index);
        }

        fn remove(heap: *Self, turn: *Turn) void {
            const index = turn.index;
            const last = heap.items.pop().?;
            if (last == turn) return;
            heap.put(index, last);
            heap.rise(index);
            heap.sink(last.index);
        }

        /// How many come before `value`, up to `most`. It looks at no more than these
        /// and the children of each.
        fn before(heap: *const Self, value: u64, limit: usize) usize {
            var found: usize = 0;
            heap.look(0, value, limit, &found);
            return found;
        }

        fn look(heap: *const Self, index: usize, value: u64, limit: usize, found: *usize) void {
            if (found.* == limit or index >= heap.items.items.len) return;
            if (@field(heap.items.items[index], key) >= value) return;
            found.* += 1;
            heap.look(2 * index + 1, value, limit, found);
            heap.look(2 * index + 2, value, limit, found);
        }

        fn put(heap: *Self, index: usize, turn: *Turn) void {
            heap.items.items[index] = turn;
            turn.index = index;
        }

        fn less(heap: *const Self, a: usize, b: usize) bool {
            return @field(heap.items.items[a], key) < @field(heap.items.items[b], key);
        }

        fn swap(heap: *Self, a: usize, b: usize) void {
            const other = heap.items.items[a];
            heap.put(a, heap.items.items[b]);
            heap.put(b, other);
        }

        fn rise(heap: *Self, start: usize) void {
            var child = start;
            while (child > 0 and heap.less(child, (child - 1) / 2)) : (child = (child - 1) / 2) heap.swap(child, (child - 1) / 2);
        }

        fn sink(heap: *Self, start: usize) void {
            var parent = start;
            while (true) {
                var least = parent;
                for ([_]usize{ 2 * parent + 1, 2 * parent + 2 }) |child| {
                    if (child < heap.items.items.len and heap.less(child, least)) least = child;
                }
                if (least == parent) return;
                heap.swap(parent, least);
                parent = least;
            }
        }
    };
}

/// The rule of models/worker_turns.qnt as it is written there, with a look at every
/// job for every question.
const Plain = struct {
    limit: usize,
    slices: bool,
    jobs: []Turn,

    fn held(plain: Plain, at: @TypeOf(plain.jobs[0].at)) usize {
        var n: usize = 0;
        for (plain.jobs) |job| n += @intFromBool(job.at == at and !job.lent);
        return n;
    }

    fn least(plain: Plain, at: @TypeOf(plain.jobs[0].at), comptime key: []const u8) ?*Turn {
        var found: ?*Turn = null;
        for (plain.jobs) |*job| {
            if (job.at == at and (found == null or @field(job, key) < @field(found.?, key))) found = job;
        }
        return found;
    }

    fn deal(plain: Plain) void {
        const most = if (plain.slices) plain.limit + 1 else 2 * plain.limit + 1;
        while (plain.held(.first) + plain.held(.past) + plain.held(.leaving) < most) {
            const back = if (plain.held(.past) < plain.limit) plain.least(.aside, "age") else null;
            if (back) |job| {
                job.at = .past;
            } else if (plain.least(.queued, "place")) |job| {
                job.at = .first;
            } else break;
        }
        for (plain.jobs) |*job| {
            var older: usize = 0;
            for (plain.jobs) |other| {
                older += @intFromBool((other.at == .past and !other.lent or other.at == .aside) and other.age < job.age);
            }
            job.asked = job.at == .past and !job.lent and older >= plain.limit;
        }
    }
};

test "the turns are those of the plain rule after any steps" {
    var random = std.Random.DefaultPrng.init(std.testing.random_seed);
    const choose = random.random();
    for ([_]usize{ 1, 2, 7 }) |limit| for ([_]bool{ true, false }) |slices| {
        var turns: Turns = .{ .limit = limit, .slices = slices };
        defer {
            turns.line.items.deinit(allocator);
            turns.aside.items.deinit(allocator);
        }
        var jobs: [40]Turn = @splat(.{});
        var plain_jobs: [40]Turn = @splat(.{});
        const plain: Plain = .{ .limit = limit, .slices = slices, .jobs = &plain_jobs };
        const first = 1 << 20;
        var place: u64 = first;
        for (0..4000) |_| {
            const i = choose.uintLessThan(usize, jobs.len);
            const turn = &jobs[i];
            const other = &plain_jobs[i];
            switch (choose.uintLessThan(u32, 25)) {
                0...7 => if (turn.at == .away) {
                    // A place can be older than those in line, as that of a job from the pool.
                    const age = if (turn.age != 0 and choose.boolean()) turn.age else place;
                    const at = if (choose.boolean()) place else age;
                    turns.enter(turn, at, age);
                    other.* = .{ .at = .queued, .place = at, .age = age };
                    place += 1;
                } else continue,
                8...17 => if (slices and turn.at == .first) {
                    turns.over(turn);
                    other.at = .past;
                } else if (turn.asked) {
                    turns.gaveWay(turn);
                    other.at = .aside;
                } else continue,
                18, 19 => if (turn.asked) {
                    var used: usize = 0;
                    for (plain_jobs) |job| used += @intFromBool(job.lent);
                    try std.testing.expectEqual(used < limit, turns.canLend());
                    if (turns.canLend()) turns.lend(turn);
                    other.lent = used < limit;
                } else continue,
                20...22 => if (turn.hasThread()) {
                    turns.leave(turn);
                    other.at = .away;
                    other.lent = false;
                } else continue,
                23 => if (turn.at != .away and turn.age >= first) {
                    turns.move(turn, turn.place -| first, turn.age - first);
                    other.place = turn.place;
                    other.age = turn.age;
                } else continue,
                else => {
                    var used: usize = 0;
                    for (plain_jobs) |job| used += @intFromBool(job.lent);
                    const has = other.hasThread();
                    try std.testing.expectEqual(has, turns.stop(turn));
                    other.at = if (has) .leaving else .away;
                    if (has and slices and used < limit) other.lent = true;
                },
            }
            while (turns.next()) |_| {}
            plain.deal();
            for (jobs, plain_jobs) |real, wanted| {
                try std.testing.expectEqual(wanted.at, real.at);
                try std.testing.expectEqual(wanted.asked, real.asked);
                try std.testing.expectEqual(wanted.lent, real.lent);
            }
        }
    };
}
