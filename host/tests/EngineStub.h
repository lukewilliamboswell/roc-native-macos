// The stub engine for host tests, over the same engine ABI as the shipped host.
#ifndef ROC_TEST_ENGINE_STUB_H
#define ROC_TEST_ENGINE_STUB_H

#include "../bridging.h"

typedef enum {
    ROC_TEST_ASK,
    ROC_TEST_DROP,
    ROC_TEST_EVENT,
    ROC_TEST_HANDLES,
    ROC_TEST_GRANTS,
    ROC_TEST_REGISTER_GRANTS,
    ROC_TEST_FORGET,
    ROC_TEST_INIT,
    ROC_TEST_KEYS,
    ROC_TEST_PREPARE,
    ROC_TEST_VERSION,
    ROC_TEST_WORK,
} EngineStubCall;

typedef struct {
    AskForHost ask;
    EventForHost event;
    HandlesForHost handles;
    InitForHost init;
    RocList keys;
    RocList (*_Nullable grantsCall)(void);
    RocBox prepare;
    uint32_t version;
    RocList work;
    RocList (*_Nullable workCall)(RocList job, RocList handles);
    // Optionally produce a response from this event before eventCall consumes the payload.
    void (*_Nullable eventCommands)(uint32_t node, uint32_t handler, RocList payload, RocList *_Nonnull out);
    void (*_Nullable eventCall)(uint32_t node, uint32_t handler, RocList payload);
    void (*_Nullable handlesCall)(uint32_t node, uint32_t handler, RocList record, RocList handles);
    void (*_Nullable dropCall)(RocBox state, RocList commands, RocList work);
} EngineStubResults;

// Stored results are borrowed. The test owns any memory they reference.
void roc_test_engine_set_results(EngineStubResults results);
void roc_test_engine_reset(void);

// Copy the first recorded calls into a caller-owned buffer.
size_t roc_test_engine_calls(EngineStubCall *_Nullable out, size_t capacity);

RocList roc_test_worker_internal_fault(RocList job, RocList handles);

// Called on a coroutine. The switch leaves no Swift frame parked.
void roc_test_zig_job(void *_Nullable context);

#endif
