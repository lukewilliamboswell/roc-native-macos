const zio = @import("zio");

// The parts of zio that the runtime uses. Only this module can import zio
// (`build.zig`), so nothing waits on a zio event without a `Signal`.

pub const Runtime = zio.Runtime;
pub const RuntimeOptions = zio.RuntimeOptions;
pub const TaskLocal = zio.TaskLocal;
pub const max_executors = zio.max_executors;
pub const yieldBehind = zio.yieldBehind;
pub const Mutex = zio.os.Mutex;
pub const Condition = zio.os.Condition;

/// Nanoseconds that do not count while the Mac is asleep.
pub fn now() u64 {
    return zio.Timestamp.now(.awake).toNanoseconds();
}

/// A wake-up that a task clears before it looks for the reason. zio's
/// `Event.reset` does not order what follows it, so `raised` does
/// (docs/architecture-services.adoc, "Jobs that wait"). `Build.signal_order`
/// reads the instructions of `raise` and `clear`.
pub const Signal = struct {
    raised: u8 = 0,
    event: zio.Event = .init,

    /// The caller has published the reason.
    pub noinline fn raise(signal: *Signal) callconv(.c) void {
        _ = @atomicRmw(u8, &signal.raised, .Xchg, 1, .acq_rel);
        signal.event.set();
    }

    /// After this the caller sees the reason for each signal it erased.
    pub noinline fn clear(signal: *Signal) callconv(.c) void {
        signal.event.reset();
        _ = @atomicRmw(u8, &signal.raised, .Xchg, 0, .acq_rel);
    }

    pub fn wait(signal: *Signal) void {
        // Nothing cancels the zio task: a stop is one of our own signals.
        signal.event.wait() catch unreachable;
    }
};
