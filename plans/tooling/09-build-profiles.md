---
title: Choose a build profile with `--profile dev`, `size` or `speed`
area: tooling
kind: tooling
size: M
depends_on: []
needs_roc_signals_release: no
touches: [cli/App.roc, cli/MacOS.roc, cli/Cases.roc, cli/Spec.roc, cli/SpecRun.roc, cli/Package.roc, cli/Ci.roc, cli/Workflow.roc, cli/Bundle.roc, scripts/build.roc, scripts/release.roc, scripts/check_all.roc, scripts/src/Spec.roc, scripts/src/SpecRun.roc, examples/starter/.github/workflows/, docs/develop.adoc, docs/tool.adoc, docs/specs.adoc, docs/ship.adoc, docs/conventions.adoc]
---

An author ships a build that LLVM optimizes for speed, and works on a build made in seconds. `build`, `package` and `ci package` build with the `speed` profile; `run`, `dev` and `test` build with `dev`; `--profile` overrides either. Today the tool passes one fixed flag, `--opt=size`, to every `build`, `run`, `package` and `test` (`cli/App.roc:128`, used at `cli/App.roc:135`), as a workaround for Roc's lambda-set specialization taking 10 to 15 minutes and 22 GB on the starter (`cli/App.roc:117-127`). So an author ships a size build nobody chose, and waits for LLVM on every test run.

## Proposed API

```sh
roc macos.roc build                              # speed
roc macos.roc package --version 1.2.0            # speed
roc macos.roc test                               # dev
roc macos.roc test --profile speed               # the build you ship, with its allocation bounds judged
roc macos.roc package --profile size --version 1.2.0
```

```roc
## How Roc compiles the app.
Profile : [Dev, Size, Speed]

## The `roc build` flags a profile stands for.
flags : Profile -> List(Str)
flags = |profile|
	match profile {
		Dev => ["--opt=dev"]
		Size => ["--opt=size"]
		# TODO(slow-lambda-sets): drop `--specialize=no`; see below.
		Speed => ["--opt=speed", "--specialize=no"]
	}
```

| Command | Default | Why |
|---|---|---|
| `build`, `package`, `ci package` | `Speed` | they make what an author ships |
| `run`, `test` | `Dev` | they are run many times a day |
| `dev` | `Dev`, with no flag | it runs `roc src/main.roc`, whose default is the development backend (`cli/App.roc:265-272`) |

Windows has the same three profiles, the same flags for `speed`, and `test` on `dev` (`roc-native-windows/docs/apps.adoc`, "Choose a build profile").

### What the profiles cost

Measured on 19 December with Roc 0.1.0 on an Apple silicon Mac with 16 GB, building the examples of the published 0.0.3 archive with `--no-cache`, each build stopped if it passed a time and memory bound:

| Starter, `arm64mac` | Time | Peak memory | Program |
|---|---|---|---|
| `--opt=dev` | 3.3 s | 0.6 GB | 17.7 MB |
| `--opt=size` (today) | 13.9 s | 1.3 GB | 5.0 MB |
| `--opt=speed --specialize=no` | 26.6 s | 1.4 GB | 6.9 MB |
| `--opt=speed` | stopped at 300 s, unfinished | 4.6 GB when stopped | none |

So `--specialize=no` does avoid the cost: the starter builds for speed in 27 seconds and 1.4 GB, where the plain default was still running after five minutes. The `x64mac` build of the same took 25.4 seconds, so the universal `build` an author runs takes about 52 seconds where it takes about 28 today. The twelve examples, one after another, took 31 seconds with `--opt=dev`, 90 with `--opt=size` and 164 with `--opt=speed --specialize=no`; the slowest single build was the starter's, and none passed 1.4 GB.

### The workaround, and when it ends

The tool never swaps one profile for another by itself: `Speed` passes `--specialize=no` for every app, which is the whole workaround, and `--profile size` is what an author passes by hand when a `speed` build fails or misbehaves. Every "Building … for …" line names the flags it passed, so a log shows which build was made.

`--specialize=no` gives up something real. The `counter` example allocates 22 times and 5,552 bytes for a click when built without specialization, and 7 times and 3,450 bytes with it; from launch to the end of its spec it allocates 1,028 times against 273. So `Speed` here is LLVM's speed optimizations over the unspecialized program, and the full default returns when the compiler can build it.

That is owed upstream. The reproducer in `cli/App.roc:121-123` is marked "not yet filed upstream", and `AGENTS.md` says a compiler cost is reported to roc-lang/roc with a standalone reproducer and its workaround links the issue. The maintainer files it; the `TODO(slow-lambda-sets)` note then names the issue in place of the gist. When a Roc release builds the reproducer at N = 64 in about the `--specialize=no` time, `Speed` drops the flag, the allocation bounds are recorded again, and the notes go.

`counter` itself builds with the plain default in 23 seconds, so small apps could have specialization today. Leave that out of the tool until the compiler is fixed: an app that grows past the cliff would stop building, with no message that says why.

### Allocation bounds belong to the build you ship

A spec's allocation bounds hold for the compiler settings they were recorded with (`docs/apps.adoc:883-886`). With `test` on `dev` by default, a bound could be recorded under one profile and judged under another. The rule that prevents it:

- An allocation bound is judged only in a run built with `speed`. These are the steps that bound one of `Spec.ratcheted`'s metrics (`cli/Spec.roc:464`): `expect-allocations-at-most`, `expect-allocated-bytes-at-most`, and `expect-metric-delta-at-most` of `allocations`, `reallocations` or `allocated_bytes`.
- Under `dev` or `size` those steps are measured and reported as not judged. The run ends `All 13 passed. 3 allocation bounds were not judged in a dev build: roc macos.roc test --profile speed judges them.`
- `--update` lowers a bound only in a `speed` run, and under another profile says so in one sentence. `--metrics` names the profile in its first line.
- Everything else is judged under every profile: dumps, text, the work metrics the engine and host count (`turns`, `set_text`, `create_element`), and `expect-no-new-live-allocations`, which holds whatever the compiler does.

```roc
## Whether a run's allocation bounds are judged, or measured and reported.
Bounds : [Judged, Reported(Profile)]
```

`Spec.judge` and `Spec.update` take a `Bounds`; `Cases.run!` passes `Judged` for `Speed` and `Reported(profile)` otherwise.

What is recorded again, once: nothing now. I measured two examples under all three sets of flags, through the 0.0.3 tool with its `roc build` flags replaced:

| | `--opt=size` | `--opt=speed --specialize=no` | `--opt=dev` |
|---|---|---|---|
| `counter`, every measured line | 22 allocations a click, 1,028 since launch | identical | identical |
| `starter`, 17 measured lines | as committed | identical in all 17 | the 4 bounded steps identical; the 13 totals since launch lower by 77 allocations of 109,000 to 278,000 (156 for one spec) |

I also ran `test` in all twelve archived examples the same way. All 63 specs pass against `--opt=speed --specialize=no` builds, and all 63 pass against `--opt=dev` builds, with every allocation bound judged as the 0.0.3 tool judges it.

So every committed bound, recorded under `--opt=size`, holds unchanged under `Speed`. The rule changes no outcome today. It is there because the `dev` backend's counts already differ from LLVM's in the totals, and because the day `Speed` is specialized a bound of 7 would be judged against a `dev` build that allocates 22 times. The one re-recording comes later, on the day `Speed` drops `--specialize=no`: the specs already carry the numbers to expect in their `TODO(slow-lambda-sets)` notes (`examples/counter/tests/specs/work.scm:14-17`, `examples/stopwatch/tests/specs/start-stop-reset.scm:18-20`, `examples/player/tests/specs/transport.scm:23`), and my `counter` measurement under the plain default matches its note, 7 and 3,450.

A release runs the specs against the `Speed` build it ships, in two places. For this repository, `scripts/release.roc` builds each archived example as published and runs its specs. For an author, the scaffolded workflow's test step becomes `roc macos.roc test --profile speed`, so CI judges the bounds against the same flags `ci package` then builds with.

## Tool work

- `App.Build` carries `profile : Profile` beside the target. `App.build_for!` takes its flags from `flags` in place of `App.build_opt`, and its progress line names them (`Building src/main.roc for arm64mac (speed: --opt=speed --specialize=no)...`).
- `MacOS.parse` reads `--profile dev|size|speed` on `build`, `run`, `package`, `ci package` and `test`, and fills in the command's default. Error cases are explicit `Try` tags (`[UnknownProfile(Str), MissingProfileValue, DuplicateProfile]`):
  - `--profile` with no following argument fails with `MissingProfileValue` ("`--profile` needs `dev`, `size`, or `speed`.").
  - `--profile fast` (or any unknown value) fails with `UnknownProfile("fast")` listing the three profiles.
  - Passing `--profile` twice fails with `DuplicateProfile`.
  - Passing `--profile` to commands that do not accept it (`init`, `dev`, `fmt`, `ci release`) fails via `UnexpectedArguments`.
- `Cases.run!` passes the profile's `Bounds` (`[Judged, Reported(Profile)]`) to `Spec.judge` and `Spec.update`:
  - Under `Reported(profile)`, dumps, text expectations, work counters (`turns`, `set_text`, `create_element`), and `expect-no-new-live-allocations` are still judged and fail on mismatch. Only `Spec.ratcheted` heap bounds (`expect-allocations-at-most`, `expect-allocated-bytes-at-most`, and `expect-metric-delta-at-most` on `allocations`, `reallocations`, or `allocated_bytes`) are reported without failing.
  - Under `Reported(profile)`, `--update` still updates dumps if requested, leaves ratcheted allocation bounds untouched, and states in one sentence that `test --profile speed --update` updates bounds.
- `cli/Spec.roc` and `cli/SpecRun.roc` change, and `scripts/src/Spec.roc` and `scripts/src/SpecRun.roc` are copied byte-for-byte from them.
- `cli/Workflow.roc` names no optimisation level today. Its test step (`cli/Workflow.roc:94`) becomes `roc macos.roc test --profile speed`, with the `expect` that pins the four run lines (`cli/Workflow.roc:175-180`); `ci package` (`cli/Workflow.roc:124`) builds with `Speed` by default and its line does not change. The starter's own workflow file follows, and `cli/Bundle.roc` is regenerated with `blueprint run check -- tool --update`.

The scripts' two copies of the workaround both build what is judged or published, so both take `Speed`'s flags, written once in `scripts/src/Repo.roc`:

- `scripts/release.roc:364` builds the archived examples a release publishes and runs their specs.
- `scripts/build.roc:527` builds each example for the gate's `examples` stage, which judges every example's allocation bounds. Its comment says "Built as `macos.roc build` builds apps", and that stays true. The scripts' `SpecRun` calls pass `Judged`.

Neither is the development path. A contributor working on one example runs `blueprint run run -- NAME`, which is `roc src/main.roc` and so the development backend already (`scripts/run.roc:48`), or the tool's `dev` and `test` in the example's directory. The bench harnesses build with Roc's plain default (`bench/rows/run.sh:42`) and are not touched.

## Host work

None. Every profile links lazily against the same `libhost.a` with `-dead_strip`. Release builds (`build`, `package`, `ci package`) intentionally retain the core behaviour spec driver ("test what you fly", so `macos.roc test --profile speed` runs against the exact executable shipped to users) while relying on lazy `libhost.a` linking, `-dead_strip`, and grant-driven registration (`security/01-add-grants.md`) to omit ungranted optional services and their spec handlers. Further size reductions from passing `-dead_strip_dylibs` in `roc-lang/roc`'s `src/cli/linker.zig` (`discoverAndLinkFrameworks`) and stripping Mach-O local symbols under `--opt=size` (saving 400 KB+ of `__LINKEDIT`) are tracked as upstream `roc-lang/roc` follow-ups.

## Modelling

Quint: none. Every profile links the same host, and no host state changes.

roc-star: none of its own. `flags` and the defaults are small closed matches that `expect`s cover completely. The judge's new argument is covered by the spec suite of "Check pure Roc with roc-star correctness and performance suites" once that lands: for any spec and run, `judge` with `Reported` answers the same problems as `Judged` less those of the bound steps.

## Tests

- `expect`s for `flags`, for each command's default, for parsing `--profile` on each command, and for the sentence that refuses `--profile fast`.
- `expect`s for the judge: a run over its allocation bound fails under `Judged` and passes with one reported bound under `Reported(Dev)`; a changed dump fails under both; `update` leaves a bound alone under `Reported`.
- The bundle's consumer test already drives `macos.roc build` and `test` on the scaffolded app (`scripts/bundle.roc:250-269`), which now covers a `Speed` build and a `Dev` test run. It adds `test --profile speed`.
- The gate's `examples` stage runs every example's specs against `Speed` builds with no bound changed. The archived examples already pass that way; the stage checks the same for the examples as they are on `main` and for the bench harnesses' specs.

## Documentation

Note: pre-M1 #16 sections in `docs/apps.adoc` and `docs/contributing.adoc` map to post-#16 chapters (`docs/develop.adoc`, `docs/tool.adoc`, `docs/specs.adoc`, `docs/ship.adoc`, `docs/conventions.adoc`) per `plans/foundation/11-organise-the-manual.md` and `plans/README.md`.

- `docs/apps.adoc` (post-#16: `docs/develop.adoc` and `docs/tool.adoc`, "The tool's commands"): replace the `--opt=size` note (`docs/apps.adoc:223-227`) with "Choose a build profile": the three profiles and their flags, each command's default, measured build costs, why `speed` passes `--specialize=no` with the upstream issue link, why release builds retain the core spec driver ("test what you fly") while dead-stripping ungranted services, and `--profile size` as the fallback.
- `docs/apps.adoc`, "Allocations" (`:870-886`, post-#16: `docs/specs.adoc`): bounds are judged in a `speed` build; measure and ratchet with `test --profile speed --metrics` and `--update`.
- `docs/apps.adoc`, "Without the tool" (`:1289-1290`, post-#16: `docs/ship.adoc`): update "`--opt=size` (the tool's, for now)" to the three profiles, and update the workflow section with `test --profile speed`.
- `docs/contributing.adoc` (post-#16: `docs/conventions.adoc`, "The check gate"): state that `examples` builds with `Speed`'s flags.
- Release notes: "`build` and `package` now build with `--opt=speed --specialize=no`, and `run` and `test` with `--opt=dev`; `--profile dev|size|speed` chooses. Allocation bounds are judged by `test --profile speed`."

## Examples

No app's source changes. The workflow that ships with Music (`examples/starter`) runs `test --profile speed`. The three specs with `TODO(slow-lambda-sets)` notes keep them, reworded to name `--specialize=no`: Counter's `work`, Stopwatch's `start-stop-reset`, and the player's `transport`, which goes with the player to the fixture `tests/apps/audio`.

## Decisions

- **Keep `Speed` in the gate's `examples` stage**: Build examples with `Speed` (`--opt=speed --specialize=no`) in `check` rather than deferring allocation bound checks to releases, so regressions in per-turn allocations fail the pull request that introduces them.
- **Allow `package --profile dev` with explicit logging**: Permit `--profile dev` on `package` rather than rejecting it, and name the active profile in the line announcing the output zip.
- **Keep `--specialize` internal**: Do not expose `--specialize` as a CLI flag; `--specialize=no` stays confined to `Speed` until the upstream specialization cost is resolved.
- **Retain core spec driver in release profiles ("test what you fly")**: Do not add a separate "strip spec driver" profile or build flag; rely on lazy `libhost.a` linking, `-dead_strip`, and grant registration (`security/01`) to drop ungranted optional services, and track `-dead_strip_dylibs` and `--opt=size` local-symbol stripping upstream in `roc-lang/roc`.

## Acceptance Criteria

- [ ] `Profile` (`[Dev, Size, Speed]`), `Bounds` (`[Judged, Reported(Profile)]`), and `flags` are implemented in `cli/`, with defaults (`build`/`package`/`ci package` -> `Speed`, `run`/`test` -> `Dev`).
- [ ] `MacOS.parse` accepts `--profile dev|size|speed` on supported commands and returns one-sentence errors on missing value, duplicate flag, unknown profile, or unsupported subcommands.
- [ ] `Spec.judge` and `Spec.update` accept `Bounds`: under `Reported(profile)` non-allocation specs/metrics/dumps and `expect-no-new-live-allocations` still fail on mismatch, ratcheted heap bounds are reported without failing, and `--update` leaves heap bounds untouched with a clear notice.
- [ ] `scripts/src/Spec.roc` and `scripts/src/SpecRun.roc` are byte-identical copies of `cli/Spec.roc` and `cli/SpecRun.roc`; `scripts/build.roc` and `scripts/release.roc` share `Speed`'s flags via `scripts/src/Repo.roc`.
- [ ] `cli/Workflow.roc` and `examples/starter/.github/workflows/release.yml` run `roc macos.roc test --profile speed`, with `cli/Bundle.roc` regenerated via `blueprint run check -- tool --update`.
- [ ] `expect`s with `##` doc comments cover `flags`, command defaults, `--profile` valid/invalid CLI cases, and `Spec.judge`/`Spec.update` under `Judged` vs `Reported(Dev)`.
- [ ] `docs/develop.adoc`, `docs/tool.adoc`, `docs/specs.adoc`, `docs/ship.adoc`, and `docs/conventions.adoc` document the three profiles, allocation bound rules, and why release builds keep the core spec driver ("test what you fly").
- [ ] `blueprint run check -- tool`, `blueprint run check -- examples`, `blueprint run check -- bundle`, and `blueprint run check` pass with all existing allocation bounds green.

## References

- `roc-native-windows/docs/apps.adoc`, "Choose a build profile"; `roc-native-windows/cli/windows.roc:2044-2046`
- `docs/contributing.adoc:416` (the `matrix` stage builds and runs every `--opt` with every `--specialize`, so `speed` with `no` is already checked for `arith` on every target and for `workers`)
- https://gist.github.com/lukewilliamboswell/8f80530bc6bfd7306a80f6682212a4d1 (the specialization reproducer `cli/App.roc` links, not yet filed)
- https://github.com/roc-lang/roc/issues/13391 (a specialization miscompile the Windows manual cites as a second reason for `--specialize=no`)
