// A job that gives way in the middle of its own instructions and goes on there
// (preempt.zig). The jobs' code is one piece of assembly, which
// `test_code` has the handler take for Roc's.
#include "preempt_jobs.h"
#include "crash.h"

#include <alloca.h>
#include <signal.h>
#include <sys/wait.h>

void test_code(const char *start, const char *end);
void fault(void);
extern const char jobs_start, jobs_end;

// Each register has a value of its own, and so has each word of the red zone.
// Every turn changes all of them, so one that is lost at any point shows in the
// end. x18 is the system's, x16 holds a word on its way, and x17 counts.
#if defined(__aarch64__)
struct registers {
    uint64_t x[32];
    unsigned __int128 v[32];
    uint64_t below[16];
    uint64_t control;
};
_Static_assert(offsetof(struct registers, v) == 256 && offsetof(struct registers, below) == 768 && offsetof(struct registers, control) == 896, "the assembly's offsets");
enum { toward_zero = 3 << 22 };
void turn_registers(struct registers *registers, uint64_t turns);
// Counts until it is told that it is enough.
void count_until(volatile uint64_t *turns, atomic_bool *enough);
__asm__(
    ".text\n"
    ".globl _jobs_start, _jobs_end, _turn_registers, _count_until, _fault\n"
    ".p2align 2\n"
    "_jobs_start:\n"
    "nop\n"
    "_fault: udf #0\n"
    "_count_until:\n"
    "2: ldr x2, [x0]\n add x2, x2, #1\n str x2, [x0]\n ldrb w3, [x1]\n cbz w3, 2b\n ret\n"
    "_turn_registers:\n"
    "sub sp, sp, #192\n"
    "stp x19, x20, [sp]\n stp x21, x22, [sp, #16]\n stp x23, x24, [sp, #32]\n"
    "stp x25, x26, [sp, #48]\n stp x27, x28, [sp, #64]\n stp x29, x30, [sp, #80]\n"
    "stp d8, d9, [sp, #96]\n stp d10, d11, [sp, #112]\n stp d12, d13, [sp, #128]\n stp d14, d15, [sp, #144]\n"
    "mrs x2, fpcr\n stp x0, x2, [sp, #160]\n"
    "orr x2, x2, #0xc00000\n msr fpcr, x2\n"
    "mov x16, x0\n mov x17, x1\n"
    ".irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16\n ldr x0, [x16, #(760 + 8 * \\n)]\n stur x0, [sp, #(-8 * \\n)]\n .endr\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31\n ldr q\\n, [x16, #(256 + 16 * \\n)]\n .endr\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,19,20,21,22,23,24,25,26,27,28,29,30\n ldr x\\n, [x16, #(8 * \\n)]\n .endr\n"
    "1:\n"
    "subs x17, x17, #1\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,19,20,21,22,23,24,25,26,27,28,29,30\n add x\\n, x\\n, #(\\n + 1)\n .endr\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30\n add v\\n\\().2d, v\\n\\().2d, v31.2d\n .endr\n"
    ".irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16\n ldur x16, [sp, #(-8 * \\n)]\n add x16, x16, #\\n\n stur x16, [sp, #(-8 * \\n)]\n .endr\n"
    "b.ne 1b\n"
    "ldr x16, [sp, #160]\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,19,20,21,22,23,24,25,26,27,28,29,30\n str x\\n, [x16, #(8 * \\n)]\n .endr\n"
    ".irp n, 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31\n str q\\n, [x16, #(256 + 16 * \\n)]\n .endr\n"
    ".irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16\n ldur x0, [sp, #(-8 * \\n)]\n str x0, [x16, #(760 + 8 * \\n)]\n .endr\n"
    "mrs x0, fpcr\n str x0, [x16, #896]\n"
    "ldr x2, [sp, #168]\n msr fpcr, x2\n"
    "ldp x19, x20, [sp]\n ldp x21, x22, [sp, #16]\n ldp x23, x24, [sp, #32]\n"
    "ldp x25, x26, [sp, #48]\n ldp x27, x28, [sp, #64]\n ldp x29, x30, [sp, #80]\n"
    "ldp d8, d9, [sp, #96]\n ldp d10, d11, [sp, #112]\n ldp d12, d13, [sp, #128]\n ldp d14, d15, [sp, #144]\n"
    "add sp, sp, #192\n"
    "ret\n"
    "_jobs_end:\n nop\n");

static uint64_t next(uint64_t *seed) {
    *seed ^= *seed << 13, *seed ^= *seed >> 7, *seed ^= *seed << 17;
    return *seed;
}

static void turn_and_check(uint64_t *seed) {
    enum { turns = 2000 };
    struct registers before, after;
    for (size_t i = 0; i < sizeof before / 8; i++) ((uint64_t *)&before)[i] = next(seed);
    after = before;
    turn_registers(&after, turns);
    for (unsigned n = 0; n < 31; n++) {
        if (n >= 16 && n <= 18) continue;
        check(after.x[n] == before.x[n] + turns * (n + 1), "x%u changed", n);
    }
    const uint64_t low = (uint64_t)before.v[31], high = (uint64_t)(before.v[31] >> 64);
    for (unsigned n = 0; n < 32; n++) {
        const uint64_t times = n == 31 ? 0 : turns;
        check((uint64_t)after.v[n] == (uint64_t)before.v[n] + times * low, "the low half of v%u changed", n);
        check((uint64_t)(after.v[n] >> 64) == (uint64_t)(before.v[n] >> 64) + times * high, "the high half of v%u changed", n);
    }
    for (unsigned n = 0; n < 16; n++) check(after.below[n] == before.below[n] + turns * (n + 1), "the word %u below the stack pointer changed", 8 * (n + 1));
    check((after.control & toward_zero) == toward_zero, "the rounding of floating point changed");
}
#else
#error "write the registers of Intel before jobs give way there"
#endif

static uint8_t register_job(void *context) {
    struct job *job = context;
    uint64_t seed = (uint64_t)(uintptr_t)job | 1;
    check(_setjmp(job->guard) == 0, "a job that nobody stopped went to its guard");
    atomic_store(&job->running, true);
    while (!atomic_load(&job->enough)) {
        const uint64_t before = thread_id();
        turn_and_check(&seed);
        if (thread_id() != before) atomic_store(&job->moved, true);
        check(zl_current() == job, "the job lost its coroutine");
    }
    atomic_store(&job->over, true);
    return 0;
}

static uint8_t counting_job(void *context) {
    struct job *job = context;
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) count_until(&job->turns, &job->enough);
    atomic_store(&job->over, true);
    return 0;
}

enum { stack = 1024 * 1024, room = 64 * 1024 };

// It leaves a little less of its stack than the switch asks for.
static uint8_t narrow_job(void *context) {
    char *rest = alloca(stack - room);
    // The compiler must keep all of it until the job ends.
    __asm__ volatile("" : : "r"(rest) : "memory");
    counting_job(context);
    __asm__ volatile("" : : "r"(rest) : "memory");
    return 0;
}

// The switch ends in a trap. One anywhere else is still a fault, which the
// process answers as it did before the runtime started: with the report of
// crash.zig, or with a handler of its own.
static uint8_t faulty_job(void *context) {
    struct job *job = context;
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) count_until(&job->turns, &job->enough), fault();
    return 0;
}
static void at_fault(int signal) { _Exit(signal == SIGILL ? 42 : 1); }
static int fault_in_child(bool report, char *said, size_t room_to_say) {
    int ends[2], status;
    check(pipe(ends) == 0, "open a pipe");
    const pid_t child = fork();
    check(child >= 0, "start a child");
    if (child == 0) {
        static struct job job;
        dup2(ends[1], STDERR_FILENO);
        if (report) crash_report_signals();
        else signal(SIGILL, at_fault);
        check(zl_start(limit, stack) == 1, "start the runtime");
        test_code(&jobs_start, &jobs_end);
        for (unsigned i = 0; i < limit; i++) begin(&many[i], counting_job), await(&many[i].running, "start of a job"), test_slice(many[i].handle);
        begin(&job, faulty_job);
        await(&job.running, "start of a job");
        for (unsigned turns = 0; test_slices(job.handle) == 0; turns++) {
            check(turns < 1000000, "the job never gave way");
            test_slice(job.handle);
            usleep(20);
        }
        atomic_store(&job.enough, true);
        for (unsigned i = 0; i < limit; i++) atomic_store(&many[i].enough, true);
        await(&job.over, "fault");
    }
    close(ends[1]);
    size_t length = 0;
    for (ssize_t more; length + 1 < room_to_say && (more = read(ends[0], said + length, room_to_say - 1 - length)) > 0;) length += (size_t)more;
    said[length] = 0;
    close(ends[0]);
    check(waitpid(child, &status, 0) == child, "wait for the child");
    return status;
}
static void faults(void) {
    char said[8192];
    int status = fault_in_child(false, said, sizeof said);
    check(WIFEXITED(status) && WEXITSTATUS(status) == 42, "a fault did not reach the handler from before, but ended with %x: %s", status, said);
    status = fault_in_child(true, said, sizeof said);
    check(WIFSIGNALED(status) && WTERMSIG(status) == SIGILL, "a reported fault did not end by its signal, but with %x: %s", status, said);
    check(strstr(said, "stopped on signal 4") != NULL && strstr(said, "  0 app _fault + 0") != NULL, "the report does not name the fault: %s", said);
}

static void registers(uint64_t wanted) {
    pthread_t askers[2];
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) begin(&many[i], register_job);
    for (unsigned i = 0; i < 2; i++) check(pthread_create(&askers[i], NULL, ask, NULL) == 0, "start a thread");
    uint64_t before = 0, idle = 0;
    for (uint64_t now; (now = slices()) < wanted; before = now) {
        idle = now == before ? idle + 1 : 0;
        check(idle < 10000, "no job gave way for ten seconds, after %llu", (unsigned long long)now);
        usleep(1000);
    }
    atomic_store(&asked, true);
    for (unsigned i = 0; i < 2; i++) pthread_join(askers[i], NULL);
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) check(test_slices(many[i].handle) > 0, "job %u never gave way", i);
    const uint64_t all = slices(), moved = zl_stat(ZL_STAT_MIGRATIONS);
    // Those without a thread can only end once the others let go.
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) atomic_store(&many[i].enough, true);
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) end(&many[i]);
    printf("switches %llu, on another thread %llu\n", (unsigned long long)all, (unsigned long long)moved);
}

// A stop comes at any point of the switch: while the job computes or is away, and
// between the signal and the trap.
static uint64_t stops_among_slices(unsigned rounds) {
    uint64_t gave_way = 0;
    for (unsigned round = 0; round < rounds; round++) {
        pthread_t asker;
        atomic_store(&asked, false);
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) begin(&many[i], counting_job);
        check(pthread_create(&asker, NULL, ask, NULL) == 0, "start a thread");
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) {
            await(&many[i].running, "start of a job");
            zl_cancel(many[i].handle);
        }
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) await(&many[i].over, "end of a stopped job");
        atomic_store(&asked, true);
        pthread_join(asker, NULL);
        gave_way += slices();
        for (unsigned i = 0; i < sizeof many / sizeof *many; i++) zl_drop(many[i].handle);
    }
    return gave_way;
}

// Stops a job that is away. It has the thread that the job let go.
static struct job *victim;
static uint64_t turns_at_stop;
static uint8_t stopping_job(void *context) {
    struct job *job = context;
    atomic_store(&job->running, true);
    // The victim is away, and gets no thread while the elders compute.
    check(test_slices(victim->handle) == 1, "a job started where another had given way %u times", test_slices(victim->handle));
    turns_at_stop = victim->turns;
    zl_cancel(victim->handle);
    atomic_store(&job->over, true);
    return 0;
}

static void ask_often(struct job *job, unsigned times) {
    for (unsigned i = 0; i < times; i++) {
        test_slice(job->handle);
        usleep(20);
    }
}

// Nobody asks here but the timer thread. The oldest jobs are never interrupted, and
// each of the others gets its slice while they compute.
static void turns(void) {
    static struct job line[limit + 4];
    enum { jobs = limit + 4 };
    for (unsigned i = 0; i < limit; i++) begin(&line[i], counting_job), await(&line[i].running, "start of a job");
    usleep(50 * 1000);
    for (unsigned i = 0; i < limit; i++) check(test_slices(line[i].handle) == 0, "a job gave way while all had room");
    for (unsigned i = limit; i < jobs; i++) begin(&line[i], counting_job);
    for (unsigned i = limit; i < jobs; i++) await(&line[i].running, "first slice behind long jobs");
    for (unsigned i = 0; i < limit; i++) check(test_slices(line[i].handle) == 0, "one of the oldest jobs gave way");
    for (unsigned i = 0; i < jobs; i++) check(test_slices(line[i].handle) <= 1, "job %u gave way more than once", i);
    for (unsigned i = 0; i < jobs; i++) atomic_store(&line[i].enough, true);
    for (unsigned i = 0; i < jobs; i++) end(&line[i]);

    // While the clock is held no slice ends, however long the jobs compute.
    zl_hold(1);
    for (unsigned i = 0; i < limit + 2; i++) begin(&line[i], counting_job);
    for (unsigned i = 0; i < limit + 1; i++) await(&line[i].running, "start of a job");
    usleep(50 * 1000);
    check(zl_settled(zl_mark(), 0), "something was due while the clock was held");
    check(!atomic_load(&line[limit + 1].running), "a slice ended while the clock was held");
    check(zl_skip(10) == 1, "the clock did not move");
    await(&line[limit + 1].running, "first slice after the clock moved");
    for (unsigned i = 0; i < limit + 2; i++) check(test_slices(line[i].handle) == (i == limit), "job %u gave way %u times", i, test_slices(line[i].handle));
    for (unsigned i = 0; i < limit + 2; i++) atomic_store(&line[i].enough, true);
    for (unsigned i = 0; i < limit + 2; i++) end(&line[i]);
    zl_hold(0);

    // None of these can give way. The younger ones count as lent after a slice.
    for (unsigned i = 0; i < 2 * limit; i++) begin(&line[i], host_job);
    begin(&line[2 * limit], counting_job);
    await(&line[2 * limit].running, "first slice beside long calls of the host");
    for (unsigned i = 0; i < 2 * limit + 1; i++) end(&line[i]);
}

// It holds what others wait for until it has had enough, and then computes on.
static atomic_bool released;
static uint8_t keeping_job(void *context) {
    struct job *job = context;
    zl_keep(1);
    atomic_store(&job->running, true);
    if (_setjmp(job->guard) == 0) {
        count_until(&job->turns, &job->enough);
        zl_keep(0);
        count_until(&job->turns, &released);
    }
    atomic_store(&job->over, true);
    return 0;
}

static void await_slices(struct job *job, uint32_t wanted, const char *what) {
    for (unsigned ms = 0; test_slices(job->handle) < wanted; ms++) {
        check(ms < 30000, "no %s in 30 seconds", what);
        usleep(1000);
    }
    check(test_slices(job->handle) == wanted, "%s: %u times", what, test_slices(job->handle));
}

// One that holds something keeps its thread, and gives way as soon as it has let go.
// One that goes first then has the thread of an older one.
static void keeps_and_goes_first(void) {
    static struct job elder[limit], keeping, late;
    atomic_store(&released, false);
    zl_hold(1);
    for (unsigned i = 0; i < limit; i++) begin(&elder[i], counting_job), await(&elder[i].running, "start of a job");
    begin(&keeping, keeping_job), await(&keeping.running, "start of a job");
    begin(&late, counting_job);
    zl_skip(10);
    ask_often(&keeping, 1000);
    check(test_slices(keeping.handle) == 0 && !atomic_load(&late.running), "a job gave way with what others wait for");
    check(zl_settled(zl_mark(), 0), "a job that keeps its thread was due");
    zl_skip(10);
    await(&late.running, "first slice beside a job that keeps its thread");
    check(test_slices(keeping.handle) == 0, "a job gave way with what others wait for");
    atomic_store(&keeping.enough, true);
    await_slices(&keeping, 1, "a job that had let go gave way");

    zl_go_first(keeping.handle);
    await_slices(&elder[limit - 1], 1, "an older job gave way to the first");
    atomic_store(&released, true);
    await(&keeping.over, "end of the job that goes first");
    for (unsigned i = 0; i < limit; i++) end(&elder[i]);
    end(&late);
    zl_drop(keeping.handle);
    zl_hold(0);
}

int main(int argc, char **argv) {
    const uint64_t wanted = argc > 1 ? strtoull(argv[1], NULL, 10) : 20000;
    faults();
    check(zl_start(limit, stack) == 1, "start the runtime");
    test_code(&jobs_start, &jobs_end);
    turns();
    keeps_and_goes_first();
    registers(wanted);
    static struct job moved;
    enum { forced = 200 };
    for (unsigned i = 0; i < forced; i++) move(&moved, register_job, many, counting_job);
    printf("moved each time in %u rounds\n", forced);
    const unsigned rounds = (unsigned)(wanted / 200) + 1;
    const uint64_t among = stops_among_slices(rounds);
    printf("stops %u, among %llu switches\n", rounds * (unsigned)(sizeof many / sizeof *many), (unsigned long long)among);

    hold();
    static struct job job;
    begin(&job, host_job);
    await(&job.running, "start of a job");
    ask_often(&job, 1000);
    check(test_slices(job.handle) == 0, "a job gave way in host code");
    end(&job);

    begin(&job, narrow_job);
    await(&job.running, "start of a job");
    ask_often(&job, 1000);
    check(test_slices(job.handle) == 0, "a job gave way with too little room on its stack");
    end(&job);

    // A busy Mac can keep the job from giving way for a whole slice. Its thread would
    // then count as lent, and the job that stops would start beside it.
    zl_hold(1);
    for (unsigned i = 0; i < 200; i++) {
        static struct job stopping;
        victim = &job;
        memset(&stopping, 0, sizeof stopping);
        begin(&job, counting_job);
        await(&job.running, "start of a job");
        const unsigned before = test_slices(job.handle);
        check(before == 0, "a new job had given way");
        begin(&stopping, stopping_job);
        for (unsigned turns = 0; !atomic_load(&stopping.running); turns++) {
            check(turns < 1000000, "no start of the job that stops");
            test_slice(job.handle);
            usleep(20);
        }
        await(&job.over, "end of a stopped job");
        await(&stopping.over, "end of the job that stops");
        check(!atomic_load(&job.enough), "the stop ended the job");
        check(job.turns == turns_at_stop, "a job that was stopped while it was away went on");
        zl_drop(job.handle);
        zl_drop(stopping.handle);
    }
    zl_hold(0);
    let_go();
    puts("switch test passed");
    return 0;
}
