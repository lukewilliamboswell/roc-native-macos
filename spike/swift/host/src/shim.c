// Stage B's C parts: the guarded calls (a function that returns twice
// cannot be called from Zig or Swift), and a thread-local read the way
// optimized C reads one.
#include <pthread.h>
#include <setjmp.h>
#include <stdbool.h>
#include <stdint.h>

uint64_t swift_hazard(uint64_t which, uint64_t role);
uint64_t roc_job(uint64_t kind, uint64_t arg);
uint64_t host_sleep(uint64_t ms);

// The jump point below the Swift frames: an unwind skips them.
__attribute__((noinline)) bool hz_guarded_swift(jmp_buf *jump, uint64_t *out, uint64_t which, uint64_t role) {
    if (_setjmp(*jump) != 0) return false;
    *out = swift_hazard(which, role);
    return true;
}

// A jump point above the Swift frames, as the real host has it: Swift
// calls this, and an unwind from inside Roc lands here, in C, with the
// Swift frames above it untouched.
__attribute__((noinline)) bool hz_guarded_roc(jmp_buf *jump, uint64_t *out, uint64_t kind, uint64_t arg) {
    if (_setjmp(*jump) != 0) return false;
    *out = roc_job(kind, arg);
    return true;
}

_Noreturn void hz_unwind(jmp_buf *jump) { _longjmp(*jump, 1); }

uint64_t hz_tid(void) {
    uint64_t tid = 0;
    pthread_threadid_np(NULL, &tid);
    return tid;
}

// A C thread-local held across a park: 1 when the address read before the
// park is still this thread's after it. The compiler may keep the address
// it computed before the call, since in C a function never changes thread.
static __thread uint64_t hz_local;
__attribute__((noinline)) uint64_t hz_tls_across_park(uint64_t tries) {
    uint64_t *before = &hz_local;
    *before = hz_tid();
    uint64_t moved = 0;
    for (uint64_t i = 0; i < tries && !moved; i++) moved = host_sleep(0);
    uint64_t *after = &hz_local;
    // Bit 0: the park moved the job. Bit 1: the address the compiler uses
    // after the park is the one from before it. Bit 2: the value read
    // through it names the thread the job is on now.
    return moved | ((uint64_t)(before == after) << 1) | ((uint64_t)(*after == hz_tid()) << 2);
}

// A frame larger than a page, so the compiler probes the stack on entry
// (___chkstk_darwin), on a coroutine stack that has 256 KiB committed.
__attribute__((noinline)) uint64_t hz_big_frame(void) {
    volatile char buf[2 << 20];
    buf[0] = 1;
    buf[sizeof buf - 1] = 2;
    uint64_t moved = host_sleep(1);
    return (uint64_t)buf[0] + (uint64_t)buf[sizeof buf - 1] + (moved << 8);
}
