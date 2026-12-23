// What the tests of a job's switch share (preempt.zig): a host that does nothing,
// and jobs that are asked to give way all the time.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "zl.h"
#pragma clang diagnostic pop

#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

void test_slice(zl_task *task);
uint32_t test_slices(zl_task *task);
void test_any_processor(void);

#define check(ok, ...) \
    do { \
        if (!(ok)) { \
            fprintf(stderr, "switch test failed: " __VA_ARGS__); \
            fputc('\n', stderr); \
            _Exit(1); \
        } \
    } while (0)

_Noreturn void zl_host_fatal(const char *message, uint64_t length) {
    fprintf(stderr, "switch test: the runtime stopped: %.*s\n", (int)length, message);
    _Exit(73);
}
void zl_host_parked(void *context, uint8_t kind) { (void)context, (void)kind; }
void zl_host_resumed(void *context, uint8_t kind) { (void)context, (void)kind; }
void zl_host_woke(void *context, uint64_t order) { (void)context, (void)order; }
void zl_host_past(void *context, uint64_t order) { (void)context, (void)order; }
uint8_t zl_host_records_turns(void) { return 0; }
void zl_host_turn(uint8_t step, uint64_t task, uint64_t place, uint64_t age) { (void)step, (void)task, (void)place, (void)age; }
void zl_host_turns(const int64_t *values, uint64_t count) { (void)values, (void)count; }
uint8_t zl_host_wait_begins(uint64_t handle) { return (void)handle, 0; }
void zl_host_wait_ended(uint64_t handle, uint64_t ms) { (void)handle, (void)ms; }
zl_event *zl_host_stored_event(void) { return NULL; }
zl_event *zl_host_read_next(void) { return NULL; }
uint8_t zl_host_read_ended(void) { return 0; }
void zl_host_tcp_connect(RocList request) { (void)request; }
void zl_host_tcp_read(uint64_t token, uint64_t max) { (void)token, (void)max; }
void zl_host_tcp_write(uint64_t token, RocList bytes) { (void)token, (void)bytes; }
zl_event *zl_host_tcp_next(uint64_t *wait_ms) { return (void)wait_ms, NULL; }
RocList zl_host_tcp_answer(void) { return (RocList){ 0 }; }
uint8_t zl_host_stream_offer(RocList update, zl_event **room) { return (void)update, (void)room, 0; }

struct job {
    jmp_buf guard;
    zl_task *handle;
    volatile uint64_t turns;
    atomic_bool running, enough, over;
    // It went on on another thread, and what it had was right.
    atomic_bool moved;
};

// So many compute on when all are past their slice, and one more has its first.
enum { limit = 2 };

__attribute__((unused)) static uint64_t thread_id(void) {
    uint64_t id;
    check(pthread_threadid_np(NULL, &id) == 0, "read the thread's number");
    return id;
}
__attribute__((unused)) static void begin(struct job *job, zl_step step) {
    memset(job, 0, sizeof *job);
    job->handle = zl_spawn(step, job, &job->guard);
    check(job->handle != NULL, "no memory for a job");
    zl_wake(job->handle, zl_place(), 1);
}
__attribute__((unused)) static void await(atomic_bool *it, const char *what) {
    for (unsigned ms = 0; !atomic_load(it); ms++) {
        check(ms < 30000, "no %s in 30 seconds", what);
        usleep(1000);
    }
}
__attribute__((unused)) static void end(struct job *job) {
    atomic_store(&job->enough, true);
    await(&job->over, "end of a job");
    zl_drop(job->handle);
}

__attribute__((unused)) static uint8_t host_job(void *context) {
    struct job *job = context;
    check(_setjmp(job->guard) == 0, "a job in host code went to its guard");
    atomic_store(&job->running, true);
    while (!atomic_load(&job->enough)) ++job->turns;
    atomic_store(&job->over, true);
    return 0;
}

// The job gives way and goes on until it does so on another thread. `partner` is what
// the others do, which take its thread and give it back.
__attribute__((unused)) static void move(struct job *moved, zl_step step, struct job *partners, zl_step partner) {
    for (unsigned i = 0; i < limit + 1; i++) begin(&partners[i], partner);
    begin(moved, step);
    for (unsigned turns = 0; !atomic_load(&moved->moved); turns++) {
        check(turns < 1000000, "no move to another thread in %u turns", turns);
        for (unsigned i = 0; i < limit + 1; i++) test_slice(partners[i].handle);
        test_slice(moved->handle);
        usleep(20);
    }
    for (unsigned i = 0; i < limit + 1; i++) atomic_store(&partners[i].enough, true);
    end(moved);
    for (unsigned i = 0; i < limit + 1; i++) end(&partners[i]);
}

// So many jobs in host code as have a thread for good. Another one is then asked to
// give way after its slice, and gets no thread back before one of these ends.
static struct job elders[limit];
__attribute__((unused)) static void hold(void) {
    for (unsigned i = 0; i < limit; i++) {
        begin(&elders[i], host_job);
        await(&elders[i].running, "start of a job");
        test_slice(elders[i].handle);
    }
}
__attribute__((unused)) static void let_go(void) {
    for (unsigned i = 0; i < limit; i++) end(&elders[i]);
}

// More jobs than have a thread, so nearly every one goes on beside another, and
// often on another thread.
static struct job many[7];
static atomic_bool asked;
__attribute__((unused)) static void *ask(void *unused) {
    while (!atomic_load(&asked)) {
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) test_slice(many[i].handle);
        // The jobs and the timer thread need the same lock.
        usleep(20);
    }
    return unused;
}
__attribute__((unused)) static uint64_t slices(void) {
    uint64_t sum = 0;
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) sum += test_slices(many[i].handle);
    return sum;
}
