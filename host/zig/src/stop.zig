const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime.zig");
const coro = @import("coro");
const Task = @import("wait.zig").Task;
const preempt = @import("preempt.zig");

// How a stopped job ends when it neither calls the host nor allocates
// (docs/architecture-services.adoc, "Stopping a job"). The timer thread sends
// SIGUSR1 to the thread that runs the job. If that interrupted Roc's own code,
// the job goes on with a jump to its guard.

/// A thread that runs tasks. They live until the process ends, so an entry is
/// never given back.
pub const Thread = struct {
    self: std.atomic.Value(usize) = .init(0),
    /// A signal is on its way. A second one would join it and end nothing.
    pending: std.atomic.Value(bool) = .init(false),
    /// Where the handler last found code that it did not know, or zero.
    refused: std.atomic.Value(usize) = .init(0),
    /// Counts the times that a job began or went on here, and the count whose
    /// slice is over.
    run: std.atomic.Value(u64) = .init(0),
    want: std.atomic.Value(u64) = .init(0),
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
pub var fixed: [2]Range = @splat(.{ .start = 0, .end = 0 });
/// The code that `roc main.roc` generates in memory. It belongs to no image, so
/// a refusal there finds it. Each hot reload adds an entry, and none is taken
/// away, because a job can still run the code that it started in.
const Generated = struct { range: Range, next: ?*const Generated };
var generated = std.atomic.Value(?*const Generated).init(null);
var generates = false;

/// What runs Roc's code: the processor alone, the interpreter in the program, or a
/// run shim of `roc main.roc`.
const Program = enum { compiled, interpreted, run };
var program: Program = .compiled;
/// Whether a job may give way in the middle of its code. Where it may not, the
/// jobs run as they did without slices, and no signal is sent for one.
pub var gives_way = false;

/// The interpreter keeps things in a thread's storage, so it cannot go on on
/// another thread. The frames of a run shim are below the code that it generates,
/// and may hold as much. No Intel Mac has run the switch
/// (plans/workers/14-preempt-a-job-past-its-slice.md, "Open check: Intel").
fn mayGiveWay(arch: std.Target.Cpu.Arch, in: Program) bool {
    return arch == .aarch64 and in == .compiled;
}

fn thisProgram() Program {
    const run_mode_only: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -5)))); // RTLD_MAIN_ONLY
    // The run shims export this. Their own code is no job's, and it may hold
    // locks, so it never counts as Roc's.
    if (std.c.dlsym(run_mode_only, "roc_entrypoint") != null) return .run;
    if (std.c.dlsym(run_mode_only, "roc_entrypoint_from_image") != null) return .interpreted;
    return .compiled;
}

pub fn givesWay() callconv(.c) u8 {
    return @intFromBool(mayGiveWay(builtin.cpu.arch, thisProgram()));
}

/// For the test that is to run the switch on an Intel Mac.
pub fn giveWayOnAnyProcessor() void {
    gives_way = mayGiveWay(.aarch64, program);
}
/// The memory that holds the host's own code and libSystem's, which is never
/// unloaded. A stopped job in host code is mostly in one of these.
var hosts: [2]Range = @splat(.{ .start = 0, .end = 0 });

pub fn init() void {
    // The page's Roc runs on this thread, and the handler may not be the first
    // to look for a task here.
    _ = runtime.running();

    program = thisProgram();
    generates = program == .run;
    gives_way = mayGiveWay(builtin.cpu.arch, program);
    findCode();
    if (generates) {
        for (&hosts, [_]usize{ @intFromPtr(&handle), @intFromPtr(&std.c.getpid) }) |*range, pc| {
            if (regionAt(pc)) |region| range.* = region.range;
        }
    }

    var action: std.c.Sigaction = .{
        .handler = .{ .sigaction = handle },
        .mask = std.mem.zeroes(std.c.sigset_t),
        // On the stack that zio gives each executor for faults. The system ends
        // the process when it cannot write a signal's frame, which happened on
        // the jobs' own stacks (docs/architecture-services.adoc, "Stopping a
        // job").
        .flags = std.c.SA.SIGINFO | std.c.SA.RESTART | std.c.SA.ONSTACK,
    };
    if (std.c.sigaction(.USR1, &action, null) != 0) @panic("could not install the stop signal");
    preempt.init();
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

fn isIn(ranges: []const Range, pc: usize) bool {
    for (ranges) |range| {
        if (pc >= range.start and pc < range.end) return true;
    }
    return false;
}

fn isRoc(pc: usize) bool {
    if (isIn(&fixed, pc)) return true;
    var next = generated.load(.acquire);
    while (next) |image| : (next = image.next) {
        if (pc >= image.range.start and pc < image.range.end) return true;
    }
    return false;
}

/// The head of ucontext_t and of what its last field points to, from
/// sys/_types/_ucontext.h and mach/{arm,i386}/_structs.h.
pub const Interrupted = extern struct {
    onstack: c_int,
    mask: std.c.sigset_t,
    stack: std.c.stack_t,
    link: ?*Interrupted,
    bytes: usize,
    machine: *Machine,
};
pub const Machine = switch (builtin.cpu.arch) {
    .aarch64 => extern struct {
        fault: [2]u64,
        x: [30]u64,
        lr: u64,
        sp: u64,
        pc: u64,
    },
    .x86_64 => extern struct {
        fault: [2]u64,
        rax: u64,
        rbx: u64,
        rcx: u64,
        rdx: u64,
        rdi: u64,
        rsi: u64,
        rbp: u64,
        rsp: u64,
        others: [8]u64,
        rip: u64,
        rflags: u64,
    },
    else => @compileError("the host runs on arm64 and x86_64"),
};

/// Runs between two instructions of anything at all, so it takes no lock,
/// allocates nothing and calls only what POSIX allows here. In Roc's own code no
/// host frame is above the guard and Roc owns only the job's heap, so the jump
/// skips nothing that needs an end. Anywhere else it changes nothing, and the
/// timer thread tries again.
///
/// It always returns, and the jump is the job's next instruction. The return
/// takes the thread off the signal's stack and unblocks the signal. A jump from
/// here would do neither.
fn handle(_: std.c.SIG, _: *const std.c.siginfo_t, context: ?*anyopaque) callconv(.c) void {
    const thread = entry() orelse return;
    thread.pending.store(false, .release);
    const interrupted: *const Interrupted = @ptrCast(@alignCast(context orelse return));
    const machine = interrupted.machine;
    const pc: usize = switch (builtin.cpu.arch) {
        .aarch64 => machine.pc,
        else => machine.rip,
    };
    if (!isRoc(pc)) {
        if (generates) thread.refused.store(pc, .monotonic);
        return;
    }
    const task = runtime.running() orelse return;
    const guard = task.guard orelse return;
    if (!task.stopped.load(.acquire)) {
        _ = preempt.begin(task, thread, machine, interrupted.bytes);
        return;
    }
    switch (builtin.cpu.arch) {
        .aarch64 => {
            machine.x[0] = @intFromPtr(guard);
            machine.x[1] = 1;
            machine.pc = @intFromPtr(&_longjmp);
        },
        else => {
            machine.rdi = @intFromPtr(guard);
            machine.rsi = 1;
            machine.rip = @intFromPtr(&_longjmp);
            // As after a call, which has pushed its return address. The jump
            // gives up everything below the guard, so nothing here is lost.
            machine.rsp = (machine.rsp & ~@as(u64, 15)) - 8;
        },
    }
}

pub extern "c" fn _longjmp(guard: *anyopaque, value: c_int) noreturn;

/// The signals that stops have sent.
pub var signals: u64 = 0;

/// Looks for generated code at the addresses where the handler refused a task.
/// Most are host code, which `hosts` or one call tells. Each address that nothing explains
/// doubles the number of tries until the next search.
pub const Search = struct {
    next: u32 = 0,
    pause: u32 = 1,

    fn at(search: *Search, tries: u32, pc: usize) void {
        if (pc == 0 or tries < search.next or isRoc(pc) or isIn(&hosts, pc)) return;
        var owner: std.c.dl_info = undefined;
        if (std.c.dladdr(@ptrFromInt(pc), &owner) != 0) return;
        const range = codeAt(pc) orelse {
            search.next = tries +| search.pause;
            search.pause *|= 2;
            return;
        };
        const image = std.heap.c_allocator.create(Generated) catch return;
        image.* = .{ .range = range, .next = generated.load(.monotonic) };
        generated.store(image, .release);
    }
};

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
    if (generates) task.search.at(tries, thread.refused.swap(0, .monotonic));
    _ = @atomicRmw(u64, &signals, .Add, 1, .release);
    if (std.c.pthread_kill(@ptrFromInt(thread.self.load(.acquire)), .USR1) != 0) thread.pending.store(false, .release);
    return true;
}

/// The slice of the task is over. A signal that arrives when the thread has gone
/// on to another run changes nothing.
pub fn slice(task: *Task) void {
    if (!gives_way) return;
    const thread = task.thread.load(.acquire) orelse return;
    const run = thread.run.load(.acquire);
    if (task.thread.load(.acquire) != thread) return;
    if (thread.pending.swap(true, .acq_rel)) return;
    thread.want.store(run, .release);
    if (std.c.pthread_kill(@ptrFromInt(thread.self.load(.acquire)), .USR1) != 0) thread.pending.store(false, .release);
}

/// PROC_PIDREGIONINFO, from XNU's open source:
/// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info.h
const RegionInfo = extern struct {
    protection: u32,
    others: [19]u32,
    address: u64,
    size: u64,
};
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

/// The executable region that holds `pc`.
fn codeAt(pc: usize) ?Range {
    const region = regionAt(pc) orelse return null;
    return if (region.executable) region.range else null;
}

/// The region that holds `pc`. For an address that is not mapped the system
/// describes the next one. All system libraries share one region, which it
/// describes as memory that is only read.
fn regionAt(pc: usize) ?struct { range: Range, executable: bool } {
    var region: RegionInfo = undefined;
    if (proc_pidinfo(std.c.getpid(), 7, pc, &region, @sizeOf(RegionInfo)) != @sizeOf(RegionInfo)) return null;
    if (pc < region.address or pc - region.address >= region.size) return null;
    const execute = 4;
    return .{
        .range = .{ .start = region.address, .end = region.address + region.size },
        .executable = region.protection & execute != 0,
    };
}

test "the interrupted registers are where the standard library reads them" {
    var machine = std.mem.zeroes(Machine);
    var interrupted: Interrupted = undefined;
    interrupted.machine = &machine;
    switch (builtin.cpu.arch) {
        .aarch64 => {
            machine.x[0] = 1;
            machine.x[1] = 2;
            machine.sp = 3;
            machine.pc = 4;
            const read = std.debug.cpu_context.fromPosixSignalContext(&interrupted).?;
            try std.testing.expectEqual([_]u64{ 1, 2, 3, 4 }, [_]u64{ read.x[0], read.x[1], read.sp, read.pc });
        },
        else => {
            machine.rdi = 1;
            machine.rsi = 2;
            machine.rsp = 3;
            machine.rip = 4;
            const read = std.debug.cpu_context.fromPosixSignalContext(&interrupted).?;
            try std.testing.expectEqual([_]u64{ 1, 2, 3, 4 }, [_]u64{ read.gprs.get(.rdi), read.gprs.get(.rsi), read.gprs.get(.rsp), read.gprs.get(.rip) });
        },
    }
}

test "a job gives way only in compiled code on arm64" {
    for ([_]std.Target.Cpu.Arch{ .aarch64, .x86_64 }) |arch| {
        for (std.enums.values(Program)) |in| try std.testing.expectEqual(arch == .aarch64 and in == .compiled, mayGiveWay(arch, in));
    }
}

test "code is found only at an address inside it" {
    const page = std.heap.pageSize();
    const none: std.c.MAP = .{ .TYPE = .PRIVATE, .ANONYMOUS = true };
    const pages = std.c.mmap(null, 2 * page, .{ .READ = true }, none, -1, 0);
    try std.testing.expect(pages != std.c.MAP_FAILED);
    const first = @intFromPtr(pages);
    try std.testing.expectEqual(0, std.c.mprotect(@ptrFromInt(first + page), page, .{ .READ = true, .EXEC = true }));
    try std.testing.expectEqual(null, codeAt(first));
    try std.testing.expectEqual(0, std.c.munmap(@ptrFromInt(first), page));
    try std.testing.expectEqual(null, codeAt(first));
    try std.testing.expectEqual(first + page, codeAt(first + page + 8).?.start);
}

test "the memory of host code is found" {
    for ([_]usize{ @intFromPtr(&handle), @intFromPtr(&std.c.getpid) }) |pc| try std.testing.expect(isIn(&.{regionAt(pc).?.range}, pc));
}

test "only a search that explains nothing delays the next" {
    var search: Search = .{};
    // Host code, for as long as a job stays in it.
    for (1..1000) |tries| search.at(@intCast(tries), @intFromPtr(&std.c.getpid));
    try std.testing.expectEqual(0, search.next);
    var data: usize = 0;
    for (1000..1100) |tries| search.at(@intCast(tries), @intFromPtr(&data));
    try std.testing.expectEqual(1127, search.next);
}
