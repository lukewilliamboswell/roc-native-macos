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
uint8_t zl_host_wait_begins(uint64_t handle) { return (void)handle, 0; }
void zl_host_wait_ended(uint64_t handle, uint64_t ms) { (void)handle, (void)ms; }
zl_event *zl_host_stored_event(void) { return NULL; }
zl_event *zl_host_read_next(void) { return NULL; }
uint8_t zl_host_read_ended(void) { return 0; }
uint8_t zl_host_stream_offer(RocList update, zl_event **room) { return (void)update, (void)room, 0; }

struct job {
    jmp_buf guard;
    zl_task *handle;
    volatile uint64_t turns;
    atomic_bool running, enough, over;
    // It went on on another thread, and what it had was right.
    atomic_bool moved;
};

enum { executors = 3 };

__attribute__((unused)) static uint64_t thread_id(void) {
    uint64_t id;
    check(pthread_threadid_np(NULL, &id) == 0, "read the thread's number");
    return id;
}
__attribute__((unused)) static void begin(struct job *job, zl_step step) {
    memset(job, 0, sizeof *job);
    job->handle = zl_spawn(step, job, &job->guard);
    check(job->handle != NULL, "no memory for a job");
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

// A job that gives way goes behind one that is ready, which takes its executor.
// Then only another executor is free, so it goes on on another thread. The caller
// has all executors but two held.
__attribute__((unused)) static void move(struct job *moved, zl_step step) {
    static struct job holds, takes;
    begin(&holds, host_job);
    await(&holds.running, "start of a job");
    begin(moved, step);
    await(&moved->running, "start of a job");
    begin(&takes, host_job);
    while (test_slices(moved->handle) == 0) test_slice(moved->handle), usleep(20);
    await(&takes.running, "start of the job behind");
    end(&holds);
    await(&moved->moved, "move to another thread");
    end(moved);
    end(&takes);
}

// More jobs than executors, so nearly every one goes on beside another, and
// often on another thread.
static struct job many[7];
static atomic_bool asked;
__attribute__((unused)) static void *ask(void *unused) {
    while (!atomic_load(&asked)) {
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) test_slice(many[i].handle);
    }
    return unused;
}
__attribute__((unused)) static uint64_t slices(void) {
    uint64_t sum = 0;
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) sum += test_slices(many[i].handle);
    return sum;
}
