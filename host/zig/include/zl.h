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

// Starts the process-wide runtime from any thread. limit is how many jobs past
// their slice have a thread. The runtime has 2 * limit + 2. Returns 0 for invalid
// arguments, a concurrent or prior start, or an executor startup failure.
// Zero stack_bytes uses zio's default stack. An explicit size is committed
// in full, with a guard page.
uint8_t zl_start(uint32_t limit, uint64_t stack_bytes);

// Whether a job gives way in this program after its slice. The answer is the same
// before the start.
uint8_t zl_gives_way(void);

// Makes a coroutine that runs step(context) after the first zl_wake, or
// returns NULL when the system has no memory for its stack. Submit from
// outside worker coroutines. A nested submission could park a caller with
// Swift frames, so it stops through zl_host_fatal, as does a submission
// before the runtime started. The attribute keeps Swift from giving a closure
// the main actor's isolation, which would trap on an executor. guard is the
// jmp_buf of the step's guarded calls into Roc, which a stop jumps to, or NULL
// if it never calls Roc.
zl_task *zl_spawn(zl_step step __attribute__((swift_attr("@Sendable"))), void *context, void *guard);

// A place in the line for a thread. One that was taken earlier comes first.
uint64_t zl_place(void);
// The same place among those that go before all others.
uint64_t zl_place_first(uint64_t place);

// From any thread: the task takes another step, once its turn comes. A wake is
// never lost: one that arrives during a step leads to a step after it. place is
// from zl_place, which the host took when it was asked for this. order is the
// number of the run that begins, and each end of a wait adds one to it.
void zl_wake(zl_task *task, uint64_t place, uint64_t order);

// From any thread: the step that the task is in, or that is in line, goes before
// those of all other tasks from now on, also after each of its waits.
void zl_go_first(zl_task *task);

// Only in a task: while on is 1 it keeps its thread after its slice, because others
// wait for something that it holds. It counts as one in a long call of the host.
void zl_keep(uint8_t on);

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
// How often the running coroutine gave way after a slice since the last call, and
// how often it was asked once more because it had not. Zero outside one.
uint32_t zl_slices(uint32_t *refusals);
// The stopped job that calls this has left Roc's code for good. No more signals
// are sent to it, and zl_host_past is not called for it any more.
void zl_stop_landed(void);

// Goes behind the tasks that are in line. It may resume on another thread.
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

// Whether nothing is due by the clock, no task is to give way, and every task in
// zl_look_again has looked after the call of zl_mark that answered since. The
// host has heard of each wait that ended by then. outside is how many tasks the
// host knows to wait for a disk or a peer. Each of them must have what it waited
// for and only lack a thread, which it gets when another task lets one go.
uint64_t zl_mark(void);
uint8_t zl_settled(uint64_t since, uint64_t outside);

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
// No wait: the task computed past its slice and gave way in Roc's code.
#define ZL_PARK_SLICE 5u
void zl_host_parked(void *context, uint8_t kind);
void zl_host_resumed(void *context, uint8_t kind);
// Defined by the host. They run on any thread, so they only tell the main thread,
// and they must not call this runtime. The first says that a wait ended, also when
// the task has no thread yet, and the second that its first slice is over. order is
// the number of its run.
void zl_host_woke(void *context, uint64_t order);
void zl_host_past(void *context, uint64_t order);
// Defined by the host, which records the turns (models/worker_turns.qnt). These too
// run on any thread and must not call this runtime. A step has the number of its task.
// ZL_TURN_ENTER and ZL_TURN_FIRST have its place in line and its age, and ZL_TURN_GIVEN where it is now,
// 1 in a first slice and 2 past it. zl_host_turns has the whole state: the
// limit, whether tasks give way, how many tasks there are, and six numbers for each.
#define ZL_TURN_ENTER 0u
#define ZL_TURN_LEAVE 1u
#define ZL_TURN_OVER 2u
#define ZL_TURN_GAVE 3u
#define ZL_TURN_LEND 4u
#define ZL_TURN_STOP 5u
#define ZL_TURN_FIRST 6u
#define ZL_TURN_GIVEN 7u
#define ZL_TURN_ASKED 8u
#define ZL_TURN_DEALT 9u
uint8_t zl_host_records_turns(void);
void zl_host_turn(uint8_t step, uint64_t task, uint64_t place, uint64_t age);
void zl_host_turns(const int64_t *values, uint64_t count);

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
// The range has ended. Returns zero, 1 for an unreadable file, or 254 outside a job. It does not return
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

// They begin a call of platform/FolderHost.roc.
void zl_host_folder_open(uint64_t token, RocList request);
void zl_host_folder_entries(uint64_t token, uint8_t with_hidden);
void zl_host_folder_more(uint64_t token, uint64_t number);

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

// The hosted functions of platform/FolderHost.roc that wait.
RocList roc_wait_folder_open(uint64_t token, RocList request);
RocList roc_wait_folder_entries(uint64_t token, uint8_t with_hidden);
RocList roc_wait_folder_more(uint64_t token, uint64_t number);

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
