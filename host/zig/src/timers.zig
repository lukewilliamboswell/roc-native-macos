const std = @import("std");
const coro = @import("coro");
const stop = @import("stop.zig");
const Task = @import("wait.zig").Task;

// The deadlines of all waits, on a thread of their own. zio keeps a timer on
// the executor that armed it, where it fires only when that executor's task
// lets go, so a job that computes would delay another job's sleep for as long
// as it ran. The same thread interrupts stopped tasks until they end.

const allocator = std.heap.c_allocator;

/// How long a stopped task has to end by itself, and between two interrupts.
const patience_ms = 1;
const again_ms = 10;

/// A task waits for one deadline at a time, so it holds its own entries.
pub const Entry = struct {
    /// A `look` is a wait for what other work frees, such as a lock, and `peer` one
    /// for something outside the app.
    due_to: enum { wake, look, peer, interrupt },
    due: u64 = 0,
    /// Its place in the heap, plus one. Zero when it is not armed.
    place: usize = 0,
    /// The task has ended, so it is armed no more.
    over: bool = false,
    /// The mark at the task's last look, or zero before the first.
    looked: u64 = 0,

    fn task(entry: *Entry) *Task {
        return switch (entry.due_to) {
            .wake, .look, .peer => @fieldParentPtr("timer", entry),
            .interrupt => @fieldParentPtr("pursuit", entry),
        };
    }

    fn heap(entry: *Entry) *Heap {
        return if (entry.due_to == .wake) &waits else &others;
    }
};

var mutex: coro.Mutex = .init();
var changed: coro.Condition = .init();
var started = false;
/// The waits that end at a time of `clock`, and what is due by the Mac's own.
var waits: Heap = .{};
var others: Heap = .{};

/// The time at which the clock is held, or zero while it runs.
var held = std.atomic.Value(u64).init(0);
/// How far the clock was moved ahead of the Mac's.
var ahead = std.atomic.Value(u64).init(0);
/// Waits that the timer thread or an event ended, and those of them whose task
/// went on.
var fired: u64 = 0;
var taken: u64 = 0;
var marks = std.atomic.Value(u64).init(0);

/// Nanoseconds on the clock of the waits.
pub fn clock() callconv(.c) u64 {
    const still = held.load(.acquire);
    return if (still != 0) still else coro.now() +| ahead.load(.acquire);
}

/// Hold the clock, or let it run on from where it is.
pub fn hold(on: u8) callconv(.c) void {
    mutex.lock();
    defer mutex.unlock();
    const still = held.load(.monotonic);
    if ((on != 0) == (still != 0)) return;
    if (on != 0) {
        held.store(clock(), .release);
    } else {
        ahead.store(@max(ahead.load(.monotonic), still -| coro.now()), .release);
        held.store(0, .release);
    }
    changed.signal();
}

/// The latest time that the clock can be moved to. A job's longest timeout
/// still fits after it.
const latest = 1 << 62;

fn reaches(by: u64) bool {
    return clock() +| by <= latest;
}

/// Whether `skip` can move the clock so far.
pub fn canSkip(ms: u64) callconv(.c) u8 {
    return @intFromBool(reaches(ms *| std.time.ns_per_ms));
}

/// Move the clock ahead, which ends every wait that is due by then. Zero when
/// that is too far, and then the clock stays.
pub fn skip(ms: u64) callconv(.c) u8 {
    mutex.lock();
    defer mutex.unlock();
    const by = ms *| std.time.ns_per_ms;
    if (!reaches(by)) return 0;
    const moved = if (held.load(.monotonic) != 0) &held else &ahead;
    _ = moved.fetchAdd(by, .acq_rel);
    changed.signal();
    return 1;
}

/// A look that starts after this has a mark no lower than the answer.
pub fn mark() callconv(.c) u64 {
    return marks.fetchAdd(1, .acq_rel) + 1;
}

/// Whether every task whose wait has ended knows it, and every task that looks
/// for what other work frees has looked again since `since`.
pub fn settled(since: u64) callconv(.c) u8 {
    mutex.lock();
    defer mutex.unlock();
    if (fired != taken) return 0;
    if (waits.first()) |entry| {
        if (entry.due <= clock()) return 0;
    }
    for (others.entries.items) |entry| {
        if (entry.due_to == .look and entry.looked < since) return 0;
    }
    return 1;
}

pub fn arm(task: *Task, ms: u64) void {
    mutex.lock();
    defer mutex.unlock();
    task.timer.due_to = .wake;
    add(&task.timer, clock() +| ms *| std.time.ns_per_ms);
}

/// End the task's wait after this time on the Mac's own clock. `tries` is how
/// often it has looked for the same thing before.
pub fn armLook(task: *Task, ms: u64, tries: u64) void {
    mutex.lock();
    defer mutex.unlock();
    task.timer.due_to = .look;
    if (tries == 0) task.timer.looked = 0;
    add(&task.timer, after(ms));
}

/// End the task's wait for a peer after this time on the Mac's own clock.
pub fn armPeer(task: *Task, ms: u64) void {
    mutex.lock();
    defer mutex.unlock();
    task.timer.due_to = .peer;
    add(&task.timer, after(ms));
}

/// The task is about to look again.
pub fn looks(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    task.timer.looked = marks.load(.acquire);
}

/// After this the timer thread does not touch the task's wait. Whether it
/// ended the wait. The host then hears that the task goes on, before `goesOn`.
pub fn disarm(task: *Task) bool {
    mutex.lock();
    defer mutex.unlock();
    if (task.timer.place != 0) task.timer.heap().remove(task.timer.place - 1);
    return task.expired.load(.acquire);
}

/// Set an event. One that a task waits for ends the wait, at once for `settled`.
pub fn set(state: *std.atomic.Value(usize), to: usize) usize {
    mutex.lock();
    defer mutex.unlock();
    const previous = state.swap(to, .acq_rel);
    if (previous > to) fired += 1;
    return previous;
}

pub fn goesOn() void {
    mutex.lock();
    defer mutex.unlock();
    taken += 1;
}

/// Interrupt a stopped task until it ends or lets its thread go. Most end first.
pub fn pursue(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (!task.pursuit.over and task.pursuit.place == 0) add(&task.pursuit, after(patience_ms));
}

/// After this the timer thread does not touch the task.
pub fn ended(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    task.pursuit.over = true;
    if (task.pursuit.place != 0) others.remove(task.pursuit.place - 1);
}

fn after(ms: u64) u64 {
    return coro.now() +| ms *| std.time.ns_per_ms;
}

fn add(entry: *Entry, due: u64) void {
    if (!started) {
        const thread = std.Thread.spawn(.{}, run, .{}) catch @panic("could not start the timer thread");
        thread.detach();
        started = true;
    }
    entry.due = due;
    if (entry.heap().add(entry)) changed.signal();
}

/// How long until the first entry of either heap is due, or null when only a
/// change can make one due.
fn wait() ?u64 {
    const other = if (others.first()) |entry| entry.due -| coro.now() else null;
    const first = waits.first() orelse return other;
    const until = first.due -| clock();
    if (until != 0 and held.load(.monotonic) != 0) return other;
    return @min(until, other orelse until);
}

fn run() void {
    mutex.lock();
    while (true) {
        const left = wait() orelse {
            changed.wait(&mutex);
            continue;
        };
        if (left != 0) {
            changed.timedWait(&mutex, .{ .duration = .fromNanoseconds(left) }) catch {};
            continue;
        }
        if (waits.first()) |entry| {
            if (entry.due <= clock()) wake(entry);
        }
        const entry = others.first() orelse continue;
        if (entry.due > coro.now()) continue;
        if (entry.due_to != .interrupt) {
            wake(entry);
            continue;
        }
        others.remove(0);
        // Under the lock, so the task has not ended and still has its thread.
        // `Task.onThread` arms it again if it has none.
        if (stop.interrupt(entry.task())) add(entry, after(again_ms));
    }
}

fn wake(entry: *Entry) void {
    entry.heap().remove(0);
    fired += 1;
    const task = entry.task();
    task.expired.store(true, .release);
    task.signal.raise();
}

/// A binary heap, the earliest deadline first.
const Heap = struct {
    entries: std.ArrayList(*Entry) = .empty,

    fn first(heap: *Heap) ?*Entry {
        return if (heap.entries.items.len == 0) null else heap.entries.items[0];
    }

    /// Whether the entry is now the first.
    fn add(heap: *Heap, entry: *Entry) bool {
        heap.entries.append(allocator, entry) catch @panic("could not allocate a timer");
        entry.place = heap.entries.items.len;
        heap.rise(entry.place - 1);
        return entry.place == 1;
    }

    fn remove(heap: *Heap, index: usize) void {
        heap.entries.items[index].place = 0;
        const last = heap.entries.pop().?;
        if (index == heap.entries.items.len) return;
        heap.put(index, last);
        heap.rise(index);
        heap.sink(last.place - 1);
    }

    fn put(heap: *Heap, index: usize, entry: *Entry) void {
        heap.entries.items[index] = entry;
        entry.place = index + 1;
    }

    fn swap(heap: *Heap, a: usize, b: usize) void {
        const other = heap.entries.items[a];
        heap.put(a, heap.entries.items[b]);
        heap.put(b, other);
    }

    fn rise(heap: *Heap, start: usize) void {
        var child = start;
        while (child > 0) {
            const parent = (child - 1) / 2;
            if (heap.entries.items[parent].due <= heap.entries.items[child].due) return;
            heap.swap(parent, child);
            child = parent;
        }
    }

    fn sink(heap: *Heap, start: usize) void {
        const items = heap.entries.items;
        var parent = start;
        while (true) {
            var least = parent;
            for ([_]usize{ 2 * parent + 1, 2 * parent + 2 }) |child| {
                if (child < items.len and items[child].due < items[least].due) least = child;
            }
            if (least == parent) return;
            heap.swap(parent, least);
            parent = least;
        }
    }
};
