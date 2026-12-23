// The stub engine for host tests, over the same engine ABI as the shipped host.
#ifndef ROC_TEST_ENGINE_STUB_H
#define ROC_TEST_ENGINE_STUB_H

#include "../bridging.h"
#include <stdbool.h>

typedef enum {
    ROC_TEST_ASK,
    ROC_TEST_COLLECT,
    ROC_TEST_DROP,
    ROC_TEST_EVENT,
    ROC_TEST_HANDLES,
    ROC_TEST_GRANTS,
    ROC_TEST_REGISTER_GRANTS,
    ROC_TEST_FORGET,
    ROC_TEST_INIT,
    ROC_TEST_KEYS,
    ROC_TEST_PREPARE,
    ROC_TEST_SETTLE,
    ROC_TEST_VERSION,
    ROC_TEST_WORK,
} EngineStubCall;

typedef struct {
    AskForHost ask;
    AskForHost (*_Nullable askCall)(RocBox state, RocList job, RocList handles);
    EventForHost event;
    HandlesForHost handles;
    InitForHost init;
    RocList keys;
    RocList (*_Nullable grantsCall)(void);
    PrepareForHost prepare;
    PrepareForHost (*_Nullable prepareCall)(RocList job, RocList handles);
    void (*_Nullable forgetCall)(RocBox held);
    uint32_t version;
    RocList work;
    RocList (*_Nullable workCall)(RocList job, RocList handles);
    // A collected answer calls eventCommands, and then handlesCall if it has
    // handles and eventCall if not. The node is the effect node, and the handler is
    // the request id, which must fit. `answerCall` takes any id instead. The settle
    // that follows returns the commands of all of them.
    // Optionally produce a response from this event before eventCall consumes the payload.
    void (*_Nullable eventCommands)(uint32_t node, uint32_t handler, RocList payload, RocList *_Nonnull out);
    void (*_Nullable eventCall)(uint32_t node, uint32_t handler, RocList payload);
    void (*_Nullable handlesCall)(uint32_t node, uint32_t handler, RocList record, RocList handles);
    void (*_Nullable answerCall)(uint64_t request, RocList record, RocList handles);
    void (*_Nullable dropCall)(RocBox state, RocList commands, RocList work);
} EngineStubResults;

// Stored results are borrowed. The test owns any memory they reference.
void roc_test_engine_set_results(EngineStubResults results);
void roc_test_engine_reset(void);
// From now on each event and each collected answer goes over this many readers.
// Like the engine's, the work record that ends a turn has the sum of all turns.
void roc_test_engine_readers(uint64_t each);

// Copy the first recorded calls into a caller-owned buffer.
size_t roc_test_engine_calls(EngineStubCall *_Nullable out, size_t capacity);

RocList roc_test_worker_internal_fault(RocList job, RocList handles);

// A job that waits in a hosted function until `roc_test_wake` names it. The
// last four bytes of its order are its index. It answers what the wait was
// allowed: 0, or 254 if its caller may not wait.
enum { ROC_TEST_WAITS = 500 };
RocList roc_test_waiting_job(RocList job, RocList handles);
PrepareForHost roc_test_waiting_preparation(RocList job, RocList handles);
// A preparation that answers an error at once.
PrepareForHost roc_test_failing_preparation(RocList job, RocList handles);
uint8_t roc_test_preparation_status(void);
// A job that never ends by itself, in the segment of Roc's own code.
RocList roc_test_endless_job(RocList job, RocList handles);
// Job 0 never ends. Any other waits for its event first, if `waits`, and then computes
// until `roc_test_computing_end`. `roc_test_computing_begun` counts those that compute.
RocList roc_test_computing_job(RocList job, RocList handles);
void roc_test_computing_begin(bool waits);
void roc_test_computing_end(void);
uint32_t roc_test_computing_begun(void);
// A preparation that crashes, never ends or gives a state, as the last four
// bytes of its input say, with memory for its state already taken.
enum { ROC_TEST_CRASHES, ROC_TEST_ENDLESS, ROC_TEST_PREPARES };
PrepareForHost roc_test_ending_preparation(RocList job, RocList handles);
// These compute in the middle of a preparation, and of the release of its state, until
// they have given way. Each allocates its bytes before that and one more after.
// The preparation keeps its input, and with ROC_TEST_ENDLESS it never ends. The job
// answers with what the state holds.
enum { ROC_TEST_PREPARE_BYTES = 1301, ROC_TEST_FORGET_BYTES = 1401 };
PrepareForHost roc_test_moving_preparation(RocList job, RocList handles);
void roc_test_moving_forget(RocBox held);
AskForHost roc_test_telling_job(RocBox state, RocList job, RocList handles);
// How many calls compute or have computed, how many have given way, how many of those
// went on on another thread, and a count that changes while one computes.
uint32_t roc_test_computing(void);
uint32_t roc_test_moves(void);
uint32_t roc_test_thread_changes(void);
uint64_t roc_test_turned(void);
// A job that answers with no files and one zero, and keeps its state.
AskForHost roc_test_keeping_job(RocBox state, RocList job, RocList handles);
// A job that sleeps as many times as its index says, for `ms` each time.
RocList roc_test_napping_job(RocList job, RocList handles);
// Sends the numbers below the last four bytes of its input, each as four bytes.
RocList roc_test_sending_job(RocList job, RocList handles);
// Reports three counts, 1 to 3 and then 4 to 6 and so on, of three times the last
// four bytes of its input, and sleeps after each three but the last as
// `roc_test_naps_begin` says.
RocList roc_test_reporting_job(RocList job, RocList handles);
// It reports in a preparation, or in a job of a stream, and answers the status.
PrepareForHost roc_test_reporting_preparation(RocList job, RocList handles);
RocList roc_test_misreporting_job(RocList job, RocList handles);
// The job of input 1 computes until roc_test_busy_ends(true). The others send.
RocList roc_test_busy_or_sending_job(RocList job, RocList handles);
void roc_test_busy_ends(bool ends);
void roc_test_naps_begin(uint64_t ms);
// Looks every 20 ms until roc_test_looks_find.
RocList roc_test_looking_job(RocList job, RocList handles);
void roc_test_looks_begin(void);
void roc_test_looks_find(void);
uint32_t roc_test_looks(void);
uint32_t roc_test_napped(void);
// A job, or a preparation, that reads as many bytes of its file as its index
// says. The job answers 1 when it got them. One without a file reads nothing
// and answers 0.
RocList roc_test_reading_job(RocList job, RocList handles);
PrepareForHost roc_test_reading_preparation(RocList job, RocList handles);
// It copies as many bytes into a new file, and answers 1 when that worked.
RocList roc_test_copying_job(RocList job, RocList handles);
void roc_test_waits_begin(void);
void roc_test_wake(uint32_t index);
// How many clock jobs a wake has let go on.
uint32_t roc_test_woken(void);
void roc_test_waits_end(void);
// A job that reads its clock, waits as `roc_test_waiting_job` does, sleeps
// one millisecond more than its index, reads again and draws four bytes in two
// draws. It answers both readings and the bytes.
RocList roc_test_clock_job(RocList job, RocList handles);
// It reads the clocks around a sleep of 5 ms and draws 16 bytes twice.
RocList roc_test_live_job(RocList job, RocList handles);
// What the running job's heap holds, which WorkerWaitTests defines.
uint64_t roc_test_job_blocks(void);
uint64_t roc_test_job_bytes(void);
// Writes to the address 8, which no program has.
void roc_test_bad_store(void);

#endif
