#include "zl.h"

#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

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

_Noreturn void zl_host_fatal(const char *message, uint64_t length) {
    fputs("roc-native-macos: the worker runtime stopped: ", stderr);
    fwrite(message, 1, length, stderr);
    fputc('\n', stderr);
    fflush(stderr);
    _Exit(73);
}

static void *start_concurrently(void *unused) {
    (void)unused;
    while (!atomic_load(&start_now)) {
        sched_yield();
    }
    atomic_fetch_add(&started, zl_start(4, 0));
    check(zl_current() == NULL, "starter thread is not a coroutine");
    return NULL;
}

static void task(void *context) {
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
    check(zl_start(0, 0) == 0, "reject zero executors");
    check(zl_start(UINT32_MAX, 0) == 0, "reject an invalid executor count");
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
        handles[i] = zl_spawn(task, &contexts[i]);
    }
    handles[tasks - 1] = zl_spawn(task, NULL);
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

static void fixed_stack_task(void *context) {
    volatile unsigned char stack[1024 * 1024];
    for (unsigned i = 0; i < sizeof(stack); i += 4096) {
        stack[i] = 71;
    }
    zl_yield();
    for (unsigned i = 0; i < sizeof(stack); i += 4096) {
        check(stack[i] == 71, "explicit stack survives a yield");
    }
    check(zl_current() == context, "explicit stack task retains its context");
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
    zl_task *handle = zl_spawn(fixed_stack_task, NULL);
    wait_for_completed(1);
    zl_drop(handle);
}

static void nest(void *context) {
    (void)zl_spawn(task, context);
    check(false, "a nested submission must stop before zio can yield");
}

int main(int argc, char **argv) {
    if (argc == 1) {
        stress();
    } else if (argc == 2 && strcmp(argv[1], "nested") == 0) {
        check(zl_start(1, 0) == 1, "start the nested submission child");
        (void)zl_spawn(nest, NULL);
        wait_for_completed(1);
        check(false, "a null payload must not bypass the nested submission check");
    } else if (argc == 2 && strcmp(argv[1], "panic") == 0) {
        (void)zl_spawn(task, NULL);
        check(false, "pre-start spawn must call zl_host_fatal");
    } else if (argc == 2 && strcmp(argv[1], "startup-failure") == 0) {
        startup_failure();
    } else {
        check(false, "unexpected test arguments");
    }
    return 0;
}
