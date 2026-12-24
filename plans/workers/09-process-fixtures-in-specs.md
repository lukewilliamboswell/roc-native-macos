---
title: Simulate programs in a spec with process fixtures
area: workers
kind: tooling
size: M
depends_on: ["Run other programs from a worker task with `Cmd`", "Let a worker job wait without holding a pool slot", "Fire due timers when a spec's clock advances, and run chosen effects live", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Fixture.roc (new), cli/Spec.roc, cli/SpecRun.roc, cli/MacOS.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, host/driver/Spec.swift, host/driver/Simulated.swift, host/workers/HostedCmd.swift, host/workers/WorkPool.swift, host/zig/src/wait.zig, models/worker_pool.qnt, models/cmd_process.qnt, host/tests/WorkerPoolModelTests.swift, host/tests/CmdProcessModelTests.swift, tests/star/fixture/ (new), tests/apps/cmd/, examples/checksum/, docs/test.adoc, docs/specs.adoc, docs/tool.adoc, docs/conventions.adoc]
---

Once this lands an app that runs programs can be tested in the gate
without running any. A spec names a fixture file for a program, and the
fixture says what the program prints, when, and how it ends. Today a spec
holds only HTTP requests, timers and intervals (`host/driver/Simulated.swift`),
and after "Run other programs from a worker task with `Cmd`" a simulated
`Cmd` call can only answer `Unavailable(NoFixture)`.

## Proposed API

A setup form, a fixture file and a recorder. The fixture format is
Windows' (`docs/spec-runner.adoc`, "Write a process fixture"), unchanged
but for `exit`:

```scheme
(test "ping shows each reply"
  (setup
    (process-fixture "/sbin/ping" "tests/fixtures/ping.process"))
  (steps
    (fill (text-field "Host") "example.org")
    (click (button "Start"))
    (await-work)
    (expect-visible (text "64 bytes from 93.184.215.14: icmp_seq=0 ttl=56 time=11.2 ms"))
    (advance-time 1000)
    (await-work)
    (expect-visible (text "icmp_seq=1"))))
```

```text
roc-spec-io 1 process

process
arg text "-c"
arg text "5"
arg text "--"
arg text "example.org"
stdout text "64 bytes from 93.184.215.14: icmp_seq=0 ttl=56 time=11.2 ms\n"
wait 1000
stdout text "64 bytes from 93.184.215.14: icmp_seq=1 ttl=56 time=10.9 ms\n"
exit 0

process
start not-found
```

The spec above is one of `tests/apps/cmd`'s. Each `process` block serves the next start of that program, in order.
`arg text`, `arg asset` and `arg file` must match what the app passes;
`no-args` requires none; with neither, any arguments pass. `stdout` and
`stderr` write output. `wait MS` pauses the child on the spec's clock.
`stdin text` is input the child expects, compared byte for byte, and
`stdin-closed` waits for `close_input!`. `exit N` ends with `Exited(N)` and
`signal N` with `Signalled(N)`, which is the one addition to Windows'
format; with neither, the child runs until it is killed. `start` is
`not-found`, `not-executable`, `too-many` or `unavailable CODE`.

`roc macos.roc record-fixtures tests/specs/ping.scm` runs the spec with the
named programs started for real and writes what they did to the fixture
files, if the whole spec passes. Times between output are not recorded;
`wait` lines are added by hand.

## Host work

The tool parses fixtures. `cli/Fixture.roc` is a pure parser and printer
for the format:

```roc
Fixture := [].{
	StartOutcome : [Run, NotFound, NotExecutable, TooMany, Unavailable(I32)]
	ArgExpectation : [Text(Str), Asset(Str), File(Str)]
	Step : [
		Stdout(List(U8)),
		Stderr(List(U8)),
		Wait(U64),
		Stdin(List(U8)),
		StdinClosed,
		Exit(U8),
		Signal(U8),
	]
	Block : {
		args : [AnyArgs, NoArgs, ExactArgs(List(ArgExpectation))],
		start : StartOutcome,
		steps : List(Step),
	}
	ParseError : [
		BadHeader({ line : U64, raw : Str }),
		UnknownDirective({ line : U64, directive : Str }),
		StepAfterTerminal({ line : U64 }),
		InvalidNumber({ line : U64, raw : Str }),
		BadQuotedString({ line : U64 }),
	]

	parse : Str -> Try(List(Block), ParseError)
	print : List(Block) -> Str
}
```

`cli/Spec.roc` reads `(process-fixture PROGRAM FILE)` in `(setup ...)`,
parses the file (rejecting invalid headers, unknown directives, steps
after `exit` or `signal`, or invalid numbers with one-sentence errors in
`MacOS.explain`), and passes its blocks to the host as setup lines, the
way every other spec line already reaches it (`host/driver/Spec.swift`).
`cli/Spec.roc` and `cli/SpecRun.roc` are copied byte-identically to
`scripts/src/Spec.roc` and `scripts/src/SpecRun.roc`. The host therefore
has no second parser, and `macos.roc test --check` validates fixture files
on any OS.

The host plays them (`host/driver/Simulated.swift`, `host/workers/HostedCmd.swift`).
Under `ROC_SPEC`, `Cmd`'s start path runs every real check first and in
the real order: context, grant, argument rules, caps. Then, where it
would call `posix_spawn`, it takes the next block for the resolved
program. An empty fixture (`0` blocks) or exhausted fixture answers
`Unavailable(FixtureExhausted)`. The simulated child is a `Process`
resource of kind `83` (`cmd_pty`), whose pipes are in-memory buffers
with the same `1 MiB` bound and `stderr` rule, so stalls happen as in
live runs. A program with no fixture answers `Unavailable(NoFixture)`.
`Cmd.Cause` gains `FixtureExhausted` and `FixtureMismatch` (matching
`Tcp.Cause`), each printed in one sentence on spec failure. A `stdin`
mismatch fails the spec showing expected vs actual bytes. A stop,
`kill!`, or drop ends a simulated child with `Signalled(9)`.

Virtual time in a job (`host/zig/src/wait.zig`, `host/workers/WorkPool.swift`).
`wait MS` (`wait 0` wakes immediately on next poll) makes the next read
wait until the spec's clock has passed that point. The runtime's waits
gain a case for it: under a spec, a deadline is a point on the virtual
clock kept by `@MainActor` in due-order, and `(advance-time MS)` (`0`
or positive) calls `zl_event_set` on every job whose point has passed.
`System.sleep!` uses the same virtual clock, so a sleeping job no longer
takes real wall time in a spec. `(await-work)` returns when every job
still running is parked on the virtual clock or on something only a stop
or input ends, so the next step can advance the clock.
`(live-effects time)` and `(demo ...)` run waits in real time.

Recording. `record-fixtures` adds a setup line `(record PROGRAM ...)` to
the spec handed to the host, so no environment variable is new. Only the
programs the spec names start for real; any other stays simulated. The
host records each start's arguments, the input the job wrote, each
stream's output as read, and its exit, and `cli/MacOS.roc` writes the
fixture files atomically only if the whole spec passed (reporting write
errors via `MacOS.explain`).

No thread is new and no symbol joins `host/interfaces.json`.

## Modelling

Quint. Two models grow, both validated from captures.

`models/worker_pool.qnt` gains the virtual clock: state `clock` and each
waiting job's `due` point; actions `advanceTime` and `awaitWork`.
Invariants: `invAwaitWorkSettled` (when `awaitWork` returns, no job can
take a step without `advanceTime`, a stop or input), `invDueWaitsWake`
(after `advanceTime`, every job whose point has passed has its event
pending), `invVirtualWaitFiresOnce`, and `invNoRealDeadlineInSpec`.
Witness runs: `advancePastTwoWaitsWakesBothInOrderTest`,
`awaitWorkReturnsWhileChildWaitsForInputTest`,
`advanceRacesJobRegisteringItsWaitTest`. `Observe.transition` records
`advanceTime` and `awaitWork` on `@MainActor`, and each wake it posts is
delivered as the job's `resume` on an executor; `scripts/src/Trace.roc`
validates `ROC_HOST_OBSERVE=lossless` captures from the specs below.

`models/cmd_process.qnt` gains a scripted child, whose `envChildWrites`,
`envChildExits` and `envChildClosesStream` are taken from a script in
order, and
checks the model's existing invariants hold for it. One new invariant,
`invFixtureAskedLast`: a start that the context, the grant or an argument
rule refuses never consumes a block.

Host test. `host/tests/CmdProcessModelTests.swift` runs its witness runs a
second time against the fixture player, and
`host/tests/WorkerPoolModelTests.swift` adds the three virtual-clock runs.

roc-star. `tests/star/fixture/correctness.roc` over `cli/Fixture.roc`:

- for any generated fixture (blocks, arguments and output of any bytes,
  quotes and newlines included), `parse(print(fixture)) == Ok(fixture)`;
- for any bytes at all, `parse` answers a fixture or an error that names a
  line, and never crashes;
- a block's lines after `exit` or `signal` are an error.

`tests/star/fixture/perf.roc`: parsing a fixture of `n` blocks and one of
`n` output lines, `n` from 64 to 16,384, both `max_growth: Linear`.

## Tests

`tests/apps/cmd` gains a spec for each fixture feature, none of which
starts a program: output then exit; `signal 15`; `start not-found`; an
argument mismatch (the spec fails with the argument's index); expected
`stdin` and `stdin-closed`; a `wait` crossed by `(advance-time)`; a child
with more than 1 MiB of `stderr` and a task that reads only stdout, which
the spec ends with a cancel; and the grant refused before the fixture is
asked. The `tool` stage's expects cover `(process-fixture …)` parsing and a
missing file's one-sentence failure through `MacOS.explain`.

## Documentation

- `docs/test.adoc` (how-to): a new subsection "Simulate programs":
  the setup form, the fixture format line by line, how `wait` and
  `(advance-time)` work together, what `(await-work)` waits for, and
  `record-fixtures`. `docs/specs.adoc`, "Effects" changes its sentence on
  worker jobs: a job's sleep and a fixture's `wait` follow the spec's
  clock.
- `docs/tool.adoc`, the command table (reference): `record-fixtures`.
- `docs/conventions.adoc` (reference): `cli/Fixture.roc` among the tool's
  modules, and that `scripts/src/{Spec,SpecRun}.roc` stay byte-identical
  copies of `cli/{Spec,SpecRun}.roc`.
- Release notes: "Specs simulate programs with `(process-fixture ...)`. A
  job's `System.sleep!` now follows the spec's clock."

## Examples

Checksum (`examples/checksum/`): its Check Signature screen gets its
specs from this. One recorded fixture is `codesign` accepting a signed
app and another is `spctl` rejecting an unsigned one, so both outcomes
are tested with the programs' real words and nothing is run. The
fixtures sit in the app's `tests/fixtures/` with a comment line saying
how `record-fixtures` refreshes them.

## Decisions

- **Keep the `roc-spec-io 1 process` header**: Share the header format
  with Windows so process fixtures port cleanly, while rejecting
  platform-specific directives (`signal N` and `start not-executable` vs
  Windows-only lines) with a clear `ParseError` naming the line number.

## Performance

- **What can grow:** Fixture blocks, bytes of scripted output and jobs waiting on the virtual clock. This runs only in specs and in the tool, so a shipped app's work does not change.
- **Record:** The fixture specs of `tests/apps/cmd`, Checksum's, and the roc-star suite `tests/star/fixture/perf.roc` (parsing, linear). There is no stress scenario for an app, because no app runs this.
- **Expected cost:** Parsing is linear in the file. `(advance-time)` costs the jobs that fall due, and `(await-work)` returns on an event. No spec sleeps in real time. The pull request says what the new specs add to a smoke run.
- **Look for:** `(await-work)` polling until the jobs settle. The player copying the rest of a script at each step. A `wait` that still takes wall time.
- **Queries:** `spec_steps`, `workers` (`run_ms` of the simulated jobs) and `compare` for the existing Cmd specs.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `cli/Fixture.roc` parses and prints `roc-spec-io 1 process` fixtures (rejecting bad headers, unknown directives, steps after `exit`/`signal`, and invalid numbers with `ParseError`); `cli/Spec.roc` / `cli/SpecRun.roc` parse `(process-fixture ...)` and are copied byte-identically to `scripts/src/{Spec,SpecRun}.roc`.
- [ ] `host/driver/Simulated.swift`, `host/workers/HostedCmd.swift`, and `host/zig/src/wait.zig` enforce context/grant/arg/cap checks before consuming fixture blocks, report `FixtureExhausted` / `FixtureMismatch`, enforce `1 MiB` pipe bounds, and drive `wait MS` and `System.sleep!` on the spec virtual clock via `(advance-time)` and `(await-work)`.
- [ ] `macos.roc record-fixtures` writes recorded fixture files atomically only when the full spec passes, failing in one sentence via `MacOS.explain` on errors.
- [ ] `models/worker_pool.qnt` (virtual clock invariants/witnesses) and `models/cmd_process.qnt` (`invFixtureAskedLast`) pass `quint test` and `quint run --mbt`; `CmdProcessModelTests.swift` and `WorkerPoolModelTests.swift` pass in plain/ASan/TSan builds; `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures.
- [ ] `tests/star/fixture/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/cmd/` specs, `examples/checksum/` Check Signature fixture specs, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `docs/spec-runner.adoc`, "Simulate connections and
  processes", "Write a process fixture", "Record a fixture";
  `host/crates/host-spec-io`; `tests/cmd-app`.
- "Fire due timers when a spec's clock advances, and run chosen effects
  live" (the `tooling` area), for `(live-effects time)`.
