#ifndef ROC_NATIVE_MACOS_CRASH_H
#define ROC_NATIVE_MACOS_CRASH_H

#include <stdint.h>

// The report of a signal that ends the app (docs/architecture.adoc, "When a signal ends
// the app"). Every app links it, so it is an object of its own that needs nothing of
// the worker runtime.

// From now on, a signal that ends the process first names itself, its thread and
// the functions it was in on standard error. Call once, on the main thread,
// before another thread and before zl_start.
void crash_report_signals(void);

// The recording has written every row from before this time of the uptime clock,
// in nanoseconds. The report of a signal says how long ago that was.
void crash_recorded(uint64_t at);

#endif
