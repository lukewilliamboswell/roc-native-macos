#ifndef ROC_NATIVE_MACOS_ZL_H
#define ROC_NATIVE_MACOS_ZL_H

#include <stdint.h>

typedef struct zl_task zl_task;
typedef void (*zl_entry)(void *context);

// Starts the process-wide runtime from any thread. Returns 0 for invalid
// arguments, a concurrent or prior start, or an executor startup failure.
// Zero stack_bytes uses zio's default stack. An explicit size is committed
// in full, with a guard page.
uint8_t zl_start(uint32_t executors, uint64_t stack_bytes);

// Runs entry(context) on a coroutine, possibly before spawn returns.
// Submit from outside worker coroutines. A nested submission could park
// a caller with Swift frames, so it stops through zl_host_fatal. Runtime
// unavailability and allocation failures also take that path.
zl_task *zl_spawn(zl_entry entry, void *context);

// Releases a finished task's handle once, without parking the caller.
void zl_drop(zl_task *task);

// Returns the running coroutine's context, or NULL outside a host coroutine.
void *zl_current(void);

// Yields the running coroutine, which may resume on another executor thread.
void zl_yield(void);

#define ZL_STAT_YIELDS 0u
#define ZL_STAT_MIGRATIONS 1u
#define ZL_STAT_COMPLETED 2u

// Process-wide counts of returned yields, yields that resumed on a different
// thread, or tasks whose entry has returned. Unknown selectors return zero.
uint64_t zl_stat(uint32_t which);

// Defined by the host. Reports a fatal error and exits.
_Noreturn void zl_host_fatal(const char *message, uint64_t length);

#endif
