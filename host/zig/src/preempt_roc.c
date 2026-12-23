// Real Roc code that gives way at any of its instructions (tests/switch). Its
// answers, and what it allocates, are the same as when nothing interrupts it.
#include "preempt_jobs.h"

uint64_t roc_switch_job(uint64_t kind, uint64_t turns);

enum { kinds = 6, crashes = kinds, crash_turns = 60 };
static const uint64_t turns[kinds] = { 20000, 60, 60, 40, 200, 10000 };
static const char *const names[kinds] = { "numbers", "texts", "trees", "records", "builtins", "deep" };

struct work {
    uint64_t answer, allocations, bytes, freed;
};
static struct work alone[kinds];
static struct work of[sizeof many / sizeof *many];
static struct work of_single;
static atomic_uint calls[kinds];

// Nothing asks this one to give way.
static struct job single;
// One runs beside held executors, and one crashes.
static struct job moved, crashing;
static struct work of_moved, of_crashing;
static unsigned moved_kind;

// Host code: a job never gives way in here.
static struct work *counted(void) {
    struct job *job = zl_current();
    check(job != NULL, "Roc allocated outside a job");
    if (job == &single) return &of_single;
    if (job == &moved) return &of_moved;
    if (job == &crashing) return &of_crashing;
    return &of[job - many];
}
void *roc_alloc(size_t length, size_t alignment) {
    struct work *work = counted();
    void *memory = NULL;
    work->allocations++, work->bytes += length;
    check(posix_memalign(&memory, alignment < 16 ? 16 : alignment, length) == 0, "no memory");
    // What Roc reads before it writes it must not be right by chance.
    memset(memory, 0xa5, length);
    return memory;
}
void roc_dealloc(void *memory, size_t alignment) {
    (void)alignment;
    counted()->freed++;
    free(memory);
}
void *roc_realloc(void *memory, size_t length, size_t alignment) {
    struct work *work = counted();
    (void)alignment;
    work->allocations++, work->freed++, work->bytes += length;
    memory = realloc(memory, length);
    check(memory != NULL, "no memory");
    return memory;
}
void roc_dbg(const uint8_t *bytes, size_t length) { (void)bytes, (void)length; }
void roc_expect_failed(const uint8_t *bytes, size_t length) { check(false, "expect: %.*s", (int)length, (const char *)bytes); }
void roc_crashed(const uint8_t *bytes, size_t length) {
    struct job *job = zl_current();
    if (job == &crashing) _longjmp(job->guard, 1);
    check(false, "Roc crashed: %.*s", (int)length, (const char *)bytes);
}

static struct work run(unsigned kind) {
    struct work *work = counted();
    memset(work, 0, sizeof *work);
    const uint64_t answer = roc_switch_job(kind, turns[kind]);
    // The job can have another thread now, but its count is its own.
    struct work done = *work;
    done.answer = answer;
    return done;
}

static uint8_t alone_job(void *context) {
    struct job *job = context;
    for (unsigned kind = 0; kind < kinds; kind++) {
        alone[kind] = run(kind);
        check(alone[kind].allocations == alone[kind].freed, "%s kept memory", names[kind]);
    }
    atomic_store(&job->over, true);
    return 0;
}

static uint8_t roc_job(void *context) {
    struct job *job = context;
    const unsigned kind = job == &moved ? moved_kind : (unsigned)(job - many) % kinds;
    check(_setjmp(job->guard) == 0, "a job that nobody stopped went to its guard");
    atomic_store(&job->running, true);
    do {
        const uint64_t before = thread_id();
        const struct work now = run(kind);
        check(now.answer == alone[kind].answer, "%s answered %llx and not %llx", names[kind], (unsigned long long)now.answer, (unsigned long long)alone[kind].answer);
        check(memcmp(&now, &alone[kind], sizeof now) == 0, "%s allocated otherwise: %llu and not %llu times", names[kind], (unsigned long long)now.allocations, (unsigned long long)alone[kind].allocations);
        atomic_fetch_add(&calls[kind], 1);
        if (thread_id() != before) atomic_store(&job->moved, true);
    } while (!atomic_load(&job->enough));
    atomic_store(&job->over, true);
    return 0;
}

// It calls Roc until it has given way in there, and then Roc crashes.
static uint8_t crashing_job(void *context) {
    struct job *job = context;
    if (_setjmp(job->guard) == 0) {
        atomic_store(&job->running, true);
        roc_switch_job(crashes, crash_turns);
        check(false, "Roc went on after a crash");
    }
    atomic_store(&job->over, true);
    return 0;
}

static void crash_after_a_slice(void) {
    uint32_t gave_way = 0;
    for (unsigned i = 0; gave_way == 0; i++) {
        check(i < 1000, "no job gave way before it crashed");
        hold();
        begin(&crashing, crashing_job);
        for (unsigned turns = 0; !atomic_load(&crashing.over) && test_slices(crashing.handle) == 0; turns++) {
            check(turns < 1000000, "a job neither gave way nor crashed in %u turns", turns);
            test_slice(crashing.handle);
            usleep(20);
        }
        // It has no thread to crash on before one of the older jobs ends.
        let_go();
        await(&crashing.over, "crash of a job that gave way");
        gave_way = test_slices(crashing.handle);
        zl_drop(crashing.handle);
    }
    printf("a crash after %u switches\n", gave_way);
}

// Any use of storage that belongs to a thread would go wrong here.
static void move_each(unsigned rounds) {
    for (unsigned i = 0; i < rounds * kinds; i++) moved_kind = i % kinds, move(&moved, roc_job, many, roc_job);
    printf("each moved to another thread %u times\n", rounds);
}

// A stop is how the host finds the code that a run shim generates.
static uint8_t stopped_job(void *context) {
    struct job *job = context;
    if (_setjmp(job->guard) == 0) {
        atomic_store(&job->running, true);
        for (;;) roc_switch_job(0, turns[0]);
    }
    atomic_store(&job->over, true);
    return 0;
}

// Where no job may give way, the answers are the same, and a stop still ends one.
static int stay(void) {
    pthread_t asker;
    begin(&crashing, stopped_job);
    await(&crashing.running, "start of a job");
    zl_cancel(crashing.handle);
    await(&crashing.over, "end of a stopped job");
    zl_drop(crashing.handle);
    for (unsigned i = 0; i < kinds; i++) begin(&many[i], roc_job);
    for (unsigned i = kinds; i < sizeof many / sizeof *many; i++) many[i].handle = many[0].handle;
    check(pthread_create(&asker, NULL, ask, NULL) == 0, "start a thread");
    for (unsigned i = 0; i < kinds; i++) atomic_store(&many[i].enough, true);
    for (unsigned i = 0; i < kinds; i++) await(&many[i].over, "end of a job");
    atomic_store(&asked, true);
    pthread_join(asker, NULL);
    check(slices() == 0, "a job gave way");
    for (unsigned i = 0; i < kinds; i++) zl_drop(many[i].handle);
    printf("no job gave way\n");
    return 0;
}

int main(int argc, char **argv) {
    const uint64_t wanted = argc > 1 ? strtoull(argv[1], NULL, 10) : 20000;
    pthread_t askers[2];
    check(zl_start(limit, 64 * 1024 * 1024) == 1, "start the runtime");
    begin(&single, alone_job);
    await(&single.over, "end of a job");
    zl_drop(single.handle);
    if (wanted == 0) return stay();
    if (argc > 2 && strcmp(argv[2], "anyway") == 0) test_any_processor();
    crash_after_a_slice();
    move_each((unsigned)(wanted / 1000) + 1);
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) begin(&many[i], roc_job);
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
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) atomic_store(&many[i].enough, true);
    uint64_t gave_way[kinds] = { 0 };
    for (unsigned i = 0; i < sizeof many / sizeof *many; i++) gave_way[i % kinds] += test_slices(many[i].handle), end(&many[i]);
    for (unsigned kind = 0; kind < kinds; kind++) {
        check(atomic_load(&calls[kind]) > 0, "%s never ended", names[kind]);
        printf("%s: %llu switches in %u calls of %llu allocations\n", names[kind], (unsigned long long)gave_way[kind], atomic_load(&calls[kind]), (unsigned long long)alone[kind].allocations);
    }
    return 0;
}
