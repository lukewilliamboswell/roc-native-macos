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
    due_to: enum { wake, interrupt },
    due: u64 = 0,
    /// Its place in the heap, plus one. Zero when it is not armed.
    place: usize = 0,
    /// The task has ended, so it is armed no more.
    over: bool = false,

    fn task(entry: *Entry) *Task {
        return switch (entry.due_to) {
            .wake => @fieldParentPtr("timer", entry),
            .interrupt => @fieldParentPtr("pursuit", entry),
        };
    }
};

var mutex: coro.Mutex = .init();
var changed: coro.Condition = .init();
var started = false;
/// A binary heap, the earliest deadline first.
var heap: std.ArrayList(*Entry) = .empty;

fn after(ms: u64) u64 {
    return coro.now() +| ms *| std.time.ns_per_ms;
}

pub fn arm(task: *Task, ms: u64) void {
    const due = after(ms);
    mutex.lock();
    defer mutex.unlock();
    add(&task.timer, due);
}

/// After this the timer thread does not touch the task's wait.
pub fn disarm(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (task.timer.place != 0) remove(task.timer.place - 1);
}

/// Interrupt a stopped task until it ends or lets its thread go. Most end first.
pub fn pursue(task: *Task) void {
    const due = after(patience_ms);
    mutex.lock();
    defer mutex.unlock();
    if (!task.pursuit.over and task.pursuit.place == 0) add(&task.pursuit, due);
}

/// After this the timer thread does not touch the task.
pub fn ended(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    task.pursuit.over = true;
    if (task.pursuit.place != 0) remove(task.pursuit.place - 1);
}

fn add(entry: *Entry, due: u64) void {
    if (!started) {
        const thread = std.Thread.spawn(.{}, run, .{}) catch @panic("could not start the timer thread");
        thread.detach();
        started = true;
    }
    entry.due = due;
    heap.append(allocator, entry) catch @panic("could not allocate a timer");
    entry.place = heap.items.len;
    rise(heap.items.len - 1);
    if (heap.items[0] == entry) changed.signal();
}

fn run() void {
    mutex.lock();
    while (true) {
        if (heap.items.len == 0) {
            changed.wait(&mutex);
            continue;
        }
        const first = heap.items[0];
        const at = coro.now();
        if (first.due > at) {
            changed.timedWait(&mutex, .{ .duration = .fromNanoseconds(first.due - at) }) catch {};
            continue;
        }
        remove(0);
        const task = first.task();
        switch (first.due_to) {
            .wake => {
                task.expired.store(true, .release);
                task.signal.raise();
            },
            .interrupt => {
                // Under the lock, so the task has not ended and still has its thread.
                // `Task.onThread` arms it again if it has none.
                if (stop.interrupt(task)) add(first, after(again_ms));
            },
        }
    }
}

fn remove(index: usize) void {
    heap.items[index].place = 0;
    const last = heap.pop().?;
    if (index == heap.items.len) return;
    put(index, last);
    rise(index);
    sink(last.place - 1);
}

fn put(index: usize, entry: *Entry) void {
    heap.items[index] = entry;
    entry.place = index + 1;
}

fn swap(a: usize, b: usize) void {
    const other = heap.items[a];
    put(a, heap.items[b]);
    put(b, other);
}

fn rise(start: usize) void {
    var child = start;
    while (child > 0) {
        const parent = (child - 1) / 2;
        if (heap.items[parent].due <= heap.items[child].due) return;
        swap(parent, child);
        child = parent;
    }
}

fn sink(start: usize) void {
    var parent = start;
    while (true) {
        var least = parent;
        for ([_]usize{ 2 * parent + 1, 2 * parent + 2 }) |child| {
            if (child < heap.items.len and heap.items[child].due < heap.items[least].due) least = child;
        }
        if (least == parent) return;
        swap(parent, least);
        parent = least;
    }
}
