---
title: Give a job its clocks and random bytes, pinned in specs
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/JobInputHost.roc, platform/main.roc, host/Workers.swift, host/Spec.swift, host/Simulated.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/interfaces.json, tests/star/system, tests/star/host/JobInputHost.roc, tests/apps/workers, examples/mandelbrot, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

Once this lands a job can read the wall clock, measure elapsed time and
draw random bytes, which a protocol client, a retry loop or an id generator
needs. A spec gets the same values on every run. Today a job can only read
and build files: the platform binds seven hosted functions and all of them
act on handles (`platform/main.roc:39`), and the page's only clock and seed
are the boot facts (`host/Boot.swift:119`).

## Proposed API

```roc
System := [].{
	## An elapsed-time mark, in milliseconds since the app started. Marks
	## compare only within one run of the app.
	Mark :: U64.{
		is_eq : Mark, Mark -> Bool

		## `later.elapsed_ms_since(earlier)`.
		elapsed_ms_since : Mark, Mark -> Try(U64, [OutOfOrder])
	}

	## In a worker task, the wall clock in milliseconds since 1970.
	read_wall_clock! : () => Try(I64, [WrongContext])

	## In a worker task, a mark on the monotonic clock.
	mark_time! : () => Try(Mark, [WrongContext])

	## In a worker task, `count` fresh random bytes, at most 65,536.
	draw_random_bytes! : U64 => Try(List(U8), [TooLarge, WrongContext])
}

timed! : (() => a) => Try({ value : a, took_ms : U64 }, [WrongContext, OutOfOrder])
timed! = |work!| {
	start = System.mark_time!()?
	value = work!()
	took_ms = System.mark_time!()?.elapsed_ms_since(start)?
	Ok({ value, took_ms })
}
```

Windows calls these `now_ms!`, `monotonic_ms!` and `random_bytes!`
(`platform/System.roc`). They are renamed because an effect is named for
its act. Windows' errors also carry `Unavailable`, for a clock or generator
Windows could not read; `clock_gettime` and `arc4random_buf` do not fail,
so the tag is left out. The three answer at once and never wait. The page
and a preparation get `WrongContext`, because a preparation's state must
depend on its input alone.

## Host work

Three hosted functions in `platform/JobInputHost.roc`, a module only
`System.roc` imports: `roc_job_clock_now`, `roc_job_clock_monotonic` and
`roc_job_random_bytes`. Each takes integers and answers a byte list (a zero
byte and the value, or one code byte: 108 for too many bytes, 254 for
`WrongContext`), which fits the shapes SwiftGlue already generates
(`docs/architecture.adoc:1275`). They run inside the job's call and use the context check the waiting
issue adds. None of them waits, so they are Swift.

- The wall clock is `clock_gettime(CLOCK_REALTIME)`.
- A mark is `CLOCK_MONOTONIC` less its value when the host started.
  `clock_gettime(3)` documents that this clock keeps counting while the Mac
  sleeps, so a mark taken before the lid closed is still comparable. The
  host records the start value once, on the main thread, before any worker
  exists; the page's marks in "Answer clocks, regional settings and a
  machine identifier with `System`" use the same start.
- Random bytes are `arc4random_buf`, which `host/Boot.swift:123` already
  uses for the boot seed. A request above 65,536 answers 108 and draws
  nothing.

Catalog: nothing new. `_arc4random_buf` is there, and `_clock_gettime`
is among the symbols the runtime's issue adds.

In a spec nothing is read from the system:

- Both clocks read the spec's virtual clock (`SpecSteps.clock`,
  `host/Spec.swift:35`), which `(initial-time MS)` sets and
  `(advance-time MS)` moves. The clock is main-thread state, so the host
  publishes each new value to one atomic word that jobs read.
- Random bytes come from a fixed generator with its own state for each
  job. The first job the spec starts is job 1, in the order the page asked,
  and job `n` always draws the same bytes. The generator is SplitMix64
  seeded with `n`; the manual says plainly that a spec's bytes are not
  secret.
- `(live-effects)` reads the real clocks and the real generator. When
  "Fire due timers when a spec's clock advances, and run chosen effects
  live" lands, `(live-effects time)` covers a job's clocks, and this issue
  adds the kind `entropy` for its random bytes, as Windows has.

## Modelling

Quint. No model: the three functions read a value and return, and hold no
state that a second thread can change in between. The one shared word, the
spec's clock, is written by the main thread and read atomically.

roc-star. `tests/star/system/correctness.roc` checks `System.roc`'s pure
part over generated inputs:

- for any two `U64` values, `elapsed_ms_since` answers `OutOfOrder` exactly
  when later is less than earlier, and otherwise `earlier + elapsed ==
  later`;
- for any byte list, the three answer decoders either produce a value or
  stop with the contract message, and for a well-formed answer built by the
  test's mirror of the host layout they return the value that was encoded.

`tests/star/system/perf.roc` holds one `Bench.workload`: decoding a random
answer of `n` bytes for `n` from 64 to 65,536, `max_growth: Linear`. It
catches a decoder that copies the list once per byte.
`tests/star/host/JobInputHost.roc` is the stand-in hosted module.

## Tests

`tests/apps/workers` gains a task that answers a wall-clock reading, the
elapsed time across a 10 ms `sleep!`, and four random bytes. Specs:

- with `(initial-time 1000)` the reading is 1000, and after
  `(advance-time 500)` a second job reads 1500;
- two runs of the spec show the same four bytes, and job 2's differ from
  job 1's;
- the same task asked from a preparation shows `WrongContext`;
- a request for 65,537 bytes shows `TooLarge`.

## Documentation

- `docs/ui.adoc`, "Workers", "What a job may do" (reference): the three effects, the
  65,536-byte limit, and that a job which calls one is no longer a function
  of its input alone.
- `docs/specs.adoc`, "Effects" (reference): how a spec pins a job's clocks and
  bytes, the job numbering, and that pinned bytes are not secret.
- `docs/architecture-services.adoc`, "Workers", "Hosted effects" (explanation): the three
  functions. Their answer codes (108, 254) join the wire numbers chapter
  once "Record the platform's wire numbers in one chapter of the manual"
  has landed.
- Release notes: "A worker task can read the wall clock, mark elapsed time
  and draw random bytes with `System`."

## Examples

Mandelbrot (`examples/mandelbrot`) measures each band inside its job with
`mark_time!` and shows "drawn in 84 ms" in its status line, the figure a
person tuning the detail slider looks at. The `timed!` helper above is in
its source with a comment on why the mark is taken inside the job. No app
has a use for random bytes in a job, so they are covered by the task in
`tests/apps/workers` alone.

## Open questions

- Keep Windows' names for source parity? Recommendation: rename now, while
  no macOS app uses them, and raise the same rename on Windows.
- A `(job-inputs "tests/fixtures/x.inputs")` setup form, which pins a job's
  exact bytes and clock readings (roc-native-windows
  `docs/spec-runner.adoc`, "Pin a job's random bytes and clock"), is only
  needed to replay a recorded network exchange. Recommendation: add it with
  the connection fixtures, in the network area.

## References

- roc-native-windows `platform/System.roc`, `platform/JobInputHost.roc`,
  `host/src/effects/job_input.rs`; `docs/architecture.adoc`, "A job's
  clocks, random bytes and sleep"; `tests/star/host/JobInputHost.roc`.
- `clock_gettime(3)`:
  https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.3
- `arc4random_buf(3)`:
  https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/arc4random.3.html
