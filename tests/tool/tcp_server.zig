//! The other side of the checks' TCP connections. It uses the system's own calls
//! and shares no code with the host. Each connection first sends one line:
//!
//!     echo          send back what comes, until the client ends
//!     greet         send a greeting and end
//!     pieces N S    send N bytes, S at a time, each after a byte from the client
//!     lines N L P   send N lines of L bytes with their end, P bytes at a time, and end
//!     unended N L P the same without the end of the last line
//!     sink N        read N bytes and answer with one
//!     gather N      wait until N clients have asked for this N, then answer each
//!                   with one byte and wait for its end
//!     hold          read and send nothing until the client goes
//!     flood ID      send without end
//!     sent ID       wait until the floods with this ID can send no more, and
//!                   answer with the bytes that they sent, in decimal, and end
//!     reset N       send N bytes and end with a reset
//!
//! `scripts/src/TcpServer.roc` starts it. It listens on 127.0.0.1 alone, on 16 ports,
//! because macOS is slow to open many connections to one. It prints `ready` when it
//! does, or `taken` when another program has one of the ports. It ends when
//! its standard input does, so it never outlives the check that started it.
const std = @import("std");
const c = std.c;

const Flood = struct { id: u64 = 0, open: std.atomic.Value(bool) = .init(false), sent: std.atomic.Value(u64) = .init(0) };
var floods: [1024]Flood = @splat(.{});
/// How many clients of each `gather N` are there, and how often all had come.
const Gathering = struct { here: u64 = 0, round: u64 = 0 };
var gatherings: [512]Gathering = @splat(.{});
var gathering: std.atomic.Value(bool) = .init(false);
var next_flood: std.atomic.Value(usize) = .init(0);

pub fn main() !void {
    (try std.Thread.spawn(.{}, endWithInput, .{})).detach();
    var listeners: [16]c.fd_t = undefined;
    for (&listeners, 0..) |*listener, index| listener.* = try listen(@intCast(47_017 + index)) orelse {
        _ = c.write(1, "taken\n", 6);
        return;
    };
    for (listeners[1..]) |listener| (try std.Thread.spawn(.{ .stack_size = 256 << 10 }, accept, .{listener})).detach();
    _ = c.write(1, "ready\n", 6);
    accept(listeners[0]);
}

/// Null when another program has the port.
fn listen(port: u16) !?c.fd_t {
    const listener = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    var on: c_int = 1;
    _ = c.setsockopt(listener, c.SOL.SOCKET, c.SO.REUSEADDR, &on, @sizeOf(c_int));
    const address: c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f00_0001) };
    // The server of the stage before can take a moment to go.
    var tries: usize = 0;
    while (c.bind(listener, @ptrCast(&address), @sizeOf(c.sockaddr.in)) != 0) : (tries += 1) {
        if (tries == 20) return null;
        sleepMs(50);
    }
    if (c.listen(listener, 256) != 0) return error.NoListener;
    return listener;
}

fn accept(listener: c.fd_t) void {
    var on: c_int = 1;
    while (true) {
        const fd = c.accept(listener, null, null);
        if (fd < 0) continue;
        _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &on, @sizeOf(c_int));
        // An answer of one byte does not wait for more.
        _ = c.setsockopt(fd, c.IPPROTO.TCP, 1, &on, @sizeOf(c_int));
        const thread = std.Thread.spawn(.{ .stack_size = 256 << 10 }, serve, .{fd}) catch {
            _ = c.close(fd);
            continue;
        };
        thread.detach();
    }
}

fn serve(fd: c.fd_t) void {
    defer _ = c.close(fd);
    var line: [64]u8 = undefined;
    var length: usize = 0;
    while (length < line.len) : (length += 1) {
        if (c.read(fd, line[length..].ptr, 1) != 1) return;
        if (line[length] == '\n') break;
    }
    var words = std.mem.tokenizeScalar(u8, line[0..length], ' ');
    const verb = words.next() orelse return;
    const first = number(words.next());
    const second = number(words.next());
    const third = number(words.next());
    if (std.mem.eql(u8, verb, "echo")) {
        var bytes: [4096]u8 = undefined;
        while (true) {
            const count = c.read(fd, &bytes, bytes.len);
            if (count <= 0 or !sendAll(fd, bytes[0..@intCast(count)])) return;
        }
    } else if (std.mem.eql(u8, verb, "greet")) {
        _ = sendAll(fd, "hello\n");
    } else if (std.mem.eql(u8, verb, "pieces")) {
        var left = first;
        while (left > 0) {
            var count = @min(left, second);
            left -= count;
            while (count > 0) {
                const part = @min(count, zeros.len);
                if (!sendAll(fd, zeros[0..part])) return;
                count -= part;
            }
            if (!readOne(fd)) return;
        }
    } else if (std.mem.eql(u8, verb, "lines") or std.mem.eql(u8, verb, "unended")) {
        // What is sent has at most a line for each byte of `part`, and a line can be longer.
        var part: [65_536]u8 = undefined;
        var at: u64 = 0;
        const all = first * second - @intFromBool(verb[0] == 'u');
        while (at < all) {
            const count: usize = @intCast(@min(third, part.len, all - at));
            for (part[0..count], at..) |*byte, place| byte.* = if ((place + 1) % second == 0) '\n' else '.';
            if (!sendAll(fd, part[0..count])) return;
            at += count;
        }
    } else if (std.mem.eql(u8, verb, "sink")) {
        var bytes: [65_536]u8 = undefined;
        var left = first;
        while (left > 0) {
            const count = c.read(fd, &bytes, bytes.len);
            if (count <= 0) return;
            left -|= @intCast(count);
        }
        _ = sendAll(fd, "!");
        _ = readOne(fd);
    } else if (std.mem.eql(u8, verb, "gather")) {
        if (!gather(fd, first)) return;
        _ = sendAll(fd, "!");
        _ = readOne(fd);
    } else if (std.mem.eql(u8, verb, "hold")) {
        _ = readOne(fd);
    } else if (std.mem.eql(u8, verb, "flood")) {
        const flood = &floods[next_flood.fetchAdd(1, .monotonic) % floods.len];
        flood.id = first;
        flood.sent.store(0, .monotonic);
        flood.open.store(true, .release);
        defer flood.open.store(false, .release);
        while (true) {
            const count = c.write(fd, &zeros, zeros.len);
            if (count <= 0) return;
            _ = flood.sent.fetchAdd(@intCast(count), .monotonic);
        }
    } else if (std.mem.eql(u8, verb, "sent")) {
        var before: u64 = 0;
        var still: usize = 0;
        while (still < 20) {
            sleepMs(10);
            const now = sentBy(first);
            still = if (now == before and now > 0) still + 1 else 0;
            before = now;
        }
        var text: [24]u8 = undefined;
        _ = sendAll(fd, std.fmt.bufPrint(&text, "{d}", .{before}) catch return);
    } else if (std.mem.eql(u8, verb, "reset")) {
        if (!sendAll(fd, zeros[0..@min(first, zeros.len)])) return;
        const linger: extern struct { on: c_int, seconds: c_int } = .{ .on = 1, .seconds = 0 };
        _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.LINGER, &linger, @sizeOf(@TypeOf(linger)));
    }
}

/// False when the client went before all had come.
fn gather(fd: c.fd_t, wanted: u64) bool {
    const group = &gatherings[@intCast(wanted % gatherings.len)];
    lock();
    const round = group.round;
    group.here += 1;
    if (group.here >= wanted) group.* = .{ .round = round + 1 };
    unlock();
    while (true) {
        var byte: [1]u8 = undefined;
        const is_gone = c.recv(fd, &byte, 1, c.MSG.PEEK | c.MSG.DONTWAIT) == 0;
        lock();
        const all_came = group.round != round;
        if (is_gone and !all_came) group.here -= 1;
        unlock();
        if (all_came) return true;
        if (is_gone) return false;
        sleepMs(5);
    }
}

fn lock() void {
    while (gathering.swap(true, .acquire)) sleepMs(1);
}

fn unlock() void {
    gathering.store(false, .release);
}

fn endWithInput() void {
    var bytes: [64]u8 = undefined;
    while (c.read(0, &bytes, bytes.len) > 0) {}
    c._exit(0);
}

const zeros: [65_536]u8 = @splat('.');

fn sleepMs(ms: c_long) void {
    const time: c.timespec = .{ .sec = 0, .nsec = ms * 1_000_000 };
    _ = c.nanosleep(&time, null);
}

fn number(word: ?[]const u8) u64 {
    return std.fmt.parseInt(u64, word orelse return 0, 10) catch 0;
}

fn sentBy(id: u64) u64 {
    var sum: u64 = 0;
    for (&floods) |*flood| {
        if (flood.open.load(.acquire) and flood.id == id) sum += flood.sent.load(.monotonic);
    }
    return sum;
}

fn readOne(fd: c.fd_t) bool {
    var byte: [1]u8 = undefined;
    return c.read(fd, &byte, 1) == 1;
}

fn sendAll(fd: c.fd_t, bytes: []const u8) bool {
    var sent: usize = 0;
    while (sent < bytes.len) {
        const count = c.write(fd, bytes[sent..].ptr, bytes.len - sent);
        if (count <= 0) return false;
        sent += @intCast(count);
    }
    return true;
}
