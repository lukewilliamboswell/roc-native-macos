//! `zio.coro` alone: a coroutine on a stack with a reservation, resumed
//! and suspended by hand. No runtime, no event loop, no executor threads.
const std = @import("std");
const coro = @import("zio").coro;

const Fiber = struct {
    coroutine: coro.Coroutine = undefined,
    entry: *const fn (?*anyopaque) callconv(.c) void,
    context: ?*anyopaque,
    done: bool = false,
};

fn body(c: *coro.Coroutine, userdata: ?*anyopaque) void {
    _ = c;
    const fiber: *Fiber = @ptrCast(@alignCast(userdata.?));
    fiber.entry(fiber.context);
    fiber.done = true;
}

/// On each thread that runs fibers: the handler that commits stack on demand.
export fn co_thread_init() callconv(.c) u8 {
    coro.setupStackGrowth() catch return 0;
    return 1;
}

export fn co_new(entry: *const fn (?*anyopaque) callconv(.c) void, context: ?*anyopaque, reserve: usize, commit: usize) callconv(.c) ?*Fiber {
    const fiber = std.heap.c_allocator.create(Fiber) catch return null;
    fiber.* = .{ .entry = entry, .context = context };
    coro.stackAlloc(&fiber.coroutine.context.stack_info, reserve, commit) catch {
        std.heap.c_allocator.destroy(fiber);
        return null;
    };
    fiber.coroutine.setup(&body, fiber);
    return fiber;
}

/// Run the fiber until it suspends or ends. 1 when it ended.
export fn co_resume(fiber: *Fiber) callconv(.c) u8 {
    fiber.coroutine.step();
    return @intFromBool(fiber.done);
}

/// From inside a fiber: back to whoever resumed it.
export fn co_suspend() callconv(.c) void {
    coro.Coroutine.getCurrent().?.yield();
}

export fn co_free(fiber: *Fiber) callconv(.c) void {
    coro.stackFree(fiber.coroutine.context.stack_info);
    std.heap.c_allocator.destroy(fiber);
}
