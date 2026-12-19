---
title: Run the host's unit tests under Thread Sanitizer and Address Sanitizer
area: tooling
kind: tooling
size: S
depends_on: ["Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, scripts/host_tests.roc, scripts/src/Build.roc, scripts/check_all.roc, host/tests/, docs/contributing.adoc, docs/conventions.adoc]
---

A data race or an out-of-bounds read in the host fails the check with the two stacks that met, in place of a leak or a crash that an app author reports months later. Today nothing looks for either. The host does raw-pointer work by hand: handle boxes laid out in a `posix_memalign` block (`host/Files.swift:76-82`), list and box headers read and written in the generated glue (`host/RocGlue.swift:40`), a reader that loads unaligned integers from a byte buffer (`host/Model.swift:7-46`). It also runs three kinds of thread besides the main one: worker threads, file jobs and the audio render callback. Issue #16 reports a lost update in the glue's `releaseBytes` when two threads release one list, found by a reader of the code and shown with a hand-written reproducer.

## Tool work

The `host-tests` stage builds the test program in three separate output directories (`build/host-tests/plain`, `build/host-tests/tsan`, `build/host-tests/asan`) so plain and sanitized objects/binaries never collide: adding `-sanitize=thread` to the second build and `-sanitize=address` to the third, and running each. A report from either is a failure: `TSAN_OPTIONS=halt_on_error=1` and `ASAN_OPTIONS=abort_on_error=1` force the program to stop immediately with a non-zero exit status on the first race or memory error, which the stage treats as failed. Child-process `fatal` checks (`Runner.swift`) continue to assert exit status `1` and the `roc-native-macos:` prefix on standard error, failing immediately if TSan/ASan diagnostics appear or if the process terminates via a signal instead of `exit(1)`.

Both runtimes come with the pinned Xcode's toolchain, so nothing is downloaded and the pin covers them. libFuzzer does not: `swiftc -sanitize=fuzzer` answers "unsupported option '-sanitize=fuzzer' for target 'arm64-apple-macosx26.0'" there, which is why the command-stream issue mutates inputs itself.

The sanitizers cover the test program only. An app is linked by Roc's linker against the stubs generated from `host/interfaces.json`, and a sanitizer's runtime library is toolchain material that cannot join that catalog, so no example runs its specs under one.

Tests that perform signal-handler `_longjmp` or raw stack switches (`SIGUSR1`/`SIGUSR2` preemption unwind tests, and `zio` coroutine stack-switch tests under ASan) are explicitly tagged and excluded from `-sanitize=thread` and `-sanitize=address` runs (running in the plain build instead), because TSan's shadow-stack / async-signal interceptor and ASan's fake-stack unwinding do not support async-signal `_longjmp` or custom coroutine stack switches. TSan stays focused on cooperative-tier, lock, atomic, and queue tests where its happens-before checks are sound and noise-free.

The tests this adds, in `host/tests/`:

- two threads each release one owner of a two-owner list made with the glue's `RocList.ownedBytes`, 100,000 times, and the count of freed allocations must be 100,000. Under Thread Sanitizer the unsynchronized decrement in `RocList.releaseBytes` (`host/RocGlue.swift:40-52`) fails on the first round. Fix this in `glue/SwiftGlue.roc` by emitting a `static inline bool roc_refcount_dec_is_last(intptr_t *_Nonnull rc)` helper in `host/roc_swift_abi.h` using `__atomic_load_n(rc, __ATOMIC_RELAXED)` (for the uniqueness/static-refcount fast check) and `__atomic_fetch_sub(rc, 1, __ATOMIC_ACQ_REL) == 1` (compiling directly to arm64/x86_64 atomic instructions with zero new external library symbols in `host/interfaces.json`, clean for both Swift's Clang importer and `zig translate-c`, avoiding `<stdatomic.h>` `_Atomic` parameter import issues, and TSan/arm64-sound) and calling it from `RocList.releaseBytes`, while preserving `host/Workers.swift:15-21`'s isolation rule that Roc instances never share Roc allocations across threads;
- a file job cancelled from the main thread while its queue runs it (`host/Files.swift:188`), verifying no data race on `FileJob`'s `os_unfair_lock` or `cancelled` state across 1,000 cancel/run races;
- once the worker pool can be driven by a test, jobs submitted, cancelled and answered across four worker threads with the pool's counters read on the main thread.

## Host work

Fix `RocList.releaseBytes` in `glue/SwiftGlue.roc` (and regenerate `host/roc_swift_abi.h` and `host/RocGlue.swift` via `blueprint run build -- glue`), plus any race or memory defect surfaced by running the existing host tests under TSan and ASan.

## Modelling

Quint: no new model. The pool test here is the threaded half of `models/worker_pool.qnt` from "Model the worker pool's placement, cancel and timeout in Quint": the model explores the pool's decisions on one thread, and Thread Sanitizer checks the real threads under them. Thread Sanitizer changes the schedule, so the capture this build records is one of those "Validate logs of real host runs against the Quint models" checks against the model.

roc-star: none. The fix for issue #16 is in `glue/SwiftGlue.roc`, a generator whose output the `glue` stage already compares byte for byte.

## Tests

The three tests above, run in the plain build and both sanitized builds (`build/host-tests/{plain,tsan,asan}`), plus `expect`s with `##` doc comments in `scripts/host_tests.roc` / `scripts/src/Build.roc` verifying `--sanitize none|thread|address` flag generation and invalid sanitizer rejection. Each needs only the test program.

## Documentation

Note: pre-M1 #16 sections in `docs/contributing.adoc` ("Testing the host" and "The check gate") move to `docs/checking.adoc` and `docs/conventions.adoc` in M1 #16 (`11-organise-the-manual.md`, governed by `plans/README.md`).

- `docs/contributing.adoc` (post-#16: `docs/checking.adoc`, "Testing the host"): document what each build finds, which signal-handler `_longjmp` and coroutine stack-switch tests are excluded from TSan/ASan runs and why, how to run one alone (`scripts/host_tests.roc -- --sanitize thread`), and how to read a race report.
- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`, "The check gate"): update `host-tests` to name the three builds.
- Release notes: "Lists released by the host on two threads are no longer leaked."

## Examples

None. No example changes.

## Decisions

- **Run plain, TSan, and ASan builds in `check`'s `host-tests` stage with explicit exclusions for stack-switch tests**: Build and run all three configurations inside `blueprint run check -- host-tests` (and CI), moving the sanitized builds to a separate CI job only if the total stage duration exceeds 2 minutes. Explicitly exclude `SIGUSR1`/`SIGUSR2` signal-handler `_longjmp`/stack-switch tests (and `zio` coroutine stack-switch tests under ASan) from `-sanitize=thread` and `-sanitize=address` runs so TSan stays focused on cooperative-tier, lock, and queue tests without false-positive unwind crashes.
- **Make `RocList.releaseBytes` atomic via GCC/Clang atomic builtins in `host/roc_swift_abi.h`**: Emit `static inline bool roc_refcount_dec_is_last(intptr_t *_Nonnull rc)` using `__atomic_load_n(rc, __ATOMIC_RELAXED)` and `__atomic_fetch_sub(rc, 1, __ATOMIC_ACQ_REL) == 1` instead of `<stdatomic.h>` `_Atomic` pointer parameters, keeping the header clean for Swift's Clang importer and `zig translate-c`, sound under TSan and arm64 memory ordering, and free of new external symbols in `host/interfaces.json`.

## Acceptance Criteria

- [ ] `scripts/host_tests.roc` builds and runs `build/host-tests/{plain,tsan,asan}` with `-sanitize=thread` (`TSAN_OPTIONS=halt_on_error=1`) and `-sanitize=address` (`ASAN_OPTIONS=abort_on_error=1`), supports `--sanitize none|thread|address` (rejecting unknown sanitizer names in one sentence), and explicitly excludes `SIGUSR1`/`SIGUSR2` signal-handler `_longjmp`/stack-switch tests (and `zio` coroutine stack-switch tests under ASan) from sanitized runs while keeping them in the plain run.
- [ ] `glue/SwiftGlue.roc` emits `static inline bool roc_refcount_dec_is_last(intptr_t *_Nonnull rc)` using `__atomic_load_n(rc, __ATOMIC_RELAXED)` and `__atomic_fetch_sub(rc, 1, __ATOMIC_ACQ_REL) == 1` in `host/roc_swift_abi.h` for `RocList.releaseBytes`, with `host/roc_swift_abi.h` and `host/RocGlue.swift` regenerated via `blueprint run build -- glue` and zero new symbols added to `host/interfaces.json`.
- [ ] `host/tests/` runs the 2-thread 100,000-release `RocList.ownedBytes` stress test, the concurrent `FileJob` cancel/run race test, and (once pool bookkeeping is testable) the 4-thread pool counter test across all three builds.
- [ ] `expect`s with `##` doc comments cover sanitizer argument planning; documentation (pre-#16 and post-#16 chapters) is updated; `blueprint run check -- glue`, `blueprint run check -- host-tests`, and `blueprint run check` pass.

## References

- https://github.com/lukewilliamboswell/roc-native-macos/issues/16
- `roc-native-windows/docs/contributing.adoc`, "Host crates" (the loom models of the worker queue, which play this part for the Rust host)
- https://developer.apple.com/documentation/xcode/diagnosing-memory-thread-and-crash-issues-early
