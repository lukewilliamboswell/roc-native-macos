//! The bench host: Roc jobs on zio coroutines, and the same jobs on a thread
//! each as the baseline.
//!
//! A job is one guarded call of `roc_job`. On the `coro` engine it is a
//! `zio.Runtime` task and its hosted functions park the task's coroutine
//! with Roc's frames on its stack; on the `thread` engine it is a thread of
//! its own and they block it, which is all a job can do in the host today.
//! Either way the host owns the allocator symbols: every Roc allocation is
//! linked into its job's list, and a handle (`Box(U64)`) is a slot of a
//! typed heap in a reserved address range, so `roc_dealloc` of an address in
//! that range releases the host resource behind it.
const std = @import("std");
const zio = @import("zio");
const build_options = @import("build_options");

pub const pinned = build_options.pinned;

// ---------------------------------------------------------------- C side

pub const JmpBuf = extern struct { words: [48]c_int align(16) };

extern fn spike_guarded_job(jump: *JmpBuf, in_call: *volatile bool, out: *u64, kind: u64, arg: u64) bool;
extern fn spike_unwind(jump: *JmpBuf) noreturn;
extern fn spike_jmp_buf_size() usize;
pub extern fn spike_footprint() u64;
pub extern fn spike_virtual() u64;
pub extern fn spike_now_ns() u64;
pub extern fn spike_tid() u64;
extern fn spike_self() usize;
extern fn spike_kill(thread: usize, sig: c_int) c_int;
pub extern fn spike_cores() u64;
pub extern fn spike_sysctl_int(name: [*:0]const u8) i64;
pub extern fn spike_nofile(want: u64) u64;
pub extern fn spike_open_files() u64;
extern fn spike_install_stop(handler: *const fn (c_int) callconv(.c) void) void;
extern fn spike_sigusr1() c_int;
extern fn spike_thread_start(out: *usize, stack_bytes: usize, body: *const fn (?*anyopaque) callconv(.c) ?*anyopaque, arg: ?*anyopaque) c_int;
extern fn spike_thread_join(thread: usize) void;
pub extern fn spike_sleep_until_ns(deadline: u64) void;
extern fn spike_interactive() void;
extern fn spike_barrier() void;
extern fn spike_linger0(fd: c_int) void;
extern fn spike_install_preempt(handler: *const fn (usize, *anyopaque) callconv(.c) void) void;
extern fn spike_copy_context(to: *anyopaque, from: *const anyopaque) void;
extern fn spike_raise_preempt() noreturn;
pub extern fn spike_signal_round_trip(count: u64) f64;
extern fn spike_sigusr2() c_int;
extern fn spike_text_end() usize;
extern fn spike_roc_segment(length: *usize) usize;
extern fn spike_thread_cpu_ns() u64;
extern fn spike_signal_at_edge(limit: usize, gap: usize, sig: c_int) u64;
extern fn spike_canary(iterations: u64) u64;
extern fn spike_canary_end() void;
extern fn spike_host_text_end() void;
extern fn roc_job(kind: u64, arg: u64) u64;
extern fn spike_gate_size() usize;
extern fn spike_gate_init(gate: *CGate) void;
extern fn spike_gate_open(gate: *CGate) void;
extern fn spike_gate_reset(gate: *CGate) void;
extern fn spike_gate_kick(gate: *CGate) void;
extern fn spike_gate_wait(gate: *CGate, deadline_ns: u64, stop: *volatile bool, take: c_int) c_int;
pub extern fn spike_listen(port: *u16) c_int;
pub extern fn spike_accept(listener: c_int) c_int;
extern fn spike_connect(port: u16) c_int;

extern "c" fn malloc(size: usize) ?*anyopaque;
extern "c" fn calloc(count: usize, size: usize) ?*anyopaque;
extern "c" fn free(ptr: ?*anyopaque) void;
extern "c" fn posix_memalign(out: *?*anyopaque, alignment: usize, size: usize) c_int;
pub extern "c" fn write(fd: c_int, bytes: [*]const u8, len: usize) isize;
extern "c" fn read(fd: c_int, bytes: [*]u8, len: usize) isize;
pub extern "c" fn close(fd: c_int) c_int;
extern "c" fn shutdown(fd: c_int, how: c_int) c_int;
extern "c" fn pthread_key_create(key: *usize, destructor: ?*const anyopaque) c_int;
extern "c" fn pthread_getspecific(key: usize) ?*anyopaque;
extern "c" fn pthread_setspecific(key: usize, value: ?*anyopaque) c_int;
extern "c" fn mmap(addr: ?*anyopaque, len: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64) ?*anyopaque;
pub extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn strtoull(text: [*:0]const u8, end: ?*?[*:0]const u8, base: c_int) u64;
pub extern "c" fn _exit(code: c_int) noreturn;
pub extern "c" fn usleep(us: c_uint) c_int;
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;

pub fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    _ = write(1, text.ptr, text.len);
}

pub fn die(comptime fmt: []const u8, args: anytype) noreturn {
    say("FATAL: " ++ fmt, args);
    _exit(3);
}

pub fn envNumber(name: [*:0]const u8, default: u64) u64 {
    const text = getenv(name) orelse return default;
    return strtoull(text, null, 10);
}

pub fn envIs(name: [*:0]const u8, value: []const u8) bool {
    const text = getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(text), value);
}

pub fn envText(name: [*:0]const u8, default: []const u8) []const u8 {
    const text = getenv(name) orelse return default;
    return std.mem.span(text);
}

pub fn allocSlice(comptime T: type, count: usize) []T {
    const raw = calloc(@max(count, 1), @sizeOf(T)) orelse die("out of memory", .{});
    const many: [*]T = @ptrCast(@alignCast(raw));
    return many[0..count];
}

// ---------------------------------------------------------------- the engine

pub const Engine = enum { coro, thread };
pub var engine: Engine = .coro;
pub var rt: *zio.Runtime = undefined;
pub var executors: u64 = 1;
pub var stack_reserve: usize = 0;
pub var stack_commit: usize = 0;
/// The baseline's stack, as host/Workers.swift reserves one: 64 MiB.
pub var thread_stack: usize = 64 << 20;
pub var start_ns: u64 = 0;

pub fn sinceMs(ns: u64) f64 {
    return @as(f64, @floatFromInt(spike_now_ns() - ns)) / 1e6;
}

/// What a job waits at until the harness opens it.
const CGate = extern struct { bytes: [128]u8 align(16) };

pub const Gate = struct {
    event: zio.Event = .init,
    c: CGate = undefined,

    pub fn init(self: *Gate) void {
        self.event = .init;
        spike_gate_init(&self.c);
    }

    /// Let every waiter through. From any thread.
    pub fn open(self: *Gate) void {
        if (engine == .coro) self.event.set() else spike_gate_open(&self.c);
    }

    pub fn reset(self: *Gate) void {
        if (engine == .coro) self.event.reset() else spike_gate_reset(&self.c);
    }
};

// ---------------------------------------------------------------- the trace

/// One transition of a job or a handle, for the model (spike/models). Off
/// unless BENCH_TRACE names a file; on, a record is one atomic add and six
/// stores into memory reserved up front. `use`, `use_end` and `refuse` are
/// an operation on a handle beginning, ending and being refused; the number
/// of a `finished` is the allocations the job left.
pub const Action = enum(u8) { submit, admit, park, wake, resume_, mint, drop, release, stop_requested, stopped, finished, faulted, use, use_end, refuse, preempt };

const Record = extern struct { action: u8, cause: u8, pad: u16 = 0, job: u32, a: u64, tid: u64 };

pub var tracing: bool = false;
var trace_records: []Record = &.{};
var trace_next: std.atomic.Value(u64) = .init(0);

pub const Cause = enum(u8) { none, sleep, gate, timer, socket, swap, queue, close, connect, stop, slice, signal };

pub inline fn trace(action: Action, job: u32, cause: Cause, a: u64) void {
    if (!tracing) return;
    traceSlow(action, job, cause, a);
}

noinline fn traceSlow(action: Action, job: u32, cause: Cause, a: u64) void {
    const at = trace_next.fetchAdd(1, .monotonic);
    if (at >= trace_records.len) return;
    trace_records[at] = .{ .action = @backingInt(action), .cause = @backingInt(cause), .job = job, .a = a, .tid = spike_tid() };
}

fn traceInit() void {
    if (getenv("BENCH_TRACE") == null) return;
    const count = envNumber("BENCH_TRACE_RECORDS", 8 << 20);
    const base = mmap(null, count * @sizeOf(Record), 3, 0x1002, -1, 0) orelse die("cannot reserve the trace", .{});
    if (@intFromPtr(base) == std.math.maxInt(usize)) die("cannot reserve the trace", .{});
    const many: [*]Record = @ptrCast(@alignCast(base));
    trace_records = many[0..count];
    tracing = true;
}

/// Write the trace: `seq action job cause arg thread`, one transition a line.
pub fn traceWrite() void {
    const path = getenv("BENCH_TRACE") orelse return;
    // O_WRONLY|O_CREAT|O_TRUNC.
    const fd = open(path, 0x601, @as(c_int, 0o644));
    if (fd < 0) return;
    const count = @min(trace_next.load(.acquire), trace_records.len);
    var buf: [1 << 16]u8 = undefined;
    var used: usize = 0;
    const names = [_][]const u8{ "submit", "admit", "park", "wake", "resume", "mint", "drop", "release", "stop_requested", "stopped", "finished", "faulted", "use", "use_end", "refuse", "preempt" };
    const causes = [_][]const u8{ "none", "sleep", "gate", "timer", "socket", "swap", "queue", "close", "connect", "stop", "slice", "signal" };
    for (trace_records[0..count], 0..) |record, seq| {
        if (used + 160 > buf.len) {
            _ = write(fd, &buf, used);
            used = 0;
        }
        const line = std.fmt.bufPrint(buf[used..], "{} {s} {} {s} {} {}\n", .{ seq, names[record.action], record.job, causes[record.cause], record.a, record.tid }) catch break;
        used += line.len;
    }
    _ = write(fd, &buf, used);
    _ = close(fd);
    if (trace_next.load(.acquire) > trace_records.len) say("trace: {} transitions were dropped (BENCH_TRACE_RECORDS)", .{trace_next.load(.acquire) - trace_records.len});
}

// ---------------------------------------------------------------- jobs

/// The bytes before each allocation of a job: the links of its heap list,
/// the size Roc asked for and the distance to the allocation's start, as
/// host/Workers.swift keeps them.
const Link = extern struct {
    prev: ?*Link,
    next: ?*Link,
    size: usize,
    header: usize,
};
const link_bytes = @sizeOf(Link);

pub const Outcome = enum(u8) { pending, done, stopped, faulted };

pub const Job = struct {
    index: u32 = 0,
    kind: u64 = 0,
    arg: u64 = 0,
    result: u64 = 0,
    outcome: Outcome = .pending,

    jump: JmpBuf = undefined,
    /// A guarded call is running: an unwind may leave it. Set and cleared by
    /// the C trampoline, inside the frame the jump point lives in.
    in_call: bool = false,
    /// Host code is running for the job (an allocation, a hosted function):
    /// the stop signal must not unwind from here.
    in_host: bool = false,
    stop: std.atomic.Value(bool) = .init(false),
    /// The watcher's request: the job has held its thread past its slice
    /// and must give it up at the next safe point.
    want: std.atomic.Value(bool) = .init(false),
    /// The job is off its thread because it was preempted.
    preempted: std.atomic.Value(bool) = .init(false),
    /// Times it gave up its thread on a signal, at a safe point of its
    /// own, and of those the times it resumed on another thread.
    preempts_signal: u32 = 0,
    /// The signal frame the job must be put back from, once it runs on
    /// another thread than the one that took the signal.
    restore_from: ?*anyopaque = null,
    preempts_slice: u32 = 0,
    preempt_moves: u32 = 0,
    /// The thread running the job, 0 while it is parked or not started.
    running_on: std.atomic.Value(usize) = .init(0),

    head: ?*Link = null,
    live_bytes: usize = 0,
    live_count: usize = 0,
    allocations: usize = 0,
    peak_bytes: usize = 0,

    /// The gate `gate!` waits at: the job's own, or one the harness shares.
    gate: ?*Gate = null,
    own: Gate = .{},
    partner: ?*Job = null,
    /// The descriptor a blocking read of the baseline is waiting on.
    blocked_fd: std.atomic.Value(c_int) = .init(-1),

    start_tid: u64 = 0,
    park_tid: u64 = 0,
    migrations: u32 = 0,
    parks: u32 = 0,
    stack_used: usize = 0,
    stack_committed: usize = 0,
    note: u64 = 0,
    start_ns: u64 = 0,
    park_ns: u64 = 0,
    woke_ns: u64 = 0,
    finish_ns: u64 = 0,
    /// When the harness asked it to wake, for the latency of that wake.
    fire_ns: u64 = 0,
    /// The most a timed wait overran its time.
    late_ns: u64 = 0,

    handle: Handle = undefined,
    thread: usize = 0,
    local: JobLocal.Node = .unset,

    pub fn latencyNs(self: *const Job) u64 {
        return self.woke_ns -| self.fire_ns;
    }
};

const Handle = zio.JoinHandle(void);
const JobLocal = zio.TaskLocal(*Job);
var job_local: JobLocal = .{};

var job_key: usize = 0;
/// How `roc_alloc` finds the job: 0 the thread's key (set when the job
/// starts and again after every resume), 1 the coroutine (zio's task-local).
pub var lookup_mode: u64 = 0;
pub var check_lookup: bool = false;

inline fn keyJob() ?*Job {
    return @ptrCast(@alignCast(pthread_getspecific(job_key)));
}

pub fn currentJob() ?*Job {
    if (lookup_mode == 1) return job_local.get();
    const job = keyJob();
    if (check_lookup and engine == .coro) {
        // The key must name the job whose coroutine is running here.
        if (job_local.get() != job) die("the thread's key and the coroutine's task-local name different jobs", .{});
    }
    return job;
}

pub var parked: std.atomic.Value(u64) = .init(0);
pub var finished: std.atomic.Value(u64) = .init(0);
pub var started: std.atomic.Value(u64) = .init(0);
pub var crossed: std.atomic.Value(u64) = .init(0);
pub var signal_unwinds: std.atomic.Value(u64) = .init(0);
pub var leaked_allocations: std.atomic.Value(u64) = .init(0);
pub var connect_failures: std.atomic.Value(u64) = .init(0);
pub var last_connect_error: std.atomic.Value(i64) = .init(0);
pub var server_port: u16 = 0;

/// Why the last `socket!` failed: zio's error, or the baseline's errno.
pub fn connectError(buf: []u8) []const u8 {
    const code = last_connect_error.load(.monotonic);
    if (code == 0) return "none";
    if (code < 0) return std.fmt.bufPrint(buf, "errno_{}", .{-code}) catch "errno";
    return @errorName(@errorFromInt(@as(u16, @intCast(code))));
}

/// When every `sleep!(herd_sleep)` of a crawl is due: one instant, so the
/// timers fire as a herd.
pub var herd_at_ns: u64 = 0;
pub const herd_sleep: u64 = 999_999_999;

pub fn nowMs() u64 {
    return (spike_now_ns() - start_ns) / 1_000_000;
}

// ---------------------------------------------------------------- the typed heap

/// A handle is a `Box(U64)`: a refcount word, then the token. Its memory is
/// one 16-byte slot of this heap, so `roc_dealloc` knows a handle by its
/// address alone, on any thread and with no job in hand. Each job owns
/// `slots_per_job` consecutive slots (its table), so minting needs no lock;
/// a slot's generation outlives the job, so a token of an earlier owner
/// never resolves.
pub var slots_per_job: usize = 8;
const box_stride = 16;
const box_header = 8;

pub const Kind = enum(u8) { none, timer, socket };

const retired_bit: u32 = 1 << 31;
const live_bit: u32 = 1 << 30;
const ops_mask: u32 = live_bit - 1;

const Slot = struct {
    /// `live_bit`, `retired_bit` and the operations in flight. Whoever takes
    /// it to "retired with no operation" destroys the resource, once.
    word: std.atomic.Value(u32) = .init(0),
    generation: u32 = 0,
    kind: Kind = .none,
    value: u64 = 0,
    mint_tid: u64 = 0,
    drop_ns: u64 = 0,
};

var heap_base: usize = 0;
var heap_bytes: usize = 0;
var slots: []Slot = &.{};

pub var live_resources: std.atomic.Value(i64) = .init(0);
pub var minted: std.atomic.Value(u64) = .init(0);
pub var released: std.atomic.Value(u64) = .init(0);
pub var released_other_thread: std.atomic.Value(u64) = .init(0);
pub var released_while_parked: std.atomic.Value(u64) = .init(0);
pub var stale_refusals: std.atomic.Value(u64) = .init(0);
pub var sockets_closed: std.atomic.Value(u64) = .init(0);
pub var cap_faults: std.atomic.Value(u64) = .init(0);
/// From the last drop to the resource being closed, summed and the worst.
pub var close_ns_sum: std.atomic.Value(u64) = .init(0);
pub var close_ns_max: std.atomic.Value(u64) = .init(0);
pub var close_count: std.atomic.Value(u64) = .init(0);

pub fn heapInit(jobs: usize) void {
    const count = jobs * slots_per_job;
    heap_bytes = count * box_stride;
    // PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANON: reserved, backed when touched.
    const base = mmap(null, heap_bytes, 3, 0x1002, -1, 0) orelse die("cannot reserve the typed heap", .{});
    if (@intFromPtr(base) == std.math.maxInt(usize)) die("cannot reserve the typed heap", .{});
    heap_base = @intFromPtr(base);
    slots = allocSlice(Slot, count);
    for (slots) |*slot| slot.* = .{};
}

fn tokenOf(index: usize, generation: u32) u64 {
    return (@as(u64, generation) << 32) | @as(u64, @intCast(index + 1));
}

/// Mint a handle in `job`'s table: a unique box Roc will own. A job past
/// its table's capacity is a resource-limit fault of that job.
fn mint(job: *Job, kind: Kind, value: u64) *anyopaque {
    const first = @as(usize, job.index) * slots_per_job;
    for (first..first + slots_per_job) |index| {
        const slot = &slots[index];
        if (slot.word.load(.acquire) != 0) continue;
        slot.generation +%= 1;
        slot.kind = kind;
        slot.value = value;
        slot.mint_tid = spike_tid();
        slot.word.store(live_bit, .release);
        _ = live_resources.fetchAdd(1, .monotonic);
        _ = minted.fetchAdd(1, .monotonic);
        trace(.mint, job.index, if (kind == .timer) .timer else .socket, tokenOf(index, slot.generation));
        const at = heap_base + index * box_stride;
        @as(*isize, @ptrFromInt(at)).* = 1;
        @as(*u64, @ptrFromInt(at + box_header)).* = tokenOf(index, slot.generation);
        return @ptrFromInt(at + box_header);
    }
    if (kind == .socket) _ = close(@intCast(value));
    _ = cap_faults.fetchAdd(1, .monotonic);
    fault(job);
}

/// The slot a token names for `job`, with one operation counted in flight,
/// or null when the token is stale, foreign or already released.
fn begin(job: *Job, token: u64, kind: Kind) ?*Slot {
    const index = @as(usize, @intCast(token & 0xffff_ffff)) -% 1;
    const first = @as(usize, job.index) * slots_per_job;
    if (index < first or index >= first + slots_per_job) return refuse(job, token);
    const slot = &slots[index];
    if (slot.generation != @as(u32, @intCast(token >> 32)) or slot.kind != kind) return refuse(job, token);
    var word = slot.word.load(.acquire);
    while (true) {
        if (word & live_bit == 0 or word & retired_bit != 0) return refuse(job, token);
        word = slot.word.cmpxchgWeak(word, word + 1, .acq_rel, .acquire) orelse {
            // For the model: an operation is in flight on the handle from here.
            trace(.use, job.index, if (kind == .timer) .timer else .socket, token);
            return slot;
        };
    }
}

fn refuse(job: *Job, token: u64) ?*Slot {
    _ = stale_refusals.fetchAdd(1, .monotonic);
    trace(.refuse, job.index, .none, token);
    return null;
}

/// An operation ended. True when the handle was released while it ran: the
/// operation held the last reference, and the resource went with it.
fn end(slot: *Slot) bool {
    // For the model, and before the count goes down: a release this ends
    // the wait of is logged after it.
    if (tracing) trace(.use_end, @intCast(slotIndex(slot) / slots_per_job), .none, tokenOf(slotIndex(slot), slot.generation));
    const before = slot.word.fetchSub(1, .acq_rel);
    if (before & retired_bit == 0) return false;
    if (before & ops_mask == 1) destroy(slot);
    return true;
}

/// The last reference to a handle went (`roc_dealloc`, or a stopped job's
/// ledger). With an operation in flight the resource waits for it.
fn retire(slot: *Slot, owner: u32) void {
    var word = slot.word.load(.acquire);
    while (true) {
        if (word & live_bit == 0 or word & retired_bit != 0) die("a handle was released twice", .{});
        if (slot.word.cmpxchgWeak(word, word | retired_bit, .acq_rel, .acquire)) |seen| {
            word = seen;
            continue;
        }
        break;
    }
    slot.drop_ns = spike_now_ns();
    _ = released.fetchAdd(1, .monotonic);
    if (slot.mint_tid != spike_tid()) _ = released_other_thread.fetchAdd(1, .monotonic);
    trace(.drop, owner, .none, tokenOf(slotIndex(slot), slot.generation));
    if (word & ops_mask == 0) {
        destroy(slot);
    } else {
        _ = released_while_parked.fetchAdd(1, .monotonic);
        // Destruction never blocks: ask the operation in flight to end.
        if (slot.kind == .socket) _ = shutdown(@intCast(slot.value), 2);
    }
}

fn slotIndex(slot: *Slot) usize {
    return (@intFromPtr(slot) - @intFromPtr(slots.ptr)) / @sizeOf(Slot);
}

fn destroy(slot: *Slot) void {
    const index = slotIndex(slot);
    if (slot.kind == .socket) {
        spike_linger0(@intCast(slot.value));
        if (engine == .coro) {
            // zio keeps a registration for the descriptor, so zio closes it.
            // On a job's coroutine this parks the job, inside roc_dealloc.
            const job = keyJob();
            if (job) |j| beforePark(j, .close);
            const socket: zio.net.Socket = .{ .handle = @intCast(slot.value), .address = undefined };
            socket.close();
            if (job) |j| _ = afterResume(j);
        } else {
            _ = close(@intCast(slot.value));
        }
        _ = sockets_closed.fetchAdd(1, .monotonic);
    }
    const took = spike_now_ns() -| slot.drop_ns;
    _ = close_ns_sum.fetchAdd(took, .monotonic);
    _ = close_ns_max.fetchMax(took, .monotonic);
    _ = close_count.fetchAdd(1, .monotonic);
    trace(.release, @intCast(index / slots_per_job), .none, tokenOf(index, slot.generation));
    slot.kind = .none;
    _ = live_resources.fetchSub(1, .monotonic);
    slot.word.store(0, .release);
}

/// A stopped job's ledger: every handle of its table that Roc still held.
pub fn retireAll(job: *Job) usize {
    var count: usize = 0;
    const first = @as(usize, job.index) * slots_per_job;
    for (first..first + slots_per_job) |index| {
        const word = slots[index].word.load(.acquire);
        if (word & live_bit != 0 and word & retired_bit == 0) {
            retire(&slots[index], job.index);
            count += 1;
        }
    }
    return count;
}

// ---------------------------------------------------------------- the allocator symbols

fn checkStop(job: *Job) void {
    if (job.in_call and job.stop.load(.acquire)) {
        job.in_host = false;
        spike_unwind(&job.jump);
    }
}

/// Unwind the job's call with a fault of its own.
fn fault(job: *Job) noreturn {
    job.outcome = .faulted;
    job.in_host = false;
    spike_unwind(&job.jump);
}

fn allocate(job: *Job, size: usize, alignment: usize) *anyopaque {
    const header = if (alignment > link_bytes) alignment else link_bytes;
    var raw: ?*anyopaque = null;
    if (posix_memalign(&raw, @max(alignment, 16), header + @max(size, 1)) != 0 or raw == null) die("out of memory", .{});
    const payload = @intFromPtr(raw.?) + header;
    const link: *Link = @ptrFromInt(payload - link_bytes);
    link.* = .{ .prev = null, .next = job.head, .size = size, .header = header };
    if (job.head) |next| next.prev = link;
    job.head = link;
    job.live_bytes += size;
    job.live_count += 1;
    job.allocations += 1;
    if (job.live_bytes > job.peak_bytes) job.peak_bytes = job.live_bytes;
    return @ptrFromInt(payload);
}

fn deallocate(job: *Job, ptr: *anyopaque) void {
    const link: *Link = @ptrFromInt(@intFromPtr(ptr) - link_bytes);
    if (link.prev) |prev| prev.next = link.next else job.head = link.next;
    if (link.next) |next| next.prev = link.prev;
    job.live_bytes -= link.size;
    job.live_count -= 1;
    free(@ptrFromInt(@intFromPtr(ptr) - link.header));
}

fn discardHeap(job: *Job) usize {
    var count: usize = 0;
    var cursor = job.head;
    while (cursor) |link| {
        cursor = link.next;
        free(@ptrFromInt(@intFromPtr(link) + link_bytes - link.header));
        count += 1;
    }
    job.head = null;
    job.live_bytes = 0;
    job.live_count = 0;
    return count;
}

export fn roc_alloc(size: usize, alignment: usize) callconv(.c) *anyopaque {
    const job = currentJob() orelse die("roc_alloc outside a job", .{});
    job.in_host = true;
    checkStop(job);
    const ptr = allocate(job, size, alignment);
    if (job.want.load(.monotonic)) preemptYield(job, .slice, null);
    job.in_host = false;
    return ptr;
}

export fn roc_dealloc(ptr: ?*anyopaque, alignment: usize) callconv(.c) void {
    _ = alignment;
    const at = @intFromPtr(ptr orelse return);
    // A handle is known by its address: no job, no thread.
    if (at -% heap_base < heap_bytes) {
        const offset = at - heap_base;
        if (offset % box_stride != 0) die("roc_dealloc inside a handle", .{});
        const index = offset / box_stride;
        const job = keyJob();
        if (job) |j| j.in_host = true;
        retire(&slots[index], @intCast(index / slots_per_job));
        if (job) |j| j.in_host = false;
        return;
    }
    const job = currentJob() orelse die("roc_dealloc outside a job", .{});
    job.in_host = true;
    deallocate(job, ptr.?);
    job.in_host = false;
}

export fn roc_realloc(ptr: ?*anyopaque, size: usize, alignment: usize) callconv(.c) *anyopaque {
    const job = currentJob() orelse die("roc_realloc outside a job", .{});
    job.in_host = true;
    checkStop(job);
    const next = allocate(job, size, alignment);
    if (ptr) |old| {
        const link: *Link = @ptrFromInt(@intFromPtr(old) - link_bytes);
        const from: [*]const u8 = @ptrCast(old);
        const to: [*]u8 = @ptrCast(next);
        @memcpy(to[0..@min(link.size, size)], from[0..@min(link.size, size)]);
        deallocate(job, old);
    }
    if (job.want.load(.monotonic)) preemptYield(job, .slice, null);
    job.in_host = false;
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
    if (keyJob()) |job| {
        if (job.in_call) fault(job);
    }
    _exit(4);
}

// ---------------------------------------------------------------- parking

/// A hosted function is about to make the job wait.
fn beforePark(job: *Job, cause: Cause) void {
    if (engine == .coro) {
        const coro = zio.coro.Coroutine.getCurrent() orelse die("a job is not on a coroutine", .{});
        const info = coro.context.stack_info;
        job.stack_used = info.base - @frameAddress();
        job.stack_committed = info.base - info.limit;
        // The key names the job running on this thread, and nothing of this
        // job runs here until it resumes.
        _ = pthread_setspecific(job_key, null);
        slotLeave();
    }
    job.park_tid = spike_tid();
    job.park_ns = spike_now_ns();
    job.parks += 1;
    job.running_on.store(0, .release);
    trace(.park, job.index, cause, 0);
    _ = parked.fetchAdd(1, .monotonic);
}

/// The job goes on, perhaps on another thread: say whose thread this is
/// now. Returns whether it moved.
noinline fn afterResume(job: *Job) bool {
    _ = parked.fetchSub(1, .monotonic);
    if (engine == .coro) {
        _ = pthread_setspecific(job_key, job);
        slotEnter(job);
    }
    job.woke_ns = spike_now_ns();
    job.running_on.store(spike_self(), .release);
    const tid = spike_tid();
    trace(.resume_, job.index, .none, tid);
    if (tid != job.park_tid) {
        job.migrations += 1;
        return true;
    }
    return false;
}

fn hosted(name: []const u8) *Job {
    const job = currentJob() orelse die("{s} outside a job", .{name});
    job.in_host = true;
    checkStop(job);
    return job;
}

/// Leave a hosted function: unwind if the job was stopped while it waited.
fn leave(job: *Job) void {
    checkStop(job);
    if (job.want.load(.monotonic)) preemptYield(job, .slice, null);
    job.in_host = false;
}

/// Wait `ms` on the job's own account; a stop ends the wait early.
fn waitMs(job: *Job, ms: u64) void {
    if (engine == .coro) {
        if (ms == 0) {
            zio.yield() catch {};
        } else {
            zio.sleep(.fromMilliseconds(@intCast(ms))) catch {};
        }
    } else if (ms == 0) {
        _ = usleep(0);
    } else {
        _ = spike_gate_wait(&job.own.c, spike_now_ns() + ms * 1_000_000, &job.stop.raw, 0);
    }
}

fn waitGate(job: *Job, gate: *Gate, take: bool) void {
    if (engine == .coro) {
        gate.event.wait() catch {};
        if (take) gate.event.reset();
    } else {
        _ = spike_gate_wait(&gate.c, 0, &job.stop.raw, @intFromBool(take));
    }
}

export fn host_sleep(ms: u64) callconv(.c) u64 {
    const job = hosted("sleep!");
    var wait = ms;
    if (ms == herd_sleep) wait = (herd_at_ns -| spike_now_ns()) / 1_000_000 + 1;
    beforePark(job, .sleep);
    waitMs(job, wait);
    const moved = afterResume(job);
    if (wait > 0 and !job.stop.load(.acquire)) job.late_ns = @max(job.late_ns, (job.woke_ns - job.park_ns) -| wait * 1_000_000);
    leave(job);
    return @intFromBool(moved);
}

export fn host_gate() callconv(.c) u64 {
    const job = hosted("gate!");
    const gate = job.gate orelse &job.own;
    beforePark(job, .gate);
    waitGate(job, gate, gate == &job.own);
    const moved = afterResume(job);
    leave(job);
    return @intFromBool(moved);
}

export fn host_swap() callconv(.c) u64 {
    const job = hosted("swap!");
    const partner = job.partner orelse die("job {} has no partner", .{job.index});
    beforePark(job, .swap);
    trace(.wake, partner.index, .swap, 0);
    partner.own.open();
    waitGate(job, &job.own, true);
    const moved = afterResume(job);
    leave(job);
    return @intFromBool(moved);
}

export fn host_timer(ms: u64) callconv(.c) *anyopaque {
    const job = hosted("timer!");
    const box = mint(job, .timer, nowMs() + ms);
    job.in_host = false;
    return box;
}

export fn host_wait(token: u64) callconv(.c) u64 {
    const job = hosted("wait!");
    const slot = begin(job, token, .timer) orelse {
        job.in_host = false;
        return 1;
    };
    const now = nowMs();
    beforePark(job, .timer);
    waitMs(job, slot.value -| now);
    _ = afterResume(job);
    const gone = end(slot);
    leave(job);
    return if (gone) 2 else 0;
}

/// `await!` is given the box, not a token read from it: the reference is
/// the host's for the length of the wait, so Roc cannot drop the handle
/// under the operation. The host drops it when the wait is over.
export fn host_await(box: *u64) callconv(.c) u64 {
    const job = hosted("await!");
    const token = box.*;
    const slot = begin(job, token, .timer);
    if (slot) |found| {
        const now = nowMs();
        beforePark(job, .timer);
        waitMs(job, found.value -| now);
        _ = afterResume(job);
        _ = end(found);
    }
    // Drop the host's reference, as Roc decrements a box.
    const count: *isize = @ptrFromInt(@intFromPtr(box) - box_header);
    count.* -= 1;
    if (count.* == 0) roc_dealloc(@ptrCast(count), 8);
    job.in_host = true;
    leave(job);
    return if (slot == null) 1 else 0;
}

export fn host_socket() callconv(.c) *anyopaque {
    const job = hosted("socket!");
    var fd: c_int = -1;
    beforePark(job, .connect);
    if (engine == .coro) {
        const address = zio.net.IpAddress.initIp4(.{ 127, 0, 0, 1 }, server_port);
        if (address.connect(.{})) |stream| {
            fd = @intCast(stream.socket.handle);
        } else |err| {
            last_connect_error.store(@intFromError(err), .monotonic);
        }
    } else {
        fd = spike_connect(server_port);
        if (fd < 0) last_connect_error.store(fd, .monotonic);
    }
    _ = afterResume(job);
    if (fd < 0) {
        _ = connect_failures.fetchAdd(1, .monotonic);
        checkStop(job);
        fault(job);
    }
    if (job.stop.load(.acquire)) {
        closeNow(fd);
        checkStop(job);
    }
    const box = mint(job, .socket, @intCast(fd));
    job.in_host = false;
    return box;
}

fn closeNow(fd: c_int) void {
    spike_linger0(fd);
    if (engine == .coro) {
        const socket: zio.net.Socket = .{ .handle = @intCast(fd), .address = undefined };
        socket.close();
    } else {
        _ = close(fd);
    }
}

const RocList = extern struct {
    elements: ?[*]u8,
    length: usize,
    capacity: usize,
};

export fn host_read(token: u64, max: u64) callconv(.c) RocList {
    const job = hosted("read!");
    const empty: RocList = .{ .elements = null, .length = 0, .capacity = 0 };
    const slot = begin(job, token, .socket) orelse {
        job.in_host = false;
        return empty;
    };
    var buffer: [4096]u8 = undefined;
    const want: usize = @intCast(@min(max, buffer.len));
    var got: usize = 0;
    beforePark(job, .socket);
    if (engine == .coro) {
        var storage: [1]zio.os.iovec = undefined;
        got = zio.net.readBuf(@intCast(slot.value), .fromSlice(buffer[0..want], &storage), .none) catch 0;
    } else {
        job.blocked_fd.store(@intCast(slot.value), .release);
        if (!job.stop.load(.acquire)) {
            const n = read(@intCast(slot.value), &buffer, want);
            if (n > 0) got = @intCast(n);
        }
        job.blocked_fd.store(-1, .release);
    }
    _ = afterResume(job);
    const gone = end(slot);
    checkStop(job);
    if (gone or got == 0) {
        job.in_host = false;
        return empty;
    }
    // A `List(U8)`: one refcount word (1, unique), then the bytes.
    const base: [*]u8 = @ptrCast(allocate(job, 8 + got, 8));
    @as(*isize, @ptrCast(@alignCast(base))).* = 1;
    @memcpy(base[8 .. 8 + got], buffer[0..got]);
    job.in_host = false;
    return .{ .elements = base + 8, .length = got, .capacity = got << 1 };
}

// The page's queue of updates (bench `stream`): bounded, so a job that is
// ahead of the page waits.
pub var queue_len: std.atomic.Value(u64) = .init(0);
pub var queue_cap: u64 = 64;
pub var queue_max_seen: std.atomic.Value(u64) = .init(0);
pub var queue_waits: std.atomic.Value(u64) = .init(0);
pub var queue_space: Gate = .{};

export fn host_send(bytes: RocList) callconv(.c) u64 {
    const job = hosted("send!");
    // The hosted function owns its list argument: release it.
    if (bytes.elements) |elements| {
        const word: *isize = @ptrCast(@alignCast(elements - 8));
        if (bytes.capacity & 1 == 0 and word.* != 0) {
            word.* -= 1;
            if (word.* == 0) deallocate(job, @ptrCast(elements - 8));
        }
    }
    while (true) {
        const len = queue_len.load(.acquire);
        if (len < queue_cap) {
            if (queue_len.cmpxchgWeak(len, len + 1, .acq_rel, .acquire) != null) continue;
            _ = queue_max_seen.fetchMax(len + 1, .monotonic);
            job.in_host = false;
            return len + 1;
        }
        _ = queue_waits.fetchAdd(1, .monotonic);
        queue_space.reset();
        if (queue_len.load(.acquire) < queue_cap) continue;
        beforePark(job, .queue);
        waitGate(job, &queue_space, false);
        _ = afterResume(job);
        checkStop(job);
    }
}

export fn host_note(what: u64, value: u64) callconv(.c) void {
    const job = currentJob() orelse return;
    _ = what;
    job.note = value;
    if (engine != .coro) return;
    const coro = zio.coro.Coroutine.getCurrent() orelse return;
    const info = coro.context.stack_info;
    job.stack_used = info.base - @frameAddress();
    job.stack_committed = info.base - info.limit;
}

// ---------------------------------------------------------------- preemption

/// A job that computes without calling the host is made to give up its
/// thread at the end of a slice (spike/REPORT.md, "Preemption"). A watcher
/// thread sees that an executor has run one job for a slice and sets the
/// job's `want`; the job yields at its next allocation or on leaving a
/// hosted call. If it is still running a tick later the watcher signals the
/// thread: the handler, when it finds the job in Roc's own code, yields the
/// coroutine from inside the signal frame, and returns from the signal when
/// the job is resumed, which restores every register.
///
///   BENCH_SLICE_MS / BENCH_SLICE_US   the slice (0, off)
///   BENCH_TICK_US      the watcher's period (a quarter of the slice, 50 to 1000)
///   BENCH_PREEMPT      1 the flag only, 2 the flag then the signal (2)
///   BENCH_PREEMPT_YIELD  how a preempted job gives up its thread: 3 the
///                      fork's yieldBehind, queued behind what woke while it
///                      ran (the default); 1 the fork's yield through the
///                      run loop; 0 zio's own yield; 2 park until the watcher
///                      wakes it (a test: it makes the job change thread)
///   BENCH_BLIND        1: also signal every executor every tick, whatever it runs
pub var slice_ns: u64 = 0;
pub var tick_ns: u64 = 0;
pub var preempt_mode: u64 = 2;
pub var preempt_yield: u64 = 3;
pub var blind: bool = false;
pub var preempting: bool = false;
/// The harness may hold the watcher off (a reference run).
pub var preempt_paused: std.atomic.Value(bool) = .init(false);

const ExecSlot = struct {
    thread: std.atomic.Value(usize) align(128) = .init(0),
    /// The job running on this executor, and a count that changes whenever
    /// that changes or the same job starts a fresh run.
    job: std.atomic.Value(?*Job) = .init(null),
    epoch: std.atomic.Value(u64) = .init(0),
    // The watcher's own.
    seen_epoch: u64 = std.math.maxInt(u64),
    seen_ns: u64 = 0,
    flagged: bool = false,
};
var exec_slots: [64]ExecSlot = @splat(.{});
var exec_count: std.atomic.Value(u32) = .init(0);
threadlocal var my_slot: ?*ExecSlot = null;

var roc_text_start: usize = 0;
var roc_text_len: usize = 0;
var canary_start: usize = 0;
var canary_len: usize = 0;

var watcher_thread: usize = 0;
var watcher_gate: CGate = undefined;
var watcher_never: bool = false;
var watcher_asleep: std.atomic.Value(bool) = .init(false);
pub var watcher_ticks: std.atomic.Value(u64) = .init(0);
pub var watcher_sleeps: std.atomic.Value(u64) = .init(0);
pub var watcher_cpu_ns: std.atomic.Value(u64) = .init(0);
pub var flags_set: std.atomic.Value(u64) = .init(0);
pub var signals_sent: std.atomic.Value(u64) = .init(0);
pub var preempted_signal: std.atomic.Value(u64) = .init(0);
pub var preempted_slice: std.atomic.Value(u64) = .init(0);
pub var preempt_moved: std.atomic.Value(u64) = .init(0);
pub var refused_idle: std.atomic.Value(u64) = .init(0);
pub var refused_want: std.atomic.Value(u64) = .init(0);
pub var refused_host: std.atomic.Value(u64) = .init(0);
pub var refused_pc: std.atomic.Value(u64) = .init(0);
pub var stopped_preempted: std.atomic.Value(u64) = .init(0);
/// Where Roc's code was found: "segment" (__ROC_TEXT) or "after_host".
pub var roc_layout: []const u8 = "none";
/// Time inside the handler from deciding to yield to running again, when
/// the job came back on the same thread, and how many of those.
pub var handler_ns: std.atomic.Value(u64) = .init(0);
pub var handler_count: std.atomic.Value(u64) = .init(0);
/// Jobs parked by BENCH_PREEMPT_YIELD=2 for the watcher to wake.
var to_wake: [256]std.atomic.Value(?*Job) = @splat(.init(null));
pub var restored_by_signal: std.atomic.Value(u64) = .init(0);
/// Preemptions across which the job's allocations changed: none, ever.
pub var preempt_state_changed: std.atomic.Value(u64) = .init(0);

noinline fn registerSlot() *ExecSlot {
    const index = exec_count.fetchAdd(1, .acq_rel);
    if (index >= exec_slots.len) die("more than {} executor threads", .{exec_slots.len});
    const slot = &exec_slots[index];
    slot.thread.store(spike_self(), .release);
    my_slot = slot;
    return slot;
}

/// `job` starts a run on this thread: a fresh slice.
inline fn slotEnter(job: *Job) void {
    if (!preempting) return;
    const slot = my_slot orelse registerSlot();
    job.want.store(false, .monotonic);
    slot.job.store(job, .release);
    slot.epoch.store(slot.epoch.raw +% 1, .release);
    if (watcher_asleep.load(.acquire)) spike_gate_open(&watcher_gate);
}

/// No job runs on this thread.
inline fn slotLeave() void {
    if (!preempting) return;
    const slot = my_slot orelse return;
    slot.job.store(null, .release);
    slot.epoch.store(slot.epoch.raw +% 1, .release);
}

/// Give up the thread at the end of a slice and come back, perhaps on
/// another thread. Called with `in_host` set: at an allocation, on leaving
/// a hosted call, or from the preempt signal's handler.
noinline fn preemptYield(job: *Job, cause: Cause, frame: ?*anyopaque) void {
    job.want.store(false, .release);
    const tid = spike_tid();
    _ = pthread_setspecific(job_key, null);
    slotLeave();
    job.running_on.store(0, .release);
    job.preempted.store(true, .release);
    trace(.preempt, job.index, cause, job.live_count);
    // What the job owns as it leaves, to compare when it is back.
    const owned = .{ job.head, job.live_bytes, job.live_count, job.allocations };
    const left_ns = if (frame != null) spike_now_ns() else 0;
    if (preempt_yield == 0) {
        zio.yield() catch {};
    } else if (preempt_yield == 1) {
        zio.yieldThroughLoop() catch {};
    } else if (preempt_yield == 3) {
        zio.yieldBehind();
    } else {
        // Wait for the watcher, a thread that is no executor: a task woken
        // from outside is taken by whichever executor finds it.
        job.own.event.reset();
        for (&to_wake) |*cell| {
            if (cell.cmpxchgStrong(null, job, .acq_rel, .acquire) == null) break;
        } else job.own.event.set();
        job.own.event.wait() catch {};
    }
    job.preempted.store(false, .release);
    _ = pthread_setspecific(job_key, job);
    job.running_on.store(spike_self(), .release);
    slotEnter(job);
    const now_tid = spike_tid();
    trace(.resume_, job.index, .none, now_tid);
    if (owned[0] != job.head or owned[1] != job.live_bytes or owned[2] != job.live_count or owned[3] != job.allocations) {
        _ = preempt_state_changed.fetchAdd(1, .monotonic);
    }
    if (cause == .signal) {
        job.preempts_signal += 1;
        _ = preempted_signal.fetchAdd(1, .monotonic);
    } else {
        job.preempts_slice += 1;
        _ = preempted_slice.fetchAdd(1, .monotonic);
    }
    if (now_tid != tid) {
        job.preempt_moves += 1;
        _ = preempt_moved.fetchAdd(1, .monotonic);
    } else if (frame != null) {
        _ = handler_ns.fetchAdd(spike_now_ns() - left_ns, .monotonic);
        _ = handler_count.fetchAdd(1, .monotonic);
    }
    if (job.in_call and job.stop.load(.acquire)) {
        // Stopped while it was away: unwind from here, as from any wait.
        _ = stopped_preempted.fetchAdd(1, .monotonic);
        job.in_host = false;
        spike_unwind(&job.jump);
    }
    if (frame != null and now_tid != tid) {
        // The signal frame belongs to the thread that took the signal: go
        // back through a signal of this thread's own.
        _ = restored_by_signal.fetchAdd(1, .monotonic);
        job.restore_from = frame;
        spike_raise_preempt();
    }
}

/// The preempt signal, on whichever thread it lands, with the program
/// counter it interrupted. It yields only when a job runs here, the watcher
/// wants it off, a guarded call is running, no host code is, and the
/// interrupted instruction is Roc's own (or the canary's): anything else is
/// refused, and the watcher tries again a tick later.
fn onPreemptSignal(pc: usize, frame: *anyopaque) callconv(.c) void {
    const job = keyJob() orelse {
        _ = refused_idle.fetchAdd(1, .monotonic);
        return;
    };
    if (job.restore_from) |from| {
        // The second signal of a job that moved: put back what the first
        // one interrupted.
        job.restore_from = null;
        spike_copy_context(frame, from);
        job.in_host = false;
        return;
    }
    if (!blind and !job.want.load(.acquire)) {
        _ = refused_want.fetchAdd(1, .monotonic);
        return;
    }
    if (!job.in_call or job.in_host) {
        _ = refused_host.fetchAdd(1, .monotonic);
        return;
    }
    if (pc -% roc_text_start >= roc_text_len and pc -% canary_start >= canary_len) {
        _ = refused_pc.fetchAdd(1, .monotonic);
        return;
    }
    job.in_host = true;
    preemptYield(job, .signal, frame);
    job.in_host = false;
}

fn watcherBody(_: ?*anyopaque) callconv(.c) ?*anyopaque {
    spike_interactive();
    const sig = spike_sigusr2();
    var idle_ticks: u32 = 0;
    var next = spike_now_ns();
    while (true) {
        const now = spike_now_ns();
        var busy = false;
        const paused = preempt_paused.load(.acquire);
        for (exec_slots[0..exec_count.load(.acquire)]) |*slot| {
            if (blind and !paused) {
                _ = spike_kill(slot.thread.load(.acquire), sig);
                _ = signals_sent.fetchAdd(1, .monotonic);
            }
            const job = slot.job.load(.acquire) orelse {
                slot.seen_epoch = std.math.maxInt(u64);
                continue;
            };
            busy = true;
            const epoch = slot.epoch.load(.acquire);
            if (epoch != slot.seen_epoch) {
                slot.seen_epoch = epoch;
                slot.seen_ns = now;
                slot.flagged = false;
                continue;
            }
            if (paused or now - slot.seen_ns < slice_ns) continue;
            if (!slot.flagged) {
                // The first tier: the job sees this at its next allocation
                // or hosted call.
                job.want.store(true, .release);
                slot.flagged = true;
                _ = flags_set.fetchAdd(1, .monotonic);
                continue;
            }
            // Still the same run a tick later: interrupt it.
            if (preempt_mode >= 2 and !blind and job.want.load(.acquire)) {
                _ = spike_kill(slot.thread.load(.acquire), sig);
                _ = signals_sent.fetchAdd(1, .monotonic);
            }
        }
        if (preempt_yield == 2) {
            for (&to_wake) |*cell| {
                if (cell.swap(null, .acq_rel)) |job| {
                    job.own.event.set();
                    busy = true;
                }
            }
        }
        _ = watcher_ticks.fetchAdd(1, .monotonic);
        watcher_cpu_ns.store(spike_thread_cpu_ns(), .release);
        if (!busy and !blind) {
            idle_ticks += 1;
            if (idle_ticks >= 8) {
                // Nothing runs: sleep until an executor starts a job.
                watcher_asleep.store(true, .seq_cst);
                var any = false;
                for (exec_slots[0..exec_count.load(.acquire)]) |*slot| any = any or slot.job.load(.seq_cst) != null;
                if (!any) {
                    _ = watcher_sleeps.fetchAdd(1, .monotonic);
                    watcher_cpu_ns.store(spike_thread_cpu_ns(), .release);
                    _ = spike_gate_wait(&watcher_gate, 0, &watcher_never, 1);
                }
                watcher_asleep.store(false, .seq_cst);
                idle_ticks = 0;
                next = spike_now_ns();
            }
        } else idle_ticks = 0;
        next += tick_ns;
        const after = spike_now_ns();
        if (next <= after) next = after + tick_ns;
        spike_sleep_until_ns(next);
    }
}

/// Change the slice while the engine runs (the preempt bench).
pub fn setSlice(us: u64) void {
    slice_ns = us * 1000;
    tick_ns = std.math.clamp(envNumber("BENCH_TICK_US", us / 4), 50, 1000) * 1000;
}

fn preemptInit() void {
    const us = envNumber("BENCH_SLICE_US", envNumber("BENCH_SLICE_MS", 0) * 1000);
    preempt_mode = envNumber("BENCH_PREEMPT", 2);
    preempt_yield = envNumber("BENCH_PREEMPT_YIELD", 3);
    blind = envNumber("BENCH_BLIND", 0) != 0;
    if (engine != .coro or us == 0 or preempt_mode == 0) return;
    // Roc's own code: the dev backend's segment when the program has one,
    // else what the linker put after the host's last function.
    roc_text_start = spike_roc_segment(&roc_text_len);
    roc_layout = "segment";
    if (roc_text_start == 0) {
        roc_text_start = @intFromPtr(&spike_host_text_end) + 4;
        roc_text_len = spike_text_end() - roc_text_start;
        roc_layout = "after_host";
        if (@intFromPtr(&roc_job) -% roc_text_start >= roc_text_len) die("Roc's code is not after the host's in this program", .{});
    }
    canary_start = @intFromPtr(&spike_canary);
    canary_len = @intFromPtr(&spike_canary_end) - canary_start;
    setSlice(us);
    preempting = true;
    spike_gate_init(&watcher_gate);
    spike_install_preempt(&onPreemptSignal);
    if (spike_thread_start(&watcher_thread, 0, &watcherBody, null) != 0) die("no watcher thread", .{});
}

/// The preemption keys of a result line.
pub fn preemptKeys(result: *Result) void {
    result.float("slice_ms", @as(f64, @floatFromInt(slice_ns)) / 1e6);
    if (!preempting) return;
    result.text("roc_code", roc_layout);
    result.int("tick_us", tick_ns / 1000);
    result.int("preempted_signal", preempted_signal.load(.monotonic));
    result.int("preempted_slice", preempted_slice.load(.monotonic));
    result.int("preempt_moved_thread", preempt_moved.load(.monotonic));
    result.int("restored_by_second_signal", restored_by_signal.load(.monotonic));
    result.int("preempt_state_changed", preempt_state_changed.load(.monotonic));
    result.int("flags_set", flags_set.load(.monotonic));
    result.int("signals_sent", signals_sent.load(.monotonic));
    result.int("refused_no_job", refused_idle.load(.monotonic));
    result.int("refused_not_wanted", refused_want.load(.monotonic));
    result.int("refused_in_host", refused_host.load(.monotonic));
    result.int("refused_pc", refused_pc.load(.monotonic));
    result.int("watcher_ticks", watcher_ticks.load(.monotonic));
    result.int("watcher_cpu_ms", watcher_cpu_ns.load(.monotonic) / 1_000_000);
}

// ---------------------------------------------------------------- running a job

fn runJob(job: *Job) void {
    if (engine == .coro) job_local.set(&job.local, job);
    _ = pthread_setspecific(job_key, job);
    if (engine == .coro) slotEnter(job);
    job.start_tid = spike_tid();
    job.start_ns = spike_now_ns();
    job.running_on.store(spike_self(), .release);
    _ = started.fetchAdd(1, .monotonic);
    trace(.admit, job.index, .none, job.start_tid);

    var out: u64 = 0;
    if (job.stop.load(.acquire)) {
        job.outcome = .stopped;
        trace(.stopped, job.index, .none, 0);
    } else if (job.kind >= zig_kinds) {
        // A job body in Zig, where Roc adds nothing to what is measured.
        job.in_call = true;
        job.result = zigBody(job);
        job.in_call = false;
        job.outcome = .done;
    } else if (spike_guarded_job(&job.jump, &job.in_call, &out, job.kind, job.arg)) {
        job.result = out;
        job.outcome = .done;
        // Roc returned a plain number: everything it allocated is freed.
        if (job.live_count != 0) _ = leaked_allocations.fetchAdd(job.live_count, .monotonic);
    } else {
        // The call unwound: the job's whole heap goes, and every handle it
        // still held is released, here, on the job's own stack.
        job.in_host = true;
        if (job.outcome != .faulted) job.outcome = .stopped;
        _ = discardHeap(job);
        _ = retireAll(job);
        job.in_host = false;
        trace(if (job.outcome == .faulted) .faulted else .stopped, job.index, .none, 0);
    }
    job.running_on.store(0, .release);
    _ = pthread_setspecific(job_key, null);
    if (engine == .coro) slotLeave();
    if (engine == .coro) job_local.clear(&job.local);
    if (spike_tid() != job.start_tid) _ = crossed.fetchAdd(1, .monotonic);
    job.finish_ns = spike_now_ns();
    // For the model: the allocations the job left (none, after a discard).
    trace(.finished, job.index, .none, job.live_count);
    _ = finished.fetchAdd(1, .monotonic);
}

/// Job kinds from here up are Zig bodies: 1000 times the three ways of
/// finding the job, 1001 times the allocator symbols themselves.
pub const zig_kinds: u64 = 1000;
pub var lookup_ns: [3]f64 = .{ 0, 0, 0 };
pub var symbol_ns: [3]f64 = .{ 0, 0, 0 };

fn zigBody(job: *Job) u64 {
    const rounds = @max(job.arg, 1);
    var sum: usize = 0;
    if (job.kind == 1000) {
        // Each loop pays one opaque call; the empty loop's time is taken off.
        var t = spike_now_ns();
        for (0..rounds) |_| spike_barrier();
        const empty = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(rounds));
        t = spike_now_ns();
        for (0..rounds) |_| {
            spike_barrier();
            sum +%= @intFromPtr(pthread_getspecific(job_key));
        }
        lookup_ns[0] = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(rounds)) - empty;
        if (engine == .coro) {
            t = spike_now_ns();
            for (0..rounds) |_| {
                spike_barrier();
                sum +%= @intFromPtr(zio.coro.Coroutine.getCurrent());
            }
            lookup_ns[1] = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(rounds)) - empty;
            t = spike_now_ns();
            for (0..rounds) |_| {
                spike_barrier();
                sum +%= @intFromPtr(job_local.get());
            }
            lookup_ns[2] = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(rounds)) - empty;
        }
    } else if (job.kind == 1001) {
        // roc_alloc then roc_dealloc of 64 bytes; then a list grown by
        // roc_realloc from 64 bytes, doubling to 1 MiB.
        var t = spike_now_ns();
        for (0..rounds) |_| {
            const p = roc_alloc(64, 8);
            sum +%= @intFromPtr(p);
            roc_dealloc(p, 8);
        }
        const pair = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(rounds));
        symbol_ns[0] = pair;
        t = spike_now_ns();
        var grows: u64 = 0;
        for (0..@max(rounds / 1000, 1)) |_| {
            var p = roc_alloc(64, 8);
            var size: usize = 64;
            while (size < (1 << 20)) {
                size *= 2;
                p = roc_realloc(p, size, 8);
                grows += 1;
            }
            roc_dealloc(p, 8);
        }
        symbol_ns[1] = @as(f64, @floatFromInt(spike_now_ns() - t)) / @as(f64, @floatFromInt(@max(grows, 1)));
    } else if (job.kind == 1002) {
        // The register canary (canary.S): preemptible like Roc's own code.
        return spike_canary(rounds);
    } else if (job.kind == 1003) {
        // A signal with the stack pointer `arg` bytes above the stack's
        // lowest committed byte.
        // lowest committed byte, or above the mark BENCH_EDGE_KIB below the
        // stack's top (the same place on a stack committed further).
        const coro = zio.coro.Coroutine.getCurrent() orelse return 0;
        const info = coro.context.stack_info;
        const mark = envNumber("BENCH_EDGE_KIB", 0) * 1024;
        return spike_signal_at_edge(if (mark == 0) info.limit else info.base - mark, job.arg, spike_sigusr2());
    }
    return sum;
}

fn threadBody(arg: ?*anyopaque) callconv(.c) ?*anyopaque {
    runJob(@ptrCast(@alignCast(arg.?)));
    return null;
}

/// Hand a job to the engine. False when the engine refuses it (no thread,
/// no stack).
pub fn submit(job: *Job) bool {
    job.own.init();
    trace(.submit, job.index, .none, job.kind);
    if (engine == .coro) {
        job.handle = rt.spawn(runJob, .{job}) catch return false;
        return true;
    }
    return spike_thread_start(&job.thread, thread_stack, &threadBody, job) == 0;
}

pub fn join(job: *Job) void {
    if (engine == .coro) job.handle.join() else spike_thread_join(job.thread);
}

/// Ask a job to stop: it unwinds at its next allocation or hosted call, and
/// a parked one is woken to do so.
pub fn stop(job: *Job) void {
    trace(.stop_requested, job.index, .none, 0);
    job.stop.store(true, .release);
    if (engine == .coro) {
        job.handle.requestCancel();
        return;
    }
    spike_gate_kick(&job.own.c);
    if (job.gate) |gate| spike_gate_kick(&gate.c);
    const fd = job.blocked_fd.load(.acquire);
    if (fd >= 0) _ = shutdown(fd, 2);
}

/// Reach a stopped job that never yields: signal the thread it runs on.
/// Returns whether a signal was sent.
pub fn signalStop(job: *Job) bool {
    const thread = job.running_on.load(.acquire);
    if (thread == 0 or job.finish_ns != 0) return false;
    return spike_kill(thread, spike_sigusr1()) == 0;
}

/// The stop signal, on whichever thread it lands: unwind the job running
/// here if it was asked to stop and is in Roc's own code.
fn onStopSignal(_: c_int) callconv(.c) void {
    const job = keyJob() orelse return;
    if (!job.stop.load(.acquire) or !job.in_call or job.in_host) return;
    _ = signal_unwinds.fetchAdd(1, .monotonic);
    spike_unwind(&job.jump);
}

// ---------------------------------------------------------------- the loopback server

/// What `socket!` connects to: a listener on 127.0.0.1 and a thread that
/// accepts. With `greet`, each connection is sent a line at once.
pub const Server = struct {
    pub var listener: c_int = -1;
    pub var accepted: []c_int = &.{};
    pub var count: std.atomic.Value(u64) = .init(0);
    pub var refused: std.atomic.Value(u64) = .init(0);
    var greet: bool = false;

    fn loop(_: ?*anyopaque) callconv(.c) ?*anyopaque {
        while (true) {
            const fd = spike_accept(listener);
            if (fd == -1) return null;
            if (fd == -2) {
                // No descriptor for it: the limit. It stays in the backlog.
                _ = refused.fetchAdd(1, .monotonic);
                _ = usleep(1000);
                continue;
            }
            if (greet) {
                _ = write(fd, "hi\n", 3);
                _ = close(fd);
                _ = count.fetchAdd(1, .monotonic);
                continue;
            }
            const at = count.fetchAdd(1, .monotonic);
            if (at < accepted.len) accepted[at] = fd else _ = close(fd);
        }
    }

    pub fn start(capacity: usize, greeting: bool) void {
        accepted = allocSlice(c_int, capacity);
        greet = greeting;
        listener = spike_listen(&server_port);
        if (listener < 0) die("cannot listen on loopback", .{});
        var thread: usize = 0;
        _ = spike_thread_start(&thread, 0, &loop, null);
    }

    /// Send every accepted connection a line.
    pub fn sendAll(line: []const u8) void {
        const n = @min(count.load(.monotonic), accepted.len);
        for (accepted[0..n]) |fd| _ = write(fd, line.ptr, line.len);
    }

    pub fn closeAll() void {
        const n = @min(count.load(.monotonic), accepted.len);
        for (accepted[0..n]) |fd| _ = close(fd);
        count.store(0, .release);
    }
};

// ---------------------------------------------------------------- the heartbeat

/// A 16 ms tick on a thread of its own, which plays the page's: how late
/// each tick is says what the jobs cost the UI.
pub const Heartbeat = struct {
    var thread: usize = 0;
    var running: std.atomic.Value(bool) = .init(false);
    var late: []u64 = &.{};
    var count: std.atomic.Value(u64) = .init(0);

    fn body(_: ?*anyopaque) callconv(.c) ?*anyopaque {
        spike_interactive();
        const period: u64 = 16_000_000;
        var due = spike_now_ns() + period;
        while (running.load(.acquire)) {
            spike_sleep_until_ns(due);
            const now = spike_now_ns();
            const at = count.fetchAdd(1, .monotonic);
            if (at < late.len) late[at] = now -| due;
            due += period;
            // A tick that is more than a period late does not owe the ones it missed.
            if (now > due) due = now + period;
        }
        return null;
    }

    /// What the tick's lateness is with nothing running: the floor.
    pub var idle: [3]u64 = .{ 0, 0, 0 };

    pub fn start() void {
        late = allocSlice(u64, 1 << 16);
        running.store(true, .release);
        _ = spike_thread_start(&thread, 0, &body, null);
        _ = usleep(300_000);
        idle = stats();
        reset();
    }

    pub fn reset() void {
        count.store(0, .release);
    }

    /// The ticks since the last reset: p50, p95 and worst lateness in µs.
    pub fn stats() [3]u64 {
        const n = @min(count.load(.acquire), late.len);
        if (n == 0) return .{ 0, 0, 0 };
        const copy = allocSlice(u64, n);
        defer free(copy.ptr);
        @memcpy(copy, late[0..n]);
        std.mem.sort(u64, copy, {}, std.sort.asc(u64));
        return .{ copy[n / 2] / 1000, copy[(n * 95) / 100] / 1000, copy[n - 1] / 1000 };
    }
};

// ---------------------------------------------------------------- measuring

pub const Samples = struct {
    values: []u64,
    len: usize = 0,

    pub fn init(capacity: usize) Samples {
        return .{ .values = allocSlice(u64, capacity) };
    }

    pub fn add(self: *Samples, value: u64) void {
        if (self.len < self.values.len) {
            self.values[self.len] = value;
            self.len += 1;
        }
    }

    pub fn sort(self: *Samples) void {
        std.mem.sort(u64, self.values[0..self.len], {}, std.sort.asc(u64));
    }

    /// After `sort`: the value at `percent` of the way up.
    pub fn at(self: *const Samples, percent: usize) u64 {
        if (self.len == 0) return 0;
        return self.values[@min(self.len - 1, self.len * percent / 100)];
    }

    pub fn max(self: *const Samples) u64 {
        return if (self.len == 0) 0 else self.values[self.len - 1];
    }
};

/// One `result` line of `key=value` pairs.
pub const Result = struct {
    buf: [8192]u8 = undefined,
    len: usize = 0,

    pub fn begin(bench: []const u8) Result {
        var self: Result = .{};
        self.append("result bench={s} engine={s} sched={s} executors={}", .{ bench, @tagName(engine), if (engine == .thread) "os" else if (pinned) "pinned" else "work_stealing", if (engine == .thread) 0 else executors });
        return self;
    }

    fn append(self: *Result, comptime fmt: []const u8, args: anytype) void {
        const out = std.fmt.bufPrint(self.buf[self.len..], fmt, args) catch return;
        self.len += out.len;
    }

    pub fn int(self: *Result, key: []const u8, value: u64) void {
        self.append(" {s}={}", .{ key, value });
    }

    pub fn signed(self: *Result, key: []const u8, value: i64) void {
        self.append(" {s}={}", .{ key, value });
    }

    pub fn float(self: *Result, key: []const u8, value: f64) void {
        self.append(" {s}={d:.3}", .{ key, value });
    }

    pub fn text(self: *Result, key: []const u8, value: []const u8) void {
        self.append(" {s}={s}", .{ key, value });
    }

    /// The heartbeat's lateness and the counters every bench must leave at
    /// zero, then print.
    pub fn end(self: *Result) void {
        const tick = Heartbeat.stats();
        self.int("tick_idle_p95_us", Heartbeat.idle[1]);
        self.int("tick_p50_us", tick[0]);
        self.int("tick_p95_us", tick[1]);
        self.int("tick_worst_us", tick[2]);
        self.signed("live_resources", live_resources.load(.monotonic));
        self.int("leaked_allocs", leaked_allocations.load(.monotonic));
        self.append("\n", .{});
        _ = write(1, &self.buf, self.len);
    }
};

pub fn kib(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / 1024.0;
}

pub fn toMs(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

/// Wait until `n` jobs have parked or finished; false when `limit_ms` passes.
pub fn waitParked(n: u64, limit_ms: u64) bool {
    const until = spike_now_ns() + limit_ms * 1_000_000;
    while (parked.load(.monotonic) + finished.load(.monotonic) < n) {
        if (spike_now_ns() > until) return false;
        _ = usleep(200);
    }
    return true;
}

pub fn waitFinished(n: u64, limit_ms: u64) bool {
    const until = spike_now_ns() + limit_ms * 1_000_000;
    while (finished.load(.monotonic) < n) {
        if (spike_now_ns() > until) return false;
        _ = usleep(200);
    }
    return true;
}

pub fn resetCounts() void {
    parked.store(0, .release);
    finished.store(0, .release);
    started.store(0, .release);
}

/// Start the engine the environment names.
pub fn init(max_jobs: usize) void {
    start_ns = spike_now_ns();
    if (spike_jmp_buf_size() != @sizeOf(JmpBuf)) die("jmp_buf is {} bytes", .{spike_jmp_buf_size()});
    if (spike_gate_size() > @sizeOf(CGate)) die("a gate is {} bytes", .{spike_gate_size()});
    engine = if (envIs("BENCH_ENGINE", "thread")) .thread else .coro;
    const cores = spike_cores();
    executors = envNumber("BENCH_EXECUTORS", @max(cores -| 1, 1));
    stack_reserve = envNumber("BENCH_RESERVE_KIB", 8192) * 1024;
    stack_commit = envNumber("BENCH_COMMIT_KIB", 256) * 1024;
    thread_stack = envNumber("BENCH_THREAD_STACK_KIB", 65536) * 1024;
    lookup_mode = if (engine == .coro) envNumber("BENCH_LOOKUP", 0) else 0;
    check_lookup = envNumber("BENCH_CHECK", 0) != 0;
    slots_per_job = envNumber("BENCH_SLOTS", 8);
    queue_cap = envNumber("BENCH_QUEUE", 64);
    queue_space.init();

    if (pthread_key_create(&job_key, null) != 0) die("no thread key", .{});
    heapInit(max_jobs + 1);
    traceInit();
    spike_install_stop(&onStopSignal);
    preemptInit();
    if (engine == .coro) {
        rt = zio.Runtime.init(std.heap.c_allocator, .{
            .executors = .exact(@intCast(executors)),
            .enable_main_executor = false,
            .stack_pool = .{ .maximum_size = stack_reserve, .committed_size = stack_commit, .slab_slots = envNumber("BENCH_SLAB", 64) },
        }) catch |err| die("zio.Runtime.init: {}", .{err});
    }
    Heartbeat.start();
}

pub fn deinit() void {
    traceWrite();
}
