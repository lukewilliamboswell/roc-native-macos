const std = @import("std");
const builtin = @import("builtin");
const c = @import("zl_header");
const timers = @import("timers.zig");
const stops = @import("stop.zig");
const Task = @import("wait.zig").Task;

// How a job that computes past its slice gives way
// (docs/architecture-services.adoc, "The switch"). The handler of `stop.zig` copies
// the registers of Roc's code into the task and has the thread go on in `away`,
// on the job's stack. Ordinary code cannot set all registers and also jump, so
// `away` ends with an instruction that no processor has, and the handler of that
// trap puts the registers back. No call of a library is ever left half done.

/// `mcontext_t` starts with the state of an exception, which stays with the
/// signal that it belongs to. The threads' and the vectors' registers follow.
const exception_bytes = 16;

pub const Registers = struct {
    /// arm64 has 272 bytes of registers and 528 of vectors. An Intel thread that
    /// has used AVX-512 has the most, and what both sizes have comes first.
    const most = switch (builtin.cpu.arch) {
        .aarch64 => 272 + 528,
        else => 3072,
    };
    bytes: [most]u8 = undefined,
    count: usize = 0,

    fn size(context_bytes: usize) usize {
        return @min(context_bytes -| exception_bytes, most);
    }

    fn save(registers: *Registers, machine: [*]const u8, context_bytes: usize) void {
        registers.count = size(context_bytes);
        @memcpy(registers.bytes[0..registers.count], machine[exception_bytes..][0..registers.count]);
    }

    fn restore(registers: *const Registers, machine: [*]u8, context_bytes: usize) void {
        const count = @min(registers.count, size(context_bytes));
        @memcpy(machine[exception_bytes..][0..count], registers.bytes[0..count]);
    }
};

/// Roc may have this much below its stack pointer.
const red_zone = 128;
/// About what `away` and the recording may use of the job's stack.
const room = 64 * 1024;

/// From the handler, which found the task in Roc's code. False when the task
/// stays where it is.
pub fn begin(task: *Task, thread: *stops.Thread, machine: *stops.Machine, context_bytes: usize) bool {
    if (!stops.gives_way or thread.want.load(.acquire) != thread.run.load(.monotonic)) return false;
    const sp: usize = switch (builtin.cpu.arch) {
        .aarch64 => machine.sp,
        else => machine.rsp,
    };
    if (sp < task.lowest + room) return false;
    task.registers.save(@ptrCast(machine), context_bytes);
    const top = (sp - red_zone) & ~@as(usize, 15);
    switch (builtin.cpu.arch) {
        .aarch64 => {
            machine.x[0] = @intFromPtr(task);
            machine.sp = top;
            machine.pc = @intFromPtr(&away);
        },
        else => {
            machine.rdi = @intFromPtr(task);
            // As after a call.
            machine.rsp = top - 8;
            machine.rip = @intFromPtr(&away);
            const direction = 1 << 10;
            machine.rflags &= ~@as(u64, direction);
        },
    }
    return true;
}

/// On the job's stack, below what Roc has there.
fn away(task: *Task) callconv(.c) noreturn {
    // An older job can have ended since the signal was sent. This one then goes on.
    if (timers.isToGiveWay(task)) {
        c.zl_host_parked(task.context, c.ZL_PARK_SLICE);
        task.was_outside = false;
        task.offThread();
        timers.giveWay(task);
        task.awaitTurn();
        task.onThread();
        c.zl_host_resumed(task.context, c.ZL_PARK_SLICE);
    }
    if (task.stopped.load(.acquire)) stops._longjmp(task.guard.?, 1);
    const go_on: *const fn (*const Registers) callconv(.c) noreturn = @ptrCast(&goOn);
    go_on(&task.registers);
}

/// One instruction, so its address is the function's. Not a breakpoint, because
/// lldb stops at each of those and cannot be told to let one pass.
fn goOn() callconv(.naked) noreturn {
    switch (builtin.cpu.arch) {
        .aarch64 => asm volatile ("udf #0"),
        else => asm volatile ("ud2"),
    }
}

/// What the process did at such an instruction before.
var before: std.c.Sigaction = undefined;
pub var installed = false;

/// After the report of signals has been installed (`crash.zig`), if it is.
pub fn init() void {
    const action: std.c.Sigaction = .{
        .handler = .{ .sigaction = handle },
        // As for the report, which may run from here.
        .mask = ~std.mem.zeroes(std.c.sigset_t),
        .flags = std.c.SA.SIGINFO | std.c.SA.ONSTACK,
    };
    if (std.c.sigaction(.ILL, &action, &before) != 0) @panic("could not install the trap that continues a job");
    installed = true;
}

/// Any other such instruction is a fault, in Roc's code as in the host's.
fn handle(signal: std.c.SIG, info: *const std.c.siginfo_t, context: ?*anyopaque) callconv(.c) void {
    const interrupted: *const stops.Interrupted = @ptrCast(@alignCast(context.?));
    const machine = interrupted.machine;
    const pc: usize, const registers: usize = switch (builtin.cpu.arch) {
        .aarch64 => .{ machine.pc, machine.x[0] },
        else => .{ machine.rip, machine.rdi },
    };
    if (pc == @intFromPtr(&goOn)) {
        const saved: *const Registers = @ptrFromInt(registers);
        // The system owns x18, and nothing says that threads have the same in it.
        const own = if (builtin.cpu.arch == .aarch64) machine.x[18];
        saved.restore(@ptrCast(machine), interrupted.bytes);
        if (builtin.cpu.arch == .aarch64) machine.x[18] = own;
        return;
    }
    const plain = before.handler.handler;
    const calls = before.flags & std.c.SA.SIGINFO != 0 and plain != std.c.SIG.DFL and plain != std.c.SIG.IGN;
    if (calls) return before.handler.sigaction.?(signal, info, context);
    // The instruction runs again when this returns.
    _ = std.c.sigaction(signal, &before, null);
}
