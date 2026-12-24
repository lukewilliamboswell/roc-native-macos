const std = @import("std");
const builtin = @import("builtin");
const c = @import("crash_header");

// Says where the app was when a signal ended it (docs/architecture.adoc,
// "When a signal ends the app"). The handler can interrupt anything, also an
// allocation or the dynamic linker, so it makes system calls and reads memory,
// and does nothing else.
//
// This is the root of an object that every app links. It must not refer to the worker
// runtime, or the linker would take that too.

pub const std_options_debug_io = std.Io.failing;
pub const std_options_debug_threaded_io = null;
/// A mistake in here ends the process by a trap. No host function could say more.
pub const panic = std.debug.no_panic;

comptime {
    checkExport("crash_report_signals", install);
    checkExport("crash_recorded", setRecorded);
}

fn checkExport(comptime name: []const u8, comptime function: anytype) void {
    if (@TypeOf(function) != @TypeOf(@field(c, name))) {
        @compileError("crash.h and Zig disagree on the signature of " ++ name);
    }
    @export(&function, .{ .name = name });
}

const signals = [_]std.c.SIG{ .SEGV, .BUS, .ILL, .TRAP, .FPE, .ABRT };
const most_frames = 32;
/// The images at launch, where the app and the frameworks that it links are.
/// To ask the linker for them later could wait for a lock.
var images: [2048]*const std.macho.mach_header_64 = undefined;
var image_count: usize = 0;
var stack: [64 << 10]u8 align(16) = undefined;
var reporting = std.atomic.Value(bool).init(false);

/// When the recording took the last rows that it has written.
var recorded = std.atomic.Value(u64).init(0);

fn setRecorded(at: u64) callconv(.c) void {
    recorded.store(at, .monotonic);
}

/// The clock of the recording, HostClock.now().
fn now() u64 {
    var time: std.c.timespec = undefined;
    if (std.c.clock_gettime(.UPTIME_RAW, &time) != 0) return 0;
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

/// Call once, on the main thread, before any other thread starts and before the worker
/// runtime. Installed later, it would take the trap of a job that goes on for the end
/// of the app.
fn install() callconv(.c) void {
    while (image_count < images.len) : (image_count += 1) {
        const header = std.c._dyld_get_image_header(@intCast(image_count)) orelse break;
        images[image_count] = @ptrCast(@alignCast(header));
    }
    // A main thread that has used up its stack has no room for the handler.
    // The worker runtime gives its threads such a stack as well.
    var own: std.c.stack_t = .{ .sp = &stack, .size = stack.len, .flags = 0 };
    _ = std.c.sigaltstack(&own, null);
    var action: std.c.Sigaction = .{
        .handler = .{ .sigaction = handle },
        .mask = ~std.mem.zeroes(std.c.sigset_t),
        .flags = std.c.SA.SIGINFO | std.c.SA.ONSTACK,
    };
    for (signals) |signal| _ = std.c.sigaction(signal, &action, null);
}

/// The process still ends by the signal: the default action is back, and the
/// signal that is raised here arrives when the handler returns.
fn handle(signal: std.c.SIG, info: *const std.c.siginfo_t, context: ?*anyopaque) callconv(.c) void {
    // The first thread to fail tells its story, and ends the others.
    if (reporting.swap(true, .acquire)) while (true) std.atomic.spinLoopHint();
    report(signal, @intFromPtr(info.addr), context);
    var default: std.c.Sigaction = .{ .handler = .{ .handler = std.c.SIG.DFL }, .mask = std.mem.zeroes(std.c.sigset_t), .flags = 0 };
    for (signals) |each| _ = std.c.sigaction(each, &default, null);
    _ = std.c.raise(signal);
}

/// Each line is written as soon as it is known, so a fault in here loses only
/// what comes after it.
fn report(signal: std.c.SIG, address: usize, context: ?*anyopaque) void {
    var line: Line = .{};
    line.text("roc-native-macos: the app stopped on signal ");
    line.number(@backingInt(signal), 10);
    if (signal == .SEGV or signal == .BUS) {
        line.text(" at the address 0x");
        line.number(address, 16);
    }
    line.text(" on ");
    if (pthread_main_np() != 0) {
        line.text("the main thread");
    } else {
        var thread: ThreadInfo = undefined;
        const name = thread.read();
        line.text(if (name.len == 0) "a thread without a name" else "the thread \"");
        line.text(name);
        if (name.len != 0) line.text("\"");
    }
    line.write();
    const at = recorded.load(.monotonic);
    if (at != 0) {
        line = .{};
        line.text("  the recording ends ");
        line.number((now() -| at) / std.time.ns_per_ms, 10);
        line.text(" ms before this");
        line.write();
    }

    const registers = std.debug.cpu_context.fromPosixSignalContext(context) orelse return;
    const pc = registers.getPc();
    frame(0, pc);
    var count: usize = 1;
    // A function that calls nothing has no frame, and neither has a jump to an
    // address without code. The link register names their caller.
    if (builtin.cpu.arch == .aarch64) {
        const link = code(registers.x[30]);
        if (place(pc).symbol.ptr != place(link).symbol.ptr or pc == 0) {
            frame(count, link);
            count += 1;
        }
    }
    var record = registers.getFp();
    var known: Region = .{};
    // The records can lead from the stack of a signal to that of the code that it
    // interrupted, so their addresses are in no order.
    while (count < most_frames and record != 0 and record % @alignOf(usize) == 0) {
        if (!known.holds(record)) known = Region.at(record) orelse return;
        const pair: *const [2]usize = @ptrFromInt(record);
        if (pair[1] == 0) return;
        frame(count, code(pair[1]));
        count += 1;
        record = pair[0];
    }
}

/// An address of code without the signature that arm64e puts above it.
fn code(address: usize) usize {
    return if (builtin.cpu.arch == .aarch64) address & ((1 << 47) - 1) else address;
}

fn frame(index: usize, pc: usize) void {
    var line: Line = .{};
    line.text("  ");
    line.number(index, 10);
    line.text(" ");
    // A call that never returns can be the last instruction of its function, so
    // a return address is looked up by the call before it.
    const back: usize = if (index == 0 or pc == 0) 0 else 1;
    const found = place(pc - back);
    if (found.image.len == 0) {
        line.text("0x");
        line.number(pc, 16);
    } else {
        line.text(found.image);
        line.text(" ");
        line.text(if (found.symbol.len == 0) "?" else found.symbol);
        line.text(" + ");
        line.number(found.offset + back, 10);
    }
    line.write();
}

/// Without a symbol, the offset counts from the start of the image.
const Place = struct { image: []const u8 = "", symbol: [:0]const u8 = "", offset: usize = 0 };

fn place(pc: usize) Place {
    for (images[0..image_count], 0..) |header, index| {
        if (placeIn(header, index == 0, pc)) |found| return found;
    }
    return .{};
}

fn placeIn(header: *const std.macho.mach_header_64, is_app: bool, pc: usize) ?Place {
    var name: []const u8 = if (is_app) "app" else "?";
    var slide: usize = 0;
    var inside = false;
    var link_edit: ?*const std.macho.segment_command_64 = null;
    var table: ?*const std.macho.symtab_command = null;
    var at = @intFromPtr(header) + @sizeOf(std.macho.mach_header_64);
    for (0..header.ncmds) |_| {
        const command: *const std.macho.load_command = @ptrFromInt(at);
        switch (command.cmd) {
            .SEGMENT_64 => {
                const segment: *const std.macho.segment_command_64 = @ptrFromInt(at);
                const segment_name = std.mem.sliceTo(&segment.segname, 0);
                // It comes before the segments that the slide is needed for.
                if (std.mem.eql(u8, segment_name, "__TEXT")) slide = @intFromPtr(header) -% segment.vmaddr;
                if (std.mem.eql(u8, segment_name, "__LINKEDIT")) link_edit = segment;
                const executable = segment.initprot.EXEC;
                if (executable and pc -% (segment.vmaddr +% slide) < segment.vmsize) inside = true;
            },
            .SYMTAB => table = @ptrFromInt(at),
            .ID_DYLIB => {
                const path: [*:0]const u8 = @ptrFromInt(at + @as(*const std.macho.dylib_command, @ptrFromInt(at)).dylib.name);
                const whole = std.mem.span(path);
                name = whole[if (std.mem.lastIndexOfScalar(u8, whole, '/')) |slash| slash + 1 else 0..];
            },
            else => {},
        }
        at += command.cmdsize;
    }
    if (!inside) return null;
    var found: Place = .{ .image = name, .offset = pc - @intFromPtr(header) };
    const symbols = table orelse return found;
    const data = link_edit orelse return found;
    const base = data.vmaddr +% slide -% data.fileoff;
    const entries: [*]align(4) const std.macho.nlist_64 = @ptrFromInt(base + symbols.symoff);
    var nearest: usize = 0;
    for (entries[0..symbols.nsyms]) |*entry| {
        if (entry.n_type.bits.is_stab != 0 or entry.n_type.bits.type != .sect) continue;
        const value = entry.n_value +% slide;
        if (value > pc or value <= nearest) continue;
        nearest = value;
        found.symbol = std.mem.span(@as([*:0]const u8, @ptrFromInt(base + symbols.stroff + entry.n_strx)));
        found.offset = pc - value;
    }
    return found;
}

extern "c" fn pthread_main_np() c_int;
extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, size: c_int) c_int;

/// Memory that can be read. The flavor PROC_PIDREGIONINFO and the layout of
/// proc_regioninfo are in XNU's open source:
/// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info.h
const Region = struct {
    start: usize = 0,
    end: usize = 0,

    fn holds(region: Region, record: usize) bool {
        return record >= region.start and record < region.end and region.end - record >= 2 * @sizeOf(usize);
    }

    fn at(record: usize) ?Region {
        var info: extern struct { protection: u32, others: [19]u32, address: u64, size: u64 } = undefined;
        if (proc_pidinfo(std.c.getpid(), 7, record, &info, @sizeOf(@TypeOf(info))) != @sizeOf(@TypeOf(info))) return null;
        const region: Region = .{ .start = info.address, .end = info.address + info.size };
        return if (info.protection & 1 != 0 and region.holds(record)) region else null;
    }
};

/// The flavor PROC_PIDTHREADID64INFO and proc_threadinfo, from the same file.
const ThreadInfo = extern struct {
    times: [2]u64,
    others: [8]i32,
    name: [64]u8,

    fn read(info: *ThreadInfo) []const u8 {
        var id: u64 = 0;
        _ = std.c.pthread_threadid_np(null, &id);
        if (proc_pidinfo(std.c.getpid(), 15, id, info, @sizeOf(ThreadInfo)) != @sizeOf(ThreadInfo)) return "";
        return std.mem.sliceTo(&info.name, 0);
    }
};

/// A longer line is cut, and keeps its end.
const Line = struct {
    bytes: [512]u8 = undefined,
    length: usize = 0,

    fn text(line: *Line, added: []const u8) void {
        const room = line.bytes.len - 1 - line.length;
        const taken = added[0..@min(added.len, room)];
        @memcpy(line.bytes[line.length..][0..taken.len], taken);
        line.length += taken.len;
    }

    fn number(line: *Line, value: usize, base: usize) void {
        var digits: [20]u8 = undefined;
        var start = digits.len;
        var rest = value;
        while (true) {
            start -= 1;
            digits[start] = "0123456789abcdef"[rest % base];
            rest /= base;
            if (rest == 0) break;
        }
        line.text(digits[start..]);
    }

    fn write(line: *Line) void {
        line.bytes[line.length] = '\n';
        _ = std.c.write(2, &line.bytes, line.length + 1);
    }
};
