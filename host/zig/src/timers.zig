const std = @import("std");
const coro = @import("coro");
const c = @import("zl_header");
const stop = @import("stop.zig");
const turn = @import("turns.zig");
const runtime = @import("runtime.zig");
const Task = @import("wait.zig").Task;

// The deadlines of all waits, on a thread of their own. zio keeps a timer on
// the executor that armed it, where it fires only when that executor's task
// lets go, so a job that computes would delay another job's sleep for as long
// as it ran. The same thread interrupts stopped tasks until they end, and ends slices.
//
// The turns (`turns.zig`) are under the same lock, so that no wake-up can come between
// a look at them and a sleep.

const allocator = std.heap.c_allocator;

/// How long a stopped task has to end by itself, and between two interrupts.
const patience_ms = 1;
const again_ms = 10;
/// How long a task computes before others come first, and the longest time
/// between two signals that ask it to give way.
const slice_ms = 10;
const longest_nudge_ms = 8;

/// A task waits for one deadline at a time, so it holds its own entries.
pub const Entry = struct {
    /// A `look` is a wait for what other work frees, such as a lock, and `peer` one
    /// for something outside the app. A `slice` ends the first slice, or the time that
    /// a task has to give way before its thread counts as lent. A `nudge` asks it again.
    due_to: enum { wake, look, peer, slice, interrupt, nudge },
    due: u64 = 0,
    /// Its place in the heap, plus one. Zero when it is not armed.
    place: usize = 0,
    /// The mark at the task's last look, or zero before the first.
    looked: u64 = 0,

    fn task(entry: *Entry) *Task {
        return switch (entry.due_to) {
            .wake, .look, .peer => @fieldParentPtr("timer", entry),
            .slice => @fieldParentPtr("slice", entry),
            .interrupt => @fieldParentPtr("pursuit", entry),
            .nudge => @fieldParentPtr("nudge", entry),
        };
    }

    fn heap(entry: *Entry) *Heap {
        return if (entry.due_to == .wake or entry.due_to == .slice) &waits else &others;
    }
};

pub var mutex: coro.Mutex = .init();
var changed: coro.Condition = .init();
var started = false;
/// The waits that end at a time of `clock`, and what is due by the Mac's own.
var waits: Heap = .{};
var others: Heap = .{};

/// The time at which the clock is held, or zero while it runs.
var held = std.atomic.Value(u64).init(0);
/// How far the clock was moved ahead of the Mac's.
var ahead = std.atomic.Value(u64).init(0);
/// The places in line. Whoever asks for a job takes one, and so does each wake. A task
/// that goes before all others has places that are lower by `first_place`.
var places = std.atomic.Value(u64).init(first_place);
const first_place = 1 << 40;
pub var turns: turn.Turns = .{ .limit = 1, .slices = false };
/// Tasks that have a thread now, whose wake-up a thread that computes on would keep
/// to itself. The timer thread sends it.
var to_send: ?*Task = null;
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

/// Whether nothing is due: no wait or slice, no task that is to give way, and no task
/// that has not looked for what other work frees since `since`. The host heard of
/// each task that woke before this says so. It knows of `outside` tasks that wait for
/// what no clock ends, and each must have its answer already and only lack a thread.
pub fn settled(since: u64, outside: u64) callconv(.c) u8 {
    mutex.lock();
    defer mutex.unlock();
    if (to_send != null) return 0;
    for (turns.threads[0..turns.count]) |turn_| {
        // One that keeps its thread changes nothing before the clock moves.
        const task: *Task = @fieldParentPtr("turn", turn_);
        if (turn_.asked and !task.keeps) return 0;
    }
    var in_line: u64 = 0;
    for (turns.line.items.items) |turn_| {
        const task: *Task = @fieldParentPtr("turn", turn_);
        if (task.was_outside) in_line += 1;
    }
    if (in_line < outside) return 0;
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

/// After this neither the timer thread nor an event touches the task's wait.
/// The caller has let go of its event.
pub fn disarm(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    cancel(&task.timer);
    task.next = null;
}

/// Set an event. One that a task waits for ends the wait.
pub fn set(state: *std.atomic.Value(usize), to: usize) usize {
    mutex.lock();
    defer mutex.unlock();
    const previous = state.swap(to, .acq_rel);
    if (previous > to) ready(@ptrFromInt(previous));
    return previous;
}

// MARK: Turns

/// Before the first task. `slices` says whether a task can give way.
pub fn begin(limit: u32, slices: bool) void {
    mutex.lock();
    defer mutex.unlock();
    turns = .{ .limit = limit, .slices = slices };
}

pub fn place() callconv(.c) u64 {
    return places.fetchAdd(1, .monotonic) + 1;
}

/// The place of a task that goes before all others.
pub fn placeAhead(from: u64) callconv(.c) u64 {
    return if (from >= first_place) from - first_place else from;
}

fn nextPlace(task: *const Task) u64 {
    return if (task.turn.age < first_place) placeAhead(place()) else place();
}

/// The step of the task goes before those of all others, now and after each wait.
pub fn goFirst(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (task.over or task.stopped.load(.acquire)) return;
    if (task.next) |*next| {
        next.place = placeAhead(next.place);
        next.age = placeAhead(next.age);
    }
    const at = placeAhead(task.turn.place);
    const age = placeAhead(task.turn.age);
    if (age == task.turn.age) return;
    if (task.turn.at != .away) say(c.ZL_TURN_FIRST, task, at, age);
    turns.move(&task.turn, at, age);
    deal(.another);
}

/// While `on`, the task does not give way, because others wait for what it holds.
pub fn keep(task: *Task, on: bool) void {
    mutex.lock();
    defer mutex.unlock();
    if (task.keeps == on) return;
    task.keeps = on;
    if (on or !(task.turn.asked or task.turn.lent)) return;
    task.nudges = 0;
    cancel(&task.nudge);
    add(&task.nudge, coro.now());
}

/// The next step of the task is in line from now, or once it has ended this one.
/// `number` is that of the run that begins.
pub fn order(task: *Task, at: u64, number: u64) void {
    mutex.lock();
    defer mutex.unlock();
    queue(task, .{ .place = at, .age = at, .run = number });
}

/// What the task waited for has come. Under the lock.
fn ready(task: *Task) void {
    queue(task, wakes(task));
}

fn wakes(task: *Task) Task.Next {
    return .{ .place = nextPlace(task), .age = task.turn.age, .run = task.run + 1, .woke = true };
}

fn queue(task: *Task, next: Task.Next) void {
    // A stopped task unwinds without a turn, and `stop` has woken it.
    if (task.stopped.load(.acquire) or task.over) return;
    // It has its thread still, or a turn that another cause gave it.
    if (task.turn.at != .away) {
        task.next = next;
        return;
    }
    enter(task, next);
    deal(.another);
}

fn enter(task: *Task, next: Task.Next) void {
    task.next = null;
    task.run = next.run;
    if (next.woke) c.zl_host_woke(task.context, task.run);
    say(c.ZL_TURN_ENTER, task, next.place, next.age);
    turns.enter(&task.turn, next.place, next.age);
}

/// The task lets its thread go until the next order, or until its wait has ended. One
/// that waits for nothing any more, or only yields, goes behind those that are in line.
pub fn leave(task: *Task, why: enum { waits, waited, yields }) void {
    mutex.lock();
    defer mutex.unlock();
    takeTurn(task);
    switch (why) {
        .waits => {},
        .waited => task.next = wakes(task),
        .yields => task.next = .{ .place = nextPlace(task), .age = task.turn.age, .run = task.run },
    }
    if (!task.stopped.load(.acquire)) if (task.next) |next| enter(task, next);
    deal(.leaving);
}

/// Whether the running task is to give way.
pub fn isToGiveWay(task: *Task) bool {
    mutex.lock();
    defer mutex.unlock();
    return !task.keeps and task.turn.at == .past and (task.turn.asked or task.turn.lent);
}

/// The task has let its thread go, and goes on when its turn comes. One that need not
/// give way any more, or was stopped meanwhile, still has its turn and goes on at once.
pub fn giveWay(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (task.turn.at != .past or !(task.turn.asked or task.turn.lent)) return;
    _ = task.slices.fetchAdd(1, .monotonic);
    cancel(&task.slice);
    cancel(&task.nudge);
    task.has_turn.store(false, .release);
    say(c.ZL_TURN_GAVE, task, 0, 0);
    turns.gaveWay(&task.turn);
    deal(.leaving);
}

fn takeTurn(task: *Task) void {
    cancel(&task.slice);
    cancel(&task.nudge);
    task.has_turn.store(false, .release);
    if (task.turn.at != .away) say(c.ZL_TURN_LEAVE, task, 0, 0);
    turns.leave(&task.turn);
}

/// Carry out what follows from a change of the turns. `by` says whether this thread is
/// about to look for its next task.
pub fn deal(by: enum { leaving, another }) void {
    while (turns.next()) |change| switch (change) {
        .given => |given| {
            const task: *Task = @fieldParentPtr("turn", given);
            say(c.ZL_TURN_GIVEN, task, if (given.at == .first) 1 else 2, 0);
            if (turns.slices and given.at == .first) add(&task.slice, clock() +| slice_ms * std.time.ns_per_ms);
            task.has_turn.store(true, .release);
            if (by == .another and runtime.running() != null) {
                // It can see its turn before the signal, and have another by now.
                if (task.is_to_send) continue;
                task.is_to_send = true;
                task.retain();
                task.to_send = to_send;
                to_send = task;
                changed.signal();
            } else task.signal.raise();
        },
        .asked => |asked| {
            const task: *Task = @fieldParentPtr("turn", asked);
            say(c.ZL_TURN_ASKED, task, 0, 0);
            task.nudges = 0;
            cancel(&task.nudge);
            add(&task.nudge, coro.now());
            cancel(&task.slice);
            add(&task.slice, clock() +| slice_ms * std.time.ns_per_ms);
        },
    };
    if (said) say(c.ZL_TURN_DEALT, null, 0, 0);
    said = false;
}

/// Steps since the last whole state in the recording.
var steps: usize = steps_at_once;
/// A validated window has at most 200 steps (scripts/src/Validate.roc). A new
/// one starts before a step that causes others, so this leaves room for those.
const steps_at_once = 100;
/// Whether something was recorded since the last time that nothing was left to do.
var said = false;
var whole: std.ArrayList(i64) = .empty;

/// Record a step. What causes others is recorded before it is done, and so can start
/// with the whole state.
fn say(step: u8, of: ?*Task, at: u64, age: u64) void {
    if (c.zl_host_records_turns() == 0) {
        steps = steps_at_once;
        said = false;
        return;
    }
    if (step < c.ZL_TURN_GIVEN) {
        if (steps >= steps_at_once) saveTurns();
        said = true;
    } else if (!said) return;
    steps += 1;
    c.zl_host_turn(step, if (of) |task| task.number else 0, at, age);
}

fn saveTurns() void {
    steps = 0;
    whole.clearRetainingCapacity();
    const count = turns.line.items.items.len + turns.aside.items.items.len + turns.count;
    whole.ensureTotalCapacity(allocator, 3 + 6 * count) catch @panic("could not allocate a recording of the turns");
    whole.appendSliceAssumeCapacity(&.{ @intCast(turns.limit), @intFromBool(turns.slices), @intCast(count) });
    for ([_][]const *turn.Turn{ turns.line.items.items, turns.aside.items.items, turns.threads[0..turns.count] }) |some| {
        for (some) |one| {
            const task: *Task = @fieldParentPtr("turn", one);
            const at: i64 = switch (one.at) {
                .queued => 0,
                .first => 1,
                .past => 2,
                .aside => 3,
                .leaving => 4,
                .away => unreachable,
            };
            whole.appendSliceAssumeCapacity(&.{ @intCast(task.number), at, @intCast(one.place), @intCast(one.age), @intFromBool(one.lent), @intFromBool(one.asked) });
        }
    }
    c.zl_host_turns(whole.items.ptr, whole.items.len);
}

/// The slice of the task is over, or it has not given way for a whole one.
fn sliceEnded(task: *Task) void {
    if (task.turn.at == .first) {
        say(c.ZL_TURN_OVER, task, 0, 0);
        turns.over(&task.turn);
        c.zl_host_past(task.context, task.run);
    } else if (task.turn.asked) {
        if (!turns.canLend()) {
            add(&task.slice, clock() +| slice_ms * std.time.ns_per_ms);
            return;
        }
        say(c.ZL_TURN_LEND, task, 0, 0);
        turns.lend(&task.turn);
    }
    deal(.another);
}

fn nudge(task: *Task) void {
    if (!task.turn.asked and !task.turn.lent) return;
    // `keep` asks it once more.
    if (task.keeps) return;
    if (task.nudges > 0) _ = task.refusals.fetchAdd(1, .monotonic);
    stop.slice(task);
    const pause = @min(longest_nudge_ms, @as(u64, 1) << @min(task.nudges, 3));
    task.nudges +|= 1;
    add(&task.nudge, after(pause));
}

/// `stopped` is set. Whether the task has a thread, and so is to be interrupted. One
/// that has none unwinds without a turn, because one thread is given to nobody.
pub fn stopped(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (task.over) return;
    cancel(&task.slice);
    cancel(&task.nudge);
    if (task.turn.at != .away) say(if (task.turn.hasThread()) c.ZL_TURN_STOP else c.ZL_TURN_LEAVE, task, 0, 0);
    const has_thread = turns.stop(&task.turn);
    deal(.another);
    // `Task.onThread` pursues one that gets a thread later.
    if (has_thread and task.pursuit.place == 0 and !task.landed) add(&task.pursuit, after(patience_ms));
}

/// Interrupt a stopped task until it ends or lets its thread go. Most end first.
pub fn pursue(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    if (!task.landed and task.pursuit.place == 0) add(&task.pursuit, after(patience_ms));
}

/// The stopped task has left Roc's code for good, so it needs no more signals.
pub fn landed(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    task.landed = true;
    cancel(&task.pursuit);
    cancel(&task.slice);
    cancel(&task.nudge);
}

/// After this the timer thread does not touch the task.
pub fn ended(task: *Task) void {
    mutex.lock();
    defer mutex.unlock();
    task.landed = true;
    task.over = true;
    cancel(&task.pursuit);
    takeTurn(task);
    deal(.leaving);
}

fn after(ms: u64) u64 {
    return coro.now() +| ms *| std.time.ns_per_ms;
}

fn cancel(entry: *Entry) void {
    if (entry.place != 0) entry.heap().remove(entry.place - 1);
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
        while (to_send) |task| {
            to_send = task.to_send;
            task.is_to_send = false;
            task.signal.raise();
            task.release();
        }
        const left = wait() orelse {
            changed.wait(&mutex);
            continue;
        };
        if (left != 0) {
            changed.timedWait(&mutex, .{ .duration = .fromNanoseconds(left) }) catch {};
            continue;
        }
        if (waits.first()) |entry| {
            if (entry.due <= clock()) {
                if (entry.due_to == .wake) {
                    wake(entry);
                } else {
                    waits.remove(0);
                    sliceEnded(entry.task());
                }
                continue;
            }
        }
        const entry = others.first() orelse continue;
        if (entry.due > coro.now()) continue;
        if (entry.due_to == .look or entry.due_to == .peer) {
            wake(entry);
            continue;
        }
        others.remove(0);
        if (entry.due_to == .nudge) {
            nudge(entry.task());
            continue;
        }
        // Under the lock, so the task has not ended and still has its thread.
        // `Task.onThread` arms it again if it has none.
        if (stop.interrupt(entry.task())) add(entry, after(again_ms));
    }
}

fn wake(entry: *Entry) void {
    entry.heap().remove(0);
    ready(entry.task());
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
