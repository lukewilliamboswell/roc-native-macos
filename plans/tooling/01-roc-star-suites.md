---
title: Check pure Roc with roc-star correctness and performance suites
area: tooling
kind: tooling
size: L
depends_on: ["Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0"]
needs_roc_signals_release: no
touches: [tests/star/ (new), platform/test.roc (new), cli/test.roc (new), cli/Command.roc (new), scripts/src/test.roc (new), examples/starter/tests/, examples/starter/logic/, cli/Fuzz.roc, cli/Star.roc (new), cli/MacOS.roc, cli/Init.roc, cli/Workflow.roc, cli/Bundle.roc (regenerated), scripts/check_all.roc, scripts/star.roc (new), Blueprint.roc, docs/test.adoc, docs/tool.adoc, docs/get-started.adoc, docs/conventions.adoc, docs/contributing.adoc]
---

An app author checks their app's pure logic over generated inputs and measures how its cost grows, with `roc macos.roc star`, and the platform checks its own pure Roc the same way in the gate. Today an app has `tests/fuzz/main.roc` targets on roc-fuzz 0.7.0 (`examples/starter/tests/fuzz/main.roc:1-3`), run by `roc macos.roc fuzz` (`cli/Fuzz.roc`), and the gate checks only their declared examples (`scripts/check_all.roc:246-253`). Nothing measures growth, the starter is the only example with a `logic/` package, and the platform's own pure modules, the 2,030-line spec parser among them (`cli/Spec.roc`), have `expect`s alone.

roc-fuzz and roc-star are one project: the repository was renamed, 0.7.0 is its release of 2026-11-18, and 0.10.0 of 2026-12-12 adds `Star.suite`, `Bench` workloads with declared growth, `Model` state-machine search, `Solve` proofs and a Windows x64 target. So this replaces roc-fuzz here and keeps nothing of it.

## Proposed API

What `macos.roc` offers an author:

```sh
roc macos.roc star                    # each correctness target: seed 1, 10,000 runs
roc macos.roc star --check            # declared examples only; fast, as CI does
roc macos.roc star --time 60 lrc-parse   # explore one target for a minute
roc macos.roc star --growth           # the performance suite; fails over a declared ceiling
```

```roc
## What `star` runs.
Mode : [
	Campaign({ seed : U64, runs : U64 }),
	Explore({ seconds : U64 }),
	Examples,
	Growth,
]
```

`fuzz` is removed: before 1.0 there is no alias. An app's suites live in `tests/star/`:

```
logic/main.roc                 the pure package src/main.roc also imports
tests/star/correctness.roc     Fuzz targets (and Model searches) in one Star.suite
tests/star/perf.roc            Bench workloads, each with max_growth
```

```roc
app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Lyrics
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "lrc parse",
		cases: [1024, 2048, 4096, 8192, 16384],
		setup: lrc_of_bytes,
		run: Lyrics.from_lrc,
		max_growth: Linear,
	}),
])
```

The layout is Windows' (`roc-native-windows/examples/media-player/tests/star/correctness.roc`, `roc-native-windows/tests/star/charts/perf.roc`). One thing differs: the Windows tool still offers `fuzz` over a roc-fuzz 0.7.0 target (`roc-native-windows/cli/windows.roc:1985`) and runs roc-star only from its repository scripts. Here the author's command is roc-star's, so an app's suites and the platform's are the same kind of file.

## Tool work

- `cli/Star.roc` replaces `cli/Fuzz.roc`. A campaign builds `tests/star/correctness.roc` with `roc build --fuzz` into `.macos/star/campaign` and runs each target with `run --seed=1 --runs=10000`; `--check` runs `check`; `--time` runs `run --time=N`. `--growth` builds `tests/star/perf.roc` with `roc build --debug` and no `--fuzz`, because coverage instrumentation distorts timings, into `.macos/star/measure`, and runs `bench --fail-on=max-growth`. A failure prints roc-star's report and the path of the saved input; `replay`, `minimize`, `retain` and `serve` are the built program's own commands, which the manual names.
- Campaigns and benches run where roc-star does: Apple silicon Macs, Linux x64 and Windows x64. On an Intel Mac `star` runs `roc check` and `roc test` on both files and says the campaign was skipped, in one sentence.
- The starter's six targets (`examples/starter/tests/fuzz/main.roc:31`) move to `tests/star/correctness.roc` under `Star.suite`, which replaces `Fuzz.suite`; `Fuzz.target_with`, `Fuzz.example` and `Fuzz.keep` are unchanged. `init`'s `.gitignore` ignores `/.roc-star/` (`cli/Init.roc:116-125`), and the scaffolded workflow runs `star --check` (`cli/Workflow.roc`).

## How a suite reaches a module

A suite is an app on roc-star's platform, so it can import only pure Roc: a module that imports an effect module of another platform, or that calls a hosted function, cannot be built there. Four cases cover this repository.

An example's logic is a package of its own, `examples/<name>/logic/main.roc`, that `src/main.roc` and the suite both import by path. A decision a suite should check lives there and never in `src/`, whose modules import the platform.

A platform module, such as `platform/Ui.roc`, is reached through a package root and a staged copy:

- `platform/test.roc` is a `package [Audio, Engine, Files, Layout, Ui, Wire, Worker]` root, test-only, that names the same engine package as `platform/main.roc` (`platform/main.roc:26`); the `pins` stage fails when the two URLs differ. A module a new issue adds to the platform joins this list. Windows has the same file (`roc-native-windows/platform/test.roc`).
- `blueprint run prepare-star` copies `platform/*.roc` but `main.roc` into `build/star/platform/`, and takes `Hosted.roc` from `tests/star/host/Hosted.roc`, where every hosted function crashes with "roc-star: macOS effects unavailable". `platform/Hosted.roc` is imported only by `platform/Effects.roc`, so one stub is enough today; a later module of hosted functions gets a stub beside it. Windows stages its platform the same way (`roc-native-windows/scripts/build.roc:424-441`).
- The suite names the staged root and imports from it:

```roc
app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	pf: "../../../build/star/platform/test.roc",
}

import pf.Ui
import star.Fuzz
```

A builder such as `Ui.table_list` answers an `Elem`, which is an engine value. A suite checks what is pure around it: the row model, the props and the functions that turn app data into them. Checking the commands an element emits needs a pure way to mount it from a package, which the engine's own suites in roc-signals have and which I did not confirm `Engine` re-exposes here; the first suite that needs it settles that. Anything that needs AppKit to observe is a spec's job.

A tool module is reached through `cli/test.roc`, a package root with no platform that exposes the modules that import no effect. `Spec`, `Meta`, `Universal` and `Icon` import nothing today. `MacOS.roc` imports basic-cli's `Stdout` and `Stderr` beside its pure `parse` and `explain`, so this issue moves `Command`, `parse` and `explain` into `cli/Command.roc`, which imports no effect, and `MacOS.roc` keeps the running. No staging is needed.

A script's module under `scripts/src/` is reached the same way, through `scripts/src/test.roc`; `Build`, `LinkInputs` and `Tar` import nothing today.

## The platform's own suites

- A suite family is a directory: `tests/star/<family>/correctness.roc` and `tests/star/<family>/perf.roc`. A family is named for the platform module or the group of modules it checks, in lower case: `spec`, `tool`, `ui`, `files`, `services`. An example's are `examples/<name>/tests/star/correctness.roc` and `perf.roc`, over its `logic/` package. `tests/star/host/` is not a family; it holds the hosted stubs.
- `scripts/star.roc` holds the lists `star_families` and `star_examples`. For each suite it runs `roc check` and `roc test`, then on a campaign system builds with `--fuzz` into `build/star/<name>/` and runs `campaign run --seed=1 --runs=10000 --agent` from that directory, so the corpus and reports stay under `build/`. For each `perf.roc` it builds with `--debug` and runs `measure bench --time=0.75 --min-time=0.2 --fail-on=max-growth --agent`.
- `blueprint run test-star` runs it; `check` gains a `star` stage after `test` (`scripts/check_all.roc:130-142`), which replaces the examples stage's `fuzz_check!`.
- roc-star 0.10.0 is pinned once, in `Blueprint.roc`'s `RocPackages`, and the `pins` stage fails on a suite that names another release.
- roc-star 0.10.0 asks for Roc 0.1.0. "Move the scripts to Roc 0.1.0, Blueprint 0.15.0 and roc-automation 0.14.0" locks that release in `Blueprint.roc` as `roc-stable`, and `scripts/star.roc` builds every suite with it. Once "Gate the platform on Roc 0.1.0 and keep the nightly run as a report" lands, `roc` is the same release and the stage uses it, as the examples do. No suite names a compiler in its header.

The first suites, which this issue writes:

| Suite | Checks |
|---|---|
| `tests/star/spec/correctness.roc` | `Spec.parse` (`cli/Spec.roc:132`) answers a value or a `Problem` for any text and never crashes; `Spec.read_run` reads any output without crashing; a field holding a tab, a line break or a backslash survives `Spec.lower`; `Spec.update` of a parsed spec with a run parses again, and `Spec.judge` then reports nothing |
| `tests/star/spec/perf.roc` | `Spec.parse` is `Linear` in the spec's bytes; `Spec.judge` is `Linear` in the run's lines |
| `tests/star/tool/correctness.roc` | `Command.parse` never crashes on any list of arguments, and each failure it answers has a `Command.explain` text that is one non-empty line; `Meta.from_json` answers a value or an error for any text; `Universal.merge` of two programs answers bytes whose `Universal.cpus` lists both |
| `tests/star/tool/perf.roc` | `Universal.merge` is `Linear` in the programs' bytes |
| `examples/starter/tests/star/correctness.roc` | the six targets it has today |
| `examples/starter/tests/star/perf.roc` | `Lyrics.from_lrc` and `JsonValue` decoding are `Linear` in bytes; `Queue.added` is `Linear` in songs |

A performance suite states its growth in the workload, `max_growth: Linear` (or `Constant`, `Logarithmic`, `NLogN`, `Quadratic`), over at least five doubling sizes. roc-star fits the measured cost, in retired instructions where the machine counts them and wall time elsewhere, and fails when the cost grows faster than the ceiling beyond doubt. A fit the sizes cannot settle is reported as not judged and does not fail, so a noisy CI runner gives a weaker check and no false failure. Each `perf.roc` also carries `expect`s that bound output sizes, which `roc test` checks on every system.

## Host work

None.

## Modelling

Quint: none. This issue adds no host state machine.

roc-star: this issue is the adoption. It adds the suites in the table above. Other issues add a family or extend one and depend on this issue by title.

## Tests

The `star` stage is the test. `cli/Star.roc` has `expect`s for the command line, for each mode's arguments to the built program, and for the Intel sentence. The bundle's consumer test runs `star --check` on the app `init` wrote, where it runs `fuzz --check` today (`docs/contributing.adoc:213-226`).

## Documentation

- `docs/test.adoc`: "Fuzz the logic" (`docs/apps.adoc:1069-1105` today) becomes "Check the logic with roc-star", a how-to written against Music. It walks through a failing LRC input that a campaign found and that is kept as a declared example, and the growth table for parsing a long lyrics file. It covers the `logic/` package, the two files, the four forms of the command, which systems run campaigns, where a failing input is kept and how to replay and retain it, what `max_growth` means and that a passing campaign covers only the inputs it ran. `docs/tool.adoc`, "Commands" and the project layout in `docs/get-started.adoc` (`docs/apps.adoc:71` today) change with it.
- `docs/contributing.adoc`: a new how-to, "Check pure Roc with roc-star", after "Specs": where platform and example suites live, the staging step, how to register a suite, seeds and run counts, and how to repeat one campaign from `build/star/<name>/`. `docs/conventions.adoc`, "The check gate" lists the stage and "Blueprint tasks" the two tasks.
- Release notes: "`macos.roc fuzz` is now `macos.roc star`, on roc-star 0.10.0; move `tests/fuzz/main.roc` to `tests/star/correctness.roc` and replace `Fuzz.suite` with `Star.suite`."

## Examples

All nine apps, with Music (`examples/starter`) first: its six targets move in this issue and it gains a performance suite. Each other app gains `tests/star/` when its own polish issue gives it a `logic/` package with decisions worth checking. Counter (`examples/counter`) has no pure logic and keeps its `expect`s; it is not given a contrived suite.

Music's suites teach through their comments: why each property was chosen, what the failing input looked like, and what to change to check a parser of the reader's own. The walkthrough is a how-to in `docs/test.adoc`, written against Music, and Music's `README.md` links to it.

## Open questions

- Growth in the gate. Three `perf.roc` files at 0.75 s a case add about a minute. I'd keep them in `check` with `--fail-on=max-growth` and add `blueprint run bench-star` for the long run with CPU and allocation profiles.
- Whether `star` should also write the SQLite suite report (`suite --db`) and open it. I'd leave that to the built program and document the two commands.

## References

- https://github.com/lukewilliamboswell/roc-star (README; `docs/getting-started.adoc`, `docs/performance.adoc`, `docs/campaigns.adoc`, `docs/modelling.adoc`; release 0.10.0's notes)
- `roc-native-windows/docs/contributing.adoc`, "Check pure app logic with roc-star"
- `roc-native-windows/Blueprint.roc` (`test-star`, `prepare-star`), `roc-native-windows/scripts/build.roc:424-510`
- `roc-native-windows/tests/star/`, `roc-native-windows/examples/*/tests/star/correctness.roc`
