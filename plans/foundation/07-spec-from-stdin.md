---
title: Run a spec from standard input, with its output and exit code as the verdict
area: foundation
kind: tooling
size: M
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [host/Spec.swift, host/Boot.swift, host/Assets.swift, host/interfaces.json, cli/Spec.roc, cli/SpecRun.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, scripts/release.roc, docs/test.adoc, docs/specs.adoc, docs/tool.adoc, docs/architecture.adoc, docs/checking.adoc]
---

An example built with plain `roc build` can run one of its specs with no tool beside it: `example --spec .. < steps` performs the steps, prints what it observed, and exits 0 when every step ran. That is the only form roc-automation's shared nightly runner can run. It builds an app, starts the executable with a case's `args` and `stdin`, and compares standard output, standard error and the exit code byte for byte (`roc-automation/scripts/src/Examples.roc`, the case loop). Today the steps reach the app only in the `ROC_SPEC` variable (`host/Spec.swift:9`), which the tool sets for each run (`cli/SpecRun.roc:49`), and the runner's environment is one list for the whole workflow. The app also ends through `NSApp.terminate` whether a step failed or not (`host/Spec.swift:125`, `:152-157`), so its exit code says nothing.

"Publish the examples archive as a suite the shared nightly runner accepts" uses this to write the suite.

## Proposed API

```sh
# what `macos.roc test` runs for each spec, from the app's directory
.macos/counter --spec . < steps

# what a suite case runs, from examples/counter/src/
example-7 --spec .. < steps
```

| | Today | Proposed |
|---|---|---|
| Steps | `ROC_SPEC` in the environment | Standard input, read to its end. `ROC_SPEC` is removed. |
| The app's directory | The directory the tool starts the program in | `--spec DIR`. The host changes to `DIR` before it reads an asset or a fixture. |
| Time zone | The tool sets `TZ=UTC` (`cli/SpecRun.roc:50`) | The host sets UTC itself in a spec run. |
| The app's path in a dump | The tool rewrites it to `<app>`, and the window's size to `_` (`cli/SpecRun.roc:95-105`) | The host prints `<app>` and `_`. |
| Exit code | 0 always | 0 after `@done`, 1 after `@k fail`. A skip (`@k skip WHY`, then `@done`) exits 0. |

This adds one argument to an app's program and removes one variable, so a spec still reaches the host through one door. The tool gains no flag: `macos.roc test` passes `--spec .` itself.

One pure function says which part of a spec gives the same output on any Mac:

```roc
## The steps of a spec whose observations are the same on every Mac and
## for every correct build: each action, and each expectation the judge
## compares for equality. A spec that can skip on some Macs is refused.
portable : Parsed -> Try(Parsed, [Unportable(Str)])
```

`Spec.lower(Spec.portable(parsed)?)` is a suite case's `stdin`, and `Spec.judge` accepts a `portable` spec like any other.

## Host work

Everything here runs on the AppKit main thread, before the page mounts or inside the spec run loop that already runs there.

1. Arguments. The host reads no arguments today: nothing under `host/` uses `CommandLine`. `--spec DIR` is the only one it learns. Any other argument is a fatal error in one sentence.
2. Standard input. With `--spec`, the host reads standard input to its end before the app starts and parses it as it parses `ROC_SPEC` now (`host/Spec.swift:36-45`). `driven` (`host/Spec.swift:10`) becomes "started with `--spec`". Nine specs of the 0.0.3 archive, Counter's three and the six of `workers`, which Mandelbrot replaces, lower to 1.6 KB together, so a 1 MB limit with a clear error is ample.
3. The app's directory. The shared runner starts a case in the directory of the app's `main.roc`, which is `examples/<name>/src/`, and writes the executable outside the suite as `example-N` (`Examples.roc`, `executable` and the case's `cwd`). A bare program looks for `assets/` beside itself and then in the current directory (`host/Assets.swift:27-32`), and neither is right there. Eighteen archived specs also name fixtures as `tests/fixtures/…`, relative to the app's directory. Changing to `DIR` first makes both resolve, and `scripts/release.roc:412` no longer needs `ROC_ASSETS` for a bare program.
4. Time zone. `setenv` is not in `host/interfaces.json` today. If the host needs it to set UTC, it joins the catalog in a reviewed edit that names libSystem; setting Foundation's default time zone needs no new symbol and is enough if every date the host formats goes through Foundation.
5. Output. `emit` (`host/Spec.swift:85`) writes the app's directory as `<app>`, and a dump that shows it writes its window size as `_`. Nothing a spec prints may come from the program's name or location: the window's title is the process name (`host/App.swift:29`), which is `example-N` under the runner.
6. Exit code. The three places that end a run (`host/Spec.swift:125`, `:144`, `:157`) pass 0 or 1.

In the tool, `SpecRun.run!` passes the steps with `.stdin(Bytes(...))` and `--spec .` in place of the two variables. basic-cli 0.28.1, which the tool already names, has `Bytes` as a standard-input mode. `SpecRun.portable` goes, since the host now prints portable text. `scripts/src/Spec.roc` and `scripts/src/SpecRun.roc` are copied from `cli/` as the rule requires.

### What `portable` keeps

A fact is kept when `Spec.judge` compares it for equality. A step is dropped when the judge compares what it observes against a bound or a tolerance, because that number belongs to one compiler and one build mode. Counter's archived spec says so itself: "TODO(slow-lambda-sets): 7 once the tool builds with --opt=speed again" beside `(expect-allocations-at-most 22)`.

- Dropped for certain: every step that lowers to `metrics`, whose record holds the work counters and four heap counts in one block (`host/Simulated.swift:159-165`). The table of bounded fields in `cli/Spec.roc:431-449` names the rest: frame pacing, history bounds and the like.
- Refused with `Unportable`: a spec whose setup can make the host skip. `(renderer metal)` prints `@k skip no Metal device` on a Mac without one (`host/Drawing.swift:1429-1430`), and the audio timing steps skip unless `ROC_AV_TIMING` is 1 (`host/AudioScript.swift:34-35`). Thirteen of the 63 specs in the 0.0.3 archive set `(renderer metal)`.
- Kept: finds, dumps, visibility, text, checked and disabled states, pending effects and requests. Counter's increment spec prints 25 lines, all of this kind.

I verified the kept kinds on those two apps' output only. The full list is settled by the release workflow, which records on `macos-15` and replays on `macos-15-intel` before anything is published.

## Modelling

Quint: none. The spec run loop keeps its states (next step, wait, done, failed, skipped), and every transition of it is on the main thread. This issue changes where the steps come from and what the process returns.

roc-star: `Spec.portable` joins the spec family that "Check pure Roc with roc-star correctness and performance suites" sets up, in `tests/star/spec/correctness.roc`:

- `portable` applied twice equals `portable` applied once.
- The actions of `portable(p)` are the actions of `p`, in order.
- `lower(portable(p))` holds no `metrics` line and no setup that can skip.
- Any run that `judge(p, run)` passes, `judge(portable(p), run)` passes too.

The examples are the specs of the nine apps. `tests/star/spec/perf.roc` gives `Spec.lower` a workload over specs of 10 to 10,000 steps with `max_growth: Linear`, since a spec is now piped on every run.

## Tests

- `cli/Spec.roc` and `cli/SpecRun.roc` `expect`s for `portable` and for the arguments `SpecRun.run!` builds.
- Every app's specs run through the new door in the gate's `examples` stage, and every fixture's in the `fixtures` stage, so all of them pass with steps on standard input before this merges.
- Two host cases in the `tool` stage: a spec whose step cannot be taken exits 1 with `@k fail` on standard output, and the same spec run from `src/` with `--spec ..` prints the same bytes as from the app's directory with `--spec .`.
- One manual check with Roc 0.1.0: `roc build examples/counter/src/main.roc --opt=dev`, then run a spec from `examples/counter/src/`. On 19 December Counter and `workers` from the 0.0.3 archive built that way in 2 to 3 seconds and passed their nine specs under the tool's judge.

## Documentation

- `docs/test.adoc` (today "Test an app", `docs/apps.adoc:553`): a how-to, "Run one spec without the tool", whose commands are the two in the Proposed API section, run on Counter because the gate runs them there. The meaning of `<app>` and `_` in a dump is reference and goes in `docs/specs.adoc`, "Dumps" (`docs/apps.adoc:615` today); the exit codes and the `--spec` argument go in "The spec protocol" there (today "Under the hood", `docs/apps.adoc:1033`). The how-to links to both.
- `docs/tool.adoc`, "Environment variables" (`docs/apps.adoc:1042` today), reference: `ROC_SPEC` leaves the list.
- `docs/architecture.adoc`, "The spec runner", explanation: the steps arrive on standard input, and the host makes the output portable, which the tool did before.
- `docs/checking.adoc`, "Specs" (`docs/contributing.adoc:331` today), explanation: what `Spec.portable` keeps, drops and refuses, and why.

Release note: "A program runs a spec with `--spec DIR` and the steps on standard input. `ROC_SPEC` is gone, and a failed step exits 1."

## Examples

Home: all nine apps, with no change to what any of them does or to its code. Each of the nine must keep at least one spec that `Spec.portable` accepts, because each is an application in the nightly suite: Counter, Music (`examples/starter`), To-Do, Contacts, Stopwatch, Checksum, Releases, Mandelbrot and Harbourline (`examples/business-dashboard`). Music takes over the Metal specs of the examples it absorbs, so it needs at least one spec that does not set `(renderer metal)`; so does any other app that draws with Metal.

The fixtures under `tests/apps/` take their steps through the same door in the gate. They are not suite applications, so a fixture may consist of unportable specs only.

## Open questions

Should a spec with `(renderer metal)` be refused, or should the host print the same line on every Mac? I recommend refusing it. The alternative makes the host hide whether the Metal path ran, and the release gate already runs those 13 specs through the tool on both kinds of Mac.

## References

- `roc-automation/scripts/src/Examples.roc` at tools-0.14.0: `run!` (the environment every command gets) and the case loop (the `cwd`, `stdin` and comparison)
- `roc-automation/docs/nightly-compatibility.adoc`, "Publish the suite contract"
- `host/Spec.swift:20-28` (the record's grammar, and "the host never judges an expectation")
- `cli/SpecRun.roc:40-60`
- Tooling drafts that touch the same files: "Run named specs, or another directory of specs, with `macos.roc test`" (`cli/SpecRun.roc`), "Locate every kind of control in a spec, and aim `choose` and `files` at one" (the lowered steps), "Fire due timers when a spec's clock advances, and run chosen effects live" (a spec with live effects is `Unportable`), "Read declared environment variables at boot, and set them in a spec" (a spec's variables travel in its steps)
