---
title: Run the host's unit tests under Thread Sanitizer and Address Sanitizer
area: tooling
kind: tooling
size: S
depends_on: ["Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [scripts/host_tests.roc, scripts/check_all.roc, host/tests/, docs/contributing.adoc, docs/conventions.adoc]
---

A data race or an out-of-bounds read in the host fails the check with the two stacks that met, in place of a leak or a crash that an app author reports months later. Today nothing looks for either. The host does raw-pointer work by hand: handle boxes laid out in a `posix_memalign` block (`host/Files.swift:76-82`), list and box headers read and written in the generated glue (`host/RocGlue.swift:40`), a reader that loads unaligned integers from a byte buffer (`host/Model.swift:7-46`). It also runs three kinds of thread besides the main one: worker threads, file jobs and the audio render callback. Issue #16 reports a lost update in the glue's `releaseBytes` when two threads release one list, found by a reader of the code and shown with a hand-written reproducer.

## Tool work

The host-tests stage builds the test program twice more, adding `-sanitize=thread` to one build and `-sanitize=address` to the other, and runs each. A report from either is a failure: `TSAN_OPTIONS=halt_on_error=1` and `ASAN_OPTIONS=abort_on_error=1` make the program stop with a non-zero status, which the stage already treats as failed.

Both runtimes come with the pinned Xcode's toolchain, so nothing is downloaded and the pin covers them. libFuzzer does not: `swiftc -sanitize=fuzzer` answers "unsupported option '-sanitize=fuzzer' for target 'arm64-apple-macosx26.0'" there, which is why the command-stream issue mutates inputs itself.

The sanitizers cover the test program only. An app is linked by Roc's linker against the stubs generated from `host/interfaces.json`, and a sanitizer's runtime library is toolchain material that cannot join that catalog, so no example runs its specs under one.

The tests this adds, in `host/tests/`:

- two threads each release one owner of a two-owner list made with the glue's `RocList.ownedBytes`, 100,000 times, and the count of freed allocations must be 100,000. Under Thread Sanitizer the unsynchronized decrement is reported on the first round. This is issue #16's reproducer as a test; the fix is in `glue/SwiftGlue.roc`, and the host's rule that no Roc value is reachable from two threads (`host/Workers.swift:15-21`) decides whether the glue must be atomic or the test must assert the rule.
- a file job cancelled from the main thread while its queue runs it (`host/Files.swift:188`);
- once the worker pool can be driven by a test, jobs submitted, cancelled and answered across four worker threads with the pool's counters read on the main thread.

## Host work

None beyond the fixes the reports ask for.

## Modelling

Quint: no new model. The pool test here is the threaded half of `models/worker_pool.qnt` from "Model the worker pool's placement, cancel and timeout in Quint": the model explores the pool's decisions on one thread, and Thread Sanitizer checks the real threads under them. Thread Sanitizer changes the schedule, so the capture this build records is one of those "Validate logs of real host runs against the Quint models" checks against the model.

roc-star: none. The fix for issue #16 is in `glue/SwiftGlue.roc`, a generator whose output the `glue` stage already compares byte for byte.

## Tests

The three tests above, run in the plain build and both sanitized builds. Each needs only the test program.

## Documentation

- `docs/contributing.adoc`, "Testing the host" (how-to): what each build finds, how to run one alone (`scripts/host_tests.roc -- --sanitize thread`), and how to read a race report. `docs/conventions.adoc`, "The check gate": the stage's three builds.
- Release notes: a line only if the glue changes: "Lists released by the host on two threads are no longer leaked."

## Examples

None. No example changes.

## Open questions

- Whether all three builds run in `check` or the sanitized two run only in CI. Three `-Onone` compiles of the host have not been timed. I'd put all three in `check` and move the sanitized builds to a CI job only if the stage passes two minutes.

## References

- https://github.com/lukewilliamboswell/roc-native-macos/issues/16
- `roc-native-windows/docs/contributing.adoc`, "Host crates" (the loom models of the worker queue, which play this part for the Rust host)
- https://developer.apple.com/documentation/xcode/diagnosing-memory-thread-and-crash-issues-early
