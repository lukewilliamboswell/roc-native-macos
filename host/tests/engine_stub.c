#include "EngineStub.h"

#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static EngineStubCall calls[4096];
static size_t count;
static EngineStubResults results;

void roc_test_engine_set_results(EngineStubResults next) {
    pthread_mutex_lock(&lock);
    results = next;
    pthread_mutex_unlock(&lock);
}

void roc_test_engine_reset(void) {
    pthread_mutex_lock(&lock);
    count = 0;
    results = (EngineStubResults){0};
    pthread_mutex_unlock(&lock);
}

size_t roc_test_engine_calls(EngineStubCall *out, size_t capacity) {
    pthread_mutex_lock(&lock);
    size_t copied = count < capacity ? count : capacity;
    if (out && copied) {
        memcpy(out, calls, copied * sizeof(*out));
    }
    pthread_mutex_unlock(&lock);
    return copied;
}

static EngineStubResults record(EngineStubCall call) {
    pthread_mutex_lock(&lock);
    if (count < sizeof(calls) / sizeof(*calls)) {
        calls[count++] = call;
    }
    EngineStubResults current = results;
    pthread_mutex_unlock(&lock);
    return current;
}

AskForHost roc_engine_ask(RocBox state, RocList commands, RocList request) {
    EngineStubResults current = record(ROC_TEST_ASK);
    return current.askCall ? current.askCall(state, commands, request) : current.ask;
}

void roc_engine_drop(RocBox state, RocList commands, RocList work) {
    EngineStubResults current = record(ROC_TEST_DROP);
    if (current.dropCall) current.dropCall(state, commands, work);
}

// The work record: how many counters follow, then the counters. The word before
// the bytes is zero, as for `batch`.
enum { READERS_TESTED = 57 };
static struct {
    _Alignas(16) intptr_t header[2];
    uint8_t bytes[sizeof(uint32_t) + (READERS_TESTED + 1) * sizeof(uint64_t)];
} work_record;
static uint64_t readers_each, readers_tested;

void roc_test_engine_readers(uint64_t each) {
    readers_each = each;
    readers_tested = 0;
}

static RocList worked(void) {
    const uint32_t counters = READERS_TESTED + 1;
    memcpy(work_record.bytes, &counters, sizeof(counters));
    memcpy(work_record.bytes + sizeof(counters) + READERS_TESTED * sizeof(uint64_t), &readers_tested, sizeof(readers_tested));
    return (RocList){ work_record.bytes, sizeof(work_record.bytes), sizeof(work_record.bytes) };
}

EventForHost roc_engine_event(RocBox state, RocList commands, RocList work,
                              uint32_t node, uint32_t handler, RocList payload) {
    EngineStubResults current = record(ROC_TEST_EVENT);
    if (current.eventCommands) current.eventCommands(node, handler, payload, &current.event.cmds);
    if (current.eventCall) current.eventCall(node, handler, payload);
    readers_tested += readers_each;
    if (readers_each) current.event.work = worked();
    return current.event;
}

HandlesForHost roc_engine_handles(RocBox state, RocList commands, RocList work,
                              uint32_t node, uint32_t handler, RocList record_bytes, RocList handles) {
    EngineStubResults current = record(ROC_TEST_HANDLES);
    if (current.handlesCall) current.handlesCall(node, handler, record_bytes, handles);
    return current.handles;
}

// The commands of the answers collected since the last settle. The word before
// the bytes is their count of owners, which is zero for static data.
static struct {
    _Alignas(16) intptr_t header[2];
    uint8_t bytes[1 << 20];
} batch;
static size_t batched;

static void join(RocList commands) {
    if (commands.length == 0) return;
    const uint8_t *bytes = commands.elements;
    // Each batch begins with its flags, and the joined one with the first's.
    size_t from = batched ? 1 : 0, added = commands.length - from;
    if (batched + added > sizeof(batch.bytes)) __builtin_trap();
    memcpy(batch.bytes + batched, bytes + from, added);
    batched += added;
}

RocBox roc_engine_collect(RocBox state, uint64_t request, RocList record_bytes, RocList handles) {
    const uint32_t node = 0xffffffff;
    EngineStubResults current = record(ROC_TEST_COLLECT);
    if (current.answerCall) {
        current.answerCall(request, record_bytes, handles);
        return state;
    }
    if (request > UINT32_MAX) __builtin_trap();
    const uint32_t handler = (uint32_t)request;
    if (current.eventCommands) current.eventCommands(node, handler, record_bytes, &current.event.cmds);
    join(current.event.cmds);
    readers_tested += readers_each;
    if (handles.length) {
        if (current.handlesCall) current.handlesCall(node, handler, record_bytes, handles);
    } else if (current.eventCall) {
        current.eventCall(node, handler, record_bytes);
    }
    return state;
}

SettleForHost roc_engine_settle(RocBox state, RocList commands, RocList work) {
    EngineStubResults current = record(ROC_TEST_SETTLE);
    current.event.cmds = (RocList){ batched ? batch.bytes : NULL, batched, batched };
    batched = 0;
    if (readers_each) current.event.work = worked();
    return current.event;
}

void roc_engine_forget(RocBox held) {
    EngineStubResults current = record(ROC_TEST_FORGET);
    if (current.forgetCall) current.forgetCall(held);
}

InitForHost roc_engine_init(RocList boot) {
    // EngineInstance.mount supplies a uniquely owned List(U8).
    if (boot.elements) roc_dealloc((unsigned char *)boot.elements - sizeof(intptr_t), sizeof(intptr_t));
    return record(ROC_TEST_INIT).init;
}

// The stub stores a borrowed result, but the ABI transfers an owned list.
extern RocList roc_test_copy_bytes(RocList);
RocList roc_engine_keys(void) {
    return roc_test_copy_bytes(record(ROC_TEST_KEYS).keys);
}

RocList roc_engine_grants(void) {
    EngineStubResults current = record(ROC_TEST_GRANTS);
    return current.grantsCall ? current.grantsCall() : (RocList){0};
}

void roc_engine_register_grants(void) {
    record(ROC_TEST_REGISTER_GRANTS);
}

PrepareForHost roc_engine_prepare(RocList job, RocList handles) {
    EngineStubResults current = record(ROC_TEST_PREPARE);
    return current.prepareCall ? current.prepareCall(job, handles) : current.prepare;
}

uint32_t roc_engine_version(void) {
    return record(ROC_TEST_VERSION).version;
}

RocList roc_engine_work(RocList job, RocList handles) {
    EngineStubResults current = record(ROC_TEST_WORK);
    return current.workCall ? current.workCall(job, handles) : current.work;
}

RocList roc_test_worker_internal_fault(RocList job, RocList handles) {
    static const uint8_t message[] = "internal: test worker invariant";
    roc_crashed(message, sizeof(message) - 1);
    return (RocList){0};
}

static zl_event *events[ROC_TEST_WAITS];
static _Atomic(uint8_t) preparation_status = 1;
uint8_t roc_test_preparation_status(void) { return atomic_load(&preparation_status); }

static atomic_uint woken;
uint32_t roc_test_woken(void) { return atomic_load(&woken); }

void roc_test_waits_begin(void) {
    atomic_store(&woken, 0);
    for (unsigned i = 0; i < ROC_TEST_WAITS; ++i) events[i] = zl_event_new();
}
void roc_test_wake(uint32_t index) { zl_event_set(events[index]); }
void roc_test_waits_end(void) {
    for (unsigned i = 0; i < ROC_TEST_WAITS; ++i) zl_event_free(events[i]);
}

// What a hosted function in host/zig/src/jobs.zig does around its wait.
static uint8_t wait_for(uint32_t index) {
    uint8_t refusal = zl_host_wait_begins(0);
    if (refusal != 0) return refusal;
    (void)zl_event_wait(events[index], ZL_NO_DEADLINE);
    zl_host_wait_ended(0, 0);
    return 0;
}

static uint32_t take_index(RocList job) {
    uint32_t index = 0;
    memcpy(&index, (unsigned char *)job.elements + job.length - sizeof(index), sizeof(index));
    roc_dealloc((unsigned char *)job.elements - sizeof(intptr_t), sizeof(intptr_t));
    return index;
}

RocList roc_test_waiting_job(RocList job, RocList handles) {
    // The answer has no files, then one byte.
    unsigned char answer[5] = {0};
    answer[4] = wait_for(take_index(job));
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

__attribute__((section("__ROC_TEXT,__text,regular,pure_instructions")))
RocList roc_test_endless_job(RocList job, RocList handles) {
    for (volatile uint64_t turns = 0;; ++turns) {}
}

// Index 0 never ends. Any other waits for its event if it is told to, and then
// computes until the test lets it end.
static atomic_bool computing_waits, computing_ends;
static atomic_uint begun;
void roc_test_computing_begin(bool waits) {
    atomic_store(&computing_waits, waits);
    atomic_store(&computing_ends, false);
    atomic_store(&begun, 0);
}
void roc_test_computing_end(void) { atomic_store(&computing_ends, true); }
uint32_t roc_test_computing_begun(void) { return atomic_load(&begun); }

__attribute__((noinline, section("__ROC_TEXT,__text,regular,pure_instructions")))
static void compute_until(atomic_bool *ends) {
    while (!atomic_load_explicit(ends, memory_order_relaxed)) {}
}

RocList roc_test_computing_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    uint32_t index = take_index(job);
    if (index != 0 && atomic_load(&computing_waits)) answer[4] = wait_for(index);
    atomic_fetch_add(&begun, 1);
    if (index == 0) (void)roc_test_endless_job(job, handles);
    compute_until(&computing_ends);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

// Drop each box of a job's handles, and the list.
static void drop_handles(RocList handles) {
    if (!handles.elements) return;
    for (size_t index = 0; index < handles.length; ++index)
        roc_dealloc(((unsigned char **)handles.elements)[index] - ROC_BOX_U64_HEADER_BYTES, ROC_BOX_U64_ALIGNMENT);
    roc_dealloc((unsigned char *)handles.elements - ROC_BOX_U64_LIST_HEADER_BYTES, ROC_BOX_U64_ALIGNMENT);
}

// Jobs that give way in the middle of a call. What they compute is in the segment of
// Roc's own code. macOS decides whether one goes on on another thread, so that is counted.
static atomic_uint computing, moves, changes;
static _Atomic(uint64_t) turned;
uint32_t roc_test_computing(void) { return atomic_load(&computing); }
uint32_t roc_test_moves(void) { return atomic_load(&moves); }
uint32_t roc_test_thread_changes(void) { return atomic_load(&changes); }
uint64_t roc_test_turned(void) { return atomic_load(&turned); }

__attribute__((noinline, section("__ROC_TEXT,__text,regular,pure_instructions")))
static void compute(uint32_t turns, _Atomic(uint64_t) *count) {
    for (volatile uint32_t turn = 0; turns == 0 || turn < turns; ++turn) atomic_store_explicit(count, turn, memory_order_relaxed);
}

static uint64_t thread_number(void) {
    uint64_t number;
    if (pthread_threadid_np(NULL, &number) != 0) abort();
    return number;
}

static void allocate(size_t bytes) { roc_dealloc(roc_alloc(bytes, 8), 8); }

// Allocates `bytes` before it gives way and one more after that.
static void move(size_t bytes) {
    allocate(bytes);
    uint64_t from = thread_number();
    atomic_fetch_add(&computing, 1);
    (void)zl_slices(NULL);
    while (zl_slices(NULL) == 0) compute(100000, &turned);
    atomic_fetch_add(&moves, 1);
    if (thread_number() != from) atomic_fetch_add(&changes, 1);
    allocate(bytes + 1);
}

PrepareForHost roc_test_moving_preparation(RocList job, RocList handles) {
    uint32_t input = take_index(job);
    drop_handles(handles);
    uint64_t *state = roc_alloc(8, 8);
    *state = input;
    if (input == ROC_TEST_ENDLESS) {
        atomic_fetch_add(&computing, 1);
        compute(0, &turned);
    }
    move(ROC_TEST_PREPARE_BYTES);
    atomic_store(&preparation_status, roc_wait_sleep(1));
    return (PrepareForHost){ .held = (RocBox)state };
}

void roc_test_moving_forget(RocBox held) {
    move(ROC_TEST_FORGET_BYTES);
    roc_dealloc(held, 8);
}

AskForHost roc_test_telling_job(RocBox state, RocList job, RocList handles) {
    unsigned char answer[12] = {0};
    (void)take_index(job);
    memcpy(answer + 4, state, 8);
    return (AskForHost){ .held = state, .out = roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) }) };
}

PrepareForHost roc_test_ending_preparation(RocList job, RocList handles) {
    static const uint8_t message[] = "a preparation of a test";
    uint32_t end = take_index(job);
    drop_handles(handles);
    RocBox state = roc_alloc(8, 8);
    if (end == ROC_TEST_CRASHES) roc_crashed(message, sizeof(message) - 1);
    if (end == ROC_TEST_ENDLESS) (void)roc_test_endless_job(job, handles);
    return (PrepareForHost){ .held = state };
}

AskForHost roc_test_keeping_job(RocBox state, RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    (void)take_index(job);
    return (AskForHost){ .held = state, .out = roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) }) };
}

static _Atomic(uint64_t) nap_ms;
static atomic_uint napped;
void roc_test_naps_begin(uint64_t ms) {
    atomic_store(&nap_ms, ms);
    atomic_store(&napped, 0);
}
uint32_t roc_test_napped(void) { return atomic_load(&napped); }

RocList roc_test_napping_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    for (uint32_t naps = take_index(job); naps > 0; --naps) roc_wait_sleep(atomic_load(&nap_ms));
    atomic_fetch_add(&napped, 1);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

RocList roc_test_reporting_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    uint32_t rounds = take_index(job);
    for (uint32_t next = 1; next <= 3 * rounds; ++next) {
        if (roc_progress_report(next, 3 * rounds, 1) != 0) abort();
        if (next % 3 == 0 && next < 3 * rounds) roc_wait_sleep(atomic_load(&nap_ms));
    }
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

RocList roc_test_misreporting_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    take_index(job);
    answer[4] = roc_progress_report(1, 2, 1);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

static RocList send_updates(uint32_t wanted) {
    unsigned char answer[5] = {0};
    for (uint32_t next = 0; next < wanted; ++next) {
        if (roc_stream_emit(roc_test_copy_bytes((RocList){ .elements = &next, .length = sizeof(next) })) != 0) abort();
    }
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

RocList roc_test_sending_job(RocList job, RocList handles) { return send_updates(take_index(job)); }

// The job of input 1 computes until it may end. The others send.
static atomic_bool busy_ends;
void roc_test_busy_ends(bool ends) { atomic_store(&busy_ends, ends); }
RocList roc_test_busy_or_sending_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    uint32_t wanted = take_index(job);
    if (wanted != 1) return send_updates(wanted);
    while (!atomic_load(&busy_ends)) usleep(1000);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

static atomic_bool lookers_find;
static atomic_uint looks;
void roc_test_looks_begin(void) {
    atomic_store(&lookers_find, false);
    atomic_store(&looks, 0);
}
void roc_test_looks_find(void) { atomic_store(&lookers_find, true); }
uint32_t roc_test_looks(void) { return atomic_load(&looks); }

RocList roc_test_looking_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    take_index(job);
    for (uint64_t tries = 0; !atomic_load(&lookers_find); ++tries) {
        roc_wait_look_again(20, tries);
        atomic_fetch_add(&looks, 1);
    }
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

// Copy the value of a hosted function's answer, after its status byte, and
// release the list.
static void take_answer(RocList answer, unsigned char *out, size_t length) {
    memcpy(out, (unsigned char *)answer.elements + 1, length);
    roc_dealloc((unsigned char *)answer.elements - sizeof(intptr_t), sizeof(intptr_t));
}

// Whether an answer of the host's is one allocation of its `bytes`, and no
// other, however many there were before. It releases the list.
static int one_allocation(RocList (*draw)(uint64_t), uint64_t count, size_t bytes) {
    uint64_t blocks = roc_test_job_blocks(), held = roc_test_job_bytes();
    RocList answer = draw(count);
    int one = roc_test_job_blocks() == blocks + 1 && roc_test_job_bytes() == held + sizeof(intptr_t) + bytes;
    roc_dealloc((unsigned char *)answer.elements - sizeof(intptr_t), sizeof(intptr_t));
    return one;
}

static RocList read_clock(uint64_t unused) { return roc_job_clock_monotonic(); }

RocList roc_test_clock_job(RocList job, RocList handles) {
    // No files, two readings of 8 bytes, 4 random bytes and whether what a
    // call allocates depends on nothing but what it answers.
    unsigned char answer[25] = {0};
    answer[24] = one_allocation(read_clock, 0, 9) && one_allocation(roc_job_random_bytes, 1, 2)
        && one_allocation(roc_job_random_bytes, 64, 65) && one_allocation(roc_job_random_bytes, 4096, 4097);
    uint32_t index = take_index(job);
    take_answer(roc_job_clock_now(), answer + 4, 8);
    (void)wait_for(index);
    atomic_fetch_add(&woken, 1);
    roc_wait_sleep(index + 1);
    take_answer(roc_job_clock_now(), answer + 12, 8);
    take_answer(roc_job_random_bytes(2), answer + 20, 2);
    take_answer(roc_job_random_bytes(2), answer + 22, 2);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

RocList roc_test_live_job(RocList job, RocList handles) {
    // No files, the wall clock, two marks and two draws of 16 bytes.
    unsigned char answer[60] = {0};
    take_index(job);
    take_answer(roc_job_clock_now(), answer + 4, 8);
    take_answer(roc_job_clock_monotonic(), answer + 12, 8);
    roc_wait_sleep(5);
    take_answer(roc_job_clock_monotonic(), answer + 20, 8);
    take_answer(roc_job_random_bytes(16), answer + 28, 16);
    take_answer(roc_job_random_bytes(16), answer + 44, 16);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

PrepareForHost roc_test_reporting_preparation(RocList job, RocList handles) {
    take_index(job);
    atomic_store(&preparation_status, roc_progress_report(1, 2, 1));
    return (PrepareForHost){ .held = roc_alloc(8, 8) };
}

// Called on the page, or as a preparation: neither may wait.
PrepareForHost roc_test_waiting_preparation(RocList job, RocList handles) {
    atomic_store(&preparation_status, wait_for(take_index(job)));
    return (PrepareForHost){ .held = roc_alloc(8, 8) };
}

PrepareForHost roc_test_failing_preparation(RocList job, RocList handles) {
    (void)take_index(job);
    return (PrepareForHost){ .held = roc_alloc(8, 8), .failed = true };
}

static void free_list(RocList list) {
    if (list.elements) roc_dealloc((unsigned char *)list.elements - sizeof(intptr_t), sizeof(intptr_t));
}

static uint8_t read_file(RocList job, RocList handles) {
    uint32_t wanted = take_index(job);
    if (handles.length == 0) return 0;
    uint64_t token = *((uint64_t **)handles.elements)[0];
    (void)roc_task_read(token, 0, wanted);
    (void)roc_wait_read();
    RocList bytes = roc_task_read_bytes();
    uint8_t is_whole = bytes.length == wanted;
    free_list(bytes);
    return is_whole;
}

RocList roc_test_reading_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0};
    answer[4] = read_file(job, handles);
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

RocList roc_test_copying_job(RocList job, RocList handles) {
    unsigned char answer[5] = {0}, name = 'a';
    uint32_t wanted = take_index(job);
    uint64_t token = *((uint64_t **)handles.elements)[0], builder = *(uint64_t *)roc_task_mint();
    (void)roc_task_open(builder, roc_test_copy_bytes((RocList){ .elements = &name, .length = 1 }), (RocList){0});
    (void)roc_task_append_file(builder, token, 0, wanted);
    (void)roc_wait_read();
    answer[4] = roc_task_finish(builder) == 0;
    return roc_test_copy_bytes((RocList){ .elements = answer, .length = sizeof(answer) });
}

PrepareForHost roc_test_reading_preparation(RocList job, RocList handles) {
    (void)read_file(job, handles);
    return (PrepareForHost){ .held = roc_alloc(8, 8) };
}

void roc_test_bad_store(void) {
    *(volatile int *)8 = 1;
    // Not a tail, so the function keeps its frame.
    __asm__ volatile("");
}
