const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime.zig");
const coro = @import("coro");
const Task = @import("wait.zig").Task;

// How a stopped job ends when it neither calls the host nor allocates
// (docs/architecture-services.adoc, "Stopping a job"). The timer thread sends
// SIGUSR1 to the thread that runs the job, and the handler jumps to the job's
// guard if it interrupted Roc's own code.

/// A thread that runs tasks. They live until the process ends, so an entry is
/// never given back.
pub const Thread = struct {
    self: std.atomic.Value(usize) = .init(0),
    /// A signal is on its way. A second one would join it and end nothing.
    pending: std.atomic.Value(bool) = .init(false),
    /// Where the handler last found code that it did not know, or zero.
    refused: std.atomic.Value(usize) = .init(0),
};

var threads: [coro.max_executors]Thread = @splat(.{});
var known = std.atomic.Value(usize).init(0);
threadlocal var here: ?*Thread = null;

/// This thread's entry. Not for the handler, because the first use of a
/// thread-local can allocate. Never inlined: a task can be on another thread
/// after a wait, and its caller could keep the address of the first one's.
pub noinline fn thisThread() *Thread {
    if (here) |thread| return thread;
    const index = known.fetchAdd(1, .monotonic);
    if (index >= threads.len) @panic("more threads run jobs than the worker runtime has");
    const thread = &threads[index];
    thread.self.store(@intFromPtr(std.c.pthread_self()), .release);
    here = thread;
    return thread;
}

fn entry() ?*Thread {
    const self = @intFromPtr(std.c.pthread_self());
    for (threads[0..@min(known.load(.monotonic), threads.len)]) |*thread| {
        if (thread.self.load(.acquire) == self) return thread;
    }
    return null;
}

const Range = struct { start: usize, end: usize };

/// Where Roc's compiled code is. Filled before the handler is installed.
var fixed: [2]Range = @splat(.{ .start = 0, .end = 0 });
/// The code that `roc main.roc` generates in memory. It belongs to no image, so
/// a refusal there finds it. Each hot reload adds an entry, and none is taken
/// away, because a job can still run the code that it started in.
const Generated = struct { range: Range, next: ?*const Generated };
var generated = std.atomic.Value(?*const Generated).init(null);
var generates = false;

pub fn init() void {
    // The page's Roc runs on this thread, and the handler may not be the first
    // to look for a task here.
    _ = runtime.running();

    const run_mode_only: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -5)))); // RTLD_MAIN_ONLY
    // The run shims export this. Their own code is no job's, and it may hold
    // locks, so it never counts as Roc's.
    generates = std.c.dlsym(run_mode_only, "roc_entrypoint") != null;
    findCode();

    var action: std.c.Sigaction = .{
        .handler = .{ .sigaction = handle },
        .mask = std.mem.zeroes(std.c.sigset_t),
        // The handler does not return when it ends a job, so the signal must
        // not stay blocked.
        .flags = std.c.SA.SIGINFO | std.c.SA.RESTART | std.c.SA.NODEFER,
    };
    if (std.c.sigaction(.USR1, &action, null) != 0) @panic("could not install the stop signal");
}

/// A dev build has Roc's code in a segment of its own. An optimized build has
/// it in `__TEXT,__text`, where a host from `Build.host_section` leaves nothing
/// of its own.
fn findCode() void {
    const header: *const std.macho.mach_header_64 = @ptrCast(@alignCast(std.c._dyld_get_image_header(0) orelse return));
    const slide = std.c._dyld_get_image_vmaddr_slide(0);
    var roc: Range = .{ .start = 0, .end = 0 };
    var text = roc;
    var host_apart = false;
    var at = @intFromPtr(header) + @sizeOf(std.macho.mach_header_64);
    for (0..header.ncmds) |_| {
        const command: *const std.macho.load_command = @ptrFromInt(at);
        defer at += command.cmdsize;
        if (command.cmd != .SEGMENT_64) continue;
        const segment: *const std.macho.segment_command_64 = @ptrFromInt(at);
        const sections: [*]const std.macho.section_64 = @ptrFromInt(at + @sizeOf(std.macho.segment_command_64));
        for (sections[0..segment.nsects]) |section| {
            const range: Range = .{ .start = section.addr + slide, .end = section.addr + slide + section.size };
            const name = std.mem.sliceTo(&section.sectname, 0);
            if (std.mem.eql(u8, std.mem.sliceTo(&section.segname, 0), "__ROC_TEXT")) {
                if (std.mem.eql(u8, name, "__text")) roc = range;
            } else if (std.mem.eql(u8, std.mem.sliceTo(&section.segname, 0), "__TEXT")) {
                if (std.mem.eql(u8, name, "__text")) text = range;
                if (std.mem.eql(u8, name, "__host")) host_apart = true;
            }
        }
    }
    fixed[0] = roc;
    if (host_apart and !generates) fixed[1] = text;
}

fn isRoc(pc: usize) bool {
    for (fixed) |range| {
        if (pc >= range.start and pc < range.end) return true;
    }
    var next = generated.load(.acquire);
    while (next) |image| : (next = image.next) {
        if (pc >= image.range.start and pc < image.range.end) return true;
    }
    return false;
}

/// Runs between two instructions of anything at all, so it takes no lock,
/// allocates nothing and calls only what POSIX allows here. In Roc's own code no
/// host frame is above the guard and Roc owns only the job's heap, so the jump
/// skips nothing that needs an end. Anywhere else it returns, and the timer
/// thread tries again.
fn handle(_: std.c.SIG, _: *const std.c.siginfo_t, context: ?*anyopaque) callconv(.c) void {
    const thread = entry() orelse return;
    thread.pending.store(false, .release);
    const cpu = std.debug.cpu_context.fromPosixSignalContext(context) orelse return;
    const pc: usize = cpu.getPc();
    if (!isRoc(pc)) {
        if (generates) thread.refused.store(pc, .monotonic);
        return;
    }
    const task = runtime.running() orelse return;
    const guard = task.guard orelse return;
    if (task.stopped.load(.acquire)) _longjmp(guard, 1);
}

extern "c" fn _longjmp(guard: *anyopaque, value: c_int) noreturn;

/// From the timer thread: interrupt a stopped task. Returns false if it is on no
/// thread, so there is nothing to interrupt until it gets one.
pub fn interrupt(task: *Task) bool {
    // Sequentially consistent, as in `Task.onThread`.
    const thread = task.thread.load(.seq_cst) orelse {
        _ = task.tries.fetchAdd(1, .monotonic);
        return false;
    };
    // A task that changes thread meanwhile is tried again. The other task is
    // not stopped, or is due for this as well.
    if (thread.pending.swap(true, .acq_rel)) return true;
    const tries = task.tries.fetchAdd(1, .monotonic) + 1;
    // Host code is refused too. So the search comes after twice as many tries
    // each time, and a job that stays in host code starts few.
    if (generates and std.math.isPowerOfTwo(tries)) findGenerated(thread.refused.swap(0, .monotonic));
    if (std.c.pthread_kill(@ptrFromInt(thread.self.load(.acquire)), .USR1) != 0) thread.pending.store(false, .release);
    return true;
}

/// PROC_PIDREGIONINFO, from libproc's sys/proc_info.h.
const RegionInfo = extern struct {
    protection: u32,
    others: [19]u32,
    address: u64,
    size: u64,
};
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

fn findGenerated(pc: usize) void {
    if (pc == 0 or isRoc(pc)) return;
    var owner: std.c.dl_info = undefined;
    if (std.c.dladdr(@ptrFromInt(pc), &owner) != 0) return;
    var region: RegionInfo = undefined;
    if (proc_pidinfo(std.c.getpid(), 7, pc, &region, @sizeOf(RegionInfo)) != @sizeOf(RegionInfo)) return;
    const executable = 4;
    if (region.protection & executable == 0) return;
    const image = std.heap.c_allocator.create(Generated) catch return;
    image.* = .{ .range = .{ .start = region.address, .end = region.address + region.size }, .next = generated.load(.monotonic) };
    generated.store(image, .release);
}
