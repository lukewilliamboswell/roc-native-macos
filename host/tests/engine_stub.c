#include "EngineStub.h"

#include <pthread.h>
#include <string.h>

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
    return record(ROC_TEST_ASK).ask;
}

void roc_engine_drop(RocBox state, RocList commands, RocList work) {
    EngineStubResults current = record(ROC_TEST_DROP);
    if (current.dropCall) current.dropCall(state, commands, work);
}

EventForHost roc_engine_event(RocBox state, RocList commands, RocList work,
                              uint32_t node, uint32_t handler, RocList payload) {
    EngineStubResults current = record(ROC_TEST_EVENT);
    if (current.eventCommands) current.eventCommands(node, handler, payload, &current.event.cmds);
    if (current.eventCall) current.eventCall(node, handler, payload);
    return current.event;
}

HandlesForHost roc_engine_handles(RocBox state, RocList commands, RocList work,
                              uint32_t node, uint32_t handler, RocList record_bytes, RocList handles) {
    EngineStubResults current = record(ROC_TEST_HANDLES);
    if (current.handlesCall) current.handlesCall(node, handler, record_bytes, handles);
    return current.handles;
}

void roc_engine_forget(RocBox held) {
    record(ROC_TEST_FORGET);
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

RocBox roc_engine_prepare(RocList job, RocList handles) {
    return record(ROC_TEST_PREPARE).prepare;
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

// The Swift test owns one counter per coroutine and reads it only after
// zl_stat(ZL_STAT_COMPLETED) has observed every callback's return.
void roc_test_zig_job(void *context) {
    if (!context || zl_current() != context) return;
    uint32_t *checked = context;
    for (unsigned i = 0; i < 100; ++i) {
        zl_yield();
        if (zl_current() != context) return;
        ++*checked;
    }
}
