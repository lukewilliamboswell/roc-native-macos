// It brings the guarded calls of roc_swift_abi.h, which only Swift uses.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "zl.h"
#pragma clang diagnostic pop

#include <alloca.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

enum { starters = 8, tasks = 2000, yields_per_task = 100 };
static atomic_bool start_now;
static atomic_uint started;
static atomic_uint observed_migrations;

static void check(bool ok, const char *message) {
    if (!ok) {
        fprintf(stderr, "runtime test failed: %s\n", message);
        _Exit(1);
    }
}

void roc_crashed(const uint8_t *message, size_t length) {
    fwrite(message, 1, length, stderr);
    fputc('\n', stderr);
    fflush(stderr);
    _Exit(74);
}
_Noreturn void zl_host_fatal(const char *message, uint64_t length) {
    fputs("roc-native-macos: the worker runtime stopped: ", stderr);
    fwrite(message, 1, length, stderr);
    fputc('\n', stderr);
    fflush(stderr);
    _Exit(73);
}

static zl_task *spawn(zl_step step, void *context, void *guard) {
    zl_task *task = zl_spawn(step, context, guard);
    if (task != NULL) zl_wake(task, zl_place(), 1);
    return task;
}

static atomic_uint parked, resumed, woken_waits;
static atomic_bool parked_for_peer;
static _Atomic(void (*)(void)) as_it_parks;
void zl_host_parked(void *context, uint8_t kind) {
    check(zl_current() == context, "context before a wait");
    if (kind == ZL_PARK_PEER) atomic_store(&parked_for_peer, true);
    void (*act)(void) = atomic_exchange(&as_it_parks, NULL);
    if (act != NULL) act();
    atomic_fetch_add(&parked, 1);
}
void zl_host_resumed(void *context, uint8_t kind) {
    check(zl_current() == context, "context after a wait");
    (void)kind;
    atomic_fetch_add(&resumed, 1);
}
// They run under the runtime's lock, on any thread. An order is no end of a wait.
void zl_host_woke(void *context, uint64_t order) {
    (void)context;
    check(order > 1, "each end of a wait begins a run");
    atomic_fetch_add(&woken_waits, 1);
}
void zl_host_past(void *context, uint64_t order) { (void)context, (void)order; }
uint8_t zl_host_records_turns(void) { return 0; }
void zl_host_turn(uint8_t step, uint64_t task, uint64_t place, uint64_t age) { (void)step, (void)task, (void)place, (void)age; }
void zl_host_turns(const int64_t *values, uint64_t count) { (void)values, (void)count; }
uint8_t zl_host_wait_begins(uint64_t handle) {
    check(handle == 0, "a sleep names no handle");
    return zl_current() == NULL ? 254 : 0;
}
void zl_host_wait_ended(uint64_t handle, uint64_t ms) {
    (void)ms;
    check(handle == 0, "a sleep names no handle");
}
zl_event *zl_host_stored_event(void) { return NULL; }
zl_event *zl_host_read_next(void) { return NULL; }
uint8_t zl_host_read_ended(void) { return zl_current() == NULL ? 254 : 0; }

// A call of TcpHost. The peer does nothing at first, so the deadline ends that
// wait. The second one finds a set event.
static zl_event *peer_event;
static unsigned tcp_steps;
void zl_host_tcp_connect(RocList request) { check(request.length == 3, "the request reaches its host"); }
void zl_host_tcp_read(uint64_t token, uint64_t max) { check(token == 7 && max == 9, "a read names its connection and size"); }
void zl_host_tcp_write(uint64_t token, RocList bytes) { check(token == 7 && bytes.length == 3, "a write brings its bytes"); }
void zl_host_tcp_line(uint64_t token) { check(token == 7, "a line names its connection"); }
void zl_host_cmd_output(RocList request) { check(request.length == 3, "the command reaches its host"); }
void zl_host_cmd_read(uint64_t token, uint8_t stream) { check(token == 7 && stream == 1, "the program and its stream reach their host"); }
void zl_host_cmd_line(uint64_t token) { check(token == 7, "the program reaches its host"); }
void zl_host_cmd_write(uint64_t token, RocList bytes) { check(token == 7 && bytes.length == 3, "the bytes reach their host"); }
void zl_host_cmd_wait(uint64_t token) { check(token == 7, "the program reaches its host"); }
void zl_host_folder_open(uint64_t token, RocList request) { check(token == 7 && request.length == 3, "a path in a folder reaches its host"); }
void zl_host_folder_entries(uint64_t token, uint8_t with_hidden) { check(token == 7 && with_hidden == 1, "a listing reaches its host"); }
void zl_host_folder_more(uint64_t token, uint64_t number) { check(token == 7 && number == 9, "a piece names its listing and number"); }
zl_event *zl_host_call_next(uint64_t *wait_ms) {
    if (zl_current() == NULL || tcp_steps == 3 || ++tcp_steps == 3) return NULL;
    if (tcp_steps == 2) zl_event_set(peer_event);
    *wait_ms = tcp_steps == 2 ? ZL_NO_DEADLINE : 20;
    return peer_event;
}
RocList zl_host_call_answer(void) { return (RocList){ .length = zl_current() == NULL ? 254 : 5 }; }

// The third offer of an update finds room, and the waits find a set event.
static zl_event *room_event;
static unsigned offers;
uint8_t zl_host_stream_offer(RocList update, zl_event **room) {
    check(update.length == 3, "each offer has the same update");
    if (zl_current() == NULL) return 254;
    offers++;
    if (offers == 3) return 0;
    *room = room_event;
    if (offers == 2) zl_event_set(room_event);
    return 0;
}

static uint64_t milliseconds(void) {
    struct timespec now;
    check(clock_gettime(CLOCK_MONOTONIC, &now) == 0, "read monotonic clock");
    return (uint64_t)now.tv_sec * 1000 + (uint64_t)now.tv_nsec / 1000000;
}

#define AWAIT(ok, what) \
    do { \
        const uint64_t begun = milliseconds(); \
        while (!(ok)) { \
            check(milliseconds() - begun < 30000, "within 30 seconds, " what); \
            sched_yield(); \
        } \
    } while (0)

static void *start_concurrently(void *unused) {
    (void)unused;
    while (!atomic_load(&start_now)) {
        sched_yield();
    }
    atomic_fetch_add(&started, zl_start(4, 0));
    check(zl_current() == NULL, "starter thread is not a coroutine");
    return NULL;
}

static uint8_t task(void *context) {
    unsigned migrations = 0;
    for (unsigned i = 0; i < yields_per_task; i++) {
        uint64_t before, after;
        check(zl_current() == context, "context at entry and between yields");
        check(pthread_threadid_np(NULL, &before) == 0, "read starting thread ID");
        zl_yield();
        check(pthread_threadid_np(NULL, &after) == 0, "read resumed thread ID");
        migrations += before != after;
    }
    check(zl_current() == context, "context after the last yield");
    atomic_fetch_add(&observed_migrations, migrations);
    return 0;
}

static void wait_for_completed(uint64_t count) {
    const struct timespec pause = { .tv_nsec = 1000000 };
    struct timespec now;
    check(clock_gettime(CLOCK_MONOTONIC, &now) == 0, "read monotonic clock");
    const time_t deadline = now.tv_sec + 60;
    while (zl_stat(ZL_STAT_COMPLETED) < count) {
        check(clock_gettime(CLOCK_MONOTONIC, &now) == 0, "read monotonic clock");
        check(now.tv_sec < deadline, "tasks finished within a minute");
        nanosleep(&pause, NULL);
    }
}

static void stress(void) {
    check(zl_current() == NULL, "the pre-start caller is not a coroutine");
    check(zl_start(0, 0) == 0, "reject a limit of zero");
    check(zl_start(UINT32_MAX, 0) == 0, "reject a limit with too many threads");
    check(zl_start(1, UINT64_MAX) == 0, "reject stack-size overflow");

    pthread_t threads[starters];
    for (unsigned i = 0; i < starters; i++) {
        check(pthread_create(&threads[i], NULL, start_concurrently, NULL) == 0, "create starter thread");
    }
    atomic_store(&start_now, true);
    for (unsigned i = 0; i < starters; i++) {
        check(pthread_join(threads[i], NULL) == 0, "join starter thread");
    }
    check(atomic_load(&started) == 1, "exactly one caller started the runtime");
    check(zl_start(1, 0) == 0, "reject a second start");
    check(zl_current() == NULL, "the caller did not become an executor");

    unsigned contexts[tasks - 1];
    zl_task *handles[tasks];
    for (unsigned i = 0; i < tasks - 1; i++) {
        handles[i] = spawn(task, &contexts[i], NULL);
    }
    handles[tasks - 1] = spawn(task, NULL, NULL);
    wait_for_completed(tasks);
    for (unsigned i = 0; i < tasks; i++) {
        check(handles[i] != NULL, "spawn returned a handle");
        zl_drop(handles[i]);
    }
    check(zl_stat(ZL_STAT_YIELDS) == (uint64_t)tasks * yields_per_task, "every yield was counted");
    check(atomic_load(&observed_migrations) > 0, "coroutines migrated between native threads");
    check(zl_stat(ZL_STAT_MIGRATIONS) == atomic_load(&observed_migrations), "migration count agrees with native thread IDs");
    check(zl_stat(UINT32_MAX) == 0, "unknown statistic is zero");
    check(zl_current() == NULL, "the test thread still has no context");
}

static uint8_t fixed_stack_task(void *context) {
    volatile unsigned char stack[1024 * 1024];
    for (unsigned i = 0; i < sizeof(stack); i += 4096) {
        stack[i] = 71;
    }
    zl_yield();
    for (unsigned i = 0; i < sizeof(stack); i += 4096) {
        check(stack[i] == 71, "explicit stack survives a yield");
    }
    check(zl_current() == context, "explicit stack task retains its context");
    return 0;
}

static void startup_failure(void) {
    struct rlimit open_files;
    check(getrlimit(RLIMIT_NOFILE, &open_files) == 0, "read the child process descriptor limit");
    const struct rlimit exhausted = { .rlim_cur = 0, .rlim_max = open_files.rlim_max };
    check(setrlimit(RLIMIT_NOFILE, &exhausted) == 0, "exhaust the child process descriptor limit");
    const uint8_t status = zl_start(2, 0);
    check(setrlimit(RLIMIT_NOFILE, &open_files) == 0, "restore the child process descriptor limit");
    check(status == 0, "executor startup fails with no descriptors available");

    check(zl_start(1, 2 * 1024 * 1024) == 1, "startup can retry after a kqueue failure");
    zl_task *handle = spawn(fixed_stack_task, NULL, NULL);
    wait_for_completed(1);
    zl_drop(handle);
}

static uint8_t nest(void *context) {
    (void)spawn(task, context, NULL);
    check(false, "a nested submission must stop before zio can yield");
    return 0;
}


// Each case that waits runs as one step on a coroutine.
static uint8_t wait_cases(void *context) {
    zl_event *event = context;
    check(zl_event_wait(event, 0) == ZL_WAIT_DEADLINE, "a clear event has nothing to take");
    zl_event_set(event);
    zl_event_set(event);
    check(zl_event_wait(event, ZL_NO_DEADLINE) == ZL_WAIT_DONE, "a set before the wait is kept");
    check(zl_event_wait(event, 0) == ZL_WAIT_DEADLINE, "a wait clears the event");
    check(atomic_load(&parked) == 0, "a wait that has its answer does not park");
    uint64_t start = milliseconds();
    check(zl_event_wait(event, 20) == ZL_WAIT_DEADLINE, "the deadline ends a wait");
    check(milliseconds() - start >= 19, "the deadline was early");
    start = milliseconds();
    check(zl_sleep(20) == ZL_WAIT_DONE && milliseconds() - start >= 19, "a sleep was early");
    check(atomic_load(&parked) == 2 && atomic_load(&resumed) == 2, "each wait parked once");
    // Each finds its turn before the timer thread could send it.
    enum { nothings = 1000 };
    for (int i = 0; i < nothings; ++i) check(zl_sleep(0) == ZL_WAIT_DONE, "a sleep of nothing ends");
    check(atomic_load(&parked) == 2 + nothings && atomic_load(&resumed) == 2 + nothings, "each sleep of nothing parked once");
    const RocList update = { .length = 3 };
    room_event = event;
    zl_event_set(event);
    check(roc_stream_emit(update) == 0 && offers == 3, "an update is offered until there is room");
    return 0;
}

static atomic_uint steps;
static uint8_t count_steps(void *context) {
    return atomic_fetch_add(&steps, 1) + 1 < *(unsigned *)context;
}

// The host can act as soon as it hears that a task waits.
static void move_the_clock(void) { check(zl_skip(60000) == 1, "the clock did not move"); }
static void ask_if_settled(void) { check(zl_settled(zl_mark(), 0) == 0, "a task that is to look again counted as settled"); }
static uint8_t wait_on_a_held_clock(void *context) {
    (void)context;
    atomic_store(&as_it_parks, move_the_clock);
    check(zl_sleep(60000) == ZL_WAIT_DONE, "a sleep ends when the clock moves");
    atomic_store(&as_it_parks, ask_if_settled);
    check(zl_look_again(1, 0) == ZL_WAIT_DONE, "a look goes on");

    // The clock stands still, and the peer's time runs.
    peer_event = zl_event_new();
    const RocList list = { .length = 3 };
    const uint64_t start = milliseconds();
    check(roc_wait_tcp_connect(list).length == 5 && tcp_steps == 3, "a call goes on until it has its answer");
    check(milliseconds() - start >= 19 && atomic_load(&parked_for_peer), "a held clock changed the wait for a peer");
    check(roc_wait_tcp_read(7, 9).length == 5 && roc_wait_tcp_write(7, list).length == 5 && roc_wait_cmd_output(list).length == 5, "a call answers");
    check(roc_wait_cmd_read(7, 1).length == 5 && roc_wait_cmd_line(7).length == 5 &&
          roc_wait_cmd_write(7, list).length == 5 && roc_wait_cmd_wait(7).length == 5, "a call of a program answers");
    check(roc_wait_folder_open(7, list).length == 5 && roc_wait_folder_entries(7, 1).length == 5 &&
          roc_wait_folder_more(7, 9).length == 5, "a call of a folder answers");
    zl_event_free(peer_event);
    return 0;
}

enum { sleepers = 10000 };
static atomic_uint stopped;
static uint8_t sleep_until_stopped(void *context) {
    (void)context;
    check(zl_sleep(60000) == ZL_WAIT_STOPPED, "a stop ends a sleep");
    check(zl_sleep(60000) == ZL_WAIT_STOPPED, "a stopped task does not wait again");
    atomic_fetch_add(&stopped, 1);
    return 0;
}

// Two compute, and no job gives way here. The sleeper still wakes, on another thread.
static atomic_bool let_go;
static uint8_t compute(void *context) {
    atomic_fetch_add((atomic_uint *)context, 1);
    while (!atomic_load(&let_go)) {}
    return 0;
}
static atomic_bool woke;
static uint8_t nap(void *context) {
    (void)context;
    check(zl_sleep(50) == ZL_WAIT_DONE, "a nap ends");
    atomic_store(&woke, true);
    return 0;
}

enum { races = 20000 };
struct race { zl_event *ping, *pong; };
static uint8_t race_waiter(void *context) {
    const struct race *race = context;
    unsigned early = 0;
    for (unsigned i = 0; i < races; i++) {
        zl_event_set(race->ping);
        // A short deadline races the set. Either answer is right, and the
        // set is still there after a deadline.
        if (zl_event_wait(race->pong, i % 64 == 0 ? 1 : ZL_NO_DEADLINE) == ZL_WAIT_DEADLINE) {
            early++;
            check(zl_event_wait(race->pong, ZL_NO_DEADLINE) == ZL_WAIT_DONE, "a set was lost");
        }
    }
    (void)early;
    return 0;
}
static uint8_t race_setter(void *context) {
    const struct race *race = context;
    for (unsigned i = 0; i < races; i++) {
        check(zl_event_wait(race->ping, ZL_NO_DEADLINE) == ZL_WAIT_DONE, "a set was lost");
        zl_event_set(race->pong);
    }
    return 0;
}

static void waits(void) {
    check(roc_wait_sleep(1) == 254 && roc_wait_stored() == 254 && roc_wait_read() == 254, "the hosted functions refuse a caller outside a task");
    check(roc_wait_tcp_connect((RocList){ .length = 3 }).length == 254, "a connection refuses a caller outside a task");
    check(roc_stream_emit((RocList){ .length = 3 }) == 254, "a stream's update refuses a caller outside a task");
    check(zl_start(1, 0) == 1, "start the runtime");
    zl_event *event = zl_event_new();
    zl_task *handle = spawn(wait_cases, event, NULL);
    wait_for_completed(1);
    zl_drop(handle);
    zl_event_free(event);

    unsigned wanted = 3;
    handle = spawn(count_steps, &wanted, NULL);
    for (unsigned step = 1; step < wanted; step++) {
        AWAIT(atomic_load(&steps) >= step, "the task took its step");
        zl_wake(handle, zl_place(), step + 1);
    }
    wait_for_completed(2);
    zl_drop(handle);

    atomic_uint computing = 0;
    handle = spawn(nap, NULL, NULL);
    AWAIT(atomic_load(&parked) >= 4, "the sleeper waited");
    zl_task *busy[2];
    for (unsigned i = 0; i < 2; i++) busy[i] = spawn(compute, &computing, NULL);
    AWAIT(atomic_load(&computing) >= 2, "two tasks computed");
    const uint64_t start = milliseconds();
    while (!atomic_load(&woke)) {
        check(milliseconds() - start < 5000, "a sleeper waited for a task that computes");
        sched_yield();
    }
    atomic_store(&let_go, true);
    wait_for_completed(5);
    zl_drop(handle);
    for (unsigned i = 0; i < 2; i++) zl_drop(busy[i]);

    struct race race = { zl_event_new(), zl_event_new() };
    zl_task *sides[2] = { spawn(race_waiter, &race, NULL), spawn(race_setter, &race, NULL) };
    wait_for_completed(7);
    zl_drop(sides[0]);
    zl_drop(sides[1]);
    zl_event_free(race.ping);
    zl_event_free(race.pong);

    zl_hold(1);
    handle = spawn(wait_on_a_held_clock, &tcp_steps, NULL);
    wait_for_completed(8);
    zl_drop(handle);
    zl_hold(0);

    static zl_task *asleep[sleepers];
    const unsigned before = atomic_load(&parked);
    for (unsigned i = 0; i < sleepers; i++) {
        asleep[i] = spawn(sleep_until_stopped, NULL, NULL);
        check(asleep[i] != NULL, "a stack for each sleeper");
    }
    AWAIT(atomic_load(&parked) >= before + sleepers, "every sleeper waited");
    for (unsigned i = 0; i < sleepers; i++) {
        zl_cancel(asleep[i]);
        // The owner may leave first.
        zl_drop(asleep[i]);
    }
    wait_for_completed(8 + sleepers);
    check(atomic_load(&stopped) == sleepers, "every sleeper was stopped");
    check(atomic_load(&parked) == atomic_load(&resumed), "every wait resumed");
    check(atomic_load(&woken_waits) == atomic_load(&parked) - sleepers, "the host heard of each wait that ended by itself, once");
}

// The stops find this and expect code that no image holds, as `roc main.roc`
// generates it. So these two are copied there. They must stay free of calls.
__attribute__((used, visibility("default"))) uint8_t roc_entrypoint;
#define GENERATED __attribute__((section("__TEXT,__generated,regular,pure_instructions"), noinline, used))
GENERATED static void spin(volatile uint64_t *turns) {
    for (;;) ++*turns;
}
GENERATED static void spin_for(volatile uint64_t *turns, uint64_t count) {
    for (uint64_t i = 0; i < count; i++) ++*turns;
}
// A hot reload puts the new code at another address and keeps the old.
static uintptr_t images[3];
#define MOVED(function, image) ((__typeof__(&function))((uintptr_t)&function + (image)))

static void generate(unsigned image) {
    // Both are far shorter than this, and the rest of the segment follows them.
    const size_t bytes = 1024;
    const uintptr_t first = (uintptr_t)&spin < (uintptr_t)&spin_for ? (uintptr_t)&spin : (uintptr_t)&spin_for;
    void *code = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    check(code != MAP_FAILED, "map memory for code");
    memcpy(code, (const void *)first, bytes);
    check(mprotect(code, bytes, PROT_READ | PROT_EXEC) == 0, "make the memory executable");
    __builtin___clear_cache(code, (char *)code + bytes);
    images[image] = (uintptr_t)code - first;
}

struct computing {
    jmp_buf guard;
    zl_task *handle;
    volatile uint64_t turns;
    atomic_bool running, unwound;
    _Atomic(pthread_t) thread;
    uintptr_t image;
};

// Where no job gives way, as here, so many have a thread. One more is given to nobody.
enum { limit = 1, executors = 2 * limit + 1 };
static struct computing jobs[executors];

static uint8_t spinning_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) MOVED(spin, job->image)(&job->turns);
    check(zl_stop_tries() > 0, "a signal ended the job");
    atomic_store(&job->unwound, true);
    return 0;
}

// Its work after the jump takes longer than a stop waits between two signals.
static uint8_t landed_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) MOVED(spin, job->image)(&job->turns);
    zl_stop_landed();
    const uint32_t tries = zl_stop_tries();
    usleep(50 * 1000);
    check(zl_stop_tries() == tries, "a signal was sent to a job that had left Roc's code");
    atomic_store(&job->unwound, true);
    return 0;
}

// It computes with less room on its stack than the frame of a signal takes.
static uint8_t narrow_job(void *context) {
    struct computing *job = context;
    char here;
    vm_address_t first = (vm_address_t)&here;
    vm_size_t bytes;
    vm_region_basic_info_data_64_t region;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object;
    check(vm_region_64(mach_task_self(), &first, &bytes, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&region, &count, &object) == KERN_SUCCESS, "find the job's stack");
    volatile char *rest = alloca((size_t)((vm_address_t)&here - first) - 768);
    rest[0] = 0;
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) MOVED(spin, job->image)(&job->turns);
    atomic_store(&job->unwound, true);
    return 0;
}

// Its thread takes no signal for ten times as long as the stop waits between
// two. The one that it has not taken is enough.
static uint8_t deaf_job(void *context) {
    struct computing *job = context;
    sigset_t stop;
    sigemptyset(&stop);
    sigaddset(&stop, SIGUSR1);
    check(pthread_sigmask(SIG_BLOCK, &stop, NULL) == 0, "block the signal");
    atomic_store(&job->running, true);
    while (zl_stop_tries() == 0) sched_yield();
    usleep(100 * 1000);
    check(zl_stop_tries() == 1, "a signal was sent while one was on its way");
    if (_setjmp(job->guard) == 0) {
        check(pthread_sigmask(SIG_UNBLOCK, &stop, NULL) == 0, "take the signal");
        MOVED(spin, job->image)(&job->turns);
    }
    check(zl_stop_tries() > 1, "the stop went on after the signal was taken");
    atomic_store(&job->unwound, true);
    return 0;
}

// It is stopped in host code and only later runs code that nothing has seen.
static uint8_t late_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->running, true);
    static volatile uint32_t before;
    while ((before = zl_stop_tries()) < 40) sched_yield();
    generate(2);
    if (_setjmp(job->guard) == 0) MOVED(spin, images[2])(&job->turns);
    check(zl_stop_tries() - before <= 6, "its time in host code delayed the stop");
    atomic_store(&job->unwound, true);
    return 0;
}

// It starts to wait after a stop, for longer than the stop does before its first
// signal. One thread keeps both times, so the signal is sent first however
// busy the machine is.
static uint64_t signals_before;
static uint8_t later_job(void *context) {
    struct computing *job = context;
    zl_event *event = zl_event_new();
    check(zl_event_wait(event, 5) == ZL_WAIT_DEADLINE, "nothing sets the event");
    check(zl_stat(ZL_STAT_SIGNALS) > signals_before, "a stop sends its signal within 5 ms");
    zl_event_free(event);
    atomic_store(&job->unwound, true);
    return 0;
}

// It wakes as it is stopped, and computes whichever came first.
static zl_event *starts[executors];
static atomic_uint woken, stopped_first;
static uint8_t racing_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->running, true);
    const uint8_t ended = zl_event_wait(starts[job - jobs], ZL_NO_DEADLINE);
    atomic_fetch_add(ended == ZL_WAIT_STOPPED ? &stopped_first : &woken, 1);
    if (_setjmp(job->guard) == 0) MOVED(spin, job->image)(&job->turns);
    atomic_store(&job->unwound, true);
    return 0;
}

// It is stopped in its wait while other jobs hold every thread that is given out. It
// unwinds on the last one, and computes there, where only a signal can end it.
static uint8_t starved_job(void *context) {
    struct computing *job = context;
    zl_event *event = zl_event_new();
    atomic_store(&job->running, true);
    check(zl_event_wait(event, ZL_NO_DEADLINE) == ZL_WAIT_STOPPED, "the stop ends the wait");
    // Nothing looks for it while it has no thread. One or two tries can come now.
    check(zl_stop_tries() <= 2, "the stop was tried without a thread");
    zl_event_free(event);
    if (_setjmp(job->guard) == 0) MOVED(spin, images[0])(&job->turns);
    atomic_store(&job->unwound, true);
    return 0;
}

// Host code with something to lose: a jump out of malloc would leave its lock.
// A stop that comes here changes nothing, and still ends the job in Roc's code.
static atomic_bool host_done;
static uint8_t host_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->thread, pthread_self());
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) != 0) check(false, "a signal ended host code");
    while (!atomic_load(&host_done) || zl_stop_tries() == 0) {
        unsigned char *bytes = malloc(64 + job->turns % 4096);
        memset(bytes, (int)(job->turns & 0xff), 64);
        check(bytes[63] == (job->turns & 0xff), "an interrupted allocation was damaged");
        free(bytes);
        ++job->turns;
    }
    if (_setjmp(job->guard) == 0) MOVED(spin, job->image)(&job->turns);
    atomic_store(&job->unwound, true);
    return 0;
}

// Nothing stops this one, so no signal may end it, wherever it lands.
static uint8_t unstopped_job(void *context) {
    struct computing *job = context;
    atomic_store(&job->thread, pthread_self());
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) != 0) check(false, "a signal ended a job that nobody stopped");
    while (!atomic_load(&host_done)) MOVED(spin_for, job->image)(&job->turns, 1000);
    atomic_store(&job->unwound, true);
    return 0;
}

static void run_jobs(zl_step step, unsigned count) {
    memset(jobs, 0, sizeof(jobs));
    for (unsigned i = 0; i < count; i++) jobs[i].image = images[i % 2];
    for (unsigned i = 0; i < count; i++) jobs[i].handle = spawn(step, &jobs[i], &jobs[i].guard);
    for (unsigned i = 0; i < count; i++) {
        AWAIT(atomic_load(&jobs[i].running), "each job started");
    }
}

static struct sigaction stop_action;
static atomic_uint taken;
static void count_stop(int signal, siginfo_t *info, void *context) {
    atomic_fetch_add(&taken, 1);
    stop_action.sa_sigaction(signal, info, context);
}

// Signals that a thread has not taken yet become one, so this counts what the
// jobs' threads took and not what was sent.
static void send_strays(unsigned count) {
    check(sigaction(SIGUSR1, NULL, &stop_action) == 0, "find the stop's handler");
    struct sigaction counting = stop_action;
    counting.sa_sigaction = count_stop;
    check(sigaction(SIGUSR1, &counting, NULL) == 0, "count what the handler takes");
    const unsigned before = atomic_load(&taken);
    unsigned last = before;
    uint64_t moved = milliseconds();
    for (unsigned i = 0, now; (now = atomic_load(&taken)) - before < count; i++) {
        if (now != last) {
            last = now;
            moved = milliseconds();
        }
        // A slow machine still takes one now and then.
        check(milliseconds() - moved < 30000, "for 30 seconds no job took a stray signal");
        pthread_kill(atomic_load(&jobs[i % executors].thread), SIGUSR1);
    }
    check(sigaction(SIGUSR1, &stop_action, NULL) == 0, "put the stop's handler back");
}

// `races` is even, because half of the jobs are woken before they are stopped.
// `strays` is how many stop signals jobs take in code that none may end.
static void stops(unsigned races, unsigned strays) {
    generate(0);
    images[1] = images[0];
    // The jobs' stacks are small, so that `narrow_job` soon fills one.
    check(zl_start(limit, 1024 * 1024) == 1, "start the runtime");
    unsigned completed = 0;
    for (unsigned round = 0; round < 20; round++) {
        if (round == 10) generate(1);
        // One on each executor, so the next round needs them all back.
        run_jobs(spinning_job, executors);
        for (unsigned i = 0; i < executors; i++) zl_cancel(jobs[i].handle);
        completed += executors;
        wait_for_completed(completed);
        for (unsigned i = 0; i < executors; i++) {
            check(atomic_load(&jobs[i].unwound), "a job that spins was stopped");
            zl_drop(jobs[i].handle);
        }
    }

    // Twice on each thread, because the first stop could leave it unfit.
    for (unsigned round = 0; round < 2; round++) {
        run_jobs(narrow_job, executors);
        for (unsigned i = 0; i < executors; i++) zl_cancel(jobs[i].handle);
        completed += executors;
        wait_for_completed(completed);
        for (unsigned i = 0; i < executors; i++) {
            check(atomic_load(&jobs[i].unwound), "a job with a full stack was stopped");
            zl_drop(jobs[i].handle);
        }
    }

    run_jobs(deaf_job, 1);
    zl_cancel(jobs[0].handle);
    wait_for_completed(++completed);
    zl_drop(jobs[0].handle);

    run_jobs(landed_job, 1);
    zl_cancel(jobs[0].handle);
    wait_for_completed(++completed);
    zl_drop(jobs[0].handle);

    run_jobs(late_job, 1);
    zl_cancel(jobs[0].handle);
    wait_for_completed(++completed);
    zl_drop(jobs[0].handle);

    run_jobs(spinning_job, 1);
    signals_before = zl_stat(ZL_STAT_SIGNALS);
    zl_cancel(jobs[0].handle);
    static struct computing later;
    later.handle = spawn(later_job, &later, NULL);
    completed += 2;
    wait_for_completed(completed);
    zl_drop(jobs[0].handle);
    zl_drop(later.handle);

    const uint64_t races_began = milliseconds();
    // On a busy machine a thread takes longer to wake, so the gaps grow until
    // each came first often enough.
    for (unsigned round = 0; round < races || atomic_load(&woken) < 100 || atomic_load(&stopped_first) < 100; round++) {
        check(round < races || milliseconds() - races_began < 30000, "in 30 seconds of races, jobs never woke before their stops and after them 100 times each");
        for (unsigned i = 0; i < executors; i++) starts[i] = zl_event_new();
        run_jobs(racing_job, executors);
        for (unsigned i = 0; i < executors; i++) {
            if (round % 2 == 0) zl_event_set(starts[i]);
            // From nothing to longer than a thread takes to wake.
            for (volatile unsigned gap = (round / 2 % 50 * 500) << (round / races < 8 ? round / races : 8); gap > 0; gap--) {}
            zl_cancel(jobs[i].handle);
            if (round % 2 == 1) zl_event_set(starts[i]);
        }
        completed += executors;
        wait_for_completed(completed);
        for (unsigned i = 0; i < executors; i++) {
            zl_drop(jobs[i].handle);
            zl_event_free(starts[i]);
        }
    }

    static struct computing starved;
    starved.handle = spawn(starved_job, &starved, &starved.guard);
    AWAIT(atomic_load(&starved.running), "the starved job started");
    run_jobs(host_job, executors);
    zl_cancel(starved.handle);
    wait_for_completed(++completed);
    check(atomic_load(&starved.unwound), "a stopped job waited for one that computes");
    for (unsigned i = 0; i < executors; i++) zl_cancel(jobs[i].handle);
    send_strays(strays);
    atomic_store(&host_done, true);
    completed += executors;
    wait_for_completed(completed);
    for (unsigned i = 0; i < executors; i++) {
        check(atomic_load(&jobs[i].unwound), "a stop during an allocation ended the job later");
        zl_drop(jobs[i].handle);
    }
    zl_drop(starved.handle);

    atomic_store(&host_done, false);
    run_jobs(unstopped_job, executors);
    send_strays(strays);
    atomic_store(&host_done, true);
    completed += executors;
    wait_for_completed(completed);
    for (unsigned i = 0; i < executors; i++) zl_drop(jobs[i].handle);
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "ungranted") == 0) {
        (void)roc_wait_read();
        check(false, "a function that waits must end an app without the grant");
    }
    waits_install(zl_waits());
    if (argc == 1) {
        stress();
    } else if (argc == 2 && strcmp(argv[1], "waits") == 0) {
        waits();
    } else if (argc == 4 && strcmp(argv[1], "stops") == 0) {
        stops((unsigned)strtoul(argv[2], NULL, 10), (unsigned)strtoul(argv[3], NULL, 10));
    } else if (argc == 2 && strcmp(argv[1], "nested") == 0) {
        check(zl_start(1, 0) == 1, "start the nested submission child");
        (void)spawn(nest, NULL, NULL);
        wait_for_completed(1);
        check(false, "a null payload must not bypass the nested submission check");
    } else if (argc == 2 && strcmp(argv[1], "panic") == 0) {
        (void)spawn(task, NULL, NULL);
        check(false, "pre-start spawn must call zl_host_fatal");
    } else if (argc == 2 && strcmp(argv[1], "startup-failure") == 0) {
        startup_failure();
    } else {
        check(false, "unexpected test arguments");
    }
    return 0;
}
