---
title: Give a job its clocks and random bytes, pinned in specs
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/JobInputHost.roc, platform/main.roc, host/workers/HostedSystem.swift (new), host/workers/WorkerContext.swift, host/driver/Spec.swift, host/driver/Simulated.swift, host/app/Boot.swift, host/roc_swift_abi.h, host/RocGlue.swift, host/bridging.h, host/zig/include/zl.h, host/interfaces.json, tests/star/system/, tests/star/host/JobInputHost.roc, tests/apps/workers/, examples/mandelbrot/, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

Once this lands a job can read the wall clock, measure elapsed time and
draw random bytes, which a protocol client, a retry loop or an id generator
needs. A spec gets the same values on every run. Today a job can only read
and build files: the platform binds seven hosted functions and all of them
act on handles (`platform/main.roc`), and the page's only clock and seed
are the boot facts (`host/app/Boot.swift`).

## Proposed API

```roc
System := [].{
	## An elapsed-time mark, in milliseconds since the app started. Marks
	## compare only within one run of the app.
	Mark :: U64.{
		is_eq : _
		to_hash : _
		is_lt : Mark, Mark -> Bool
		is_lte : Mark, Mark -> Bool
		is_gt : Mark, Mark -> Bool
		is_gte : Mark, Mark -> Bool
		to_inspect : Mark -> Str

		## `later.elapsed_ms_since(earlier)`.
		elapsed_ms_since : Mark, Mark -> Try(U64, [OutOfOrder])
	}

	## In a worker task, the wall clock in milliseconds since 1970.
	read_wall_clock! : () => Try(I64, [WrongContext])

	## In a worker task, a mark on the monotonic clock.
	mark_time! : () => Try(Mark, [WrongContext])

	## In a worker task, `count` fresh random bytes, at most 65,536 (`0` yields `[]`).
	draw_random_bytes! : U64 => Try(List(U8), [TooLarge, WrongContext])
}

## Time one effectful action in a worker task and return its result and duration.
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
its act (`gist1.md`). Windows' errors also carry `Unavailable`, for a
clock or generator Windows could not read; `clock_gettime` and
`arc4random_buf` do not fail, so the tag is left out. The three answer at
once and never wait. The page and a preparation get `WrongContext`,
because a preparation's state must depend on its input alone.

## Host work

Three hosted functions in `platform/JobInputHost.roc`, a module only
`System.roc` imports: `roc_job_clock_now`, `roc_job_clock_monotonic` and
`roc_job_random_bytes` (`roc_job_` prefix in `docs/wire-numbers.adoc`).
Each takes integers and answers a `List(U8)` (byte `0` and the value, or
one status byte: `108` for `TooLarge`, `254` for `WrongContext`), fitting
shapes `glue/SwiftGlue.roc` already generates. Each runs inside the job's
guarded call in `host/workers/HostedSystem.swift` and checks
`WorkerContext.job(...)` first, so calling `draw_random_bytes!(65_537)`
from the page or a preparation answers `WrongContext` (`254`) before
checking the `65_536` bound, while calling it from a task answers `TooLarge`
(`108`). Inside a task, `draw_random_bytes!(0)` returns `Ok([])`. None
of them waits, so they remain Swift.

- The wall clock is `clock_gettime(CLOCK_REALTIME)` (supporting signed
  `I64` milliseconds including pre-1970 values).
- A mark is `CLOCK_MONOTONIC` less its value when the host started.
  `clock_gettime(3)` documents that this clock keeps counting while the Mac
  sleeps, so a mark taken before the lid closed stays comparable (and
  `elapsed_ms_since` returns `OutOfOrder` if `later < earlier`). The host
  records the start value once in `host/app/Boot.swift`, on `@MainActor`,
  before any worker exists; the page's marks in "Answer clocks, regional
  settings and a machine identifier with `System`" use the same start.
- Random bytes are `arc4random_buf`, which `host/app/Boot.swift` already
  uses for the boot seed. A request above `65_536` answers `108` and
  draws nothing.

Catalog: nothing new. `_arc4random_buf` is there, and `_clock_gettime`
is among the symbols "Build the Zig worker runtime on zio into libhost.a"
adds.

In a spec nothing is read from the system:

- Both clocks read the spec's virtual clock (`SpecSteps.clock` in
  `host/driver/Spec.swift`), which `(initial-time MS)` sets and
  `(advance-time MS)` moves. `@MainActor` publishes each updated clock
  word through an atomic 64-bit load/store helper in `host/zig/include/zl.h`
  (adding no uncatalogued symbol) that worker jobs read cleanly across
  threads.
- Random bytes come from a deterministic SplitMix64 generator per job,
  seeded with the job's submission index `1, 2, ...` assigned in order on
  `@MainActor` at `submit` (never completion order), so concurrent
  scheduling cannot change a job's bytes. The manual states plainly that
  a spec's bytes are not secret.
- `(live-effects)` reads the real clocks and the real generator.
  `(live-effects time)` covers a job's clocks, and this issue adds the
  kind `entropy` for its random bytes (`cli/Spec.roc`, copied to
  `scripts/src/Spec.roc`), as Windows has.

## Modelling

Quint. No model: the three functions read a value and return, and hold no
state that a second thread can change in between. The one shared word, the
spec's clock, is written by the main thread and read atomically.

roc-star. `tests/star/system/correctness.roc` checks `System.roc`'s pure
part over generated inputs:

- for any two `U64` values, `elapsed_ms_since` answers `OutOfOrder` exactly
  when later is less than earlier, and otherwise `earlier + elapsed ==
  later`; `is_lt`, `is_lte`, `is_gt`, and `is_gte` agree with `U64`
  ordering and `elapsed_ms_since`; `to_inspect` formats a concise summary
  (such as `"System.Mark(125 ms)"`);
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

- `docs/services.adoc`, "Workers" > "What a job may do" (reference): the
  three effects, `Mark` (`is_eq`, `to_hash`, `is_lt`, `is_lte`, `is_gt`,
  `is_gte`, `to_inspect`, `elapsed_ms_since`), the `65_536`-byte limit (`0`
  allowed), and that a job calling one is no longer a function of its input
  alone.
- `docs/specs.adoc`, "Effects" (reference): how a spec pins a job's clocks
  and bytes, the submission-order job numbering, `(live-effects entropy)`,
  and that pinned bytes are not secret.
- `docs/architecture-services.adoc`, "Workers" > "Hosted effects"
  (explanation): `HostedSystem.swift` and the atomic spec clock.
- `docs/wire-numbers.adoc` (reference): `roc_job_` prefix and answer
  code `108` (`TooLarge`).
- Release notes: "A worker task can read the wall clock, mark elapsed time
  and draw random bytes with `System`."

## Examples

Mandelbrot (`examples/mandelbrot/`) measures each band inside its job with
`mark_time!` and shows "drawn in 84 ms" in its status line, the figure a
person tuning the detail slider looks at. The `timed!` helper above is in
its source with a comment on why the mark is taken inside the job. Random
bytes are covered by the task in `tests/apps/workers/`.

## Decisions

- **Use verb-named effects (`read_wall_clock!`, `mark_time!`, `draw_random_bytes!`)**:
  Follow the Roc Style Guide rule that effects are verbs ending in `!`,
  rather than keeping Windows' noun names (`now_ms!`, `monotonic_ms!`,
  `random_bytes!`), and raise the corresponding rename on Windows.
- **Defer `(job-inputs ...)` fixture files to the network area**: Keep
  `(job-inputs "tests/fixtures/x.inputs")` out of this issue and add it
  alongside TCP replay fixtures where per-job byte recordings are needed.

## Performance

- **What can grow:** Clock reads and random draws in one job, and bytes drawn (up to 65,536). The cost of one read must not depend on the number of jobs.
- **Record:** The clock and random specs of `tests/apps/workers`, a capture of Mandelbrot, the roc-star suite `tests/star/system/perf.roc` (decoding, linear), and a scenario in `bench/app` whose job makes 100, 1,000 and 10,000 reads.
- **Expected cost:** Each read is one hosted call on the job's thread: at most one small list, no park, no hop to the main thread and no page work. A draw of `n` bytes is one list of `n` bytes. Nothing runs while no job asks.
- **Look for:** A mark taken for each row of a band where one pair for each band answers the question. Random bytes drawn one at a time. An answer copied once more while it is decoded.
- **Queries:** `growth`, `workers` (`alloc_calls`, `alloc_bytes`, `run_ms`), `allocations` and `compare`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `System.Mark` (with derived `is_eq : _`, `to_hash : _`, `is_lt`/`is_lte`/`is_gt`/`is_gte`, `to_inspect`, `elapsed_ms_since`), `read_wall_clock!`, `mark_time!`, and `draw_random_bytes!` are implemented across `platform/System.roc`, `platform/JobInputHost.roc`, and `host/workers/HostedSystem.swift` (glue regenerated via `blueprint run build -- glue`).
- [ ] Calling any of the three from the page or `prepare!` returns `WrongContext` (`254`); `draw_random_bytes!(0)` returns `Ok([])` and `> 65_536` returns `Err(TooLarge)` (`108`); `elapsed_ms_since` returns `Err(OutOfOrder)` when `later < earlier`.
- [ ] Specs pin virtual clocks atomically across threads (`(initial-time ...)`, `(advance-time ...)`) and deterministically seed SplitMix64 by submission order, while `(live-effects entropy)` selects real `arc4random_buf` (`cli/Spec.roc` copied to `scripts/src/Spec.roc`).
- [ ] `tests/star/system/{correctness,perf}.roc` (`max_growth: Linear`), `System.roc` `expect`s, `tests/apps/workers/` specs, and `examples/mandelbrot/` (`timed!`) pass; `docs/` updates, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/System.roc`, `platform/JobInputHost.roc`,
  `host/src/effects/job_input.rs`; `docs/architecture.adoc`, "A job's
  clocks, random bytes and sleep"; `tests/star/host/JobInputHost.roc`.
- `clock_gettime(3)`:
  https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.3
- `arc4random_buf(3)`:
  https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/arc4random.3.html
