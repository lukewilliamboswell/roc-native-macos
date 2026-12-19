//! Stage B: Swift on a coroutine's stack. Each job is
//!   zio coroutine entry (Zig) -> hz_guarded_swift (C) -> swift_hazard
//!   (Swift) -> [roc_job (Roc) -> host_sleep (Zig)] -> zio suspends
//! and resumes on the same thread (pinned) or on any (work stealing).
//!
//!   HAZARD      which test of Hazards.swift (0..)
//!   JOBS        jobs run at once, each given its number as its role (1)
//!   EXECUTORS   zio executor threads (4)
//!   STOP_MS     when not 0: stop every job after this long
//!   NOISE       coroutines that compute and yield, so that a woken job is
//!               often stolen by another executor (2)
const std = @import("std");
const zio = @import("zio");
const options = @import("build_options");

pub const zio_options: zio.Options = .{
    .scheduling = if (options.pinned) .pinned else .work_stealing,
};

const JmpBuf = extern struct { words: [48]c_int align(16) };
extern fn hz_guarded_swift(jump: *JmpBuf, out: *u64, which: u64, role: u64) bool;
extern fn hz_unwind(jump: *JmpBuf) noreturn;
extern fn hz_tid() u64;
extern fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern fn write(fd: c_int, bytes: [*]const u8, len: usize) isize;
extern fn usleep(us: c_uint) c_int;
extern fn posix_memalign(out: *?*anyopaque, alignment: usize, size: usize) c_int;
extern fn free(ptr: ?*anyopaque) void;
extern fn pthread_key_create(key: *usize, destructor: ?*const anyopaque) c_int;
extern fn pthread_getspecific(key: usize) ?*anyopaque;
extern fn pthread_setspecific(key: usize, value: ?*anyopaque) c_int;

const Job = struct {
    role: u64 = 0,
    jump: JmpBuf = undefined,
    /// The innermost jump point: Swift's own guarded Roc call replaces the
    /// outer one for as long as it runs.
    target: *JmpBuf = undefined,
    stop: std.atomic.Value(bool) = .init(false),
    answer: u64 = 0,
    unwound: bool = false,
    moved: u32 = 0,
    done: std.atomic.Value(bool) = .init(false),
    event: zio.Event = .init,
    waiting: std.atomic.Value(bool) = .init(false),
    handle: zio.JoinHandle(void) = undefined,
};

var job_key: usize = 0;
var flags: [16]std.atomic.Value(u64) = @splat(.init(0));
var hazard: u64 = 0;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = write(1, line.ptr, line.len);
}

fn number(name: [*:0]const u8, default: u64) u64 {
    const text = std.mem.span(getenv(name) orelse return default);
    return std.fmt.parseInt(u64, text, 10) catch default;
}

fn current() *Job {
    return @ptrCast(@alignCast(pthread_getspecific(job_key) orelse @panic("no job on this thread")));
}

/// The hosted function, and Swift's way to park: wait `ms`, and say whether
/// the job came back on another thread. A stopped job unwinds from here.
export fn host_sleep(ms: u64) callconv(.c) u64 {
    const job = current();
    const before = hz_tid();
    _ = pthread_setspecific(job_key, null);
    if (ms == 0) {
        // Wait to be woken by a thread that is no executor: the woken job
        // is then taken by whichever executor finds it first.
        job.event.reset();
        job.waiting.store(true, .release);
        job.event.wait() catch {};
    } else {
        zio.sleep(.fromMilliseconds(@intCast(ms))) catch {};
    }
    _ = pthread_setspecific(job_key, job);
    if (job.stop.load(.acquire)) {
        job.unwound = true;
        hz_unwind(job.target);
    }
    if (hz_tid() != before) {
        job.moved += 1;
        return 1;
    }
    return 0;
}

/// Swift's guarded Roc call sets the innermost jump point, and restores it.
export fn hz_set_target(jump: ?*JmpBuf) callconv(.c) ?*JmpBuf {
    const job = current();
    const was = job.target;
    job.target = jump orelse &job.jump;
    return was;
}

export fn hz_flag(index: u64) callconv(.c) u64 {
    return flags[index].load(.acquire);
}

export fn hz_set_flag(index: u64, value: u64) callconv(.c) void {
    flags[index].store(value, .release);
}

export fn hz_add_flag(index: u64, value: u64) callconv(.c) u64 {
    return flags[index].fetchAdd(value, .acq_rel) + value;
}

export fn roc_alloc(size: usize, alignment: usize) callconv(.c) *anyopaque {
    var raw: ?*anyopaque = null;
    if (posix_memalign(&raw, @max(alignment, 16), 16 + @max(size, 1)) != 0) @panic("out of memory");
    @as(*usize, @ptrCast(@alignCast(raw.?))).* = size;
    return @ptrFromInt(@intFromPtr(raw.?) + 16);
}

export fn roc_dealloc(ptr: ?*anyopaque, _: usize) callconv(.c) void {
    if (ptr) |p| free(@ptrFromInt(@intFromPtr(p) - 16));
}

export fn roc_realloc(ptr: ?*anyopaque, size: usize, alignment: usize) callconv(.c) *anyopaque {
    const next = roc_alloc(size, alignment);
    if (ptr) |old| {
        const had = @as(*usize, @ptrFromInt(@intFromPtr(old) - 16)).*;
        const from: [*]const u8 = @ptrCast(old);
        const to: [*]u8 = @ptrCast(next);
        @memcpy(to[0..@min(had, size)], from[0..@min(had, size)]);
        roc_dealloc(old, alignment);
    }
    return next;
}

export fn roc_dbg(bytes: ?[*]const u8, len: usize) callconv(.c) void {
    if (bytes) |text| say("[dbg] {s}", .{text[0..len]});
}
export fn roc_expect_failed(bytes: ?[*]const u8, len: usize) callconv(.c) void {
    if (bytes) |text| say("[expect failed] {s}", .{text[0..len]});
}
export fn roc_crashed(bytes: ?[*]const u8, len: usize) callconv(.c) void {
    if (bytes) |text| say("[crashed] {s}", .{text[0..len]});
    std.process.exit(4);
}

var all_done: std.atomic.Value(bool) = .init(false);
var all_jobs: []Job = &.{};

/// A thread that is no executor: it wakes every job that waits at its event.
fn waker() void {
    while (!all_done.load(.acquire)) {
        for (all_jobs) |*job| {
            if (job.waiting.swap(false, .acq_rel)) job.event.set();
        }
        _ = usleep(20);
    }
}
extern fn mach_absolute_time() u64;

/// Keeps some executors busy: a job woken behind one of these is taken by
/// an idle executor, which is how a job changes thread under work stealing.
fn noise() void {
    while (!all_done.load(.acquire)) {
        const until = mach_absolute_time() + 5_000;
        while (mach_absolute_time() < until) std.atomic.spinLoopHint();
        zio.yield() catch return;
    }
}

fn runJob(job: *Job) void {
    _ = pthread_setspecific(job_key, job);
    job.target = &job.jump;
    var out: u64 = 0;
    if (hz_guarded_swift(&job.jump, &out, hazard, job.role)) job.answer = out;
    _ = pthread_setspecific(job_key, null);
    job.done.store(true, .release);
}

export fn main(_: c_int, _: [*][*:0]u8) c_int {
    hazard = number("HAZARD", 0);
    const count = number("JOBS", 1);
    const stop_ms = number("STOP_MS", 0);
    _ = pthread_key_create(&job_key, null);
    const rt = zio.Runtime.init(std.heap.c_allocator, .{
        .executors = .exact(@intCast(number("EXECUTORS", 4))),
        .enable_main_executor = false,
    }) catch @panic("zio did not start");
    const jobs = std.heap.c_allocator.alloc(Job, count) catch @panic("out of memory");
    all_jobs = jobs;
    for (jobs) |*job| job.* = .{};
    const waker_thread = std.Thread.spawn(.{}, waker, .{}) catch @panic("no waker thread");
    for (jobs, 0..) |*job, i| {
        job.role = i;
        job.handle = rt.spawn(runJob, .{job}) catch @panic("spawn refused");
    }
    const noisy = number("NOISE", 2);
    const noises = std.heap.c_allocator.alloc(zio.JoinHandle(void), noisy) catch @panic("out of memory");
    for (noises) |*handle| handle.* = rt.spawn(noise, .{}) catch @panic("spawn refused");
    if (stop_ms != 0) {
        _ = usleep(@intCast(stop_ms * 1000));
        for (jobs) |*job| {
            job.stop.store(true, .release);
            job.handle.requestCancel();
        }
    }
    for (jobs) |*job| job.handle.join();
    all_done.store(true, .release);
    waker_thread.join();
    for (noises) |*handle| handle.join();
    var buf: [256]u8 = undefined;
    var used: usize = 0;
    for (jobs) |*job| {
        const part = std.fmt.bufPrint(buf[used..], " job{}=answer:{},moved:{},unwound:{}", .{ job.role, job.answer, job.moved, @intFromBool(job.unwound) }) catch break;
        used += part.len;
    }
    say("hazard={} sched={s}{s} flags={},{},{},{},{},{},{},{}", .{
        hazard,                 if (options.pinned) "pinned" else "work_stealing", buf[0..used],
        flags[0].load(.acquire), flags[1].load(.acquire),                           flags[2].load(.acquire),
        flags[3].load(.acquire), flags[4].load(.acquire),                           flags[5].load(.acquire),
        flags[6].load(.acquire), flags[7].load(.acquire),
    });
    return 0;
}
