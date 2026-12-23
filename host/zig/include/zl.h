#ifndef ROC_NATIVE_MACOS_ZL_H
#define ROC_NATIVE_MACOS_ZL_H

#include <stdint.h>
#include "../../roc_swift_abi.h"

typedef struct zl_task zl_task;
typedef struct zl_event zl_event;

// One step of a task. A nonzero result asks for another after the next
// zl_wake. Between steps the task holds no thread and has no host frame.
typedef uint8_t (*zl_step)(void *context);

// From now on, a signal that ends the process first names itself, its thread and
// the functions it was in on standard error. Call once, on the main thread,
// before another thread starts.
void zl_report_signals(void);

// The recording has written every row from before this time of the uptime clock,
// in nanoseconds. The report of a signal says how long ago that was.
void zl_recorded(uint64_t at);

// Starts the process-wide runtime from any thread. Returns 0 for invalid
// arguments, a concurrent or prior start, or an executor startup failure.
// Zero stack_bytes uses zio's default stack. An explicit size is committed
// in full, with a guard page.
uint8_t zl_start(uint32_t executors, uint64_t stack_bytes);

// Runs step(context) on a coroutine, possibly before spawn returns, or
// returns NULL when the system has no memory for its stack. Submit from
// outside worker coroutines. A nested submission could park a caller with
// Swift frames, so it stops through zl_host_fatal, as does a submission
// before the runtime started. The attribute keeps Swift from giving a closure
// the main actor's isolation, which would trap on an executor. guard is the
// jmp_buf of the step's guarded calls into Roc, which a stop jumps to, or NULL
// if it never calls Roc.
zl_task *zl_spawn(zl_step step __attribute__((swift_attr("@Sendable"))), void *context, void *guard);

// From any thread: the task takes another step. A wake is never lost: one
// that arrives during a step leads to a step after it.
void zl_wake(zl_task *task);

// From any thread: ends the task's wait, and each later one, with
// ZL_WAIT_STOPPED. It also wakes the task. If the task is in Roc's own code, it
// jumps to the guard with 1. That is tried again until the task ends.
void zl_cancel(zl_task *task);

// Releases the owner's handle once, from any thread, whether or not the
// task has ended. Never parks.
void zl_drop(zl_task *task);

// Returns the running coroutine's context, or NULL outside a host coroutine.
void *zl_current(void);

// How often a stop has tried to interrupt the running coroutine: each signal
// sent, and each time that it was found without a thread. Zero outside one.
uint32_t zl_stop_tries(void);
// The stopped job that calls this has left Roc's code for good, so no more
// signals are sent to it.
void zl_stop_landed(void);

// Yields the running coroutine, which may resume on another executor thread.
void zl_yield(void);

// The waits. Only a C or Zig frame on a coroutine may call one: the
// coroutine can resume on another thread. Each reports one cause, and
// ZL_WAIT_STOPPED comes before the others.
#define ZL_WAIT_DONE 0u
#define ZL_WAIT_STOPPED 1u
#define ZL_WAIT_DEADLINE 2u
#define ZL_NO_DEADLINE UINT64_MAX

// Waits at least ms milliseconds. Zero lets the ready tasks go first.
uint8_t zl_sleep(uint64_t ms);

// Waits ms milliseconds of the Mac's own time, even while the clock is held, for
// a caller that then looks again for what other work frees, such as a lock. tries
// is how often it has looked for the same thing since it first had to wait.
uint8_t zl_look_again(uint64_t ms, uint64_t tries);

// The clock of the waits and of the timeouts of jobs, in nanoseconds. It stands
// still while the Mac is asleep, and from zl_hold(1) until zl_hold(0). zl_skip
// moves it ahead, which ends the waits that are due by then. It answers 0 and
// moves nothing when that is over a century ahead, and zl_can_skip answers 0 for
// it too. Any thread may call these.
uint64_t zl_clock(void);
void zl_hold(uint8_t on);
uint8_t zl_can_skip(uint64_t ms);
uint8_t zl_skip(uint64_t ms);

// Whether every task whose wait has ended has gone on, and every task in
// zl_look_again has looked after the call of zl_mark that answered since.
uint64_t zl_mark(void);
uint8_t zl_settled(uint64_t since);

// Waits until the event is set, and clears it. One task at a time may wait
// for an event. A zero deadline looks without waiting.
uint8_t zl_event_wait(zl_event *event, uint64_t deadline_ms);

// From any thread, and none of them parks. A set before the wait is kept.
// Free an event only when no task waits for it and nothing can still set it.
zl_event *zl_event_new(void);
void zl_event_set(zl_event *event);
void zl_event_free(zl_event *event);

// Defined by the host. A waiting task calls them on its coroutine: the first
// before it lets its thread go, the second on the thread that it resumes on.
// ZL_PARK_YIELD is a sleep of zero, whose task stays ready to run. ZL_PARK_LOOK
// is a zl_look_again after one in which the task did not find what it wants.
#define ZL_PARK_WAIT 0u
#define ZL_PARK_YIELD 1u
#define ZL_PARK_LOOK 2u
// A wait for a piece of a file. The host decides when the task gives up its place.
#define ZL_PARK_READ 3u
// A wait for something outside the app, such as a server. No clock of the app's
// ends it, and its deadline runs on the Mac's own time.
#define ZL_PARK_PEER 4u
void zl_host_parked(void *context, uint8_t kind);
void zl_host_resumed(void *context, uint8_t kind);

// Defined by the host, for a hosted function that waits. handle is the token
// of the handle it waits on, which stays open until the second call, or zero.
// The first returns zero if the caller may wait, or the byte to answer Roc
// with. The second does not return if the job was stopped: it unwinds the
// job's call.
uint8_t zl_host_wait_begins(uint64_t handle);
void zl_host_wait_ended(uint64_t handle, uint64_t ms);
// The event of the stored-file operation that the running job asked for last.
// Its host sets it when the answer is there.
zl_event *zl_host_stored_event(void);
// For the range that the running job reads. Each call uses the piece that has
// come and asks for the next one. It returns the event of that piece, or NULL
// when there is none to wait for.
zl_event *zl_host_read_next(void);
// The range has ended. Returns zero, or 254 outside a job. It does not return
// when a builder could not take the range: it unwinds the job's call.
uint8_t zl_host_read_ended(void);

// For a hosted function of the running job that can wait more than once. One of the
// functions below takes the arguments and begins the call. Then zl_host_call_next uses
// what has come. It returns the event to wait for and for how many milliseconds, or
// NULL when zl_host_call_answer has the answer.
zl_event *zl_host_call_next(uint64_t *wait_ms);
RocList zl_host_call_answer(void);

// They begin a call of platform/TcpHost.roc.
void zl_host_tcp_connect(RocList request);
void zl_host_tcp_read(uint64_t token, uint64_t max);
void zl_host_tcp_write(uint64_t token, RocList bytes);
void zl_host_tcp_line(uint64_t token);

// They begin a call of platform/CmdHost.roc.
void zl_host_cmd_output(RocList request);
void zl_host_cmd_read(uint64_t token, uint8_t stream);
void zl_host_cmd_line(uint64_t token);
void zl_host_cmd_write(uint64_t token, RocList bytes);
void zl_host_cmd_wait(uint64_t token);

// The hosted functions of platform/TcpHost.roc that wait.
RocList roc_wait_tcp_connect(RocList request);
RocList roc_wait_tcp_read(uint64_t token, uint64_t max);
RocList roc_wait_tcp_write(uint64_t token, RocList bytes);
RocList roc_wait_tcp_line(uint64_t token);

// The hosted functions of platform/CmdHost.roc that wait.
RocList roc_wait_cmd_output(RocList request);
RocList roc_wait_cmd_read(uint64_t token, uint8_t stream);
RocList roc_wait_cmd_line(uint64_t token);
RocList roc_wait_cmd_write(uint64_t token, RocList bytes);
RocList roc_wait_cmd_wait(uint64_t token);

// Where the first of these bytes is in a text, or `count` when it has none.
uint64_t zl_find(const uint8_t *text, uint64_t count, uint8_t byte);

// The hosted functions of platform/WaitHost.roc, which compiled Roc calls.
uint8_t roc_wait_sleep(uint64_t ms);
uint8_t roc_wait_look_again(uint64_t ms, uint64_t tries);
uint8_t roc_wait_stored(void);
uint8_t roc_wait_read(void);

// Defined by the host. It takes the update of a job's stream and answers the
// byte for Roc. When there is no room yet, it leaves the update and stores the
// event to wait for in room. The caller then calls zl_host_wait_ended(0, 0) and
// offers the update again.
uint8_t zl_host_stream_offer(RocList update, zl_event **room);

// The hosted function of platform/StreamHost.roc, which compiled Roc calls.
uint8_t roc_stream_emit(RocList update);

#define ZL_STAT_YIELDS 0u
#define ZL_STAT_MIGRATIONS 1u
#define ZL_STAT_COMPLETED 2u
#define ZL_STAT_SIGNALS 3u

// Process-wide counts of returned yields, yields that resumed on a different
// thread, tasks whose entry has returned, or signals sent to end a stopped job.
// Unknown selectors return zero.
uint64_t zl_stat(uint32_t which);

// The most executors that zl_start accepts.
uint32_t zl_max_threads(void);

// Defined by the host. Reports a fatal error and exits.
_Noreturn void zl_host_fatal(const char *message, uint64_t length);

#endif
