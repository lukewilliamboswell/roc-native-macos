---
title: Make `macos.roc test --check` check the source and run the expects
area: tooling
kind: tooling
size: S
depends_on: ["Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [cli/Cases.roc, cli/App.roc, cli/MacOS.roc, cli/Workflow.roc, docs/tool.adoc, docs/test.adoc, docs/ship.adoc]
---

An author on Linux or Windows gets one command that says whether the app is sound, and exits 0 when it is: `roc macos.roc test --check` type-checks the app, runs its `expect`s, reads `macos.json` and the icon as `build` would, and parses every spec. Today `--check` parses the specs and returns before anything else runs (`cli/Cases.roc:39-51`). Plain `test` runs the `expect`s on any system but then always fails off a Mac with `NotAMac` (`cli/Cases.roc:60-63`), so a Linux CI job has no passing form of it. A typo in `macos.json` or a 100-pixel icon is found only by `build`.

## Proposed API

```sh
roc macos.roc test --check
```

In order, each stage printing one line:

1. `roc check src/main.roc`.
2. `roc test src/main.roc`, unless `--skip-expects` is given.
3. The metadata and the icon: `macos.json` parses and every field is valid, and `assets/` holds one usable icon. These are the checks `build` makes before it writes the bundle (`cli/App.roc:169-217`), run without building.
4. Every spec under `tests/specs/` parses, demos included, as today.

It runs no native program and needs no Mac. The first failing stage ends it with that stage's sentence from `MacOS.explain`. Windows' `test --check` does the same four things for its own files (`roc-native-windows/docs/spec-runner.adoc:34`, `roc-native-windows/docs/apps.adoc:1170-1175`).

## Tool work

```roc
## Validate `macos.json` and `assets/` icon requirements shared by `build` and `test --check`.
validate_app_inputs! : Str => Try({ fields : Meta.Fields, icon : Icon.Checked }, _)
```

`Cases.run!`'s `Parse` (`--check`) branch:
1. Verifies `roc` is available (`RocMissing`) and runs `roc check src/main.roc` (`CheckFailed(entry)` on non-zero exit; warnings print through without failing `--check`).
2. Unless `--skip-expects` is passed, runs `roc test src/main.roc` (`ExpectsFailed(entry)` on failure).
3. Calls the shared `validate_app_inputs!` extracted from `App.build!` (`cli/App.roc:169-217`), checking `macos.json` and the `assets/` icon identically to `build`.
4. Parses every `.scm` spec in `specs` dir (or named specs if passed via M1 #17, failing cleanly on `UnknownSpecs` or missing directory), demos included (`SpecsInvalid`).

The entire `--check` pipeline invokes only `roc` and pure Roc checks—zero macOS binaries (`swiftc`, `libtool`, `xcodebuild`, `rcodesign`, or app executables)—so it runs identically on Linux and Windows. `MacOS.explain` gains `CheckFailed(entry)` as a single sentence. `cli/Workflow.roc` adds `roc macos.roc test --check` in the Linux packaging job before `ci package` (using `--skip-expects` if `expects` already ran in the `test` job, or running full `--check`), and `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`.

## Host work

None.

## Modelling

Quint: none. This issue changes no host code.

roc-star: `tests/star/tool/correctness.roc` gains a target for the shared metadata check. For any `macos.json` text and any set of flags, the function `--check` calls and the one `build` calls give the same verdict, and a refusal names the field. No performance suite: the input is a file of a dozen fields.

## Tests

Top-level `expect`s (with `##` doc comments) for the 4-stage `--check` plan, `--skip-expects` interaction, `CheckFailed` sentence in `MacOS.explain`, and shared `Meta`/`Icon` validation. The cross-compile jobs of `release.yml` (Linux and Windows, no checkout) run `roc macos.roc test --check` in the app `init` wrote and expect exit 0, then break `macos.json` and expect the metadata sentence (exiting non-zero without invoking any macOS binary).

## Documentation

- `docs/tool.adoc`: the `test` row of "Commands" (reference); `docs/test.adoc` (how-to), which says today that `--check` only parses, gains the four stages and that the command needs no Mac; `docs/ship.adoc`, "Ship it from CI" says the Linux job runs it first.
- Release notes: "`test --check` now type-checks the app, runs its `expect`s and checks `macos.json` and the icon, on any system."

## Examples

No app's code changes. The workflow `init` writes with Music (`examples/starter`) runs `test --check` in its Linux job.

## Decisions

- **Fail `test --check` on `roc check` errors only, not compiler warnings**: Print compiler warnings from `roc check` without failing `--check`, failing only on non-zero exit status. Authors cannot always eliminate warnings emitted by external packages or newer compilers, whereas repository CI enforces strict warning rules on platform code separately.

## Acceptance Criteria

- [ ] `Cases.run!` `Parse` (`--check`) executes `roc check src/main.roc`, `roc test src/main.roc` (unless `--skip-expects`), shared `Meta`/`Icon` validation (`validate_app_inputs!`), and spec parsing (`--specs DIR` and named specs supported) without invoking any macOS binary.
- [ ] `App.build!` and `Cases.run!` share one `Meta`/`Icon` validator with zero duplicated rules; `MacOS.explain` includes a one-sentence `CheckFailed(entry)`.
- [ ] `cli/Workflow.roc` and `examples/starter/.github/workflows/release.yml` run `roc macos.roc test --check` in the Linux job, and `cli/Bundle.roc` is regenerated via `blueprint run check -- tool --update`.
- [ ] `expect`s with `##` doc comments cover stage order, `--skip-expects`, and `CheckFailed`; `tests/star/tool/correctness.roc` verifies `build` and `test --check` metadata verdicts match identically for generated `macos.json` inputs.
- [ ] Linux and Windows cross-compile CI jobs pass `test --check` on `init` output and reject invalid `macos.json`; `docs/tool.adoc`, `docs/test.adoc`, and `docs/ship.adoc` are updated; `blueprint run check` passes.

## References

- `roc-native-windows/docs/apps.adoc`, "Check an app"
- `roc-native-windows/docs/spec-runner.adoc`, "Write a behaviour spec"
